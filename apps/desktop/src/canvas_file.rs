use std::{collections::HashSet, path::Path, pin::Pin};

use cxx_qt::CxxQtType;
use cxx_qt_lib::{QMap, QMapPair_QString_QVariant, QString, QStringList, QUrl, QVariant};
use notes_core::{
    canvas::{Position, Size},
    canvas_guides::GuideRect,
    canvas_store::{
        canvas_destination, normalize_web_url, snapshot_is_current, CanvasStore, RenameCardOutcome,
        WEB_PREVIEW_MAX_PIXELS,
    },
    storage::file_contents_match,
    web_media::{MediaDestination, MediaFolderMode},
};
use serde_json::{json, Map, Value};
use uuid::Uuid;

use crate::editor::document_attachments_variant;
use crate::file_snapshot::{encode_png, read_snapshot, snapshot_root, write_snapshot};
use crate::local_note::{local_path, path_url, result_field};

// Bump when a rendering change requires existing snapshots to be regenerated.
const CANVAS_SNAPSHOT_VERSION: u64 = 5;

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

        include!("web_engine.h");
        #[cxx_name = "initializeWebEngine"]
        fn initialize_web_engine();
        #[cxx_name = "registerWebEngineQmlTypes"]
        fn register_web_engine_qml_types();

        include!("workspace_watcher.h");
        #[cxx_name = "setCanvasClipboard"]
        fn set_canvas_clipboard(cards: &QString, text: &QString, files: &QStringList) -> bool;
        #[cxx_name = "canvasClipboard"]
        fn canvas_clipboard() -> QString;
        #[cxx_name = "clipboardHasContent"]
        fn clipboard_has_content() -> bool;
    }

    extern "RustQt" {
        #[qobject]
        #[qml_element]
        type CanvasFile = super::CanvasFileRust;

        #[qinvokable]
        fn load(self: Pin<&mut CanvasFile>, url: &QUrl, workspace: &QUrl) -> QString;

        #[qinvokable]
        fn save(self: Pin<&mut CanvasFile>) -> QString;

        #[qinvokable]
        #[cxx_name = "saveAs"]
        fn save_as(self: Pin<&mut CanvasFile>, url: &QUrl, workspace: &QUrl) -> QString;

        #[qinvokable]
        #[cxx_name = "saveDestination"]
        fn save_destination(self: &CanvasFile, url: &QUrl) -> QString;

        #[qinvokable]
        fn relocate(self: Pin<&mut CanvasFile>, url: &QUrl, workspace: &QUrl) -> bool;

        #[qinvokable]
        #[cxx_name = "fileUrl"]
        fn file_url(self: &CanvasFile) -> QString;

        #[qinvokable]
        #[cxx_name = "fileName"]
        fn file_name(self: &CanvasFile) -> QString;

        #[qinvokable]
        fn cards(self: &CanvasFile) -> QString;

        #[qinvokable]
        fn attachments(self: &CanvasFile, workspace_dir: &QString) -> QVariant;

        #[qinvokable]
        #[cxx_name = "cachedSnapshot"]
        fn cached_snapshot(
            self: &CanvasFile,
            url: &QUrl,
            workspace: &QUrl,
            style: &QString,
        ) -> QString;

        #[qinvokable]
        #[cxx_name = "snapshotRevision"]
        fn snapshot_revision(self: &CanvasFile) -> QString;

        #[qinvokable]
        #[cxx_name = "saveSnapshot"]
        fn save_snapshot(
            self: &CanvasFile,
            image: &QImage,
            revision: &QString,
            style: &QString,
            pixel_width: i32,
            pixel_height: i32,
        ) -> QString;

        /// Stores a screenshot of a website card for canvas snapshots, returning its URL.
        #[qinvokable]
        #[cxx_name = "saveWebPreview"]
        fn save_web_preview(
            self: &CanvasFile,
            id: &QString,
            image: &QImage,
            pixel_width: i32,
            pixel_height: i32,
        ) -> QString;

        #[qinvokable]
        #[cxx_name = "referenceUrl"]
        fn reference_url(self: &CanvasFile, reference: &QString) -> QString;

        #[qinvokable]
        #[cxx_name = "referenceFolder"]
        fn reference_folder(self: &CanvasFile) -> QString;

        #[qinvokable]
        #[cxx_name = "isInReferenceRoot"]
        fn is_in_reference_root(self: &CanvasFile, url: &QUrl) -> bool;

        #[qinvokable]
        #[cxx_name = "fileDirectory"]
        fn file_directory(self: &CanvasFile) -> QString;

        #[qinvokable]
        #[cxx_name = "isModified"]
        fn is_modified(self: &CanvasFile) -> bool;

        #[qinvokable]
        #[cxx_name = "diskChanged"]
        fn disk_changed(self: &CanvasFile) -> bool;

        #[qinvokable]
        #[cxx_name = "canUndo"]
        fn can_undo(self: &CanvasFile) -> bool;

        #[qinvokable]
        #[cxx_name = "canRedo"]
        fn can_redo(self: &CanvasFile) -> bool;

        #[qinvokable]
        fn undo(self: Pin<&mut CanvasFile>) -> bool;

        #[qinvokable]
        fn redo(self: Pin<&mut CanvasFile>) -> bool;

        #[qinvokable]
        fn insert(
            self: Pin<&mut CanvasFile>,
            kind: &QString,
            value: &QString,
            x: f64,
            y: f64,
            scale: f64,
        ) -> QVariant;

        #[qinvokable]
        #[cxx_name = "setGeometry"]
        fn set_geometry(
            self: Pin<&mut CanvasFile>,
            id: &QString,
            x: f64,
            y: f64,
            width: f64,
            height: f64,
        ) -> bool;

        #[qinvokable]
        #[cxx_name = "updateTextCard"]
        fn update_text_card(self: Pin<&mut CanvasFile>, id: &QString, changes: &QString) -> bool;

        #[qinvokable]
        #[cxx_name = "updateMarkdownCard"]
        fn update_markdown_card(self: Pin<&mut CanvasFile>, id: &QString, changes: &QString) -> bool;

        #[qinvokable]
        #[cxx_name = "updateWebCard"]
        fn update_web_card(self: Pin<&mut CanvasFile>, id: &QString, changes: &QString) -> bool;

        #[qinvokable]
        #[cxx_name = "normalizeWebUrl"]
        fn normalize_web_url_qml(self: &CanvasFile, value: &QString) -> QString;

        #[qinvokable]
        #[cxx_name = "moveCards"]
        fn move_cards(self: Pin<&mut CanvasFile>, ids: &QStringList, x: f64, y: f64) -> bool;

        #[qinvokable]
        #[cxx_name = "removeCards"]
        fn remove_cards(self: Pin<&mut CanvasFile>, ids: &QStringList) -> bool;

        #[qinvokable]
        fn group(self: Pin<&mut CanvasFile>, ids: &QStringList, minimum_width: f64) -> QString;

        #[qinvokable]
        fn ungroup(self: Pin<&mut CanvasFile>, ids: &QStringList) -> QStringList;

        #[qinvokable]
        #[cxx_name = "addToFolder"]
        fn add_to_folder(self: Pin<&mut CanvasFile>, folder: &QString, ids: &QStringList) -> bool;

        #[qinvokable]
        #[cxx_name = "takeOutOfFolder"]
        fn take_out_of_folder(self: Pin<&mut CanvasFile>, id: &QString, x: f64, y: f64) -> bool;

        #[qinvokable]
        #[cxx_name = "renameFolder"]
        fn rename_folder(self: Pin<&mut CanvasFile>, id: &QString, title: &QString) -> bool;

        #[qinvokable]
        #[cxx_name = "renameCard"]
        fn rename_card(self: Pin<&mut CanvasFile>, id: &QString, name: &QString) -> QVariant;

        #[qinvokable]
        #[cxx_name = "relinkCard"]
        fn relink_card(
            self: Pin<&mut CanvasFile>,
            id: &QString,
            file_url: &QUrl,
            media_folder_mode: i32,
            media_folder_path: &QString,
        ) -> QVariant;

        #[qinvokable]
        #[cxx_name = "relocateReference"]
        fn relocate_reference(
            self: Pin<&mut CanvasFile>,
            old_url: &QUrl,
            new_url: &QUrl,
            is_dir: bool,
        ) -> bool;

        #[qinvokable]
        #[cxx_name = "noteExcerpt"]
        fn note_excerpt(self: &CanvasFile, reference: &QString) -> QString;

        #[qinvokable]
        #[cxx_name = "copyCards"]
        fn copy_cards(self: &CanvasFile, ids: &QStringList) -> bool;

        #[qinvokable]
        #[cxx_name = "canPaste"]
        fn can_paste(self: &CanvasFile) -> bool;

        #[qinvokable]
        #[cxx_name = "pasteCards"]
        fn paste_cards(
            self: Pin<&mut CanvasFile>,
            x: f64,
            y: f64,
            media_folder_mode: i32,
            media_folder_path: &QString,
        ) -> QString;

        #[qinvokable]
        fn duplicate(self: Pin<&mut CanvasFile>, id: &QString) -> QString;

        #[qinvokable]
        fn reorder(
            self: Pin<&mut CanvasFile>,
            id: &QString,
            forward: bool,
            one_step: bool,
        ) -> bool;

        #[qinvokable]
        #[cxx_name = "beginGuideSession"]
        fn begin_guide_session(self: Pin<&mut CanvasFile>, rects_json: &QString);

        #[qinvokable]
        #[cxx_name = "setGuideViewport"]
        fn set_guide_viewport(
            self: Pin<&mut CanvasFile>,
            x: f64,
            y: f64,
            width: f64,
            height: f64,
        );

        #[qinvokable]
        #[cxx_name = "endGuideSession"]
        fn end_guide_session(self: Pin<&mut CanvasFile>);

        #[qinvokable]
        #[cxx_name = "snapMove"]
        fn snap_move(
            self: &CanvasFile,
            x: f64,
            y: f64,
            width: f64,
            height: f64,
            threshold: f64,
        ) -> QString;

        #[qinvokable]
        #[cxx_name = "snapResize"]
        fn snap_resize(self: &CanvasFile, request_json: &QString) -> QString;

        #[qinvokable]
        #[cxx_name = "measureDistances"]
        fn measure_distances(
            self: &CanvasFile,
            source_x: f64,
            source_y: f64,
            source_width: f64,
            source_height: f64,
            target_x: f64,
            target_y: f64,
            target_width: f64,
            target_height: f64,
        ) -> QString;
    }
}

pub fn initialize_web_engine() {
    ffi::initialize_web_engine();
}

pub fn register_web_engine_qml_types() {
    ffi::register_web_engine_qml_types();
}

#[derive(Default)]
pub struct CanvasFileRust {
    store: CanvasStore,
}

impl ffi::CanvasFile {
    fn load(mut self: Pin<&mut Self>, url: &QUrl, workspace: &QUrl) -> QString {
        let result = local_path(url).and_then(|path| {
            let ws = local_path(workspace).ok();
            self.as_mut().rust_mut().store.load(path, ws.as_deref())
        });
        error_message(result)
    }

    fn save(mut self: Pin<&mut Self>) -> QString {
        error_message(self.as_mut().rust_mut().store.save())
    }

    fn save_as(mut self: Pin<&mut Self>, url: &QUrl, workspace: &QUrl) -> QString {
        let result = local_path(url).and_then(|path| {
            let ws = local_path(workspace).ok();
            self.as_mut().rust_mut().store.save_as(path, ws.as_deref())
        });
        error_message(result)
    }

    fn save_destination(&self, url: &QUrl) -> QString {
        local_path(url)
            .and_then(|path| canvas_destination(&path))
            .ok()
            .and_then(|path| path_url(&path))
            .unwrap_or_default()
    }

    fn relocate(mut self: Pin<&mut Self>, url: &QUrl, workspace: &QUrl) -> bool {
        let Ok(path) = local_path(url) else {
            return false;
        };
        let ws = local_path(workspace).ok();
        self.as_mut().rust_mut().store.relocate(path, ws.as_deref())
    }

    fn file_url(&self) -> QString {
        self.store
            .disk
            .as_ref()
            .and_then(|disk| path_url(&disk.path))
            .unwrap_or_default()
    }

    fn file_name(&self) -> QString {
        self.store
            .disk
            .as_ref()
            .and_then(|disk| disk.path.file_name()?.to_str())
            .map(QString::from)
            .unwrap_or_default()
    }

    fn cards(&self) -> QString {
        let value = self
            .store
            .cards_presentation(|path| path_url(path).map(|u| String::from(&u)));
        QString::from(value.to_string())
    }

    fn reference_url(&self, reference: &QString) -> QString {
        self.store
            .resolve_reference(&String::from(reference))
            .and_then(|path| path_url(&path))
            .unwrap_or_default()
    }

    fn attachments(&self, workspace_dir: &QString) -> QVariant {
        let workspace_dir = String::from(workspace_dir);
        document_attachments_variant(&self.store.collect_attachments(
            (!workspace_dir.is_empty()).then(|| Path::new(&workspace_dir)),
        ))
    }

    fn cached_snapshot(&self, url: &QUrl, workspace: &QUrl, style: &QString) -> QString {
        let lookup = || {
            let path = local_path(url).ok()?;
            let root = snapshot_root(&path, workspace).ok()?;
            // The revision check only reads file metadata, so only the snapshot is read.
            read_snapshot(&path, &root, &[], CANVAS_SNAPSHOT_VERSION, style, |revision| {
                snapshot_is_current(&path, &root, revision)
            })
        };
        lookup().unwrap_or_default()
    }

    fn snapshot_revision(&self) -> QString {
        self.store
            .snapshot_revision()
            .map(|value| QString::from(value.to_string()))
            .unwrap_or_default()
    }

    fn save_snapshot(
        &self,
        image: &ffi::QImage,
        revision: &QString,
        style: &QString,
        pixel_width: i32,
        pixel_height: i32,
    ) -> QString {
        let save = || {
            let disk = self.store.disk.as_ref()?;
            let revision: Value = serde_json::from_str(&String::from(revision)).ok()?;
            if !snapshot_is_current(&disk.path, &disk.reference_root, &revision)
                || !file_contents_match(&disk.path, &disk.bytes)
            {
                return None;
            }
            write_snapshot(
                &disk.path,
                &disk.reference_root,
                image,
                (pixel_width, pixel_height),
                0.0,
                json!({
                    "version": CANVAS_SNAPSHOT_VERSION,
                    "style": String::from(style),
                    "empty": self.store.document.cards().is_empty(),
                    "revision": revision,
                }),
            )
        };
        save().unwrap_or_default()
    }

    fn save_web_preview(
        &self,
        id: &QString,
        image: &ffi::QImage,
        pixel_width: i32,
        pixel_height: i32,
    ) -> QString {
        let save = || {
            let id = parse_id(id)?;
            if !(1..=WEB_PREVIEW_MAX_PIXELS).contains(&pixel_width)
                || !(1..=WEB_PREVIEW_MAX_PIXELS).contains(&pixel_height)
            {
                return None;
            }
            let bytes = encode_png(image, (pixel_width, pixel_height))?;
            let path = self.store.save_web_preview_bytes(id, &bytes)?;
            path_url(&path)
        };
        save().unwrap_or_default()
    }

    fn reference_folder(&self) -> QString {
        self.store
            .disk
            .as_ref()
            .and_then(|disk| path_url(&disk.reference_root))
            .unwrap_or_default()
    }

    fn is_in_reference_root(&self, url: &QUrl) -> bool {
        local_path(url).is_ok_and(|path| self.store.is_in_reference_root(&path))
    }

    fn file_directory(&self) -> QString {
        self.store
            .disk
            .as_ref()
            .and_then(|disk| disk.path.parent())
            .and_then(path_url)
            .unwrap_or_default()
    }

    fn is_modified(&self) -> bool {
        self.store.is_modified()
    }

    fn disk_changed(&self) -> bool {
        self.store.disk_changed()
    }

    fn can_undo(&self) -> bool {
        self.store.document.can_undo()
    }

    fn can_redo(&self) -> bool {
        self.store.document.can_redo()
    }

    fn undo(mut self: Pin<&mut Self>) -> bool {
        self.as_mut().rust_mut().store.document.undo()
    }

    fn redo(mut self: Pin<&mut Self>) -> bool {
        self.as_mut().rust_mut().store.document.redo()
    }

    fn insert(
        mut self: Pin<&mut Self>,
        kind: &QString,
        value: &QString,
        x: f64,
        y: f64,
        scale: f64,
    ) -> QVariant {
        let kind_str = String::from(kind);
        let value_str = String::from(value);
        let file_path = if kind_str == "file" {
            match local_path(&QUrl::from(value)) {
                Ok(path) => Some(path),
                Err(error) => return result_field("error", &QString::from(error)),
            }
        } else {
            None
        };
        let result = self.as_mut().rust_mut().store.insert_card(
            &kind_str,
            &value_str,
            file_path.as_deref(),
            Position { x, y },
            scale,
        );
        match result {
            Ok(id) => result_field("id", &QString::from(id.to_string())),
            Err(error) => result_field("error", &QString::from(error)),
        }
    }

    fn set_geometry(
        mut self: Pin<&mut Self>,
        id: &QString,
        x: f64,
        y: f64,
        width: f64,
        height: f64,
    ) -> bool {
        parse_id(id).is_some_and(|id| {
            self.as_mut().rust_mut().store.document.set_geometry(
                id,
                Position { x, y },
                Size { width, height },
            )
        })
    }

    fn update_text_card(mut self: Pin<&mut Self>, id: &QString, changes: &QString) -> bool {
        let (Some(id), Ok(changes)) = (parse_id(id), serde_json::from_str(&String::from(changes)))
        else {
            return false;
        };
        self.as_mut()
            .rust_mut()
            .store
            .document
            .update_text_card(id, changes)
    }

    fn update_markdown_card(mut self: Pin<&mut Self>, id: &QString, changes: &QString) -> bool {
        let (Some(id), Ok(changes)) = (parse_id(id), serde_json::from_str(&String::from(changes)))
        else {
            return false;
        };
        self.as_mut()
            .rust_mut()
            .store
            .document
            .update_markdown_card(id, changes)
    }

    fn update_web_card(mut self: Pin<&mut Self>, id: &QString, changes: &QString) -> bool {
        let (Some(id), Ok(changes)) = (
            parse_id(id),
            serde_json::from_str::<Map<String, Value>>(&String::from(changes)),
        ) else {
            return false;
        };
        self.as_mut().rust_mut().store.update_web_card(id, changes)
    }

    fn normalize_web_url_qml(&self, value: &QString) -> QString {
        normalize_web_url(&String::from(value))
            .map(QString::from)
            .unwrap_or_default()
    }

    fn move_cards(mut self: Pin<&mut Self>, ids: &QStringList, x: f64, y: f64) -> bool {
        let ids: HashSet<_> = ids.iter().filter_map(parse_id).collect();
        self.as_mut()
            .rust_mut()
            .store
            .document
            .move_cards(&ids, Position { x, y })
    }

    fn remove_cards(mut self: Pin<&mut Self>, ids: &QStringList) -> bool {
        let ids: HashSet<_> = ids.iter().filter_map(parse_id).collect();
        self.as_mut().rust_mut().store.document.remove_cards(&ids)
    }

    fn group(mut self: Pin<&mut Self>, ids: &QStringList, minimum_width: f64) -> QString {
        let ids: HashSet<_> = ids.iter().filter_map(parse_id).collect();
        self.as_mut()
            .rust_mut()
            .store
            .document
            .group(&ids, minimum_width)
            .map(|id| QString::from(id.to_string()))
            .unwrap_or_default()
    }

    fn ungroup(mut self: Pin<&mut Self>, ids: &QStringList) -> QStringList {
        let ids: HashSet<_> = ids.iter().filter_map(parse_id).collect();
        let mut released = QStringList::default();
        for id in self.as_mut().rust_mut().store.document.ungroup(&ids) {
            released.append(QString::from(id.to_string()));
        }
        released
    }

    fn add_to_folder(mut self: Pin<&mut Self>, folder: &QString, ids: &QStringList) -> bool {
        let ids: HashSet<_> = ids.iter().filter_map(parse_id).collect();
        parse_id(folder).is_some_and(|folder| {
            self.as_mut()
                .rust_mut()
                .store
                .document
                .add_to_folder(folder, &ids)
        })
    }

    fn take_out_of_folder(mut self: Pin<&mut Self>, id: &QString, x: f64, y: f64) -> bool {
        parse_id(id).is_some_and(|id| {
            self.as_mut()
                .rust_mut()
                .store
                .document
                .take_out_of_folder(id, Position { x, y })
        })
    }

    fn rename_folder(mut self: Pin<&mut Self>, id: &QString, title: &QString) -> bool {
        parse_id(id).is_some_and(|id| {
            self.as_mut()
                .rust_mut()
                .store
                .document
                .rename_folder(id, &String::from(title))
        })
    }

    fn rename_card(mut self: Pin<&mut Self>, id: &QString, name: &QString) -> QVariant {
        let mut map = QMap::<QMapPair_QString_QVariant>::default();
        let Some(id) = parse_id(id) else {
            map.insert(QString::from("changed"), QVariant::from(&false));
            return QVariant::from(&map);
        };
        match self
            .as_mut()
            .rust_mut()
            .store
            .rename_card(id, &String::from(name))
        {
            Ok(RenameCardOutcome::Unchanged) => {
                map.insert(QString::from("changed"), QVariant::from(&false));
                QVariant::from(&map)
            }
            Ok(RenameCardOutcome::CardRenamed) => {
                map.insert(QString::from("changed"), QVariant::from(&true));
                QVariant::from(&map)
            }
            Ok(RenameCardOutcome::FileRenamed {
                old_path,
                new_path,
                new_name,
            }) => {
                let Some(old_url) = path_url(&old_path) else {
                    return result_field(
                        "error",
                        &QString::from("The file path is not valid Unicode."),
                    );
                };
                let Some(new_url) = path_url(&new_path) else {
                    return result_field(
                        "error",
                        &QString::from("The renamed file path is not valid Unicode."),
                    );
                };
                map.insert(QString::from("changed"), QVariant::from(&true));
                map.insert(QString::from("fileRenamed"), QVariant::from(&true));
                map.insert(QString::from("oldUrl"), QVariant::from(&old_url));
                map.insert(QString::from("newUrl"), QVariant::from(&new_url));
                map.insert(
                    QString::from("newName"),
                    QVariant::from(&QString::from(new_name.as_str())),
                );
                QVariant::from(&map)
            }
            Err(error) => result_field("error", &QString::from(&error)),
        }
    }

    fn relink_card(
        mut self: Pin<&mut Self>,
        id: &QString,
        file_url: &QUrl,
        media_folder_mode: i32,
        media_folder_path: &QString,
    ) -> QVariant {
        let Some(id) = parse_id(id) else {
            return result_field("error", &QString::from("Invalid card ID."));
        };
        let path = match local_path(file_url) {
            Ok(path) => path,
            Err(error) => return result_field("error", &QString::from(error)),
        };
        let destination = MediaDestination {
            mode: MediaFolderMode::from_i32(media_folder_mode),
            subfolder: String::from(media_folder_path),
        };
        match self
            .as_mut()
            .rust_mut()
            .store
            .relink_card(id, &path, Some(&destination))
        {
            Ok(outcome) => {
                let mut map = QMap::<QMapPair_QString_QVariant>::default();
                let reference_url = path_url(&outcome.resolved_path).unwrap_or_default();
                map.insert(QString::from("changed"), QVariant::from(&outcome.changed));
                map.insert(
                    QString::from("relativePath"),
                    QVariant::from(&QString::from(outcome.relative_path)),
                );
                map.insert(QString::from("referenceUrl"), QVariant::from(&reference_url));
                map.insert(QString::from("copied"), QVariant::from(&outcome.copied));
                QVariant::from(&map)
            }
            Err(error) => result_field("error", &QString::from(error)),
        }
    }

    fn relocate_reference(
        mut self: Pin<&mut Self>,
        old_url: &QUrl,
        new_url: &QUrl,
        is_dir: bool,
    ) -> bool {
        let (Ok(old_path), Ok(new_path)) = (local_path(old_url), local_path(new_url)) else {
            return false;
        };
        self.as_mut()
            .rust_mut()
            .store
            .relocate_reference(&old_path, &new_path, is_dir)
    }

    fn note_excerpt(&self, reference: &QString) -> QString {
        self.store
            .note_excerpt(&String::from(reference))
            .map(QString::from)
            .unwrap_or_default()
    }

    fn copy_cards(&self, ids: &QStringList) -> bool {
        let ids: HashSet<_> = ids.iter().filter_map(parse_id).collect();
        let Some(payload) = self.store.build_copy_payload(&ids) else {
            return false;
        };
        let mut files = QStringList::default();
        for path in &payload.file_paths {
            if let Some(url) = path_url(path) {
                files.append(url);
            }
        }
        ffi::set_canvas_clipboard(
            &QString::from(payload.serialized_cards),
            &QString::from(payload.plain_text),
            &files,
        )
    }

    fn can_paste(&self) -> bool {
        ffi::clipboard_has_content()
    }

    fn paste_cards(
        mut self: Pin<&mut Self>,
        x: f64,
        y: f64,
        media_folder_mode: i32,
        media_folder_path: &QString,
    ) -> QString {
        let clipboard = String::from(&ffi::canvas_clipboard());
        let destination = MediaDestination {
            mode: MediaFolderMode::from_i32(media_folder_mode),
            subfolder: String::from(media_folder_path),
        };
        let Some(outcome) = self.as_mut().rust_mut().store.paste_cards_payload(
            &clipboard,
            Position { x, y },
            Some(&destination),
        ) else {
            return QString::default();
        };
        QString::from(
            json!({
                "skipped": outcome.skipped,
                "ids": outcome.ids,
                "importedFiles": outcome.imported_files,
            })
            .to_string(),
        )
    }

    fn duplicate(mut self: Pin<&mut Self>, id: &QString) -> QString {
        parse_id(id)
            .and_then(|id| self.as_mut().rust_mut().store.document.duplicate(id))
            .map(|id| QString::from(id.to_string()))
            .unwrap_or_default()
    }

    fn reorder(mut self: Pin<&mut Self>, id: &QString, forward: bool, one_step: bool) -> bool {
        let Some(id) = parse_id(id) else {
            return false;
        };
        let document = &mut self.as_mut().rust_mut().store.document;
        if one_step {
            document.reorder_step(id, forward)
        } else {
            document.reorder(id, forward)
        }
    }

    fn begin_guide_session(mut self: Pin<&mut Self>, rects_json: &QString) {
        let parsed = serde_json::from_str::<Vec<GuideRect>>(&String::from(rects_json))
            .unwrap_or_default();
        self.as_mut()
            .rust_mut()
            .store
            .begin_guide_session(parsed);
    }

    fn set_guide_viewport(mut self: Pin<&mut Self>, x: f64, y: f64, width: f64, height: f64) {
        self.as_mut()
            .rust_mut()
            .store
            .set_guide_viewport(GuideRect::new(x, y, width, height));
    }

    fn end_guide_session(mut self: Pin<&mut Self>) {
        self.as_mut().rust_mut().store.end_guide_session();
    }

    fn snap_move(&self, x: f64, y: f64, width: f64, height: f64, threshold: f64) -> QString {
        QString::from(
            self.store
                .snap_move_json(GuideRect::new(x, y, width, height), threshold),
        )
    }

    fn snap_resize(&self, request_json: &QString) -> QString {
        let Ok(req) = serde_json::from_str::<Value>(&String::from(request_json)) else {
            return QString::default();
        };
        self.store
            .snap_resize_json(&req)
            .map(QString::from)
            .unwrap_or_default()
    }

    fn measure_distances(
        &self,
        source_x: f64,
        source_y: f64,
        source_width: f64,
        source_height: f64,
        target_x: f64,
        target_y: f64,
        target_width: f64,
        target_height: f64,
    ) -> QString {
        QString::from(self.store.measure_distances_json(
            GuideRect::new(source_x, source_y, source_width, source_height),
            GuideRect::new(target_x, target_y, target_width, target_height),
        ))
    }
}

fn parse_id(id: &QString) -> Option<Uuid> {
    Uuid::parse_str(&String::from(id)).ok()
}

fn error_message(result: Result<(), String>) -> QString {
    result.err().map(QString::from).unwrap_or_default()
}
