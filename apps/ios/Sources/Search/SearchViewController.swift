import UIKit

@MainActor
protocol SearchViewControllerDelegate: AnyObject {
    func searchViewControllerActiveDocumentPath(_ controller: SearchViewController) -> String?
    func searchViewController(
        _ controller: SearchViewController,
        didSelectFolderAt path: String,
        inSpacePath spacePath: String
    )
    func searchViewController(
        _ controller: SearchViewController,
        didSelectFile entry: FileEntryDto,
        inSpacePath spacePath: String,
        highlightRange: NSRange?
    )
    func searchViewController(
        _ controller: SearchViewController,
        didRequestRevealFileAt path: String,
        inSpacePath spacePath: String
    )
}

/// Root of the Search tab. A segmented switcher picks the scope, matching the
/// desktop's two search panels:
/// - Global: files, folders, and full-text note/canvas contents across all
///   Spaces, with the currently open Space featured prominently at the top and
///   clear visual separation between Spaces.
/// - Document: the note or canvas open in Files (desktop "Document Search").
///
/// The search field sits under the large title, always visible, with a placeholder
/// that follows the scope.
final class SearchViewController: UIViewController {
    enum Scope: Int, CaseIterable {
        case global
        case document

        var title: String {
            switch self {
            case .global: "Global"
            case .document: "Document"
            }
        }
    }

    private struct SpaceSectionID: Hashable {
        let spacePath: String
        let isOpenSpace: Bool
    }

    private enum SearchSection: Hashable {
        case openSpaceEmptyNotice
        case space(SpaceSectionID)
    }

    private enum SearchRow: Hashable {
        case openSpaceEmptyNotice(spaceName: String)
        case pathItem(spacePath: String, item: PathSearchMatchDto)
        case fileGroup(spacePath: String, group: FileSearchGroupDto)
        case contentMatch(
            spacePath: String,
            groupKey: String,
            filePath: String?,
            fileName: String,
            baseName: String,
            visibleExtension: String,
            kind: String,
            match: GlobalSearchLineMatchDto,
            matchIndex: Int,
            isOpenSpace: Bool
        )
    }

    weak var delegate: SearchViewControllerDelegate?

    private let store: NotesStore
    private(set) var scope: Scope = .global

    private var searchQuery: String = ""
    private var caseSensitive = false
    private var wholeWord = false
    private var useRegex = false
    private var currentSpaceOnly = false

    private var latestResponse: MultiSpaceSearchResponseDto?
    private var spaceResultsByPath: [String: SpaceSearchResultDto] = [:]
    private var collapsedSpacePaths: Set<String> = []
    private var collapsedFileKeys: Set<String> = []
    private var isSearching = false
    private var lastObservedActiveWorkspace: String?

    private var searchGeneration: UInt64 = 0
    private var searchTask: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []

    private lazy var scopeControl: UISegmentedControl = {
        let control = UISegmentedControl(items: Scope.allCases.map(\.title))
        control.selectedSegmentIndex = scope.rawValue
        control.accessibilityLabel = "Search Scope"
        control.addAction(UIAction { [weak self] action in
            guard let control = action.sender as? UISegmentedControl,
                  let scope = Scope(rawValue: control.selectedSegmentIndex)
            else { return }
            self?.setScope(scope)
        }, for: .valueChanged)
        return control
    }()

    private lazy var searchController: UISearchController = {
        let controller = UISearchController(searchResultsController: nil)
        controller.obscuresBackgroundDuringPresentation = false
        controller.hidesNavigationBarDuringPresentation = false
        controller.searchResultsUpdater = self

        let searchBar = controller.searchBar
        searchBar.delegate = self
        searchBar.searchBarStyle = .minimal
        searchBar.placeholder = currentSearchPlaceholder()
        searchBar.autocapitalizationType = .none
        searchBar.autocorrectionType = .no
        searchBar.spellCheckingType = .no
        searchBar.returnKeyType = .search
        searchBar.accessibilityLabel = "Search"
        return controller
    }()

    private let optionsBarButton = UIBarButtonItem()

    // Top controls stack (scope switcher + collapsible summary/filter chips strip)
    private let headerStack = UIStackView()
    private let statusContainer = UIStackView()
    private let summaryRow = UIStackView()
    private let activityIndicator = UIActivityIndicatorView(style: .medium)
    private let summaryLabel = UILabel()
    private let chipsScrollView = UIScrollView()
    private let chipsStack = UIStackView()

    private var collectionView: UICollectionView!
    private var dataSource: UICollectionViewDiffableDataSource<SearchSection, SearchRow>!
    private let emptyStateView = UIContentUnavailableView(configuration: .empty())

    init(store: NotesStore) {
        self.store = store
        super.init(nibName: nil, bundle: nil)
        title = "Search"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    deinit {
        searchTask?.cancel()
        for observer in observers {
            store.notificationCenter.removeObserver(observer)
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        navigationItem.largeTitleDisplayMode = .always

        configureSearchField()
        configureOptionsBarButton()
        configureHeaderControls()
        configureCollectionView()
        configureEmptyStateView()
        registerObservers()

        lastObservedActiveWorkspace = store.activeWorkspace().map(BookmarkManager.normalizePath)
        refreshChromeAndEmptyState()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        let currentActive = store.activeWorkspace().map(BookmarkManager.normalizePath)
        let workspaceChanged = currentActive != lastObservedActiveWorkspace
        lastObservedActiveWorkspace = currentActive

        updateOptionsBarButton()
        searchController.searchBar.placeholder = currentSearchPlaceholder()

        if scope == .global {
            if !searchQuery.isEmpty && workspaceChanged {
                scheduleSearch(debounced: false)
            } else if searchQuery.isEmpty {
                updateEmptyState()
            }
        }
    }

    // MARK: - Public API & Testing Hooks

    func setScope(_ scope: Scope) {
        guard scope != self.scope else { return }
        self.scope = scope
        if scopeControl.selectedSegmentIndex != scope.rawValue {
            scopeControl.selectedSegmentIndex = scope.rawValue
        }
        searchController.searchBar.placeholder = currentSearchPlaceholder()
        updateOptionsBarButton()

        if scope == .global {
            if !searchQuery.isEmpty {
                scheduleSearch(debounced: false)
            } else {
                applySnapshot(for: nil, animated: false)
                refreshChromeAndEmptyState()
            }
        } else {
            searchTask?.cancel()
            store.cancelGlobalSearch()
            isSearching = false
            applySnapshot(for: nil, animated: false)
            refreshChromeAndEmptyState()
        }
    }

    /// Testing hook to run a query immediately without waiting for the typing debounce.
    func runGlobalSearchForTesting(
        query: String,
        caseSensitive: Bool = false,
        wholeWord: Bool = false,
        useRegex: Bool = false,
        currentSpaceOnly: Bool = false
    ) async -> MultiSpaceSearchResponseDto {
        self.scope = .global
        self.searchQuery = query
        self.caseSensitive = caseSensitive
        self.wholeWord = wholeWord
        self.useRegex = useRegex
        self.currentSpaceOnly = currentSpaceOnly

        let response = await store.searchAllSpaces(
            query: query,
            options: currentSearchOptions(),
            activeFile: delegate?.searchViewControllerActiveDocumentPath(self),
            currentSpaceOnly: currentSpaceOnly
        )
        if isViewLoaded {
            applySearchResponse(response, animated: false)
        } else {
            latestResponse = response
        }
        return response
    }

    var currentResponseForTesting: MultiSpaceSearchResponseDto? {
        latestResponse
    }

    // MARK: - Configuration

    /// Pins the search field under the large title. On iOS 26+ the search tab
    /// would otherwise move it into the floating tab bar, away from the scope
    /// switcher it belongs with.
    private func configureSearchField() {
        navigationItem.searchController = searchController
        navigationItem.preferredSearchBarPlacement = .stacked
        navigationItem.hidesSearchBarWhenScrolling = false
        if #available(iOS 26.0, *) {
            navigationItem.searchBarPlacementAllowsToolbarIntegration = false
            navigationItem.searchBarPlacementAllowsExternalIntegration = false
        }
        definesPresentationContext = true
    }

    private func configureOptionsBarButton() {
        optionsBarButton.accessibilityLabel = "Search Options"
        navigationItem.rightBarButtonItem = optionsBarButton
        updateOptionsBarButton()
    }

    private func updateOptionsBarButton() {
        let isGlobal = scope == .global
        navigationItem.rightBarButtonItem = isGlobal ? optionsBarButton : nil
        guard isGlobal else { return }

        let active = hasActiveFilters
        let symbolName = active
            ? "line.3.horizontal.decrease.circle.fill"
            : "line.3.horizontal.decrease.circle"
        optionsBarButton.image = UIImage(systemName: symbolName)
        optionsBarButton.tintColor = active ? .tintColor : nil
        optionsBarButton.menu = makeOptionsMenu()
    }

    private func makeOptionsMenu() -> UIMenu {
        let matchOptionsMenu = UIMenu(
            title: "Match Options",
            options: .displayInline,
            children: [
                UIAction(
                    title: "Case Sensitive",
                    image: UIImage(systemName: "textformat"),
                    state: caseSensitive ? .on : .off
                ) { [weak self] _ in
                    self?.toggleOption(\.caseSensitive)
                },
                UIAction(
                    title: "Whole Word",
                    image: UIImage(systemName: "textformat.abc"),
                    state: wholeWord ? .on : .off
                ) { [weak self] _ in
                    self?.toggleOption(\.wholeWord)
                },
                UIAction(
                    title: "Regular Expression",
                    image: UIImage(systemName: "asterisk"),
                    state: useRegex ? .on : .off
                ) { [weak self] _ in
                    self?.toggleOption(\.useRegex)
                },
            ]
        )

        let openSpaceName = currentOpenSpaceName()
        let currentSpaceSubtitle = openSpaceName.map { "Only \($0)" }
        let spacesMenu = UIMenu(
            title: "Spaces",
            options: .displayInline,
            children: [
                UIAction(
                    title: "All Spaces",
                    image: UIImage(systemName: "square.stack"),
                    state: currentSpaceOnly ? .off : .on
                ) { [weak self] _ in
                    self?.setCurrentSpaceOnly(false)
                },
                UIAction(
                    title: "Current Space Only",
                    subtitle: currentSpaceSubtitle,
                    image: UIImage(systemName: "folder"),
                    state: currentSpaceOnly ? .on : .off
                ) { [weak self] _ in
                    self?.setCurrentSpaceOnly(true)
                },
            ]
        )

        var children: [UIMenuElement] = [matchOptionsMenu, spacesMenu]

        if let response = latestResponse, !response.spaces.isEmpty {
            let hasContentGroups = response.spaces.contains { !$0.contentGroups.isEmpty }
            if hasContentGroups {
                let allCollapsed = areAllFileGroupsCollapsed(in: response)
                let foldAction = UIAction(
                    title: allCollapsed ? "Expand All Files" : "Collapse All Files",
                    image: UIImage(systemName: allCollapsed ? "chevron.down.circle" : "chevron.right.circle")
                ) { [weak self] _ in
                    self?.toggleCollapseAllFiles()
                }
                children.append(UIMenu(options: .displayInline, children: [foldAction]))
            }
        }

        return UIMenu(children: children)
    }

    private func configureHeaderControls() {
        headerStack.translatesAutoresizingMaskIntoConstraints = false
        headerStack.axis = .vertical
        headerStack.spacing = 8
        headerStack.setContentHuggingPriority(.required, for: .vertical)
        headerStack.setContentCompressionResistancePriority(.required, for: .vertical)
        view.addSubview(headerStack)

        scopeControl.setContentHuggingPriority(.required, for: .vertical)
        headerStack.addArrangedSubview(scopeControl)

        statusContainer.axis = .vertical
        statusContainer.spacing = 6
        statusContainer.isHidden = true
        statusContainer.setContentHuggingPriority(.required, for: .vertical)
        statusContainer.setContentCompressionResistancePriority(.required, for: .vertical)
        headerStack.addArrangedSubview(statusContainer)

        summaryRow.axis = .horizontal
        summaryRow.alignment = .center
        summaryRow.spacing = 6
        summaryRow.setContentHuggingPriority(.required, for: .vertical)
        summaryRow.setContentCompressionResistancePriority(.required, for: .vertical)

        activityIndicator.hidesWhenStopped = true
        activityIndicator.transform = CGAffineTransform(scaleX: 0.78, y: 0.78)
        activityIndicator.setContentHuggingPriority(.required, for: .horizontal)
        activityIndicator.setContentHuggingPriority(.required, for: .vertical)

        summaryLabel.font = .preferredFont(forTextStyle: .footnote)
        summaryLabel.adjustsFontForContentSizeCategory = true
        summaryLabel.textColor = .secondaryLabel
        summaryLabel.numberOfLines = 1
        summaryLabel.lineBreakMode = .byTruncatingTail
        summaryLabel.setContentHuggingPriority(.required, for: .vertical)
        summaryLabel.setContentCompressionResistancePriority(.required, for: .vertical)

        summaryRow.addArrangedSubview(activityIndicator)
        summaryRow.addArrangedSubview(summaryLabel)
        statusContainer.addArrangedSubview(summaryRow)

        chipsScrollView.translatesAutoresizingMaskIntoConstraints = false
        chipsScrollView.showsHorizontalScrollIndicator = false
        chipsScrollView.alwaysBounceHorizontal = false
        chipsScrollView.isHidden = true
        chipsScrollView.setContentHuggingPriority(.required, for: .vertical)

        chipsStack.translatesAutoresizingMaskIntoConstraints = false
        chipsStack.axis = .horizontal
        chipsStack.alignment = .center
        chipsStack.spacing = 6
        chipsStack.setContentHuggingPriority(.required, for: .vertical)
        chipsScrollView.addSubview(chipsStack)

        let chipsMinHeight = chipsScrollView.heightAnchor.constraint(equalToConstant: 28)
        chipsMinHeight.priority = .defaultHigh

        NSLayoutConstraint.activate([
            chipsStack.topAnchor.constraint(equalTo: chipsScrollView.contentLayoutGuide.topAnchor),
            chipsStack.leadingAnchor.constraint(equalTo: chipsScrollView.contentLayoutGuide.leadingAnchor),
            chipsStack.trailingAnchor.constraint(equalTo: chipsScrollView.contentLayoutGuide.trailingAnchor),
            chipsStack.bottomAnchor.constraint(equalTo: chipsScrollView.contentLayoutGuide.bottomAnchor),
            chipsStack.heightAnchor.constraint(equalTo: chipsScrollView.frameLayoutGuide.heightAnchor),
            chipsMinHeight,
        ])
        statusContainer.addArrangedSubview(chipsScrollView)

        let guide = view.layoutMarginsGuide
        NSLayoutConstraint.activate([
            headerStack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            headerStack.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
            headerStack.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
        ])
    }

    private func configureCollectionView() {
        let layout = UICollectionViewCompositionalLayout { [weak self] sectionIndex, environment in
            var listConfig = UICollectionLayoutListConfiguration(appearance: .insetGrouped)
            listConfig.showsSeparators = true

            let section = NSCollectionLayoutSection.list(using: listConfig, layoutEnvironment: environment)

            if let sectionID = self?.dataSource.sectionIdentifier(for: sectionIndex) {
                switch sectionID {
                case .openSpaceEmptyNotice:
                    section.contentInsets.top = 6
                    section.contentInsets.bottom = 6
                case .space(let info):
                    let headerSize = NSCollectionLayoutSize(
                        widthDimension: .fractionalWidth(1.0),
                        heightDimension: .estimated(info.isOpenSpace ? 44 : 68)
                    )
                    let header = NSCollectionLayoutBoundarySupplementaryItem(
                        layoutSize: headerSize,
                        elementKind: SpaceSearchSectionHeaderView.elementKind,
                        alignment: .top
                    )
                    section.boundarySupplementaryItems = [header]
                    section.contentInsets.top = 4
                    section.contentInsets.bottom = info.isOpenSpace ? 14 : 10
                }
            }
            return section
        }

        collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        collectionView.backgroundColor = .systemGroupedBackground
        collectionView.alwaysBounceVertical = true
        collectionView.keyboardDismissMode = .onDrag
        collectionView.delegate = self
        view.addSubview(collectionView)

        NSLayoutConstraint.activate([
            collectionView.topAnchor.constraint(equalTo: headerStack.bottomAnchor, constant: 4),
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        let emptyOpenSpaceRegistration = UICollectionView.CellRegistration<UICollectionViewListCell, String> { cell, _, spaceName in
            var content = cell.defaultContentConfiguration()
            content.text = "No matches in \"\(spaceName)\""
            content.textProperties.font = .preferredFont(forTextStyle: .subheadline)
            content.textProperties.color = .secondaryLabel
            content.secondaryText = "Showing results from other Spaces below"
            content.secondaryTextProperties.font = .preferredFont(forTextStyle: .caption1)
            content.secondaryTextProperties.color = .tertiaryLabel
            let iconConfig = UIImage.SymbolConfiguration(pointSize: 15, weight: .regular)
            content.image = UIImage(systemName: "folder", withConfiguration: iconConfig)
            content.imageProperties.tintColor = .tertiaryLabel
            content.imageProperties.reservedLayoutSize = CGSize(width: 24, height: 24)
            cell.contentConfiguration = content
            cell.accessories = []
        }

        let pathItemRegistration = UICollectionView.CellRegistration<UICollectionViewListCell, PathSearchMatchDto> { cell, _, item in
            var content = cell.defaultContentConfiguration()
            content.attributedText = FileDisplayFormatting.attributedHighlightedFileName(
                baseName: item.baseName,
                visibleExtension: item.isDir ? "" : item.visibleExtension,
                baseMatches: item.baseMatches,
                extensionMatches: item.isDir ? [] : item.extensionMatches,
                font: .preferredFont(forTextStyle: .body)
            )
            content.textProperties.numberOfLines = 1
            content.textProperties.lineBreakMode = .byTruncatingMiddle

            let locationText = item.relativeDir.replacingOccurrences(of: "/", with: " / ")
            if item.isDir {
                content.secondaryText = locationText.isEmpty ? "Folder" : "Folder · \(locationText)"
            } else if !locationText.isEmpty {
                content.secondaryText = locationText
            } else {
                content.secondaryText = nil
            }
            content.secondaryTextProperties.font = .preferredFont(forTextStyle: .caption1)
            content.secondaryTextProperties.color = .secondaryLabel
            content.secondaryTextProperties.numberOfLines = 1
            content.secondaryTextProperties.lineBreakMode = .byTruncatingMiddle

            let symbolConfig = UIImage.SymbolConfiguration(pointSize: 16, weight: .regular)
            content.image = UIImage(
                systemName: FileDisplayFormatting.symbolName(for: item.kind),
                withConfiguration: symbolConfig
            )
            content.imageProperties.tintColor = FileDisplayFormatting.symbolTintColor(for: item.kind)
            content.imageProperties.reservedLayoutSize = CGSize(width: 24, height: 24)

            cell.contentConfiguration = content
            cell.accessories = item.isDir ? [.disclosureIndicator()] : []
            let plainName = item.isDir ? item.name : (item.baseName + item.visibleExtension)
            cell.accessibilityLabel = item.isDir ? "\(plainName), Folder" : plainName
        }

        let fileGroupRegistration = UICollectionView.CellRegistration<SearchFileHeaderCell, (String, FileSearchGroupDto)> { [weak self] cell, _, payload in
            guard let self else { return }
            let (spacePath, group) = payload
            let collapseKey = self.fileCollapseKey(spacePath: spacePath, groupKey: group.key)
            let collapsed = self.collapsedFileKeys.contains(collapseKey)
            cell.configure(group: group, isCollapsed: collapsed) { [weak self] in
                self?.toggleFileCollapsed(spacePath: spacePath, groupKey: group.key)
            }
        }

        let snippetRegistration = UICollectionView.CellRegistration<SearchMatchSnippetCell, (GlobalSearchLineMatchDto, Bool)> { cell, _, payload in
            let (match, isOpenSpace) = payload
            cell.configure(match: match, isOpenSpace: isOpenSpace)
        }

        let headerRegistration = UICollectionView.SupplementaryRegistration<SpaceSearchSectionHeaderView>(
            elementKind: SpaceSearchSectionHeaderView.elementKind
        ) { [weak self] headerView, _, indexPath in
            guard let self,
                  let sectionID = self.dataSource.sectionIdentifier(for: indexPath.section),
                  case .space(let info) = sectionID,
                  let spaceResult = self.spaceResultsByPath[info.spacePath]
            else { return }

            let otherSpaces = (self.latestResponse?.spaces ?? []).filter { !$0.isOpenSpace }
            let isFirstOther = !info.isOpenSpace && otherSpaces.first?.spacePath == info.spacePath
            let hasSectionAbove = indexPath.section > 0

            headerView.configure(
                spaceName: spaceResult.spaceName,
                icon: spaceResult.icon,
                isOpenSpace: spaceResult.isOpenSpace,
                isCollapsed: self.collapsedSpacePaths.contains(spaceResult.spacePath),
                summaryText: self.spaceSummaryText(for: spaceResult),
                showOtherSpacesDivider: isFirstOther,
                otherSpacesCount: otherSpaces.count,
                showSeparatorAboveOtherSpaces: isFirstOther && hasSectionAbove,
                bookmarkManager: self.store.bookmarkManager
            ) { [weak self] in
                self?.toggleSpaceCollapsed(spacePath: spaceResult.spacePath)
            }
        }

        dataSource = UICollectionViewDiffableDataSource<SearchSection, SearchRow>(
            collectionView: collectionView
        ) { collectionView, indexPath, row in
            switch row {
            case .openSpaceEmptyNotice(let spaceName):
                return collectionView.dequeueConfiguredReusableCell(
                    using: emptyOpenSpaceRegistration,
                    for: indexPath,
                    item: spaceName
                )
            case .pathItem(_, let item):
                return collectionView.dequeueConfiguredReusableCell(
                    using: pathItemRegistration,
                    for: indexPath,
                    item: item
                )
            case .fileGroup(let spacePath, let group):
                return collectionView.dequeueConfiguredReusableCell(
                    using: fileGroupRegistration,
                    for: indexPath,
                    item: (spacePath, group)
                )
            case .contentMatch(_, _, _, _, _, _, _, let match, _, let isOpenSpace):
                return collectionView.dequeueConfiguredReusableCell(
                    using: snippetRegistration,
                    for: indexPath,
                    item: (match, isOpenSpace)
                )
            }
        }

        dataSource.supplementaryViewProvider = { collectionView, kind, indexPath in
            guard kind == SpaceSearchSectionHeaderView.elementKind else { return nil }
            return collectionView.dequeueConfiguredReusableSupplementary(
                using: headerRegistration,
                for: indexPath
            )
        }
    }

    private func configureEmptyStateView() {
        emptyStateView.translatesAutoresizingMaskIntoConstraints = false
        // UIContentUnavailableView has a non-zero intrinsic height; keep its
        // hugging/compression priorities at fittingSizeLevel so it never pulls
        // headerStack downward while hidden or visible.
        emptyStateView.setContentHuggingPriority(.fittingSizeLevel, for: .vertical)
        emptyStateView.setContentCompressionResistancePriority(.fittingSizeLevel, for: .vertical)
        view.addSubview(emptyStateView)

        NSLayoutConstraint.activate([
            emptyStateView.topAnchor.constraint(equalTo: headerStack.bottomAnchor),
            emptyStateView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            emptyStateView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            emptyStateView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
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
            ) { [weak self] notification in
                let notificationName = notification.name
                Task { @MainActor [weak self] in
                    self?.handleStoreChanged(notificationName: notificationName)
                }
            }
            observers.append(token)
        }
    }

    private func handleStoreChanged(notificationName: Notification.Name) {
        lastObservedActiveWorkspace = store.activeWorkspace().map(BookmarkManager.normalizePath)
        updateOptionsBarButton()
        searchController.searchBar.placeholder = currentSearchPlaceholder()

        guard scope == .global else { return }
        if searchQuery.isEmpty {
            updateEmptyState()
            return
        }

        // Never interrupt an in-flight search (e.g. when iCloud / File Provider
        // emits external change events while scanning) or run searches off-screen.
        if notificationName == NotesStore.externalDirectoryChangeNotification {
            guard !isSearching, view.window != nil else { return }
        }
        scheduleSearch(debounced: true)
    }

    // MARK: - Search Execution

    private var hasActiveFilters: Bool {
        caseSensitive || wholeWord || useRegex || currentSpaceOnly
    }

    private func currentSearchOptions() -> SearchOptionsDto {
        SearchOptionsDto(
            caseSensitive: caseSensitive,
            wholeWord: wholeWord,
            useRegex: useRegex
        )
    }

    private func toggleOption(_ keyPath: ReferenceWritableKeyPath<SearchViewController, Bool>) {
        self[keyPath: keyPath].toggle()
        updateOptionsBarButton()
        rebuildFilterChips()
        if scope == .global, !searchQuery.isEmpty {
            scheduleSearch(debounced: false)
        } else {
            refreshChromeAndEmptyState()
        }
    }

    private func setCurrentSpaceOnly(_ enabled: Bool) {
        guard currentSpaceOnly != enabled else { return }
        currentSpaceOnly = enabled
        searchController.searchBar.placeholder = currentSearchPlaceholder()
        updateOptionsBarButton()
        rebuildFilterChips()
        if scope == .global, !searchQuery.isEmpty {
            scheduleSearch(debounced: false)
        } else {
            refreshChromeAndEmptyState()
        }
    }

    private func scheduleSearch(debounced: Bool) {
        searchTask?.cancel()
        store.cancelGlobalSearch()
        guard scope == .global else { return }

        let query = searchQuery
        if query.isEmpty {
            searchGeneration &+= 1
            isSearching = false
            latestResponse = nil
            spaceResultsByPath = [:]
            applySnapshot(for: nil, animated: false)
            refreshChromeAndEmptyState()
            return
        }

        searchGeneration &+= 1
        let generation = searchGeneration
        let options = currentSearchOptions()
        let activeFile = delegate?.searchViewControllerActiveDocumentPath(self)
        let currentSpaceOnly = self.currentSpaceOnly

        isSearching = true
        updateStatusBar()

        searchTask = Task { @MainActor [weak self] in
            if debounced {
                try? await Task.sleep(nanoseconds: 200_000_000)
                guard !Task.isCancelled else { return }
            }
            guard let self else { return }
            let response = await self.store.searchAllSpaces(
                query: query,
                options: options,
                activeFile: activeFile,
                currentSpaceOnly: currentSpaceOnly
            )
            guard !Task.isCancelled, self.searchGeneration == generation else { return }
            self.isSearching = false
            self.applySearchResponse(response, animated: false)
        }
    }

    private func applySearchResponse(_ response: MultiSpaceSearchResponseDto, animated: Bool) {
        latestResponse = response
        spaceResultsByPath = Dictionary(
            uniqueKeysWithValues: response.spaces.map { ($0.spacePath, $0) }
        )

        // Prune collapse sets for Spaces/files no longer in the result set.
        let activeSpacePaths = Set(response.spaces.map(\.spacePath))
        collapsedSpacePaths.formIntersection(activeSpacePaths)

        var activeFileKeys: Set<String> = []
        for space in response.spaces {
            for group in space.contentGroups {
                activeFileKeys.insert(fileCollapseKey(spacePath: space.spacePath, groupKey: group.key))
            }
        }
        collapsedFileKeys.formIntersection(activeFileKeys)

        applySnapshot(for: response, animated: animated)
        updateOptionsBarButton()
        refreshChromeAndEmptyState()
    }

    // MARK: - Snapshot & Collapse State

    private func applySnapshot(for response: MultiSpaceSearchResponseDto?, animated: Bool) {
        var snapshot = NSDiffableDataSourceSnapshot<SearchSection, SearchRow>()

        guard scope == .global,
              let response,
              response.error == nil,
              !response.spaces.isEmpty
        else {
            dataSource.apply(snapshot, animatingDifferences: animated)
            return
        }

        // If the open Space had 0 matches while other Spaces matched, show a quiet
        // notice above "Other Spaces" so the separation is unmistakable.
        let openSpaceHasResults = response.spaces.first?.isOpenSpace == true
        if !openSpaceHasResults,
           !currentSpaceOnly,
           let openSpaceName = response.openSpaceName,
           !openSpaceName.isEmpty
        {
            snapshot.appendSections([.openSpaceEmptyNotice])
            snapshot.appendItems([.openSpaceEmptyNotice(spaceName: openSpaceName)], toSection: .openSpaceEmptyNotice)
        }

        for spaceResult in response.spaces {
            let sectionID = SearchSection.space(
                SpaceSectionID(spacePath: spaceResult.spacePath, isOpenSpace: spaceResult.isOpenSpace)
            )
            snapshot.appendSections([sectionID])

            guard !collapsedSpacePaths.contains(spaceResult.spacePath) else {
                continue
            }

            var rows: [SearchRow] = []

            for item in spaceResult.itemMatches {
                rows.append(.pathItem(spacePath: spaceResult.spacePath, item: item))
            }

            for group in spaceResult.contentGroups {
                rows.append(.fileGroup(spacePath: spaceResult.spacePath, group: group))

                let collapseKey = fileCollapseKey(spacePath: spaceResult.spacePath, groupKey: group.key)
                if !collapsedFileKeys.contains(collapseKey) {
                    for (index, match) in group.matches.enumerated() {
                        rows.append(
                            .contentMatch(
                                spacePath: spaceResult.spacePath,
                                groupKey: group.key,
                                filePath: group.path,
                                fileName: group.name,
                                baseName: group.baseName,
                                visibleExtension: group.visibleExtension,
                                kind: group.kind,
                                match: match,
                                matchIndex: index,
                                isOpenSpace: spaceResult.isOpenSpace
                            )
                        )
                    }
                }
            }

            snapshot.appendItems(rows, toSection: sectionID)
        }

        dataSource.apply(snapshot, animatingDifferences: animated)
    }

    private func toggleSpaceCollapsed(spacePath: String) {
        if collapsedSpacePaths.contains(spacePath) {
            collapsedSpacePaths.remove(spacePath)
        } else {
            collapsedSpacePaths.insert(spacePath)
        }
        applySnapshot(for: latestResponse, animated: true)
        reloadVisibleSectionHeaders()
    }

    private func toggleFileCollapsed(spacePath: String, groupKey: String) {
        let key = fileCollapseKey(spacePath: spacePath, groupKey: groupKey)
        if collapsedFileKeys.contains(key) {
            collapsedFileKeys.remove(key)
        } else {
            collapsedFileKeys.insert(key)
        }
        applySnapshot(for: latestResponse, animated: true)
        if let group = spaceResultsByPath[spacePath]?.contentGroups.first(where: { $0.key == groupKey }) {
            var snapshot = dataSource.snapshot()
            let row = SearchRow.fileGroup(spacePath: spacePath, group: group)
            if snapshot.indexOfItem(row) != nil {
                snapshot.reconfigureItems([row])
                dataSource.apply(snapshot, animatingDifferences: false)
            }
        }
        updateOptionsBarButton()
    }

    private func toggleCollapseAllFiles() {
        guard let response = latestResponse else { return }
        if areAllFileGroupsCollapsed(in: response) {
            collapsedFileKeys.removeAll()
        } else {
            for space in response.spaces {
                for group in space.contentGroups {
                    collapsedFileKeys.insert(fileCollapseKey(spacePath: space.spacePath, groupKey: group.key))
                }
            }
        }
        applySnapshot(for: response, animated: true)
        var snapshot = dataSource.snapshot()
        let fileRows = snapshot.itemIdentifiers.filter {
            if case .fileGroup = $0 { return true }
            return false
        }
        if !fileRows.isEmpty {
            snapshot.reconfigureItems(fileRows)
            dataSource.apply(snapshot, animatingDifferences: false)
        }
        updateOptionsBarButton()
    }

    private func areAllFileGroupsCollapsed(in response: MultiSpaceSearchResponseDto) -> Bool {
        var sawAny = false
        for space in response.spaces {
            for group in space.contentGroups {
                sawAny = true
                if !collapsedFileKeys.contains(fileCollapseKey(spacePath: space.spacePath, groupKey: group.key)) {
                    return false
                }
            }
        }
        return sawAny
    }

    private func reloadVisibleSectionHeaders() {
        for indexPath in collectionView.indexPathsForVisibleSupplementaryElements(
            ofKind: SpaceSearchSectionHeaderView.elementKind
        ) {
            guard let headerView = collectionView.supplementaryView(
                forElementKind: SpaceSearchSectionHeaderView.elementKind,
                at: indexPath
            ) as? SpaceSearchSectionHeaderView,
                  let sectionID = dataSource.sectionIdentifier(for: indexPath.section),
                  case .space(let info) = sectionID,
                  let spaceResult = spaceResultsByPath[info.spacePath]
            else { continue }

            let otherSpaces = (latestResponse?.spaces ?? []).filter { !$0.isOpenSpace }
            let isFirstOther = !info.isOpenSpace && otherSpaces.first?.spacePath == info.spacePath
            let hasSectionAbove = indexPath.section > 0

            headerView.configure(
                spaceName: spaceResult.spaceName,
                icon: spaceResult.icon,
                isOpenSpace: spaceResult.isOpenSpace,
                isCollapsed: collapsedSpacePaths.contains(spaceResult.spacePath),
                summaryText: spaceSummaryText(for: spaceResult),
                showOtherSpacesDivider: isFirstOther,
                otherSpacesCount: otherSpaces.count,
                showSeparatorAboveOtherSpaces: isFirstOther && hasSectionAbove,
                bookmarkManager: store.bookmarkManager
            ) { [weak self] in
                self?.toggleSpaceCollapsed(spacePath: spaceResult.spacePath)
            }
        }
    }

    private func fileCollapseKey(spacePath: String, groupKey: String) -> String {
        "\(spacePath)::\(groupKey)"
    }

    // MARK: - Status Bar, Filter Chips & Empty States

    private func refreshChromeAndEmptyState() {
        updateStatusBar()
        rebuildFilterChips()
        updateEmptyState()
    }

    private func updateStatusBar() {
        guard scope == .global else {
            activityIndicator.stopAnimating()
            statusContainer.isHidden = true
            return
        }

        let showStatus = !searchQuery.isEmpty || hasActiveFilters
        statusContainer.isHidden = !showStatus
        guard showStatus else {
            activityIndicator.stopAnimating()
            return
        }

        if isSearching {
            activityIndicator.startAnimating()
            summaryRow.isHidden = false
            summaryLabel.text = "Searching…"
            summaryLabel.textColor = .secondaryLabel
        } else {
            activityIndicator.stopAnimating()
            if searchQuery.isEmpty {
                summaryRow.isHidden = true
                summaryLabel.text = nil
            } else if let error = latestResponse?.error {
                summaryRow.isHidden = false
                summaryLabel.text = error
                summaryLabel.textColor = .systemRed
            } else if let response = latestResponse {
                summaryRow.isHidden = false
                summaryLabel.textColor = .secondaryLabel
                summaryLabel.text = overallSummaryText(for: response)
            } else {
                summaryRow.isHidden = true
            }
        }
    }

    private func rebuildFilterChips() {
        for arranged in chipsStack.arrangedSubviews {
            chipsStack.removeArrangedSubview(arranged)
            arranged.removeFromSuperview()
        }

        guard scope == .global, hasActiveFilters else {
            chipsScrollView.isHidden = true
            return
        }

        if currentSpaceOnly {
            let label = currentOpenSpaceName().map { "\($0) Only" } ?? "Current Space"
            chipsStack.addArrangedSubview(makeFilterChip(title: label) { [weak self] in
                self?.setCurrentSpaceOnly(false)
            })
        }
        if caseSensitive {
            chipsStack.addArrangedSubview(makeFilterChip(title: "Aa · Case") { [weak self] in
                self?.toggleOption(\.caseSensitive)
            })
        }
        if wholeWord {
            chipsStack.addArrangedSubview(makeFilterChip(title: "Whole Word") { [weak self] in
                self?.toggleOption(\.wholeWord)
            })
        }
        if useRegex {
            chipsStack.addArrangedSubview(makeFilterChip(title: ".* · Regex") { [weak self] in
                self?.toggleOption(\.useRegex)
            })
        }

        chipsScrollView.isHidden = chipsStack.arrangedSubviews.isEmpty
    }

    private func makeFilterChip(title: String, onRemove: @escaping () -> Void) -> UIButton {
        var config = UIButton.Configuration.tinted()
        config.title = title
        config.image = UIImage(
            systemName: "xmark",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 9, weight: .bold)
        )
        config.imagePlacement = .trailing
        config.imagePadding = 5
        config.cornerStyle = .capsule
        config.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 10, bottom: 4, trailing: 8)
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var outgoing = incoming
            outgoing.font = .preferredFont(forTextStyle: .caption1)
            return outgoing
        }

        let button = UIButton(configuration: config, primaryAction: UIAction { _ in
            onRemove()
        })
        button.accessibilityLabel = "Remove filter \(title)"
        return button
    }

    private func updateEmptyState() {
        if scope == .document {
            collectionView.isHidden = true
            emptyStateView.isHidden = false
            var configuration = UIContentUnavailableConfiguration.empty()
            configuration.image = UIImage(systemName: "doc.text.magnifyingglass")
            configuration.text = "Coming Soon"
            configuration.secondaryText = "Find text in the open note or canvas."
            emptyStateView.configuration = configuration
            return
        }

        // Global scope
        if searchQuery.isEmpty {
            collectionView.isHidden = true
            emptyStateView.isHidden = false
            emptyStateView.configuration = makeIdleGlobalEmptyConfiguration()
            return
        }

        if let error = latestResponse?.error {
            collectionView.isHidden = true
            emptyStateView.isHidden = false
            var configuration = UIContentUnavailableConfiguration.empty()
            configuration.image = UIImage(systemName: "exclamationmark.triangle")
            configuration.text = "Invalid Pattern"
            configuration.secondaryText = error
            emptyStateView.configuration = configuration
            return
        }

        if let response = latestResponse, !response.spaces.isEmpty {
            collectionView.isHidden = false
            emptyStateView.isHidden = true
            return
        }

        if isSearching {
            collectionView.isHidden = true
            emptyStateView.isHidden = false
            var configuration = UIContentUnavailableConfiguration.loading()
            configuration.text = "Searching Spaces…"
            emptyStateView.configuration = configuration
            return
        }

        // No results
        collectionView.isHidden = true
        emptyStateView.isHidden = false
        var configuration = UIContentUnavailableConfiguration.search()
        configuration.text = "No Results for \"\(searchQuery)\""
        if currentSpaceOnly, let openName = currentOpenSpaceName() {
            configuration.secondaryText = "No matching files, folders, or note text in \(openName)."
            var actionConfig = UIButton.Configuration.tinted()
            actionConfig.title = "Search All Spaces"
            actionConfig.cornerStyle = .capsule
            configuration.button = actionConfig
            configuration.buttonProperties.primaryAction = UIAction { [weak self] _ in
                self?.setCurrentSpaceOnly(false)
            }
        } else {
            configuration.secondaryText = "Check your spelling or try a different search term."
        }
        emptyStateView.configuration = configuration
    }

    private func makeIdleGlobalEmptyConfiguration() -> UIContentUnavailableConfiguration {
        var configuration = UIContentUnavailableConfiguration.empty()
        configuration.image = UIImage(systemName: "magnifyingglass")

        let spaces = store.spaces()
        let openName = currentOpenSpaceName()

        if spaces.isEmpty {
            configuration.text = "No Spaces Yet"
            configuration.secondaryText = "Open or create a Space in Files to search across your notes and folders."
        } else if currentSpaceOnly, let openName {
            configuration.text = "Search in \(openName)"
            configuration.secondaryText = "Find files, folders, and text inside your open Space."
        } else if let openName {
            let otherCount = max(0, spaces.count - 1)
            configuration.text = "Search Across Spaces"
            if otherCount == 0 {
                configuration.secondaryText = "Find files, folders, and text in \(openName)."
            } else if otherCount == 1 {
                configuration.secondaryText = "Searches \(openName) first, plus 1 other Space."
            } else {
                configuration.secondaryText = "Searches \(openName) first, plus \(otherCount) other Spaces."
            }
        } else {
            configuration.text = "Search Across Spaces"
            configuration.secondaryText = "Find files, folders, and note contents across your Spaces."
        }

        return configuration
    }

    private func currentSearchPlaceholder() -> String {
        switch scope {
        case .global:
            if currentSpaceOnly, let openName = currentOpenSpaceName() {
                return "Search in \(openName)…"
            }
            return "Search in Spaces…"
        case .document:
            return "Find in document…"
        }
    }

    private func currentOpenSpaceName() -> String? {
        guard let activePath = store.activeWorkspace().map(BookmarkManager.normalizePath) else {
            return nil
        }
        if let match = store.spaces().first(where: { BookmarkManager.normalizePath($0.path) == activePath }) {
            return match.name
        }
        let fallback = URL(fileURLWithPath: activePath).lastPathComponent
        return fallback.isEmpty ? nil : fallback
    }

    private func spaceSummaryText(for space: SpaceSearchResultDto) -> String {
        let items = space.totalItemMatches
        let matches = space.totalContentMatches
        let suffix = space.truncated ? "+" : ""

        if items > 0 && matches > 0 {
            let itemWord = items == 1 ? "item" : "items"
            let matchWord = matches == 1 ? "match" : "matches"
            return "\(items) \(itemWord) · \(matches)\(suffix) \(matchWord)"
        }
        if items > 0 {
            return "\(items)\(suffix) \(items == 1 ? "item" : "items")"
        }
        return "\(matches)\(suffix) \(matches == 1 ? "match" : "matches")"
    }

    private func overallSummaryText(for response: MultiSpaceSearchResponseDto) -> String {
        guard !response.spaces.isEmpty else {
            return "No results"
        }

        var parts: [String] = []
        if response.totalItemMatches > 0 {
            let count = response.totalItemMatches
            parts.append("\(count) \(count == 1 ? "item" : "items")")
        }
        if response.totalContentMatches > 0 {
            let matches = response.totalContentMatches
            let files = response.totalContentFiles
            let matchLabel = response.truncated ? "\(matches)+" : "\(matches)"
            parts.append("\(matchLabel) \(matches == 1 ? "match" : "matches") in \(files) \(files == 1 ? "file" : "files")")
        }
        let spaceCount = response.spaces.count
        let spacePhrase = spaceCount == 1 ? "1 Space" : "\(spaceCount) Spaces"
        return "\(parts.joined(separator: " · ")) across \(spacePhrase)"
    }

    // MARK: - Selection Helpers

    private func makeFileEntry(
        path: String,
        name: String,
        baseName: String,
        visibleExtension: String,
        isDir: Bool,
        kind: EntryKindDto
    ) -> FileEntryDto {
        FileEntryDto(
            name: name,
            baseName: baseName,
            visibleExtension: visibleExtension,
            path: path,
            fileUrl: URL(fileURLWithPath: path).absoluteString,
            isDir: isDir,
            kind: kind
        )
    }

    private func dismissKeyboardPreservingQuery() {
        searchController.searchBar.resignFirstResponder()
    }
}

// MARK: - UISearchResultsUpdating & UISearchBarDelegate

extension SearchViewController: UISearchResultsUpdating, UISearchBarDelegate {
    func updateSearchResults(for searchController: UISearchController) {
        let nextQuery = searchController.searchBar.text ?? ""
        guard nextQuery != searchQuery else { return }
        searchQuery = nextQuery
        if scope == .global {
            scheduleSearch(debounced: !nextQuery.isEmpty)
        }
    }

    func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
        searchBar.resignFirstResponder()
        searchQuery = searchBar.text ?? ""
        if scope == .global {
            scheduleSearch(debounced: false)
        }
    }

    func searchBarCancelButtonClicked(_ searchBar: UISearchBar) {
        searchQuery = ""
        if scope == .global {
            scheduleSearch(debounced: false)
        }
    }
}

// MARK: - UICollectionViewDelegate

extension SearchViewController: UICollectionViewDelegate {
    func collectionView(_ collectionView: UICollectionView, shouldHighlightItemAt indexPath: IndexPath) -> Bool {
        guard let row = dataSource.itemIdentifier(for: indexPath) else { return false }
        if case .openSpaceEmptyNotice = row {
            return false
        }
        return true
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: true)
        guard let row = dataSource.itemIdentifier(for: indexPath) else { return }

        dismissKeyboardPreservingQuery()

        switch row {
        case .openSpaceEmptyNotice:
            break
        case .pathItem(let spacePath, let item):
            if item.isDir {
                delegate?.searchViewController(
                    self,
                    didSelectFolderAt: item.path,
                    inSpacePath: spacePath
                )
            } else {
                let entry = makeFileEntry(
                    path: item.path,
                    name: item.name,
                    baseName: item.baseName,
                    visibleExtension: item.visibleExtension,
                    isDir: false,
                    kind: item.kind
                )
                delegate?.searchViewController(
                    self,
                    didSelectFile: entry,
                    inSpacePath: spacePath,
                    highlightRange: nil
                )
            }
        case .fileGroup(let spacePath, let group):
            guard let path = group.path, !path.isEmpty else { return }
            let entry = makeFileEntry(
                path: path,
                name: group.name,
                baseName: group.baseName,
                visibleExtension: group.visibleExtension,
                isDir: false,
                kind: FileDisplayFormatting.entryKind(from: group.kind)
            )
            delegate?.searchViewController(
                self,
                didSelectFile: entry,
                inSpacePath: spacePath,
                highlightRange: nil
            )
        case .contentMatch(
            let spacePath,
            _,
            let filePath,
            let fileName,
            let baseName,
            let visibleExtension,
            let kind,
            let match,
            _,
            _
        ):
            guard let filePath, !filePath.isEmpty else { return }
            let entryKind = FileDisplayFormatting.entryKind(from: kind)
            let entry = makeFileEntry(
                path: filePath,
                name: fileName,
                baseName: baseName,
                visibleExtension: visibleExtension,
                isDir: false,
                kind: entryKind
            )
            let highlightRange: NSRange?
            if entryKind == .markdown && match.cardId.isEmpty {
                let start = Int(match.utf16Start)
                let length = max(0, Int(match.utf16End) - start)
                highlightRange = NSRange(location: start, length: length)
            } else {
                highlightRange = nil
            }
            delegate?.searchViewController(
                self,
                didSelectFile: entry,
                inSpacePath: spacePath,
                highlightRange: highlightRange
            )
        }
    }

    func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfigurationForItemAt indexPath: IndexPath,
        point: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard let row = dataSource.itemIdentifier(for: indexPath) else { return nil }

        switch row {
        case .openSpaceEmptyNotice:
            return nil

        case .pathItem(let spacePath, let item):
            return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
                guard let self else { return UIMenu() }
                var actions: [UIAction] = []
                if item.isDir {
                    actions.append(UIAction(
                        title: "Open Folder",
                        image: UIImage(systemName: "folder")
                    ) { [weak self] _ in
                        guard let self else { return }
                        self.dismissKeyboardPreservingQuery()
                        self.delegate?.searchViewController(
                            self,
                            didSelectFolderAt: item.path,
                            inSpacePath: spacePath
                        )
                    })
                } else {
                    let entry = self.makeFileEntry(
                        path: item.path,
                        name: item.name,
                        baseName: item.baseName,
                        visibleExtension: item.visibleExtension,
                        isDir: false,
                        kind: item.kind
                    )
                    actions.append(UIAction(
                        title: "Open File",
                        image: UIImage(systemName: FileDisplayFormatting.symbolName(for: item.kind))
                    ) { [weak self] _ in
                        guard let self else { return }
                        self.dismissKeyboardPreservingQuery()
                        self.delegate?.searchViewController(
                            self,
                            didSelectFile: entry,
                            inSpacePath: spacePath,
                            highlightRange: nil
                        )
                    })
                    actions.append(UIAction(
                        title: "Show in Files",
                        image: UIImage(systemName: "folder")
                    ) { [weak self] _ in
                        guard let self else { return }
                        self.dismissKeyboardPreservingQuery()
                        self.delegate?.searchViewController(
                            self,
                            didRequestRevealFileAt: item.path,
                            inSpacePath: spacePath
                        )
                    })
                }
                actions.append(UIAction(
                    title: "Copy Path",
                    image: UIImage(systemName: "doc.on.doc")
                ) { _ in
                    UIPasteboard.general.string = item.path
                })
                return UIMenu(children: actions)
            }

        case .fileGroup(let spacePath, let group):
            return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
                guard let self else { return UIMenu() }
                var actions: [UIAction] = []
                if let path = group.path, !path.isEmpty {
                    let entryKind = FileDisplayFormatting.entryKind(from: group.kind)
                    let entry = self.makeFileEntry(
                        path: path,
                        name: group.name,
                        baseName: group.baseName,
                        visibleExtension: group.visibleExtension,
                        isDir: false,
                        kind: entryKind
                    )
                    actions.append(UIAction(
                        title: "Open File",
                        image: UIImage(systemName: FileDisplayFormatting.symbolName(for: entryKind))
                    ) { [weak self] _ in
                        guard let self else { return }
                        self.dismissKeyboardPreservingQuery()
                        self.delegate?.searchViewController(
                            self,
                            didSelectFile: entry,
                            inSpacePath: spacePath,
                            highlightRange: nil
                        )
                    })
                    actions.append(UIAction(
                        title: "Show in Files",
                        image: UIImage(systemName: "folder")
                    ) { [weak self] _ in
                        guard let self else { return }
                        self.dismissKeyboardPreservingQuery()
                        self.delegate?.searchViewController(
                            self,
                            didRequestRevealFileAt: path,
                            inSpacePath: spacePath
                        )
                    })
                }

                let collapseKey = self.fileCollapseKey(spacePath: spacePath, groupKey: group.key)
                let collapsed = self.collapsedFileKeys.contains(collapseKey)
                actions.append(UIAction(
                    title: collapsed ? "Expand Matches" : "Collapse Matches",
                    image: UIImage(systemName: collapsed ? "chevron.down" : "chevron.right")
                ) { [weak self] _ in
                    self?.toggleFileCollapsed(spacePath: spacePath, groupKey: group.key)
                })

                if let path = group.path, !path.isEmpty {
                    actions.append(UIAction(
                        title: "Copy Path",
                        image: UIImage(systemName: "doc.on.doc")
                    ) { _ in
                        UIPasteboard.general.string = path
                    })
                }
                return UIMenu(children: actions)
            }

        case .contentMatch(
            let spacePath,
            _,
            let filePath,
            let fileName,
            let baseName,
            let visibleExtension,
            let kind,
            let match,
            _,
            _
        ):
            return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
                guard let self else { return UIMenu() }
                var actions: [UIAction] = []
                if let filePath, !filePath.isEmpty {
                    let entryKind = FileDisplayFormatting.entryKind(from: kind)
                    let entry = self.makeFileEntry(
                        path: filePath,
                        name: fileName,
                        baseName: baseName,
                        visibleExtension: visibleExtension,
                        isDir: false,
                        kind: entryKind
                    )
                    let range: NSRange? = (entryKind == .markdown && match.cardId.isEmpty)
                        ? NSRange(
                            location: Int(match.utf16Start),
                            length: max(0, Int(match.utf16End) - Int(match.utf16Start))
                        )
                        : nil
                    actions.append(UIAction(
                        title: "Jump to Match",
                        image: UIImage(systemName: "arrow.right.circle")
                    ) { [weak self] _ in
                        guard let self else { return }
                        self.dismissKeyboardPreservingQuery()
                        self.delegate?.searchViewController(
                            self,
                            didSelectFile: entry,
                            inSpacePath: spacePath,
                            highlightRange: range
                        )
                    })
                }
                actions.append(UIAction(
                    title: "Copy Snippet",
                    image: UIImage(systemName: "text.quote")
                ) { _ in
                    UIPasteboard.general.string = match.snippet
                })
                if let filePath, !filePath.isEmpty {
                    actions.append(UIAction(
                        title: "Copy Path",
                        image: UIImage(systemName: "doc.on.doc")
                    ) { _ in
                        UIPasteboard.general.string = filePath
                    })
                }
                return UIMenu(children: actions)
            }
        }
    }
}
