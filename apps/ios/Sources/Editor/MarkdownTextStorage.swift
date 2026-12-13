import UIKit

extension NSAttributedString.Key {
    /// Marks a UTF-16 range whose Markdown syntax characters should collapse to
    /// zero-width `.null` glyphs in TextKit 1 while keeping UTF-16 indices 1:1
    /// with the underlying Markdown source in Rust (`NoteSession`).
    static let happyNotesHiddenSyntax = NSAttributedString.Key("HappyNotesHiddenSyntax")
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

        for i in 0..<count {
            let charIndex = charIndexes[i]
            if charIndex < storageLength,
               (textStorage.attribute(.happyNotesHiddenSyntax, at: charIndex, effectiveRange: nil) as? Bool) == true
            {
                modifiedGlyphs[i] = CGGlyph(kCGFontIndexInvalid)
                modifiedProps[i] = .null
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

        if (textStorage.attribute(.happyNotesHiddenSyntax, at: charIndex, effectiveRange: nil) as? Bool) == true {
            return .zeroAdvancement
        }
        return action
    }
}
