import UIKit

/// Modal folder picker sheet for moving one or more workspace items to another
/// folder inside the active Space.
final class FolderDestinationPickerViewController: UIViewController {
    struct DestinationFolder: Hashable {
        let name: String
        let path: String
        let depth: Int
        let isCurrentParent: Bool
    }

    private let store: NotesStore
    private let spaceRootPath: String
    private let spaceName: String
    private let movingEntry: FileEntryDto
    private let onChooseDestination: (String) -> Void

    private var collectionView: UICollectionView!
    private var dataSource: UICollectionViewDiffableDataSource<Int, DestinationFolder>!
    private var folders: [DestinationFolder] = []

    init(
        store: NotesStore,
        spaceRootPath: String,
        spaceName: String,
        movingEntry: FileEntryDto,
        onChooseDestination: @escaping (String) -> Void
    ) {
        self.store = store
        self.spaceRootPath = spaceRootPath
        self.spaceName = spaceName
        self.movingEntry = movingEntry
        self.onChooseDestination = onChooseDestination
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Move \"\(FileDisplayFormatting.plainDisplayName(for: movingEntry))\""
        view.backgroundColor = .systemGroupedBackground

        navigationItem.leftBarButtonItem = UIBarButtonItem(
            systemItem: .cancel,
            primaryAction: UIAction { [weak self] _ in
                self?.dismiss(animated: true)
            }
        )

        configureCollectionView()
        loadFolders()
    }

    private func configureCollectionView() {
        let config = UICollectionLayoutListConfiguration(appearance: .insetGrouped)
        let layout = UICollectionViewCompositionalLayout.list(using: config)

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

        let cellRegistration = UICollectionView.CellRegistration<UICollectionViewListCell, DestinationFolder> { cell, _, folder in
            var content = cell.defaultContentConfiguration()
            content.text = folder.name
            content.image = UIImage(systemName: folder.depth == 0 ? "tray.full.fill" : "folder.fill")
            content.imageProperties.tintColor = folder.isCurrentParent ? .tertiaryLabel : .tintColor
            content.textProperties.color = folder.isCurrentParent ? .secondaryLabel : .label
            if folder.isCurrentParent {
                content.secondaryText = "Current folder"
                content.secondaryTextProperties.color = .tertiaryLabel
            }
            cell.contentConfiguration = content
            cell.indentationLevel = folder.depth
            cell.indentationWidth = 18
        }

        dataSource = UICollectionViewDiffableDataSource<Int, DestinationFolder>(
            collectionView: collectionView
        ) { collectionView, indexPath, folder in
            collectionView.dequeueConfiguredReusableCell(using: cellRegistration, for: indexPath, item: folder)
        }
    }

    private func loadFolders() {
        let movingNormalized = BookmarkManager.normalizePath(movingEntry.path)
        let currentParentNormalized = BookmarkManager.normalizePath(
            URL(fileURLWithPath: movingEntry.path).deletingLastPathComponent().path
        )
        let rootNormalized = BookmarkManager.normalizePath(spaceRootPath)

        Task { [weak self] in
            guard let self else { return }
            var discovered: [DestinationFolder] = [
                DestinationFolder(
                    name: spaceName,
                    path: spaceRootPath,
                    depth: 0,
                    isCurrentParent: rootNormalized == currentParentNormalized
                ),
            ]
            await collectSubfolders(
                in: spaceRootPath,
                depth: 1,
                movingNormalized: movingNormalized,
                currentParentNormalized: currentParentNormalized,
                into: &discovered
            )

            self.folders = discovered
            var snapshot = NSDiffableDataSourceSnapshot<Int, DestinationFolder>()
            snapshot.appendSections([0])
            snapshot.appendItems(discovered, toSection: 0)
            await self.dataSource.apply(snapshot, animatingDifferences: false)
        }
    }

    private func collectSubfolders(
        in folderPath: String,
        depth: Int,
        movingNormalized: String,
        currentParentNormalized: String,
        into results: inout [DestinationFolder]
    ) async {
        guard depth <= 8 else { return }
        guard let entries = try? await store.listDirectory(folder: folderPath) else { return }

        for entry in entries where entry.isDir {
            let entryNormalized = BookmarkManager.normalizePath(entry.path)
            if movingEntry.isDir && (entryNormalized == movingNormalized || entryNormalized.hasPrefix(movingNormalized + "/")) {
                continue
            }
            results.append(
                DestinationFolder(
                    name: entry.name,
                    path: entry.path,
                    depth: depth,
                    isCurrentParent: entryNormalized == currentParentNormalized
                )
            )
            await collectSubfolders(
                in: entry.path,
                depth: depth + 1,
                movingNormalized: movingNormalized,
                currentParentNormalized: currentParentNormalized,
                into: &results
            )
        }
    }
}

extension FolderDestinationPickerViewController: UICollectionViewDelegate {
    func collectionView(_ collectionView: UICollectionView, shouldSelectItemAt indexPath: IndexPath) -> Bool {
        guard let folder = dataSource.itemIdentifier(for: indexPath) else { return false }
        return !folder.isCurrentParent
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: true)
        guard let folder = dataSource.itemIdentifier(for: indexPath), !folder.isCurrentParent else { return }
        dismiss(animated: true) { [onChooseDestination] in
            onChooseDestination(folder.path)
        }
    }
}
