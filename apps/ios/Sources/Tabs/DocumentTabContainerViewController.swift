import UIKit

/// Hosts one document (editor, media viewer, file details, or an empty tab) in
/// the Files tab's document column and adds the tab chrome around it:
///
/// - the tabs button in the document's navigation bar, and
/// - on iPad in regular width, the tab strip under the navigation bar.
///
/// The document keeps its own navigation item, title, buttons and scroll-edge
/// behavior: the container hands UIKit the document's `navigationItem` and
/// content scroll view. The document fills the container and its safe area grows
/// by the strip's height, so its content starts below the strip.
/// Where a document container's file comes from: a tab, its kind, and the file.
/// Lets the document column rebuild a screen for an entry of the tab's history.
struct DocumentTabSource {
    let tabID: Int32
    let kind: TabKindDto
    let entry: FileEntryDto
}

@MainActor
final class DocumentTabContainerViewController: UIViewController {
    let content: UIViewController
    /// The tab shown, or nil for Home and for files that open outside tabs.
    let tabID: Int32?
    /// Path of the shown file, if any.
    let documentPath: String?
    /// The tab file this screen shows (nil for Home, empty tabs, file details).
    var source: DocumentTabSource?
    /// Runs once, just before the document's view loads (when it first comes on
    /// screen). Screens for earlier files in a tab's history stay unloaded until
    /// you go back to them, so their notes aren't open meanwhile.
    var onWillLoadContent: (() -> Void)?

    private let store: NotesStore
    private weak var actions: DocumentTabActionsDelegate?
    private let tabsButton: UIBarButtonItem
    private(set) var tabStrip: DocumentTabStripView?
    private var stripHeight: NSLayoutConstraint?

    init(
        content: UIViewController,
        tabID: Int32?,
        documentPath: String?,
        store: NotesStore,
        actions: DocumentTabActionsDelegate?,
        tabsButton: UIBarButtonItem
    ) {
        self.content = content
        self.tabID = tabID
        self.documentPath = documentPath
        self.store = store
        self.actions = actions
        self.tabsButton = tabsButton
        super.init(nibName: nil, bundle: nil)
        configureBackAction()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var navigationItem: UINavigationItem {
        content.navigationItem
    }

    override func contentScrollView(for edge: NSDirectionalRectEdge) -> UIScrollView? {
        content.contentScrollView(for: edge)
    }

    override var childForStatusBarStyle: UIViewController? {
        content
    }

    override var childForHomeIndicatorAutoHidden: UIViewController? {
        content
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground

        onWillLoadContent?()
        onWillLoadContent = nil
        addChild(content)
        content.view.frame = view.bounds
        content.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(content.view)
        content.didMove(toParent: self)

        // The document has set up its own buttons by now (in its `viewDidLoad`).
        // The tabs button goes at the trailing end, as in Safari.
        var items = content.navigationItem.rightBarButtonItems ?? []
        items.removeAll { $0 is TabsBarButtonItem }
        content.navigationItem.rightBarButtonItems = [tabsButton] + items

        registerForTraitChanges([UITraitHorizontalSizeClass.self]) { (self: Self, _) in
            self.updateTabStripVisibility()
        }
        updateTabStripVisibility()
    }

    /// The strip shows in regular width: on iPad, where the document column
    /// sits beside the Files list. (A collapsed split view is compact.) Only the
    /// size class decides: asking the split view whether it is collapsed during
    /// layout makes it re-evaluate its columns mid-layout, which breaks its
    /// navigation bars.
    var showsTabStrip: Bool {
        traitCollection.horizontalSizeClass == .regular
    }

    /// Back goes to the previous file in the tab. On iPhone the document column
    /// sits inside the Files stack, and its Back button would otherwise pop the
    /// whole column back to the Files list (the back swipe already goes back
    /// one file). From the column's first file, Back still returns to the list.
    private func configureBackAction() {
        navigationItem.backAction = UIAction { [weak self] _ in
            guard let self, let column = self.navigationController else { return }
            if column.viewControllers.first !== self {
                column.popViewController(animated: true)
            } else {
                column.navigationController?.popViewController(animated: true)
            }
        }
    }

    private func updateTabStripVisibility() {
        guard isViewLoaded else { return }
        let show = showsTabStrip
        if show, tabStrip == nil {
            let strip = DocumentTabStripView(store: store)
            strip.delegate = actions
            strip.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(strip)
            NSLayoutConstraint.activate([
                strip.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
                strip.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                strip.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                strip.heightAnchor.constraint(equalToConstant: DocumentTabStripView.height),
            ])
            tabStrip = strip
        }
        tabStrip?.isHidden = !show
        let inset: CGFloat = show ? DocumentTabStripView.height : 0
        if content.additionalSafeAreaInsets.top != inset {
            content.additionalSafeAreaInsets.top = inset
        }
    }
}

/// The screen of an empty tab: what to do next, and **Open Quickly**.
@MainActor
final class EmptyTabViewController: UIViewController {
    var onOpenQuickly: (() -> Void)?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        navigationItem.largeTitleDisplayMode = .never
        navigationItem.title = "New Tab"

        var configuration = UIContentUnavailableConfiguration.empty()
        configuration.image = UIImage(systemName: "plus.square.on.square")
        configuration.text = "New Tab"
        configuration.secondaryText = "Select a note from the sidebar, open a file, or create a new tab."
        var button = UIButton.Configuration.borderedProminent()
        button.title = "Open Quickly"
        button.image = UIImage(systemName: "magnifyingglass")
        button.imagePadding = 6
        configuration.button = button
        configuration.buttonProperties.primaryAction = UIAction { [weak self] _ in
            self?.onOpenQuickly?()
        }
        contentUnavailableConfiguration = configuration
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        updateRootTabBarVisibility(documentVisible: true, animated: animated)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        updateRootTabBarVisibility(documentVisible: false, animated: animated)
    }
}
