import AVFoundation
import Foundation
import ImageIO
import UIKit

enum MediaLoadError: LocalizedError {
    case undecodableImage
    case unplayableVideo

    var errorDescription: String? {
        switch self {
        case .undecodableImage: return "Unable to display image."
        case .unplayableVideo: return "Unable to play video."
        }
    }
}

/// Reads Space media files for `MediaViewerViewController` off the main thread.
///
/// Reads are coordinated so iCloud Drive and File Provider placeholders are
/// downloaded first. Callers hold security-scoped access to the Space for as
/// long as they use the file.
enum MediaFileLoader {
    /// Its own queue so a large iCloud download never stalls `NotesStore`'s FFI queue.
    private static let queue = DispatchQueue(
        label: "world.happydiamond.happynotes.media-loading",
        qos: .userInitiated,
        attributes: .concurrent
    )

    /// Longest edge, in pixels, an image is decoded at. Larger images are
    /// downsampled so a camera photo doesn't cost hundreds of megabytes.
    static let maxImagePixelSize = 4096

    /// Decodes the image at `path`, applying its EXIF orientation.
    static func loadImage(atPath path: String) async throws -> UIImage {
        try await run {
            try FileCoordinatorHelper.coordinateReading(at: URL(fileURLWithPath: path), presenter: nil) { url in
                try decodeImage(at: url)
            }
        }
    }

    /// Makes sure the file at `path` is local (downloading a cloud placeholder)
    /// and returns its URL for `AVFoundation`.
    static func prepareFile(atPath path: String) async throws -> URL {
        try await run {
            let url = URL(fileURLWithPath: path)
            return try FileCoordinatorHelper.coordinateReading(at: url, presenter: nil) { coordinatedURL in
                guard FileManager.default.isReadableFile(atPath: coordinatedURL.path) else {
                    throw CocoaError(.fileReadNoPermission, userInfo: [NSFilePathErrorKey: coordinatedURL.path])
                }
                return url
            }
        }
    }

    /// A downsampled preview plus the media's natural (oriented) pixel size, for
    /// inline previews inside a note.
    struct Preview: @unchecked Sendable {
        var image: UIImage
        var naturalSize: CGSize
    }

    private static let previewCache: NSCache<NSString, PreviewBox> = {
        let cache = NSCache<NSString, PreviewBox>()
        cache.countLimit = 120
        cache.totalCostLimit = 96 * 1024 * 1024
        return cache
    }()

    private final class PreviewBox {
        let preview: Preview
        init(_ preview: Preview) { self.preview = preview }
    }

    static func cachedPreview(forKey key: String) -> Preview? {
        previewCache.object(forKey: key as NSString)?.preview
    }

    /// Loads an inline preview for an image or video at `path`, decoded no larger
    /// than `maxPixelSize` on its longest edge. Cached by `cacheKey` (path plus
    /// Rust's freshness key) so edits to the file show up.
    static func loadPreview(atPath path: String, isVideo: Bool, maxPixelSize: Int, cacheKey: String) async throws -> Preview {
        if let cached = cachedPreview(forKey: cacheKey) {
            return cached
        }
        let preview: Preview
        if isVideo {
            preview = try await loadVideoPreview(atPath: path, maxPixelSize: maxPixelSize)
        } else {
            preview = try await run {
                try FileCoordinatorHelper.coordinateReading(at: URL(fileURLWithPath: path), presenter: nil) { url in
                    try decodePreview(at: url, maxPixelSize: maxPixelSize)
                }
            }
        }
        let cost = Int(preview.image.size.width * preview.image.size.height * preview.image.scale * preview.image.scale * 4)
        previewCache.setObject(PreviewBox(preview), forKey: cacheKey as NSString, cost: cost)
        return preview
    }

    private static func decodePreview(at url: URL, maxPixelSize: Int) throws -> Preview {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0
        else {
            throw MediaLoadError.undecodableImage
        }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        var width = CGFloat(properties?[kCGImagePropertyPixelWidth] as? Int ?? 0)
        var height = CGFloat(properties?[kCGImagePropertyPixelHeight] as? Int ?? 0)
        if let orientation = properties?[kCGImagePropertyOrientation] as? UInt32, orientation >= 5 {
            swap(&width, &height)
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(64, maxPixelSize),
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw MediaLoadError.undecodableImage
        }
        let natural = width > 0 && height > 0
            ? CGSize(width: width, height: height)
            : CGSize(width: image.width, height: image.height)
        return Preview(image: UIImage(cgImage: image), naturalSize: natural)
    }

    private static func loadVideoPreview(atPath path: String, maxPixelSize: Int) async throws -> Preview {
        let url = try await prepareFile(atPath: path)
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        guard let track = tracks.first else { throw MediaLoadError.unplayableVideo }
        let (size, transform) = try await track.load(.naturalSize, .preferredTransform)
        let oriented = CGRect(origin: .zero, size: size).applying(transform)
        let natural = CGSize(width: abs(oriented.width), height: abs(oriented.height))
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxPixelSize, height: maxPixelSize)
        let time = CMTime(seconds: min(1, max(0, try await asset.load(.duration).seconds / 10)), preferredTimescale: 600)
        let (cgImage, _) = try await generator.image(at: time)
        return Preview(image: UIImage(cgImage: cgImage), naturalSize: natural.width > 0 ? natural : CGSize(width: cgImage.width, height: cgImage.height))
    }

    private static func decodeImage(at url: URL) throws -> UIImage {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0
        else {
            throw MediaLoadError.undecodableImage
        }

        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let pixelWidth = properties?[kCGImagePropertyPixelWidth] as? Int ?? 0
        let pixelHeight = properties?[kCGImagePropertyPixelHeight] as? Int ?? 0
        let longestEdge = max(pixelWidth, pixelHeight)

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: longestEdge > 0
                ? min(longestEdge, maxImagePixelSize)
                : maxImagePixelSize,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw MediaLoadError.undecodableImage
        }
        return UIImage(cgImage: image)
    }

    private static func run<T>(_ work: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                continuation.resume(with: Result { try work() })
            }
        }
    }
}
