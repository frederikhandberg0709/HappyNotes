//! Workspace filesystem operations: directory listing, file classification,
//! display-name parsing, CRUD (create/rename/move/duplicate), media/attachment
//! resolution, and Markdown embed path formatting.

use std::{
    collections::{HashMap, HashSet},
    fs,
    io::Write,
    path::{Component, Path, PathBuf},
};

use crate::{
    document_attachments,
    storage::{file_freshness_key, file_size_and_modified_ns, same_path},
    AttachmentSyntax,
};

/// Coarse entry category for sidebar items, tabs, quick-open, and search results.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum EntryKind {
    Folder,
    Markdown,
    Canvas,
    Image,
    Video,
    File,
}

impl EntryKind {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Folder => "folder",
            Self::Markdown => "markdown",
            Self::Canvas => "canvas",
            Self::Image => "image",
            Self::Video => "video",
            Self::File => "file",
        }
    }
}

/// A visible entry inside a workspace folder.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DirectoryEntry {
    pub name: String,
    pub path: PathBuf,
    pub is_dir: bool,
    pub kind: EntryKind,
}

/// Parsed filename split into base name, full on-disk extension, and visible display extension.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct FileDisplayName<'a> {
    pub base_name: &'a str,
    pub full_extension: &'a str,
    pub visible_extension: &'a str,
}

impl FileDisplayName<'_> {
    pub fn display_title(&self) -> String {
        let mut out = String::with_capacity(self.base_name.len() + self.visible_extension.len());
        out.push_str(self.base_name);
        out.push_str(self.visible_extension);
        out
    }
}

/// Recursive visible file/folder counts inside a directory.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct FolderStats {
    pub file_count: usize,
    pub folder_count: usize,
}

/// Record of an individual file or folder moved by [`move_local_items`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct MovedItem {
    pub old_path: PathBuf,
    pub new_path: PathBuf,
    pub name: String,
    pub is_dir: bool,
    pub kind: EntryKind,
}

/// Outcome of moving one or more workspace items into a destination folder.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct MoveItemsOutcome {
    pub moved: Vec<MovedItem>,
    pub error: Option<String>,
}

/// Resolution outcome for an attachment reference in a Markdown document.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum AttachmentResolution {
    LocalExisting(PathBuf),
    Remote(String),
    LocalMissing {
        candidate: Option<PathBuf>,
        normalized_key: String,
    },
}

/// Parse a filename into its base name, full on-disk extension, and visible display extension.
///
/// - `.note.json` hides `.json` and displays `.note` while preserving `note.json` on disk.
/// - `.canvas.json` hides `.json` and displays `.canvas` while preserving `canvas.json` on disk.
/// - All other files display their trailing `.ext` extension as-is.
/// - Extensionless names, dotfiles (e.g. `.gitignore`), and trailing dots have no extension.
pub fn parse_file_display_name(name: &str) -> FileDisplayName<'_> {
    const NOTE_SUFFIX: &str = ".note.json";
    const CANVAS_SUFFIX: &str = ".canvas.json";

    if name.len() > NOTE_SUFFIX.len()
        && name
            .get(name.len() - NOTE_SUFFIX.len()..)
            .is_some_and(|tail| tail.eq_ignore_ascii_case(NOTE_SUFFIX))
    {
        return FileDisplayName {
            base_name: &name[..name.len() - NOTE_SUFFIX.len()],
            full_extension: "note.json",
            visible_extension: ".note",
        };
    }

    if name.len() > CANVAS_SUFFIX.len()
        && name
            .get(name.len() - CANVAS_SUFFIX.len()..)
            .is_some_and(|tail| tail.eq_ignore_ascii_case(CANVAS_SUFFIX))
    {
        return FileDisplayName {
            base_name: &name[..name.len() - CANVAS_SUFFIX.len()],
            full_extension: "canvas.json",
            visible_extension: ".canvas",
        };
    }

    let Some(dot) = name.rfind('.') else {
        return FileDisplayName {
            base_name: name,
            full_extension: "",
            visible_extension: "",
        };
    };
    if dot == 0 || dot + 1 >= name.len() {
        return FileDisplayName {
            base_name: name,
            full_extension: "",
            visible_extension: "",
        };
    }
    FileDisplayName {
        base_name: &name[..dot],
        full_extension: &name[dot + 1..],
        visible_extension: &name[dot..],
    }
}

/// Splits `name` into `(base_name, full_extension)` using [`parse_file_display_name`].
pub fn split_name_and_extension(name: &str) -> (&str, &str) {
    let display = parse_file_display_name(name);
    (display.base_name, display.full_extension)
}

/// Returns `true` for dotfiles/hidden entries skipped by workspace listings.
pub fn is_hidden_entry(name: &str) -> bool {
    name.starts_with('.')
}

/// Classifies a file path by extension/compound suffix.
pub fn classify_file_kind(path: &Path) -> EntryKind {
    if path
        .file_name()
        .and_then(|name| name.to_str())
        .is_some_and(|name| parse_file_display_name(name).full_extension == "canvas.json")
    {
        return EntryKind::Canvas;
    }
    let Some(extension) = path.extension().and_then(|ext| ext.to_str()) else {
        return EntryKind::File;
    };
    if extension.eq_ignore_ascii_case("md") || extension.eq_ignore_ascii_case("markdown") {
        EntryKind::Markdown
    } else if is_image_extension(extension) {
        EntryKind::Image
    } else if is_video_extension(extension) {
        EntryKind::Video
    } else {
        EntryKind::File
    }
}

pub fn is_image_extension(extension: &str) -> bool {
    matches!(
        extension.to_ascii_lowercase().as_str(),
        "png"
            | "jpg"
            | "jpeg"
            | "gif"
            | "webp"
            | "svg"
            | "bmp"
            | "ico"
            | "tif"
            | "tiff"
            | "avif"
            | "heic"
            | "heif"
    )
}

pub fn is_audio_extension(extension: &str) -> bool {
    matches!(
        extension.to_ascii_lowercase().as_str(),
        "mp3" | "wav" | "m4a" | "ogg" | "flac" | "aac" | "opus"
    )
}

pub fn is_video_extension(extension: &str) -> bool {
    matches!(
        extension.to_ascii_lowercase().as_str(),
        "mp4" | "mov" | "avi" | "mkv" | "m4v" | "webm"
    )
}

pub fn is_video_path(path: &Path) -> bool {
    path.extension()
        .and_then(|ext| ext.to_str())
        .is_some_and(is_video_extension)
}

/// Lists visible direct children of `folder`, sorted folders-first then case-insensitively.
pub fn directory_entries(folder: &Path) -> std::io::Result<Vec<DirectoryEntry>> {
    let mut entries = Vec::new();
    for entry in fs::read_dir(folder)? {
        let entry = entry?;
        let Ok(name) = entry.file_name().into_string() else {
            continue;
        };
        if is_hidden_entry(&name) {
            continue;
        }
        let path = entry.path();
        let Ok(metadata) = fs::metadata(&path) else {
            continue;
        };
        let is_dir = metadata.is_dir();
        if !is_dir && !metadata.is_file() {
            continue;
        }
        let kind = if is_dir {
            EntryKind::Folder
        } else {
            classify_file_kind(&path)
        };
        entries.push(DirectoryEntry {
            name,
            path,
            is_dir,
            kind,
        });
    }
    entries.sort_by_cached_key(|entry| {
        (!entry.is_dir, entry.name.to_lowercase(), entry.name.clone())
    });
    Ok(entries)
}

/// Recursively counts visible (non-hidden) regular files and subfolders inside `folder`,
/// guarding against circular directory symlinks.
pub fn count_folder_contents(folder: &Path) -> std::io::Result<FolderStats> {
    let root_meta = fs::metadata(folder)?;
    if !root_meta.is_dir() {
        return Err(std::io::Error::new(
            std::io::ErrorKind::InvalidInput,
            "Path is not a folder.",
        ));
    }

    let mut stats = FolderStats::default();
    let mut visited = HashSet::new();
    let root_canonical = fs::canonicalize(folder).unwrap_or_else(|_| folder.to_path_buf());
    visited.insert(root_canonical);

    let mut stack = vec![folder.to_path_buf()];
    while let Some(dir) = stack.pop() {
        let read_dir = match fs::read_dir(&dir) {
            Ok(iter) => iter,
            Err(err) if dir == folder => return Err(err),
            Err(_) => continue,
        };

        for entry in read_dir {
            let Ok(entry) = entry else {
                continue;
            };
            let Ok(name) = entry.file_name().into_string() else {
                continue;
            };
            if is_hidden_entry(&name) {
                continue;
            }
            let path = entry.path();
            let Ok(metadata) = fs::metadata(&path) else {
                continue;
            };
            if metadata.is_dir() {
                let canonical = fs::canonicalize(&path).unwrap_or_else(|_| path.clone());
                if visited.insert(canonical) {
                    stats.folder_count += 1;
                    stack.push(path);
                }
            } else if metadata.is_file() {
                stats.file_count += 1;
            }
        }
    }

    Ok(stats)
}

/// Returns all ancestor folder paths between `workspace` (exclusive) and `target`'s parent (inclusive).
pub fn ancestor_folder_paths(workspace: &Path, target: &Path) -> Vec<PathBuf> {
    let Some(parent) = target.parent() else {
        return Vec::new();
    };
    let rel = if let Ok(rel) = parent.strip_prefix(workspace) {
        Some(rel.to_path_buf())
    } else if let (Ok(canon_workspace), Ok(canon_parent)) =
        (fs::canonicalize(workspace), fs::canonicalize(parent))
    {
        canon_parent
            .strip_prefix(&canon_workspace)
            .ok()
            .map(Path::to_path_buf)
    } else {
        None
    };
    let Some(rel) = rel else {
        return Vec::new();
    };
    let mut current = workspace.to_path_buf();
    let mut ancestors = Vec::new();
    for component in rel.components() {
        current.push(component);
        ancestors.push(current.clone());
    }
    ancestors
}

/// Validates a new file or folder name (non-empty, not `.` or `..`, no path separators or NUL).
pub fn validate_item_name(raw: &str) -> Result<String, String> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return Err("Name cannot be empty.".into());
    }
    if trimmed == "." || trimmed == ".." {
        return Err("Invalid name.".into());
    }
    if trimmed.contains('/') || trimmed.contains('\\') || trimmed.contains('\0') {
        return Err("Name cannot contain path separators.".into());
    }
    Ok(trimmed.to_string())
}

/// Creates a uniquely named empty Markdown note (`New File.md`, `New File 2.md`, ...) in `folder`.
pub fn create_markdown_file_in(folder: &Path) -> Result<DirectoryEntry, String> {
    create_file_in(folder, "New File", "md", EntryKind::Markdown, &[])
}

/// Creates a uniquely named empty canvas file (`New Canvas.canvas.json`, ...) in `folder`.
pub fn create_canvas_file_in(folder: &Path) -> Result<DirectoryEntry, String> {
    let bytes = crate::canvas::CanvasDocument::default().encode()?;
    create_file_in(
        folder,
        "New Canvas",
        "canvas.json",
        EntryKind::Canvas,
        &bytes,
    )
}

/// Creates a uniquely named file `<stem>[ N].<extension>` in `folder` using `O_EXCL` (`create_new`).
pub fn create_file_in(
    folder: &Path,
    stem: &str,
    extension: &str,
    kind: EntryKind,
    bytes: &[u8],
) -> Result<DirectoryEntry, String> {
    if !folder.is_dir() {
        return Err("The target location is not a folder.".into());
    }
    let mut counter: u32 = 1;
    loop {
        let name = if counter == 1 {
            format!("{stem}.{extension}")
        } else {
            format!("{stem} {counter}.{extension}")
        };
        let candidate = folder.join(&name);
        match fs::OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(&candidate)
        {
            Ok(mut file) => {
                if let Err(error) = file.write_all(bytes) {
                    drop(file);
                    let _ = fs::remove_file(candidate);
                    return Err(error.to_string());
                }
                return Ok(DirectoryEntry {
                    name,
                    path: candidate,
                    is_dir: false,
                    kind,
                });
            }
            Err(err) if err.kind() == std::io::ErrorKind::AlreadyExists => {
                counter = counter
                    .checked_add(1)
                    .ok_or_else(|| "Could not choose a unique file name.".to_string())?;
            }
            Err(err) => return Err(err.to_string()),
        }
    }
}

/// Creates a uniquely named subfolder (`New Folder`, `New Folder 2`, ...) in `parent`.
pub fn create_folder_in(parent: &Path) -> Result<DirectoryEntry, String> {
    if !parent.is_dir() {
        return Err("The target location is not a folder.".into());
    }
    let mut counter: u32 = 1;
    loop {
        let name = if counter == 1 {
            "New Folder".to_string()
        } else {
            format!("New Folder {counter}")
        };
        let candidate = parent.join(&name);
        match fs::create_dir(&candidate) {
            Ok(()) => {
                return Ok(DirectoryEntry {
                    name,
                    path: candidate,
                    is_dir: true,
                    kind: EntryKind::Folder,
                });
            }
            Err(err) if err.kind() == std::io::ErrorKind::AlreadyExists => {
                counter = counter
                    .checked_add(1)
                    .ok_or_else(|| "Could not choose a unique folder name.".to_string())?;
            }
            Err(err) => return Err(err.to_string()),
        }
    }
}

/// Renames `current` to `new_name`, handling capitalization-only renames on case-insensitive
/// filesystems via a temporary sibling path.
///
/// Returns `(new_path, clean_name, is_dir, unchanged)`.
pub fn rename_local_item(
    current: &Path,
    new_name: &str,
) -> Result<(PathBuf, String, bool, bool), String> {
    let metadata = fs::symlink_metadata(current).map_err(|err| err.to_string())?;
    let is_dir = metadata.is_dir();
    let clean_name = validate_item_name(new_name)?;

    if current.file_name().and_then(|n| n.to_str()) == Some(clean_name.as_str()) {
        return Ok((current.to_path_buf(), clean_name, is_dir, true));
    }

    let parent = current
        .parent()
        .ok_or_else(|| "Cannot rename a root path.".to_string())?;
    let target = parent.join(&clean_name);

    if target.exists() {
        if same_path(current, &target) {
            // Capitalization-only rename on a case-insensitive filesystem:
            // move via a temporary sibling so the new casing is applied.
            let mut step: u32 = 0;
            let temp = loop {
                let candidate = parent.join(format!(
                    ".notes_rename_{}_{}",
                    std::process::id(),
                    step
                ));
                if !candidate.exists() {
                    break candidate;
                }
                step += 1;
            };
            fs::rename(current, &temp).map_err(|err| err.to_string())?;
            if let Err(err) = fs::rename(&temp, &target) {
                let _ = fs::rename(&temp, current);
                return Err(err.to_string());
            }
            return Ok((target, clean_name, is_dir, false));
        }
        return Err(format!("An item named “{clean_name}” already exists."));
    }

    fs::rename(current, &target).map_err(|err| err.to_string())?;
    Ok((target, clean_name, is_dir, false))
}

/// Moves one or more files/folders into `destination_dir`, pre-validating against cycles,
/// duplicates, and name collisions before touching disk.
pub fn move_local_items(sources: &[PathBuf], destination_dir: &Path) -> MoveItemsOutcome {
    let dest_meta = match fs::metadata(destination_dir) {
        Ok(meta) => meta,
        Err(err) => {
            return MoveItemsOutcome {
                moved: Vec::new(),
                error: Some(err.to_string()),
            };
        }
    };
    if !dest_meta.is_dir() {
        return MoveItemsOutcome {
            moved: Vec::new(),
            error: Some("The destination is not a folder.".into()),
        };
    }

    if sources.is_empty() {
        return MoveItemsOutcome {
            moved: Vec::new(),
            error: None,
        };
    }

    let dest_canon = normalize_existing_path(destination_dir);
    let dest_display_name = destination_dir
        .file_name()
        .and_then(|n| n.to_str())
        .filter(|n| !n.is_empty())
        .unwrap_or("the destination folder");

    struct ResolvedSource {
        path: PathBuf,
        canon: PathBuf,
        parent_canon: Option<PathBuf>,
        name: String,
        is_dir: bool,
    }

    let mut seen_canons = HashSet::new();
    let mut resolved = Vec::with_capacity(sources.len());
    for src in sources {
        let meta = match fs::symlink_metadata(src) {
            Ok(meta) => meta,
            Err(_) => {
                let name = src
                    .file_name()
                    .and_then(|n| n.to_str())
                    .unwrap_or("item");
                return MoveItemsOutcome {
                    moved: Vec::new(),
                    error: Some(format!("“{name}” no longer exists.")),
                };
            }
        };
        let Some(name) = src.file_name().and_then(|n| n.to_str()) else {
            return MoveItemsOutcome {
                moved: Vec::new(),
                error: Some("The item name is not valid Unicode.".into()),
            };
        };
        let canon = normalize_existing_path(src);
        if !seen_canons.insert(canon.clone()) {
            continue;
        }
        let parent_canon = src.parent().map(normalize_existing_path);
        resolved.push(ResolvedSource {
            path: src.clone(),
            canon,
            parent_canon,
            name: name.to_string(),
            is_dir: meta.is_dir(),
        });
    }

    // If a folder and any of its descendants are both selected, move only the
    // outer folder so the inner hierarchy stays intact.
    let dir_canons: Vec<PathBuf> = resolved
        .iter()
        .filter(|item| item.is_dir)
        .map(|item| item.canon.clone())
        .collect();
    let effective: Vec<ResolvedSource> = resolved
        .into_iter()
        .filter(|item| {
            !dir_canons
                .iter()
                .any(|dir| item.canon != *dir && item.canon.starts_with(dir))
        })
        .collect();

    // Pre-validate all planned moves before touching the filesystem.
    struct PlannedMove {
        src_path: PathBuf,
        target_path: PathBuf,
        name: String,
        is_dir: bool,
    }

    let mut planned = Vec::with_capacity(effective.len());
    let mut planned_target_keys = HashSet::new();

    for item in effective {
        if item.is_dir && (dest_canon == item.canon || dest_canon.starts_with(&item.canon)) {
            return MoveItemsOutcome {
                moved: Vec::new(),
                error: Some(format!(
                    "Cannot move “{}” into itself or one of its subfolders.",
                    item.name
                )),
            };
        }

        if item.parent_canon.as_deref() == Some(dest_canon.as_path()) {
            continue;
        }

        let target_path = destination_dir.join(&item.name);
        if target_path.exists() || fs::symlink_metadata(&target_path).is_ok() {
            return MoveItemsOutcome {
                moved: Vec::new(),
                error: Some(format!(
                    "An item named “{}” already exists in “{}”.",
                    item.name, dest_display_name
                )),
            };
        }

        let name_key = target_name_key(&item.name);
        if !planned_target_keys.insert(name_key) {
            return MoveItemsOutcome {
                moved: Vec::new(),
                error: Some(format!(
                    "Multiple selected items are named “{}”.",
                    item.name
                )),
            };
        }

        planned.push(PlannedMove {
            src_path: item.path,
            target_path,
            name: item.name,
            is_dir: item.is_dir,
        });
    }

    let mut moved = Vec::with_capacity(planned.len());
    for step in planned {
        if let Err(err) = fs::rename(&step.src_path, &step.target_path) {
            return MoveItemsOutcome {
                moved,
                error: Some(format!("Could not move “{}”: {err}", step.name)),
            };
        }
        let kind = if step.is_dir {
            EntryKind::Folder
        } else {
            classify_file_kind(&step.target_path)
        };
        moved.push(MovedItem {
            old_path: step.src_path,
            new_path: step.target_path,
            name: step.name,
            is_dir: step.is_dir,
            kind,
        });
    }

    MoveItemsOutcome { moved, error: None }
}

/// Duplicates a file or folder beside itself using `Copy` / `Copy N` numbering.
pub fn duplicate_local_item(source: &Path) -> Result<DirectoryEntry, String> {
    let metadata = fs::metadata(source).map_err(|err| err.to_string())?;
    let is_dir = metadata.is_dir();
    if !is_dir && !metadata.is_file() {
        return Err("Only regular files and folders can be duplicated.".into());
    }

    let parent = source
        .parent()
        .ok_or_else(|| "Cannot duplicate a root path.".to_string())?;
    let name = source
        .file_name()
        .and_then(|n| n.to_str())
        .ok_or_else(|| "The item name is not valid Unicode.".to_string())?;

    let (base, ext) = if is_dir {
        (strip_copy_suffix(name), "")
    } else {
        let (raw_base, ext) = split_name_and_extension(name);
        (strip_copy_suffix(raw_base), ext)
    };

    let mut counter: u32 = 1;
    let (dest_name, dest_path) = loop {
        let stem = if counter == 1 {
            format!("{base} Copy")
        } else {
            format!("{base} Copy {counter}")
        };
        let candidate_name = if ext.is_empty() {
            stem
        } else {
            format!("{stem}.{ext}")
        };
        let candidate_path = parent.join(&candidate_name);
        if !candidate_path.exists() {
            break (candidate_name, candidate_path);
        }
        counter = counter
            .checked_add(1)
            .ok_or_else(|| "Could not choose a unique copy name.".to_string())?;
    };

    if is_dir {
        copy_dir_recursive(source, &dest_path).map_err(|err| err.to_string())?;
        Ok(DirectoryEntry {
            name: dest_name,
            path: dest_path,
            is_dir: true,
            kind: EntryKind::Folder,
        })
    } else {
        fs::copy(source, &dest_path).map_err(|err| err.to_string())?;
        let kind = classify_file_kind(&dest_path);
        Ok(DirectoryEntry {
            name: dest_name,
            path: dest_path,
            is_dir: false,
            kind,
        })
    }
}

/// Builds a Markdown media embed `![](<...>)` for an existing local image or video,
/// preferring a path relative to `note_dir` and falling back to a `file://` URL.
pub fn markdown_media_embed(path: &Path, note_dir: Option<&Path>) -> Option<String> {
    let kind = classify_file_kind(path);
    if !path.is_file() || !matches!(kind, EntryKind::Image | EntryKind::Video) {
        return None;
    }

    let url = path_to_file_url(path)?;
    let relative = note_dir.and_then(|directory| {
        directory
            .ancestors()
            .enumerate()
            .find_map(|(levels, ancestor)| {
                let base = path_to_file_url(ancestor)?;
                let relative = url
                    .strip_prefix(base.trim_end_matches('/'))?
                    .strip_prefix('/')?;
                let prefix = if levels == 0 {
                    "./".to_owned()
                } else {
                    "../".repeat(levels)
                };
                Some(format!("{prefix}{relative}"))
            })
    });
    // Encode ampersands so Markdown cannot interpret a filename as an HTML entity.
    let destination = relative.unwrap_or(url).replace('&', "%26");
    Some(format!("![](<{destination}>)"))
}

/// Converts a local filesystem path into a percent-encoded `file://` URL string.
pub fn path_to_file_url(path: &Path) -> Option<String> {
    let raw = path.to_str()?;
    let normalized = raw.replace('\\', "/");
    let mut out = String::with_capacity(normalized.len() + 16);
    out.push_str("file://");
    if !normalized.starts_with('/') {
        out.push('/');
    }
    for byte in normalized.as_bytes() {
        let keep = byte.is_ascii_alphanumeric()
            || matches!(
                byte,
                b'/' | b'-' | b'.' | b'_' | b'~' | b':' | b'!' | b'$' | b'&' | b'\'' | b'('
                    | b')' | b'*' | b'+' | b',' | b';' | b'=' | b'@'
            );
        if keep {
            out.push(*byte as char);
        } else {
            use std::fmt::Write as _;
            let _ = write!(&mut out, "%{byte:02X}");
        }
    }
    Some(out)
}

/// Resolve a Markdown or wiki media reference to an existing local regular file.
///
/// - Standard Markdown relative destinations resolve against `note_dir`, falling back to `workspace_dir`.
/// - Wiki names resolve against `workspace_dir`, falling back to `note_dir` when no workspace is open.
/// - Absolute local paths and `file:` URLs are supported for both syntaxes.
/// - URL path escapes are decoded at most once while keeping literal filename characters intact.
pub fn resolve_local_media_path(
    reference: &str,
    is_wiki: bool,
    note_dir: Option<&Path>,
    workspace_dir: Option<&Path>,
) -> Option<PathBuf> {
    let trimmed = reference.trim();
    if trimmed.is_empty() {
        return None;
    }

    if let Some(scheme) = url_scheme(trimmed) {
        if scheme.eq_ignore_ascii_case("file") {
            let path = parse_file_url(trimmed)?;
            return is_regular_file(&path).then_some(path);
        }
        return None;
    }

    let base_dir = if is_wiki {
        workspace_dir.or(note_dir)
    } else {
        note_dir
    };

    if is_wiki {
        let candidate = resolve_candidate(trimmed, base_dir)?;
        return is_regular_file(&candidate).then_some(candidate);
    }

    let decoded = percent_decode_once(trimmed);
    let try_markdown_in = |dir: Option<&Path>| -> Option<PathBuf> {
        if let Some(candidate) = resolve_candidate(&decoded, dir) {
            if is_regular_file(&candidate) {
                return Some(candidate);
            }
        }
        if decoded != trimmed {
            if let Some(candidate) = resolve_candidate(trimmed, dir) {
                if is_regular_file(&candidate) {
                    return Some(candidate);
                }
            }
        }
        None
    };

    if let Some(found) = try_markdown_in(base_dir) {
        return Some(found);
    }
    if let Some(ws) = workspace_dir {
        if base_dir != Some(ws) {
            if let Some(found) = try_markdown_in(Some(ws)) {
                return Some(found);
            }
        }
    }
    None
}

/// Resolve a Markdown/wiki attachment reference to an existing local file, a remote HTTP(S) URL,
/// or a missing local reference with a stable deduplication key.
pub fn resolve_attachment_reference(
    reference: &str,
    is_wiki: bool,
    note_dir: Option<&Path>,
    workspace_dir: Option<&Path>,
) -> AttachmentResolution {
    let trimmed = reference.trim();
    if let Some(scheme) = url_scheme(trimmed) {
        if scheme.eq_ignore_ascii_case("http") || scheme.eq_ignore_ascii_case("https") {
            return AttachmentResolution::Remote(trimmed.to_string());
        }
        if scheme.eq_ignore_ascii_case("file") {
            let without_qf = trimmed
                .find(['?', '#'])
                .map_or(trimmed, |idx| &trimmed[..idx]);
            if let Some(path) = parse_file_url(trimmed).or_else(|| parse_file_url(without_qf)) {
                if is_regular_file(&path) {
                    return AttachmentResolution::LocalExisting(path);
                }
                let normalized = normalize_lexical_path(&path);
                let key = normalized.to_string_lossy().into_owned();
                return AttachmentResolution::LocalMissing {
                    candidate: Some(normalized),
                    normalized_key: key,
                };
            }
            return AttachmentResolution::LocalMissing {
                candidate: None,
                normalized_key: trimmed.to_string(),
            };
        }
    }

    if let Some(existing) = resolve_local_media_path(trimmed, is_wiki, note_dir, workspace_dir) {
        return AttachmentResolution::LocalExisting(existing);
    }

    let stripped = if is_wiki {
        trimmed
    } else {
        trimmed
            .find(['?', '#'])
            .map_or(trimmed, |idx| &trimmed[..idx])
    };
    if stripped != trimmed {
        if let Some(existing) = resolve_local_media_path(stripped, false, note_dir, workspace_dir) {
            return AttachmentResolution::LocalExisting(existing);
        }
    }

    let base_dir = if is_wiki {
        workspace_dir.or(note_dir)
    } else {
        note_dir
    };
    let decoded = if is_wiki {
        stripped.to_string()
    } else {
        percent_decode_once(stripped)
    };
    if let Some(candidate) = resolve_candidate(&decoded, base_dir) {
        let normalized = normalize_lexical_path(&candidate);
        let key = normalized.to_string_lossy().into_owned();
        AttachmentResolution::LocalMissing {
            candidate: Some(normalized),
            normalized_key: key,
        }
    } else {
        let normalized = normalize_lexical_path(Path::new(&decoded));
        let key = format!(
            "{}:{}",
            if is_wiki { "wiki" } else { "md" },
            normalized.to_string_lossy()
        );
        AttachmentResolution::LocalMissing {
            candidate: None,
            normalized_key: key,
        }
    }
}

/// Lexically normalizes `.` and `..` components without touching the filesystem.
pub fn normalize_lexical_path(path: &Path) -> PathBuf {
    let mut normalized = PathBuf::new();
    for component in path.components() {
        match component {
            Component::CurDir => {}
            Component::ParentDir => {
                if !normalized.pop() {
                    normalized.push("..");
                }
            }
            other => normalized.push(other.as_os_str()),
        }
    }
    normalized
}

/// Format a byte count into a compact, human-readable file size string.
pub fn format_file_size(bytes: u64) -> String {
    const KB: f64 = 1024.0;
    const MB: f64 = KB * 1024.0;
    const GB: f64 = MB * 1024.0;

    if bytes < 1024 {
        format!("{bytes} B")
    } else if (bytes as f64) < MB {
        let val = bytes as f64 / KB;
        if val >= 100.0 {
            format!("{val:.0} KB")
        } else {
            format!("{val:.1} KB")
        }
    } else if (bytes as f64) < GB {
        let val = bytes as f64 / MB;
        if val >= 100.0 {
            format!("{val:.0} MB")
        } else {
            format!("{val:.1} MB")
        }
    } else {
        let val = bytes as f64 / GB;
        format!("{val:.2} GB")
    }
}

/// Return a URL scheme if `value` begins with `<scheme>:` (length >= 2 so Windows drive
/// letters like `C:\foo` are not mistaken for URL schemes).
pub fn url_scheme(value: &str) -> Option<&str> {
    let colon = value.find(':')?;
    if colon < 2 {
        return None;
    }
    let scheme = &value[..colon];
    let mut bytes = scheme.bytes();
    if !bytes.next()?.is_ascii_alphabetic() {
        return None;
    }
    if bytes.all(|b| b.is_ascii_alphanumeric() || matches!(b, b'+' | b'-' | b'.')) {
        Some(scheme)
    } else {
        None
    }
}

/// Parses a `file:` URL into a local [`PathBuf`], decoding percent-escapes once.
pub fn parse_file_url(url: &str) -> Option<PathBuf> {
    let rest = url.get(5..)?; // after `file:`
    let raw_path = if let Some(after_slashes) = rest.strip_prefix("//") {
        let slash = after_slashes.find('/')?;
        let authority = &after_slashes[..slash];
        if !authority.is_empty() && !authority.eq_ignore_ascii_case("localhost") {
            return None;
        }
        &after_slashes[slash..]
    } else if rest.starts_with('/') {
        rest
    } else {
        return None;
    };

    let mut decoded = percent_decode_once(raw_path);
    if cfg!(windows) {
        let bytes = decoded.as_bytes();
        if bytes.len() >= 3
            && bytes[0] == b'/'
            && bytes[1].is_ascii_alphabetic()
            && bytes[2] == b':'
        {
            decoded.remove(0);
        }
    }
    if decoded.is_empty() {
        return None;
    }
    Some(PathBuf::from(decoded))
}

/// Decodes `%XX` URL percent-escapes at most once, falling back to `input` if invalid UTF-8.
pub fn percent_decode_once(input: &str) -> String {
    let bytes = input.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'%' && i + 2 < bytes.len() {
            if let (Some(hi), Some(lo)) = (hex_value(bytes[i + 1]), hex_value(bytes[i + 2])) {
                out.push((hi << 4) | lo);
                i += 3;
                continue;
            }
        }
        out.push(bytes[i]);
        i += 1;
    }
    String::from_utf8(out).unwrap_or_else(|_| input.to_string())
}

fn hex_value(byte: u8) -> Option<u8> {
    match byte {
        b'0'..=b'9' => Some(byte - b'0'),
        b'a'..=b'f' => Some(byte - b'a' + 10),
        b'A'..=b'F' => Some(byte - b'A' + 10),
        _ => None,
    }
}

fn resolve_candidate(raw_path: &str, base_dir: Option<&Path>) -> Option<PathBuf> {
    let path = Path::new(raw_path);
    if path.is_absolute() {
        Some(path.to_path_buf())
    } else {
        base_dir.map(|base| base.join(path))
    }
}

fn is_regular_file(path: &Path) -> bool {
    fs::metadata(path).is_ok_and(|meta| meta.is_file())
}

fn strip_copy_suffix(base: &str) -> &str {
    if let Some(prefix) = base.strip_suffix(" Copy") {
        return prefix;
    }
    if let Some(pos) = base.rfind(" Copy ") {
        let digits = &base[pos + " Copy ".len()..];
        if !digits.is_empty() && digits.bytes().all(|b| b.is_ascii_digit()) {
            return &base[..pos];
        }
    }
    base
}

fn normalize_existing_path(path: &Path) -> PathBuf {
    if let Ok(meta) = fs::symlink_metadata(path) {
        if meta.file_type().is_symlink() {
            if let (Some(parent), Some(name)) = (path.parent(), path.file_name()) {
                if let Ok(canon_parent) = fs::canonicalize(parent) {
                    return canon_parent.join(name);
                }
            }
            return path.to_path_buf();
        }
    }
    fs::canonicalize(path).unwrap_or_else(|_| path.to_path_buf())
}

fn target_name_key(name: &str) -> String {
    if cfg!(any(target_os = "macos", target_os = "windows")) {
        name.to_lowercase()
    } else {
        name.to_string()
    }
}

fn copy_dir_recursive(src: &Path, dst: &Path) -> std::io::Result<()> {
    fs::create_dir(dst)?;
    for entry in fs::read_dir(src)? {
        let entry = entry?;
        let file_type = entry.file_type()?;
        let src_path = entry.path();
        let dst_path = dst.join(entry.file_name());
        if file_type.is_dir() {
            copy_dir_recursive(&src_path, &dst_path)?;
        } else if file_type.is_file() {
            fs::copy(&src_path, &dst_path)?;
        } else if file_type.is_symlink() {
            if let Ok(meta) = fs::metadata(&src_path) {
                if meta.is_file() {
                    fs::copy(&src_path, &dst_path)?;
                }
            }
        }
    }
    Ok(())
}

/// Where a document mentions an attachment. Notes use the text range and canvases the card.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct AttachmentOccurrenceEntry {
    pub start: i32,
    pub end: i32,
    pub line: i32,
    pub raw_markdown: String,
    pub reference: String,
    pub card_id: String,
}

/// Deduplicated attachment group across a Markdown document or canvas board.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct GroupedAttachment {
    pub id: String,
    pub file_name: String,
    pub display_path: String,
    pub reference: String,
    pub markdown_syntax: String,
    pub file_url: String,
    pub local_path: String,
    pub freshness_key: String,
    pub format: String,
    pub size_bytes: i64,
    pub size_text: String,
    pub kind: String,
    pub category: String,
    pub is_image: bool,
    pub is_video: bool,
    pub is_remote: bool,
    pub is_missing: bool,
    pub can_preview: bool,
    pub host: String,
    pub alt: String,
    pub occurrences: Vec<AttachmentOccurrenceEntry>,
}

/// Collects attachments in the order they are added, merging repeated mentions of a file.
pub struct AttachmentGroups<'a> {
    note_dir: Option<&'a Path>,
    workspace_dir: Option<&'a Path>,
    groups: Vec<GroupedAttachment>,
    index_by_id: HashMap<String, usize>,
}

fn is_document_extension(extension: &str) -> bool {
    matches!(
        extension.to_ascii_lowercase().as_str(),
        "pdf"
            | "md"
            | "markdown"
            | "txt"
            | "doc"
            | "docx"
            | "xls"
            | "xlsx"
            | "ppt"
            | "pptx"
            | "odt"
            | "ods"
            | "odp"
            | "rtf"
            | "csv"
            | "epub"
            | "pages"
            | "numbers"
            | "key"
            | "html"
            | "htm"
            | "json"
            | "xml"
            | "yaml"
            | "yml"
            | "toml"
    )
}

pub fn classify_attachment(
    file_name: &str,
    syntax: AttachmentSyntax,
) -> (&'static str, &'static str, bool, bool, String) {
    let lower_name = file_name.to_ascii_lowercase();
    if lower_name.ends_with(".canvas.json") {
        return ("document", "document", false, false, "CANVAS".to_string());
    }

    let ext = Path::new(file_name)
        .extension()
        .and_then(|e| e.to_str())
        .unwrap_or("");
    let format = if ext.is_empty() || ext.len() > 10 {
        String::new()
    } else {
        ext.to_ascii_uppercase()
    };

    if is_image_extension(ext) || ext.eq_ignore_ascii_case("svg") {
        ("image", "image", true, false, format)
    } else if is_video_extension(ext) {
        ("video", "document", false, true, format)
    } else if is_audio_extension(ext) {
        ("audio", "document", false, false, format)
    } else if is_document_extension(ext) {
        ("document", "document", false, false, format)
    } else if syntax == AttachmentSyntax::MarkdownImage {
        ("image", "image", true, false, format)
    } else {
        ("file", "document", false, false, format)
    }
}

pub fn extract_remote_url_parts(url: &str) -> (String, String) {
    let without_qf = url.find(['?', '#']).map_or(url, |idx| &url[..idx]);
    let after_scheme = without_qf
        .find("://")
        .map_or(without_qf, |idx| &without_qf[idx + 3..]);
    let (host_port, path_part) = match after_scheme.find('/') {
        Some(slash) => (&after_scheme[..slash], &after_scheme[slash + 1..]),
        None => (after_scheme, ""),
    };
    let host = host_port
        .rsplit('@')
        .next()
        .unwrap_or(host_port)
        .split(':')
        .next()
        .unwrap_or(host_port)
        .to_string();
    let file_name = path_part
        .rsplit('/')
        .next()
        .unwrap_or("")
        .to_string();
    (host, file_name)
}

fn relative_display_path(
    path: &Path,
    note_dir: Option<&Path>,
    workspace_dir: Option<&Path>,
    fallback: &str,
) -> String {
    let canonical = fs::canonicalize(path).ok();
    for base in [note_dir, workspace_dir].into_iter().flatten() {
        if let Ok(rel) = path.strip_prefix(base) {
            let s = rel.to_string_lossy();
            if !s.is_empty() {
                return s.into_owned();
            }
        }
        if let (Some(canon_path), Ok(canon_base)) = (&canonical, fs::canonicalize(base)) {
            if let Ok(rel) = canon_path.strip_prefix(&canon_base) {
                let s = rel.to_string_lossy();
                if !s.is_empty() {
                    return s.into_owned();
                }
            }
        }
    }
    fallback.to_string()
}

impl<'a> AttachmentGroups<'a> {
    pub fn new(note_dir: Option<&'a Path>, workspace_dir: Option<&'a Path>) -> Self {
        Self {
            note_dir,
            workspace_dir,
            groups: Vec::new(),
            index_by_id: HashMap::new(),
        }
    }

    pub fn into_groups(self) -> Vec<GroupedAttachment> {
        self.groups
    }

    /// Add every attachment in `source`. `card_id` names the canvas card that holds the text.
    pub fn add_markdown(&mut self, source: &str, card_id: &str) {
        let mut cursor_byte = 0usize;
        let mut cursor_utf16 = 0i32;
        let mut cursor_line = 1i32;

        for occ in document_attachments(source) {
            if occ.source.start >= cursor_byte && occ.source.start <= source.len() {
                let slice = &source[cursor_byte..occ.source.start];
                cursor_utf16 += slice.encode_utf16().count() as i32;
                cursor_line += slice.bytes().filter(|&b| b == b'\n').count() as i32;
                cursor_byte = occ.source.start;
            }
            let utf16_start = if occ.source.start == cursor_byte {
                cursor_utf16
            } else {
                source[..occ.source.start].encode_utf16().count() as i32
            };
            let utf16_len = source[occ.source.clone()].encode_utf16().count() as i32;
            let utf16_end = utf16_start + utf16_len;
            let line = cursor_line;
            let resolution = resolve_attachment_reference(
                &occ.reference,
                occ.syntax == AttachmentSyntax::WikiEmbed,
                self.note_dir,
                self.workspace_dir,
            );
            self.add(
                resolution,
                occ.syntax,
                occ.label,
                AttachmentOccurrenceEntry {
                    start: utf16_start,
                    end: utf16_end,
                    line,
                    raw_markdown: source[occ.source].to_string(),
                    reference: occ.reference,
                    card_id: card_id.to_string(),
                },
            );
        }
    }

    pub fn add(
        &mut self,
        resolution: AttachmentResolution,
        syntax: AttachmentSyntax,
        label: String,
        occurrence: AttachmentOccurrenceEntry,
    ) {
        let group_id = match &resolution {
            AttachmentResolution::LocalExisting(path) => {
                let canonical = fs::canonicalize(path).unwrap_or_else(|_| path.to_path_buf());
                format!("local:{}", canonical.to_string_lossy())
            }
            AttachmentResolution::Remote(url) => format!("remote:{url}"),
            AttachmentResolution::LocalMissing { normalized_key, .. } => {
                format!("missing:{normalized_key}")
            }
        };

        if let Some(&existing_idx) = self.index_by_id.get(&group_id) {
            let group = &mut self.groups[existing_idx];
            if group.alt.is_empty() && !label.is_empty() {
                group.alt = label;
            }
            group.occurrences.push(occurrence);
            return;
        }

        let (
            file_name,
            display_path,
            file_url,
            local_path,
            freshness_key,
            size_bytes,
            size_text,
            is_remote,
            is_missing,
            host,
        ) = match resolution {
            AttachmentResolution::LocalExisting(path) => {
                let name = path
                    .file_name()
                    .map(|n| n.to_string_lossy().into_owned())
                    .filter(|s| !s.is_empty())
                    .unwrap_or_else(|| occurrence.reference.clone());
                let disp = relative_display_path(
                    &path,
                    self.note_dir,
                    self.workspace_dir,
                    &occurrence.reference,
                );
                let url = path_to_file_url(&path).unwrap_or_default();
                let abs = path.to_string_lossy().into_owned();
                let freshness = file_freshness_key(&path).unwrap_or_default();
                let (sz_bytes, sz_text) = match file_size_and_modified_ns(&path) {
                    Some((size, _)) => (size as i64, format_file_size(size)),
                    None => (-1, String::new()),
                };
                (
                    name, disp, url, abs, freshness, sz_bytes, sz_text, false, false,
                    String::new(),
                )
            }
            AttachmentResolution::Remote(url) => {
                let (host, url_file_name) = extract_remote_url_parts(&url);
                let name = if !url_file_name.is_empty() {
                    url_file_name
                } else if !label.is_empty() {
                    label.clone()
                } else if !host.is_empty() {
                    host.clone()
                } else {
                    url.clone()
                };
                let disp = if !host.is_empty() {
                    host.clone()
                } else {
                    url.clone()
                };
                (
                    name,
                    disp,
                    url,
                    String::new(),
                    String::new(),
                    -1,
                    String::new(),
                    true,
                    false,
                    host,
                )
            }
            AttachmentResolution::LocalMissing { candidate, .. } => {
                let stripped = occurrence
                    .reference
                    .find(['?', '#'])
                    .map_or(occurrence.reference.as_str(), |idx| {
                        &occurrence.reference[..idx]
                    });
                let name = candidate
                    .as_deref()
                    .and_then(|p| p.file_name())
                    .map(|n| n.to_string_lossy().into_owned())
                    .filter(|s| !s.is_empty())
                    .or_else(|| {
                        Path::new(stripped)
                            .file_name()
                            .map(|n| n.to_string_lossy().into_owned())
                            .filter(|s| !s.is_empty())
                    })
                    .unwrap_or_else(|| occurrence.reference.clone());
                (
                    name,
                    occurrence.reference.clone(),
                    String::new(),
                    String::new(),
                    String::new(),
                    -1,
                    String::new(),
                    false,
                    true,
                    String::new(),
                )
            }
        };

        let (kind, category, is_image, is_video, format) =
            classify_attachment(&file_name, syntax);
        let can_preview = (is_image || is_video) && !is_missing && !file_url.is_empty();

        let idx = self.groups.len();
        self.index_by_id.insert(group_id.clone(), idx);
        self.groups.push(GroupedAttachment {
            id: group_id,
            file_name,
            display_path,
            reference: occurrence.reference.clone(),
            markdown_syntax: occurrence.raw_markdown.clone(),
            file_url,
            local_path,
            freshness_key,
            format,
            size_bytes,
            size_text,
            kind: kind.to_string(),
            category: category.to_string(),
            is_image,
            is_video,
            is_remote,
            is_missing,
            can_preview,
            host,
            alt: label,
            occurrences: vec![occurrence],
        });
    }
}

/// Collects and groups all attachments referenced inside a Markdown document.
pub fn collect_document_attachments(
    source: &str,
    note_dir: Option<&Path>,
    workspace_dir: Option<&Path>,
) -> Vec<GroupedAttachment> {
    let mut attachments = AttachmentGroups::new(note_dir, workspace_dir);
    attachments.add_markdown(source, "");
    attachments.into_groups()
}

/// Find each saved document once, using the same resolved references as the
/// attachments panel. Report incomplete scans separately from an empty result.
pub fn media_usages(root: &Path, media: &Path) -> std::io::Result<(Vec<DirectoryEntry>, bool)> {
    let target = fs::canonicalize(media)?;
    let mut matches = Vec::new();
    let mut incomplete = false;
    let mut folders = vec![root.to_path_buf()];
    while let Some(folder) = folders.pop() {
        let entries = match directory_entries(&folder) {
            Ok(entries) => entries,
            Err(error) if folder == root => return Err(error),
            Err(_) => {
                incomplete = true;
                continue;
            }
        };
        for entry in entries {
            if !matches!(
                entry.kind,
                EntryKind::Folder | EntryKind::Markdown | EntryKind::Canvas
            ) || entry.path.is_symlink()
            {
                continue;
            }
            if crate::storage::path_is_dataless(&entry.path) {
                incomplete = true;
                continue;
            }
            let attachments = match entry.kind {
                EntryKind::Folder => {
                    folders.push(entry.path);
                    continue;
                }
                EntryKind::Markdown => {
                    let Ok(source) = fs::read_to_string(&entry.path) else {
                        incomplete = true;
                        continue;
                    };
                    collect_document_attachments(&source, entry.path.parent(), Some(root))
                }
                EntryKind::Canvas => {
                    let mut canvas = crate::canvas_store::CanvasStore::new();
                    if canvas.load(entry.path.clone(), Some(root)).is_err() {
                        incomplete = true;
                        continue;
                    }
                    canvas.collect_attachments(Some(root))
                }
                _ => continue,
            };
            if attachments.iter().any(|item| {
                !item.local_path.is_empty() && same_path(Path::new(&item.local_path), &target)
            }) {
                matches.push(entry);
            }
        }
    }
    matches.sort_by_cached_key(|entry| (entry.name.to_lowercase(), entry.path.clone()));
    Ok((matches, incomplete))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::storage::file_freshness_key;
    use std::time::{SystemTime, UNIX_EPOCH};

    fn unique_dir(prefix: &str) -> PathBuf {
        let stamp = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let dir = std::env::temp_dir().join(format!("{prefix}_{stamp}_{}", uuid::Uuid::new_v4().simple()));
        fs::create_dir_all(&dir).unwrap();
        dir
    }

    #[test]
    fn media_usages_resolve_files_and_report_partial_results() {
        use crate::canvas::{CanvasDocument, NewCard, Position};

        let root = unique_dir("media_usages");
        let nested = root.join("Notes");
        fs::create_dir(&nested).unwrap();
        let image = root.join("My photo.png");
        let video = root.join("Clip.mp4");
        fs::write(&image, []).unwrap();
        fs::write(&video, []).unwrap();
        fs::write(nested.join("My photo.png"), []).unwrap();
        fs::write(
            nested.join("Match.md"),
            "![photo](../My%20photo.png) [again](<../My photo.png>)",
        )
        .unwrap();
        fs::write(nested.join("Other.md"), "![](My%20photo.png)").unwrap();
        fs::write(root.join(".Hidden.md"), "![](My%20photo.png)").unwrap();
        let (found, incomplete) = media_usages(&root, &image).unwrap();
        assert!(!incomplete);
        assert_eq!(found.len(), 1);
        assert_eq!(found[0].name, "Match.md");
        assert!(media_usages(&root, &video).unwrap().0.is_empty());

        let mut board = CanvasDocument::default();
        board
            .add(
                Position { x: 0.0, y: 0.0 },
                NewCard::File {
                    kind: "video",
                    relative_path: "Clip.mp4",
                },
            )
            .unwrap();
        fs::write(nested.join("Board.canvas.json"), board.encode().unwrap()).unwrap();
        fs::write(root.join("Broken.canvas.json"), "invalid").unwrap();
        let (found, incomplete) = media_usages(&root, &video).unwrap();
        assert!(incomplete);
        assert_eq!(found.len(), 1);
        assert_eq!(found[0].name, "Board.canvas.json");
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn decodes_percent_escapes_once_and_keeps_literal_characters() {
        assert_eq!(percent_decode_once("My%20%23100%25.png"), "My #100%.png");
        assert_eq!(percent_decode_once("file%2520name.png"), "file%20name.png");
        assert_eq!(percent_decode_once("100% ok #1.png"), "100% ok #1.png");
    }

    #[test]
    fn dropped_media_embed_resolves_escaped_filenames() {
        let root = unique_dir("notes_core_media_embed");
        let note_dir = root.join("notes");
        fs::create_dir_all(&note_dir).unwrap();
        let asset = root.join("My #100% &copy; (🎬).mp4");
        fs::write(&asset, b"video").unwrap();

        for directory in [Some(note_dir.as_path()), None] {
            let embed = markdown_media_embed(&asset, directory).unwrap();
            if directory.is_some() {
                assert!(embed.starts_with("![](<../"));
            }
            let spans = crate::document_spans(&embed);
            assert_eq!(spans.media.len(), 1);
            let resolved =
                resolve_local_media_path(&spans.media[0].reference, false, directory, None)
                    .unwrap();
            assert!(same_path(&resolved, &asset));
        }

        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn resolves_markdown_and_wiki_local_media_paths() {
        let root = unique_dir("notes_core_media_resolve");
        let note_dir = root.join("notes");
        let workspace_dir = root.join("workspace");
        fs::create_dir_all(note_dir.join("sub")).unwrap();
        fs::create_dir_all(&workspace_dir).unwrap();

        let md_file = note_dir.join("sub").join("My #100% photo.png");
        let literal_pct = note_dir.join("file%20name.png");
        let ws_file = workspace_dir.join("shot.png");
        let note_only_wiki = note_dir.join("local-only.png");
        fs::write(&md_file, b"png").unwrap();
        fs::write(&literal_pct, b"png").unwrap();
        fs::write(&ws_file, b"png").unwrap();
        fs::write(&note_only_wiki, b"png").unwrap();

        assert_eq!(
            resolve_local_media_path(
                "sub/My%20%23100%25%20photo.png",
                false,
                Some(&note_dir),
                Some(&workspace_dir)
            ),
            Some(md_file.clone())
        );
        assert_eq!(
            resolve_local_media_path(
                "sub/My #100% photo.png",
                false,
                Some(&note_dir),
                Some(&workspace_dir)
            ),
            Some(md_file.clone())
        );
        assert_eq!(
            resolve_local_media_path("file%2520name.png", false, Some(&note_dir), None),
            Some(literal_pct.clone())
        );
        assert_eq!(
            resolve_local_media_path("shot.png", false, Some(&note_dir), Some(&workspace_dir)),
            Some(ws_file.clone())
        );
        assert_eq!(
            resolve_local_media_path("shot.png", true, Some(&note_dir), Some(&workspace_dir)),
            Some(ws_file.clone())
        );
        assert_eq!(
            resolve_local_media_path("local-only.png", true, Some(&note_dir), None),
            Some(note_only_wiki.clone())
        );
        assert_eq!(
            resolve_local_media_path(ws_file.to_str().unwrap(), false, None, None),
            Some(ws_file.clone())
        );
        let file_url = path_to_file_url(&md_file).unwrap();
        assert_eq!(
            resolve_local_media_path(&file_url, true, None, None),
            Some(md_file.clone())
        );
        assert_eq!(
            resolve_local_media_path("https://example.com/a.png", false, Some(&note_dir), None),
            None
        );
        assert_eq!(
            resolve_local_media_path("missing.png", false, Some(&note_dir), Some(&workspace_dir)),
            None
        );
        assert_eq!(
            resolve_local_media_path("sub", false, Some(&note_dir), None),
            None
        );
        assert!(file_freshness_key(&md_file).is_some());

        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn lists_subfolders_and_all_files_sorted_folders_first_skipping_dotfiles() {
        let root = unique_dir("notes_core_dir_listing");
        let sub_zebra = root.join("Zebra");
        let sub_assets = root.join("assets");
        let sub_nested = sub_assets.join("My #100% Sub");
        let hidden_dir = root.join(".git");
        fs::create_dir_all(&sub_zebra).unwrap();
        fs::create_dir_all(&sub_nested).unwrap();
        fs::create_dir_all(&hidden_dir).unwrap();

        fs::write(root.join("README.md"), b"# Hello").unwrap();
        fs::write(root.join("notes.markdown"), b"# Notes").unwrap();
        fs::write(root.join("photo.PNG"), b"png").unwrap();
        fs::write(root.join("data.json"), b"{}").unwrap();
        fs::write(root.join("LICENSE"), b"MIT").unwrap();
        fs::write(root.join(".DS_Store"), b"hidden").unwrap();
        fs::write(sub_nested.join("child.txt"), b"nested").unwrap();

        #[cfg(unix)]
        let _ = std::os::unix::fs::symlink(root.join("does-not-exist"), root.join("broken-link"));

        let entries = directory_entries(&root).unwrap();
        let summary: Vec<(&str, bool, EntryKind)> = entries
            .iter()
            .map(|entry| (entry.name.as_str(), entry.is_dir, entry.kind))
            .collect();
        assert_eq!(
            summary,
            vec![
                ("assets", true, EntryKind::Folder),
                ("Zebra", true, EntryKind::Folder),
                ("data.json", false, EntryKind::File),
                ("LICENSE", false, EntryKind::File),
                ("notes.markdown", false, EntryKind::Markdown),
                ("photo.PNG", false, EntryKind::Image),
                ("README.md", false, EntryKind::Markdown),
            ]
        );

        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn finds_ancestor_folders_inside_workspace() {
        let root = unique_dir("notes_core_ancestors");
        let workspace = root.join("workspace");
        let deep = workspace.join("projects").join("2026");
        let outside = root.join("other");
        fs::create_dir_all(&deep).unwrap();
        fs::create_dir_all(&outside).unwrap();

        let top_file = workspace.join("index.md");
        let nested_file = deep.join("plan.txt");
        let outside_file = outside.join("elsewhere.md");
        fs::write(&top_file, b"").unwrap();
        fs::write(&nested_file, b"").unwrap();
        fs::write(&outside_file, b"").unwrap();

        assert!(ancestor_folder_paths(&workspace, &top_file).is_empty());
        assert_eq!(
            ancestor_folder_paths(&workspace, &nested_file),
            vec![workspace.join("projects"), deep.clone()]
        );
        assert!(ancestor_folder_paths(&workspace, &outside_file).is_empty());

        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn creates_unique_markdown_canvas_and_folders() {
        let root = unique_dir("notes_core_create_items");

        let f1 = create_markdown_file_in(&root).unwrap();
        let f2 = create_markdown_file_in(&root).unwrap();
        assert_eq!(f1.name, "New File.md");
        assert_eq!(f2.name, "New File 2.md");
        assert_eq!(f1.kind, EntryKind::Markdown);
        assert!(f1.path.is_file() && f2.path.is_file());

        let c1 = create_canvas_file_in(&root).unwrap();
        assert_eq!(c1.name, "New Canvas.canvas.json");
        assert_eq!(c1.kind, EntryKind::Canvas);
        assert!(c1.path.is_file());

        let d1 = create_folder_in(&root).unwrap();
        let d2 = create_folder_in(&root).unwrap();
        assert_eq!(d1.name, "New Folder");
        assert_eq!(d2.name, "New Folder 2");
        assert!(d1.is_dir && d2.is_dir);

        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn duplicates_files_and_folders_with_copy_numbering() {
        let root = unique_dir("notes_core_duplicate");

        let note = root.join("Meeting.md");
        fs::write(&note, b"# Notes").unwrap();
        let copy1 = duplicate_local_item(&note).unwrap();
        let copy2 = duplicate_local_item(&note).unwrap();
        let copy_of_copy = duplicate_local_item(&copy1.path).unwrap();
        assert_eq!(copy1.name, "Meeting Copy.md");
        assert_eq!(copy2.name, "Meeting Copy 2.md");
        assert_eq!(copy_of_copy.name, "Meeting Copy 3.md");
        assert_eq!(fs::read(&copy1.path).unwrap(), b"# Notes");

        let folder = root.join("Projects");
        fs::create_dir_all(folder.join("Sub")).unwrap();
        fs::write(folder.join("Sub").join("todo.md"), b"- item").unwrap();
        let folder_copy = duplicate_local_item(&folder).unwrap();
        assert_eq!(folder_copy.name, "Projects Copy");
        assert!(folder_copy.is_dir);
        assert_eq!(
            fs::read(folder_copy.path.join("Sub").join("todo.md")).unwrap(),
            b"- item"
        );

        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn renames_items_validates_names_and_handles_case_changes() {
        let root = unique_dir("notes_core_rename");
        let file_a = root.join("alpha.md");
        let file_b = root.join("beta.md");
        fs::write(&file_a, b"A").unwrap();
        fs::write(&file_b, b"B").unwrap();

        assert!(rename_local_item(&file_a, "   ").is_err());
        assert!(rename_local_item(&file_a, "a/b.md").is_err());
        assert!(rename_local_item(&file_a, "..").is_err());
        assert!(rename_local_item(&file_a, "beta.md").is_err());

        let (_, _, _, unchanged) = rename_local_item(&file_a, "alpha.md").unwrap();
        assert!(unchanged);

        let (cased_path, cased_name, is_dir, unchanged) =
            rename_local_item(&file_a, "Alpha.md").unwrap();
        assert!(!is_dir);
        assert!(!unchanged);
        assert_eq!(cased_name, "Alpha.md");
        assert_eq!(fs::read(&cased_path).unwrap(), b"A");

        let (renamed_path, renamed_name, _, _) =
            rename_local_item(&cased_path, "gamma.md").unwrap();
        assert_eq!(renamed_name, "gamma.md");
        assert!(renamed_path.is_file());
        assert_eq!(fs::read(&renamed_path).unwrap(), b"A");

        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn parses_file_display_names_matching_extension_rules() {
        let md = parse_file_display_name("My Document.md");
        assert_eq!(md.base_name, "My Document");
        assert_eq!(md.full_extension, "md");
        assert_eq!(md.visible_extension, ".md");
        assert_eq!(md.display_title(), "My Document.md");

        let note = parse_file_display_name("Project Plan.note.json");
        assert_eq!(note.base_name, "Project Plan");
        assert_eq!(note.full_extension, "note.json");
        assert_eq!(note.visible_extension, ".note");
        assert_eq!(note.display_title(), "Project Plan.note");

        let note_upper = parse_file_display_name("Project Plan.NOTE.JSON");
        assert_eq!(note_upper.base_name, "Project Plan");
        assert_eq!(note_upper.full_extension, "note.json");
        assert_eq!(note_upper.visible_extension, ".note");

        let canvas = parse_file_display_name("Brainstorm.canvas.json");
        assert_eq!(canvas.base_name, "Brainstorm");
        assert_eq!(canvas.full_extension, "canvas.json");
        assert_eq!(canvas.visible_extension, ".canvas");
        assert_eq!(canvas.display_title(), "Brainstorm.canvas");

        let dotfile = parse_file_display_name(".gitignore");
        assert_eq!(dotfile.base_name, ".gitignore");
        assert_eq!(dotfile.full_extension, "");
        assert_eq!(dotfile.visible_extension, "");

        let dot_note = parse_file_display_name(".note.json");
        assert_eq!(dot_note.base_name, ".note");
        assert_eq!(dot_note.full_extension, "json");
        assert_eq!(dot_note.visible_extension, ".json");
    }

    #[test]
    fn moves_items_and_rejects_cycles_and_collisions() {
        let root = unique_dir("notes_core_move");
        let dest = root.join("Archive");
        let src_dir = root.join("Projects");
        let nested_dir = src_dir.join("2026");
        fs::create_dir_all(&dest).unwrap();
        fs::create_dir_all(&nested_dir).unwrap();

        let file_special = root.join("My #100% 📓.md");
        let nested_file = nested_dir.join("plan.md");
        fs::write(&file_special, b"# Special").unwrap();
        fs::write(&nested_file, b"# Plan").unwrap();

        // Moving folder into itself or subfolder fails.
        assert!(move_local_items(&[src_dir.clone()], &src_dir).error.is_some());
        assert!(move_local_items(&[src_dir.clone()], &nested_dir).error.is_some());

        // Deduplicates nested descendants when parent is also moved.
        let outcome = move_local_items(
            &[file_special.clone(), nested_file.clone(), src_dir.clone()],
            &dest,
        );
        assert_eq!(outcome.error, None);
        assert_eq!(outcome.moved.len(), 2);
        assert!(dest.join("My #100% 📓.md").is_file());
        assert!(dest.join("Projects").join("2026").join("plan.md").is_file());

        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn counts_visible_files_and_subfolders_skipping_hidden_and_cycles() {
        let root = unique_dir("notes_core_folder_stats");
        let fashion = root.join("Fashion Design");
        let sub_a = fashion.join("Lookbooks");
        let sub_b = sub_a.join("2026");
        let sub_c = fashion.join("Fabrics");
        let hidden_dir = fashion.join(".obsidian");

        fs::create_dir_all(&sub_b).unwrap();
        fs::create_dir_all(&sub_c).unwrap();
        fs::create_dir_all(&hidden_dir).unwrap();

        fs::write(fashion.join("intro.md"), b"intro").unwrap();
        fs::write(fashion.join("cover.png"), b"img").unwrap();
        fs::write(sub_a.join("spring.md"), b"spring").unwrap();
        fs::write(sub_b.join("runway.md"), b"runway").unwrap();
        fs::write(sub_c.join("linen.md"), b"linen").unwrap();
        fs::write(fashion.join(".DS_Store"), b"ds").unwrap();
        fs::write(hidden_dir.join("workspace.json"), b"{}").unwrap();

        #[cfg(unix)]
        {
            std::os::unix::fs::symlink(&fashion, sub_c.join("loop")).unwrap();
        }

        assert_eq!(
            count_folder_contents(&fashion).unwrap(),
            FolderStats {
                file_count: 5,
                folder_count: 3,
            }
        );

        let _ = fs::remove_dir_all(&root);
    }
}
