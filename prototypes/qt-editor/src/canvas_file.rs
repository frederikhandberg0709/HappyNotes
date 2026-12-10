use std::{
    collections::HashSet,
    fs,
    io::Read,
    path::{Component, Path, PathBuf},
    pin::Pin,
};

use cxx_qt::CxxQtType;
use cxx_qt_lib::{QMap, QMapPair_QString_QVariant, QString, QStringList, QUrl, QVariant};
use notes_core::{
    canvas::{CanvasDocument, Card, NewCard, Position, Size},
    canvas_guides::{
        measure_distances, snap_free_resize, snap_move, snap_uniform_resize, GuideRect,
    },
    reading_selected_text, AttachmentSyntax,
};
use serde_json::{json, Map, Value};
use uuid::Uuid;

use crate::editor::{
    document_attachments_variant, AttachmentGroups, AttachmentOccurrenceEntry, GroupedAttachment,
};
use crate::local_note::{
    classify_file_kind, file_contents_match, file_size_and_modified_ns, local_path,
    parse_file_display_name, path_url, read_file, rename_local_item, result_field, same_path,
    write_file_atomically, AttachmentResolution, EntryKind,
};

use crate::file_snapshot::{encode_png, read_snapshot, snapshot_root, write_snapshot};

// Bump when a rendering change requires existing snapshots to be regenerated.
const CANVAS_SNAPSHOT_VERSION: u64 = 5;

// Screenshots of website cards, relative to the reference root, so canvas snapshots can show them.
const WEB_PREVIEW_FOLDER: &str = ".happynotes/web-previews";
const WEB_PREVIEW_MAX_PIXELS: i32 = 1024;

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

        /// Adds a card at `scale` times its usual size.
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

        /// Puts cards into a new folder that is at least `minimum_width` wide. Returns its ID,
        /// or an empty string.
        #[qinvokable]
        fn group(self: Pin<&mut CanvasFile>, ids: &QStringList, minimum_width: f64) -> QString;

        /// Returns the IDs of the cards that came out of the folders.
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
        #[cxx_name = "relocateReference"]
        fn relocate_reference(
            self: Pin<&mut CanvasFile>,
            old_url: &QUrl,
            new_url: &QUrl,
            is_dir: bool,
        ) -> bool;

        /// The beginning of a referenced note as plain text.
        #[qinvokable]
        #[cxx_name = "noteExcerpt"]
        fn note_excerpt(self: &CanvasFile, reference: &QString) -> QString;

        #[qinvokable]
        #[cxx_name = "copyCards"]
        fn copy_cards(self: &CanvasFile, ids: &QStringList) -> bool;

        #[qinvokable]
        #[cxx_name = "canPaste"]
        fn can_paste(self: &CanvasFile) -> bool;

        /// Returns `{ ids, skipped }` as JSON, or an empty string when the clipboard has no cards.
        #[qinvokable]
        #[cxx_name = "pasteCards"]
        fn paste_cards(self: Pin<&mut CanvasFile>, x: f64, y: f64) -> QString;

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
    document: CanvasDocument,
    disk: Option<DiskCanvas>,
    guide_references: Vec<GuideRect>,
    guide_viewport: Option<GuideRect>,
}

/// Copied cards with the canonical folder that their relative paths start from.
type CopiedCards = (Option<PathBuf>, Vec<Card>);

struct DiskCanvas {
    path: PathBuf,
    bytes: Vec<u8>,
    reference_root: PathBuf,
    canonical_root: Option<PathBuf>,
}

impl DiskCanvas {
    fn new(path: PathBuf, bytes: Vec<u8>, reference_root: PathBuf) -> Self {
        let canonical_root = fs::canonicalize(&reference_root).ok();
        Self {
            path,
            bytes,
            reference_root,
            canonical_root,
        }
    }
}

impl CanvasFileRust {
    fn save_to(&mut self, path: PathBuf, reference_root: PathBuf) -> Result<(), String> {
        let original = self
            .disk
            .as_ref()
            .ok_or("Open a canvas before saving it.")?;
        let same_file = same_path(&original.path, &path);
        if same_file && !file_contents_match(&path, &original.bytes) {
            return Err("The canvas changed on disk or can no longer be read. Use Save As to keep your edits in a different file.".into());
        }

        let modified = self.document.is_modified();
        if same_file && !modified {
            return Ok(());
        }
        let bytes = if modified {
            self.document.encode()?
        } else {
            original.bytes.clone()
        };
        write_file_atomically(&path, &bytes)?;
        self.disk = Some(DiskCanvas::new(path, bytes, reference_root));
        self.document.mark_saved();
        Ok(())
    }

    /// Files shown by cards and media or files mentioned in text cards, in reading order.
    fn collect_attachments(&self, workspace_dir: Option<&Path>) -> Vec<GroupedAttachment> {
        let Some(disk) = &self.disk else {
            return Vec::new();
        };
        // Text cards have no note folder, so their references start from the workspace.
        let mut attachments = AttachmentGroups::new(None, workspace_dir);
        for card in self.document.cards_in_reading_order() {
            let card_id = card.id.to_string();
            if let Some(source) = card.markdown_source() {
                attachments.add_markdown(&source, &card_id);
                continue;
            }
            let syntax = match card.kind.as_str() {
                "image" => AttachmentSyntax::MarkdownImage,
                "video" | "note" | "markdown" => AttachmentSyntax::MarkdownLink,
                _ => continue,
            };
            let Some(reference) = card.field("relativePath") else {
                continue;
            };
            let resolution = disk
                .canonical_root
                .as_deref()
                .and_then(|root| {
                    resolve_reference_with_canonical(&disk.reference_root, root, reference)
                })
                .map_or_else(
                    || {
                        let candidate = disk.reference_root.join(reference);
                        AttachmentResolution::LocalMissing {
                            normalized_key: candidate.to_string_lossy().into_owned(),
                            candidate: Some(candidate),
                        }
                    },
                    AttachmentResolution::LocalExisting,
                );
            attachments.add(
                resolution,
                syntax,
                String::new(),
                AttachmentOccurrenceEntry {
                    reference: reference.into(),
                    card_id,
                    ..Default::default()
                },
            );
        }
        attachments.into_groups()
    }
}

impl ffi::CanvasFile {
    fn load(mut self: Pin<&mut Self>, url: &QUrl, workspace: &QUrl) -> QString {
        let result = (|| {
            let path = local_path(url)?;
            let bytes = read_file(&path)?;
            let document = CanvasDocument::read(&bytes)?;
            let reference_root = snapshot_root(&path, workspace)?;
            let mut state = self.as_mut().rust_mut();
            state.disk = Some(DiskCanvas::new(path, bytes, reference_root));
            state.document = document;
            Ok(())
        })();
        error_message(result)
    }

    fn save(mut self: Pin<&mut Self>) -> QString {
        let Some(disk) = self.disk.as_ref() else {
            return QString::from("Choose a location for this canvas.");
        };
        let path = disk.path.clone();
        let root = disk.reference_root.clone();
        error_message(self.as_mut().rust_mut().save_to(path, root))
    }

    fn save_as(mut self: Pin<&mut Self>, url: &QUrl, workspace: &QUrl) -> QString {
        let result = (|| {
            let path = canvas_destination(url)?;
            if path != local_path(url)? && path.exists() {
                return Err(
                    "That canvas already exists. Choose the full file name to replace it.".into(),
                );
            }
            let root = snapshot_root(&path, workspace)?;
            self.as_mut().rust_mut().save_to(path, root)
        })();
        error_message(result)
    }

    fn save_destination(&self, url: &QUrl) -> QString {
        canvas_destination(url)
            .ok()
            .and_then(|path| path_url(&path))
            .unwrap_or_default()
    }

    fn relocate(mut self: Pin<&mut Self>, url: &QUrl, workspace: &QUrl) -> bool {
        let Ok(path) = local_path(url) else {
            return false;
        };
        let Ok(reference_root) = snapshot_root(&path, workspace) else {
            return false;
        };
        let mut state = self.as_mut().rust_mut();
        let Some(disk) = &mut state.disk else {
            return false;
        };
        disk.path = path;
        disk.canonical_root = fs::canonicalize(&reference_root).ok();
        disk.reference_root = reference_root;
        true
    }

    fn file_url(&self) -> QString {
        self.disk
            .as_ref()
            .and_then(|disk| path_url(&disk.path))
            .unwrap_or_default()
    }

    fn file_name(&self) -> QString {
        self.disk
            .as_ref()
            .and_then(|disk| disk.path.file_name()?.to_str())
            .map(QString::from)
            .unwrap_or_default()
    }

    fn cards(&self) -> QString {
        let presentation: Vec<_> = self
            .document
            .top_level_cards()
            .into_iter()
            .map(|(card, members)| {
                let mut presentation = self.card_presentation(card);
                if card.is_folder() {
                    presentation["members"] = members
                        .into_iter()
                        .map(|member| self.card_presentation(member))
                        .collect();
                }
                presentation
            })
            .collect();
        QString::from(json!(presentation).to_string())
    }

    fn card_presentation(&self, card: &Card) -> Value {
        let disk = self.disk.as_ref();
        let reference_root_name = disk
            .and_then(|disk| disk.reference_root.file_name())
            .and_then(|name| name.to_str())
            .unwrap_or_default();
        let url = match card.kind.as_str() {
            "link" | "web" => card.field("url").unwrap_or_default(),
            _ => "",
        };
        let reference = match card.kind.as_str() {
            "image" | "video" | "note" | "markdown" => card.field("relativePath"),
            _ => None,
        };
        let reference_url = reference
            .and_then(|rel| {
                let disk = disk?;
                let canonical_root = disk.canonical_root.as_deref()?;
                resolve_reference_with_canonical(&disk.reference_root, canonical_root, rel)
                    .and_then(|path| path_url(&path))
                    .map(|u| String::from(&u))
            })
            .unwrap_or_default();
        let relative_path = reference.unwrap_or_default();
        let (folder, filename) = relative_path.rsplit_once('/')
            .unwrap_or((reference_root_name, relative_path));
        let display_name = parse_file_display_name(filename);
        let rotation = match card.kind.as_str() {
            "image" | "video" => card.fields.get("rotation").and_then(|angle| angle.as_f64()).unwrap_or_default(),
            _ => 0.0,
        };
        let text = card.markdown_source();
        let plain_text = text
            .as_deref()
            .map(|source| reading_selected_text(source, 0..source.len()));
        json!({
            "id": card.id,
            "kind": card.kind,
            "position": card.position,
            "size": card.size,
            "minimumSize": card.minimum_size(),
            "contentScale": card.content_scale(),
            "text": text,
            "plainText": plain_text,
            "alignment": card.field("alignment"),
            "fontSizePoints": card.font_size_points(),
            "backgroundColor": card.color("backgroundColor"),
            "borderColor": card.color("borderColor"),
            "title": card.field("title"),
            "url": url,
            "webUrl": http_url(url),
            "scrollOffset": card.scroll_offset(),
            "magnification": card.magnification(),
            "reference": reference,
            "referenceUrl": reference_url,
            "referenceBaseName": display_name.base_name,
            "referenceExtension": display_name.visible_extension,
            "referenceFolder": folder,
            "rotation": rotation % 360.0,
            "webPreview": (card.kind == "web").then(|| web_preview_reference(card.id)),
        })
    }

    fn reference_url(&self, reference: &QString) -> QString {
        self.resolve_reference(reference)
            .and_then(|path| path_url(&path))
            .unwrap_or_default()
    }

    fn attachments(&self, workspace_dir: &QString) -> QVariant {
        let workspace_dir = String::from(workspace_dir);
        document_attachments_variant(&self.collect_attachments(
            (!workspace_dir.is_empty()).then(|| Path::new(&workspace_dir)),
        ))
    }

    fn cached_snapshot(&self, url: &QUrl, workspace: &QUrl, style: &QString) -> QString {
        let lookup = || {
            let path = local_path(url).ok()?;
            let root = snapshot_root(&path, workspace).ok()?;
            read_snapshot(&path, &root, CANVAS_SNAPSHOT_VERSION, style, |revision| {
                snapshot_is_current(&path, &root, revision)
            })
        };
        lookup().unwrap_or_default()
    }

    fn snapshot_revision(&self) -> QString {
        let revision = || {
            let disk = self.disk.as_ref()?;
            let board = snapshot_file_version(&disk.path)?;
            let canonical_root = disk
                .canonical_root
                .clone()
                .or_else(|| fs::canonicalize(&disk.reference_root).ok());
            let references: Map<String, Value> = self
                .document
                .cards()
                .iter()
                .filter_map(|card| match card.kind.as_str() {
                    "image" | "video" | "note" | "markdown" => {
                        card.field("relativePath").map(str::to_owned)
                    }
                    // A missing screenshot is recorded too, so the snapshot updates once it exists.
                    "web" => Some(web_preview_reference(card.id)),
                    _ => None,
                })
                .map(|reference| {
                    let version = canonical_root.as_deref().and_then(|canon| {
                        reference_version_with_canonical(&disk.reference_root, canon, &reference)
                    });
                    (reference, json!(version))
                })
                .collect();
            Some(QString::from(
                json!({ "board": board, "references": references }).to_string(),
            ))
        };
        revision().unwrap_or_default()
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
            let disk = self.disk.as_ref()?;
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
                    "empty": self.document.cards().is_empty(),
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
            let disk = self.disk.as_ref()?;
            let id = parse_id(id)?;
            if !(1..=WEB_PREVIEW_MAX_PIXELS).contains(&pixel_width)
                || !(1..=WEB_PREVIEW_MAX_PIXELS).contains(&pixel_height)
            {
                return None;
            }
            let bytes = encode_png(image, (pixel_width, pixel_height))?;
            let mut directory = disk.reference_root.clone();
            for name in WEB_PREVIEW_FOLDER.split('/') {
                directory.push(name);
                match fs::create_dir(&directory) {
                    Ok(()) => {}
                    Err(error) if error.kind() == std::io::ErrorKind::AlreadyExists => {}
                    Err(_) => return None,
                }
                // Never follow a link out of the vault.
                if !fs::symlink_metadata(&directory).ok()?.is_dir() {
                    return None;
                }
            }
            let path = directory.join(format!("{id}.png"));
            write_file_atomically(&path, &bytes).ok()?;
            path_url(&path)
        };
        save().unwrap_or_default()
    }

    fn reference_folder(&self) -> QString {
        self.disk
            .as_ref()
            .and_then(|disk| path_url(&disk.reference_root))
            .unwrap_or_default()
    }

    fn file_directory(&self) -> QString {
        self.disk
            .as_ref()
            .and_then(|disk| disk.path.parent())
            .and_then(path_url)
            .unwrap_or_default()
    }

    fn resolve_reference(&self, reference: &QString) -> Option<PathBuf> {
        let disk = self.disk.as_ref()?;
        let canonical_root = disk.canonical_root.as_deref()?;
        resolve_reference_with_canonical(&disk.reference_root, canonical_root, &String::from(reference))
    }

    fn is_modified(&self) -> bool {
        self.document.is_modified()
    }

    fn disk_changed(&self) -> bool {
        self.disk
            .as_ref()
            .is_some_and(|disk| !file_contents_match(&disk.path, &disk.bytes))
    }

    fn can_undo(&self) -> bool {
        self.document.can_undo()
    }

    fn can_redo(&self) -> bool {
        self.document.can_redo()
    }

    fn undo(mut self: Pin<&mut Self>) -> bool {
        self.as_mut().rust_mut().document.undo()
    }

    fn redo(mut self: Pin<&mut Self>) -> bool {
        self.as_mut().rust_mut().document.redo()
    }

    fn insert(
        mut self: Pin<&mut Self>,
        kind: &QString,
        value: &QString,
        x: f64,
        y: f64,
        scale: f64,
    ) -> QVariant {
        let position = Position { x, y };
        let kind = String::from(kind);
        let result: Result<String, String> = (|| {
            let id = match kind.as_str() {
                "text" => {
                    let text = String::from(value);
                    let text = if text.is_empty() { "Text" } else { &text };
                    self.as_mut()
                        .rust_mut()
                        .document
                        .add_scaled(position, NewCard::Text(text), scale)
                }
                "link" => {
                    let url = http_url(String::from(value).trim())
                        .ok_or("Enter an HTTP or HTTPS URL.")?;
                    self.as_mut()
                        .rust_mut()
                        .document
                        .add_scaled(position, NewCard::Link(&url), scale)
                }
                "folder" => self
                    .as_mut()
                    .rust_mut()
                    .document
                    .add_scaled(position, NewCard::Folder, scale),
                "web" => {
                    let url = normalize_web_url(&String::from(value))
                        .ok_or("Enter an HTTP or HTTPS URL.")?;
                    self.as_mut()
                        .rust_mut()
                        .document
                        .add_scaled(position, NewCard::Web(&url), scale)
                }
                "file" => {
                    let url = QUrl::from(value);
                    let path =
                        fs::canonicalize(local_path(&url)?).map_err(|error| error.to_string())?;
                    let root = &self
                        .disk
                        .as_ref()
                        .ok_or("Open a canvas first.")?
                        .reference_root;
                    let canonical_root =
                        fs::canonicalize(root).map_err(|error| error.to_string())?;
                    let relative = relative_reference(&path, &canonical_root)
                        .ok_or("Choose a file inside the canvas workspace or folder.")?;
                    let kind = classify_file_kind(&path);
                    if !path.is_file()
                        || !matches!(
                            kind,
                            EntryKind::Image | EntryKind::Video | EntryKind::Markdown
                        )
                    {
                        return Err("Choose an image, video, or Markdown file.".into());
                    }
                    self.as_mut().rust_mut().document.add_scaled(
                        position,
                        NewCard::File {
                            kind: kind.as_str(),
                            relative_path: &relative,
                        },
                        scale,
                    )
                }
                _ => None,
            };
            id.map(|id| id.to_string())
                .ok_or_else(|| "Could not add the canvas card.".into())
        })();
        match result {
            Ok(id) => result_field("id", &QString::from(id)),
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
            self.as_mut().rust_mut().document.set_geometry(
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
        self.as_mut().rust_mut().document.update_text_card(id, changes)
    }

    fn update_markdown_card(mut self: Pin<&mut Self>, id: &QString, changes: &QString) -> bool {
        let (Some(id), Ok(changes)) = (parse_id(id), serde_json::from_str(&String::from(changes)))
        else {
            return false;
        };
        self.as_mut()
            .rust_mut()
            .document
            .update_markdown_card(id, changes)
    }

    fn update_web_card(mut self: Pin<&mut Self>, id: &QString, changes: &QString) -> bool {
        let (Some(id), Ok(mut changes)) = (
            parse_id(id),
            serde_json::from_str::<Map<String, Value>>(&String::from(changes)),
        ) else {
            return false;
        };
        if let Some(url_value) = changes.get("url") {
            let Some(url) = url_value.as_str().and_then(http_url) else {
                return false;
            };
            changes.insert("url".into(), Value::String(url));
        }
        self.as_mut().rust_mut().document.update_web_card(id, changes)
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
            .document
            .move_cards(&ids, Position { x, y })
    }

    fn remove_cards(mut self: Pin<&mut Self>, ids: &QStringList) -> bool {
        let ids: HashSet<_> = ids.iter().filter_map(parse_id).collect();
        self.as_mut().rust_mut().document.remove_cards(&ids)
    }

    fn group(mut self: Pin<&mut Self>, ids: &QStringList, minimum_width: f64) -> QString {
        let ids: HashSet<_> = ids.iter().filter_map(parse_id).collect();
        self.as_mut()
            .rust_mut()
            .document
            .group(&ids, minimum_width)
            .map(|id| QString::from(id.to_string()))
            .unwrap_or_default()
    }

    fn ungroup(mut self: Pin<&mut Self>, ids: &QStringList) -> QStringList {
        let ids: HashSet<_> = ids.iter().filter_map(parse_id).collect();
        let mut released = QStringList::default();
        for id in self.as_mut().rust_mut().document.ungroup(&ids) {
            released.append(QString::from(id.to_string()));
        }
        released
    }

    fn add_to_folder(mut self: Pin<&mut Self>, folder: &QString, ids: &QStringList) -> bool {
        let ids: HashSet<_> = ids.iter().filter_map(parse_id).collect();
        parse_id(folder).is_some_and(|folder| {
            self.as_mut()
                .rust_mut()
                .document
                .add_to_folder(folder, &ids)
        })
    }

    fn take_out_of_folder(mut self: Pin<&mut Self>, id: &QString, x: f64, y: f64) -> bool {
        parse_id(id).is_some_and(|id| {
            self.as_mut()
                .rust_mut()
                .document
                .take_out_of_folder(id, Position { x, y })
        })
    }

    fn rename_folder(mut self: Pin<&mut Self>, id: &QString, title: &QString) -> bool {
        parse_id(id).is_some_and(|id| {
            self.as_mut()
                .rust_mut()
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
        let raw_name = String::from(name);
        let trimmed = raw_name.trim();
        if trimmed.is_empty() {
            map.insert(QString::from("changed"), QVariant::from(&false));
            return QVariant::from(&map);
        }

        let card_info = self.document.cards().iter().find(|card| card.id == id).map(|card| {
            (
                card.kind.clone(),
                card.field("relativePath").map(str::to_owned),
            )
        });
        let Some((kind, relative_path)) = card_info else {
            map.insert(QString::from("changed"), QVariant::from(&false));
            return QVariant::from(&map);
        };

        if matches!(kind.as_str(), "folder" | "text" | "link" | "web") {
            let changed = self.as_mut().rust_mut().document.rename_card(id, trimmed);
            map.insert(QString::from("changed"), QVariant::from(&changed));
            return QVariant::from(&map);
        }

        if matches!(kind.as_str(), "image" | "video" | "markdown" | "note") {
            let Some(old_relative) = relative_path else {
                return result_field(
                    "error",
                    &QString::from("The referenced file could not be found in this workspace."),
                );
            };
            let Some(current_path) = self.resolve_reference(&QString::from(old_relative.as_str()))
            else {
                return result_field(
                    "error",
                    &QString::from("The referenced file could not be found in this workspace."),
                );
            };
            let Some(old_url) = path_url(&current_path) else {
                return result_field(
                    "error",
                    &QString::from("The file path is not valid Unicode."),
                );
            };
            let existing_name = current_path
                .file_name()
                .and_then(|file_name| file_name.to_str())
                .unwrap_or_default();
            let display = parse_file_display_name(existing_name);
            let full_name = if !display.full_extension.is_empty() {
                format!("{trimmed}.{}", display.full_extension)
            } else {
                trimmed.to_string()
            };
            let (new_path, clean_name, _is_dir, unchanged) =
                match rename_local_item(&current_path, &full_name) {
                    Ok(renamed) => renamed,
                    Err(error) => return result_field("error", &QString::from(&error)),
                };
            if unchanged {
                map.insert(QString::from("changed"), QVariant::from(&false));
                return QVariant::from(&map);
            }
            let Some(new_url) = path_url(&new_path) else {
                return result_field(
                    "error",
                    &QString::from("The renamed file path is not valid Unicode."),
                );
            };
            let new_relative = match old_relative.rsplit_once('/') {
                Some((dir, _)) => format!("{dir}/{clean_name}"),
                None => clean_name.clone(),
            };
            self.as_mut()
                .rust_mut()
                .document
                .replace_reference(&old_relative, &new_relative);
            map.insert(QString::from("changed"), QVariant::from(&true));
            map.insert(QString::from("fileRenamed"), QVariant::from(&true));
            map.insert(QString::from("oldUrl"), QVariant::from(&old_url));
            map.insert(QString::from("newUrl"), QVariant::from(&new_url));
            map.insert(
                QString::from("newName"),
                QVariant::from(&QString::from(clean_name.as_str())),
            );
            return QVariant::from(&map);
        }

        map.insert(QString::from("changed"), QVariant::from(&false));
        QVariant::from(&map)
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
        let (old_relative, new_relative) = {
            let Some(disk) = self.disk.as_ref() else {
                return false;
            };
            let to_relative = |path: &Path| {
                relative_reference(path, &disk.reference_root)
                    .or_else(|| {
                        disk.canonical_root
                            .as_deref()
                            .and_then(|root| relative_reference(path, root))
                    })
                    .or_else(|| {
                        fs::canonicalize(path).ok().and_then(|canon| {
                            disk.canonical_root
                                .as_deref()
                                .and_then(|root| relative_reference(&canon, root))
                        })
                    })
            };
            let (Some(old_rel), Some(new_rel)) = (to_relative(&old_path), to_relative(&new_path))
            else {
                return false;
            };
            (old_rel, new_rel)
        };
        if is_dir {
            self.as_mut()
                .rust_mut()
                .document
                .replace_reference_prefix(&old_relative, &new_relative)
        } else {
            self.as_mut()
                .rust_mut()
                .document
                .replace_reference(&old_relative, &new_relative)
        }
    }

    fn note_excerpt(&self, reference: &QString) -> QString {
        const EXCERPT_BYTES: u64 = 2048;
        let read = || {
            let file = fs::File::open(self.resolve_reference(reference)?).ok()?;
            let mut bytes = Vec::new();
            file.take(EXCERPT_BYTES).read_to_end(&mut bytes).ok()?;
            let source = String::from_utf8_lossy(&bytes).replace("\r\n", "\n");
            // A multi-byte character can be cut off at the end.
            let source = source.trim_start_matches('\u{feff}').trim_end_matches('\u{fffd}');
            Some(reading_selected_text(source, 0..source.len()))
        };
        read().map(QString::from).unwrap_or_default()
    }

    fn copy_cards(&self, ids: &QStringList) -> bool {
        let ids: HashSet<_> = ids.iter().filter_map(parse_id).collect();
        let ids = self.document.with_folder_contents(&ids);
        let mut cards: Vec<_> = self
            .document
            .cards()
            .iter()
            .filter(|card| ids.contains(&card.id))
            .cloned()
            .collect();
        if cards.is_empty() {
            return false;
        }
        cards.sort_by_key(|card| card.z_index);
        let text: Vec<_> = cards
            .iter()
            .filter_map(|card| match card.kind.as_str() {
                "link" | "web" => card.field("url").map(str::to_owned),
                _ => card.markdown_source(),
            })
            .filter(|text| !text.is_empty())
            .collect();
        let mut files = QStringList::default();
        for card in &cards {
            if let Some(url) = card
                .field("relativePath")
                .and_then(|reference| self.resolve_reference(&QString::from(reference)))
                .and_then(|path| path_url(&path))
            {
                files.append(url);
            }
        }
        let root = self
            .disk
            .as_ref()
            .and_then(|disk| disk.canonical_root.clone());
        let copied: CopiedCards = (root, cards);
        serde_json::to_string(&copied).is_ok_and(|copied| {
            ffi::set_canvas_clipboard(
                &QString::from(copied),
                &QString::from(text.join("\n\n")),
                &files,
            )
        })
    }

    fn can_paste(&self) -> bool {
        ffi::clipboard_has_content()
    }

    fn paste_cards(mut self: Pin<&mut Self>, x: f64, y: f64) -> QString {
        let clipboard = String::from(&ffi::canvas_clipboard());
        let Ok(copied) = serde_json::from_str::<CopiedCards>(&clipboard) else {
            return QString::default();
        };
        let total = copied.1.len();
        let cards = rebase_cards(
            copied,
            self.disk
                .as_ref()
                .and_then(|disk| disk.canonical_root.as_deref()),
        );
        let ids = self
            .as_mut()
            .rust_mut()
            .document
            .paste(cards, Position { x, y })
            .unwrap_or_default();
        QString::from(json!({ "skipped": total - ids.len(), "ids": ids }).to_string())
    }

    fn duplicate(mut self: Pin<&mut Self>, id: &QString) -> QString {
        parse_id(id)
            .and_then(|id| self.as_mut().rust_mut().document.duplicate(id))
            .map(|id| QString::from(id.to_string()))
            .unwrap_or_default()
    }

    fn reorder(mut self: Pin<&mut Self>, id: &QString, forward: bool, one_step: bool) -> bool {
        let Some(id) = parse_id(id) else {
            return false;
        };
        let document = &mut self.as_mut().rust_mut().document;
        if one_step {
            document.reorder_step(id, forward)
        } else {
            document.reorder(id, forward)
        }
    }

    fn begin_guide_session(mut self: Pin<&mut Self>, rects_json: &QString) {
        let parsed = serde_json::from_str::<Vec<GuideRect>>(&String::from(rects_json))
            .unwrap_or_default();
        self.as_mut().rust_mut().guide_references = parsed;
    }

    fn set_guide_viewport(mut self: Pin<&mut Self>, x: f64, y: f64, width: f64, height: f64) {
        let rect = GuideRect::new(x, y, width, height);
        self.as_mut().rust_mut().guide_viewport = rect.is_valid().then_some(rect);
    }

    fn end_guide_session(mut self: Pin<&mut Self>) {
        let mut rust = self.as_mut().rust_mut();
        rust.guide_references.clear();
        rust.guide_viewport = None;
    }

    fn snap_move(&self, x: f64, y: f64, width: f64, height: f64, threshold: f64) -> QString {
        let result = snap_move(
            GuideRect::new(x, y, width, height),
            &self.guide_references,
            threshold,
            self.guide_viewport,
        );
        QString::from(serde_json::to_string(&result).unwrap_or_default())
    }

    fn snap_resize(&self, request_json: &QString) -> QString {
        let Ok(req) = serde_json::from_str::<Value>(&String::from(request_json)) else {
            return QString::default();
        };
        let Some(x) = req.get("x").and_then(Value::as_f64) else {
            return QString::default();
        };
        let Some(y) = req.get("y").and_then(Value::as_f64) else {
            return QString::default();
        };
        let Some(width) = req.get("width").and_then(Value::as_f64) else {
            return QString::default();
        };
        let Some(height) = req.get("height").and_then(Value::as_f64) else {
            return QString::default();
        };
        let edge_x = req.get("edgeX").and_then(Value::as_i64).unwrap_or(0) as i32;
        let edge_y = req.get("edgeY").and_then(Value::as_i64).unwrap_or(0) as i32;
        let threshold = req.get("threshold").and_then(Value::as_f64).unwrap_or(0.0);
        let uniform = req.get("uniform").and_then(Value::as_bool).unwrap_or(false);
        let rect = GuideRect::new(x, y, width, height);
        let result = if uniform {
            let raw_scale = req.get("rawScale").and_then(Value::as_f64).unwrap_or(1.0);
            let min_scale = req.get("minScale").and_then(Value::as_f64).unwrap_or(0.0);
            let from_center = req
                .get("fromCenter")
                .and_then(Value::as_bool)
                .unwrap_or(false);
            snap_uniform_resize(
                rect,
                raw_scale,
                min_scale,
                edge_x,
                edge_y,
                from_center,
                &self.guide_references,
                threshold,
                self.guide_viewport,
            )
        } else {
            let min_width = req.get("minWidth").and_then(Value::as_f64).unwrap_or(1.0);
            let min_height = req.get("minHeight").and_then(Value::as_f64).unwrap_or(1.0);
            snap_free_resize(
                rect,
                edge_x,
                edge_y,
                min_width,
                min_height,
                &self.guide_references,
                threshold,
                self.guide_viewport,
            )
        };
        QString::from(serde_json::to_string(&result).unwrap_or_default())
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
        let result = measure_distances(
            GuideRect::new(source_x, source_y, source_width, source_height),
            GuideRect::new(target_x, target_y, target_width, target_height),
        );
        QString::from(serde_json::to_string(&result).unwrap_or_default())
    }
}

fn canvas_destination(url: &QUrl) -> Result<PathBuf, String> {
    let path = local_path(url)?;
    if classify_file_kind(&path) == EntryKind::Canvas {
        return Ok(path);
    }
    let name = path
        .file_name()
        .and_then(|name| name.to_str())
        .ok_or("Choose a canvas file name.")?;
    let suffix = if name.to_ascii_lowercase().ends_with(".canvas") {
        ".json"
    } else {
        ".canvas.json"
    };
    Ok(path.with_file_name(format!("{name}{suffix}")))
}

fn http_url(value: &str) -> Option<String> {
    let url = QUrl::from(value);
    let scheme = String::from(url.scheme()?);
    (matches!(scheme.as_str(), "http" | "https")
        && url.is_valid()
        && !url.host_or_default().is_empty())
    .then(|| url.to_encoded().to_string())
}

fn normalize_web_url(value: &str) -> Option<String> {
    let trimmed = value.trim();
    if trimmed.is_empty() || trimmed.chars().any(char::is_whitespace) {
        return None;
    }
    if trimmed.contains("://") {
        return http_url(trimmed);
    }
    let authority = trimmed.split(['/', '?', '#']).next()?;
    let host = match authority.split_once(':') {
        Some((host, port)) => {
            if host.is_empty() || port.is_empty() || !port.bytes().all(|b| b.is_ascii_digit()) {
                return None;
            }
            host
        }
        None => authority,
    };
    let is_localhost = host.eq_ignore_ascii_case("localhost") || host == "127.0.0.1";
    if !is_localhost && !host.contains('.') {
        return None;
    }
    let scheme = if is_localhost { "http" } else { "https" };
    http_url(&format!("{scheme}://{trimmed}"))
}

fn reference_version_with_canonical(
    root: &Path,
    canonical_root: &Path,
    reference: &str,
) -> Option<String> {
    let path = resolve_reference_with_canonical(root, canonical_root, reference)?;
    let version = snapshot_file_version(&path)?;
    Some(format!(
        "{}|{version}",
        path.strip_prefix(root).ok()?.to_str()?
    ))
}

#[cfg(test)]
fn reference_version(root: &Path, reference: &str) -> Option<String> {
    let canonical_root = fs::canonicalize(root).ok()?;
    reference_version_with_canonical(root, &canonical_root, reference)
}

fn snapshot_file_version(path: &Path) -> Option<String> {
    let (size, modified_ns) = file_size_and_modified_ns(path)?;
    Some(format!("{size}|{modified_ns}"))
}

fn snapshot_is_current(path: &Path, root: &Path, revision: &Value) -> bool {
    let Some(board) = snapshot_file_version(path) else {
        return false;
    };
    if revision["board"].as_str() != Some(&board) {
        return false;
    }
    let Some(references) = revision["references"].as_object() else {
        return false;
    };
    let canonical_root = fs::canonicalize(root).ok();
    references.iter().all(|(reference, value)| {
        let current = canonical_root
            .as_deref()
            .and_then(|canon| reference_version_with_canonical(root, canon, reference));
        value.as_str() == current.as_deref()
    })
}

fn resolve_reference_with_canonical(
    root: &Path,
    canonical_root: &Path,
    reference: &str,
) -> Option<PathBuf> {
    let relative = Path::new(reference);
    if relative
        .components()
        .any(|part| !matches!(part, Component::Normal(_) | Component::CurDir))
    {
        return None;
    }
    let canonical_path = fs::canonicalize(canonical_root.join(relative)).ok()?;
    let relative = canonical_path.strip_prefix(canonical_root).ok()?;
    // Use the ordinary path through the workspace for Qt file URLs on Windows.
    canonical_path.is_file().then(|| root.join(relative))
}

/// Points file references at `root`, dropping cards whose file is outside it.
fn rebase_cards((source, cards): CopiedCards, root: Option<&Path>) -> Vec<Card> {
    if source.as_deref() == root {
        return cards;
    }
    cards
        .into_iter()
        .filter_map(|mut card| {
            if let Some(reference) = card.field("relativePath") {
                let source = source.as_deref()?;
                let path = resolve_reference_with_canonical(source, source, reference)?;
                let relative = relative_reference(&path, root?)?;
                card.fields.insert("relativePath".into(), json!(relative));
            }
            Some(card)
        })
        .collect()
}

fn relative_reference(path: &Path, root: &Path) -> Option<String> {
    let relative = path.strip_prefix(root).ok()?.to_str()?;
    Some(relative.replace(std::path::MAIN_SEPARATOR, "/"))
}

fn web_preview_reference(id: Uuid) -> String {
    format!("{WEB_PREVIEW_FOLDER}/{id}.png")
}

fn parse_id(id: &QString) -> Option<Uuid> {
    Uuid::parse_str(&String::from(id)).ok()
}

fn error_message(result: Result<(), String>) -> QString {
    result.err().map(QString::from).unwrap_or_default()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn snapshot_revision_tracks_changes_to_referenced_files() {
        let root = std::env::temp_dir().join(format!("happynotes-snapshot-{}", Uuid::new_v4()));
        fs::create_dir(&root).unwrap();
        let board = root.join("Board.canvas.json");
        fs::write(&board, CanvasDocument::default().encode().unwrap()).unwrap();

        let revision = json!({
            "board": snapshot_file_version(&board),
            "references": { "Note.md": null },
        });
        assert!(snapshot_is_current(&board, &root, &revision));

        let note = root.join("Note.md");
        fs::write(&note, "Original note").unwrap();
        assert!(!snapshot_is_current(&board, &root, &revision));

        let revision = json!({
            "board": snapshot_file_version(&board),
            "references": { "Note.md": reference_version(&root, "Note.md") },
        });
        assert!(snapshot_is_current(&board, &root, &revision));
        fs::write(&note, "Updated content in the referenced note").unwrap();
        assert!(!snapshot_is_current(&board, &root, &revision));
        fs::remove_dir_all(&root).unwrap();
    }

    #[test]
    fn keeps_unchanged_bytes_and_rejects_an_external_edit() {
        let root = std::env::temp_dir().join(format!("happynotes-canvas-{}", Uuid::new_v4()));
        fs::create_dir(&root).unwrap();
        let path = root.join("Original.canvas.json");
        let copy = root.join("Copy.canvas.json");
        let mut bytes = CanvasDocument::default().encode().unwrap();
        bytes.extend_from_slice(b"  \n\t");
        fs::write(&path, &bytes).unwrap();
        let mut canvas = CanvasFileRust {
            document: CanvasDocument::read(&bytes).unwrap(),
            disk: Some(DiskCanvas::new(path.clone(), bytes.clone(), root.clone())),
            ..Default::default()
        };

        canvas.save_to(path.clone(), root.clone()).unwrap();
        assert_eq!(fs::read(&path).unwrap(), bytes);
        canvas.save_to(copy.clone(), root.clone()).unwrap();
        assert_eq!(fs::read(&copy).unwrap(), bytes);

        canvas
            .document
            .add(Position { x: -34.0, y: 80.0 }, NewCard::Text("Text"));
        fs::write(&copy, b"external revision").unwrap();
        assert!(canvas.save_to(copy.clone(), root.clone()).is_err());
        assert_eq!(fs::read(&copy).unwrap(), b"external revision");
        assert!(canvas.document.is_modified());

        let recovered = root.join("Recovered.canvas.json");
        canvas.save_to(recovered.clone(), root.clone()).unwrap();
        assert!(!canvas.document.is_modified());
        assert_eq!(
            CanvasDocument::read(&fs::read(recovered).unwrap())
                .unwrap()
                .cards()
                .len(),
            1
        );
        fs::remove_dir_all(&root).unwrap();
    }

    #[test]
    fn attachments_group_cards_and_text_references_in_reading_order() {
        let root = std::env::temp_dir().join(format!("happynotes-attached-{}", Uuid::new_v4()));
        fs::create_dir(&root).unwrap();
        for name in ["Photo.png", "Clip.mp4", "Note.md"] {
            fs::write(root.join(name), "").unwrap();
        }
        let path = root.join("Board.canvas.json");
        let mut document = CanvasDocument::default();
        let file = |kind, relative_path| NewCard::File {
            kind,
            relative_path,
        };
        let cards: Vec<_> = [
            file("image", "Gone #1.png"),
            file("markdown", "Note.md"),
            NewCard::Text("![Again](Photo.png) and [a page](https://example.com)"),
            file("video", "Clip.mp4"),
            file("image", "Photo.png"),
            NewCard::Link("https://example.com"),
        ]
        .into_iter()
        .zip([4.0, 3.0, 2.0, 1.0, 0.0, 5.0])
        .map(|(card, row)| {
            let position = Position {
                x: 0.0,
                y: row * 1000.0,
            };
            document.add(position, card).unwrap().to_string()
        })
        .collect();
        let canvas = CanvasFileRust {
            document,
            disk: Some(DiskCanvas::new(path, Vec::new(), root.clone())),
            ..Default::default()
        };

        let attachments = canvas.collect_attachments(Some(&root));
        let names: Vec<_> = attachments
            .iter()
            .map(|item| (item.file_name.as_str(), item.can_preview, item.is_missing))
            .collect();
        assert_eq!(
            names,
            [
                ("Photo.png", true, false),
                ("Clip.mp4", true, false),
                ("Note.md", false, false),
                ("Gone #1.png", false, true),
            ]
        );
        let photo_cards: Vec<_> = attachments[0]
            .occurrences
            .iter()
            .map(|occurrence| occurrence.card_id.as_str())
            .collect();
        assert_eq!(photo_cards, [&cards[4], &cards[2]]);
        fs::remove_dir_all(&root).unwrap();
    }

    #[test]
    fn pasted_cards_keep_pointing_at_their_files() {
        let root = std::env::temp_dir().join(format!("happynotes-paste-{}", Uuid::new_v4()));
        fs::create_dir_all(root.join("Sub")).unwrap();
        let root = fs::canonicalize(root).unwrap();
        let sub = root.join("Sub");
        fs::write(root.join("Outside.png"), "").unwrap();
        fs::write(sub.join("Inside.png"), "").unwrap();

        let mut document = CanvasDocument::default();
        let position = Position { x: 0.0, y: 0.0 };
        document.add(position, NewCard::Text("Text"));
        for relative_path in ["Outside.png", "Sub/Inside.png", "Missing.png"] {
            document.add(
                position,
                NewCard::File {
                    kind: "image",
                    relative_path,
                },
            );
        }
        let rebase = |target: &Path| -> Vec<_> {
            let copied = (Some(root.clone()), document.cards().to_vec());
            rebase_cards(copied, Some(target))
                .iter()
                .map(|card| card.field("relativePath").map(str::to_owned))
                .collect()
        };
        assert_eq!(rebase(&root).len(), 4);
        assert_eq!(rebase(&sub), [None, Some("Inside.png".into())]);
        fs::remove_dir_all(&root).unwrap();
    }

    #[test]
    fn normalizes_and_validates_website_urls() {
        assert_eq!(
            normalize_web_url("https://example.com/path?a=1"),
            Some("https://example.com/path?a=1".into())
        );
        assert_eq!(
            normalize_web_url("example.com/docs"),
            Some("https://example.com/docs".into())
        );
        assert_eq!(
            normalize_web_url("  localhost:3000/app  "),
            Some("http://localhost:3000/app".into())
        );
        assert_eq!(
            normalize_web_url("127.0.0.1:8080"),
            Some("http://127.0.0.1:8080".into())
        );
        assert_eq!(normalize_web_url(""), None);
        assert_eq!(normalize_web_url("not a url"), None);
        assert_eq!(normalize_web_url("hello"), None);
        assert_eq!(normalize_web_url("javascript:alert(1)"), None);
        assert_eq!(normalize_web_url("file:///etc/passwd"), None);
        assert_eq!(normalize_web_url("ftp://example.com"), None);
    }
}
