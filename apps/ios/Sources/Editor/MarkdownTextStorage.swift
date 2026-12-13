import UIKit

extension NSAttributedString.Key {
    /// Marks a UTF-16 range whose Markdown syntax characters should collapse to
    /// zero-width `.null` glyphs in TextKit 1 while keeping UTF-16 indices 1:1
    /// with the underlying Markdown source in Rust (`NoteSession`).
    static let happyNotesHiddenSyntax = NSAttributedString.Key("HappyNotesHiddenSyntax")

    /// `CGFloat` exact height for every line fragment of the paragraph it covers.
    /// Used where a rendered block (table, media, display math, collapsed section,
    /// code fence) replaces hidden source lines, so the block's overlay gets the
    /// space Rust reserved for it (`TableBlockFormat.renderedHeight`,
    /// `MediaBlockFormat.reservedHeight`, `collapsedRanges`).
    static let happyNotesLineHeight = NSAttributedString.Key("HappyNotesLineHeight")

    /// `CGFloat` extra space above the first line fragment of a paragraph
    /// (code block header bar, media top margin).
    static let happyNotesLineTopInset = NSAttributedString.Key("HappyNotesLineTopInset")

    /// `CGFloat` extra space below the last line fragment of a paragraph
    /// (revealed media and math previews drawn under their source).
    static let happyNotesLineBottomInset = NSAttributedString.Key("HappyNotesLineBottomInset")

    /// `CGSize(width: ascent, height: descent)` of a typeset inline formula whose
    /// first source character stands in for the formula's advance.
    static let happyNotesInlineMath = NSAttributedString.Key("HappyNotesInlineMath")
}

/// TextKit 1 `NSTextStorage` backing store for the live Markdown editor.
///
/// The backing string is always the exact UTF-16 Markdown source owned by Rust's
/// `NoteSession`. All presentation transforms (bold, headings, links, revealed
/// vs. hidden syntax) are applied strictly as attributes so UTF-16 character
/// indices remain stable across every reveal/hide transition.
final class MarkdownTextStorage: NSTextStorage {
    private let backingStore = NSMutableAttributedString()

    /// Temporarily set to `true` when loading initial content or applying
    /// programmatic/Rust-returned edits that are already synchronized with Rust.
    var suppressEditCallbacks = false

    /// Invoked synchronously whenever `replaceCharacters(in:with:)` runs while
    /// `suppressEditCallbacks == false`.
    var onCharactersReplaced: ((NSRange, String) -> Void)?

    override var string: String {
        backingStore.string
    }

    override func attributes(
        at location: Int,
        effectiveRange range: NSRangePointer?
    ) -> [NSAttributedString.Key: Any] {
        backingStore.attributes(at: location, effectiveRange: range)
    }

    override func replaceCharacters(in range: NSRange, with str: String) {
        beginEditing()
        backingStore.replaceCharacters(in: range, with: str)
        let delta = (str as NSString).length - range.length
        edited(.editedCharacters, range: range, changeInLength: delta)
        endEditing()

        if !suppressEditCallbacks {
            onCharactersReplaced?(range, str)
        }
    }

    override func setAttributes(_ attrs: [NSAttributedString.Key: Any]?, range: NSRange) {
        beginEditing()
        backingStore.setAttributes(attrs, range: range)
        edited(.editedAttributes, range: range, changeInLength: 0)
        endEditing()
    }

    /// Replaces the entire buffer contents without firing `onCharactersReplaced`
    /// (used when opening or reloading a note from disk).
    func setPlainMarkdown(_ source: String, baseAttributes: [NSAttributedString.Key: Any]) {
        let wasSuppressed = suppressEditCallbacks
        suppressEditCallbacks = true
        defer { suppressEditCallbacks = wasSuppressed }

        let oldLength = backingStore.length
        let newLength = (source as NSString).length

        beginEditing()
        backingStore.setAttributedString(NSAttributedString(string: source, attributes: baseAttributes))
        edited(
            [.editedCharacters, .editedAttributes],
            range: NSRange(location: 0, length: oldLength),
            changeInLength: newLength - oldLength
        )
        endEditing()
    }

    /// Applies an edit returned by Rust without triggering `onCharactersReplaced`.
    func applyProgrammaticReplacement(in range: NSRange, with replacement: String) {
        let wasSuppressed = suppressEditCallbacks
        suppressEditCallbacks = true
        defer { suppressEditCallbacks = wasSuppressed }

        replaceCharacters(in: range, with: replacement)
    }

    /// Batches presentation attribute updates inside a single `beginEditing` /
    /// `endEditing` transaction without touching characters.
    func updatePresentationAttributes(_ update: (NSMutableAttributedString) -> Void) {
        let length = backingStore.length
        guard length > 0 else { return }

        beginEditing()
        update(backingStore)
        edited(.editedAttributes, range: NSRange(location: 0, length: length), changeInLength: 0)
        endEditing()
    }
}

/// TextKit 1 `NSLayoutManagerDelegate` that collapses `.happyNotesHiddenSyntax`
/// ranges to zero-width `.null` glyphs while keeping UTF-16 character indices
/// untouched for caret placement, hit-testing, and IME composition.
final class MarkdownLayoutManagerDelegate: NSObject, NSLayoutManagerDelegate {
    func layoutManager(
        _ layoutManager: NSLayoutManager,
        shouldGenerateGlyphs glyphs: UnsafePointer<CGGlyph>,
        properties props: UnsafePointer<NSLayoutManager.GlyphProperty>,
        characterIndexes charIndexes: UnsafePointer<Int>,
        font aFont: UIFont,
        forGlyphRange glyphRange: NSRange
    ) -> Int {
        guard let textStorage = layoutManager.textStorage else {
            return 0
        }

        let count = glyphRange.length
        guard count > 0 else { return 0 }

        let storageLength = textStorage.length
        var hasHiddenGlyph = false
        for i in 0..<count {
            let charIndex = charIndexes[i]
            if charIndex < storageLength,
               (textStorage.attribute(.happyNotesHiddenSyntax, at: charIndex, effectiveRange: nil) as? Bool) == true
            {
                hasHiddenGlyph = true
                break
            }
        }

        // Fast path: no hidden syntax in this batch.
        guard hasHiddenGlyph else {
            return 0
        }

        var modifiedGlyphs = Array(UnsafeBufferPointer(start: glyphs, count: count))
        var modifiedProps = Array(UnsafeBufferPointer(start: props, count: count))

        let text = textStorage.string as NSString
        for i in 0..<count {
            let charIndex = charIndexes[i]
            if charIndex < storageLength,
               (textStorage.attribute(.happyNotesHiddenSyntax, at: charIndex, effectiveRange: nil) as? Bool) == true,
               !Self.isLineBreak(text.character(at: charIndex))
            {
                modifiedGlyphs[i] = CGGlyph(kCGFontIndexInvalid)
                // A zero-advance control glyph (see `shouldUse action`) rather than
                // `.null`: the typesetter hangs `.null` glyphs that start a line onto
                // the previous line, which would merge hidden block lines upward.
                modifiedProps[i] = .controlCharacter
            }
        }

        modifiedGlyphs.withUnsafeBufferPointer { glyphBuffer in
            modifiedProps.withUnsafeBufferPointer { propBuffer in
                guard let glyphPtr = glyphBuffer.baseAddress,
                      let propPtr = propBuffer.baseAddress
                else {
                    return
                }
                layoutManager.setGlyphs(
                    glyphPtr,
                    properties: propPtr,
                    characterIndexes: charIndexes,
                    font: aFont,
                    forGlyphRange: glyphRange
                )
            }
        }

        return count
    }

    /// Applies block reservations (`.happyNotesLineHeight`), top/bottom insets, and
    /// inline-math line growth to TextKit 1 line fragments.
    func layoutManager(
        _ layoutManager: NSLayoutManager,
        shouldSetLineFragmentRect lineFragmentRect: UnsafeMutablePointer<CGRect>,
        lineFragmentUsedRect: UnsafeMutablePointer<CGRect>,
        baselineOffset: UnsafeMutablePointer<CGFloat>,
        in textContainer: NSTextContainer,
        forGlyphRange glyphRange: NSRange
    ) -> Bool {
        guard let storage = layoutManager.textStorage, storage.length > 0 else { return false }
        let charRange = layoutManager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)
        guard charRange.location < storage.length else { return false }

        let first = charRange.location
        if let height = storage.attribute(.happyNotesLineHeight, at: first, effectiveRange: nil) as? CGFloat {
            let h = max(0, height)
            lineFragmentRect.pointee.size.height = h
            lineFragmentUsedRect.pointee.size.height = h
            baselineOffset.pointee = min(baselineOffset.pointee, h)
            return true
        }

        var changed = false
        let text = storage.string as NSString
        let paragraph = text.paragraphRange(for: NSRange(location: first, length: 0))

        // Inline formulas can rise above / reach below the text line.
        var mathAscent: CGFloat = 0
        var mathDescent: CGFloat = 0
        let visibleRange = NSIntersectionRange(charRange, NSRange(location: 0, length: storage.length))
        storage.enumerateAttribute(.happyNotesInlineMath, in: visibleRange, options: []) { value, _, _ in
            if let metrics = (value as? NSValue)?.cgSizeValue {
                mathAscent = max(mathAscent, metrics.width)
                mathDescent = max(mathDescent, metrics.height)
            }
        }
        if mathAscent > 0 || mathDescent > 0 {
            let baseline = baselineOffset.pointee
            let used = lineFragmentUsedRect.pointee.height
            let growTop = max(0, ceil(mathAscent - baseline + 2))
            let currentDescent = max(0, used - baseline)
            let growBottom = max(0, ceil(mathDescent - currentDescent + 2))
            if growTop > 0 || growBottom > 0 {
                baselineOffset.pointee += growTop
                lineFragmentRect.pointee.size.height += growTop + growBottom
                lineFragmentUsedRect.pointee.size.height += growTop + growBottom
                changed = true
            }
        }

        if first == paragraph.location,
           let inset = storage.attribute(.happyNotesLineTopInset, at: first, effectiveRange: nil) as? CGFloat,
           inset > 0
        {
            baselineOffset.pointee += inset
            lineFragmentRect.pointee.size.height += inset
            lineFragmentUsedRect.pointee.origin.y += inset
            changed = true
        }

        let fragmentEnd = NSMaxRange(charRange)
        let paragraphContentEnd = Self.contentEnd(of: paragraph, in: text)
        if fragmentEnd >= paragraphContentEnd,
           let inset = storage.attribute(.happyNotesLineBottomInset, at: first, effectiveRange: nil) as? CGFloat,
           inset > 0
        {
            lineFragmentRect.pointee.size.height += inset
            changed = true
        }
        return changed
    }

    static func isLineBreak(_ character: unichar) -> Bool {
        character == 0x0A || character == 0x0D || character == 0x2028 || character == 0x2029
    }

    private static func contentEnd(of paragraph: NSRange, in text: NSString) -> Int {
        var end = NSMaxRange(paragraph)
        while end > paragraph.location {
            let ch = text.character(at: end - 1)
            if ch == 0x0A || ch == 0x0D || ch == 0x2028 || ch == 0x2029 {
                end -= 1
            } else {
                break
            }
        }
        return end
    }

    func layoutManager(
        _ layoutManager: NSLayoutManager,
        shouldUse action: NSLayoutManager.ControlCharacterAction,
        forControlCharacterAt charIndex: Int
    ) -> NSLayoutManager.ControlCharacterAction {
        guard let textStorage = layoutManager.textStorage,
              charIndex >= 0,
              charIndex < textStorage.length
        else {
            return action
        }

        // Hidden block sources (tables, media, collapsed sections) keep their line
        // breaks so every source line stays its own line fragment.
        if action.contains(.paragraphBreak) || action.contains(.lineBreak) {
            return action
        }
        if (textStorage.attribute(.happyNotesHiddenSyntax, at: charIndex, effectiveRange: nil) as? Bool) == true {
            return .zeroAdvancement
        }
        return action
    }
}
