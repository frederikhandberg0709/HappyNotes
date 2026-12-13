import UIKit

/// Searchable code block language list backed by
/// `NotesController.supportedCodeLanguages`, like desktop's `CodeLanguagePopup.qml`.
final class CodeLanguagePickerViewController: UITableViewController, UISearchResultsUpdating {
    var onSelect: ((String) -> Void)?

    private struct Row {
        var id: String
        var title: String
        var detail: String
    }

    private let languages: [CodeLanguageInfoDto]
    private let currentLanguage: String
    private var rows: [Row] = []
    private let searchController = UISearchController(searchResultsController: nil)

    init(languages: [CodeLanguageInfoDto], currentLanguage: String) {
        self.languages = languages
        self.currentLanguage = currentLanguage.lowercased()
        super.init(style: .insetGrouped)
        title = "Code Language"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "language")
        navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .cancel, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
        searchController.searchResultsUpdater = self
        searchController.obscuresBackgroundDuringPresentation = false
        searchController.searchBar.placeholder = "Search language…"
        searchController.searchBar.autocapitalizationType = .none
        searchController.searchBar.autocorrectionType = .no
        navigationItem.searchController = searchController
        navigationItem.hidesSearchBarWhenScrolling = false
        rebuild(query: "")
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        searchController.searchBar.becomeFirstResponder()
    }

    func updateSearchResults(for searchController: UISearchController) {
        rebuild(query: searchController.searchBar.text ?? "")
    }

    private func rebuild(query: String) {
        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        var result: [Row] = []
        if needle.isEmpty || "plain text".contains(needle) {
            result.append(Row(id: "", title: "Plain Text", detail: ""))
        }
        for language in languages {
            let matches = needle.isEmpty
                || language.displayName.lowercased().contains(needle)
                || language.id.lowercased().contains(needle)
                || language.aliases.contains(where: { $0.lowercased().contains(needle) })
            if matches {
                result.append(Row(id: language.id, title: language.displayName, detail: language.aliases.prefix(3).joined(separator: ", ")))
            }
        }
        // Allow any fence info string, like desktop's `Use "%1"` entry.
        let sanitized = needle.filter { !$0.isWhitespace && $0 != "`" && $0 != "~" }
        if !sanitized.isEmpty, !result.contains(where: { $0.id.lowercased() == sanitized }) {
            result.append(Row(id: sanitized, title: "Use \"\(sanitized)\"", detail: ""))
        }
        rows = result
        tableView.reloadData()
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        rows.count
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "language", for: indexPath)
        let row = rows[indexPath.row]
        var content = UIListContentConfiguration.valueCell()
        content.text = row.title
        content.secondaryText = row.detail
        cell.contentConfiguration = content
        let isCurrent = row.id.lowercased() == currentLanguage
            || languages.first(where: { $0.id == row.id })?.aliases.contains(where: { $0.lowercased() == currentLanguage }) == true
        cell.accessoryType = isCurrent ? .checkmark : .none
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        let id = rows[indexPath.row].id
        dismiss(animated: true) { [onSelect] in
            onSelect?(id)
        }
    }
}
