//! Registry of known Spaces.
//!
//! A Space is a folder that contains a `.happynotes/` directory. The registry is an app-level
//! list (stored next to the session file as `spaces.json`) that remembers which Spaces the user
//! has opened, when, whether they are pinned, and the tabs that were open when the user last
//! left each Space, so switching back restores where they left off.

use std::{
    env, fs,
    path::{Path, PathBuf},
    pin::Pin,
    time::{SystemTime, UNIX_EPOCH},
};

use cxx_qt::CxxQtType;
use cxx_qt_lib::{QList, QMap, QMapPair_QString_QVariant, QString, QUrl, QVariant};
use serde_json::{json, Value};

use crate::local_note::{local_path, path_url, write_file_atomically};
use crate::session::{
    default_session_file_path, parse_window_tabs, serialize_window_tabs, SavedTab,
    SavedWindowTabs,
};

type VariantMap = QMap<QMapPair_QString_QVariant>;

const STORE_VERSION: u64 = 1;
const STORE_FILE_NAME: &str = "spaces.json";
/// The directory whose presence makes a folder a Space.
pub(crate) const SPACE_MARKER_DIRECTORY: &str = ".happynotes";
/// Per-Space metadata file inside `.happynotes/` (stores Space icon, etc.).
const SPACE_METADATA_FILE: &str = "space.json";
const ICON_FILE_PREFIX: &str = "icon-";
const ALLOWED_ICON_EXTENSIONS: &[&str] = &[
    "png", "jpg", "jpeg", "webp", "gif", "svg", "bmp", "heic", "avif", "tif", "tiff",
];
/// Unpinned Spaces beyond this count are forgotten, oldest first.
const MAX_UNPINNED_SPACES: usize = 50;

#[cxx_qt::bridge]
mod ffi {
    unsafe extern "C++" {
        include!("cxx-qt-lib/qstring.h");
        type QString = cxx_qt_lib::QString;
        include!("cxx-qt-lib/qurl.h");
        type QUrl = cxx_qt_lib::QUrl;
        include!("cxx-qt-lib/qvariant.h");
        type QVariant = cxx_qt_lib::QVariant;
    }

    extern "RustQt" {
        #[qobject]
        #[qml_element]
        #[qproperty(i32, revision)]
        type SpaceRegistry = super::SpaceRegistryRust;

        /// Known Spaces as a list of maps: pinned first, then most recently opened first.
        #[qinvokable]
        fn spaces(self: &SpaceRegistry) -> QVariant;

        /// Re-reads `spaces.json` from disk.
        #[qinvokable]
        fn reload(self: Pin<&mut SpaceRegistry>);

        /// Records that a folder was opened: makes it a Space (creating `.happynotes/`) and
        /// moves it to the top of the list.
        #[qinvokable]
        #[cxx_name = "noteOpened"]
        fn note_opened(self: Pin<&mut SpaceRegistry>, folder_url: &QUrl);

        /// Creates `<parent>/<name>/.happynotes/` and registers it.
        /// Returns `{ ok, url }` or `{ ok: false, error }`.
        #[qinvokable]
        #[cxx_name = "createSpace"]
        fn create_space(
            self: Pin<&mut SpaceRegistry>,
            parent_url: &QUrl,
            name: &QString,
        ) -> QVariant;

        #[qinvokable]
        #[cxx_name = "setPinned"]
        fn set_pinned(self: Pin<&mut SpaceRegistry>, folder_url: &QUrl, pinned: bool);

        /// Removes a Space from the list. The folder and its `.happynotes/` are left untouched.
        #[qinvokable]
        fn remove(self: Pin<&mut SpaceRegistry>, folder_url: &QUrl);

        /// Points a (missing) Space at a new folder. Returns an error message, or empty on success.
        #[qinvokable]
        fn relocate(self: Pin<&mut SpaceRegistry>, old_url: &QUrl, new_url: &QUrl) -> QString;

        /// Remembers the tabs (session tabs JSON) open in a Space when a window leaves it.
        #[qinvokable]
        #[cxx_name = "rememberTabs"]
        fn remember_tabs(self: Pin<&mut SpaceRegistry>, folder_url: &QUrl, tabs_json: &QString);

        /// The tabs remembered for a Space, filtered to files that still exist:
        /// `{ tabs: [{ kind, fileUrl, title }], selectedTabIndex }`.
        #[qinvokable]
        #[cxx_name = "savedTabs"]
        fn saved_tabs(self: &SpaceRegistry, folder_url: &QUrl) -> QVariant;

        /// The nearest folder at or above a file that is a Space, or empty.
        #[qinvokable]
        #[cxx_name = "spaceForFile"]
        fn space_for_file(self: &SpaceRegistry, file_url: &QUrl) -> QString;

        /// `{ ok, url, name }` for a readable folder, otherwise `{ ok: false, error }`.
        #[qinvokable]
        #[cxx_name = "validateFolder"]
        fn validate_folder(self: &SpaceRegistry, folder_url: &QUrl) -> QVariant;

        /// Whether two folder URLs refer to the same folder (resolving symlinks).
        #[qinvokable]
        #[cxx_name = "sameFolder"]
        fn same_folder(self: &SpaceRegistry, first: &QUrl, second: &QUrl) -> bool;

        /// Suggested parent folder for a new Space.
        #[qinvokable]
        #[cxx_name = "defaultParentFolder"]
        fn default_parent_folder(self: &SpaceRegistry) -> QString;

        /// A folder path for display, with the home directory shortened to `~`.
        #[qinvokable]
        #[cxx_name = "displayPath"]
        fn display_path_for_url(self: &SpaceRegistry, folder_url: &QUrl) -> QString;

        /// Metadata for a single Space folder: `{ url, name, iconKind, iconValue }`.
        #[qinvokable]
        #[cxx_name = "spaceInfo"]
        fn space_info(self: &SpaceRegistry, folder_url: &QUrl) -> QVariant;

        /// Sets an emoji logo for a Space (stored in `<space>/.happynotes/space.json`).
        /// Returns an error message, or empty string on success.
        #[qinvokable]
        #[cxx_name = "setSpaceEmoji"]
        fn set_space_emoji(
            self: Pin<&mut SpaceRegistry>,
            folder_url: &QUrl,
            emoji: &QString,
        ) -> QString;

        /// Copies a chosen image into `<space>/.happynotes/` and sets it as the Space's logo.
        /// Returns an error message, or empty string on success.
        #[qinvokable]
        #[cxx_name = "setSpaceImage"]
        fn set_space_image(
            self: Pin<&mut SpaceRegistry>,
            folder_url: &QUrl,
            image_url: &QUrl,
        ) -> QString;

        /// Clears any custom emoji or image logo for a Space, reverting to the default icon.
        /// Returns an error message, or empty string on success.
        #[qinvokable]
        #[cxx_name = "clearSpaceIcon"]
        fn clear_space_icon(self: Pin<&mut SpaceRegistry>, folder_url: &QUrl) -> QString;
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
enum SpaceIcon {
    Emoji(String),
    Image(String),
}

#[derive(Debug, Clone, PartialEq, Eq)]
struct SpaceEntry {
    path: PathBuf,
    last_opened_ms: i64,
    pinned: bool,
    tabs: Option<SavedWindowTabs>,
}

pub struct SpaceRegistryRust {
    revision: i32,
    store_path: Option<PathBuf>,
    entries: Vec<SpaceEntry>,
}

impl Default for SpaceRegistryRust {
    fn default() -> Self {
        let store_path = default_store_path();
        let entries = store_path
            .as_deref()
            .map(load_entries)
            .unwrap_or_default();
        Self {
            revision: 0,
            store_path,
            entries,
        }
    }
}

impl ffi::SpaceRegistry {
    fn spaces(&self) -> QVariant {
        let list: QList<QVariant> = sorted_entries(&self.entries)
            .into_iter()
            .filter_map(space_variant)
            .collect();
        QVariant::from(&list)
    }

    fn reload(mut self: Pin<&mut Self>) {
        let entries = self
            .store_path
            .as_deref()
            .map(load_entries)
            .unwrap_or_default();
        self.as_mut().apply(entries, false);
    }

    fn note_opened(mut self: Pin<&mut Self>, folder_url: &QUrl) {
        let Ok(path) = local_path(folder_url) else {
            return;
        };
        if !path.is_dir() {
            return;
        }
        // Read-only folders still open; they just cannot hold app data yet.
        let _ = fs::create_dir_all(path.join(SPACE_MARKER_DIRECTORY));

        let key = canonical(&path);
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
        self.as_mut().apply(entries, true);
    }

    fn create_space(mut self: Pin<&mut Self>, parent_url: &QUrl, name: &QString) -> QVariant {
        let result = local_path(parent_url).and_then(|parent| {
            let name = validate_space_name(&String::from(name))?;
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
            path_url(&target).ok_or_else(|| "The folder path is not valid Unicode.".to_string())
        });

        let mut map = VariantMap::default();
        match result {
            Ok(url) => {
                self.as_mut().note_opened(&QUrl::from(&url));
                map.insert(QString::from("ok"), QVariant::from(&true));
                map.insert(QString::from("url"), QVariant::from(&url));
            }
            Err(error) => {
                map.insert(QString::from("ok"), QVariant::from(&false));
                map.insert(QString::from("error"), QVariant::from(&QString::from(&error)));
            }
        }
        QVariant::from(&map)
    }

    fn set_pinned(mut self: Pin<&mut Self>, folder_url: &QUrl, pinned: bool) {
        let Some(key) = url_key(folder_url) else {
            return;
        };
        let mut entries = self.entries.clone();
        let Some(entry) = entries.iter_mut().find(|entry| canonical(&entry.path) == key) else {
            return;
        };
        if entry.pinned == pinned {
            return;
        }
        entry.pinned = pinned;
        prune(&mut entries);
        self.as_mut().apply(entries, true);
    }

    fn remove(mut self: Pin<&mut Self>, folder_url: &QUrl) {
        let Some(key) = url_key(folder_url) else {
            return;
        };
        let mut entries = self.entries.clone();
        let before = entries.len();
        entries.retain(|entry| canonical(&entry.path) != key);
        if entries.len() != before {
            self.as_mut().apply(entries, true);
        }
    }

    fn relocate(mut self: Pin<&mut Self>, old_url: &QUrl, new_url: &QUrl) -> QString {
        let Some(old_key) = url_key(old_url) else {
            return QString::from("The Space could not be found.");
        };
        let new_path = match local_path(new_url) {
            Ok(path) if path.is_dir() => canonical(&path),
            Ok(_) => return QString::from("The selection is not a folder."),
            Err(error) => return QString::from(&error),
        };
        let _ = fs::create_dir_all(new_path.join(SPACE_MARKER_DIRECTORY));

        let mut entries = self.entries.clone();
        let pinned = entries
            .iter()
            .find(|entry| canonical(&entry.path) == old_key)
            .is_some_and(|entry| entry.pinned);
        entries.retain(|entry| {
            let key = canonical(&entry.path);
            key != old_key && key != new_path
        });
        entries.push(SpaceEntry {
            path: new_path,
            last_opened_ms: now_ms(),
            pinned,
            // Remembered tab paths pointed into the old location.
            tabs: None,
        });
        prune(&mut entries);
        self.as_mut().apply(entries, true);
        QString::default()
    }

    fn remember_tabs(mut self: Pin<&mut Self>, folder_url: &QUrl, tabs_json: &QString) {
        let Some(key) = url_key(folder_url) else {
            return;
        };
        let Some(tabs) = parse_window_tabs(&String::from(tabs_json)) else {
            return;
        };
        let tabs = remembered_tabs(tabs);
        let mut entries = self.entries.clone();
        let Some(entry) = entries.iter_mut().find(|entry| canonical(&entry.path) == key) else {
            return;
        };
        if entry.tabs.as_ref() == Some(&tabs) {
            return;
        }
        entry.tabs = Some(tabs);
        self.as_mut().apply(entries, true);
    }

    fn saved_tabs(&self, folder_url: &QUrl) -> QVariant {
        let tabs = url_key(folder_url)
            .and_then(|key| {
                self.entries
                    .iter()
                    .find(|entry| canonical(&entry.path) == key)
                    .and_then(|entry| entry.tabs.clone())
            })
            .map(existing_tabs)
            .unwrap_or_default();

        let list: QList<QVariant> = tabs
            .tabs
            .iter()
            .map(|tab| {
                let mut map = VariantMap::default();
                map.insert(
                    QString::from("kind"),
                    QVariant::from(&QString::from(tab.kind.as_str())),
                );
                let file_url = tab
                    .path
                    .as_deref()
                    .and_then(|path| path_url(Path::new(path)))
                    .unwrap_or_default();
                map.insert(QString::from("fileUrl"), QVariant::from(&file_url));
                map.insert(
                    QString::from("title"),
                    QVariant::from(&QString::from(tab.title.as_str())),
                );
                QVariant::from(&map)
            })
            .collect();

        let mut map = VariantMap::default();
        map.insert(QString::from("tabs"), QVariant::from(&list));
        let selected = tabs.selected_tab_index.map_or(-1i32, |index| index as i32);
        map.insert(QString::from("selectedTabIndex"), QVariant::from(&selected));
        QVariant::from(&map)
    }

    fn space_for_file(&self, file_url: &QUrl) -> QString {
        let Ok(path) = local_path(file_url) else {
            return QString::default();
        };
        let start = if path.is_dir() { Some(path.as_path()) } else { path.parent() };
        start
            .into_iter()
            .flat_map(Path::ancestors)
            .find(|folder| folder.join(SPACE_MARKER_DIRECTORY).is_dir())
            .and_then(path_url)
            .unwrap_or_default()
    }

    fn validate_folder(&self, folder_url: &QUrl) -> QVariant {
        let result = local_path(folder_url).and_then(|path| {
            let metadata = fs::metadata(&path).map_err(|error| error.to_string())?;
            if !metadata.is_dir() {
                return Err("The selection is not a folder.".to_string());
            }
            fs::read_dir(&path).map_err(|error| error.to_string())?;
            let url = path_url(&path)
                .ok_or_else(|| "The folder path is not valid Unicode.".to_string())?;
            Ok((url, folder_name(&path)))
        });

        let mut map = VariantMap::default();
        match result {
            Ok((url, name)) => {
                map.insert(QString::from("ok"), QVariant::from(&true));
                map.insert(QString::from("url"), QVariant::from(&url));
                map.insert(QString::from("name"), QVariant::from(&QString::from(&name)));
            }
            Err(error) => {
                map.insert(QString::from("ok"), QVariant::from(&false));
                map.insert(QString::from("error"), QVariant::from(&QString::from(&error)));
            }
        }
        QVariant::from(&map)
    }

    fn same_folder(&self, first: &QUrl, second: &QUrl) -> bool {
        match (url_key(first), url_key(second)) {
            (Some(first), Some(second)) => first == second,
            _ => false,
        }
    }

    fn default_parent_folder(&self) -> QString {
        let mut by_recency: Vec<&SpaceEntry> = self.entries.iter().collect();
        by_recency.sort_by(|a, b| b.last_opened_ms.cmp(&a.last_opened_ms));
        let most_recent_parent = by_recency
            .into_iter()
            .find_map(|entry| entry.path.parent().filter(|parent| parent.is_dir()))
            .map(Path::to_path_buf);
        let fallback = || {
            let home = env::var_os("HOME").map(PathBuf::from)?;
            let documents = home.join("Documents");
            Some(if documents.is_dir() { documents } else { home })
        };
        most_recent_parent
            .or_else(fallback)
            .and_then(|path| path_url(&path))
            .unwrap_or_default()
    }

    fn display_path_for_url(&self, folder_url: &QUrl) -> QString {
        local_path(folder_url)
            .map(|path| QString::from(&display_path(&path)))
            .unwrap_or_default()
    }

    fn space_info(&self, folder_url: &QUrl) -> QVariant {
        let mut map = VariantMap::default();
        let Ok(path) = local_path(folder_url) else {
            return QVariant::from(&map);
        };
        let path = canonical(&path);
        let url = path_url(&path).unwrap_or_default();
        let (icon_kind, icon_value) = resolve_space_icon_fields(&path);
        map.insert(QString::from("url"), QVariant::from(&url));
        map.insert(
            QString::from("name"),
            QVariant::from(&QString::from(&folder_name(&path))),
        );
        map.insert(
            QString::from("iconKind"),
            QVariant::from(&QString::from(&icon_kind)),
        );
        map.insert(
            QString::from("iconValue"),
            QVariant::from(&QString::from(&icon_value)),
        );
        QVariant::from(&map)
    }

    fn set_space_emoji(mut self: Pin<&mut Self>, folder_url: &QUrl, emoji: &QString) -> QString {
        let path = match local_path(folder_url) {
            Ok(path) if path.is_dir() => canonical(&path),
            Ok(_) => return QString::from("The Space folder could not be found."),
            Err(error) => return QString::from(&error),
        };
        let raw = String::from(emoji);
        let value = raw.trim();
        if value.is_empty() {
            return QString::from("Enter an emoji for the Space.");
        }
        if value.chars().count() > 16 {
            return QString::from("Space icon text is too long.");
        }
        let icon = SpaceIcon::Emoji(value.to_string());
        if let Err(error) = write_space_metadata_icon(&path, Some(&icon)) {
            return QString::from(&error);
        }
        remove_old_icon_files(&path.join(SPACE_MARKER_DIRECTORY), None);
        self.as_mut().bump_revision();
        QString::default()
    }

    fn set_space_image(
        mut self: Pin<&mut Self>,
        folder_url: &QUrl,
        image_url: &QUrl,
    ) -> QString {
        let space_path = match local_path(folder_url) {
            Ok(path) if path.is_dir() => canonical(&path),
            Ok(_) => return QString::from("The Space folder could not be found."),
            Err(error) => return QString::from(&error),
        };
        let source_path = match local_path(image_url) {
            Ok(path) if path.is_file() => path,
            Ok(_) => return QString::from("The selected image file could not be found."),
            Err(error) => return QString::from(&error),
        };
        let Some(ext) = source_path
            .extension()
            .and_then(|ext| ext.to_str())
            .map(|ext| ext.to_ascii_lowercase())
            .filter(|ext| ALLOWED_ICON_EXTENSIONS.contains(&ext.as_str()))
        else {
            return QString::from("Unsupported image format.");
        };

        let marker_dir = space_path.join(SPACE_MARKER_DIRECTORY);
        if let Err(error) = fs::create_dir_all(&marker_dir) {
            return QString::from(&error.to_string());
        }
        let file_name = format!("{ICON_FILE_PREFIX}{}.{ext}", now_ms());
        let dest_path = marker_dir.join(&file_name);
        if let Err(error) = fs::copy(&source_path, &dest_path) {
            return QString::from(&error.to_string());
        }
        let icon = SpaceIcon::Image(file_name.clone());
        if let Err(error) = write_space_metadata_icon(&space_path, Some(&icon)) {
            let _ = fs::remove_file(&dest_path);
            return QString::from(&error);
        }
        remove_old_icon_files(&marker_dir, Some(&file_name));
        self.as_mut().bump_revision();
        QString::default()
    }

    fn clear_space_icon(mut self: Pin<&mut Self>, folder_url: &QUrl) -> QString {
        let path = match local_path(folder_url) {
            Ok(path) if path.is_dir() => canonical(&path),
            Ok(_) => return QString::from("The Space folder could not be found."),
            Err(error) => return QString::from(&error),
        };
        if let Err(error) = write_space_metadata_icon(&path, None) {
            return QString::from(&error);
        }
        remove_old_icon_files(&path.join(SPACE_MARKER_DIRECTORY), None);
        self.as_mut().bump_revision();
        QString::default()
    }

    fn bump_revision(mut self: Pin<&mut Self>) {
        let next = self.revision.wrapping_add(1);
        self.as_mut().set_revision(next);
    }

    fn apply(mut self: Pin<&mut Self>, entries: Vec<SpaceEntry>, persist: bool) {
        let changed = self.entries != entries;
        self.as_mut().rust_mut().entries = entries;
        if persist && changed {
            self.as_mut().persist();
        }
        if changed {
            self.as_mut().bump_revision();
        }
    }

    fn persist(self: Pin<&mut Self>) {
        let Some(path) = self.store_path.clone() else {
            return;
        };
        let _ = save_entries(&path, &self.entries);
    }
}

fn default_store_path() -> Option<PathBuf> {
    Some(default_session_file_path()?.with_file_name(STORE_FILE_NAME))
}

fn now_ms() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |duration| duration.as_millis().min(i64::MAX as u128) as i64)
}

fn canonical(path: &Path) -> PathBuf {
    fs::canonicalize(path).unwrap_or_else(|_| path.to_path_buf())
}

fn url_key(url: &QUrl) -> Option<PathBuf> {
    local_path(url).ok().map(|path| canonical(&path))
}

fn folder_name(path: &Path) -> String {
    path.file_name()
        .unwrap_or(path.as_os_str())
        .to_string_lossy()
        .into_owned()
}

fn display_path(path: &Path) -> String {
    if let Some(home) = env::var_os("HOME").map(PathBuf::from) {
        if let Ok(rest) = path.strip_prefix(&home) {
            return if rest.as_os_str().is_empty() {
                "~".to_string()
            } else {
                format!("~/{}", rest.display())
            };
        }
    }
    path.display().to_string()
}

fn validate_space_name(raw: &str) -> Result<String, String> {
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

/// Pinned first, then most recently opened first.
fn sorted_entries(entries: &[SpaceEntry]) -> Vec<&SpaceEntry> {
    let mut sorted: Vec<&SpaceEntry> = entries.iter().collect();
    sorted.sort_by(|a, b| {
        b.pinned
            .cmp(&a.pinned)
            .then(b.last_opened_ms.cmp(&a.last_opened_ms))
    });
    sorted
}

fn prune(entries: &mut Vec<SpaceEntry>) {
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

/// Blank and untitled tabs carry no content once a window leaves a Space, so only
/// file-backed tabs are remembered.
fn remembered_tabs(tabs: SavedWindowTabs) -> SavedWindowTabs {
    filter_tabs(tabs, |tab| tab.kind.is_file_backed() && tab.path.is_some())
}

fn existing_tabs(tabs: SavedWindowTabs) -> SavedWindowTabs {
    filter_tabs(tabs, |tab| {
        tab.path
            .as_deref()
            .is_some_and(|path| fs::metadata(path).is_ok_and(|meta| meta.is_file()))
    })
}

/// Keeps the tabs that match `keep`, moving the selection to the nearest kept tab before it.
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

fn load_space_icon(space_dir: &Path) -> Option<SpaceIcon> {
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

fn resolve_space_icon_fields(space_dir: &Path) -> (String, String) {
    match load_space_icon(space_dir) {
        Some(SpaceIcon::Emoji(emoji)) => ("emoji".to_string(), emoji),
        Some(SpaceIcon::Image(file)) => {
            let full = space_dir.join(SPACE_MARKER_DIRECTORY).join(file);
            match path_url(&full) {
                Some(url) => ("image".to_string(), String::from(&url)),
                None => (String::new(), String::new()),
            }
        }
        None => (String::new(), String::new()),
    }
}

fn write_space_metadata_icon(space_dir: &Path, icon: Option<&SpaceIcon>) -> Result<(), String> {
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

    fs::create_dir_all(&marker_dir).map_err(|error| error.to_string())?;
    let mut bytes =
        serde_json::to_vec_pretty(&Value::Object(root)).map_err(|error| error.to_string())?;
    bytes.push(b'\n');
    write_file_atomically(&metadata_path, &bytes)
}

fn remove_old_icon_files(marker_dir: &Path, keep_file: Option<&str>) {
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

fn space_variant(entry: &SpaceEntry) -> Option<QVariant> {
    let url = path_url(&entry.path)?;
    let mut map = VariantMap::default();
    map.insert(QString::from("url"), QVariant::from(&url));
    map.insert(
        QString::from("name"),
        QVariant::from(&QString::from(&folder_name(&entry.path))),
    );
    map.insert(
        QString::from("path"),
        QVariant::from(&QString::from(&display_path(&entry.path))),
    );
    let parent = entry
        .path
        .parent()
        .map(display_path)
        .unwrap_or_default();
    map.insert(QString::from("parentPath"), QVariant::from(&QString::from(&parent)));
    map.insert(QString::from("pinned"), QVariant::from(&entry.pinned));
    let missing = !entry.path.is_dir();
    map.insert(QString::from("missing"), QVariant::from(&missing));
    let last_opened = entry.last_opened_ms as f64;
    map.insert(QString::from("lastOpenedMs"), QVariant::from(&last_opened));
    let (icon_kind, icon_value) = if missing {
        (String::new(), String::new())
    } else {
        resolve_space_icon_fields(&entry.path)
    };
    map.insert(
        QString::from("iconKind"),
        QVariant::from(&QString::from(&icon_kind)),
    );
    map.insert(
        QString::from("iconValue"),
        QVariant::from(&QString::from(&icon_value)),
    );
    Some(QVariant::from(&map))
}

fn load_entries(path: &Path) -> Vec<SpaceEntry> {
    fs::read_to_string(path)
        .ok()
        .and_then(|raw| parse_entries(&raw))
        .unwrap_or_default()
}

fn parse_entries(raw: &str) -> Option<Vec<SpaceEntry>> {
    let value: Value = serde_json::from_str(raw).ok()?;
    let items = value.get("spaces")?.as_array()?;
    let mut entries: Vec<SpaceEntry> = Vec::with_capacity(items.len());
    for item in items {
        let Some(path) = item.get("path").and_then(Value::as_str).filter(|p| !p.is_empty())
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
            last_opened_ms: item.get("lastOpenedMs").and_then(Value::as_i64).unwrap_or(0),
            pinned: item.get("pinned").and_then(Value::as_bool).unwrap_or(false),
            tabs,
        });
    }
    Some(entries)
}

fn save_entries(path: &Path, entries: &[SpaceEntry]) -> Result<(), String> {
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
    if let Some(parent) = path.parent() {
        fs::create_dir_all(parent).map_err(|error| error.to_string())?;
    }
    write_file_atomically(path, &bytes)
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
    fn filtered_selection_follows_kept_tab() {
        let tabs = SavedWindowTabs {
            tabs: vec![
                tab(SavedTabKind::Empty, None),
                tab(SavedTabKind::Note, Some("/a.md")),
                tab(SavedTabKind::Note, Some("/b.md")),
            ],
            selected_tab_index: Some(2),
        };
        assert_eq!(remembered_tabs(tabs).selected_tab_index, Some(1));
    }

    #[test]
    fn filtered_selection_falls_back_to_first_kept_tab() {
        let tabs = SavedWindowTabs {
            tabs: vec![tab(SavedTabKind::Empty, None), tab(SavedTabKind::Note, Some("/a.md"))],
            selected_tab_index: Some(0),
        };
        assert_eq!(remembered_tabs(tabs).selected_tab_index, Some(0));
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
    fn entries_round_trip_through_json() {
        let mut original = entry("/notes", 42, true);
        original.tabs = Some(SavedWindowTabs {
            tabs: vec![tab(SavedTabKind::Note, Some("/notes/a.md"))],
            selected_tab_index: Some(0),
        });
        let dir = env::temp_dir().join(format!("happynotes-spaces-{}", uuid::Uuid::new_v4()));
        fs::create_dir_all(&dir).unwrap();
        let path = dir.join(STORE_FILE_NAME);
        let raw = serde_json::to_string(&json!({
            "version": 1,
            "spaces": [{
                "path": "/notes",
                "lastOpenedMs": 42,
                "pinned": true,
                "tabs": serde_json::from_str::<Value>(
                    &serialize_window_tabs(original.tabs.as_ref().unwrap())
                ).unwrap(),
            }],
        }))
        .unwrap();
        fs::write(&path, raw).unwrap();
        assert_eq!(load_entries(&path), vec![original]);
        let _ = fs::remove_dir_all(dir);
    }

    #[test]
    fn space_names_reject_path_separators() {
        assert!(validate_space_name("  ").is_err());
        assert!(validate_space_name("a/b").is_err());
        assert!(validate_space_name("..").is_err());
        assert_eq!(validate_space_name("  Journal ").unwrap(), "Journal");
    }

    #[test]
    fn space_icon_emoji_and_image_round_trip_and_cleanup() {
        let dir = env::temp_dir().join(format!("happynotes-space-icon-{}", uuid::Uuid::new_v4()));
        fs::create_dir_all(dir.join(SPACE_MARKER_DIRECTORY)).unwrap();

        assert_eq!(load_space_icon(&dir), None);

        write_space_metadata_icon(&dir, Some(&SpaceIcon::Emoji("🪐".to_string()))).unwrap();
        assert_eq!(load_space_icon(&dir), Some(SpaceIcon::Emoji("🪐".to_string())));

        let marker = dir.join(SPACE_MARKER_DIRECTORY);
        let first_img = marker.join("icon-100.png");
        let second_img = marker.join("icon-200.png");
        fs::write(&first_img, b"img1").unwrap();
        fs::write(&second_img, b"img2").unwrap();
        write_space_metadata_icon(&dir, Some(&SpaceIcon::Image("icon-200.png".to_string()))).unwrap();
        remove_old_icon_files(&marker, Some("icon-200.png"));

        assert!(!first_img.exists());
        assert!(second_img.exists());
        assert_eq!(
            load_space_icon(&dir),
            Some(SpaceIcon::Image("icon-200.png".to_string()))
        );

        // Clearing removes metadata file when empty and deletes icon files.
        write_space_metadata_icon(&dir, None).unwrap();
        remove_old_icon_files(&marker, None);
        assert_eq!(load_space_icon(&dir), None);
        assert!(!second_img.exists());
        assert!(!marker.join(SPACE_METADATA_FILE).exists());

        let _ = fs::remove_dir_all(dir);
    }

    #[test]
    fn space_icon_rejects_path_traversal_in_metadata() {
        let dir = env::temp_dir().join(format!("happynotes-space-trav-{}", uuid::Uuid::new_v4()));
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
