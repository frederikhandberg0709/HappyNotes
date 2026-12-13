import XCTest
@testable import HappyNotes

final class FileManagerTrashProviderTests: XCTestCase {
    func testInvokesTrashHandlerWithFileURL() throws {
        let recorded = URLRecorder()
        let provider = FileManagerTrashProvider { url in
            recorded.append(url)
        }

        try provider.trashPath(path: "/tmp/example-note.md")
        XCTAssertEqual(recorded.values, [URL(fileURLWithPath: "/tmp/example-note.md")])
    }

    func testEmptyPathThrowsPresentableError() {
        let provider = FileManagerTrashProvider { _ in
            XCTFail("Handler should not run for empty path")
        }

        XCTAssertThrowsError(try provider.trashPath(path: "   ")) { error in
            guard case NotesError.Message(let message) = error else {
                return XCTFail("Expected NotesError.Message, got \(error)")
            }
            XCTAssertFalse(message.isEmpty)
        }
    }

    func testFeatureUnsupportedTranslatesToPresentableError() {
        let provider = FileManagerTrashProvider { _ in
            throw CocoaError(.featureUnsupported)
        }

        XCTAssertThrowsError(try provider.trashPath(path: "/tmp/roadmap.md")) { error in
            guard case NotesError.Message(let message) = error else {
                return XCTFail("Expected NotesError.Message, got \(error)")
            }
            XCTAssertTrue(message.contains("roadmap.md"))
            XCTAssertTrue(message.contains("not supported"))
        }
    }

    func testMissingFileTranslatesToPresentableError() {
        let provider = FileManagerTrashProvider()
        let missingPath = FileManager.default.temporaryDirectory
            .appendingPathComponent("missing-\(UUID().uuidString).md").path

        XCTAssertThrowsError(try provider.trashPath(path: missingPath)) { error in
            guard case NotesError.Message(let message) = error else {
                return XCTFail("Expected NotesError.Message, got \(error)")
            }
            XCTAssertFalse(message.isEmpty)
        }
    }
}

private final class URLRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [URL] = []

    func append(_ url: URL) {
        lock.lock()
        storage.append(url)
        lock.unlock()
    }

    var values: [URL] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}
