import UIKit

/// TextKit 1 layout manager for the live Markdown editor.
///
/// Draws the block chrome that sits *behind* the text layer, so it never covers
/// the caret or selection: fenced code block cards, blockquote bars and
/// horizontal rules. Rust decides where these blocks are (`CodeBlockFormatDto`,
/// `ReadingDecorationDto`); this class only paints them.
final class MarkdownLayoutManager: NSLayoutManager {
    struct CodeCard: Equatable {
        /// UTF-16 range from the opening fence line start to the block end.
        var range: NSRange
        /// Extra space reserved above the opening line for the header bar.
        var headerHeight: CGFloat
    }

    struct Decoration: Equatable {
        enum Kind: Equatable {
            case quote
            case rule
        }

        var kind: Kind
        var range: NSRange
        /// Number of blockquotes around a `.quote`.
        var depth = 0
    }

    var codeCards: [CodeCard] = []
    var decorations: [Decoration] = []
    var cardColor: UIColor = .secondarySystemBackground
    var cardBorderColor: UIColor = .separator
    var quoteBarColor: UIColor = .tertiaryLabel
    var ruleColor: UIColor = .separator

    static let codeCardHorizontalInset: CGFloat = 0
    static let codeCardCornerRadius: CGFloat = 10
    /// Text indentation per level of quoting, which leaves room for the level's bar.
    static let quoteIndent: CGFloat = 14

    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: CGPoint) {
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
        guard let container = textContainers.first,
              let storage = textStorage,
              storage.length > 0,
              let context = UIGraphicsGetCurrentContext()
        else {
            return
        }
        let visibleChars = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)

        context.saveGState()
        defer { context.restoreGState() }

        for card in codeCards where NSIntersectionRange(card.range, visibleChars).length > 0
            || NSLocationInRange(visibleChars.location, card.range)
        {
            guard var rect = blockRect(for: card.range, in: container, storageLength: storage.length) else {
                continue
            }
            rect.origin.x = Self.codeCardHorizontalInset
            rect.size.width = container.size.width - Self.codeCardHorizontalInset * 2
            rect = rect.offsetBy(dx: origin.x, dy: origin.y)
            let path = UIBezierPath(roundedRect: rect, cornerRadius: Self.codeCardCornerRadius)
            cardColor.setFill()
            path.fill()
            cardBorderColor.setStroke()
            path.lineWidth = 1.0 / max(1, UIScreen.main.scale)
            path.stroke()
        }

        for decoration in decorations where NSIntersectionRange(decoration.range, visibleChars).length > 0
            || NSLocationInRange(visibleChars.location, decoration.range)
        {
            guard let rect = blockRect(for: decoration.range, in: container, storageLength: storage.length)?
                .offsetBy(dx: origin.x, dy: origin.y)
            else {
                continue
            }
            switch decoration.kind {
            case .quote:
                quoteBarColor.setFill()
                UIBezierPath(
                    roundedRect: CGRect(
                        x: rect.minX + CGFloat(decoration.depth) * Self.quoteIndent,
                        y: rect.minY + 2,
                        width: 3,
                        height: max(0, rect.height - 4)
                    ),
                    cornerRadius: 1.5
                ).fill()
            case .rule:
                ruleColor.setFill()
                let lineHeight = 1.0 / max(1, UIScreen.main.scale) * 2
                UIRectFill(CGRect(x: origin.x, y: rect.midY - lineHeight / 2, width: container.size.width, height: lineHeight))
            }
        }
    }

    /// Union of the line fragment rects covering `range`, in text container coordinates.
    func blockRect(for range: NSRange, in container: NSTextContainer, storageLength: Int) -> CGRect? {
        let start = max(0, min(range.location, storageLength - 1))
        let endChar = max(start, min(NSMaxRange(range) - 1, storageLength - 1))
        let firstGlyph = glyphIndexForCharacter(at: start)
        let lastGlyph = glyphIndexForCharacter(at: endChar)
        guard firstGlyph < numberOfGlyphs else { return nil }
        let firstRect = lineFragmentRect(forGlyphAt: firstGlyph, effectiveRange: nil)
        let lastRect = lineFragmentRect(forGlyphAt: min(lastGlyph, numberOfGlyphs - 1), effectiveRange: nil)
        guard !firstRect.isEmpty || !lastRect.isEmpty else { return nil }
        return CGRect(
            x: firstRect.minX,
            y: firstRect.minY,
            width: max(firstRect.width, lastRect.width),
            height: max(0, lastRect.maxY - firstRect.minY)
        )
    }
}
