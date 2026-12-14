import CryptoKit
import QuickLookThumbnailing
import UIKit

/// Preview images for the tab overview.
///
/// A tab's preview is a snapshot of its document, taken when the tab is left, the
/// overview opens, or the app goes to the background. Snapshots are kept in memory
/// and in Caches, keyed by file path and appearance (light and dark are separate,
/// so switching appearance never shows a stale-looking card). A snapshot older
/// than the file's last change is ignored. Tabs without a usable snapshot (for
/// example tabs restored at launch) get a Quick Look thumbnail of the file.
@MainActor
final class TabThumbnailStore {
    static let shared = TabThumbnailStore()

    private let memory = NSCache<NSString, UIImage>()
    private let directory: URL
    private var pendingFallbacks: [String: [(UIImage?) -> Void]] = [:]

    init(directory: URL? = nil) {
        let base = directory ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("TabThumbnails", isDirectory: true)
        self.directory = base
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        memory.countLimit = 60
    }

    /// Snapshots the visible part of `view` below its top safe area (under the
    /// navigation bar and tab strip) and stores it for `path`.
    func capture(_ view: UIView, forPath path: String) {
        guard view.window != nil, view.bounds.width > 1, view.bounds.height > 1 else { return }
        let top = view.safeAreaInsets.top
        let size = CGSize(width: view.bounds.width, height: max(1, view.bounds.height - top))
        let format = UIGraphicsImageRendererFormat(for: view.traitCollection)
        format.scale = min(2, max(1, view.traitCollection.displayScale / 1.5))
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            (view.backgroundColor ?? .systemBackground).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            context.cgContext.translateBy(x: 0, y: -top)
            view.drawHierarchy(in: view.bounds, afterScreenUpdates: false)
        }
        store(image, forPath: path, style: view.traitCollection.userInterfaceStyle)
    }

    func store(_ image: UIImage, forPath path: String, style: UIUserInterfaceStyle) {
        let key = cacheKey(path: path, style: style)
        memory.setObject(image, forKey: key as NSString)
        guard let data = image.jpegData(compressionQuality: 0.7) else { return }
        let url = fileURL(forKey: key)
        Task.detached(priority: .utility) {
            try? data.write(to: url, options: .atomic)
        }
    }

    /// The stored snapshot for `path` in `style`, if it is newer than the file.
    func snapshot(forPath path: String, style: UIUserInterfaceStyle) -> UIImage? {
        let key = cacheKey(path: path, style: style)
        let url = fileURL(forKey: key)
        let snapshotDate = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        if let fileDate = Self.modificationDate(ofFileAt: path),
           let snapshotDate,
           fileDate > snapshotDate.addingTimeInterval(5)
        {
            memory.removeObject(forKey: key as NSString)
            return nil
        }
        if let image = memory.object(forKey: key as NSString) {
            return image
        }
        guard let data = try? Data(contentsOf: url), let image = UIImage(data: data) else { return nil }
        memory.setObject(image, forKey: key as NSString)
        return image
    }

    /// A Quick Look thumbnail of the file, for tabs without a snapshot.
    func fallbackThumbnail(
        forPath path: String,
        size: CGSize,
        scale: CGFloat,
        style: UIUserInterfaceStyle,
        bookmarkManager: BookmarkManager,
        completion: @escaping (UIImage?) -> Void
    ) {
        let key = "fallback|" + cacheKey(path: path, style: style)
        if let image = memory.object(forKey: key as NSString) {
            completion(image)
            return
        }
        if pendingFallbacks[key] != nil {
            pendingFallbacks[key]?.append(completion)
            return
        }
        pendingFallbacks[key] = [completion]

        let token = bookmarkManager.beginScopedAccess(forPath: path)
        let request = QLThumbnailGenerator.Request(
            fileAt: URL(fileURLWithPath: path),
            size: size,
            scale: scale,
            representationTypes: .all
        )
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { [weak self] representation, _ in
            let image = representation?.uiImage
            Task { @MainActor [weak self] in
                token?.invalidate()
                guard let self else { return }
                if let image {
                    self.memory.setObject(image, forKey: key as NSString)
                }
                let callbacks = self.pendingFallbacks.removeValue(forKey: key) ?? []
                callbacks.forEach { $0(image) }
            }
        }
    }

    func removeAll() {
        memory.removeAllObjects()
        try? FileManager.default.removeItem(at: directory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    // MARK: - Private

    private func cacheKey(path: String, style: UIUserInterfaceStyle) -> String {
        let normalized = BookmarkManager.normalizePath(path)
        let digest = SHA256.hash(data: Data(normalized.utf8))
        let hex = digest.prefix(16).map { String(format: "%02x", $0) }.joined()
        return hex + (style == .dark ? "-dark" : "-light")
    }

    private func fileURL(forKey key: String) -> URL {
        directory.appendingPathComponent(key).appendingPathExtension("jpg")
    }

    private static func modificationDate(ofFileAt path: String) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
    }
}
