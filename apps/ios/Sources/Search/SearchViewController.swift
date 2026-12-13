import UIKit

/// Root of the Search tab. A segmented switcher picks the scope, matching the
/// desktop's two search panels:
/// - Global: every note and canvas in the Spaces (desktop "Global Search").
/// - Document: the note or canvas open in Files (desktop "Document Search").
///
/// The search field sits under the large title, always visible, with a placeholder
/// that follows the scope. Both scopes show an empty state until search lands in
/// Milestone 5.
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

        /// Matches the desktop panels' field placeholders.
        fileprivate var placeholder: String {
            switch self {
            case .global: "Search in Spaces…"
            case .document: "Find in document…"
            }
        }

        fileprivate var emptyStateImage: String {
            switch self {
            case .global: "magnifyingglass"
            case .document: "doc.text.magnifyingglass"
            }
        }

        fileprivate var emptyStateMessage: String {
            switch self {
            case .global: "Find text across notes and canvases in your Spaces."
            case .document: "Find text in the open note or canvas."
            }
        }
    }

    private(set) var scope: Scope = .global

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

        let searchBar = controller.searchBar
        searchBar.searchBarStyle = .minimal
        searchBar.placeholder = scope.placeholder
        searchBar.autocapitalizationType = .none
        searchBar.autocorrectionType = .no
        searchBar.returnKeyType = .search
        searchBar.accessibilityLabel = "Search"
        return controller
    }()

    private let emptyStateView = UIContentUnavailableView(configuration: .empty())

    init() {
        super.init(nibName: nil, bundle: nil)
        title = "Search"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        navigationItem.largeTitleDisplayMode = .always
        configureSearchField()

        scopeControl.translatesAutoresizingMaskIntoConstraints = false
        emptyStateView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scopeControl)
        view.addSubview(emptyStateView)

        let guide = view.layoutMarginsGuide
        NSLayoutConstraint.activate([
            scopeControl.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            scopeControl.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
            scopeControl.trailingAnchor.constraint(equalTo: guide.trailingAnchor),

            emptyStateView.topAnchor.constraint(equalTo: scopeControl.bottomAnchor),
            emptyStateView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            emptyStateView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            emptyStateView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        updateEmptyState()
    }

    func setScope(_ scope: Scope) {
        guard scope != self.scope else { return }
        self.scope = scope
        if scopeControl.selectedSegmentIndex != scope.rawValue {
            scopeControl.selectedSegmentIndex = scope.rawValue
        }
        searchController.searchBar.placeholder = scope.placeholder
        updateEmptyState()
    }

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

    private func updateEmptyState() {
        var configuration = UIContentUnavailableConfiguration.empty()
        configuration.image = UIImage(systemName: scope.emptyStateImage)
        configuration.text = "Coming Soon"
        configuration.secondaryText = scope.emptyStateMessage
        emptyStateView.configuration = configuration
    }
}
