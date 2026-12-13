import UIKit

@MainActor
protocol NoteOutlineDelegate: AnyObject {
    func noteOutline(_ controller: NoteOutlineViewController, jumpTo entry: OutlineEntryDto)
    func noteOutline(_ controller: NoteOutlineViewController, toggleCollapse entry: OutlineEntryDto)
}

/// Outline panel listing the note's headings (`NoteSession.documentOutline`),
/// named and worded like desktop's `OutlinePanel.qml`.
final class NoteOutlineViewController: UITableViewController, UISearchResultsUpdating {
    weak var delegate: NoteOutlineDelegate?

    private var entries: [OutlineEntryDto]
    private var filtered: [OutlineEntryDto] = []
    private let searchController = UISearchController(searchResultsController: nil)
    private var query = ""

    init(entries: [OutlineEntryDto]) {
        self.entries = entries
        super.init(style: .insetGrouped)
        title = "Outline"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "heading")
        navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
        searchController.searchResultsUpdater = self
        searchController.obscuresBackgroundDuringPresentation = false
        searchController.searchBar.placeholder = "Filter headings…"
        navigationItem.searchController = searchController
        navigationItem.hidesSearchBarWhenScrolling = false
        applyFilter()
    }

    func update(entries: [OutlineEntryDto]) {
        self.entries = entries
        applyFilter()
    }

    func updateSearchResults(for searchController: UISearchController) {
        query = searchController.searchBar.text ?? ""
        applyFilter()
    }

    private func applyFilter() {
        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        filtered = needle.isEmpty ? entries : entries.filter { $0.title.lowercased().contains(needle) }
        tableView.reloadData()
        updateEmptyState()
    }

    private func updateEmptyState() {
        guard filtered.isEmpty else {
            contentUnavailableConfiguration = nil
            return
        }
        var config = UIContentUnavailableConfiguration.empty()
        if entries.isEmpty {
            config.image = UIImage(systemName: "list.bullet.indent")
            config.text = "No headings"
            config.secondaryText = "Add # headings to this note to see an outline here."
        } else {
            config.image = UIImage(systemName: "magnifyingglass")
            config.text = "No matching headings"
            var button = UIButton.Configuration.plain()
            button.title = "Clear filter"
            config.button = button
            config.buttonProperties.primaryAction = UIAction { [weak self] _ in
                self?.searchController.searchBar.text = ""
                self?.query = ""
                self?.applyFilter()
            }
        }
        contentUnavailableConfiguration = config
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        filtered.count
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "heading", for: indexPath)
        let entry = filtered[indexPath.row]
        var content = UIListContentConfiguration.cell()
        let displayTitle = entry.title.isEmpty ? "Untitled heading" : entry.title
        content.text = displayTitle
        content.textProperties.font = entry.level <= 2
            ? .preferredFont(forTextStyle: .headline)
            : .preferredFont(forTextStyle: .body)
        content.textProperties.color = entry.title.isEmpty ? .secondaryLabel : .label
        content.textProperties.numberOfLines = 2
        content.secondaryText = "H\(entry.level)"
        content.secondaryTextProperties.color = .tertiaryLabel
        content.directionalLayoutMargins.leading += CGFloat(max(0, entry.depth)) * 16
        content.prefersSideBySideTextAndSecondaryText = true
        cell.contentConfiguration = content
        cell.indentationLevel = 0
        cell.accessibilityLabel = "Heading \(entry.level): \(displayTitle)"
        if entry.collapsible {
            let button = UIButton(type: .system)
            button.setImage(UIImage(systemName: entry.sectionCollapsed ? "chevron.right" : "chevron.down"), for: .normal)
            button.tintColor = .tertiaryLabel
            button.frame = CGRect(x: 0, y: 0, width: 32, height: 32)
            button.accessibilityLabel = entry.sectionCollapsed ? "Expand Section in Editor" : "Collapse Section in Editor"
            button.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                self.delegate?.noteOutline(self, toggleCollapse: entry)
            }, for: .touchUpInside)
            cell.accessoryView = button
        } else {
            cell.accessoryView = nil
        }
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        delegate?.noteOutline(self, jumpTo: filtered[indexPath.row])
    }

    override func tableView(
        _ tableView: UITableView,
        contextMenuConfigurationForRowAt indexPath: IndexPath,
        point: CGPoint
    ) -> UIContextMenuConfiguration? {
        let entry = filtered[indexPath.row]
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            var actions: [UIMenuElement] = [
                UIAction(title: "Jump to Heading", image: UIImage(systemName: "arrow.right.to.line")) { _ in
                    guard let self else { return }
                    self.delegate?.noteOutline(self, jumpTo: entry)
                },
            ]
            if entry.collapsible {
                actions.append(UIAction(
                    title: entry.sectionCollapsed ? "Expand Section in Editor" : "Collapse Section in Editor",
                    image: UIImage(systemName: entry.sectionCollapsed ? "chevron.down" : "chevron.right")
                ) { _ in
                    guard let self else { return }
                    self.delegate?.noteOutline(self, toggleCollapse: entry)
                })
            }
            actions.append(UIMenu(options: .displayInline, children: [
                UIAction(title: "Copy Heading Text", image: UIImage(systemName: "doc.on.doc")) { _ in
                    UIPasteboard.general.string = entry.title
                },
                UIAction(title: "Copy Markdown Heading", image: UIImage(systemName: "number")) { _ in
                    UIPasteboard.general.string = entry.rawMarkdown
                },
            ]))
            return UIMenu(children: actions)
        }
    }
}
