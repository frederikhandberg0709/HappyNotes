import Foundation

/// Canvas session and media import helpers on `NotesStore`.
///
/// Mirrors the coordinated-I/O + interactive-editing split used for
/// `NoteSession`: opening, saving, conflict checks, media import, and web preview
/// snapshots execute through `BookmarkManager` and `FileCoordinatorHelper` on
/// the background lane, while interactive card/gesture mutations run on the main
/// thread directly against `CanvasSession`.
extension NotesStore {
    func openCanvasSession(path: String) async throws -> CanvasSession {
        let bookmarkManager = self.bookmarkManager
        let presenter = activeFilePresenter

        return try await performBackground { controller in
            try bookmarkManager.withAccess(toPath: path) {
                let url = URL(fileURLWithPath: path)
                return try FileCoordinatorHelper.coordinateReading(
                    at: url,
                    options: [],
                    presenter: presenter
                ) { coordinatedURL in
                    try controller.openCanvasSession(path: coordinatedURL.path)
                }
            }
        }
    }

    func canvasSessionDiskChanged(_ session: CanvasSession, path: String) throws -> Bool {
        try bookmarkManager.withAccess(toPath: path) {
            try session.diskChanged()
        }
    }

    @discardableResult
    func saveCanvasSession(_ session: CanvasSession, path: String) async throws -> UInt64 {
        let bookmarkManager = self.bookmarkManager
        let presenter = activeFilePresenter

        return try await performBackground { _ in
            try bookmarkManager.withAccess(toPath: path) {
                let url = URL(fileURLWithPath: path)
                return try FileCoordinatorHelper.coordinateWriting(
                    at: url,
                    options: [],
                    presenter: presenter
                ) { _ in
                    try session.save()
                }
            }
        }
    }

    @discardableResult
    func saveCanvasSessionAs(_ session: CanvasSession, to destinationPath: String) async throws -> UInt64 {
        let bookmarkManager = self.bookmarkManager
        let presenter = activeFilePresenter

        return try await performBackground { _ in
            try bookmarkManager.withAccess(toPath: destinationPath) {
                let url = URL(fileURLWithPath: destinationPath)
                return try FileCoordinatorHelper.coordinateWriting(
                    at: url,
                    options: .forReplacing,
                    presenter: presenter
                ) { coordinatedURL in
                    try session.saveAs(path: coordinatedURL.path)
                }
            }
        }
    }

    func closeCanvasSession(_ session: CanvasSession) {
        performInteractive { controller in
            _ = controller.closeCanvasSession(sessionId: session.id())
        }
    }

    func importLocalMedia(
        sourcePath: String,
        targetDocumentPath: String?,
        alt: String = ""
    ) async throws -> ImportedMediaDto {
        let bookmarkManager = self.bookmarkManager
        let accessPath = targetDocumentPath ?? activeWorkspace() ?? sourcePath
        return try await performBackground { controller in
            try bookmarkManager.withAccess(toPath: accessPath) {
                try controller.importLocalMedia(
                    sourcePath: sourcePath,
                    targetDocumentPath: targetDocumentPath,
                    alt: alt
                )
            }
        }
    }

    @discardableResult
    func saveCanvasWebPreview(
        _ session: CanvasSession,
        cardID: String,
        pngBytes: Data,
        canvasPath: String
    ) async throws -> String? {
        let bookmarkManager = self.bookmarkManager
        return try await performBackground { _ in
            try bookmarkManager.withAccess(toPath: canvasPath) {
                try session.saveWebPreviewBytes(cardId: cardID, pngBytes: pngBytes)
            }
        }
    }
}
