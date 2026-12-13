import XCTest
@testable import HappyNotes

final class URLSessionHttpFetcherTests: XCTestCase {
    override func tearDown() {
        StubURLProtocol.handler = nil
        super.tearDown()
    }

    func testRejectsMainThreadInvocation() {
        XCTAssertTrue(Thread.isMainThread)
        let fetcher = makeFetcher()

        XCTAssertThrowsError(try fetcher.get(url: "https://example.com", maxBytes: 1024)) { error in
            guard case NotesError.Message(let message) = error else {
                return XCTFail("Expected NotesError.Message, got \(error)")
            }
            XCTAssertTrue(message.contains("main thread"))
        }
    }

    func testRejectsNonHttpScheme() async {
        let fetcher = makeFetcher()
        let result = await runOffMainThread {
            Result { try fetcher.get(url: "file:///etc/passwd", maxBytes: 1024) }
        }

        switch result {
        case .success:
            XCTFail("Expected file:// URL to be rejected")
        case .failure(let error):
            XCTAssertTrue(error is NotesError)
        }
    }

    func testReturnsStatusHeadersAndBodyRespectingMaxBytes() async throws {
        let fullPayload = Data("<html><head><title>HappyNotes</title></head><body>0123456789</body></html>".utf8)
        StubURLProtocol.handler = { request in
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "text/html; charset=utf-8"]
            )!
            return (response, fullPayload)
        }

        let fetcher = makeFetcher()
        let response = try await runOffMainThread {
            try fetcher.get(url: "https://example.com/page", maxBytes: 24)
        }

        XCTAssertEqual(response.status, 200)
        XCTAssertEqual(response.contentType, "text/html; charset=utf-8")
        XCTAssertEqual(response.finalUrl, "https://example.com/page")
        XCTAssertEqual(response.body.count, 24)
        XCTAssertEqual(response.body, fullPayload.prefix(24))
    }

    private func makeFetcher() -> URLSessionHttpFetcher {
        let configuration = URLSessionHttpFetcher.defaultConfiguration()
        configuration.protocolClasses = [StubURLProtocol.self]
        return URLSessionHttpFetcher(configuration: configuration)
    }

    private func runOffMainThread<T: Sendable>(
        _ block: @escaping @Sendable () throws -> T
    ) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    continuation.resume(returning: try block())
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func runOffMainThread<T: Sendable>(
        _ block: @escaping @Sendable () -> T
    ) async -> T {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: block())
            }
        }
    }
}

private final class StubURLProtocol: URLProtocol {
    static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }

        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            // Deliver in chunks so streaming truncation is exercised.
            let chunkSize = 10
            var offset = 0
            while offset < data.count {
                let end = min(offset + chunkSize, data.count)
                client?.urlProtocol(self, didLoad: data[offset..<end])
                offset = end
            }
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
