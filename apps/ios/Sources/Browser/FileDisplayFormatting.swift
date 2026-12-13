import UIKit

/// Pure presentation formatting helpers for files, folders, and Space icons.
/// All filename splitting (`baseName` + `visibleExtension`) and kind
/// classification come from Rust (`FileEntryDto` / `SpaceDto`).
enum FileDisplayFormatting {
    /// Formats a file or folder display name with a faded visible extension,
    /// matching the desktop app.
    static func attributedFileName(
        baseName: String,
        visibleExtension: String,
        font: UIFont = .preferredFont(forTextStyle: .body),
        textColor: UIColor = .label,
        extensionColor: UIColor = .tertiaryLabel
    ) -> NSAttributedString {
        let result = NSMutableAttributedString(
            string: baseName,
            attributes: [
                .font: font,
                .foregroundColor: textColor,
            ]
        )
        if !visibleExtension.isEmpty {
            result.append(
                NSAttributedString(
                    string: visibleExtension,
                    attributes: [
                        .font: font,
                        .foregroundColor: extensionColor,
                    ]
                )
            )
        }
        return result
    }

    static func attributedDisplayName(
        for entry: FileEntryDto,
        font: UIFont = .preferredFont(forTextStyle: .body)
    ) -> NSAttributedString {
        if entry.isDir {
            return attributedFileName(baseName: entry.name, visibleExtension: "", font: font)
        }
        return attributedFileName(
            baseName: entry.baseName,
            visibleExtension: entry.visibleExtension,
            font: font
        )
    }

    static func plainDisplayName(for entry: FileEntryDto) -> String {
        if entry.isDir {
            return entry.name
        }
        return entry.baseName + entry.visibleExtension
    }

    /// Computes the full on-disk filename when renaming `entry` from an edited
    /// base name, preserving compound suffixes such as `.canvas.json`.
    static func renamedFileName(for entry: FileEntryDto, userInput: String) -> String {
        let trimmed = userInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if entry.isDir {
            return trimmed
        }
        let diskSuffix = entry.name.hasPrefix(entry.baseName)
            ? String(entry.name.dropFirst(entry.baseName.count))
            : ""
        guard !diskSuffix.isEmpty else {
            return trimmed
        }
        if trimmed.lowercased().hasSuffix(diskSuffix.lowercased()) {
            return trimmed
        }
        if !entry.visibleExtension.isEmpty,
           trimmed.lowercased().hasSuffix(entry.visibleExtension.lowercased()),
           entry.visibleExtension.lowercased() != diskSuffix.lowercased()
        {
            let stem = String(trimmed.dropLast(entry.visibleExtension.count))
            return stem + diskSuffix
        }
        return trimmed + diskSuffix
    }

    static func symbolName(for kind: EntryKindDto) -> String {
        switch kind {
        case .folder: return "folder.fill"
        case .markdown: return "doc.text"
        case .canvas: return "square.grid.2x2"
        case .image: return "photo"
        case .video: return "film"
        case .file: return "doc"
        }
    }

    static func symbolTintColor(for kind: EntryKindDto) -> UIColor {
        switch kind {
        case .folder: return .tintColor
        case .markdown, .canvas, .image, .video, .file: return .secondaryLabel
        }
    }

    static func kindDescription(for kind: EntryKindDto) -> String {
        switch kind {
        case .folder: return "Folder"
        case .markdown: return "Markdown Note"
        case .canvas: return "Infinite Canvas"
        case .image: return "Image"
        case .video: return "Video"
        case .file: return "File"
        }
    }

    static func folderStatsSummary(_ stats: FolderStatsDto) -> String {
        let folders = stats.folderCount
        let files = stats.fileCount
        if folders == 0 && files == 0 {
            return "Empty folder"
        }
        var parts: [String] = []
        if folders > 0 {
            parts.append(folders == 1 ? "1 folder" : "\(folders) folders")
        }
        if files > 0 {
            parts.append(files == 1 ? "1 file" : "\(files) files")
        }
        return parts.joined(separator: " · ")
    }

    /// Loads a Space's image icon if present on disk, guarded by security-scoped
    /// bookmark access.
    static func loadSpaceImage(path: String, bookmarkManager: BookmarkManager) -> UIImage? {
        (try? bookmarkManager.withAccess(toPath: path) {
            UIImage(contentsOfFile: path)
        }) ?? nil
    }
}
