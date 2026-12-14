import Foundation

/// `FileManager.trashItem`-backed implementation of Rust's `PlatformTrashProvider`.
///
/// Moves files and folders to the system Trash / Recently Deleted location when
/// supported by the underlying volume or File Provider. Never silently falls
/// back to permanent deletion: if trashing fails or is unsupported, it throws a
/// user-presentable `NotesError.Message` so the UI can inform the user.
final class FileManagerTrashProvider: PlatformTrashProvider, @unchecked Sendable {
    typealias TrashHandler = @Sendable (URL) throws -> Void

    private let trashHandler: TrashHandler

    init(
        trashHandler: @escaping TrashHandler = { url in
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
        }
    ) {
        self.trashHandler = trashHandler
    }

    func trashPath(path: String) throws {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw NotesError.Message(detail: "Cannot move an empty path to Trash.")
        }

        let url = URL(fileURLWithPath: trimmed)
        let displayName = url.lastPathComponent.isEmpty ? trimmed : url.lastPathComponent

        do {
            try trashHandler(url)
        } catch let error as NotesError {
            throw error
        } catch let cocoaError as CocoaError {
            switch cocoaError.code {
            case .featureUnsupported:
                throw NotesError.Message(
                    detail: "Moving \"\(displayName)\" to Trash is not supported in this location."
                )
            case .fileNoSuchFile, .fileReadNoSuchFile:
                throw NotesError.Message(
                    detail: "\"\(displayName)\" could not be found."
                )
            case .fileWriteNoPermission, .fileReadNoPermission:
                throw NotesError.Message(
                    detail: "Permission denied while moving \"\(displayName)\" to Trash."
                )
            default:
                throw NotesError.Message(
                    detail: "Could not move \"\(displayName)\" to Trash: \(cocoaError.localizedDescription)"
                )
            }
        } catch {
            throw NotesError.Message(
                detail: "Could not move \"\(displayName)\" to Trash: \(error.localizedDescription)"
            )
        }
    }
}
