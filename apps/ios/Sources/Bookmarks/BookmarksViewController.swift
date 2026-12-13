import UIKit

protocol BookmarksViewControllerDelegate: AnyObject {
    /// A note is about to open in this tab; the Files tab closes its editor for it.
    func bookmarksViewController(_ controller: BookmarksViewController, willOpenNoteAt path: String)
    func bookmarksViewController(
        _ controller: BookmarksViewController,
        didRequestRevealFileAt path: String,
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
/// stack, so Back returns to Bookmarks.
final class BookmarksViewController: UIViewController {
    weak var delegate: BookmarksViewControllerDelegate?

    private let store: NotesStore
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

    private var visibleBookmarks: [BookmarkDto] {
        let query = filterQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return allBookmarks }
        // Desktop filters on the Space-relative path, so folder names match too.
        return allBookmarks.filter { $0.path.lowercased().contains(query) }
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

    private func clearFilter() {
        searchController.searchBar.text = ""
        filterQuery = ""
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
            Self.configure(cell, with: bookmark)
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

    private static func configure(_ cell: UICollectionViewListCell, with bookmark: BookmarkDto) {
        var content = bookmark.relativeDir.isEmpty ? cell.defaultContentConfiguration() : .subtitleCell()
        let missing = !bookmark.exists
        content.attributedText = FileDisplayFormatting.attributedFileName(
            baseName: bookmark.baseName,
            visibleExtension: bookmark.visibleExtension,
            textColor: missing ? .secondaryLabel : .label
        )
        content.textProperties.numberOfLines = 1
        if !bookmark.relativeDir.isEmpty {
            content.secondaryText = bookmark.relativeDir
            content.secondaryTextProperties.color = .secondaryLabel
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
        pushDocument(for: Self.fileEntry(for: bookmark))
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
        return UIMenu(children: [
            UIMenu(options: .displayInline, children: [open]),
            UIMenu(options: .displayInline, children: [reveal, copyPath]),
            UIMenu(options: .displayInline, children: [remove]),
        ])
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

    // MARK: - Documents

    /// Pushes the document onto this tab's stack: the editor for notes, the media
    /// viewer for images and video, and the file details for anything else.
    private func pushDocument(for entry: FileEntryDto) {
        guard let navigationController else { return }
        let controller: UIViewController
        switch entry.kind {
        case .markdown:
            if let existing = editorInStack(forPath: entry.path) {
                navigationController.popToViewController(existing, animated: true)
                return
            }
            controller = makeNoteEditor(path: entry.path)
        case .image, .video:
            controller = MediaViewerViewController(store: store, entry: entry)
        default:
            guard let space else { return }
            let detail = DocumentDetailViewController(store: store)
            detail.showFile(entry, inSpace: space)
            controller = detail
        }
        navigationController.pushViewController(controller, animated: true)
    }

    private func makeNoteEditor(path: String) -> NoteEditorViewController {
        delegate?.bookmarksViewController(self, willOpenNoteAt: path)
        let editor = NoteEditorViewController(store: store, notePath: path, spaceRootPath: spacePath)
        editor.delegate = self
        return editor
    }

    private func editorInStack(forPath path: String) -> NoteEditorViewController? {
        let target = BookmarkManager.normalizePath(path)
        return navigationController?.viewControllers.lazy
            .compactMap { $0 as? NoteEditorViewController }
            .first { BookmarkManager.normalizePath($0.notePath) == target }
    }

    /// Closes this tab's editor for `path`, and anything opened from it, because the
    /// Files tab is about to open the note. Two sessions never edit one file.
    func releaseNote(atPath path: String) {
        guard let navigationController,
              let editor = editorInStack(forPath: path),
              let index = navigationController.viewControllers.firstIndex(of: editor),
              index > 0
        else {
            return
        }
        navigationController.popToViewController(navigationController.viewControllers[index - 1], animated: false)
    }

    private func postDirectoryChange(forFileAt path: String) {
        store.notificationCenter.post(
            name: NotesStore.externalDirectoryChangeNotification,
            object: store,
            userInfo: [
                NotesStore.changedDirectoryPathKey: URL(fileURLWithPath: path).deletingLastPathComponent().path,
            ]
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

    func contextMenuForTesting(path: String) -> UIMenu? {
        bookmarksByPath[path].map(makeContextMenu(for:))
    }
}

// MARK: - NoteEditorDelegate

extension BookmarksViewController: NoteEditorDelegate {
    func noteEditor(_ controller: NoteEditorViewController, didRequestOpenLinkedNoteAt path: String) {
        let entry = FileEntryDto(
            name: URL(fileURLWithPath: path).lastPathComponent,
            baseName: "",
            visibleExtension: "",
            path: path,
            fileUrl: URL(fileURLWithPath: path).absoluteString,
            isDir: false,
            kind: .markdown
        )
        pushDocument(for: entry)
    }

    func noteEditor(_ controller: NoteEditorViewController, didRenameTo path: String) {
        // Reopen the note at its new path in the same place in the stack.
        guard let navigationController,
              let index = navigationController.viewControllers.firstIndex(of: controller)
        else {
            return
        }
        var stack = navigationController.viewControllers
        stack[index] = makeNoteEditor(path: path)
        navigationController.setViewControllers(stack, animated: false)
        postDirectoryChange(forFileAt: path)
    }

    func noteEditor(_ controller: NoteEditorViewController, didSaveAsNewPath path: String) {
        postDirectoryChange(forFileAt: path)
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
