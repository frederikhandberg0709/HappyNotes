import UIKit
import XCTest
@testable import HappyNotes

@MainActor
final class LiveMarkdownEditorTests: XCTestCase {
    private var tempDir: URL!
    private var hostWindow: UIWindow?

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("HappyNotesEditorTests-\(UUID().uuidString)", isDirectory: true)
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

    func testTextKit1HiddenSyntaxHasZeroGlyphWidthAndRevealsOnCaretEntry() async throws {
        let (store, noteURL, _) = try await makeWorkspaceWithNote(
            name: "Reveal.md",
            contents: "Hello **bold** world"
        )
        let session = try await store.openNoteSession(path: noteURL.path)
        let editor = makeMountedEditor(store: store, notePath: noteURL.path, session: session)

        // Caret at 0 (outside **bold**): delimiters [6, 8) and [12, 14) must be hidden with 0pt width.
        editor.textView.selectedRange = NSRange(location: 0, length: 0)
        editor.refreshPresentation()
        editor.layoutManager.ensureLayout(for: editor.textContainer)

        XCTAssertEqual(editor.textStorage.string, "Hello **bold** world")
        XCTAssertEqual(editor.textStorage.attribute(.happyNotesHiddenSyntax, at: 6, effectiveRange: nil) as? Bool, true)
        XCTAssertEqual(editor.textStorage.attribute(.happyNotesHiddenSyntax, at: 12, effectiveRange: nil) as? Bool, true)
        XCTAssertNil(editor.textStorage.attribute(.happyNotesHiddenSyntax, at: 8, effectiveRange: nil))

        let xAtOpenStar = editor.layoutManager.location(forGlyphAt: editor.layoutManager.glyphIndexForCharacter(at: 6)).x
        let xAtBold = editor.layoutManager.location(forGlyphAt: editor.layoutManager.glyphIndexForCharacter(at: 8)).x
        let xAtCloseStar = editor.layoutManager.location(forGlyphAt: editor.layoutManager.glyphIndexForCharacter(at: 12)).x
        let xAfterCloseStar = editor.layoutManager.location(forGlyphAt: editor.layoutManager.glyphIndexForCharacter(at: 14)).x

        XCTAssertEqual(xAtBold - xAtOpenStar, 0.0, accuracy: 0.01)
        XCTAssertGreaterThan(xAtCloseStar - xAtBold, 10.0)
        XCTAssertEqual(xAfterCloseStar - xAtCloseStar, 0.0, accuracy: 0.01)

        let boldFont = editor.textStorage.attribute(.font, at: 8, effectiveRange: nil) as? UIFont
        XCTAssertTrue(boldFont?.fontDescriptor.symbolicTraits.contains(.traitBold) == true)

        // Move caret inside "bold" -> ** delimiters become revealed with positive glyph width.
        // Syntax is revealed only while the editor has focus.
        XCTAssertTrue(editor.textView.becomeFirstResponder())
        editor.textView.selectedRange = NSRange(location: 9, length: 0)
        editor.refreshPresentation()
        editor.layoutManager.ensureLayout(for: editor.textContainer)

        XCTAssertNil(editor.textStorage.attribute(.happyNotesHiddenSyntax, at: 6, effectiveRange: nil))
        XCTAssertNil(editor.textStorage.attribute(.happyNotesHiddenSyntax, at: 12, effectiveRange: nil))

        let revealedOpenX = editor.layoutManager.location(forGlyphAt: editor.layoutManager.glyphIndexForCharacter(at: 6)).x
        let revealedBoldX = editor.layoutManager.location(forGlyphAt: editor.layoutManager.glyphIndexForCharacter(at: 8)).x
        let revealedCloseX = editor.layoutManager.location(forGlyphAt: editor.layoutManager.glyphIndexForCharacter(at: 12)).x
        let revealedAfterX = editor.layoutManager.location(forGlyphAt: editor.layoutManager.glyphIndexForCharacter(at: 14)).x

        XCTAssertGreaterThan(revealedBoldX - revealedOpenX, 8.0)
        XCTAssertGreaterThan(revealedAfterX - revealedCloseX, 8.0)

        // Move caret back outside -> ** collapses back to 0pt advance.
        editor.textView.selectedRange = NSRange(location: 0, length: 0)
        editor.refreshPresentation()
        editor.layoutManager.ensureLayout(for: editor.textContainer)

        let rehiddenOpenX = editor.layoutManager.location(forGlyphAt: editor.layoutManager.glyphIndexForCharacter(at: 6)).x
        let rehiddenBoldX = editor.layoutManager.location(forGlyphAt: editor.layoutManager.glyphIndexForCharacter(at: 8)).x
        let rehiddenCloseX = editor.layoutManager.location(forGlyphAt: editor.layoutManager.glyphIndexForCharacter(at: 12)).x
        let rehiddenAfterX = editor.layoutManager.location(forGlyphAt: editor.layoutManager.glyphIndexForCharacter(at: 14)).x

        XCTAssertEqual(rehiddenBoldX - rehiddenOpenX, 0.0, accuracy: 0.01)
        XCTAssertEqual(rehiddenAfterX - rehiddenCloseX, 0.0, accuracy: 0.01)
    }

    func testCompositionSafetyDefersPresentationUntilMarkedTextCommits() async throws {
        let (store, noteURL, _) = try await makeWorkspaceWithNote(
            name: "IME.md",
            contents: "Hello "
        )
        let session = try await store.openNoteSession(path: noteURL.path)
        let editor = makeMountedEditor(store: store, notePath: noteURL.path, session: session)

        editor.textView.selectedRange = NSRange(location: 6, length: 0)
        editor.textView.setMarkedText("にほん", selectedRange: NSRange(location: 3, length: 0))

        XCTAssertNotNil(editor.textView.markedTextRange)
        // Presentation refresh during active composition must not clear or reset markedTextRange.
        editor.refreshPresentation()
        XCTAssertNotNil(editor.textView.markedTextRange)
        XCTAssertEqual(editor.textStorage.string, "Hello にほん")

        // Commit IME composition -> Rust source reconciles cleanly.
        editor.textView.setMarkedText("日本語", selectedRange: NSRange(location: 3, length: 0))
        editor.textView.unmarkText()
        editor.textViewDidChange(editor.textView)

        XCTAssertNil(editor.textView.markedTextRange)
        XCTAssertEqual(try session.source(), "Hello 日本語")
    }

    func testListEnterCheckboxToggleAndAtomicUndoRedo() async throws {
        let (store, noteURL, _) = try await makeWorkspaceWithNote(
            name: "Tasks.md",
            contents: "- [ ] Buy milk"
        )
        let session = try await store.openNoteSession(path: noteURL.path)
        let editor = makeMountedEditor(store: store, notePath: noteURL.path, session: session)

        // 1. Pressing Return at end of checklist item continues checklist via Rust listEnter.
        let endLocation = (editor.textStorage.string as NSString).length
        editor.textView.selectedRange = NSRange(location: endLocation, length: 0)
        let shouldInsert = editor.textView(
            editor.textView,
            shouldChangeTextIn: NSRange(location: endLocation, length: 0),
            replacementText: "\n"
        )
        XCTAssertFalse(shouldInsert)
        XCTAssertEqual(try session.source(), "- [ ] Buy milk\n- [ ] ")
        XCTAssertEqual(editor.textStorage.string, "- [ ] Buy milk\n- [ ] ")

        // Undo reverts the listEnter edit in one group.
        XCTAssertTrue(editor.textView.undoManager?.canUndo == true)
        editor.textView.undoManager?.undo()
        XCTAssertEqual(try session.source(), "- [ ] Buy milk")
        XCTAssertEqual(editor.textStorage.string, "- [ ] Buy milk")

        // Redo reapplies it cleanly.
        XCTAssertTrue(editor.textView.undoManager?.canRedo == true)
        editor.textView.undoManager?.redo()
        XCTAssertEqual(try session.source(), "- [ ] Buy milk\n- [ ] ")

        // 2. Toggle checkbox on first line via Rust toggleCheckboxAt.
        let toggleEdit = try XCTUnwrap(
            try session.toggleCheckboxAt(lineStart: 0, selectionStart: 0, selectionEnd: 0)
        )
        editor.applyProgrammaticEdit(toggleEdit, actionName: "Toggle Checkbox")
        XCTAssertTrue(try session.source().hasPrefix("- [x] Buy milk"))

        let strike = editor.textStorage.attribute(.strikethroughStyle, at: 7, effectiveRange: nil) as? Int
        XCTAssertEqual(strike, NSUnderlineStyle.single.rawValue)
    }

    func testUnchangedSavePreservesExactBytesAndConflictPreventsOverwrite() async throws {
        let originalBytes = Data([0xEF, 0xBB, 0xBF]) + Data("# Title\r\n\r\nHello **world**\r\n".utf8)
        let (store, noteURL, spacePath) = try await makeWorkspaceWithNote(
            name: "Preserve.md",
            rawData: originalBytes
        )
        let session = try await store.openNoteSession(path: noteURL.path)
        let editor = makeMountedEditor(store: store, notePath: noteURL.path, session: session)

        // Caret movements reveal/hide syntax but must NEVER mark document modified or touch disk bytes.
        editor.textView.selectedRange = NSRange(location: 20, length: 0)
        editor.refreshPresentation()
        editor.textView.selectedRange = NSRange(location: 0, length: 0)
        editor.refreshPresentation()

        XCTAssertFalse(try session.isModified())
        await editor.saveIfNeeded()
        XCTAssertEqual(try Data(contentsOf: noteURL), originalBytes)

        // Modify locally AND modify externally on disk -> conflict must be detected and disk not overwritten.
        let edit = Utf16TextEditDto(
            start: 0,
            end: 0,
            replacement: "Local edit\n",
            selectionStart: 11,
            selectionEnd: 11
        )
        editor.applyProgrammaticEdit(edit, actionName: "Local Edit")
        XCTAssertTrue(try session.isModified())

        let externalContent = "# External Change From Files App\n"
        try externalContent.write(to: noteURL, atomically: true, encoding: .utf8)

        XCTAssertTrue(try store.noteSessionDiskChanged(session, path: noteURL.path))
        await editor.saveIfNeeded(forcePromptOnConflict: false)
        // External file must NOT be overwritten.
        XCTAssertEqual(try String(contentsOf: noteURL, encoding: .utf8), externalContent)

        // Keep Mine (Save As) writes user's version to a new path while preserving the external file.
        let conflictCopyPath = URL(fileURLWithPath: spacePath).appendingPathComponent("Preserve (Conflict).md").path
        _ = try await store.saveNoteSessionAs(session, to: conflictCopyPath)
        XCTAssertEqual(try String(contentsOf: noteURL, encoding: .utf8), externalContent)
        XCTAssertTrue(try String(contentsOfFile: conflictCopyPath, encoding: .utf8).contains("Local edit"))
    }

    func testLinkAtPositionResolvesWebAndRelativeNoteLinks() async throws {
        let (store, noteURL, _) = try await makeWorkspaceWithNote(
            name: "Links.md",
            contents: "Visit [Example](https://example.com) and [Roadmap](Roadmap.md)."
        )
        let session = try await store.openNoteSession(path: noteURL.path)

        XCTAssertEqual(try session.linkAtPosition(utf16Position: 8), "https://example.com")
        XCTAssertEqual(try session.linkAtPosition(utf16Position: 43), "Roadmap.md")
        XCTAssertNil(try session.linkAtPosition(utf16Position: 1))
    }

    func testTappingALinkOffersItUntilItIsBeingEdited() async throws {
        let contents = "Intro\n\n- [Example](https://example.com)\n\nEnd"
        let (store, noteURL, _) = try await makeWorkspaceWithNote(name: "Tap.md", contents: contents)
        let session = try await store.openNoteSession(path: noteURL.path)
        let editor = makeMountedEditor(store: store, notePath: noteURL.path, session: session)

        let index = (contents as NSString).range(of: "ample](").location
        guard case let .link(destination, caret) = editor.tapTarget(at: point(in: editor, at: index)) else {
            return XCTFail("Expected a link under the tap")
        }
        XCTAssertEqual(destination, "https://example.com")
        XCTAssertTrue(index ... index + 1 ~= caret)
        XCTAssertNil(editor.tapTarget(at: point(in: editor, at: 1)))

        // Editing puts the caret in the link; further taps in it move the caret.
        editor.editLink(atCaret: caret)
        XCTAssertTrue(editor.textView.isFirstResponder)
        XCTAssertEqual(editor.textView.selectedRange, NSRange(location: caret, length: 0))
        XCTAssertNil(editor.tapTarget(at: point(in: editor, at: index)))
        let urlIndex = (contents as NSString).range(of: "example.com").location
        XCTAssertNil(editor.tapTarget(at: point(in: editor, at: urlIndex)))
    }

    func testLinkAlertOffersOpenAndEdit() {
        let alert = NoteEditorViewController.makeLinkAlert(destination: "My%20Note.md", open: {}, edit: {})
        XCTAssertEqual(alert.message, "My Note.md")
        XCTAssertEqual(alert.actions.map(\.title), ["Open", "Edit", "Cancel"])
    }

    // MARK: - Helpers

    /// The center of a character, in text view coordinates.
    private func point(in editor: NoteEditorViewController, at index: Int) -> CGPoint {
        let glyph = editor.layoutManager.glyphIndexForCharacter(at: index)
        let rect = editor.layoutManager.boundingRect(
            forGlyphRange: NSRange(location: glyph, length: 1),
            in: editor.textContainer
        )
        let inset = editor.textView.textContainerInset
        return CGPoint(x: rect.midX + inset.left, y: rect.midY + inset.top)
    }

    private func makeWorkspaceWithNote(
        name: String,
        contents: String
    ) async throws -> (NotesStore, URL, String) {
        try await makeWorkspaceWithNote(name: name, rawData: Data(contents.utf8))
    }

    private func makeWorkspaceWithNote(
        name: String,
        rawData: Data
    ) async throws -> (NotesStore, URL, String) {
        let dataDir = tempDir.appendingPathComponent("AppData-\(UUID().uuidString)", isDirectory: true)
        let spacesParent = tempDir.appendingPathComponent("Spaces-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: spacesParent, withIntermediateDirectories: true)

        let store = NotesStore(
            dataDirectory: dataDir,
            httpFetcher: URLSessionHttpFetcher(),
            trashProvider: FileManagerTrashProvider(),
            notificationCenter: NotificationCenter()
        )
        let space = try await store.createSpace(inParent: spacesParent, name: "EditorSpace")
        let noteURL = URL(fileURLWithPath: space.path).appendingPathComponent(name)
        try rawData.write(to: noteURL, options: .atomic)
        return (store, noteURL, space.path)
    }

    private func makeMountedEditor(
        store: NotesStore,
        notePath: String,
        session: NoteSession
    ) -> NoteEditorViewController {
        let editor = NoteEditorViewController(
            store: store,
            notePath: notePath,
            spaceRootPath: URL(fileURLWithPath: notePath).deletingLastPathComponent().path
        )
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = editor
        window.makeKeyAndVisible()
        hostWindow = window

        editor.loadViewIfNeeded()
        editor.view.frame = window.bounds
        editor.view.layoutIfNeeded()
        editor.attachSession(session)
        editor.view.layoutIfNeeded()
        return editor
    }
}
