import UIKit

/// Universal 3-column adaptive split view controller:
/// - `.primary`: Spaces sidebar (`SpacesSidebarViewController`)
/// - `.supplementary`: Folder contents browser (`FileBrowserViewController`)
/// - `.secondary`: Active document (`NoteEditorViewController` for Markdown notes,
///   `MediaViewerViewController` for images and videos,
///   `DocumentDetailViewController` for other items / empty selection)
///
/// Automatically collapses into a native navigation stack on iPhone (compact)
/// and adapts across iPad Split View, Slide Over, and Stage Manager.
final class MainSplitViewController: UISplitViewController {
    private let store: NotesStore
    private let spacesSidebar: SpacesSidebarViewController
    private let fileBrowser: FileBrowserViewController
    private let documentDetail: DocumentDetailViewController

    private var activeSpace: SpaceDto?
    private var activeNoteEditor: NoteEditorViewController?
    private var activeMediaViewer: MediaViewerViewController?
    private var hasSelectedSpace = false
    private var lastWideLayout: Bool?

    init(store: NotesStore) {
        self.store = store
        self.spacesSidebar = SpacesSidebarViewController(store: store)
        self.fileBrowser = FileBrowserViewController(store: store)
        self.documentDetail = DocumentDetailViewController(store: store)
        super.init(style: .tripleColumn)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        delegate = self
        preferredDisplayMode = .twoBesideSecondary
        preferredSplitBehavior = .tile
        presentsWithGesture = true
        minimumPrimaryColumnWidth = 220
        maximumPrimaryColumnWidth = 270
        preferredPrimaryColumnWidthFraction = 0.22
        minimumSupplementaryColumnWidth = 260
        maximumSupplementaryColumnWidth = 320
        preferredSupplementaryColumnWidthFraction = 0.28

        spacesSidebar.delegate = self
        fileBrowser.delegate = self

        setViewController(spacesSidebar, for: .primary)
        setViewController(fileBrowser, for: .supplementary)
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

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updateAdaptiveDisplayMode(forWidth: view.bounds.width)
    }

    /// Saves the currently open note if it has unsaved modifications (invoked
    /// when backgrounding, resigning active, or disconnecting a scene).
    func saveOpenNoteIfNeeded() {
        activeNoteEditor?.triggerAutosaveImmediately()
    }

    private func updateAdaptiveDisplayMode(forWidth width: CGFloat) {
        guard traitCollection.horizontalSizeClass == .regular else { return }
        let isWide = width >= 1020
        guard isWide != lastWideLayout else { return }
        lastWideLayout = isWide
        preferredDisplayMode = isWide ? .twoBesideSecondary : .oneBesideSecondary
    }

    private func restoreInitialSpace() {
        let spaces = store.spaces()
        guard let initialSpace = spaces.first(where: { store.spaceAccessState(for: $0) == .accessible }) ?? spaces.first else {
            return
        }
        activeSpace = initialSpace
        hasSelectedSpace = true
        spacesSidebar.setSelectedSpacePath(initialSpace.path)
        fileBrowser.showSpace(initialSpace)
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
        return hasSelectedSpace ? .supplementary : .primary
    }
}

extension MainSplitViewController: SpacesSidebarDelegate {
    func spacesSidebar(_ controller: SpacesSidebarViewController, didSelectSpace space: SpaceDto) {
        activeSpace = space
        hasSelectedSpace = true
        fileBrowser.showSpace(space)
        showPlaceholderDetail()
        show(.supplementary)
    }

    func spacesSidebar(_ controller: SpacesSidebarViewController, didRemoveSpace path: String) {
        fileBrowser.clearSpaceIfMatching(path)
        let remaining = store.spaces()
        if let next = remaining.first {
            activeSpace = next
            hasSelectedSpace = true
            spacesSidebar.setSelectedSpacePath(next.path)
            fileBrowser.showSpace(next)
            showPlaceholderDetail()
        } else {
            activeSpace = nil
            hasSelectedSpace = false
            spacesSidebar.setSelectedSpacePath(nil)
            fileBrowser.clearSpace()
            showPlaceholderDetail()
        }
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

    func fileBrowserDidRequestOpenSpace(_ controller: FileBrowserViewController) {
        spacesSidebar.presentOpenFolderPicker()
    }

    func fileBrowserDidRequestCreateLocalSpace(_ controller: FileBrowserViewController) {
        spacesSidebar.presentNewLocalSpacePrompt()
    }

    func fileBrowser(_ controller: FileBrowserViewController, didRequestReauthorizeSpace space: SpaceDto) {
        spacesSidebar.presentReauthorizePicker(for: space)
    }

    func fileBrowser(_ controller: FileBrowserViewController, didRequestRemoveSpace space: SpaceDto) {
        store.removeSpace(path: space.path)
        spacesSidebar(spacesSidebar, didRemoveSpace: space.path)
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
