import UIKit
import UniformTypeIdentifiers
import XCTest
@testable import HappyNotes

@MainActor
final class CanvasTests: XCTestCase {
    private var tempDir: URL!
    private var store: NotesStore!
    private var spacePath: String!

    override func setUp() async throws {
        try await super.setUp()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("HappyNotesCanvasTests-\(UUID().uuidString)", isDirectory: true)
        let dataDir = tempDir.appendingPathComponent("data", isDirectory: true)
        let spacesParent = tempDir.appendingPathComponent("spaces", isDirectory: true)
        try FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: spacesParent, withIntermediateDirectories: true)

        store = NotesStore(
            dataDirectory: dataDir,
            httpFetcher: nil,
            trashProvider: FileManagerTrashProvider(),
            notificationCenter: NotificationCenter()
        )
        let created = try await store.createSpace(inParent: spacesParent, name: "CanvasSpace")
        spacePath = created.path
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: tempDir)
        try await super.tearDown()
    }

    func testCanvasCardCrudGuidesUndoSaveAndWebSnapshot() async throws {
        let entry = try await store.createCanvasFile(in: spacePath)
        let session = try await store.openCanvasSession(path: entry.path)
        defer { store.closeCanvasSession(session) }

        let textID = try session.insertCard(
            card: .text(text: "Hello Canvas"),
            position: CanvasPositionDto(x: 100, y: 120),
            scale: 1.0
        )
        let webID = try session.insertCard(
            card: .web(url: "https://example.com"),
            position: CanvasPositionDto(x: 420, y: 120),
            scale: 1.0
        )
        var state = try session.state()
        XCTAssertEqual(state.cards.count, 2)
        XCTAssertTrue(state.canUndo)

        // Move and snap against the sibling card
        let refs = state.cards.filter { $0.id != textID }.map {
            GuideRectDto(x: $0.position.x, y: $0.position.y, width: $0.size.width, height: $0.size.height)
        }
        try session.beginGuideSession(references: refs)
        let snap = try session.snapMove(
            rect: GuideRectDto(x: 100, y: 122, width: 220, height: 140),
            threshold: 6.0
        )
        XCTAssertTrue(snap.snappedY)
        XCTAssertEqual(snap.y, 120, accuracy: 0.01)
        try session.endGuideSession()

        // Group both cards into a folder, then undo
        let folderID = try session.groupCards(cardIds: [textID, webID], minimumWidth: 260)
        XCTAssertNotNil(folderID)
        XCTAssertTrue(try session.undo())
        state = try session.state()
        XCTAssertEqual(state.cards.count, 2)

        // Save PNG snapshot for the web card and verify lookup
        let tinyPNG = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
                            0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
                            0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
                            0x08, 0x02, 0x00, 0x00, 0x00, 0x90, 0x77, 0x53, 0xDE])
        let previewPath = try await store.saveCanvasWebPreview(
            session,
            cardID: webID,
            pngBytes: tinyPNG,
            canvasPath: entry.path
        )
        XCTAssertNotNil(previewPath)
        XCTAssertEqual(try session.webPreviewPath(cardId: webID), previewPath)

        // Persist and reopen
        _ = try await store.saveCanvasSession(session, path: entry.path)
        XCTAssertFalse(try session.isModified())
    }

    func testCanvasViewControllerLoadsAndInsertsCards() async throws {
        let entry = try await store.createCanvasFile(in: spacePath)
        let vc = CanvasViewController(store: store, canvasPath: entry.path, spaceRootPath: spacePath)
        vc.loadViewIfNeeded()
        vc.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        vc.view.layoutIfNeeded()

        await vc.loadCanvasSession()
        XCTAssertNotNil(vc.canvasState)
        XCTAssertEqual(vc.canvasState?.cards.count, 0)

        vc.insertCard(.text(text: "Card 1"), at: CGPoint(x: 50, y: 50))
        XCTAssertEqual(vc.canvasState?.cards.count, 1)

        // Round-trip screen/world coordinate conversion
        let worldPt = CGPoint(x: 125, y: -40)
        let screenPt = vc.worldToScreen(worldPt)
        let back = vc.screenToWorld(screenPt)
        XCTAssertEqual(back.x, worldPt.x, accuracy: 0.001)
        XCTAssertEqual(back.y, worldPt.y, accuracy: 0.001)
    }

    func testCanvasImportsClipboardImageAndFileVideoInOrder() async throws {
        let entry = try await store.createCanvasFile(in: spacePath)
        let vc = CanvasViewController(store: store, canvasPath: entry.path, spaceRootPath: spacePath)
        vc.loadViewIfNeeded()
        await vc.loadCanvasSession()

        let png = UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4)).pngData { context in
            UIColor.blue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        }
        let image = NSItemProvider(item: png as NSData, typeIdentifier: UTType.png.identifier)
        // A QuickTime header is sufficient for the importer's format check.
        let movie = Data([0, 0, 0, 20]) + Data("ftypqt  ".utf8) + Data(repeating: 0, count: 8)
        let source = tempDir.appendingPathComponent("clip.mov")
        try movie.write(to: source)
        let video = NSItemProvider(item: png as NSData, typeIdentifier: UTType.png.identifier)
        video.registerFileRepresentation(forTypeIdentifier: UTType.quickTimeMovie.identifier,
                                         fileOptions: [], visibility: .all) { completion in
            completion(source, false, nil)
            return nil
        }

        let file = tempDir.appendingPathComponent("photo.png")
        try png.write(to: file)
        let fileURL = NSItemProvider(item: file as NSURL, typeIdentifier: UTType.fileURL.identifier)
        await vc.importMedia([image, video, fileURL], at: CGPoint(x: 85, y: -30)).value
        try FileManager.default.removeItem(at: source)
        try FileManager.default.removeItem(at: file)
        let cards = try XCTUnwrap(vc.canvasState?.cards).sorted { $0.zIndex < $1.zIndex }
        XCTAssertEqual(cards.map(\.kind), ["image", "video", "image"])
        XCTAssertEqual(cards.first?.position, CanvasPositionDto(x: 85, y: -30))
        for (card, expected) in zip(cards, [png, movie, png]) {
            let path = try XCTUnwrap(card.resolvedPath)
            XCTAssertTrue(path.hasPrefix(spacePath + "/"))
            XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: path)), expected)
        }
    }

    func testPanDecelerationCoastsProportionallyToSwipeForceAndStops() {
        var gentle = CanvasPanDeceleration(velocity: CGPoint(x: 400, y: 0))
        var strong = CanvasPanDeceleration(velocity: CGPoint(x: 1600, y: -800))

        var gentleDistance: CGFloat = 0
        var strongDx: CGFloat = 0
        var strongDy: CGFloat = 0

        for _ in 0..<240 {
            gentleDistance += gentle.step(dt: 1.0 / 60.0).x
            let step = strong.step(dt: 1.0 / 60.0)
            strongDx += step.x
            strongDy += step.y
        }

        XCTAssertFalse(gentle.isActive)
        XCTAssertFalse(strong.isActive)
        XCTAssertGreaterThan(gentleDistance, 25)
        XCTAssertLessThan(gentleDistance, 120)
        XCTAssertGreaterThan(strongDx, gentleDistance * 3.0)
        XCTAssertLessThan(strongDy, -gentleDistance * 1.5)
    }

    func testFilesAppRevealerBuildsSharedDocumentsURLs() {
        XCTAssertNil(FilesAppRevealer.revealURL(forPath: ""))

        let fileURL = FilesAppRevealer.revealURL(
            forPath: "/var/mobile/Library/Mobile Documents/com~apple~CloudDocs/Space/Architecture/gate #1?.jpg",
            isDirectory: false
        )
        XCTAssertEqual(
            fileURL?.absoluteString,
            "shareddocuments:///private/var/mobile/Library/Mobile%20Documents/com~apple~CloudDocs/Space/Architecture/gate%20%231%3F.jpg?reveal=true"
        )

        let dirURL = FilesAppRevealer.revealURL(
            forPath: "/var/mobile/Library/Mobile Documents/com~apple~CloudDocs/Space/Architecture",
            isDirectory: true
        )
        XCTAssertEqual(
            dirURL?.absoluteString,
            "shareddocuments:///private/var/mobile/Library/Mobile%20Documents/com~apple~CloudDocs/Space/Architecture/"
        )
    }

    func testCanvasCardAndFolderMemberMenusRevealFileInFilesApp() async throws {
        let entry = try await store.createCanvasFile(in: spacePath)
        let imageURL = URL(fileURLWithPath: spacePath).appendingPathComponent("Gate.png")
        let png = UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4)).pngData { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        }
        try png.write(to: imageURL)

        let vc = CanvasViewController(store: store, canvasPath: entry.path, spaceRootPath: spacePath)
        vc.loadViewIfNeeded()
        await vc.loadCanvasSession()

        vc.insertCard(.file(path: imageURL.path), at: CGPoint(x: 40, y: 40))
        vc.insertCard(.text(text: "Plain note"), at: CGPoint(x: 240, y: 40))
        let cards = try XCTUnwrap(vc.canvasState?.cards)
        let imageCard = try XCTUnwrap(cards.first { $0.kind == "image" })
        let textCard = try XCTUnwrap(cards.first { $0.kind == "text" })

        let imageMenu = try XCTUnwrap(vc.cardMenuForTesting(cardID: imageCard.id))
        let imageTitles = flattenMenuActions(imageMenu).map(\.title)
        let openIndex = try XCTUnwrap(imageTitles.firstIndex(of: "Open in New Tab"))
        let revealIndex = try XCTUnwrap(imageTitles.firstIndex(of: FilesAppRevealer.menuTitle))
        let renameIndex = try XCTUnwrap(imageTitles.firstIndex(of: "Rename"))
        XCTAssertEqual(revealIndex, openIndex + 1)
        XCTAssertEqual(renameIndex, revealIndex + 1)

        let textMenu = try XCTUnwrap(vc.cardMenuForTesting(cardID: textCard.id))
        XCTAssertFalse(flattenMenuActions(textMenu).map(\.title).contains(FilesAppRevealer.menuTitle))

        var openedURLs: [URL] = []
        let previousOpener = FilesAppRevealer.urlOpener
        FilesAppRevealer.urlOpener = { openedURLs.append($0) }
        defer { FilesAppRevealer.urlOpener = previousOpener }

        let revealAction = try XCTUnwrap(
            flattenMenuActions(imageMenu).first { $0.title == FilesAppRevealer.menuTitle }
        )
        revealAction.performWithSender(nil, target: nil)
        XCTAssertEqual(
            openedURLs,
            [try XCTUnwrap(FilesAppRevealer.revealURL(forPath: imageURL.path, isDirectory: false))]
        )

        // Grouping into a folder exposes the same action on the folder member menu.
        let folderID = try XCTUnwrap(vc.groupCardsForTesting([imageCard.id, textCard.id]))
        let folderMenu = try XCTUnwrap(vc.cardMenuForTesting(cardID: folderID))
        XCTAssertFalse(flattenMenuActions(folderMenu).map(\.title).contains(FilesAppRevealer.menuTitle))

        let memberMenu = try XCTUnwrap(vc.folderMemberMenuForTesting(folderID: folderID, memberID: imageCard.id))
        XCTAssertTrue(flattenMenuActions(memberMenu).map(\.title).contains(FilesAppRevealer.menuTitle))

        let textMemberMenu = try XCTUnwrap(vc.folderMemberMenuForTesting(folderID: folderID, memberID: textCard.id))
        XCTAssertFalse(flattenMenuActions(textMemberMenu).map(\.title).contains(FilesAppRevealer.menuTitle))
    }

    private func flattenMenuActions(_ menu: UIMenu) -> [UIAction] {
        menu.children.flatMap { child -> [UIAction] in
            if let action = child as? UIAction { return [action] }
            if let submenu = child as? UIMenu { return flattenMenuActions(submenu) }
            return []
        }
    }
}
