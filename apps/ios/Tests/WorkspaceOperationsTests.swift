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

    func testFolderChevronExpandsAndCollapsesInlineIncludingNestedFolders() async throws {
        let dataDir = tempDir.appendingPathComponent("AppData", isDirectory: true)
        let spacesParent = tempDir.appendingPathComponent("Spaces", isDirectory: true)
        try FileManager.default.createDirectory(at: spacesParent, withIntermediateDirectories: true)

        let store = makeStore(dataDir: dataDir)
        let space = try await store.createSpace(inParent: spacesParent, name: "TreeSpace")
        let projectsURL = URL(fileURLWithPath: space.path).appendingPathComponent("Projects", isDirectory: true)
        let nestedURL = projectsURL.appendingPathComponent("iOS", isDirectory: true)
        try FileManager.default.createDirectory(at: nestedURL, withIntermediateDirectories: true)
        let rootNoteURL = URL(fileURLWithPath: space.path).appendingPathComponent("Welcome.md")
        let childNoteURL = projectsURL.appendingPathComponent("Overview.md")
        let grandchildNoteURL = nestedURL.appendingPathComponent("Roadmap.md")
        try "# Welcome\n".write(to: rootNoteURL, atomically: true, encoding: .utf8)
        try "# Overview\n".write(to: childNoteURL, atomically: true, encoding: .utf8)
        try "# Roadmap\n".write(to: grandchildNoteURL, atomically: true, encoding: .utf8)

        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        let split = MainSplitViewController(store: store)
        window.rootViewController = split
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }

        split.fileBrowser(split.fileBrowser, didSelectSpace: space)
        try await waitUntil {
            split.fileBrowser.visibleRowsForTesting().count == 2
        }

        // Initially collapsed: Projects + Welcome.md at depth 0, no disclosure chevron on file.
        let initialRows = split.fileBrowser.visibleRowsForTesting()
        XCTAssertEqual(initialRows.map(\.entry.name), ["Projects", "Welcome.md"])
        XCTAssertEqual(initialRows.map(\.depth), [0, 0])
        XCTAssertEqual(initialRows.map(\.isExpanded), [false, false])
        XCTAssertFalse(split.fileBrowser.tapDisclosureButtonForTesting(forPath: rootNoteURL.path))

        // Chevron hit area reaches all the way to the trailing edge (and full height) of the folder row,
        // without intercepting taps on the folder label itself.
        XCTAssertTrue(split.fileBrowser.disclosureHitTestForTesting(forPath: projectsURL.path, trailingInset: 2, verticalFraction: 0.5))
        XCTAssertTrue(split.fileBrowser.disclosureHitTestForTesting(forPath: projectsURL.path, trailingInset: 2, verticalFraction: 0.05))
        XCTAssertTrue(split.fileBrowser.disclosureHitTestForTesting(forPath: projectsURL.path, trailingInset: 2, verticalFraction: 0.95))
        XCTAssertFalse(split.fileBrowser.disclosureHitTestForTesting(forPath: projectsURL.path, trailingInset: 160, verticalFraction: 0.5))

        // Tap the chevron on Projects: expands inline without pushing a subfolder controller.
        XCTAssertTrue(split.fileBrowser.tapDisclosureButtonForTesting(forPath: projectsURL.path))
        try await waitUntil {
            split.fileBrowser.visibleRowsForTesting().count == 4
        }
        XCTAssertEqual(split.filesNavigation.viewControllers.count, 1)

        let afterExpand = split.fileBrowser.visibleRowsForTesting()
        XCTAssertEqual(afterExpand.map(\.entry.name), ["Projects", "iOS", "Overview.md", "Welcome.md"])
        XCTAssertEqual(afterExpand.map(\.depth), [0, 1, 1, 0])
        XCTAssertEqual(afterExpand.map(\.isExpanded), [true, false, false, false])

        // Tap the chevron on nested folder iOS: grandchildren appear at depth 2.
        XCTAssertTrue(split.fileBrowser.tapDisclosureButtonForTesting(forPath: nestedURL.path))
        try await waitUntil {
            split.fileBrowser.visibleRowsForTesting().count == 5
        }
        let afterNestedExpand = split.fileBrowser.visibleRowsForTesting()
        XCTAssertEqual(
            afterNestedExpand.map(\.entry.name),
            ["Projects", "iOS", "Roadmap.md", "Overview.md", "Welcome.md"]
        )
        XCTAssertEqual(afterNestedExpand.map(\.depth), [0, 1, 2, 1, 0])
        XCTAssertEqual(afterNestedExpand.map(\.isExpanded), [true, true, false, false, false])

        // Collapse Projects: hides both direct children and grandchildren.
        XCTAssertTrue(split.fileBrowser.tapDisclosureButtonForTesting(forPath: projectsURL.path))
        try await waitUntil {
            split.fileBrowser.visibleRowsForTesting().count == 2
        }
        let afterCollapse = split.fileBrowser.visibleRowsForTesting()
        XCTAssertEqual(afterCollapse.map(\.entry.name), ["Projects", "Welcome.md"])
        XCTAssertEqual(afterCollapse.map(\.isExpanded), [false, false])

        // Re-expanding Projects restores previously expanded nested folder iOS.
        XCTAssertTrue(split.fileBrowser.tapDisclosureButtonForTesting(forPath: projectsURL.path))
        try await waitUntil {
            split.fileBrowser.visibleRowsForTesting().count == 5
        }
        let afterReexpand = split.fileBrowser.visibleRowsForTesting()
        XCTAssertEqual(
            afterReexpand.map(\.entry.name),
            ["Projects", "iOS", "Roadmap.md", "Overview.md", "Welcome.md"]
        )
        XCTAssertEqual(afterReexpand.map(\.depth), [0, 1, 2, 1, 0])

        // Verify the section card backdrop aligns horizontally with the inset-grouped cells,
        // stays inset from the top/bottom rounded corners, and sits at zIndex 0 behind all cells.
        let backdrop = try XCTUnwrap(split.fileBrowser.sectionBackdropAttributesForTesting())
        XCTAssertFalse(backdrop.isHidden)
        XCTAssertEqual(backdrop.zIndex, 0)
        XCTAssertEqual(backdrop.frame.minX, backdrop.firstCellFrame.minX, accuracy: 0.5)
        XCTAssertEqual(backdrop.frame.width, backdrop.firstCellFrame.width, accuracy: 0.5)
        XCTAssertGreaterThan(backdrop.frame.minY, backdrop.firstCellFrame.minY)
        XCTAssertLessThan(backdrop.frame.maxY, backdrop.lastCellFrame.maxY)

        // Verify slide animation layout tucks appearing/disappearing children behind the anchor folder row
        // while keeping cell surfaces fully opaque (alpha == 1) and positive zIndex below normal rows.
        let anchorFrame = CGRect(x: 16, y: 120, width: 340, height: 44)
        let sampleAttrs = UICollectionViewLayoutAttributes(forCellWith: IndexPath(item: 1, section: 0))
        sampleAttrs.frame = CGRect(x: 16, y: 164, width: 340, height: 44)
        let expandStart = try XCTUnwrap(
            split.fileBrowser.slideTransitionFramesForTesting(
                direction: true,
                anchorFrame: anchorFrame,
                anchorIsFirstRow: false,
                hasSiblingBelow: true,
                affectedIndexPaths: [IndexPath(item: 1, section: 0), IndexPath(item: 2, section: 0)],
                sampleAttributes: sampleAttrs
            )
        )
        XCTAssertEqual(expandStart.y, anchorFrame.minY, accuracy: 0.01)
        XCTAssertEqual(expandStart.alpha, 1, accuracy: 0.01)
        XCTAssertGreaterThan(expandStart.zIndex, 0)
        XCTAssertLessThanOrEqual(expandStart.zIndex, 500)

        let firstRowExpandStart = try XCTUnwrap(
            split.fileBrowser.slideTransitionFramesForTesting(
                direction: true,
                anchorFrame: anchorFrame,
                anchorIsFirstRow: true,
                hasSiblingBelow: true,
                affectedIndexPaths: [IndexPath(item: 1, section: 0)],
                sampleAttributes: sampleAttrs
            )
        )
        XCTAssertGreaterThan(firstRowExpandStart.y, anchorFrame.minY)
        XCTAssertEqual(firstRowExpandStart.alpha, 1, accuracy: 0.01)

        let collapseEnd = try XCTUnwrap(
            split.fileBrowser.slideTransitionFramesForTesting(
                direction: false,
                anchorFrame: anchorFrame,
                anchorIsFirstRow: false,
                hasSiblingBelow: true,
                affectedIndexPaths: [IndexPath(item: 1, section: 0)],
                sampleAttributes: sampleAttrs
            )
        )
        XCTAssertEqual(collapseEnd.y, anchorFrame.minY, accuracy: 0.01)
        XCTAssertEqual(collapseEnd.alpha, 1, accuracy: 0.01)
        XCTAssertGreaterThan(collapseEnd.zIndex, 0)
        XCTAssertLessThanOrEqual(collapseEnd.zIndex, 500)
    }

    func testDragDropForbidsDroppingFolderIntoOwnDescendantOrCurrentParent() {
        let rootFolder = FileEntryDto(
            name: "Projects",
            baseName: "Projects",
            visibleExtension: "",
            path: "/tmp/Space/Projects",
            fileUrl: "file:///tmp/Space/Projects",
            isDir: true,
            kind: .folder
        )
        let childFolder = FileEntryDto(
            name: "iOS",
            baseName: "iOS",
            visibleExtension: "",
            path: "/tmp/Space/Projects/iOS",
            fileUrl: "file:///tmp/Space/Projects/iOS",
            isDir: true,
            kind: .folder
        )
        let siblingFolder = FileEntryDto(
            name: "Archive",
            baseName: "Archive",
            visibleExtension: "",
            path: "/tmp/Space/Archive",
            fileUrl: "file:///tmp/Space/Archive",
            isDir: true,
            kind: .folder
        )
        let nestedNote = FileEntryDto(
            name: "Roadmap.md",
            baseName: "Roadmap",
            visibleExtension: "",
            path: "/tmp/Space/Projects/iOS/Roadmap.md",
            fileUrl: "file:///tmp/Space/Projects/iOS/Roadmap.md",
            isDir: false,
            kind: .markdown
        )

        XCTAssertFalse(FileBrowserViewController.canDrop(entries: [rootFolder], onto: rootFolder))
        XCTAssertFalse(FileBrowserViewController.canDrop(entries: [rootFolder], onto: childFolder))
        XCTAssertFalse(FileBrowserViewController.canDrop(entries: [nestedNote], onto: childFolder))
        XCTAssertFalse(FileBrowserViewController.canDrop(entries: [rootFolder], onto: nestedNote))
        XCTAssertTrue(FileBrowserViewController.canDrop(entries: [rootFolder], onto: siblingFolder))
        XCTAssertTrue(FileBrowserViewController.canDrop(entries: [nestedNote], onto: rootFolder))
        XCTAssertTrue(FileBrowserViewController.canDrop(entries: [nestedNote], onto: siblingFolder))

        // Dropping onto a file resolves to that file's parent directory.
        let rootNote = FileEntryDto(
            name: "Welcome.md",
            baseName: "Welcome",
            visibleExtension: ".md",
            path: "/tmp/Space/Welcome.md",
            fileUrl: "file:///tmp/Space/Welcome.md",
            isDir: false,
            kind: .markdown
        )
        let otherRootNote = FileEntryDto(
            name: "Ideas.md",
            baseName: "Ideas",
            visibleExtension: ".md",
            path: "/tmp/Space/Ideas.md",
            fileUrl: "file:///tmp/Space/Ideas.md",
            isDir: false,
            kind: .markdown
        )
        let projectChildNote = FileEntryDto(
            name: "Overview.md",
            baseName: "Overview",
            visibleExtension: ".md",
            path: "/tmp/Space/Projects/Overview.md",
            fileUrl: "file:///tmp/Space/Projects/Overview.md",
            isDir: false,
            kind: .markdown
        )

        XCTAssertTrue(FileBrowserViewController.canDrop(entries: [rootNote], onto: projectChildNote))
        XCTAssertTrue(FileBrowserViewController.canDrop(entries: [rootNote], onto: nestedNote))
        XCTAssertTrue(FileBrowserViewController.canDrop(entries: [nestedNote], onto: rootNote))
        XCTAssertFalse(FileBrowserViewController.canDrop(entries: [rootNote], onto: otherRootNote))
        XCTAssertFalse(FileBrowserViewController.canDrop(entries: [rootFolder], onto: projectChildNote))

        // Hovering a folder's own row is a no-op (cancel), while hovering a child/descendant is forbidden.
        XCTAssertEqual(
            FileBrowserViewController.dropValidation(
                entries: [rootFolder],
                intoDirectory: rootFolder.path,
                hoveringOwnRow: true
            ),
            .noOp
        )
        XCTAssertEqual(
            FileBrowserViewController.dropValidation(
                entries: [rootFolder],
                intoDirectory: rootFolder.path,
                hoveringOwnRow: false
            ),
            .forbidden
        )
        XCTAssertEqual(
            FileBrowserViewController.dropValidation(
                entries: [rootFolder],
                intoDirectory: childFolder.path,
                hoveringOwnRow: false
            ),
            .forbidden
        )
    }

    func testDragSpringExpandsCollapsedFolderAndDropsOntoExpandedChildrenOrRoot() async throws {
        let dataDir = tempDir.appendingPathComponent("AppData", isDirectory: true)
        let spacesParent = tempDir.appendingPathComponent("Spaces", isDirectory: true)
        try FileManager.default.createDirectory(at: spacesParent, withIntermediateDirectories: true)

        let store = makeStore(dataDir: dataDir)
        let space = try await store.createSpace(inParent: spacesParent, name: "DragSpace")
        let importantURL = URL(fileURLWithPath: space.path).appendingPathComponent("Important notes", isDirectory: true)
        let nestedURL = importantURL.appendingPathComponent("Subfolder", isDirectory: true)
        try FileManager.default.createDirectory(at: nestedURL, withIntermediateDirectories: true)

        let rootNoteURL = URL(fileURLWithPath: space.path).appendingPathComponent("Testing Markdown.md")
        let siblingRootNoteURL = URL(fileURLWithPath: space.path).appendingPathComponent("Cars.md")
        let childNoteURL = importantURL.appendingPathComponent("Testing code block.md")
        let grandchildNoteURL = nestedURL.appendingPathComponent("Deep.md")
        try "# Testing Markdown\n".write(to: rootNoteURL, atomically: true, encoding: .utf8)
        try "# Cars\n".write(to: siblingRootNoteURL, atomically: true, encoding: .utf8)
        try "# Code block\n".write(to: childNoteURL, atomically: true, encoding: .utf8)
        try "# Deep\n".write(to: grandchildNoteURL, atomically: true, encoding: .utf8)

        let originalDelay = FileBrowserViewController.springExpandDelay
        FileBrowserViewController.springExpandDelay = .milliseconds(80)
        defer { FileBrowserViewController.springExpandDelay = originalDelay }

        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        let split = MainSplitViewController(store: store)
        window.rootViewController = split
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }

        split.fileBrowser(split.fileBrowser, didSelectSpace: space)
        try await waitUntil {
            split.fileBrowser.visibleRowsForTesting().count == 3
        }

        let initialRows = split.fileBrowser.visibleRowsForTesting()
        let folderIndex = try XCTUnwrap(initialRows.firstIndex(where: { $0.entry.name == "Important notes" }))
        let rootNoteIndex = try XCTUnwrap(initialRows.firstIndex(where: { $0.entry.name == "Testing Markdown.md" }))
        let siblingRootIndex = try XCTUnwrap(initialRows.firstIndex(where: { $0.entry.name == "Cars.md" }))
        let importantEntry = initialRows[folderIndex].entry
        let rootNoteEntry = initialRows[rootNoteIndex].entry

        // 1. Dragging a folder over itself does not spring-expand and returns .cancel (no forbidden badge on lift).
        let selfProposal = split.fileBrowser.simulateDropUpdateForTesting(
            at: IndexPath(item: folderIndex, section: 0),
            draggedEntries: [importantEntry]
        )
        XCTAssertEqual(selfProposal.operation, .cancel)
        XCTAssertNil(split.fileBrowser.highlightedDropFolderKeyForTesting())
        try await Task.sleep(for: .milliseconds(140))
        XCTAssertFalse(split.fileBrowser.visibleRowsForTesting()[folderIndex].isExpanded)
        split.fileBrowser.simulateDropEndForTesting()

        // 2. Dragging a root file over a sibling root file returns .cancel (no-op, no forbidden badge).
        let sameParentProposal = split.fileBrowser.simulateDropUpdateForTesting(
            at: IndexPath(item: siblingRootIndex, section: 0),
            draggedEntries: [rootNoteEntry]
        )
        XCTAssertEqual(sameParentProposal.operation, .cancel)
        XCTAssertFalse(split.fileBrowser.isRootDropHighlightedForTesting())

        // 3. Moving away before springExpandDelay cancels auto-expand.
        let briefHoverProposal = split.fileBrowser.simulateDropUpdateForTesting(
            at: IndexPath(item: folderIndex, section: 0),
            draggedEntries: [rootNoteEntry]
        )
        XCTAssertEqual(briefHoverProposal.operation, .move)
        XCTAssertEqual(
            split.fileBrowser.highlightedDropFolderKeyForTesting(),
            BookmarkManager.normalizePath(importantURL.path)
        )
        split.fileBrowser.simulateDropEndForTesting()
        XCTAssertNil(split.fileBrowser.highlightedDropFolderKeyForTesting())
        try await Task.sleep(for: .milliseconds(140))
        XCTAssertFalse(split.fileBrowser.visibleRowsForTesting()[folderIndex].isExpanded)

        // 4. Hovering over collapsed "Important notes" past springExpandDelay auto-expands it inline.
        let hoverProposal = split.fileBrowser.simulateDropUpdateForTesting(
            at: IndexPath(item: folderIndex, section: 0),
            draggedEntries: [rootNoteEntry]
        )
        XCTAssertEqual(hoverProposal.operation, .move)
        try await waitUntil {
            split.fileBrowser.visibleRowsForTesting().count == 5
        }
        let expandedRows = split.fileBrowser.visibleRowsForTesting()
        XCTAssertEqual(
            expandedRows.map(\.entry.name),
            ["Important notes", "Subfolder", "Testing code block.md", "Cars.md", "Testing Markdown.md"]
        )

        // 5. Dragging over a child file inside the just-expanded folder highlights the parent folder
        //    and proposes .move (not .forbidden), and dropping moves the file into "Important notes".
        let childFileIndex = try XCTUnwrap(expandedRows.firstIndex(where: { $0.entry.name == "Testing code block.md" }))
        let overChildProposal = split.fileBrowser.simulateDropUpdateForTesting(
            at: IndexPath(item: childFileIndex, section: 0),
            draggedEntries: [rootNoteEntry]
        )
        XCTAssertEqual(overChildProposal.operation, .move)
        XCTAssertEqual(
            split.fileBrowser.highlightedDropFolderKeyForTesting(),
            BookmarkManager.normalizePath(importantURL.path)
        )

        await split.fileBrowser.simulatePerformDropForTesting(
            at: IndexPath(item: childFileIndex, section: 0),
            draggedEntries: [rootNoteEntry]
        )
        try await waitUntil {
            FileManager.default.fileExists(
                atPath: importantURL.appendingPathComponent("Testing Markdown.md").path
            )
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: rootNoteURL.path))
        XCTAssertNil(split.fileBrowser.highlightedDropFolderKeyForTesting())

        // Wait for visible rows to reflect the moved file inside expanded "Important notes".
        try await waitUntil {
            let rows = split.fileBrowser.visibleRowsForTesting()
            return rows.first(where: { $0.entry.name == "Testing Markdown.md" })?.depth == 1
        }

        // 6. Dragging a nested file onto a root file or empty space proposes .move to root and moves it back out.
        let rowsAfterMoveIn = split.fileBrowser.visibleRowsForTesting()
        let movedNoteEntry = try XCTUnwrap(rowsAfterMoveIn.first(where: { $0.entry.name == "Testing Markdown.md" })?.entry)
        let carsIndex = try XCTUnwrap(rowsAfterMoveIn.firstIndex(where: { $0.entry.name == "Cars.md" }))

        let toRootViaFileProposal = split.fileBrowser.simulateDropUpdateForTesting(
            at: IndexPath(item: carsIndex, section: 0),
            draggedEntries: [movedNoteEntry]
        )
        XCTAssertEqual(toRootViaFileProposal.operation, .move)
        XCTAssertTrue(split.fileBrowser.isRootDropHighlightedForTesting())
        XCTAssertNil(split.fileBrowser.highlightedDropFolderKeyForTesting())

        let toRootViaEmptySpaceProposal = split.fileBrowser.simulateDropUpdateForTesting(
            at: nil,
            draggedEntries: [movedNoteEntry]
        )
        XCTAssertEqual(toRootViaEmptySpaceProposal.operation, .move)
        XCTAssertTrue(split.fileBrowser.isRootDropHighlightedForTesting())

        await split.fileBrowser.simulatePerformDropForTesting(
            at: nil,
            draggedEntries: [movedNoteEntry]
        )
        try await waitUntil {
            FileManager.default.fileExists(atPath: rootNoteURL.path)
        }
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: importantURL.appendingPathComponent("Testing Markdown.md").path
            )
        )
        XCTAssertFalse(split.fileBrowser.isRootDropHighlightedForTesting())
    }

    private func waitUntil(
        timeout: Duration = .seconds(3),
        condition: @MainActor () -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while !condition() {
            if clock.now >= deadline {
                XCTFail("Timed out waiting for condition")
                return
            }
            try await Task.sleep(for: .milliseconds(30))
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
