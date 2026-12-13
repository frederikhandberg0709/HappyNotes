import UIKit

/// Universal 2-column adaptive split view controller:
/// - `.primary`: Active Space's folder contents browser (`FileBrowserViewController`
///   inside a large-title navigation stack, with a Space switcher menu on the Space
///   title and native push navigation for subfolders)
/// - `.secondary`: Active document (`NoteEditorViewController` for Markdown notes,
///   `MediaViewerViewController` for images and videos,
///   `DocumentDetailViewController` for other items / empty selection)
///
/// Automatically collapses into a native navigation stack on iPhone (compact)
/// and adapts across iPad Split View, Slide Over, and Stage Manager.
final class MainSplitViewController: UISplitViewController {
    private let store: NotesStore
    private let spaceActionCoordinator: SpaceActionCoordinator
    let fileBrowser: FileBrowserViewController
    let filesNavigation: UINavigationController
    private let documentDetail: DocumentDetailViewController

    private var activeSpace: SpaceDto?
    private var activeNoteEditor: NoteEditorViewController?
    private var activeMediaViewer: MediaViewerViewController?

    /// Called with a note's path just before this view opens an editor for it, so
    /// another tab can close its own editor for the same file.
    var onWillOpenNote: ((String) -> Void)?

    init(store: NotesStore) {
        self.store = store
        self.spaceActionCoordinator = SpaceActionCoordinator(store: store)
        self.fileBrowser = FileBrowserViewController(store: store)
        self.filesNavigation = UINavigationController(rootViewController: fileBrowser)
        self.filesNavigation.navigationBar.prefersLargeTitles = true
        self.documentDetail = DocumentDetailViewController(store: store)
        super.init(style: .doubleColumn)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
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

        spaceActionCoordinator.onSelectSpace = { [weak self] space in
            self?.selectSpace(space)
        }
        spaceActionCoordinator.onSpacesUpdated = { [weak self] in
            self?.fileBrowser.refreshSpaceHeader()
        }

        setViewController(filesNavigation, for: .primary)
        setViewController(documentDetail, for: .secondary)

        restoreInitialSpace()
        #if DEBUG
        if let argIndex = ProcessInfo.processInfo.arguments.firstIndex(of: "-openNote"),
           argIndex + 1 < ProcessInfo.processInfo.arguments.count
        {
            let path = ProcessInfo.processInfo.arguments[argIndex + 1]
            openMarkdownNote(at: path, inSpace: activeSpace)
        }
        #endif
    }

    /// Currently open Space root path in the Files tab, if any.
    var activeSpacePath: String? {
        activeSpace?.path
    }

    /// Path of the currently open document in the detail column, if any.
    var activeDocumentPath: String? {
        activeNoteEditor?.notePath ?? activeMediaViewer?.filePath
    }

    /// Saves the currently open note if it has unsaved modifications (invoked
    /// when backgrounding, resigning active, or disconnecting a scene).
    func saveOpenNoteIfNeeded() {
        activeNoteEditor?.triggerAutosaveImmediately()
    }

    /// Closes the open note if it is `path` (another tab is about to open it), so
    /// two sessions never edit one file. Pending edits are saved first.
    func releaseNote(atPath path: String) {
        guard let editor = activeNoteEditor,
              BookmarkManager.normalizePath(editor.notePath) == BookmarkManager.normalizePath(path)
        else {
            return
        }
        showPlaceholderDetail()
        if isCollapsed {
            show(.primary)
        }
    }

    /// Pops any pushed subfolder back to the active Space root.
    func popFilesToRoot(animated: Bool) {
        filesNavigation.popToRootViewController(animated: animated)
    }

    /// Switches to `spacePath` if needed and navigates the Files browser stack
    /// directly to `folderPath`, preserving every intermediate ancestor for Back navigation.
    func navigateToFolder(at folderPath: String, inSpacePath spacePath: String) {
        guard let space = resolveSpace(forPath: spacePath) else { return }
        switchToSpaceIfNeeded(space, resetDetail: false)
        setBrowserStack(toDirectory: folderPath, inSpace: space)
        if isCollapsed {
            show(.primary)
        }
    }

    /// Switches to `spacePath` if needed, navigates the Files browser to the parent
    /// folder of `filePath`, and shows the primary browser column.
    func revealFileInBrowser(at filePath: String, inSpacePath spacePath: String) {
        let parentDir = URL(fileURLWithPath: filePath).deletingLastPathComponent().path
        navigateToFolder(at: parentDir, inSpacePath: spacePath)
    }

    /// Opens a file result from Global Search in its owning Space, syncing the
    /// Files browser stack to its parent folder and jumping to `highlightRange`
    /// when opening a Markdown content match.
    func openSearchResultFile(
        _ entry: FileEntryDto,
        inSpacePath spacePath: String,
        highlightRange: NSRange?
    ) {
        guard let space = resolveSpace(forPath: spacePath) else { return }
        if entry.isDir {
            navigateToFolder(at: entry.path, inSpacePath: space.path)
            return
        }

        switchToSpaceIfNeeded(space, resetDetail: false)
        let parentDir = URL(fileURLWithPath: entry.path).deletingLastPathComponent().path
        setBrowserStack(toDirectory: parentDir, inSpace: space)

        switch entry.kind {
        case .markdown:
            openMarkdownNote(at: entry.path, inSpace: space, highlightRange: highlightRange)
        case .image, .video:
            openMediaFile(entry)
        default:
            activeNoteEditor?.triggerAutosaveImmediately()
            activeNoteEditor = nil
            activeMediaViewer = nil
            documentDetail.showFile(entry, inSpace: space)
            setViewController(documentDetail, for: .secondary)
            show(.secondary)
        }
    }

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
        filesNavigation.popToRootViewController(animated: false)
        fileBrowser.showSpace(space)
        showPlaceholderDetail()
    }

    private func resolveSpace(forPath spacePath: String) -> SpaceDto? {
        let target = BookmarkManager.normalizePath(spacePath)
        if let activeSpace, BookmarkManager.normalizePath(activeSpace.path) == target {
            return activeSpace
        }
        return store.spaces().first(where: { BookmarkManager.normalizePath($0.path) == target })
    }

    private func switchToSpaceIfNeeded(_ space: SpaceDto, resetDetail: Bool) {
        let sameSpace = activeSpace.map {
            BookmarkManager.normalizePath($0.path) == BookmarkManager.normalizePath(space.path)
        } ?? false
        guard !sameSpace else { return }

        activeSpace = space
        filesNavigation.popToRootViewController(animated: false)
        fileBrowser.showSpace(space)
        if resetDetail {
            showPlaceholderDetail()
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
            stack.append(child)
        }
        filesNavigation.setViewControllers(stack, animated: false)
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
            filesNavigation.popToRootViewController(animated: false)
            fileBrowser.clearSpace()
            showPlaceholderDetail()
        }
    }

    private func openMarkdownNote(
        at path: String,
        inSpace space: SpaceDto?,
        highlightRange: NSRange? = nil
    ) {
        if let existing = activeNoteEditor,
           BookmarkManager.normalizePath(existing.notePath) == BookmarkManager.normalizePath(path)
        {
            if let highlightRange {
                existing.revealSearchMatch(utf16Range: highlightRange)
            }
            show(.secondary)
            return
        }

        activeNoteEditor?.triggerAutosaveImmediately()
        activeMediaViewer = nil
        onWillOpenNote?(path)

        let editor = NoteEditorViewController(
            store: store,
            notePath: path,
            spaceRootPath: space?.path
        )
        editor.delegate = self
        if let highlightRange {
            editor.revealSearchMatch(utf16Range: highlightRange)
        }
        activeNoteEditor = editor

        setViewController(editor, for: .secondary)
        if isCollapsed {
            show(.secondary)
        }
    }

    private func openMediaFile(_ entry: FileEntryDto) {
        if let existing = activeMediaViewer,
           BookmarkManager.normalizePath(existing.filePath) == BookmarkManager.normalizePath(entry.path)
        {
            show(.secondary)
            return
        }

        activeNoteEditor?.triggerAutosaveImmediately()
        activeNoteEditor = nil

        let viewer = MediaViewerViewController(store: store, entry: entry)
        activeMediaViewer = viewer
        setViewController(viewer, for: .secondary)
        show(.secondary)
    }

    private func showPlaceholderDetail() {
        activeNoteEditor?.triggerAutosaveImmediately()
        activeNoteEditor = nil
        activeMediaViewer = nil
        documentDetail.clearSelection()
        setViewController(documentDetail, for: .secondary)
    }
}

extension MainSplitViewController: UISplitViewControllerDelegate {
    func splitViewController(
        _ svc: UISplitViewController,
        topColumnForCollapsingToProposedTopColumn proposedTopColumn: UISplitViewController.Column
    ) -> UISplitViewController.Column {
        if activeNoteEditor != nil || activeMediaViewer != nil {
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
        switch entry.kind {
        case .markdown:
            openMarkdownNote(at: entry.path, inSpace: space)
        case .image, .video:
            openMediaFile(entry)
        default:
            activeNoteEditor?.triggerAutosaveImmediately()
            activeNoteEditor = nil
            activeMediaViewer = nil
            documentDetail.showFile(entry, inSpace: space)
            setViewController(documentDetail, for: .secondary)
            show(.secondary)
        }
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
        openMarkdownNote(at: path, inSpace: activeSpace)
    }

    func noteEditor(_ controller: NoteEditorViewController, didRenameTo path: String) {
        // Reopen the note at its new path and refresh the browser listing.
        if activeNoteEditor === controller {
            activeNoteEditor = nil
        }
        openMarkdownNote(at: path, inSpace: activeSpace)
        store.notificationCenter.post(
            name: NotesStore.externalDirectoryChangeNotification,
            object: store,
            userInfo: [
                NotesStore.changedDirectoryPathKey: URL(fileURLWithPath: path).deletingLastPathComponent().path,
            ]
        )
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
