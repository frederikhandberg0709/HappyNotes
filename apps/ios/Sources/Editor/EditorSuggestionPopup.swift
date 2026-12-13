import UIKit

/// Slash commands offered after `/`, matching desktop's `SlashCommandPopup.qml`
/// (ids are the `applySlashCommand` command names).
struct SlashCommand: Equatable {
    let id: String
    let name: String
    let syntax: String
    let aliases: String
    let symbol: String

    static let all: [SlashCommand] = [
        .init(id: "h1", name: "Heading 1", syntax: "#", aliases: "h1", symbol: "textformat.size.larger"),
        .init(id: "h2", name: "Heading 2", syntax: "##", aliases: "h2", symbol: "textformat.size"),
        .init(id: "h3", name: "Heading 3", syntax: "###", aliases: "h3", symbol: "textformat.size.smaller"),
        .init(id: "bullet", name: "Bullet List", syntax: "-", aliases: "bulleted unordered", symbol: "list.bullet"),
        .init(id: "numbered", name: "Numbered List", syntax: "1.", aliases: "ordered ol", symbol: "list.number"),
        .init(id: "task", name: "Checklist", syntax: "- [ ]", aliases: "task todo check box", symbol: "checklist"),
        .init(id: "quote", name: "Blockquote", syntax: ">", aliases: "quote", symbol: "text.quote"),
        .init(id: "code", name: "Code Block", syntax: "```", aliases: "fence", symbol: "chevron.left.forwardslash.chevron.right"),
        .init(id: "divider", name: "Divider", syntax: "---", aliases: "horizontal rule hr", symbol: "minus"),
        .init(id: "callout", name: "Callout", syntax: "> [!NOTE]", aliases: "note alert admonition", symbol: "info.circle"),
        .init(id: "table", name: "Table", syntax: "| |", aliases: "grid", symbol: "tablecells"),
        .init(id: "image", name: "Image / Video", syntax: "![]()", aliases: "img picture photo media movie clip", symbol: "photo.on.rectangle"),
        .init(id: "link", name: "Link", syntax: "[]()", aliases: "url hyperlink", symbol: "link"),
        .init(id: "note", name: "Link to Note", syntax: "[[", aliases: "note page file wiki internal", symbol: "doc.text"),
    ]

    /// Desktop's `filteredCommands`: name, alias, or syntax contains the query.
    static func filtered(by query: String) -> [SlashCommand] {
        let search = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !search.isEmpty else { return all }
        return all.filter {
            $0.name.lowercased().contains(search) || $0.aliases.contains(search) || $0.syntax.contains(search)
        }
    }
}

/// Trigger and query rules for the editor's inline pickers, mirroring desktop's
/// `SlashCommandPopup.updateQuery` and `NoteLinkPopup.updateQuery`. The picker is
/// UI state, so these live in the frontend; the edits they produce come from Rust.
enum EditorSuggestionRules {
    /// Whether typing `/` at `location` should open the slash command picker:
    /// at the start of a line or after a space.
    static func startsSlashCommand(in text: NSString, insertionLocation location: Int) -> Bool {
        guard location >= 0, location <= text.length else { return false }
        if location == 0 { return true }
        let previous = text.character(at: location - 1)
        return previous == 0x20 || previous == 0x0A || previous == 0x0D
    }

    /// The text typed after the `/` at `trigger`, or nil once the query is no longer valid.
    static func slashQuery(in text: NSString, trigger: Int, selection: NSRange) -> String? {
        let caret = selection.location
        guard selection.length == 0, trigger >= 0, trigger < text.length, caret > trigger, caret <= text.length,
              text.character(at: trigger) == 0x2F // "/"
        else {
            return nil
        }
        if trigger > 0 {
            let previous = text.character(at: trigger - 1)
            guard previous == 0x20 || previous == 0x0A else { return nil }
        }
        let query = text.substring(with: NSRange(location: trigger + 1, length: caret - trigger - 1))
        if query.contains("/") || query.contains(where: { $0.isWhitespace && $0 != " " }) {
            return nil
        }
        return query
    }

    /// Whether a just-typed `[` at `caret - 1` completes a `[[` note link trigger
    /// after a word boundary. Returns the trigger position (the first `[`).
    static func noteLinkTrigger(in text: NSString, caret: Int) -> Int? {
        guard caret >= 2, caret <= text.length,
              text.character(at: caret - 1) == 0x5B, text.character(at: caret - 2) == 0x5B
        else {
            return nil
        }
        let trigger = caret - 2
        if trigger == 0 { return trigger }
        guard let scalar = UnicodeScalar(text.character(at: trigger - 1)) else { return nil }
        let previous = Character(scalar)
        return previous.isWhitespace || previous == "(" ? trigger : nil
    }

    /// The text typed after `[[`, or nil once it contains `]`, a line break, or a tab.
    static func noteLinkQuery(in text: NSString, trigger: Int, selection: NSRange) -> String? {
        let caret = selection.location
        guard selection.length == 0, trigger >= 0, caret >= trigger + 2, caret <= text.length,
              text.substring(with: NSRange(location: trigger, length: 2)) == "[["
        else {
            return nil
        }
        let query = text.substring(with: NSRange(location: trigger + 2, length: caret - trigger - 2))
        if query.contains(where: { $0 == "]" || $0 == "\n" || $0 == "\r" || $0 == "\t" }) {
            return nil
        }
        return query
    }
}

/// Floating list anchored to the caret for slash commands and `[[` note links.
final class EditorSuggestionPopup: UIView, UITableViewDataSource, UITableViewDelegate {
    struct Entry {
        var id: String
        var title: NSAttributedString
        var detail: String
        var symbol: String
        var accessibilityLabel: String
    }

    var onSelect: ((Entry) -> Void)?
    var emptyText = "No matches"

    private(set) var entries: [Entry] = []
    private(set) var highlightedIndex = 0
    private let blurView = UIVisualEffectView(effect: UIBlurEffect(style: .systemThickMaterial))
    private let tableView = UITableView(frame: .zero, style: .plain)
    private let emptyLabel = UILabel()

    static let rowHeight: CGFloat = 40
    static let maxHeight: CGFloat = 264

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.cornerRadius = 12
        layer.cornerCurve = .continuous
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.18
        layer.shadowRadius = 16
        layer.shadowOffset = CGSize(width: 0, height: 6)

        blurView.layer.cornerRadius = 12
        blurView.layer.cornerCurve = .continuous
        blurView.clipsToBounds = true
        blurView.layer.borderWidth = 1.0 / UIScreen.main.scale
        blurView.layer.borderColor = UIColor.separator.cgColor
        addSubview(blurView)

        tableView.backgroundColor = .clear
        tableView.rowHeight = Self.rowHeight
        tableView.separatorStyle = .none
        tableView.dataSource = self
        tableView.delegate = self
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "entry")
        tableView.contentInset = UIEdgeInsets(top: 4, left: 0, bottom: 4, right: 0)
        blurView.contentView.addSubview(tableView)

        emptyLabel.font = .preferredFont(forTextStyle: .subheadline)
        emptyLabel.textColor = .secondaryLabel
        emptyLabel.textAlignment = .center
        blurView.contentView.addSubview(emptyLabel)
        accessibilityViewIsModal = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    var preferredHeight: CGFloat {
        entries.isEmpty ? 48 : min(Self.maxHeight, CGFloat(entries.count) * Self.rowHeight + 8)
    }

    func setEntries(_ entries: [Entry]) {
        self.entries = entries
        highlightedIndex = entries.isEmpty ? -1 : 0
        emptyLabel.text = emptyText
        emptyLabel.isHidden = !entries.isEmpty
        tableView.reloadData()
        if !entries.isEmpty {
            tableView.scrollToRow(at: IndexPath(row: 0, section: 0), at: .top, animated: false)
        }
    }

    func moveHighlight(by delta: Int) {
        guard !entries.isEmpty else { return }
        highlightedIndex = (highlightedIndex + delta + entries.count) % entries.count
        tableView.reloadData()
        tableView.scrollToRow(at: IndexPath(row: highlightedIndex, section: 0), at: .none, animated: false)
    }

    var highlightedEntry: Entry? {
        entries.indices.contains(highlightedIndex) ? entries[highlightedIndex] : nil
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        blurView.frame = bounds
        tableView.frame = blurView.bounds
        emptyLabel.frame = blurView.bounds
        layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: 12).cgPath
        blurView.layer.borderColor = UIColor.separator.resolvedColor(with: traitCollection).cgColor
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        entries.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "entry", for: indexPath)
        let entry = entries[indexPath.row]
        var content = UIListContentConfiguration.valueCell()
        content.attributedText = entry.title
        content.secondaryText = entry.detail
        content.secondaryTextProperties.color = .secondaryLabel
        content.secondaryTextProperties.font = .preferredFont(forTextStyle: .caption1)
        content.secondaryTextProperties.numberOfLines = 1
        content.textProperties.numberOfLines = 1
        content.image = UIImage(systemName: entry.symbol)
        content.imageProperties.tintColor = .secondaryLabel
        content.imageProperties.maximumSize = CGSize(width: 18, height: 18)
        content.imageToTextPadding = 10
        content.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 4, leading: 12, bottom: 4, trailing: 12)
        cell.contentConfiguration = content
        var background = UIBackgroundConfiguration.clear()
        if indexPath.row == highlightedIndex {
            background.backgroundColor = UIColor.tintColor.withAlphaComponent(0.16)
            background.cornerRadius = 8
            background.backgroundInsets = NSDirectionalEdgeInsets(top: 1, leading: 4, bottom: 1, trailing: 4)
        }
        cell.backgroundConfiguration = background
        cell.accessibilityLabel = entry.accessibilityLabel
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: false)
        onSelect?(entries[indexPath.row])
    }
}
