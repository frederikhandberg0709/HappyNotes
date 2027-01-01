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
    /// Opens the file in a new tab in Files (switching to Files).
    func searchViewController(
        _ controller: SearchViewController,
        didRequestOpenInNewTab entry: FileEntryDto,
        inSpacePath spacePath: String,
        highlightRange: NSRange?
    )
}

/// Root of the Search tab, matching the desktop's Global Search panel: files,
/// folders, and full-text note/canvas contents across all Spaces, with the
/// currently open Space featured prominently at the top and clear visual
/// separation between Spaces.
///
/// Searching inside the open note (desktop "Document Search") lives in the
/// editor's own Find interaction (`NoteFindSession`), not here.
///
/// The search field sits under the large title, always visible.
final class SearchViewController: UIViewController {
    private struct SpaceSectionID: Hashable {
        let spacePath: String
        let isOpenSpace: Bool
    }

    private enum SearchSection: Hashable {
        case openSpaceEmptyNotice
        case otherSpacesDivider
        case space(SpaceSectionID)
    }

    private enum SearchRow: Hashable {
        case openSpaceEmptyNotice(spaceName: String)
        case otherSpacesDivider(count: Int, showsLine: Bool)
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

    /// Makes the tabs button for the navigation bar.
    var makeTabsButton: (() -> UIBarButtonItem?)? {
        didSet {
            tabsButton = makeTabsButton?()
            updateRightBarButtonItems()
        }
    }
    private var tabsButton: UIBarButtonItem?

    private let store: NotesStore

    private var searchQuery: String = ""
    private var caseSensitive = false
    private var wholeWord = false
    private var useRegex = false
    private var currentSpaceOnly = false
    /// Narrows results to these file types (folders drop out); empty shows all.
    private var fileTypes: Set<FileTypeFilter> = []

    private var latestResponse: MultiSpaceSearchResponseDto?
    private var spaceResultsByPath: [String: SpaceSearchResultDto] = [:]
    private var collapsedSpacePaths: Set<String> = []
    private var collapsedFileKeys: Set<String> = []
    private var isSearching = false
    private var isPreservingQueryOnDeactivate = false
    private var lastObservedActiveWorkspace: String?

    private var searchGeneration: UInt64 = 0
    private var searchTask: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []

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
        searchBar.smartQuotesType = .no
        searchBar.smartDashesType = .no
        searchBar.smartInsertDeleteType = .no
        searchBar.searchTextField.inlinePredictionType = .no
        searchBar.returnKeyType = .search
        searchBar.accessibilityLabel = "Search"
        return controller
    }()

    private lazy var optionsButton = FilterMenuButton(accessibilityLabel: "Search Options") { [weak self] in
        self?.makeOptionsMenuElements() ?? []
    }

    // Floating strip under the navigation bar: the collapsible summary/filter
    // chips row, plus a sticky header naming the Space whose results are
    // scrolling beneath it.
    private let headerStack = UIStackView()
    private let statusWrapper = UIView()
    private let stickyContainer = UIView()
    private let stickyHeader = SpaceSearchSectionHeaderView()
    private var stickyLeadingConstraint: NSLayoutConstraint!
    private var stickyTrailingConstraint: NSLayoutConstraint!
    private var stickySectionIndex: Int?
    private var stickyBackground: UIVisualEffectView?
    private let statusContainer = UIStackView()
    private let summaryRow = UIStackView()
    private let activityIndicator = UIActivityIndicatorView(style: .medium)
    private let summaryLabel = UILabel()
    private let chipsScrollView = UIScrollView()
    private let chipsStack = UIStackView()

    private var collectionView: OverlayHostingCollectionView!
    private var dataSource: UICollectionViewDiffableDataSource<SearchSection, SearchRow>!
    private let emptyStateView = UIContentUnavailableView(configuration: .empty())

    init(store: NotesStore) {
        self.store = store
        super.init(nibName: nil, bundle: nil)
        title = "Search"
        // Large at rest, collapsing to an inline "Search" title while scrolling
        // (matching Files).
        navigationItem.largeTitleDisplayMode = .automatic
        // Navigation item chrome is set up before the view loads: attaching the
        // search controller from viewDidLoad makes UIKit lay the stretching
        // large title out beneath the search field on pull-down.
        configureSearchField()
        updateRightBarButtonItems()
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

    /// The results list is the root view. UIKit only lays out a stretching
    /// large title correctly (above the stacked search bar on pull-down) when
    /// the scroll view it tracks is the view controller's own view.
    override func loadView() {
        collectionView = OverlayHostingCollectionView(frame: .zero, collectionViewLayout: makeLayout())
        view = collectionView
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground

        configureHeaderControls()
        configureCollectionView()
        configureEmptyStateView()
        configureHeaderOverlay()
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

        if !searchQuery.isEmpty && workspaceChanged {
            scheduleSearch(debounced: false)
        } else if searchQuery.isEmpty {
            updateEmptyState()
        }
    }

    // MARK: - Public API & Testing Hooks

    /// Activates the search field and shows the keyboard (re-tapping the
    /// Search tab while it is already selected).
    func focusSearchField() {
        loadViewIfNeeded()
        searchController.searchBar.becomeFirstResponder()
    }

    /// Testing hook: the menu built for a result with `actions`, including the
    /// Bookmark section for `bookmarkPath`.
    func resultMenuForTesting(actions: [UIAction] = [], bookmarkPath: String?) -> UIMenu {
        makeResultMenu(actions, bookmarkPath: bookmarkPath)
    }

    /// Testing hook to run a query immediately without waiting for the typing debounce.
    func runGlobalSearchForTesting(
        query: String,
        caseSensitive: Bool = false,
        wholeWord: Bool = false,
        useRegex: Bool = false,
        currentSpaceOnly: Bool = false,
        fileTypes: Set<FileTypeFilter> = []
    ) async -> MultiSpaceSearchResponseDto {
        self.searchQuery = query
        self.caseSensitive = caseSensitive
        self.wholeWord = wholeWord
        self.useRegex = useRegex
        self.currentSpaceOnly = currentSpaceOnly
        self.fileTypes = fileTypes

        let response = await store.searchAllSpaces(
            query: query,
            options: currentSearchOptions(),
            activeFile: delegate?.searchViewControllerActiveDocumentPath(self),
            currentSpaceOnly: currentSpaceOnly,
            fileKinds: currentFileKinds()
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

    var optionsMenuForTesting: UIMenu {
        optionsButton.currentMenuForTesting
    }

    var optionsButtonIsActiveForTesting: Bool {
        optionsButton.isActive
    }

    var filterChipTitlesForTesting: [String] {
        chipsStack.arrangedSubviews.compactMap { ($0 as? UIButton)?.configuration?.title }
    }

    var emptyStateForTesting: UIContentUnavailableConfiguration? {
        emptyStateView.isHidden ? nil : emptyStateView.configuration as? UIContentUnavailableConfiguration
    }

    // MARK: - Configuration

    /// Pins the search field under the large title. On iOS 26+ the search tab
    /// would otherwise move it into the floating tab bar.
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

    /// Keeps the options button at the trailing edge with the tabs button
    /// beside it, matching Files.
    private func updateRightBarButtonItems() {
        let items = [optionsButton.barButtonItem] + (tabsButton.map { [$0] } ?? [])
        let current = navigationItem.rightBarButtonItems ?? []
        let changed = current.count != items.count || zip(current, items).contains { $0 !== $1 }
        if changed {
            navigationItem.rightBarButtonItems = items
        }
        updateOptionsBarButton()
    }

    private func updateOptionsBarButton() {
        optionsButton.setActive(hasActiveFilters)
    }

    private func makeOptionsMenuElements() -> [UIMenuElement] {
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

        let fileTypesMenu = FileTypeFilter.makeMenu(
            selection: fileTypes,
            onToggle: { [weak self] type in self?.toggleFileType(type) },
            onShowAll: { [weak self] in self?.clearFileTypes() }
        )

        var children: [UIMenuElement] = [matchOptionsMenu, spacesMenu, fileTypesMenu]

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

        return children
    }

    private func configureHeaderControls() {
        headerStack.axis = .vertical
        headerStack.spacing = 0
        headerStack.preservesSuperviewLayoutMargins = true
        headerStack.setContentHuggingPriority(.required, for: .vertical)
        headerStack.setContentCompressionResistancePriority(.required, for: .vertical)
        collectionView.addSubview(headerStack)
        collectionView.overlayView = headerStack
        collectionView.onLayoutSubviews = { [weak self] in
            self?.layoutHeaderOverlay()
        }

        statusContainer.axis = .vertical
        statusContainer.spacing = 6
        statusContainer.isHidden = true
        statusContainer.isLayoutMarginsRelativeArrangement = true
        statusContainer.preservesSuperviewLayoutMargins = true
        statusContainer.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 4, leading: 0, bottom: 8, trailing: 0)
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

        // Sticky Space header. Clipped so the next Space can push it up and out.
        stickyContainer.clipsToBounds = true
        stickyContainer.isHidden = true
        stickyHeader.translatesAutoresizingMaskIntoConstraints = false
        stickyContainer.addSubview(stickyHeader)
        stickyLeadingConstraint = stickyHeader.leadingAnchor.constraint(equalTo: stickyContainer.leadingAnchor, constant: 20)
        stickyTrailingConstraint = stickyContainer.trailingAnchor.constraint(equalTo: stickyHeader.trailingAnchor, constant: 20)
        NSLayoutConstraint.activate([
            stickyHeader.topAnchor.constraint(equalTo: stickyContainer.topAnchor),
            // Extra room below so the scroll edge blur finishes past the text.
            stickyHeader.bottomAnchor.constraint(equalTo: stickyContainer.bottomAnchor, constant: -6),
            stickyLeadingConstraint,
            stickyTrailingConstraint,
        ])
        headerStack.addArrangedSubview(stickyContainer)
    }

    private func makeLayout() -> UICollectionViewCompositionalLayout {
        UICollectionViewCompositionalLayout { [weak self] sectionIndex, environment in
            let sectionID = self?.dataSource.sectionIdentifier(for: sectionIndex)

            var listConfig = UICollectionLayoutListConfiguration(appearance: .insetGrouped)
            if case .otherSpacesDivider = sectionID {
                listConfig.showsSeparators = false
            } else {
                listConfig.showsSeparators = true
            }

            let section = NSCollectionLayoutSection.list(using: listConfig, layoutEnvironment: environment)

            if let sectionID {
                switch sectionID {
                case .openSpaceEmptyNotice:
                    section.contentInsets.top = 6
                    section.contentInsets.bottom = 6
                case .otherSpacesDivider:
                    section.contentInsets.top = 0
                    section.contentInsets.bottom = 0
                case .space(let info):
                    let headerSize = NSCollectionLayoutSize(
                        widthDimension: .fractionalWidth(1.0),
                        heightDimension: .estimated(info.isOpenSpace ? 50 : 44)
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
    }

    private func configureCollectionView() {
        // Full-bleed under the navigation bar, which tracks this list: rows
        // scroll beneath its translucent edge, and the large title collapses
        // to an inline "Search" while scrolling.
        collectionView.backgroundColor = .systemGroupedBackground
        collectionView.alwaysBounceVertical = true
        collectionView.keyboardDismissMode = .onDrag
        collectionView.delegate = self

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

        let otherSpacesDividerRegistration = UICollectionView.CellRegistration<SearchOtherSpacesDividerCell, (Int, Bool)> { cell, _, payload in
            let (count, showsLine) = payload
            cell.configure(otherSpacesCount: count, showsLine: showsLine)
        }

        let headerRegistration = UICollectionView.SupplementaryRegistration<SpaceSearchSectionHeaderView>(
            elementKind: SpaceSearchSectionHeaderView.elementKind
        ) { [weak self] headerView, _, indexPath in
            guard let self else { return }
            self.configureSectionHeader(headerView, at: indexPath)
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
            case .otherSpacesDivider(let count, let showsLine):
                return collectionView.dequeueConfiguredReusableCell(
                    using: otherSpacesDividerRegistration,
                    for: indexPath,
                    item: (count, showsLine)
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
        // As the list's background view it stays put while the list scrolls.
        collectionView.backgroundView = emptyStateView
    }

    /// Floats the status strip and sticky Space header over the results. On
    /// iOS 26+ they join the navigation bar's scroll edge effect, so rows
    /// passing beneath them blur like they do under the bar itself; earlier
    /// versions get a material background while the list is scrolled.
    private func configureHeaderOverlay() {
        if #available(iOS 26.0, *) {
            let interaction = UIScrollEdgeElementContainerInteraction()
            interaction.scrollView = collectionView
            interaction.edge = .top
            headerStack.addInteraction(interaction)
        } else {
            let background = UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterial))
            background.translatesAutoresizingMaskIntoConstraints = false
            background.isUserInteractionEnabled = false
            background.isHidden = true
            headerStack.insertSubview(background, at: 0)
            NSLayoutConstraint.activate([
                background.topAnchor.constraint(equalTo: headerStack.topAnchor),
                background.leadingAnchor.constraint(equalTo: headerStack.leadingAnchor),
                background.trailingAnchor.constraint(equalTo: headerStack.trailingAnchor),
                background.bottomAnchor.constraint(equalTo: headerStack.bottomAnchor),
            ])
            stickyBackground = background
        }
    }

    /// Pins the floating strip just below the navigation bar (it lives inside
    /// the scrolling list, so it is re-positioned on every scroll), and keeps
    /// the first row below the status strip while that is showing. The
    /// navigation bar's own height comes from the automatic safe-area inset.
    private func layoutHeaderOverlay() {
        let bounds = collectionView.bounds
        let size = headerStack.systemLayoutSizeFitting(
            CGSize(width: bounds.width, height: 0),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel
        )
        let frame = CGRect(
            x: bounds.minX,
            y: bounds.minY + collectionView.safeAreaInsets.top,
            width: bounds.width,
            height: size.height
        )
        if headerStack.frame != frame {
            headerStack.frame = frame
            headerStack.layoutIfNeeded()
        }

        let topInset = statusContainer.isHidden ? 0 : statusContainer.frame.height
        guard abs(collectionView.contentInset.top - topInset) > 0.5 else { return }
        let wasAtTop = collectionView.contentOffset.y <= -collectionView.adjustedContentInset.top + 0.5
        collectionView.contentInset.top = topInset
        collectionView.verticalScrollIndicatorInsets.top = topInset
        if wasAtTop {
            collectionView.contentOffset.y = -collectionView.adjustedContentInset.top
        }
    }

    /// Top edge of a section in content coordinates: its Space header, or its
    /// first row for header-less sections.
    private func sectionTopY(_ sectionIndex: Int, id: SearchSection) -> CGFloat? {
        let layout = collectionView.collectionViewLayout
        let indexPath = IndexPath(item: 0, section: sectionIndex)
        if case .space = id {
            return layout.layoutAttributesForSupplementaryView(
                ofKind: SpaceSearchSectionHeaderView.elementKind,
                at: indexPath
            )?.frame.minY
        }
        guard collectionView.numberOfItems(inSection: sectionIndex) > 0 else { return nil }
        return layout.layoutAttributesForItem(at: indexPath)?.frame.minY
    }

    /// Shows a floating copy of the header for the Space whose results are
    /// scrolling under the navigation bar, pushed up by the next section as it
    /// arrives. The in-list header it stands in for is hidden meanwhile so its
    /// text never shows twice.
    private func updateStickySpaceHeader() {
        guard let collectionView, let dataSource else { return }
        let pinLine = collectionView.contentOffset.y + collectionView.adjustedContentInset.top
        let sections = dataSource.snapshot().sectionIdentifiers

        var current: (index: Int, info: SpaceSectionID, headerFrame: CGRect)?
        var nextTop: CGFloat?
        for (index, id) in sections.enumerated() {
            guard let top = sectionTopY(index, id: id) else { continue }
            if top < pinLine - 0.5 {
                if case .space(let info) = id,
                   let frame = collectionView.collectionViewLayout.layoutAttributesForSupplementaryView(
                       ofKind: SpaceSearchSectionHeaderView.elementKind,
                       at: IndexPath(item: 0, section: index)
                   )?.frame
                {
                    current = (index, info, frame)
                } else {
                    current = nil
                }
            } else {
                nextTop = top
                break
            }
        }

        if let current, let spaceResult = spaceResultsByPath[current.info.spacePath] {
            if stickySectionIndex != current.index || stickyContainer.isHidden {
                stickyHeader.configure(
                    spaceName: spaceResult.spaceName,
                    icon: spaceResult.icon,
                    isOpenSpace: spaceResult.isOpenSpace,
                    isCollapsed: collapsedSpacePaths.contains(spaceResult.spacePath),
                    bookmarkManager: store.bookmarkManager
                ) { [weak self] in
                    self?.toggleSpaceCollapsed(spacePath: spaceResult.spacePath)
                }
            }
            stickyLeadingConstraint.constant = current.headerFrame.minX
            stickyTrailingConstraint.constant = collectionView.bounds.width - current.headerFrame.maxX
            stickySectionIndex = current.index
            stickyContainer.isHidden = false

            let height = current.headerFrame.height + 6
            let push = nextTop.map { min(0, $0 - (pinLine + height)) } ?? 0
            stickyHeader.transform = CGAffineTransform(translationX: 0, y: push)
        } else {
            stickySectionIndex = nil
            stickyContainer.isHidden = true
            stickyHeader.transform = .identity
        }

        let isScrolled = collectionView.contentOffset.y > -collectionView.adjustedContentInset.top + 0.5
        stickyBackground?.isHidden = !isScrolled || headerStack.bounds.height < 1

        for indexPath in collectionView.indexPathsForVisibleSupplementaryElements(
            ofKind: SpaceSearchSectionHeaderView.elementKind
        ) {
            collectionView.supplementaryView(
                forElementKind: SpaceSearchSectionHeaderView.elementKind,
                at: indexPath
            )?.alpha = indexPath.section == stickySectionIndex ? 0 : 1
        }
    }

    private func configureSectionHeader(_ headerView: SpaceSearchSectionHeaderView, at indexPath: IndexPath) {
        guard let sectionID = dataSource.sectionIdentifier(for: indexPath.section),
              case .space(let info) = sectionID,
              let spaceResult = spaceResultsByPath[info.spacePath]
        else { return }

        headerView.configure(
            spaceName: spaceResult.spaceName,
            icon: spaceResult.icon,
            isOpenSpace: spaceResult.isOpenSpace,
            isCollapsed: collapsedSpacePaths.contains(spaceResult.spacePath),
            bookmarkManager: store.bookmarkManager
        ) { [weak self] in
            self?.toggleSpaceCollapsed(spacePath: spaceResult.spacePath)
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
        caseSensitive || wholeWord || useRegex || currentSpaceOnly || !fileTypes.isEmpty
    }

    private func currentFileKinds() -> [EntryKindDto] {
        FileTypeFilter.ordered(fileTypes).map(\.entryKind)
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
        if !searchQuery.isEmpty {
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
        if !searchQuery.isEmpty {
            scheduleSearch(debounced: false)
        } else {
            refreshChromeAndEmptyState()
        }
    }

    func toggleFileType(_ type: FileTypeFilter) {
        if fileTypes.contains(type) {
            fileTypes.remove(type)
        } else {
            fileTypes.insert(type)
        }
        fileTypesDidChange()
    }

    private func clearFileTypes() {
        guard !fileTypes.isEmpty else { return }
        fileTypes.removeAll()
        fileTypesDidChange()
    }

    private func fileTypesDidChange() {
        optionsButton.refreshVisibleMenu()
        updateOptionsBarButton()
        rebuildFilterChips()
        if !searchQuery.isEmpty {
            scheduleSearch(debounced: false)
        } else {
            refreshChromeAndEmptyState()
        }
    }

    private func scheduleSearch(debounced: Bool) {
        searchTask?.cancel()
        store.cancelGlobalSearch()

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
        let fileKinds = currentFileKinds()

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
                currentSpaceOnly: currentSpaceOnly,
                fileKinds: fileKinds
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

        guard let response,
              response.error == nil,
              !response.spaces.isEmpty
        else {
            dataSource.apply(snapshot, animatingDifferences: animated)
            refreshStickySpaceHeaderAfterDataChange()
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

        let otherSpacesCount = response.spaces.filter { !$0.isOpenSpace }.count
        var insertedOtherSpacesDivider = false

        for spaceResult in response.spaces {
            // "OTHER SPACES" banner above the first non-open Space, as its own
            // row so it scrolls away rather than sticking with the Space header.
            if !spaceResult.isOpenSpace, !insertedOtherSpacesDivider {
                insertedOtherSpacesDivider = true
                let showsLine = snapshot.numberOfSections > 0
                snapshot.appendSections([.otherSpacesDivider])
                snapshot.appendItems(
                    [.otherSpacesDivider(count: otherSpacesCount, showsLine: showsLine)],
                    toSection: .otherSpacesDivider
                )
            }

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
        refreshStickySpaceHeaderAfterDataChange()
    }

    private func refreshStickySpaceHeaderAfterDataChange() {
        stickySectionIndex = nil
        collectionView.layoutIfNeeded()
        updateStickySpaceHeader()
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
            ) as? SpaceSearchSectionHeaderView else { continue }
            configureSectionHeader(headerView, at: indexPath)
        }
        stickySectionIndex = nil
        updateStickySpaceHeader()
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
        let hasRegexError = !searchQuery.isEmpty && latestResponse?.error != nil
        let showSummaryRow = isSearching || hasRegexError
        let showStatus = showSummaryRow || hasActiveFilters
        statusContainer.isHidden = !showStatus
        guard showStatus else {
            activityIndicator.stopAnimating()
            summaryRow.isHidden = true
            summaryLabel.text = nil
            return
        }

        if isSearching {
            activityIndicator.startAnimating()
            summaryRow.isHidden = false
            summaryLabel.text = "Searching…"
            summaryLabel.textColor = .secondaryLabel
        } else if let error = latestResponse?.error, !searchQuery.isEmpty {
            activityIndicator.stopAnimating()
            summaryRow.isHidden = false
            summaryLabel.text = error
            summaryLabel.textColor = .systemRed
        } else {
            activityIndicator.stopAnimating()
            summaryRow.isHidden = true
            summaryLabel.text = nil
        }
    }

    private func rebuildFilterChips() {
        for arranged in chipsStack.arrangedSubviews {
            chipsStack.removeArrangedSubview(arranged)
            arranged.removeFromSuperview()
        }

        guard hasActiveFilters else {
            chipsScrollView.isHidden = true
            return
        }

        if currentSpaceOnly {
            let label = currentOpenSpaceName() ?? "Current Space"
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
        for type in FileTypeFilter.ordered(fileTypes) {
            chipsStack.addArrangedSubview(makeFilterChip(title: type.title) { [weak self] in
                self?.toggleFileType(type)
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

    /// The results list is the root view (its background view hosts the empty
    /// state), so it is never hidden: hiding it would blank the whole screen.
    /// Instead, states without results make sure no stale rows remain.
    private func setResultsVisible(_ visible: Bool) {
        guard !visible, dataSource.snapshot().numberOfSections > 0 else { return }
        dataSource.apply(NSDiffableDataSourceSnapshot<SearchSection, SearchRow>(), animatingDifferences: false)
        refreshStickySpaceHeaderAfterDataChange()
    }

    private func updateEmptyState() {
        if searchQuery.isEmpty {
            setResultsVisible(false)
            emptyStateView.isHidden = false
            emptyStateView.configuration = makeIdleGlobalEmptyConfiguration()
            return
        }

        if let error = latestResponse?.error {
            setResultsVisible(false)
            emptyStateView.isHidden = false
            var configuration = UIContentUnavailableConfiguration.empty()
            configuration.image = UIImage(systemName: "exclamationmark.triangle")
            configuration.text = "Invalid Pattern"
            configuration.secondaryText = error
            emptyStateView.configuration = configuration
            return
        }

        if let response = latestResponse, !response.spaces.isEmpty {
            setResultsVisible(true)
            emptyStateView.isHidden = true
            return
        }

        if isSearching {
            setResultsVisible(false)
            emptyStateView.isHidden = false
            var configuration = UIContentUnavailableConfiguration.loading()
            configuration.text = "Searching Spaces…"
            emptyStateView.configuration = configuration
            return
        }

        // No results
        setResultsVisible(false)
        emptyStateView.isHidden = false
        var configuration = UIContentUnavailableConfiguration.search()
        configuration.text = "No Results for \"\(searchQuery)\""
        if !fileTypes.isEmpty {
            let types = FileTypeFilter.listDescription(fileTypes)
            if currentSpaceOnly, let openName = currentOpenSpaceName() {
                configuration.secondaryText = "No matching \(types) files in \(openName)."
            } else {
                configuration.secondaryText = "No matching \(types) files."
            }
            var actionConfig = UIButton.Configuration.tinted()
            actionConfig.title = "Show All File Types"
            actionConfig.cornerStyle = .capsule
            configuration.button = actionConfig
            configuration.buttonProperties.primaryAction = UIAction { [weak self] _ in
                self?.clearFileTypes()
            }
        } else if currentSpaceOnly, let openName = currentOpenSpaceName() {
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

        let openName = currentOpenSpaceName()

        if openName == nil {
            configuration.text = "No Spaces Yet"
            configuration.secondaryText = "Open or create a Space in Files to search across your notes and folders."
        } else if currentSpaceOnly, let openName {
            configuration.text = "Search in \(openName)"
            configuration.secondaryText = "Find files, folders, and text in \(openName)."
        } else {
            configuration.text = "Search Across Spaces"
            configuration.secondaryText = "Find files, folders, and text across your Spaces."
        }

        return configuration
    }

    private func currentSearchPlaceholder() -> String {
        if currentSpaceOnly, let openName = currentOpenSpaceName() {
            return "Search in \(openName)…"
        }
        return "Search in Spaces…"
    }

    /// Reads the active Space's display name from in-memory controller state
    /// without resolving security-scoped bookmarks or touching disk on the main thread.
    private func currentOpenSpaceName() -> String? {
        guard let activePath = store.activeWorkspace(), !activePath.isEmpty else {
            return nil
        }
        let name = URL(fileURLWithPath: activePath).lastPathComponent
        return name.isEmpty ? nil : name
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
        guard !isPreservingQueryOnDeactivate else { return }
        let nextQuery = searchController.searchBar.text ?? ""
        guard nextQuery != searchQuery else { return }
        searchQuery = nextQuery
        scheduleSearch(debounced: !nextQuery.isEmpty)
    }

    func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
        searchBar.resignFirstResponder()
        searchQuery = searchBar.text ?? ""
        scheduleSearch(debounced: false)
    }

    func searchBarCancelButtonClicked(_ searchBar: UISearchBar) {
        searchQuery = ""
        scheduleSearch(debounced: false)
    }

    /// Once the keyboard goes away (scrolling, tapping a result, Search key),
    /// leave the search controller's active state but keep the query and its
    /// results. UIKit hides the navigation bar's title while search is active,
    /// so this lets the inline "Search" title show while browsing results.
    /// Deferred a turn so a Cancel tap, which also ends editing, deactivates
    /// (and clears) through UIKit first.
    func searchBarTextDidEndEditing(_ searchBar: UISearchBar) {
        DispatchQueue.main.async { [weak self] in
            self?.deactivateSearchPreservingQuery()
        }
    }

    private func deactivateSearchPreservingQuery() {
        guard searchController.isActive, !searchController.searchBar.isFirstResponder else { return }
        let text = searchController.searchBar.text
        isPreservingQueryOnDeactivate = true
        searchController.isActive = false
        searchController.searchBar.text = text
        isPreservingQueryOnDeactivate = false
    }
}

// MARK: - UICollectionViewDelegate

extension SearchViewController: UICollectionViewDelegate {
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        updateStickySpaceHeader()
    }

    func collectionView(
        _ collectionView: UICollectionView,
        willDisplaySupplementaryView view: UICollectionReusableView,
        forElementKind elementKind: String,
        at indexPath: IndexPath
    ) {
        view.alpha = indexPath.section == stickySectionIndex ? 0 : 1
    }

    func collectionView(_ collectionView: UICollectionView, shouldHighlightItemAt indexPath: IndexPath) -> Bool {
        guard let row = dataSource.itemIdentifier(for: indexPath) else { return false }
        switch row {
        case .openSpaceEmptyNotice, .otherSpacesDivider:
            return false
        default:
            break
        }
        return true
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: true)
        guard let row = dataSource.itemIdentifier(for: indexPath) else { return }

        dismissKeyboardPreservingQuery()

        switch row {
        case .openSpaceEmptyNotice, .otherSpacesDivider:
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

    /// "Open in New Tab" for files that open in tabs (notes, canvases, images, videos).
    private func makeOpenInNewTabAction(entry: FileEntryDto, spacePath: String, highlightRange: NSRange?) -> UIAction? {
        guard store.canOpenInTab(path: entry.path) else { return nil }
        return UIAction(
            title: "Open in New Tab",
            image: UIImage(systemName: "plus.square.on.square")
        ) { [weak self] _ in
            guard let self else { return }
            self.dismissKeyboardPreservingQuery()
            self.delegate?.searchViewController(
                self,
                didRequestOpenInNewTab: entry,
                inSpacePath: spacePath,
                highlightRange: highlightRange
            )
        }
    }

    /// A result's menu, with Bookmark / Remove Bookmark in its own section like the
    /// Files menu. Files in any Space can be bookmarked; folders cannot.
    private func makeResultMenu(_ actions: [UIAction], bookmarkPath: String?) -> UIMenu {
        var children: [UIMenuElement] = actions
        if let bookmarkPath, !bookmarkPath.isEmpty,
           let bookmark = BookmarkMenuAction.make(store: store, path: bookmarkPath, presenter: self)
        {
            children.append(UIMenu(options: .displayInline, children: [bookmark]))
        }
        return UIMenu(children: children)
    }

    func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfigurationForItemAt indexPath: IndexPath,
        point: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard let row = dataSource.itemIdentifier(for: indexPath) else { return nil }

        switch row {
        case .openSpaceEmptyNotice, .otherSpacesDivider:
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
                    actions.append(FilesAppRevealer.makeAction(forPath: item.path, isDirectory: true))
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
                    if let newTab = self.makeOpenInNewTabAction(entry: entry, spacePath: spacePath, highlightRange: nil) {
                        actions.append(newTab)
                    }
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
                    actions.append(FilesAppRevealer.makeAction(forPath: item.path))
                }
                actions.append(UIAction(
                    title: "Copy Path",
                    image: UIImage(systemName: "doc.on.doc")
                ) { _ in
                    UIPasteboard.general.string = item.path
                })
                return self.makeResultMenu(actions, bookmarkPath: item.isDir ? nil : item.path)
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
                    if let newTab = self.makeOpenInNewTabAction(entry: entry, spacePath: spacePath, highlightRange: nil) {
                        actions.append(newTab)
                    }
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
                    actions.append(FilesAppRevealer.makeAction(forPath: path))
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
                return self.makeResultMenu(actions, bookmarkPath: group.path)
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
                    if let newTab = self.makeOpenInNewTabAction(entry: entry, spacePath: spacePath, highlightRange: range) {
                        actions.append(newTab)
                    }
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
                return self.makeResultMenu(actions, bookmarkPath: filePath)
            }
        }
    }
}

// MARK: - Overlay Hosting Collection View

/// Collection view that keeps one overlay subview on top of its cells and lets
/// its owner re-position it on every layout pass (each scroll step).
final class OverlayHostingCollectionView: UICollectionView {
    weak var overlayView: UIView?
    var onLayoutSubviews: (() -> Void)?

    override func layoutSubviews() {
        super.layoutSubviews()
        onLayoutSubviews?()
        if let overlayView, subviews.last !== overlayView {
            bringSubviewToFront(overlayView)
        }
    }
}
