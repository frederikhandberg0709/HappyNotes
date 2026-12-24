import UIKit
import XCTest
@testable import HappyNotes

/// Milestone 4 (rich blocks): tables, code blocks, math, media, pickers, collapse,
/// and Document Search, exercised through the real editor and `NoteSession`.
@MainActor
final class RichBlocksEditorTests: XCTestCase {
    private var tempDir: URL!
    private var hostWindow: UIWindow?

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("HappyNotesRichBlocks-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        hostWindow?.isHidden = true
        hostWindow = nil
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        try super.tearDownWithError()
    }

    // MARK: - Tables

    func testRenderedTableReservesItsMeasuredHeightAndHidesSource() async throws {
        let source = "Intro\n\n| A | B |\n| --- | --- |\n| 1 | 2 |\n| 3 | 4 |\n\nAfter"
        let (editor, _) = try await makeEditor(contents: source)
        settle(editor)

        let table = try XCTUnwrap(editor.overlayLayer.tables.first)
        let tableView = try XCTUnwrap(editor.overlayLayer.tableViews[table.key])
        XCTAssertGreaterThan(tableView.measuredHeight, 100)

        // Every table source character is hidden behind the grid.
        XCTAssertEqual(editor.textStorage.attribute(.happyNotesHiddenSyntax, at: Int(table.start) + 2, effectiveRange: nil) as? Bool, true)

        // Text after the table starts below the grid, not under it.
        let afterIndex = (source as NSString).range(of: "After").location
        let afterRect = lineRect(editor, at: afterIndex)
        let tableTop = lineRect(editor, at: Int(table.start)).minY
        XCTAssertGreaterThanOrEqual(afterRect.minY - tableTop, tableView.measuredHeight - 1)
    }

    func testEditingATableCellRoundTripsAndUndoesAsOneStep() async throws {
        let source = "| A | B |\n| --- | --- |\n| 1 | 2 |\n"
        let (editor, session) = try await makeEditor(contents: source)
        settle(editor)
        let tableView = try XCTUnwrap(editor.overlayLayer.tableViews.values.first)

        editor.renderedTable(tableView, didTapCellAtRow: 1, column: 1)
        editor.renderedTable(tableView, didEditCellAtRow: 1, column: 1, text: "two")
        editor.renderedTable(tableView, didEditCellAtRow: 1, column: 1, text: "two | pipes")
        XCTAssertTrue(try session.source().contains(#"two \| pipes"#))
        XCTAssertEqual(editor.textStorage.string, try session.source())

        editor.endTableEditing(commitUndo: true)
        XCTAssertTrue(editor.textView.undoManager?.canUndo == true)
        editor.textView.undoManager?.undo()
        XCTAssertEqual(try session.source(), source)
        XCTAssertEqual(editor.textStorage.string, source)
    }

    func testTableActionsAndAppendRowEnterTheNewCell() async throws {
        let source = "| A | B |\n| --- | --- |\n| 1 | 2 |\n"
        let (editor, session) = try await makeEditor(contents: source)
        settle(editor)
        let tableView = try XCTUnwrap(editor.overlayLayer.tableViews.values.first)

        editor.renderedTable(tableView, perform: .addColumnRight, row: 1, column: 1)
        XCTAssertEqual(editor.overlayLayer.tables.first?.columns, 3)

        editor.renderedTable(tableView, didTapCellAtRow: 1, column: 2)
        editor.renderedTable(tableView, navigate: .nextCell, fromRow: 1, column: 2)
        XCTAssertEqual(editor.overlayLayer.tables.first?.rowCount, 3)
        XCTAssertEqual(editor.textStorage.string, try session.source())
    }

    // MARK: - Code blocks, math, collapse

    func testCodeBlockFencesHideAndReserveHeaderAndSyntaxColors() async throws {
        let source = "Text\n\n```rust\nlet x = 1;\n```\n\nEnd"
        let (editor, _) = try await makeEditor(contents: source)
        editor.textView.selectedRange = NSRange(location: 0, length: 0)
        editor.refreshPresentation()

        let opening = (source as NSString).range(of: "```rust")
        XCTAssertEqual(editor.textStorage.attribute(.happyNotesHiddenSyntax, at: opening.location, effectiveRange: nil) as? Bool, true)
        XCTAssertEqual(
            editor.textStorage.attribute(.happyNotesLineHeight, at: opening.location, effectiveRange: nil) as? CGFloat,
            MarkdownPresentationApplier.codeHeaderHeight
        )
        let keyword = (source as NSString).range(of: "let")
        let color = editor.textStorage.attribute(.foregroundColor, at: keyword.location, effectiveRange: nil) as? UIColor
        XCTAssertNotNil(color)
        XCTAssertNotEqual(color, UIColor.label)
        XCTAssertEqual(editor.layoutManager.codeCards.count, 1)
        // The hidden opening fence is exactly the header bar, on its own line.
        editor.layoutManager.ensureLayout(for: editor.textContainer)
        let fenceRect = lineRect(editor, at: opening.location)
        let codeRect = lineRect(editor, at: keyword.location)
        XCTAssertEqual(fenceRect.height, MarkdownPresentationApplier.codeHeaderHeight, accuracy: 0.5)
        XCTAssertEqual(codeRect.minY, fenceRect.maxY, accuracy: 0.5)
    }

    func testCollapsedSectionTakesNoVerticalSpace() async throws {
        let source = "# One\nhidden body\nmore body\n# Two\nvisible"
        let (editor, session) = try await makeEditor(contents: source)
        settle(editor)
        _ = try session.toggleHeadingCollapse(headingIndex: 0, selectionStart: 0, selectionEnd: 0)
        editor.textView.selectedRange = NSRange(location: (source as NSString).range(of: "visible").location, length: 0)
        settle(editor)

        let one = lineRect(editor, at: 0)
        let two = lineRect(editor, at: (source as NSString).range(of: "# Two").location)
        XCTAssertLessThan(two.minY - one.maxY, 30, "collapsed lines must not leave a gap")
    }

    func testBlockquotesHideMarkersAndIndentBesideTheirBars() async throws {
        let source = "Mission Statement:\n> **Our mission** is [here](https://example.com)\n> > nested\n\nAfter"
        let text = source as NSString
        let (editor, _) = try await makeEditor(contents: source)
        editor.textView.selectedRange = NSRange(location: 0, length: 0)
        settle(editor)

        let quote = text.range(of: "> **Our").location
        let nested = text.range(of: "> > nested").location
        let storage = editor.textStorage
        func attribute(_ key: NSAttributedString.Key, at index: Int) -> Any? {
            storage.attribute(key, at: index, effectiveRange: nil)
        }
        func headIndent(at index: Int) -> CGFloat? {
            (attribute(.paragraphStyle, at: index) as? NSParagraphStyle)?.headIndent
        }

        for marker in [quote, nested, nested + 2] {
            XCTAssertEqual(attribute(.happyNotesHiddenSyntax, at: marker) as? Bool, true)
        }
        XCTAssertEqual(headIndent(at: quote), MarkdownLayoutManager.quoteIndent)
        XCTAssertEqual(headIndent(at: nested), MarkdownLayoutManager.quoteIndent * 2)
        XCTAssertEqual(headIndent(at: text.range(of: "After").location), 0)
        XCTAssertEqual(editor.layoutManager.decorations.map(\.kind), [.quote, .quote])
        XCTAssertEqual(editor.layoutManager.decorations.map(\.depth), [0, 1])
        // Quoted text isn't faded.
        XCTAssertEqual(attribute(.foregroundColor, at: text.range(of: "mission**").location) as? UIColor, .label)

        // The caret reveals the markers of its own line while the editor has focus.
        XCTAssertTrue(editor.textView.becomeFirstResponder())
        editor.textView.selectedRange = NSRange(location: nested + 5, length: 0)
        settle(editor)
        XCTAssertNil(attribute(.happyNotesHiddenSyntax, at: nested))
        XCTAssertEqual(attribute(.happyNotesHiddenSyntax, at: quote) as? Bool, true)
        XCTAssertEqual(editor.layoutManager.decorations.count, 2)
    }

    func testInlineMathReservesTheFormulaWidth() async throws {
        let source = "A $x^2 + y^2$ B"
        let (editor, _) = try await makeEditor(contents: source)
        editor.textView.selectedRange = NSRange(location: 0, length: 0)
        settle(editor)
        let presentation = try XCTUnwrap(editor.lastPresentation)
        let math = try XCTUnwrap(presentation.formatting.inlineMath.first)
        let startX = editor.layoutManager.location(forGlyphAt: editor.layoutManager.glyphIndexForCharacter(at: Int(math.start))).x
        let endX = editor.layoutManager.location(forGlyphAt: editor.layoutManager.glyphIndexForCharacter(at: Int(math.end))).x
        XCTAssertEqual(endX - startX, CGFloat(math.width), accuracy: 1.0)
    }

    func testMathSVGRendererParsesLeafMathOutput() async throws {
        let (editor, _) = try await makeEditor(contents: "$$\\frac{1}{2}$$")
        settle(editor)
        let formula = try XCTUnwrap(editor.lastPresentation?.math.first)
        let document = try XCTUnwrap(MathSVGRenderer.parse(formula.svg))
        XCTAssertGreaterThan(document.viewBox.width, 0)
        XCTAssertFalse(document.elements.isEmpty)
        XCTAssertNotNil(MathSVGRenderer.image(svg: formula.svg, size: CGSize(width: formula.width, height: formula.height), scale: 2))
    }

    // MARK: - Pickers & search

    func testSlashCommandPickerAppliesRustCommand() async throws {
        let (editor, session) = try await makeEditor(contents: "")
        editor.textView.becomeFirstResponder()
        editor.textView.selectedRange = NSRange(location: 0, length: 0)
        type("/", into: editor)
        XCTAssertEqual(editor.suggestionKind, .slash)
        type("h2", into: editor)
        XCTAssertEqual(editor.suggestionKind, .slash)

        let accepted = editor.textView(editor.textView, shouldChangeTextIn: NSRange(location: 3, length: 0), replacementText: "\n")
        XCTAssertFalse(accepted)
        XCTAssertEqual(try session.source(), "## ")
        XCTAssertNil(editor.suggestionKind)
    }

    func testSuggestionRulesMatchDesktop() {
        let text = "Hello [[Road" as NSString
        XCTAssertEqual(EditorSuggestionRules.noteLinkTrigger(in: "x [[" as NSString, caret: 4), 2)
        XCTAssertNil(EditorSuggestionRules.noteLinkTrigger(in: "x[[" as NSString, caret: 3))
        XCTAssertEqual(EditorSuggestionRules.noteLinkQuery(in: text, trigger: 6, selection: NSRange(location: 12, length: 0)), "Road")
        XCTAssertNil(EditorSuggestionRules.noteLinkQuery(in: "[[a]" as NSString, trigger: 0, selection: NSRange(location: 4, length: 0)))
        XCTAssertTrue(EditorSuggestionRules.startsSlashCommand(in: "a " as NSString, insertionLocation: 2))
        XCTAssertFalse(EditorSuggestionRules.startsSlashCommand(in: "a" as NSString, insertionLocation: 1))
        XCTAssertNil(EditorSuggestionRules.slashQuery(in: "/a/b" as NSString, trigger: 0, selection: NSRange(location: 4, length: 0)))
        XCTAssertEqual(SlashCommand.filtered(by: "todo").map(\.id), ["task"])
    }

    func testDocumentSearchReplaceSyncsTextStorage() async throws {
        let source = "alpha beta alpha"
        let (editor, session) = try await makeEditor(contents: source)
        let find = NoteFindSession(host: editor)
        let options = UITextSearchOptions()
        find.performSearch(query: "alpha", options: options)
        XCTAssertEqual(find.resultCount, 2)
        find.replaceAll(searchQuery: "alpha", replacementString: "gamma", options: options)
        XCTAssertEqual(try session.source(), "gamma beta gamma")
        XCTAssertEqual(editor.textStorage.string, "gamma beta gamma")
        editor.textView.undoManager?.undo()
        XCTAssertEqual(try session.source(), source)
    }

    func testTableCellHTMLRendererHandlesRustSubset() {
        let html = #"<b>Bold</b> <a href="https://x.dev" style="color: #4275d6;">link</a><br/><code style="background-color: rgba(128, 128, 128, 0.16);">a&lt;b</code>"#
        let text = TableCellHTMLRenderer.attributedString(
            html: html,
            font: .systemFont(ofSize: 15),
            codeFont: .monospacedSystemFont(ofSize: 14, weight: .regular)
        )
        XCTAssertEqual(text.string, "Bold link\na<b")
        let bold = text.attribute(.font, at: 0, effectiveRange: nil) as? UIFont
        XCTAssertTrue(bold?.fontDescriptor.symbolicTraits.contains(.traitBold) == true)
        XCTAssertEqual(text.attribute(TableCellHTMLRenderer.linkKey, at: 5, effectiveRange: nil) as? String, "https://x.dev")
    }

    func testChangedRangeFindsMinimalDifference() {
        let diff = NoteEditorViewController.changedRange(from: "abcXYZdef", to: "abc12def")
        XCTAssertEqual(diff.old, NSRange(location: 3, length: 3))
        XCTAssertEqual(diff.new, NSRange(location: 3, length: 2))
    }

    // MARK: - Helpers

    /// Simulates keyboard typing: delegate check, text input, change callback.
    private func type(_ text: String, into editor: NoteEditorViewController) {
        let selection = editor.textView.selectedRange
        guard editor.textView(editor.textView, shouldChangeTextIn: selection, replacementText: text) else { return }
        editor.textStorage.replaceCharacters(in: selection, with: text)
        editor.textView.selectedRange = NSRange(location: selection.location + (text as NSString).length, length: 0)
        editor.textViewDidChange(editor.textView)
    }

    private func settle(_ editor: NoteEditorViewController) {
        // Overlays report measured heights asynchronously; let them round-trip through Rust.
        for _ in 0..<4 {
            editor.refreshPresentation()
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        editor.layoutManager.ensureLayout(for: editor.textContainer)
    }

    private func lineRect(_ editor: NoteEditorViewController, at index: Int) -> CGRect {
        let glyph = editor.layoutManager.glyphIndexForCharacter(at: index)
        return editor.layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
    }

    private func makeEditor(contents: String) async throws -> (NoteEditorViewController, NoteSession) {
        let dataDir = tempDir.appendingPathComponent("AppData-\(UUID().uuidString)", isDirectory: true)
        let spacesParent = tempDir.appendingPathComponent("Spaces-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: spacesParent, withIntermediateDirectories: true)
        let store = NotesStore(
            dataDirectory: dataDir,
            httpFetcher: URLSessionHttpFetcher(),
            trashProvider: FileManagerTrashProvider(),
            notificationCenter: NotificationCenter()
        )
        let space = try await store.createSpace(inParent: spacesParent, name: "RichSpace")
        let noteURL = URL(fileURLWithPath: space.path).appendingPathComponent("Rich.md")
        try Data(contents.utf8).write(to: noteURL, options: .atomic)
        let session = try await store.openNoteSession(path: noteURL.path)

        let editor = NoteEditorViewController(store: store, notePath: noteURL.path, spaceRootPath: space.path)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = editor
        window.makeKeyAndVisible()
        hostWindow = window
        editor.loadViewIfNeeded()
        editor.view.frame = window.bounds
        editor.view.layoutIfNeeded()
        editor.attachSession(session)
        editor.view.layoutIfNeeded()
        return (editor, session)
    }
}
