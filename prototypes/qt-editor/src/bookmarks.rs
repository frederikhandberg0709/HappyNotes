//! Workspace bookmarks stored in `<workspace>/.happynotes/bookmarks.json`.
//!
//! Paths are stored relative to the workspace root (with `/` separators) so the file stays valid
//! when the workspace folder itself is moved or synced to another machine.

use std::{
    fs,
    path::{Component, Path, PathBuf},
    pin::Pin,
    time::{SystemTime, UNIX_EPOCH},
};

use cxx_qt::CxxQtType;
use cxx_qt_lib::{QList, QMap, QMapPair_QString_QVariant, QString, QUrl, QVariant};
use serde_json::{json, Value};

use crate::local_note::{
    classify_file_kind, local_path, parse_file_display_name, path_url, write_file_atomically,
};

type VariantMap = QMap<QMapPair_QString_QVariant>;

const STORE_VERSION: u64 = 1;
const STORE_DIRECTORY: &str = ".happynotes";
const STORE_FILE_NAME: &str = "bookmarks.json";

#[cxx_qt::bridge]
mod ffi {
    unsafe extern "C++" {
        include!("cxx-qt-lib/qstring.h");
        type QString = cxx_qt_lib::QString;
        include!("cxx-qt-lib/qvariant.h");
        type QVariant = cxx_qt_lib::QVariant;
    }

    extern "RustQt" {
        #[qobject]
        #[qml_element]
        #[qproperty(i32, revision)]
        #[qproperty(i32, count)]
        type BookmarkStore = super::BookmarkStoreRust;

        /// Points the store at a workspace folder URL (empty clears it) and loads its bookmarks.
        #[qinvokable]
        #[cxx_name = "setWorkspace"]
        fn set_workspace(self: Pin<&mut BookmarkStore>, workspace_url: &QString);

        /// Re-reads `bookmarks.json`, e.g. after another window changed it.
        #[qinvokable]
        fn reload(self: Pin<&mut BookmarkStore>);

        /// Bookmarks, most recently added first, as a list of maps.
        #[qinvokable]
        fn bookmarks(self: &BookmarkStore) -> QVariant;

        #[qinvokable]
        #[cxx_name = "isBookmarked"]
        fn is_bookmarked(self: &BookmarkStore, url: &QString) -> bool;

        /// Returns an error message, or an empty string on success.
        #[qinvokable]
        #[cxx_name = "addBookmark"]
        fn add_bookmark(self: Pin<&mut BookmarkStore>, url: &QString) -> QString;

        /// Returns an error message, or an empty string on success.
        #[qinvokable]
        #[cxx_name = "removeBookmark"]
        fn remove_bookmark(self: Pin<&mut BookmarkStore>, url: &QString) -> QString;

        /// Follows a renamed or moved file or folder.
        #[qinvokable]
        fn relocate(
            self: Pin<&mut BookmarkStore>,
            old_url: &QString,
            new_url: &QString,
            is_dir: bool,
        );

        /// Drops bookmarks for a trashed file, or for everything inside a trashed folder.
        #[qinvokable]
        #[cxx_name = "removeTrashed"]
        fn remove_trashed(self: Pin<&mut BookmarkStore>, url: &QString, is_dir: bool);
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
struct Bookmark {
    /// Workspace-relative path using `/` separators.
    path: String,
    /// RFC 3339 UTC timestamp, e.g. `2026-12-05T13:45:12Z`.
    bookmarked_at: String,
}

#[derive(Default)]
pub struct BookmarkStoreRust {
    revision: i32,
    count: i32,
    root: Option<PathBuf>,
    entries: Vec<Bookmark>,
}

impl ffi::BookmarkStore {
    fn set_workspace(mut self: Pin<&mut Self>, workspace_url: &QString) {
        let root = if workspace_url.is_empty() {
            None
        } else {
            local_path(&QUrl::from(workspace_url)).ok().filter(|path| path.is_dir())
        };
        self.as_mut().rust_mut().root = root;
        self.reload();
    }

    fn reload(mut self: Pin<&mut Self>) {
        let entries = self
            .root
            .as_deref()
            .and_then(|root| load_bookmarks(&store_path(root)).ok())
            .unwrap_or_default();
        self.as_mut().apply_entries(entries);
    }

    fn bookmarks(&self) -> QVariant {
        let Some(root) = self.root.as_deref() else {
            return QVariant::from(&QList::<QVariant>::default());
        };
        let list: QList<QVariant> = self
            .entries
            .iter()
            .rev()
            .filter_map(|bookmark| bookmark_variant(root, bookmark))
            .collect();
        QVariant::from(&list)
    }

    fn is_bookmarked(&self, url: &QString) -> bool {
        let Some(root) = self.root.as_deref() else {
            return false;
        };
        relative_path_for_url(root, url)
            .is_some_and(|relative| self.entries.iter().any(|b| b.path == relative))
    }

    fn add_bookmark(mut self: Pin<&mut Self>, url: &QString) -> QString {
        let Some(root) = self.root.clone() else {
            return QString::from("Open a folder to bookmark files.");
        };
        let Some(relative) = relative_path_for_url(&root, url) else {
            return QString::from("Only files inside the open folder can be bookmarked.");
        };
        if !root.join(&relative).is_file() {
            return QString::from("Only files can be bookmarked.");
        }
        let result = self.as_mut().mutate(&root, |entries| {
            if entries.iter().any(|b| b.path == relative) {
                return false;
            }
            entries.push(Bookmark {
                path: relative.clone(),
                bookmarked_at: utc_timestamp_now(),
            });
            true
        });
        error_string(result)
    }

    fn remove_bookmark(mut self: Pin<&mut Self>, url: &QString) -> QString {
        let Some(root) = self.root.clone() else {
            return QString::default();
        };
        let Some(relative) = relative_path_for_url(&root, url) else {
            return QString::default();
        };
        let result = self.as_mut().mutate(&root, |entries| {
            let before = entries.len();
            entries.retain(|b| b.path != relative);
            entries.len() != before
        });
        error_string(result)
    }

    fn relocate(mut self: Pin<&mut Self>, old_url: &QString, new_url: &QString, is_dir: bool) {
        let Some(root) = self.root.clone() else {
            return;
        };
        let old_relative = relative_path_for_url(&root, old_url);
        let new_relative = relative_path_for_url(&root, new_url);
        let result = self.as_mut().mutate(&root, |entries| {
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
                // Moved out of the workspace: the bookmark can no longer be resolved.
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

    fn remove_trashed(mut self: Pin<&mut Self>, url: &QString, is_dir: bool) {
        let Some(root) = self.root.clone() else {
            return;
        };
        let Some(relative) = relative_path_for_url(&root, url) else {
            return;
        };
        let result = self.as_mut().mutate(&root, |entries| {
            let before = entries.len();
            entries.retain(|b| !path_is_affected(&b.path, &relative, is_dir));
            entries.len() != before
        });
        if result.is_err() {
            self.reload();
        }
    }

    /// Reads the current file (other windows may have written it), applies `change`, writes the
    /// result when `change` reports a modification, and refreshes the in-memory list.
    fn mutate(
        mut self: Pin<&mut Self>,
        root: &Path,
        change: impl FnOnce(&mut Vec<Bookmark>) -> bool,
    ) -> Result<(), String> {
        let path = store_path(root);
        let mut entries = load_bookmarks(&path)?;
        if change(&mut entries) {
            save_bookmarks(root, &entries)?;
        }
        self.as_mut().apply_entries(entries);
        Ok(())
    }

    fn apply_entries(mut self: Pin<&mut Self>, entries: Vec<Bookmark>) {
        let count = entries.len().min(i32::MAX as usize) as i32;
        let revision = self.revision.wrapping_add(1);
        self.as_mut().rust_mut().entries = entries;
        self.as_mut().set_count(count);
        self.as_mut().set_revision(revision);
    }
}

fn error_string(result: Result<(), String>) -> QString {
    match result {
        Ok(()) => QString::default(),
        Err(error) => QString::from(&error),
    }
}

fn store_path(root: &Path) -> PathBuf {
    root.join(STORE_DIRECTORY).join(STORE_FILE_NAME)
}

/// Missing file → empty list. Unreadable or malformed file → error, so a later write never
/// silently replaces bookmarks the user may still be able to recover.
fn load_bookmarks(path: &Path) -> Result<Vec<Bookmark>, String> {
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

fn parse_bookmarks(raw: &str) -> Option<Vec<Bookmark>> {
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

fn serialize_bookmarks(entries: &[Bookmark]) -> String {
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

fn save_bookmarks(root: &Path, entries: &[Bookmark]) -> Result<(), String> {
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

/// Keeps the first (oldest) bookmark for each path. Returns whether anything was removed.
fn dedupe(entries: &mut Vec<Bookmark>) -> bool {
    let before = entries.len();
    let mut seen = std::collections::HashSet::new();
    entries.retain(|b| seen.insert(b.path.clone()));
    entries.len() != before
}

fn path_is_affected(path: &str, target: &str, is_dir: bool) -> bool {
    if is_dir {
        path.strip_prefix(target).is_some_and(|rest| rest.starts_with('/'))
    } else {
        path == target
    }
}

fn relocated_path(path: &str, old: &str, new: &str, is_dir: bool) -> Option<String> {
    if !is_dir {
        return (path == old).then(|| new.to_owned());
    }
    let rest = path.strip_prefix(old)?;
    rest.starts_with('/').then(|| format!("{new}{rest}"))
}

/// Validates a stored path: relative, no `..`, no empty segments.
fn normalize_relative(raw: &str) -> Option<String> {
    let parts: Vec<&str> = raw
        .split(['/', '\\'])
        .filter(|part| !part.is_empty() && *part != ".")
        .collect();
    if parts.is_empty() || parts.iter().any(|part| *part == "..") || raw.starts_with('/') {
        return None;
    }
    Some(parts.join("/"))
}

fn relative_path_for_url(root: &Path, url: &QString) -> Option<String> {
    if url.is_empty() {
        return None;
    }
    let path = local_path(&QUrl::from(url)).ok()?;
    relative_path(root, &path)
}

fn relative_path(root: &Path, path: &Path) -> Option<String> {
    let stripped = path.strip_prefix(root).map(Path::to_path_buf).or_else(|_| {
        // Fall back to canonical paths (symlinked workspace roots, `/private` on macOS, …).
        // The parent is canonicalized so this still works for paths that no longer exist.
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

fn bookmark_variant(root: &Path, bookmark: &Bookmark) -> Option<QVariant> {
    let absolute = bookmark
        .path
        .split('/')
        .fold(root.to_path_buf(), |path, part| path.join(part));
    let url = path_url(&absolute)?;
    let name = bookmark.path.rsplit('/').next().unwrap_or(&bookmark.path);
    let relative_dir = bookmark
        .path
        .rsplit_once('/')
        .map_or("", |(dir, _)| dir);
    let display = parse_file_display_name(name);
    let exists = absolute.is_file();

    let mut map = VariantMap::default();
    let mut put = |key: &str, value: QVariant| {
        map.insert(QString::from(key), value);
    };
    put("url", QVariant::from(&url));
    put("path", QVariant::from(&QString::from(&bookmark.path)));
    put("name", QVariant::from(&QString::from(name)));
    put("baseName", QVariant::from(&QString::from(display.base_name)));
    put(
        "visibleExtension",
        QVariant::from(&QString::from(display.visible_extension)),
    );
    put("relativeDir", QVariant::from(&QString::from(relative_dir)));
    put(
        "kind",
        QVariant::from(&QString::from(classify_file_kind(&absolute).as_str())),
    );
    put(
        "bookmarkedAt",
        QVariant::from(&QString::from(&bookmark.bookmarked_at)),
    );
    put("exists", QVariant::from(&exists));
    put("isDir", QVariant::from(&false));
    Some(QVariant::from(&map))
}

fn utc_timestamp_now() -> String {
    let seconds = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |duration| duration.as_secs());
    format_utc_timestamp(seconds)
}

/// Formats seconds since the Unix epoch as RFC 3339 UTC (`YYYY-MM-DDTHH:MM:SSZ`).
fn format_utc_timestamp(seconds: u64) -> String {
    let days = (seconds / 86_400) as i64;
    let time = seconds % 86_400;
    // Howard Hinnant's civil-from-days algorithm.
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
            "happynotes-bookmarks-{label}-{}",
            uuid::Uuid::new_v4()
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
        assert_eq!(relocated_path("a.md", "a.md", "b.md", false).as_deref(), Some("b.md"));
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
    fn computes_workspace_relative_paths() {
        let root = temp_root("relative");
        fs::create_dir_all(root.join("sub")).unwrap();
        fs::write(root.join("sub/a.md"), "").unwrap();
        assert_eq!(relative_path(&root, &root.join("sub/a.md")).as_deref(), Some("sub/a.md"));
        // Missing files still resolve, so relocation can find renamed sources.
        assert_eq!(relative_path(&root, &root.join("gone.md")).as_deref(), Some("gone.md"));
        assert_eq!(relative_path(&root, &root), None);
        assert_eq!(relative_path(&root, Path::new("/elsewhere/a.md")), None);
        fs::remove_dir_all(&root).ok();
    }

    #[test]
    fn malformed_store_is_not_overwritten() {
        let root = temp_root("malformed");
        let path = store_path(&root);
        assert_eq!(load_bookmarks(&path), Ok(Vec::new()));
        fs::create_dir_all(path.parent().unwrap()).unwrap();
        fs::write(&path, "{ broken").unwrap();
        assert!(load_bookmarks(&path).is_err());
        fs::remove_dir_all(&root).ok();
    }
}
