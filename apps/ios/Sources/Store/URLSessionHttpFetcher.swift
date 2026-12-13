import Foundation

/// Synchronous `URLSession`-backed implementation of Rust's `PlatformHttpFetcher`.
///
/// Rust invokes `get(url:maxBytes:)` synchronously while fetching link previews.
/// Because this method blocks the calling thread until the `URLSession` finishes
/// or hits `maxBytes`, it MUST ONLY ever be reached from `NotesStore`'s serial
/// background FFI queue — never from the main thread.
final class URLSessionHttpFetcher: PlatformHttpFetcher, @unchecked Sendable {
    private let session: URLSession
    private let delegate: StreamingDelegate

    static func defaultConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 30
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCache = nil
        configuration.waitsForConnectivity = false
        return configuration
    }

    init(configuration: URLSessionConfiguration = URLSessionHttpFetcher.defaultConfiguration()) {
        let delegate = StreamingDelegate()
        let delegateQueue = OperationQueue()
        delegateQueue.name = "world.happydiamond.happynotes.http-fetcher"
        delegateQueue.maxConcurrentOperationCount = 1
        delegateQueue.qualityOfService = .userInitiated

        self.delegate = delegate
        self.session = URLSession(
            configuration: configuration,
            delegate: delegate,
            delegateQueue: delegateQueue
        )
    }

    deinit {
        session.invalidateAndCancel()
    }

    func get(url: String, maxBytes: UInt64) throws -> HttpResponseDto {
        if Thread.isMainThread {
            throw NotesError.Message(
                message: "PlatformHttpFetcher.get must never be called on the main thread."
            )
        }

        guard let parsedURL = URL(string: url),
              let scheme = Self.validatedHttpScheme(for: parsedURL)
        else {
            throw NotesError.Message(message: "URL is not a supported HTTP(S) URL.")
        }

        var request = URLRequest(url: parsedURL)
        request.httpMethod = "GET"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("HappyNotes/iOS", forHTTPHeaderField: "User-Agent")

        let byteLimit = Int(min(maxBytes, UInt64(Int.max)))
        let task = session.dataTask(with: request)
        let state = TaskState(maxBytes: byteLimit, currentScheme: scheme)

        delegate.register(state: state, forTaskIdentifier: task.taskIdentifier)
        task.resume()
        state.semaphore.wait()

        switch state.result {
        case .success(let response):
            return response
        case .failure(let error):
            throw error
        case nil:
            throw NotesError.Message(message: "HTTP request finished without a result.")
        }
    }

    fileprivate static func validatedHttpScheme(for url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host,
              !host.isEmpty,
              url.user == nil,
              url.password == nil
        else {
            return nil
        }
        return scheme
    }
}

private final class TaskState {
    let maxBytes: Int
    let semaphore = DispatchSemaphore(value: 0)

    var currentScheme: String
    var statusCode: Int?
    var contentType: String?
    var finalUrl: String?
    var body = Data()
    var didReachMaxBytes = false
    var explicitError: NotesError?
    var result: Result<HttpResponseDto, NotesError>?

    init(maxBytes: Int, currentScheme: String) {
        self.maxBytes = maxBytes
        self.currentScheme = currentScheme
    }
}

private final class StreamingDelegate: NSObject, URLSessionDataDelegate {
    private let lock = NSLock()
    private var statesByTaskId: [Int: TaskState] = [:]

    func register(state: TaskState, forTaskIdentifier taskIdentifier: Int) {
        lock.lock()
        statesByTaskId[taskIdentifier] = state
        lock.unlock()
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        lock.lock()
        guard let state = statesByTaskId[task.taskIdentifier] else {
            lock.unlock()
            completionHandler(nil)
            return
        }

        guard let nextURL = request.url,
              let nextScheme = URLSessionHttpFetcher.validatedHttpScheme(for: nextURL)
        else {
            state.explicitError = .Message(message: "Blocked redirect to unsupported URL.")
            lock.unlock()
            completionHandler(nil)
            task.cancel()
            return
        }

        if state.currentScheme == "https" && nextScheme != "https" {
            state.explicitError = .Message(message: "Blocked HTTPS-to-HTTP redirect.")
            lock.unlock()
            completionHandler(nil)
            task.cancel()
            return
        }

        state.currentScheme = nextScheme
        lock.unlock()
        completionHandler(request)
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        lock.lock()
        guard let state = statesByTaskId[dataTask.taskIdentifier] else {
            lock.unlock()
            completionHandler(.cancel)
            return
        }

        guard let httpResponse = response as? HTTPURLResponse else {
            state.explicitError = .Message(message: "Received non-HTTP response.")
            lock.unlock()
            completionHandler(.cancel)
            return
        }

        state.statusCode = httpResponse.statusCode
        state.contentType = httpResponse.value(forHTTPHeaderField: "Content-Type")
        state.finalUrl = httpResponse.url?.absoluteString

        if state.maxBytes == 0 {
            state.didReachMaxBytes = true
            lock.unlock()
            completionHandler(.cancel)
            return
        }

        lock.unlock()
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        var shouldCancel = false

        lock.lock()
        if let state = statesByTaskId[dataTask.taskIdentifier] {
            let remaining = state.maxBytes - state.body.count
            if remaining <= 0 {
                state.didReachMaxBytes = true
                shouldCancel = true
            } else if data.count >= remaining {
                state.body.append(data.prefix(remaining))
                state.didReachMaxBytes = true
                shouldCancel = true
            } else {
                state.body.append(data)
            }
        }
        lock.unlock()

        if shouldCancel {
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        guard let state = statesByTaskId.removeValue(forKey: task.taskIdentifier) else {
            lock.unlock()
            return
        }

        if let explicitError = state.explicitError {
            state.result = .failure(explicitError)
        } else if state.didReachMaxBytes, let statusCode = state.statusCode {
            state.result = .success(
                HttpResponseDto(
                    status: UInt16(clamping: statusCode),
                    contentType: state.contentType,
                    finalUrl: state.finalUrl,
                    body: state.body
                )
            )
        } else if let error {
            state.result = .failure(.Message(message: error.localizedDescription))
        } else if let statusCode = state.statusCode {
            state.result = .success(
                HttpResponseDto(
                    status: UInt16(clamping: statusCode),
                    contentType: state.contentType,
                    finalUrl: state.finalUrl,
                    body: state.body
                )
            )
        } else {
            state.result = .failure(.Message(message: "Empty HTTP response."))
        }
        lock.unlock()

        state.semaphore.signal()
    }
}
