import Foundation

/// Coordinates Rust filesystem reads and writes with iCloud Drive and third-party
/// File Provider extensions from the Swift boundary.
///
/// Architectural decision (recorded in `docs/architecture.md`):
/// HappyNotes coordinates file access in Swift around FFI calls rather than
/// embedding Apple-specific coordination callbacks inside `notes-core` or
/// `notes-ffi`. Passing the active `NSFilePresenter` avoids deadlocks and
/// prevents self-writes from triggering redundant external-change reloads.
///
/// All methods here block synchronously while `NSFileCoordinator` acquires locks
/// or materializes iCloud placeholders, so they MUST ONLY be called from
/// `NotesStore`'s background FFI queue (or `MediaFileLoader`'s queue, which
/// reads media files outside the FFI).
enum FileCoordinatorHelper {
    private static let coordinationQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "world.happydiamond.happynotes.file-coordination"
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInitiated
        return queue
    }()

    static func coordinateReading<T>(
        at url: URL,
        options: NSFileCoordinator.ReadingOptions = [],
        presenter: NSFilePresenter?,
        body: (URL) throws -> T
    ) throws -> T {
        let coordinator = NSFileCoordinator(filePresenter: presenter)
        var coordinationError: NSError?
        var bodyResult: Result<T, Error>?

        coordinator.coordinate(readingItemAt: url, options: options, error: &coordinationError) { coordinatedURL in
            bodyResult = Result { try body(coordinatedURL) }
        }

        if let coordinationError {
            throw coordinationError
        }
        guard let bodyResult else {
            throw NotesError.Message(message: "File coordination did not execute for \(url.lastPathComponent).")
        }
        return try bodyResult.get()
    }

    static func coordinateWriting<T>(
        at url: URL,
        options: NSFileCoordinator.WritingOptions = [],
        presenter: NSFilePresenter?,
        body: (URL) throws -> T
    ) throws -> T {
        let coordinator = NSFileCoordinator(filePresenter: presenter)
        var coordinationError: NSError?
        var bodyResult: Result<T, Error>?

        coordinator.coordinate(writingItemAt: url, options: options, error: &coordinationError) { coordinatedURL in
            bodyResult = Result { try body(coordinatedURL) }
        }

        if let coordinationError {
            throw coordinationError
        }
        guard let bodyResult else {
            throw NotesError.Message(message: "File coordination did not execute for \(url.lastPathComponent).")
        }
        return try bodyResult.get()
    }

    static func coordinateRename<T>(
        from sourceURL: URL,
        to destinationURL: URL,
        presenter: NSFilePresenter?,
        body: (URL, URL) throws -> T
    ) throws -> T {
        let coordinator = NSFileCoordinator(filePresenter: presenter)
        var coordinationError: NSError?
        var bodyResult: Result<T, Error>?

        coordinator.coordinate(
            writingItemAt: sourceURL,
            options: .forMoving,
            writingItemAt: destinationURL,
            options: .forReplacing,
            error: &coordinationError
        ) { newSource, newDest in
            bodyResult = Result { try body(newSource, newDest) }
        }

        if let coordinationError {
            throw coordinationError
        }
        guard let bodyResult else {
            throw NotesError.Message(message: "Rename coordination did not execute.")
        }
        return try bodyResult.get()
    }

    static func coordinateMoving<T: Sendable>(
        sources: [URL],
        destinationFolder: URL,
        presenter: NSFilePresenter?,
        body: @escaping @Sendable () throws -> T
    ) throws -> T {
        let coordinator = NSFileCoordinator(filePresenter: presenter)
        var intents: [NSFileAccessIntent] = sources.map {
            NSFileAccessIntent.writingIntent(with: $0, options: .forMoving)
        }
        intents.append(NSFileAccessIntent.readingIntent(with: destinationFolder, options: .withoutChanges))

        let semaphore = DispatchSemaphore(value: 0)
        let box = ResultBox<T>()

        coordinator.coordinate(with: intents, queue: coordinationQueue) { error in
            if let error {
                box.set(.failure(error))
            } else {
                box.set(Result { try body() })
            }
            semaphore.signal()
        }

        semaphore.wait()
        guard let outcome = box.get() else {
            throw NotesError.Message(message: "Move coordination did not complete.")
        }
        return try outcome.get()
    }
}

private final class ResultBox<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var result: Result<T, Error>?

    func set(_ value: Result<T, Error>) {
        lock.lock()
        result = value
        lock.unlock()
    }

    func get() -> Result<T, Error>? {
        lock.lock()
        defer { lock.unlock() }
        return result
    }
}
