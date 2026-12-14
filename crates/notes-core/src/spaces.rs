//! Multi-space registry and `.happynotes/` metadata/icon storage.
//!
//! A Space is a folder that contains a `.happynotes/` directory. The registry is
//! stored at [`StoragePaths::spaces_path`] (never reading desktop env vars inside `notes-core`).

use std::{
    fs,
    path::{Path, PathBuf},
    time::{SystemTime, UNIX_EPOCH},
};

use serde_json::{json, Value};

use crate::{
    session::{parse_window_tabs, serialize_window_tabs, SavedTab, SavedWindowTabs},
    storage::{write_file_atomically_creating_parents, StoragePaths},
};

pub const STORE_VERSION: u64 = 1;
pub const SPACE_MARKER_DIRECTORY: &str = ".happynotes";
pub const SPACE_METADATA_FILE: &str = "space.json";
const ICON_FILE_PREFIX: &str = "icon-";
const ALLOWED_ICON_EXTENSIONS: &[&str] = &[
    "png", "jpg", "jpeg", "webp", "gif", "svg", "bmp", "heic", "avif", "tif", "tiff",
];
pub const MAX_UNPINNED_SPACES: usize = 50;

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum SpaceIcon {
    Emoji(String),
    Image(String),
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SpaceEntry {
    pub path: PathBuf,
    pub last_opened_ms: i64,
    pub pinned: bool,
    pub tabs: Option<SavedWindowTabs>,
}

/// Pure-Rust registry of known Spaces, parameterized by an explicit store file path.
#[derive(Debug, Clone)]
pub struct SpaceRegistry {
    store_path: Option<PathBuf>,
    entries: Vec<SpaceEntry>,
    revision: u64,
}

impl Default for SpaceRegistry {
    fn default() -> Self {
        Self::new(None)
    }
}

impl SpaceRegistry {
    pub fn from_storage(paths: &StoragePaths) -> Self {
        Self::new(Some(paths.spaces_path.clone()))
    }

    pub fn new(store_path: Option<PathBuf>) -> Self {
        let entries = store_path
            .as_deref()
            .map(load_entries)
            .unwrap_or_default();
        Self {
            store_path,
            entries,
            revision: 0,
        }
    }

    pub fn revision(&self) -> u64 {
        self.revision
    }

    pub fn entries(&self) -> &[SpaceEntry] {
        &self.entries
    }

    pub fn sorted_entries(&self) -> Vec<&SpaceEntry> {
        sorted_entries(&self.entries)
    }

    pub fn reload(&mut self) {
        let entries = self
            .store_path
            .as_deref()
            .map(load_entries)
            .unwrap_or_default();
        self.apply(entries, false);
    }

    pub fn note_opened(&mut self, path: &Path) {
        if !path.is_dir() {
            return;
        }
        let _ = fs::create_dir_all(path.join(SPACE_MARKER_DIRECTORY));

        let key = canonical(path);
        let mut entries = self.entries.clone();
        let now = now_ms();
        match entries.iter_mut().find(|entry| canonical(&entry.path) == key) {
            Some(entry) => {
                entry.path = key;
                entry.last_opened_ms = now;
            }
            None => entries.push(SpaceEntry {
                path: key,
                last_opened_ms: now,
                pinned: false,
                tabs: None,
            }),
        }
        prune(&mut entries);
        self.apply(entries, true);
    }

    pub fn create_space(&mut self, parent: &Path, raw_name: &str) -> Result<PathBuf, String> {
        let name = validate_space_name(raw_name)?;
        if !parent.is_dir() {
            return Err("The chosen location is not a folder.".to_string());
        }
        let target = parent.join(&name);
        if target.exists() {
            return Err(format!("A file or folder named “{name}” already exists there."));
        }
        fs::create_dir(&target).map_err(|error| error.to_string())?;
        fs::create_dir_all(target.join(SPACE_MARKER_DIRECTORY))
            .map_err(|error| error.to_string())?;
        self.note_opened(&target);
        Ok(target)
    }

    pub fn set_pinned(&mut self, path: &Path, pinned: bool) {
        let key = canonical(path);
        let mut entries = self.entries.clone();
        let Some(entry) = entries.iter_mut().find(|entry| canonical(&entry.path) == key) else {
            return;
        };
        if entry.pinned == pinned {
            return;
        }
        entry.pinned = pinned;
        prune(&mut entries);
        self.apply(entries, true);
    }

    pub fn remove(&mut self, path: &Path) {
        let key = canonical(path);
        let mut entries = self.entries.clone();
        let before = entries.len();
        entries.retain(|entry| canonical(&entry.path) != key);
        if entries.len() != before {
            self.apply(entries, true);
        }
    }

    pub fn relocate(&mut self, old_path: &Path, new_path: &Path) -> Result<(), String> {
        if !new_path.is_dir() {
            return Err("The selection is not a folder.".into());
        }
        let old_key = canonical(old_path);
        let new_key = canonical(new_path);
        let _ = fs::create_dir_all(new_key.join(SPACE_MARKER_DIRECTORY));

        let mut entries = self.entries.clone();
        let pinned = entries
            .iter()
            .find(|entry| canonical(&entry.path) == old_key)
            .is_some_and(|entry| entry.pinned);
        entries.retain(|entry| {
            let key = canonical(&entry.path);
            key != old_key && key != new_key
        });
        entries.push(SpaceEntry {
            path: new_key,
            last_opened_ms: now_ms(),
            pinned,
            tabs: None,
        });
        prune(&mut entries);
        self.apply(entries, true);
        Ok(())
    }

    pub fn remember_tabs(&mut self, path: &Path, tabs: SavedWindowTabs) {
        let key = canonical(path);
        let tabs = remembered_tabs(tabs);
        let mut entries = self.entries.clone();
        let Some(entry) = entries.iter_mut().find(|entry| canonical(&entry.path) == key) else {
            return;
        };
        if entry.tabs.as_ref() == Some(&tabs) {
            return;
        }
        entry.tabs = Some(tabs);
        self.apply(entries, true);
    }

    /// Like [`Self::remember_tabs`], but leaves the Spaces revision alone: a
    /// Space's tabs are not shown in any Spaces list, so tab changes should not
    /// make frontends reload it.
    pub fn store_tabs(&mut self, path: &Path, tabs: SavedWindowTabs) {
        let key = canonical(path);
        let tabs = remembered_tabs(tabs);
        let Some(entry) = self
            .entries
            .iter_mut()
            .find(|entry| canonical(&entry.path) == key)
        else {
            return;
        };
        if entry.tabs.as_ref() == Some(&tabs) {
            return;
        }
        entry.tabs = Some(tabs);
        if let Some(store_path) = self.store_path.as_deref() {
            let _ = save_entries(store_path, &self.entries);
        }
    }

    pub fn saved_tabs(&self, path: &Path) -> SavedWindowTabs {
        let key = canonical(path);
        self.entries
            .iter()
            .find(|entry| canonical(&entry.path) == key)
            .and_then(|entry| entry.tabs.clone())
            .map(existing_tabs)
            .unwrap_or_default()
    }

    pub fn default_parent_folder(&self, fallback_home: Option<&Path>) -> Option<PathBuf> {
        let mut by_recency: Vec<&SpaceEntry> = self.entries.iter().collect();
        by_recency.sort_by(|a, b| b.last_opened_ms.cmp(&a.last_opened_ms));
        let most_recent_parent = by_recency
            .into_iter()
            .find_map(|entry| entry.path.parent().filter(|parent| parent.is_dir()))
            .map(Path::to_path_buf);
        most_recent_parent.or_else(|| {
            let home = fallback_home?;
            let documents = home.join("Documents");
            Some(if documents.is_dir() {
                documents
            } else {
                home.to_path_buf()
            })
        })
    }

    pub fn set_space_emoji(&mut self, folder: &Path, raw_emoji: &str) -> Result<(), String> {
        if !folder.is_dir() {
            return Err("The Space folder could not be found.".into());
        }
        let path = canonical(folder);
        let value = raw_emoji.trim();
        if value.is_empty() {
            return Err("Enter an emoji for the Space.".into());
        }
        if value.chars().count() > 16 {
            return Err("Space icon text is too long.".into());
        }
        let icon = SpaceIcon::Emoji(value.to_string());
        write_space_metadata_icon(&path, Some(&icon))?;
        remove_old_icon_files(&path.join(SPACE_MARKER_DIRECTORY), None);
        self.revision = self.revision.wrapping_add(1);
        Ok(())
    }

    pub fn set_space_image(&mut self, folder: &Path, source_path: &Path) -> Result<(), String> {
        if !folder.is_dir() {
            return Err("The Space folder could not be found.".into());
        }
        if !source_path.is_file() {
            return Err("The selected image file could not be found.".into());
        }
        let space_path = canonical(folder);
        let Some(ext) = source_path
            .extension()
            .and_then(|ext| ext.to_str())
            .map(|ext| ext.to_ascii_lowercase())
            .filter(|ext| ALLOWED_ICON_EXTENSIONS.contains(&ext.as_str()))
        else {
            return Err("Unsupported image format.".into());
        };

        let marker_dir = space_path.join(SPACE_MARKER_DIRECTORY);
        fs::create_dir_all(&marker_dir).map_err(|error| error.to_string())?;
        let file_name = format!("{ICON_FILE_PREFIX}{}.{ext}", now_ms());
        let dest_path = marker_dir.join(&file_name);
        fs::copy(source_path, &dest_path).map_err(|error| error.to_string())?;
        let icon = SpaceIcon::Image(file_name.clone());
        if let Err(error) = write_space_metadata_icon(&space_path, Some(&icon)) {
            let _ = fs::remove_file(&dest_path);
            return Err(error);
        }
        remove_old_icon_files(&marker_dir, Some(&file_name));
        self.revision = self.revision.wrapping_add(1);
        Ok(())
    }

    pub fn clear_space_icon(&mut self, folder: &Path) -> Result<(), String> {
        if !folder.is_dir() {
            return Err("The Space folder could not be found.".into());
        }
        let path = canonical(folder);
        write_space_metadata_icon(&path, None)?;
        remove_old_icon_files(&path.join(SPACE_MARKER_DIRECTORY), None);
        self.revision = self.revision.wrapping_add(1);
        Ok(())
    }

    fn apply(&mut self, entries: Vec<SpaceEntry>, persist: bool) {
        let changed = self.entries != entries;
        self.entries = entries;
        if persist && changed {
            if let Some(path) = self.store_path.as_deref() {
                let _ = save_entries(path, &self.entries);
            }
        }
        if changed {
            self.revision = self.revision.wrapping_add(1);
        }
    }
}

pub fn space_for_file(path: &Path) -> Option<PathBuf> {
    let start = if path.is_dir() {
        Some(path)
    } else {
        path.parent()
    };
    start
        .into_iter()
        .flat_map(Path::ancestors)
        .find(|folder| folder.join(SPACE_MARKER_DIRECTORY).is_dir())
        .map(Path::to_path_buf)
}

pub fn validate_folder(path: &Path) -> Result<String, String> {
    let metadata = fs::metadata(path).map_err(|error| error.to_string())?;
    if !metadata.is_dir() {
        return Err("The selection is not a folder.".to_string());
    }
    fs::read_dir(path).map_err(|error| error.to_string())?;
    Ok(folder_name(path))
}

pub fn same_folder(first: &Path, second: &Path) -> bool {
    canonical(first) == canonical(second)
}

pub fn canonical(path: &Path) -> PathBuf {
    fs::canonicalize(path).unwrap_or_else(|_| path.to_path_buf())
}

pub fn folder_name(path: &Path) -> String {
    path.file_name()
        .unwrap_or(path.as_os_str())
        .to_string_lossy()
        .into_owned()
}

pub fn display_path(path: &Path, home_dir: Option<&Path>) -> String {
    if let Some(home) = home_dir {
        if let Ok(rest) = path.strip_prefix(home) {
            return if rest.as_os_str().is_empty() {
                "~".to_string()
            } else {
                format!("~/{}", rest.display())
            };
        }
    }
    path.display().to_string()
}

pub fn validate_space_name(raw: &str) -> Result<String, String> {
    let name = raw.trim();
    if name.is_empty() {
        return Err("Enter a name for the Space.".to_string());
    }
    if name == "." || name == ".." || name.contains('/') || name.contains('\\') || name.contains(':')
    {
        return Err("Space names can't contain “/”, “\\” or “:”.".to_string());
    }
    Ok(name.to_string())
}

pub fn sorted_entries(entries: &[SpaceEntry]) -> Vec<&SpaceEntry> {
    let mut sorted: Vec<&SpaceEntry> = entries.iter().collect();
    sorted.sort_by(|a, b| {
        b.pinned
            .cmp(&a.pinned)
            .then(b.last_opened_ms.cmp(&a.last_opened_ms))
    });
    sorted
}

pub fn prune(entries: &mut Vec<SpaceEntry>) {
    let unpinned = entries.iter().filter(|entry| !entry.pinned).count();
    if unpinned <= MAX_UNPINNED_SPACES {
        return;
    }
    let mut ages: Vec<i64> = entries
        .iter()
        .filter(|entry| !entry.pinned)
        .map(|entry| entry.last_opened_ms)
        .collect();
    ages.sort_unstable_by(|a, b| b.cmp(a));
    let cutoff = ages[MAX_UNPINNED_SPACES - 1];
    let mut kept_at_cutoff = ages[..MAX_UNPINNED_SPACES]
        .iter()
        .filter(|&&age| age == cutoff)
        .count();
    entries.retain(|entry| {
        if entry.pinned || entry.last_opened_ms > cutoff {
            return true;
        }
        if entry.last_opened_ms == cutoff && kept_at_cutoff > 0 {
            kept_at_cutoff -= 1;
            return true;
        }
        false
    });
}

pub fn remembered_tabs(tabs: SavedWindowTabs) -> SavedWindowTabs {
    filter_tabs(tabs, |tab| tab.kind.is_file_backed() && tab.path.is_some())
}

pub fn existing_tabs(tabs: SavedWindowTabs) -> SavedWindowTabs {
    filter_tabs(tabs, |tab| {
        tab.path
            .as_deref()
            .is_some_and(|path| fs::metadata(path).is_ok_and(|meta| meta.is_file()))
    })
}

fn filter_tabs(tabs: SavedWindowTabs, keep: impl Fn(&SavedTab) -> bool) -> SavedWindowTabs {
    let mut kept = Vec::with_capacity(tabs.tabs.len());
    let mut selected = None;
    for (index, tab) in tabs.tabs.into_iter().enumerate() {
        let keep_tab = keep(&tab);
        if keep_tab {
            kept.push(tab);
        }
        if tabs.selected_tab_index == Some(index) && !kept.is_empty() {
            selected = Some(kept.len() - 1);
        }
    }
    if selected.is_none() && tabs.selected_tab_index.is_some() && !kept.is_empty() {
        selected = Some(0);
    }
    SavedWindowTabs {
        tabs: kept,
        selected_tab_index: selected,
    }
}

pub fn load_space_icon(space_dir: &Path) -> Option<SpaceIcon> {
    let metadata_path = space_dir
        .join(SPACE_MARKER_DIRECTORY)
        .join(SPACE_METADATA_FILE);
    let raw = fs::read_to_string(metadata_path).ok()?;
    let value: Value = serde_json::from_str(&raw).ok()?;
    let icon = value.get("icon")?.as_object()?;
    match icon.get("kind").and_then(Value::as_str)? {
        "emoji" => {
            let emoji = icon.get("value").and_then(Value::as_str)?.trim();
            if emoji.is_empty() {
                None
            } else {
                Some(SpaceIcon::Emoji(emoji.to_string()))
            }
        }
        "image" => {
            let file = icon.get("file").and_then(Value::as_str)?.trim();
            if file.is_empty()
                || file == "."
                || file == ".."
                || file.contains('/')
                || file.contains('\\')
            {
                return None;
            }
            let full = space_dir.join(SPACE_MARKER_DIRECTORY).join(file);
            if full.is_file() {
                Some(SpaceIcon::Image(file.to_string()))
            } else {
                None
            }
        }
        _ => None,
    }
}

pub fn write_space_metadata_icon(space_dir: &Path, icon: Option<&SpaceIcon>) -> Result<(), String> {
    let marker_dir = space_dir.join(SPACE_MARKER_DIRECTORY);
    let metadata_path = marker_dir.join(SPACE_METADATA_FILE);
    let mut root = fs::read_to_string(&metadata_path)
        .ok()
        .and_then(|raw| serde_json::from_str::<Value>(&raw).ok())
        .and_then(|value| value.as_object().cloned())
        .unwrap_or_default();

    match icon {
        Some(SpaceIcon::Emoji(emoji)) => {
            root.insert(
                "icon".to_string(),
                json!({ "kind": "emoji", "value": emoji }),
            );
        }
        Some(SpaceIcon::Image(file)) => {
            root.insert(
                "icon".to_string(),
                json!({ "kind": "image", "file": file }),
            );
        }
        None => {
            root.remove("icon");
            if root.is_empty() {
                let _ = fs::remove_file(&metadata_path);
                return Ok(());
            }
        }
    }

    let mut bytes =
        serde_json::to_vec_pretty(&Value::Object(root)).map_err(|error| error.to_string())?;
    bytes.push(b'\n');
    write_file_atomically_creating_parents(&metadata_path, &bytes)
}

pub fn remove_old_icon_files(marker_dir: &Path, keep_file: Option<&str>) {
    let Ok(entries) = fs::read_dir(marker_dir) else {
        return;
    };
    for entry in entries.flatten() {
        let path = entry.path();
        if !path.is_file() {
            continue;
        }
        let Some(name) = path.file_name().and_then(|name| name.to_str()) else {
            continue;
        };
        if keep_file.is_some_and(|keep| keep == name) {
            continue;
        }
        if name.starts_with(ICON_FILE_PREFIX) || name.starts_with("icon.") {
            let _ = fs::remove_file(&path);
        }
    }
}

pub fn load_entries(path: &Path) -> Vec<SpaceEntry> {
    fs::read_to_string(path)
        .ok()
        .and_then(|raw| parse_entries(&raw))
        .unwrap_or_default()
}

pub fn parse_entries(raw: &str) -> Option<Vec<SpaceEntry>> {
    let value: Value = serde_json::from_str(raw).ok()?;
    let items = value.get("spaces")?.as_array()?;
    let mut entries: Vec<SpaceEntry> = Vec::with_capacity(items.len());
    for item in items {
        let Some(path) = item
            .get("path")
            .and_then(Value::as_str)
            .filter(|p| !p.is_empty())
        else {
            continue;
        };
        let path = PathBuf::from(path);
        if entries.iter().any(|entry| entry.path == path) {
            continue;
        }
        let tabs = item
            .get("tabs")
            .filter(|tabs| tabs.is_object())
            .and_then(|tabs| parse_window_tabs(&tabs.to_string()));
        entries.push(SpaceEntry {
            path,
            last_opened_ms: item
                .get("lastOpenedMs")
                .and_then(Value::as_i64)
                .unwrap_or(0),
            pinned: item
                .get("pinned")
                .and_then(Value::as_bool)
                .unwrap_or(false),
            tabs,
        });
    }
    Some(entries)
}

pub fn save_entries(path: &Path, entries: &[SpaceEntry]) -> Result<(), String> {
    let spaces: Vec<Value> = sorted_entries(entries)
        .into_iter()
        .filter_map(|entry| {
            let mut object = json!({
                "path": entry.path.to_str()?,
                "lastOpenedMs": entry.last_opened_ms,
                "pinned": entry.pinned,
            });
            if let Some(tabs) = entry.tabs.as_ref() {
                let tabs: Value = serde_json::from_str(&serialize_window_tabs(tabs)).ok()?;
                object["tabs"] = tabs;
            }
            Some(object)
        })
        .collect();
    let document = json!({ "version": STORE_VERSION, "spaces": spaces });
    let mut bytes = serde_json::to_vec_pretty(&document).map_err(|error| error.to_string())?;
    bytes.push(b'\n');
    write_file_atomically_creating_parents(path, &bytes)
}

fn now_ms() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |duration| {
            duration.as_millis().min(i64::MAX as u128) as i64
        })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::session::SavedTabKind;

    fn tab(kind: SavedTabKind, path: Option<&str>) -> SavedTab {
        SavedTab {
            kind,
            path: path.map(ToString::to_string),
            title: String::new(),
        }
    }

    fn entry(path: &str, last_opened_ms: i64, pinned: bool) -> SpaceEntry {
        SpaceEntry {
            path: PathBuf::from(path),
            last_opened_ms,
            pinned,
            tabs: None,
        }
    }

    #[test]
    fn remembered_tabs_drop_blank_tabs_and_keep_selection_nearby() {
        let tabs = SavedWindowTabs {
            tabs: vec![
                tab(SavedTabKind::Note, Some("/a.md")),
                tab(SavedTabKind::Untitled, None),
                tab(SavedTabKind::Canvas, Some("/b.canvas.json")),
            ],
            selected_tab_index: Some(1),
        };
        let filtered = remembered_tabs(tabs);
        assert_eq!(filtered.tabs.len(), 2);
        assert_eq!(filtered.selected_tab_index, Some(0));
    }

    #[test]
    fn sorting_puts_pinned_first_then_most_recent() {
        let entries = vec![
            entry("/old", 1, false),
            entry("/pinned-old", 0, true),
            entry("/new", 5, false),
        ];
        let order: Vec<_> = sorted_entries(&entries)
            .into_iter()
            .map(|e| e.path.to_str().unwrap().to_string())
            .collect();
        assert_eq!(order, ["/pinned-old", "/new", "/old"]);
    }

    #[test]
    fn prune_keeps_pinned_and_newest_unpinned() {
        let mut entries: Vec<SpaceEntry> = (0..(MAX_UNPINNED_SPACES as i64 + 5))
            .map(|i| entry(&format!("/s{i}"), i, false))
            .collect();
        entries.push(entry("/pinned", -1, true));
        prune(&mut entries);
        assert_eq!(entries.len(), MAX_UNPINNED_SPACES + 1);
        assert!(entries.iter().any(|e| e.pinned));
        assert!(!entries.iter().any(|e| e.path == Path::new("/s0")));
    }

    #[test]
    fn registry_creates_persists_and_sets_space_icons() {
        let root = std::env::temp_dir().join(format!(
            "happynotes-core-spaces-{}",
            uuid::Uuid::new_v4().simple()
        ));
        let data_dir = root.join("app_data");
        let spaces_parent = root.join("spaces");
        fs::create_dir_all(&data_dir).unwrap();
        fs::create_dir_all(&spaces_parent).unwrap();

        let paths = StoragePaths::in_dir(&data_dir);
        let mut registry = SpaceRegistry::from_storage(&paths);
        let space = registry.create_space(&spaces_parent, "Journal").unwrap();
        assert!(space.join(SPACE_MARKER_DIRECTORY).is_dir());
        assert_eq!(registry.entries().len(), 1);

        registry.set_space_emoji(&space, "🪐").unwrap();
        assert_eq!(load_space_icon(&space), Some(SpaceIcon::Emoji("🪐".into())));

        let reloaded = SpaceRegistry::from_storage(&paths);
        assert_eq!(reloaded.entries().len(), 1);

        registry.clear_space_icon(&space).unwrap();
        assert_eq!(load_space_icon(&space), None);

        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn space_icon_rejects_path_traversal_in_metadata() {
        let dir = std::env::temp_dir().join(format!(
            "happynotes-core-space-trav-{}",
            uuid::Uuid::new_v4().simple()
        ));
        let marker = dir.join(SPACE_MARKER_DIRECTORY);
        fs::create_dir_all(&marker).unwrap();
        fs::write(dir.join("outside.png"), b"nope").unwrap();
        fs::write(
            marker.join(SPACE_METADATA_FILE),
            r#"{"icon":{"kind":"image","file":"../outside.png"}}"#,
        )
        .unwrap();

        assert_eq!(load_space_icon(&dir), None);
        let _ = fs::remove_dir_all(dir);
    }
}
