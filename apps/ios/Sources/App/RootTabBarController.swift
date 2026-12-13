import UIKit

/// App root: a system tab bar controller that hosts the main navigation sections.
///
/// On iOS 26 and later UIKit renders the tab bar as floating Liquid Glass chrome and
/// always places the search tab at the trailing end. The bar minimizes while content
/// scrolls down so file lists stay in focus, and documents opened on iPhone hide it.
///
/// - Files: the adaptive Space folder contents → document split view.
/// - Search: Global Search across Spaces (`SearchViewController`). Document
///   Search is the editor's own Find (`NoteFindSession`).
/// - Bookmarks: the active Space's bookmarked files (`BookmarksViewController`).
///   Bookmarked documents open inside this tab, so Back returns to Bookmarks.
///   Search results do the same (`TabDocumentNavigator`).
/// - Settings: placeholder until its Milestone 5 screens land.
///
/// Section names must match the desktop panels (Files, Global Search,
/// Bookmarks, Settings).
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
        self.settingsController = Self.makePlaceholder(
            title: "Settings",
            systemImage: "gearshape",
            message: "Theme, editor, and media preferences will live here."
        )
        super.init(nibName: nil, bundle: nil)
        self.searchViewController.delegate = self
        self.bookmarksViewController.delegate = self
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
    }

    private static func makePlaceholder(
        title: String,
        systemImage: String,
        message: String
    ) -> UINavigationController {
        makeNavigation(root: TabPlaceholderViewController(
            title: title,
            systemImage: systemImage,
            message: message
        ))
    }

    private static func makeNavigation(root: UIViewController) -> UINavigationController {
        let navigation = UINavigationController(rootViewController: root)
        navigation.navigationBar.prefersLargeTitles = true
        return navigation
    }

    private func switchToFilesTab() {
        if #available(iOS 18.0, *) {
            if let filesTab = tabs.first(where: { $0.identifier == TabID.files.rawValue }) {
                selectedTab = filesTab
            }
        } else {
            selectedIndex = 0
        }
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

/// Empty-state screen for tabs whose feature has not been built yet.
private final class TabPlaceholderViewController: UIViewController {
    private let systemImage: String
    private let message: String

    init(title: String, systemImage: String, message: String) {
        self.systemImage = systemImage
        self.message = message
        super.init(nibName: nil, bundle: nil)
        self.title = title
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        navigationItem.largeTitleDisplayMode = .always

        var configuration = UIContentUnavailableConfiguration.empty()
        configuration.image = UIImage(systemName: systemImage)
        configuration.text = "Coming Soon"
        configuration.secondaryText = message
        contentUnavailableConfiguration = configuration
    }
}

extension UIViewController {
    /// Documents get the whole screen on iPhone. Hides the root tab bar while a
    /// document is on screen in a collapsed split view (or pushed in a compact tab)
    /// and brings it back when the document leaves. Expanded (iPad) layouts always
    /// keep the tab bar visible.
    ///
    /// `hidesBottomBarWhenPushed` can't do this because the collapsed split view
    /// pushes the document's column, not the document itself.
    func updateRootTabBarVisibility(documentVisible: Bool, animated: Bool) {
        guard let tabBarController else { return }
        // Documents pushed outside the Files split view (from Bookmarks) count as
        // collapsed on compact widths.
        let collapsed = splitViewController?.isCollapsed
            ?? (tabBarController.traitCollection.horizontalSizeClass == .compact)
        let hide = documentVisible && collapsed
        if #available(iOS 18.0, *) {
            guard tabBarController.isTabBarHidden != hide else { return }
            tabBarController.setTabBarHidden(hide, animated: animated)
        } else {
            tabBarController.tabBar.isHidden = hide
        }
    }
}
