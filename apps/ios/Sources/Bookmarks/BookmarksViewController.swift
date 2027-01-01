import UIKit

protocol BookmarksViewControllerDelegate: AnyObject {
    func bookmarksViewController(
        _ controller: BookmarksViewController,
        didRequestRevealFileAt path: String,
        inSpacePath spacePath: String
    )
    /// Opens the file in a new tab in Files (switching to Files).
    func bookmarksViewController(
        _ controller: BookmarksViewController,
        didRequestOpenInNewTab entry: FileEntryDto,
        inSpacePath spacePath: String
    )
}

/// The Bookmarks tab: the active Space's bookmarked files, most recently added
/// first (desktop's Bookmarks panel).
///
/// Bookmarks live in `<Space>/.happynotes/bookmarks.json`, so the list follows the
/// active Space. Rows show the file name with its faded extension, the folder it
/// sits in, and when it was bookmarked. Files that no longer exist stay listed but
/// dimmed until removed. Tapping a row opens the file in this tab's navigation
/// stack, so Back returns to Bookmarks. The filter button narrows the list to
/// one or more file types (Markdown, Canvas, Image, Video).
final class BookmarksViewController: UIViewController {
    weak var delegate: BookmarksViewControllerDelegate?

    /// Makes the tabs button for the navigation bar.
    var makeTabsButton: (() -> UIBarButtonItem?)? {
        didSet {
            tabsButton = makeTabsButton?()
            updateRightBarButtonItems()
        }
    }
    private var tabsButton: UIBarButtonItem?

    private let store: NotesStore
    /// Opens bookmarks in this tab's stack, so Back returns to Bookmarks.
    private(set) lazy var documentNavigator = TabDocumentNavigator(store: store, host: self)
    private var collectionView: UICollectionView!
    private var dataSource: UICollectionViewDiffableDataSource<Int, String>!
    private let searchController = UISearchController(searchResultsController: nil)
    private var observers: [NSObjectProtocol] = []

    /// Active Space root, or nil when no Space is open.
    private(set) var spacePath: String?
    private var space: SpaceDto?
    private var allBookmarks: [BookmarkDto] = []
    private var bookmarksByPath: [String: BookmarkDto] = [:]
    private var filterQuery = ""
    /// Shows only bookmarks of these file types; empty shows all.
    private var fileTypes: Set<FileTypeFilter> = []
    private lazy var fileTypesButton = FilterMenuButton(accessibilityLabel: "Filter by File Type") { [weak self] in
        guard let self else { return [] }
        return [self.makeFileTypesMenu()]
    }

    private static let headerElementKind = UICollectionView.elementKindSectionHeader

    init(store: NotesStore) {
        self.store = store
        super.init(nibName: nil, bundle: nil)
        title = "Bookmarks"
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
        view.backgroundColor = .systemGroupedBackground
        navigationItem.largeTitleDisplayMode = .always

        searchController.obscuresBackgroundDuringPresentation = false
        searchController.searchResultsUpdater = self
        searchController.searchBar.placeholder = "Filter Bookmarks"
        searchController.searchBar.autocapitalizationType = .none
        searchController.searchBar.autocorrectionType = .no
        definesPresentationContext = true

        configureCollectionView()
        registerObservers()
        reloadBookmarks(animated: false)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        reloadBookmarks(animated: false)
        // Pick up bookmarks added on another device or in the desktop app.
        Task { [store] in await store.refreshBookmarksFromDisk() }
    }

    // MARK: - Data

    /// Re-reads the active Space and its bookmarks from the store.
    func reloadBookmarks(animated: Bool) {
        let workspace = store.activeWorkspace()
        spacePath = workspace
        if let workspace {
            let normalized = BookmarkManager.normalizePath(workspace)
            space = store.spaces().first { BookmarkManager.normalizePath($0.path) == normalized }
            allBookmarks = store.bookmarks()
        } else {
            space = nil
            allBookmarks = []
        }
        bookmarksByPath = Dictionary(
            allBookmarks.map { ($0.path, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        applySnapshot(animated: animated)
    }

    private var trimmedFilterQuery: String {
        filterQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var visibleBookmarks: [BookmarkDto] {
        let query = trimmedFilterQuery.lowercased()
        return allBookmarks.filter { bookmark in
            guard FileTypeFilter.matches(bookmark.kind, selection: fileTypes) else { return false }
            // Desktop filters on the Space-relative path, so folder names match too.
            return query.isEmpty || bookmark.path.lowercased().contains(query)
        }
    }

    private func applySnapshot(animated: Bool) {
        guard isViewLoaded else { return }
        let visible = visibleBookmarks
        let ids = visible.map(\.path)

        var snapshot = NSDiffableDataSourceSnapshot<Int, String>()
        if !ids.isEmpty {
            snapshot.appendSections([0])
            snapshot.appendItems(ids, toSection: 0)
            // Rows keep their identity (the path) while `exists` or the date can change.
            let previous = Set(dataSource.snapshot().itemIdentifiers)
            snapshot.reconfigureItems(ids.filter { previous.contains($0) })
        }
        dataSource.apply(snapshot, animatingDifferences: animated && view.window != nil)

        if let header = collectionView.visibleSupplementaryViews(ofKind: Self.headerElementKind).first as? UICollectionViewListCell {
            configureHeader(header)
        }
        updateSearchAvailability()
        updateRightBarButtonItems()
        updateEmptyState(hasVisibleRows: !ids.isEmpty)
    }

    private func updateSearchAvailability() {
        if allBookmarks.isEmpty && !searchController.isActive && filterQuery.isEmpty {
            navigationItem.searchController = nil
        } else if navigationItem.searchController == nil {
            navigationItem.searchController = searchController
            navigationItem.hidesSearchBarWhenScrolling = false
        }
    }

    private func makeFileTypesMenu() -> UIMenu {
        FileTypeFilter.makeMenu(
            selection: fileTypes,
            onToggle: { [weak self] type in self?.toggleFileType(type) },
            onShowAll: { [weak self] in self?.showAllFileTypes() }
        )
    }

    /// Updates the trailing bar buttons: the file-type filter (once there is
    /// something to filter, or a filter to undo), filled while a file type is
    /// selected, with the tabs button beside it, matching Files. Leaves the bar
    /// items untouched when unchanged so an open filter menu is not torn down.
    private func updateRightBarButtonItems() {
        let active = !fileTypes.isEmpty
        fileTypesButton.setActive(active)
        let shouldShowFilter = !allBookmarks.isEmpty || active
        var items: [UIBarButtonItem] = []
        if shouldShowFilter {
            items.append(fileTypesButton.barButtonItem)
        }
        if let tabsButton {
            items.append(tabsButton)
        }
        let current = navigationItem.rightBarButtonItems ?? []
        let changed = current.count != items.count || zip(current, items).contains { $0 !== $1 }
        if changed {
            navigationItem.rightBarButtonItems = items.isEmpty ? nil : items
        }
    }

    func toggleFileType(_ type: FileTypeFilter) {
        if fileTypes.contains(type) {
            fileTypes.remove(type)
        } else {
            fileTypes.insert(type)
        }
        applySnapshot(animated: true)
        fileTypesButton.refreshVisibleMenu()
    }

    private func showAllFileTypes() {
        guard !fileTypes.isEmpty else { return }
        fileTypes.removeAll()
        applySnapshot(animated: true)
        fileTypesButton.refreshVisibleMenu()
    }

    private func updateEmptyState(hasVisibleRows: Bool) {
        guard !hasVisibleRows else {
            contentUnavailableConfiguration = nil
            return
        }
        var configuration = UIContentUnavailableConfiguration.empty()
        if spacePath == nil {
            configuration.image = UIImage(systemName: "bookmark")
            configuration.text = "No Space Open"
            configuration.secondaryText = "Open a Space to bookmark its files."
        } else if allBookmarks.isEmpty {
            configuration.image = UIImage(systemName: "bookmark")
            configuration.text = "No Bookmarks"
            configuration.secondaryText = "Touch and hold a file in Files and choose Bookmark."
        } else {
            configuration.image = UIImage(systemName: "magnifyingglass")
            configuration.text = "No Matching Bookmarks"
            if !fileTypes.isEmpty {
                configuration.secondaryText = "No \(FileTypeFilter.listDescription(fileTypes)) bookmarks"
                    + (trimmedFilterQuery.isEmpty ? "." : " match “\(trimmedFilterQuery)”.")
            }
            var button = UIButton.Configuration.gray()
            button.title = "Clear Filter"
            button.cornerStyle = .capsule
            configuration.button = button
            configuration.buttonProperties.primaryAction = UIAction { [weak self] _ in
                self?.clearFilter()
            }
        }
        contentUnavailableConfiguration = configuration
    }

    /// Clears both the text filter and the file types.
    private func clearFilter() {
        searchController.searchBar.text = ""
        filterQuery = ""
        fileTypes.removeAll()
        applySnapshot(animated: true)
    }

    // MARK: - Setup

    private func configureCollectionView() {
        var listConfig = UICollectionLayoutListConfiguration(appearance: .insetGrouped)
        listConfig.headerMode = .supplementary
        listConfig.trailingSwipeActionsConfigurationProvider = { [weak self] indexPath in
            self?.makeSwipeActions(at: indexPath)
        }
        let layout = UICollectionViewCompositionalLayout.list(using: listConfig)

        collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        collectionView.backgroundColor = .systemGroupedBackground
        collectionView.alwaysBounceVertical = true
        collectionView.keyboardDismissMode = .onDrag
        collectionView.delegate = self
        view.addSubview(collectionView)

        NSLayoutConstraint.activate([
            collectionView.topAnchor.constraint(equalTo: view.topAnchor),
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        let cellRegistration = UICollectionView.CellRegistration<UICollectionViewListCell, String> { [weak self] cell, _, path in
            guard let self, let bookmark = self.bookmarksByPath[path] else { return }
            Self.configure(cell, with: bookmark, filter: self.trimmedFilterQuery)
        }
        let headerRegistration = UICollectionView.SupplementaryRegistration<UICollectionViewListCell>(
            elementKind: Self.headerElementKind
        ) { [weak self] header, _, _ in
            self?.configureHeader(header)
        }

        dataSource = UICollectionViewDiffableDataSource<Int, String>(
            collectionView: collectionView
        ) { collectionView, indexPath, path in
            collectionView.dequeueConfiguredReusableCell(using: cellRegistration, for: indexPath, item: path)
        }
        dataSource.supplementaryViewProvider = { collectionView, _, indexPath in
            collectionView.dequeueConfiguredReusableSupplementary(using: headerRegistration, for: indexPath)
        }
    }

    /// Names the Space the bookmarks belong to, since they follow the active Space.
    private func configureHeader(_ header: UICollectionViewListCell) {
        var content = UIListContentConfiguration.groupedHeader()
        content.text = space?.name ?? spacePath.map { URL(fileURLWithPath: $0).lastPathComponent }
        header.contentConfiguration = content
    }

    /// Highlights `filter` in the name and folder the same way Search highlights
    /// its matches (the filter matches the Space-relative path, so folders count).
    static func configure(_ cell: UICollectionViewListCell, with bookmark: BookmarkDto, filter: String) {
        var content = bookmark.relativeDir.isEmpty ? cell.defaultContentConfiguration() : .subtitleCell()
        let missing = !bookmark.exists
        content.attributedText = FileDisplayFormatting.attributedHighlightedFileName(
            baseName: bookmark.baseName,
            visibleExtension: bookmark.visibleExtension,
            baseMatches: matchRanges(of: filter, in: bookmark.baseName),
            extensionMatches: matchRanges(of: filter, in: bookmark.visibleExtension),
            font: content.textProperties.font,
            textColor: missing ? .secondaryLabel : .label
        )
        content.textProperties.numberOfLines = 1
        if !bookmark.relativeDir.isEmpty {
            content.secondaryAttributedText = FileDisplayFormatting.attributedHighlightedFileName(
                baseName: bookmark.relativeDir,
                visibleExtension: "",
                baseMatches: matchRanges(of: filter, in: bookmark.relativeDir),
                extensionMatches: [],
                font: content.secondaryTextProperties.font,
                textColor: .secondaryLabel
            )
            content.secondaryTextProperties.numberOfLines = 1
            content.secondaryTextProperties.lineBreakMode = .byTruncatingHead
        }

        let symbolConfig = UIImage.SymbolConfiguration(pointSize: 16, weight: .regular)
        content.image = UIImage(
            systemName: FileDisplayFormatting.symbolName(for: bookmark.kind),
            withConfiguration: symbolConfig
        )
        content.imageProperties.tintColor = FileDisplayFormatting.symbolTintColor(for: bookmark.kind)
        content.imageProperties.reservedLayoutSize = CGSize(width: 24, height: 24)
        cell.contentConfiguration = content
        cell.contentView.alpha = missing ? 0.5 : 1

        let trailingText = missing ? "Missing" : BookmarkDateFormatting.shortDate(bookmark.bookmarkedAt)
        cell.accessories = trailingText.isEmpty ? [] : [
            .label(text: trailingText, options: .init(isHidden: false, reservedLayoutWidth: .actual, tintColor: .secondaryLabel, font: .preferredFont(forTextStyle: .footnote), adjustsFontForContentSizeCategory: true)),
        ]

        let name = bookmark.baseName + bookmark.visibleExtension
        if missing {
            cell.accessibilityLabel = "\(name), missing"
        } else {
            let date = BookmarkDateFormatting.longDate(bookmark.bookmarkedAt)
            cell.accessibilityLabel = date.isEmpty ? name : "\(name), bookmarked \(date)"
        }
        cell.accessibilityValue = bookmark.relativeDir.isEmpty ? nil : bookmark.relativeDir
    }

    private func registerObservers() {
        let names: [Notification.Name] = [
            NotesStore.bookmarksDidChangeNotification,
            NotesStore.spacesDidChangeNotification,
            NotesStore.workspaceDidChangeNotification,
            // A bookmarked file deleted or restored outside the app flips `exists`.
            NotesStore.externalDirectoryChangeNotification,
        ]
        for name in names {
            let token = store.notificationCenter.addObserver(
                forName: name,
                object: store,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.reloadBookmarks(animated: true)
                }
            }
            observers.append(token)
        }
    }

    // MARK: - Actions

    private func bookmark(at indexPath: IndexPath) -> BookmarkDto? {
        dataSource.itemIdentifier(for: indexPath).flatMap { bookmarksByPath[$0] }
    }

    /// Opens a bookmark in this tab, or offers to remove it if the file is gone.
    func open(_ bookmark: BookmarkDto) {
        guard spacePath != nil else { return }
        guard bookmark.exists else {
            presentMissingAlert(for: bookmark)
            return
        }
        searchController.searchBar.resignFirstResponder()
        documentNavigator.open(Self.fileEntry(for: bookmark), inSpacePath: spacePath)
    }

    private func reveal(_ bookmark: BookmarkDto) {
        guard let spacePath else { return }
        searchController.searchBar.resignFirstResponder()
        delegate?.bookmarksViewController(self, didRequestRevealFileAt: bookmark.absolutePath, inSpacePath: spacePath)
    }

    func remove(_ bookmark: BookmarkDto) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await self.store.setBookmarked(false, path: bookmark.absolutePath)
            } catch {
                self.presentAlert(title: "Could Not Update Bookmarks", message: error.localizedDescription)
            }
        }
    }

    private func presentMissingAlert(for bookmark: BookmarkDto) {
        let alert = UIAlertController(
            title: "Could Not Open Bookmark",
            message: "“\(bookmark.path)” no longer exists.",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "Remove Bookmark", style: .destructive) { [weak self] _ in
            self?.remove(bookmark)
        })
        alert.addAction(UIAlertAction(title: "OK", style: .cancel))
        present(alert, animated: true)
    }

    private func presentAlert(title: String, message: String) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }

    private func makeSwipeActions(at indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        guard let bookmark = bookmark(at: indexPath) else { return nil }
        let remove = UIContextualAction(style: .destructive, title: "Remove") { [weak self] _, _, completion in
            self?.remove(bookmark)
            completion(true)
        }
        remove.image = UIImage(systemName: "bookmark.slash")
        return UISwipeActionsConfiguration(actions: [remove])
    }

    private func makeContextMenu(for bookmark: BookmarkDto) -> UIMenu {
        let missingAttributes: UIMenuElement.Attributes = bookmark.exists ? [] : .disabled
        let open = UIAction(
            title: "Open",
            image: UIImage(systemName: FileDisplayFormatting.symbolName(for: bookmark.kind)),
            attributes: missingAttributes
        ) { [weak self] _ in
            self?.open(bookmark)
        }
        let reveal = UIAction(
            title: "Show in Files",
            image: UIImage(systemName: "folder"),
            attributes: missingAttributes
        ) { [weak self] _ in
            self?.reveal(bookmark)
        }
        let revealInFilesApp = FilesAppRevealer.makeAction(
            forPath: bookmark.absolutePath,
            attributes: missingAttributes
        )
        let copyPath = UIAction(title: "Copy Path", image: UIImage(systemName: "doc.on.doc")) { _ in
            UIPasteboard.general.string = bookmark.absolutePath
        }
        let remove = UIAction(
            title: "Remove Bookmark",
            image: UIImage(systemName: "bookmark.slash"),
            attributes: .destructive
        ) { [weak self] _ in
            self?.remove(bookmark)
        }
        var openActions: [UIMenuElement] = [open]
        if bookmark.exists, store.canOpenInTab(path: bookmark.absolutePath) {
            openActions.append(UIAction(
                title: "Open in New Tab",
                image: UIImage(systemName: "plus.square.on.square")
            ) { [weak self] _ in
                guard let self, let spacePath = self.spacePath else { return }
                self.delegate?.bookmarksViewController(
                    self,
                    didRequestOpenInNewTab: Self.fileEntry(for: bookmark),
                    inSpacePath: spacePath
                )
            })
        }
        return UIMenu(children: [
            UIMenu(options: .displayInline, children: openActions),
            UIMenu(options: .displayInline, children: [reveal, revealInFilesApp, copyPath]),
            UIMenu(options: .displayInline, children: [remove]),
        ])
    }

    /// Case-insensitive, non-overlapping UTF-16 ranges of `query` in `text`.
    static func matchRanges(of query: String, in text: String) -> [TextRangeDto] {
        guard !query.isEmpty, !text.isEmpty else { return [] }
        let haystack = text as NSString
        var ranges: [TextRangeDto] = []
        var searchRange = NSRange(location: 0, length: haystack.length)
        while searchRange.length > 0 {
            let found = haystack.range(of: query, options: [.caseInsensitive], range: searchRange)
            guard found.location != NSNotFound, found.length > 0 else { break }
            ranges.append(TextRangeDto(start: UInt32(found.location), end: UInt32(NSMaxRange(found))))
            let next = NSMaxRange(found)
            searchRange = NSRange(location: next, length: haystack.length - next)
        }
        return ranges
    }

    private static func fileEntry(for bookmark: BookmarkDto) -> FileEntryDto {
        FileEntryDto(
            name: bookmark.name,
            baseName: bookmark.baseName,
            visibleExtension: bookmark.visibleExtension,
            path: bookmark.absolutePath,
            fileUrl: URL(fileURLWithPath: bookmark.absolutePath).absoluteString,
            isDir: false,
            kind: bookmark.kind
        )
    }

    // MARK: - Testing

    var visibleBookmarkPathsForTesting: [String] {
        dataSource.snapshot().itemIdentifiers
    }

    func setFilterForTesting(_ query: String) {
        filterQuery = query
        applySnapshot(animated: false)
    }

    var emptyStateTextForTesting: String? {
        (contentUnavailableConfiguration as? UIContentUnavailableConfiguration)?.text
    }

    var emptyStateForTesting: UIContentUnavailableConfiguration? {
        contentUnavailableConfiguration as? UIContentUnavailableConfiguration
    }

    var fileTypesMenuForTesting: UIMenu {
        fileTypesButton.currentMenuForTesting
    }

    var fileTypesBarButtonForTesting: UIBarButtonItem {
        fileTypesButton.barButtonItem
    }

    var fileTypesButtonIsActiveForTesting: Bool {
        fileTypesButton.isActive
    }

    func contextMenuForTesting(path: String) -> UIMenu? {
        bookmarksByPath[path].map(makeContextMenu(for:))
    }
}

// MARK: - UICollectionViewDelegate

extension BookmarksViewController: UICollectionViewDelegate {
    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: true)
        guard let bookmark = bookmark(at: indexPath) else { return }
        open(bookmark)
    }

    func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
        point: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard let indexPath = indexPaths.first, let bookmark = bookmark(at: indexPath) else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            self?.makeContextMenu(for: bookmark)
        }
    }
}

// MARK: - UISearchResultsUpdating

extension BookmarksViewController: UISearchResultsUpdating {
    func updateSearchResults(for searchController: UISearchController) {
        let query = searchController.searchBar.text ?? ""
        guard query != filterQuery else { return }
        filterQuery = query
        applySnapshot(animated: true)
    }
}

// MARK: - Date Formatting

/// Bookmark dates as desktop shows them: the time for today, "Dec 5" this year,
/// "Dec 5, 2025" otherwise. `bookmarkedAt` is an RFC 3339 UTC timestamp.
enum BookmarkDateFormatting {
    private static let parser: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    static func date(from timestamp: String) -> Date? {
        parser.date(from: timestamp)
    }

    static func shortDate(_ timestamp: String, now: Date = Date(), calendar: Calendar = .current) -> String {
        guard let date = date(from: timestamp) else { return "" }
        if calendar.isDate(date, inSameDayAs: now) {
            return date.formatted(date: .omitted, time: .shortened)
        }
        if calendar.component(.year, from: date) == calendar.component(.year, from: now) {
            return date.formatted(.dateTime.month(.abbreviated).day())
        }
        return date.formatted(.dateTime.month(.abbreviated).day().year())
    }

    static func longDate(_ timestamp: String) -> String {
        guard let date = date(from: timestamp) else { return "" }
        return date.formatted(date: .long, time: .shortened)
    }
}

// MARK: - Bookmark Menu Action

/// The "Bookmark" / "Remove Bookmark" item (desktop's labels) shared by every file
/// menu: Files, Search results, and the open note's menu.
@MainActor
enum BookmarkMenuAction {
    /// Returns nil for folders and for files outside every Space, which can't be bookmarked.
    static func make(store: NotesStore, path: String, isDirectory: Bool = false, presenter: UIViewController) -> UIAction? {
        guard !isDirectory, store.canBookmark(path: path) else { return nil }
        let isBookmarked = store.isBookmarked(path: path)
        return UIAction(
            title: isBookmarked ? "Remove Bookmark" : "Bookmark",
            image: UIImage(systemName: isBookmarked ? "bookmark.slash" : "bookmark")
        ) { [weak presenter] _ in
            Task { @MainActor in
                do {
                    try await store.setBookmarked(!isBookmarked, path: path)
                } catch {
                    let alert = UIAlertController(
                        title: "Could Not Update Bookmarks",
                        message: error.localizedDescription,
                        preferredStyle: .alert
                    )
                    alert.addAction(UIAlertAction(title: "OK", style: .default))
                    presenter?.present(alert, animated: true)
                }
            }
        }
    }
}
