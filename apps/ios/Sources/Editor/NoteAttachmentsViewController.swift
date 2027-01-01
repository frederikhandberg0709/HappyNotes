import UIKit

@MainActor
protocol NoteAttachmentsDelegate: AnyObject {
    func noteAttachments(_ controller: NoteAttachmentsViewController, jumpTo occurrence: AttachmentOccurrenceDto)
    func noteAttachments(_ controller: NoteAttachmentsViewController, preview attachment: GroupedAttachmentDto)
}

/// Attachments panel for a note (`NoteSession.documentAttachments`), named and
/// worded like desktop's `AttachmentsPanel.qml`.
final class NoteAttachmentsViewController: UITableViewController, UISearchResultsUpdating {
    weak var delegate: NoteAttachmentsDelegate?

    private var attachments: [GroupedAttachmentDto]
    private var filtered: [GroupedAttachmentDto] = []
    private var nextOccurrence: [String: Int] = [:]
    private let searchController = UISearchController(searchResultsController: nil)
    private var query = ""

    init(attachments: [GroupedAttachmentDto]) {
        self.attachments = attachments
        super.init(style: .insetGrouped)
        title = "Attachments"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "attachment")
        navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
        searchController.searchResultsUpdater = self
        searchController.obscuresBackgroundDuringPresentation = false
        searchController.searchBar.placeholder = "Filter attachments…"
        navigationItem.searchController = searchController
        navigationItem.hidesSearchBarWhenScrolling = false
        applyFilter()
    }

    func updateSearchResults(for searchController: UISearchController) {
        query = searchController.searchBar.text ?? ""
        applyFilter()
    }

    private func applyFilter() {
        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        filtered = needle.isEmpty ? attachments : attachments.filter {
            $0.fileName.lowercased().contains(needle) || $0.reference.lowercased().contains(needle)
        }
        tableView.reloadData()
        if filtered.isEmpty {
            var config = UIContentUnavailableConfiguration.empty()
            config.image = UIImage(systemName: "paperclip")
            config.text = attachments.isEmpty ? "No attachments" : "No matching attachments"
            config.secondaryText = attachments.isEmpty
                ? "Images, videos, and linked files in this note will appear here."
                : nil
            contentUnavailableConfiguration = config
        } else {
            contentUnavailableConfiguration = nil
        }
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        filtered.count
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "attachment", for: indexPath)
        let item = filtered[indexPath.row]
        var content = UIListContentConfiguration.subtitleCell()
        let font = UIFont.preferredFont(forTextStyle: .body)
        let name = item.fileName.isEmpty ? (item.reference.isEmpty ? "Untitled" : item.reference) : item.fileName
        let (base, ext) = Self.splitExtension(name)
        content.attributedText = FileDisplayFormatting.attributedFileName(
            baseName: base,
            visibleExtension: ext,
            font: font,
            textColor: item.isMissing ? .secondaryLabel : .label,
            extensionColor: .tertiaryLabel
        )
        var details: [String] = []
        if item.isMissing {
            details.append("File not found")
        } else if item.isRemote {
            details.append(item.host.isEmpty ? "Remote" : item.host)
        } else if !item.sizeText.isEmpty {
            details.append(item.sizeText)
        }
        if item.occurrences.count > 1 {
            details.append("\(item.occurrences.count) references")
        }
        content.secondaryText = details.joined(separator: " · ")
        content.secondaryTextProperties.color = item.isMissing ? .systemOrange : .secondaryLabel
        content.image = UIImage(systemName: Self.symbol(for: item))
        content.imageProperties.tintColor = .secondaryLabel
        content.imageProperties.maximumSize = CGSize(width: 44, height: 44)
        content.imageProperties.cornerRadius = 6
        content.imageProperties.reservedLayoutSize = CGSize(width: 44, height: 44)
        if item.isImage || item.isVideo, !item.isMissing, !item.localPath.isEmpty {
            let key = "\(item.fileUrl)#\(item.freshnessKey)#thumb"
            if let cached = MediaFileLoader.cachedPreview(forKey: key) {
                content.image = cached.image
            } else {
                let path = item.localPath
                let isVideo = item.isVideo
                Task { @MainActor [weak self] in
                    guard (try? await MediaFileLoader.loadPreview(atPath: path, isVideo: isVideo, maxPixelSize: 132, cacheKey: key)) != nil,
                          let self,
                          let row = self.filtered.firstIndex(where: { $0.id == item.id })
                    else {
                        return
                    }
                    self.tableView.reconfigureRows(at: [IndexPath(row: row, section: 0)])
                }
            }
        }
        cell.contentConfiguration = content
        cell.accessoryType = (item.isImage || item.isVideo) && item.canPreview ? .detailButton : .none
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        jumpToNextReference(of: filtered[indexPath.row])
    }

    override func tableView(_ tableView: UITableView, accessoryButtonTappedForRowWith indexPath: IndexPath) {
        delegate?.noteAttachments(self, preview: filtered[indexPath.row])
    }

    override func tableView(
        _ tableView: UITableView,
        contextMenuConfigurationForRowAt indexPath: IndexPath,
        point: CGPoint
    ) -> UIContextMenuConfiguration? {
        let item = filtered[indexPath.row]
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            var actions: [UIMenuElement] = []
            if !item.occurrences.isEmpty {
                let count = item.occurrences.count
                let next = ((self?.nextOccurrence[item.id] ?? 0) % max(1, count)) + 1
                actions.append(UIAction(
                    title: count > 1 ? "Jump to Reference (\(next)/\(count))" : "Jump to Reference",
                    image: UIImage(systemName: "arrow.right.to.line")
                ) { _ in
                    self?.jumpToNextReference(of: item)
                })
            }
            if (item.isImage || item.isVideo) && item.canPreview {
                actions.append(UIAction(title: "Quick Preview", image: UIImage(systemName: "eye")) { _ in
                    guard let self else { return }
                    self.delegate?.noteAttachments(self, preview: item)
                })
            }
            var secondaryActions: [UIMenuElement] = []
            if !item.isRemote && !item.isMissing && !item.localPath.isEmpty {
                secondaryActions.append(FilesAppRevealer.makeAction(forPath: item.localPath))
            }
            secondaryActions.append(UIAction(title: "Copy Markdown Link", image: UIImage(systemName: "link")) { _ in
                UIPasteboard.general.string = item.markdownSyntax
            })
            secondaryActions.append(UIAction(
                title: item.isRemote ? "Copy URL" : "Copy Path",
                image: UIImage(systemName: "doc.on.doc")
            ) { _ in
                UIPasteboard.general.string = item.isRemote ? item.reference : item.displayPath
            })
            actions.append(UIMenu(options: .displayInline, children: secondaryActions))
            return UIMenu(children: actions)
        }
    }

    private func jumpToNextReference(of item: GroupedAttachmentDto) {
        guard !item.occurrences.isEmpty else { return }
        let index = (nextOccurrence[item.id] ?? 0) % item.occurrences.count
        nextOccurrence[item.id] = index + 1
        delegate?.noteAttachments(self, jumpTo: item.occurrences[index])
    }

    static func splitExtension(_ name: String) -> (String, String) {
        let ns = name as NSString
        let ext = ns.pathExtension
        guard !ext.isEmpty, ns.deletingPathExtension.count > 0 else { return (name, "") }
        return (ns.deletingPathExtension, "." + ext)
    }

    private static func symbol(for item: GroupedAttachmentDto) -> String {
        if item.isMissing { return "exclamationmark.triangle" }
        if item.isImage { return "photo" }
        if item.isVideo { return "film" }
        if item.isRemote { return "globe" }
        switch item.kind {
        case "markdown": return "doc.text"
        case "canvas": return "square.on.square"
        default: return "doc"
        }
    }
}
