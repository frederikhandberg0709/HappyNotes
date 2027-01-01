import XCTest
@testable import HappyNotes

@MainActor
final class BookmarksTests: XCTestCase {
    private var tempDir: URL!
    private var windows: [UIWindow] = []

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("HappyNotesBookmarksTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        for window in windows {
            window.isHidden = true
        }
        windows = []
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        try super.tearDownWithError()
    }

    func testScreenListsNewestFirstFiltersAndRemoves() async throws {
        let (store, space) = try await makeStoreWithSpace()
        let projects = URL(fileURLWithPath: space.path).appendingPathComponent("Projects", isDirectory: true)
        try FileManager.default.createDirectory(at: projects, withIntermediateDirectories: true)
        let ideas = try writeNote("Ideas.md", in: URL(fileURLWithPath: space.path))
        let roadmap = try writeNote("Roadmap.md", in: projects)

        let screen = BookmarksViewController(store: store)
        host(screen)
        XCTAssertEqual(screen.emptyStateTextForTesting, "No Bookmarks")
        XCTAssertNil(screen.navigationItem.searchController, "No filter field until something is bookmarked")

        try await store.setBookmarked(true, path: ideas.path)
        try await store.setBookmarked(true, path: roadmap.path)
        try await waitUntil { screen.visibleBookmarkPathsForTesting.count == 2 }

        // Most recently added first, keyed by the Space-relative path.
        XCTAssertEqual(screen.visibleBookmarkPathsForTesting, ["Projects/Roadmap.md", "Ideas.md"])
        XCTAssertNil(screen.emptyStateTextForTesting)
        XCTAssertNotNil(screen.navigationItem.searchController)

        // The filter matches folder names too, like desktop.
        screen.setFilterForTesting("projects")
        XCTAssertEqual(screen.visibleBookmarkPathsForTesting, ["Projects/Roadmap.md"])
        screen.setFilterForTesting("nothing-matches")
        XCTAssertEqual(screen.visibleBookmarkPathsForTesting, [])
        XCTAssertEqual(screen.emptyStateTextForTesting, "No Matching Bookmarks")
        screen.setFilterForTesting("")

        let menu = try XCTUnwrap(screen.contextMenuForTesting(path: "Ideas.md"))
        XCTAssertEqual(flattenMenuActions(menu).map(\.title), ["Open", "Open in New Tab", "Show in Files", "Reveal in Files App", "Copy Path", "Remove Bookmark"])

        let ideasBookmark = try XCTUnwrap(store.bookmarks().first { $0.path == "Ideas.md" })
        screen.remove(ideasBookmark)
        try await waitUntil { screen.visibleBookmarkPathsForTesting == ["Projects/Roadmap.md"] }
        XCTAssertFalse(store.isBookmarked(path: ideas.path))
    }

    func testFileTypeFilterNarrowsToSelectedTypesAndCombinesWithText() async throws {
        let (store, space) = try await makeStoreWithSpace()
        let root = URL(fileURLWithPath: space.path)
        let note = try writeNote("Trip Notes.md", in: root)
        let board = root.appendingPathComponent("Trip Board.canvas.json")
        try #"{"nodes":[],"edges":[]}"#.write(to: board, atomically: true, encoding: .utf8)
        let photo = root.appendingPathComponent("Trip Photo.png")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: photo)
        let clip = root.appendingPathComponent("Beach Clip.mp4")
        try Data([0, 0, 0, 0x18]).write(to: clip)

        let screen = BookmarksViewController(store: store)
        host(screen)
        XCTAssertNil(screen.navigationItem.rightBarButtonItem, "No type filter until something is bookmarked")

        for url in [note, board, photo, clip] {
            try await store.setBookmarked(true, path: url.path)
        }
        try await waitUntil { screen.visibleBookmarkPathsForTesting.count == 4 }
        XCTAssertTrue(screen.navigationItem.rightBarButtonItem === screen.fileTypesBarButtonForTesting)

        let menu = screen.fileTypesMenuForTesting
        XCTAssertEqual((menu.children.first as? UIMenu)?.title, "File Types")
        let typeActions = flattenMenuActions(menu)
        XCTAssertEqual(typeActions.map(\.title), ["All File Types", "Markdown", "Canvas", "Image", "Video"])
        // Something is always checked, so the menu's checkmark column never jumps.
        XCTAssertEqual(typeActions.filter { $0.state == .on }.map(\.title), ["All File Types"])
        XCTAssertTrue(typeActions.allSatisfy { $0.attributes.contains(.keepsMenuPresented) })
        XCTAssertFalse(screen.fileTypesButtonIsActiveForTesting)

        // Several types at once, picked from the menu; the bar item stays the
        // same object so an open menu is not torn down.
        let barItem = screen.navigationItem.rightBarButtonItem
        typeActions[1].performWithSender(nil, target: nil)
        flattenMenuActions(screen.fileTypesMenuForTesting)[4].performWithSender(nil, target: nil)
        XCTAssertEqual(Set(screen.visibleBookmarkPathsForTesting), ["Trip Notes.md", "Beach Clip.mp4"])
        XCTAssertTrue(screen.fileTypesButtonIsActiveForTesting)
        XCTAssertTrue(screen.navigationItem.rightBarButtonItem === barItem)
        XCTAssertEqual(
            flattenMenuActions(screen.fileTypesMenuForTesting).filter { $0.state == .on }.map(\.title),
            ["Markdown", "Video"]
        )

        // Combines with the text filter.
        screen.setFilterForTesting("trip")
        XCTAssertEqual(screen.visibleBookmarkPathsForTesting, ["Trip Notes.md"])

        screen.toggleFileType(.markdown)
        XCTAssertEqual(screen.visibleBookmarkPathsForTesting, [])
        XCTAssertEqual(screen.emptyStateTextForTesting, "No Matching Bookmarks")
        XCTAssertEqual(screen.emptyStateForTesting?.secondaryText, "No Video bookmarks match “trip”.")

        // Clear Filter resets both the text and the types.
        screen.emptyStateForTesting?.buttonProperties.primaryAction?.performWithSender(nil, target: nil)
        XCTAssertEqual(screen.visibleBookmarkPathsForTesting.count, 4)
        XCTAssertEqual(
            flattenMenuActions(screen.fileTypesMenuForTesting).filter { $0.state == .on }.map(\.title),
            ["All File Types"]
        )

        screen.toggleFileType(.image)
        screen.toggleFileType(.canvas)
        XCTAssertEqual(Set(screen.visibleBookmarkPathsForTesting), ["Trip Photo.png", "Trip Board.canvas.json"])

        // "All File Types" clears the selection.
        flattenMenuActions(screen.fileTypesMenuForTesting)[0].performWithSender(nil, target: nil)
        XCTAssertEqual(screen.visibleBookmarkPathsForTesting.count, 4)
        XCTAssertFalse(screen.fileTypesButtonIsActiveForTesting)
    }

    func testMissingFilesStayListedButCannotBeOpened() async throws {
        let (store, space) = try await makeStoreWithSpace()
        let note = try writeNote("Gone.md", in: URL(fileURLWithPath: space.path))
        try await store.setBookmarked(true, path: note.path)

        let screen = BookmarksViewController(store: store)
        host(screen)
        XCTAssertEqual(screen.visibleBookmarkPathsForTesting, ["Gone.md"])

        try FileManager.default.removeItem(at: note)
        screen.reloadBookmarks(animated: false)

        XCTAssertEqual(screen.visibleBookmarkPathsForTesting, ["Gone.md"])
        XCTAssertEqual(store.bookmarks().first?.exists, false)
        let menu = try XCTUnwrap(screen.contextMenuForTesting(path: "Gone.md"))
        let actions = flattenMenuActions(menu)
        XCTAssertTrue(actions.first { $0.title == "Open" }?.attributes.contains(.disabled) ?? false)
        XCTAssertTrue(actions.first { $0.title == FilesAppRevealer.menuTitle }?.attributes.contains(.disabled) ?? false)
        XCTAssertFalse(actions.first { $0.title == "Remove Bookmark" }?.attributes.contains(.disabled) ?? true)
    }

    func testRenamingAndTrashingUpdateBookmarks() async throws {
        let (store, space) = try await makeStoreWithSpace()
        let note = try await store.createMarkdownFile(in: space.path)
        try await store.setBookmarked(true, path: note.path)

        let screen = BookmarksViewController(store: store)
        host(screen)

        let renamed = try await store.renameItem(entry: note, newName: "Renamed.md")
        try await waitUntil { screen.visibleBookmarkPathsForTesting == ["Renamed.md"] }
        XCTAssertTrue(store.isBookmarked(path: renamed.newPath))

        try await store.trashItem(path: renamed.newPath)
        try await waitUntil { screen.visibleBookmarkPathsForTesting.isEmpty }
        XCTAssertEqual(screen.emptyStateTextForTesting, "No Bookmarks")
    }

    func testOutsideWritesAreReloadedFromDisk() async throws {
        let (store, space) = try await makeStoreWithSpace()
        _ = try writeNote("Synced.md", in: URL(fileURLWithPath: space.path))

        let screen = BookmarksViewController(store: store)
        host(screen)

        // Another device (or the desktop app) writes bookmarks.json directly.
        let storeFile = URL(fileURLWithPath: space.path)
            .appendingPathComponent(".happynotes", isDirectory: true)
            .appendingPathComponent("bookmarks.json")
        try FileManager.default.createDirectory(
            at: storeFile.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try #"{"version":1,"bookmarks":[{"path":"Synced.md","bookmarkedAt":"2026-12-05T13:45:12Z"}]}"#
            .write(to: storeFile, atomically: true, encoding: .utf8)

        await store.refreshBookmarksFromDisk()
        try await waitUntil { screen.visibleBookmarkPathsForTesting == ["Synced.md"] }
    }

    func testOpeningBookmarkStaysInBookmarksTabAndBackReturnsToList() async throws {
        let (store, space) = try await makeStoreWithSpace()
        let folder = URL(fileURLWithPath: space.path).appendingPathComponent("Apps", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let note = try writeNote("Ideas.md", in: folder)
        try await store.setBookmarked(true, path: note.path)

        let root = RootTabBarController(store: store)
        host(root)
        let screen = root.bookmarksViewController
        screen.loadViewIfNeeded()
        let navigation = try XCTUnwrap(screen.navigationController)

        let bookmark = try XCTUnwrap(store.bookmarks().first)
        screen.open(bookmark)

        // The note opens on top of Bookmarks, not in the Files tab.
        let editor = try XCTUnwrap(navigation.topViewController as? NoteEditorViewController)
        XCTAssertEqual(BookmarkManager.normalizePath(editor.notePath), BookmarkManager.normalizePath(note.path))
        XCTAssertEqual(navigation.viewControllers.count, 2)
        XCTAssertNil(root.filesController.activeDocumentPath)

        navigation.popViewController(animated: false)
        XCTAssertTrue(navigation.topViewController === screen)
    }

    func testNoteIsOpenInOnlyOneTabAtATime() async throws {
        let (store, space) = try await makeStoreWithSpace()
        let note = try writeNote("Ideas.md", in: URL(fileURLWithPath: space.path))
        try await store.setBookmarked(true, path: note.path)

        let root = RootTabBarController(store: store)
        host(root)
        let screen = root.bookmarksViewController
        screen.loadViewIfNeeded()
        let navigation = try XCTUnwrap(screen.navigationController)
        let bookmark = try XCTUnwrap(store.bookmarks().first)
        let entry = FileEntryDto(
            name: bookmark.name,
            baseName: bookmark.baseName,
            visibleExtension: bookmark.visibleExtension,
            path: bookmark.absolutePath,
            fileUrl: URL(fileURLWithPath: bookmark.absolutePath).absoluteString,
            isDir: false,
            kind: bookmark.kind
        )

        // Open in Files, then from Bookmarks: Files closes its editor. (The Files
        // document column animates in, so its changes land once it settles.)
        root.filesController.openSearchResultFile(entry, inSpacePath: space.path, highlightRange: nil)
        XCTAssertNotNil(root.filesController.activeDocumentPath)
        screen.open(bookmark)
        try await waitUntil { root.filesController.activeDocumentPath == nil }
        XCTAssertEqual(navigation.viewControllers.count, 2)

        // Opening it in Files again closes the Bookmarks editor.
        root.filesController.openSearchResultFile(entry, inSpacePath: space.path, highlightRange: nil)
        try await waitUntil { root.filesController.activeDocumentPath != nil }
        XCTAssertEqual(navigation.viewControllers.count, 1)
    }

    func testSearchResultsInAnySpaceCanBeBookmarked() async throws {
        let spacesParent = tempDir.appendingPathComponent("Spaces", isDirectory: true)
        try FileManager.default.createDirectory(at: spacesParent, withIntermediateDirectories: true)
        let store = NotesStore(
            dataDirectory: tempDir.appendingPathComponent("AppData", isDirectory: true),
            httpFetcher: nil,
            trashProvider: FileManagerTrashProvider(),
            notificationCenter: NotificationCenter()
        )
        let other = try await store.createSpace(inParent: spacesParent, name: "Work")
        let otherNote = try writeNote("Plan.md", in: URL(fileURLWithPath: other.path))
        let active = try await store.createSpace(inParent: spacesParent, name: "Personal")
        let activeNote = try writeNote("Ideas.md", in: URL(fileURLWithPath: active.path))
        let folder = URL(fileURLWithPath: active.path).appendingPathComponent("Folder", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let search = SearchViewController(store: store)
        host(search)

        // A result in the open Space and one in another Space both get the item.
        for path in [activeNote.path, otherNote.path] {
            let menu = search.resultMenuForTesting(bookmarkPath: path)
            XCTAssertEqual(flattenMenuActions(menu).map(\.title), ["Bookmark"], path)
        }
        // Folders and files outside every Space don't.
        XCTAssertTrue(flattenMenuActions(search.resultMenuForTesting(bookmarkPath: nil)).isEmpty)
        let outside = tempDir.appendingPathComponent("Outside.md").path
        XCTAssertTrue(flattenMenuActions(search.resultMenuForTesting(bookmarkPath: outside)).isEmpty)

        // Bookmarking in another Space writes that Space's list, not the open one.
        try await store.setBookmarked(true, path: otherNote.path)
        XCTAssertTrue(store.isBookmarked(path: otherNote.path))
        XCTAssertTrue(store.bookmarks().isEmpty)
        XCTAssertEqual(
            flattenMenuActions(search.resultMenuForTesting(bookmarkPath: otherNote.path)).map(\.title),
            ["Remove Bookmark"]
        )

        // It shows up once that Space is open.
        try await store.openExistingSpace(other)
        XCTAssertEqual(store.bookmarks().map(\.path), ["Plan.md"])

        try await store.setBookmarked(false, path: otherNote.path)
        XCTAssertFalse(store.isBookmarked(path: otherNote.path))
    }

    func testNoSpaceShowsEmptyState() {
        let store = NotesStore(
            dataDirectory: tempDir.appendingPathComponent("AppData", isDirectory: true),
            httpFetcher: nil,
            trashProvider: FileManagerTrashProvider(),
            notificationCenter: NotificationCenter()
        )
        let screen = BookmarksViewController(store: store)
        host(screen)
        XCTAssertNil(screen.spacePath)
        XCTAssertEqual(screen.emptyStateTextForTesting, "No Space Open")
    }

    func testFilterMatchesAreHighlightedInNameAndFolder() {
        XCTAssertEqual(
            BookmarksViewController.matchRanges(of: "sho", in: "Cut shortcut").map { [$0.start, $0.end] },
            [[4, 7]]
        )
        XCTAssertEqual(
            BookmarksViewController.matchRanges(of: "SHO", in: "Shopping shoes").map { [$0.start, $0.end] },
            [[0, 3], [9, 12]]
        )
        XCTAssertTrue(BookmarksViewController.matchRanges(of: "", in: "Ideas").isEmpty)
        // UTF-16 offsets, so emoji before a match don't shift the highlight.
        XCTAssertEqual(
            BookmarksViewController.matchRanges(of: "plan", in: "🚀 Plan").map { [$0.start, $0.end] },
            [[3, 7]]
        )

        let bookmark = BookmarkDto(
            path: "Shop/Shopping.canvas.json",
            absolutePath: "/tmp/Shop/Shopping.canvas.json",
            name: "Shopping.canvas.json",
            baseName: "Shopping",
            visibleExtension: ".canvas",
            relativeDir: "Shop",
            kind: .canvas,
            bookmarkedAt: "2026-12-05T13:45:12Z",
            exists: true
        )
        let cell = UICollectionViewListCell()
        BookmarksViewController.configure(cell, with: bookmark, filter: "sho")
        let content = try? XCTUnwrap(cell.contentConfiguration as? UIListContentConfiguration)
        let name = content?.attributedText
        let folder = content?.secondaryAttributedText
        XCTAssertEqual(name?.string, "Shopping.canvas")
        XCTAssertNotNil(name?.attribute(.backgroundColor, at: 0, effectiveRange: nil), "Match in the name is highlighted")
        XCTAssertNil(name?.attribute(.backgroundColor, at: 4, effectiveRange: nil), "The rest of the name is not")
        XCTAssertNotNil(folder?.attribute(.backgroundColor, at: 0, effectiveRange: nil), "Match in the folder is highlighted")

        BookmarksViewController.configure(cell, with: bookmark, filter: "")
        let plain = (cell.contentConfiguration as? UIListContentConfiguration)?.attributedText
        XCTAssertNil(plain?.attribute(.backgroundColor, at: 0, effectiveRange: nil), "No filter, no highlight")
    }

    func testShortDatesMatchDesktop() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let now = try XCTUnwrap(BookmarkDateFormatting.date(from: "2026-12-13T18:00:00Z"))

        let today = BookmarkDateFormatting.shortDate("2026-12-13T09:30:00Z", now: now, calendar: calendar)
        let thisYear = BookmarkDateFormatting.shortDate("2026-03-05T09:30:00Z", now: now, calendar: calendar)
        let lastYear = BookmarkDateFormatting.shortDate("2025-03-05T09:30:00Z", now: now, calendar: calendar)

        XCTAssertFalse(today.contains("Dec"), "Today shows only the time")
        XCTAssertFalse(thisYear.contains("2026"))
        XCTAssertTrue(lastYear.contains("2025"))
        XCTAssertEqual(BookmarkDateFormatting.shortDate("not a date"), "")
    }

    /// Writes light and dark screenshots when `BOOKMARKS_SNAPSHOT_DIR` is set.
    func testSnapshot() async throws {
        guard let outDir = ProcessInfo.processInfo.environment["BOOKMARKS_SNAPSHOT_DIR"] else {
            throw XCTSkip("Set BOOKMARKS_SNAPSHOT_DIR to write screenshots")
        }
        let (store, space) = try await makeStoreWithSpace()
        let root = URL(fileURLWithPath: space.path)
        let projects = root.appendingPathComponent("Projects/2026", isDirectory: true)
        try FileManager.default.createDirectory(at: projects, withIntermediateDirectories: true)
        for name in ["Reading list.md", "Groceries.md"] {
            try await store.setBookmarked(true, path: try writeNote(name, in: root).path)
        }
        let board = projects.appendingPathComponent("Roadmap.canvas.json")
        try #"{"cards":[]}"#.write(to: board, atomically: true, encoding: .utf8)
        try await store.setBookmarked(true, path: board.path)
        let gone = try writeNote("Old draft.md", in: projects)
        try await store.setBookmarked(true, path: gone.path)
        try FileManager.default.removeItem(at: gone)
        try await store.setBookmarked(true, path: try writeNote("Ideas.md", in: projects).path)

        let screen = BookmarksViewController(store: store)
        let nav = UINavigationController(rootViewController: screen)
        nav.navigationBar.prefersLargeTitles = true
        let window = host(nav)
        for (style, name, filter): (UIUserInterfaceStyle, String, String) in [
            (.light, "light", ""), (.dark, "dark", ""), (.dark, "dark-filtered", "id"),
        ] {
            screen.setFilterForTesting(filter)
            window.overrideUserInterfaceStyle = style
            window.layoutIfNeeded()
            try? await Task.sleep(nanoseconds: 300_000_000)
            let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            try image.pngData()?.write(to: URL(fileURLWithPath: outDir).appendingPathComponent("bookmarks-\(name).png"))
        }
    }

    // MARK: - Helpers

    private func makeStoreWithSpace() async throws -> (NotesStore, SpaceDto) {
        let spacesParent = tempDir.appendingPathComponent("Spaces", isDirectory: true)
        try FileManager.default.createDirectory(at: spacesParent, withIntermediateDirectories: true)
        let store = NotesStore(
            dataDirectory: tempDir.appendingPathComponent("AppData", isDirectory: true),
            httpFetcher: nil,
            trashProvider: FileManagerTrashProvider { url in try FileManager.default.removeItem(at: url) },
            notificationCenter: NotificationCenter()
        )
        let space = try await store.createSpace(inParent: spacesParent, name: "Personal")
        return (store, space)
    }

    private func writeNote(_ name: String, in folder: URL) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try "# \(name)\n".write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    @discardableResult
    private func host(_ controller: UIViewController) -> UIWindow {
        // A scene-backed window actually renders, which the screenshots need.
        let window: UIWindow
        if let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene {
            window = UIWindow(windowScene: scene)
        } else {
            window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        }
        window.rootViewController = controller
        window.makeKeyAndVisible()
        controller.loadViewIfNeeded()
        window.layoutIfNeeded()
        windows.append(window)
        return window
    }

    /// Lets queued main-actor work (notification observers) run until `condition` holds.
    private func waitUntil(
        timeout: TimeInterval = 2,
        _ condition: () -> Bool,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline {
                XCTFail("Timed out waiting for condition", file: file, line: line)
                return
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    private func flattenMenuActions(_ menu: UIMenu) -> [UIAction] {
        menu.children.flatMap { child -> [UIAction] in
            if let action = child as? UIAction { return [action] }
            if let submenu = child as? UIMenu { return flattenMenuActions(submenu) }
            return []
        }
    }
}
