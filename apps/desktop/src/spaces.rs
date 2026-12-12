//! Thin `cxx-qt` bridge over [`notes_core::spaces::SpaceRegistry`].

use std::{
    env,
    path::{Path, PathBuf},
    pin::Pin,
};

use cxx_qt::CxxQtType;
use cxx_qt_lib::{QList, QMap, QMapPair_QString_QVariant, QString, QUrl, QVariant};
use notes_core::{
    session::parse_window_tabs,
    spaces::{
        canonical, display_path, folder_name, load_space_icon, same_folder as core_same_folder,
        space_for_file as core_space_for_file, validate_folder as core_validate_folder, SpaceEntry,
        SpaceIcon, SpaceRegistry as CoreSpaceRegistry, SPACE_MARKER_DIRECTORY,
    },
};

use crate::local_note::{local_path, path_url};
use crate::session::default_storage_paths;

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
        #[qproperty(i32, revision)]
        type SpaceRegistry = super::SpaceRegistryRust;

        #[qinvokable]
        fn spaces(self: &SpaceRegistry) -> QVariant;

        #[qinvokable]
        fn reload(self: Pin<&mut SpaceRegistry>);

        #[qinvokable]
        #[cxx_name = "noteOpened"]
        fn note_opened(self: Pin<&mut SpaceRegistry>, folder_url: &QUrl);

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

        #[qinvokable]
        fn remove(self: Pin<&mut SpaceRegistry>, folder_url: &QUrl);

        #[qinvokable]
        fn relocate(self: Pin<&mut SpaceRegistry>, old_url: &QUrl, new_url: &QUrl) -> QString;

        #[qinvokable]
        #[cxx_name = "rememberTabs"]
        fn remember_tabs(self: Pin<&mut SpaceRegistry>, folder_url: &QUrl, tabs_json: &QString);

        #[qinvokable]
        #[cxx_name = "savedTabs"]
        fn saved_tabs(self: &SpaceRegistry, folder_url: &QUrl) -> QVariant;

        #[qinvokable]
        #[cxx_name = "spaceForFile"]
        fn space_for_file(self: &SpaceRegistry, file_url: &QUrl) -> QString;

        #[qinvokable]
        #[cxx_name = "validateFolder"]
        fn validate_folder(self: &SpaceRegistry, folder_url: &QUrl) -> QVariant;

        #[qinvokable]
        #[cxx_name = "sameFolder"]
        fn same_folder(self: &SpaceRegistry, first: &QUrl, second: &QUrl) -> bool;

        #[qinvokable]
        #[cxx_name = "defaultParentFolder"]
        fn default_parent_folder(self: &SpaceRegistry) -> QString;

        #[qinvokable]
        #[cxx_name = "displayPath"]
        fn display_path_for_url(self: &SpaceRegistry, folder_url: &QUrl) -> QString;

        #[qinvokable]
        #[cxx_name = "spaceInfo"]
        fn space_info(self: &SpaceRegistry, folder_url: &QUrl) -> QVariant;

        #[qinvokable]
        #[cxx_name = "setSpaceEmoji"]
        fn set_space_emoji(
            self: Pin<&mut SpaceRegistry>,
            folder_url: &QUrl,
            emoji: &QString,
        ) -> QString;

        #[qinvokable]
        #[cxx_name = "setSpaceImage"]
        fn set_space_image(
            self: Pin<&mut SpaceRegistry>,
            folder_url: &QUrl,
            image_url: &QUrl,
        ) -> QString;

        #[qinvokable]
        #[cxx_name = "clearSpaceIcon"]
        fn clear_space_icon(self: Pin<&mut SpaceRegistry>, folder_url: &QUrl) -> QString;
    }
}

pub struct SpaceRegistryRust {
    revision: i32,
    registry: CoreSpaceRegistry,
}

impl Default for SpaceRegistryRust {
    fn default() -> Self {
        let store_path = default_storage_paths().map(|paths| paths.spaces_path);
        Self {
            revision: 0,
            registry: CoreSpaceRegistry::new(store_path),
        }
    }
}

impl ffi::SpaceRegistry {
    fn spaces(&self) -> QVariant {
        let home = desktop_home_dir();
        let list: QList<QVariant> = self
            .registry
            .sorted_entries()
            .into_iter()
            .filter_map(|entry| space_variant(entry, home.as_deref()))
            .collect();
        QVariant::from(&list)
    }

    fn reload(mut self: Pin<&mut Self>) {
        let before = self.registry.revision();
        self.as_mut().rust_mut().registry.reload();
        if self.registry.revision() != before {
            self.bump_revision();
        }
    }

    fn note_opened(mut self: Pin<&mut Self>, folder_url: &QUrl) {
        let Ok(path) = local_path(folder_url) else {
            return;
        };
        let before = self.registry.revision();
        self.as_mut().rust_mut().registry.note_opened(&path);
        if self.registry.revision() != before {
            self.bump_revision();
        }
    }

    fn create_space(mut self: Pin<&mut Self>, parent_url: &QUrl, name: &QString) -> QVariant {
        let before = self.registry.revision();
        let result = local_path(parent_url).and_then(|parent| {
            let target = self
                .as_mut()
                .rust_mut()
                .registry
                .create_space(&parent, &String::from(name))?;
            path_url(&target).ok_or_else(|| "The folder path is not valid Unicode.".to_string())
        });
        if self.registry.revision() != before {
            self.as_mut().bump_revision();
        }

        let mut map = VariantMap::default();
        match result {
            Ok(url) => {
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
        let Ok(path) = local_path(folder_url) else {
            return;
        };
        let before = self.registry.revision();
        self.as_mut().rust_mut().registry.set_pinned(&path, pinned);
        if self.registry.revision() != before {
            self.bump_revision();
        }
    }

    fn remove(mut self: Pin<&mut Self>, folder_url: &QUrl) {
        let Ok(path) = local_path(folder_url) else {
            return;
        };
        let before = self.registry.revision();
        self.as_mut().rust_mut().registry.remove(&path);
        if self.registry.revision() != before {
            self.bump_revision();
        }
    }

    fn relocate(mut self: Pin<&mut Self>, old_url: &QUrl, new_url: &QUrl) -> QString {
        let Ok(old_path) = local_path(old_url) else {
            return QString::from("The Space could not be found.");
        };
        let new_path = match local_path(new_url) {
            Ok(path) => path,
            Err(error) => return QString::from(&error),
        };
        let before = self.registry.revision();
        let result = self
            .as_mut()
            .rust_mut()
            .registry
            .relocate(&old_path, &new_path);
        if self.registry.revision() != before {
            self.bump_revision();
        }
        match result {
            Ok(()) => QString::default(),
            Err(error) => QString::from(&error),
        }
    }

    fn remember_tabs(mut self: Pin<&mut Self>, folder_url: &QUrl, tabs_json: &QString) {
        let Ok(path) = local_path(folder_url) else {
            return;
        };
        let Some(tabs) = parse_window_tabs(&String::from(tabs_json)) else {
            return;
        };
        let before = self.registry.revision();
        self.as_mut().rust_mut().registry.remember_tabs(&path, tabs);
        if self.registry.revision() != before {
            self.bump_revision();
        }
    }

    fn saved_tabs(&self, folder_url: &QUrl) -> QVariant {
        let tabs = local_path(folder_url)
            .ok()
            .map(|path| self.registry.saved_tabs(&path))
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
        local_path(file_url)
            .ok()
            .and_then(|path| core_space_for_file(&path))
            .and_then(|folder| path_url(&folder))
            .unwrap_or_default()
    }

    fn validate_folder(&self, folder_url: &QUrl) -> QVariant {
        let result = local_path(folder_url).and_then(|path| {
            let name = core_validate_folder(&path)?;
            let url = path_url(&path)
                .ok_or_else(|| "The folder path is not valid Unicode.".to_string())?;
            Ok((url, name))
        });

        let mut map = VariantMap::default();
        match result {
            Ok((url, name)) => {
                map.insert(QString::from("ok"), QVariant::from(&true));
                map.insert(QString::from("url"), QVariant::from(&url));
                map.insert(
                    QString::from("name"),
                    QVariant::from(&QString::from(&name)),
                );
            }
            Err(error) => {
                map.insert(QString::from("ok"), QVariant::from(&false));
                map.insert(
                    QString::from("error"),
                    QVariant::from(&QString::from(&error)),
                );
            }
        }
        QVariant::from(&map)
    }

    fn same_folder(&self, first: &QUrl, second: &QUrl) -> bool {
        match (local_path(first).ok(), local_path(second).ok()) {
            (Some(a), Some(b)) => core_same_folder(&a, &b),
            _ => false,
        }
    }

    fn default_parent_folder(&self) -> QString {
        let home = desktop_home_dir();
        self.registry
            .default_parent_folder(home.as_deref())
            .and_then(|path| path_url(&path))
            .unwrap_or_default()
    }

    fn display_path_for_url(&self, folder_url: &QUrl) -> QString {
        let home = desktop_home_dir();
        local_path(folder_url)
            .map(|path| QString::from(&display_path(&path, home.as_deref())))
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
            Ok(path) => path,
            Err(error) => return QString::from(&error),
        };
        let result = self
            .as_mut()
            .rust_mut()
            .registry
            .set_space_emoji(&path, &String::from(emoji));
        match result {
            Ok(()) => {
                self.bump_revision();
                QString::default()
            }
            Err(error) => QString::from(&error),
        }
    }

    fn set_space_image(
        mut self: Pin<&mut Self>,
        folder_url: &QUrl,
        image_url: &QUrl,
    ) -> QString {
        let space_path = match local_path(folder_url) {
            Ok(path) => path,
            Err(error) => return QString::from(&error),
        };
        let image_path = match local_path(image_url) {
            Ok(path) => path,
            Err(error) => return QString::from(&error),
        };
        let result = self
            .as_mut()
            .rust_mut()
            .registry
            .set_space_image(&space_path, &image_path);
        match result {
            Ok(()) => {
                self.bump_revision();
                QString::default()
            }
            Err(error) => QString::from(&error),
        }
    }

    fn clear_space_icon(mut self: Pin<&mut Self>, folder_url: &QUrl) -> QString {
        let path = match local_path(folder_url) {
            Ok(path) => path,
            Err(error) => return QString::from(&error),
        };
        let result = self.as_mut().rust_mut().registry.clear_space_icon(&path);
        match result {
            Ok(()) => {
                self.bump_revision();
                QString::default()
            }
            Err(error) => QString::from(&error),
        }
    }

    fn bump_revision(mut self: Pin<&mut Self>) {
        let next = self.revision.wrapping_add(1);
        self.as_mut().set_revision(next);
    }
}

fn desktop_home_dir() -> Option<PathBuf> {
    env::var_os("HOME")
        .or_else(|| env::var_os("USERPROFILE"))
        .map(PathBuf::from)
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

fn space_variant(entry: &SpaceEntry, home_dir: Option<&Path>) -> Option<QVariant> {
    let url = path_url(&entry.path)?;
    let mut map = VariantMap::default();
    map.insert(QString::from("url"), QVariant::from(&url));
    map.insert(
        QString::from("name"),
        QVariant::from(&QString::from(&folder_name(&entry.path))),
    );
    map.insert(
        QString::from("path"),
        QVariant::from(&QString::from(&display_path(&entry.path, home_dir))),
    );
    let parent = entry
        .path
        .parent()
        .map(|p| display_path(p, home_dir))
        .unwrap_or_default();
    map.insert(
        QString::from("parentPath"),
        QVariant::from(&QString::from(&parent)),
    );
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
