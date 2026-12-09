use std::{
    collections::HashSet,
    fs,
    io::Write,
    path::{Path, PathBuf},
    pin::Pin,
    time::UNIX_EPOCH,
};

use cxx_qt::CxxQtType;
use cxx_qt_lib::{
    QByteArray, QList, QMap, QMapPair_QString_QVariant, QString, QStringList, QUrl, QVariant,
};
use notes_core::{document_spans, reading_spans, MediaSyntax};
use serde_json::{json, Map, Value};

use crate::file_snapshot::{content_hash, read_snapshot, snapshot_root, write_snapshot};

// Bump when a rendering change requires existing Markdown snapshots to be regenerated.
const MARKDOWN_SNAPSHOT_VERSION: u64 = 4;

type VariantMap = QMap<QMapPair_QString_QVariant>;

#[cxx_qt::bridge]
mod ffi {
    unsafe extern "C++" {
        include!("cxx-qt-lib/qbytearray.h");
        type QByteArray = cxx_qt_lib::QByteArray;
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
        #[cxx_name = "writeNoteFile"]
        fn write_note_file(path: &QString, bytes: &QByteArray) -> QString;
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
    saved_source: QString,
    file: Option<DiskNote>,
    workspace_folder: Option<PathBuf>,
}

struct DiskNote {
    path: PathBuf,
    bytes: Vec<u8>,
}

impl ffi::LocalNote {
    fn remember_source(mut self: Pin<&mut Self>, document: &QVariant) {
        self.as_mut().rust_mut().saved_source = ffi::note_text(document);
    }

    fn is_modified(&self, document: &QVariant) -> bool {
        self.saved_source != ffi::note_text(document)
    }

    fn disk_changed(&self) -> bool {
        self.file
            .as_ref()
            .is_some_and(|file| !file_contents_match(&file.path, &file.bytes))
    }

    fn file_name(&self) -> QString {
        self.file
            .as_ref()
            .and_then(|file| file.path.file_name())
            .and_then(|name| name.to_str())
            .map_or_else(QString::default, QString::from)
    }

    fn file_url(&self) -> QString {
        self.file
            .as_ref()
            .and_then(|file| path_url(&file.path))
            .unwrap_or_default()
    }

    fn note_directory(&self) -> QString {
        self.file
            .as_ref()
            .and_then(|file| file.path.parent())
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
        let directory = self.file.as_ref().and_then(|file| file.path.parent());
        markdown_media_embed(&path, directory)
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
            let file = self.file.as_ref()?;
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
        self.file.as_ref().is_some_and(|file| {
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
            let file = self.file.as_ref()?;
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
        let result: Result<QString, String> = (|| {
            let path = local_path(url)?;
            let bytes = read_file(&path)?;
            let source = QString::from(decode_source(&bytes)?);
            self.as_mut().rust_mut().file = Some(DiskNote { path, bytes });
            Ok(source)
        })();
        let (key, value) = match result {
            Ok(source) => ("source", source),
            Err(error) => ("error", QString::from(&error)),
        };
        result_field(key, &value)
    }

    fn save_file(self: Pin<&mut Self>, document: &QVariant) -> QString {
        let Some(path) = self.file.as_ref().map(|file| file.path.clone()) else {
            return QString::from("Choose a location for this note.");
        };
        error_message(self.save_to(path, document))
    }

    fn save_file_as(self: Pin<&mut Self>, url: &QUrl, document: &QVariant) -> QString {
        error_message(local_path(url).and_then(|path| self.save_to(path, document)))
    }

    fn save_to(mut self: Pin<&mut Self>, path: PathBuf, document: &QVariant) -> Result<(), String> {
        let source = ffi::note_text(document);
        let original = self.file.as_ref();
        if let Some(file) = original.filter(|file| same_path(&file.path, &path)) {
            if !file_contents_match(&path, &file.bytes) {
                return Err("The file changed on disk or can no longer be read. Use Save As to keep your edits in a different file.".into());
            }
            if source == self.saved_source {
                return Ok(());
            }
        }

        let bytes = match original {
            Some(file) if source == self.saved_source => file.bytes.clone(),
            _ => encode_source(
                &String::from(&source),
                original.map(|file| file.bytes.as_slice()),
            ),
        };
        write_file_atomically(&path, &bytes)?;

        let mut note = self.as_mut().rust_mut();
        note.saved_source = source;
        note.file = Some(DiskNote { path, bytes });
        Ok(())
    }

    fn rebind_file_path(mut self: Pin<&mut Self>, new_url: &QUrl) -> bool {
        let Ok(new_path) = local_path(new_url) else {
            return false;
        };
        let mut note = self.as_mut().rust_mut();
        let Some(file) = note.file.as_mut() else {
            return false;
        };
        file.path = new_path;
        true
    }

    fn create_markdown_file(&self, folder_url: &QUrl) -> QVariant {
        let result = local_path(folder_url).and_then(|folder| create_markdown_file_in(&folder));
        match result {
            Ok(entry) => directory_entry_variant(&entry),
            Err(error) => result_field("error", &QString::from(&error)),
        }
    }

    fn create_canvas_file(&self, folder_url: &QUrl) -> QVariant {
        let result = local_path(folder_url).and_then(|folder| {
            let bytes = notes_core::canvas::CanvasDocument::default().encode()?;
            create_file_in(
                &folder,
                "New Canvas",
                "canvas.json",
                EntryKind::Canvas,
                &bytes,
            )
        });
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

fn markdown_media_embed(path: &Path, note_dir: Option<&Path>) -> Option<String> {
    let kind = classify_file_kind(path);
    if !path.is_file() || !matches!(kind, EntryKind::Image | EntryKind::Video) {
        return None;
    }

    let url = String::from(&path_url(path)?);
    let relative = note_dir.and_then(|directory| {
        directory
            .ancestors()
            .enumerate()
            .find_map(|(levels, ancestor)| {
                let base = String::from(&path_url(ancestor)?);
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

/// Resolve a Markdown or wiki media reference to an existing local regular file.
///
/// - Standard Markdown relative destinations resolve against `note_dir`.
/// - Wiki names resolve against `workspace_dir`, falling back to `note_dir` when no workspace is open.
/// - Absolute local paths and `file:` URLs are supported for both syntaxes.
/// - URL path escapes are decoded at most once while keeping literal filename characters intact.
pub(crate) fn resolve_local_media_path(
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

    // Standard Markdown: decode URL percent-escapes once first, then fall back to the
    // literal filename if a file on disk literally contains `%XX`.
    // Resolve against note_dir first, falling back to workspace_dir when the note is in a
    // subfolder and references a workspace-relative asset path.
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

/// Resolution outcome for an attachment reference in a Markdown document.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) enum AttachmentResolution {
    LocalExisting(PathBuf),
    Remote(String),
    LocalMissing {
        candidate: Option<PathBuf>,
        normalized_key: String,
    },
}

/// Resolve a Markdown/wiki attachment reference to an existing local file, a remote HTTP(S) URL,
/// or a missing local reference with a stable deduplication key.
pub(crate) fn resolve_attachment_reference(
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

fn normalize_lexical_path(path: &Path) -> PathBuf {
    use std::path::Component;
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
pub(crate) fn format_file_size(bytes: u64) -> String {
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

/// Return a freshness key combining canonical path, file size, and modification time.
pub(crate) fn file_freshness_key(path: &Path) -> Option<String> {
    let (size, modified_ns) = file_size_and_modified_ns(path)?;
    let canonical = fs::canonicalize(path).unwrap_or_else(|_| path.to_path_buf());
    Some(format!(
        "{}|{size}|{modified_ns}",
        canonical.to_string_lossy()
    ))
}

pub(crate) fn file_size_and_modified_ns(path: &Path) -> Option<(u64, u128)> {
    let meta = fs::metadata(path).ok()?;
    if !meta.is_file() {
        return None;
    }
    let modified_ns = meta
        .modified()
        .ok()
        .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
        .map_or(0, |d| d.as_nanos());
    Some((meta.len(), modified_ns))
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

/// Return a URL scheme if `value` begins with `<scheme>:` (length >= 2 so Windows drive
/// letters like `C:\foo` are not mistaken for URL schemes).
fn url_scheme(value: &str) -> Option<&str> {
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

fn parse_file_url(url: &str) -> Option<PathBuf> {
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

fn percent_decode_once(input: &str) -> String {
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

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum EntryKind {
    Folder,
    Markdown,
    Canvas,
    Image,
    Video,
    File,
}

impl EntryKind {
    pub(crate) fn as_str(self) -> &'static str {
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

#[derive(Debug, Clone, PartialEq, Eq)]
struct DirectoryEntry {
    name: String,
    path: PathBuf,
    is_dir: bool,
    kind: EntryKind,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) struct FileDisplayName<'a> {
    pub base_name: &'a str,
    pub full_extension: &'a str,
    pub visible_extension: &'a str,
}

impl FileDisplayName<'_> {
    pub(crate) fn display_title(&self) -> String {
        let mut out = String::with_capacity(self.base_name.len() + self.visible_extension.len());
        out.push_str(self.base_name);
        out.push_str(self.visible_extension);
        out
    }
}

/// Parse a filename into its base name, full on-disk extension, and visible display extension.
///
/// Mirrors the AppKit `FileDisplayName` rules:
/// - `.note.json` hides `.json` and displays `.note` while preserving `note.json` on disk.
/// - `.canvas.json` hides `.json` and displays `.canvas` while preserving `canvas.json` on disk.
/// - All other files display their trailing `.ext` extension as-is.
/// - Extensionless names, dotfiles (e.g. `.gitignore`), and trailing dots have no extension.
pub(crate) fn parse_file_display_name(name: &str) -> FileDisplayName<'_> {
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

fn insert_display_name_fields(map: &mut VariantMap, name: &str, is_dir: bool) {
    if is_dir {
        map.insert(QString::from("baseName"), QVariant::from(&QString::from(name)));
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

fn directory_entries(folder: &Path) -> std::io::Result<Vec<DirectoryEntry>> {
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

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub(crate) struct FolderStats {
    pub file_count: usize,
    pub folder_count: usize,
}

/// Recursively count visible (non-hidden) regular files and subfolders inside `folder`,
/// matching the sidebar's visibility rules while guarding against circular directory symlinks.
fn count_folder_contents(folder: &Path) -> std::io::Result<FolderStats> {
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

fn is_hidden_entry(name: &str) -> bool {
    name.starts_with('.')
}

pub(crate) fn classify_file_kind(path: &Path) -> EntryKind {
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

pub(crate) fn is_image_extension(extension: &str) -> bool {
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

pub(crate) fn is_audio_extension(extension: &str) -> bool {
    matches!(
        extension.to_ascii_lowercase().as_str(),
        "mp3" | "wav" | "m4a" | "ogg" | "flac" | "aac" | "opus"
    )
}

pub(crate) fn is_video_extension(extension: &str) -> bool {
    matches!(
        extension.to_ascii_lowercase().as_str(),
        "mp4" | "mov" | "avi" | "mkv" | "m4v" | "webm"
    )
}

pub(crate) fn is_video_path(path: &Path) -> bool {
    path.extension()
        .and_then(|ext| ext.to_str())
        .is_some_and(is_video_extension)
}

fn ancestor_folder_paths(workspace: &Path, target: &Path) -> Vec<PathBuf> {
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

pub(crate) fn result_field(key: &str, value: &QString) -> QVariant {
    let mut response = VariantMap::default();
    response.insert(QString::from(key), QVariant::from(value));
    QVariant::from(&response)
}

pub(crate) fn write_file_atomically(path: &Path, bytes: &[u8]) -> Result<(), String> {
    let error = ffi::write_note_file(
        &QString::from(path.to_str().ok_or("The file path is not valid Unicode.")?),
        &QByteArray::from(bytes),
    );
    if error.is_empty() {
        Ok(())
    } else {
        Err(String::from(&error))
    }
}

pub(crate) fn same_path(first: &Path, second: &Path) -> bool {
    first == second
        || fs::canonicalize(first)
            .ok()
            .zip(fs::canonicalize(second).ok())
            .is_some_and(|(first, second)| first == second)
}

pub(crate) fn file_contents_match(path: &Path, expected: &[u8]) -> bool {
    read_file(path).is_ok_and(|bytes| bytes == expected)
}

pub(crate) fn read_file(path: &Path) -> Result<Vec<u8>, String> {
    let read = || {
        if !fs::metadata(path)?.is_file() {
            return Err(std::io::Error::other(
                "The selection is not a regular file.",
            ));
        }
        fs::read(path)
    };
    read().map_err(|error| error.to_string())
}

fn decode_source(bytes: &[u8]) -> Result<&str, String> {
    if bytes.contains(&0) {
        return Err("This file is not UTF-8 text.".into());
    }
    std::str::from_utf8(bytes.strip_prefix(b"\xef\xbb\xbf").unwrap_or(bytes))
        .map_err(|_| "This file is not UTF-8 text.".into())
}

fn markdown_snapshot_revision(file: &DiskNote, workspace_dir: Option<&Path>) -> Option<Value> {
    let source = decode_source(&file.bytes)
        .ok()?
        .replace("\r\n", "\n")
        .replace('\r', "\n");
    let mut markdown = Map::new();
    let mut wiki = Map::new();
    for span in document_spans(&source)
        .media
        .into_iter()
        .chain(reading_spans(&source).inline_media)
    {
        let is_wiki = span.syntax == MediaSyntax::Wiki;
        let references = if is_wiki { &mut wiki } else { &mut markdown };
        references
            .entry(span.reference.to_string())
            .or_insert_with(|| {
                json!(attachment_version(
                    &span.reference,
                    is_wiki,
                    &file.path,
                    workspace_dir
                ))
            });
    }
    Some(json!({
        "source": String::from(&content_hash(&file.bytes)),
        "markdown": markdown,
        "wiki": wiki,
    }))
}

fn markdown_snapshot_is_current(
    path: &Path,
    bytes: &[u8],
    workspace_dir: Option<&Path>,
    revision: &Value,
) -> bool {
    revision["source"].as_str() == Some(String::from(&content_hash(bytes)).as_str())
        && [("markdown", false), ("wiki", true)]
            .into_iter()
            .all(|(syntax, is_wiki)| {
                revision[syntax].as_object().is_some_and(|references| {
                    references.iter().all(|(reference, value)| {
                        *value == json!(attachment_version(reference, is_wiki, path, workspace_dir))
                    })
                })
            })
}

fn attachment_version(
    reference: &str,
    is_wiki: bool,
    path: &Path,
    workspace_dir: Option<&Path>,
) -> Option<String> {
    let attachment = resolve_local_media_path(reference, is_wiki, path.parent(), workspace_dir)?;
    file_freshness_key(&attachment)
}

fn encode_source(source: &str, original: Option<&[u8]>) -> Vec<u8> {
    let original = original.unwrap_or_default();
    let first_line_break = original
        .iter()
        .position(|byte| matches!(byte, b'\r' | b'\n'));
    let line_ending = match first_line_break.map(|index| &original[index..]) {
        Some([b'\r', b'\n', ..]) => "\r\n",
        Some([b'\r', ..]) => "\r",
        _ => "\n",
    };
    let mut bytes = Vec::new();
    if original.starts_with(b"\xef\xbb\xbf") {
        bytes.extend_from_slice(b"\xef\xbb\xbf");
    }
    if line_ending == "\n" {
        bytes.extend_from_slice(source.as_bytes());
    } else {
        bytes.extend_from_slice(source.replace('\n', line_ending).as_bytes());
    }
    bytes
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

fn validate_item_name(raw: &str) -> Result<String, String> {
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

fn split_name_and_extension(name: &str) -> (&str, &str) {
    let display = parse_file_display_name(name);
    (display.base_name, display.full_extension)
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

fn create_markdown_file_in(folder: &Path) -> Result<DirectoryEntry, String> {
    create_file_in(folder, "New File", "md", EntryKind::Markdown, &[])
}

fn create_file_in(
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

fn create_folder_in(parent: &Path) -> Result<DirectoryEntry, String> {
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

pub(crate) fn rename_local_item(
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

#[derive(Debug, Clone, PartialEq, Eq)]
struct MovedItem {
    old_path: PathBuf,
    new_path: PathBuf,
    name: String,
    is_dir: bool,
    kind: EntryKind,
}

#[derive(Debug, Clone, PartialEq, Eq)]
struct MoveItemsOutcome {
    moved: Vec<MovedItem>,
    error: Option<String>,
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

fn move_local_items(sources: &[PathBuf], destination_dir: &Path) -> MoveItemsOutcome {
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

fn duplicate_local_item(source: &Path) -> Result<DirectoryEntry, String> {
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
            // Copy symlink targets safely when pointing to regular files.
            if let Ok(meta) = fs::metadata(&src_path) {
                if meta.is_file() {
                    fs::copy(&src_path, &dst_path)?;
                }
            }
        }
    }
    Ok(())
}

fn error_message(result: Result<(), String>) -> QString {
    result
        .err()
        .map_or_else(QString::default, |error| QString::from(&error))
}

#[cfg(test)]
mod tests {
    use super::{
        ancestor_folder_paths, decode_source, directory_entries, encode_source, ffi,
        file_freshness_key, local_path, markdown_media_embed, path_url, percent_decode_once,
        resolve_local_media_path, EntryKind,
    };
    use cxx_qt_lib::QUrl;
    use std::{
        fs,
        path::Path,
        time::{SystemTime, UNIX_EPOCH},
    };

    #[test]
    fn markdown_snapshot_expires_when_saved_bytes_or_local_attachments_change() {
        let root =
            std::env::temp_dir().join(format!("happynotes-markdown-{}", uuid::Uuid::new_v4()));
        let folder = root.join("notes");
        fs::create_dir_all(&folder).unwrap();
        let file = super::DiskNote {
            path: folder.join("Plan.md"),
            bytes: b"\xef\xbb\xbf# Plan\r\n\r\nSee ![image](local.png).\r\n\r\n![[workspace.png]]"
                .to_vec(),
        };
        let local_image = folder.join("local.png");
        let wiki_image = root.join("workspace.png");
        fs::write(&local_image, b"local image").unwrap();
        let revision = super::markdown_snapshot_revision(&file, Some(&root)).unwrap();
        let is_current =
            |bytes| super::markdown_snapshot_is_current(&file.path, bytes, Some(&root), &revision);

        assert!(is_current(&file.bytes));
        let mut edited = file.bytes.clone();
        edited[5] = b'F';
        assert!(!is_current(&edited));
        assert!(!is_current(&file.bytes[3..]));

        fs::write(&wiki_image, b"new workspace image").unwrap();
        assert!(!is_current(&file.bytes));
        fs::remove_file(wiki_image).unwrap();
        assert!(is_current(&file.bytes));

        fs::write(local_image, b"updated local image").unwrap();
        assert!(!is_current(&file.bytes));
        fs::remove_dir_all(root).unwrap();
    }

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
    fn decodes_percent_escapes_once_and_keeps_literal_characters() {
        assert_eq!(percent_decode_once("My%20%23100%25.png"), "My #100%.png");
        assert_eq!(percent_decode_once("file%2520name.png"), "file%20name.png");
        assert_eq!(percent_decode_once("100% ok #1.png"), "100% ok #1.png");
    }

    #[test]
    fn dropped_media_embed_resolves_escaped_filenames() {
        let stamp = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let root = std::env::temp_dir().join(format!("notes_media_embed_{stamp}"));
        let note_dir = root.join("notes");
        fs::create_dir_all(&note_dir).unwrap();
        let asset = root.join("My #100% &copy; (🎬).mp4");
        fs::write(&asset, b"video").unwrap();

        for directory in [Some(note_dir.as_path()), None] {
            let embed = markdown_media_embed(&asset, directory).unwrap();
            if directory.is_some() {
                assert!(embed.starts_with("![](<../"));
            }
            let spans = notes_core::document_spans(&embed);
            assert_eq!(spans.media.len(), 1);
            let resolved =
                resolve_local_media_path(&spans.media[0].reference, false, directory, None)
                    .unwrap();
            assert!(super::same_path(&resolved, &asset));
        }

        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn resolves_markdown_and_wiki_local_media_paths() {
        let stamp = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let root = std::env::temp_dir().join(format!("notes_media_resolve_{stamp}"));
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

        // Standard Markdown resolves relative to note_dir, decoding URL escapes once.
        assert_eq!(
            resolve_local_media_path(
                "sub/My%20%23100%25%20photo.png",
                false,
                Some(&note_dir),
                Some(&workspace_dir)
            ),
            Some(md_file.clone())
        );
        // Literal `#` and `%` in Markdown destinations stay intact.
        assert_eq!(
            resolve_local_media_path(
                "sub/My #100% photo.png",
                false,
                Some(&note_dir),
                Some(&workspace_dir)
            ),
            Some(md_file.clone())
        );
        // `%2520` decodes once to `%20`, matching a literal `file%20name.png`.
        assert_eq!(
            resolve_local_media_path("file%2520name.png", false, Some(&note_dir), None),
            Some(literal_pct.clone())
        );
        // Standard Markdown falls back to workspace_dir when not found in note_dir.
        assert_eq!(
            resolve_local_media_path("shot.png", false, Some(&note_dir), Some(&workspace_dir)),
            Some(ws_file.clone())
        );
        // Wiki resolves against workspace_dir when open.
        assert_eq!(
            resolve_local_media_path("shot.png", true, Some(&note_dir), Some(&workspace_dir)),
            Some(ws_file.clone())
        );
        // Wiki falls back to note_dir when no workspace is open.
        assert_eq!(
            resolve_local_media_path("local-only.png", true, Some(&note_dir), None),
            Some(note_only_wiki.clone())
        );
        // Absolute path and file: URL work for both syntaxes.
        assert_eq!(
            resolve_local_media_path(ws_file.to_str().unwrap(), false, None, None),
            Some(ws_file.clone())
        );
        let file_url = String::from(&path_url(&md_file).unwrap());
        assert_eq!(
            resolve_local_media_path(&file_url, true, None, None),
            Some(md_file.clone())
        );
        // Unsupported schemes, missing files, and directories return None.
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
        let stamp = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let root = std::env::temp_dir().join(format!("notes_dir_listing_{stamp}"));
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

        // Nested subfolder listing and URL round-tripping with reserved characters.
        let sub_url = path_url(&sub_nested).unwrap();
        let round_tripped = local_path(&QUrl::from(&sub_url)).unwrap();
        let nested_entries = directory_entries(&round_tripped).unwrap();
        assert_eq!(nested_entries.len(), 1);
        assert_eq!(nested_entries[0].name, "child.txt");
        assert!(!nested_entries[0].is_dir);
        assert_eq!(nested_entries[0].kind, EntryKind::File);

        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn finds_ancestor_folders_inside_workspace() {
        let stamp = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let root = std::env::temp_dir().join(format!("notes_ancestors_{stamp}"));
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

    #[test]
    fn decodes_utf8_with_optional_bom_and_rejects_invalid_bytes() {
        assert_eq!(
            decode_source(b"\xef\xbb\xbf# Heading\r\n"),
            Ok("# Heading\r\n")
        );
        assert_eq!(decode_source("📝".as_bytes()), Ok("📝"));
        assert!(decode_source(b"\xef\xbb\xbf\xff").is_err());
        assert!(decode_source(b"binary\x00data").is_err());
    }

    #[test]
    fn writes_edited_notes_using_the_original_bom_and_first_line_ending() {
        let source = "# Edited\n\u{a0}📝\n";
        assert_eq!(
            encode_source(source, Some(b"\xef\xbb\xbf# Original\r\n\n\r")),
            "\u{feff}# Edited\r\n\u{a0}📝\r\n".as_bytes()
        );
        assert_eq!(
            encode_source(source, Some(b"original\rtext\n")),
            "# Edited\r\u{a0}📝\r".as_bytes()
        );
        assert_eq!(encode_source(source, None), source.as_bytes());
    }

    #[test]
    fn creates_unique_markdown_files_and_folders() {
        let stamp = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let root = std::env::temp_dir().join(format!("notes_create_items_{stamp}"));
        fs::create_dir_all(&root).unwrap();

        let f1 = super::create_markdown_file_in(&root).unwrap();
        let f2 = super::create_markdown_file_in(&root).unwrap();
        assert_eq!(f1.name, "New File.md");
        assert_eq!(f2.name, "New File 2.md");
        assert_eq!(f1.kind, EntryKind::Markdown);
        assert!(f1.path.is_file() && f2.path.is_file());

        let d1 = super::create_folder_in(&root).unwrap();
        let d2 = super::create_folder_in(&root).unwrap();
        assert_eq!(d1.name, "New Folder");
        assert_eq!(d2.name, "New Folder 2");
        assert!(d1.is_dir && d2.is_dir);
        assert!(d1.path.is_dir() && d2.path.is_dir());

        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn duplicates_files_and_folders_with_copy_numbering() {
        let stamp = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let root = std::env::temp_dir().join(format!("notes_duplicate_items_{stamp}"));
        fs::create_dir_all(&root).unwrap();

        let note = root.join("Meeting.md");
        fs::write(&note, b"# Notes").unwrap();
        let copy1 = super::duplicate_local_item(&note).unwrap();
        let copy2 = super::duplicate_local_item(&note).unwrap();
        let copy_of_copy = super::duplicate_local_item(&copy1.path).unwrap();
        assert_eq!(copy1.name, "Meeting Copy.md");
        assert_eq!(copy2.name, "Meeting Copy 2.md");
        assert_eq!(copy_of_copy.name, "Meeting Copy 3.md");
        assert_eq!(fs::read(&copy1.path).unwrap(), b"# Notes");

        let folder = root.join("Projects");
        fs::create_dir_all(folder.join("Sub")).unwrap();
        fs::write(folder.join("Sub").join("todo.md"), b"- item").unwrap();
        let folder_copy = super::duplicate_local_item(&folder).unwrap();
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
        let stamp = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let root = std::env::temp_dir().join(format!("notes_rename_items_{stamp}"));
        fs::create_dir_all(&root).unwrap();

        let file_a = root.join("alpha.md");
        let file_b = root.join("beta.md");
        fs::write(&file_a, b"A").unwrap();
        fs::write(&file_b, b"B").unwrap();

        assert!(super::rename_local_item(&file_a, "   ").is_err());
        assert!(super::rename_local_item(&file_a, "a/b.md").is_err());
        assert!(super::rename_local_item(&file_a, "..").is_err());
        assert!(super::rename_local_item(&file_a, "beta.md").is_err());

        // Same name is a clean no-op.
        let (_, _, _, unchanged) = super::rename_local_item(&file_a, "alpha.md").unwrap();
        assert!(unchanged);

        // Capitalization-only rename works even on case-insensitive filesystems.
        let (cased_path, cased_name, is_dir, unchanged) =
            super::rename_local_item(&file_a, "Alpha.md").unwrap();
        assert!(!is_dir);
        assert!(!unchanged);
        assert_eq!(cased_name, "Alpha.md");
        assert_eq!(fs::read(&cased_path).unwrap(), b"A");

        // Regular rename.
        let (renamed_path, renamed_name, _, _) =
            super::rename_local_item(&cased_path, "gamma.md").unwrap();
        assert_eq!(renamed_name, "gamma.md");
        assert!(renamed_path.is_file());
        assert_eq!(fs::read(&renamed_path).unwrap(), b"A");

        // File name splitting preserves extensions and dotfiles, including compound note/canvas suffixes.
        assert_eq!(super::split_name_and_extension("Notes.md"), ("Notes", "md"));
        assert_eq!(super::split_name_and_extension("archive.tar.gz"), ("archive.tar", "gz"));
        assert_eq!(super::split_name_and_extension("README"), ("README", ""));
        assert_eq!(super::split_name_and_extension(".gitignore"), (".gitignore", ""));
        assert_eq!(
            super::split_name_and_extension("Meeting.note.json"),
            ("Meeting", "note.json")
        );
        assert_eq!(
            super::split_name_and_extension("Board.canvas.json"),
            ("Board", "canvas.json")
        );

        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn parses_file_display_names_matching_appkit_extension_rules() {
        let md = super::parse_file_display_name("My Document.md");
        assert_eq!(md.base_name, "My Document");
        assert_eq!(md.full_extension, "md");
        assert_eq!(md.visible_extension, ".md");
        assert_eq!(md.display_title(), "My Document.md");

        let note = super::parse_file_display_name("Project Plan.note.json");
        assert_eq!(note.base_name, "Project Plan");
        assert_eq!(note.full_extension, "note.json");
        assert_eq!(note.visible_extension, ".note");
        assert_eq!(note.display_title(), "Project Plan.note");

        let note_upper = super::parse_file_display_name("Project Plan.NOTE.JSON");
        assert_eq!(note_upper.base_name, "Project Plan");
        assert_eq!(note_upper.full_extension, "note.json");
        assert_eq!(note_upper.visible_extension, ".note");

        let canvas = super::parse_file_display_name("Brainstorm.canvas.json");
        assert_eq!(canvas.base_name, "Brainstorm");
        assert_eq!(canvas.full_extension, "canvas.json");
        assert_eq!(canvas.visible_extension, ".canvas");
        assert_eq!(canvas.display_title(), "Brainstorm.canvas");

        let image = super::parse_file_display_name("Vacation 📓.PNG");
        assert_eq!(image.base_name, "Vacation 📓");
        assert_eq!(image.full_extension, "PNG");
        assert_eq!(image.visible_extension, ".PNG");

        let multi = super::parse_file_display_name("archive.tar.gz");
        assert_eq!(multi.base_name, "archive.tar");
        assert_eq!(multi.full_extension, "gz");
        assert_eq!(multi.visible_extension, ".gz");

        let plain = super::parse_file_display_name("README");
        assert_eq!(plain.base_name, "README");
        assert_eq!(plain.full_extension, "");
        assert_eq!(plain.visible_extension, "");

        let dotfile = super::parse_file_display_name(".gitignore");
        assert_eq!(dotfile.base_name, ".gitignore");
        assert_eq!(dotfile.full_extension, "");
        assert_eq!(dotfile.visible_extension, "");

        let dot_note = super::parse_file_display_name(".note.json");
        assert_eq!(dot_note.base_name, ".note");
        assert_eq!(dot_note.full_extension, "json");
        assert_eq!(dot_note.visible_extension, ".json");

        let dot_json = super::parse_file_display_name(".eslintrc.json");
        assert_eq!(dot_json.base_name, ".eslintrc");
        assert_eq!(dot_json.full_extension, "json");
        assert_eq!(dot_json.visible_extension, ".json");

        let trailing_dot = super::parse_file_display_name("draft.");
        assert_eq!(trailing_dot.base_name, "draft.");
        assert_eq!(trailing_dot.full_extension, "");
        assert_eq!(trailing_dot.visible_extension, "");
    }

    #[test]
    fn moves_single_and_multiple_files_and_folders_into_destination() {
        let stamp = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let root = std::env::temp_dir().join(format!("notes_move_items_{stamp}"));
        let dest = root.join("Archive");
        let src_dir = root.join("Projects");
        let nested_dir = src_dir.join("2026");
        fs::create_dir_all(&dest).unwrap();
        fs::create_dir_all(&nested_dir).unwrap();

        let file_special = root.join("My #100% 📓.md");
        let nested_file = nested_dir.join("plan.md");
        fs::write(&file_special, b"# Special").unwrap();
        fs::write(&nested_file, b"# Plan").unwrap();

        // Moving a file and a folder together moves both cleanly and preserves URL round-tripping.
        let outcome = super::move_local_items(&[file_special.clone(), src_dir.clone()], &dest);
        assert_eq!(outcome.error, None);
        assert_eq!(outcome.moved.len(), 2);
        assert_eq!(outcome.moved[0].name, "My #100% 📓.md");
        assert!(!outcome.moved[0].is_dir);
        assert_eq!(outcome.moved[0].kind, EntryKind::Markdown);
        assert_eq!(outcome.moved[1].name, "Projects");
        assert!(outcome.moved[1].is_dir);
        assert_eq!(outcome.moved[1].kind, EntryKind::Folder);

        let moved_file = dest.join("My #100% 📓.md");
        let moved_nested = dest.join("Projects").join("2026").join("plan.md");
        assert!(!file_special.exists());
        assert!(!src_dir.exists());
        assert_eq!(fs::read(&moved_file).unwrap(), b"# Special");
        assert_eq!(fs::read(&moved_nested).unwrap(), b"# Plan");

        let moved_url = path_url(&moved_file).unwrap();
        assert_eq!(local_path(&QUrl::from(&moved_url)).unwrap(), moved_file);

        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn deduplicates_nested_descendants_when_parent_folder_is_also_moved() {
        let stamp = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let root = std::env::temp_dir().join(format!("notes_move_nested_{stamp}"));
        let folder_a = root.join("FolderA");
        let folder_sub = folder_a.join("Sub");
        let dest = root.join("Dest");
        fs::create_dir_all(&folder_sub).unwrap();
        fs::create_dir_all(&dest).unwrap();

        let child_file = folder_sub.join("note.md");
        fs::write(&child_file, b"hello").unwrap();

        // Both FolderA and its descendants are passed; only FolderA should be moved
        // so the internal hierarchy stays intact.
        let outcome = super::move_local_items(
            &[
                child_file.clone(),
                folder_a.clone(),
                folder_sub.clone(),
                folder_a.clone(),
            ],
            &dest,
        );
        assert_eq!(outcome.error, None);
        assert_eq!(outcome.moved.len(), 1);
        assert_eq!(outcome.moved[0].name, "FolderA");
        assert!(dest.join("FolderA").join("Sub").join("note.md").is_file());
        assert!(!dest.join("note.md").exists());
        assert!(!dest.join("Sub").exists());

        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn rejects_invalid_destinations_cycles_and_collisions_without_partial_moves() {
        let stamp = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let root = std::env::temp_dir().join(format!("notes_move_errors_{stamp}"));
        let folder_a = root.join("FolderA");
        let sub_a = folder_a.join("SubA");
        let folder_b = root.join("FolderB");
        let folder_c = root.join("FolderC");
        fs::create_dir_all(&sub_a).unwrap();
        fs::create_dir_all(&folder_b).unwrap();
        fs::create_dir_all(&folder_c).unwrap();

        let file_a = folder_a.join("shared.md");
        let file_b = folder_b.join("shared.md");
        let file_unique = folder_a.join("unique.md");
        let existing_in_c = folder_c.join("taken.md");
        let colliding = folder_a.join("taken.md");
        fs::write(&file_a, b"A").unwrap();
        fs::write(&file_b, b"B").unwrap();
        fs::write(&file_unique, b"U").unwrap();
        fs::write(&existing_in_c, b"C").unwrap();
        fs::write(&colliding, b"X").unwrap();

        // Cannot move into a file.
        let file_dest = super::move_local_items(&[file_unique.clone()], &existing_in_c);
        assert!(file_dest.error.is_some());
        assert!(file_dest.moved.is_empty());

        // Cannot move a folder into itself or a descendant subfolder.
        let into_self = super::move_local_items(&[folder_a.clone()], &folder_a);
        assert!(into_self.error.is_some());
        assert!(into_self.moved.is_empty());

        let into_child = super::move_local_items(&[folder_a.clone()], &sub_a);
        assert!(into_child.error.is_some());
        assert!(into_child.moved.is_empty());

        // Collision with existing file in destination aborts before moving earlier items.
        let collision =
            super::move_local_items(&[file_unique.clone(), colliding.clone()], &folder_c);
        assert!(collision.error.is_some());
        assert!(collision.moved.is_empty());
        assert!(file_unique.is_file());
        assert!(colliding.is_file());

        // Duplicate filename across two selected sources aborts before moving either.
        let dup_sources = super::move_local_items(&[file_a.clone(), file_b.clone()], &folder_c);
        assert!(dup_sources.error.is_some());
        assert!(dup_sources.moved.is_empty());
        assert!(file_a.is_file());
        assert!(file_b.is_file());

        // Moving an item already in destination alongside one from another folder skips the no-op.
        let mixed = super::move_local_items(&[existing_in_c.clone(), file_unique.clone()], &folder_c);
        assert_eq!(mixed.error, None);
        assert_eq!(mixed.moved.len(), 1);
        assert_eq!(mixed.moved[0].name, "unique.md");
        assert!(folder_c.join("unique.md").is_file());
        assert!(existing_in_c.is_file());

        // Moving only items already in the destination is a clean no-op.
        let noop = super::move_local_items(&[existing_in_c.clone()], &folder_c);
        assert_eq!(noop.error, None);
        assert!(noop.moved.is_empty());

        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn counts_visible_files_and_subfolders_recursively_skipping_hidden_and_cycles() {
        let stamp = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let root = std::env::temp_dir().join(format!("notes_folder_stats_{stamp}"));
        let empty = root.join("Empty");
        let fashion = root.join("Fashion Design");
        let sub_a = fashion.join("Lookbooks");
        let sub_b = sub_a.join("2026");
        let sub_c = fashion.join("Fabrics");
        let hidden_dir = fashion.join(".obsidian");

        fs::create_dir_all(&empty).unwrap();
        fs::create_dir_all(&sub_b).unwrap();
        fs::create_dir_all(&sub_c).unwrap();
        fs::create_dir_all(&hidden_dir).unwrap();

        // Visible files across root and nested subfolders.
        fs::write(fashion.join("intro.md"), b"intro").unwrap();
        fs::write(fashion.join("cover.png"), b"img").unwrap();
        fs::write(sub_a.join("spring.md"), b"spring").unwrap();
        fs::write(sub_b.join("runway.md"), b"runway").unwrap();
        fs::write(sub_c.join("linen.md"), b"linen").unwrap();

        // Hidden files and files inside hidden directories must be excluded.
        fs::write(fashion.join(".DS_Store"), b"ds").unwrap();
        fs::write(sub_a.join(".hidden.md"), b"hidden").unwrap();
        fs::write(hidden_dir.join("workspace.json"), b"{}").unwrap();

        // Empty folder reports 0 files, 0 folders.
        assert_eq!(
            super::count_folder_contents(&empty).unwrap(),
            super::FolderStats {
                file_count: 0,
                folder_count: 0,
            }
        );

        // Recursive counts for "Fashion Design": 5 visible files, 3 visible subfolders.
        assert_eq!(
            super::count_folder_contents(&fashion).unwrap(),
            super::FolderStats {
                file_count: 5,
                folder_count: 3,
            }
        );

        // Non-directory path returns an error.
        assert!(super::count_folder_contents(&fashion.join("intro.md")).is_err());
        assert!(super::count_folder_contents(&root.join("DoesNotExist")).is_err());

        // Circular symlink back to ancestor does not loop infinitely or double-count.
        #[cfg(unix)]
        {
            std::os::unix::fs::symlink(&fashion, sub_c.join("loop")).unwrap();
            assert_eq!(
                super::count_folder_contents(&fashion).unwrap(),
                super::FolderStats {
                    file_count: 5,
                    folder_count: 3,
                }
            );
        }

        let _ = fs::remove_dir_all(&root);
    }
}
