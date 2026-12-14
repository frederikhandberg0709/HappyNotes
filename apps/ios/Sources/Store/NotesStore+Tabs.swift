import Foundation

/// Document tabs for the Files tab. Rust (`WindowTabs` in `notes-core`) owns the
/// tab list, the selection, recent files, one tab per file, renames, moves and
/// trash, and saving each Space's tabs; opening a Space restores its tabs.
/// These calls are quick in-memory changes, so they run on the main thread and
/// post `tabsDidChangeNotification` when the tabs change.
extension NotesStore {
    func tabsState() -> TabsStateDto {
        performInteractive { $0.tabsState() }
    }

    /// Whether `path` opens in a tab (notes, canvases, images, videos). Other files
    /// open in the file details screen without becoming a tab.
    func canOpenInTab(path: String) -> Bool {
        performInteractive { $0.canOpenInTab(path: path) }
    }

    @discardableResult
    func openFileTab(path: String, placement: TabPlacementDto) throws -> OpenFileTabResultDto {
        try performInteractive { try $0.openFileTab(path: path, placement: placement) }
    }

    @discardableResult
    func openEmptyTab() -> Int32 {
        performInteractive { $0.openEmptyTab() }
    }

    @discardableResult
    func selectTab(id: Int32) -> Bool {
        performInteractive { $0.selectTab(tabId: id) }
    }

    @discardableResult
    func closeTabs(ids: [Int32]) -> CloseTabResultDto {
        performInteractive { $0.closeTabs(tabIds: ids) }
    }

    /// Goes `steps` files back in the tab's own history (iOS keeps one per tab).
    @discardableResult
    func tabGoBack(id: Int32, steps: UInt32) -> Bool {
        performInteractive { $0.tabGoBack(tabId: id, steps: steps) }
    }

    /// Takes the tab back past its first file to its start: an empty tab, shown
    /// as the Files list on iPhone. Its files stay on the forward list.
    @discardableResult
    func tabReturnToStart(id: Int32) -> Bool {
        performInteractive { $0.tabReturnToStart(tabId: id) }
    }

    /// Goes `steps` files forward in the tab's own history.
    @discardableResult
    func tabGoForward(id: Int32, steps: UInt32) -> Bool {
        performInteractive { $0.tabGoForward(tabId: id, steps: steps) }
    }

    /// Selects the next or previous tab; past either end is Home, as on desktop.
    func selectAdjacentTab(forward: Bool) {
        performInteractive { $0.selectAdjacentTab(forward: forward) }
    }

    @discardableResult
    func moveTab(from: Int, to: Int) -> Bool {
        guard from >= 0, to >= 0 else { return false }
        return performInteractive { $0.moveTab(fromIndex: UInt32(from), toIndex: UInt32(to)) }
    }

    /// Re-indexes the active Space for Open Quickly, with the open tabs and recent
    /// files first. Scans the filesystem, so it runs on the background FFI queue.
    func refreshQuickOpenFromTabs(activeFile: String?) async {
        let bookmarkManager = self.bookmarkManager
        let workspace = activeWorkspace()
        _ = await performBackground { controller -> UInt64 in
            let refresh = { controller.refreshQuickOpenFromTabs(activeFile: activeFile) }
            guard let workspace else { return refresh() }
            return (try? bookmarkManager.withAccess(toPath: workspace) { refresh() }) ?? refresh()
        }
    }

    /// Open Quickly matches for `query`; an empty query lists recent and open files.
    func searchQuickOpen(query: String, limit: Int) -> QuickOpenResponseDto {
        performInteractive { $0.searchQuickOpen(query: query, limit: UInt32(max(1, limit))) }
    }
}

extension TabDto {
    /// `FileEntryDto` for opening this tab's file in a document screen.
    var fileEntry: FileEntryDto? {
        guard let path, kind != .empty else { return nil }
        let url = URL(fileURLWithPath: path)
        return FileEntryDto(
            name: title,
            baseName: baseName,
            visibleExtension: visibleExtension,
            path: path,
            fileUrl: fileUrl ?? url.absoluteString,
            isDir: false,
            kind: entryKind
        )
    }

    var entryKind: EntryKindDto {
        switch kind {
        case .note, .empty: return .markdown
        case .image: return .image
        case .video: return .video
        case .canvas: return .canvas
        }
    }
}

extension TabHistoryEntryDto {
    /// `FileEntryDto` for reopening this history entry.
    var fileEntry: FileEntryDto? {
        guard let path else { return nil }
        let entryKind: EntryKindDto
        switch kind {
        case .note, .empty: entryKind = .markdown
        case .image: entryKind = .image
        case .video: entryKind = .video
        case .canvas: entryKind = .canvas
        }
        return FileEntryDto(
            name: title,
            baseName: baseName,
            visibleExtension: visibleExtension,
            path: path,
            fileUrl: fileUrl,
            isDir: false,
            kind: entryKind
        )
    }
}
