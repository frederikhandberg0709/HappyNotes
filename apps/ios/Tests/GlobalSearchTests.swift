import XCTest
@testable import HappyNotes

@MainActor
final class GlobalSearchTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("HappyNotesGlobalSearchTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        try super.tearDownWithError()
    }

    func testMultiSpaceSearchPrioritizesOpenSpaceAndFindsFoldersFilesAndUnsavedContent() async throws {
        let store = makeStore()
        let spacesParent = tempDir.appendingPathComponent("Spaces", isDirectory: true)
        try FileManager.default.createDirectory(at: spacesParent, withIntermediateDirectories: true)

        let workSpace = try await store.createSpace(inParent: spacesParent, name: "Work")
        let personalSpace = try await store.createSpace(inParent: spacesParent, name: "Personal")

        // Switch back to Work as the currently open Space.
        try await store.openExistingSpace(workSpace)

        // Work: matching folder + unsaved open note.
        let workFolder = URL(fileURLWithPath: workSpace.path).appendingPathComponent("Design Specs", isDirectory: true)
        try FileManager.default.createDirectory(at: workFolder, withIntermediateDirectories: true)
        let workNoteEntry = try await store.createMarkdownFile(in: workSpace.path)
        let (workNotePath, _) = try await store.renameItem(entry: workNoteEntry, newName: "Roadmap.md")
        let session = try await store.openNoteSession(path: workNotePath)
        defer { store.closeNoteSession(session) }
        _ = try session.setSource(source: "# Roadmap\nFinalize global design tokens.")

        // Personal: matching folder, matching image, matching saved note.
        let personalFolder = URL(fileURLWithPath: personalSpace.path).appendingPathComponent("Home Design", isDirectory: true)
        try FileManager.default.createDirectory(at: personalFolder, withIntermediateDirectories: true)
        let personalImage = personalFolder.appendingPathComponent("DesignSketch.png")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: personalImage)
        let personalNote = URL(fileURLWithPath: personalSpace.path).appendingPathComponent("Kitchen.md")
        try "Cabinet design notes.".write(to: personalNote, atomically: true, encoding: .utf8)

        let response = await store.searchAllSpaces(
            query: "design",
            activeFile: workNotePath,
            currentSpaceOnly: false
        )

        XCTAssertNil(response.error)
        XCTAssertEqual(response.openSpaceName, "Work")
        XCTAssertEqual(response.spaces.count, 2)

        // Open Space ("Work") must be first and marked as open Space.
        let first = response.spaces[0]
        XCTAssertTrue(first.isOpenSpace)
        XCTAssertEqual(first.spaceName, "Work")
        XCTAssertEqual(first.itemMatches.map(\.name), ["Design Specs"])
        XCTAssertTrue(first.itemMatches[0].isDir)
        XCTAssertEqual(first.contentGroups.map(\.name), ["Roadmap.md"])
        XCTAssertEqual(first.contentGroups[0].matchCount, 1)

        // Other Space ("Personal") must be separated in second position.
        let second = response.spaces[1]
        XCTAssertFalse(second.isOpenSpace)
        XCTAssertEqual(second.spaceName, "Personal")
        XCTAssertEqual(second.itemMatches.map(\.name), ["Home Design", "DesignSketch.png"])
        XCTAssertEqual(second.itemMatches[0].kind, .folder)
        XCTAssertEqual(second.itemMatches[1].kind, .image)
        XCTAssertEqual(second.contentGroups.map(\.name), ["Kitchen.md"])

        // Current Space Only restricts results to Work.
        let openOnly = await store.searchAllSpaces(
            query: "design",
            activeFile: workNotePath,
            currentSpaceOnly: true
        )
        XCTAssertEqual(openOnly.spaces.count, 1)
        XCTAssertEqual(openOnly.spaces[0].spaceName, "Work")
    }

    func testSearchViewControllerHandlesMultiSpaceResultsAndRegexErrors() async throws {
        let store = makeStore()
        let spacesParent = tempDir.appendingPathComponent("Spaces", isDirectory: true)
        try FileManager.default.createDirectory(at: spacesParent, withIntermediateDirectories: true)

        let alphaSpace = try await store.createSpace(inParent: spacesParent, name: "Alpha")
        let betaSpace = try await store.createSpace(inParent: spacesParent, name: "Beta")
        try await store.openExistingSpace(alphaSpace)

        try "Only in Beta: supernova".write(
            to: URL(fileURLWithPath: betaSpace.path).appendingPathComponent("Stars.md"),
            atomically: true,
            encoding: .utf8
        )

        let vc = SearchViewController(store: store)
        vc.loadViewIfNeeded()

        let otherOnly = await vc.runGlobalSearchForTesting(query: "supernova")
        XCTAssertNil(otherOnly.error)
        XCTAssertEqual(otherOnly.openSpaceName, "Alpha")
        XCTAssertEqual(otherOnly.spaces.count, 1)
        XCTAssertFalse(otherOnly.spaces[0].isOpenSpace)
        XCTAssertEqual(otherOnly.spaces[0].spaceName, "Beta")

        let regexError = await vc.runGlobalSearchForTesting(query: "[unclosed", useRegex: true)
        XCTAssertNotNil(regexError.error)
        XCTAssertTrue(regexError.spaces.isEmpty)
    }

    func testSearchFileTypeFilterNarrowsResultsAndShowsChips() async throws {
        let store = makeStore()
        let spacesParent = tempDir.appendingPathComponent("Spaces", isDirectory: true)
        try FileManager.default.createDirectory(at: spacesParent, withIntermediateDirectories: true)
        let space = try await store.createSpace(inParent: spacesParent, name: "Studio")
        try await store.openExistingSpace(space)

        let root = URL(fileURLWithPath: space.path)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Comet Folder"), withIntermediateDirectories: true)
        try "Comet sighting log.".write(to: root.appendingPathComponent("Sky.md"), atomically: true, encoding: .utf8)
        try #"{"nodes":[],"edges":[]}"#.write(
            to: root.appendingPathComponent("Comet Board.canvas.json"),
            atomically: true,
            encoding: .utf8
        )
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: root.appendingPathComponent("Comet.png"))
        try Data([0, 0, 0, 0x18]).write(to: root.appendingPathComponent("Comet Flyby.mp4"))

        let vc = SearchViewController(store: store)
        vc.loadViewIfNeeded()

        func names(_ response: MultiSpaceSearchResponseDto) -> Set<String> {
            Set(response.spaces.flatMap { $0.itemMatches.map(\.name) + $0.contentGroups.map(\.name) })
        }

        let all = await vc.runGlobalSearchForTesting(query: "comet")
        XCTAssertEqual(names(all), ["Comet Folder", "Sky.md", "Comet Board.canvas.json", "Comet.png", "Comet Flyby.mp4"])
        XCTAssertEqual(vc.filterChipTitlesForTesting, [])

        let typesMenu = try XCTUnwrap(
            vc.optionsMenuForTesting.children.compactMap { $0 as? UIMenu }.first { $0.title == "File Types" }
        )
        XCTAssertEqual(
            typesMenu.children.compactMap { ($0 as? UIAction)?.title },
            ["All File Types", "Markdown", "Canvas", "Image", "Video"]
        )

        // Several types at once; folders drop out.
        let notesAndVideos = await vc.runGlobalSearchForTesting(query: "comet", fileTypes: [.markdown, .video])
        XCTAssertEqual(names(notesAndVideos), ["Sky.md", "Comet Flyby.mp4"])
        XCTAssertEqual(vc.filterChipTitlesForTesting, ["Markdown", "Video"])
        XCTAssertTrue(vc.optionsButtonIsActiveForTesting)
        let checked = vc.optionsMenuForTesting.children
            .compactMap { $0 as? UIMenu }
            .first { $0.title == "File Types" }?
            .children.compactMap { $0 as? UIAction }
            .filter { $0.state == .on }
            .map(\.title)
        XCTAssertEqual(checked, ["Markdown", "Video"])

        let images = await vc.runGlobalSearchForTesting(query: "comet", fileTypes: [.image])
        XCTAssertEqual(names(images), ["Comet.png"])

        // No results for the selected types offers to show every type again.
        let none = await vc.runGlobalSearchForTesting(query: "sighting", fileTypes: [.canvas])
        XCTAssertTrue(none.spaces.isEmpty)
        let empty = try XCTUnwrap(vc.emptyStateForTesting)
        XCTAssertEqual(empty.secondaryText, "No matching Canvas files.")
        XCTAssertEqual(empty.button.title, "Show All File Types")
    }

    func testSubfolderChainBuildsAncestorsFromSpaceRoot() {
        let root = "/private/tmp/Spaces/Work"
        let nested = "/private/tmp/Spaces/Work/Projects/iOS/Search"
        let chain = MainSplitViewController.subfolderChain(fromSpaceRoot: root, toDirectory: nested)
        XCTAssertEqual(
            chain,
            [
                "/private/tmp/Spaces/Work/Projects",
                "/private/tmp/Spaces/Work/Projects/iOS",
                "/private/tmp/Spaces/Work/Projects/iOS/Search",
            ]
        )
        XCTAssertTrue(MainSplitViewController.subfolderChain(fromSpaceRoot: root, toDirectory: root).isEmpty)
    }

    func testHighlightedFileNameAndSnippetRespectUtf16RangesWithEmoji() {
        // "🚀 " is 3 UTF-16 code units (2 for 🚀 + 1 for space), "Plan" is 3..<7.
        let attributed = FileDisplayFormatting.attributedHighlightedFileName(
            baseName: "🚀 Plan",
            visibleExtension: ".md",
            baseMatches: [TextRangeDto(start: 3, end: 7)],
            extensionMatches: []
        )
        XCTAssertEqual(attributed.string, "🚀 Plan.md")
        XCTAssertNotNil(attributed.attribute(.backgroundColor, at: 3, effectiveRange: nil))
        XCTAssertNil(attributed.attribute(.backgroundColor, at: 0, effectiveRange: nil))

        let snippet = FileDisplayFormatting.attributedHighlightedSnippet(
            snippet: "Launch 🚀 search today",
            highlightStart: 10,
            highlightEnd: 16
        )
        XCTAssertEqual(snippet.string, "Launch 🚀 search today")
        XCTAssertNotNil(snippet.attribute(.backgroundColor, at: 10, effectiveRange: nil))
        XCTAssertNil(snippet.attribute(.backgroundColor, at: 0, effectiveRange: nil))
    }

    func testSearchUIHierarchyRendersOnCurrentDeviceInLightAndDarkMode() async throws {
        let store = makeStore()
        let spacesParent = tempDir.appendingPathComponent("Spaces", isDirectory: true)
        try FileManager.default.createDirectory(at: spacesParent, withIntermediateDirectories: true)

        let workSpace = try await store.createSpace(inParent: spacesParent, name: "Work")
        let personalSpace = try await store.createSpace(inParent: spacesParent, name: "Personal")
        let archiveSpace = try await store.createSpace(inParent: spacesParent, name: "Archive")
        try await store.setSpaceEmoji(folder: workSpace.path, emoji: "💼")
        try await store.setSpaceEmoji(folder: personalSpace.path, emoji: "🏡")
        try await store.setSpaceEmoji(folder: archiveSpace.path, emoji: "📦")
        try await store.openExistingSpace(workSpace)

        // Work (Open Space)
        try FileManager.default.createDirectory(
            at: URL(fileURLWithPath: workSpace.path).appendingPathComponent("Design System", isDirectory: true),
            withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(
            at: URL(fileURLWithPath: workSpace.path).appendingPathComponent("Assets", isDirectory: true),
            withIntermediateDirectories: true
        )
        try Data([0x89, 0x50, 0x4E, 0x47]).write(
            to: URL(fileURLWithPath: workSpace.path).appendingPathComponent("Assets/Design Mockup.png")
        )
        try "# Design Guidelines\nUse clean, minimal design tokens across every iOS screen.\nVerify design spacing in light and dark mode.".write(
            to: URL(fileURLWithPath: workSpace.path).appendingPathComponent("Design Notes.md"),
            atomically: true,
            encoding: .utf8
        )
        try "Q4 Launch Plan\nFinalize global search design and verify on iPad.".write(
            to: URL(fileURLWithPath: workSpace.path).appendingPathComponent("Roadmap.md"),
            atomically: true,
            encoding: .utf8
        )

        // Personal (Other Space 1)
        try FileManager.default.createDirectory(
            at: URL(fileURLWithPath: personalSpace.path).appendingPathComponent("Home Design", isDirectory: true),
            withIntermediateDirectories: true
        )
        try "Living room lighting design ideas and fabric swatches.".write(
            to: URL(fileURLWithPath: personalSpace.path).appendingPathComponent("Apartment.md"),
            atomically: true,
            encoding: .utf8
        )

        // Archive (Other Space 2)
        try "Legacy v1 design archive.".write(
            to: URL(fileURLWithPath: archiveSpace.path).appendingPathComponent("OldSpec.md"),
            atomically: true,
            encoding: .utf8
        )

        let rootTab = RootTabBarController(store: store)
        let searchVC = rootTab.searchViewController
        let nav = UINavigationController(rootViewController: searchVC)
        nav.navigationBar.prefersLargeTitles = true

        guard let windowScene = UIApplication.shared.connectedScenes.first as? UIWindowScene else {
            XCTFail("No active window scene")
            return
        }
        let window = UIWindow(windowScene: windowScene)
        window.rootViewController = nav
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        let response = await searchVC.runGlobalSearchForTesting(query: "design")
        XCTAssertEqual(response.spaces.count, 3)
        XCTAssertTrue(response.spaces[0].isOpenSpace)
        XCTAssertFalse(response.spaces[1].isOpenSpace)
        XCTAssertFalse(response.spaces[2].isOpenSpace)

        searchVC.navigationItem.searchController?.searchBar.text = "design"

        if let outDir = ProcessInfo.processInfo.environment["SEARCH_SNAPSHOT_DIR"] {
            let deviceTag = UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone"
            for (style, name): (UIUserInterfaceStyle, String) in [(.light, "light"), (.dark, "dark")] {
                window.overrideUserInterfaceStyle = style
                window.layoutIfNeeded()
                try? await Task.sleep(nanoseconds: 150_000_000)
                let renderer = UIGraphicsImageRenderer(bounds: window.bounds)
                let image = renderer.image { _ in
                    window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
                }
                let outURL = URL(fileURLWithPath: outDir)
                    .appendingPathComponent("search-\(deviceTag)-\(name).png")
                try image.pngData()?.write(to: outURL)
            }
        }
    }

    func testSearchResultOpensInSearchTabAndBackReturnsToResults() async throws {
        let store = makeStore()
        let spacesParent = tempDir.appendingPathComponent("Spaces", isDirectory: true)
        try FileManager.default.createDirectory(at: spacesParent, withIntermediateDirectories: true)
        let space = try await store.createSpace(inParent: spacesParent, name: "Notes")
        let noteURL = URL(fileURLWithPath: space.path).appendingPathComponent("Ideas.md")
        try "# Ideas\nfind me\n".write(to: noteURL, atomically: true, encoding: .utf8)
        let entry = FileEntryDto(
            name: "Ideas.md",
            baseName: "Ideas",
            visibleExtension: ".md",
            path: noteURL.path,
            fileUrl: noteURL.absoluteString,
            isDir: false,
            kind: .markdown
        )

        let root = RootTabBarController(store: store)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = root
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        let searchVC = root.searchViewController
        searchVC.loadViewIfNeeded()
        let navigation = try XCTUnwrap(searchVC.navigationController)

        root.searchViewController(searchVC, didSelectFile: entry, inSpacePath: space.path, highlightRange: NSRange(location: 8, length: 4))

        // The result opens on top of Search, not in the Files tab.
        let editor = try XCTUnwrap(navigation.topViewController as? NoteEditorViewController)
        XCTAssertEqual(BookmarkManager.normalizePath(editor.notePath), BookmarkManager.normalizePath(noteURL.path))
        XCTAssertNil(root.filesController.activeDocumentPath)
        XCTAssertEqual(
            root.searchViewControllerActiveDocumentPath(searchVC).map(BookmarkManager.normalizePath),
            BookmarkManager.normalizePath(noteURL.path)
        )

        // Selecting it again reuses the open editor instead of stacking a second one.
        root.searchViewController(searchVC, didSelectFile: entry, inSpacePath: space.path, highlightRange: nil)
        XCTAssertEqual(navigation.viewControllers.count, 2)

        // A note is open in one tab at a time: opening it in Files closes it here.
        root.filesController.openSearchResultFile(entry, inSpacePath: space.path, highlightRange: nil)
        XCTAssertTrue(navigation.topViewController === searchVC)
        XCTAssertNotNil(root.filesController.activeDocumentPath)

        // And opening it from Search again closes it in Files (once the Files
        // document column has finished animating in).
        root.searchViewController(searchVC, didSelectFile: entry, inSpacePath: space.path, highlightRange: nil)
        let deadline = Date().addingTimeInterval(2)
        while root.filesController.activeDocumentPath != nil, Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertNil(root.filesController.activeDocumentPath)
        XCTAssertEqual(navigation.viewControllers.count, 2)

        navigation.popViewController(animated: false)
        XCTAssertTrue(navigation.topViewController === searchVC)
    }

    private func makeStore() -> NotesStore {
        let dataDir = tempDir.appendingPathComponent("AppData-\(UUID().uuidString)", isDirectory: true)
        return NotesStore(
            dataDirectory: dataDir,
            httpFetcher: nil,
            trashProvider: FileManagerTrashProvider(),
            notificationCenter: NotificationCenter()
        )
    }
}
