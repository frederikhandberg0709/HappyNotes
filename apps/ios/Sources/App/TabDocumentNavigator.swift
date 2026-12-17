import UIKit

/// Opens documents inside a tab's own navigation stack (Bookmarks, Search), so Back
/// returns to that tab instead of jumping to Files.
///
/// Notes open in the editor, images and video in the media viewer, and anything else
/// in the file details screen. Links followed from a note open in the same stack.
///
/// A note is open in at most one place, so two `NoteSession`s never edit one file:
/// `onWillOpenNote` lets `RootTabBarController` close the note in the other tabs
/// first, and `releaseNote(atPath:)` closes it here when another tab opens it.
@MainActor
final class TabDocumentNavigator: NSObject {
    private let store: NotesStore
    private weak var host: UIViewController?

    /// Called with a note's path just before this stack opens an editor for it.
    var onWillOpenNote: ((String) -> Void)?

    /// Opens a file in a new Files tab, with the Space it belongs to. Set by the tab bar
    /// controller, since tabs live in the Files section rather than in this stack.
    var onOpenInNewTab: ((FileEntryDto, String) -> Void)?

    /// `host` is the tab's root screen; documents are pushed onto its navigation controller.
    init(store: NotesStore, host: UIViewController) {
        self.store = store
        self.host = host
        super.init()
    }

    private var navigationController: UINavigationController? {
        host?.navigationController
    }

    /// Path of the frontmost document in this stack, if one is open.
    var openDocumentPath: String? {
        for controller in (navigationController?.viewControllers ?? []).reversed() {
            if let editor = controller as? NoteEditorViewController {
                return editor.notePath
            }
            if let viewer = controller as? MediaViewerViewController {
                return viewer.filePath
            }
            if let canvas = controller as? CanvasViewController {
                return canvas.canvasPath
            }
        }
        return nil
    }

    /// Pushes `entry`. `spacePath` is the Space it belongs to; `highlightRange`
    /// scrolls a note to a search match.
    func open(_ entry: FileEntryDto, inSpacePath spacePath: String?, highlightRange: NSRange? = nil) {
        guard let navigationController, !entry.isDir else { return }
        let controller: UIViewController
        switch entry.kind {
        case .markdown:
            if let existing = editor(forPath: entry.path) {
                if let highlightRange {
                    existing.revealSearchMatch(utf16Range: highlightRange)
                }
                navigationController.popToViewController(existing, animated: true)
                return
            }
            let editor = makeNoteEditor(path: entry.path, spaceRootPath: spacePath)
            if let highlightRange {
                editor.revealSearchMatch(utf16Range: highlightRange)
            }
            controller = editor
        case .image, .video:
            controller = MediaViewerViewController(store: store, entry: entry)
        case .canvas:
            let canvas = CanvasViewController(store: store, canvasPath: entry.path, spaceRootPath: spacePath)
            canvas.delegate = self
            controller = canvas
        default:
            guard let space = spacePath.flatMap(resolveSpace(forPath:)) else { return }
            let detail = DocumentDetailViewController(store: store)
            detail.showFile(entry, inSpace: space)
            controller = detail
        }
        navigationController.pushViewController(controller, animated: true)
    }

    /// Closes this stack's editor for `path`, and anything opened from it, because
    /// another tab is about to open the note. The editor saves as it leaves.
    func releaseNote(atPath path: String) {
        guard let navigationController,
              let editor = editor(forPath: path),
              let index = navigationController.viewControllers.firstIndex(of: editor),
              index > 0
        else {
            return
        }
        navigationController.popToViewController(navigationController.viewControllers[index - 1], animated: false)
    }

    // MARK: - Private

    private func makeNoteEditor(path: String, spaceRootPath: String?) -> NoteEditorViewController {
        onWillOpenNote?(path)
        let editor = NoteEditorViewController(store: store, notePath: path, spaceRootPath: spaceRootPath)
        editor.delegate = self
        return editor
    }

    private func editor(forPath path: String) -> NoteEditorViewController? {
        let target = BookmarkManager.normalizePath(path)
        return navigationController?.viewControllers.lazy
            .compactMap { $0 as? NoteEditorViewController }
            .first { BookmarkManager.normalizePath($0.notePath) == target }
    }

    private func resolveSpace(forPath spacePath: String) -> SpaceDto? {
        let target = BookmarkManager.normalizePath(spacePath)
        return store.spaces().first { BookmarkManager.normalizePath($0.path) == target }
    }

    /// Pops a document whose file went to the Trash, with anything opened from it.
    private func closeTrashedDocument(_ controller: UIViewController, path: String) {
        if let navigationController,
           let index = navigationController.viewControllers.firstIndex(of: controller),
           index > 0
        {
            navigationController.popToViewController(navigationController.viewControllers[index - 1], animated: true)
        }
        postDirectoryChange(forFileAt: path)
    }

    private func postDirectoryChange(forFileAt path: String) {
        store.notificationCenter.post(
            name: NotesStore.externalDirectoryChangeNotification,
            object: store,
            userInfo: [
                NotesStore.changedDirectoryPathKey: URL(fileURLWithPath: path).deletingLastPathComponent().path,
            ]
        )
    }
}

// MARK: - NoteEditorDelegate

extension TabDocumentNavigator: NoteEditorDelegate {
    func noteEditor(_ controller: NoteEditorViewController, didRequestOpenLinkedNoteAt path: String) {
        let url = URL(fileURLWithPath: path)
        let entry = FileEntryDto(
            name: url.lastPathComponent,
            baseName: url.deletingPathExtension().lastPathComponent,
            visibleExtension: url.pathExtension.isEmpty ? "" : "." + url.pathExtension,
            path: path,
            fileUrl: url.absoluteString,
            isDir: false,
            kind: .markdown
        )
        open(entry, inSpacePath: controller.spaceRootPath)
    }

    func noteEditor(_ controller: NoteEditorViewController, didRenameTo path: String) {
        // Reopen the note at its new path in the same place in the stack.
        guard let navigationController,
              let index = navigationController.viewControllers.firstIndex(of: controller)
        else {
            return
        }
        var stack = navigationController.viewControllers
        stack[index] = makeNoteEditor(path: path, spaceRootPath: controller.spaceRootPath)
        navigationController.setViewControllers(stack, animated: false)
        postDirectoryChange(forFileAt: path)
    }

    func noteEditor(_ controller: NoteEditorViewController, didSaveAsNewPath path: String) {
        postDirectoryChange(forFileAt: path)
    }

    func noteEditorDidMoveToTrash(_ controller: NoteEditorViewController) {
        closeTrashedDocument(controller, path: controller.notePath)
    }
}

extension TabDocumentNavigator: CanvasViewControllerDelegate {
    func canvasViewController(
        _ controller: CanvasViewController,
        didRequestOpenFileAt path: String,
        kind: EntryKindDto
    ) {
        open(Self.fileEntry(forPath: path, kind: kind), inSpacePath: controller.spaceRootPath)
    }

    func canvasViewController(
        _ controller: CanvasViewController,
        didRequestOpenFileInNewTabAt path: String,
        kind: EntryKindDto
    ) {
        guard let spacePath = controller.spaceRootPath else {
            canvasViewController(controller, didRequestOpenFileAt: path, kind: kind)
            return
        }
        onOpenInNewTab?(Self.fileEntry(forPath: path, kind: kind), spacePath)
    }

    func canvasViewController(_ controller: CanvasViewController, didSaveAsNewPath path: String) {
        postDirectoryChange(forFileAt: path)
    }

    func canvasViewControllerDidMoveToTrash(_ controller: CanvasViewController) {
        closeTrashedDocument(controller, path: controller.canvasPath)
    }

    private static func fileEntry(forPath path: String, kind: EntryKindDto) -> FileEntryDto {
        let url = URL(fileURLWithPath: path)
        return FileEntryDto(
            name: url.lastPathComponent,
            baseName: url.deletingPathExtension().lastPathComponent,
            visibleExtension: url.pathExtension.isEmpty ? "" : "." + url.pathExtension,
            path: path,
            fileUrl: url.absoluteString,
            isDir: false,
            kind: kind
        )
    }
}
