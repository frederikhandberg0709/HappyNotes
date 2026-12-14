import UIKit

/// Open Quickly: find a file in the open Space by name. With no query it lists
/// recent and open files (from the tabs), the active one first; typing ranks every
/// file in the Space by fuzzy match. Rust builds the index and ranks the matches
/// (`refreshQuickOpenFromTabs`, `searchQuickOpen`); labels match the desktop
/// Open Quickly overlay.
///
/// Shown as a sheet on iPhone and as a centered form sheet on iPad (see
/// `QuickOpenViewController.makePresentation`).
@MainActor
final class QuickOpenViewController: UIViewController {
    /// Called with the chosen file. The presenter dismisses this screen.
    var onOpen: ((QuickOpenHitDto) -> Void)?

    private let store: NotesStore
    private let activeFile: String?
    private let spaceName: String?
    private let searchController = UISearchController(searchResultsController: nil)
    private var collectionView: UICollectionView!
    private var dataSource: UICollectionViewDiffableDataSource<Int, String>!
    private var hitsByKey: [String: QuickOpenHitDto] = [:]
    private(set) var hits: [QuickOpenHitDto] = []
    private var totalMatches: UInt64 = 0
    private let emptyView = UIContentUnavailableView(configuration: .empty())
    private var didFocusSearchField = false
    private var isIndexing = false

    static let resultLimit = 60

    init(store: NotesStore, activeFile: String?, spaceName: String?) {
        self.store = store
        self.activeFile = activeFile
        self.spaceName = spaceName
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Wraps a `QuickOpenViewController` for presentation: a resizable sheet on
    /// iPhone, a centered form sheet on iPad.
    static func makePresentation(
        store: NotesStore,
        activeFile: String?,
        spaceName: String?,
        onOpen: @escaping (QuickOpenHitDto) -> Void
    ) -> UINavigationController {
        let controller = QuickOpenViewController(store: store, activeFile: activeFile, spaceName: spaceName)
        controller.onOpen = onOpen
        let navigation = UINavigationController(rootViewController: controller)
        if UIDevice.current.userInterfaceIdiom == .pad {
            navigation.modalPresentationStyle = .formSheet
            navigation.preferredContentSize = CGSize(width: 560, height: 620)
        } else {
            navigation.modalPresentationStyle = .pageSheet
            if let sheet = navigation.sheetPresentationController {
                sheet.detents = [.large()]
                sheet.prefersGrabberVisible = true
            }
        }
        return navigation
    }

    var query: String {
        searchController.searchBar.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        navigationItem.title = "Open Quickly"
        navigationItem.largeTitleDisplayMode = .never
        navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .cancel, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })

        searchController.obscuresBackgroundDuringPresentation = false
        searchController.hidesNavigationBarDuringPresentation = false
        searchController.automaticallyShowsCancelButton = false
        searchController.searchResultsUpdater = self
        searchController.delegate = self
        searchController.searchBar.delegate = self
        searchController.searchBar.placeholder = spaceName.map { "Open quickly in \($0)…" } ?? "Open quickly…"
        searchController.searchBar.autocapitalizationType = .none
        searchController.searchBar.autocorrectionType = .no
        searchController.searchBar.returnKeyType = .go
        searchController.searchBar.searchTextField.accessibilityIdentifier = "QuickOpenField"
        navigationItem.searchController = searchController
        navigationItem.hidesSearchBarWhenScrolling = false
        navigationItem.preferredSearchBarPlacement = .stacked
        definesPresentationContext = true

        configureCollectionView()
        emptyView.frame = view.bounds
        emptyView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        emptyView.isHidden = true
        view.addSubview(emptyView)

        // Show what the current index has right away, then re-index the Space
        // with the latest tabs and recent files.
        runQuery()
        isIndexing = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.store.refreshQuickOpenFromTabs(activeFile: self.activeFile)
            self.isIndexing = false
            self.runQuery()
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !didFocusSearchField else { return }
        didFocusSearchField = true
        searchController.isActive = true
        DispatchQueue.main.async { [weak self] in
            self?.searchController.searchBar.becomeFirstResponder()
        }
    }

    override var keyCommands: [UIKeyCommand]? {
        [UIKeyCommand(action: #selector(cancel), input: UIKeyCommand.inputEscape)]
    }

    @objc private func cancel() {
        dismiss(animated: true)
    }

    /// Runs the current query against the Rust index and shows the matches.
    func runQuery() {
        let response = store.searchQuickOpen(query: query, limit: Self.resultLimit)
        hits = response.items
        totalMatches = response.totalMatches
        hitsByKey = Dictionary(response.items.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })

        var snapshot = NSDiffableDataSourceSnapshot<Int, String>()
        snapshot.appendSections([0])
        var seen = Set<String>()
        snapshot.appendItems(response.items.map(\.key).filter { seen.insert($0).inserted })
        snapshot.reconfigureItems(snapshot.itemIdentifiers)
        dataSource.apply(snapshot, animatingDifferences: false)
        updateHeader()
        updateEmptyState()
    }

    // MARK: - Setup

    private func configureCollectionView() {
        var listConfiguration = UICollectionLayoutListConfiguration(appearance: .plain)
        listConfiguration.headerMode = .supplementary
        let layout = UICollectionViewCompositionalLayout.list(using: listConfiguration)
        collectionView = UICollectionView(frame: view.bounds, collectionViewLayout: layout)
        collectionView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        collectionView.keyboardDismissMode = .onDrag
        collectionView.delegate = self
        collectionView.accessibilityIdentifier = "QuickOpenResults"
        view.addSubview(collectionView)

        let cellRegistration = UICollectionView.CellRegistration<UICollectionViewListCell, String> { [weak self] cell, _, key in
            guard let self, let hit = self.hitsByKey[key] else { return }
            self.configure(cell, with: hit)
        }
        dataSource = UICollectionViewDiffableDataSource(collectionView: collectionView) { collectionView, indexPath, key in
            collectionView.dequeueConfiguredReusableCell(using: cellRegistration, for: indexPath, item: key)
        }
        let headerRegistration = UICollectionView.SupplementaryRegistration<UICollectionViewListCell>(
            elementKind: UICollectionView.elementKindSectionHeader
        ) { [weak self] header, _, _ in
            var content = UIListContentConfiguration.plainHeader()
            content.text = self?.headerTitle
            header.contentConfiguration = content
        }
        dataSource.supplementaryViewProvider = { collectionView, _, indexPath in
            collectionView.dequeueConfiguredReusableSupplementary(using: headerRegistration, for: indexPath)
        }
    }

    private func configure(_ cell: UICollectionViewListCell, with hit: QuickOpenHitDto) {
        let kind = FileDisplayFormatting.entryKind(from: hit.kind)
        var content = UIListContentConfiguration.subtitleCell()
        content.image = UIImage(systemName: FileDisplayFormatting.symbolName(for: kind))
        content.imageProperties.tintColor = FileDisplayFormatting.symbolTintColor(for: kind)
        content.attributedText = FileDisplayFormatting.attributedHighlightedFileName(
            baseName: hit.baseName,
            visibleExtension: hit.visibleExtension,
            baseMatches: hit.baseMatches,
            extensionMatches: hit.extensionMatches
        )
        content.secondaryText = hit.relativeDir.isEmpty ? (hit.inWorkspace ? spaceName : hit.path.map { URL(fileURLWithPath: $0).deletingLastPathComponent().path }) : hit.relativeDir
        content.secondaryTextProperties.color = .secondaryLabel
        content.secondaryTextProperties.lineBreakMode = .byTruncatingHead
        cell.contentConfiguration = content

        var accessories: [UICellAccessory] = []
        if let badge = Self.badge(for: hit) {
            accessories.append(.label(text: badge, options: .init(font: .preferredFont(forTextStyle: .caption1))))
        }
        cell.accessories = accessories
        cell.accessibilityLabel = [hit.baseName + hit.visibleExtension, Self.badge(for: hit)].compactMap { $0 }.joined(separator: ", ")
    }

    /// "Active", "Open" or "Recent", as on desktop.
    static func badge(for hit: QuickOpenHitDto) -> String? {
        if hit.isActiveTab { return "Active" }
        if hit.isOpenTab { return "Open" }
        if hit.isRecent { return "Recent" }
        return nil
    }

    private var headerTitle: String? {
        if query.isEmpty {
            return hits.isEmpty ? nil : "Recent & Open"
        }
        return totalMatches == 1 ? "1 result" : "\(totalMatches) results"
    }

    private func updateHeader() {
        var snapshot = dataSource.snapshot()
        guard !snapshot.sectionIdentifiers.isEmpty else { return }
        snapshot.reloadSections([0])
        dataSource.apply(snapshot, animatingDifferences: false)
    }

    private func updateEmptyState() {
        guard hits.isEmpty else {
            emptyView.isHidden = true
            return
        }
        var configuration = UIContentUnavailableConfiguration.empty()
        if !query.isEmpty {
            configuration.image = UIImage(systemName: "magnifyingglass")
            configuration.text = "No files matching “\(query)”"
        } else if isIndexing {
            configuration = .loading()
        } else {
            configuration.image = UIImage(systemName: "doc.text.magnifyingglass")
            configuration.text = "Type to find a file"
        }
        emptyView.configuration = configuration
        emptyView.isHidden = false
    }

    private func open(_ hit: QuickOpenHitDto) {
        onOpen?(hit)
    }
}

extension QuickOpenViewController: UISearchResultsUpdating, UISearchControllerDelegate, UISearchBarDelegate {
    func updateSearchResults(for searchController: UISearchController) {
        runQuery()
    }

    func didPresentSearchController(_ searchController: UISearchController) {
        searchController.searchBar.becomeFirstResponder()
    }

    func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
        if let first = hits.first {
            open(first)
        }
    }
}

extension QuickOpenViewController: UICollectionViewDelegate {
    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: true)
        guard let key = dataSource.itemIdentifier(for: indexPath), let hit = hitsByKey[key] else { return }
        open(hit)
    }
}
