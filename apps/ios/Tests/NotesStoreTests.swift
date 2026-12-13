import XCTest
@testable import HappyNotes

@MainActor
final class NotesStoreTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("HappyNotesStoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        try super.tearDownWithError()
    }

    func testCoreVersionIsNonEmpty() {
        let store = makeStore()
        XCTAssertFalse(store.coreVersion.isEmpty)
    }

    func testRefreshRevisionsDoesNotNotifyWhenUnchanged() {
        let center = NotificationCenter()
        let store = makeStore(notificationCenter: center)

        var notificationCount = 0
        let token = center.addObserver(
            forName: NotesStore.didChangeNotification,
            object: store,
            queue: nil
        ) { _ in
            notificationCount += 1
        }
        defer { center.removeObserver(token) }

        let changed = store.refreshRevisions()
        XCTAssertTrue(changed.isEmpty)
        XCTAssertEqual(notificationCount, 0)
    }

    func testSpaceAndWorkspaceMutationPostsOnlyMovedRevisionSlices() throws {
        let center = NotificationCenter()
        let store = makeStore(notificationCenter: center)

        let spacesParent = tempDir.appendingPathComponent("Spaces", isDirectory: true)
        try FileManager.default.createDirectory(at: spacesParent, withIntermediateDirectories: true)

        var observedSlices: [NotesStore.ChangeSet] = []
        var spacesNotifications = 0
        var workspaceNotifications = 0
        var settingsNotifications = 0

        let allToken = center.addObserver(
            forName: NotesStore.didChangeNotification,
            object: store,
            queue: nil
        ) { note in
            if let slices = note.userInfo?[NotesStore.changedSlicesKey] as? NotesStore.ChangeSet {
                observedSlices.append(slices)
            }
        }
        let spacesToken = center.addObserver(
            forName: NotesStore.spacesDidChangeNotification,
            object: store,
            queue: nil
        ) { _ in
            spacesNotifications += 1
        }
        let workspaceToken = center.addObserver(
            forName: NotesStore.workspaceDidChangeNotification,
            object: store,
            queue: nil
        ) { _ in
            workspaceNotifications += 1
        }
        let settingsToken = center.addObserver(
            forName: NotesStore.settingsDidChangeNotification,
            object: store,
            queue: nil
        ) { _ in
            settingsNotifications += 1
        }
        defer {
            center.removeObserver(allToken)
            center.removeObserver(spacesToken)
            center.removeObserver(workspaceToken)
            center.removeObserver(settingsToken)
        }

        let createdPath = try store.performInteractive { controller in
            try controller.createSpace(parentDir: spacesParent.path, name: "Personal")
        }

        XCTAssertFalse(createdPath.isEmpty)
        XCTAssertEqual(spacesNotifications, 1)
        XCTAssertEqual(workspaceNotifications, 1)
        XCTAssertEqual(settingsNotifications, 0)
        XCTAssertEqual(observedSlices.count, 1)
        XCTAssertTrue(observedSlices[0].contains(.spaces))
        XCTAssertTrue(observedSlices[0].contains(.workspace))
        XCTAssertTrue(observedSlices[0].contains(.bookmarks))
        XCTAssertFalse(observedSlices[0].contains(.settings))
        XCTAssertFalse(observedSlices[0].contains(.tabs))

        // Second refresh without further mutations emits no notification.
        XCTAssertTrue(store.refreshRevisions().isEmpty)
        XCTAssertEqual(observedSlices.count, 1)
    }

    func testSettingsMutationPostsSettingsNotification() throws {
        let center = NotificationCenter()
        let store = makeStore(notificationCenter: center)

        var settingsNotifications = 0
        let token = center.addObserver(
            forName: NotesStore.settingsDidChangeNotification,
            object: store,
            queue: nil
        ) { _ in
            settingsNotifications += 1
        }
        defer { center.removeObserver(token) }

        var settings = store.settings()
        settings.appearance.theme = settings.appearance.theme == .dark ? .light : .dark

        _ = try store.performInteractive { controller in
            try controller.updateSettings(settings: settings)
        }

        XCTAssertEqual(settingsNotifications, 1)
    }

    func testPerformBackgroundRunsOffMainThread() async {
        let store = makeStore()
        let ranOnMainThread = await store.performBackground { _ in
            Thread.isMainThread
        }
        XCTAssertFalse(ranOnMainThread)
    }

    private func makeStore(notificationCenter: NotificationCenter = NotificationCenter()) -> NotesStore {
        let dataDir = tempDir.appendingPathComponent("AppData-\(UUID().uuidString)", isDirectory: true)
        return NotesStore(
            dataDirectory: dataDir,
            httpFetcher: URLSessionHttpFetcher(),
            trashProvider: FileManagerTrashProvider(),
            notificationCenter: notificationCenter
        )
    }
}
