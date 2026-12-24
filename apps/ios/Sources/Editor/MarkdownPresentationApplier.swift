import UIKit

/// Translates `EditorPresentationDto` / `MarkdownFormattingDto` from Rust into
/// UIKit `NSAttributedString` attributes on `MarkdownTextStorage` and triggers
/// targeted TextKit 1 glyph invalidation whenever hidden ranges change.
///
/// Rust decides *what* each range is (heading, hidden marker, table, media block,
/// code fence, collapsed section…). This type only decides how it looks in UIKit:
/// fonts, colors, and the line heights that make room for rendered overlays.
@MainActor
final class MarkdownPresentationApplier {
    /// Space above a fenced code block's first line for its language/copy header.
    static let codeHeaderHeight: CGFloat = 36
    /// Space under an inactive closing fence (bottom padding of the card).
    static let codeClosingHeight: CGFloat = 10
    /// Horizontal padding of code text inside its card.
    static let codeHorizontalPadding: CGFloat = 12
    /// Fallback table row height before the rendered grid reports its size.
    static let fallbackTableRowHeight: CGFloat = 34

    struct SearchHighlights: Equatable {
        var matches: [NSRange] = []
        var active: [NSRange] = []

        var isEmpty: Bool { matches.isEmpty && active.isEmpty }
    }

    struct Input {
        var formatting: MarkdownFormattingDto
        var readingMode: Bool = false
        var search = SearchHighlights()
        var linkColor: UIColor = .tintColor
        var textScale: CGFloat = 1.0
    }

    private var previousHiddenRanges: [NSRange] = []

    func baseAttributes(traitCollection: UITraitCollection, textScale: CGFloat = 1.0) -> [NSAttributedString.Key: Any] {
        let bodyFont = Self.bodyFont(for: traitCollection, textScale: textScale)
        return [
            .font: bodyFont,
            .foregroundColor: UIColor.label,
            .paragraphStyle: Self.defaultParagraphStyle(),
        ]
    }

    /// Body text font for `traitCollection` (Dynamic Type `.body` scaled by `textScale`).
    static func bodyFont(for traitCollection: UITraitCollection, textScale: CGFloat = 1.0) -> UIFont {
        let base = UIFont.preferredFont(forTextStyle: .body, compatibleWith: traitCollection)
        guard abs(textScale - 1.0) > 0.001 else { return base }
        let scaledSize = max(10, round(base.pointSize * textScale * 2) / 2)
        return base.withSize(scaledSize)
    }

    static func codeFont(for traitCollection: UITraitCollection, textScale: CGFloat = 1.0) -> UIFont {
        let body = bodyFont(for: traitCollection, textScale: textScale)
        return .monospacedSystemFont(ofSize: max(10, body.pointSize * 0.88), weight: .regular)
    }

    /// Applies `formatting` to `textStorage` and invalidates glyphs on `layoutManager`
    /// for any character ranges whose hidden-syntax state changed.
    func apply(
        formatting: MarkdownFormattingDto,
        to textStorage: MarkdownTextStorage,
        layoutManager: NSLayoutManager,
        traitCollection: UITraitCollection,
        linkColor: UIColor = .tintColor
    ) {
        apply(
            Input(formatting: formatting, linkColor: linkColor),
            to: textStorage,
            layoutManager: layoutManager,
            traitCollection: traitCollection
        )
    }

    func apply(
        _ input: Input,
        to textStorage: MarkdownTextStorage,
        layoutManager: NSLayoutManager,
        traitCollection: UITraitCollection
    ) {
        let formatting = input.formatting
        let totalLength = textStorage.length
        let text = textStorage.string as NSString

        guard totalLength > 0 else {
            previousHiddenRanges = []
            (layoutManager as? MarkdownLayoutManager)?.codeCards = []
            (layoutManager as? MarkdownLayoutManager)?.decorations = []
            return
        }

        let bodyFont = Self.bodyFont(for: traitCollection, textScale: input.textScale)
        let codeFont = Self.codeFont(for: traitCollection, textScale: input.textScale)
        let isDark = traitCollection.userInterfaceStyle == .dark
        let highlightBackground = UIColor.systemYellow.withAlphaComponent(isDark ? 0.30 : 0.35)
        let codeBackground = UIColor.secondarySystemFill
        let markerColor = UIColor.tertiaryLabel
        let resolvedLinkColor = input.linkColor.resolvedColor(with: traitCollection)
        let brokenLinkColor = isDark
            ? UIColor(red: 0xFB / 255, green: 0xBF / 255, blue: 0x24 / 255, alpha: 1)
            : UIColor(red: 0xD9 / 255, green: 0x77 / 255, blue: 0x06 / 255, alpha: 1)

        var hiddenRanges = Self.clampedRanges(
            pairs: formatting.hidden + formatting.collapsedRanges,
            maxLength: totalLength
        )
        var codeCards: [MarkdownLayoutManager.CodeCard] = []
        var decorations: [MarkdownLayoutManager.Decoration] = []

        textStorage.updatePresentationAttributes { storage in
            let fullRange = NSRange(location: 0, length: totalLength)

            // 1. Reset to clean base attributes (without touching characters).
            storage.setAttributes(
                [
                    .font: bodyFont,
                    .foregroundColor: UIColor.label,
                    .paragraphStyle: Self.defaultParagraphStyle(),
                ],
                range: fullRange
            )

            // 2. Headings (Dynamic Type scaled sizes + paragraph margins).
            for heading in formatting.headings {
                guard let range = Self.clampedRange(start: heading.start, end: heading.end, maxLength: totalLength) else {
                    continue
                }
                let headingFont = Self.headingFont(level: heading.level, bodyFont: bodyFont)
                let style = Self.defaultParagraphStyle()
                style.paragraphSpacingBefore = min(max(CGFloat(heading.topMargin) * 0.75, 4), 24)
                style.paragraphSpacing = min(max(CGFloat(heading.bottomMargin) * 0.75, 4), 16)

                var attrs: [NSAttributedString.Key: Any] = [
                    .font: headingFont,
                    .paragraphStyle: style,
                ]
                if heading.level >= 6 {
                    attrs[.foregroundColor] = UIColor.secondaryLabel
                }
                storage.addAttributes(attrs, range: range)
            }

            // 3. List block indentation so wrapped lines align with content start.
            for listBlock in formatting.listBlocks {
                guard let range = Self.clampedRange(start: listBlock.start, end: listBlock.end, maxLength: totalLength) else {
                    continue
                }
                let style = Self.defaultParagraphStyle()
                let indent = max(CGFloat(listBlock.leftMargin), 28)
                style.firstLineHeadIndent = indent
                style.headIndent = indent
                storage.addAttribute(.paragraphStyle, value: style, range: range)
            }

            // Blockquotes: text beside a bar, indented once per nesting level.
            for quote in formatting.readingDecorations where quote.kind == "quote" {
                guard let range = Self.clampedRange(start: quote.start, end: quote.end, maxLength: totalLength) else {
                    continue
                }
                decorations.append(.init(kind: .quote, range: range, depth: Int(quote.depth)))
                storage.enumerateAttribute(.paragraphStyle, in: range, options: []) { value, subRange, _ in
                    let style = ((value as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle)
                        ?? Self.defaultParagraphStyle()
                    style.firstLineHeadIndent += MarkdownLayoutManager.quoteIndent
                    style.headIndent += MarkdownLayoutManager.quoteIndent
                    storage.addAttribute(.paragraphStyle, value: style, range: subRange)
                }
            }

            // 4. Fenced code blocks: monospace body inside a card, hidden inactive fences,
            //    a header bar above the first line, and semantic syntax colors.
            for block in formatting.codeBlocks {
                guard let blockRange = Self.clampedRange(
                    start: min(block.openingStart, block.start),
                    end: block.end,
                    maxLength: totalLength
                ) else {
                    continue
                }
                let codeStyle = NSMutableParagraphStyle()
                codeStyle.lineSpacing = 2
                codeStyle.firstLineHeadIndent = Self.codeHorizontalPadding
                codeStyle.headIndent = Self.codeHorizontalPadding
                codeStyle.tailIndent = -Self.codeHorizontalPadding
                storage.addAttributes(
                    [
                        .font: codeFont,
                        .paragraphStyle: codeStyle,
                    ],
                    range: blockRange
                )

                if let opening = Self.clampedRange(start: block.openingStart, end: block.openingEnd, maxLength: totalLength) {
                    if block.openingActive {
                        storage.addAttributes(
                            [
                                .foregroundColor: markerColor,
                                .happyNotesLineTopInset: Self.codeHeaderHeight,
                            ],
                            range: opening
                        )
                    } else {
                        hiddenRanges.append(opening)
                        storage.addAttributes(
                            [.happyNotesLineHeight: Self.codeHeaderHeight],
                            range: Self.lineRange(containing: opening, in: text)
                        )
                    }
                }
                if block.closingStart >= 0,
                   let closing = Self.clampedRange(start: block.closingStart, end: block.closingEnd, maxLength: totalLength)
                {
                    if block.closingActive {
                        storage.addAttribute(.foregroundColor, value: markerColor, range: closing)
                    } else {
                        hiddenRanges.append(closing)
                        storage.addAttributes(
                            [.happyNotesLineHeight: Self.codeClosingHeight],
                            range: Self.lineRange(containing: closing, in: text)
                        )
                    }
                } else {
                    // Unclosed block: pad the card below its last line.
                    let lastLine = text.paragraphRange(for: NSRange(location: max(blockRange.location, NSMaxRange(blockRange) - 1), length: 0))
                    storage.addAttribute(.happyNotesLineBottomInset, value: Self.codeClosingHeight, range: lastLine)
                }
                if block.hasCard {
                    codeCards.append(.init(range: blockRange, headerHeight: Self.codeHeaderHeight))
                }
            }
            for token in formatting.syntaxTokens {
                guard let range = Self.clampedRange(start: token.start, end: token.end, maxLength: totalLength) else {
                    continue
                }
                Self.applySyntaxStyle(kind: token.kind, isDark: isDark, markerColor: markerColor, range: range, storage: storage, font: codeFont)
            }
            for range in Self.clampedRanges(pairs: formatting.inlineCode, maxLength: totalLength) {
                storage.addAttributes([.font: codeFont, .backgroundColor: codeBackground], range: range)
            }

            // 5. Bold and italic (merge traits so bold+italic and bold inside headings compose).
            for range in Self.clampedRanges(pairs: formatting.bold, maxLength: totalLength) {
                Self.addSymbolicTrait(.traitBold, in: range, storage: storage, fallbackFont: bodyFont)
            }
            for range in Self.clampedRanges(pairs: formatting.italic, maxLength: totalLength) {
                Self.addSymbolicTrait(.traitItalic, in: range, storage: storage, fallbackFont: bodyFont)
            }

            // 6. Highlight & strikethrough.
            for range in Self.clampedRanges(pairs: formatting.highlight, maxLength: totalLength) {
                storage.addAttribute(.backgroundColor, value: highlightBackground, range: range)
            }
            for range in Self.clampedRanges(pairs: formatting.strikethrough, maxLength: totalLength) {
                storage.addAttributes(
                    [
                        .strikethroughStyle: NSUnderlineStyle.single.rawValue,
                        .strikethroughColor: UIColor.secondaryLabel,
                    ],
                    range: range
                )
            }

            // 7. Checked tasks.
            for range in Self.clampedRanges(pairs: formatting.checkedTasks, maxLength: totalLength) {
                storage.addAttributes(
                    [
                        .strikethroughStyle: NSUnderlineStyle.single.rawValue,
                        .strikethroughColor: UIColor.secondaryLabel,
                        .foregroundColor: UIColor.secondaryLabel,
                    ],
                    range: range
                )
            }

            // 8. Links and broken note/media links.
            for range in Self.clampedRanges(pairs: formatting.links, maxLength: totalLength) {
                storage.addAttributes(
                    [
                        .foregroundColor: resolvedLinkColor,
                        .underlineStyle: NSUnderlineStyle.single.rawValue,
                        .underlineColor: resolvedLinkColor.withAlphaComponent(0.45),
                    ],
                    range: range
                )
            }
            for range in Self.clampedRanges(pairs: formatting.brokenLinks, maxLength: totalLength) {
                storage.addAttributes(
                    [
                        .foregroundColor: brokenLinkColor,
                        .underlineStyle: NSUnderlineStyle.single.rawValue | NSUnderlineStyle.patternDash.rawValue,
                        .underlineColor: brokenLinkColor,
                    ],
                    range: range
                )
            }

            // 9. Revealed math source: monospace with TeX token colors.
            for range in Self.clampedRanges(pairs: formatting.mathSource, maxLength: totalLength) {
                storage.addAttribute(.font, value: codeFont, range: range)
            }
            for token in formatting.mathTokens {
                guard let range = Self.clampedRange(start: token.start, end: token.end, maxLength: totalLength) else {
                    continue
                }
                Self.applySyntaxStyle(kind: token.kind, isDark: isDark, markerColor: markerColor, range: range, storage: storage, font: codeFont)
            }

            // 10. Revealed syntax markers (muted so document text stays primary).
            for range in Self.clampedRanges(pairs: formatting.tablePipes + formatting.revealed, maxLength: totalLength) {
                storage.addAttribute(.foregroundColor, value: markerColor, range: range)
            }

            // 11. In-note search highlights.
            if !input.search.isEmpty {
                let matchColor = UIColor.systemYellow.withAlphaComponent(isDark ? 0.35 : 0.40)
                let activeColor = UIColor.systemOrange
                for range in input.search.matches {
                    guard let clamped = Self.clamp(range, maxLength: totalLength) else { continue }
                    storage.addAttribute(.backgroundColor, value: matchColor, range: clamped)
                }
                for range in input.search.active {
                    guard let clamped = Self.clamp(range, maxLength: totalLength) else { continue }
                    storage.addAttributes(
                        [.backgroundColor: activeColor, .foregroundColor: UIColor.black],
                        range: clamped
                    )
                }
            }

            // 12. Rendered tables: the grid overlay covers hidden source lines whose
            //     heights add up to the grid's measured height.
            for table in formatting.tables where !table.active {
                guard let range = Self.clampedRange(start: table.start, end: table.end, maxLength: totalLength) else {
                    continue
                }
                hiddenRanges.append(range)
                let lines = Self.paragraphRanges(in: range, text: text)
                let total = table.renderedHeight > 0
                    ? CGFloat(table.renderedHeight)
                    : max(36, CGFloat(max(1, lines.count - 1)) * Self.fallbackTableRowHeight + 6)
                Self.distribute(height: total, over: lines, storage: storage)
            }

            // 13. Media, display math, and rules: inactive blocks replace their
            //     hidden source line with the preview; revealed ones keep the source and
            //     add the preview below it.
            for media in formatting.media {
                guard let range = Self.clampedRange(start: media.start, end: max(media.end, media.start + 1), maxLength: totalLength) else {
                    continue
                }
                let lines = Self.paragraphRanges(in: range, text: text)
                guard let firstLine = lines.first, let lastLine = lines.last else { continue }
                if media.active {
                    if media.topMargin > 0 {
                        storage.addAttribute(.happyNotesLineTopInset, value: CGFloat(media.topMargin), range: firstLine)
                    }
                    if media.bottomMargin > 0 {
                        storage.addAttribute(.happyNotesLineBottomInset, value: CGFloat(media.bottomMargin), range: lastLine)
                    }
                } else if media.reservedHeight > 0 {
                    hiddenRanges.append(range)
                    let total = CGFloat(media.topMargin + media.reservedHeight + media.bottomMargin)
                    storage.addAttributes(
                        [
                            .happyNotesLineHeight: total,
                            .paragraphStyle: Self.zeroSpacingParagraphStyle(),
                        ],
                        range: firstLine
                    )
                    for line in lines.dropFirst() {
                        storage.addAttributes(
                            [
                                .happyNotesLineHeight: CGFloat(0),
                                .paragraphStyle: Self.zeroSpacingParagraphStyle(),
                            ],
                            range: line
                        )
                    }
                }
            }

            // 14. Collapsed heading sections take no vertical space.
            for range in Self.clampedRanges(pairs: formatting.collapsedRanges, maxLength: totalLength) {
                for line in Self.paragraphRanges(in: range, text: text) where line.location >= range.location {
                    storage.addAttributes(
                        [
                            .happyNotesLineHeight: CGFloat(0),
                            .paragraphStyle: Self.zeroSpacingParagraphStyle(),
                        ],
                        range: line
                    )
                }
            }

            // 15. Hidden syntax & collapsed ranges (collapsed to 0pt .null glyphs by layoutManagerDelegate).
            for range in hiddenRanges {
                storage.addAttributes(
                    [
                        .happyNotesHiddenSyntax: true,
                        .foregroundColor: UIColor.clear,
                        .backgroundColor: UIColor.clear,
                        .underlineStyle: 0,
                        .strikethroughStyle: 0,
                    ],
                    range: range
                )
            }

            // 16. Inline formulas: the first source character stands in for the
            //     typeset formula's advance; the rest of the source is hidden.
            for math in formatting.inlineMath {
                guard let range = Self.clampedRange(start: math.start, end: math.end, maxLength: totalLength),
                      range.length > 0
                else {
                    continue
                }
                let anchor = NSRange(location: range.location, length: 1)
                let rest = NSRange(location: range.location + 1, length: range.length - 1)
                let font = (storage.attribute(.font, at: anchor.location, effectiveRange: nil) as? UIFont) ?? bodyFont
                let glyphAdvance = (text.substring(with: anchor) as NSString).size(withAttributes: [.font: font]).width
                storage.removeAttribute(.happyNotesHiddenSyntax, range: anchor)
                storage.addAttributes(
                    [
                        .foregroundColor: UIColor.clear,
                        .backgroundColor: UIColor.clear,
                        .kern: CGFloat(math.width) - glyphAdvance,
                        .happyNotesInlineMath: NSValue(cgSize: CGSize(width: math.ascent, height: math.descent)),
                    ],
                    range: anchor
                )
                if rest.length > 0 {
                    storage.addAttributes(
                        [
                            .happyNotesHiddenSyntax: true,
                            .foregroundColor: UIColor.clear,
                            .backgroundColor: UIColor.clear,
                        ],
                        range: rest
                    )
                    hiddenRanges.append(rest)
                }
            }

            // 17. Horizontal rules.
            for decoration in formatting.readingDecorations where decoration.kind == "rule" {
                guard let range = Self.clampedRange(start: decoration.start, end: max(decoration.end, decoration.start + 1), maxLength: totalLength) else {
                    continue
                }
                decorations.append(.init(kind: .rule, range: range))
            }
        }

        if let markdownLayoutManager = layoutManager as? MarkdownLayoutManager {
            markdownLayoutManager.codeCards = codeCards
            markdownLayoutManager.decorations = decorations
            markdownLayoutManager.cardColor = UIColor.secondarySystemBackground.resolvedColor(with: traitCollection)
            markdownLayoutManager.cardBorderColor = UIColor.separator.resolvedColor(with: traitCollection)
            markdownLayoutManager.quoteBarColor = UIColor.tertiaryLabel.resolvedColor(with: traitCollection)
            markdownLayoutManager.ruleColor = UIColor.separator.resolvedColor(with: traitCollection)
        }

        // Force TextKit 1 glyph regeneration for any ranges whose hidden state changed.
        let newHiddenRanges = hiddenRanges
        if newHiddenRanges != previousHiddenRanges {
            let invalidated = Self.affectedCharacterRanges(
                old: previousHiddenRanges,
                new: newHiddenRanges,
                maxLength: totalLength
            )
            for range in invalidated {
                layoutManager.invalidateGlyphs(forCharacterRange: range, changeInLength: 0, actualCharacterRange: nil)
                layoutManager.invalidateLayout(forCharacterRange: range, actualCharacterRange: nil)
            }
            previousHiddenRanges = newHiddenRanges
        }
    }

    func resetCache() {
        previousHiddenRanges = []
    }

    static func hexString(for color: UIColor, traitCollection: UITraitCollection) -> String {
        let resolved = color.resolvedColor(with: traitCollection)
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        if resolved.getRed(&r, green: &g, blue: &b, alpha: &a) {
            return String(
                format: "#%02X%02X%02X",
                Int(round(max(0, min(1, r)) * 255)),
                Int(round(max(0, min(1, g)) * 255)),
                Int(round(max(0, min(1, b)) * 255))
            )
        }
        return "#007AFF"
    }

    /// Desktop's semantic syntax palette (`syntaxStyle` in `editor_document.cpp`),
    /// keyed by `SyntaxHighlightSpanDto.kind`.
    static func syntaxColor(kind: UInt8, isDark: Bool) -> UIColor? {
        func rgb(_ value: UInt32) -> UIColor {
            UIColor(
                red: CGFloat((value >> 16) & 0xFF) / 255,
                green: CGFloat((value >> 8) & 0xFF) / 255,
                blue: CGFloat(value & 0xFF) / 255,
                alpha: 1
            )
        }
        switch kind {
        case 1: return rgb(isDark ? 0xC678DD : 0xA626A4) // Keyword
        case 2: return rgb(isDark ? 0x56B6C2 : 0x0B7285) // Type
        case 3: return rgb(isDark ? 0x98C379 : 0x2A7E3B) // String
        case 4: return rgb(isDark ? 0xD19A66 : 0xB75301) // Number
        case 5: return rgb(isDark ? 0x7F848E : 0x6E7781) // Comment
        case 6: return rgb(isDark ? 0x61AFEF : 0x2857A4) // Function
        case 7: return rgb(isDark ? 0xE06C75 : 0x953800) // Property
        case 8: return rgb(isDark ? 0x56B6C2 : 0x0184BC) // Operator
        case 9: return rgb(isDark ? 0xE5C07B : 0x8A4B08) // Macro / attribute
        case 10: return rgb(isDark ? 0xD19A66 : 0x0550AE) // Constant
        case 11: return rgb(isDark ? 0xE06C75 : 0xC83737) // Tag
        case 12: return rgb(isDark ? 0x73C991 : 0x1A7F37) // Diff added
        case 13: return rgb(isDark ? 0xF48771 : 0xCF222E) // Diff removed
        default: return nil
        }
    }

    // MARK: - Helpers

    private static func applySyntaxStyle(
        kind: UInt8,
        isDark: Bool,
        markerColor: UIColor,
        range: NSRange,
        storage: NSMutableAttributedString,
        font: UIFont
    ) {
        if kind == 14 {
            storage.addAttribute(.foregroundColor, value: markerColor, range: range)
            return
        }
        guard let color = syntaxColor(kind: kind, isDark: isDark) else { return }
        storage.addAttribute(.foregroundColor, value: color, range: range)
        if kind == 5, let italic = font.fontDescriptor.withSymbolicTraits(.traitItalic) {
            storage.addAttribute(.font, value: UIFont(descriptor: italic, size: font.pointSize), range: range)
        }
    }

    private static func defaultParagraphStyle() -> NSMutableParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 5
        style.paragraphSpacing = 4
        return style
    }

    private static func zeroSpacingParagraphStyle() -> NSMutableParagraphStyle {
        NSMutableParagraphStyle()
    }

    /// Splits `height` across `lines` so their line fragments add up exactly
    /// (the same integer distribution desktop uses for table rows).
    private static func distribute(height: CGFloat, over lines: [NSRange], storage: NSMutableAttributedString) {
        guard !lines.isEmpty else { return }
        let total = max(1, Int(height.rounded()))
        let count = lines.count
        for (index, line) in lines.enumerated() {
            let y0 = (index * total) / count
            let y1 = ((index + 1) * total) / count
            storage.addAttributes(
                [
                    .happyNotesLineHeight: CGFloat(max(0, y1 - y0)),
                    .paragraphStyle: zeroSpacingParagraphStyle(),
                ],
                range: line
            )
        }
    }

    /// Paragraph (source line) ranges overlapping `range`, including their line breaks.
    static func paragraphRanges(in range: NSRange, text: NSString) -> [NSRange] {
        var lines: [NSRange] = []
        var location = range.location
        let end = max(range.location, NSMaxRange(range))
        repeat {
            let line = text.paragraphRange(for: NSRange(location: min(location, text.length), length: 0))
            if line.length == 0 {
                if lines.isEmpty { lines.append(line) }
                break
            }
            lines.append(line)
            location = NSMaxRange(line)
        } while location < end && location < text.length
        return lines
    }

    private static func lineRange(containing range: NSRange, in text: NSString) -> NSRange {
        text.paragraphRange(for: NSRange(location: range.location, length: 0))
    }

    private static func headingFont(level: UInt8, bodyFont: UIFont) -> UIFont {
        let base = bodyFont.pointSize
        let scale: CGFloat
        let weight: UIFont.Weight
        switch level {
        case 1:
            scale = 1.65
            weight = .bold
        case 2:
            scale = 1.40
            weight = .bold
        case 3:
            scale = 1.22
            weight = .semibold
        case 4:
            scale = 1.10
            weight = .semibold
        case 5:
            scale = 1.02
            weight = .semibold
        default:
            scale = 0.96
            weight = .semibold
        }
        return .systemFont(ofSize: round(base * scale), weight: weight)
    }

    private static func addSymbolicTrait(
        _ trait: UIFontDescriptor.SymbolicTraits,
        in range: NSRange,
        storage: NSMutableAttributedString,
        fallbackFont: UIFont
    ) {
        storage.enumerateAttribute(.font, in: range, options: []) { value, subRange, _ in
            let current = (value as? UIFont) ?? fallbackFont
            var traits = current.fontDescriptor.symbolicTraits
            traits.insert(trait)
            if let descriptor = current.fontDescriptor.withSymbolicTraits(traits) {
                storage.addAttribute(
                    .font,
                    value: UIFont(descriptor: descriptor, size: current.pointSize),
                    range: subRange
                )
            }
        }
    }

    static func clamp(_ range: NSRange, maxLength: Int) -> NSRange? {
        clampedRange(start: Int32(range.location), end: Int32(NSMaxRange(range)), maxLength: maxLength)
    }

    static func clampedRange(start: Int32, end: Int32, maxLength: Int) -> NSRange? {
        let s = max(0, min(Int(start), maxLength))
        let e = max(0, min(Int(end), maxLength))
        guard e > s else { return nil }
        return NSRange(location: s, length: e - s)
    }

    static func clampedRanges(pairs: [Int32], maxLength: Int) -> [NSRange] {
        var out: [NSRange] = []
        out.reserveCapacity(pairs.count / 2)
        var i = 0
        while i + 1 < pairs.count {
            if let range = clampedRange(start: pairs[i], end: pairs[i + 1], maxLength: maxLength) {
                out.append(range)
            }
            i += 2
        }
        return out
    }

    private static func affectedCharacterRanges(
        old: [NSRange],
        new: [NSRange],
        maxLength: Int
    ) -> [NSRange] {
        let oldSet = Set(old)
        let newSet = Set(new)
        let diff = oldSet.symmetricDifference(newSet)
        return diff.compactMap { range in
            let start = max(0, min(range.location, maxLength))
            let end = max(0, min(range.location + range.length, maxLength))
            guard end > start else { return nil }
            return NSRange(location: start, length: end - start)
        }
    }
}
