import Foundation

/// Downloading pasted image and video links into the Space's media folder, as
/// desktop does when a media link is pasted: an X post link is first resolved to
/// its video or photo, the file is streamed to a temporary file, and Rust
/// validates it and saves it into the configured media folder.
/// (`pastedMediaLinks(text:)` from Rust finds the links in pasted text.)
extension NotesStore {
    /// Downloads `link` and saves it next to `targetDocumentPath` per the media
    /// folder setting. `progress` gets the fraction done, or `nil` while the size
    /// is unknown.
    func downloadPastedMedia(
        _ link: PastedMediaLinkDto,
        targetDocumentPath: String?,
        progress: @escaping @MainActor (Double?) -> Void = { _ in }
    ) async throws -> ImportedMediaDto {
        let linkURL = link.url
        let mediaURLString = try await performBackground { controller in
            try controller.resolveMediaDownloadUrl(url: linkURL)
        }
        guard let mediaURL = URL(string: mediaURLString) else {
            throw NotesError.Message(detail: "Only HTTP and HTTPS media URLs can be downloaded.")
        }

        let download = try await WebMediaDownload.run(
            url: mediaURL,
            referer: link.referer,
            isVideo: link.isVideo,
            maxBytes: Int64(clamping: link.maxBytes),
            progress: progress
        )
        defer { try? FileManager.default.removeItem(at: download.fileURL) }

        let bookmarkManager = self.bookmarkManager
        let accessPath = targetDocumentPath ?? activeWorkspace() ?? download.fileURL.path
        return try await performBackground { controller in
            try bookmarkManager.withAccess(toPath: accessPath) {
                try controller.saveDownloadedMedia(
                    tempPath: download.fileURL.path,
                    finalUrl: download.finalURL,
                    contentDisposition: download.contentDisposition,
                    contentType: download.contentType,
                    targetDocumentPath: targetDocumentPath,
                    alt: ""
                )
            }
        }
    }
}

/// One streamed `URLSession` download to a temporary file, with desktop's limits:
/// a size cap, a 30 s inactivity timeout, no cookies, and one retry with a
/// `Referer` when the server refuses a plain request.
final class WebMediaDownload: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    struct Result: Sendable {
        let fileURL: URL
        let finalURL: String
        let contentType: String
        let contentDisposition: String
    }

    private static let userAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"

    static func run(
        url: URL,
        referer: String,
        isVideo: Bool,
        maxBytes: Int64,
        progress: @escaping @MainActor (Double?) -> Void
    ) async throws -> Result {
        do {
            return try await WebMediaDownload(maxBytes: maxBytes, progress: progress)
                .start(url: url, referer: nil, isVideo: isVideo)
        } catch let error as DownloadError {
            guard case .httpStatus(let status) = error, status == 401 || status == 403,
                  let refererURL = URL(string: referer), refererURL.scheme?.hasPrefix("http") == true
            else {
                throw error
            }
            return try await WebMediaDownload(maxBytes: maxBytes, progress: progress)
                .start(url: url, referer: referer, isVideo: isVideo)
        }
    }

    enum DownloadError: LocalizedError {
        case httpStatus(Int)
        case tooLarge
        case unsupportedURL

        var errorDescription: String? {
            switch self {
            case .httpStatus(let status) where status == 401 || status == 403:
                return "The remote server blocked downloading this media (HTTP \(status))."
            case .httpStatus(let status) where status == 404 || status == 410:
                return "The media file could not be found on the remote server (HTTP \(status))."
            case .httpStatus(let status):
                return "Remote server returned an error (HTTP \(status))."
            case .tooLarge:
                return "Media file is too large to download."
            case .unsupportedURL:
                return "Only HTTP and HTTPS media URLs can be downloaded."
            }
        }
    }

    private let maxBytes: Int64
    private let progress: @MainActor (Double?) -> Void
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Result, Error>?
    private var savedResult: Result?
    private var failure: Error?

    private init(maxBytes: Int64, progress: @escaping @MainActor (Double?) -> Void) {
        self.maxBytes = maxBytes
        self.progress = progress
    }

    private func start(url: URL, referer: String?, isVideo: Bool) async throws -> Result {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            throw DownloadError.unsupportedURL
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 15 * 60
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCache = nil
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        var request = URLRequest(url: url)
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(
            isVideo
                ? "video/mp4,video/webm,video/quicktime,video/*;q=0.9,*/*;q=0.5"
                : "image/avif,image/webp,image/png,image/jpeg,image/gif,image/svg+xml,image/*;q=0.9,video/*;q=0.5,*/*;q=0.3",
            forHTTPHeaderField: "Accept"
        )
        if let referer {
            request.setValue(referer, forHTTPHeaderField: "Referer")
        }
        let task = session.downloadTask(with: request)

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.lock()
                self.continuation = continuation
                lock.unlock()
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    private func fail(_ error: Error) {
        lock.lock()
        if failure == nil { failure = error }
        lock.unlock()
    }

    // MARK: URLSessionDownloadDelegate

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        if totalBytesWritten > maxBytes || totalBytesExpectedToWrite > maxBytes {
            fail(DownloadError.tooLarge)
            downloadTask.cancel()
            return
        }
        let fraction: Double? = totalBytesExpectedToWrite > 0
            ? Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
            : nil
        let progress = self.progress
        Task { @MainActor in progress(fraction) }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        let response = downloadTask.response as? HTTPURLResponse
        let status = response?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            fail(DownloadError.httpStatus(status))
            return
        }
        // `location` is deleted when this method returns.
        let staged = FileManager.default.temporaryDirectory
            .appendingPathComponent("happynotes-webmedia-\(UUID().uuidString).tmp")
        do {
            try FileManager.default.moveItem(at: location, to: staged)
        } catch {
            fail(error)
            return
        }
        let result = Result(
            fileURL: staged,
            finalURL: response?.url?.absoluteString ?? downloadTask.originalRequest?.url?.absoluteString ?? "",
            contentType: response?.value(forHTTPHeaderField: "Content-Type") ?? "",
            contentDisposition: response?.value(forHTTPHeaderField: "Content-Disposition") ?? ""
        )
        lock.lock()
        savedResult = result
        lock.unlock()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let continuation = self.continuation
        self.continuation = nil
        let failure = self.failure
        let saved = savedResult
        lock.unlock()

        if let failure {
            if let saved { try? FileManager.default.removeItem(at: saved.fileURL) }
            continuation?.resume(throwing: failure)
        } else if let error {
            if let saved { try? FileManager.default.removeItem(at: saved.fileURL) }
            continuation?.resume(throwing: error)
        } else if let saved {
            continuation?.resume(returning: saved)
        } else {
            continuation?.resume(throwing: NotesError.Message(
                detail: "Could not download media from the remote server."
            ))
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        let scheme = request.url?.scheme?.lowercased()
        completionHandler(scheme == "http" || scheme == "https" ? request : nil)
    }
}
