import UIKit

/// Open Quickly: find a file in the open Space by name. With no query it lists
/// recent and open files (from the tabs), the active one first; typing ranks every
/// file in the Space by fuzzy match. Rust builds the index and ranks the matches
/// (`refreshQuickOpenFromTabs`, `searchQuickOpen`); labels match the desktop
/// Open Quickly overlay.
///
/// Results show as a list or as a grid of preview cards (the same List/Grid
/// toggle as Where Used, remembered between uses; it rides above the keyboard).
/// Shown as a sheet on iPhone and
/// as a centered form sheet on iPad (see `QuickOpenViewController.makePresentation`).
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
    private(set) var layoutToggle: UISegmentedControl!
    private var layoutToggleBar: UIToolbar!
    private var didFocusSearchField = false
    private var isIndexing = false
    private(set) var grid = UserDefaults.standard.bool(forKey: QuickOpenViewController.gridDefaultsKey) {
        didSet { UserDefaults.standard.set(grid, forKey: Self.gridDefaultsKey) }
    }

    static let resultLimit = 60
    static let gridDefaultsKey = "QuickOpenShowsGrid"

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
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: QuickOpenViewController, _) in
            // Previews are per appearance.
            self.reloadCells()
        }
        emptyView.frame = view.bounds
        emptyView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        emptyView.isHidden = true
        view.addSubview(emptyView)
        configureLayoutToggle()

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
        collectionView = UICollectionView(
            frame: view.bounds, collectionViewLayout: FilePreviewLayout.layout(grid: grid, listAppearance: .plain)
        )
        collectionView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        collectionView.backgroundColor = .clear
        collectionView.keyboardDismissMode = .onDrag
        collectionView.delegate = self
        collectionView.accessibilityIdentifier = "QuickOpenResults"
        view.addSubview(collectionView)

        let listRegistration = cellRegistration(grid: false)
        let gridRegistration = cellRegistration(grid: true)
        dataSource = UICollectionViewDiffableDataSource(collectionView: collectionView) { [weak self] collectionView, indexPath, key in
            collectionView.dequeueConfiguredReusableCell(
                using: self?.grid == true ? gridRegistration : listRegistration, for: indexPath, item: key
            )
        }
        let headerRegistration = UICollectionView.SupplementaryRegistration<UICollectionViewListCell>(
            elementKind: UICollectionView.elementKindSectionHeader
        ) { [weak self] header, _, _ in
            var content = UIListContentConfiguration.plainHeader()
            content.text = self?.headerTitle
            header.contentConfiguration = content
            header.backgroundConfiguration = .clear()
        }
        dataSource.supplementaryViewProvider = { collectionView, _, indexPath in
            collectionView.dequeueConfiguredReusableSupplementary(using: headerRegistration, for: indexPath)
        }
    }

    /// The List/Grid toggle floats at the bottom like Where Used's toolbar, and
    /// above the keyboard while it is up, so it is always reachable.
    private func configureLayoutToggle() {
        let (bar, toggle) = FilePreviewLayout.makeFloatingToggleBar(grid: grid) { [weak self] grid in
            self?.setGrid(grid)
        }
        layoutToggle = toggle
        layoutToggleBar = bar
        bar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(bar)
        NSLayoutConstraint.activate([
            bar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        // Sits where a toolbar would, and stays 12 points clear of the keyboard when it's up.
        view.keyboardLayoutGuide.usesBottomSafeArea = false
        let resting = bar.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor)
        resting.priority = .defaultHigh
        NSLayoutConstraint.activate([
            resting,
            bar.bottomAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.bottomAnchor),
            bar.bottomAnchor.constraint(lessThanOrEqualTo: view.keyboardLayoutGuide.topAnchor, constant: -12),
        ])
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // Let the last results scroll clear of the toggle (and the keyboard under it).
        guard view.window != nil else { return }
        let covered = view.bounds.maxY - layoutToggleBar.frame.minY - view.safeAreaInsets.bottom
        if collectionView.contentInset.bottom != covered {
            collectionView.contentInset.bottom = covered
            collectionView.verticalScrollIndicatorInsets.bottom = covered
        }
    }

    private func cellRegistration(grid: Bool) -> UICollectionView.CellRegistration<FilePreviewCell, String> {
        UICollectionView.CellRegistration { [weak self] cell, _, key in
            guard let self, let hit = self.hitsByKey[key] else { return }
            self.configure(cell, with: hit, grid: grid)
        }
    }

    private func configure(_ cell: FilePreviewCell, with hit: QuickOpenHitDto, grid: Bool) {
        let kind = FileDisplayFormatting.entryKind(from: hit.kind)
        cell.configure(
            kind: kind,
            path: hit.path,
            title: FileDisplayFormatting.attributedHighlightedFileName(
                baseName: hit.baseName,
                visibleExtension: hit.visibleExtension,
                baseMatches: hit.baseMatches,
                extensionMatches: hit.extensionMatches
            ),
            subtitle: hit.relativeDir.isEmpty
                ? (hit.inWorkspace ? spaceName : hit.path.map { URL(fileURLWithPath: $0).deletingLastPathComponent().path })
                : hit.relativeDir,
            subtitleLineBreakMode: .byTruncatingHead,
            badge: Self.badge(for: hit),
            grid: grid
        )
        if let path = hit.path {
            cell.loadPreview(path: path, kind: kind, modifiedMs: hit.modifiedMs, bookmarkManager: store.bookmarkManager)
        }
    }

    private func setGrid(_ grid: Bool) {
        self.grid = grid
        FilePreviewLayout.switchLayout(of: collectionView, grid: grid, listAppearance: .plain) { self.reloadCells() }
    }

    /// Recreates every cell, for a layout or appearance change.
    private func reloadCells() {
        dataSource.applySnapshotUsingReloadData(dataSource.snapshot())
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
