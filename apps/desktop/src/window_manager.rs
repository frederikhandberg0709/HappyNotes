use std::{
    collections::{BTreeMap, HashMap},
    fs,
    path::{Path, PathBuf},
    pin::Pin,
};

use cxx_qt::CxxQtType;
use cxx_qt_lib::{QList, QMap, QMapPair_QString_QVariant, QString, QUrl, QVariant};

use crate::local_note::{local_path, path_url};
use crate::session::{
    default_session_file_path, load_session_from_path, normalize_layout_mode, parse_window_panels,
    parse_window_tabs, resolve_restorable_session, save_session_to_path, SavedSession, SavedTab,
    SavedWindow, SavedWindowGeometry, SavedWindowPanels, SavedWindowTabs, SESSION_VERSION,
};

type VariantMap = QMap<QMapPair_QString_QVariant>;

#[cxx_qt::bridge]
mod ffi {
    unsafe extern "C++" {
        include!("cxx-qt-lib/qstring.h");
        type QString = cxx_qt_lib::QString;
        include!("cxx-qt-lib/qurl.h");
        type QUrl = cxx_qt_lib::QUrl;
        include!("cxx-qt-lib/qvariant.h");
        type QVariant = cxx_qt_lib::QVariant;

        include!("app_lifecycle.h");
        #[cxx_name = "registerAppLifecycleQmlTypes"]
        fn register_app_lifecycle_qml_types();

        include!("appearance_settings.h");
        #[cxx_name = "registerAppearanceSettingsQmlType"]
        fn register_appearance_settings_qml_type();

        include!("markdown_editor_settings.h");
        #[cxx_name = "registerMarkdownEditorSettingsQmlType"]
        fn register_markdown_editor_settings_qml_type();

        include!("general_settings.h");
        #[cxx_name = "registerGeneralSettingsQmlType"]
        fn register_general_settings_qml_type();

        include!("macos_window_menu.h");
        #[cxx_name = "installNativeMacOSWindowMenu"]
        fn install_native_macos_window_menu();
        #[cxx_name = "syncNativeMacOSWindowMenu"]
        fn sync_native_macos_window_menu();
    }

    extern "RustQt" {
        #[qobject]
        #[qml_element]
        #[qproperty(i32, revision)]
        type WindowManager = super::WindowManagerRust;

        #[qinvokable]
        #[cxx_name = "registerWindow"]
        fn register_window(self: Pin<&mut WindowManager>, folder_url: &QUrl) -> QVariant;

        #[qinvokable]
        #[cxx_name = "setWindowFolder"]
        fn set_window_folder(
            self: Pin<&mut WindowManager>,
            window_id: i32,
            folder_url: &QUrl,
        ) -> bool;

        #[qinvokable]
        #[cxx_name = "setWindowTitle"]
        fn set_window_title(
            self: Pin<&mut WindowManager>,
            window_id: i32,
            title: &QString,
        ) -> bool;

        #[qinvokable]
        #[cxx_name = "setActiveWindow"]
        fn set_active_window(self: Pin<&mut WindowManager>, window_id: i32) -> bool;

        #[qinvokable]
        #[cxx_name = "unregisterWindow"]
        fn unregister_window(self: Pin<&mut WindowManager>, window_id: i32) -> bool;

        #[qinvokable]
        #[cxx_name = "folderForWindow"]
        fn folder_for_window(self: &WindowManager, window_id: i32) -> QString;

        #[qinvokable]
        #[cxx_name = "activeWindowId"]
        fn active_window_id(self: &WindowManager) -> i32;

        #[qinvokable]
        #[cxx_name = "activeWindowFolder"]
        fn active_window_folder(self: &WindowManager) -> QString;

        #[qinvokable]
        #[cxx_name = "windowCount"]
        fn window_count(self: &WindowManager) -> i32;

        #[qinvokable]
        #[cxx_name = "windowCountForFolder"]
        fn window_count_for_folder(self: &WindowManager, folder_url: &QUrl) -> i32;

        #[qinvokable]
        #[cxx_name = "openFolders"]
        fn open_folders(self: &WindowManager) -> QVariant;

        #[qinvokable]
        #[cxx_name = "setLaunchWindowOpen"]
        fn set_launch_window_open(self: Pin<&mut WindowManager>, open: bool);

        #[qinvokable]
        #[cxx_name = "setLaunchWindowActive"]
        fn set_launch_window_active(self: Pin<&mut WindowManager>, active: bool);

        #[qinvokable]
        #[cxx_name = "setLaunchWindowTitle"]
        fn set_launch_window_title(self: Pin<&mut WindowManager>, title: &QString);

        #[qinvokable]
        #[cxx_name = "isLaunchWindowOpen"]
        fn is_launch_window_open(self: &WindowManager) -> bool;

        #[qinvokable]
        #[cxx_name = "windowMenuEntries"]
        fn window_menu_entries(self: &WindowManager) -> QVariant;

        #[qinvokable]
        #[cxx_name = "nextWindowTarget"]
        fn next_window_target(
            self: &WindowManager,
            current_window_id: i32,
            current_is_launch: bool,
        ) -> QVariant;

        #[qinvokable]
        #[cxx_name = "validateFolder"]
        fn validate_folder(self: &WindowManager, folder_url: &QUrl) -> QVariant;

        #[qinvokable]
        #[cxx_name = "syncNativeWindowMenu"]
        fn sync_native_window_menu(self: &WindowManager);

        #[qinvokable]
        #[cxx_name = "loadRestorableSession"]
        fn load_restorable_session(self: &WindowManager) -> QVariant;

        #[qinvokable]
        #[cxx_name = "setRestoringSession"]
        fn set_restoring_session(self: Pin<&mut WindowManager>, restoring: bool);

        #[qinvokable]
        #[cxx_name = "setWindowTabs"]
        fn set_window_tabs(
            self: Pin<&mut WindowManager>,
            window_id: i32,
            tabs_json: &QString,
        ) -> bool;

        #[qinvokable]
        #[cxx_name = "setWindowSidebarShown"]
        fn set_window_sidebar_shown(self: Pin<&mut WindowManager>, window_id: i32, shown: bool);

        #[qinvokable]
        #[cxx_name = "setWindowPanels"]
        fn set_window_panels(
            self: Pin<&mut WindowManager>,
            window_id: i32,
            panels_json: &QString,
            persist_now: bool,
        ) -> bool;

        #[qinvokable]
        #[cxx_name = "setWindowGeometry"]
        fn set_window_geometry(
            self: Pin<&mut WindowManager>,
            window_id: i32,
            has_geometry: bool,
            x: i32,
            y: i32,
            width: i32,
            height: i32,
            persist_now: bool,
        ) -> bool;

        #[qinvokable]
        #[cxx_name = "setEditorLayoutMode"]
        fn set_editor_layout_mode(self: Pin<&mut WindowManager>, mode: &QString);

        #[qinvokable]
        #[cxx_name = "beginQuit"]
        fn begin_quit(self: Pin<&mut WindowManager>);

        #[qinvokable]
        #[cxx_name = "cancelQuit"]
        fn cancel_quit(self: Pin<&mut WindowManager>);

        #[qinvokable]
        #[cxx_name = "isQuitting"]
        fn is_quitting(self: &WindowManager) -> bool;

        #[qinvokable]
        #[cxx_name = "persistSessionNow"]
        fn persist_session_now(self: &WindowManager);
    }
}

pub fn install_native_window_menu() {
    ffi::install_native_macos_window_menu();
}

pub fn register_app_lifecycle_qml_types() {
    ffi::register_app_lifecycle_qml_types();
}

pub fn register_appearance_settings_qml_type() {
    ffi::register_appearance_settings_qml_type();
}

pub fn register_markdown_editor_settings_qml_type() {
    ffi::register_markdown_editor_settings_qml_type();
}

pub fn register_general_settings_qml_type() {
    ffi::register_general_settings_qml_type();
}

pub struct WindowManagerRust {
    revision: i32,
    registry: WindowRegistry,
}

impl Default for WindowManagerRust {
    fn default() -> Self {
        Self {
            revision: 0,
            registry: WindowRegistry::with_session_path(default_session_file_path()),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
struct FolderBinding {
    url: String,
    path: PathBuf,
    key: PathBuf,
}

#[derive(Debug, Clone, PartialEq, Eq)]
struct WindowRecord {
    id: u64,
    folder: Option<FolderBinding>,
    title: String,
    tabs: Vec<SavedTab>,
    selected_tab_index: Option<usize>,
    geometry: Option<SavedWindowGeometry>,
    sidebar_shown: bool,
    panels: SavedWindowPanels,
}

#[derive(Debug, Clone, PartialEq, Eq)]
struct WindowMenuEntry {
    window_id: u64,
    is_launch: bool,
    title: String,
    active: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
struct RegisteredWindow {
    id: u64,
    folder_url: String,
    cascade_step: i32,
}

#[derive(Debug)]
struct WindowRegistry {
    next_id: u64,
    cascade_counter: u64,
    windows: BTreeMap<u64, WindowRecord>,
    folder_to_windows: HashMap<PathBuf, Vec<u64>>,
    active_window_id: Option<u64>,
    launch_window_open: bool,
    launch_window_active: bool,
    launch_window_title: String,
    editor_layout_mode: String,
    restoring_session: bool,
    quitting: bool,
    session_path: Option<PathBuf>,
}

impl Default for WindowRegistry {
    fn default() -> Self {
        Self {
            next_id: 0,
            cascade_counter: 0,
            windows: BTreeMap::new(),
            folder_to_windows: HashMap::new(),
            active_window_id: None,
            launch_window_open: false,
            launch_window_active: false,
            launch_window_title: String::new(),
            editor_layout_mode: "page".into(),
            restoring_session: false,
            quitting: false,
            session_path: None,
        }
    }
}

impl WindowRegistry {
    fn with_session_path(session_path: Option<PathBuf>) -> Self {
        Self {
            session_path,
            ..Self::default()
        }
    }

    fn persist_if_live(&self) {
        if self.restoring_session || self.quitting {
            return;
        }
        self.persist_now();
    }

    fn persist_now(&self) {
        let Some(ref path) = self.session_path else {
            return;
        };
        let session = self.build_session();
        let _ = save_session_to_path(path, &session);
    }

    fn load_restorable_session(&self) -> SavedSession {
        let Some(ref path) = self.session_path else {
            return SavedSession::default();
        };
        let Some(saved) = load_session_from_path(path) else {
            return SavedSession::default();
        };
        resolve_restorable_session(saved)
    }

    fn build_session(&self) -> SavedSession {
        let mut windows = Vec::with_capacity(self.windows.len());
        let mut active_window_index = None;

        for record in self.windows.values() {
            let idx = windows.len();
            if self.active_window_id == Some(record.id) {
                active_window_index = Some(idx);
            }
            windows.push(SavedWindow {
                folder_path: record
                    .folder
                    .as_ref()
                    .and_then(|binding| binding.path.to_str().map(ToString::to_string)),
                tabs: record.tabs.clone(),
                selected_tab_index: record.selected_tab_index,
                geometry: record.geometry.clone(),
                sidebar_shown: record.sidebar_shown,
                panels: record.panels.clone(),
            });
        }

        SavedSession {
            version: SESSION_VERSION,
            editor_layout_mode: normalize_layout_mode(&self.editor_layout_mode),
            active_window_index,
            windows,
        }
    }

    fn set_restoring_session(&mut self, restoring: bool) {
        let was_restoring = self.restoring_session;
        self.restoring_session = restoring;
        if was_restoring && !restoring {
            self.persist_if_live();
        }
    }

    fn set_window_tabs(&mut self, window_id: u64, tabs: SavedWindowTabs) -> Option<bool> {
        let record = self.windows.get_mut(&window_id)?;
        if record.tabs == tabs.tabs && record.selected_tab_index == tabs.selected_tab_index {
            return Some(false);
        }
        record.tabs = tabs.tabs;
        record.selected_tab_index = tabs.selected_tab_index;
        self.persist_if_live();
        Some(true)
    }

    fn set_window_geometry(
        &mut self,
        window_id: u64,
        geometry: Option<SavedWindowGeometry>,
        persist_now: bool,
    ) -> Option<bool> {
        let valid_geometry = geometry.filter(SavedWindowGeometry::is_valid);
        let record = self.windows.get_mut(&window_id)?;
        if record.geometry == valid_geometry {
            return Some(false);
        }
        record.geometry = valid_geometry;
        if persist_now {
            self.persist_if_live();
        }
        Some(true)
    }

    fn set_window_sidebar_shown(&mut self, window_id: u64, shown: bool) {
        let Some(record) = self.windows.get_mut(&window_id) else {
            return;
        };
        if record.sidebar_shown == shown {
            return;
        }
        record.sidebar_shown = shown;
        self.persist_if_live();
    }

    fn set_window_panels(
        &mut self,
        window_id: u64,
        panels: SavedWindowPanels,
        persist_now: bool,
    ) -> Option<bool> {
        let normalized = panels.normalized();
        let record = self.windows.get_mut(&window_id)?;
        if record.panels == normalized {
            return Some(false);
        }
        record.panels = normalized;
        if persist_now {
            self.persist_if_live();
        }
        Some(true)
    }

    fn set_editor_layout_mode(&mut self, mode: &str) -> bool {
        let normalized = normalize_layout_mode(mode);
        if self.editor_layout_mode == normalized {
            return false;
        }
        self.editor_layout_mode = normalized;
        self.persist_if_live();
        true
    }

    fn begin_quit(&mut self) {
        self.quitting = true;
        self.persist_now();
    }

    fn cancel_quit(&mut self) {
        if self.quitting {
            self.quitting = false;
            self.persist_if_live();
        }
    }

    fn is_quitting(&self) -> bool {
        self.quitting
    }

    fn register_window(&mut self, folder: Option<FolderBinding>) -> RegisteredWindow {
        self.next_id += 1;
        let id = self.next_id;
        let cascade_step = (self.cascade_counter % 8) as i32;
        self.cascade_counter += 1;

        let folder_url = folder
            .as_ref()
            .map(|binding| binding.url.clone())
            .unwrap_or_default();

        if let Some(binding) = folder.as_ref() {
            self.folder_to_windows
                .entry(binding.key.clone())
                .or_default()
                .push(id);
        }

        self.windows.insert(
            id,
            WindowRecord {
                id,
                folder,
                title: String::new(),
                tabs: Vec::new(),
                selected_tab_index: None,
                geometry: None,
                sidebar_shown: true,
                panels: SavedWindowPanels::default(),
            },
        );
        self.active_window_id = Some(id);
        self.launch_window_active = false;
        self.persist_if_live();

        RegisteredWindow {
            id,
            folder_url,
            cascade_step,
        }
    }

    fn set_window_folder(&mut self, window_id: u64, folder: Option<FolderBinding>) -> bool {
        let Some(record) = self.windows.get_mut(&window_id) else {
            return false;
        };

        if let Some(previous) = record.folder.take() {
            remove_window_from_folder(&mut self.folder_to_windows, &previous.key, window_id);
        }

        if let Some(binding) = folder.as_ref() {
            let ids = self
                .folder_to_windows
                .entry(binding.key.clone())
                .or_default();
            if !ids.contains(&window_id) {
                ids.push(window_id);
            }
        }

        record.folder = folder;
        self.persist_if_live();
        true
    }

    fn set_window_title(&mut self, window_id: u64, title: String) -> Option<bool> {
        let record = self.windows.get_mut(&window_id)?;
        if record.title == title {
            return Some(false);
        }
        record.title = title;
        Some(true)
    }

    fn set_active_window(&mut self, window_id: u64) -> Option<bool> {
        if !self.windows.contains_key(&window_id) {
            return None;
        }
        let changed = self.active_window_id != Some(window_id) || self.launch_window_active;
        self.active_window_id = Some(window_id);
        self.launch_window_active = false;
        if changed {
            self.persist_if_live();
        }
        Some(changed)
    }

    fn unregister_window(&mut self, window_id: u64) -> bool {
        let Some(removed) = self.windows.remove(&window_id) else {
            return false;
        };

        if let Some(binding) = removed.folder {
            remove_window_from_folder(&mut self.folder_to_windows, &binding.key, window_id);
        }

        if self.active_window_id == Some(window_id) {
            self.active_window_id = self.windows.keys().next_back().copied();
        }
        self.persist_if_live();
        true
    }

    fn folder_for_window(&self, window_id: u64) -> Option<&str> {
        self.windows
            .get(&window_id)
            .and_then(|record| record.folder.as_ref())
            .map(|binding| binding.url.as_str())
    }

    fn active_window_id(&self) -> Option<u64> {
        self.active_window_id
    }

    fn active_window_folder(&self) -> Option<&str> {
        self.active_window_id
            .and_then(|id| self.folder_for_window(id))
    }

    fn window_count(&self) -> usize {
        self.windows.len()
    }

    fn window_count_for_folder(&self, folder_key: &Path) -> usize {
        self.folder_to_windows
            .get(folder_key)
            .map_or(0, Vec::len)
    }

    fn open_folders(&self) -> Vec<String> {
        let mut seen = Vec::new();
        let mut keys = Vec::new();
        for record in self.windows.values() {
            if let Some(binding) = record.folder.as_ref() {
                if !keys.contains(&binding.key) {
                    keys.push(binding.key.clone());
                    seen.push(binding.url.clone());
                }
            }
        }
        seen
    }

    fn set_launch_window_open(&mut self, open: bool) -> bool {
        let prev_open = self.launch_window_open;
        let prev_active = self.launch_window_active;
        self.launch_window_open = open;
        if !open {
            self.launch_window_active = false;
        }
        prev_open != self.launch_window_open || prev_active != self.launch_window_active
    }

    fn set_launch_window_active(&mut self, active: bool) -> bool {
        let next = active && self.launch_window_open;
        if self.launch_window_active == next {
            return false;
        }
        self.launch_window_active = next;
        true
    }

    fn set_launch_window_title(&mut self, title: String) -> bool {
        if self.launch_window_title == title {
            return false;
        }
        self.launch_window_title = title;
        self.launch_window_open
    }

    fn is_launch_window_open(&self) -> bool {
        self.launch_window_open
    }

    fn window_menu_entries(&self) -> Vec<WindowMenuEntry> {
        let mut entries = Vec::with_capacity(self.windows.len() + usize::from(self.launch_window_open));
        for record in self.windows.values() {
            let title = if record.title.is_empty() {
                "Notes".to_string()
            } else {
                record.title.clone()
            };
            entries.push(WindowMenuEntry {
                window_id: record.id,
                is_launch: false,
                title,
                active: !self.launch_window_active && self.active_window_id == Some(record.id),
            });
        }
        if self.launch_window_open {
            let title = if self.launch_window_title.is_empty() {
                "Notes".to_string()
            } else {
                self.launch_window_title.clone()
            };
            entries.push(WindowMenuEntry {
                window_id: 0,
                is_launch: true,
                title,
                active: self.launch_window_active,
            });
        }
        entries
    }

    fn next_window_target(
        &self,
        current_window_id: u64,
        current_is_launch: bool,
    ) -> Option<(u64, bool)> {
        let entries = self.window_menu_entries();
        if entries.len() < 2 {
            return None;
        }
        let current_index = entries.iter().position(|entry| {
            entry.is_launch == current_is_launch
                && (current_is_launch || entry.window_id == current_window_id)
        });
        let next_index = match current_index {
            Some(index) => (index + 1) % entries.len(),
            None => 0,
        };
        let target = &entries[next_index];
        Some((target.window_id, target.is_launch))
    }
}

fn remove_window_from_folder(
    folder_to_windows: &mut HashMap<PathBuf, Vec<u64>>,
    key: &Path,
    window_id: u64,
) {
    if let Some(ids) = folder_to_windows.get_mut(key) {
        ids.retain(|&id| id != window_id);
        if ids.is_empty() {
            folder_to_windows.remove(key);
        }
    }
}

fn canonical_folder_key(path: &Path) -> PathBuf {
    fs::canonicalize(path).unwrap_or_else(|_| path.to_path_buf())
}

fn folder_binding_from_url(url: &QUrl) -> Option<FolderBinding> {
    let path = local_path(url).ok()?;
    let encoded_url = path_url(&path).map(|u| String::from(&u))?;
    let key = canonical_folder_key(&path);
    Some(FolderBinding {
        url: encoded_url,
        path,
        key,
    })
}

fn validate_local_folder(path: &Path) -> Result<String, String> {
    let metadata = fs::metadata(path).map_err(|error| error.to_string())?;
    if !metadata.is_dir() {
        return Err("The selection is not a folder.".into());
    }
    fs::read_dir(path).map_err(|error| error.to_string())?;
    let name = path
        .file_name()
        .unwrap_or(path.as_os_str())
        .to_string_lossy()
        .into_owned();
    Ok(name)
}

impl ffi::WindowManager {
    fn bump_revision(mut self: Pin<&mut Self>) {
        let next = self.revision().wrapping_add(1);
        self.as_mut().set_revision(next);
    }

    fn register_window(mut self: Pin<&mut Self>, folder_url: &QUrl) -> QVariant {
        let binding = folder_binding_from_url(folder_url);
        let registered = self.as_mut().rust_mut().registry.register_window(binding);
        self.as_mut().bump_revision();

        let mut map = VariantMap::default();
        let id = registered.id as i32;
        map.insert(QString::from("windowId"), QVariant::from(&id));
        map.insert(
            QString::from("folderUrl"),
            QVariant::from(&QString::from(registered.folder_url.as_str())),
        );
        map.insert(
            QString::from("cascadeStep"),
            QVariant::from(&registered.cascade_step),
        );
        QVariant::from(&map)
    }

    fn set_window_folder(mut self: Pin<&mut Self>, window_id: i32, folder_url: &QUrl) -> bool {
        let Ok(id) = u64::try_from(window_id) else {
            return false;
        };
        let binding = folder_binding_from_url(folder_url);
        self.as_mut()
            .rust_mut()
            .registry
            .set_window_folder(id, binding)
    }

    fn set_window_title(mut self: Pin<&mut Self>, window_id: i32, title: &QString) -> bool {
        let Ok(id) = u64::try_from(window_id) else {
            return false;
        };
        let Some(changed) = self
            .as_mut()
            .rust_mut()
            .registry
            .set_window_title(id, String::from(title))
        else {
            return false;
        };
        if changed {
            self.as_mut().bump_revision();
        }
        true
    }

    fn set_active_window(mut self: Pin<&mut Self>, window_id: i32) -> bool {
        let Ok(id) = u64::try_from(window_id) else {
            return false;
        };
        let Some(changed) = self.as_mut().rust_mut().registry.set_active_window(id) else {
            return false;
        };
        if changed {
            self.as_mut().bump_revision();
        }
        true
    }

    fn unregister_window(mut self: Pin<&mut Self>, window_id: i32) -> bool {
        let Ok(id) = u64::try_from(window_id) else {
            return false;
        };
        let removed = self.as_mut().rust_mut().registry.unregister_window(id);
        if removed {
            self.as_mut().bump_revision();
        }
        removed
    }

    fn folder_for_window(&self, window_id: i32) -> QString {
        let Ok(id) = u64::try_from(window_id) else {
            return QString::default();
        };
        self.registry
            .folder_for_window(id)
            .map_or_else(QString::default, QString::from)
    }

    fn active_window_id(&self) -> i32 {
        self.registry.active_window_id().unwrap_or(0) as i32
    }

    fn active_window_folder(&self) -> QString {
        self.registry
            .active_window_folder()
            .map_or_else(QString::default, QString::from)
    }

    fn window_count(&self) -> i32 {
        self.registry.window_count() as i32
    }

    fn window_count_for_folder(&self, folder_url: &QUrl) -> i32 {
        let Some(binding) = folder_binding_from_url(folder_url) else {
            return 0;
        };
        self.registry.window_count_for_folder(&binding.key) as i32
    }

    fn open_folders(&self) -> QVariant {
        let folders: QList<QVariant> = self
            .registry
            .open_folders()
            .into_iter()
            .map(|url| QVariant::from(&QString::from(url.as_str())))
            .collect();
        QVariant::from(&folders)
    }

    fn set_launch_window_open(mut self: Pin<&mut Self>, open: bool) {
        let changed = self
            .as_mut()
            .rust_mut()
            .registry
            .set_launch_window_open(open);
        if changed {
            self.as_mut().bump_revision();
        }
    }

    fn set_launch_window_active(mut self: Pin<&mut Self>, active: bool) {
        let changed = self
            .as_mut()
            .rust_mut()
            .registry
            .set_launch_window_active(active);
        if changed {
            self.as_mut().bump_revision();
        }
    }

    fn set_launch_window_title(mut self: Pin<&mut Self>, title: &QString) {
        let changed = self
            .as_mut()
            .rust_mut()
            .registry
            .set_launch_window_title(String::from(title));
        if changed {
            self.as_mut().bump_revision();
        }
    }

    fn is_launch_window_open(&self) -> bool {
        self.registry.is_launch_window_open()
    }

    fn window_menu_entries(&self) -> QVariant {
        let entries: QList<QVariant> = self
            .registry
            .window_menu_entries()
            .into_iter()
            .map(|entry| {
                let mut map = VariantMap::default();
                let window_id = entry.window_id as i32;
                map.insert(QString::from("windowId"), QVariant::from(&window_id));
                map.insert(QString::from("isLaunch"), QVariant::from(&entry.is_launch));
                map.insert(
                    QString::from("title"),
                    QVariant::from(&QString::from(entry.title.as_str())),
                );
                map.insert(QString::from("active"), QVariant::from(&entry.active));
                QVariant::from(&map)
            })
            .collect();
        QVariant::from(&entries)
    }

    fn next_window_target(&self, current_window_id: i32, current_is_launch: bool) -> QVariant {
        let mut map = VariantMap::default();
        let current_id = u64::try_from(current_window_id).unwrap_or(0);
        match self
            .registry
            .next_window_target(current_id, current_is_launch)
        {
            Some((window_id, is_launch)) => {
                let found = true;
                let id = window_id as i32;
                map.insert(QString::from("found"), QVariant::from(&found));
                map.insert(QString::from("windowId"), QVariant::from(&id));
                map.insert(QString::from("isLaunch"), QVariant::from(&is_launch));
            }
            None => {
                let found = false;
                map.insert(QString::from("found"), QVariant::from(&found));
            }
        }
        QVariant::from(&map)
    }

    fn validate_folder(&self, folder_url: &QUrl) -> QVariant {
        let mut map = VariantMap::default();
        let result = local_path(folder_url).and_then(|path| {
            let name = validate_local_folder(&path)?;
            let encoded_url = path_url(&path)
                .ok_or_else(|| "The folder path is not valid Unicode.".to_string())?;
            Ok((encoded_url, name))
        });

        match result {
            Ok((url, name)) => {
                let ok = true;
                map.insert(QString::from("ok"), QVariant::from(&ok));
                map.insert(QString::from("url"), QVariant::from(&url));
                map.insert(
                    QString::from("name"),
                    QVariant::from(&QString::from(name.as_str())),
                );
            }
            Err(error) => {
                let ok = false;
                map.insert(QString::from("ok"), QVariant::from(&ok));
                map.insert(
                    QString::from("error"),
                    QVariant::from(&QString::from(error.as_str())),
                );
            }
        }
        QVariant::from(&map)
    }

    fn sync_native_window_menu(&self) {
        ffi::sync_native_macos_window_menu();
    }

    fn load_restorable_session(&self) -> QVariant {
        let session = self.registry.load_restorable_session();
        let mut root = VariantMap::default();
        root.insert(
            QString::from("editorLayoutMode"),
            QVariant::from(&QString::from(session.editor_layout_mode.as_str())),
        );
        let active_idx = session
            .active_window_index
            .map_or(-1i32, |idx| idx as i32);
        root.insert(
            QString::from("activeWindowIndex"),
            QVariant::from(&active_idx),
        );

        let windows_list: QList<QVariant> = session
            .windows
            .iter()
            .map(|win| {
                let mut win_map = VariantMap::default();
                let folder_url = win
                    .folder_path
                    .as_ref()
                    .and_then(|p| path_url(Path::new(p)))
                    .unwrap_or_default();
                win_map.insert(QString::from("folderUrl"), QVariant::from(&folder_url));
                win_map.insert(
                    QString::from("sidebarShown"),
                    QVariant::from(&win.sidebar_shown),
                );

                let selected_tab_index = win
                    .selected_tab_index
                    .map_or(-1i32, |idx| idx as i32);
                win_map.insert(
                    QString::from("selectedTabIndex"),
                    QVariant::from(&selected_tab_index),
                );

                let tabs_list: QList<QVariant> = win
                    .tabs
                    .iter()
                    .map(|tab| {
                        let mut tab_map = VariantMap::default();
                        tab_map.insert(
                            QString::from("kind"),
                            QVariant::from(&QString::from(tab.kind.as_str())),
                        );
                        let file_url = tab
                            .path
                            .as_ref()
                            .and_then(|p| path_url(Path::new(p)))
                            .unwrap_or_default();
                        tab_map.insert(QString::from("fileUrl"), QVariant::from(&file_url));
                        tab_map.insert(
                            QString::from("title"),
                            QVariant::from(&QString::from(tab.title.as_str())),
                        );
                        QVariant::from(&tab_map)
                    })
                    .collect();
                win_map.insert(QString::from("tabs"), QVariant::from(&tabs_list));

                let has_geometry = win.geometry.is_some();
                win_map.insert(
                    QString::from("hasGeometry"),
                    QVariant::from(&has_geometry),
                );
                if let Some(ref g) = win.geometry {
                    win_map.insert(QString::from("x"), QVariant::from(&g.x));
                    win_map.insert(QString::from("y"), QVariant::from(&g.y));
                    win_map.insert(QString::from("width"), QVariant::from(&g.width));
                    win_map.insert(QString::from("height"), QVariant::from(&g.height));
                }

                let mut panels_map = VariantMap::default();
                panels_map.insert(
                    QString::from("explorerOpen"),
                    QVariant::from(&win.panels.explorer_open),
                );
                panels_map.insert(
                    QString::from("explorerDockSide"),
                    QVariant::from(&QString::from(win.panels.explorer_dock_side.as_str())),
                );
                panels_map.insert(
                    QString::from("attachmentsOpen"),
                    QVariant::from(&win.panels.attachments_open),
                );
                panels_map.insert(
                    QString::from("attachmentsDockSide"),
                    QVariant::from(&QString::from(win.panels.attachments_dock_side.as_str())),
                );
                panels_map.insert(
                    QString::from("searchOpen"),
                    QVariant::from(&win.panels.search_open),
                );
                panels_map.insert(
                    QString::from("searchDockSide"),
                    QVariant::from(&QString::from(win.panels.search_dock_side.as_str())),
                );
                panels_map.insert(
                    QString::from("outlineOpen"),
                    QVariant::from(&win.panels.outline_open),
                );
                panels_map.insert(
                    QString::from("outlineDockSide"),
                    QVariant::from(&QString::from(win.panels.outline_dock_side.as_str())),
                );
                panels_map.insert(
                    QString::from("globalSearchOpen"),
                    QVariant::from(&win.panels.global_search_open),
                );
                panels_map.insert(
                    QString::from("globalSearchDockSide"),
                    QVariant::from(&QString::from(win.panels.global_search_dock_side.as_str())),
                );
                panels_map.insert(
                    QString::from("bookmarksOpen"),
                    QVariant::from(&win.panels.bookmarks_open),
                );
                panels_map.insert(
                    QString::from("bookmarksDockSide"),
                    QVariant::from(&QString::from(win.panels.bookmarks_dock_side.as_str())),
                );
                panels_map.insert(
                    QString::from("activeLeftSidebarPanel"),
                    QVariant::from(&QString::from(
                        win.panels.active_left_sidebar_panel.as_str(),
                    )),
                );
                let left_order_list: QList<QVariant> = win
                    .panels
                    .left_sidebar_panel_order
                    .iter()
                    .map(|name| QVariant::from(&QString::from(name.as_str())))
                    .collect();
                panels_map.insert(
                    QString::from("leftSidebarPanelOrder"),
                    QVariant::from(&left_order_list),
                );
                panels_map.insert(
                    QString::from("rightSidebarShown"),
                    QVariant::from(&win.panels.right_sidebar_shown),
                );
                panels_map.insert(
                    QString::from("activeRightSidebarPanel"),
                    QVariant::from(&QString::from(
                        win.panels.active_right_sidebar_panel.as_str(),
                    )),
                );
                let order_list: QList<QVariant> = win
                    .panels
                    .right_sidebar_panel_order
                    .iter()
                    .map(|name| QVariant::from(&QString::from(name.as_str())))
                    .collect();
                panels_map.insert(
                    QString::from("rightSidebarPanelOrder"),
                    QVariant::from(&order_list),
                );
                panels_map.insert(
                    QString::from("preferredRightSidebarWidth"),
                    QVariant::from(&win.panels.preferred_right_sidebar_width),
                );
                panels_map.insert(
                    QString::from("topFloatingPanel"),
                    QVariant::from(&QString::from(win.panels.top_floating_panel.as_str())),
                );
                let has_explorer_float = win.panels.explorer_float.is_some();
                panels_map.insert(
                    QString::from("hasExplorerFloat"),
                    QVariant::from(&has_explorer_float),
                );
                if let Some(ref r) = win.panels.explorer_float {
                    panels_map.insert(QString::from("explorerFloatX"), QVariant::from(&r.x));
                    panels_map.insert(QString::from("explorerFloatY"), QVariant::from(&r.y));
                    panels_map.insert(
                        QString::from("explorerFloatWidth"),
                        QVariant::from(&r.width),
                    );
                    panels_map.insert(
                        QString::from("explorerFloatHeight"),
                        QVariant::from(&r.height),
                    );
                }
                let has_attachments_float = win.panels.attachments_float.is_some();
                panels_map.insert(
                    QString::from("hasAttachmentsFloat"),
                    QVariant::from(&has_attachments_float),
                );
                if let Some(ref r) = win.panels.attachments_float {
                    panels_map.insert(QString::from("attachmentsFloatX"), QVariant::from(&r.x));
                    panels_map.insert(QString::from("attachmentsFloatY"), QVariant::from(&r.y));
                    panels_map.insert(
                        QString::from("attachmentsFloatWidth"),
                        QVariant::from(&r.width),
                    );
                    panels_map.insert(
                        QString::from("attachmentsFloatHeight"),
                        QVariant::from(&r.height),
                    );
                }
                let has_search_float = win.panels.search_float.is_some();
                panels_map.insert(
                    QString::from("hasSearchFloat"),
                    QVariant::from(&has_search_float),
                );
                if let Some(ref p) = win.panels.search_float {
                    panels_map.insert(QString::from("searchFloatX"), QVariant::from(&p.x));
                    panels_map.insert(QString::from("searchFloatY"), QVariant::from(&p.y));
                }
                let has_outline_float = win.panels.outline_float.is_some();
                panels_map.insert(
                    QString::from("hasOutlineFloat"),
                    QVariant::from(&has_outline_float),
                );
                if let Some(ref r) = win.panels.outline_float {
                    panels_map.insert(QString::from("outlineFloatX"), QVariant::from(&r.x));
                    panels_map.insert(QString::from("outlineFloatY"), QVariant::from(&r.y));
                    panels_map.insert(
                        QString::from("outlineFloatWidth"),
                        QVariant::from(&r.width),
                    );
                    panels_map.insert(
                        QString::from("outlineFloatHeight"),
                        QVariant::from(&r.height),
                    );
                }
                let has_global_search_float = win.panels.global_search_float.is_some();
                panels_map.insert(
                    QString::from("hasGlobalSearchFloat"),
                    QVariant::from(&has_global_search_float),
                );
                if let Some(ref r) = win.panels.global_search_float {
                    panels_map.insert(QString::from("globalSearchFloatX"), QVariant::from(&r.x));
                    panels_map.insert(QString::from("globalSearchFloatY"), QVariant::from(&r.y));
                    panels_map.insert(
                        QString::from("globalSearchFloatWidth"),
                        QVariant::from(&r.width),
                    );
                    panels_map.insert(
                        QString::from("globalSearchFloatHeight"),
                        QVariant::from(&r.height),
                    );
                }
                let has_bookmarks_float = win.panels.bookmarks_float.is_some();
                panels_map.insert(
                    QString::from("hasBookmarksFloat"),
                    QVariant::from(&has_bookmarks_float),
                );
                if let Some(ref r) = win.panels.bookmarks_float {
                    panels_map.insert(QString::from("bookmarksFloatX"), QVariant::from(&r.x));
                    panels_map.insert(QString::from("bookmarksFloatY"), QVariant::from(&r.y));
                    panels_map.insert(
                        QString::from("bookmarksFloatWidth"),
                        QVariant::from(&r.width),
                    );
                    panels_map.insert(
                        QString::from("bookmarksFloatHeight"),
                        QVariant::from(&r.height),
                    );
                }
                win_map.insert(QString::from("panels"), QVariant::from(&panels_map));

                QVariant::from(&win_map)
            })
            .collect();

        root.insert(QString::from("windows"), QVariant::from(&windows_list));
        QVariant::from(&root)
    }

    fn set_restoring_session(mut self: Pin<&mut Self>, restoring: bool) {
        self.as_mut()
            .rust_mut()
            .registry
            .set_restoring_session(restoring);
    }

    fn set_window_tabs(
        mut self: Pin<&mut Self>,
        window_id: i32,
        tabs_json: &QString,
    ) -> bool {
        let Ok(id) = u64::try_from(window_id) else {
            return false;
        };
        let raw = String::from(tabs_json);
        let Some(parsed) = parse_window_tabs(&raw) else {
            return false;
        };
        self.as_mut()
            .rust_mut()
            .registry
            .set_window_tabs(id, parsed)
            .is_some()
    }

    fn set_window_geometry(
        mut self: Pin<&mut Self>,
        window_id: i32,
        has_geometry: bool,
        x: i32,
        y: i32,
        width: i32,
        height: i32,
        persist_now: bool,
    ) -> bool {
        let Ok(id) = u64::try_from(window_id) else {
            return false;
        };
        let geometry = has_geometry.then_some(SavedWindowGeometry {
            x,
            y,
            width,
            height,
        });
        self.as_mut()
            .rust_mut()
            .registry
            .set_window_geometry(id, geometry, persist_now)
            .is_some()
    }

    fn set_window_sidebar_shown(mut self: Pin<&mut Self>, window_id: i32, shown: bool) {
        if let Ok(id) = u64::try_from(window_id) {
            self.as_mut()
                .rust_mut()
                .registry
                .set_window_sidebar_shown(id, shown);
        }
    }

    fn set_window_panels(
        mut self: Pin<&mut Self>,
        window_id: i32,
        panels_json: &QString,
        persist_now: bool,
    ) -> bool {
        let Ok(id) = u64::try_from(window_id) else {
            return false;
        };
        let raw = String::from(panels_json);
        let Some(parsed) = parse_window_panels(&raw) else {
            return false;
        };
        self.as_mut()
            .rust_mut()
            .registry
            .set_window_panels(id, parsed, persist_now)
            .unwrap_or(false)
    }

    fn set_editor_layout_mode(mut self: Pin<&mut Self>, mode: &QString) {
        let mode_str = String::from(mode);
        self.as_mut()
            .rust_mut()
            .registry
            .set_editor_layout_mode(&mode_str);
    }

    fn begin_quit(mut self: Pin<&mut Self>) {
        self.as_mut().rust_mut().registry.begin_quit();
    }

    fn cancel_quit(mut self: Pin<&mut Self>) {
        self.as_mut().rust_mut().registry.cancel_quit();
    }

    fn is_quitting(&self) -> bool {
        self.registry.is_quitting()
    }

    fn persist_session_now(&self) {
        self.registry.persist_if_live();
    }
}

#[cfg(test)]
mod tests {
    use super::{
        canonical_folder_key, validate_local_folder, FolderBinding, WindowRegistry,
    };
    use std::{
        fs,
        path::PathBuf,
        time::{SystemTime, UNIX_EPOCH},
    };

    fn binding(path: &str) -> FolderBinding {
        FolderBinding {
            url: format!("file://{path}"),
            path: PathBuf::from(path),
            key: PathBuf::from(path),
        }
    }

    #[test]
    fn tracks_multiple_windows_with_different_and_duplicate_folders() {
        let mut registry = WindowRegistry::default();

        let w1 = registry.register_window(Some(binding("/tmp/notes-a")));
        let w2 = registry.register_window(Some(binding("/tmp/notes-b")));
        let w3 = registry.register_window(Some(binding("/tmp/notes-a")));

        assert_eq!(registry.window_count(), 3);
        assert_eq!(registry.window_count_for_folder(&PathBuf::from("/tmp/notes-a")), 2);
        assert_eq!(registry.window_count_for_folder(&PathBuf::from("/tmp/notes-b")), 1);
        assert_eq!(
            registry.open_folders(),
            vec!["file:///tmp/notes-a", "file:///tmp/notes-b"]
        );
        assert_eq!(registry.active_window_id(), Some(w3.id));
        assert_eq!(registry.active_window_folder(), Some("file:///tmp/notes-a"));

        // Switching active window updates the folder used by Cmd+N.
        assert_eq!(registry.set_active_window(w2.id), Some(true));
        assert_eq!(registry.set_active_window(w2.id), Some(false));
        assert_eq!(registry.active_window_folder(), Some("file:///tmp/notes-b"));

        // Closing one duplicate window keeps the folder tracked for the remaining window.
        assert!(registry.unregister_window(w1.id));
        assert_eq!(registry.window_count(), 2);
        assert_eq!(registry.window_count_for_folder(&PathBuf::from("/tmp/notes-a")), 1);
        assert_eq!(registry.active_window_id(), Some(w2.id));

        // Closing the active window falls back to another remaining open window.
        assert!(registry.unregister_window(w2.id));
        assert_eq!(registry.window_count(), 1);
        assert_eq!(registry.window_count_for_folder(&PathBuf::from("/tmp/notes-b")), 0);
        assert_eq!(registry.active_window_id(), Some(w3.id));
        assert_eq!(registry.active_window_folder(), Some("file:///tmp/notes-a"));

        // Closing the final window clears active window and open folders.
        assert!(registry.unregister_window(w3.id));
        assert_eq!(registry.window_count(), 0);
        assert_eq!(registry.active_window_id(), None);
        assert_eq!(registry.active_window_folder(), None);
        assert!(registry.open_folders().is_empty());
    }

    #[test]
    fn updates_folder_tracking_when_window_switches_folder() {
        let mut registry = WindowRegistry::default();

        let w1 = registry.register_window(None);
        assert_eq!(registry.folder_for_window(w1.id), None);
        assert!(registry.open_folders().is_empty());

        assert!(registry.set_window_folder(w1.id, Some(binding("/tmp/alpha"))));
        assert_eq!(registry.folder_for_window(w1.id), Some("file:///tmp/alpha"));
        assert_eq!(registry.window_count_for_folder(&PathBuf::from("/tmp/alpha")), 1);

        assert!(registry.set_window_folder(w1.id, Some(binding("/tmp/beta"))));
        assert_eq!(registry.folder_for_window(w1.id), Some("file:///tmp/beta"));
        assert_eq!(registry.window_count_for_folder(&PathBuf::from("/tmp/alpha")), 0);
        assert_eq!(registry.window_count_for_folder(&PathBuf::from("/tmp/beta")), 1);
        assert_eq!(registry.open_folders(), vec!["file:///tmp/beta"]);

        assert!(!registry.set_window_folder(999, Some(binding("/tmp/gamma"))));
        assert_eq!(registry.set_active_window(999), None);
        assert_eq!(registry.set_window_title(999, "Missing".into()), None);
        assert!(!registry.unregister_window(999));
    }

    #[test]
    fn builds_window_menu_entries_and_cycles_across_editor_and_launch_windows() {
        let mut registry = WindowRegistry::default();
        assert!(registry.window_menu_entries().is_empty());
        assert_eq!(registry.next_window_target(0, false), None);

        let w1 = registry.register_window(Some(binding("/tmp/notes-a")));
        assert_eq!(registry.set_window_title(w1.id, "Alpha — Notes".into()), Some(true));
        assert_eq!(registry.set_window_title(w1.id, "Alpha — Notes".into()), Some(false));

        // Single window cannot cycle.
        assert_eq!(registry.next_window_target(w1.id, false), None);

        let w2 = registry.register_window(Some(binding("/tmp/notes-b")));
        assert_eq!(registry.set_window_title(w2.id, "Beta — Notes".into()), Some(true));

        let entries = registry.window_menu_entries();
        assert_eq!(entries.len(), 2);
        assert_eq!(entries[0].window_id, w1.id);
        assert_eq!(entries[0].title, "Alpha — Notes");
        assert!(!entries[0].is_launch);
        assert!(!entries[0].active);
        assert_eq!(entries[1].window_id, w2.id);
        assert_eq!(entries[1].title, "Beta — Notes");
        assert!(!entries[1].is_launch);
        assert!(entries[1].active);

        // Open and activate launch window without losing last active editor window folder.
        assert!(registry.set_launch_window_open(true));
        assert!(registry.set_launch_window_title("Notes".into()));
        assert!(registry.set_launch_window_active(true));
        assert_eq!(registry.active_window_id(), Some(w2.id));

        let entries = registry.window_menu_entries();
        assert_eq!(entries.len(), 3);
        assert!(!entries[0].active);
        assert!(!entries[1].active);
        assert!(entries[2].is_launch);
        assert_eq!(entries[2].title, "Notes");
        assert!(entries[2].active);

        // Cycling wraps around editor windows and launch window in deterministic order.
        assert_eq!(registry.next_window_target(w1.id, false), Some((w2.id, false)));
        assert_eq!(registry.next_window_target(w2.id, false), Some((0, true)));
        assert_eq!(registry.next_window_target(0, true), Some((w1.id, false)));

        // Activating an editor window clears launch window active state.
        assert_eq!(registry.set_active_window(w1.id), Some(true));
        let entries = registry.window_menu_entries();
        assert!(entries[0].active);
        assert!(!entries[2].active);

        // Closing launch window removes it from the menu list.
        assert!(registry.set_launch_window_open(false));
        assert_eq!(registry.window_menu_entries().len(), 2);
        assert_eq!(registry.next_window_target(w2.id, false), Some((w1.id, false)));
    }

    #[test]
    fn tracks_launch_window_state_and_cascade_steps() {
        let mut registry = WindowRegistry::default();
        assert!(!registry.is_launch_window_open());
        registry.set_launch_window_open(true);
        assert!(registry.is_launch_window_open());
        registry.set_launch_window_open(false);
        assert!(!registry.is_launch_window_open());

        let steps: Vec<i32> = (0..10)
            .map(|_| registry.register_window(None).cascade_step)
            .collect();
        assert_eq!(steps, vec![0, 1, 2, 3, 4, 5, 6, 7, 0, 1]);
    }

    #[test]
    fn validates_readable_folders_and_rejects_files_or_missing_paths() {
        let stamp = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let root = std::env::temp_dir().join(format!("notes_wm_validate_{stamp}"));
        let folder = root.join("My Notes");
        let file = folder.join("note.md");
        fs::create_dir_all(&folder).unwrap();
        fs::write(&file, b"# hello").unwrap();

        assert_eq!(validate_local_folder(&folder).unwrap(), "My Notes");
        assert!(validate_local_folder(&file).is_err());
        assert!(validate_local_folder(&root.join("does-not-exist")).is_err());

        // Canonical key matches equivalent paths to the same folder.
        let via_dot = folder.join(".");
        assert_eq!(canonical_folder_key(&folder), canonical_folder_key(&via_dot));

        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn persists_open_windows_on_quit_and_omits_windows_closed_before_quit() {
        use crate::session::{SavedTab, SavedTabKind, SavedWindowGeometry, SavedWindowTabs};

        let stamp = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let root = std::env::temp_dir().join(format!("notes_wm_session_{stamp}"));
        let folder_a = root.join("folder-a");
        let folder_b = root.join("folder-b");
        fs::create_dir_all(&folder_a).unwrap();
        fs::create_dir_all(&folder_b).unwrap();
        let note_a = folder_a.join("a.md");
        let note_b = folder_b.join("b.md");
        fs::write(&note_a, "# A").unwrap();
        fs::write(&note_b, "# B").unwrap();
        let session_file = root.join("session.json");

        // Launch 1: open two windows, close window 1 explicitly, then quit while window 2 is open.
        {
            let mut reg = WindowRegistry::with_session_path(Some(session_file.clone()));
            let w1 = reg.register_window(Some(binding(folder_a.to_str().unwrap())));
            let w2 = reg.register_window(Some(binding(folder_b.to_str().unwrap())));

            reg.set_window_tabs(
                w1.id,
                SavedWindowTabs {
                    tabs: vec![SavedTab {
                        kind: SavedTabKind::Note,
                        path: Some(note_a.to_string_lossy().into_owned()),
                        title: "a.md".into(),
                    }],
                    selected_tab_index: Some(0),
                },
            );
            reg.set_window_tabs(
                w2.id,
                SavedWindowTabs {
                    tabs: vec![
                        SavedTab {
                            kind: SavedTabKind::Empty,
                            path: None,
                            title: "New tab".into(),
                        },
                        SavedTab {
                            kind: SavedTabKind::Note,
                            path: Some(note_b.to_string_lossy().into_owned()),
                            title: "b.md".into(),
                        },
                    ],
                    selected_tab_index: Some(1),
                },
            );
            reg.set_window_geometry(
                w2.id,
                Some(SavedWindowGeometry {
                    x: 120,
                    y: 80,
                    width: 960,
                    height: 640,
                }),
                true,
            );
            reg.set_window_sidebar_shown(w2.id, false);
            let saved = reg.load_restorable_session();
            assert!(saved.windows[0].sidebar_shown);
            assert!(!saved.windows[1].sidebar_shown);

            // User explicitly closes window 1 before quitting.
            assert!(reg.unregister_window(w1.id));

            // User quits while window 2 is still open; window 2 closes during quit teardown.
            reg.begin_quit();
            assert!(reg.is_quitting());
            assert!(reg.unregister_window(w2.id));
            assert_eq!(reg.window_count(), 0);
        }

        // Launch 2: only window 2 and its tabs should be restored.
        {
            let reg = WindowRegistry::with_session_path(Some(session_file.clone()));
            let restored = reg.load_restorable_session();
            assert_eq!(restored.windows.len(), 1);
            assert_eq!(
                restored.windows[0].folder_path.as_deref(),
                Some(folder_b.to_string_lossy().as_ref())
            );
            assert_eq!(restored.windows[0].tabs.len(), 2);
            assert_eq!(restored.windows[0].tabs[0].kind, SavedTabKind::Empty);
            assert_eq!(restored.windows[0].tabs[1].kind, SavedTabKind::Note);
            assert_eq!(restored.windows[0].selected_tab_index, Some(1));
            assert!(!restored.windows[0].sidebar_shown);
            assert_eq!(
                restored.windows[0].geometry,
                Some(SavedWindowGeometry {
                    x: 120,
                    y: 80,
                    width: 960,
                    height: 640,
                })
            );
        }

        // Launch 3: user closes ALL windows explicitly before quitting -> empty session (launch window).
        {
            let mut reg = WindowRegistry::with_session_path(Some(session_file.clone()));
            reg.set_restoring_session(true);
            let w = reg.register_window(Some(binding(folder_b.to_str().unwrap())));
            reg.set_restoring_session(false);

            // User closes the only open window (NOT quitting).
            assert!(reg.unregister_window(w.id));
            assert_eq!(reg.window_count(), 0);
        }

        {
            let reg = WindowRegistry::with_session_path(Some(session_file.clone()));
            let restored = reg.load_restorable_session();
            assert!(restored.windows.is_empty());
        }

        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn cancelling_quit_resumes_live_session_persistence() {
        let stamp = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let root = std::env::temp_dir().join(format!("notes_wm_cancel_quit_{stamp}"));
        let folder_a = root.join("folder-a");
        fs::create_dir_all(&folder_a).unwrap();
        let session_file = root.join("session.json");

        let mut reg = WindowRegistry::with_session_path(Some(session_file.clone()));
        let w1 = reg.register_window(Some(binding(folder_a.to_str().unwrap())));

        reg.begin_quit();
        assert!(reg.is_quitting());
        reg.cancel_quit();
        assert!(!reg.is_quitting());

        // Closing the window after a cancelled quit must clear the saved session again.
        assert!(reg.unregister_window(w1.id));
        let restored = reg.load_restorable_session();
        assert!(restored.windows.is_empty());

        let _ = fs::remove_dir_all(&root);
    }
}
