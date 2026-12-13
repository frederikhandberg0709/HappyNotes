import os
import UIKit
import UniformTypeIdentifiers

@MainActor
protocol SpacesSidebarDelegate: AnyObject {
    func spacesSidebar(_ controller: SpacesSidebarViewController, didSelectSpace space: SpaceDto)
    func spacesSidebar(_ controller: SpacesSidebarViewController, didRemoveSpace path: String)
}

/// Primary sidebar column displaying all registered Spaces (pinned and recent)
/// using UIKit's native `UICollectionLayoutListConfiguration(appearance: .sidebar)`.
final class SpacesSidebarViewController: UIViewController {
    private enum Section: Int, Hashable {
        case pinned
        case spaces

        var headerTitle: String? {
            switch self {
            case .pinned: return "Pinned"
            case .spaces: return "Spaces"
            }
        }
    }

    private struct SpaceRow: Hashable {
        let space: SpaceDto
        let accessState: SpaceAccessState
        let isActive: Bool
    }

    private enum PickerMode {
        case openExistingFolder
        case pickParentForNewSpace
        case reauthorizeSpace(SpaceDto)
        case chooseSpaceImage(SpaceDto)
    }

    weak var delegate: SpacesSidebarDelegate?

    private let store: NotesStore
    private let logger = Logger(subsystem: "world.happydiamond.happynotes", category: "spaces")
    private var collectionView: UICollectionView!
    private var dataSource: UICollectionViewDiffableDataSource<Section, SpaceRow>!
    private var observers: [NSObjectProtocol] = []
    private var activePickerMode: PickerMode?
    private var selectedSpacePath: String?

    init(store: NotesStore) {
        self.store = store
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    deinit {
        for observer in observers {
            store.notificationCenter.removeObserver(observer)
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Spaces"
        navigationItem.largeTitleDisplayMode = .never
        view.backgroundColor = .systemGroupedBackground

        configureNavigationBar()
        configureCollectionView()
        registerObservers()
        reloadData(animated: false)
    }

    func setSelectedSpacePath(_ path: String?) {
        selectedSpacePath = path.map(BookmarkManager.normalizePath)
        if isViewLoaded {
            reloadData(animated: false)
        }
    }

    // MARK: - Public Picker Entry Points

    func presentOpenFolderPicker() {
        activePickerMode = .openExistingFolder
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder])
        picker.allowsMultipleSelection = false
        picker.delegate = self
        presentFromAnchor(picker)
    }

    func presentNewSpaceInFolderPicker() {
        activePickerMode = .pickParentForNewSpace
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder])
        picker.allowsMultipleSelection = false
        picker.delegate = self
        presentFromAnchor(picker)
    }

    func presentNewLocalSpacePrompt() {
        let documentsURL = NotesStore.localDocumentsDirectoryURL()
        promptForSpaceName(inParent: documentsURL, locationHint: "On This Device", accessToken: nil)
    }

    func presentReauthorizePicker(for space: SpaceDto) {
        activePickerMode = .reauthorizeSpace(space)
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder])
        picker.allowsMultipleSelection = false
        picker.delegate = self
        presentFromAnchor(picker)
    }

    private func presentationAnchor() -> UIViewController {
        var host: UIViewController = splitViewController ?? view.window?.rootViewController ?? self
        while let presented = host.presentedViewController, !presented.isBeingDismissed {
            host = presented
        }
        return host
    }

    private func presentFromAnchor(_ viewController: UIViewController) {
        let host = presentationAnchor()
        if let presented = host.presentedViewController, presented.isBeingDismissed {
            if let coordinator = presented.transitionCoordinator {
                coordinator.animate(alongsideTransition: nil) { [weak host] _ in
                    host?.present(viewController, animated: true)
                }
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak host] in
                    host?.present(viewController, animated: true)
                }
            }
            return
        }
        host.present(viewController, animated: true)
    }

    // MARK: - Setup

    private func configureNavigationBar() {
        let menu = UIMenu(children: [
            UIAction(
                title: "Open Folder…",
                image: UIImage(systemName: "folder.badge.plus")
            ) { [weak self] _ in
                self?.presentOpenFolderPicker()
            },
            UIAction(
                title: "New Space in Folder…",
                image: UIImage(systemName: "plus.rectangle.on.folder")
            ) { [weak self] _ in
                self?.presentNewSpaceInFolderPicker()
            },
            UIAction(
                title: "New Space on This Device…",
                image: UIImage(systemName: "iphone")
            ) { [weak self] _ in
                self?.presentNewLocalSpacePrompt()
            },
        ])

        let addButton = UIBarButtonItem(
            image: UIImage(systemName: "plus"),
            menu: menu
        )
        addButton.accessibilityLabel = "Add or Open Space"
        navigationItem.rightBarButtonItem = addButton
    }

    private func configureCollectionView() {
        let layout = UICollectionViewCompositionalLayout { [weak self] sectionIndex, environment in
            var config = UICollectionLayoutListConfiguration(appearance: .sidebar)
            let snapshot = self?.dataSource?.snapshot()
            let hasMultipleSections = (snapshot?.sectionIdentifiers.count ?? 0) > 1
            config.headerMode = hasMultipleSections ? .supplementary : .none
            config.trailingSwipeActionsConfigurationProvider = { [weak self] indexPath in
                self?.makeSwipeActions(at: indexPath)
            }
            return NSCollectionLayoutSection.list(using: config, layoutEnvironment: environment)
        }

        collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        collectionView.alwaysBounceVertical = true
        collectionView.delegate = self
        view.addSubview(collectionView)

        NSLayoutConstraint.activate([
            collectionView.topAnchor.constraint(equalTo: view.topAnchor),
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        let cellRegistration = UICollectionView.CellRegistration<UICollectionViewListCell, SpaceRow> { [weak self] cell, _, row in
            guard let self else { return }
            var content = UIListContentConfiguration.sidebarCell()
            content.text = row.space.name
            content.textProperties.numberOfLines = 1

            switch row.accessState {
            case .accessible:
                content.secondaryText = nil
            case .missing:
                content.secondaryText = "Folder not found"
                content.secondaryTextProperties.color = .systemOrange
            case .permissionRevoked:
                content.secondaryText = "Access needed"
                content.secondaryTextProperties.color = .systemOrange
            }

            content.image = self.renderSpaceIcon(row.space.icon, accessState: row.accessState)
            content.imageProperties.reservedLayoutSize = CGSize(width: 28, height: 28)
            content.imageProperties.maximumSize = CGSize(width: 28, height: 28)
            content.imageProperties.cornerRadius = 7

            cell.contentConfiguration = content

            var accessories: [UICellAccessory] = []
            if row.accessState != .accessible {
                let warning = UIImageView(image: UIImage(systemName: "exclamationmark.triangle.fill"))
                warning.tintColor = .systemOrange
                accessories.append(.customView(configuration: .init(customView: warning, placement: .trailing())))
            } else if row.space.pinned {
                let pin = UIImageView(
                    image: UIImage(
                        systemName: "pin.fill",
                        withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .medium)
                    )
                )
                pin.tintColor = .tertiaryLabel
                accessories.append(.customView(configuration: .init(customView: pin, placement: .trailing())))
            }
            cell.accessories = accessories
        }

        let headerRegistration = UICollectionView.SupplementaryRegistration<UICollectionViewListCell>(
            elementKind: UICollectionView.elementKindSectionHeader
        ) { [weak self] headerView, _, indexPath in
            let section = self?.dataSource.snapshot().sectionIdentifiers[indexPath.section]
            var content = UIListContentConfiguration.sidebarHeader()
            content.text = section?.headerTitle
            headerView.contentConfiguration = content
        }

        dataSource = UICollectionViewDiffableDataSource<Section, SpaceRow>(
            collectionView: collectionView
        ) { collectionView, indexPath, row in
            collectionView.dequeueConfiguredReusableCell(using: cellRegistration, for: indexPath, item: row)
        }

        dataSource.supplementaryViewProvider = { collectionView, kind, indexPath in
            guard kind == UICollectionView.elementKindSectionHeader else { return nil }
            return collectionView.dequeueConfiguredReusableSupplementary(using: headerRegistration, for: indexPath)
        }
    }

    private func registerObservers() {
        let names: [Notification.Name] = [
            NotesStore.spacesDidChangeNotification,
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
                    self?.reloadData(animated: true)
                }
            }
            observers.append(token)
        }
    }

    // MARK: - Data Loading

    func reloadData(animated: Bool) {
        guard isViewLoaded, dataSource != nil else { return }
        let spaces = store.spaces()
        let activeNormalized = selectedSpacePath ?? store.activeWorkspace().map(BookmarkManager.normalizePath)

        let rows: [SpaceRow] = spaces.map { space in
            let normalized = BookmarkManager.normalizePath(space.path)
            return SpaceRow(
                space: space,
                accessState: store.spaceAccessState(for: space),
                isActive: normalized == activeNormalized
            )
        }

        let pinnedRows = rows.filter { $0.space.pinned }
        let regularRows = rows.filter { !$0.space.pinned }

        var snapshot = NSDiffableDataSourceSnapshot<Section, SpaceRow>()
        if !pinnedRows.isEmpty {
            snapshot.appendSections([.pinned])
            snapshot.appendItems(pinnedRows, toSection: .pinned)
        }
        if !regularRows.isEmpty {
            snapshot.appendSections([.spaces])
            snapshot.appendItems(regularRows, toSection: .spaces)
        }

        dataSource.apply(snapshot, animatingDifferences: animated)

        if rows.isEmpty {
            var empty = UIContentUnavailableConfiguration.empty()
            empty.image = UIImage(systemName: "folder.badge.plus")
            empty.text = "No Spaces Yet"
            empty.secondaryText = "Open an existing folder or create a new Space to start writing."

            var primaryButton = UIButton.Configuration.filled()
            primaryButton.title = "Open Folder…"
            empty.button = primaryButton
            empty.buttonProperties.primaryAction = UIAction { [weak self] _ in
                self?.presentOpenFolderPicker()
            }

            var secondaryButton = UIButton.Configuration.tinted()
            secondaryButton.title = "New Local Space"
            empty.secondaryButton = secondaryButton
            empty.secondaryButtonProperties.primaryAction = UIAction { [weak self] _ in
                self?.presentNewLocalSpacePrompt()
            }

            contentUnavailableConfiguration = empty
        } else {
            contentUnavailableConfiguration = nil
            if let activeRow = rows.first(where: { $0.isActive }),
               let indexPath = dataSource.indexPath(for: activeRow)
            {
                collectionView.selectItem(at: indexPath, animated: false, scrollPosition: [])
            }
        }
    }

    // MARK: - Space Actions

    private func makeSwipeActions(at indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        guard let row = dataSource.itemIdentifier(for: indexPath) else { return nil }
        let space = row.space

        let removeAction = UIContextualAction(style: .destructive, title: "Remove") { [weak self] _, _, completion in
            self?.removeSpace(space)
            completion(true)
        }
        removeAction.image = UIImage(systemName: "trash")

        let pinAction = UIContextualAction(
            style: .normal,
            title: space.pinned ? "Unpin" : "Pin"
        ) { [weak self] _, _, completion in
            self?.store.setSpacePinned(path: space.path, pinned: !space.pinned)
            completion(true)
        }
        pinAction.image = UIImage(systemName: space.pinned ? "pin.slash" : "pin")
        pinAction.backgroundColor = .systemOrange

        return UISwipeActionsConfiguration(actions: [removeAction, pinAction])
    }

    private func makeContextMenu(for row: SpaceRow) -> UIMenu {
        let space = row.space
        var items: [UIMenuElement] = []

        if row.accessState != .accessible {
            items.append(
                UIAction(
                    title: row.accessState == .missing ? "Locate Folder…" : "Re-authorize Folder…",
                    image: UIImage(systemName: "lock.open")
                ) { [weak self] _ in
                    self?.presentReauthorizePicker(for: space)
                }
            )
        }

        items.append(
            UIAction(
                title: space.pinned ? "Unpin Space" : "Pin Space",
                image: UIImage(systemName: space.pinned ? "pin.slash" : "pin")
            ) { [weak self] _ in
                self?.store.setSpacePinned(path: space.path, pinned: !space.pinned)
            }
        )

        var iconActions: [UIAction] = [
            UIAction(
                title: "Set Emoji Icon…",
                image: UIImage(systemName: "face.smiling")
            ) { [weak self] _ in
                self?.promptForSpaceEmoji(space: space)
            },
            UIAction(
                title: "Choose Image Icon…",
                image: UIImage(systemName: "photo")
            ) { [weak self] _ in
                self?.presentImagePicker(for: space)
            },
        ]
        if space.icon != .none {
            iconActions.append(
                UIAction(
                    title: "Clear Icon",
                    image: UIImage(systemName: "xmark.circle")
                ) { [weak self] _ in
                    self?.clearIcon(for: space)
                }
            )
        }
        items.append(UIMenu(title: "Icon", options: .displayInline, children: iconActions))

        items.append(
            UIAction(
                title: "Remove from List",
                image: UIImage(systemName: "trash"),
                attributes: .destructive
            ) { [weak self] _ in
                self?.removeSpace(space)
            }
        )

        return UIMenu(children: items)
    }

    private func removeSpace(_ space: SpaceDto) {
        store.removeSpace(path: space.path)
        delegate?.spacesSidebar(self, didRemoveSpace: space.path)
    }

    private func promptForSpaceName(
        inParent parentURL: URL,
        locationHint: String,
        accessToken: ScopedAccessToken?
    ) {
        let alert = UIAlertController(
            title: "New Space",
            message: "Create a new Space folder inside \(locationHint).",
            preferredStyle: .alert
        )
        alert.addTextField { textField in
            textField.placeholder = "Space name"
            textField.autocapitalizationType = .words
            textField.clearButtonMode = .whileEditing
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in
            accessToken?.invalidate()
        })
        alert.addAction(UIAlertAction(title: "Create", style: .default) { [weak self] _ in
            guard let self else {
                accessToken?.invalidate()
                return
            }
            let name = alert.textFields?.first?.text ?? ""
            Task { @MainActor [weak self] in
                guard let self else {
                    accessToken?.invalidate()
                    return
                }
                do {
                    let space = try await self.store.createSpace(
                        inParent: parentURL,
                        name: name,
                        accessToken: accessToken
                    )
                    self.selectedSpacePath = BookmarkManager.normalizePath(space.path)
                    self.reloadData(animated: true)
                    self.delegate?.spacesSidebar(self, didSelectSpace: space)
                } catch {
                    self.presentError(error)
                }
            }
        })
        presentFromAnchor(alert)
    }

    private func promptForSpaceEmoji(space: SpaceDto) {
        let alert = UIAlertController(
            title: "Space Emoji",
            message: "Enter an emoji to display for \"\(space.name)\".",
            preferredStyle: .alert
        )
        alert.addTextField { textField in
            textField.placeholder = "e.g. 📓"
            if case .emoji(let current) = space.icon {
                textField.text = current
            }
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Save", style: .default) { [weak self] _ in
            guard let self, let emoji = alert.textFields?.first?.text else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    try await self.store.setSpaceEmoji(folder: space.path, emoji: emoji)
                    self.reloadData(animated: true)
                } catch {
                    self.presentError(error)
                }
            }
        })
        present(alert, animated: true)
    }

    private func presentImagePicker(for space: SpaceDto) {
        activePickerMode = .chooseSpaceImage(space)
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.image])
        picker.allowsMultipleSelection = false
        picker.delegate = self
        presentFromAnchor(picker)
    }

    private func clearIcon(for space: SpaceDto) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await self.store.clearSpaceIcon(folder: space.path)
                self.reloadData(animated: true)
            } catch {
                self.presentError(error)
            }
        }
    }

    private func presentError(_ error: Error) {
        logger.error("Space operation failed: \(error.localizedDescription, privacy: .public)")
        let alert = UIAlertController(
            title: "Unable to Complete Action",
            message: error.localizedDescription,
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        presentFromAnchor(alert)
    }

    // MARK: - Icon Rendering

    private func renderSpaceIcon(_ icon: SpaceIconDto, accessState: SpaceAccessState) -> UIImage {
        let size = CGSize(width: 28, height: 28)

        switch icon {
        case .image(let imagePath):
            if let loaded = FileDisplayFormatting.loadSpaceImage(
                path: imagePath,
                bookmarkManager: store.bookmarkManager
            ) {
                let renderer = UIGraphicsImageRenderer(size: size)
                return renderer.image { _ in
                    let rect = CGRect(origin: .zero, size: size)
                    UIBezierPath(roundedRect: rect, cornerRadius: 7).addClip()
                    let scale = max(size.width / loaded.size.width, size.height / loaded.size.height)
                    let drawSize = CGSize(width: loaded.size.width * scale, height: loaded.size.height * scale)
                    let origin = CGPoint(
                        x: (size.width - drawSize.width) * 0.5,
                        y: (size.height - drawSize.height) * 0.5
                    )
                    loaded.draw(in: CGRect(origin: origin, size: drawSize))
                }.withRenderingMode(.alwaysOriginal)
            }
        case .emoji(let emoji):
            let renderer = UIGraphicsImageRenderer(size: size)
            return renderer.image { context in
                let rect = CGRect(origin: .zero, size: size)
                UIColor.tertiarySystemFill.setFill()
                UIBezierPath(roundedRect: rect, cornerRadius: 7).fill()

                let attributes: [NSAttributedString.Key: Any] = [
                    .font: UIFont.systemFont(ofSize: 17),
                ]
                let textSize = (emoji as NSString).size(withAttributes: attributes)
                let drawOrigin = CGPoint(
                    x: (size.width - textSize.width) * 0.5,
                    y: (size.height - textSize.height) * 0.5
                )
                (emoji as NSString).draw(at: drawOrigin, withAttributes: attributes)
                _ = context
            }.withRenderingMode(.alwaysOriginal)
        case .none:
            break
        }

        let symbolName = accessState == .accessible ? "folder.fill" : "folder.badge.questionmark"
        let config = UIImage.SymbolConfiguration(pointSize: 16, weight: .medium)
        return UIImage(systemName: symbolName, withConfiguration: config) ?? UIImage()
    }
}

extension SpacesSidebarViewController: UICollectionViewDelegate {
    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard let row = dataSource.itemIdentifier(for: indexPath) else { return }
        selectedSpacePath = BookmarkManager.normalizePath(row.space.path)
        delegate?.spacesSidebar(self, didSelectSpace: row.space)
    }

    func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
        point: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard let indexPath = indexPaths.first,
              let row = dataSource.itemIdentifier(for: indexPath)
        else {
            return nil
        }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            self?.makeContextMenu(for: row)
        }
    }
}

extension SpacesSidebarViewController: UIDocumentPickerDelegate {
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first, let mode = activePickerMode else {
            activePickerMode = nil
            return
        }
        activePickerMode = nil

        // Start security-scoped access synchronously before returning from the
        // delegate callback so iOS does not revoke the temporary File Provider
        // grant before our async Task runs.
        let accessToken = ScopedAccessToken.begin(for: url)
        logger.info("Picked URL from document picker: \(url.path, privacy: .public)")

        switch mode {
        case .openExistingFolder:
            Task { @MainActor [weak self] in
                guard let self else {
                    accessToken.invalidate()
                    return
                }
                do {
                    let space = try await self.store.openSpace(at: url, accessToken: accessToken)
                    self.selectedSpacePath = BookmarkManager.normalizePath(space.path)
                    self.reloadData(animated: true)
                    self.delegate?.spacesSidebar(self, didSelectSpace: space)
                } catch {
                    self.presentError(error)
                }
            }

        case .pickParentForNewSpace:
            promptForSpaceName(
                inParent: url,
                locationHint: url.lastPathComponent,
                accessToken: accessToken
            )

        case .reauthorizeSpace(let oldSpace):
            Task { @MainActor [weak self] in
                guard let self else {
                    accessToken.invalidate()
                    return
                }
                do {
                    let space = try await self.store.reauthorizeSpace(
                        oldSpace,
                        with: url,
                        accessToken: accessToken
                    )
                    self.selectedSpacePath = BookmarkManager.normalizePath(space.path)
                    self.reloadData(animated: true)
                    self.delegate?.spacesSidebar(self, didSelectSpace: space)
                } catch {
                    self.presentError(error)
                }
            }

        case .chooseSpaceImage(let space):
            Task { @MainActor [weak self] in
                guard let self else {
                    accessToken.invalidate()
                    return
                }
                do {
                    try await self.store.setSpaceImage(
                        folder: space.path,
                        imageURL: url,
                        imageAccessToken: accessToken
                    )
                    self.reloadData(animated: true)
                } catch {
                    self.presentError(error)
                }
            }
        }
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        activePickerMode = nil
    }
}
