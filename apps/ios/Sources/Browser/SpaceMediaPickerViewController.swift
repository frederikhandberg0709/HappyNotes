import AVFoundation
import UIKit

/// Picks an image or video for a canvas (the iOS counterpart of desktop's canvas
/// "Insert ▸ Image/Video").
///
/// Shows the Space's images and videos as a folder tree like the Files list:
/// folders expand and collapse in place, and folders without any images or videos
/// are left out. Grid shows large preview cards in the same tree.
/// Picking a file references it where it already is. The toolbar's
/// "Import from Photos…" brings new ones in from the photo library instead.
///
/// "Select" (or a two-finger swipe down the list, as in Files) picks several at
/// once: tapping toggles a file, folders still expand and collapse, and "Insert"
/// adds them in the order they were chosen. The selection survives searching and
/// collapsing folders.
///
/// Touching and holding an image or video peeks at it (videos play muted) with a
/// menu: Insert, Preview (a full screen with zoom or playback controls, pushed in
/// the sheet), Open in New Tab and Move to Trash, named as in the Files list.
@MainActor
final class SpaceMediaPickerViewController: UIViewController {
    /// What the sheet showed, so it can reopen the same way: after "Open in New
    /// Tab" closes it, the canvas brings it back when you return to its tab.
    /// (Expanded folders are remembered per Space on their own.)
    struct RestorableState {
        var query: String
        var contentOffset: CGPoint
        var isFullHeight: Bool
        var grid: Bool
        var isSelecting = false
        /// Chosen files, in the order they were chosen.
        var selectedPaths: [String] = []
    }

    private struct Node {
        let entry: FileEntryDto
        let depth: Int
        /// The containing folder's path; nil at the Space root.
        let parent: String?
        /// Child paths, in listing order. Empty for files.
        var children: [String]
        var badge: String?
    }

    private let store: NotesStore
    private let spaceRootPath: String
    private let spaceName: String
    private let canvasPaths: Set<String>
    private let onPick: ([FileEntryDto]) -> Void
    private let onImportFromPhotos: (UIViewController) -> Void
    private let onOpenInNewTab: (FileEntryDto, RestorableState) -> Void
    private var stateToRestore: RestorableState?

    private let searchController = UISearchController(searchResultsController: nil)
    private var collectionView: UICollectionView!
    private var dataSource: UICollectionViewDiffableDataSource<Int, String>!
    private let emptyView = UIContentUnavailableView(configuration: .loading())
    static let gridDefaultsKey = "SpaceMediaPickerShowsGrid"
    private var grid: Bool
    private lazy var layoutToggle = FilePreviewLayout.makeToggleItem(grid: grid) { [weak self] grid in
        guard let self else { return }
        self.grid = grid
        UserDefaults.standard.set(grid, forKey: Self.gridDefaultsKey)
        FilePreviewLayout.switchLayout(of: collectionView, grid: grid, showsHeader: false) {
            self.collectionView.reloadData()
            self.restoreSelection()
        }
    }

    /// Every kept folder and media file, by path.
    private var nodes: [String: Node] = [:]
    /// Top-level paths, in listing order.
    private var rootChildren: [String] = []
    private var isLoading = true

    /// Whether taps choose files for "Insert" instead of inserting one right away.
    private var isSelecting = false
    /// Chosen files, in the order they were chosen, including ones hidden by the
    /// search or a collapsed folder.
    private var selectedPaths: [String] = []
    /// A two-finger swipe is choosing rows; folders it passes over stay as they are.
    private var isSwipeSelecting = false
    private lazy var selectButton = UIBarButtonItem(title: "Select", primaryAction: UIAction { [weak self] _ in
        self?.setSelecting(true)
    })
    private lazy var doneSelectingButton = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in
        self?.setSelecting(false)
    })
    private lazy var importButton = UIBarButtonItem(title: "Import from Photos…", primaryAction: UIAction { [weak self] _ in
        guard let self else { return }
        self.onImportFromPhotos(self)
    })
    private lazy var insertSelectedButton: UIBarButtonItem = {
        let item = UIBarButtonItem(title: "Insert", primaryAction: UIAction { [weak self] _ in
            self?.insertSelected()
        })
        item.style = .done
        return item
    }()

    /// Folders the user has expanded (not counting the search, which shows
    /// everything expanded).
    private var expandedFolders: Set<String> {
        get { Self.rememberedExpansion[spaceRootPath] ?? [] }
        set { Self.rememberedExpansion[spaceRootPath] = newValue }
    }

    /// Expanded folders per Space, so the picker reopens where the user left it.
    private static var rememberedExpansion: [String: Set<String>] = [:]
    /// How deep below the Space root folders are searched for media.
    private static let maxDepth = 12
    private static let thumbnailPixelSize = 96
    private static let thumbnailSize = CGSize(width: 28, height: 28)

    init(
        store: NotesStore,
        spaceRootPath: String,
        spaceName: String,
        canvasPaths: [String],
        onPick: @escaping ([FileEntryDto]) -> Void,
        onImportFromPhotos: @escaping (UIViewController) -> Void,
        onOpenInNewTab: @escaping (FileEntryDto, RestorableState) -> Void,
        restoring stateToRestore: RestorableState? = nil
    ) {
        self.store = store
        self.spaceRootPath = spaceRootPath
        self.spaceName = spaceName
        self.canvasPaths = Set(canvasPaths.map(BookmarkManager.normalizePath))
        self.onPick = onPick
        self.onImportFromPhotos = onImportFromPhotos
        self.onOpenInNewTab = onOpenInNewTab
        self.stateToRestore = stateToRestore
        self.grid = stateToRestore?.grid ?? UserDefaults.standard.bool(forKey: Self.gridDefaultsKey)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Wraps the picker for presentation: a resizable sheet on iPhone, a form
    /// sheet on iPad. `onPick` gets the chosen files, in order, after the sheet
    /// has been dismissed;
    /// `onImportFromPhotos` gets the controller to present the photo picker from.
    /// `onOpenInNewTab` gets the sheet's state and leaves closing it to the
    /// caller. `restoring` reopens a sheet as it was.
    static func makePresentation(
        store: NotesStore,
        spaceRootPath: String,
        spaceName: String,
        canvasPaths: [String],
        onPick: @escaping ([FileEntryDto]) -> Void,
        onImportFromPhotos: @escaping (UIViewController) -> Void,
        onOpenInNewTab: @escaping (FileEntryDto, RestorableState) -> Void,
        restoring state: RestorableState? = nil
    ) -> UINavigationController {
        let controller = SpaceMediaPickerViewController(
            store: store,
            spaceRootPath: spaceRootPath,
            spaceName: spaceName,
            canvasPaths: canvasPaths,
            onPick: onPick,
            onImportFromPhotos: onImportFromPhotos,
            onOpenInNewTab: onOpenInNewTab,
            restoring: state
        )
        let navigation = UINavigationController(rootViewController: controller)
        navigation.isToolbarHidden = false
        if UIDevice.current.userInterfaceIdiom == .pad {
            navigation.modalPresentationStyle = .formSheet
            navigation.preferredContentSize = CGSize(width: 560, height: 680)
        } else {
            navigation.modalPresentationStyle = .pageSheet
            if let sheet = navigation.sheetPresentationController {
                sheet.detents = [.medium(), .large()]
                sheet.prefersGrabberVisible = true
                if state?.isFullHeight == true {
                    sheet.selectedDetentIdentifier = .large
                }
            }
        }
        return navigation
    }

    private var query: String {
        searchController.searchBar.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        navigationItem.largeTitleDisplayMode = .never
        navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .cancel, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
        updateSelectionUI()

        searchController.obscuresBackgroundDuringPresentation = false
        searchController.hidesNavigationBarDuringPresentation = false
        searchController.searchResultsUpdater = self
        searchController.searchBar.placeholder = "Search \(spaceName)"
        searchController.searchBar.autocapitalizationType = .none
        searchController.searchBar.autocorrectionType = .no
        searchController.searchBar.text = stateToRestore?.query
        navigationItem.searchController = searchController
        navigationItem.hidesSearchBarWhenScrolling = false
        navigationItem.preferredSearchBarPlacement = .stacked
        definesPresentationContext = true

        configureCollectionView()
        emptyView.frame = view.bounds
        emptyView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(emptyView)

        Task { @MainActor [weak self] in
            guard let self else { return }
            var found: [String: Node] = [:]
            self.rootChildren = await self.collectMedia(in: self.spaceRootPath, parent: nil, depth: 0, into: &found)
            self.nodes = found
            // Drop remembered folders that no longer hold media.
            self.expandedFolders = self.expandedFolders.filter { found[$0]?.entry.isDir == true }
            self.isLoading = false
            if let state = self.stateToRestore, state.isSelecting {
                self.selectedPaths = state.selectedPaths.filter { found[$0]?.entry.isDir == false }
                self.setSelecting(true)
            }
            self.applySnapshot()
            self.restoreScrollPosition()
        }
    }

    private func restoreScrollPosition() {
        guard let offset = stateToRestore?.contentOffset else { return }
        stateToRestore = nil
        collectionView.layoutIfNeeded()
        let insets = collectionView.adjustedContentInset
        let maxY = max(-insets.top, collectionView.contentSize.height + insets.bottom - collectionView.bounds.height)
        collectionView.setContentOffset(CGPoint(x: offset.x, y: min(max(offset.y, -insets.top), maxY)), animated: false)
    }

    private var currentState: RestorableState {
        let sheet = navigationController?.sheetPresentationController
        return RestorableState(
            query: query,
            contentOffset: collectionView.contentOffset,
            isFullHeight: sheet?.selectedDetentIdentifier == .large,
            grid: grid,
            isSelecting: isSelecting,
            selectedPaths: selectedPaths
        )
    }

    override var keyCommands: [UIKeyCommand]? {
        [UIKeyCommand(action: #selector(cancel), input: UIKeyCommand.inputEscape)]
    }

    /// Escape leaves selecting first, then closes the sheet.
    @objc private func cancel() {
        if isSelecting {
            setSelecting(false)
        } else {
            dismiss(animated: true)
        }
    }

    // MARK: - Selecting

    private func setSelecting(_ selecting: Bool) {
        guard selecting != isSelecting else { return }
        isSelecting = selecting
        if !selecting {
            selectedPaths.removeAll()
            for indexPath in collectionView.indexPathsForSelectedItems ?? [] {
                collectionView.deselectItem(at: indexPath, animated: false)
            }
        }
        collectionView.isEditing = selecting
        updateSelectionUI()
    }

    /// The title counts what is chosen; the toolbar swaps "Import from Photos…" for
    /// "Insert" while selecting.
    private func updateSelectionUI() {
        let count = selectedPaths.count
        if isSelecting {
            navigationItem.title = switch count {
            case 0: "Select Items"
            case 1: "1 Item Selected"
            default: "\(count) Items Selected"
            }
            navigationItem.rightBarButtonItem = doneSelectingButton
            insertSelectedButton.isEnabled = count > 0
        } else {
            // Same wording as desktop's file dialog for this action.
            navigationItem.title = "Choose an image or video"
            navigationItem.rightBarButtonItem = selectButton
        }
        toolbarItems = [layoutToggle, .flexibleSpace(), isSelecting ? insertSelectedButton : importButton]
        // Swiping the sheet away would lose the chosen files.
        isModalInPresentation = count > 0
    }

    /// Selects the rows of chosen files that are showing, after the list changed.
    private func restoreSelection() {
        guard isSelecting else { return }
        let showing = Set(collectionView.indexPathsForSelectedItems ?? [])
        for path in selectedPaths {
            guard let indexPath = dataSource.indexPath(for: path), !showing.contains(indexPath) else { continue }
            collectionView.selectItem(at: indexPath, animated: false, scrollPosition: [])
        }
    }

    private func insertSelected() {
        let entries = selectedPaths.compactMap { nodes[$0]?.entry }
        guard !entries.isEmpty else { return }
        pick(entries)
    }

    // MARK: - Loading

    /// Lists `folder`'s images, videos and the subfolders that (somewhere below)
    /// hold any, adding them to `nodes`. Returns the kept paths in listing order.
    private func collectMedia(in folder: String, parent: String?, depth: Int, into nodes: inout [String: Node]) async -> [String] {
        guard depth <= Self.maxDepth,
              let entries = try? await store.listDirectory(folder: folder)
        else {
            return []
        }
        var kept: [String] = []
        for entry in entries {
            if entry.isDir {
                let children = await collectMedia(in: entry.path, parent: entry.path, depth: depth + 1, into: &nodes)
                guard !children.isEmpty else { continue }
                nodes[entry.path] = Node(entry: entry, depth: depth, parent: parent, children: children)
                kept.append(entry.path)
            } else if entry.kind == .image || entry.kind == .video {
                let onCanvas = canvasPaths.contains(BookmarkManager.normalizePath(entry.path))
                nodes[entry.path] = Node(
                    entry: entry, depth: depth, parent: parent, children: [], badge: onCanvas ? "On Canvas" : nil
                )
                kept.append(entry.path)
            }
        }
        return kept
    }

    // MARK: - Collection View

    private func configureCollectionView() {
        let layout = FilePreviewLayout.layout(grid: grid, showsHeader: false)
        collectionView = UICollectionView(frame: view.bounds, collectionViewLayout: layout)
        collectionView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        collectionView.backgroundColor = .clear
        collectionView.keyboardDismissMode = .onDrag
        collectionView.allowsMultipleSelectionDuringEditing = true
        collectionView.delegate = self
        collectionView.accessibilityIdentifier = "SpaceMediaPickerResults"
        view.addSubview(collectionView)

        let cellRegistration = UICollectionView.CellRegistration<SpaceMediaPickerCell, String> { [weak self] cell, _, path in
            guard let self, let node = self.nodes[path] else { return }
            self.configure(cell, with: node)
        }
        let gridRegistration = UICollectionView.CellRegistration<FilePreviewCell, String> { [weak self] cell, _, path in
            guard let self, let node = self.nodes[path] else { return }
            let entry = node.entry
            cell.configure(
                kind: entry.kind, path: path, title: FileDisplayFormatting.attributedDisplayName(for: entry),
                subtitle: node.parent.map { URL(fileURLWithPath: $0).lastPathComponent },
                badge: node.badge,
                previewMode: .scaleAspectFit, grid: true
            )
            cell.accessories = [.multiselect(displayed: .whenEditing)]
            cell.accessibilityValue = FileDisplayFormatting.kindDescription(for: entry.kind)
            cell.loadPreview(path: path, kind: entry.kind, bookmarkManager: self.store.bookmarkManager)
        }
        dataSource = UICollectionViewDiffableDataSource(collectionView: collectionView) { [weak self] collectionView, indexPath, path in
            if let self, self.grid, self.nodes[path]?.entry.isDir == false {
                return collectionView.dequeueConfiguredReusableCell(using: gridRegistration, for: indexPath, item: path)
            }
            return collectionView.dequeueConfiguredReusableCell(using: cellRegistration, for: indexPath, item: path)
        }
    }

    private func configure(_ cell: SpaceMediaPickerCell, with node: Node) {
        let entry = node.entry
        cell.indentationLevel = node.depth
        guard !entry.isDir else {
            cell.configureFolder(entry, isExpanded: isExpanded(entry.path))
            return
        }

        let isVideo = entry.kind == .video
        let key = Self.thumbnailKey(for: entry.path)
        let cached = MediaFileLoader.cachedPreview(forKey: key)
        cell.configureMedia(entry, thumbnail: cached?.image, thumbnailSize: Self.thumbnailSize, badge: node.badge)
        guard cached == nil else { return }
        let path = entry.path
        Task { @MainActor [weak self] in
            guard (try? await MediaFileLoader.loadPreview(
                atPath: path,
                isVideo: isVideo,
                maxPixelSize: Self.thumbnailPixelSize,
                cacheKey: key
            )) != nil,
                let self, !self.grid
            else {
                return
            }
            var snapshot = self.dataSource.snapshot()
            guard snapshot.indexOfItem(path) != nil else { return }
            snapshot.reconfigureItems([path])
            await self.dataSource.apply(snapshot, animatingDifferences: false)
        }
    }

    private var isSearching: Bool {
        !query.isEmpty
    }

    private func isExpanded(_ folder: String) -> Bool {
        isSearching || expandedFolders.contains(folder)
    }

    /// Rebuilds the tree. While searching, only media whose name (or a folder
    /// above it) matches are shown, with every folder expanded.
    private func applySnapshot() {
        let query = self.query
        var section = NSDiffableDataSourceSectionSnapshot<String>()

        /// Adds `paths` under `parent`; returns whether anything was added.
        @discardableResult
        func append(_ paths: [String], to parent: String?, ancestorMatches: Bool) -> Bool {
            var addedAny = false
            for path in paths {
                guard let node = nodes[path] else { continue }
                let name = FileDisplayFormatting.plainDisplayName(for: node.entry)
                let matches = query.isEmpty || ancestorMatches || name.localizedStandardContains(query)
                if node.entry.isDir {
                    // Add the folder first so its children have a parent to go under,
                    // then take it out again if nothing inside matched.
                    section.append([path], to: parent)
                    if append(node.children, to: path, ancestorMatches: matches) {
                        addedAny = true
                        if isExpanded(path) {
                            section.expand([path])
                        }
                    } else {
                        section.delete([path])
                    }
                } else if matches {
                    section.append([path], to: parent)
                    addedAny = true
                }
            }
            return addedAny
        }
        let hasAny = append(rootChildren, to: nil, ancestorMatches: false)

        var snapshot = NSDiffableDataSourceSnapshot<Int, String>()
        snapshot.appendSections([0])
        dataSource.apply(snapshot, animatingDifferences: false)
        dataSource.apply(section, to: 0, animatingDifferences: false)
        restoreSelection()
        updateEmptyState(isEmpty: !hasAny, query: query)
    }

    private func toggleFolder(_ path: String) {
        guard !isSearching, let node = nodes[path], node.entry.isDir else { return }
        let expand = !expandedFolders.contains(path)
        if expand {
            expandedFolders.insert(path)
        } else {
            expandedFolders.remove(path)
        }
        if let indexPath = dataSource.indexPath(for: path),
           let cell = collectionView.cellForItem(at: indexPath) as? SpaceMediaPickerCell
        {
            cell.setExpanded(expand, folderName: node.entry.name, animated: true)
        }
        var section = dataSource.snapshot(for: 0)
        if expand {
            section.expand([path])
        } else {
            section.collapse([path])
        }
        let animate = !UIAccessibility.isReduceMotionEnabled
        dataSource.apply(section, to: 0, animatingDifferences: animate)
        restoreSelection()
    }

    private func updateEmptyState(isEmpty: Bool, query: String) {
        guard isEmpty || isLoading else {
            emptyView.isHidden = true
            return
        }
        var configuration = UIContentUnavailableConfiguration.empty()
        if isLoading {
            configuration = .loading()
        } else if !query.isEmpty {
            configuration.image = UIImage(systemName: "magnifyingglass")
            configuration.text = "No images or videos matching “\(query)”"
        } else {
            configuration.image = UIImage(systemName: "photo.on.rectangle")
            configuration.text = "No images or videos"
            configuration.secondaryText = "Images and videos in \(spaceName) will appear here."
        }
        emptyView.configuration = configuration
        emptyView.isHidden = false
    }
}

extension SpaceMediaPickerViewController: UISearchResultsUpdating {
    func updateSearchResults(for searchController: UISearchController) {
        guard !isLoading else { return }
        applySnapshot()
    }
}

extension SpaceMediaPickerViewController: UICollectionViewDelegate {
    /// While selecting, folders are never chosen: tapping one still expands or
    /// collapses it, and a two-finger swipe passes over it.
    func collectionView(_ collectionView: UICollectionView, shouldSelectItemAt indexPath: IndexPath) -> Bool {
        guard isSelecting,
              let path = dataSource.itemIdentifier(for: indexPath),
              let node = nodes[path],
              node.entry.isDir
        else {
            return true
        }
        if !isSwipeSelecting {
            toggleFolder(path)
        }
        return false
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard let path = dataSource.itemIdentifier(for: indexPath), let node = nodes[path] else { return }
        if isSelecting {
            if !selectedPaths.contains(path) {
                selectedPaths.append(path)
            }
            updateSelectionUI()
            return
        }
        collectionView.deselectItem(at: indexPath, animated: true)
        if node.entry.isDir {
            toggleFolder(path)
        } else {
            pick([node.entry])
        }
    }

    func collectionView(_ collectionView: UICollectionView, didDeselectItemAt indexPath: IndexPath) {
        guard isSelecting, let path = dataSource.itemIdentifier(for: indexPath) else { return }
        selectedPaths.removeAll { $0 == path }
        updateSelectionUI()
    }

    func collectionView(_ collectionView: UICollectionView, shouldBeginMultipleSelectionInteractionAt indexPath: IndexPath) -> Bool {
        true
    }

    func collectionView(_ collectionView: UICollectionView, didBeginMultipleSelectionInteractionAt indexPath: IndexPath) {
        isSwipeSelecting = true
        setSelecting(true)
    }

    func collectionViewDidEndMultipleSelectionInteraction(_ collectionView: UICollectionView) {
        isSwipeSelecting = false
    }

    func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
        point: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard let indexPath = indexPaths.first,
              let path = dataSource.itemIdentifier(for: indexPath),
              let entry = nodes[path]?.entry,
              !entry.isDir
        else {
            return nil
        }
        let card = collectionView.cellForItem(at: indexPath) as? FilePreviewCell
        let thumbnail = card?.previewImage ?? MediaFileLoader.cachedPreview(forKey: Self.thumbnailKey(for: path))?.image
        return UIContextMenuConfiguration(
            identifier: path as NSString,
            previewProvider: { [store] in
                MediaPeekViewController(store: store, entry: entry, placeholder: thumbnail)
            },
            actionProvider: { [weak self] _ in
                self?.makeContextMenu(for: entry)
            }
        )
    }

    /// Tapping the peek opens the full preview, as in Photos.
    func collectionView(
        _ collectionView: UICollectionView,
        willPerformPreviewActionForMenuWith configuration: UIContextMenuConfiguration,
        animator: UIContextMenuInteractionCommitAnimating
    ) {
        guard let path = configuration.identifier as? String, let entry = nodes[path]?.entry else { return }
        animator.preferredCommitStyle = .pop
        animator.addCompletion { [weak self] in
            self?.showPreview(of: entry)
        }
    }
}

// MARK: - Actions

extension SpaceMediaPickerViewController {
    fileprivate static func thumbnailKey(for path: String) -> String {
        "\(path)#space-picker-thumb"
    }

    private func pick(_ entries: [FileEntryDto]) {
        let onPick = self.onPick
        navigationController?.dismiss(animated: true) {
            onPick(entries)
        }
    }

    private func makeContextMenu(for entry: FileEntryDto) -> UIMenu {
        var sections: [UIMenuElement] = [
            UIMenu(options: .displayInline, children: [
                UIAction(title: "Insert", image: UIImage(systemName: "plus")) { [weak self] _ in
                    self?.pick([entry])
                },
                UIAction(title: "Preview", image: UIImage(systemName: "eye")) { [weak self] _ in
                    self?.showPreview(of: entry)
                },
            ]),
        ]
        var secondaryActions: [UIMenuElement] = []
        if store.canOpenInTab(path: entry.path) {
            secondaryActions.append(UIAction(title: "Open in New Tab", image: UIImage(systemName: "plus.square.on.square")) { [weak self] _ in
                guard let self else { return }
                self.onOpenInNewTab(entry, self.currentState)
            })
        }
        secondaryActions.append(FilesAppRevealer.makeAction(forPath: entry.path))
        sections.append(UIMenu(options: .displayInline, children: secondaryActions))
        sections.append(UIMenu(options: .displayInline, children: [
            UIAction(title: "Move to Trash", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                self?.confirmTrash(entry)
            },
        ]))
        return UIMenu(children: sections)
    }

    /// Pushes the full viewer (pinch to zoom, or the system playback controls) with
    /// an Insert button, growing the sheet to full height.
    private func showPreview(of entry: FileEntryDto) {
        guard let navigationController else { return }
        let viewer = MediaViewerViewController(store: store, entry: entry)
        let insert = UIBarButtonItem(primaryAction: UIAction(title: "Insert") { [weak self] _ in
            self?.pick([entry])
        })
        insert.style = .done
        viewer.toolbarItems = [.flexibleSpace(), insert, .flexibleSpace()]
        if let sheet = navigationController.sheetPresentationController, sheet.selectedDetentIdentifier != .large {
            sheet.animateChanges {
                sheet.selectedDetentIdentifier = .large
            }
        }
        navigationController.pushViewController(viewer, animated: true)
    }

    private func confirmTrash(_ entry: FileEntryDto) {
        MoveToTrashConfirmation.present(
            fileName: FileDisplayFormatting.plainDisplayName(for: entry),
            from: self
        ) { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    try await self.store.trashItem(path: entry.path)
                    self.removeNode(entry.path)
                    self.selectedPaths.removeAll { $0 == entry.path }
                    self.updateSelectionUI()
                    self.applySnapshot()
                } catch {
                    let alert = UIAlertController(
                        title: "Unable to Complete Action",
                        message: error.localizedDescription,
                        preferredStyle: .alert
                    )
                    alert.addAction(UIAlertAction(title: "OK", style: .default))
                    self.present(alert, animated: true)
                }
            }
        }
    }

    /// Takes `path` out of the tree, and with it any folder left without media.
    private func removeNode(_ path: String) {
        guard let node = nodes.removeValue(forKey: path) else { return }
        guard let parent = node.parent else {
            rootChildren.removeAll { $0 == path }
            return
        }
        nodes[parent]?.children.removeAll { $0 == path }
        if nodes[parent]?.children.isEmpty == true {
            expandedFolders.remove(parent)
            removeNode(parent)
        }
    }
}

// MARK: - Peek

/// What touching and holding a row shows above its menu: the image, or the video
/// playing muted on a loop, at its own aspect ratio.
private final class MediaPeekViewController: UIViewController {
    private let store: NotesStore
    private let entry: FileEntryDto
    private let imageView = UIImageView()
    private var playerLayer: AVPlayerLayer?
    private var looper: AVPlayerLooper?
    private var accessToken: ScopedAccessToken?

    private static let maxSide: CGFloat = 360

    init(store: NotesStore, entry: FileEntryDto, placeholder: UIImage?) {
        self.store = store
        self.entry = entry
        super.init(nibName: nil, bundle: nil)
        imageView.image = placeholder
        preferredContentSize = Self.fittedSize(for: placeholder?.size)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private static func fittedSize(for size: CGSize?) -> CGSize {
        guard let size, size.width > 0, size.height > 0 else {
            return CGSize(width: maxSide, height: maxSide * 3 / 4)
        }
        let scale = maxSide / max(size.width, size.height)
        return CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .secondarySystemBackground
        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        imageView.frame = view.bounds
        imageView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(imageView)

        accessToken = store.bookmarkManager.beginScopedAccess(forPath: entry.path)
        let path = entry.path
        let isVideo = entry.kind == .video
        Task { @MainActor [weak self] in
            if let preview = try? await MediaFileLoader.loadPreview(
                atPath: path,
                isVideo: isVideo,
                maxPixelSize: 1024,
                cacheKey: "\(path)#space-picker-peek"
            ) {
                self?.imageView.image = preview.image
                self?.preferredContentSize = Self.fittedSize(for: preview.naturalSize)
            }
            if isVideo {
                await self?.startVideo()
            }
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        playerLayer?.frame = view.bounds
    }

    private func startVideo() async {
        guard let url = try? await MediaFileLoader.prepareFile(atPath: entry.path) else { return }
        let player = AVQueuePlayer()
        player.isMuted = true
        player.preventsDisplaySleepDuringVideoPlayback = false
        looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: url))
        let layer = AVPlayerLayer(player: player)
        layer.videoGravity = .resizeAspectFill
        layer.frame = view.bounds
        view.layer.addSublayer(layer)
        playerLayer = layer
        player.play()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        playerLayer?.player?.pause()
    }
}

// MARK: - Cell

/// A row in the picker, styled like the Files list: folders get a trailing chevron
/// that turns to point down when expanded; images and videos show a thumbnail.
private final class SpaceMediaPickerCell: UICollectionViewListCell {
    private let chevronView = UIImageView()
    private enum AccessoryState: Equatable {
        case folder
        case media(badge: String?)
    }
    private var accessoryState: AccessoryState?

    private lazy var chevronAccessory = UICellAccessory.customView(
        configuration: UICellAccessory.CustomViewConfiguration(
            customView: chevronView,
            placement: .trailing(displayed: .always),
            reservedLayoutWidth: .actual,
            maintainsFixedSize: true
        )
    )

    override init(frame: CGRect) {
        super.init(frame: frame)
        indentationWidth = 20
        let symbolConfig = UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
        chevronView.image = UIImage(systemName: "chevron.right", withConfiguration: symbolConfig)?
            .imageFlippedForRightToLeftLayoutDirection()
        chevronView.tintColor = .tertiaryLabel
        chevronView.contentMode = .center
        chevronView.frame = CGRect(x: 0, y: 0, width: 20, height: 20)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        chevronView.layer.removeAllAnimations()
    }

    func configureFolder(_ entry: FileEntryDto, isExpanded: Bool) {
        var content = defaultContentConfiguration()
        content.attributedText = FileDisplayFormatting.attributedDisplayName(for: entry)
        content.textProperties.numberOfLines = 1
        content.image = UIImage(
            systemName: FileDisplayFormatting.symbolName(for: .folder),
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .regular)
        )
        content.imageProperties.tintColor = FileDisplayFormatting.symbolTintColor(for: .folder)
        content.imageProperties.reservedLayoutSize = CGSize(width: 28, height: 28)
        contentConfiguration = content

        if accessoryState != .folder {
            accessories = [chevronAccessory]
            accessoryState = .folder
        }
        setExpanded(isExpanded, folderName: entry.name, animated: false)
        accessibilityLabel = entry.name
        accessibilityTraits = .button
    }

    func configureMedia(_ entry: FileEntryDto, thumbnail: UIImage?, thumbnailSize: CGSize, badge: String?) {
        var content = defaultContentConfiguration()
        content.attributedText = FileDisplayFormatting.attributedDisplayName(for: entry)
        content.textProperties.numberOfLines = 1
        content.textProperties.lineBreakMode = .byTruncatingMiddle
        if let thumbnail {
            content.image = thumbnail
            content.imageProperties.maximumSize = thumbnailSize
            content.imageProperties.cornerRadius = 5
        } else {
            content.image = UIImage(
                systemName: FileDisplayFormatting.symbolName(for: entry.kind),
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .regular)
            )
            content.imageProperties.tintColor = FileDisplayFormatting.symbolTintColor(for: entry.kind)
        }
        content.imageProperties.reservedLayoutSize = thumbnailSize
        contentConfiguration = content

        if accessoryState != .media(badge: badge) {
            var items: [UICellAccessory] = [.multiselect(displayed: .whenEditing)]
            if let badge {
                items.append(.label(text: badge, options: .init(font: .preferredFont(forTextStyle: .caption1))))
            }
            accessories = items
            accessoryState = .media(badge: badge)
        }
        accessibilityLabel = [FileDisplayFormatting.plainDisplayName(for: entry), badge].compactMap { $0 }.joined(separator: ", ")
        accessibilityHint = nil
        accessibilityValue = entry.kind == .video ? "Video" : "Image"
        accessibilityTraits = .button
    }

    func setExpanded(_ expanded: Bool, folderName: String, animated: Bool) {
        accessibilityValue = expanded ? "Expanded" : "Collapsed"
        accessibilityHint = expanded ? "Collapses \(folderName)" : "Expands \(folderName)"
        let angle: CGFloat = effectiveUserInterfaceLayoutDirection == .rightToLeft ? -.pi / 2 : .pi / 2
        let transform = expanded ? CGAffineTransform(rotationAngle: angle) : .identity
        guard animated, !UIAccessibility.isReduceMotionEnabled else {
            chevronView.transform = transform
            return
        }
        UIView.animate(
            withDuration: 0.28,
            delay: 0,
            usingSpringWithDamping: 1,
            initialSpringVelocity: 0,
            options: [.allowUserInteraction, .beginFromCurrentState]
        ) {
            self.chevronView.transform = transform
        }
    }
}
