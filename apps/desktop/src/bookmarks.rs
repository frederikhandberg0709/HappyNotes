//! Thin `cxx-qt` bridge over [`notes_core::bookmarks::BookmarkStore`].

use std::pin::Pin;

use cxx_qt::CxxQtType;
use cxx_qt_lib::{QList, QMap, QMapPair_QString_QVariant, QString, QUrl, QVariant};
use notes_core::bookmarks::{BookmarkItem, BookmarkStore as CoreBookmarkStore};

use crate::local_note::{local_path, path_url};

type VariantMap = QMap<QMapPair_QString_QVariant>;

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

        #[qinvokable]
        #[cxx_name = "setWorkspace"]
        fn set_workspace(self: Pin<&mut BookmarkStore>, workspace_url: &QString);

        #[qinvokable]
        fn reload(self: Pin<&mut BookmarkStore>);

        #[qinvokable]
        fn bookmarks(self: &BookmarkStore) -> QVariant;

        #[qinvokable]
        #[cxx_name = "isBookmarked"]
        fn is_bookmarked(self: &BookmarkStore, url: &QString) -> bool;

        #[qinvokable]
        #[cxx_name = "addBookmark"]
        fn add_bookmark(self: Pin<&mut BookmarkStore>, url: &QString) -> QString;

        #[qinvokable]
        #[cxx_name = "removeBookmark"]
        fn remove_bookmark(self: Pin<&mut BookmarkStore>, url: &QString) -> QString;

        #[qinvokable]
        fn relocate(
            self: Pin<&mut BookmarkStore>,
            old_url: &QString,
            new_url: &QString,
            is_dir: bool,
        );

        #[qinvokable]
        #[cxx_name = "removeTrashed"]
        fn remove_trashed(self: Pin<&mut BookmarkStore>, url: &QString, is_dir: bool);
    }
}

#[derive(Default)]
pub struct BookmarkStoreRust {
    revision: i32,
    count: i32,
    store: CoreBookmarkStore,
}

impl ffi::BookmarkStore {
    fn set_workspace(mut self: Pin<&mut Self>, workspace_url: &QString) {
        let root = if workspace_url.is_empty() {
            None
        } else {
            local_path(&QUrl::from(workspace_url)).ok()
        };
        self.as_mut().rust_mut().store.set_workspace(root);
        self.sync_properties();
    }

    fn reload(mut self: Pin<&mut Self>) {
        self.as_mut().rust_mut().store.reload();
        self.sync_properties();
    }

    fn bookmarks(&self) -> QVariant {
        let list: QList<QVariant> = self
            .store
            .items()
            .iter()
            .filter_map(bookmark_variant)
            .collect();
        QVariant::from(&list)
    }

    fn is_bookmarked(&self, url: &QString) -> bool {
        if url.is_empty() {
            return false;
        }
        local_path(&QUrl::from(url))
            .ok()
            .is_some_and(|path| self.store.is_bookmarked_path(&path))
    }

    fn add_bookmark(mut self: Pin<&mut Self>, url: &QString) -> QString {
        let result = if url.is_empty() {
            Err("Only files inside the open folder can be bookmarked.".into())
        } else {
            local_path(&QUrl::from(url))
                .map_err(|_| "Only files inside the open folder can be bookmarked.".to_string())
                .and_then(|path| self.as_mut().rust_mut().store.add_bookmark(&path))
        };
        self.sync_properties();
        error_string(result)
    }

    fn remove_bookmark(mut self: Pin<&mut Self>, url: &QString) -> QString {
        if url.is_empty() {
            return QString::default();
        }
        let result = match local_path(&QUrl::from(url)) {
            Ok(path) => self.as_mut().rust_mut().store.remove_bookmark(&path),
            Err(_) => Ok(()),
        };
        self.sync_properties();
        error_string(result)
    }

    fn relocate(mut self: Pin<&mut Self>, old_url: &QString, new_url: &QString, is_dir: bool) {
        let Ok(old_path) = local_path(&QUrl::from(old_url)) else {
            return;
        };
        let new_path = if new_url.is_empty() {
            None
        } else {
            local_path(&QUrl::from(new_url)).ok()
        };
        self.as_mut()
            .rust_mut()
            .store
            .relocate(&old_path, new_path.as_deref(), is_dir);
        self.sync_properties();
    }

    fn remove_trashed(mut self: Pin<&mut Self>, url: &QString, is_dir: bool) {
        let Ok(path) = local_path(&QUrl::from(url)) else {
            return;
        };
        self.as_mut().rust_mut().store.remove_trashed(&path, is_dir);
        self.sync_properties();
    }

    fn sync_properties(mut self: Pin<&mut Self>) {
        let count = self.store.count().min(i32::MAX as usize) as i32;
        let revision = self.revision.wrapping_add(1);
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

fn bookmark_variant(item: &BookmarkItem) -> Option<QVariant> {
    let url = path_url(&item.absolute_path)?;
    let mut map = VariantMap::default();
    let mut put = |key: &str, value: QVariant| {
        map.insert(QString::from(key), value);
    };
    put("url", QVariant::from(&url));
    put("path", QVariant::from(&QString::from(&item.path)));
    put("name", QVariant::from(&QString::from(&item.name)));
    put("baseName", QVariant::from(&QString::from(&item.base_name)));
    put(
        "visibleExtension",
        QVariant::from(&QString::from(&item.visible_extension)),
    );
    put(
        "relativeDir",
        QVariant::from(&QString::from(&item.relative_dir)),
    );
    put("kind", QVariant::from(&QString::from(item.kind.as_str())));
    put(
        "bookmarkedAt",
        QVariant::from(&QString::from(&item.bookmarked_at)),
    );
    put("exists", QVariant::from(&item.exists));
    put("isDir", QVariant::from(&false));
    Some(QVariant::from(&map))
}
