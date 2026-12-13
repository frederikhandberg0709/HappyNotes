import Foundation

/// Observes external filesystem changes in the active Space and currently viewed
/// directory using both `NSFilePresenter` (for iCloud Drive, Files app, and
/// third-party File Providers) and a `DispatchSourceFileSystemObject` fallback
/// (for direct local POSIX writes that bypass `NSFileCoordinator`).
///
/// Events are debounced before notifying the main actor so bursty sync updates
/// refresh the UI smoothly without flicker.
@MainActor
final class WorkspaceMonitor {
    private let bookmarkManager: BookmarkManager
    private let onExternalChange: @MainActor (String?) -> Void

    private var monitoredSpaceRoot: String?
    private var monitoredDirectoryPath: String?
    private var isPaused = false

    private var spacePresenter: DirectoryFilePresenter?
    private var directoryWatcher: DirectoryDispatchWatcher?
    private var debounceWorkItem: DispatchWorkItem?

    /// Active `NSFilePresenter` passed to `NSFileCoordinator(filePresenter:)`
    /// so our own writes do not deadlock or trigger redundant self-reloads.
    var activeFilePresenter: NSFilePresenter? {
        spacePresenter
    }

    init(
        bookmarkManager: BookmarkManager,
        onExternalChange: @escaping @MainActor (String?) -> Void
    ) {
        self.bookmarkManager = bookmarkManager
        self.onExternalChange = onExternalChange
    }

    deinit {
        debounceWorkItem?.cancel()
        if let presenter = spacePresenter {
            NSFileCoordinator.removeFilePresenter(presenter)
            presenter.stop()
        }
        directoryWatcher?.stop()
    }

    func monitor(spaceRoot: String?, directoryPath: String?) {
        let normalizedRoot = spaceRoot.map(BookmarkManager.normalizePath)
        let normalizedDir = directoryPath.map(BookmarkManager.normalizePath)

        if normalizedRoot == monitoredSpaceRoot && normalizedDir == monitoredDirectoryPath {
            return
        }

        monitoredSpaceRoot = normalizedRoot
        monitoredDirectoryPath = normalizedDir

        guard !isPaused else { return }
        rebuildMonitors()
    }

    /// Removes active `NSFilePresenter` registrations when the app enters the
    /// background, as recommended by Apple to avoid background termination.
    func pause() {
        guard !isPaused else { return }
        isPaused = true
        teardownMonitors()
    }

    /// Re-registers `NSFilePresenter` and directory watcher when returning to
    /// the foreground.
    func resume() {
        guard isPaused else { return }
        isPaused = false
        rebuildMonitors()
    }

    func stop() {
        monitoredSpaceRoot = nil
        monitoredDirectoryPath = nil
        teardownMonitors()
    }

    private func rebuildMonitors() {
        teardownMonitors()

        if let root = monitoredSpaceRoot {
            let token = bookmarkManager.beginScopedAccess(forPath: root)
            let presenter = DirectoryFilePresenter(
                url: URL(fileURLWithPath: root),
                accessToken: token
            ) { [weak self] changedPath in
                Task { @MainActor [weak self] in
                    self?.scheduleChange(changedPath: changedPath)
                }
            }
            NSFileCoordinator.addFilePresenter(presenter)
            self.spacePresenter = presenter
        }

        if let dir = monitoredDirectoryPath ?? monitoredSpaceRoot {
            let token = bookmarkManager.beginScopedAccess(forPath: dir)
            let watcher = DirectoryDispatchWatcher(
                directoryPath: dir,
                accessToken: token
            ) { [weak self] in
                Task { @MainActor [weak self] in
                    self?.scheduleChange(changedPath: dir)
                }
            }
            watcher.start()
            self.directoryWatcher = watcher
        }
    }

    private func teardownMonitors() {
        debounceWorkItem?.cancel()
        debounceWorkItem = nil

        if let presenter = spacePresenter {
            NSFileCoordinator.removeFilePresenter(presenter)
            presenter.stop()
            spacePresenter = nil
        }
        directoryWatcher?.stop()
        directoryWatcher = nil
    }

    private func scheduleChange(changedPath: String?) {
        debounceWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                self?.onExternalChange(changedPath)
            }
        }
        debounceWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: workItem)
    }
}

private final class DirectoryFilePresenter: NSObject, NSFilePresenter {
    let presentedItemURL: URL?
    let presentedItemOperationQueue: OperationQueue

    private let accessToken: ScopedAccessToken?
    private let onChange: @Sendable (String?) -> Void

    init(
        url: URL,
        accessToken: ScopedAccessToken?,
        onChange: @escaping @Sendable (String?) -> Void
    ) {
        self.presentedItemURL = url
        self.accessToken = accessToken
        self.onChange = onChange

        let queue = OperationQueue()
        queue.name = "world.happydiamond.happynotes.file-presenter"
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .utility
        self.presentedItemOperationQueue = queue
        super.init()
    }

    func stop() {
        accessToken?.invalidate()
    }

    func presentedItemDidChange() {
        onChange(presentedItemURL?.path)
    }

    func presentedItemDidMove(to newURL: URL) {
        onChange(newURL.path)
    }

    func accommodatePresentedItemDeletion(completionHandler: @escaping (Error?) -> Void) {
        onChange(presentedItemURL?.path)
        completionHandler(nil)
    }

    func presentedSubitemDidAppear(at url: URL) {
        onChange(url.deletingLastPathComponent().path)
    }

    func presentedSubitemDidChange(at url: URL) {
        onChange(url.deletingLastPathComponent().path)
    }

    func presentedSubitem(at oldURL: URL, didMoveTo newURL: URL) {
        onChange(newURL.deletingLastPathComponent().path)
    }

    func accommodatePresentedSubitemDeletion(at url: URL, completionHandler: @escaping (Error?) -> Void) {
        onChange(url.deletingLastPathComponent().path)
        completionHandler(nil)
    }
}

private final class DirectoryDispatchWatcher {
    private let directoryPath: String
    private let accessToken: ScopedAccessToken?
    private let onChange: @Sendable () -> Void
    private let queue = DispatchQueue(label: "world.happydiamond.happynotes.dir-watch", qos: .utility)

    private var fileDescriptor: Int32 = -1
    private var source: DispatchSourceFileSystemObject?

    init(
        directoryPath: String,
        accessToken: ScopedAccessToken?,
        onChange: @escaping @Sendable () -> Void
    ) {
        self.directoryPath = directoryPath
        self.accessToken = accessToken
        self.onChange = onChange
    }

    deinit {
        stop()
    }

    func start() {
        let fd = open(directoryPath, O_EVTONLY)
        guard fd >= 0 else { return }
        fileDescriptor = fd

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .delete, .rename, .extend, .attrib],
            queue: queue
        )
        source.setEventHandler { [onChange] in
            onChange()
        }
        source.setCancelHandler { [fd] in
            close(fd)
        }
        self.source = source
        source.resume()
    }

    func stop() {
        if let source {
            source.cancel()
            self.source = nil
            self.fileDescriptor = -1
        } else if fileDescriptor >= 0 {
            close(fileDescriptor)
            fileDescriptor = -1
        }
        accessToken?.invalidate()
    }
}
