use std::{
    fs,
    path::{Path, PathBuf},
    pin::Pin,
};

use cxx_qt::CxxQtType;
use cxx_qt_lib::{QList, QMap, QMapPair_QString_QVariant, QString, QStringList, QUrl, QVariant};
use notes_core::canvas_store::{
    rewrite_closed_canvases as core_rewrite_closed_canvases, ReferenceRelocation,
};
use notes_core::note_file::{
    decode_source, markdown_snapshot_is_current, markdown_snapshot_revision, NoteFile,
};
pub(crate) use notes_core::storage::{file_contents_match, file_freshness_key, read_file};
pub(crate) use notes_core::workspace::{
    ancestor_folder_paths, classify_file_kind, count_folder_contents, create_canvas_file_in,
    create_folder_in, create_markdown_file_in, directory_entries, duplicate_local_item,
    is_video_path, markdown_media_embed, move_local_items, parse_file_display_name,
    rename_local_item, resolve_attachment_reference, resolve_local_media_path,
    AttachmentResolution, DirectoryEntry, EntryKind,
};
use serde_json::{json, Value};

use crate::file_snapshot::{read_snapshot, snapshot_root, write_snapshot};

// Bump when a rendering change requires existing Markdown snapshots to be regenerated.
const MARKDOWN_SNAPSHOT_VERSION: u64 = 4;

type VariantMap = QMap<QMapPair_QString_QVariant>;

#[cxx_qt::bridge]
mod ffi {
    unsafe extern "C++" {
        include!("cxx-qt-lib/qimage.h");
        type QImage = cxx_qt_lib::QImage;
        include!("cxx-qt-lib/qstring.h");
        type QString = cxx_qt_lib::QString;
        include!("cxx-qt-lib/qstringlist.h");
        type QStringList = cxx_qt_lib::QStringList;
        include!("cxx-qt-lib/qurl.h");
        type QUrl = cxx_qt_lib::QUrl;
        include!("cxx-qt-lib/qvariant.h");
        type QVariant = cxx_qt_lib::QVariant;

        include!("editor_document.h");
        #[cxx_name = "noteText"]
        fn note_text(document: &QVariant) -> QString;
        #[cxx_name = "setClipboardText"]
        fn set_clipboard_text(text: &QString);

        include!("workspace_watcher.h");
        #[cxx_name = "registerWorkspaceQmlTypes"]
        pub fn register_workspace_qml_types();
        #[allow(dead_code)]
        #[cxx_name = "watchedLocalPathFromUrl"]
        fn watched_local_path_from_url(url_or_path: &QString) -> QString;
        #[cxx_name = "trashLocalPath"]
        fn trash_local_path(local_path: &QString) -> QString;
        #[cxx_name = "revealLocalPath"]
        fn reveal_local_path(local_path: &QString) -> QString;
        #[cxx_name = "copyFileUrlToClipboard"]
        fn copy_file_url_to_clipboard(local_path: &QString) -> QString;
    }

    extern "RustQt" {
        #[qobject]
        #[qml_element]
        type LocalNote = super::LocalNoteRust;

        #[qinvokable]
        #[cxx_name = "rememberSource"]
        fn remember_source(self: Pin<&mut LocalNote>, document: &QVariant);

        #[qinvokable]
        #[cxx_name = "isModified"]
        fn is_modified(self: &LocalNote, document: &QVariant) -> bool;

        #[qinvokable]
        #[cxx_name = "diskChanged"]
        fn disk_changed(self: &LocalNote) -> bool;

        #[qinvokable]
        #[cxx_name = "fileName"]
        fn file_name(self: &LocalNote) -> QString;

        #[qinvokable]
        #[cxx_name = "fileUrl"]
        fn file_url(self: &LocalNote) -> QString;

        #[qinvokable]
        #[cxx_name = "noteDirectory"]
        fn note_directory(self: &LocalNote) -> QString;

        #[qinvokable]
        #[cxx_name = "workspaceDirectory"]
        fn workspace_directory(self: &LocalNote) -> QString;

        #[qinvokable]
        #[cxx_name = "listFolder"]
        fn list_folder(self: Pin<&mut LocalNote>, url: &QUrl) -> QVariant;

        #[qinvokable]
        #[cxx_name = "listDirectory"]
        fn list_directory(self: &LocalNote, url: &QUrl) -> QVariant;

        #[qinvokable]
        #[cxx_name = "folderStats"]
        fn folder_stats(self: &LocalNote, url: &QUrl) -> QVariant;

        #[qinvokable]
        #[cxx_name = "ancestorFolders"]
        fn ancestor_folders(self: &LocalNote, url: &QUrl) -> QVariant;

        #[qinvokable]
        #[cxx_name = "fileKind"]
        fn file_kind(self: &LocalNote, url: &QUrl) -> QString;

        #[qinvokable]
        #[cxx_name = "mediaEmbed"]
        fn media_embed(self: &LocalNote, url: &QUrl) -> QString;

        #[qinvokable]
        #[cxx_name = "cachedSnapshot"]
        fn cached_snapshot(
            self: &LocalNote,
            url: &QUrl,
            workspace: &QUrl,
            style: &QString,
        ) -> QString;

        #[qinvokable]
        #[cxx_name = "snapshotRevision"]
        fn snapshot_revision(self: &LocalNote, workspace: &QUrl) -> QString;

        #[qinvokable]
        #[cxx_name = "snapshotMatches"]
        fn snapshot_matches(self: &LocalNote, workspace: &QUrl, revision: &QString) -> bool;

        #[qinvokable]
        #[cxx_name = "saveSnapshot"]
        fn save_snapshot(
            self: &LocalNote,
            workspace: &QUrl,
            image: &QImage,
            revision: &QString,
            style: &QString,
            width: i32,
            height: i32,
            corner_radius: f64,
        ) -> QString;

        #[qinvokable]
        #[cxx_name = "openFile"]
        fn open_file(self: Pin<&mut LocalNote>, url: &QUrl) -> QVariant;

        #[qinvokable]
        #[cxx_name = "saveFile"]
        fn save_file(self: Pin<&mut LocalNote>, document: &QVariant) -> QString;

        #[qinvokable]
        #[cxx_name = "saveFileAs"]
        fn save_file_as(self: Pin<&mut LocalNote>, url: &QUrl, document: &QVariant) -> QString;

        #[qinvokable]
        #[cxx_name = "rebindFilePath"]
        fn rebind_file_path(self: Pin<&mut LocalNote>, new_url: &QUrl) -> bool;

        #[qinvokable]
        #[cxx_name = "createMarkdownFile"]
        fn create_markdown_file(self: &LocalNote, folder_url: &QUrl) -> QVariant;

        #[qinvokable]
        #[cxx_name = "createCanvasFile"]
        fn create_canvas_file(self: &LocalNote, folder_url: &QUrl) -> QVariant;

        #[qinvokable]
        #[cxx_name = "createFolder"]
        fn create_folder(self: &LocalNote, parent_url: &QUrl) -> QVariant;

        #[qinvokable]
        #[cxx_name = "renameItem"]
        fn rename_item(self: &LocalNote, url: &QUrl, new_name: &QString) -> QVariant;

        #[qinvokable]
        #[cxx_name = "moveItems"]
        fn move_items(
            self: &LocalNote,
            source_urls: &QStringList,
            destination_folder_url: &QUrl,
        ) -> QVariant;

        #[qinvokable]
        #[cxx_name = "rewriteClosedCanvases"]
        fn rewrite_closed_canvases(
            self: &LocalNote,
            workspace_url: &QUrl,
            relocations_json: &QString,
            skip_canvas_urls: &QStringList,
        ) -> i32;

        #[qinvokable]
        #[cxx_name = "duplicateItem"]
        fn duplicate_item(self: &LocalNote, url: &QUrl) -> QVariant;

        #[qinvokable]
        #[cxx_name = "trashItem"]
        fn trash_item(self: &LocalNote, url: &QUrl) -> QVariant;

        #[qinvokable]
        #[cxx_name = "revealInFileManager"]
        fn reveal_in_file_manager(self: &LocalNote, url: &QUrl) -> QString;

        #[qinvokable]
        #[cxx_name = "copyFileToClipboard"]
        fn copy_file_to_clipboard(self: &LocalNote, url: &QUrl) -> QString;

        #[qinvokable]
        #[cxx_name = "copyTextToClipboard"]
        fn copy_text_to_clipboard(self: &LocalNote, text: &QString);

        #[qinvokable]
        #[cxx_name = "localFilePath"]
        fn local_file_path(self: &LocalNote, url: &QUrl) -> QString;

        #[qinvokable]
        #[cxx_name = "splitFileName"]
        fn split_file_name(self: &LocalNote, name: &QString) -> QVariant;
    }
}

pub fn register_workspace_qml_types() {
    ffi::register_workspace_qml_types();
}

#[derive(Default)]
pub struct LocalNoteRust {
    note: NoteFile,
    workspace_folder: Option<PathBuf>,
}

impl ffi::LocalNote {
    fn remember_source(mut self: Pin<&mut Self>, document: &QVariant) {
        let source = String::from(&ffi::note_text(document));
        self.as_mut().rust_mut().note.remember_source(source);
    }

    fn is_modified(&self, document: &QVariant) -> bool {
        let source = String::from(&ffi::note_text(document));
        self.note.is_modified(&source)
    }

    fn disk_changed(&self) -> bool {
        self.note.disk_changed()
    }

    fn file_name(&self) -> QString {
        self.note
            .file_name()
            .map_or_else(QString::default, QString::from)
    }

    fn file_url(&self) -> QString {
        self.note
            .path()
            .and_then(path_url)
            .unwrap_or_default()
    }

    fn note_directory(&self) -> QString {
        self.note
            .note_directory()
            .and_then(|dir| dir.to_str())
            .map_or_else(QString::default, QString::from)
    }

    fn workspace_directory(&self) -> QString {
        self.workspace_folder
            .as_ref()
            .and_then(|dir| dir.to_str())
            .map_or_else(QString::default, QString::from)
    }

    fn list_folder(mut self: Pin<&mut Self>, url: &QUrl) -> QVariant {
        let result = local_path(url).and_then(|folder| {
            let response = build_directory_response(&folder)?;
            Ok((folder, response))
        });
        match result {
            Ok((folder, response)) => {
                self.as_mut().rust_mut().workspace_folder = Some(folder);
                QVariant::from(&response)
            }
            Err(error) => result_field("error", &QString::from(&error)),
        }
    }

    fn list_directory(&self, url: &QUrl) -> QVariant {
        match local_path(url).and_then(|folder| build_directory_response(&folder)) {
            Ok(response) => QVariant::from(&response),
            Err(error) => result_field("error", &QString::from(&error)),
        }
    }

    fn folder_stats(&self, url: &QUrl) -> QVariant {
        let result = local_path(url).and_then(|folder| {
            count_folder_contents(&folder).map_err(|error| error.to_string())
        });
        match result {
            Ok(stats) => {
                let mut map = VariantMap::default();
                let file_count = stats.file_count.min(i32::MAX as usize) as i32;
                let folder_count = stats.folder_count.min(i32::MAX as usize) as i32;
                map.insert(QString::from("fileCount"), QVariant::from(&file_count));
                map.insert(QString::from("folderCount"), QVariant::from(&folder_count));
                QVariant::from(&map)
            }
            Err(error) => result_field("error", &QString::from(&error)),
        }
    }

    fn ancestor_folders(&self, url: &QUrl) -> QVariant {
        let Some(workspace) = self.workspace_folder.as_ref() else {
            return QVariant::from(&QList::<QVariant>::default());
        };
        let Ok(path) = local_path(url) else {
            return QVariant::from(&QList::<QVariant>::default());
        };
        let ancestors: QList<QVariant> = ancestor_folder_paths(workspace, &path)
            .into_iter()
            .filter_map(|ancestor| path_url(&ancestor).map(|url| QVariant::from(&url)))
            .collect();
        QVariant::from(&ancestors)
    }

    fn file_kind(&self, url: &QUrl) -> QString {
        let Ok(path) = local_path(url) else {
            return QString::from("file");
        };
        if path.is_dir() {
            return QString::from(EntryKind::Folder.as_str());
        }
        QString::from(classify_file_kind(&path).as_str())
    }

    fn media_embed(&self, url: &QUrl) -> QString {
        let Ok(path) = local_path(url) else {
            return QString::default();
        };
        markdown_media_embed(&path, self.note.note_directory())
            .map_or_else(QString::default, |embed| QString::from(&embed))
    }

    fn cached_snapshot(&self, url: &QUrl, workspace: &QUrl, style: &QString) -> QString {
        let lookup = || {
            let path = local_path(url).ok()?;
            if classify_file_kind(&path) != EntryKind::Markdown {
                return None;
            }
            let root = snapshot_root(&path, workspace).ok()?;
            let workspace_dir = local_path(workspace).ok();
            read_snapshot(&path, &root, MARKDOWN_SNAPSHOT_VERSION, style, |revision| {
                read_file(&path).is_ok_and(|bytes| {
                    markdown_snapshot_is_current(&path, &bytes, workspace_dir.as_deref(), revision)
                })
            })
        };
        lookup().unwrap_or_default()
    }

    fn snapshot_revision(&self, workspace: &QUrl) -> QString {
        let revision = || {
            let file = self.note.disk_note()?;
            let workspace_dir = local_path(workspace).ok();
            let revision = markdown_snapshot_revision(file, workspace_dir.as_deref())?;
            Some(QString::from(revision.to_string()))
        };
        revision().unwrap_or_default()
    }

    fn snapshot_matches(&self, workspace: &QUrl, revision: &QString) -> bool {
        let Ok(revision) = serde_json::from_str(&String::from(revision)) else {
            return false;
        };
        self.note.disk_note().is_some_and(|file| {
            file_contents_match(&file.path, &file.bytes)
                && markdown_snapshot_is_current(
                    &file.path,
                    &file.bytes,
                    local_path(workspace).ok().as_deref(),
                    &revision,
                )
        })
    }

    fn save_snapshot(
        &self,
        workspace: &QUrl,
        image: &ffi::QImage,
        revision: &QString,
        style: &QString,
        width: i32,
        height: i32,
        corner_radius: f64,
    ) -> QString {
        let save = || {
            let file = self.note.disk_note()?;
            let revision: Value = serde_json::from_str(&String::from(revision)).ok()?;
            let workspace_dir = local_path(workspace).ok();
            if !file_contents_match(&file.path, &file.bytes)
                || !markdown_snapshot_is_current(
                    &file.path,
                    &file.bytes,
                    workspace_dir.as_deref(),
                    &revision,
                )
            {
                return None;
            }
            let root = snapshot_root(&file.path, workspace).ok()?;
            write_snapshot(
                &file.path,
                &root,
                image,
                (width, height),
                corner_radius,
                json!({
                    "version": MARKDOWN_SNAPSHOT_VERSION,
                    "style": String::from(style),
                    "empty": decode_source(&file.bytes).ok()?.trim().is_empty(),
                    "revision": revision,
                }),
            )
        };
        save().unwrap_or_default()
    }

    fn open_file(mut self: Pin<&mut Self>, url: &QUrl) -> QVariant {
        let result = local_path(url)
            .and_then(|path| self.as_mut().rust_mut().note.open(path))
            .map(QString::from);
        let (key, value) = match result {
            Ok(source) => ("source", source),
            Err(error) => ("error", QString::from(&error)),
        };
        result_field(key, &value)
    }

    fn save_file(mut self: Pin<&mut Self>, document: &QVariant) -> QString {
        let source = String::from(&ffi::note_text(document));
        error_message(self.as_mut().rust_mut().note.save(&source))
    }

    fn save_file_as(mut self: Pin<&mut Self>, url: &QUrl, document: &QVariant) -> QString {
        let source = String::from(&ffi::note_text(document));
        error_message(
            local_path(url).and_then(|path| self.as_mut().rust_mut().note.save_to(path, &source)),
        )
    }

    fn rebind_file_path(mut self: Pin<&mut Self>, new_url: &QUrl) -> bool {
        let Ok(new_path) = local_path(new_url) else {
            return false;
        };
        self.as_mut().rust_mut().note.rebind_file_path(new_path)
    }

    fn create_markdown_file(&self, folder_url: &QUrl) -> QVariant {
        let result = local_path(folder_url).and_then(|folder| create_markdown_file_in(&folder));
        match result {
            Ok(entry) => directory_entry_variant(&entry),
            Err(error) => result_field("error", &QString::from(&error)),
        }
    }

    fn create_canvas_file(&self, folder_url: &QUrl) -> QVariant {
        let result = local_path(folder_url).and_then(|folder| create_canvas_file_in(&folder));
        match result {
            Ok(entry) => directory_entry_variant(&entry),
            Err(error) => result_field("error", &QString::from(&error)),
        }
    }

    fn create_folder(&self, parent_url: &QUrl) -> QVariant {
        let result = local_path(parent_url).and_then(|parent| create_folder_in(&parent));
        match result {
            Ok(entry) => directory_entry_variant(&entry),
            Err(error) => result_field("error", &QString::from(&error)),
        }
    }

    fn rename_item(&self, url: &QUrl, new_name: &QString) -> QVariant {
        let new_name_str = String::from(new_name);
        let result = local_path(url).and_then(|current| {
            let old_url = path_url(&current)
                .ok_or_else(|| "The item path is not valid Unicode.".to_string())?;
            let (new_path, clean_name, is_dir, unchanged) =
                rename_local_item(&current, &new_name_str)?;
            let new_url = path_url(&new_path)
                .ok_or_else(|| "The renamed path is not valid Unicode.".to_string())?;
            let kind = if is_dir {
                EntryKind::Folder
            } else {
                classify_file_kind(&new_path)
            };
            Ok((old_url, new_url, clean_name, is_dir, kind, unchanged))
        });

        match result {
            Ok((old_url, new_url, name, is_dir, kind, unchanged)) => {
                let mut map = VariantMap::default();
                map.insert(QString::from("oldUrl"), QVariant::from(&old_url));
                map.insert(QString::from("url"), QVariant::from(&new_url));
                map.insert(
                    QString::from("name"),
                    QVariant::from(&QString::from(name.as_str())),
                );
                insert_display_name_fields(&mut map, &name, is_dir);
                map.insert(QString::from("isDir"), QVariant::from(&is_dir));
                map.insert(
                    QString::from("kind"),
                    QVariant::from(&QString::from(kind.as_str())),
                );
                map.insert(QString::from("unchanged"), QVariant::from(&unchanged));
                QVariant::from(&map)
            }
            Err(error) => result_field("error", &QString::from(&error)),
        }
    }

    fn move_items(
        &self,
        source_urls: &QStringList,
        destination_folder_url: &QUrl,
    ) -> QVariant {
        let dest_path = match local_path(destination_folder_url) {
            Ok(path) => path,
            Err(error) => return result_field("error", &QString::from(&error)),
        };

        let mut sources = Vec::new();
        for url_str in source_urls.iter() {
            let raw = String::from(url_str);
            if raw.trim().is_empty() {
                continue;
            }
            let qurl = QUrl::from(url_str);
            match local_path(&qurl) {
                Ok(path) => sources.push(path),
                Err(error) => return result_field("error", &QString::from(&error)),
            }
        }

        let outcome = move_local_items(&sources, &dest_path);
        let moved_list: QList<QVariant> = outcome
            .moved
            .iter()
            .filter_map(|item| {
                let old_url = path_url(&item.old_path)?;
                let new_url = path_url(&item.new_path)?;
                let mut map = VariantMap::default();
                map.insert(QString::from("oldUrl"), QVariant::from(&old_url));
                map.insert(QString::from("url"), QVariant::from(&new_url));
                map.insert(
                    QString::from("name"),
                    QVariant::from(&QString::from(item.name.as_str())),
                );
                insert_display_name_fields(&mut map, &item.name, item.is_dir);
                map.insert(QString::from("isDir"), QVariant::from(&item.is_dir));
                map.insert(
                    QString::from("kind"),
                    QVariant::from(&QString::from(item.kind.as_str())),
                );
                Some(QVariant::from(&map))
            })
            .collect();

        let mut response = VariantMap::default();
        response.insert(QString::from("moved"), QVariant::from(&moved_list));
        if let Some(dest_url) = path_url(&dest_path) {
            response.insert(QString::from("destinationUrl"), QVariant::from(&dest_url));
        }
        if let Some(error) = outcome.error {
            response.insert(
                QString::from("error"),
                QVariant::from(&QString::from(&error)),
            );
        }
        QVariant::from(&response)
    }

    fn rewrite_closed_canvases(
        &self,
        workspace_url: &QUrl,
        relocations_json: &QString,
        skip_canvas_urls: &QStringList,
    ) -> i32 {
        let Ok(workspace_root) = local_path(workspace_url) else {
            return 0;
        };
        let Ok(items) = serde_json::from_str::<Vec<Value>>(&String::from(relocations_json)) else {
            return 0;
        };
        let relocations: Vec<ReferenceRelocation> = items
            .into_iter()
            .filter_map(|item| {
                let old_url = item.get("oldUrl")?.as_str()?;
                let new_url = item.get("newUrl")?.as_str()?;
                let is_dir = item.get("isDir").and_then(Value::as_bool).unwrap_or(false);
                let old_path = local_path(&QUrl::from(&QString::from(old_url))).ok()?;
                let new_path = local_path(&QUrl::from(&QString::from(new_url))).ok()?;
                Some(ReferenceRelocation {
                    old_path,
                    new_path,
                    is_dir,
                })
            })
            .collect();
        if relocations.is_empty() {
            return 0;
        }
        let skip_paths: Vec<PathBuf> = skip_canvas_urls
            .iter()
            .filter_map(|url| local_path(&QUrl::from(url)).ok())
            .collect();
        let report = core_rewrite_closed_canvases(&workspace_root, &relocations, &skip_paths);
        report.updated.min(i32::MAX as usize) as i32
    }

    fn duplicate_item(&self, url: &QUrl) -> QVariant {
        let result = local_path(url).and_then(|source| duplicate_local_item(&source));
        match result {
            Ok(entry) => directory_entry_variant(&entry),
            Err(error) => result_field("error", &QString::from(&error)),
        }
    }

    fn trash_item(&self, url: &QUrl) -> QVariant {
        let result = local_path(url).and_then(|path| {
            let encoded_url = path_url(&path)
                .ok_or_else(|| "The item path is not valid Unicode.".to_string())?;
            let is_dir = fs::metadata(&path).map(|m| m.is_dir()).unwrap_or(false);
            let path_str = path
                .to_str()
                .ok_or_else(|| "The item path is not valid Unicode.".to_string())?;
            let error = ffi::trash_local_path(&QString::from(path_str));
            if !error.is_empty() {
                return Err(String::from(&error));
            }
            Ok((encoded_url, is_dir))
        });

        match result {
            Ok((encoded_url, is_dir)) => {
                let mut map = VariantMap::default();
                let ok = true;
                map.insert(QString::from("ok"), QVariant::from(&ok));
                map.insert(QString::from("url"), QVariant::from(&encoded_url));
                map.insert(QString::from("isDir"), QVariant::from(&is_dir));
                QVariant::from(&map)
            }
            Err(error) => result_field("error", &QString::from(&error)),
        }
    }

    fn reveal_in_file_manager(&self, url: &QUrl) -> QString {
        let result = local_path(url).and_then(|path| {
            let path_str = path
                .to_str()
                .ok_or_else(|| "The item path is not valid Unicode.".to_string())?;
            let error = ffi::reveal_local_path(&QString::from(path_str));
            if !error.is_empty() {
                return Err(String::from(&error));
            }
            Ok(())
        });
        error_message(result)
    }

    fn copy_file_to_clipboard(&self, url: &QUrl) -> QString {
        let result = local_path(url).and_then(|path| {
            let path_str = path
                .to_str()
                .ok_or_else(|| "The item path is not valid Unicode.".to_string())?;
            let error = ffi::copy_file_url_to_clipboard(&QString::from(path_str));
            if !error.is_empty() {
                return Err(String::from(&error));
            }
            Ok(())
        });
        error_message(result)
    }

    fn copy_text_to_clipboard(&self, text: &QString) {
        ffi::set_clipboard_text(text);
    }

    fn local_file_path(&self, url: &QUrl) -> QString {
        local_path(url)
            .ok()
            .and_then(|path| path.to_str().map(QString::from))
            .unwrap_or_default()
    }

    fn split_file_name(&self, name: &QString) -> QVariant {
        let name_str = String::from(name);
        let display = parse_file_display_name(&name_str);
        let mut map = VariantMap::default();
        map.insert(
            QString::from("baseName"),
            QVariant::from(&QString::from(display.base_name)),
        );
        map.insert(
            QString::from("extension"),
            QVariant::from(&QString::from(display.full_extension)),
        );
        map.insert(
            QString::from("visibleExtension"),
            QVariant::from(&QString::from(display.visible_extension)),
        );
        QVariant::from(&map)
    }
}

pub(crate) fn local_path(url: &QUrl) -> Result<PathBuf, String> {
    url.to_local_file()
        .map(|path| PathBuf::from(String::from(&path)))
        .ok_or_else(|| "Choose a local file or folder.".into())
}

pub(crate) fn path_url(path: &Path) -> Option<QString> {
    let url = QUrl::from_local_file(&QString::from(path.to_str()?));
    // Provide one encoded form for both the list and the open note's identity in QML.
    Some(QString::from(url.to_encoded().to_string()))
}

fn insert_display_name_fields(map: &mut VariantMap, name: &str, is_dir: bool) {
    if is_dir {
        map.insert(
            QString::from("baseName"),
            QVariant::from(&QString::from(name)),
        );
        map.insert(
            QString::from("visibleExtension"),
            QVariant::from(&QString::default()),
        );
    } else {
        let display = parse_file_display_name(name);
        map.insert(
            QString::from("baseName"),
            QVariant::from(&QString::from(display.base_name)),
        );
        map.insert(
            QString::from("visibleExtension"),
            QVariant::from(&QString::from(display.visible_extension)),
        );
    }
}

fn build_directory_response(folder: &Path) -> Result<VariantMap, String> {
    let entries = directory_entries(folder).map_err(|error| error.to_string())?;
    let entries: QList<QVariant> = entries
        .into_iter()
        .filter_map(|entry| {
            let url = path_url(&entry.path)?;
            let mut item = VariantMap::default();
            item.insert(
                QString::from("name"),
                QVariant::from(&QString::from(entry.name.as_str())),
            );
            insert_display_name_fields(&mut item, &entry.name, entry.is_dir);
            item.insert(QString::from("url"), QVariant::from(&url));
            item.insert(QString::from("isDir"), QVariant::from(&entry.is_dir));
            item.insert(
                QString::from("kind"),
                QVariant::from(&QString::from(entry.kind.as_str())),
            );
            Some(QVariant::from(&item))
        })
        .collect();
    let folder_url =
        path_url(folder).ok_or_else(|| "The folder path is not valid Unicode.".to_string())?;
    let name = folder.file_name().unwrap_or(folder.as_os_str());
    let mut response = VariantMap::default();
    response.insert(
        QString::from("name"),
        QVariant::from(&QString::from(name.to_string_lossy().as_ref())),
    );
    response.insert(QString::from("url"), QVariant::from(&folder_url));
    response.insert(QString::from("entries"), QVariant::from(&entries));
    Ok(response)
}

pub(crate) fn result_field(key: &str, value: &QString) -> QVariant {
    let mut response = VariantMap::default();
    response.insert(QString::from(key), QVariant::from(value));
    QVariant::from(&response)
}

fn directory_entry_variant(entry: &DirectoryEntry) -> QVariant {
    let Some(url) = path_url(&entry.path) else {
        return result_field(
            "error",
            &QString::from("The item path is not valid Unicode."),
        );
    };
    let mut item = VariantMap::default();
    item.insert(
        QString::from("name"),
        QVariant::from(&QString::from(entry.name.as_str())),
    );
    insert_display_name_fields(&mut item, &entry.name, entry.is_dir);
    item.insert(QString::from("url"), QVariant::from(&url));
    item.insert(QString::from("isDir"), QVariant::from(&entry.is_dir));
    item.insert(
        QString::from("kind"),
        QVariant::from(&QString::from(entry.kind.as_str())),
    );
    QVariant::from(&item)
}

fn error_message(result: Result<(), String>) -> QString {
    result
        .err()
        .map_or_else(QString::default, |error| QString::from(&error))
}

#[cfg(test)]
mod tests {
    use super::{ffi, local_path, path_url};
    use cxx_qt_lib::QUrl;
    use std::path::Path;

    #[test]
    fn workspace_note_url_round_trips_a_filename_with_reserved_characters() {
        let path = if cfg!(windows) {
            Path::new("C:/Notes/My #100% 📓.md")
        } else {
            Path::new("/Notes/My #100% 📓.md")
        };
        let url = path_url(path).unwrap();
        assert!(String::from(&url).ends_with("/My%20%23100%25%20%F0%9F%93%93.md"));
        assert_eq!(local_path(&QUrl::from(&url)).unwrap(), path);
    }

    #[test]
    fn resolves_encoded_folder_urls_for_workspace_watcher() {
        let path = if cfg!(windows) {
            Path::new("C:/Notes/My #100% Folder 📓")
        } else {
            Path::new("/Notes/My #100% Folder 📓")
        };
        let url = path_url(path).unwrap();
        let watched = ffi::watched_local_path_from_url(&url);
        assert_eq!(Path::new(String::from(&watched).as_str()), path);
    }
}
