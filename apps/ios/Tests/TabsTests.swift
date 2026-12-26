import XCTest
@testable import HappyNotes

/// Document tabs in the Files tab: opening files in the selected or a new tab,
/// the tab overview, the iPad tab strip, Open Quickly, previews, and one editor
/// per note across the Files, Search and Bookmarks tabs.
@MainActor
final class TabsTests: XCTestCase {
    private var tempDir: URL!
    private var windows: [UIWindow] = []

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("HappyNotesTabsTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        for window in windows {
            window.rootViewController?.dismiss(animated: false)
            window.isHidden = true
            window.rootViewController = nil
        }
        windows = []
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        try super.tearDownWithError()
    }

    func testFilesOpensInSelectedTabAndOpenInNewTabAddsOne() async throws {
        let (store, space) = try await makeStoreWithSpace()
        let ideas = try entry(for: writeNote("Ideas.md", in: space), store: store)
        let plan = try entry(for: writeNote("Plan.md", in: space), store: store)
        let paper = try entry(for: writeFile("Paper.pdf", in: space), store: store)

        let root = RootTabBarController(store: store)
        host(root)
        let files = root.filesController

        // Tapping a file opens it in the selected tab; the next file replaces it.
        files.fileBrowser(files.fileBrowser, didSelectFile: ideas, inSpace: space)
        try await settle(files)
        XCTAssertEqual(store.tabsState().tabs.map(\.title), ["Ideas.md"])
        XCTAssertEqual(normalized(files.activeDocumentPath), normalized(ideas.path))
        XCTAssertNotNil(files.documentContainer?.tabID)

        files.fileBrowser(files.fileBrowser, didSelectFile: plan, inSpace: space)

        try await settle(files)
        XCTAssertEqual(store.tabsState().tabs.map(\.title), ["Plan.md"])
        XCTAssertEqual(normalized(files.activeDocumentPath), normalized(plan.path))

        // Open in New Tab keeps the current tab.
        files.fileBrowser(files.fileBrowser, didRequestOpenInNewTab: ideas, inSpace: space)
        try await settle(files)
        let state = store.tabsState()
        XCTAssertEqual(state.tabs.map(\.title), ["Plan.md", "Ideas.md"])
        XCTAssertEqual(state.selectedTabId, state.tabs[1].id)
        XCTAssertEqual(normalized(files.activeDocumentPath), normalized(ideas.path))

        // A file that is already open selects its tab instead of opening twice.
        files.fileBrowser(files.fileBrowser, didRequestOpenInNewTab: plan, inSpace: space)
        try await settle(files)
        XCTAssertEqual(store.tabsState().tabs.count, 2)
        XCTAssertEqual(store.tabsState().selectedTabId, state.tabs[0].id)

        // Files that can't be tabs open in file details without changing the tabs.
        files.fileBrowser(files.fileBrowser, didSelectFile: paper, inSpace: space)
        try await settle(files)
        XCTAssertEqual(store.tabsState().tabs.count, 2)
        XCTAssertNil(files.documentContainer?.tabID)
        XCTAssertTrue(files.documentContainer?.content is DocumentDetailViewController)

        // The tabs button counts the tabs.
        let button = files.makeTabsButton()
        XCTAssertEqual(button.tabCount, 2)
        XCTAssertEqual(button.accessibilityValue, "2 tabs")
        XCTAssertTrue(files.documentContainer?.navigationItem.rightBarButtonItems?.first is TabsBarButtonItem)
    }

    func testOverviewSelectsClosesAndReordersTabs() async throws {
        let (store, space) = try await makeStoreWithSpace()
        let names = ["A.md", "B.md", "C.md"]
        let entries = try names.map { try entry(for: writeNote($0, in: space), store: store) }

        let root = RootTabBarController(store: store)
        host(root)
        let files = root.filesController
        for item in entries {
            files.openFile(item, inSpace: space, placement: .newTab)
            try await settle(files)
        }
        XCTAssertEqual(store.tabsState().tabs.map(\.title), names)

        files.showTabOverview()
        let overview = try XCTUnwrap(files.tabOverview)
        overview.loadViewIfNeeded()
        XCTAssertEqual(overview.displayedTabIDs, store.tabsState().tabs.map(\.id))
        XCTAssertEqual(overview.navigationItem.title, "3 Tabs")

        // Close the selected tab (C): the one before it is selected.
        let ids = store.tabsState().tabs.map(\.id)
        files.tabActions(closeTabs: [ids[2]])
        try await settle(files)
        try await waitUntil { overview.displayedTabIDs == [ids[0], ids[1]] }
        XCTAssertEqual(store.tabsState().selectedTabId, ids[1])
        XCTAssertEqual(overview.navigationItem.title, "2 Tabs")

        // Reorder, then pick A: the overview closes and A's note shows.
        files.tabActions(moveTabFrom: 1, to: 0)
        try await settle(files)
        try await waitUntil { overview.displayedTabIDs == [ids[1], ids[0]] }
        files.tabActions(selectTab: ids[0])
        try await settle(files)
        XCTAssertNil(files.tabOverview)
        XCTAssertEqual(normalized(files.activeDocumentPath), normalized(entries[0].path))

        // Close Other Tabs, then Close All Tabs.
        files.tabActions(closeOtherTabsThan: ids[0])
        try await settle(files)
        XCTAssertEqual(store.tabsState().tabs.map(\.id), [ids[0]])
        files.tabActionsCloseAll()
        try await settle(files)
        XCTAssertTrue(store.tabsState().tabs.isEmpty)
        XCTAssertTrue(store.tabsState().isHomeSelected)
        XCTAssertNil(files.activeDocumentPath)
    }

    func testEachTabHasItsOwnHistoryInTheDocumentColumn() async throws {
        let (store, space) = try await makeStoreWithSpace()
        let a = try entry(for: writeNote("A.md", in: space), store: store)
        let b = try entry(for: writeNote("B.md", in: space), store: store)
        let c = try entry(for: writeNote("C.md", in: space), store: store)
        let x = try entry(for: writeNote("X.md", in: space), store: store)

        let root = RootTabBarController(store: store)
        host(root)
        let files = root.filesController
        let titles = { files.documentStack.map { URL(fileURLWithPath: $0.documentPath ?? "").lastPathComponent } }

        // Opening files in the same tab stacks them; only the top is loaded.
        files.openFile(a, inSpace: space, placement: .selectedTab)
        try await settle(files)
        files.openFile(b, inSpace: space, placement: .selectedTab)
        files.openFile(c, inSpace: space, placement: .selectedTab)
        try await settle(files)
        XCTAssertEqual(titles(), ["A.md", "B.md", "C.md"])
        let firstTab = store.tabsState().selectedTabId
        try await waitUntil { files.documentStack.dropLast().allSatisfy { !$0.isViewLoaded } }
        XCTAssertEqual(files.documentStack[1].content.navigationItem.title, "B")

        // Another tab has its own history.
        files.openFile(x, inSpace: space, placement: .newTab)
        try await settle(files)
        XCTAssertEqual(titles(), ["X.md"])

        // Back in the first tab's column moves that tab back in Rust.
        files.tabActions(selectTab: firstTab)
        try await settle(files)
        XCTAssertEqual(titles(), ["A.md", "B.md", "C.md"])
        files.documentNavigation.popViewController(animated: false)
        try await settle(files)
        try await waitUntil {
            store.tabsState().tabs.first { $0.id == firstTab }?.title == "B.md"
        }
        let tab = try XCTUnwrap(store.tabsState().tabs.first { $0.id == firstTab })
        XCTAssertEqual(tab.back.map(\.title), ["A.md"])
        XCTAssertEqual(tab.forward.map(\.title), ["C.md"])
        XCTAssertEqual(normalized(files.activeDocumentPath), normalized(b.path))

        // Forward (⌘]) pushes C again; Back (⌘[) pops it.
        files.stepSelectedTabHistory(forward: true)
        try await settle(files)
        XCTAssertEqual(titles(), ["A.md", "B.md", "C.md"])
        files.stepSelectedTabHistory(forward: false)
        try await settle(files)
        XCTAssertEqual(titles(), ["A.md", "B.md"])

        // The other tab's history is untouched.
        let other = try XCTUnwrap(store.tabsState().tabs.first { $0.id != firstTab })
        XCTAssertTrue(other.back.isEmpty)
        XCTAssertEqual(other.title, "X.md")
    }

    func testBackFromFirstDocumentReturnsTabToFilesOnIPhone() async throws {
        let (store, space) = try await makeStoreWithSpace()
        let a = try entry(for: writeNote("A.md", in: space), store: store)
        let b = try entry(for: writeNote("B.md", in: space), store: store)

        let root = RootTabBarController(store: store)
        host(root)
        let files = root.filesController
        try XCTSkipUnless(files.isCollapsed, "Back to the Files list only exists on iPhone")
        let selectedTab = { try XCTUnwrap(store.tabsState().tabs.first { $0.id == store.tabsState().selectedTabId }) }

        files.openFile(a, inSpace: space, placement: .selectedTab)
        try await settle(files)
        let tabID = try selectedTab().id
        XCTAssertNotNil(files.documentNavigation.view.window)

        // Show in Files reveals the list without leaving the tab's file.
        files.tabActions(showTabInFiles: tabID)
        try await settle(files)
        XCTAssertNil(files.documentNavigation.view.window)
        XCTAssertEqual(try selectedTab().title, "A.md")

        // Back from the tab's only document returns the tab to the Files list.
        files.tabActions(selectTab: tabID)
        try await settle(files)
        XCTAssertNotNil(files.documentNavigation.view.window)
        files.filesNavigation.popViewController(animated: false)
        try await settle(files)
        try await waitUntil { (try? selectedTab().kind) == .empty }
        let tab = try selectedTab()
        XCTAssertEqual(tab.id, tabID)
        XCTAssertNil(tab.path)
        XCTAssertEqual(tab.forward.map(\.title), ["A.md"])
        XCTAssertNil(files.activeDocumentPath)

        // Its preview is the Files list it shows now, not the note it left.
        let style = files.traitCollection.userInterfaceStyle
        XCTAssertNil(TabThumbnailStore.shared.snapshot(forTab: tabID, style: style))
        files.saveOpenNoteIfNeeded()
        XCTAssertNotNil(TabThumbnailStore.shared.snapshot(forTab: tabID, style: style))

        // Selecting the tab shows the Files list, not the file just left.
        files.tabActions(selectTab: tabID)
        try await settle(files)
        XCTAssertNil(files.documentNavigation.view.window)
        XCTAssertNil(files.activeDocumentPath)

        // A file opened from there fills the tab with a fresh history.
        files.openFile(b, inSpace: space, placement: .selectedTab)
        try await settle(files)
        let filled = try selectedTab()
        XCTAssertEqual(filled.id, tabID)
        XCTAssertEqual(filled.title, "B.md")
        XCTAssertTrue(filled.back.isEmpty)
        XCTAssertTrue(filled.forward.isEmpty)
        XCTAssertEqual(files.documentStack.map { normalized($0.documentPath) }, [normalized(b.path)])
    }

    func testBackButtonGoesBackOneFileOnIPhone() async throws {
        let (store, space) = try await makeStoreWithSpace()
        let note = try entry(for: writeNote("A.md", in: space), store: store)
        let canvasPath = try await store.createCanvasFile(in: space.path).path
        let canvas = try XCTUnwrap(try notesListDirectory(space.path).first {
            normalized($0.path) == normalized(canvasPath)
        })

        let root = RootTabBarController(store: store)
        host(root)
        let files = root.filesController
        try XCTSkipUnless(files.isCollapsed, "The document column sits inside the Files stack only on iPhone")
        let titles = { files.documentStack.map { URL(fileURLWithPath: $0.documentPath ?? "").lastPathComponent } }

        // A note opened from a canvas object stacks on the canvas.
        files.openFile(canvas, inSpace: space, placement: .selectedTab)
        try await settle(files)
        let canvasScreen = try XCTUnwrap(files.documentContainer?.content as? CanvasViewController)
        files.canvasViewController(canvasScreen, didRequestOpenFileAt: note.path, kind: .markdown)
        try await settle(files)
        XCTAssertEqual(titles(), [canvas.name, "A.md"])

        // The Back button returns to the canvas, not to the Files list.
        try tapBackButton(in: files)
        try await settle(files)
        XCTAssertNotNil(files.documentNavigation.view.window)
        XCTAssertEqual(titles(), [canvas.name])
        try await waitUntil { store.tabsState().tabs.first?.title == canvas.name }

        // From the tab's first file, Back returns to the Files list.
        try tapBackButton(in: files)
        try await settle(files)
        XCTAssertNil(files.documentNavigation.view.window)
        try await waitUntil { store.tabsState().tabs.first?.kind == .empty }
    }

    /// Taps the Back button UIKit shows in the Files navigation bar, which holds
    /// the document column's items on iPhone.
    private func tapBackButton(in files: MainSplitViewController) throws {
        func find(_ view: UIView) -> UIControl? {
            if let control = view as? UIControl,
               view.subviews.contains(where: { String(describing: type(of: $0)) == "BackButtonMaskView" })
            {
                return control
            }
            return view.subviews.lazy.compactMap(find).first
        }
        let navigationBar = files.filesNavigation.navigationBar
        navigationBar.layoutIfNeeded()
        let button = try XCTUnwrap(find(navigationBar), "No Back button in the navigation bar")
        button.sendActions(for: .touchUpInside)
    }

    func testNewTabOpensEmptyTabAndOpenQuicklyFillsIt() async throws {
        let (store, space) = try await makeStoreWithSpace()
        let ideas = try entry(for: writeNote("Ideas.md", in: space), store: store)
        _ = try writeNote("Roadmap.md", in: space)

        let root = RootTabBarController(store: store)
        host(root)
        let files = root.filesController
        files.openFile(ideas, inSpace: space, placement: .selectedTab)
        try await settle(files)

        // Open Quickly lists the open tab first, marked Active.
        await store.refreshQuickOpenFromTabs(activeFile: ideas.path)
        let quickOpen = QuickOpenViewController(store: store, activeFile: ideas.path, spaceName: space.name)
        quickOpen.loadViewIfNeeded()
        quickOpen.runQuery()
        let first = try XCTUnwrap(quickOpen.hits.first)
        XCTAssertEqual(first.name, "Ideas.md")
        XCTAssertEqual(QuickOpenViewController.badge(for: first), "Active")
        let roadmap = try XCTUnwrap(quickOpen.hits.first { $0.name == "Roadmap.md" })

        // New Tab adds an empty tab; picking a file in Open Quickly fills it.
        files.tabActionsNewTab()
        try await settle(files)
        let afterNew = store.tabsState()
        XCTAssertEqual(afterNew.tabs.count, 2)
        XCTAssertEqual(afterNew.tabs.last?.kind, .empty)
        let emptyID = afterNew.selectedTabId

        var picked: QuickOpenHitDto?
        quickOpen.onOpen = { picked = $0 }
        quickOpen.onOpen?(roadmap)
        let hit = try XCTUnwrap(picked)
        files.openFile(
            FileEntryDto(
                name: hit.name,
                baseName: hit.baseName,
                visibleExtension: hit.visibleExtension,
                path: try XCTUnwrap(hit.path),
                fileUrl: hit.url,
                isDir: false,
                kind: .markdown
            ),
            inSpace: space,
            placement: .reuse
        )
        try await settle(files)
        let filled = store.tabsState()
        XCTAssertEqual(filled.tabs.map(\.title), ["Ideas.md", "Roadmap.md"])
        XCTAssertEqual(filled.selectedTabId, emptyID)
        XCTAssertEqual(filled.tabs.last?.kind, .note)
    }

    func testNoteIsOpenInOneTabAtATimeAcrossSearchAndFiles() async throws {
        let (store, space) = try await makeStoreWithSpace()
        let ideas = try entry(for: writeNote("Ideas.md", in: space), store: store)

        let root = RootTabBarController(store: store)
        host(root)
        let files = root.filesController
        let search = root.searchViewController
        search.loadViewIfNeeded()
        let searchNavigation = try XCTUnwrap(search.navigationController)

        files.openFile(ideas, inSpace: space, placement: .selectedTab)

        try await settle(files)
        XCTAssertNotNil(files.activeDocumentPath)

        // Opening it from Search closes the Files editor; the tab stays.
        root.searchViewController(search, didSelectFile: ideas, inSpacePath: space.path, highlightRange: nil)
        try await settle(files)
        XCTAssertNil(files.activeDocumentPath)
        XCTAssertEqual(store.tabsState().tabs.count, 1)
        XCTAssertTrue(searchNavigation.topViewController is NoteEditorViewController)

        // Selecting the tab again reopens it in Files and closes it in Search.
        files.tabActions(selectTab: store.tabsState().tabs[0].id)
        try await settle(files)
        XCTAssertNotNil(files.activeDocumentPath)
        XCTAssertTrue(searchNavigation.topViewController === search)

        // "Open in New Tab" from Search switches to Files and adds a tab there.
        let plan = try entry(for: writeNote("Plan.md", in: space), store: store)
        root.searchViewController(search, didRequestOpenInNewTab: plan, inSpacePath: space.path, highlightRange: nil)
        try await settle(files)
        XCTAssertEqual(store.tabsState().tabs.map(\.title), ["Ideas.md", "Plan.md"])
        XCTAssertEqual(normalized(files.activeDocumentPath), normalized(plan.path))
    }

    func testTabsFollowRenameAndTrash() async throws {
        let (store, space) = try await makeStoreWithSpace()
        let ideas = try entry(for: writeNote("Ideas.md", in: space), store: store)
        let plan = try entry(for: writeNote("Plan.md", in: space), store: store)

        let root = RootTabBarController(store: store)
        host(root)
        let files = root.filesController
        files.openFile(ideas, inSpace: space, placement: .newTab)
        try await settle(files)
        files.openFile(plan, inSpace: space, placement: .newTab)

        let renamed = try await store.renameItem(entry: ideas, newName: "Thoughts")
        XCTAssertEqual(store.tabsState().tabs.map(\.title), [URL(fileURLWithPath: renamed.newPath).lastPathComponent, "Plan.md"])

        try await store.trashItem(path: plan.path)
        try await waitUntil { self.normalized(files.activeDocumentPath) == self.normalized(renamed.newPath) }
        XCTAssertEqual(store.tabsState().tabs.count, 1)
    }

    func testTabStripShowsInRegularWidthAndReflectsTabs() async throws {
        let (store, space) = try await makeStoreWithSpace()
        let ideas = try writeNote("Ideas.md", in: space)
        let plan = try writeNote("Plan.md", in: space)
        try store.openFileTab(path: ideas.path, placement: .newTab)
        try store.openFileTab(path: plan.path, placement: .newTab)

        let container = DocumentTabContainerViewController(
            content: EmptyTabViewController(),
            tabID: nil,
            documentPath: nil,
            store: store,
            actions: nil,
            tabsButton: UIBarButtonItem()
        )
        container.traitOverrides.horizontalSizeClass = .regular
        let navigation = UINavigationController(rootViewController: container)
        let window = host(navigation)
        window.layoutIfNeeded()
        container.view.layoutIfNeeded()

        let strip = try XCTUnwrap(container.tabStrip)
        XCTAssertFalse(strip.isHidden)
        XCTAssertEqual(strip.displayedTabIDs, store.tabsState().tabs.map(\.id))
        XCTAssertEqual(strip.selectedTabID, store.tabsState().selectedTabId)
        XCTAssertEqual(container.content.additionalSafeAreaInsets.top, DocumentTabStripView.height)

        store.closeTabs(ids: [store.tabsState().tabs[0].id])
        try await waitUntil { strip.displayedTabIDs.count == 1 }

        container.traitOverrides.horizontalSizeClass = .compact
        container.view.setNeedsLayout()
        container.view.layoutIfNeeded()
        XCTAssertTrue(strip.isHidden)
        XCTAssertEqual(container.content.additionalSafeAreaInsets.top, 0)
    }

    func testWhereUsedLayouts() async throws {
        let (store, space) = try await makeStoreWithSpace()
        let media = try entry(for: writeFile("Photo.png", in: space), store: store)
        let image = UIGraphicsImageRenderer(size: CGSize(width: 120, height: 200)).image { context in
            UIColor.blue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 120, height: 200))
        }
        let sheet = MediaUsagesViewController(store: store, media: media, space: space) { _ in }
        let navigation = UINavigationController(rootViewController: sheet)
        navigation.isToolbarHidden = false
        let hostController = UIViewController()
        host(hostController)
        for name in ["First.md", "Second.md"] {
            let note = try writeNote(name, in: space)
            try "![](Photo.png)".write(to: note, atomically: true, encoding: .utf8)
            TabThumbnailStore.shared.store(image, forPath: note.path, style: hostController.traitCollection.userInterfaceStyle)
        }
        hostController.present(navigation, animated: false)
        let collection = try XCTUnwrap(sheet.collectionView)
        try await waitUntil { collection.visibleCells.count == 2 }
        let toggleItem = try XCTUnwrap(sheet.toolbarItems?.first { $0.customView is UISegmentedControl })
        if #available(iOS 26.0, *) {
            XCTAssertTrue(toggleItem.hidesSharedBackground)
        }
        let toggle = try XCTUnwrap(toggleItem.customView as? UISegmentedControl)
        try await waitUntil { toggle.window != nil }
        let toggleFrame = toggle.convert(toggle.bounds, to: navigation.view)
        XCTAssertGreaterThan(toggleFrame.midY, navigation.view.bounds.height * 0.75)
        let first = IndexPath(item: 0, section: 0)
        let second = IndexPath(item: 1, section: 0)
        let row = try XCTUnwrap(collection.cellForItem(at: first))
        func filenameGap() throws -> CGFloat {
            let header = try XCTUnwrap(collection.supplementaryView(
                forElementKind: UICollectionView.elementKindSectionHeader, at: first
            ))
            let label = try XCTUnwrap(header.firstSubview(ofType: UILabel.self))
            let item = try XCTUnwrap(collection.layoutAttributesForItem(at: first))
            return item.frame.minY - label.convert(label.bounds, to: collection).maxY
        }
        let listGap = try filenameGap()
        // UIKit can add a few points of vertical padding around the label.
        XCTAssertGreaterThanOrEqual(listGap, 7)
        XCTAssertLessThanOrEqual(listGap, 14)
        XCTAssertLessThan(row.bounds.height, 120)
        XCTAssertTrue(row.contentView.firstSubview(ofType: UIImageView.self)?.image === image)
        toggle.selectedSegmentIndex = 1
        toggle.sendActions(for: .valueChanged)
        collection.layoutIfNeeded()
        let card = try XCTUnwrap(collection.layoutAttributesForItem(at: first))
        XCTAssertEqual(try filenameGap(), listGap, accuracy: 1)
        XCTAssertGreaterThan(card.size.height, 160)
        let gridCell = try XCTUnwrap(collection.cellForItem(at: first))
        let preview = try XCTUnwrap(gridCell.contentView.firstSubview(ofType: UIImageView.self))
        let surface = try XCTUnwrap(preview.superview)
        // Sample the rendered corner to catch a rectangular UIKit highlight behind the card.
        func cornerAlpha() throws -> UInt8 {
            let pixel = try XCTUnwrap(CGContext(
                data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            gridCell.layer.render(in: pixel)
            return try XCTUnwrap(pixel.data).load(fromByteOffset: 3, as: UInt8.self)
        }
        XCTAssertEqual(try cornerAlpha(), 0)
        XCTAssertTrue(surface.clipsToBounds)
        XCTAssertEqual(surface.layer.cornerRadius, 18)
        gridCell.isHighlighted = true
        gridCell.layoutIfNeeded()
        XCTAssertEqual(try cornerAlpha(), 0)
        XCTAssertEqual(surface.layer.cornerRadius, 18)
        XCTAssertFalse(gridCell.automaticallyUpdatesBackgroundConfiguration)
        if !UIAccessibility.isReduceMotionEnabled {
            XCTAssertEqual(surface.transform, CGAffineTransform(scaleX: 0.96, y: 0.96))
        }
        gridCell.isHighlighted = false
        XCTAssertEqual(surface.transform, .identity)
        XCTAssertTrue(preview.image === image)
        XCTAssertGreaterThan(preview.bounds.height, 100)
        if sheet.traitCollection.userInterfaceIdiom == .phone {
            let next = try XCTUnwrap(collection.layoutAttributesForItem(at: second))
            XCTAssertGreaterThan(next.frame.minY, card.frame.maxY)
        }
        toggle.selectedSegmentIndex = 0
        toggle.sendActions(for: .valueChanged)
        collection.layoutIfNeeded()
        XCTAssertLessThan(try XCTUnwrap(collection.layoutAttributesForItem(at: first)).size.height, 120)
    }

    func testSpaceMediaPickerKeepsFoldersAndSelectionAcrossLayouts() async throws {
        let key = SpaceMediaPickerViewController.gridDefaultsKey
        let previous = UserDefaults.standard.object(forKey: key)
        defer { UserDefaults.standard.set(previous, forKey: key) }
        UserDefaults.standard.removeObject(forKey: key)
        let (store, space) = try await makeStoreWithSpace()
        let folder = URL(fileURLWithPath: space.path).appendingPathComponent("Assets")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let png = UIGraphicsImageRenderer(size: CGSize(width: 120, height: 200)).pngData { context in
            UIColor.blue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 120, height: 200))
        }
        let used = folder.appendingPathComponent("Portrait.png")
        try png.write(to: used)
        // A different file with the same name must not inherit the badge.
        try png.write(to: folder.deletingLastPathComponent().appendingPathComponent("Portrait.png"))
        let root = UIViewController()
        host(root)
        let navigation = SpaceMediaPickerViewController.makePresentation(
            store: store, spaceRootPath: space.path, spaceName: space.name,
            canvasPaths: [used.path],
            onPick: { _ in }, onImportFromPhotos: { _ in }, onOpenInNewTab: { _, _ in }
        )
        navigation.sheetPresentationController?.selectedDetentIdentifier = .large
        root.present(navigation, animated: false)
        let picker = try XCTUnwrap(navigation.viewControllers.first as? SpaceMediaPickerViewController)
        let collection = try XCTUnwrap(picker.view.firstSubview(ofType: UICollectionView.self))
        let toggle = try XCTUnwrap(picker.toolbarItems?.first?.customView as? UISegmentedControl)
        XCTAssertEqual(toggle.selectedSegmentIndex, 0)
        let assets = IndexPath(item: 0, section: 0)
        let portrait = IndexPath(item: 1, section: 0)
        try await waitUntil { collection.cellForItem(at: assets)?.accessibilityLabel == "Assets" }
        picker.collectionView(collection, didSelectItemAt: assets)
        try await waitUntil { collection.cellForItem(at: portrait)?.accessibilityLabel == "Portrait.png, On Canvas" }
        let unused = IndexPath(item: 2, section: 0)
        XCTAssertEqual(collection.cellForItem(at: unused)?.accessibilityLabel, "Portrait.png")
        let row = try XCTUnwrap(collection.cellForItem(at: portrait) as? UICollectionViewListCell)
        XCTAssertEqual(row.accessories.count, 2)

        toggle.selectedSegmentIndex = 1
        toggle.sendActions(for: .valueChanged)
        collection.layoutIfNeeded()
        XCTAssertTrue(UserDefaults.standard.bool(forKey: key))
        let card = try XCTUnwrap(collection.cellForItem(at: portrait) as? FilePreviewCell)
        XCTAssertEqual(card.accessibilityLabel, "Portrait.png, Assets, On Canvas")
        let preview = try XCTUnwrap(card.contentView.firstSubview(ofType: UIImageView.self))
        try await waitUntil { preview.image?.isSymbolImage == false }
        XCTAssertGreaterThan(preview.bounds.height, 100)
        XCTAssertEqual(preview.contentMode, .scaleAspectFit)

        picker.collectionView(collection, didBeginMultipleSelectionInteractionAt: portrait)
        collection.selectItem(at: portrait, animated: false, scrollPosition: [])
        picker.collectionView(collection, didSelectItemAt: portrait)
        picker.collectionViewDidEndMultipleSelectionInteraction(collection)
        XCTAssertEqual(picker.toolbarItems?.last?.title, "Insert")
        toggle.selectedSegmentIndex = 0
        toggle.sendActions(for: .valueChanged)
        collection.layoutIfNeeded()
        XCTAssertEqual(collection.indexPathsForSelectedItems, [portrait])
        XCTAssertLessThan(try XCTUnwrap(collection.cellForItem(at: portrait)).bounds.height, 120)
        XCTAssertEqual(collection.cellForItem(at: assets)?.accessibilityValue, "Expanded")
    }

    func testOpenQuicklyListAndGridShowPreviews() async throws {
        UserDefaults.standard.removeObject(forKey: QuickOpenViewController.gridDefaultsKey)
        defer { UserDefaults.standard.removeObject(forKey: QuickOpenViewController.gridDefaultsKey) }
        let (store, space) = try await makeStoreWithSpace()
        let ideas = try entry(for: writeNote("Ideas.md", in: space), store: store)
        let root = RootTabBarController(store: store)
        host(root)
        let files = root.filesController
        files.openFile(ideas, inSpace: space, placement: .selectedTab)
        try await settle(files)
        let image = UIGraphicsImageRenderer(size: CGSize(width: 120, height: 200)).image { context in
            UIColor.blue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 120, height: 200))
        }
        TabThumbnailStore.shared.store(image, forPath: ideas.path, style: root.traitCollection.userInterfaceStyle)

        let navigation = QuickOpenViewController.makePresentation(
            store: store, activeFile: ideas.path, spaceName: space.name
        ) { _ in }
        let quickOpen = try XCTUnwrap(navigation.viewControllers.first as? QuickOpenViewController)
        XCTAssertFalse(quickOpen.grid)
        root.present(navigation, animated: false)
        let collection = try XCTUnwrap(quickOpen.view.firstSubview(ofType: UICollectionView.self))
        try await waitUntil { quickOpen.hits.contains { $0.name == "Ideas.md" } && !collection.visibleCells.isEmpty }
        let index = try XCTUnwrap(quickOpen.hits.firstIndex { $0.name == "Ideas.md" })
        let indexPath = IndexPath(item: index, section: 0)

        let toggle = try XCTUnwrap(quickOpen.layoutToggle)
        XCTAssertEqual(toggle.selectedSegmentIndex, 0)
        // In a bar, so it keeps the Liquid Glass look of Where Used's toolbar toggle.
        XCTAssertNotNil(sequence(first: toggle as UIView, next: \.superview).first { $0 is UIToolbar })
        // With the keyboard down it sits at the bottom, where Where Used's toolbar is.
        quickOpen.view.endEditing(true)
        try await waitUntil {
            quickOpen.view.layoutIfNeeded()
            return toggle.convert(toggle.bounds, to: quickOpen.view).maxY > quickOpen.view.bounds.height * 0.85
        }
        let row = try XCTUnwrap(collection.cellForItem(at: indexPath))
        XCTAssertLessThan(row.bounds.height, 120)
        XCTAssertTrue(row.contentView.firstSubview(ofType: UIImageView.self)?.image === image)

        toggle.selectedSegmentIndex = 1
        toggle.sendActions(for: .valueChanged)
        collection.layoutIfNeeded()
        XCTAssertTrue(quickOpen.grid)
        XCTAssertGreaterThan(try XCTUnwrap(collection.layoutAttributesForItem(at: indexPath)).size.height, 160)
        let card = try XCTUnwrap(collection.cellForItem(at: indexPath))
        XCTAssertTrue(card.contentView.firstSubview(ofType: UIImageView.self)?.image === image)
        func labels(in view: UIView) -> [UILabel] {
            ((view as? UILabel).map { [$0] } ?? []) + view.subviews.flatMap(labels)
        }
        XCTAssertTrue(labels(in: card.contentView).contains { $0.text == "Active" && !$0.isHidden })

        // The choice is remembered for the next Open Quickly.
        let next = QuickOpenViewController(store: store, activeFile: ideas.path, spaceName: space.name)
        XCTAssertTrue(next.grid)
        navigation.dismiss(animated: false)
    }

    func testThumbnailStoreKeepsSnapshotsPerAppearanceAndDropsStaleOnes() throws {
        let thumbnails = TabThumbnailStore(directory: tempDir.appendingPathComponent("Thumbs", isDirectory: true))
        let note = tempDir.appendingPathComponent("Note.md")
        try "# Note".write(to: note, atomically: true, encoding: .utf8)
        let image = UIGraphicsImageRenderer(size: CGSize(width: 10, height: 10)).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 10, height: 10))
        }

        thumbnails.store(image, forPath: note.path, style: .light)
        XCTAssertNotNil(thumbnails.snapshot(forPath: note.path, style: .light))
        XCTAssertNil(thumbnails.snapshot(forPath: note.path, style: .dark))

        // A file changed well after its snapshot shows a fresh preview instead.
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(60)],
            ofItemAtPath: note.path
        )
        XCTAssertNil(thumbnails.snapshot(forPath: note.path, style: .light))
    }

    func testCardPreviewKeepsTheSnapshotsShapeAndFillsTheCard() {
        let tall = UIGraphicsImageRenderer(size: CGSize(width: 400, height: 800)).image { _ in }
        let preview = TabPreviewView(frame: CGRect(x: 0, y: 0, width: 200, height: 260))

        // A snapshot fills the card's width, top-aligned, cut off below.
        preview.setImage(tall, mode: .snapshot)
        preview.layoutIfNeeded()
        XCTAssertEqual(preview.imageFrame, CGRect(x: 0, y: 0, width: 200, height: 400))

        // The card resizing later lays the image out again, unstretched.
        preview.frame = CGRect(x: 0, y: 0, width: 100, height: 130)
        preview.layoutIfNeeded()
        XCTAssertEqual(preview.imageFrame, CGRect(x: 0, y: 0, width: 100, height: 200))

        // A wide snapshot fills the height, centered.
        let wide = UIGraphicsImageRenderer(size: CGSize(width: 800, height: 400)).image { _ in }
        preview.setImage(wide, mode: .snapshot)
        preview.layoutIfNeeded()
        XCTAssertEqual(preview.imageFrame, CGRect(x: -80, y: 0, width: 260, height: 130))

        // A thumbnail shown whole fits inside, centered.
        preview.setImage(wide, mode: .fit)
        preview.layoutIfNeeded()
        XCTAssertEqual(preview.imageFrame, CGRect(x: 0, y: 40, width: 100, height: 50))
    }

    func testTabsButtonImageShowsCount() {
        XCTAssertEqual(TabsBarButtonItem.image(count: 3).size, CGSize(width: 24, height: 24))
        XCTAssertEqual(TabsBarButtonItem.image(count: 3).renderingMode, .alwaysTemplate)
        XCTAssertNotEqual(
            TabsBarButtonItem.image(count: 3).pngData(),
            TabsBarButtonItem.image(count: 4).pngData()
        )
    }

    func testBookmarksAndSearchShowTabsButtonAndSelectingTabSwitchesToFiles() async throws {
        let (store, space) = try await makeStoreWithSpace()
        let ideas = try entry(for: writeNote("Ideas.md", in: space), store: store)

        let root = RootTabBarController(store: store)
        host(root)
        let files = root.filesController
        let bookmarks = root.bookmarksViewController
        let search = root.searchViewController
        bookmarks.loadViewIfNeeded()
        search.loadViewIfNeeded()

        // Search always has [options, tabs] (matching Files' [add, tabs]).
        let searchItems = try XCTUnwrap(search.navigationItem.rightBarButtonItems)
        XCTAssertEqual(searchItems.count, 2)
        let searchTabsButton = try XCTUnwrap(searchItems.last as? TabsBarButtonItem)

        // Bookmarks shows only [tabs] when empty, then [filter, tabs] once bookmarked.
        XCTAssertEqual(bookmarks.navigationItem.rightBarButtonItems?.count, 1)
        let bookmarksTabsButton = try XCTUnwrap(bookmarks.navigationItem.rightBarButtonItems?.first as? TabsBarButtonItem)
        XCTAssertEqual(bookmarksTabsButton.tabCount, 0)
        XCTAssertEqual(searchTabsButton.tabCount, 0)

        try await store.setBookmarked(true, path: ideas.path)
        try await waitUntil { bookmarks.visibleBookmarkPathsForTesting == ["Ideas.md"] }
        let bookmarkItems = try XCTUnwrap(bookmarks.navigationItem.rightBarButtonItems)
        XCTAssertEqual(bookmarkItems.count, 2)
        XCTAssertTrue(bookmarkItems[0] === bookmarks.fileTypesBarButtonForTesting)
        XCTAssertTrue(bookmarkItems[1] === bookmarksTabsButton)

        // Opening a tab updates both buttons' counts.
        files.openFile(ideas, inSpace: space, placement: .newTab)
        try await settle(files)
        try await waitUntil { bookmarksTabsButton.tabCount == 1 && searchTabsButton.tabCount == 1 }
        let tabID = store.tabsState().selectedTabId

        // Switch to Bookmarks and open the tab overview via its button.
        root.selectSection(.bookmarks)
        bookmarksTabsButton.primaryAction?.performWithSender(nil, target: nil)
        let overview = try XCTUnwrap(files.tabOverview)

        // Dismissing with Done stays on Bookmarks.
        overview.onDone?()
        try await waitUntil { files.tabOverview == nil && root.presentedViewController == nil }
        XCTAssertEqual(root.currentSection, .bookmarks)

        // Selecting a document tab from Bookmarks switches to Files and reveals it.
        bookmarksTabsButton.primaryAction?.performWithSender(nil, target: nil)
        XCTAssertNotNil(files.tabOverview)
        files.tabActions(selectTab: tabID)
        try await waitUntil { files.tabOverview == nil && root.presentedViewController == nil }
        try await settle(files)
        XCTAssertEqual(root.currentSection, .files)
        XCTAssertEqual(normalized(files.activeDocumentPath), normalized(ideas.path))
        if files.isCollapsed {
            XCTAssertTrue(files.filesNavigation.topViewController === files.documentNavigation)
        }

        // An empty tab opened from Bookmarks or Search returns to that screen
        // when tapped in the tab overview, instead of jumping back to Files.
        _ = store.openEmptyTab()
        let emptyTabID = store.tabsState().selectedTabId
        root.selectSection(.search)
        search.view.layoutIfNeeded()
        searchTabsButton.primaryAction?.performWithSender(nil, target: nil)
        XCTAssertNotNil(files.tabOverview)
        files.tabActions(selectTab: emptyTabID)
        try await waitUntil { files.tabOverview == nil && root.presentedViewController == nil }
        XCTAssertEqual(root.currentSection, .search)

        // Switching to a document tab goes to Files, and tapping the empty tab
        // again returns to Search (the screen its preview shows).
        searchTabsButton.primaryAction?.performWithSender(nil, target: nil)
        files.tabActions(selectTab: tabID)
        try await waitUntil { files.tabOverview == nil && root.presentedViewController == nil }
        try await settle(files)
        XCTAssertEqual(root.currentSection, .files)
        XCTAssertEqual(normalized(files.activeDocumentPath), normalized(ideas.path))

        files.showTabOverview()
        files.tabActions(selectTab: emptyTabID)
        try await waitUntil { files.tabOverview == nil && root.presentedViewController == nil }
        XCTAssertEqual(root.currentSection, .search)

        // Same for Bookmarks: tapping the empty tab left on Bookmarks stays there.
        root.selectSection(.bookmarks)
        bookmarks.view.layoutIfNeeded()
        bookmarksTabsButton.primaryAction?.performWithSender(nil, target: nil)
        XCTAssertNotNil(files.tabOverview)
        files.tabActions(selectTab: emptyTabID)
        try await waitUntil { files.tabOverview == nil && root.presentedViewController == nil }
        XCTAssertEqual(root.currentSection, .bookmarks)

        // New Tab from the tab overview creates an empty tab and closes the
        // overview without popping Open Quickly on top.
        bookmarksTabsButton.primaryAction?.performWithSender(nil, target: nil)
        XCTAssertNotNil(files.tabOverview)
        files.tabActionsNewTab()
        try await waitUntil { files.tabOverview == nil && root.presentedViewController == nil }
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertNil(root.presentedViewController)
        XCTAssertEqual(root.currentSection, .files)
        XCTAssertEqual(store.tabsState().tabs.count, 3)
        XCTAssertEqual(store.tabsState().tabs.last?.kind, .empty)
    }

    /// Writes screenshots of the tab overview, the iPad strip and Open Quickly
    /// when `TABS_SNAPSHOT_DIR` is set.
    func testSnapshot() async throws {
        guard let outDir = ProcessInfo.processInfo.environment["TABS_SNAPSHOT_DIR"] else {
            throw XCTSkip("Set TABS_SNAPSHOT_DIR to write screenshots")
        }
        let (store, space) = try await makeStoreWithSpace()
        let root = URL(fileURLWithPath: space.path)
        let notes = [
            ("Groceries.md", "# Groceries\n\n- [ ] Apples\n- [ ] Oat milk\n- [x] Coffee beans\n- [ ] Basil\n"),
            ("Reading list.md", "# Reading list\n\n1. *The Overstory*\n2. *Piranesi*\n3. *A Psalm for the Wild-Built*\n\n> Read one chapter every evening.\n"),
            ("Roadmap.md", "# Roadmap\n\n## Q1\n\nShip **tabs** on iOS and iPadOS.\n\n## Q2\n\n| Feature | Status |\n| --- | --- |\n| Canvas | Planned |\n| Sync | Research |\n"),
        ]
        for (name, text) in notes {
            try text.write(to: root.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }

        let tabBar = RootTabBarController(store: store)
        let window = host(tabBar)
        let files = tabBar.filesController
        for (name, _) in notes {
            let item = try entry(for: root.appendingPathComponent(name), store: store)
            files.openFile(item, inSpace: space, placement: .newTab)
            try await settle(files)
            window.layoutIfNeeded()
            try? await Task.sleep(nanoseconds: 700_000_000)
        }
        try await snapshot(window, outDir: outDir, name: "tabs-document")

        files.showTabOverview()
        try? await Task.sleep(nanoseconds: 800_000_000)
        try await snapshot(window, outDir: outDir, name: "tabs-overview")
        window.overrideUserInterfaceStyle = .dark
        try? await Task.sleep(nanoseconds: 300_000_000)
        try await snapshot(window, outDir: outDir, name: "tabs-overview-dark")
        window.overrideUserInterfaceStyle = .light

        if let overview = files.tabOverview,
           let cell = overview.view.firstSubview(ofType: TabOverviewCell.self) {
            cell.setSwipeOffset(-cell.bounds.width * 0.4)
            try await snapshot(window, outDir: outDir, name: "tabs-overview-swipe")
            cell.setSwipeOffset(0)
        }

        files.tabActionsOpenQuickly()
        try? await Task.sleep(nanoseconds: 1_200_000_000)
        try await snapshot(window, outDir: outDir, name: "tabs-open-quickly")

        tabBar.presentedViewController?.presentedViewController?.dismiss(animated: false)
        try? await Task.sleep(nanoseconds: 500_000_000)
        files.tabActionsCloseAll()
        try? await Task.sleep(nanoseconds: 800_000_000)
        try await snapshot(window, outDir: outDir, name: "tabs-overview-empty")
    }

    // MARK: - Helpers

    private func snapshot(_ window: UIWindow, outDir: String, name: String) async throws {
        window.layoutIfNeeded()
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        try image.pngData()?.write(to: URL(fileURLWithPath: outDir).appendingPathComponent("\(name).png"))
    }

    /// Waits until the Files screen's navigation transitions and any document
    /// column change waiting for them have finished.
    private func settle(_ files: MainSplitViewController) async throws {
        try await waitUntil {
            files.documentNavigation.transitionCoordinator == nil
                && files.filesNavigation.transitionCoordinator == nil
                && !files.hasPendingDocumentColumnUpdate
        }
        try await Task.sleep(nanoseconds: 20_000_000)
    }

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

    private func writeNote(_ name: String, in space: SpaceDto) throws -> URL {
        let url = URL(fileURLWithPath: space.path).appendingPathComponent(name)
        try "# \(name)\n".write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private func writeFile(_ name: String, in space: SpaceDto) throws -> URL {
        let url = URL(fileURLWithPath: space.path).appendingPathComponent(name)
        try Data("file".utf8).write(to: url)
        return url
    }

    private func entry(for url: URL, store: NotesStore) throws -> FileEntryDto {
        let entries = try notesListDirectory(url.deletingLastPathComponent().path)
        return try XCTUnwrap(entries.first { $0.name == url.lastPathComponent })
    }

    private func notesListDirectory(_ path: String) throws -> [FileEntryDto] {
        try NotesController(dataDir: tempDir.appendingPathComponent("Lister").path).listDirectory(folder: path)
    }

    private func normalized(_ path: String?) -> String? {
        path.map(BookmarkManager.normalizePath)
    }

    @discardableResult
    private func host(_ controller: UIViewController) -> UIWindow {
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
}

private extension UIView {
    func firstSubview<T: UIView>(ofType type: T.Type) -> T? {
        for subview in subviews {
            if let match = subview as? T ?? subview.firstSubview(ofType: type) { return match }
        }
        return nil
    }
}
