import XCTest
@testable import HappyNotes

@MainActor
final class SettingsTests: XCTestCase {
    private var tempDir: URL!
    private var windows: [UIWindow] = []

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("HappyNotesSettingsTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        for window in windows {
            window.isHidden = true
        }
        windows = []
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        try super.tearDownWithError()
    }

    func testSettingsPersistAcrossStoreReload() throws {
        let dataDir = tempDir.appendingPathComponent("AppData", isDirectory: true)
        let store = makeStore(dataDir: dataDir)

        let screen = SettingsViewController(store: store)
        host(screen)

        screen.updateTheme(.dark)
        screen.updatePrimaryColor("#299760")
        screen.updateTextScale(1.3)
        screen.updateDefaultSourceMode(true)
        screen.updateMediaAlignment(.center)
        try store.mutateSettings {
            $0.general.mediaFolderMode = .currentFileSubfolder
            $0.general.mediaFolderPath = "/Attachments/Images/"
        }

        let reloaded = makeStore(dataDir: dataDir).settings()
        XCTAssertEqual(reloaded.appearance.theme, .dark)
        XCTAssertEqual(reloaded.appearance.primaryColor.lowercased(), "#299760")
        XCTAssertEqual(reloaded.markdownEditor.textScale, 1.3, accuracy: 0.001)
        XCTAssertTrue(reloaded.markdownEditor.defaultSourceMode)
        XCTAssertEqual(reloaded.markdownEditor.mediaAlignment, .center)
        XCTAssertEqual(reloaded.general.mediaFolderMode, .currentFileSubfolder)
        XCTAssertEqual(reloaded.general.mediaFolderPath, "Attachments/Images")
    }

    func testAppAppearanceAppliesThemeAndContrastingTintToWindow() throws {
        let store = makeStore()
        let window = host(UIViewController())

        try store.mutateSettings {
            $0.appearance.theme = .dark
            $0.appearance.primaryColor = "#e6b52e" // Yellow preset
        }
        AppAppearance.apply(store.settings(), to: window)
        XCTAssertEqual(window.overrideUserInterfaceStyle, .dark)
        XCTAssertNotNil(window.tintColor)

        // Contrast-stepped yellow on light background should darken enough to remain legible.
        let lightYellow = window.tintColor.resolvedColor(with: UITraitCollection(userInterfaceStyle: .light))
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        XCTAssertTrue(lightYellow.getRed(&r, green: &g, blue: &b, alpha: &a))
        XCTAssertLessThan(g, 0.65, "Light-mode yellow accent should be darkened for contrast")

        // Grayscale on dark mode should brighten and produce dark foreground icon contrast.
        try store.mutateSettings {
            $0.appearance.theme = .light
            $0.appearance.primaryColor = store.settingsDefaults.grayscalePrimaryColorHex
        }
        AppAppearance.apply(store.settings(), to: window)
        XCTAssertEqual(window.overrideUserInterfaceStyle, .light)
        let darkTraits = UITraitCollection(userInterfaceStyle: .dark)
        let darkGrayAccent = window.tintColor.resolvedColor(with: darkTraits)
        XCTAssertEqual(AppAppearance.contrastingForeground(on: darkGrayAccent, traitCollection: darkTraits), .black)

        try store.mutateSettings { $0.appearance.theme = .system }
        AppAppearance.apply(store.settings(), to: window)
        XCTAssertEqual(window.overrideUserInterfaceStyle, .unspecified)
    }

    func testMediaFolderRowVisibilityFollowsMediaLocationMode() async throws {
        let store = makeStore()
        let screen = SettingsViewController(store: store)
        host(screen)

        XCTAssertTrue(screen.visibleRowIDsForTesting.contains(.mediaFolder))

        let picker = MediaLocationPickerViewController(store: store)
        picker.loadViewIfNeeded()
        picker.selectMode(.spaceRoot)
        try await waitUntil { !screen.visibleRowIDsForTesting.contains(.mediaFolder) }
        XCTAssertFalse(screen.visibleRowIDsForTesting.contains(.mediaFolder))

        picker.selectMode(.currentFileFolder)
        XCTAssertFalse(screen.visibleRowIDsForTesting.contains(.mediaFolder))

        picker.selectMode(.currentFileSubfolder)
        try await waitUntil { screen.visibleRowIDsForTesting.contains(.mediaFolder) }
        XCTAssertTrue(screen.visibleRowIDsForTesting.contains(.mediaFolder))
    }

    func testSearchFiltersSettingsAndShowsEmptyState() {
        let store = makeStore()
        let screen = SettingsViewController(store: store)
        host(screen)

        XCTAssertEqual(screen.visibleRowIDsForTesting.count, 11)

        screen.setSearchQueryForTesting("theme")
        XCTAssertEqual(screen.visibleRowIDsForTesting, [.theme])
        XCTAssertNil(screen.emptyStateTextForTesting)

        screen.setSearchQueryForTesting("media")
        XCTAssertEqual(Set(screen.visibleRowIDsForTesting), [.mediaAlignment, .mediaLocation, .mediaFolder])

        screen.setSearchQueryForTesting("nonexistent-setting-xyz")
        XCTAssertTrue(screen.visibleRowIDsForTesting.isEmpty)
        XCTAssertEqual(screen.emptyStateTextForTesting, "No Matching Settings")

        screen.setSearchQueryForTesting("")
        XCTAssertEqual(screen.visibleRowIDsForTesting.count, 11)
        XCTAssertNil(screen.emptyStateTextForTesting)
    }

    func testMediaFolderEditorValidatesNormalizesResetsAndResolvesSpaceFolders() async throws {
        let spacesParent = tempDir.appendingPathComponent("Spaces", isDirectory: true)
        try FileManager.default.createDirectory(at: spacesParent, withIntermediateDirectories: true)
        let store = makeStore()
        let space = try await store.createSpace(inParent: spacesParent, name: "Personal")
        let assetsDir = URL(fileURLWithPath: space.path).appendingPathComponent("Assets/Photos", isDirectory: true)
        try FileManager.default.createDirectory(at: assetsDir, withIntermediateDirectories: true)

        let editor = MediaFolderEditorViewController(store: store)
        host(editor)

        // Valid relative path normalizes and persists immediately.
        editor.textFieldForTesting.text = " /Assets\\Media/ "
        editor.applyEditedText(" /Assets\\Media/ ")
        XCTAssertNil(editor.validationError)
        XCTAssertEqual(store.settings().general.mediaFolderPath, "Assets/Media")

        // Invalid traversal path reports Rust's error and does not overwrite persisted value.
        editor.textFieldForTesting.text = "../escape"
        editor.applyEditedText("../escape")
        XCTAssertNotNil(editor.validationError)
        XCTAssertEqual(store.settings().general.mediaFolderPath, "Assets/Media")

        // Empty commit restores the canonical default ("Media").
        editor.textFieldForTesting.text = "   "
        editor.commitField()
        XCTAssertNil(editor.validationError)
        XCTAssertEqual(store.settings().general.mediaFolderPath, "Media")
        XCTAssertEqual(editor.textFieldForTesting.text, "Media")

        // Choosing a subfolder inside the Space updates mediaFolderPath.
        editor.applyChosenFolder(at: assetsDir.path, inSpace: space.path)
        XCTAssertNil(editor.validationError)
        XCTAssertEqual(store.settings().general.mediaFolderMode, .spaceSubfolder)
        XCTAssertEqual(store.settings().general.mediaFolderPath, "Assets/Photos")

        // Choosing the Space root switches mode to .spaceRoot.
        editor.applyChosenFolder(at: space.path, inSpace: space.path)
        XCTAssertEqual(store.settings().general.mediaFolderMode, .spaceRoot)
    }

    func testEditorAppliesTextScaleMediaAlignmentAndDefaultSourceModeLive() async throws {
        let spacesParent = tempDir.appendingPathComponent("Spaces", isDirectory: true)
        try FileManager.default.createDirectory(at: spacesParent, withIntermediateDirectories: true)
        let store = makeStore()
        let space = try await store.createSpace(inParent: spacesParent, name: "Notes")
        let noteURL = URL(fileURLWithPath: space.path).appendingPathComponent("Sample.md")
        try "# Title\n\nHello **world**!\n".write(to: noteURL, atomically: true, encoding: .utf8)

        let editor = NoteEditorViewController(store: store, notePath: noteURL.path, spaceRootPath: space.path)
        host(editor)
        let session = try await store.openNoteSession(path: noteURL.path)
        editor.attachSession(session)

        XCTAssertEqual(editor.displayMode, .livePreview)
        XCTAssertEqual(editor.overlayLayer.mediaAlignment, .left)
        let baseFont = try XCTUnwrap(editor.textStorage.attribute(.font, at: 9, effectiveRange: nil) as? UIFont)

        // Mutate textScale and mediaAlignment while the note is open: both apply live.
        try store.mutateSettings {
            $0.markdownEditor.textScale = 1.5
            $0.markdownEditor.mediaAlignment = .center
        }
        try await waitUntil {
            guard let font = editor.textStorage.attribute(.font, at: 9, effectiveRange: nil) as? UIFont else {
                return false
            }
            return font.pointSize > baseFont.pointSize + 3
        }
        XCTAssertEqual(editor.overlayLayer.mediaAlignment, .center)

        // Switching to Source Mode unhides Markdown markers and keeps the editor editable.
        editor.setDisplayMode(.source)
        XCTAssertTrue(editor.isSourceMode)
        XCTAssertTrue(editor.textView.isEditable)
        XCTAssertNil(editor.lastPresentation)
        let asteriskLocation = (editor.textStorage.string as NSString).range(of: "**").location
        XCTAssertNil(editor.textStorage.attribute(.happyNotesHiddenSyntax, at: asteriskLocation, effectiveRange: nil))

        // Enabling defaultSourceMode opens subsequent notes directly in Source Mode.
        try store.mutateSettings { $0.markdownEditor.defaultSourceMode = true }
        let secondEditor = NoteEditorViewController(store: store, notePath: noteURL.path, spaceRootPath: space.path)
        XCTAssertEqual(secondEditor.displayMode, .source)
    }

    func testRootTabBarHostsSettingsScreen() {
        let store = makeStore()
        let root = RootTabBarController(store: store)
        host(root)
        XCTAssertEqual(root.settingsViewController.title, "Settings")
    }

    /// Writes light and dark simulator screenshots when `SETTINGS_SNAPSHOT_DIR` is set.
    func testSnapshot() async throws {
        guard let outDir = ProcessInfo.processInfo.environment["SETTINGS_SNAPSHOT_DIR"] else {
            throw XCTSkip("Set SETTINGS_SNAPSHOT_DIR to write screenshots")
        }
        let prefix = ProcessInfo.processInfo.environment["SETTINGS_SNAPSHOT_PREFIX"] ?? "settings"
        let spacesParent = tempDir.appendingPathComponent("Spaces", isDirectory: true)
        try FileManager.default.createDirectory(at: spacesParent, withIntermediateDirectories: true)
        let store = makeStore()
        _ = try await store.createSpace(inParent: spacesParent, name: "Personal")

        let root = RootTabBarController(store: store)
        let window = host(root)
        if #available(iOS 18.0, *) {
            if let settingsTab = root.tabs.first(where: { $0.identifier == "settings" }) {
                root.selectedTab = settingsTab
            }
        } else {
            root.selectedIndex = 3
        }

        try store.mutateSettings {
            $0.appearance.primaryColor = "#4275d6"
            $0.markdownEditor.textScale = 1.15
        }
        AppAppearance.apply(store.settings(), to: window)

        for (style, suffix): (UIUserInterfaceStyle, String) in [(.light, "light"), (.dark, "dark")] {
            window.overrideUserInterfaceStyle = style
            window.layoutIfNeeded()
            try? await Task.sleep(nanoseconds: 250_000_000)
            let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            try image.pngData()?.write(
                to: URL(fileURLWithPath: outDir).appendingPathComponent("\(prefix)-root-\(suffix).png")
            )
        }

        // Sub-screen: Media Folder editor with active Space.
        let nav = try XCTUnwrap(root.settingsViewController.navigationController)
        let mediaEditor = MediaFolderEditorViewController(store: store)
        nav.pushViewController(mediaEditor, animated: false)
        window.overrideUserInterfaceStyle = .light
        window.layoutIfNeeded()
        try? await Task.sleep(nanoseconds: 250_000_000)
        let mediaImage = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        try mediaImage.pngData()?.write(
            to: URL(fileURLWithPath: outDir).appendingPathComponent("\(prefix)-media-folder-light.png")
        )

        // Sub-screen: About HappyNotes (dark mode + Green accent).
        try store.mutateSettings { $0.appearance.primaryColor = "#299760" }
        AppAppearance.apply(store.settings(), to: window)
        let about = AboutViewController(store: store)
        nav.setViewControllers([root.settingsViewController, about], animated: false)
        window.overrideUserInterfaceStyle = .dark
        window.layoutIfNeeded()
        try? await Task.sleep(nanoseconds: 250_000_000)
        let aboutImage = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        try aboutImage.pngData()?.write(
            to: URL(fileURLWithPath: outDir).appendingPathComponent("\(prefix)-about-dark.png")
        )
    }

    // MARK: - Helpers

    private func makeStore(dataDir: URL? = nil) -> NotesStore {
        let dir = dataDir ?? tempDir.appendingPathComponent("AppData-\(UUID().uuidString)", isDirectory: true)
        return NotesStore(
            dataDirectory: dir,
            httpFetcher: nil,
            trashProvider: FileManagerTrashProvider { url in try FileManager.default.removeItem(at: url) },
            notificationCenter: NotificationCenter()
        )
    }

    @discardableResult
    private func host(_ controller: UIViewController) -> UIWindow {
        let window: UIWindow
        if let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene {
            window = UIWindow(windowScene: scene)
        } else {
            window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        }
        window.rootViewController = controller
        window.makeKeyAndVisible()
        controller.loadViewIfNeeded()
        window.layoutIfNeeded()
        windows.append(window)
        return window
    }

    private func waitUntil(
        timeout: TimeInterval = 2,
        _ condition: () -> Bool,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline {
                XCTFail("Timed out waiting for condition", file: file, line: line)
                return
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
    }
}
