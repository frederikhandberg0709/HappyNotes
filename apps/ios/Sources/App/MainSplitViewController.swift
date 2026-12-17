import UIKit

/// Universal 2-column adaptive split view controller:
/// - `.primary`: Active Space's folder contents browser (`FileBrowserViewController`
///   inside a large-title navigation stack, with a Space switcher menu on the Space
///   title and native push navigation for subfolders)
/// - `.secondary`: the selected document tab (`NoteEditorViewController` for
///   Markdown notes, `MediaViewerViewController` for images and videos,
///   `DocumentDetailViewController` for canvases and other files, or a placeholder),
///   wrapped in a `DocumentTabContainerViewController` that adds the tabs button
///   and, on iPad, the tab strip.
///
/// ## Tabs
///
/// Rust (`WindowTabs`) owns the tabs: their order, the selection, one tab per
/// file, renames, moves, trash, and saving each Space's tabs. Only the selected
/// tab has a live document screen (and, for a note, a `NoteSession`); the others
/// are records with a preview image (`TabThumbnailStore`). Tapping a file in Files
/// opens it in the selected tab, like following a link in Safari; **Open in New
/// Tab**, **New Tab** and **Open Quickly** add tabs. The tab overview
/// (`TabOverviewViewController`) shows every tab as a card.
///
/// Automatically collapses into a native navigation stack on iPhone (compact)
/// and adapts across iPad Split View, Slide Over, and Stage Manager.
final class MainSplitViewController: UISplitViewController {
    private let store: NotesStore
    private let thumbnails: TabThumbnailStore
    private let spaceActionCoordinator: SpaceActionCoordinator
    let fileBrowser: FileBrowserViewController
    let filesNavigation: UINavigationController
    /// The document column. Its stack is the selected tab's own history: the
    /// files it showed before, then the current file on top, so Back returns to
    /// the previous file in that tab. Only the top screen is loaded; the others
    /// load when you go back to them. Changing this stack (instead of setting a
    /// new secondary view controller) keeps the collapsed iPhone stack from
    /// piling up old documents.
    let documentNavigation = UINavigationController()

    private var activeSpace: SpaceDto?
    private var tabsObserver: NSObjectProtocol?
    /// The tabs revision after this controller's own last change. The change
    /// notification arrives a moment later; matching it means there is nothing
    /// to sync (the document column already followed the change).
    private var appliedTabsRevision: UInt64?
    private(set) weak var tabOverview: TabOverviewViewController?
    /// Zooms the screen into its tab's card when the overview opens, and the
    /// chosen card back out when it closes.
    private let overviewTransition = TabOverviewTransition()
    /// The latest document-column change requested while a transition was
    /// running (see `updateDocumentColumn`).
    private var pendingColumnUpdate: (() -> Void)?
    /// The document column's stack when it last finished a transition, to tell
    /// a Back (the stack shrank) from other changes.
    private var shownDocumentStackKeys: [String] = []
    private var overviewOpenedFromDocument = false
    /// Files-list changes this controller is making itself (Show in Files, a
    /// Space switch…), so the Files list coming back on iPhone isn't taken for
    /// the user going Back out of the tab's first document.
    private var programmaticFilesChanges = 0
    /// Set when such a change takes the document off screen on iPhone; UIKit
    /// may report the transition after the change returns, so this lasts until
    /// the Files list has finished coming on screen.
    private var revealingFilesProgrammatically = false
    /// On iPhone, the tab whose first document the user is leaving with Back
    /// (or the back swipe), until the Files list has finished coming on screen.
    private var tabLeavingForFiles: Int32?
    /// Which app section each empty tab was left on (Files, Search, Bookmarks),
    /// so tapping that empty tab returns to the screen its preview shows.
    private var emptyTabSections: [Int32: AppSection] = [:]

    /// Called with a note's path just before this view opens an editor for it, so
    /// another tab can close its own editor for the same file.
    var onWillOpenNote: ((String) -> Void)?
    /// Reports which app section is currently selected in `RootTabBarController`.
    var currentAppSection: (() -> AppSection)?
    /// Switches `RootTabBarController` to the requested app section.
    var onSelectAppSection: ((AppSection) -> Void)?

    init(store: NotesStore, thumbnails: TabThumbnailStore? = nil) {
        self.store = store
        self.thumbnails = thumbnails ?? .shared
        self.spaceActionCoordinator = SpaceActionCoordinator(store: store)
        self.fileBrowser = FileBrowserViewController(store: store)
        self.filesNavigation = UINavigationController(rootViewController: fileBrowser)
        self.filesNavigation.navigationBar.prefersLargeTitles = true
        super.init(style: .doubleColumn)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    deinit {
        if let tabsObserver {
            store.notificationCenter.removeObserver(tabsObserver)
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        delegate = self
        preferredDisplayMode = .oneBesideSecondary
        preferredSplitBehavior = .tile
        presentsWithGesture = true
        minimumPrimaryColumnWidth = 280
        maximumPrimaryColumnWidth = 380
        preferredPrimaryColumnWidthFraction = 0.32

        fileBrowser.delegate = self
        fileBrowser.makeTabsButton = { [weak self] in self?.makeTabsButton() }

        overviewTransition.selectedTabID = { [weak self] in
            self?.store.tabsState().selectedTabId ?? 0
        }
        overviewTransition.previewFrame = { [weak self] in
            self?.selectedTabPreviewFrame()
        }

        spaceActionCoordinator.onSelectSpace = { [weak self] space in
            self?.selectSpace(space)
        }
        spaceActionCoordinator.onSpacesUpdated = { [weak self] in
            self?.fileBrowser.refreshSpaceHeader()
        }

        setViewController(filesNavigation, for: .primary)
        filesNavigation.delegate = self
        documentNavigation.delegate = self
        setViewController(documentNavigation, for: .secondary)
        showHome()

        tabsObserver = store.notificationCenter.addObserver(
            forName: NotesStore.tabsDidChangeNotification,
            object: store,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.syncDocumentWithTabs()
            }
        }

        restoreInitialSpace()
        #if DEBUG
        if let argIndex = ProcessInfo.processInfo.arguments.firstIndex(of: "-openNote"),
           argIndex + 1 < ProcessInfo.processInfo.arguments.count
        {
            let path = ProcessInfo.processInfo.arguments[argIndex + 1]
            openFile(Self.fileEntry(forPath: path), inSpace: activeSpace, placement: .selectedTab)
        }
        #endif
    }

    /// Currently open Space root path in the Files tab, if any.
    var activeSpacePath: String? {
        activeSpace?.path
    }

    /// Path of the document open in the document column, if any.
    var activeDocumentPath: String? {
        activeNoteEditor?.notePath ?? activeMediaViewer?.filePath
    }

    /// What the document column shows on top, wrapped with the tab chrome.
    var documentContainer: DocumentTabContainerViewController? {
        documentNavigation.topViewController as? DocumentTabContainerViewController
    }

    /// The document column's screens, oldest first (for tests).
    var documentStack: [DocumentTabContainerViewController] {
        documentNavigation.viewControllers.compactMap { $0 as? DocumentTabContainerViewController }
    }

    private var activeNoteEditor: NoteEditorViewController? {
        documentContainer?.content as? NoteEditorViewController
    }

    private var activeMediaViewer: MediaViewerViewController? {
        documentContainer?.content as? MediaViewerViewController
    }

    /// Whether the document column is on screen (always on iPad; on iPhone when
    /// a document is pushed over the Files list).
    private var isDocumentOnScreen: Bool {
        !isCollapsed || documentNavigation.viewIfLoaded?.window != nil
    }

    /// Saves the open note if it has unsaved changes and keeps a fresh preview of
    /// it for the tab overview (when backgrounding, resigning active, or
    /// disconnecting a scene).
    func saveOpenNoteIfNeeded() {
        captureTabPreview()
        activeNoteEditor?.triggerAutosaveImmediately()
    }

    /// Closes the open note if it is `path` (another tab is about to open it), so
    /// two sessions never edit one file. Pending edits are saved first. The note's
    /// tab stays; selecting it again reopens the note here.
    func releaseNote(atPath path: String) {
        guard let editor = activeNoteEditor,
              BookmarkManager.normalizePath(editor.notePath) == BookmarkManager.normalizePath(path)
        else {
            return
        }
        showHome()
        if isCollapsed {
            showFilesList()
        }
    }

    /// Pops any pushed subfolder back to the active Space root.
    func popFilesToRoot(animated: Bool) {
        changeFilesList { filesNavigation.popToRootViewController(animated: animated) }
    }

    /// Runs a change to the Files list (or, on iPhone, a reveal of it) that this
    /// controller makes itself. Only the user going Back from a document takes
    /// its tab back to the Files list.
    private func changeFilesList(_ body: () -> Void) {
        if isCollapsed, documentNavigation.viewIfLoaded?.window != nil {
            revealingFilesProgrammatically = true
        }
        programmaticFilesChanges += 1
        defer { programmaticFilesChanges -= 1 }
        body()
        // Done once the document is off screen, even without a later transition.
        DispatchQueue.main.async { [weak self] in
            guard let self,
                  self.filesNavigation.transitionCoordinator == nil,
                  self.documentNavigation.viewIfLoaded?.window == nil
            else {
                return
            }
            self.revealingFilesProgrammatically = false
        }
    }

    /// iPhone: brings the Files list on screen over the document column.
    private func showFilesList() {
        changeFilesList { show(.primary) }
    }

    /// Switches to `spacePath` if needed and navigates the Files browser stack
    /// directly to `folderPath`, preserving every intermediate ancestor for Back navigation.
    func navigateToFolder(at folderPath: String, inSpacePath spacePath: String) {
        guard let space = resolveSpace(forPath: spacePath) else { return }
        switchToSpaceIfNeeded(space)
        setBrowserStack(toDirectory: folderPath, inSpace: space)
        if isCollapsed {
            showFilesList()
        }
    }

    /// Switches to `spacePath` if needed, navigates the Files browser to the parent
    /// folder of `filePath`, and shows the primary browser column.
    func revealFileInBrowser(at filePath: String, inSpacePath spacePath: String) {
        let parentDir = URL(fileURLWithPath: filePath).deletingLastPathComponent().path
        navigateToFolder(at: parentDir, inSpacePath: spacePath)
    }

    /// Opens a file from Search or Bookmarks in its owning Space, syncing the Files
    /// browser stack to its parent folder and jumping to `highlightRange` when
    /// opening a Markdown content match. `placement` picks the tab; the file opens
    /// once its Space is open, since each Space has its own tabs.
    func openSearchResultFile(
        _ entry: FileEntryDto,
        inSpacePath spacePath: String,
        highlightRange: NSRange?,
        placement: TabPlacementDto = .selectedTab
    ) {
        guard let space = resolveSpace(forPath: spacePath) else { return }
        if entry.isDir {
            navigateToFolder(at: entry.path, inSpacePath: space.path)
            return
        }
        let parentDir = URL(fileURLWithPath: entry.path).deletingLastPathComponent().path
        whenSpaceIsOpen(space) { [weak self] in
            guard let self else { return }
            self.setBrowserStack(toDirectory: parentDir, inSpace: space)
            self.openFile(entry, inSpace: space, placement: placement, highlightRange: highlightRange)
        }
    }

    // MARK: - Opening Files in Tabs

    /// Opens `entry` in a tab picked by `placement` and shows it. Files that can't
    /// be tabs (PDFs, archives…) open in the file details screen instead.
    func openFile(
        _ entry: FileEntryDto,
        inSpace space: SpaceDto?,
        placement: TabPlacementDto,
        highlightRange: NSRange? = nil
    ) {
        guard !entry.isDir else { return }
        guard store.canOpenInTab(path: entry.path) else {
            showFileDetails(entry, inSpace: space)
            return
        }
        captureDocumentThumbnail()
        do {
            try changeTabs { try store.openFileTab(path: entry.path, placement: placement) }
        } catch {
            showFileDetails(entry, inSpace: space)
            return
        }
        pruneEmptyTabSections()
        showSelectedTab(highlightRange: highlightRange, reveal: true)
    }

    /// Shows the selected tab in the document column. `reveal` brings the
    /// document on screen on iPhone; Home and empty tabs show the Files list there.
    func showSelectedTab(highlightRange: NSRange? = nil, reveal: Bool) {
        let state = store.tabsState()
        let tab = state.tabs.first { $0.id == state.selectedTabId }

        guard let tab, let entry = tab.fileEntry else {
            if let tab, tab.kind == .empty {
                // Also replaces the tab's last file once it went back to its start.
                if documentContainer?.tabID != tab.id || documentContainer?.documentPath != nil {
                    showDocument(makeEmptyTabContent(), tabID: tab.id, path: nil)
                }
            } else if documentContainer?.tabID != nil || documentContainer?.documentPath != nil {
                showHome()
            }
            if isCollapsed, reveal || isDocumentOnScreen || filesNavigation.topViewController === documentNavigation {
                showFilesList()
            }
            return
        }

        updateDocumentColumn { [weak self] in
            // Re-read the tabs: by now they may have changed again.
            guard let self else { return }
            let state = self.store.tabsState()
            guard let tab = state.tabs.first(where: { $0.id == state.selectedTabId }),
                  let entry = tab.fileEntry
            else {
                return
            }
            self.applyHistoryStack(of: tab, current: entry, highlightRange: highlightRange)
        }
        // Expanded (iPad), the document column is always on screen; asking the
        // split view to show it there would disturb the Files column.
        if reveal, isCollapsed {
            show(.secondary)
        }
    }

    /// Whether a document-column change is waiting for a transition to end.
    var hasPendingDocumentColumnUpdate: Bool {
        pendingColumnUpdate != nil
    }

    /// Applies a change to the document column's stack now, or, while a
    /// navigation transition is running (on iPhone the column itself may still
    /// be sliding in), right after it ends. UIKit would otherwise defer the
    /// change and replay it later on a stack that has moved on. Only the latest
    /// waiting change runs.
    private func updateDocumentColumn(_ update: @escaping () -> Void) {
        guard let coordinator = documentNavigation.transitionCoordinator else {
            pendingColumnUpdate = nil
            update()
            return
        }
        let alreadyWaiting = pendingColumnUpdate != nil
        pendingColumnUpdate = update
        guard !alreadyWaiting else { return }
        let queued = coordinator.animate(alongsideTransition: nil) { [weak self] _ in
            DispatchQueue.main.async { self?.flushDocumentColumnUpdate() }
        }
        if !queued {
            DispatchQueue.main.async { [weak self] in self?.flushDocumentColumnUpdate() }
        }
    }

    private func flushDocumentColumnUpdate() {
        guard let update = pendingColumnUpdate else { return }
        pendingColumnUpdate = nil
        updateDocumentColumn(update)
    }

    /// Makes the document column's stack match `tab`'s history (earlier files,
    /// then `current` on top) with the smallest change: nothing, a push (a file
    /// opened in the tab, or Forward), a pop (Back), or a rebuild (another tab).
    private func applyHistoryStack(of tab: TabDto, current: FileEntryDto, highlightRange: NSRange?) {
        let sources = tab.back.compactMap { entry -> DocumentTabSource? in
            guard let fileEntry = entry.fileEntry else { return nil }
            return DocumentTabSource(tabID: tab.id, kind: entry.kind, entry: fileEntry)
        } + [DocumentTabSource(tabID: tab.id, kind: tab.kind, entry: current)]
        let desiredKeys = sources.map(Self.key(for:))
        let stack = documentStack
        let stackKeys = stack.map(Self.key(for:))
        let animated = isDocumentOnScreen && documentNavigation.viewIfLoaded?.window != nil

        if stackKeys == desiredKeys, let top = stack.last {
            if let highlightRange, let editor = top.content as? NoteEditorViewController {
                editor.revealSearchMatch(utf16Range: highlightRange)
            }
            return
        }

        captureDocumentThumbnail()
        activeNoteEditor?.triggerAutosaveImmediately()

        if !stack.isEmpty, stackKeys == Array(desiredKeys.dropLast()), let source = sources.last {
            // A file opened in this tab (or Forward): push it.
            documentNavigation.pushViewController(
                makeContainer(for: source, highlightRange: highlightRange, opening: true),
                animated: animated
            )
            if !animated {
                releaseHiddenDocuments()
            }
            return
        }

        if desiredKeys.count < stackKeys.count, Array(stackKeys.prefix(desiredKeys.count)) == desiredKeys {
            // Back: pop to the earlier file.
            let target = stack[desiredKeys.count - 1]
            if let highlightRange, let editor = target.content as? NoteEditorViewController {
                editor.revealSearchMatch(utf16Range: highlightRange)
            }
            documentNavigation.popToViewController(target, animated: animated)
            return
        }

        // Another tab, or the history changed (a rename, a move, trash): rebuild,
        // keeping the top screen when it still shows the same file.
        var screens: [UIViewController] = sources.dropLast().map { makeContainer(for: $0, highlightRange: nil) }
        if let top = stack.last, Self.key(for: top) == desiredKeys.last {
            screens.append(top)
        } else if let source = sources.last {
            screens.append(makeContainer(for: source, highlightRange: highlightRange, opening: true))
        }
        documentNavigation.setViewControllers(screens, animated: false)
    }

    private static func key(for source: DocumentTabSource) -> String {
        "\(source.tabID)|" + BookmarkManager.normalizePath(source.entry.path)
    }

    private static func key(for container: DocumentTabContainerViewController) -> String {
        container.source.map(key(for:)) ?? "-"
    }

    /// Replaces loaded screens below the top with unloaded copies, so only the
    /// top document is open (one live note per tab, little memory for long
    /// histories). Going back loads the earlier file again.
    private func releaseHiddenDocuments() {
        var screens = documentNavigation.viewControllers
        guard screens.count > 1 else { return }
        var changed = false
        for index in 0..<(screens.count - 1) {
            guard let container = screens[index] as? DocumentTabContainerViewController,
                  container.isViewLoaded,
                  let source = container.source
            else {
                continue
            }
            screens[index] = makeContainer(for: source, highlightRange: nil)
            changed = true
        }
        if changed {
            documentNavigation.setViewControllers(screens, animated: false)
        }
    }

    /// Brings the document column in line with the tabs after Rust changed them
    /// on its own (a Space switch restoring its tabs, a rename, a move, trash).
    private func syncDocumentWithTabs() {
        pruneEmptyTabSections()
        guard tabOverview == nil, store.revisions.tabs != appliedTabsRevision else { return }
        let state = store.tabsState()
        let selected = state.tabs.first { $0.id == state.selectedTabId }
        if let container = documentContainer {
            // A file opened outside tabs (file details) stays until it is left.
            if container.tabID == nil, container.documentPath != nil {
                return
            }
            if let selected, let current = selected.fileEntry,
               documentStack.map(Self.key(for:)) == (selected.back.compactMap(\.fileEntry) + [current]).map({
                   Self.key(for: DocumentTabSource(tabID: selected.id, kind: selected.kind, entry: $0))
               })
            {
                return
            }
        }
        if isDocumentOnScreen {
            showSelectedTab(reveal: false)
        } else if documentContainer?.tabID != nil {
            // iPhone, Files list on screen: drop the stale document; selecting the
            // tab later reopens it.
            showHome()
        }
    }

    private func showFileDetails(_ entry: FileEntryDto, inSpace space: SpaceDto?) {
        guard let space = space ?? store.bookmarkSpaceRoot(forPath: entry.path).flatMap(resolveSpace(forPath:)) else { return }
        let detail = DocumentDetailViewController(store: store)
        detail.showFile(entry, inSpace: space)
        showDocument(detail, tabID: nil, path: entry.path)
        if isCollapsed {
            show(.secondary)
        }
    }

    private func showHome() {
        showDocument(DocumentDetailViewController(store: store), tabID: nil, path: nil)
    }

    private func showDocument(_ content: UIViewController, tabID: Int32?, path: String?) {
        let container = DocumentTabContainerViewController(
            content: content,
            tabID: tabID,
            documentPath: path,
            store: store,
            actions: self,
            tabsButton: makeTabsButton()
        )
        updateDocumentColumn { [weak self] in
            guard let self else { return }
            self.captureDocumentThumbnail()
            self.activeNoteEditor?.triggerAutosaveImmediately()
            self.documentNavigation.setViewControllers([container], animated: false)
        }
    }

    /// A screen for one file of a tab's history. Nothing opens until it comes on
    /// screen. A note is first closed in the other app tabs (Search, Bookmarks):
    /// right away for the file being opened (`opening`), or when an earlier
    /// file's screen loads after going back.
    private func makeContainer(
        for source: DocumentTabSource,
        highlightRange: NSRange?,
        opening: Bool = false
    ) -> DocumentTabContainerViewController {
        let content = makeContent(kind: source.kind, entry: source.entry, highlightRange: highlightRange)
        // Earlier files show their name on the Back button before they load.
        content.navigationItem.title = source.entry.baseName
        let container = DocumentTabContainerViewController(
            content: content,
            tabID: source.tabID,
            documentPath: source.entry.path,
            store: store,
            actions: self,
            tabsButton: makeTabsButton()
        )
        container.source = source
        if source.kind == .note {
            let path = source.entry.path
            if opening {
                onWillOpenNote?(path)
            } else {
                container.onWillLoadContent = { [weak self] in
                    self?.onWillOpenNote?(path)
                }
            }
        }
        return container
    }

    private func makeContent(kind: TabKindDto, entry: FileEntryDto, highlightRange: NSRange?) -> UIViewController {
        let spaceRoot = store.bookmarkSpaceRoot(forPath: entry.path) ?? activeSpace?.path
        switch kind {
        case .note, .empty:
            let editor = NoteEditorViewController(store: store, notePath: entry.path, spaceRootPath: spaceRoot)
            editor.delegate = self
            if let highlightRange {
                editor.revealSearchMatch(utf16Range: highlightRange)
            }
            return editor
        case .image, .video:
            return MediaViewerViewController(store: store, entry: entry)
        case .canvas:
            let canvas = CanvasViewController(store: store, canvasPath: entry.path, spaceRootPath: spaceRoot)
            canvas.delegate = self
            return canvas
        }
    }

    private func makeEmptyTabContent() -> UIViewController {
        let empty = EmptyTabViewController()
        empty.onOpenQuickly = { [weak self] in
            self?.presentOpenQuickly()
        }
        return empty
    }

    /// Keeps a preview of the open document for the tab overview.
    private func captureDocumentThumbnail() {
        guard let container = documentContainer,
              container.tabID != nil,
              let path = container.documentPath,
              let view = container.content.viewIfLoaded,
              view.window != nil
        else {
            return
        }
        thumbnails.capture(view, forPath: path)
    }

    /// Keeps a preview of the selected tab for the overview: its document, or
    /// for an empty tab the screen showing instead (the Files list, Search…).
    private func captureTabPreview() {
        captureDocumentThumbnail()
        let state = store.tabsState()
        guard let tab = state.tabs.first(where: { $0.id == state.selectedTabId }),
              tab.kind == .empty
        else {
            return
        }
        if tabOverview == nil, let section = currentAppSection?() {
            emptyTabSections[tab.id] = section
        }
        guard let target = emptyTabPreviewTarget() else {
            return
        }
        thumbnails.capture(
            target.view,
            forTab: tab.id,
            topInset: target.topInset,
            bottomInset: target.bottomInset,
            backgroundColor: target.backgroundColor
        )
    }

    /// Where the selected tab's preview comes from on screen, in window
    /// coordinates: the part of the screen `captureTabPreview` snapshots. Nil
    /// when that screen isn't showing.
    private func selectedTabPreviewFrame() -> CGRect? {
        let state = store.tabsState()
        guard let tab = state.tabs.first(where: { $0.id == state.selectedTabId }) else { return nil }
        if tab.kind != .empty {
            guard let container = documentContainer,
                  container.documentPath != nil,
                  let view = container.content.viewIfLoaded,
                  view.window != nil
            else {
                return nil
            }
            return Self.previewFrame(of: view, topInset: nil, bottomInset: nil)
        }
        guard let target = emptyTabPreviewTarget() else { return nil }
        return Self.previewFrame(of: target.view, topInset: target.topInset, bottomInset: target.bottomInset)
    }

    /// The part of `view` that `TabThumbnailStore` snapshots, in window coordinates.
    private static func previewFrame(of view: UIView, topInset: CGFloat?, bottomInset: CGFloat?) -> CGRect {
        let top = topInset ?? view.safeAreaInsets.top
        let bottom = bottomInset ?? view.safeAreaInsets.bottom
        let rect = CGRect(x: 0, y: top, width: view.bounds.width, height: max(1, view.bounds.height - top - bottom))
        return view.convert(rect, to: nil)
    }

    private func pruneEmptyTabSections() {
        let emptyIDs = Set(store.tabsState().tabs.filter { $0.kind == .empty }.map(\.id))
        emptyTabSections = emptyTabSections.filter { emptyIDs.contains($0.key) }
    }

    /// What to snapshot for an empty tab.
    ///
    /// For a navigation stack (Files, Bookmarks, Search), captures the
    /// navigation controller's view cropped just below the compact top bar row
    /// so large titles ("Bookmarks", "Search") and search fields stay visible at
    /// the top of the card, matching Files' space title header. For a document
    /// container (iPad's empty tab), captures its content view below the tab strip.
    private func emptyTabPreviewTarget() -> (view: UIView, topInset: CGFloat?, bottomInset: CGFloat?, backgroundColor: UIColor?)? {
        var screen: UIViewController?
        if #available(iOS 18.0, *), let tabBarController {
            screen = tabBarController.selectedTab?.viewController ?? tabBarController.selectedViewController ?? self
        } else {
            screen = tabBarController?.selectedViewController ?? self
        }
        while let current = screen {
            switch current {
            case let tabs as UITabBarController:
                screen = tabs.selectedViewController
            case let split as UISplitViewController:
                screen = split.viewController(for: split.isCollapsed ? .primary : .secondary)
            case let navigation as UINavigationController:
                if let container = navigation.topViewController as? DocumentTabContainerViewController {
                    guard let view = container.content.viewIfLoaded, view.window != nil else { return nil }
                    return (view, nil, nil, nil)
                }
                guard let view = navigation.viewIfLoaded, view.window != nil else { return nil }
                let topInset = Self.previewTopInset(for: navigation)
                let bottomInset = navigation.topViewController?.viewIfLoaded?.safeAreaInsets.bottom ?? view.safeAreaInsets.bottom
                let background = navigation.topViewController?.viewIfLoaded?.backgroundColor ?? view.backgroundColor
                return (view, topInset, bottomInset, background)
            case let container as DocumentTabContainerViewController:
                guard let view = container.content.viewIfLoaded, view.window != nil else { return nil }
                return (view, nil, nil, nil)
            default:
                guard let view = current.viewIfLoaded, view.window != nil else { return nil }
                return (view, nil, nil, nil)
            }
        }
        return nil
    }

    /// Top crop for an empty-tab navigation controller snapshot: removes the
    /// status bar and the compact top button row while keeping any large title
    /// and search bar underneath.
    private static func previewTopInset(for navigation: UINavigationController) -> CGFloat {
        let bar = navigation.navigationBar
        guard !navigation.isNavigationBarHidden, !bar.isHidden else {
            return navigation.view.safeAreaInsets.top
        }
        let compactBarHeight = UINavigationBar().sizeThatFits(CGSize(width: bar.bounds.width, height: 0)).height
        return bar.frame.minY + min(bar.frame.height, compactBarHeight)
    }

    /// Runs a tab change that this controller shows itself, so the change
    /// notification doesn't re-sync the document column.
    @discardableResult
    private func changeTabs<T>(_ body: () throws -> T) rethrows -> T {
        defer { appliedTabsRevision = store.revisions.tabs }
        return try body()
    }

    // MARK: - Tabs Button, Overview and Open Quickly

    func makeTabsButton() -> TabsBarButtonItem {
        TabsBarButtonItem(
            store: store,
            onShowTabs: { [weak self] in self?.showTabOverview() },
            menuProvider: { [weak self] in self?.makeTabsButtonMenu() ?? [] }
        )
    }

    private func makeTabsButtonMenu() -> [UIMenuElement] {
        let state = store.tabsState()
        let selected = state.selectedTabId == 0 ? nil : state.selectedTabId
        var elements: [UIMenuElement] = [
            UIMenu(options: .displayInline, children: [
                UIAction(title: "New Tab", image: UIImage(systemName: "plus.square.on.square")) { [weak self] _ in
                    self?.tabActionsNewTab()
                },
                UIAction(title: "Open Quickly", image: UIImage(systemName: "magnifyingglass")) { [weak self] _ in
                    self?.presentOpenQuickly()
                },
            ]),
        ]
        if let selected {
            elements.append(UIMenu(options: .displayInline, children: [
                UIAction(title: "Close Tab", image: UIImage(systemName: "xmark")) { [weak self] _ in
                    self?.tabActions(closeTabs: [selected])
                },
            ]))
        }
        elements.append(UIMenu(options: .displayInline, children: TabMenus.closeManyActions(
            keepingTab: selected,
            tabCount: state.tabs.count,
            delegate: self
        )))
        return elements
    }

    /// Shows every tab as a card.
    func showTabOverview() {
        guard tabOverview == nil else { return }
        captureTabPreview()
        overviewOpenedFromDocument = isCollapsed ? isDocumentOnScreen : true
        let overview = TabOverviewViewController(store: store, thumbnails: thumbnails)
        overview.actions = self
        overview.onDone = { [weak self] in
            self?.dismissTabOverview(showSelected: self?.overviewOpenedFromDocument ?? false)
        }
        let navigation = UINavigationController(rootViewController: overview)
        navigation.isToolbarHidden = false
        navigation.modalPresentationStyle = .fullScreen
        navigation.transitioningDelegate = overviewTransition
        tabOverview = overview
        topPresenter.present(navigation, animated: true)
    }

    private func dismissTabOverview(showSelected reveal: Bool, completion: (() -> Void)? = nil) {
        guard let overview = tabOverview, let navigation = overview.navigationController else {
            showSelectedTab(reveal: reveal)
            completion?()
            return
        }
        tabOverview = nil
        // Swap the document while the overview still covers it.
        showSelectedTab(reveal: reveal)
        navigation.presentingViewController?.dismiss(animated: true, completion: completion)
    }

    /// Open Quickly: the chosen file opens in a new tab (or fills an empty one).
    func presentOpenQuickly() {
        let quickOpen = QuickOpenViewController.makePresentation(
            store: store,
            activeFile: activeDocumentPath,
            spaceName: activeSpace?.name
        ) { [weak self] hit in
            self?.openQuickOpenHit(hit)
        }
        topPresenter.present(quickOpen, animated: true)
    }

    private func openQuickOpenHit(_ hit: QuickOpenHitDto) {
        guard let path = hit.path else { return }
        let entry = FileEntryDto(
            name: hit.name,
            baseName: hit.baseName,
            visibleExtension: hit.visibleExtension,
            path: path,
            fileUrl: hit.url,
            isDir: false,
            kind: FileDisplayFormatting.entryKind(from: hit.kind)
        )
        let open = { [weak self] in
            guard let self else { return }
            self.openFile(entry, inSpace: self.activeSpace, placement: .reuse)
        }
        // Close Open Quickly and, if it was opened from there, the tab overview.
        tabOverview = nil
        onSelectAppSection?(.files)
        (tabBarController ?? self).dismiss(animated: true)
        open()
    }

    /// The controller that presents modal screens: the root tab bar controller
    /// (so they cover the whole app) or its topmost presented screen.
    private var topPresenter: UIViewController {
        var presenter: UIViewController = tabBarController ?? self
        while let presented = presenter.presentedViewController {
            presenter = presented
        }
        return presenter
    }

    // MARK: - Spaces

    private func restoreInitialSpace() {
        let spaces = store.spaces()
        let activePath = store.activeWorkspace().map(BookmarkManager.normalizePath)
        let initialSpace = spaces.first(where: {
            activePath != nil
                && BookmarkManager.normalizePath($0.path) == activePath
                && store.spaceAccessState(for: $0) == .accessible
        })
            ?? spaces.first(where: { store.spaceAccessState(for: $0) == .accessible })
            ?? spaces.first

        guard let initialSpace else {
            return
        }
        activeSpace = initialSpace
        fileBrowser.showSpace(initialSpace)
    }

    private func selectSpace(_ space: SpaceDto) {
        activeSpace = space
        popFilesToRoot(animated: false)
        fileBrowser.showSpace(space)
        // Opening the Space restores its tabs; the change notification shows them.
        showHome()
    }

    private func resolveSpace(forPath spacePath: String) -> SpaceDto? {
        let target = BookmarkManager.normalizePath(spacePath)
        if let activeSpace, BookmarkManager.normalizePath(activeSpace.path) == target {
            return activeSpace
        }
        return store.spaces().first(where: { BookmarkManager.normalizePath($0.path) == target })
    }

    private func switchToSpaceIfNeeded(_ space: SpaceDto) {
        let sameSpace = activeSpace.map {
            BookmarkManager.normalizePath($0.path) == BookmarkManager.normalizePath(space.path)
        } ?? false
        guard !sameSpace else { return }

        activeSpace = space
        popFilesToRoot(animated: false)
        fileBrowser.showSpace(space)
    }

    /// Runs `body` once `space` is the open workspace. Each Space has its own
    /// tabs, so a file must not be opened in a tab before its Space's tabs load.
    private func whenSpaceIsOpen(_ space: SpaceDto, _ body: @escaping () -> Void) {
        let isOpen = store.activeWorkspace().map(BookmarkManager.normalizePath)
            == BookmarkManager.normalizePath(space.path)
        switchToSpaceIfNeeded(space)
        guard !isOpen else {
            body()
            return
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            try? await self.store.openExistingSpace(space)
            body()
        }
    }

    private func setBrowserStack(toDirectory directoryPath: String, inSpace space: SpaceDto) {
        let chain = Self.subfolderChain(fromSpaceRoot: space.path, toDirectory: directoryPath)
        var stack: [UIViewController] = [fileBrowser]
        for folderPath in chain {
            let child = FileBrowserViewController(
                store: store,
                space: space,
                directoryPath: folderPath
            )
            child.delegate = self
            child.makeTabsButton = fileBrowser.makeTabsButton
            stack.append(child)
        }
        changeFilesList { filesNavigation.setViewControllers(stack, animated: false) }
    }

    static func subfolderChain(fromSpaceRoot spaceRoot: String, toDirectory directoryPath: String) -> [String] {
        let normalizedRoot = BookmarkManager.normalizePath(spaceRoot)
        let normalizedTarget = BookmarkManager.normalizePath(directoryPath)
        guard normalizedTarget != normalizedRoot,
              normalizedTarget.hasPrefix(normalizedRoot + "/")
        else {
            return []
        }

        let relative = String(normalizedTarget.dropFirst(normalizedRoot.count + 1))
        let components = relative.split(separator: "/").map(String.init).filter { !$0.isEmpty }
        var current = URL(fileURLWithPath: spaceRoot, isDirectory: true)
        var chain: [String] = []
        chain.reserveCapacity(components.count)
        for component in components {
            current.appendPathComponent(component, isDirectory: true)
            chain.append(current.path)
        }
        return chain
    }

    private func handleRemovedSpace(path: String) {
        let wasActive = activeSpace.map {
            BookmarkManager.normalizePath($0.path) == BookmarkManager.normalizePath(path)
        } ?? false

        fileBrowser.clearSpaceIfMatching(path)

        guard wasActive else {
            fileBrowser.refreshSpaceHeader()
            return
        }

        let remaining = store.spaces()
        if let next = remaining.first(where: { store.spaceAccessState(for: $0) == .accessible }) ?? remaining.first {
            selectSpace(next)
        } else {
            activeSpace = nil
            popFilesToRoot(animated: false)
            fileBrowser.clearSpace()
            showHome()
        }
    }

    static func fileEntry(forPath path: String) -> FileEntryDto {
        let url = URL(fileURLWithPath: path)
        let ext = url.pathExtension
        return FileEntryDto(
            name: url.lastPathComponent,
            baseName: url.deletingPathExtension().lastPathComponent,
            visibleExtension: ext.isEmpty ? "" : "." + ext,
            path: path,
            fileUrl: url.absoluteString,
            isDir: false,
            kind: .markdown
        )
    }

    // MARK: - Keyboard Shortcuts (desktop's)

    override var keyCommands: [UIKeyCommand]? {
        var commands = super.keyCommands ?? []
        let newTab = UIKeyCommand(title: "New Tab", action: #selector(keyNewTab), input: "t", modifierFlags: .command)
        let openQuickly = UIKeyCommand(title: "Open Quickly", action: #selector(keyOpenQuickly), input: "k", modifierFlags: .command)
        let closeTab = UIKeyCommand(title: "Close Tab", action: #selector(keyCloseTab), input: "w", modifierFlags: .command)
        let showTabs = UIKeyCommand(title: "Show All Tabs", action: #selector(keyShowTabs), input: "\\", modifierFlags: [.command, .shift])
        let previous = UIKeyCommand(title: "Previous Tab", action: #selector(keyPreviousTab), input: UIKeyCommand.inputLeftArrow, modifierFlags: [.command, .alternate])
        let next = UIKeyCommand(title: "Next Tab", action: #selector(keyNextTab), input: UIKeyCommand.inputRightArrow, modifierFlags: [.command, .alternate])
        let back = UIKeyCommand(title: "Back", action: #selector(keyBack), input: "[", modifierFlags: .command)
        let forward = UIKeyCommand(title: "Forward", action: #selector(keyForward), input: "]", modifierFlags: .command)
        for command in [newTab, openQuickly, closeTab, showTabs, previous, next, back, forward] {
            command.wantsPriorityOverSystemBehavior = true
            commands.append(command)
        }
        return commands
    }

    @objc private func keyNewTab() {
        tabActionsNewTab()
    }

    @objc private func keyOpenQuickly() {
        presentOpenQuickly()
    }

    @objc private func keyCloseTab() {
        let selected = store.tabsState().selectedTabId
        guard selected != 0 else { return }
        tabActions(closeTabs: [selected])
    }

    @objc private func keyShowTabs() {
        showTabOverview()
    }

    @objc private func keyPreviousTab() {
        captureTabPreview()
        changeTabs { store.selectAdjacentTab(forward: false) }
        showSelectedTab(reveal: isDocumentOnScreen)
    }

    /// Back / Forward in the selected tab's own history.
    @objc private func keyBack() {
        stepSelectedTabHistory(forward: false)
    }

    @objc private func keyForward() {
        stepSelectedTabHistory(forward: true)
    }

    func stepSelectedTabHistory(forward: Bool) {
        let selected = store.tabsState().selectedTabId
        guard selected != 0 else { return }
        let moved = changeTabs {
            forward ? store.tabGoForward(id: selected, steps: 1) : store.tabGoBack(id: selected, steps: 1)
        }
        if moved {
            showSelectedTab(reveal: isDocumentOnScreen)
        }
    }

    @objc private func keyNextTab() {
        captureTabPreview()
        changeTabs { store.selectAdjacentTab(forward: true) }
        showSelectedTab(reveal: isDocumentOnScreen)
    }
}

// MARK: - Tab Actions (strip, overview, tabs button)

extension MainSplitViewController: DocumentTabActionsDelegate {
    func tabActions(selectTab id: Int32) {
        captureTabPreview()
        changeTabs { _ = store.selectTab(id: id) }
        let selected = store.tabsState().tabs.first { $0.id == id }
        let targetSection: AppSection
        if let selected, selected.kind == .empty {
            targetSection = emptyTabSections[id] ?? .files
        } else {
            emptyTabSections.removeValue(forKey: id)
            targetSection = .files
        }
        onSelectAppSection?(targetSection)
        let revealFiles = targetSection == .files
        if tabOverview != nil {
            dismissTabOverview(showSelected: revealFiles)
        } else {
            showSelectedTab(reveal: revealFiles)
        }
    }

    func tabActions(closeTabs ids: [Int32]) {
        guard !ids.isEmpty else { return }
        changeTabs { _ = store.closeTabs(ids: ids) }
        for id in ids {
            emptyTabSections.removeValue(forKey: id)
        }
        // With the overview open, the document column catches up when it closes.
        if tabOverview == nil {
            showSelectedTab(reveal: false)
        }
    }

    func tabActions(closeOtherTabsThan keepID: Int32) {
        tabActions(closeTabs: store.tabsState().tabs.map(\.id).filter { $0 != keepID })
    }

    func tabActionsCloseAll() {
        tabActions(closeTabs: store.tabsState().tabs.map(\.id))
    }

    func tabActions(moveTabFrom from: Int, to: Int) {
        changeTabs { _ = store.moveTab(from: from, to: to) }
    }

    /// New Tab: opens an empty tab (Files list on iPhone, New Tab screen on iPad).
    func tabActionsNewTab() {
        captureTabPreview()
        changeTabs { _ = store.openEmptyTab() }
        onSelectAppSection?(.files)
        if tabOverview != nil {
            dismissTabOverview(showSelected: true)
        } else {
            showSelectedTab(reveal: true)
        }
    }

    func tabActionsOpenQuickly() {
        presentOpenQuickly()
    }

    func tabActions(showTabInFiles id: Int32) {
        guard let tab = store.tabsState().tabs.first(where: { $0.id == id }),
              let path = tab.path,
              let spaceRoot = store.bookmarkSpaceRoot(forPath: path)
        else {
            return
        }
        let reveal: () -> Void = { [weak self] in
            self?.onSelectAppSection?(.files)
            self?.revealFileInBrowser(at: path, inSpacePath: spaceRoot)
        }
        if tabOverview != nil {
            onSelectAppSection?(.files)
            dismissTabOverview(showSelected: false, completion: reveal)
        } else {
            reveal()
        }
    }
}

// MARK: - Tab History (document column Back)

extension MainSplitViewController: UINavigationControllerDelegate {
    /// iPhone: notes when the user goes Back from a tab's first document to the
    /// Files list (the collapsed split view pops the document column off the
    /// Files stack). Changes this controller makes itself don't count.
    func navigationController(
        _ navigationController: UINavigationController,
        willShow viewController: UIViewController,
        animated: Bool
    ) {
        guard navigationController === filesNavigation else { return }
        tabLeavingForFiles = nil
        guard programmaticFilesChanges == 0,
              !revealingFilesProgrammatically,
              isCollapsed,
              viewController !== documentNavigation,
              documentNavigation.viewIfLoaded?.window != nil,
              let tabID = documentContainer?.source?.tabID
        else {
            return
        }
        tabLeavingForFiles = tabID
    }

    /// Keeps Rust's tab history in step with the document column: after the
    /// Back button (or the back swipe) pops screens, the tab goes back as many
    /// files. Going Back past the first file on iPhone takes the tab back to
    /// the Files list. Also unloads screens that went below the top.
    func navigationController(
        _ navigationController: UINavigationController,
        didShow viewController: UIViewController,
        animated: Bool
    ) {
        if navigationController === filesNavigation {
            if programmaticFilesChanges == 0 {
                revealingFilesProgrammatically = false
            }
            finishLeavingTabForFiles(shown: viewController)
            return
        }
        guard navigationController === documentNavigation else { return }
        let keys = documentStack.map(Self.key(for:))
        let previous = shownDocumentStackKeys
        shownDocumentStackKeys = keys
        // Not from inside the navigation callback: changing the stack while
        // UIKit finishes a transition confuses its navigation bars.
        defer {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.documentNavigation.transitionCoordinator == nil else { return }
                self.releaseHiddenDocuments()
            }
        }

        // Back: the stack shrank to an earlier part of itself, and it wasn't this
        // controller catching up with Rust (⌘[ moves Rust first; a waiting change
        // will rebuild the stack anyway).
        guard pendingColumnUpdate == nil,
              keys.count < previous.count,
              Array(previous.prefix(keys.count)) == keys,
              let top = viewController as? DocumentTabContainerViewController,
              let source = top.source,
              let tab = store.tabsState().tabs.first(where: { $0.id == source.tabID })
        else {
            return
        }
        let tabDepth = tab.back.count + 1
        guard keys.count < tabDepth else { return }
        let steps = UInt32(tabDepth - keys.count)
        changeTabs { _ = store.tabGoBack(id: tab.id, steps: steps) }
    }

    /// The Files list is on screen after the user went Back from the document
    /// (unless the back swipe was cancelled): the tab returns to its start, so
    /// the overview and selecting the tab show the Files list, not the file
    /// just left. Its files stay on the tab's forward list.
    private func finishLeavingTabForFiles(shown viewController: UIViewController) {
        guard let tabID = tabLeavingForFiles else { return }
        tabLeavingForFiles = nil
        guard viewController !== documentNavigation,
              documentNavigation.viewIfLoaded?.window == nil,
              store.tabsState().selectedTabId == tabID
        else {
            return
        }
        let returned = changeTabs { store.tabReturnToStart(id: tabID) }
        if returned {
            emptyTabSections[tabID] = .files
            showSelectedTab(reveal: false)
        }
    }
}

extension MainSplitViewController: UISplitViewControllerDelegate {
    func splitViewControllerDidCollapse(_ svc: UISplitViewController) {
        updateFilesTabsButtons()
    }

    func splitViewControllerDidExpand(_ svc: UISplitViewController) {
        updateFilesTabsButtons()
    }

    /// The Files list has its own tabs button only when it is a screen of its
    /// own; beside the document column, the document's button is enough.
    private func updateFilesTabsButtons() {
        for case let browser as FileBrowserViewController in filesNavigation.viewControllers {
            browser.updateTabsButton()
        }
    }

    func splitViewController(
        _ svc: UISplitViewController,
        topColumnForCollapsingToProposedTopColumn proposedTopColumn: UISplitViewController.Column
    ) -> UISplitViewController.Column {
        if documentContainer?.documentPath != nil {
            return .secondary
        }
        return .primary
    }
}

extension MainSplitViewController: SpacesSidebarDelegate {
    func spacesSidebar(_ controller: SpacesSidebarViewController, didSelectSpace space: SpaceDto) {
        selectSpace(space)
        controller.dismiss(animated: true)
    }

    func spacesSidebar(_ controller: SpacesSidebarViewController, didRemoveSpace path: String) {
        handleRemovedSpace(path: path)
    }
}

extension MainSplitViewController: FileBrowserDelegate {
    func fileBrowser(
        _ controller: FileBrowserViewController,
        didSelectFile entry: FileEntryDto,
        inSpace space: SpaceDto
    ) {
        activeSpace = space
        openFile(entry, inSpace: space, placement: .selectedTab)
    }

    func fileBrowser(
        _ controller: FileBrowserViewController,
        didRequestOpenInNewTab entry: FileEntryDto,
        inSpace space: SpaceDto
    ) {
        activeSpace = space
        openFile(entry, inSpace: space, placement: .newTab)
    }

    func fileBrowser(_ controller: FileBrowserViewController, didSelectSpace space: SpaceDto) {
        selectSpace(space)
    }

    func fileBrowserDidRequestOpenSpace(_ controller: FileBrowserViewController) {
        spaceActionCoordinator.presentOpenFolderPicker(from: self)
    }

    func fileBrowserDidRequestNewSpaceInFolder(_ controller: FileBrowserViewController) {
        spaceActionCoordinator.presentNewSpaceInFolderPicker(from: self)
    }

    func fileBrowserDidRequestCreateLocalSpace(_ controller: FileBrowserViewController) {
        spaceActionCoordinator.presentNewLocalSpacePrompt(from: self)
    }

    func fileBrowserDidRequestManageSpaces(_ controller: FileBrowserViewController) {
        let manager = SpacesSidebarViewController(store: store, selectedSpacePath: activeSpace?.path)
        manager.delegate = self
        let nav = UINavigationController(rootViewController: manager)
        nav.modalPresentationStyle = .pageSheet
        present(nav, animated: true)
    }

    func fileBrowser(_ controller: FileBrowserViewController, didRequestReauthorizeSpace space: SpaceDto) {
        spaceActionCoordinator.presentReauthorizePicker(for: space, from: self)
    }

    func fileBrowser(_ controller: FileBrowserViewController, didRequestRemoveSpace space: SpaceDto) {
        store.removeSpace(path: space.path)
        handleRemovedSpace(path: space.path)
    }
}

extension MainSplitViewController: NoteEditorDelegate {
    func noteEditor(_ controller: NoteEditorViewController, didRequestOpenLinkedNoteAt path: String) {
        // Like a link in a browser tab: the linked note replaces this one.
        openFile(Self.fileEntry(forPath: path), inSpace: activeSpace, placement: .selectedTab)
    }

    func noteEditor(_ controller: NoteEditorViewController, didRenameTo path: String) {
        // Rust moved the tab to the new path; reopen the note there.
        showSelectedTab(reveal: false)
        store.notificationCenter.post(
            name: NotesStore.externalDirectoryChangeNotification,
            object: store,
            userInfo: [
                NotesStore.changedDirectoryPathKey: URL(fileURLWithPath: path).deletingLastPathComponent().path,
            ]
        )
    }

    func noteEditorDidMoveToTrash(_ controller: NoteEditorViewController) {
        // Rust already closed the file's tabs (and dropped it from their history);
        // the tabs observer updates the document column. Refresh the Files list.
        postDirectoryChange(forFileAt: controller.notePath)
    }

    func noteEditor(_ controller: NoteEditorViewController, didSaveAsNewPath path: String) {
        // Trigger a workspace refresh so the newly saved copy appears in the browser.
        store.notificationCenter.post(
            name: NotesStore.externalDirectoryChangeNotification,
            object: store,
            userInfo: [
                NotesStore.changedDirectoryPathKey: URL(fileURLWithPath: path).deletingLastPathComponent().path,
            ]
        )
    }
}

extension MainSplitViewController: CanvasViewControllerDelegate {
    func canvasViewController(
        _ controller: CanvasViewController,
        didRequestOpenFileAt path: String,
        kind: EntryKindDto
    ) {
        var entry = Self.fileEntry(forPath: path)
        entry.kind = kind
        openFile(entry, inSpace: activeSpace, placement: .selectedTab)
    }

    func canvasViewController(
        _ controller: CanvasViewController,
        didRequestOpenFileInNewTabAt path: String,
        kind: EntryKindDto
    ) {
        var entry = Self.fileEntry(forPath: path)
        entry.kind = kind
        openFile(entry, inSpace: activeSpace, placement: .newTab)
    }

    func canvasViewControllerDidMoveToTrash(_ controller: CanvasViewController) {
        // Rust already closed the file's tabs; the tabs observer updates the document column.
        postDirectoryChange(forFileAt: controller.canvasPath)
    }

    func canvasViewController(_ controller: CanvasViewController, didSaveAsNewPath path: String) {
        store.notificationCenter.post(
            name: NotesStore.externalDirectoryChangeNotification,
            object: store,
            userInfo: [
                NotesStore.changedDirectoryPathKey: URL(fileURLWithPath: path).deletingLastPathComponent().path,
            ]
        )
    }
}

private extension MainSplitViewController {
    func postDirectoryChange(forFileAt path: String) {
        store.notificationCenter.post(
            name: NotesStore.externalDirectoryChangeNotification,
            object: store,
            userInfo: [
                NotesStore.changedDirectoryPathKey: URL(fileURLWithPath: path).deletingLastPathComponent().path,
            ]
        )
    }
}
