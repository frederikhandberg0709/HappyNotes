import XCTest
@testable import HappyNotes

@MainActor
final class WorkspaceOperationsTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("HappyNotesWorkspaceTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        try super.tearDownWithError()
    }

    func testSpaceSurvivesStoreRecreationWithIconAndBookmark() async throws {
        let dataDir = tempDir.appendingPathComponent("AppData", isDirectory: true)
        let spacesParent = tempDir.appendingPathComponent("Spaces", isDirectory: true)
        try FileManager.default.createDirectory(at: spacesParent, withIntermediateDirectories: true)

        let store1 = makeStore(dataDir: dataDir)
        let created = try await store1.createSpace(inParent: spacesParent, name: "Journal")
        try await store1.setSpaceEmoji(folder: created.path, emoji: "📓")

        XCTAssertTrue(store1.bookmarkManager.hasBookmark(forSpaceRoot: created.path))

        // Simulate relaunch with a brand new NotesStore pointing at the same dataDir.
        let store2 = makeStore(dataDir: dataDir)
        let loadedSpaces = store2.spaces()
        XCTAssertEqual(loadedSpaces.count, 1)
        XCTAssertEqual(loadedSpaces[0].name, "Journal")
        XCTAssertEqual(loadedSpaces[0].icon, .emoji(emoji: "📓"))
        XCTAssertEqual(store2.spaceAccessState(for: loadedSpaces[0]), .accessible)

        try await store2.openExistingSpace(loadedSpaces[0])
        XCTAssertEqual(
            store2.activeWorkspace().map(BookmarkManager.normalizePath),
            BookmarkManager.normalizePath(created.path)
        )
    }

    func testRenameAndMoveRewriteClosedCanvasReferences() async throws {
        let dataDir = tempDir.appendingPathComponent("AppData", isDirectory: true)
        let spacesParent = tempDir.appendingPathComponent("Spaces", isDirectory: true)
        try FileManager.default.createDirectory(at: spacesParent, withIntermediateDirectories: true)

        let store = makeStore(dataDir: dataDir)
        let space = try await store.createSpace(inParent: spacesParent, name: "Workspace")

        // Create a note, a subfolder, and a canvas referencing the note.
        let note = try await store.createMarkdownFile(in: space.path)
        let subfolder = try await store.createFolder(in: space.path)
        let canvas = try await store.createCanvasFile(in: space.path)

        let canvasSession = try store.performInteractive { controller in
            try controller.openCanvasSession(path: canvas.path)
        }
        _ = try canvasSession.insertCard(
            card: .file(path: note.path),
            position: CanvasPositionDto(x: 0, y: 0),
            scale: 1.0
        )
        _ = try canvasSession.save()
        _ = store.performInteractive { $0.closeCanvasSession(sessionId: canvasSession.id()) }

        // 1. Rename the note and verify closed canvas reference is rewritten on disk.
        let renamedResult = try await store.renameItem(entry: note, newName: "Roadmap.md")
        XCTAssertGreaterThanOrEqual(renamedResult.rewriteReport.scanned, 1)

        let afterRenameJSON = try String(contentsOfFile: canvas.path, encoding: .utf8)
        XCTAssertTrue(afterRenameJSON.contains("Roadmap.md"))
        XCTAssertFalse(afterRenameJSON.contains(note.name))

        // 2. Move the renamed note into the subfolder and verify closed canvas reference updates again.
        let entries = try await store.listDirectory(folder: space.path)
        let renamedEntry = try XCTUnwrap(entries.first(where: { $0.name == "Roadmap.md" }))
        let (moveOutcome, moveRewrite) = try await store.moveItems(entries: [renamedEntry], to: subfolder.path)
        XCTAssertNil(moveOutcome.error)
        XCTAssertEqual(moveOutcome.moved.count, 1)
        XCTAssertGreaterThanOrEqual(moveRewrite.scanned, 1)

        let afterMoveJSON = try String(contentsOfFile: canvas.path, encoding: .utf8)
        XCTAssertTrue(afterMoveJSON.contains("\(subfolder.name)/Roadmap.md"))
    }

    func testBookmarkToggleOnlyForFilesInActiveSpace() async throws {
        let dataDir = tempDir.appendingPathComponent("AppData", isDirectory: true)
        let spacesParent = tempDir.appendingPathComponent("Spaces", isDirectory: true)
        try FileManager.default.createDirectory(at: spacesParent, withIntermediateDirectories: true)

        let center = NotificationCenter()
        let store = makeStore(dataDir: dataDir, notificationCenter: center)
        let space = try await store.createSpace(inParent: spacesParent, name: "Notes")
        let note = try await store.createMarkdownFile(in: space.path)
        let folder = try await store.createFolder(in: space.path)

        XCTAssertTrue(store.canBookmark(path: note.path))
        XCTAssertFalse(store.canBookmark(path: tempDir.appendingPathComponent("Elsewhere.md").path))
        XCTAssertFalse(store.isBookmarked(path: note.path))

        let changed = expectation(forNotification: NotesStore.bookmarksDidChangeNotification, object: store, notificationCenter: center)
        try await store.setBookmarked(true, path: note.path)
        await fulfillment(of: [changed], timeout: 1)
        XCTAssertTrue(store.isBookmarked(path: note.path))
        XCTAssertEqual(store.bookmarks().map { BookmarkManager.normalizePath($0.absolutePath) }, [BookmarkManager.normalizePath(note.path)])

        do {
            try await store.setBookmarked(true, path: folder.path)
            XCTFail("Folders cannot be bookmarked")
        } catch {}

        try await store.setBookmarked(false, path: note.path)
        XCTAssertFalse(store.isBookmarked(path: note.path))
        XCTAssertTrue(store.bookmarks().isEmpty)
    }

    func testDirectoryCRUDStatsBreadcrumbsAndTrash() async throws {
        let dataDir = tempDir.appendingPathComponent("AppData", isDirectory: true)
        let spacesParent = tempDir.appendingPathComponent("Spaces", isDirectory: true)
        try FileManager.default.createDirectory(at: spacesParent, withIntermediateDirectories: true)

        let trashedCollector = TrashedPathCollector()
        let trashProvider = FileManagerTrashProvider { url in
            trashedCollector.record(url.path)
            try FileManager.default.removeItem(at: url)
        }

        let store = NotesStore(
            dataDirectory: dataDir,
            httpFetcher: URLSessionHttpFetcher(),
            trashProvider: trashProvider,
            notificationCenter: NotificationCenter()
        )

        let space = try await store.createSpace(inParent: spacesParent, name: "Notes")
        let folderA = try await store.createFolder(in: space.path)
        let folderB = try await store.createFolder(in: folderA.path)
        let note = try await store.createMarkdownFile(in: folderB.path)
        let duplicate = try await store.duplicateItem(path: note.path)

        let ancestors = store.ancestorFolders(path: folderB.path)
        XCTAssertEqual(
            ancestors.map(BookmarkManager.normalizePath),
            [BookmarkManager.normalizePath(folderA.path)]
        )

        let stats = try await store.folderStats(folder: space.path)
        XCTAssertEqual(stats.folderCount, 2)
        XCTAssertEqual(stats.fileCount, 2)

        try await store.trashItem(path: duplicate.path)
        XCTAssertEqual(trashedCollector.count, 1)

        let remaining = try await store.listDirectory(folder: folderB.path)
        XCTAssertEqual(remaining.count, 1)
        XCTAssertEqual(remaining[0].path, note.path)
    }

    func testExternalFileCreationTriggersAutomaticChangeNotification() async throws {
        let dataDir = tempDir.appendingPathComponent("AppData", isDirectory: true)
        let spacesParent = tempDir.appendingPathComponent("Spaces", isDirectory: true)
        try FileManager.default.createDirectory(at: spacesParent, withIntermediateDirectories: true)

        let center = NotificationCenter()
        let store = makeStore(dataDir: dataDir, notificationCenter: center)
        let space = try await store.createSpace(inParent: spacesParent, name: "Synced")
        store.monitorWorkspace(spaceRoot: space.path, directoryPath: space.path)
        defer { store.pauseExternalMonitoring() }

        let expectation = expectation(description: "External change notification received")
        let token = center.addObserver(
            forName: NotesStore.externalDirectoryChangeNotification,
            object: store,
            queue: .main
        ) { _ in
            expectation.fulfill()
        }
        defer { center.removeObserver(token) }

        // Simulate an external edit from the Files app / another process.
        let externalFile = URL(fileURLWithPath: space.path).appendingPathComponent("FromFilesApp.md")
        try "# External edit\n".write(to: externalFile, atomically: true, encoding: .utf8)

        await fulfillment(of: [expectation], timeout: 3.0)

        let entries = try await store.listDirectory(folder: space.path)
        XCTAssertTrue(entries.contains(where: { $0.name == "FromFilesApp.md" }))
    }

    func testFadedFileExtensionAndRenameSuffixPreservation() {
        let canvasEntry = FileEntryDto(
            name: "Brainstorm.canvas.json",
            baseName: "Brainstorm",
            visibleExtension: ".canvas",
            path: "/tmp/Brainstorm.canvas.json",
            fileUrl: "file:///tmp/Brainstorm.canvas.json",
            isDir: false,
            kind: .canvas
        )

        let attributed = FileDisplayFormatting.attributedDisplayName(for: canvasEntry)
        XCTAssertEqual(attributed.string, "Brainstorm.canvas")

        let baseColor = attributed.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor
        let extColor = attributed.attribute(.foregroundColor, at: 10, effectiveRange: nil) as? UIColor
        XCTAssertEqual(baseColor, .label)
        XCTAssertEqual(extColor, .tertiaryLabel)

        XCTAssertEqual(
            FileDisplayFormatting.renamedFileName(for: canvasEntry, userInput: "Moodboard"),
            "Moodboard.canvas.json"
        )
        XCTAssertEqual(
            FileDisplayFormatting.renamedFileName(for: canvasEntry, userInput: "Moodboard.canvas"),
            "Moodboard.canvas.json"
        )
    }

    func testFilesScreenStartsOnActiveSpaceWithSwitcherMenuAndSubfolderNavigation() async throws {
        let dataDir = tempDir.appendingPathComponent("AppData", isDirectory: true)
        let spacesParent = tempDir.appendingPathComponent("Spaces", isDirectory: true)
        try FileManager.default.createDirectory(at: spacesParent, withIntermediateDirectories: true)

        let store = makeStore(dataDir: dataDir)
        let spaceA = try await store.createSpace(inParent: spacesParent, name: "HAPPYDIAMOND")
        let spaceB = try await store.createSpace(inParent: spacesParent, name: "Personal")
        let appsDir = URL(fileURLWithPath: spaceA.path).appendingPathComponent("Apps", isDirectory: true)
        try FileManager.default.createDirectory(at: appsDir, withIntermediateDirectories: true)
        let noteURL = appsDir.appendingPathComponent("Ideas.md")
        try "# Ideas\n".write(to: noteURL, atomically: true, encoding: .utf8)

        let split = MainSplitViewController(store: store)
        split.loadViewIfNeeded()
        split.fileBrowser.loadViewIfNeeded()

        XCTAssertEqual(split.style, .doubleColumn)
        XCTAssertTrue(split.viewController(for: .primary) === split.filesNavigation)
        XCTAssertTrue(split.filesNavigation.viewControllers.first === split.fileBrowser)
        XCTAssertEqual(split.filesNavigation.viewControllers.count, 1)

        // Verify Space switcher menu lists both Spaces and marks the active Space.
        let menu = split.fileBrowser.makeSpacesMenuForTesting()
        let actions = flattenMenuActions(menu)
        let titles = actions.map(\.title)
        XCTAssertTrue(titles.contains("HAPPYDIAMOND"))
        XCTAssertTrue(titles.contains("Personal"))
        XCTAssertTrue(titles.contains("Open Folder…"))
        XCTAssertTrue(titles.contains("Manage Spaces…"))

        let activeAction = try XCTUnwrap(actions.first(where: { $0.state == .on }))
        XCTAssertTrue(activeAction.title == "HAPPYDIAMOND" || activeAction.title == "Personal")

        // Select HAPPYDIAMOND explicitly and push into a subfolder.
        split.fileBrowser(split.fileBrowser, didSelectSpace: spaceA)
        XCTAssertEqual(split.fileBrowser.navigationItem.backButtonDisplayMode, .minimal)
        XCTAssertEqual(split.fileBrowser.navigationItem.backButtonTitle, "HAPPYDIAMOND")

        split.fileBrowser.openSubfolder(appsDir.path)
        XCTAssertEqual(split.filesNavigation.viewControllers.count, 2)
        let childBrowser = try XCTUnwrap(split.filesNavigation.topViewController as? FileBrowserViewController)
        childBrowser.loadViewIfNeeded()
        XCTAssertEqual(childBrowser.title, "Apps")
        XCTAssertEqual(childBrowser.navigationItem.backButtonDisplayMode, .minimal)

        // Switching to another Space pops back to Space root.
        split.fileBrowser(split.fileBrowser, didSelectSpace: spaceB)
        XCTAssertEqual(split.filesNavigation.viewControllers.count, 1)
        XCTAssertEqual(split.fileBrowser.navigationItem.backButtonTitle, "Personal")
    }

    func testCollapsedSubfolderToNoteEditorPreservesSubfolderOnBack() async throws {
        let dataDir = tempDir.appendingPathComponent("AppData", isDirectory: true)
        let spacesParent = tempDir.appendingPathComponent("Spaces", isDirectory: true)
        try FileManager.default.createDirectory(at: spacesParent, withIntermediateDirectories: true)

        let store = makeStore(dataDir: dataDir)
        let space = try await store.createSpace(inParent: spacesParent, name: "HAPPYDIAMOND")
        let appsURL = URL(fileURLWithPath: space.path).appendingPathComponent("Apps", isDirectory: true)
        try FileManager.default.createDirectory(at: appsURL, withIntermediateDirectories: true)
        let appsNoteURL = appsURL.appendingPathComponent("Roadmap.md")
        try "# Roadmap\n".write(to: appsNoteURL, atomically: true, encoding: .utf8)

        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        let rootTab = RootTabBarController(store: store)
        window.rootViewController = rootTab
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }

        rootTab.filesController.fileBrowser(rootTab.filesController.fileBrowser, didSelectSpace: space)
        try await Task.sleep(for: .milliseconds(150))

        rootTab.filesController.fileBrowser.openSubfolder(appsURL.path)
        try await Task.sleep(for: .milliseconds(250))

        let entries = try await store.listDirectory(folder: appsURL.path)
        let roadmap = try XCTUnwrap(entries.first(where: { $0.name == "Roadmap.md" }))
        let appsBrowser = try XCTUnwrap(rootTab.filesController.filesNavigation.topViewController as? FileBrowserViewController)
        rootTab.filesController.fileBrowser(appsBrowser, didSelectFile: roadmap, inSpace: space)
        try await Task.sleep(for: .milliseconds(250))

        // On collapsed iPhone split view, popping the document should land back on Apps (count == 2).
        if rootTab.filesController.isCollapsed {
            rootTab.filesController.filesNavigation.popViewController(animated: false)
            XCTAssertEqual(rootTab.filesController.filesNavigation.viewControllers.count, 2)
            XCTAssertEqual(rootTab.filesController.filesNavigation.topViewController?.title, "Apps")
        }
    }

    private func flattenMenuActions(_ menu: UIMenu) -> [UIAction] {
        var result: [UIAction] = []
        for child in menu.children {
            if let action = child as? UIAction {
                result.append(action)
            } else if let submenu = child as? UIMenu {
                result.append(contentsOf: flattenMenuActions(submenu))
            }
        }
        return result
    }

    private func makeStore(
        dataDir: URL,
        notificationCenter: NotificationCenter = NotificationCenter()
    ) -> NotesStore {
        NotesStore(
            dataDirectory: dataDir,
            httpFetcher: URLSessionHttpFetcher(),
            trashProvider: FileManagerTrashProvider(),
            notificationCenter: notificationCenter
        )
    }
}

private final class TrashedPathCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var paths: [String] = []

    func record(_ path: String) {
        lock.lock()
        paths.append(path)
        lock.unlock()
    }

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return paths.count
    }
}
