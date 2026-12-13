import Foundation
import os

/// Reachability and sandbox-authorization state for a registered Space folder.
enum SpaceAccessState: Equatable, Sendable {
    case accessible
    case missing
    case permissionRevoked
}

/// User-presentable errors raised when a Space folder is missing or its
/// security-scoped bookmark can no longer be accessed.
enum SpaceAccessError: LocalizedError, Equatable, Sendable {
    case missingFolder(path: String)
    case permissionRevoked(path: String)
    case bookmarkCreationFailed(path: String, reason: String)

    var errorDescription: String? {
        switch self {
        case .missingFolder(let path):
            let name = URL(fileURLWithPath: path).lastPathComponent
            return "The folder \"\(name)\" could not be found. It may have been moved or deleted."
        case .permissionRevoked(let path):
            let name = URL(fileURLWithPath: path).lastPathComponent
            return "HappyNotes no longer has permission to access \"\(name)\". Re-authorize the folder to continue."
        case .bookmarkCreationFailed(let path, let reason):
            let name = URL(fileURLWithPath: path).lastPathComponent
            return "Could not save persistent access for \"\(name)\": \(reason)"
        }
    }
}

/// Holds an active `startAccessingSecurityScopedResource()` lease and balances it
/// automatically on `invalidate()` or `deinit`.
final class ScopedAccessToken: @unchecked Sendable {
    let url: URL
    private let lock = NSLock()
    private var active: Bool

    init(url: URL, active: Bool) {
        self.url = url
        self.active = active
    }

    static func begin(for url: URL) -> ScopedAccessToken {
        let started = url.startAccessingSecurityScopedResource()
        return ScopedAccessToken(url: url, active: started)
    }

    func invalidate() {
        lock.lock()
        let shouldStop = active
        active = false
        lock.unlock()
        if shouldStop {
            url.stopAccessingSecurityScopedResource()
        }
    }

    deinit {
        invalidate()
    }
}

/// Persists iOS security-scoped bookmark data keyed by the canonical Space root
/// path that Rust (`notes-core`) stores, resolves stale bookmarks automatically,
/// and wraps every FFI call that touches a Space in balanced
/// `startAccessingSecurityScopedResource()` / `stopAccessingSecurityScopedResource()`.
///
/// Rust never sees bookmark blobs or `NSURL` instances — it only ever receives
/// plain filesystem paths.
final class BookmarkManager: @unchecked Sendable {
    private static let logger = Logger(subsystem: "world.happydiamond.happynotes", category: "bookmarks")

    private let storageURL: URL
    private let lock = NSLock()
    private var bookmarksByRoot: [String: Data]
    /// Fallback live tokens kept in memory if a File Provider grants security-scoped
    /// access for the session but declines persistent bookmark creation.
    private var sessionTokensByRoot: [String: ScopedAccessToken] = [:]

    init(dataDirectory: URL) {
        self.storageURL = dataDirectory.appendingPathComponent("space-bookmarks.json", isDirectory: false)
        self.bookmarksByRoot = Self.loadStoredBookmarks(from: storageURL)
    }

    /// Normalizes a filesystem path without requiring sandboxed symlink syscalls
    /// that can fail before `startAccessingSecurityScopedResource()` is active.
    static func normalizePath(_ path: String) -> String {
        guard !path.isEmpty else { return "" }
        var standardized = URL(fileURLWithPath: path).standardizedFileURL.path
        // On iOS/macOS, `/var/...` and `/tmp/...` are symlinks to `/private/var/...`
        // and `/private/tmp/...`; Rust's `fs::canonicalize` always emits `/private/...`.
        if standardized.hasPrefix("/var/") {
            standardized = "/private" + standardized
        } else if standardized.hasPrefix("/tmp/") {
            standardized = "/private" + standardized
        }
        if standardized.count > 1 && standardized.hasSuffix("/") {
            standardized.removeLast()
        }
        return standardized
    }

    /// Saves a persistent security-scoped bookmark for `url`, keyed under
    /// `spacePath` (or `url.path` if omitted). Returns the normalized key.
    ///
    /// Uses `options: []` (not `.minimalBookmark`) so iCloud Drive and File
    /// Provider folders retain the full security-scoped provider metadata on iOS.
    @discardableResult
    func saveBookmark(for url: URL, underSpacePath spacePath: String? = nil) throws -> String {
        let started = url.startAccessingSecurityScopedResource()
        defer {
            if started {
                url.stopAccessingSecurityScopedResource()
            }
        }

        let bookmarkData: Data
        do {
            bookmarkData = try url.bookmarkData(
                options: [],
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
        } catch {
            Self.logger.error("bookmarkData failed for \(url.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
            throw SpaceAccessError.bookmarkCreationFailed(
                path: spacePath ?? url.path,
                reason: error.localizedDescription
            )
        }

        let key = Self.normalizePath(spacePath ?? url.path)
        let urlKey = Self.normalizePath(url.path)

        lock.lock()
        bookmarksByRoot[key] = bookmarkData
        if urlKey != key {
            bookmarksByRoot[urlKey] = bookmarkData
        }
        let snapshot = bookmarksByRoot
        lock.unlock()

        try? Self.persist(snapshot, to: storageURL)
        return key
    }

    /// Retains a live session security-scoped token as a fallback when a provider
    /// does not permit creating a persistent bookmark for a picked folder.
    func retainSessionAccess(for url: URL, underSpacePath spacePath: String) {
        let key = Self.normalizePath(spacePath)
        let token = ScopedAccessToken.begin(for: url)
        lock.lock()
        sessionTokensByRoot[key] = token
        lock.unlock()
    }

    /// Associates a parent folder's bookmark with a child Space root when a
    /// File Provider does not allow creating a direct bookmark on a newly created subfolder.
    func associateBookmark(from sourceURL: URL, withSpacePath spacePath: String) throws {
        try saveBookmark(for: sourceURL, underSpacePath: spacePath)
    }

    func removeBookmark(forSpaceRoot spacePath: String) {
        let key = Self.normalizePath(spacePath)
        lock.lock()
        let removed = bookmarksByRoot.removeValue(forKey: key)
        let token = sessionTokensByRoot.removeValue(forKey: key)
        let snapshot = bookmarksByRoot
        lock.unlock()

        token?.invalidate()
        if removed != nil {
            try? Self.persist(snapshot, to: storageURL)
        }
    }

    func hasBookmark(forSpaceRoot spacePath: String) -> Bool {
        let key = Self.normalizePath(spacePath)
        lock.lock()
        let exists = bookmarksByRoot[key] != nil || sessionTokensByRoot[key] != nil
        lock.unlock()
        return exists
    }

    /// Resolves the stored bookmark covering `path` (if any) and returns a
    /// long-lived `ScopedAccessToken` for callers such as `NSFilePresenter`.
    func beginScopedAccess(forPath path: String) -> ScopedAccessToken? {
        let normalized = Self.normalizePath(path)
        if let (matchedRoot, data) = matchingBookmark(forPath: normalized),
           let resolved = try? resolveBookmark(data: data, key: matchedRoot)
        {
            return ScopedAccessToken.begin(for: resolved)
        }
        if let token = matchingSessionToken(forPath: normalized) {
            return ScopedAccessToken.begin(for: token.url)
        }
        return nil
    }

    /// Evaluates whether a Space folder is currently accessible, missing on disk,
    /// or needs security-scoped re-authorization.
    func accessState(forSpacePath spacePath: String) -> SpaceAccessState {
        let normalized = Self.normalizePath(spacePath)
        let fileManager = FileManager.default

        if let (matchedRoot, data) = matchingBookmark(forPath: normalized) {
            guard let resolved = try? resolveBookmark(data: data, key: matchedRoot) else {
                if matchingSessionToken(forPath: normalized) != nil {
                    var isDir: ObjCBool = false
                    if fileManager.fileExists(atPath: normalized, isDirectory: &isDir), isDir.boolValue {
                        return .accessible
                    }
                }
                return Self.isInsideAppContainer(normalized) && !fileManager.fileExists(atPath: normalized)
                    ? .missing
                    : .permissionRevoked
            }

            let started = resolved.startAccessingSecurityScopedResource()
            defer {
                if started {
                    resolved.stopAccessingSecurityScopedResource()
                }
            }

            var isDir: ObjCBool = false
            if fileManager.fileExists(atPath: normalized, isDirectory: &isDir), isDir.boolValue {
                return fileManager.isReadableFile(atPath: normalized) ? .accessible : .permissionRevoked
            }
            if fileManager.fileExists(atPath: resolved.path, isDirectory: &isDir), isDir.boolValue {
                return fileManager.isReadableFile(atPath: resolved.path) ? .accessible : .permissionRevoked
            }

            if started || Self.isInsideAppContainer(normalized) {
                return .missing
            }
            return .permissionRevoked
        }

        if let sessionToken = matchingSessionToken(forPath: normalized) {
            var isDir: ObjCBool = false
            if fileManager.fileExists(atPath: sessionToken.url.path, isDirectory: &isDir), isDir.boolValue {
                return .accessible
            }
            return .missing
        }

        // No stored bookmark: app-owned locations (On My iPhone/iPad container,
        // temp directories in tests) remain directly accessible without one.
        var isDir: ObjCBool = false
        if fileManager.fileExists(atPath: normalized, isDirectory: &isDir), isDir.boolValue {
            return fileManager.isReadableFile(atPath: normalized) ? .accessible : .permissionRevoked
        }
        return Self.isInsideAppContainer(normalized) ? .missing : .permissionRevoked
    }

    /// Executes `body` while holding security-scoped resource access for the
    /// Space containing `path` (and refreshing stale bookmarks automatically).
    func withAccess<T>(toPath path: String, body: () throws -> T) throws -> T {
        let normalized = Self.normalizePath(path)

        if let (matchedRoot, data) = matchingBookmark(forPath: normalized) {
            if let resolved = try? resolveBookmark(data: data, key: matchedRoot) {
                let started = resolved.startAccessingSecurityScopedResource()
                defer {
                    if started {
                        resolved.stopAccessingSecurityScopedResource()
                    }
                }

                if !started
                    && !FileManager.default.isReadableFile(atPath: matchedRoot)
                    && !FileManager.default.isReadableFile(atPath: resolved.path)
                {
                    if Self.isInsideAppContainer(matchedRoot) && !FileManager.default.fileExists(atPath: matchedRoot) {
                        throw SpaceAccessError.missingFolder(path: matchedRoot)
                    }
                    throw SpaceAccessError.permissionRevoked(path: matchedRoot)
                }

                return try body()
            }

            if matchingSessionToken(forPath: normalized) != nil {
                return try body()
            }
            throw SpaceAccessError.permissionRevoked(path: matchedRoot)
        }

        return try body()
    }

    /// Temporarily activates security-scoped access for all known Space bookmarks
    /// so operations that read across every Space (such as loading Space icons in
    /// `NotesController.spaces()`) succeed inside iCloud Drive and File Providers.
    func withAccessToAllBookmarks<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        let snapshot = bookmarksByRoot
        lock.unlock()

        var seenData: Set<Data> = []
        var startedURLs: [URL] = []
        startedURLs.reserveCapacity(snapshot.count)

        for (key, data) in snapshot {
            guard seenData.insert(data).inserted else { continue }
            if let resolved = try? resolveBookmark(data: data, key: key),
               resolved.startAccessingSecurityScopedResource()
            {
                startedURLs.append(resolved)
            }
        }

        defer {
            for url in startedURLs {
                url.stopAccessingSecurityScopedResource()
            }
        }

        return try body()
    }

    // MARK: - Helpers

    private func matchingBookmark(forPath normalizedPath: String) -> (String, Data)? {
        lock.lock()
        let snapshot = bookmarksByRoot
        lock.unlock()

        if let exact = snapshot[normalizedPath] {
            return (normalizedPath, exact)
        }

        var bestMatch: (String, Data)?
        for (root, data) in snapshot {
            guard normalizedPath.hasPrefix(root + "/") else { continue }
            if bestMatch == nil || root.count > bestMatch!.0.count {
                bestMatch = (root, data)
            }
        }
        return bestMatch
    }

    private func matchingSessionToken(forPath normalizedPath: String) -> ScopedAccessToken? {
        lock.lock()
        let snapshot = sessionTokensByRoot
        lock.unlock()

        if let exact = snapshot[normalizedPath] {
            return exact
        }
        var best: (String, ScopedAccessToken)?
        for (root, token) in snapshot {
            guard normalizedPath.hasPrefix(root + "/") else { continue }
            if best == nil || root.count > best!.0.count {
                best = (root, token)
            }
        }
        return best?.1
    }

    private func resolveBookmark(data: Data, key: String) throws -> URL {
        var isStale = false
        let resolved = try URL(
            resolvingBookmarkData: data,
            options: [],
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        )

        if isStale {
            let started = resolved.startAccessingSecurityScopedResource()
            defer {
                if started {
                    resolved.stopAccessingSecurityScopedResource()
                }
            }
            if let refreshed = try? resolved.bookmarkData(
                options: [],
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            ) {
                lock.lock()
                bookmarksByRoot[key] = refreshed
                let snapshot = bookmarksByRoot
                lock.unlock()
                try? Self.persist(snapshot, to: storageURL)
            }
        }

        return resolved
    }

    private static func isInsideAppContainer(_ normalizedPath: String) -> Bool {
        let home = normalizePath(NSHomeDirectory())
        let temp = normalizePath(FileManager.default.temporaryDirectory.path)
        return normalizedPath == home
            || normalizedPath.hasPrefix(home + "/")
            || normalizedPath == temp
            || normalizedPath.hasPrefix(temp + "/")
    }

    private static func loadStoredBookmarks(from url: URL) -> [String: Data] {
        guard let raw = try? Data(contentsOf: url),
              let encoded = try? JSONDecoder().decode([String: String].self, from: raw)
        else {
            return [:]
        }

        var decoded: [String: Data] = [:]
        for (key, base64) in encoded {
            if let data = Data(base64Encoded: base64) {
                decoded[normalizePath(key)] = data
            }
        }
        return decoded
    }

    private static func persist(_ bookmarks: [String: Data], to url: URL) throws {
        let encoded = bookmarks.mapValues { $0.base64EncodedString() }
        let data = try JSONEncoder().encode(encoded)
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }
}
