import UIKit

/// App root: a system tab bar controller that hosts the main navigation sections.
///
/// On iOS 26 and later UIKit renders the tab bar as floating Liquid Glass chrome and
/// always places the search tab at the trailing end. The bar minimizes while content
/// scrolls down so file lists stay in focus, and documents opened on iPhone hide it.
///
/// - Files: the adaptive Space folder contents → document split view, with
///   document tabs (`MainSplitViewController`, tab overview, Open Quickly).
/// - Search: Global Search across Spaces (`SearchViewController`). Document
///   Search is the editor's own Find (`NoteFindSession`).
/// - Bookmarks: the active Space's bookmarked files (`BookmarksViewController`).
///   Bookmarked documents open inside this tab, so Back returns to Bookmarks.
///   Search results do the same (`TabDocumentNavigator`). "Open in New Tab" in
///   either opens the file in a Files tab instead.
/// - Settings: app preferences backed by `SettingsDto` (`SettingsViewController`).
///
/// Section names must match the desktop panels (Files, Global Search,
/// Bookmarks, Settings).
/// Top-level sections hosted by `RootTabBarController`.
enum AppSection: Equatable {
    case files
    case search
    case bookmarks
    case settings
}

final class RootTabBarController: UITabBarController {
    private enum TabID: String {
        case files
        case bookmarks
        case settings
    }

    let filesController: MainSplitViewController
    let searchViewController: SearchViewController
    /// Opens Search results in the Search tab's stack, so Back returns to the results.
    let searchDocumentNavigator: TabDocumentNavigator
    let bookmarksViewController: BookmarksViewController
    let settingsViewController: SettingsViewController
    private let searchController: UINavigationController
    private let bookmarksController: UINavigationController
    private let settingsController: UINavigationController

    init(store: NotesStore) {
        self.filesController = MainSplitViewController(store: store)
        self.searchViewController = SearchViewController(store: store)
        self.searchController = Self.makeNavigation(root: searchViewController)
        self.searchDocumentNavigator = TabDocumentNavigator(store: store, host: searchViewController)
        self.bookmarksViewController = BookmarksViewController(store: store)
        self.bookmarksController = Self.makeNavigation(root: bookmarksViewController)
        self.settingsViewController = SettingsViewController(store: store)
        self.settingsController = Self.makeNavigation(root: settingsViewController)
        super.init(nibName: nil, bundle: nil)
        self.searchViewController.delegate = self
        self.bookmarksViewController.delegate = self
        self.filesController.currentAppSection = { [weak self] in
            self?.currentSection ?? .files
        }
        self.filesController.onSelectAppSection = { [weak self] section in
            self?.selectSection(section)
        }
        let makeTabsButton: () -> UIBarButtonItem? = { [weak files = self.filesController] in
            files?.makeTabsButton()
        }
        self.searchViewController.makeTabsButton = makeTabsButton
        self.bookmarksViewController.makeTabsButton = makeTabsButton
        connectDocumentStacks()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        delegate = self

        if #available(iOS 18.0, *) {
            configureTabs()
        } else {
            configureLegacyTabs()
        }

        if #available(iOS 26.0, *) {
            tabBarMinimizeBehavior = .onScrollDown
        }
    }

    @available(iOS 18.0, *)
    private func configureTabs() {
        let files = UITab(
            title: "Files",
            image: UIImage(systemName: "folder.fill"),
            identifier: TabID.files.rawValue
        ) { [filesController] _ in filesController }

        let search = UISearchTab { [searchController] _ in searchController }

        let bookmarks = UITab(
            title: "Bookmarks",
            image: UIImage(systemName: "bookmark.fill"),
            identifier: TabID.bookmarks.rawValue
        ) { [bookmarksController] _ in bookmarksController }

        let settings = UITab(
            title: "Settings",
            image: UIImage(systemName: "gearshape.fill"),
            identifier: TabID.settings.rawValue
        ) { [settingsController] _ in settingsController }

        // The Files split view already provides its own sidebar on iPad, so keep a
        // plain tab bar there instead of the tab sidebar.
        mode = .tabBar
        tabs = [files, search, bookmarks, settings]
    }

    private func configureLegacyTabs() {
        filesController.tabBarItem = UITabBarItem(
            title: "Files",
            image: UIImage(systemName: "folder"),
            selectedImage: UIImage(systemName: "folder.fill")
        )
        searchController.tabBarItem = UITabBarItem(tabBarSystemItem: .search, tag: 0)
        bookmarksController.tabBarItem = UITabBarItem(
            title: "Bookmarks",
            image: UIImage(systemName: "bookmark"),
            selectedImage: UIImage(systemName: "bookmark.fill")
        )
        settingsController.tabBarItem = UITabBarItem(
            title: "Settings",
            image: UIImage(systemName: "gearshape"),
            selectedImage: UIImage(systemName: "gearshape.fill")
        )
        viewControllers = [filesController, searchController, bookmarksController, settingsController]
    }

    /// A note is open in at most one tab, so two `NoteSession`s never edit one
    /// file: before a tab opens a note, the other tabs close their editor for it.
    private func connectDocumentStacks() {
        let files = filesController
        let bookmarks = bookmarksViewController.documentNavigator
        let search = searchDocumentNavigator
        files.onWillOpenNote = { [weak bookmarks, weak search] path in
            bookmarks?.releaseNote(atPath: path)
            search?.releaseNote(atPath: path)
        }
        bookmarks.onWillOpenNote = { [weak files, weak search] path in
            files?.releaseNote(atPath: path)
            search?.releaseNote(atPath: path)
        }
        search.onWillOpenNote = { [weak files, weak bookmarks] path in
            files?.releaseNote(atPath: path)
            bookmarks?.releaseNote(atPath: path)
        }
        // "Open in New Tab" from a canvas opened in Bookmarks or Search opens a Files tab.
        let openInNewTab: (FileEntryDto, String) -> Void = { [weak self] entry, spacePath in
            guard let self else { return }
            self.switchToFilesTab()
            self.filesController.openSearchResultFile(entry, inSpacePath: spacePath, highlightRange: nil, placement: .newTab)
        }
        bookmarks.onOpenInNewTab = openInNewTab
        search.onOpenInNewTab = openInNewTab
    }

    private static func makeNavigation(root: UIViewController) -> UINavigationController {
        let navigation = UINavigationController(rootViewController: root)
        navigation.navigationBar.prefersLargeTitles = true
        return navigation
    }

    var currentSection: AppSection {
        if #available(iOS 18.0, *) {
            if selectedTab is UISearchTab {
                return .search
            }
            switch selectedTab?.identifier {
            case TabID.bookmarks.rawValue: return .bookmarks
            case TabID.settings.rawValue: return .settings
            default: return .files
            }
        } else {
            switch selectedIndex {
            case 1: return .search
            case 2: return .bookmarks
            case 3: return .settings
            default: return .files
            }
        }
    }

    func selectSection(_ section: AppSection) {
        if currentSection != section {
            if #available(iOS 18.0, *) {
                let target: UITab?
                switch section {
                case .files:
                    target = tabs.first { $0.identifier == TabID.files.rawValue }
                case .search:
                    target = tabs.first { $0 is UISearchTab }
                case .bookmarks:
                    target = tabs.first { $0.identifier == TabID.bookmarks.rawValue }
                case .settings:
                    target = tabs.first { $0.identifier == TabID.settings.rawValue }
                }
                if let target {
                    selectedTab = target
                }
            } else {
                switch section {
                case .files: selectedIndex = 0
                case .search: selectedIndex = 1
                case .bookmarks: selectedIndex = 2
                case .settings: selectedIndex = 3
                }
            }
        }
        // Keep the root tab bar visible when switching to a section showing its
        // root screen (e.g. from a document tab on iPhone to Search/Bookmarks).
        let documentVisible: Bool
        switch section {
        case .search:
            documentVisible = searchController.topViewController !== searchViewController
        case .bookmarks:
            documentVisible = bookmarksController.topViewController !== bookmarksViewController
        case .files, .settings:
            documentVisible = false
        }
        if !documentVisible {
            updateRootTabBarVisibility(documentVisible: false, animated: false)
        }
    }

    private func switchToFilesTab() {
        selectSection(.files)
    }
}

extension RootTabBarController: SearchViewControllerDelegate {
    func searchViewControllerActiveDocumentPath(_ controller: SearchViewController) -> String? {
        searchDocumentNavigator.openDocumentPath ?? filesController.activeDocumentPath
    }

    func searchViewController(
        _ controller: SearchViewController,
        didSelectFolderAt path: String,
        inSpacePath spacePath: String
    ) {
        switchToFilesTab()
        filesController.navigateToFolder(at: path, inSpacePath: spacePath)
    }

    func searchViewController(
        _ controller: SearchViewController,
        didSelectFile entry: FileEntryDto,
        inSpacePath spacePath: String,
        highlightRange: NSRange?
    ) {
        // Open in the Search tab so Back returns to the results.
        searchDocumentNavigator.open(entry, inSpacePath: spacePath, highlightRange: highlightRange)
    }

    func searchViewController(
        _ controller: SearchViewController,
        didRequestOpenInNewTab entry: FileEntryDto,
        inSpacePath spacePath: String,
        highlightRange: NSRange?
    ) {
        switchToFilesTab()
        filesController.openSearchResultFile(entry, inSpacePath: spacePath, highlightRange: highlightRange, placement: .newTab)
    }

    func searchViewController(
        _ controller: SearchViewController,
        didRequestRevealFileAt path: String,
        inSpacePath spacePath: String
    ) {
        switchToFilesTab()
        filesController.revealFileInBrowser(at: path, inSpacePath: spacePath)
    }
}

extension RootTabBarController: BookmarksViewControllerDelegate {
    func bookmarksViewController(
        _ controller: BookmarksViewController,
        didRequestOpenInNewTab entry: FileEntryDto,
        inSpacePath spacePath: String
    ) {
        switchToFilesTab()
        filesController.openSearchResultFile(entry, inSpacePath: spacePath, highlightRange: nil, placement: .newTab)
    }

    func bookmarksViewController(
        _ controller: BookmarksViewController,
        didRequestRevealFileAt path: String,
        inSpacePath spacePath: String
    ) {
        switchToFilesTab()
        filesController.revealFileInBrowser(at: path, inSpacePath: spacePath)
    }
}

extension RootTabBarController: UITabBarControllerDelegate {
    @available(iOS 18.0, *)
    func tabBarController(_ tabBarController: UITabBarController, shouldSelectTab tab: UITab) -> Bool {
        if tab.identifier == TabID.files.rawValue && selectedTab?.identifier == TabID.files.rawValue {
            filesController.popFilesToRoot(animated: true)
        }
        // Re-tapping the already-selected Search tab returns to the results (closing
        // an open result) and focuses the search field.
        if tab is UISearchTab, selectedTab is UISearchTab {
            reselectSearch()
        }
        return true
    }

    func tabBarController(_ tabBarController: UITabBarController, shouldSelect viewController: UIViewController) -> Bool {
        if viewController === filesController && selectedViewController === filesController {
            filesController.popFilesToRoot(animated: true)
        }
        if viewController === searchController && selectedViewController === searchController {
            reselectSearch()
        }
        return true
    }

    private func reselectSearch() {
        if searchController.topViewController !== searchViewController {
            searchController.popToRootViewController(animated: true)
            return
        }
        searchViewController.focusSearchField()
    }
}

extension UIViewController {
    /// Documents get the whole screen on iPhone. Hides the root tab bar while a
    /// document is on screen in a compact-width app and brings it back when the
    /// document leaves. Regular-width (iPad) layouts always keep the tab bar
    /// visible.
    ///
    /// `hidesBottomBarWhenPushed` can't do this because the collapsed split view
    /// pushes the document's column, not the document itself.
    func updateRootTabBarVisibility(documentVisible: Bool, animated: Bool) {
        guard let tabBarController else { return }
        // Compact means the app's own width (iPhone, narrow iPad windows), read
        // from the tab bar controller. Not from the split view: on iPad, a
        // visible tab bar can make the split view compact and a hidden one
        // regular, so deciding from it would hide and show the tab bar in a loop
        // (and collapse and expand the Files split view with it).
        let collapsed = tabBarController.traitCollection.horizontalSizeClass == .compact
        let hide = documentVisible && collapsed
        if #available(iOS 18.0, *) {
            guard tabBarController.isTabBarHidden != hide else { return }
            tabBarController.setTabBarHidden(hide, animated: animated)
        } else {
            tabBarController.tabBar.isHidden = hide
        }
    }
}
