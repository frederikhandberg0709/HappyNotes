import UIKit

/// A file type that Search and Bookmarks can be narrowed to. Selecting none
/// shows everything; selecting several shows files of any selected type.
enum FileTypeFilter: CaseIterable, Hashable {
    case markdown
    case canvas
    case image
    case video

    var title: String {
        switch self {
        case .markdown: return "Markdown"
        case .canvas: return "Canvas"
        case .image: return "Image"
        case .video: return "Video"
        }
    }

    var entryKind: EntryKindDto {
        switch self {
        case .markdown: return .markdown
        case .canvas: return .canvas
        case .image: return .image
        case .video: return .video
        }
    }

    /// The selection in menu order (`allCases`), for stable chips and labels.
    static func ordered(_ selection: Set<FileTypeFilter>) -> [FileTypeFilter] {
        allCases.filter(selection.contains)
    }

    /// Whether `kind` passes `selection`; an empty selection passes everything.
    static func matches(_ kind: EntryKindDto, selection: Set<FileTypeFilter>) -> Bool {
        selection.isEmpty || selection.contains { $0.entryKind == kind }
    }

    /// "Markdown", "Markdown or Video", "Markdown, Canvas, or Video".
    static func listDescription(_ selection: Set<FileTypeFilter>) -> String {
        let titles = ordered(selection).map(\.title)
        switch titles.count {
        case 0: return ""
        case 1: return titles[0]
        case 2: return "\(titles[0]) or \(titles[1])"
        default: return titles.dropLast().joined(separator: ", ") + ", or " + titles[titles.count - 1]
        }
    }

    /// Inline "File Types" menu section: "All File Types", then one checkmark
    /// toggle per type. The menu stays open after each tap so several types can
    /// be picked in one go; the owner refreshes it with
    /// `FilterMenuButton.refreshVisibleMenu()`.
    ///
    /// "All File Types" is checked while nothing is picked, so some item is
    /// always checked: UIKit only reserves the checkmark column when one is,
    /// and without it the rows would jump sideways on the first toggle.
    @MainActor
    static func makeMenu(
        selection: Set<FileTypeFilter>,
        onToggle: @escaping (FileTypeFilter) -> Void,
        onShowAll: @escaping () -> Void
    ) -> UIMenu {
        let showAll = UIAction(
            title: "All File Types",
            image: UIImage(systemName: "rectangle.stack"),
            attributes: .keepsMenuPresented,
            state: selection.isEmpty ? .on : .off
        ) { _ in
            onShowAll()
        }
        let types = allCases.map { type in
            UIAction(
                title: type.title,
                image: UIImage(systemName: FileDisplayFormatting.symbolName(for: type.entryKind)),
                attributes: .keepsMenuPresented,
                state: selection.contains(type) ? .on : .off
            ) { _ in
                onToggle(type)
            }
        }
        return UIMenu(title: "File Types", options: .displayInline, children: [showAll] + types)
    }
}

/// The navigation bar's filter button, whose icon fills while a filter is on.
///
/// It hosts a `UIButton` rather than a plain image bar button item for two
/// reasons: changing a bar button item's image rebuilds its view, which closes
/// an open menu (so the first toggle that turned a filter on closed the menu),
/// and only the button's `UIContextMenuInteraction` can redraw an open menu,
/// which is what moves the checkmarks of `.keepsMenuPresented` toggles.
@MainActor
final class FilterMenuButton {
    let barButtonItem: UIBarButtonItem
    private let button: UIButton
    private let makeMenuElements: () -> [UIMenuElement]

    /// `makeMenuElements` builds the menu fresh each time it opens or refreshes.
    init(accessibilityLabel: String, makeMenuElements: @escaping () -> [UIMenuElement]) {
        self.makeMenuElements = makeMenuElements
        button = UIButton(configuration: .plain())
        button.showsMenuAsPrimaryAction = true
        button.accessibilityLabel = accessibilityLabel
        button.menu = UIMenu(children: [
            UIDeferredMenuElement.uncached { completion in
                completion(makeMenuElements())
            },
        ])
        barButtonItem = UIBarButtonItem(customView: button)
        barButtonItem.accessibilityLabel = accessibilityLabel
        setActive(false)
    }

    var isActive: Bool = false

    /// Fills the icon and tints it while a filter is on, without closing an
    /// open menu.
    func setActive(_ active: Bool) {
        isActive = active
        var configuration = button.configuration ?? .plain()
        configuration.image = UIImage(
            systemName: active
                ? "line.3.horizontal.decrease.circle.fill"
                : "line.3.horizontal.decrease.circle",
            withConfiguration: UIImage.SymbolConfiguration(textStyle: .body, scale: .large)
        )
        configuration.contentInsets = .zero
        // Match the bar's own items: monochrome on iOS 26's glass bars,
        // tinted on earlier versions.
        if active {
            configuration.baseForegroundColor = .tintColor
        } else if #available(iOS 26.0, *) {
            configuration.baseForegroundColor = .label
        } else {
            configuration.baseForegroundColor = nil
        }
        button.configuration = configuration
        button.accessibilityValue = active ? "On" : nil
    }

    /// Redraws the menu if it is open, so toggled checkmarks show at once.
    func refreshVisibleMenu() {
        button.contextMenuInteraction?.updateVisibleMenu { [makeMenuElements] _ in
            UIMenu(children: makeMenuElements())
        }
    }

    /// The menu as it would open now (testing).
    var currentMenuForTesting: UIMenu {
        UIMenu(children: makeMenuElements())
    }
}
