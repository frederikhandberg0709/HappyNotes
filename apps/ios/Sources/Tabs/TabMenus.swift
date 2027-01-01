import UIKit

/// Shared tab names, icons and menus for the tab strip, the tab overview and
/// the tabs button. Labels match the desktop tab bar ("Close Tab", "Close Other
/// Tabs", "Close All Tabs", "New Tab", "Open Quickly").
@MainActor
enum TabMenus {
    /// "New Tab" for an empty tab, otherwise the file name.
    static func plainTitle(for tab: TabDto) -> String {
        tab.kind == .empty ? "New Tab" : tab.baseName + tab.visibleExtension
    }

    /// The file name with its extension faded, like everywhere else in the app.
    static func attributedTitle(
        for tab: TabDto,
        font: UIFont = .preferredFont(forTextStyle: .body),
        textColor: UIColor = .label
    ) -> NSAttributedString {
        if tab.kind == .empty {
            return NSAttributedString(string: "New Tab", attributes: [.font: font, .foregroundColor: UIColor.secondaryLabel])
        }
        return FileDisplayFormatting.attributedFileName(
            baseName: tab.baseName,
            visibleExtension: tab.visibleExtension,
            font: font,
            textColor: textColor
        )
    }

    static func symbolName(for tab: TabDto) -> String {
        tab.kind == .empty ? "plus.square.dashed" : FileDisplayFormatting.symbolName(for: tab.entryKind)
    }

    /// Context menu for one tab: Show in Files, Reveal in Files App, Close Tab, Close Other Tabs, Close All Tabs.
    static func menu(
        forTab id: Int32,
        tabCount: Int,
        filePath: String?,
        delegate: DocumentTabActionsDelegate?
    ) -> UIMenu {
        var sections: [UIMenuElement] = []
        if let filePath, !filePath.isEmpty {
            sections.append(UIMenu(options: .displayInline, children: [
                UIAction(title: "Show in Files", image: UIImage(systemName: "folder")) { [weak delegate] _ in
                    delegate?.tabActions(showTabInFiles: id)
                },
                FilesAppRevealer.makeAction(forPath: filePath),
            ]))
        }
        sections.append(UIMenu(options: .displayInline, children: [
            UIAction(title: "Close Tab", image: UIImage(systemName: "xmark")) { [weak delegate] _ in
                delegate?.tabActions(closeTabs: [id])
            },
        ]))
        sections.append(UIMenu(options: .displayInline, children: closeManyActions(
            keepingTab: id,
            tabCount: tabCount,
            delegate: delegate
        )))
        return UIMenu(children: sections)
    }

    /// "Close Other Tabs" (when there is a tab to keep) and "Close All Tabs".
    static func closeManyActions(
        keepingTab keepID: Int32?,
        tabCount: Int,
        delegate: DocumentTabActionsDelegate?
    ) -> [UIMenuElement] {
        var actions: [UIMenuElement] = []
        if let keepID {
            actions.append(UIAction(
                title: "Close Other Tabs",
                image: UIImage(systemName: "xmark.square"),
                attributes: tabCount > 1 ? [] : .disabled
            ) { [weak delegate] _ in
                delegate?.tabActions(closeOtherTabsThan: keepID)
            })
        }
        actions.append(UIAction(
            title: "Close All Tabs",
            image: UIImage(systemName: "xmark.square.fill"),
            attributes: tabCount > 0 ? .destructive : [.destructive, .disabled]
        ) { [weak delegate] _ in
            delegate?.tabActionsCloseAll()
        })
        return actions
    }
}
