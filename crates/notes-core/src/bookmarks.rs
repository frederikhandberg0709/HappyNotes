//! Workspace bookmarks stored in `<workspace>/.happynotes/bookmarks.json`.
//!
//! Paths are stored relative to the workspace root (with `/` separators) so the file stays valid
//! when the workspace folder itself is moved or synced to another machine.

use std::{
    fs,
    path::{Component, Path, PathBuf},
    time::{SystemTime, UNIX_EPOCH},
};

use serde_json::{json, Value};

use crate::{
    storage::write_file_atomically,
    workspace::{classify_file_kind, parse_file_display_name, EntryKind},
};

pub const STORE_VERSION: u64 = 1;
pub const STORE_DIRECTORY: &str = ".happynotes";
pub const STORE_FILE_NAME: &str = "bookmarks.json";

/// A single bookmarked file inside a workspace.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Bookmark {
    /// Workspace-relative path using `/` separators.
    pub path: String,
    /// RFC 3339 UTC timestamp, e.g. `2026-12-05T13:45:12Z`.
    pub bookmarked_at: String,
}

/// Resolved presentation info for a bookmark in a workspace.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct BookmarkItem {
    pub path: String,
    pub absolute_path: PathBuf,
    pub name: String,
    pub base_name: String,
    pub visible_extension: String,
    pub relative_dir: String,
    pub kind: EntryKind,
    pub bookmarked_at: String,
    pub exists: bool,
}

/// Pure-Rust stateful store for a workspace's bookmarks.
#[derive(Debug, Default, Clone)]
pub struct BookmarkStore {
    root: Option<PathBuf>,
    entries: Vec<Bookmark>,
    revision: u64,
}

impl BookmarkStore {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn for_workspace(root: PathBuf) -> Self {
        let mut store = Self::new();
        store.set_workspace(Some(root));
        store
    }

    pub fn workspace_root(&self) -> Option<&Path> {
        self.root.as_deref()
    }

    pub fn revision(&self) -> u64 {
        self.revision
    }

    pub fn count(&self) -> usize {
        self.entries.len()
    }

    pub fn entries(&self) -> &[Bookmark] {
        &self.entries
    }

    /// Points the store at a workspace folder (or `None` to clear it) and loads its bookmarks.
    pub fn set_workspace(&mut self, workspace: Option<PathBuf>) {
        self.root = workspace.filter(|path| path.is_dir());
        self.reload();
    }

    /// Re-reads `bookmarks.json` from disk.
    pub fn reload(&mut self) {
        let entries = self
            .root
            .as_deref()
            .and_then(|root| load_bookmarks(&store_path(root)).ok())
            .unwrap_or_default();
        self.apply_entries(entries);
    }

    /// Re-reads `bookmarks.json` after changes made outside this store (another app, or a
    /// sync from another device). The revision moves only when the list changed, and an
    /// unreadable file (for example an iCloud placeholder) keeps the current list.
    pub fn refresh_from_disk(&mut self) -> bool {
        let Some(root) = self.root.as_deref() else {
            return false;
        };
        let Ok(entries) = load_bookmarks(&store_path(root)) else {
            return false;
        };
        if entries == self.entries {
            return false;
        }
        self.apply_entries(entries);
        true
    }

    /// Returns resolved bookmarks, most recently added first.
    pub fn items(&self) -> Vec<BookmarkItem> {
        let Some(root) = self.root.as_deref() else {
            return Vec::new();
        };
        self.entries
            .iter()
            .rev()
            .map(|bookmark| resolve_bookmark_item(root, bookmark))
            .collect()
    }

    pub fn is_bookmarked_path(&self, path: &Path) -> bool {
        let Some(root) = self.root.as_deref() else {
            return false;
        };
        relative_path(root, path)
            .is_some_and(|relative| self.entries.iter().any(|b| b.path == relative))
    }

    pub fn add_bookmark(&mut self, path: &Path) -> Result<(), String> {
        let Some(root) = self.root.clone() else {
            return Err("Open a folder to bookmark files.".into());
        };
        let Some(relative) = relative_path(&root, path) else {
            return Err("Only files inside the open folder can be bookmarked.".into());
        };
        if !root.join(&relative).is_file() {
            return Err("Only files can be bookmarked.".into());
        }
        self.mutate(&root, |entries| {
            if entries.iter().any(|b| b.path == relative) {
                return false;
            }
            entries.push(Bookmark {
                path: relative.clone(),
                bookmarked_at: utc_timestamp_now(),
            });
            true
        })
    }

    pub fn remove_bookmark(&mut self, path: &Path) -> Result<(), String> {
        let Some(root) = self.root.clone() else {
            return Ok(());
        };
        let Some(relative) = relative_path(&root, path) else {
            return Ok(());
        };
        self.mutate(&root, |entries| {
            let before = entries.len();
            entries.retain(|b| b.path != relative);
            entries.len() != before
        })
    }

    pub fn relocate(&mut self, old_path: &Path, new_path: Option<&Path>, is_dir: bool) {
        let Some(root) = self.root.clone() else {
            return;
        };
        let old_relative = relative_path(&root, old_path);
        let new_relative = new_path.and_then(|p| relative_path(&root, p));
        let result = self.mutate(&root, |entries| {
            let Some(old) = old_relative.as_deref() else {
                return false;
            };
            let mut changed = false;
            match new_relative.as_deref() {
                Some(new) => {
                    for bookmark in entries.iter_mut() {
                        if let Some(next) = relocated_path(&bookmark.path, old, new, is_dir) {
                            bookmark.path = next;
                            changed = true;
                        }
                    }
                    changed |= dedupe(entries);
                }
                None => {
                    let before = entries.len();
                    entries.retain(|b| !path_is_affected(&b.path, old, is_dir));
                    changed = entries.len() != before;
                }
            }
            changed
        });
        if result.is_err() {
            self.reload();
        }
    }

    pub fn remove_trashed(&mut self, path: &Path, is_dir: bool) {
        let Some(root) = self.root.clone() else {
            return;
        };
        let Some(relative) = relative_path(&root, path) else {
            return;
        };
        let result = self.mutate(&root, |entries| {
            let before = entries.len();
            entries.retain(|b| !path_is_affected(&b.path, &relative, is_dir));
            entries.len() != before
        });
        if result.is_err() {
            self.reload();
        }
    }

    fn mutate(
        &mut self,
        root: &Path,
        change: impl FnOnce(&mut Vec<Bookmark>) -> bool,
    ) -> Result<(), String> {
        let path = store_path(root);
        let mut entries = load_bookmarks(&path)?;
        if change(&mut entries) {
            save_bookmarks(root, &entries)?;
        }
        self.apply_entries(entries);
        Ok(())
    }

    fn apply_entries(&mut self, entries: Vec<Bookmark>) {
        self.entries = entries;
        self.revision = self.revision.wrapping_add(1);
    }
}

pub fn store_path(root: &Path) -> PathBuf {
    root.join(STORE_DIRECTORY).join(STORE_FILE_NAME)
}

/// Missing file → empty list. Unreadable or malformed file → error, so a later write never
/// silently replaces bookmarks the user may still be able to recover.
pub fn load_bookmarks(path: &Path) -> Result<Vec<Bookmark>, String> {
    let raw = match fs::read_to_string(path) {
        Ok(raw) => raw,
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => return Ok(Vec::new()),
        Err(error) => return Err(format!("Could not read bookmarks: {error}")),
    };
    if raw.trim().is_empty() {
        return Ok(Vec::new());
    }
    parse_bookmarks(&raw).ok_or_else(|| {
        format!(
            "{STORE_DIRECTORY}/{STORE_FILE_NAME} is not valid bookmark data. Fix or delete it to keep bookmarking."
        )
    })
}

pub fn parse_bookmarks(raw: &str) -> Option<Vec<Bookmark>> {
    let value: Value = serde_json::from_str(raw).ok()?;
    let items = value.get("bookmarks")?.as_array()?;
    let mut entries: Vec<Bookmark> = items
        .iter()
        .filter_map(|item| {
            let path = normalize_relative(item.get("path")?.as_str()?)?;
            let bookmarked_at = item
                .get("bookmarkedAt")
                .and_then(Value::as_str)
                .unwrap_or_default()
                .to_owned();
            Some(Bookmark {
                path,
                bookmarked_at,
            })
        })
        .collect();
    dedupe(&mut entries);
    Some(entries)
}

pub fn serialize_bookmarks(entries: &[Bookmark]) -> String {
    let items: Vec<Value> = entries
        .iter()
        .map(|b| json!({ "path": b.path, "bookmarkedAt": b.bookmarked_at }))
        .collect();
    let mut out = serde_json::to_string_pretty(&json!({
        "version": STORE_VERSION,
        "bookmarks": items,
    }))
    .unwrap_or_default();
    out.push('\n');
    out
}

pub fn save_bookmarks(root: &Path, entries: &[Bookmark]) -> Result<(), String> {
    let directory = root.join(STORE_DIRECTORY);
    match fs::create_dir(&directory) {
        Ok(()) => {}
        Err(error) if error.kind() == std::io::ErrorKind::AlreadyExists => {}
        Err(error) => return Err(format!("Could not create {STORE_DIRECTORY}: {error}")),
    }
    if !fs::symlink_metadata(&directory).is_ok_and(|meta| meta.is_dir()) {
        return Err(format!("{STORE_DIRECTORY} in the open folder is not a folder."));
    }
    write_file_atomically(
        &directory.join(STORE_FILE_NAME),
        serialize_bookmarks(entries).as_bytes(),
    )
    .map_err(|error| format!("Could not save bookmarks: {error}"))
}

pub fn dedupe(entries: &mut Vec<Bookmark>) -> bool {
    let before = entries.len();
    let mut seen = std::collections::HashSet::new();
    entries.retain(|b| seen.insert(b.path.clone()));
    entries.len() != before
}

pub fn path_is_affected(path: &str, target: &str, is_dir: bool) -> bool {
    if is_dir {
        path.strip_prefix(target)
            .is_some_and(|rest| rest.starts_with('/'))
    } else {
        path == target
    }
}

pub fn relocated_path(path: &str, old: &str, new: &str, is_dir: bool) -> Option<String> {
    if !is_dir {
        return (path == old).then(|| new.to_owned());
    }
    let rest = path.strip_prefix(old)?;
    rest.starts_with('/').then(|| format!("{new}{rest}"))
}

pub fn normalize_relative(raw: &str) -> Option<String> {
    let parts: Vec<&str> = raw
        .split(['/', '\\'])
        .filter(|part| !part.is_empty() && *part != ".")
        .collect();
    if parts.is_empty() || parts.iter().any(|part| *part == "..") || raw.starts_with('/') {
        return None;
    }
    Some(parts.join("/"))
}

pub fn relative_path(root: &Path, path: &Path) -> Option<String> {
    let stripped = path.strip_prefix(root).map(Path::to_path_buf).or_else(|_| {
        let canonical_root = fs::canonicalize(root).map_err(|_| ())?;
        let canonical = fs::canonicalize(path).or_else(|_| {
            let parent = fs::canonicalize(path.parent().ok_or(())?).map_err(|_| ())?;
            Ok::<_, ()>(parent.join(path.file_name().ok_or(())?))
        })?;
        canonical
            .strip_prefix(&canonical_root)
            .map(Path::to_path_buf)
            .map_err(|_| ())
    });
    let relative = stripped.ok()?;
    let mut parts = Vec::new();
    for component in relative.components() {
        match component {
            Component::Normal(part) => parts.push(part.to_str()?.to_owned()),
            Component::CurDir => {}
            _ => return None,
        }
    }
    (!parts.is_empty()).then(|| parts.join("/"))
}

fn resolve_bookmark_item(root: &Path, bookmark: &Bookmark) -> BookmarkItem {
    let absolute_path = bookmark
        .path
        .split('/')
        .fold(root.to_path_buf(), |path, part| path.join(part));
    let name = bookmark.path.rsplit('/').next().unwrap_or(&bookmark.path);
    let relative_dir = bookmark
        .path
        .rsplit_once('/')
        .map_or("", |(dir, _)| dir);
    let display = parse_file_display_name(name);
    let exists = absolute_path.is_file();
    let kind = classify_file_kind(&absolute_path);

    BookmarkItem {
        path: bookmark.path.clone(),
        absolute_path,
        name: name.to_string(),
        base_name: display.base_name.to_string(),
        visible_extension: display.visible_extension.to_string(),
        relative_dir: relative_dir.to_string(),
        kind,
        bookmarked_at: bookmark.bookmarked_at.clone(),
        exists,
    }
}

pub fn utc_timestamp_now() -> String {
    let seconds = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |duration| duration.as_secs());
    format_utc_timestamp(seconds)
}

/// Formats seconds since the Unix epoch as RFC 3339 UTC (`YYYY-MM-DDTHH:MM:SSZ`).
pub fn format_utc_timestamp(seconds: u64) -> String {
    let days = (seconds / 86_400) as i64;
    let time = seconds % 86_400;
    let z = days + 719_468;
    let era = z.div_euclid(146_097);
    let doe = z.rem_euclid(146_097);
    let yoe = (doe - doe / 1_460 + doe / 36_524 - doe / 146_096) / 365;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let day = doy - (153 * mp + 2) / 5 + 1;
    let month = if mp < 10 { mp + 3 } else { mp - 9 };
    let year = yoe + era * 400 + i64::from(month <= 2);
    format!(
        "{year:04}-{month:02}-{day:02}T{:02}:{:02}:{:02}Z",
        time / 3_600,
        (time % 3_600) / 60,
        time % 60
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    fn temp_root(label: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!(
            "happynotes-core-bookmarks-{label}-{}",
            uuid::Uuid::new_v4().simple()
        ));
        fs::create_dir_all(&dir).unwrap();
        dir
    }

    #[test]
    fn formats_utc_timestamps() {
        assert_eq!(format_utc_timestamp(0), "1970-01-01T00:00:00Z");
        assert_eq!(format_utc_timestamp(951_782_400), "2000-02-29T00:00:00Z");
        assert_eq!(format_utc_timestamp(1_796_478_312), "2026-12-05T13:45:12Z");
    }

    #[test]
    fn round_trips_store_json() {
        let entries = vec![
            Bookmark {
                path: "Ideas.md".into(),
                bookmarked_at: "2026-12-05T13:45:12Z".into(),
            },
            Bookmark {
                path: "Projects/Board.canvas.json".into(),
                bookmarked_at: "2026-12-05T14:00:00Z".into(),
            },
        ];
        let raw = serialize_bookmarks(&entries);
        assert!(raw.contains("\"version\": 1"));
        assert!(raw.contains("\"bookmarkedAt\": \"2026-12-05T13:45:12Z\""));
        assert_eq!(parse_bookmarks(&raw), Some(entries));
    }

    #[test]
    fn rejects_unsafe_and_duplicate_paths() {
        let raw = r#"{"version":1,"bookmarks":[
            {"path":"a.md","bookmarkedAt":"x"},
            {"path":"../escape.md","bookmarkedAt":"x"},
            {"path":"/abs.md","bookmarkedAt":"x"},
            {"path":"a.md","bookmarkedAt":"y"},
            {"path":"dir\\b.md","bookmarkedAt":"z"}
        ]}"#;
        let entries = parse_bookmarks(raw).unwrap();
        let paths: Vec<_> = entries.iter().map(|b| b.path.as_str()).collect();
        assert_eq!(paths, ["a.md", "dir/b.md"]);
        assert_eq!(entries[0].bookmarked_at, "x");
        assert!(parse_bookmarks("not json").is_none());
    }

    #[test]
    fn relocates_files_and_folder_contents() {
        assert_eq!(
            relocated_path("a.md", "a.md", "b.md", false).as_deref(),
            Some("b.md")
        );
        assert_eq!(relocated_path("a.md.bak", "a.md", "b.md", false), None);
        assert_eq!(
            relocated_path("Notes/x/a.md", "Notes", "Archive/Notes", true).as_deref(),
            Some("Archive/Notes/x/a.md")
        );
        assert_eq!(relocated_path("Notes2/a.md", "Notes", "Other", true), None);
        assert!(path_is_affected("Notes/a.md", "Notes", true));
        assert!(!path_is_affected("Notes", "Notes", true));
        assert!(!path_is_affected("NotesX/a.md", "Notes", true));
    }

    #[test]
    fn store_adds_relocates_and_removes_bookmarks_on_disk() {
        let root = temp_root("store");
        let sub = root.join("sub");
        fs::create_dir_all(&sub).unwrap();
        let note = sub.join("a.md");
        fs::write(&note, b"# A").unwrap();

        let mut store = BookmarkStore::for_workspace(root.clone());
        store.add_bookmark(&note).unwrap();
        assert!(store.is_bookmarked_path(&note));
        assert_eq!(store.count(), 1);

        let moved = root.join("b.md");
        fs::rename(&note, &moved).unwrap();
        store.relocate(&note, Some(&moved), false);
        assert!(!store.is_bookmarked_path(&note));
        assert!(store.is_bookmarked_path(&moved));

        store.remove_trashed(&moved, false);
        assert_eq!(store.count(), 0);

        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn refresh_picks_up_outside_changes_and_keeps_list_when_unreadable() {
        let root = temp_root("refresh");
        let note = root.join("a.md");
        fs::write(&note, b"# A").unwrap();

        let mut store = BookmarkStore::for_workspace(root.clone());
        let mut other = BookmarkStore::for_workspace(root.clone());
        let revision = store.revision();
        assert!(!store.refresh_from_disk());
        assert_eq!(store.revision(), revision);

        // Another writer (desktop, or a synced device) adds a bookmark.
        other.add_bookmark(&note).unwrap();
        assert!(store.refresh_from_disk());
        assert!(store.revision() != revision);
        assert!(store.is_bookmarked_path(&note));

        // An unreadable file keeps the current list instead of clearing it.
        fs::write(store_path(&root), "{ broken").unwrap();
        assert!(!store.refresh_from_disk());
        assert!(store.is_bookmarked_path(&note));

        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn malformed_store_is_not_overwritten() {
        let root = temp_root("malformed");
        let path = store_path(&root);
        assert_eq!(load_bookmarks(&path), Ok(Vec::new()));
        fs::create_dir_all(path.parent().unwrap()).unwrap();
        fs::write(&path, "{ broken").unwrap();
        assert!(load_bookmarks(&path).is_err());
        let _ = fs::remove_dir_all(&root);
    }
}
