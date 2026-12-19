import Foundation
import os

/// Single app-level owner of `NotesController`, its cached revision counters,
/// security-scoped Space bookmarks, file coordination, and the FFI threading
/// policy for HappyNotes on iOS and iPadOS.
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
///      `revisions`, `activeWorkspace`, `spaces`, `bookmarks`, `settings`,
///      `ancestorFolders`)
///
/// 2. **Serial background queue (`performBackground`)** — off-main-thread lane
///    backed by a dedicated serial `DispatchQueue` (`.userInitiated`) for slow,
///    filesystem-scanning, file-coordinated, or network-backed `NotesController`
///    calls:
///    - `searchWorkspace`
///    - `refreshQuickOpen` / `searchQuickOpen`
///    - `fetchLinkPreview` (**hard requirement:** invokes `PlatformHttpFetcher.get`
///      synchronously from Rust and MUST NEVER run on the main thread)
///    - Coordinated Space & workspace I/O (`openSpace`, `createSpace`,
///      `listDirectory`, `folderStats`, `createMarkdownFile`, `createCanvasFile`,
///      `createFolder`, `renameItem`, `moveItems`, `duplicateItem`, `trashItem`,
///      `rewriteClosedCanvases`)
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

    nonisolated static let didChangeNotification = Notification.Name("NotesStoreDidChangeNotification")
    nonisolated static let spacesDidChangeNotification = Notification.Name("NotesStoreSpacesDidChangeNotification")
    nonisolated static let workspaceDidChangeNotification = Notification.Name("NotesStoreWorkspaceDidChangeNotification")
    nonisolated static let bookmarksDidChangeNotification = Notification.Name("NotesStoreBookmarksDidChangeNotification")
    nonisolated static let settingsDidChangeNotification = Notification.Name("NotesStoreSettingsDidChangeNotification")
    nonisolated static let tabsDidChangeNotification = Notification.Name("NotesStoreTabsDidChangeNotification")

    /// Posted when external filesystem changes (Files app, iCloud sync, or
    /// another app) are observed inside the active Space.
    nonisolated static let externalDirectoryChangeNotification = Notification.Name("NotesStoreExternalDirectoryChangeNotification")

    nonisolated static let changedSlicesKey = "changedSlices"
    nonisolated static let revisionsKey = "revisions"
    nonisolated static let changedDirectoryPathKey = "changedDirectoryPath"

    static let shared = NotesStore()

    let dataDirectoryURL: URL
    let notificationCenter: NotificationCenter
    let bookmarkManager: BookmarkManager

    private let logger = Logger(subsystem: "world.happydiamond.happynotes", category: "store")

    /// Single serial background queue for slow FFI calls (see FFI Dispatch Policy).
    private let backgroundQueue = DispatchQueue(
        label: "world.happydiamond.happynotes.ffi.background",
        qos: .userInitiated
    )

    /// Dedicated lower-priority queue for recursive folder statistics so counting
    /// large iCloud Drive trees never stalls directory listings or file opens.
    private let statsQueue = DispatchQueue(
        label: "world.happydiamond.happynotes.ffi.stats",
        qos: .utility
    )

    /// Dedicated concurrent queue for multi-Space global search scans. Rust
    /// tracks an atomic generation counter so a newer search immediately signals
    /// any in-flight scan to abort before acquiring the dedicated search lock.
    private let searchQueue = DispatchQueue(
        label: "world.happydiamond.happynotes.ffi.search",
        qos: .userInitiated,
        attributes: .concurrent
    )

    private let controller: NotesController
    private lazy var workspaceMonitor: WorkspaceMonitor = WorkspaceMonitor(
        bookmarkManager: bookmarkManager
    ) { [weak self] changedPath in
        guard let self else { return }
        Task { @MainActor [weak self] in
            await self?.handleExternalChange(changedPath: changedPath)
        }
    }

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

        self.bookmarkManager = BookmarkManager(dataDirectory: dataDirectory)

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

    static func localDocumentsDirectoryURL(fileManager: FileManager = .default) -> URL {
        (try? fileManager.url(
            for: .documentDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )) ?? fileManager.temporaryDirectory
    }

    // MARK: - External Change Monitoring Lifecycle

    var activeFilePresenter: NSFilePresenter? {
        workspaceMonitor.activeFilePresenter
    }

    func monitorWorkspace(spaceRoot: String?, directoryPath: String?) {
        workspaceMonitor.monitor(spaceRoot: spaceRoot, directoryPath: directoryPath)
    }

    func pauseExternalMonitoring() {
        workspaceMonitor.pause()
    }

    func resumeExternalMonitoring() {
        workspaceMonitor.resume()
    }

    private func handleExternalChange(changedPath: String?) async {
        await reloadSpaces()
        await refreshBookmarksFromDisk()
        var userInfo: [AnyHashable: Any] = [:]
        if let changedPath {
            userInfo[Self.changedDirectoryPathKey] = changedPath
        }
        notificationCenter.post(
            name: Self.externalDirectoryChangeNotification,
            object: self,
            userInfo: userInfo
        )
    }

    // MARK: - FFI Dispatch Entry Points

    /// Runs an interactive or lightweight `NotesController` call synchronously on
    /// the main thread and emits revision notifications for any counters that moved.
    ///
    /// Never call slow scanning, file-coordinated, or network-backed methods
    /// (such as `fetchLinkPreview` or `searchWorkspace`) inside this closure.
    @discardableResult
    func performInteractive<T>(_ operation: (NotesController) throws -> T) rethrows -> T {
        dispatchPrecondition(condition: .onQueue(.main))
        defer {
            refreshRevisions()
        }
        return try operation(controller)
    }

    /// Runs a slow, filesystem-scanning, file-coordinated, or network-backed
    /// `NotesController` call on the serial background FFI queue, then reconciles
    /// revision counters on the main actor before returning.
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

    // MARK: - Spaces

    func spaces() -> [SpaceDto] {
        bookmarkManager.withAccessToAllBookmarks {
            performInteractive { $0.spaces() }
        }
    }

    func activeWorkspace() -> String? {
        performInteractive { $0.activeWorkspace() }
    }

    func spaceAccessState(for space: SpaceDto) -> SpaceAccessState {
        bookmarkManager.accessState(forSpacePath: space.path)
    }

    /// The active Space's bookmarks, most recently added first. Rust checks each
    /// target's `exists` on disk, which needs the Space's security scope.
    func bookmarks() -> [BookmarkDto] {
        if let workspace = activeWorkspace(),
           let items = try? bookmarkManager.withAccess(toPath: workspace, body: {
               performInteractive { $0.bookmarks() }
           })
        {
            return items
        }
        return performInteractive { $0.bookmarks() }
    }

    /// Re-reads the active Space's `bookmarks.json` after outside changes (the
    /// desktop app, or a sync from another device). Posts
    /// `bookmarksDidChangeNotification` only when the list changed.
    func refreshBookmarksFromDisk() async {
        guard let workspace = activeWorkspace() else { return }
        let bookmarkManager = self.bookmarkManager
        _ = await performBackground { controller -> Bool in
            (try? bookmarkManager.withAccess(toPath: workspace) { controller.refreshBookmarks() }) ?? false
        }
    }

    /// Root of the Space that holds `path`: the active Space first, then any other
    /// registered Space (Global Search lists files from all of them). Bookmarks live
    /// in that Space's `.happynotes/bookmarks.json`.
    func bookmarkSpaceRoot(forPath path: String) -> String? {
        let target = BookmarkManager.normalizePath(path)
        let candidates = [activeWorkspace()].compactMap { $0 } + spaces().map(\.path)
        return candidates
            .filter { target.hasPrefix(BookmarkManager.normalizePath($0) + "/") }
            .max { BookmarkManager.normalizePath($0).count < BookmarkManager.normalizePath($1).count }
    }

    /// Whether `path` is a file inside a Space, so it can be bookmarked.
    func canBookmark(path: String) -> Bool {
        bookmarkSpaceRoot(forPath: path) != nil
    }

    func isBookmarked(path: String) -> Bool {
        guard let spaceRoot = bookmarkSpaceRoot(forPath: path) else { return false }
        let normalized = BookmarkManager.normalizePath(path)
        // Another Space's bookmarks.json is read from disk, which needs its scope.
        return (try? bookmarkManager.withAccess(toPath: normalized) {
            performInteractive { $0.isBookmarkedInSpace(spaceRoot: spaceRoot, path: normalized) }
        }) ?? performInteractive { $0.isBookmarkedInSpace(spaceRoot: spaceRoot, path: normalized) }
    }

    /// Adds or removes a bookmark in the Space that holds `path`. Writes that
    /// Space's `bookmarks.json`, so it runs on the background FFI queue with
    /// security-scoped access. Only the active Space's change posts
    /// `bookmarksDidChangeNotification`; another Space's bookmarks load when it opens.
    func setBookmarked(_ bookmarked: Bool, path: String) async throws {
        guard let spaceRoot = bookmarkSpaceRoot(forPath: path) else {
            throw NotesError.Message(detail: "Only files inside a Space can be bookmarked.")
        }
        let bookmarkManager = self.bookmarkManager
        let normalized = BookmarkManager.normalizePath(path)
        try await performBackground { controller in
            try bookmarkManager.withAccess(toPath: normalized) {
                try controller.setBookmarkedInSpace(spaceRoot: spaceRoot, path: normalized, bookmarked: bookmarked)
            }
        }
    }

    func settings() -> SettingsDto {
        performInteractive { $0.settings() }
    }

    @discardableResult
    func updateSettings(_ settings: SettingsDto) throws -> SettingsDto {
        try performInteractive { try $0.updateSettings(settings: settings) }
    }

    @discardableResult
    func mutateSettings(_ mutate: (inout SettingsDto) -> Void) throws -> SettingsDto {
        var next = settings()
        mutate(&next)
        return try updateSettings(next)
    }

    var settingsDefaults: SettingsConstantsDto {
        settingsConstants()
    }

    var accentColorPresets: [PrimaryColorPresetDto] {
        primaryColorPresets()
    }

    func validateMediaFolder(_ raw: String) throws -> ValidatedMediaFolderDto {
        try validateMediaFolderPath(raw: raw)
    }

    /// Resolves an existing folder picked inside the active Space to a normalized
    /// Space-relative media folder path (or flags the Space root).
    func resolveMediaFolder(inSpace spaceRoot: String, chosenDir: String) throws -> ChosenMediaFolderDto {
        try bookmarkManager.withAccess(toPath: spaceRoot) {
            try resolveChosenMediaFolder(workspaceDir: spaceRoot, chosenDir: chosenDir)
        }
    }

    func ancestorFolders(path: String) -> [String] {
        performInteractive { $0.ancestorFolders(path: path) }
    }

    /// Opens a user-picked folder as a Space, persisting its security-scoped
    /// bookmark keyed by the canonical path Rust stores.
    ///
    /// Callers receiving a `URL` from `UIDocumentPickerDelegate` should begin
    /// security-scoped access synchronously in the delegate callback and pass
    /// the resulting `ScopedAccessToken` here so iOS does not revoke the
    /// temporary grant before the background task runs.
    @discardableResult
    func openSpace(
        at folderURL: URL,
        accessToken: ScopedAccessToken? = nil
    ) async throws -> SpaceDto {
        let bookmarkManager = self.bookmarkManager
        let presenter = workspaceMonitor.activeFilePresenter
        let logger = self.logger

        let openedPath: String = try await performBackground { controller in
            let token = accessToken ?? ScopedAccessToken.begin(for: folderURL)
            defer { token.invalidate() }

            // Persist the security-scoped bookmark BEFORE opening the workspace so
            // `spaces.json` can never record a Space without its bookmark saved.
            do {
                try bookmarkManager.saveBookmark(for: folderURL, underSpacePath: folderURL.path)
            } catch {
                logger.warning("Persistent bookmark failed for \(folderURL.path, privacy: .public); retaining session access.")
                bookmarkManager.retainSessionAccess(for: folderURL, underSpacePath: folderURL.path)
            }

            // Use lightweight `.withoutChanges` directory read coordination rather
            // than `.forMerging` write coordination, which can hang or fail on
            // iCloud Drive and File Provider folders.
            try FileCoordinatorHelper.coordinateReading(
                at: folderURL,
                options: .withoutChanges,
                presenter: presenter
            ) { coordinatedURL in
                try controller.openWorkspace(folder: coordinatedURL.path)
            }

            let canonicalPath = controller.activeWorkspace() ?? BookmarkManager.normalizePath(folderURL.path)
            if BookmarkManager.normalizePath(canonicalPath) != BookmarkManager.normalizePath(folderURL.path) {
                do {
                    try bookmarkManager.saveBookmark(for: folderURL, underSpacePath: canonicalPath)
                } catch {
                    bookmarkManager.retainSessionAccess(for: folderURL, underSpacePath: canonicalPath)
                }
            }
            logger.info("Opened Space at \(canonicalPath, privacy: .public)")
            return canonicalPath
        }

        if let match = spaces().first(where: { BookmarkManager.normalizePath($0.path) == BookmarkManager.normalizePath(openedPath) }) {
            return match
        }
        return SpaceDto(
            path: openedPath,
            name: URL(fileURLWithPath: openedPath).lastPathComponent,
            displayPath: openedPath,
            lastOpenedMs: 0,
            pinned: false,
            icon: .none
        )
    }

    /// Creates a new Space folder inside `parentURL`, opens it, and saves a
    /// persistent security-scoped bookmark (falling back to the parent folder's
    /// bookmark if the File Provider disallows child bookmarks).
    @discardableResult
    func createSpace(
        inParent parentURL: URL,
        name: String,
        accessToken: ScopedAccessToken? = nil
    ) async throws -> SpaceDto {
        let bookmarkManager = self.bookmarkManager
        let presenter = workspaceMonitor.activeFilePresenter

        let createdPath: String = try await performBackground { controller in
            let token = accessToken ?? ScopedAccessToken.begin(for: parentURL)
            defer { token.invalidate() }

            let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
            let targetURL = parentURL.appendingPathComponent(trimmedName.isEmpty ? "Space" : trimmedName, isDirectory: true)
            let path = try FileCoordinatorHelper.coordinateWriting(
                at: targetURL,
                options: [],
                presenter: presenter
            ) { _ in
                try controller.createSpace(parentDir: parentURL.path, name: name)
            }

            let createdURL = URL(fileURLWithPath: path)
            do {
                try bookmarkManager.saveBookmark(for: createdURL, underSpacePath: path)
            } catch {
                do {
                    try bookmarkManager.associateBookmark(from: parentURL, withSpacePath: path)
                } catch {
                    bookmarkManager.retainSessionAccess(for: parentURL, underSpacePath: path)
                }
            }
            return path
        }

        if let match = spaces().first(where: { BookmarkManager.normalizePath($0.path) == BookmarkManager.normalizePath(createdPath) }) {
            return match
        }
        return SpaceDto(
            path: createdPath,
            name: URL(fileURLWithPath: createdPath).lastPathComponent,
            displayPath: createdPath,
            lastOpenedMs: 0,
            pinned: false,
            icon: .none
        )
    }

    /// Opens an already-registered Space via its stored security-scoped bookmark.
    func openExistingSpace(_ space: SpaceDto) async throws {
        let state = spaceAccessState(for: space)
        switch state {
        case .accessible:
            break
        case .missing:
            throw SpaceAccessError.missingFolder(path: space.path)
        case .permissionRevoked:
            throw SpaceAccessError.permissionRevoked(path: space.path)
        }

        let bookmarkManager = self.bookmarkManager
        let presenter = workspaceMonitor.activeFilePresenter
        let spacePath = space.path

        try await performBackground { controller in
            // Opening restores the Space's tabs, and Rust drops tabs whose files are
            // gone. Tabs can hold files from other Spaces, so every Space's scope is
            // needed to check them.
            try bookmarkManager.withAccessToAllBookmarks {
                try bookmarkManager.withAccess(toPath: spacePath) {
                    let url = URL(fileURLWithPath: spacePath)
                    try FileCoordinatorHelper.coordinateReading(
                        at: url,
                        options: .withoutChanges,
                        presenter: presenter
                    ) { coordinatedURL in
                        try controller.openWorkspace(folder: coordinatedURL.path)
                    }
                }
            }
        }
    }

    /// Re-authorizes a missing or permission-revoked Space with a newly picked
    /// folder URL, removing the stale entry if the path changed.
    @discardableResult
    func reauthorizeSpace(
        _ oldSpace: SpaceDto,
        with newURL: URL,
        accessToken: ScopedAccessToken? = nil
    ) async throws -> SpaceDto {
        let wasPinned = oldSpace.pinned
        let opened = try await openSpace(at: newURL, accessToken: accessToken)
        if BookmarkManager.normalizePath(oldSpace.path) != BookmarkManager.normalizePath(opened.path) {
            removeSpace(path: oldSpace.path)
        }
        if wasPinned {
            setSpacePinned(path: opened.path, pinned: true)
        }
        return spaces().first(where: { BookmarkManager.normalizePath($0.path) == BookmarkManager.normalizePath(opened.path) }) ?? opened
    }

    func setSpacePinned(path: String, pinned: Bool) {
        performInteractive { $0.setSpacePinned(path: path, pinned: pinned) }
    }

    func removeSpace(path: String) {
        bookmarkManager.removeBookmark(forSpaceRoot: path)
        performInteractive { $0.removeSpace(path: path) }
    }

    func setSpaceEmoji(folder: String, emoji: String) async throws {
        let bookmarkManager = self.bookmarkManager
        let presenter = workspaceMonitor.activeFilePresenter

        try await performBackground { controller in
            try bookmarkManager.withAccess(toPath: folder) {
                let metadataURL = URL(fileURLWithPath: folder)
                    .appendingPathComponent(".happynotes", isDirectory: true)
                    .appendingPathComponent("space.json", isDirectory: false)
                try FileCoordinatorHelper.coordinateWriting(
                    at: metadataURL,
                    options: [],
                    presenter: presenter
                ) { _ in
                    try controller.setSpaceEmoji(folder: folder, emoji: emoji)
                }
            }
        }
    }

    func setSpaceImage(
        folder: String,
        imageURL: URL,
        imageAccessToken: ScopedAccessToken? = nil
    ) async throws {
        let bookmarkManager = self.bookmarkManager
        let presenter = workspaceMonitor.activeFilePresenter

        try await performBackground { controller in
            let token = imageAccessToken ?? ScopedAccessToken.begin(for: imageURL)
            defer { token.invalidate() }

            try bookmarkManager.withAccess(toPath: folder) {
                let metadataURL = URL(fileURLWithPath: folder)
                    .appendingPathComponent(".happynotes", isDirectory: true)
                    .appendingPathComponent("space.json", isDirectory: false)
                try FileCoordinatorHelper.coordinateWriting(
                    at: metadataURL,
                    options: [],
                    presenter: presenter
                ) { _ in
                    try controller.setSpaceImage(folder: folder, imagePath: imageURL.path)
                }
            }
        }
    }

    func clearSpaceIcon(folder: String) async throws {
        let bookmarkManager = self.bookmarkManager
        let presenter = workspaceMonitor.activeFilePresenter

        try await performBackground { controller in
            try bookmarkManager.withAccess(toPath: folder) {
                let metadataURL = URL(fileURLWithPath: folder)
                    .appendingPathComponent(".happynotes", isDirectory: true)
                    .appendingPathComponent("space.json", isDirectory: false)
                try FileCoordinatorHelper.coordinateWriting(
                    at: metadataURL,
                    options: [],
                    presenter: presenter
                ) { _ in
                    try controller.clearSpaceIcon(folder: folder)
                }
            }
        }
    }

    func reloadSpaces() async {
        let bookmarkManager = self.bookmarkManager
        await performBackground { controller in
            bookmarkManager.withAccessToAllBookmarks {
                controller.reloadSpaces()
            }
        }
    }

    // MARK: - Workspace Filesystem Operations (Coordinated & Background)

    func listDirectory(folder: String) async throws -> [FileEntryDto] {
        let bookmarkManager = self.bookmarkManager
        let presenter = workspaceMonitor.activeFilePresenter

        return try await performBackground { controller in
            try bookmarkManager.withAccess(toPath: folder) {
                let url = URL(fileURLWithPath: folder)
                return try FileCoordinatorHelper.coordinateReading(
                    at: url,
                    options: .withoutChanges,
                    presenter: presenter
                ) { coordinatedURL in
                    try controller.listDirectory(folder: coordinatedURL.path)
                }
            }
        }
    }

    func mediaUsages(path: String, spaceRoot: String) async throws -> MediaUsagesDto {
        let bookmarkManager = self.bookmarkManager
        let presenter = workspaceMonitor.activeFilePresenter
        return try await performBackground { controller in
            try bookmarkManager.withAccess(toPath: spaceRoot) {
                try FileCoordinatorHelper.coordinateReading(
                    at: URL(fileURLWithPath: spaceRoot),
                    options: .withoutChanges,
                    presenter: presenter
                ) { root in
                    try controller.mediaUsages(folder: root.path, path: path)
                }
            }
        }
    }

    func folderStats(folder: String) async throws -> FolderStatsDto {
        let bookmarkManager = self.bookmarkManager
        let controller = self.controller

        let result: Result<FolderStatsDto, Error> = await withCheckedContinuation { continuation in
            statsQueue.async {
                do {
                    let stats = try bookmarkManager.withAccess(toPath: folder) {
                        try controller.folderStats(folder: folder)
                    }
                    continuation.resume(returning: .success(stats))
                } catch {
                    continuation.resume(returning: .failure(error))
                }
            }
        }
        return try result.get()
    }

    @discardableResult
    func createMarkdownFile(in folder: String) async throws -> FileEntryDto {
        let bookmarkManager = self.bookmarkManager
        let presenter = workspaceMonitor.activeFilePresenter

        return try await performBackground { controller in
            try bookmarkManager.withAccess(toPath: folder) {
                let url = URL(fileURLWithPath: folder)
                return try FileCoordinatorHelper.coordinateReading(
                    at: url,
                    options: .withoutChanges,
                    presenter: presenter
                ) { coordinatedURL in
                    try controller.createMarkdownFile(folder: coordinatedURL.path)
                }
            }
        }
    }

    @discardableResult
    func createCanvasFile(in folder: String) async throws -> FileEntryDto {
        let bookmarkManager = self.bookmarkManager
        let presenter = workspaceMonitor.activeFilePresenter

        return try await performBackground { controller in
            try bookmarkManager.withAccess(toPath: folder) {
                let url = URL(fileURLWithPath: folder)
                return try FileCoordinatorHelper.coordinateReading(
                    at: url,
                    options: .withoutChanges,
                    presenter: presenter
                ) { coordinatedURL in
                    try controller.createCanvasFile(folder: coordinatedURL.path)
                }
            }
        }
    }

    @discardableResult
    func createFolder(in parent: String) async throws -> FileEntryDto {
        let bookmarkManager = self.bookmarkManager
        let presenter = workspaceMonitor.activeFilePresenter

        return try await performBackground { controller in
            try bookmarkManager.withAccess(toPath: parent) {
                let url = URL(fileURLWithPath: parent)
                return try FileCoordinatorHelper.coordinateReading(
                    at: url,
                    options: .withoutChanges,
                    presenter: presenter
                ) { coordinatedURL in
                    try controller.createFolder(parent: coordinatedURL.path)
                }
            }
        }
    }

    /// Renames `entry` to `newName` and rewrites relative references in closed
    /// `.canvas.json` files inside the active workspace, matching desktop.
    @discardableResult
    func renameItem(
        entry: FileEntryDto,
        newName: String
    ) async throws -> (newPath: String, rewriteReport: ClosedCanvasRewriteReportDto) {
        let bookmarkManager = self.bookmarkManager
        let presenter = workspaceMonitor.activeFilePresenter
        let currentURL = URL(fileURLWithPath: entry.path)
        let targetURL = currentURL.deletingLastPathComponent().appendingPathComponent(newName)

        return try await performBackground { controller in
            try bookmarkManager.withAccess(toPath: entry.path) {
                let newPath = try FileCoordinatorHelper.coordinateRename(
                    from: currentURL,
                    to: targetURL,
                    presenter: presenter
                ) { _, _ in
                    try controller.renameItem(currentPath: entry.path, newName: newName)
                }

                let report: ClosedCanvasRewriteReportDto
                if newPath != entry.path {
                    let relocation = ReferenceRelocationDto(
                        oldPath: entry.path,
                        newPath: newPath,
                        isDir: entry.isDir
                    )
                    report = controller.rewriteClosedCanvases(relocations: [relocation])
                } else {
                    report = ClosedCanvasRewriteReportDto(
                        scanned: 0,
                        updated: 0,
                        skippedOpen: 0,
                        skippedUnreadable: 0
                    )
                }
                return (newPath, report)
            }
        }
    }

    /// Moves `entries` into `destinationDir` and rewrites relative references in
    /// closed `.canvas.json` files inside the active workspace, matching desktop.
    @discardableResult
    func moveItems(
        entries: [FileEntryDto],
        to destinationDir: String
    ) async throws -> (outcome: MoveItemsOutcomeDto, rewriteReport: ClosedCanvasRewriteReportDto) {
        let bookmarkManager = self.bookmarkManager
        let presenter = workspaceMonitor.activeFilePresenter
        let sourcePaths = entries.map(\.path)
        let sourceURLs = sourcePaths.map { URL(fileURLWithPath: $0) }
        let destinationURL = URL(fileURLWithPath: destinationDir)

        return try await performBackground { controller in
            try bookmarkManager.withAccess(toPath: destinationDir) {
                let outcome = try FileCoordinatorHelper.coordinateMoving(
                    sources: sourceURLs,
                    destinationFolder: destinationURL,
                    presenter: presenter
                ) {
                    controller.moveItems(sourcePaths: sourcePaths, destinationDir: destinationDir)
                }

                let report: ClosedCanvasRewriteReportDto
                if !outcome.moved.isEmpty {
                    let relocations = outcome.moved.map {
                        ReferenceRelocationDto(
                            oldPath: $0.oldPath,
                            newPath: $0.newPath,
                            isDir: $0.isDir
                        )
                    }
                    report = controller.rewriteClosedCanvases(relocations: relocations)
                } else {
                    report = ClosedCanvasRewriteReportDto(
                        scanned: 0,
                        updated: 0,
                        skippedOpen: 0,
                        skippedUnreadable: 0
                    )
                }
                return (outcome, report)
            }
        }
    }

    @discardableResult
    func duplicateItem(path: String) async throws -> FileEntryDto {
        let bookmarkManager = self.bookmarkManager
        let presenter = workspaceMonitor.activeFilePresenter
        let itemURL = URL(fileURLWithPath: path)

        return try await performBackground { controller in
            try bookmarkManager.withAccess(toPath: path) {
                try FileCoordinatorHelper.coordinateReading(
                    at: itemURL,
                    options: [],
                    presenter: presenter
                ) { _ in
                    try controller.duplicateItem(sourcePath: path)
                }
            }
        }
    }

    func trashItem(path: String) async throws {
        let bookmarkManager = self.bookmarkManager
        let presenter = workspaceMonitor.activeFilePresenter
        let itemURL = URL(fileURLWithPath: path)

        try await performBackground { controller in
            try bookmarkManager.withAccess(toPath: path) {
                try FileCoordinatorHelper.coordinateWriting(
                    at: itemURL,
                    options: .forDeleting,
                    presenter: presenter
                ) { coordinatedURL in
                    try controller.trashItem(path: coordinatedURL.path)
                }
            }
        }
    }

    /// Always executes on the serial background queue so `PlatformHttpFetcher.get`
    /// never blocks the main thread.
    func fetchLinkPreview(pageUrl: String) async throws -> CachedLinkPreviewDto {
        try await performBackground { controller in
            try controller.fetchLinkPreview(pageUrl: pageUrl)
        }
    }

    // MARK: - Note Sessions (Coordinated I/O + Main-Thread Editing)

    /// Opens a `NoteSession` on the background queue with security-scoped access
    /// and `NSFileCoordinator` reading coordination (materializing iCloud Drive
    /// placeholders if needed). Interactive editing calls on the returned
    /// `NoteSession` run synchronously on the main thread per the FFI Dispatch Policy.
    func openNoteSession(path: String) async throws -> NoteSession {
        let bookmarkManager = self.bookmarkManager
        let presenter = workspaceMonitor.activeFilePresenter

        return try await performBackground { controller in
            try bookmarkManager.withAccess(toPath: path) {
                let url = URL(fileURLWithPath: path)
                return try FileCoordinatorHelper.coordinateReading(
                    at: url,
                    options: [],
                    presenter: presenter
                ) { coordinatedURL in
                    try controller.openNoteSession(path: coordinatedURL.path)
                }
            }
        }
    }

    /// Checks whether the backing file for `session` changed on disk since it was
    /// opened or last saved, wrapped in security-scoped access.
    func noteSessionDiskChanged(_ session: NoteSession, path: String) throws -> Bool {
        try bookmarkManager.withAccess(toPath: path) {
            try session.diskChanged()
        }
    }

    /// Saves `session` back to its file using `NSFileCoordinator` writing access
    /// on the background queue. Preserves original bytes verbatim if unmodified.
    @discardableResult
    func saveNoteSession(_ session: NoteSession, path: String) async throws -> UInt64 {
        let bookmarkManager = self.bookmarkManager
        let presenter = workspaceMonitor.activeFilePresenter

        return try await performBackground { _ in
            try bookmarkManager.withAccess(toPath: path) {
                let url = URL(fileURLWithPath: path)
                return try FileCoordinatorHelper.coordinateWriting(
                    at: url,
                    options: [],
                    presenter: presenter
                ) { _ in
                    try session.save()
                }
            }
        }
    }

    /// Saves `session` to a new path (for example during a Save As conflict resolution)
    /// using `NSFileCoordinator` writing access on the background queue.
    @discardableResult
    func saveNoteSessionAs(_ session: NoteSession, to destinationPath: String) async throws -> UInt64 {
        let bookmarkManager = self.bookmarkManager
        let presenter = workspaceMonitor.activeFilePresenter

        return try await performBackground { _ in
            try bookmarkManager.withAccess(toPath: destinationPath) {
                let url = URL(fileURLWithPath: destinationPath)
                return try FileCoordinatorHelper.coordinateWriting(
                    at: url,
                    options: .forReplacing,
                    presenter: presenter
                ) { coordinatedURL in
                    try session.saveAs(path: coordinatedURL.path)
                }
            }
        }
    }

    func closeNoteSession(_ session: NoteSession) {
        performInteractive { controller in
            _ = controller.closeNoteSession(sessionId: session.id())
        }
    }

    // MARK: - Editor Pickers (Quick Open Index, Code Languages)

    private var cachedCodeLanguages: [CodeLanguageInfoDto]?

    /// Languages offered by a code block's language picker (cached; the list is static).
    func supportedCodeLanguages() -> [CodeLanguageInfoDto] {
        if let cachedCodeLanguages {
            return cachedCodeLanguages
        }
        let languages = controller.supportedCodeLanguages()
        cachedCodeLanguages = languages
        return languages
    }

    /// Re-indexes the active Space for quick open and the `[[` note link picker.
    /// Scans the filesystem, so it runs on the background FFI queue with
    /// security-scoped access to the Space.
    func refreshQuickOpenIndex(activeFile: String?) async {
        let bookmarkManager = self.bookmarkManager
        let workspace = controller.activeWorkspace()
        _ = await performBackground { controller -> UInt64 in
            let refresh = {
                controller.refreshQuickOpen(openTabs: [], recentFiles: [], activeTabId: -1, activeFile: activeFile)
            }
            guard let workspace else { return refresh() }
            return (try? bookmarkManager.withAccess(toPath: workspace) { refresh() }) ?? refresh()
        }
    }

    /// Markdown notes matching `query` in the quick open index, excluding `excludingPath`.
    func searchNotes(query: String, excludingPath: String?, limit: Int) -> [QuickOpenHitDto] {
        let excluded = excludingPath.map(BookmarkManager.normalizePath)
        let response = controller.searchQuickOpen(query: query, limit: UInt32(max(limit * 4, 100)))
        var hits: [QuickOpenHitDto] = []
        for item in response.items where item.kind == "markdown" {
            if let path = item.path, let excluded, BookmarkManager.normalizePath(path) == excluded {
                continue
            }
            hits.append(item)
            if hits.count >= limit { break }
        }
        return hits
    }

    // MARK: - Global Search (Multi-Space, Background)

    /// Cooperatively cancels any in-flight multi-Space search scan in Rust.
    func cancelGlobalSearch() {
        controller.cancelSearch()
    }

    /// Searches files, folders, and full-text note/canvas contents across all
    /// registered Spaces (or only the currently open Space when `currentSpaceOnly`
    /// is true), prioritizing the open Space first. Runs off the main thread
    /// while holding security-scoped access to every Space bookmark.
    func searchAllSpaces(
        query: String,
        options: SearchOptionsDto = SearchOptionsDto(
            caseSensitive: false,
            wholeWord: false,
            useRegex: false
        ),
        activeFile: String? = nil,
        currentSpaceOnly: Bool = false,
        fileKinds: [EntryKindDto] = []
    ) async -> MultiSpaceSearchResponseDto {
        let controller = self.controller
        let bookmarkManager = self.bookmarkManager
        let logger = self.logger

        return await withCheckedContinuation { continuation in
            searchQueue.async {
                let start = CFAbsoluteTimeGetCurrent()
                let response = bookmarkManager.withAccessToAllBookmarks {
                    controller.searchAllSpaces(
                        openTabs: [],
                        activeFile: activeFile,
                        query: query,
                        options: options,
                        currentSpaceOnly: currentSpaceOnly,
                        fileKinds: fileKinds
                    )
                }
                let elapsedMs = Int((CFAbsoluteTimeGetCurrent() - start) * 1000)
                logger.debug(
                    "Global search finished in \(elapsedMs, privacy: .public)ms (scanned=\(response.scannedFiles, privacy: .public), spaces=\(response.spaces.count, privacy: .public), truncated=\(response.truncated, privacy: .public))"
                )
                continuation.resume(returning: response)
            }
        }
    }
}

/// Alerts show `error.localizedDescription`, so give Rust errors their plain message
/// (UniFFI's own conformance is turned off in `crates/notes-ffi/uniffi.toml`; its default
/// reads `NotesError.Message(detail: "…")`).
extension NotesError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .Message(let detail):
            return detail
        case .SessionNotFound(let sessionId):
            return "Session \(sessionId) was not found or has been closed."
        case .InvalidId(let value):
            return "Invalid UUID: \(value)"
        }
    }
}
