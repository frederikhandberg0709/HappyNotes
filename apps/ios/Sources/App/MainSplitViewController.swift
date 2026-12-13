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

    /// Saves the currently open note if it has unsaved modifications (invoked
    /// when backgrounding, resigning active, or disconnecting a scene).
    func saveOpenNoteIfNeeded() {
        activeNoteEditor?.triggerAutosaveImmediately()
    }

    /// Pops any pushed subfolder back to the active Space root.
    func popFilesToRoot(animated: Bool) {
        filesNavigation.popToRootViewController(animated: animated)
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

    private func openMarkdownNote(at path: String, inSpace space: SpaceDto?) {
        if let existing = activeNoteEditor,
           BookmarkManager.normalizePath(existing.notePath) == BookmarkManager.normalizePath(path)
        {
            show(.secondary)
            return
        }

        activeNoteEditor?.triggerAutosaveImmediately()
        activeMediaViewer = nil

        let editor = NoteEditorViewController(
            store: store,
            notePath: path,
            spaceRootPath: space?.path
        )
        editor.delegate = self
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
