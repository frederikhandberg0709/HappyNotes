use std::{
    collections::{BTreeMap, HashMap},
    fs,
    path::{Path, PathBuf},
    pin::Pin,
};

use cxx_qt::CxxQtType;
use cxx_qt_lib::{QList, QMap, QMapPair_QString_QVariant, QString, QUrl, QVariant};

use crate::local_note::{local_path, path_url};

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
    }

    extern "RustQt" {
        #[qobject]
        #[qml_element]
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
        #[cxx_name = "isLaunchWindowOpen"]
        fn is_launch_window_open(self: &WindowManager) -> bool;

        #[qinvokable]
        #[cxx_name = "validateFolder"]
        fn validate_folder(self: &WindowManager, folder_url: &QUrl) -> QVariant;
    }
}

#[derive(Default)]
pub struct WindowManagerRust {
    registry: WindowRegistry,
}

#[derive(Debug, Clone, PartialEq, Eq)]
struct FolderBinding {
    url: String,
    key: PathBuf,
}

#[derive(Debug, Clone, PartialEq, Eq)]
struct WindowRecord {
    id: u64,
    folder: Option<FolderBinding>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
struct RegisteredWindow {
    id: u64,
    folder_url: String,
    cascade_step: i32,
}

#[derive(Debug, Default)]
struct WindowRegistry {
    next_id: u64,
    cascade_counter: u64,
    windows: BTreeMap<u64, WindowRecord>,
    folder_to_windows: HashMap<PathBuf, Vec<u64>>,
    active_window_id: Option<u64>,
    launch_window_open: bool,
}

impl WindowRegistry {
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

        self.windows.insert(id, WindowRecord { id, folder });
        self.active_window_id = Some(id);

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
        true
    }

    fn set_active_window(&mut self, window_id: u64) -> bool {
        if !self.windows.contains_key(&window_id) {
            return false;
        }
        self.active_window_id = Some(window_id);
        true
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

    fn set_launch_window_open(&mut self, open: bool) {
        self.launch_window_open = open;
    }

    fn is_launch_window_open(&self) -> bool {
        self.launch_window_open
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
    fn register_window(mut self: Pin<&mut Self>, folder_url: &QUrl) -> QVariant {
        let binding = folder_binding_from_url(folder_url);
        let registered = self.as_mut().rust_mut().registry.register_window(binding);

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

    fn set_active_window(mut self: Pin<&mut Self>, window_id: i32) -> bool {
        let Ok(id) = u64::try_from(window_id) else {
            return false;
        };
        self.as_mut().rust_mut().registry.set_active_window(id)
    }

    fn unregister_window(mut self: Pin<&mut Self>, window_id: i32) -> bool {
        let Ok(id) = u64::try_from(window_id) else {
            return false;
        };
        self.as_mut().rust_mut().registry.unregister_window(id)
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
        self.as_mut()
            .rust_mut()
            .registry
            .set_launch_window_open(open);
    }

    fn is_launch_window_open(&self) -> bool {
        self.registry.is_launch_window_open()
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
        assert!(registry.set_active_window(w2.id));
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
        assert!(!registry.set_active_window(999));
        assert!(!registry.unregister_window(999));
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
}
