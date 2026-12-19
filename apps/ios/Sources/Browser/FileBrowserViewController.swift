import UIKit
import UniformTypeIdentifiers

@MainActor
protocol FileBrowserDelegate: AnyObject {
    func fileBrowser(_ controller: FileBrowserViewController, didSelectFile entry: FileEntryDto, inSpace space: SpaceDto)
    func fileBrowser(_ controller: FileBrowserViewController, didRequestOpenInNewTab entry: FileEntryDto, inSpace space: SpaceDto)
    func fileBrowser(_ controller: FileBrowserViewController, didSelectSpace space: SpaceDto)
    func fileBrowserDidRequestOpenSpace(_ controller: FileBrowserViewController)
    func fileBrowserDidRequestNewSpaceInFolder(_ controller: FileBrowserViewController)
    func fileBrowserDidRequestCreateLocalSpace(_ controller: FileBrowserViewController)
    func fileBrowserDidRequestManageSpaces(_ controller: FileBrowserViewController)
    func fileBrowser(_ controller: FileBrowserViewController, didRequestReauthorizeSpace space: SpaceDto)
    func fileBrowser(_ controller: FileBrowserViewController, didRequestRemoveSpace space: SpaceDto)
}

/// Primary column displaying the active Space's folder contents, CRUD actions,
/// context menus, and drag-and-drop moves with automatic closed-canvas reference
/// rewriting.
///
/// The root instance displays the active Space with its name as a large title
/// button that opens a menu to switch or add Spaces. Tapping a subfolder row
/// pushes a child `FileBrowserViewController` onto the navigation stack for
/// native back navigation, while tapping a folder row's trailing chevron
/// expands or collapses its contents inline with a smooth slide animation.
final class FileBrowserViewController: UIViewController {
    private static let spaceHeaderElementKind = "SpaceTitleHeader"
    private static let inlineTitleRevealOffset: CGFloat = 44
    private static let maxExpansionDepth = 16
    fileprivate static let folderAnimationDuration: TimeInterval = 0.28
    fileprivate static let folderAnimationDamping: CGFloat = 1.0
    static var springExpandDelay: Duration = .milliseconds(600)

    enum DropValidation: Equatable {
        case valid
        case noOp
        case forbidden
    }

    struct DropTarget: Equatable {
        let directoryPath: String
        let normalizedDirectoryPath: String
        let isCurrentDirectory: Bool
        let hoveredFolderRow: VisibleRow?
    }

    struct VisibleRow: Equatable {
        let id: String
        let entry: FileEntryDto
        let depth: Int
        let isExpanded: Bool
    }

    weak var delegate: FileBrowserDelegate?

    /// Makes the tabs button. It shows in compact width (iPhone), where the
    /// Files list is the screen you return to between documents; on iPad the
    /// document column beside the list has it.
    var makeTabsButton: (() -> UIBarButtonItem?)? {
        didSet { updateTabsButton() }
    }
    private var tabsButton: UIBarButtonItem?
    private var addButton: UIBarButtonItem?

    private let store: NotesStore
    private let isSpaceRoot: Bool
    private var collectionViewLayout: FolderTreeCollectionViewLayout!
    private var collectionView: UICollectionView!
    private var dataSource: UICollectionViewDiffableDataSource<Int, String>!
    private let emptyStateView = UIContentUnavailableView(configuration: .empty())
    private weak var spaceHeaderView: SpaceTitleHeaderView?
    private var observers: [NSObjectProtocol] = []

    private var currentSpace: SpaceDto?
    private var currentDirectoryPath: String?
    private var currentEntries: [FileEntryDto] = []
    private var expandedFolders: Set<String> = []
    private var childrenByFolder: [String: [FileEntryDto]] = [:]
    private var visibleRows: [VisibleRow] = []
    private var rowsByID: [String: VisibleRow] = [:]
    private struct PendingSlideCell {
        let cell: FileBrowserCell
        let token: UInt64
    }

    private var selectedFilePath: String?
    private var loadTask: Task<Void, Never>?
    private var folderToggleTasks: [String: Task<Void, Never>] = [:]
    private var springExpandTask: Task<Void, Never>?
    private var springExpandCandidateKey: String?
    private var highlightedDropFolderKey: String?
    private var isRootDropHighlighted = false
    private var activeExpandIndexPaths: Set<IndexPath>?
    private var capturedAppearingSlides: [PendingSlideCell] = []
    private var isShowingInlineTitle = false

    private var currentSpaceTitleText: String {
        currentSpace?.name ?? "Files"
    }

    /// Creates the root file browser for the Files tab (Space root + Space switcher).
    init(store: NotesStore) {
        self.store = store
        self.isSpaceRoot = true
        super.init(nibName: nil, bundle: nil)
    }

    /// Creates a pushed subfolder browser inside `space`.
    init(store: NotesStore, space: SpaceDto, directoryPath: String) {
        self.store = store
        self.isSpaceRoot = false
        self.currentSpace = space
        self.currentDirectoryPath = directoryPath
        super.init(nibName: nil, bundle: nil)
        self.title = URL(fileURLWithPath: directoryPath).lastPathComponent
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    deinit {
        loadTask?.cancel()
        springExpandTask?.cancel()
        for task in folderToggleTasks.values {
            task.cancel()
        }
        for observer in observers {
            store.notificationCenter.removeObserver(observer)
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        navigationItem.largeTitleDisplayMode = isSpaceRoot ? .never : .always
        navigationItem.backButtonDisplayMode = .minimal

        configureNavigationBar()
        configureCollectionView()
        configureEmptyStateView()
        registerObservers()

        if isSpaceRoot {
            if let pendingSpace = currentSpace {
                showSpace(pendingSpace)
            } else {
                showNoSpaceState()
            }
        } else {
            loadCurrentDirectory(animated: false)
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        updateTabsButton()
        navigationController?.navigationBar.prefersLargeTitles = true

        if splitViewController?.isCollapsed == true,
           let selectedIndexPaths = collectionView?.indexPathsForSelectedItems
        {
            for indexPath in selectedIndexPaths {
                collectionView.deselectItem(at: indexPath, animated: animated)
            }
        }

        if let space = currentSpace,
           let directoryPath = currentDirectoryPath,
           store.spaceAccessState(for: space) == .accessible
        {
            store.monitorWorkspace(spaceRoot: space.path, directoryPath: directoryPath)
        }
    }

    // MARK: - Public API

    func showSpace(_ space: SpaceDto) {
        resetExpansionState()
        currentSpace = space
        currentDirectoryPath = space.path
        selectedFilePath = nil

        guard isViewLoaded else { return }
        resetScrollToTop()
        refreshSpaceHeader()
        updateNewItemButtonState()

        let accessState = store.spaceAccessState(for: space)
        switch accessState {
        case .accessible:
            Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    let alreadyActive = self.store.activeWorkspace().map(BookmarkManager.normalizePath)
                        == BookmarkManager.normalizePath(space.path)
                    if !alreadyActive {
                        try await self.store.openExistingSpace(space)
                    }
                    self.store.monitorWorkspace(spaceRoot: space.path, directoryPath: space.path)
                    self.loadCurrentDirectory(animated: false)
                } catch let accessError as SpaceAccessError {
                    self.showAccessErrorState(for: space, error: accessError)
                } catch {
                    self.showLoadErrorState(for: space, error: error)
                }
            }
        case .missing:
            store.monitorWorkspace(spaceRoot: nil, directoryPath: nil)
            showAccessErrorState(for: space, error: .missingFolder(path: space.path))
        case .permissionRevoked:
            store.monitorWorkspace(spaceRoot: nil, directoryPath: nil)
            showAccessErrorState(for: space, error: .permissionRevoked(path: space.path))
        }
    }

    func clearSpaceIfMatching(_ removedSpacePath: String) {
        guard let currentSpace,
              BookmarkManager.normalizePath(currentSpace.path) == BookmarkManager.normalizePath(removedSpacePath)
        else {
            return
        }
        clearSpace()
    }

    func clearSpace() {
        loadTask?.cancel()
        resetExpansionState()
        currentSpace = nil
        currentDirectoryPath = nil
        currentEntries = []
        selectedFilePath = nil
        store.monitorWorkspace(spaceRoot: nil, directoryPath: nil)
        if isViewLoaded {
            showNoSpaceState()
        }
    }

    private func resetExpansionState() {
        clearDragDropState()
        for task in folderToggleTasks.values {
            task.cancel()
        }
        folderToggleTasks.removeAll()
        expandedFolders.removeAll()
        childrenByFolder.removeAll()
        visibleRows.removeAll()
        rowsByID.removeAll()
        collectionViewLayout?.pendingTransition = nil
    }

    func refreshSpaceHeader() {
        guard isSpaceRoot, isViewLoaded else { return }
        if let currentSpace {
            let normalized = BookmarkManager.normalizePath(currentSpace.path)
            if let refreshed = store.spaces().first(where: { BookmarkManager.normalizePath($0.path) == normalized }) {
                self.currentSpace = refreshed
            }
        }

        let displayTitle = currentSpaceTitleText
        navigationItem.backButtonTitle = displayTitle
        navigationItem.title = isShowingInlineTitle ? displayTitle : nil
        navigationItem.titleMenuProvider = { [weak self] _ in
            self?.makeSpacesMenu()
        }
        spaceHeaderView?.configure(title: displayTitle, menu: makeDeferredSpacesMenu())
    }

    // MARK: - Setup

    private func configureNavigationBar() {
        let newMenu = UIMenu(children: [
            UIAction(
                title: "New Markdown",
                image: UIImage(systemName: "doc.badge.plus")
            ) { [weak self] _ in
                self?.createNote()
            },
            UIAction(
                title: "New Canvas",
                image: UIImage(systemName: "square.grid.2x2")
            ) { [weak self] _ in
                self?.createCanvas()
            },
            UIAction(
                title: "New Folder",
                image: UIImage(systemName: "folder.badge.plus")
            ) { [weak self] _ in
                self?.createFolder()
            },
        ])

        let addButton = UIBarButtonItem(
            image: UIImage(systemName: "plus"),
            menu: newMenu
        )
        addButton.accessibilityLabel = "Create Note, Canvas, or Folder"
        self.addButton = addButton
        navigationItem.rightBarButtonItem = addButton
        updateTabsButton()

        if isSpaceRoot {
            refreshSpaceHeader()
        }
        updateNewItemButtonState()
    }

    private func configureCollectionView() {
        var listConfig = UICollectionLayoutListConfiguration(appearance: .insetGrouped)
        listConfig.showsSeparators = true
        listConfig.trailingSwipeActionsConfigurationProvider = { [weak self] indexPath in
            self?.makeSwipeActions(at: indexPath)
        }

        let layoutConfig = UICollectionViewCompositionalLayoutConfiguration()
        if isSpaceRoot {
            let headerSize = NSCollectionLayoutSize(
                widthDimension: .fractionalWidth(1.0),
                heightDimension: .estimated(56)
            )
            let headerItem = NSCollectionLayoutBoundarySupplementaryItem(
                layoutSize: headerSize,
                elementKind: Self.spaceHeaderElementKind,
                alignment: .top
            )
            layoutConfig.boundarySupplementaryItems = [headerItem]
        }

        let layout = FolderTreeCollectionViewLayout(
            sectionProvider: { [weak self] _, environment in
                let section = NSCollectionLayoutSection.list(using: listConfig, layoutEnvironment: environment)
                if self?.isSpaceRoot == true {
                    section.contentInsets.top = 8
                }
                let backdrop = NSCollectionLayoutDecorationItem.background(
                    elementKind: FolderTreeCollectionViewLayout.sectionBackdropElementKind
                )
                backdrop.zIndex = 0
                section.decorationItems = [backdrop]
                return section
            },
            configuration: layoutConfig
        )
        layout.register(
            SectionCardBackdropView.self,
            forDecorationViewOfKind: FolderTreeCollectionViewLayout.sectionBackdropElementKind
        )
        collectionViewLayout = layout

        collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        collectionView.backgroundColor = .systemGroupedBackground
        collectionView.alwaysBounceVertical = true
        collectionView.delegate = self
        collectionView.dragDelegate = self
        collectionView.dropDelegate = self
        collectionView.dragInteractionEnabled = true
        view.addSubview(collectionView)

        NSLayoutConstraint.activate([
            collectionView.topAnchor.constraint(equalTo: view.topAnchor),
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        let cellRegistration = UICollectionView.CellRegistration<FileBrowserCell, String> { [weak self] cell, _, rowID in
            guard let self, let row = self.rowsByID[rowID] else { return }
            cell.configure(entry: row.entry, depth: row.depth, isExpanded: row.isExpanded)
            cell.setDropTargetHighlighted(row.id == self.highlightedDropFolderKey, animated: false)
            if row.entry.isDir {
                let folderPath = row.entry.path
                cell.onToggleExpand = { [weak self] in
                    self?.toggleFolderExpansion(for: folderPath)
                }
            } else {
                cell.onToggleExpand = nil
            }
        }

        let headerRegistration = UICollectionView.SupplementaryRegistration<SpaceTitleHeaderView>(
            elementKind: Self.spaceHeaderElementKind
        ) { [weak self] headerView, _, _ in
            guard let self else { return }
            self.spaceHeaderView = headerView
            headerView.configure(
                title: self.currentSpaceTitleText,
                menu: self.makeDeferredSpacesMenu()
            )
            headerView.setDropTargetHighlighted(self.isRootDropHighlighted)
        }

        dataSource = UICollectionViewDiffableDataSource<Int, String>(
            collectionView: collectionView
        ) { collectionView, indexPath, rowID in
            collectionView.dequeueConfiguredReusableCell(using: cellRegistration, for: indexPath, item: rowID)
        }

        if isSpaceRoot {
            dataSource.supplementaryViewProvider = { collectionView, kind, indexPath in
                guard kind == Self.spaceHeaderElementKind else { return nil }
                return collectionView.dequeueConfiguredReusableSupplementary(
                    using: headerRegistration,
                    for: indexPath
                )
            }
        }
    }

    private func configureEmptyStateView() {
        emptyStateView.translatesAutoresizingMaskIntoConstraints = false
        emptyStateView.isHidden = true
        view.addSubview(emptyStateView)

        let topOffset: CGFloat = isSpaceRoot ? 64 : 0
        NSLayoutConstraint.activate([
            emptyStateView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: topOffset),
            emptyStateView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            emptyStateView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            emptyStateView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }

    private func setEmptyState(_ configuration: UIContentUnavailableConfiguration?) {
        if let configuration {
            emptyStateView.configuration = configuration
            emptyStateView.isHidden = false
        } else {
            emptyStateView.isHidden = true
        }
    }

    private func resetScrollToTop() {
        isShowingInlineTitle = false
        if isSpaceRoot {
            navigationItem.title = nil
        }
        let topY = -collectionView.adjustedContentInset.top
        if collectionView.contentOffset.y > topY {
            collectionView.setContentOffset(CGPoint(x: 0, y: topY), animated: false)
        }
    }

    private func registerObservers() {
        var names: [Notification.Name] = [
            NotesStore.workspaceDidChangeNotification,
            NotesStore.externalDirectoryChangeNotification,
        ]
        if isSpaceRoot {
            names.append(NotesStore.spacesDidChangeNotification)
        }
        for name in names {
            let token = store.notificationCenter.addObserver(
                forName: name,
                object: store,
                queue: .main
            ) { [weak self] notification in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if notification.name == NotesStore.spacesDidChangeNotification {
                        self.refreshSpaceHeader()
                    } else {
                        self.handleWorkspaceUpdated()
                    }
                }
            }
            observers.append(token)
        }
    }

    // MARK: - Spaces Menu

    private func makeDeferredSpacesMenu() -> UIMenu {
        UIMenu(children: [
            UIDeferredMenuElement.uncached { [weak self] completion in
                guard let self else {
                    completion([])
                    return
                }
                completion(self.makeSpacesMenuElements())
            },
        ])
    }

    private func makeSpacesMenu() -> UIMenu {
        UIMenu(children: makeSpacesMenuElements())
    }

    private func makeSpacesMenuElements() -> [UIMenuElement] {
        let spaces = store.spaces()
        let activeNormalized = currentSpace.map { BookmarkManager.normalizePath($0.path) }

        let pinned = spaces.filter(\.pinned)
        let regular = spaces.filter { !$0.pinned }

        func makeSpaceAction(_ space: SpaceDto) -> UIAction {
            let accessState = store.spaceAccessState(for: space)
            let isCurrent = BookmarkManager.normalizePath(space.path) == activeNormalized
            let image = SpaceIconRenderer.render(
                space.icon,
                accessState: accessState,
                bookmarkManager: store.bookmarkManager,
                size: CGSize(width: 20, height: 20),
                cornerRadius: 5
            )
            let action = UIAction(
                title: space.name,
                image: image,
                state: isCurrent ? .on : .off
            ) { [weak self] _ in
                guard let self else { return }
                self.delegate?.fileBrowser(self, didSelectSpace: space)
            }
            switch accessState {
            case .accessible:
                break
            case .missing:
                action.subtitle = "Folder not found"
            case .permissionRevoked:
                action.subtitle = "Access needed"
            }
            return action
        }

        var sections: [UIMenuElement] = []

        if !pinned.isEmpty {
            sections.append(UIMenu(
                title: "Pinned",
                options: .displayInline,
                children: pinned.map(makeSpaceAction)
            ))
        }
        if !regular.isEmpty {
            sections.append(UIMenu(
                title: pinned.isEmpty ? "" : "Spaces",
                options: .displayInline,
                children: regular.map(makeSpaceAction)
            ))
        }

        let addActions: [UIMenuElement] = [
            UIAction(
                title: "Open Folder…",
                image: UIImage(systemName: "folder.badge.plus")
            ) { [weak self] _ in
                guard let self else { return }
                self.delegate?.fileBrowserDidRequestOpenSpace(self)
            },
            UIAction(
                title: "New Space in Folder…",
                image: UIImage(systemName: "plus.rectangle.on.folder")
            ) { [weak self] _ in
                guard let self else { return }
                self.delegate?.fileBrowserDidRequestNewSpaceInFolder(self)
            },
            UIAction(
                title: "New Space on This Device…",
                image: UIImage(systemName: "iphone")
            ) { [weak self] _ in
                guard let self else { return }
                self.delegate?.fileBrowserDidRequestCreateLocalSpace(self)
            },
        ]
        sections.append(UIMenu(options: .displayInline, children: addActions))

        if !spaces.isEmpty {
            sections.append(UIMenu(options: .displayInline, children: [
                UIAction(
                    title: "Manage Spaces…",
                    image: UIImage(systemName: "slider.horizontal.3")
                ) { [weak self] _ in
                    guard let self else { return }
                    self.delegate?.fileBrowserDidRequestManageSpaces(self)
                },
            ]))
        }

        return sections
    }

    func makeSpacesMenuForTesting() -> UIMenu {
        makeSpacesMenu()
    }

    // MARK: - Navigation & Loading

    func openSubfolder(_ folderPath: String) {
        guard let space = currentSpace else { return }
        let child = FileBrowserViewController(
            store: store,
            space: space,
            directoryPath: folderPath
        )
        child.delegate = delegate
        child.makeTabsButton = makeTabsButton
        navigationController?.pushViewController(child, animated: true)
    }

    /// Shows the tabs button when the Files list is a screen of its own (the
    /// split view is collapsed, as on iPhone). `MainSplitViewController` calls
    /// this when the split view collapses or expands.
    func updateTabsButton() {
        guard isViewLoaded, let addButton else { return }
        let showTabs = (splitViewController?.isCollapsed ?? true) && makeTabsButton != nil
        if showTabs, tabsButton == nil {
            tabsButton = makeTabsButton?()
        } else if !showTabs {
            tabsButton = nil
        }
        // The add button stays first: `updateNewItemButtonState` enables it via
        // `rightBarButtonItem`.
        navigationItem.rightBarButtonItems = [addButton] + (tabsButton.map { [$0] } ?? [])
    }

    private func handleWorkspaceUpdated() {
        guard let space = currentSpace else { return }
        let state = store.spaceAccessState(for: space)
        switch state {
        case .accessible:
            if let dir = currentDirectoryPath, !isDirectoryAccessible(dir) {
                if !isSpaceRoot {
                    navigationController?.popViewController(animated: true)
                    return
                }
                currentDirectoryPath = space.path
                store.monitorWorkspace(spaceRoot: space.path, directoryPath: space.path)
            }
            loadCurrentDirectory(animated: true)
        case .missing:
            showAccessErrorState(for: space, error: .missingFolder(path: space.path))
        case .permissionRevoked:
            showAccessErrorState(for: space, error: .permissionRevoked(path: space.path))
        }
    }

    private func isDirectoryAccessible(_ path: String) -> Bool {
        (try? store.bookmarkManager.withAccess(toPath: path) {
            var isDir: ObjCBool = false
            return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
        }) ?? false
    }

    private func loadCurrentDirectory(animated: Bool) {
        guard let space = currentSpace, let directoryPath = currentDirectoryPath else {
            showNoSpaceState()
            return
        }

        if isSpaceRoot {
            refreshSpaceHeader()
        } else {
            title = currentFolderTitle(space: space, directoryPath: directoryPath)
        }
        updateNewItemButtonState()

        loadTask?.cancel()
        let expandedSnapshot = expandedFolders

        loadTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let entries = try await self.store.listDirectory(folder: directoryPath)
                guard !Task.isCancelled else { return }

                let subtree = await self.refreshExpandedDescendants(
                    under: entries,
                    expanded: expandedSnapshot
                )
                guard !Task.isCancelled else { return }

                self.currentEntries = entries
                for (folderKey, children) in subtree.children {
                    self.childrenByFolder[folderKey] = children
                }
                for missingKey in subtree.missingExpandedKeys {
                    self.expandedFolders.remove(missingKey)
                    self.childrenByFolder.removeValue(forKey: missingKey)
                }

                let rows = self.buildVisibleRows(
                    from: entries,
                    expandedFolders: self.expandedFolders,
                    childrenByFolder: self.childrenByFolder
                )
                self.applyVisibleRows(rows, animated: animated)
            } catch let accessError as SpaceAccessError {
                guard !Task.isCancelled else { return }
                self.showAccessErrorState(for: space, error: accessError)
            } catch {
                guard !Task.isCancelled else { return }
                self.showLoadErrorState(for: space, error: error)
            }
        }
    }

    // MARK: - Inline Folder Expand / Collapse

    func toggleFolderExpansion(for folderPath: String) {
        let key = BookmarkManager.normalizePath(folderPath)
        if springExpandCandidateKey == key {
            cancelSpringExpand()
        }
        if let inFlight = folderToggleTasks.removeValue(forKey: key) {
            inFlight.cancel()
            return
        }
        if expandedFolders.contains(key) {
            collapseFolder(normalizedKey: key)
        } else {
            expandFolder(folderPath: folderPath, normalizedKey: key)
        }
    }

    private func expandFolderIfNeeded(folderPath: String) {
        let key = BookmarkManager.normalizePath(folderPath)
        guard !expandedFolders.contains(key), folderToggleTasks[key] == nil else { return }
        expandFolder(folderPath: folderPath, normalizedKey: key)
    }

    private func collapseFolder(normalizedKey key: String) {
        guard expandedFolders.contains(key) else { return }

        let previousRows = visibleRows
        let folderIndex = previousRows.firstIndex(where: { $0.id == key })
        var removedIndexPaths: [IndexPath] = []
        if let folderIndex {
            let parentDepth = previousRows[folderIndex].depth
            var idx = folderIndex + 1
            while idx < previousRows.count && previousRows[idx].depth > parentDepth {
                removedIndexPaths.append(IndexPath(item: idx, section: 0))
                idx += 1
            }
        }

        expandedFolders.remove(key)
        let nextRows = buildVisibleRows(
            from: currentEntries,
            expandedFolders: expandedFolders,
            childrenByFolder: childrenByFolder
        )

        let folderIndexPath = folderIndex.map { IndexPath(item: $0, section: 0) }
        if let folderIndexPath,
           !removedIndexPaths.isEmpty,
           let anchorFrame = collectionView.layoutAttributesForItem(at: folderIndexPath)?.frame
        {
            let hasSiblingBelow = (folderIndexPath.item + 1) < nextRows.count
            collectionViewLayout.pendingTransition = FolderTreeCollectionViewLayout.SlideTransition(
                direction: .collapse,
                anchorFrame: anchorFrame,
                anchorIsFirstRow: folderIndexPath.item == 0,
                hasSiblingBelow: hasSiblingBelow,
                affectedIndexPaths: removedIndexPaths
            )
        }

        applyVisibleRows(
            nextRows,
            animated: true,
            animatedFolderToggle: (indexPath: folderIndexPath, isExpanded: false)
        )
    }

    private func expandFolder(folderPath: String, normalizedKey key: String) {
        let expandedSnapshot = expandedFolders
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.folderToggleTasks.removeValue(forKey: key) }

            do {
                let entries = try await self.store.listDirectory(folder: folderPath)
                guard !Task.isCancelled else { return }

                let descendants = await self.refreshExpandedDescendants(
                    under: entries,
                    expanded: expandedSnapshot
                )
                guard !Task.isCancelled else { return }

                guard let folderIndex = self.visibleRows.firstIndex(where: { $0.id == key }) else {
                    return
                }

                self.childrenByFolder[key] = entries
                for (childKey, childEntries) in descendants.children {
                    self.childrenByFolder[childKey] = childEntries
                }
                for missingKey in descendants.missingExpandedKeys {
                    self.expandedFolders.remove(missingKey)
                    self.childrenByFolder.removeValue(forKey: missingKey)
                }
                self.expandedFolders.insert(key)

                let nextRows = self.buildVisibleRows(
                    from: self.currentEntries,
                    expandedFolders: self.expandedFolders,
                    childrenByFolder: self.childrenByFolder
                )

                guard let nextFolderIndex = nextRows.firstIndex(where: { $0.id == key }) else {
                    self.applyVisibleRows(nextRows, animated: true)
                    return
                }

                let parentDepth = nextRows[nextFolderIndex].depth
                var insertedIndexPaths: [IndexPath] = []
                var idx = nextFolderIndex + 1
                while idx < nextRows.count && nextRows[idx].depth > parentDepth {
                    insertedIndexPaths.append(IndexPath(item: idx, section: 0))
                    idx += 1
                }

                let folderIndexPath = IndexPath(item: folderIndex, section: 0)
                if !insertedIndexPaths.isEmpty,
                   let anchorFrame = self.collectionView.layoutAttributesForItem(at: folderIndexPath)?.frame
                {
                    let hasSiblingBelow = (nextFolderIndex + 1 + insertedIndexPaths.count) < nextRows.count
                    self.collectionViewLayout.pendingTransition = FolderTreeCollectionViewLayout.SlideTransition(
                        direction: .expand,
                        anchorFrame: anchorFrame,
                        anchorIsFirstRow: folderIndexPath.item == 0,
                        hasSiblingBelow: hasSiblingBelow,
                        affectedIndexPaths: insertedIndexPaths
                    )
                }

                self.applyVisibleRows(
                    nextRows,
                    animated: true,
                    animatedFolderToggle: (indexPath: IndexPath(item: nextFolderIndex, section: 0), isExpanded: true)
                )
            } catch {
                guard !Task.isCancelled else { return }
                self.presentError(error)
            }
        }
        folderToggleTasks[key] = task
    }

    private struct SubtreeRefreshResult {
        var children: [String: [FileEntryDto]] = [:]
        var missingExpandedKeys: Set<String> = []
    }

    private func refreshExpandedDescendants(
        under entries: [FileEntryDto],
        expanded: Set<String>
    ) async -> SubtreeRefreshResult {
        var result = SubtreeRefreshResult()
        var visited: Set<String> = []

        func walk(_ levelEntries: [FileEntryDto], depth: Int) async {
            guard depth < Self.maxExpansionDepth else { return }
            for entry in levelEntries where entry.isDir {
                guard !Task.isCancelled else { return }
                let key = BookmarkManager.normalizePath(entry.path)
                guard expanded.contains(key), visited.insert(key).inserted else { continue }
                do {
                    let children = try await store.listDirectory(folder: entry.path)
                    result.children[key] = children
                    await walk(children, depth: depth + 1)
                } catch {
                    result.missingExpandedKeys.insert(key)
                }
            }
        }

        await walk(entries, depth: 0)
        return result
    }

    private func buildVisibleRows(
        from rootEntries: [FileEntryDto],
        expandedFolders: Set<String>,
        childrenByFolder: [String: [FileEntryDto]]
    ) -> [VisibleRow] {
        var rows: [VisibleRow] = []
        var visited: Set<String> = []

        func appendLevel(_ entries: [FileEntryDto], depth: Int) {
            for entry in entries {
                let key = BookmarkManager.normalizePath(entry.path)
                guard visited.insert(key).inserted else { continue }
                let isExpanded = entry.isDir && depth < Self.maxExpansionDepth && expandedFolders.contains(key)
                rows.append(VisibleRow(id: key, entry: entry, depth: depth, isExpanded: isExpanded))
                if isExpanded, let children = childrenByFolder[key] {
                    appendLevel(children, depth: depth + 1)
                }
            }
        }

        appendLevel(rootEntries, depth: 0)
        return rows
    }

    private func remapExpandedPaths(fromOldPrefix oldPath: String, toNewPrefix newPath: String) {
        let oldNorm = BookmarkManager.normalizePath(oldPath)
        let newNorm = BookmarkManager.normalizePath(newPath)
        guard oldNorm != newNorm else { return }

        let oldPrefixSlash = oldNorm + "/"
        func remap(_ key: String) -> String {
            if key == oldNorm {
                return newNorm
            }
            if key.hasPrefix(oldPrefixSlash) {
                return newNorm + "/" + String(key.dropFirst(oldPrefixSlash.count))
            }
            return key
        }

        expandedFolders = Set(expandedFolders.map(remap))
        var remappedChildren: [String: [FileEntryDto]] = [:]
        remappedChildren.reserveCapacity(childrenByFolder.count)
        for (key, value) in childrenByFolder {
            remappedChildren[remap(key)] = value
        }
        childrenByFolder = remappedChildren
    }

    private func pruneExpandedPaths(under path: String) {
        let norm = BookmarkManager.normalizePath(path)
        let prefixSlash = norm + "/"
        expandedFolders = expandedFolders.filter { $0 != norm && !$0.hasPrefix(prefixSlash) }
        childrenByFolder = childrenByFolder.filter { key, _ in
            key != norm && !key.hasPrefix(prefixSlash)
        }
    }

    private func applyEmptySnapshot() {
        visibleRows = []
        rowsByID = [:]
        collectionViewLayout.pendingTransition = nil
        var snapshot = NSDiffableDataSourceSnapshot<Int, String>()
        if isSpaceRoot {
            snapshot.appendSections([0])
        }
        dataSource.apply(snapshot, animatingDifferences: false)
    }

    private func applyVisibleRows(
        _ nextRows: [VisibleRow],
        animated: Bool,
        animatedFolderToggle: (indexPath: IndexPath?, isExpanded: Bool)? = nil
    ) {
        let previousRowsByID = rowsByID
        visibleRows = nextRows
        rowsByID = Dictionary(uniqueKeysWithValues: nextRows.map { ($0.id, $0) })

        var snapshot = NSDiffableDataSourceSnapshot<Int, String>()
        snapshot.appendSections([0])
        snapshot.appendItems(nextRows.map(\.id), toSection: 0)

        let toggledID: String? = animatedFolderToggle?.indexPath.flatMap { indexPath in
            indexPath.item < nextRows.count ? nextRows[indexPath.item].id : nil
        }
        let itemsToReconfigure: [String] = nextRows.compactMap { row in
            guard let old = previousRowsByID[row.id] else { return nil }
            guard row.id != toggledID else { return nil }
            return old != row ? row.id : nil
        }
        if !itemsToReconfigure.isEmpty {
            snapshot.reconfigureItems(itemsToReconfigure)
        }

        if let toggle = animatedFolderToggle, animated {
            let cell = toggle.indexPath.flatMap { collectionView.cellForItem(at: $0) as? FileBrowserCell }
            let row = toggledID.flatMap { rowsByID[$0] }
            let duration = UIAccessibility.isReduceMotionEnabled ? 0.18 : Self.folderAnimationDuration

            var disappearingSlides: [PendingSlideCell] = []
            if let transition = collectionViewLayout.pendingTransition {
                switch transition.direction {
                case .collapse:
                    for indexPath in transition.orderByIndexPath.keys {
                        guard let browserCell = collectionView.cellForItem(at: indexPath) as? FileBrowserCell else {
                            continue
                        }
                        let token = browserCell.prepareSlideDisappear()
                        disappearingSlides.append(PendingSlideCell(cell: browserCell, token: token))
                    }
                case .expand:
                    activeExpandIndexPaths = Set(transition.orderByIndexPath.keys)
                    capturedAppearingSlides.removeAll(keepingCapacity: true)
                }
            }

            var appearingSlides: [PendingSlideCell] = []
            UIView.animate(
                withDuration: duration,
                delay: 0,
                usingSpringWithDamping: Self.folderAnimationDamping,
                initialSpringVelocity: 0,
                options: [.allowUserInteraction, .beginFromCurrentState],
                animations: {
                    if let cell, let row {
                        cell.setExpanded(toggle.isExpanded, folderName: row.entry.name, animated: false)
                    }
                    for item in disappearingSlides {
                        item.cell.animateSlideDisappear()
                    }
                    self.dataSource.apply(snapshot, animatingDifferences: true)
                    appearingSlides = self.capturedAppearingSlides
                    self.capturedAppearingSlides.removeAll(keepingCapacity: true)
                    self.activeExpandIndexPaths = nil
                    for item in appearingSlides {
                        item.cell.animateSlideAppear()
                    }
                },
                completion: { _ in
                    for item in appearingSlides {
                        item.cell.clearSlideTransition(matching: item.token)
                    }
                    for item in disappearingSlides {
                        item.cell.clearSlideTransition(matching: item.token)
                    }
                }
            )
            activeExpandIndexPaths = nil
            capturedAppearingSlides.removeAll(keepingCapacity: true)
        } else {
            collectionViewLayout.pendingTransition = nil
            dataSource.apply(snapshot, animatingDifferences: animated)
        }

        if currentEntries.isEmpty {
            var empty = UIContentUnavailableConfiguration.empty()
            empty.image = UIImage(systemName: "folder")
            empty.text = "Empty Folder"
            empty.secondaryText = "Create a note, canvas, or folder to get started."

            var primaryButton = UIButton.Configuration.filled()
            primaryButton.title = "New Markdown"
            empty.button = primaryButton
            empty.buttonProperties.primaryAction = UIAction { [weak self] _ in
                self?.createNote()
            }

            var secondaryButton = UIButton.Configuration.tinted()
            secondaryButton.title = "New Folder"
            empty.secondaryButton = secondaryButton
            empty.secondaryButtonProperties.primaryAction = UIAction { [weak self] _ in
                self?.createFolder()
            }

            setEmptyState(empty)
        } else {
            setEmptyState(nil)
            if splitViewController?.isCollapsed == false,
               let selectedFilePath
            {
                let selectedKey = BookmarkManager.normalizePath(selectedFilePath)
                if let indexPath = dataSource.indexPath(for: selectedKey) {
                    collectionView.selectItem(at: indexPath, animated: false, scrollPosition: [])
                }
            }
        }
    }

    private func row(at indexPath: IndexPath) -> VisibleRow? {
        guard let rowID = dataSource.itemIdentifier(for: indexPath) else { return nil }
        return rowsByID[rowID]
    }

    private func entry(at indexPath: IndexPath) -> FileEntryDto? {
        row(at: indexPath)?.entry
    }

    func resolveDropTarget(at indexPath: IndexPath?) -> DropTarget? {
        guard let currentDirectoryPath else { return nil }
        let currentNorm = BookmarkManager.normalizePath(currentDirectoryPath)

        if let indexPath, let hoveredRow = row(at: indexPath) {
            if hoveredRow.entry.isDir {
                return DropTarget(
                    directoryPath: hoveredRow.entry.path,
                    normalizedDirectoryPath: hoveredRow.id,
                    isCurrentDirectory: false,
                    hoveredFolderRow: hoveredRow
                )
            }
            let parentPath = URL(fileURLWithPath: hoveredRow.entry.path)
                .deletingLastPathComponent().path
            let parentNorm = BookmarkManager.normalizePath(parentPath)
            if parentNorm == currentNorm {
                return DropTarget(
                    directoryPath: currentDirectoryPath,
                    normalizedDirectoryPath: currentNorm,
                    isCurrentDirectory: true,
                    hoveredFolderRow: nil
                )
            }
            return DropTarget(
                directoryPath: parentPath,
                normalizedDirectoryPath: parentNorm,
                isCurrentDirectory: false,
                hoveredFolderRow: nil
            )
        }

        return DropTarget(
            directoryPath: currentDirectoryPath,
            normalizedDirectoryPath: currentNorm,
            isCurrentDirectory: true,
            hoveredFolderRow: nil
        )
    }

    static func canSpringExpand(
        folderPath: String,
        forDraggedEntries draggedEntries: [FileEntryDto]
    ) -> Bool {
        guard !draggedEntries.isEmpty else { return false }
        let targetNorm = BookmarkManager.normalizePath(folderPath)
        for dragged in draggedEntries where dragged.isDir {
            let draggedNorm = BookmarkManager.normalizePath(dragged.path)
            if targetNorm == draggedNorm || targetNorm.hasPrefix(draggedNorm + "/") {
                return false
            }
        }
        return true
    }

    static func isHoveringDraggedRow(
        _ hoveredEntry: FileEntryDto?,
        draggedEntries: [FileEntryDto]
    ) -> Bool {
        guard let hoveredEntry else { return false }
        let hoveredNorm = BookmarkManager.normalizePath(hoveredEntry.path)
        return draggedEntries.contains { BookmarkManager.normalizePath($0.path) == hoveredNorm }
    }

    static func dropValidation(
        entries draggedEntries: [FileEntryDto],
        intoDirectory targetDirectoryPath: String,
        hoveringOwnRow: Bool = false
    ) -> DropValidation {
        guard !draggedEntries.isEmpty else { return .noOp }
        let targetNormalized = BookmarkManager.normalizePath(targetDirectoryPath)
        var hasMovableItem = false

        for dragged in draggedEntries {
            let draggedNormalized = BookmarkManager.normalizePath(dragged.path)
            if dragged.isDir {
                if targetNormalized.hasPrefix(draggedNormalized + "/") {
                    return .forbidden
                }
                if draggedNormalized == targetNormalized {
                    return hoveringOwnRow ? .noOp : .forbidden
                }
            }
            let parentNormalized = BookmarkManager.normalizePath(
                URL(fileURLWithPath: dragged.path).deletingLastPathComponent().path
            )
            if parentNormalized != targetNormalized {
                hasMovableItem = true
            }
        }
        return hasMovableItem ? .valid : .noOp
    }

    static func movableEntries(
        _ draggedEntries: [FileEntryDto],
        intoDirectory targetDirectoryPath: String
    ) -> [FileEntryDto] {
        let targetNormalized = BookmarkManager.normalizePath(targetDirectoryPath)
        return draggedEntries.filter { dragged in
            let parentNormalized = BookmarkManager.normalizePath(
                URL(fileURLWithPath: dragged.path).deletingLastPathComponent().path
            )
            return parentNormalized != targetNormalized
        }
    }

    static func canDrop(entries draggedEntries: [FileEntryDto], intoDirectory targetDirectoryPath: String) -> Bool {
        dropValidation(entries: draggedEntries, intoDirectory: targetDirectoryPath) == .valid
    }

    static func canDrop(entries draggedEntries: [FileEntryDto], onto target: FileEntryDto) -> Bool {
        let targetDirectory = target.isDir
            ? target.path
            : URL(fileURLWithPath: target.path).deletingLastPathComponent().path
        return canDrop(entries: draggedEntries, intoDirectory: targetDirectory)
    }

    // MARK: - Testing Hooks

    func visibleRowsForTesting() -> [VisibleRow] {
        visibleRows
    }

    func highlightedDropFolderKeyForTesting() -> String? {
        highlightedDropFolderKey
    }

    func isRootDropHighlightedForTesting() -> Bool {
        isRootDropHighlighted
    }

    func simulateDropUpdateForTesting(
        at indexPath: IndexPath?,
        draggedEntries: [FileEntryDto]
    ) -> UICollectionViewDropProposal {
        evaluateDropUpdate(at: indexPath, draggedEntries: draggedEntries)
    }

    func simulateDropEndForTesting() {
        clearDragDropState()
    }

    func simulatePerformDropForTesting(
        at indexPath: IndexPath?,
        draggedEntries: [FileEntryDto]
    ) async {
        let target = resolveDropTarget(at: indexPath)
        clearDragDropState()
        guard let target else { return }
        let hoveredEntry = indexPath.flatMap { entry(at: $0) }
        let hoveringOwnRow = Self.isHoveringDraggedRow(hoveredEntry, draggedEntries: draggedEntries)
        guard Self.dropValidation(
            entries: draggedEntries,
            intoDirectory: target.directoryPath,
            hoveringOwnRow: hoveringOwnRow
        ) == .valid else {
            return
        }
        let entriesToMove = Self.movableEntries(draggedEntries, intoDirectory: target.directoryPath)
        guard !entriesToMove.isEmpty else { return }
        await performMoveEntries(entriesToMove, to: target.directoryPath)
    }

    @discardableResult
    func tapDisclosureButtonForTesting(forPath path: String) -> Bool {
        let key = BookmarkManager.normalizePath(path)
        guard let indexPath = dataSource.indexPath(for: key) else { return false }
        collectionView.layoutIfNeeded()
        guard let cell = collectionView.cellForItem(at: indexPath) as? FileBrowserCell else {
            return false
        }
        return cell.tapDisclosureForTesting()
    }

    func disclosureHitTestForTesting(forPath path: String, trailingInset: CGFloat, verticalFraction: CGFloat = 0.5) -> Bool {
        let key = BookmarkManager.normalizePath(path)
        guard let indexPath = dataSource.indexPath(for: key) else { return false }
        collectionView.layoutIfNeeded()
        guard let cell = collectionView.cellForItem(at: indexPath) as? FileBrowserCell else {
            return false
        }
        let point = CGPoint(
            x: cell.bounds.maxX - trailingInset,
            y: cell.bounds.height * verticalFraction
        )
        return cell.disclosureHitTestForTesting(at: point)
    }

    func slideTransitionFramesForTesting(
        direction: Bool,
        anchorFrame: CGRect,
        anchorIsFirstRow: Bool = false,
        hasSiblingBelow: Bool = true,
        affectedIndexPaths: [IndexPath],
        sampleAttributes: UICollectionViewLayoutAttributes
    ) -> (y: CGFloat, alpha: CGFloat, zIndex: Int)? {
        guard let firstIndexPath = affectedIndexPaths.first else { return nil }
        let transition = FolderTreeCollectionViewLayout.SlideTransition(
            direction: direction ? .expand : .collapse,
            anchorFrame: anchorFrame,
            anchorIsFirstRow: anchorIsFirstRow,
            hasSiblingBelow: hasSiblingBelow,
            affectedIndexPaths: affectedIndexPaths
        )
        guard let transformed = transition.apply(to: sampleAttributes, for: firstIndexPath) else {
            return nil
        }
        return (transformed.frame.origin.y, transformed.alpha, transformed.zIndex)
    }

    func sectionBackdropAttributesForTesting() -> (frame: CGRect, zIndex: Int, isHidden: Bool, firstCellFrame: CGRect, lastCellFrame: CGRect)? {
        collectionView.layoutIfNeeded()
        let count = collectionView.numberOfItems(inSection: 0)
        guard count > 0,
              let first = collectionView.layoutAttributesForItem(at: IndexPath(item: 0, section: 0)),
              let last = collectionView.layoutAttributesForItem(at: IndexPath(item: count - 1, section: 0)),
              let backdrop = collectionViewLayout.layoutAttributesForDecorationView(
                  ofKind: FolderTreeCollectionViewLayout.sectionBackdropElementKind,
                  at: IndexPath(item: 0, section: 0)
              )
        else {
            return nil
        }
        return (backdrop.frame, backdrop.zIndex, backdrop.isHidden, first.frame, last.frame)
    }

    private func currentFolderTitle(space: SpaceDto, directoryPath: String) -> String {
        if BookmarkManager.normalizePath(space.path) == BookmarkManager.normalizePath(directoryPath) {
            return space.name
        }
        return URL(fileURLWithPath: directoryPath).lastPathComponent
    }

    private func updateNewItemButtonState() {
        let enabled: Bool
        if let space = currentSpace, currentDirectoryPath != nil {
            enabled = store.spaceAccessState(for: space) == .accessible
        } else {
            enabled = false
        }
        navigationItem.rightBarButtonItem?.isEnabled = enabled
    }

    // MARK: - Empty & Error States

    private func showNoSpaceState() {
        if isSpaceRoot {
            refreshSpaceHeader()
        } else {
            title = "Files"
        }
        updateNewItemButtonState()
        applyEmptySnapshot()

        var empty = UIContentUnavailableConfiguration.empty()
        empty.image = UIImage(systemName: "folder.badge.plus")
        empty.text = "No Spaces Yet"
        empty.secondaryText = "Open an existing folder or create a new Space to start writing."

        var primaryButton = UIButton.Configuration.filled()
        primaryButton.title = "Open Folder…"
        empty.button = primaryButton
        empty.buttonProperties.primaryAction = UIAction { [weak self] _ in
            guard let self else { return }
            self.delegate?.fileBrowserDidRequestOpenSpace(self)
        }

        var secondaryButton = UIButton.Configuration.tinted()
        secondaryButton.title = "New Local Space"
        empty.secondaryButton = secondaryButton
        empty.secondaryButtonProperties.primaryAction = UIAction { [weak self] _ in
            guard let self else { return }
            self.delegate?.fileBrowserDidRequestCreateLocalSpace(self)
        }

        setEmptyState(empty)
    }

    private func showAccessErrorState(for space: SpaceDto, error: SpaceAccessError) {
        if isSpaceRoot {
            refreshSpaceHeader()
        } else {
            title = space.name
        }
        updateNewItemButtonState()
        applyEmptySnapshot()

        var config = UIContentUnavailableConfiguration.empty()
        switch error {
        case .missingFolder:
            config.image = UIImage(systemName: "folder.badge.questionmark")
            config.text = "Folder Not Found"
            config.secondaryText = "“\(space.name)” is no longer at its saved location. Locate the folder again or remove it from your Spaces list."
            var primary = UIButton.Configuration.filled()
            primary.title = "Locate Folder…"
            config.button = primary
            config.buttonProperties.primaryAction = UIAction { [weak self] _ in
                guard let self else { return }
                self.delegate?.fileBrowser(self, didRequestReauthorizeSpace: space)
            }
        case .permissionRevoked, .bookmarkCreationFailed:
            config.image = UIImage(systemName: "lock.slash")
            config.text = "Folder Access Needed"
            config.secondaryText = "Permission to access “\(space.name)” was revoked or expired. Re-select the folder to restore access."
            var primary = UIButton.Configuration.filled()
            primary.title = "Re-authorize Folder…"
            config.button = primary
            config.buttonProperties.primaryAction = UIAction { [weak self] _ in
                guard let self else { return }
                self.delegate?.fileBrowser(self, didRequestReauthorizeSpace: space)
            }
        }

        var secondary = UIButton.Configuration.plain()
        secondary.title = "Remove from List"
        secondary.baseForegroundColor = .systemRed
        config.secondaryButton = secondary
        config.secondaryButtonProperties.primaryAction = UIAction { [weak self] _ in
            guard let self else { return }
            self.delegate?.fileBrowser(self, didRequestRemoveSpace: space)
        }

        setEmptyState(config)
    }

    private func showLoadErrorState(for space: SpaceDto, error: Error) {
        if isSpaceRoot {
            refreshSpaceHeader()
        } else {
            title = space.name
        }
        updateNewItemButtonState()
        applyEmptySnapshot()

        var config = UIContentUnavailableConfiguration.empty()
        config.image = UIImage(systemName: "exclamationmark.triangle")
        config.text = "Couldn’t Load Folder"
        config.secondaryText = error.localizedDescription

        var retry = UIButton.Configuration.filled()
        retry.title = "Try Again"
        config.button = retry
        config.buttonProperties.primaryAction = UIAction { [weak self] _ in
            self?.loadCurrentDirectory(animated: false)
        }

        var reauth = UIButton.Configuration.tinted()
        reauth.title = "Re-authorize Folder…"
        config.secondaryButton = reauth
        config.secondaryButtonProperties.primaryAction = UIAction { [weak self] _ in
            guard let self else { return }
            self.delegate?.fileBrowser(self, didRequestReauthorizeSpace: space)
        }

        setEmptyState(config)
    }

    // MARK: - CRUD Operations

    /// Creates a Markdown note in `folderPath` (defaults to the current directory) and opens it.
    private func createNote(in folderPath: String? = nil) {
        guard let dir = folderPath ?? currentDirectoryPath, let space = currentSpace else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let entry = try await self.store.createMarkdownFile(in: dir)
                self.revealCreatedItem(inFolder: dir)
                self.selectedFilePath = entry.path
                self.loadCurrentDirectory(animated: true)
                self.delegate?.fileBrowser(self, didSelectFile: entry, inSpace: space)
            } catch {
                self.presentError(error)
            }
        }
    }

    /// Creates a canvas in `folderPath` (defaults to the current directory) and opens it.
    private func createCanvas(in folderPath: String? = nil) {
        guard let dir = folderPath ?? currentDirectoryPath, let space = currentSpace else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let entry = try await self.store.createCanvasFile(in: dir)
                self.revealCreatedItem(inFolder: dir)
                self.selectedFilePath = entry.path
                self.loadCurrentDirectory(animated: true)
                self.delegate?.fileBrowser(self, didSelectFile: entry, inSpace: space)
            } catch {
                self.presentError(error)
            }
        }
    }

    /// Asks for a name, then creates a folder with it in `folderPath` (defaults to the current
    /// directory). Nothing is created if the dialog is cancelled.
    private func createFolder(in folderPath: String? = nil) {
        guard let dir = folderPath ?? currentDirectoryPath else { return }

        let alert = UIAlertController(title: "New Folder", message: nil, preferredStyle: .alert)
        let createAction = UIAlertAction(title: "Create", style: .default) { [weak self, weak alert] _ in
            let name = (alert?.textFields?.first?.text ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            self?.createFolder(named: name, in: dir)
        }
        alert.addTextField { textField in
            textField.text = "New Folder"
            textField.placeholder = "Folder name"
            textField.clearButtonMode = .whileEditing
            textField.autocapitalizationType = .sentences
            textField.returnKeyType = .done
            textField.addAction(UIAction { [weak createAction, weak textField] _ in
                let text = textField?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                createAction?.isEnabled = !text.isEmpty
            }, for: .editingChanged)
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(createAction)
        alert.preferredAction = createAction
        present(alert, animated: true) {
            // Pre-select the suggested name so typing replaces it.
            alert.textFields?.first?.selectAll(nil)
        }
    }

    private func createFolder(named name: String, in dir: String) {
        guard !name.isEmpty else { return }
        if name.contains("/") || name == "." || name == ".." {
            presentError(NotesError.Message(detail: "“\(name)” can’t be used as a folder name."))
            return
        }
        let targetPath = URL(fileURLWithPath: dir).appendingPathComponent(name).path
        let alreadyExists = (try? store.bookmarkManager.withAccess(toPath: dir) {
            FileManager.default.fileExists(atPath: targetPath)
        }) ?? false
        if alreadyExists {
            presentError(NotesError.Message(detail: "An item named “\(name)” already exists in this folder."))
            return
        }

        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                // The core only creates placeholder-named folders ("New Folder", "New Folder 2", …),
                // so create one and give it the chosen name.
                let placeholder = try await self.store.createFolder(in: dir)
                if placeholder.name != name {
                    try await self.store.renameItem(entry: placeholder, newName: name)
                }
                self.revealCreatedItem(inFolder: dir)
                self.loadCurrentDirectory(animated: true)
            } catch {
                self.revealCreatedItem(inFolder: dir)
                self.loadCurrentDirectory(animated: true)
                self.presentError(error)
            }
        }
    }

    /// Marks a subfolder of the listing as expanded so an item just created inside it shows up
    /// in the reload that follows. A no-op for the current directory itself.
    private func revealCreatedItem(inFolder folderPath: String) {
        let key = BookmarkManager.normalizePath(folderPath)
        if let currentDirectoryPath, key == BookmarkManager.normalizePath(currentDirectoryPath) {
            return
        }
        folderToggleTasks.removeValue(forKey: key)?.cancel()
        expandedFolders.insert(key)
    }

    private func promptRename(entry: FileEntryDto) {
        let displayTitle = FileDisplayFormatting.plainDisplayName(for: entry)
        let message: String? = (!entry.isDir && !entry.visibleExtension.isEmpty)
            ? "The \(entry.visibleExtension) extension will be kept automatically."
            : nil

        let alert = UIAlertController(
            title: "Rename “\(displayTitle)”",
            message: message,
            preferredStyle: .alert
        )
        alert.addTextField { textField in
            textField.text = entry.isDir ? entry.name : entry.baseName
            textField.clearButtonMode = .whileEditing
            textField.autocapitalizationType = .sentences
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Rename", style: .default) { [weak self] _ in
            guard let self else { return }
            let rawInput = alert.textFields?.first?.text ?? ""
            let nextFileName = FileDisplayFormatting.renamedFileName(for: entry, userInput: rawInput)
            guard !nextFileName.isEmpty else { return }

            Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    let result = try await self.store.renameItem(entry: entry, newName: nextFileName)
                    if entry.isDir {
                        self.remapExpandedPaths(fromOldPrefix: entry.path, toNewPrefix: result.newPath)
                    }
                    if self.selectedFilePath == entry.path {
                        self.selectedFilePath = result.newPath
                    }
                    self.loadCurrentDirectory(animated: true)
                } catch {
                    self.presentError(error)
                }
            }
        })
        present(alert, animated: true)
    }

    private func presentMovePicker(for entry: FileEntryDto) {
        guard let space = currentSpace else { return }
        let picker = FolderDestinationPickerViewController(
            store: store,
            spaceRootPath: space.path,
            spaceName: space.name,
            movingEntry: entry
        ) { [weak self] destinationPath in
            self?.move(entry: entry, to: destinationPath)
        }
        let nav = UINavigationController(rootViewController: picker)
        nav.modalPresentationStyle = .formSheet
        present(nav, animated: true)
    }

    private func move(entry: FileEntryDto, to destinationDir: String) {
        let normalizedSource = BookmarkManager.normalizePath(entry.path)
        let normalizedDest = BookmarkManager.normalizePath(destinationDir)
        let normalizedParent = BookmarkManager.normalizePath(
            URL(fileURLWithPath: entry.path).deletingLastPathComponent().path
        )
        if normalizedDest == normalizedParent || normalizedDest == normalizedSource {
            return
        }

        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let (outcome, _) = try await self.store.moveItems(entries: [entry], to: destinationDir)
                if entry.isDir {
                    self.pruneExpandedPaths(under: entry.path)
                }
                if let errorMessage = outcome.error, !errorMessage.isEmpty {
                    self.presentError(NotesError.Message(detail: errorMessage))
                }
                self.loadCurrentDirectory(animated: true)
            } catch {
                self.presentError(error)
            }
        }
    }

    private func duplicate(entry: FileEntryDto) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                _ = try await self.store.duplicateItem(path: entry.path)
                self.loadCurrentDirectory(animated: true)
            } catch {
                self.presentError(error)
            }
        }
    }

    private func trash(entry: FileEntryDto) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await self.store.trashItem(path: entry.path)
                if entry.isDir {
                    self.pruneExpandedPaths(under: entry.path)
                }
                if self.selectedFilePath == entry.path {
                    self.selectedFilePath = nil
                }
                self.loadCurrentDirectory(animated: true)
            } catch {
                self.presentError(error)
            }
        }
    }

    private func makeSwipeActions(at indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        guard let entry = entry(at: indexPath) else { return nil }
        let trashAction = UIContextualAction(style: .destructive, title: "Trash") { [weak self] _, _, completion in
            self?.trash(entry: entry)
            completion(true)
        }
        trashAction.image = UIImage(systemName: "trash")
        return UISwipeActionsConfiguration(actions: [trashAction])
    }

    private func makeContextMenu(for entry: FileEntryDto) -> UIMenu {
        let fileActions = UIMenu(options: .displayInline, children: [
            UIAction(
                title: "Rename…",
                image: UIImage(systemName: "pencil")
            ) { [weak self] _ in
                self?.promptRename(entry: entry)
            },
            UIAction(
                title: "Move to Folder…",
                image: UIImage(systemName: "folder")
            ) { [weak self] _ in
                self?.presentMovePicker(for: entry)
            },
            UIAction(
                title: "Duplicate",
                image: UIImage(systemName: "plus.square.on.square")
            ) { [weak self] _ in
                self?.duplicate(entry: entry)
            },
        ])
        let trashAction = UIAction(
            title: "Move to Trash",
            image: UIImage(systemName: "trash"),
            attributes: .destructive
        ) { [weak self] _ in
            self?.trash(entry: entry)
        }

        var sections: [UIMenuElement] = []
        if !entry.isDir, store.canOpenInTab(path: entry.path) {
            sections.append(UIMenu(options: .displayInline, children: [
                UIAction(
                    title: "Open in New Tab",
                    image: UIImage(systemName: "plus.square.on.square")
                ) { [weak self] _ in
                    guard let self, let space = self.currentSpace else { return }
                    self.delegate?.fileBrowser(self, didRequestOpenInNewTab: entry, inSpace: space)
                },
            ]))
        }
        if entry.kind == .image || entry.kind == .video {
            sections.append(UIAction(
                title: "Show Where Used",
                image: UIImage(systemName: "link")
            ) { [weak self] _ in
                guard let self, let space = self.currentSpace else { return }
                let usages = MediaUsagesViewController(store: self.store, media: entry, space: space) {
                    [weak self] document in
                    guard let self else { return }
                    self.delegate?.fileBrowser(self, didSelectFile: document, inSpace: space)
                }
                let navigation = UINavigationController(rootViewController: usages)
                navigation.isToolbarHidden = false
                navigation.modalPresentationStyle = .pageSheet
                navigation.sheetPresentationController?.detents = [.medium(), .large()]
                navigation.sheetPresentationController?.prefersGrabberVisible = true
                self.present(navigation, animated: true)
            })
        }
        if entry.isDir {
            // Mirrors the desktop folder context menu's "New" submenu.
            sections.append(UIMenu(options: .displayInline, children: [
                UIMenu(title: "New", image: UIImage(systemName: "plus"), children: [
                    UIAction(
                        title: "Markdown",
                        image: UIImage(systemName: "doc.badge.plus")
                    ) { [weak self] _ in
                        self?.createNote(in: entry.path)
                    },
                    UIAction(
                        title: "Canvas",
                        image: UIImage(systemName: "square.grid.2x2")
                    ) { [weak self] _ in
                        self?.createCanvas(in: entry.path)
                    },
                    UIAction(
                        title: "Folder",
                        image: UIImage(systemName: "folder.badge.plus")
                    ) { [weak self] _ in
                        self?.createFolder(in: entry.path)
                    },
                ]),
            ]))
        }
        sections.append(fileActions)
        if let bookmarkAction = BookmarkMenuAction.make(store: store, path: entry.path, isDirectory: entry.isDir, presenter: self) {
            sections.append(UIMenu(options: .displayInline, children: [bookmarkAction]))
        }
        sections.append(UIMenu(options: .displayInline, children: [trashAction]))
        return UIMenu(children: sections)
    }

    private func presentError(_ error: Error) {
        let alert = UIAlertController(
            title: "Unable to Complete Action",
            message: error.localizedDescription,
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }
}

final class MediaUsagesViewController: UICollectionViewController {
    private let store: NotesStore
    private let media: FileEntryDto
    private let space: SpaceDto
    private let openDocument: (FileEntryDto) -> Void
    private var documents: [FileEntryDto] = []
    private var status: String?
    private var grid = false
    private var mediaPreview: Task<UIImage?, Never>?

    private static func layout(grid: Bool) -> UICollectionViewLayout {
        UICollectionViewCompositionalLayout { _, environment in
            let section: NSCollectionLayoutSection
            if grid {
                let width = environment.container.effectiveContentSize.width
                let columns = environment.traitCollection.userInterfaceIdiom == .phone
                    ? 1 : max(1, Int(width / 300))
                let size = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .estimated(260))
                let group = NSCollectionLayoutGroup.horizontal(
                    layoutSize: size, repeatingSubitem: NSCollectionLayoutItem(layoutSize: size), count: columns
                )
                group.interItemSpacing = .fixed(14)
                section = NSCollectionLayoutSection(group: group)
                section.interGroupSpacing = 14
                section.contentInsets = .init(top: 0, leading: 18, bottom: 18, trailing: 18)
            } else {
                var configuration = UICollectionLayoutListConfiguration(appearance: .insetGrouped)
                configuration.backgroundColor = .clear
                section = .list(using: configuration, layoutEnvironment: environment)
                // The shared filename header supplies the spacing in both layouts.
                section.contentInsets.top = 0
            }
            section.boundarySupplementaryItems = [
                NSCollectionLayoutBoundarySupplementaryItem(
                    layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .estimated(56)),
                    elementKind: UICollectionView.elementKindSectionHeader, alignment: .top
                )
            ]
            return section
        }
    }

    init(store: NotesStore, media: FileEntryDto, space: SpaceDto, openDocument: @escaping (FileEntryDto) -> Void) {
        self.store = store
        self.media = media
        self.space = space
        self.openDocument = openDocument
        super.init(collectionViewLayout: Self.layout(grid: false))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Where Used"
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            systemItem: .done, primaryAction: UIAction { [weak self] _ in
                self?.dismiss(animated: true)
            }
        )
        collectionView.backgroundColor = .clear
        collectionView.register(MediaUsageCell.self, forCellWithReuseIdentifier: "list")
        collectionView.register(MediaUsageCell.self, forCellWithReuseIdentifier: "grid")
        collectionView.register(
            UICollectionViewListCell.self, forSupplementaryViewOfKind: UICollectionView.elementKindSectionHeader,
            withReuseIdentifier: "header"
        )
        let toggle = UISegmentedControl(items: [
            UIImage(systemName: "list.bullet")!,
            UIImage(systemName: "square.grid.2x2")!,
        ])
        toggle.imageForSegment(at: 0)?.accessibilityLabel = "List"
        toggle.imageForSegment(at: 1)?.accessibilityLabel = "Grid"
        toggle.setWidth(64, forSegmentAt: 0)
        toggle.setWidth(64, forSegmentAt: 1)
        toggle.selectedSegmentIndex = 0
        toggle.addAction(UIAction { [weak self, weak toggle] _ in
            guard let self, let toggle else { return }
            let first = collectionView.indexPathsForVisibleItems.min()
            grid = toggle.selectedSegmentIndex == 1
            collectionView.setCollectionViewLayout(Self.layout(grid: grid), animated: false)
            collectionView.reloadData()
            if let first, first.item > 0 {
                collectionView.scrollToItem(at: first, at: .top, animated: false)
            } else {
                collectionView.setContentOffset(CGPoint(x: 0, y: -collectionView.adjustedContentInset.top), animated: false)
            }
        }, for: .valueChanged)
        let toggleItem = UIBarButtonItem(customView: toggle)
        if #available(iOS 26.0, *) {
            // The segmented control already draws its own glass background.
            toggleItem.hidesSharedBackground = true
        }
        toolbarItems = [.flexibleSpace(), toggleItem, .flexibleSpace()]
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: MediaUsagesViewController, _) in
            self.collectionView.reloadData()
        }
        let spinner = UIActivityIndicatorView(style: .medium)
        spinner.startAnimating()
        collectionView.backgroundView = spinner
        Task { [weak self, store, media, space] in
            do {
                let result = try await store.mediaUsages(path: media.path, spaceRoot: space.path)
                guard let self else { return }
                documents = result.documents
                if result.incomplete {
                    status = "Some folders or documents couldn’t be read. Results may be incomplete."
                } else if documents.isEmpty {
                    status = "No notes or canvases in \(space.name) use this file."
                }
            } catch {
                self?.status = "Couldn’t check where this file is used. \(error.localizedDescription)"
            }
            self?.collectionView.backgroundView = nil
            self?.collectionView.reloadData()
        }
    }

    override func collectionView(
        _ collectionView: UICollectionView, viewForSupplementaryElementOfKind kind: String, at indexPath: IndexPath
    ) -> UICollectionReusableView {
        let header = collectionView.dequeueReusableSupplementaryView(
            ofKind: kind, withReuseIdentifier: "header", for: indexPath
        ) as! UICollectionViewListCell
        var content = UIListContentConfiguration.subtitleCell()
        content.text = media.name
        content.directionalLayoutMargins.bottom = 8
        content.textProperties.font = .preferredFont(forTextStyle: .headline)
        content.textProperties.color = .secondaryLabel
        content.secondaryText = status
        content.secondaryTextProperties.numberOfLines = 0
        header.contentConfiguration = content
        header.backgroundConfiguration = .clear()
        return header
    }

    override func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        documents.count
    }

    override func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(
            withReuseIdentifier: grid ? "grid" : "list", for: indexPath
        ) as! MediaUsageCell
        let entry = documents[indexPath.item]
        let folder = URL(fileURLWithPath: entry.path).deletingLastPathComponent()
        let depth = URL(fileURLWithPath: space.path).pathComponents.count
        let location = ([space.name] + folder.pathComponents.dropFirst(depth)).joined(separator: " / ")
        cell.configure(entry, location: location, grid: grid)
        let style = traitCollection.userInterfaceStyle
        let thumbnails = TabThumbnailStore.shared
        if let snapshot = thumbnails.snapshot(forPath: entry.path, style: style) {
            cell.show(snapshot, for: entry.path)
        } else if entry.kind == .canvas {
            // Quick Look would show the canvas JSON. Share one media decode across cards.
            if mediaPreview == nil {
                mediaPreview = Task { [media, store] in
                    let token = store.bookmarkManager.beginScopedAccess(forPath: media.path)
                    defer { token?.invalidate() }
                    return try? await MediaFileLoader.loadPreview(
                        atPath: media.path, isVideo: media.kind == .video, maxPixelSize: 800,
                        cacheKey: media.path + "#where-used"
                    ).image
                }
            }
            Task { [weak cell, mediaPreview] in
                if let image = await mediaPreview?.value { cell?.show(image, for: entry.path) }
            }
        } else {
            thumbnails.fallbackThumbnail(
                forPath: entry.path, size: CGSize(width: 360, height: 480),
                scale: traitCollection.displayScale, style: style, bookmarkManager: store.bookmarkManager
            ) { [weak cell] image in
                if let image { cell?.show(image, for: entry.path) }
            }
        }
        return cell
    }

    override func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        let document = documents[indexPath.item]
        dismiss(animated: true) { [openDocument] in openDocument(document) }
    }
}

private final class MediaUsageCell: UICollectionViewListCell {
    private var gridCard: UIView?

    override var isHighlighted: Bool {
        didSet {
            guard oldValue != isHighlighted, let gridCard else { return }
            if UIAccessibility.isReduceMotionEnabled {
                gridCard.transform = .identity
                gridCard.alpha = isHighlighted ? 0.8 : 1
                return
            }
            gridCard.alpha = 1
            let target = isHighlighted ? CGAffineTransform(scaleX: 0.96, y: 0.96) : .identity
            UIView.animate(
                withDuration: isHighlighted ? 0.18 : 0.25,
                delay: 0,
                options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseOut]
            ) {
                gridCard.transform = target
            }
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        gridCard?.layer.removeAllAnimations()
        gridCard?.transform = .identity
        gridCard?.alpha = 1
    }

    private let preview = UIImageView()
    private let details = UIListContentView(configuration: .subtitleCell())
    private var path: String?

    func configure(_ entry: FileEntryDto, location: String, grid: Bool) {
        if preview.superview == nil {
            let stack = UIStackView(arrangedSubviews: [preview, details])
            stack.axis = grid ? .vertical : .horizontal
            stack.alignment = grid ? .fill : .center
            stack.translatesAutoresizingMaskIntoConstraints = false
            contentView.addSubview(stack)
            NSLayoutConstraint.activate([
                stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: grid ? 0 : 8),
                stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: grid ? 0 : -8),
                stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: grid ? 0 : 14),
                stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            ])
            if grid {
                preview.heightAnchor.constraint(equalTo: preview.widthAnchor, multiplier: 0.55).isActive = true
                automaticallyUpdatesBackgroundConfiguration = false
                backgroundConfiguration = .clear()
                stack.layer.cornerRadius = 18
                stack.layer.cornerCurve = .continuous
                stack.clipsToBounds = true
                stack.backgroundColor = .secondarySystemGroupedBackground
                gridCard = stack
            } else {
                preview.widthAnchor.constraint(equalToConstant: 54).isActive = true
                preview.heightAnchor.constraint(equalToConstant: 54).isActive = true
                preview.layer.cornerRadius = 9
                accessories = [.disclosureIndicator()]
            }
            preview.clipsToBounds = true
            preview.backgroundColor = .tertiarySystemFill
            preview.tintColor = .secondaryLabel
            preview.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
            preview.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            isAccessibilityElement = true
            accessibilityTraits = .button
        }
        path = entry.path
        preview.contentMode = .center
        preview.image = UIImage(systemName: FileDisplayFormatting.symbolName(for: entry.kind))
        var content = UIListContentConfiguration.subtitleCell()
        content.attributedText = FileDisplayFormatting.attributedDisplayName(for: entry)
        content.secondaryText = location
        content.secondaryTextProperties.color = .secondaryLabel
        if grid { content.image = preview.image }
        details.configuration = content
        accessibilityLabel = entry.name + ", " + location
    }

    func show(_ image: UIImage, for path: String) {
        guard self.path == path else { return }
        preview.contentMode = .scaleAspectFill
        preview.image = image
    }
}

// MARK: - Space Title Header

/// Large bold Space title button positioned at the top of the Files list (matching
/// the Bookmarks large-title aesthetic) that opens the Spaces switcher menu on tap.
private final class SpaceTitleHeaderView: UICollectionReusableView {
    private let titleButton = UIButton(type: .system)
    private var isDropTargetHighlighted = false

    override init(frame: CGRect) {
        let initialFrame = frame.isEmpty
            ? CGRect(origin: .zero, size: CGSize(width: 36, height: 44))
            : frame
        super.init(frame: initialFrame)
        configureViews()
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        intrinsicContentSize
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func configureViews() {
        backgroundColor = .clear

        titleButton.translatesAutoresizingMaskIntoConstraints = false
        titleButton.showsMenuAsPrimaryAction = true
        titleButton.contentHorizontalAlignment = .leading
        titleButton.accessibilityHint = "Shows available Spaces"
        addSubview(titleButton)

        NSLayoutConstraint.activate([
            titleButton.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            titleButton.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            titleButton.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -16),
            titleButton.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
        ])
    }

    func configure(title: String, menu: UIMenu) {
        let baseFont = UIFont.systemFont(ofSize: 34, weight: .bold)
        let scaledFont = UIFontMetrics(forTextStyle: .largeTitle).scaledFont(for: baseFont)

        let chevronConfig = UIImage.SymbolConfiguration(pointSize: 16, weight: .bold)
            .applying(UIImage.SymbolConfiguration(paletteColors: [.secondaryLabel]))
        let chevron = UIImage(systemName: "chevron.down", withConfiguration: chevronConfig)

        var config = UIButton.Configuration.plain()
        config.contentInsets = .zero
        config.title = title
        config.titleLineBreakMode = .byTruncatingTail
        config.baseForegroundColor = isDropTargetHighlighted ? tintColor : .label
        config.image = chevron
        config.imagePlacement = .trailing
        config.imagePadding = 8
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = scaledFont
            return out
        }

        titleButton.configuration = config
        titleButton.menu = menu
        titleButton.accessibilityLabel = "\(title), Switch Space"
    }

    func setDropTargetHighlighted(_ highlighted: Bool) {
        guard isDropTargetHighlighted != highlighted else { return }
        isDropTargetHighlighted = highlighted
        if var config = titleButton.configuration {
            config.baseForegroundColor = highlighted ? tintColor : .label
            titleButton.configuration = config
        }
    }
}

// MARK: - UICollectionViewDelegate & Scroll Collapse

extension FileBrowserViewController: UICollectionViewDelegate {
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard isSpaceRoot else { return }
        let scrolledOffset = scrollView.contentOffset.y + scrollView.adjustedContentInset.top
        let shouldShowInline = scrolledOffset > Self.inlineTitleRevealOffset
        guard shouldShowInline != isShowingInlineTitle else { return }
        isShowingInlineTitle = shouldShowInline
        navigationItem.title = shouldShowInline ? currentSpaceTitleText : nil
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard let entry = entry(at: indexPath), let space = currentSpace else { return }

        if entry.isDir {
            collectionView.deselectItem(at: indexPath, animated: true)
            openSubfolder(entry.path)
        } else {
            selectedFilePath = entry.path
            delegate?.fileBrowser(self, didSelectFile: entry, inSpace: space)
        }
    }

    func collectionView(
        _ collectionView: UICollectionView,
        willDisplay cell: UICollectionViewCell,
        forItemAt indexPath: IndexPath
    ) {
        guard let activeExpandIndexPaths,
              activeExpandIndexPaths.contains(indexPath),
              let browserCell = cell as? FileBrowserCell
        else {
            return
        }
        let token = browserCell.prepareSlideAppear()
        capturedAppearingSlides.append(PendingSlideCell(cell: browserCell, token: token))
    }

    func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
        point: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard let indexPath = indexPaths.first,
              let entry = entry(at: indexPath)
        else {
            return nil
        }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            self?.makeContextMenu(for: entry)
        }
    }
}

// MARK: - Drag & Drop Move Within List

extension FileBrowserViewController: UICollectionViewDragDelegate, UICollectionViewDropDelegate {
    func collectionView(
        _ collectionView: UICollectionView,
        itemsForBeginning session: UIDragSession,
        at indexPath: IndexPath
    ) -> [UIDragItem] {
        guard let entry = entry(at: indexPath) else { return [] }
        let provider = NSItemProvider(object: entry.path as NSString)
        let dragItem = UIDragItem(itemProvider: provider)
        dragItem.localObject = entry
        return [dragItem]
    }

    func collectionView(_ collectionView: UICollectionView, dragSessionDidEnd session: UIDragSession) {
        clearDragDropState()
    }

    func collectionView(_ collectionView: UICollectionView, canHandle session: UIDropSession) -> Bool {
        session.localDragSession != nil && session.items.contains { $0.localObject is FileEntryDto }
    }

    func collectionView(
        _ collectionView: UICollectionView,
        dropSessionDidUpdate session: UIDropSession,
        withDestinationIndexPath destinationIndexPath: IndexPath?
    ) -> UICollectionViewDropProposal {
        let draggedEntries = session.items.compactMap { $0.localObject as? FileEntryDto }
        let dropIndexPath = resolvedDropIndexPath(
            destinationIndexPath: destinationIndexPath,
            session: session
        )
        return evaluateDropUpdate(at: dropIndexPath, draggedEntries: draggedEntries)
    }

    func collectionView(_ collectionView: UICollectionView, dropSessionDidExit session: UIDropSession) {
        clearDragDropState()
    }

    func collectionView(_ collectionView: UICollectionView, dropSessionDidEnd session: UIDropSession) {
        clearDragDropState()
    }

    func collectionView(
        _ collectionView: UICollectionView,
        performDropWith coordinator: UICollectionViewDropCoordinator
    ) {
        let dropIndexPath = resolvedDropIndexPath(
            destinationIndexPath: coordinator.destinationIndexPath,
            session: coordinator.session
        )
        let target = resolveDropTarget(at: dropIndexPath)
        clearDragDropState()

        guard let target else { return }

        let entries = coordinator.items.compactMap { $0.dragItem.localObject as? FileEntryDto }
        let hoveredEntry = dropIndexPath.flatMap { entry(at: $0) }
        let hoveringOwnRow = Self.isHoveringDraggedRow(hoveredEntry, draggedEntries: entries)
        guard Self.dropValidation(
            entries: entries,
            intoDirectory: target.directoryPath,
            hoveringOwnRow: hoveringOwnRow
        ) == .valid else {
            return
        }

        let entriesToMove = Self.movableEntries(entries, intoDirectory: target.directoryPath)
        guard !entriesToMove.isEmpty else { return }

        if !target.isCurrentDirectory,
           let folderIndexPath = dataSource.indexPath(for: target.normalizedDirectoryPath),
           collectionView.indexPathsForVisibleItems.contains(folderIndexPath)
        {
            for item in coordinator.items {
                coordinator.drop(item.dragItem, toItemAt: folderIndexPath)
            }
        }

        let destinationPath = target.directoryPath
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.performMoveEntries(entriesToMove, to: destinationPath)
        }
    }

    private func evaluateDropUpdate(
        at dropIndexPath: IndexPath?,
        draggedEntries: [FileEntryDto]
    ) -> UICollectionViewDropProposal {
        guard let target = resolveDropTarget(at: dropIndexPath) else {
            clearDragDropState()
            return UICollectionViewDropProposal(operation: .cancel)
        }

        let hoveredEntry = dropIndexPath.flatMap { entry(at: $0) }
        let hoveringOwnRow = Self.isHoveringDraggedRow(hoveredEntry, draggedEntries: draggedEntries)
        let validation = Self.dropValidation(
            entries: draggedEntries,
            intoDirectory: target.directoryPath,
            hoveringOwnRow: hoveringOwnRow
        )

        updateSpringExpand(for: target, draggedEntries: draggedEntries)
        updateDropHighlight(for: target, validation: validation)

        switch validation {
        case .valid:
            return UICollectionViewDropProposal(operation: .move, intent: .unspecified)
        case .noOp:
            return UICollectionViewDropProposal(operation: .cancel)
        case .forbidden:
            return UICollectionViewDropProposal(operation: .forbidden)
        }
    }

    private func resolvedDropIndexPath(
        destinationIndexPath: IndexPath?,
        session: UIDropSession
    ) -> IndexPath? {
        if let destinationIndexPath, row(at: destinationIndexPath) != nil {
            return destinationIndexPath
        }
        return indexPathForDropLocation(session.location(in: collectionView))
    }

    private func indexPathForDropLocation(_ point: CGPoint) -> IndexPath? {
        if let direct = collectionView.indexPathForItem(at: point), row(at: direct) != nil {
            return direct
        }
        guard collectionView.numberOfSections > 0 else { return nil }
        let itemCount = collectionView.numberOfItems(inSection: 0)
        guard itemCount > 0,
              let firstFrame = collectionView.layoutAttributesForItem(at: IndexPath(item: 0, section: 0))?.frame,
              let lastFrame = collectionView.layoutAttributesForItem(at: IndexPath(item: itemCount - 1, section: 0))?.frame,
              point.y >= firstFrame.minY,
              point.y <= lastFrame.maxY
        else {
            return nil
        }

        // Clamp horizontally into the inset-grouped card and probe across 1pt
        // list separators so hovering between rows inside an expanded folder
        // stays attached to that folder instead of flickering to root.
        let clampedX = min(max(point.x, firstFrame.minX + 1), firstFrame.maxX - 1)
        let clampedPoint = CGPoint(x: clampedX, y: point.y)
        if let direct = collectionView.indexPathForItem(at: clampedPoint), row(at: direct) != nil {
            return direct
        }
        for deltaY: CGFloat in [-3, 3] {
            let probe = CGPoint(x: clampedX, y: point.y + deltaY)
            if let nearby = collectionView.indexPathForItem(at: probe), row(at: nearby) != nil {
                return nearby
            }
        }
        return nil
    }

    private func updateSpringExpand(for target: DropTarget, draggedEntries: [FileEntryDto]) {
        guard let folderRow = target.hoveredFolderRow,
              !folderRow.isExpanded,
              folderToggleTasks[folderRow.id] == nil,
              Self.canSpringExpand(folderPath: folderRow.entry.path, forDraggedEntries: draggedEntries)
        else {
            cancelSpringExpand()
            return
        }

        if springExpandCandidateKey == folderRow.id {
            return
        }

        cancelSpringExpand()
        let folderKey = folderRow.id
        let folderPath = folderRow.entry.path
        let delay = Self.springExpandDelay
        springExpandCandidateKey = folderKey
        springExpandTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard let self,
                  !Task.isCancelled,
                  self.springExpandCandidateKey == folderKey
            else {
                return
            }
            self.springExpandCandidateKey = nil
            self.springExpandTask = nil
            let feedback = UIImpactFeedbackGenerator(style: .light)
            feedback.impactOccurred()
            self.expandFolderIfNeeded(folderPath: folderPath)
        }
    }

    private func cancelSpringExpand() {
        springExpandTask?.cancel()
        springExpandTask = nil
        springExpandCandidateKey = nil
    }

    private func updateDropHighlight(for target: DropTarget?, validation: DropValidation) {
        let nextFolderKey: String? = (validation == .valid && target?.isCurrentDirectory == false)
            ? target?.normalizedDirectoryPath
            : nil
        let nextRootHighlighted = (validation == .valid && target?.isCurrentDirectory == true)

        if highlightedDropFolderKey != nextFolderKey {
            if let previousKey = highlightedDropFolderKey,
               let previousIndexPath = dataSource.indexPath(for: previousKey),
               let previousCell = collectionView.cellForItem(at: previousIndexPath) as? FileBrowserCell
            {
                previousCell.setDropTargetHighlighted(false, animated: true)
            }
            highlightedDropFolderKey = nextFolderKey
            if let nextFolderKey,
               let nextIndexPath = dataSource.indexPath(for: nextFolderKey),
               let nextCell = collectionView.cellForItem(at: nextIndexPath) as? FileBrowserCell
            {
                nextCell.setDropTargetHighlighted(true, animated: true)
            }
        }

        if isRootDropHighlighted != nextRootHighlighted {
            isRootDropHighlighted = nextRootHighlighted
            spaceHeaderView?.setDropTargetHighlighted(nextRootHighlighted)
        }
    }

    private func clearDragDropState() {
        cancelSpringExpand()
        updateDropHighlight(for: nil, validation: .noOp)
    }

    private func performMoveEntries(_ entries: [FileEntryDto], to destinationPath: String) async {
        do {
            let (outcome, _) = try await store.moveItems(entries: entries, to: destinationPath)
            for movedEntry in entries where movedEntry.isDir {
                pruneExpandedPaths(under: movedEntry.path)
            }
            if let selected = selectedFilePath {
                let normalizedSelected = BookmarkManager.normalizePath(selected)
                if let moved = outcome.moved.first(where: {
                    BookmarkManager.normalizePath($0.oldPath) == normalizedSelected
                }) {
                    selectedFilePath = moved.newPath
                }
            }
            if let errorMessage = outcome.error, !errorMessage.isEmpty {
                presentError(NotesError.Message(detail: errorMessage))
            }
            loadCurrentDirectory(animated: true)
        } catch {
            presentError(error)
        }
    }
}

// MARK: - File Browser Cell & Disclosure Chevron

private final class FileBrowserCell: UICollectionViewListCell {
    private let disclosureButton = FolderDisclosureButton()
    private let dropHighlightView = UIView()
    private var isShowingDisclosure = false
    private var isDropTargetHighlighted = false
    private var slideToken: UInt64 = 0

    private lazy var disclosureAccessory = UICellAccessory.customView(
        configuration: UICellAccessory.CustomViewConfiguration(
            customView: disclosureButton,
            placement: .trailing(displayed: .always),
            isHidden: false,
            reservedLayoutWidth: .actual,
            maintainsFixedSize: true
        )
    )

    var onToggleExpand: (() -> Void)? {
        didSet {
            disclosureButton.onTap = onToggleExpand
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        indentationWidth = 20
        disclosureButton.enclosingCell = self
        configureDropHighlightView()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (cell: Self, _) in
            cell.updateDropHighlightColors()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        dropHighlightView.frame = bounds.insetBy(dx: 4, dy: 2)
        bringSubviewToFront(dropHighlightView)
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if isShowingDisclosure,
           bounds.contains(point),
           !disclosureButton.isHidden,
           disclosureButton.isUserInteractionEnabled,
           disclosureButton.alpha > 0.01,
           disclosureButton.expandedHitRect(in: self).contains(point)
        {
            return disclosureButton
        }
        return super.hitTest(point, with: event)
    }

    override func tintColorDidChange() {
        super.tintColorDidChange()
        updateDropHighlightColors()
    }

    private func configureDropHighlightView() {
        dropHighlightView.isUserInteractionEnabled = false
        dropHighlightView.alpha = 0
        dropHighlightView.layer.cornerRadius = 10
        dropHighlightView.layer.cornerCurve = .continuous
        dropHighlightView.layer.borderWidth = 1.5
        updateDropHighlightColors()
        addSubview(dropHighlightView)
    }

    private func updateDropHighlightColors() {
        dropHighlightView.backgroundColor = tintColor.withAlphaComponent(0.14)
        dropHighlightView.layer.borderColor = tintColor.withAlphaComponent(0.45).cgColor
    }

    func setDropTargetHighlighted(_ highlighted: Bool, animated: Bool) {
        guard isDropTargetHighlighted != highlighted else { return }
        isDropTargetHighlighted = highlighted
        let targetAlpha: CGFloat = highlighted ? 1 : 0
        if animated {
            UIView.animate(
                withDuration: 0.14,
                delay: 0,
                options: [.allowUserInteraction, .beginFromCurrentState]
            ) {
                self.dropHighlightView.alpha = targetAlpha
            }
        } else {
            dropHighlightView.layer.removeAllAnimations()
            dropHighlightView.alpha = targetAlpha
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        onToggleExpand = nil
        slideToken &+= 1
        contentView.alpha = 1
        disclosureButton.alpha = 1
        disclosureButton.resetAnimations()
        setDropTargetHighlighted(false, animated: false)
    }

    func prepareSlideAppear() -> UInt64 {
        slideToken &+= 1
        let token = slideToken
        UIView.performWithoutAnimation {
            contentView.alpha = 0
            disclosureButton.alpha = 0
        }
        return token
    }

    func animateSlideAppear() {
        contentView.alpha = 1
        disclosureButton.alpha = 1
    }

    func prepareSlideDisappear() -> UInt64 {
        slideToken &+= 1
        return slideToken
    }

    func animateSlideDisappear() {
        contentView.alpha = 0
        disclosureButton.alpha = 0
    }

    func clearSlideTransition(matching token: UInt64) {
        guard slideToken == token else { return }
        contentView.alpha = 1
        disclosureButton.alpha = 1
    }

    func configure(entry: FileEntryDto, depth: Int, isExpanded: Bool) {
        var content = defaultContentConfiguration()
        content.attributedText = FileDisplayFormatting.attributedDisplayName(for: entry)
        content.textProperties.numberOfLines = 1

        let symbolConfig = UIImage.SymbolConfiguration(pointSize: 16, weight: .regular)
        content.image = UIImage(
            systemName: FileDisplayFormatting.symbolName(for: entry.kind),
            withConfiguration: symbolConfig
        )
        content.imageProperties.tintColor = FileDisplayFormatting.symbolTintColor(for: entry.kind)
        content.imageProperties.reservedLayoutSize = CGSize(width: 24, height: 24)

        contentConfiguration = content
        indentationLevel = depth
        accessibilityLabel = FileDisplayFormatting.plainDisplayName(for: entry)

        if entry.isDir {
            if !isShowingDisclosure {
                accessories = [disclosureAccessory]
                isShowingDisclosure = true
            }
            UIView.performWithoutAnimation {
                disclosureButton.setExpanded(isExpanded, folderName: entry.name, animated: false)
            }
        } else if isShowingDisclosure {
            accessories = []
            isShowingDisclosure = false
        }
    }

    func setExpanded(_ expanded: Bool, folderName: String, animated: Bool) {
        disclosureButton.setExpanded(expanded, folderName: folderName, animated: animated)
    }

    func tapDisclosureForTesting() -> Bool {
        guard isShowingDisclosure else { return false }
        disclosureButton.sendActions(for: .touchUpInside)
        return true
    }

    func disclosureHitTestForTesting(at pointInCell: CGPoint) -> Bool {
        guard isShowingDisclosure else { return false }
        guard let hit = hitTest(pointInCell, with: nil), hit === disclosureButton else {
            return false
        }
        let pointInButton = disclosureButton.convert(pointInCell, from: self)
        return disclosureButton.point(inside: pointInButton, with: nil)
    }
}

private final class FolderDisclosureButton: UIControl, UIPointerInteractionDelegate {
    private let chevronImageView = UIImageView()
    weak var enclosingCell: UIView?
    var onTap: (() -> Void)?

    override var intrinsicContentSize: CGSize {
        CGSize(width: 36, height: 44)
    }

    override var isHighlighted: Bool {
        didSet {
            chevronImageView.alpha = isHighlighted ? 0.45 : 1.0
        }
    }

    override init(frame: CGRect) {
        let initialFrame = frame.isEmpty
            ? CGRect(origin: .zero, size: CGSize(width: 36, height: 44))
            : frame
        super.init(frame: initialFrame)
        configureViews()
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        intrinsicContentSize
    }

    func expandedHitRect(in cell: UIView) -> CGRect {
        let frameInCell = cell.convert(bounds, from: self)
        let isRTL = cell.effectiveUserInterfaceLayoutDirection == .rightToLeft
        if isRTL {
            return CGRect(
                x: cell.bounds.minX,
                y: cell.bounds.minY,
                width: max(frameInCell.width, frameInCell.maxX - cell.bounds.minX),
                height: cell.bounds.height
            )
        }
        return CGRect(
            x: frameInCell.minX,
            y: cell.bounds.minY,
            width: max(frameInCell.width, cell.bounds.maxX - frameInCell.minX),
            height: cell.bounds.height
        )
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        if super.point(inside: point, with: event) {
            return true
        }
        guard let cell = enclosingCell else { return false }
        let pointInCell = cell.convert(point, from: self)
        return expandedHitRect(in: cell).contains(pointInCell)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func configureViews() {
        backgroundColor = .clear
        isAccessibilityElement = true
        accessibilityTraits = .button

        let symbolConfig = UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
        chevronImageView.image = UIImage(systemName: "chevron.right", withConfiguration: symbolConfig)?
            .imageFlippedForRightToLeftLayoutDirection()
        chevronImageView.tintColor = .tertiaryLabel
        chevronImageView.contentMode = .center
        chevronImageView.isUserInteractionEnabled = false
        chevronImageView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(chevronImageView)

        NSLayoutConstraint.activate([
            chevronImageView.centerYAnchor.constraint(equalTo: centerYAnchor),
            chevronImageView.centerXAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            chevronImageView.widthAnchor.constraint(equalToConstant: 20),
            chevronImageView.heightAnchor.constraint(equalToConstant: 20),
        ])

        addAction(UIAction { [weak self] _ in
            self?.onTap?()
        }, for: .touchUpInside)

        addInteraction(UIPointerInteraction(delegate: self))
    }

    func setExpanded(_ expanded: Bool, folderName: String, animated: Bool) {
        accessibilityLabel = "\(expanded ? "Collapse" : "Expand") \(folderName)"
        accessibilityValue = expanded ? "Expanded" : "Collapsed"
        let isRTL = effectiveUserInterfaceLayoutDirection == .rightToLeft
        let expandedAngle: CGFloat = isRTL ? -.pi / 2 : .pi / 2
        let targetTransform = expanded
            ? CGAffineTransform(rotationAngle: expandedAngle)
            : .identity

        let apply = {
            self.chevronImageView.transform = targetTransform
        }
        if animated {
            UIView.animate(
                withDuration: FileBrowserViewController.folderAnimationDuration,
                delay: 0,
                usingSpringWithDamping: FileBrowserViewController.folderAnimationDamping,
                initialSpringVelocity: 0,
                options: [.allowUserInteraction, .beginFromCurrentState],
                animations: apply
            )
        } else {
            apply()
        }
    }

    func resetAnimations() {
        chevronImageView.layer.removeAllAnimations()
        chevronImageView.alpha = 1.0
    }

    func pointerInteraction(
        _ interaction: UIPointerInteraction,
        styleFor region: UIPointerRegion
    ) -> UIPointerStyle? {
        let preview = UITargetedPreview(view: chevronImageView)
        return UIPointerStyle(effect: .highlight(preview))
    }
}

// MARK: - Folder Slide Animation Layout

/// Solid grouped-card backdrop rendered behind the inset-grouped section's
/// interior rows so expanding or collapsing folders never exposes the darker
/// `systemGroupedBackground` behind the card.
private final class SectionCardBackdropView: UICollectionReusableView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .secondarySystemGroupedBackground
        isUserInteractionEnabled = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }
}

/// Compositional list layout subclass that slides inserted folder contents down
/// from beneath their parent folder row on expand, and slides removed contents
/// back up beneath the parent row on collapse while keeping each row's grouped
/// card surface opaque.
private final class FolderTreeCollectionViewLayout: UICollectionViewCompositionalLayout {
    static let sectionBackdropElementKind = "FolderTreeSectionBackdrop"
    static let baseCellZIndex = 1000
    static let slidingCellBaseZIndex = 500

    struct SlideTransition {
        enum Direction {
            case expand
            case collapse
        }

        let direction: Direction
        let anchorFrame: CGRect
        let anchorIsFirstRow: Bool
        let hasSiblingBelow: Bool
        let orderByIndexPath: [IndexPath: Int]

        init(
            direction: Direction,
            anchorFrame: CGRect,
            anchorIsFirstRow: Bool,
            hasSiblingBelow: Bool,
            affectedIndexPaths: [IndexPath]
        ) {
            self.direction = direction
            self.anchorFrame = anchorFrame
            self.anchorIsFirstRow = anchorIsFirstRow
            self.hasSiblingBelow = hasSiblingBelow
            var lookup: [IndexPath: Int] = [:]
            lookup.reserveCapacity(affectedIndexPaths.count)
            for (offset, indexPath) in affectedIndexPaths.enumerated() {
                lookup[indexPath] = offset
            }
            self.orderByIndexPath = lookup
        }

        func apply(
            to attributes: UICollectionViewLayoutAttributes,
            for indexPath: IndexPath
        ) -> UICollectionViewLayoutAttributes? {
            guard let order = orderByIndexPath[indexPath],
                  let copy = attributes.copy() as? UICollectionViewLayoutAttributes
            else {
                return nil
            }
            if !UIAccessibility.isReduceMotionEnabled {
                let tuckedY: CGFloat
                if anchorIsFirstRow && hasSiblingBelow {
                    tuckedY = anchorFrame.minY + min(26, anchorFrame.height * 0.5)
                } else {
                    tuckedY = max(
                        anchorFrame.minY,
                        anchorFrame.maxY - copy.frame.height
                    )
                }
                copy.frame.origin.y = tuckedY
            }
            // Keep the cell surface opaque so the grouped background behind the
            // inset-grouped card never bleeds through while sliding; row content
            // fades independently via `FileBrowserCell`.
            copy.alpha = 1
            copy.zIndex = max(1, FolderTreeCollectionViewLayout.slidingCellBaseZIndex - order)
            return copy
        }
    }

    var pendingTransition: SlideTransition?
    private var activeTransition: SlideTransition?

    private func cellZIndex(for indexPath: IndexPath) -> Int {
        if let transition = activeTransition,
           let order = transition.orderByIndexPath[indexPath]
        {
            return max(1, Self.slidingCellBaseZIndex - order)
        }
        return Self.baseCellZIndex
    }

    private func adjustedBackdropAttributes(
        _ attributes: UICollectionViewLayoutAttributes
    ) -> UICollectionViewLayoutAttributes {
        let copy = (attributes.copy() as? UICollectionViewLayoutAttributes) ?? attributes
        copy.zIndex = 0
        guard let collectionView,
              collectionView.numberOfSections > 0
        else {
            copy.isHidden = true
            return copy
        }
        let itemCount = collectionView.numberOfItems(inSection: 0)
        guard itemCount >= 1,
              let firstItem = super.layoutAttributesForItem(at: IndexPath(item: 0, section: 0)),
              let lastItem = super.layoutAttributesForItem(at: IndexPath(item: itemCount - 1, section: 0))
        else {
            copy.isHidden = true
            return copy
        }
        let topInset = min(26, firstItem.frame.height * 0.5)
        let bottomInset = min(26, lastItem.frame.height * 0.5)
        let minY = firstItem.frame.minY + topInset
        let maxY = lastItem.frame.maxY - bottomInset
        copy.frame = CGRect(
            x: firstItem.frame.minX,
            y: minY,
            width: firstItem.frame.width,
            height: max(0, maxY - minY)
        )
        copy.isHidden = false
        return copy
    }

    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        guard let attributesList = super.layoutAttributesForElements(in: rect) else {
            return nil
        }
        return attributesList.map { attributes in
            switch attributes.representedElementCategory {
            case .cell:
                let copy = (attributes.copy() as? UICollectionViewLayoutAttributes) ?? attributes
                copy.zIndex = cellZIndex(for: attributes.indexPath)
                return copy
            case .decorationView where attributes.representedElementKind == Self.sectionBackdropElementKind:
                return adjustedBackdropAttributes(attributes)
            default:
                return attributes
            }
        }
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        guard let attributes = super.layoutAttributesForItem(at: indexPath) else {
            return nil
        }
        let copy = (attributes.copy() as? UICollectionViewLayoutAttributes) ?? attributes
        copy.zIndex = cellZIndex(for: indexPath)
        return copy
    }

    override func layoutAttributesForDecorationView(
        ofKind elementKind: String,
        at indexPath: IndexPath
    ) -> UICollectionViewLayoutAttributes? {
        guard let attributes = super.layoutAttributesForDecorationView(ofKind: elementKind, at: indexPath) else {
            return nil
        }
        if elementKind == Self.sectionBackdropElementKind {
            return adjustedBackdropAttributes(attributes)
        }
        return attributes
    }

    override func prepare(forCollectionViewUpdates updateItems: [UICollectionViewUpdateItem]) {
        super.prepare(forCollectionViewUpdates: updateItems)
        activeTransition = pendingTransition
        pendingTransition = nil
    }

    override func initialLayoutAttributesForAppearingItem(
        at itemIndexPath: IndexPath
    ) -> UICollectionViewLayoutAttributes? {
        guard let attributes = super.initialLayoutAttributesForAppearingItem(at: itemIndexPath) else {
            return nil
        }
        if let transition = activeTransition,
           transition.direction == .expand,
           let adjusted = transition.apply(to: attributes, for: itemIndexPath)
        {
            return adjusted
        }
        return attributes
    }

    override func finalLayoutAttributesForDisappearingItem(
        at itemIndexPath: IndexPath
    ) -> UICollectionViewLayoutAttributes? {
        guard let attributes = super.finalLayoutAttributesForDisappearingItem(at: itemIndexPath) else {
            return nil
        }
        if let transition = activeTransition,
           transition.direction == .collapse,
           let adjusted = transition.apply(to: attributes, for: itemIndexPath)
        {
            return adjusted
        }
        return attributes
    }

    override func finalizeCollectionViewUpdates() {
        activeTransition = nil
        super.finalizeCollectionViewUpdates()
    }
}

// MARK: - Move to Trash Confirmation

/// Desktop's "Move to Trash" confirmation, for a single file.
enum MoveToTrashConfirmation {
    static func present(fileName: String, from presenter: UIViewController, onConfirm: @escaping () -> Void) {
        let alert = UIAlertController(
            title: "Move to Trash",
            message: "Are you sure you want to move “\(fileName)” to the Trash?",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Move to Trash", style: .destructive) { _ in
            onConfirm()
        })
        presenter.present(alert, animated: true)
    }
}
