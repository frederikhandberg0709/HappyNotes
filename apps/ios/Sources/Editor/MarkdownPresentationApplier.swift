import UIKit

/// Translates `EditorPresentationDto` / `MarkdownFormattingDto` from Rust into
/// UIKit `NSAttributedString` attributes on `MarkdownTextStorage` and triggers
/// targeted TextKit 1 glyph invalidation whenever hidden ranges change.
@MainActor
final class MarkdownPresentationApplier {
    private var previousHiddenRanges: [NSRange] = []

    func baseAttributes(traitCollection: UITraitCollection) -> [NSAttributedString.Key: Any] {
        let bodyFont = UIFont.preferredFont(forTextStyle: .body, compatibleWith: traitCollection)
        return [
            .font: bodyFont,
            .foregroundColor: UIColor.label,
            .paragraphStyle: Self.defaultParagraphStyle(),
        ]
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
        let totalLength = textStorage.length
        let newHiddenRanges = Self.clampedRanges(
            pairs: formatting.hidden + formatting.collapsedRanges,
            maxLength: totalLength
        )

        guard totalLength > 0 else {
            previousHiddenRanges = []
            return
        }

        let bodyFont = UIFont.preferredFont(forTextStyle: .body, compatibleWith: traitCollection)
        let codeFont = UIFont.monospacedSystemFont(
            ofSize: max(12, bodyFont.pointSize * 0.90),
            weight: .regular
        )
        let isDark = traitCollection.userInterfaceStyle == .dark
        let highlightBackground = UIColor.systemYellow.withAlphaComponent(isDark ? 0.30 : 0.35)
        let codeBackground = UIColor.secondarySystemFill
        let resolvedLinkColor = linkColor.resolvedColor(with: traitCollection)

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
                guard let range = Self.clampedRange(
                    start: heading.start,
                    end: heading.end,
                    maxLength: totalLength
                ) else {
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
                guard let range = Self.clampedRange(
                    start: listBlock.start,
                    end: listBlock.end,
                    maxLength: totalLength
                ) else {
                    continue
                }
                let style = Self.defaultParagraphStyle()
                let indent = max(CGFloat(listBlock.leftMargin), 28)
                style.firstLineHeadIndent = indent
                style.headIndent = indent
                storage.addAttribute(.paragraphStyle, value: style, range: range)
            }

            // 4. Code blocks and inline code.
            for block in formatting.codeBlocks {
                guard let range = Self.clampedRange(
                    start: block.start,
                    end: block.end,
                    maxLength: totalLength
                ) else {
                    continue
                }
                storage.addAttributes(
                    [
                        .font: codeFont,
                        .backgroundColor: codeBackground,
                    ],
                    range: range
                )
            }
            for range in Self.clampedRanges(pairs: formatting.inlineCode, maxLength: totalLength) {
                storage.addAttributes(
                    [
                        .font: codeFont,
                        .backgroundColor: codeBackground,
                    ],
                    range: range
                )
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

            // 8. Links and broken note links.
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
                        .foregroundColor: UIColor.systemRed,
                        .underlineStyle: NSUnderlineStyle.single.rawValue,
                        .underlineColor: UIColor.systemRed.withAlphaComponent(0.55),
                    ],
                    range: range
                )
            }

            // 9. Revealed syntax markers (muted so document text stays primary).
            for range in Self.clampedRanges(pairs: formatting.revealed, maxLength: totalLength) {
                storage.addAttribute(.foregroundColor, value: UIColor.tertiaryLabel, range: range)
            }

            // 10. Hidden syntax & collapsed ranges (collapsed to 0pt .null glyphs by layoutManagerDelegate).
            for range in newHiddenRanges {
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
        }

        // Force TextKit 1 glyph regeneration for any ranges whose hidden state changed.
        if newHiddenRanges != previousHiddenRanges {
            let invalidated = Self.affectedCharacterRanges(
                old: previousHiddenRanges,
                new: newHiddenRanges,
                maxLength: totalLength
            )
            for range in invalidated {
                layoutManager.invalidateGlyphs(
                    forCharacterRange: range,
                    changeInLength: 0,
                    actualCharacterRange: nil
                )
                layoutManager.invalidateLayout(
                    forCharacterRange: range,
                    actualCharacterRange: nil
                )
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

    // MARK: - Helpers

    private static func defaultParagraphStyle() -> NSMutableParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 5
        style.paragraphSpacing = 4
        return style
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
