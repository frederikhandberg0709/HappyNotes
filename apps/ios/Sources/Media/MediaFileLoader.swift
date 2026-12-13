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
