import UIKit

/// Reveals a local file or folder in Apple's Files app via the `shareddocuments://`
/// URL scheme, mirroring desktop's "Reveal in Finder".
///
/// For files, this passes the file's full path with `?reveal=true`, which tells Apple's
/// Files app to navigate to the containing folder, scroll to the file, and highlight it
/// without opening Quick Look. For directories, it opens that directory directly.
@MainActor
enum FilesAppRevealer {
    static let menuTitle = "Reveal in Files App"
    static let symbolName = "folder"

    /// Injectable opener for unit tests; production opens via `UIApplication.shared`.
    static var urlOpener: (URL) -> Void = { url in
        UIApplication.shared.open(url, options: [:], completionHandler: nil)
    }

    /// Builds the `shareddocuments://` URL that reveals `path` in Apple's Files app.
    static func revealURL(forPath path: String, isDirectory: Bool = false) -> URL? {
        let normalized = BookmarkManager.normalizePath(path)
        guard !normalized.isEmpty else { return nil }
        let fileURL = URL(fileURLWithPath: normalized, isDirectory: isDirectory).standardizedFileURL
        guard var components = URLComponents(url: fileURL, resolvingAgainstBaseURL: true) else {
            return nil
        }
        components.scheme = "shareddocuments"
        components.host = ""
        if !isDirectory {
            components.queryItems = [URLQueryItem(name: "reveal", value: "true")]
        }
        return components.url
    }

    /// Opens Apple's Files app at the folder containing `path` (or at `path` for a folder).
    @discardableResult
    static func reveal(path: String, isDirectory: Bool = false) -> Bool {
        guard let url = revealURL(forPath: path, isDirectory: isDirectory) else {
            return false
        }
        urlOpener(url)
        return true
    }

    /// Creates a menu action that reveals `path` in Apple's Files app.
    static func makeAction(
        forPath path: String,
        isDirectory: Bool = false,
        image: UIImage? = UIImage(systemName: symbolName),
        attributes: UIMenuElement.Attributes = []
    ) -> UIAction {
        UIAction(
            title: menuTitle,
            image: image,
            attributes: attributes
        ) { _ in
            reveal(path: path, isDirectory: isDirectory)
        }
    }

    /// Creates a menu action that evaluates the path lazily when triggered.
    static func makeAction(
        isDirectory: Bool = false,
        image: UIImage? = UIImage(systemName: symbolName),
        attributes: UIMenuElement.Attributes = [],
        pathProvider: @escaping () -> String?
    ) -> UIAction {
        UIAction(
            title: menuTitle,
            image: image,
            attributes: attributes
        ) { _ in
            guard let path = pathProvider(), !path.isEmpty else { return }
            reveal(path: path, isDirectory: isDirectory)
        }
    }
}
