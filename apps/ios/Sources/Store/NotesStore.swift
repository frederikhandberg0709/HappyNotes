import Foundation

/// Single app-level owner of `NotesController`, its cached revision counters,
/// and the FFI threading policy for HappyNotes on iOS and iPadOS.
///
/// ## FFI Dispatch Policy
///
/// Every call into `NotesFFI` must follow one of two lanes:
///
/// 1. **Main thread (`performInteractive`)** — synchronous, zero-hop calls for
///    interactive UI responsiveness:
///    - Open `NoteSession` editing & presentation (`applyUtf16Edit`,
///      `livePresentation`, formatting, keystroke handlers, outline, collapse)
///    - Open `CanvasSession` gestures, guide snapping, and undo/redo
///    - Lightweight `NotesController` state reads and fast mutations (`version`,
///      `revisions`, `activeWorkspace`, `spaces`, `bookmarks`, `settings`)
///
/// 2. **Serial background queue (`performBackground`)** — off-main-thread lane
///    backed by a dedicated serial `DispatchQueue` (`.userInitiated`) for slow,
///    filesystem-scanning, or network-backed `NotesController` calls:
///    - `searchWorkspace`
///    - `refreshQuickOpen` / `searchQuickOpen`
///    - `fetchLinkPreview` (**hard requirement:** invokes `PlatformHttpFetcher.get`
///      synchronously from Rust and MUST NEVER run on the main thread)
///    - Large `listDirectory` scans, `folderStats`, `moveItems`, `duplicateItem`,
///      `trashItem`, and `rewriteClosedCanvases`
///
/// > Note: `NotesController` currently serializes calls behind a single Rust
/// > `Mutex` in `crates/notes-ffi/src/lib.rs`, so long background calls can
/// > delay concurrent main-thread controller calls. Milestone 5 profiles this
/// > lock granularity directly.
///
/// ## Revision-Driven View Updates
///
/// `NotesStore` caches the last observed `ControllerRevisionsDto` and compares
/// counters after controller operations (or explicit `refreshRevisions()` calls).
/// Notifications are posted **only** when one or more counters advance so views
/// refresh on real state transitions instead of polling.
@MainActor
final class NotesStore {
    struct ChangeSet: OptionSet, Sendable, Hashable {
        let rawValue: UInt

        static let spaces = ChangeSet(rawValue: 1 << 0)
        static let workspace = ChangeSet(rawValue: 1 << 1)
        static let bookmarks = ChangeSet(rawValue: 1 << 2)
        static let settings = ChangeSet(rawValue: 1 << 3)
        static let tabs = ChangeSet(rawValue: 1 << 4)
    }

    static let didChangeNotification = Notification.Name("NotesStoreDidChangeNotification")
    static let spacesDidChangeNotification = Notification.Name("NotesStoreSpacesDidChangeNotification")
    static let workspaceDidChangeNotification = Notification.Name("NotesStoreWorkspaceDidChangeNotification")
    static let bookmarksDidChangeNotification = Notification.Name("NotesStoreBookmarksDidChangeNotification")
    static let settingsDidChangeNotification = Notification.Name("NotesStoreSettingsDidChangeNotification")
    static let tabsDidChangeNotification = Notification.Name("NotesStoreTabsDidChangeNotification")

    static let changedSlicesKey = "changedSlices"
    static let revisionsKey = "revisions"

    static let shared = NotesStore()

    let dataDirectoryURL: URL
    let notificationCenter: NotificationCenter

    /// Single serial background queue for slow FFI calls (see FFI Dispatch Policy).
    private let backgroundQueue = DispatchQueue(
        label: "world.happydiamond.happynotes.ffi.background",
        qos: .userInitiated
    )

    private let controller: NotesController

    /// Cached monotonic revision counters from Rust.
    private(set) var revisions: ControllerRevisionsDto

    /// Semantic version of the linked `notes-core` Rust crate.
    var coreVersion: String {
        controller.version()
    }

    convenience init() {
        let dataDirectory = Self.defaultDataDirectoryURL()
        self.init(
            dataDirectory: dataDirectory,
            httpFetcher: URLSessionHttpFetcher(),
            trashProvider: FileManagerTrashProvider(),
            notificationCenter: .default
        )
    }

    init(
        dataDirectory: URL,
        httpFetcher: PlatformHttpFetcher? = URLSessionHttpFetcher(),
        trashProvider: PlatformTrashProvider? = FileManagerTrashProvider(),
        notificationCenter: NotificationCenter = .default
    ) {
        self.dataDirectoryURL = dataDirectory
        self.notificationCenter = notificationCenter

        try? FileManager.default.createDirectory(
            at: dataDirectory,
            withIntermediateDirectories: true
        )

        let controller = NotesController.withPlatformHooks(
            dataDir: dataDirectory.path,
            httpFetcher: httpFetcher,
            trashProvider: trashProvider
        )
        self.controller = controller
        self.revisions = controller.revisions()
    }

    static func defaultDataDirectoryURL(fileManager: FileManager = .default) -> URL {
        let baseURL = (try? fileManager.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )) ?? fileManager.temporaryDirectory
        return baseURL.appendingPathComponent("HappyNotes", isDirectory: true)
    }

    // MARK: - FFI Dispatch Entry Points

    /// Runs an interactive or lightweight `NotesController` call synchronously on
    /// the main thread and emits revision notifications for any counters that moved.
    ///
    /// Never call slow scanning or network-backed methods (such as
    /// `fetchLinkPreview` or `searchWorkspace`) inside this closure.
    @discardableResult
    func performInteractive<T>(_ operation: (NotesController) throws -> T) rethrows -> T {
        dispatchPrecondition(condition: .onQueue(.main))
        defer {
            refreshRevisions()
        }
        return try operation(controller)
    }

    /// Runs a slow, filesystem-scanning, or network-backed `NotesController` call
    /// on the serial background FFI queue, then reconciles revision counters on
    /// the main actor before returning.
    func performBackground<T: Sendable>(
        _ operation: @escaping @Sendable (NotesController) throws -> T
    ) async throws -> T {
        let controller = self.controller
        let result: Result<T, Error> = await withCheckedContinuation { continuation in
            backgroundQueue.async {
                do {
                    continuation.resume(returning: .success(try operation(controller)))
                } catch {
                    continuation.resume(returning: .failure(error))
                }
            }
        }
        refreshRevisions()
        return try result.get()
    }

    /// Non-throwing overload for background `NotesController` queries.
    func performBackground<T: Sendable>(
        _ operation: @escaping @Sendable (NotesController) -> T
    ) async -> T {
        let controller = self.controller
        let value: T = await withCheckedContinuation { continuation in
            backgroundQueue.async {
                continuation.resume(returning: operation(controller))
            }
        }
        refreshRevisions()
        return value
    }

    // MARK: - Revision Sync

    /// Queries `NotesController.revisions()` and posts notifications only for the
    /// slices whose monotonic counter changed since the last observation.
    @discardableResult
    func refreshRevisions() -> ChangeSet {
        let latest = controller.revisions()
        let previous = revisions

        var changed: ChangeSet = []
        if latest.spaces != previous.spaces {
            changed.insert(.spaces)
        }
        if latest.workspace != previous.workspace {
            changed.insert(.workspace)
        }
        if latest.bookmarks != previous.bookmarks {
            changed.insert(.bookmarks)
        }
        if latest.settings != previous.settings {
            changed.insert(.settings)
        }
        if latest.tabs != previous.tabs {
            changed.insert(.tabs)
        }

        guard !changed.isEmpty else {
            return []
        }

        revisions = latest

        let userInfo: [AnyHashable: Any] = [
            Self.changedSlicesKey: changed,
            Self.revisionsKey: latest,
        ]
        notificationCenter.post(name: Self.didChangeNotification, object: self, userInfo: userInfo)

        if changed.contains(.spaces) {
            notificationCenter.post(name: Self.spacesDidChangeNotification, object: self, userInfo: userInfo)
        }
        if changed.contains(.workspace) {
            notificationCenter.post(name: Self.workspaceDidChangeNotification, object: self, userInfo: userInfo)
        }
        if changed.contains(.bookmarks) {
            notificationCenter.post(name: Self.bookmarksDidChangeNotification, object: self, userInfo: userInfo)
        }
        if changed.contains(.settings) {
            notificationCenter.post(name: Self.settingsDidChangeNotification, object: self, userInfo: userInfo)
        }
        if changed.contains(.tabs) {
            notificationCenter.post(name: Self.tabsDidChangeNotification, object: self, userInfo: userInfo)
        }

        return changed
    }

    // MARK: - Convenience Snapshots & Guarded Calls

    func spaces() -> [SpaceDto] {
        performInteractive { $0.spaces() }
    }

    func activeWorkspace() -> String? {
        performInteractive { $0.activeWorkspace() }
    }

    func bookmarks() -> [BookmarkDto] {
        performInteractive { $0.bookmarks() }
    }

    func settings() -> SettingsDto {
        performInteractive { $0.settings() }
    }

    /// Always executes on the serial background queue so `PlatformHttpFetcher.get`
    /// never blocks the main thread.
    func fetchLinkPreview(pageUrl: String) async throws -> CachedLinkPreviewDto {
        try await performBackground { controller in
            try controller.fetchLinkPreview(pageUrl: pageUrl)
        }
    }
}
