import XCTest
@testable import HappyNotes

final class BookmarkManagerTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("HappyNotesBookmarkTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        try super.tearDownWithError()
    }

    func testBookmarkPersistsAcrossManagerRecreationAndCoversNestedPaths() throws {
        let dataDir = tempDir.appendingPathComponent("AppData", isDirectory: true)
        let spaceDir = tempDir.appendingPathComponent("MySpace", isDirectory: true)
        let nestedDir = spaceDir.appendingPathComponent("Projects", isDirectory: true)
        try FileManager.default.createDirectory(at: nestedDir, withIntermediateDirectories: true)

        let manager1 = BookmarkManager(dataDirectory: dataDir)
        let savedKey = try manager1.saveBookmark(for: spaceDir)
        XCTAssertTrue(manager1.hasBookmark(forSpaceRoot: spaceDir.path))
        XCTAssertEqual(savedKey, BookmarkManager.normalizePath(spaceDir.path))

        // Simulate app relaunch / reboot by creating a fresh BookmarkManager pointing at the same dataDir.
        let manager2 = BookmarkManager(dataDirectory: dataDir)
        XCTAssertTrue(manager2.hasBookmark(forSpaceRoot: spaceDir.path))
        XCTAssertEqual(manager2.accessState(forSpacePath: spaceDir.path), .accessible)

        let childFile = nestedDir.appendingPathComponent("Note.md")
        try "hello".write(to: childFile, atomically: true, encoding: .utf8)

        let contents = try manager2.withAccess(toPath: childFile.path) {
            try String(contentsOf: childFile, encoding: .utf8)
        }
        XCTAssertEqual(contents, "hello")
    }

    func testAccessStateReportsMissingAfterDeletionAndRemoveClearsBookmark() throws {
        let dataDir = tempDir.appendingPathComponent("AppData", isDirectory: true)
        let spaceDir = tempDir.appendingPathComponent("EphemeralSpace", isDirectory: true)
        try FileManager.default.createDirectory(at: spaceDir, withIntermediateDirectories: true)

        let manager = BookmarkManager(dataDirectory: dataDir)
        try manager.saveBookmark(for: spaceDir)
        XCTAssertEqual(manager.accessState(forSpacePath: spaceDir.path), .accessible)

        try FileManager.default.removeItem(at: spaceDir)
        XCTAssertEqual(manager.accessState(forSpacePath: spaceDir.path), .missing)

        manager.removeBookmark(forSpaceRoot: spaceDir.path)
        XCTAssertFalse(manager.hasBookmark(forSpaceRoot: spaceDir.path))
    }
}
