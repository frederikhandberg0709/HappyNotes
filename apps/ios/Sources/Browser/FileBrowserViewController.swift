import UIKit
import UniformTypeIdentifiers

@MainActor
protocol FileBrowserDelegate: AnyObject {
    func fileBrowser(_ controller: FileBrowserViewController, didSelectFile entry: FileEntryDto, inSpace space: SpaceDto)
    func fileBrowserDidRequestOpenSpace(_ controller: FileBrowserViewController)
    func fileBrowserDidRequestCreateLocalSpace(_ controller: FileBrowserViewController)
    func fileBrowser(_ controller: FileBrowserViewController, didRequestReauthorizeSpace space: SpaceDto)
    func fileBrowser(_ controller: FileBrowserViewController, didRequestRemoveSpace space: SpaceDto)
}

/// Supplementary column displaying the active Space's folder contents,
/// breadcrumbs, folder statistics, CRUD actions, context menus, and drag-and-drop
/// moves with automatic closed-canvas reference rewriting.
final class FileBrowserViewController: UIViewController {
    weak var delegate: FileBrowserDelegate?

    private let store: NotesStore
    private let breadcrumbBar = BreadcrumbBarView()
    private var collectionView: UICollectionView!
    private var dataSource: UICollectionViewDiffableDataSource<Int, FileEntryDto>!
    private var observers: [NSObjectProtocol] = []

    private var currentSpace: SpaceDto?
    private var currentDirectoryPath: String?
    private var currentEntries: [FileEntryDto] = []
    private var selectedFilePath: String?
    private var loadTask: Task<Void, Never>?
    private var statsTask: Task<Void, Never>?

    init(store: NotesStore) {
        self.store = store
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    deinit {
        loadTask?.cancel()
        statsTask?.cancel()
        for observer in observers {
            store.notificationCenter.removeObserver(observer)
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Files"
        navigationItem.largeTitleDisplayMode = .never
        view.backgroundColor = .systemBackground

        configureNavigationBar()
        configureLayout()
        registerObservers()
        if let pendingSpace = currentSpace {
            showSpace(pendingSpace)
        } else {
            showNoSpaceState()
        }
    }

    // MARK: - Public API

    func showSpace(_ space: SpaceDto) {
        currentSpace = space
        currentDirectoryPath = space.path
        selectedFilePath = nil

        guard isViewLoaded else { return }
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
        statsTask?.cancel()
        currentSpace = nil
        currentDirectoryPath = nil
        currentEntries = []
        selectedFilePath = nil
        store.monitorWorkspace(spaceRoot: nil, directoryPath: nil)
        if isViewLoaded {
            showNoSpaceState()
        }
    }

    // MARK: - Setup

    private func configureNavigationBar() {
        let newMenu = UIMenu(children: [
            UIAction(
                title: "New Note",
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
        navigationItem.rightBarButtonItem = addButton
        updateNewItemButtonState()
    }

    private func configureLayout() {
        breadcrumbBar.translatesAutoresizingMaskIntoConstraints = false
        breadcrumbBar.onSelectPath = { [weak self] path in
            self?.navigate(toDirectory: path)
        }
        breadcrumbBar.onDropEntry = { [weak self] entry, destinationPath in
            self?.move(entry: entry, to: destinationPath)
        }
        view.addSubview(breadcrumbBar)

        var listConfig = UICollectionLayoutListConfiguration(appearance: .sidebarPlain)
        listConfig.showsSeparators = true
        listConfig.trailingSwipeActionsConfigurationProvider = { [weak self] indexPath in
            self?.makeSwipeActions(at: indexPath)
        }
        let layout = UICollectionViewCompositionalLayout.list(using: listConfig)

        collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        collectionView.alwaysBounceVertical = true
        collectionView.delegate = self
        collectionView.dragDelegate = self
        collectionView.dropDelegate = self
        collectionView.dragInteractionEnabled = true
        view.addSubview(collectionView)

        NSLayoutConstraint.activate([
            breadcrumbBar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            breadcrumbBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            breadcrumbBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            collectionView.topAnchor.constraint(equalTo: breadcrumbBar.bottomAnchor),
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        let cellRegistration = UICollectionView.CellRegistration<UICollectionViewListCell, FileEntryDto> { cell, _, entry in
            var content = cell.defaultContentConfiguration()
            content.attributedText = FileDisplayFormatting.attributedDisplayName(for: entry)
            content.textProperties.numberOfLines = 1

            let symbolConfig = UIImage.SymbolConfiguration(pointSize: 16, weight: .regular)
            content.image = UIImage(
                systemName: FileDisplayFormatting.symbolName(for: entry.kind),
                withConfiguration: symbolConfig
            )
            content.imageProperties.tintColor = FileDisplayFormatting.symbolTintColor(for: entry.kind)
            content.imageProperties.reservedLayoutSize = CGSize(width: 24, height: 24)

            cell.contentConfiguration = content
            cell.accessibilityLabel = FileDisplayFormatting.plainDisplayName(for: entry)
            cell.accessories = entry.isDir ? [.disclosureIndicator()] : []
        }

        dataSource = UICollectionViewDiffableDataSource<Int, FileEntryDto>(
            collectionView: collectionView
        ) { collectionView, indexPath, entry in
            collectionView.dequeueConfiguredReusableCell(using: cellRegistration, for: indexPath, item: entry)
        }
    }

    private func registerObservers() {
        let names: [Notification.Name] = [
            NotesStore.workspaceDidChangeNotification,
            NotesStore.externalDirectoryChangeNotification,
        ]
        for name in names {
            let token = store.notificationCenter.addObserver(
                forName: name,
                object: store,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.handleWorkspaceUpdated()
                }
            }
            observers.append(token)
        }
    }

    // MARK: - Navigation & Loading

    private func navigate(toDirectory path: String) {
        guard let currentSpace else { return }
        currentDirectoryPath = path
        store.monitorWorkspace(spaceRoot: currentSpace.path, directoryPath: path)
        loadCurrentDirectory(animated: true)
    }

    private func handleWorkspaceUpdated() {
        guard let space = currentSpace else { return }
        let state = store.spaceAccessState(for: space)
        switch state {
        case .accessible:
            if let dir = currentDirectoryPath, !isDirectoryAccessible(dir) {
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

        title = currentFolderTitle(space: space, directoryPath: directoryPath)
        breadcrumbBar.isHidden = false
        updateNewItemButtonState()

        let crumbs = buildBreadcrumbs(space: space, directoryPath: directoryPath)
        breadcrumbBar.update(crumbs: crumbs, statsText: "Loading…")

        loadTask?.cancel()
        statsTask?.cancel()

        loadTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let entries = try await self.store.listDirectory(folder: directoryPath)
                guard !Task.isCancelled else { return }

                self.currentEntries = entries
                let directFolders = UInt64(entries.filter(\.isDir).count)
                let directFiles = UInt64(entries.count) - directFolders
                self.breadcrumbBar.update(
                    crumbs: crumbs,
                    statsText: FileDisplayFormatting.folderStatsSummary(
                        FolderStatsDto(fileCount: directFiles, folderCount: directFolders)
                    )
                )
                self.applyEntries(entries, animated: animated)

                // Compute recursive folder stats asynchronously so deep iCloud Drive
                // trees never delay displaying the current folder's contents.
                self.statsTask = Task { @MainActor [weak self] in
                    guard let self else { return }
                    guard let stats = try? await self.store.folderStats(folder: directoryPath),
                          !Task.isCancelled
                    else {
                        return
                    }
                    self.breadcrumbBar.update(
                        crumbs: crumbs,
                        statsText: FileDisplayFormatting.folderStatsSummary(stats)
                    )
                }
            } catch let accessError as SpaceAccessError {
                guard !Task.isCancelled else { return }
                self.showAccessErrorState(for: space, error: accessError)
            } catch {
                guard !Task.isCancelled else { return }
                self.showLoadErrorState(for: space, error: error)
            }
        }
    }

    private func applyEntries(_ entries: [FileEntryDto], animated: Bool) {
        var snapshot = NSDiffableDataSourceSnapshot<Int, FileEntryDto>()
        snapshot.appendSections([0])
        snapshot.appendItems(entries, toSection: 0)
        dataSource.apply(snapshot, animatingDifferences: animated)

        if entries.isEmpty {
            var empty = UIContentUnavailableConfiguration.empty()
            empty.image = UIImage(systemName: "folder")
            empty.text = "Empty Folder"
            empty.secondaryText = "Create a note, canvas, or folder to get started."

            var primaryButton = UIButton.Configuration.filled()
            primaryButton.title = "New Note"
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

            contentUnavailableConfiguration = empty
        } else {
            contentUnavailableConfiguration = nil
            if let selectedFilePath,
               let match = entries.first(where: { $0.path == selectedFilePath }),
               let indexPath = dataSource.indexPath(for: match)
            {
                collectionView.selectItem(at: indexPath, animated: false, scrollPosition: [])
            }
        }
    }

    private func buildBreadcrumbs(space: SpaceDto, directoryPath: String) -> [BreadcrumbBarView.Crumb] {
        let normalizedRoot = BookmarkManager.normalizePath(space.path)
        let normalizedCurrent = BookmarkManager.normalizePath(directoryPath)

        if normalizedRoot == normalizedCurrent {
            return [
                BreadcrumbBarView.Crumb(title: space.name, path: space.path, isCurrent: true),
            ]
        }

        var crumbs: [BreadcrumbBarView.Crumb] = [
            BreadcrumbBarView.Crumb(title: space.name, path: space.path, isCurrent: false),
        ]

        let ancestors = store.ancestorFolders(path: directoryPath)
        for ancestor in ancestors {
            let normalizedAncestor = BookmarkManager.normalizePath(ancestor)
            if normalizedAncestor == normalizedRoot || normalizedAncestor == normalizedCurrent {
                continue
            }
            crumbs.append(
                BreadcrumbBarView.Crumb(
                    title: URL(fileURLWithPath: ancestor).lastPathComponent,
                    path: ancestor,
                    isCurrent: false
                )
            )
        }

        crumbs.append(
            BreadcrumbBarView.Crumb(
                title: URL(fileURLWithPath: directoryPath).lastPathComponent,
                path: directoryPath,
                isCurrent: true
            )
        )
        return crumbs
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
        title = "Files"
        breadcrumbBar.isHidden = true
        updateNewItemButtonState()

        let snapshot = NSDiffableDataSourceSnapshot<Int, FileEntryDto>()
        dataSource.apply(snapshot, animatingDifferences: false)

        var empty = UIContentUnavailableConfiguration.empty()
        empty.image = UIImage(systemName: "sidebar.left")
        empty.text = "No Space Selected"
        empty.secondaryText = "Choose a Space from the sidebar or open a folder to browse your notes and canvases."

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

        contentUnavailableConfiguration = empty
    }

    private func showAccessErrorState(for space: SpaceDto, error: SpaceAccessError) {
        title = space.name
        breadcrumbBar.isHidden = true
        updateNewItemButtonState()

        let snapshot = NSDiffableDataSourceSnapshot<Int, FileEntryDto>()
        dataSource.apply(snapshot, animatingDifferences: false)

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

        contentUnavailableConfiguration = config
    }

    private func showLoadErrorState(for space: SpaceDto, error: Error) {
        title = space.name
        breadcrumbBar.isHidden = true
        updateNewItemButtonState()

        let snapshot = NSDiffableDataSourceSnapshot<Int, FileEntryDto>()
        dataSource.apply(snapshot, animatingDifferences: false)

        var config = UIContentUnavailableConfiguration.empty()
        config.image = UIImage(systemName: "exclamationmark.triangle")
        config.text = "Couldn’t Load Folder"
        config.secondaryText = error.localizedDescription

        var retry = UIButton.Configuration.filled()
        retry.title = "Try Again"
        config.button = retry
        config.buttonProperties.primaryAction = UIAction { [weak self] _ in
            self?.showSpace(space)
        }

        var reauth = UIButton.Configuration.tinted()
        reauth.title = "Re-authorize Folder…"
        config.secondaryButton = reauth
        config.secondaryButtonProperties.primaryAction = UIAction { [weak self] _ in
            guard let self else { return }
            self.delegate?.fileBrowser(self, didRequestReauthorizeSpace: space)
        }

        contentUnavailableConfiguration = config
    }

    // MARK: - CRUD Operations

    private func createNote() {
        guard let dir = currentDirectoryPath, let space = currentSpace else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let entry = try await self.store.createMarkdownFile(in: dir)
                self.selectedFilePath = entry.path
                self.loadCurrentDirectory(animated: true)
                self.delegate?.fileBrowser(self, didSelectFile: entry, inSpace: space)
            } catch {
                self.presentError(error)
            }
        }
    }

    private func createCanvas() {
        guard let dir = currentDirectoryPath, let space = currentSpace else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let entry = try await self.store.createCanvasFile(in: dir)
                self.selectedFilePath = entry.path
                self.loadCurrentDirectory(animated: true)
                self.delegate?.fileBrowser(self, didSelectFile: entry, inSpace: space)
            } catch {
                self.presentError(error)
            }
        }
    }

    private func createFolder() {
        guard let dir = currentDirectoryPath else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                _ = try await self.store.createFolder(in: dir)
                self.loadCurrentDirectory(animated: true)
            } catch {
                self.presentError(error)
            }
        }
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
                if let errorMessage = outcome.error, !errorMessage.isEmpty {
                    self.presentError(NotesError.Message(message: errorMessage))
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
        guard let entry = dataSource.itemIdentifier(for: indexPath) else { return nil }
        let trashAction = UIContextualAction(style: .destructive, title: "Trash") { [weak self] _, _, completion in
            self?.trash(entry: entry)
            completion(true)
        }
        trashAction.image = UIImage(systemName: "trash")
        return UISwipeActionsConfiguration(actions: [trashAction])
    }

    private func makeContextMenu(for entry: FileEntryDto) -> UIMenu {
        UIMenu(children: [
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
            UIAction(
                title: "Move to Trash",
                image: UIImage(systemName: "trash"),
                attributes: .destructive
            ) { [weak self] _ in
                self?.trash(entry: entry)
            },
        ])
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

// MARK: - UICollectionViewDelegate

extension FileBrowserViewController: UICollectionViewDelegate {
    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard let entry = dataSource.itemIdentifier(for: indexPath), let space = currentSpace else { return }

        if entry.isDir {
            collectionView.deselectItem(at: indexPath, animated: true)
            navigate(toDirectory: entry.path)
        } else {
            selectedFilePath = entry.path
            delegate?.fileBrowser(self, didSelectFile: entry, inSpace: space)
        }
    }

    func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
        point: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard let indexPath = indexPaths.first,
              let entry = dataSource.itemIdentifier(for: indexPath)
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
        guard let entry = dataSource.itemIdentifier(for: indexPath) else { return [] }
        let provider = NSItemProvider(object: entry.path as NSString)
        let dragItem = UIDragItem(itemProvider: provider)
        dragItem.localObject = entry
        return [dragItem]
    }

    func collectionView(_ collectionView: UICollectionView, canHandle session: UIDropSession) -> Bool {
        session.localDragSession != nil && session.items.contains { $0.localObject is FileEntryDto }
    }

    func collectionView(
        _ collectionView: UICollectionView,
        dropSessionDidUpdate session: UIDropSession,
        withDestinationIndexPath destinationIndexPath: IndexPath?
    ) -> UICollectionViewDropProposal {
        guard let destinationIndexPath,
              let target = dataSource.itemIdentifier(for: destinationIndexPath),
              target.isDir
        else {
            return UICollectionViewDropProposal(operation: .forbidden)
        }

        // Prevent dropping a folder onto itself.
        let draggedEntries = session.items.compactMap { $0.localObject as? FileEntryDto }
        let targetNormalized = BookmarkManager.normalizePath(target.path)
        if draggedEntries.contains(where: { BookmarkManager.normalizePath($0.path) == targetNormalized }) {
            return UICollectionViewDropProposal(operation: .forbidden)
        }

        return UICollectionViewDropProposal(operation: .move, intent: .insertIntoDestinationIndexPath)
    }

    func collectionView(
        _ collectionView: UICollectionView,
        performDropWith coordinator: UICollectionViewDropCoordinator
    ) {
        guard let destinationIndexPath = coordinator.destinationIndexPath,
              let target = dataSource.itemIdentifier(for: destinationIndexPath),
              target.isDir
        else {
            return
        }

        let entries = coordinator.items.compactMap { $0.dragItem.localObject as? FileEntryDto }
        guard !entries.isEmpty else { return }

        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let (outcome, _) = try await self.store.moveItems(entries: entries, to: target.path)
                if let errorMessage = outcome.error, !errorMessage.isEmpty {
                    self.presentError(NotesError.Message(message: errorMessage))
                }
                self.loadCurrentDirectory(animated: true)
            } catch {
                self.presentError(error)
            }
        }
    }
}
