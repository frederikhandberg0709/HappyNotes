use std::{
    collections::HashSet,
    fs,
    path::{Component, Path, PathBuf},
    pin::Pin,
};

use cxx_qt::CxxQtType;
use cxx_qt_lib::{QColor, QString, QStringList, QUrl, QVariant};
use notes_core::canvas::{CanvasDocument, NewCard, Position, Size, MIN_MARKDOWN_CARD_SIZE};
use serde_json::json;
use uuid::Uuid;

use crate::local_note::{
    classify_file_kind, load_markdown_preview, local_path, parse_file_display_name, path_url,
    read_file, result_field, same_path, write_file_atomically, EntryKind,
};

#[cxx_qt::bridge]
mod ffi {
    unsafe extern "C++" {
        include!("cxx-qt-lib/qcolor.h");
        type QColor = cxx_qt_lib::QColor;
        include!("cxx-qt-lib/qstring.h");
        type QString = cxx_qt_lib::QString;
        include!("cxx-qt-lib/qstringlist.h");
        type QStringList = cxx_qt_lib::QStringList;
        include!("cxx-qt-lib/qurl.h");
        type QUrl = cxx_qt_lib::QUrl;
        include!("cxx-qt-lib/qvariant.h");
        type QVariant = cxx_qt_lib::QVariant;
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
        #[cxx_name = "referenceUrl"]
        fn reference_url(self: &CanvasFile, reference: &QString) -> QString;

        #[qinvokable]
        #[cxx_name = "referenceFolder"]
        fn reference_folder(self: &CanvasFile) -> QString;

        #[qinvokable]
        #[cxx_name = "markdownPreview"]
        fn markdown_preview(
            self: &CanvasFile,
            reference: &QString,
            width: i32,
            device_pixel_ratio: f64,
            background: &QColor,
            foreground: &QColor,
        ) -> QVariant;

        #[qinvokable]
        #[cxx_name = "isModified"]
        fn is_modified(self: &CanvasFile) -> bool;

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
        #[cxx_name = "setText"]
        fn set_text(self: Pin<&mut CanvasFile>, id: &QString, text: &QString) -> bool;

        #[qinvokable]
        #[cxx_name = "moveCards"]
        fn move_cards(self: Pin<&mut CanvasFile>, ids: &QStringList, x: f64, y: f64) -> bool;

        #[qinvokable]
        #[cxx_name = "removeCards"]
        fn remove_cards(self: Pin<&mut CanvasFile>, ids: &QStringList) -> bool;

        #[qinvokable]
        fn duplicate(self: Pin<&mut CanvasFile>, id: &QString) -> QString;

        #[qinvokable]
        fn reorder(
            self: Pin<&mut CanvasFile>,
            id: &QString,
            forward: bool,
            one_step: bool,
        ) -> bool;
    }
}

#[derive(Default)]
pub struct CanvasFileRust {
    document: CanvasDocument,
    disk: Option<DiskCanvas>,
}

struct DiskCanvas {
    path: PathBuf,
    bytes: Vec<u8>,
    reference_root: PathBuf,
}

impl CanvasFileRust {
    fn save_to(&mut self, path: PathBuf, reference_root: PathBuf) -> Result<(), String> {
        let original = self
            .disk
            .as_ref()
            .ok_or("Open a canvas before saving it.")?;
        let same_file = same_path(&original.path, &path);
        if same_file && read_file(&path).as_ref() != Ok(&original.bytes) {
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
        self.disk = Some(DiskCanvas {
            path,
            bytes,
            reference_root,
        });
        self.document.mark_saved();
        Ok(())
    }
}

impl ffi::CanvasFile {
    fn load(mut self: Pin<&mut Self>, url: &QUrl, workspace: &QUrl) -> QString {
        let result = (|| {
            let path = local_path(url)?;
            let bytes = read_file(&path)?;
            let document = CanvasDocument::read(&bytes)?;
            let reference_root = reference_root(&path, workspace)?;
            let mut state = self.as_mut().rust_mut();
            state.disk = Some(DiskCanvas {
                path,
                bytes,
                reference_root,
            });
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
            let root = reference_root(&path, workspace)?;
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
        let Ok(reference_root) = reference_root(&path, workspace) else {
            return false;
        };
        let mut state = self.as_mut().rust_mut();
        let Some(disk) = &mut state.disk else {
            return false;
        };
        disk.path = path;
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
        let reference_root_name = self.disk.as_ref()
            .and_then(|disk| disk.reference_root.file_name())
            .and_then(|name| name.to_str())
            .unwrap_or_default();
        let mut cards: Vec<_> = self.document.cards().iter().collect();
        cards.sort_by_key(|card| card.z_index);
        let presentation: Vec<_> = cards.into_iter().map(|card| {
            let url = match card.kind.as_str() {
                "link" | "web" => card.field("url").unwrap_or_default(),
                _ => "",
            };
            let reference = match card.kind.as_str() {
                "image" | "video" | "note" | "markdown" => card.field("relativePath"),
                _ => None,
            };
            let relative_path = reference.unwrap_or_default();
            let (folder, filename) = relative_path.rsplit_once('/')
                .unwrap_or((reference_root_name, relative_path));
            let display_name = parse_file_display_name(filename);
            let rotation = match card.kind.as_str() {
                "image" | "video" => card.fields.get("rotation").and_then(|angle| angle.as_f64()).unwrap_or_default(),
                _ => 0.0,
            };
            json!({
                "id": card.id,
                "kind": card.kind,
                "position": card.position,
                "size": card.size,
                "minimumSize": (card.kind == "markdown").then_some(MIN_MARKDOWN_CARD_SIZE),
                "text": if card.kind == "text" { card.plain_text() } else { None },
                "editable": card.can_edit_text(),
                "fontSize": card.fields.get("fontSize").and_then(|size| size.as_f64()).unwrap_or(16.0).clamp(8.0, 144.0),
                "alignment": card.field("alignment"),
                "title": card.field("title"),
                "url": url,
                "webUrl": http_url(url),
                "reference": reference,
                "referenceBaseName": display_name.base_name,
                "referenceExtension": display_name.visible_extension,
                "referenceFolder": folder,
                "rotation": rotation % 360.0,
            })
        }).collect();
        QString::from(json!(presentation).to_string())
    }

    fn reference_url(&self, reference: &QString) -> QString {
        self.resolve_reference(reference)
            .and_then(|path| path_url(&path))
            .unwrap_or_default()
    }

    fn reference_folder(&self) -> QString {
        self.disk
            .as_ref()
            .and_then(|disk| path_url(&disk.reference_root))
            .unwrap_or_default()
    }

    fn markdown_preview(
        &self,
        reference: &QString,
        width: i32,
        device_pixel_ratio: f64,
        background: &QColor,
        foreground: &QColor,
    ) -> QVariant {
        let result = self
            .resolve_reference(reference)
            .ok_or_else(|| "Missing file".to_owned())
            .and_then(|path| {
                load_markdown_preview(
                    &path,
                    self.disk.as_ref().map(|disk| disk.reference_root.as_path()),
                    width,
                    device_pixel_ratio,
                    background,
                    foreground,
                    true,
                )
            });
        match result {
            Ok(preview) => preview,
            Err(error) => result_field("error", &QString::from(&error)),
        }
    }

    fn resolve_reference(&self, reference: &QString) -> Option<PathBuf> {
        let root = &self.disk.as_ref()?.reference_root;
        resolve_reference(root, &String::from(reference))
    }

    fn is_modified(&self) -> bool {
        self.document.is_modified()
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
    ) -> QVariant {
        let position = Position { x, y };
        let kind = String::from(kind);
        let result: Result<String, String> = (|| {
            let id = match kind.as_str() {
                "text" => self
                    .as_mut()
                    .rust_mut()
                    .document
                    .add(position, NewCard::Text),
                "link" => {
                    let url = http_url(String::from(value).trim())
                        .ok_or("Enter an HTTP or HTTPS URL.")?;
                    self.as_mut()
                        .rust_mut()
                        .document
                        .add(position, NewCard::Link(&url))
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
                    let relative = path
                        .strip_prefix(canonical_root)
                        .map_err(|_| "Choose a file inside the canvas workspace or folder.")?;
                    let relative = relative
                        .to_str()
                        .ok_or("The file path is not valid Unicode.")?
                        .replace(std::path::MAIN_SEPARATOR, "/");
                    let kind = classify_file_kind(&path);
                    if !path.is_file()
                        || !matches!(
                            kind,
                            EntryKind::Image | EntryKind::Video | EntryKind::Markdown
                        )
                    {
                        return Err("Choose an image, video, or Markdown file.".into());
                    }
                    self.as_mut().rust_mut().document.add(
                        position,
                        NewCard::File {
                            kind: kind.as_str(),
                            relative_path: &relative,
                        },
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

    fn set_text(mut self: Pin<&mut Self>, id: &QString, text: &QString) -> bool {
        parse_id(id).is_some_and(|id| {
            self.as_mut()
                .rust_mut()
                .document
                .set_text(id, &String::from(text))
        })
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

fn reference_root(path: &Path, workspace: &QUrl) -> Result<PathBuf, String> {
    let parent = path
        .parent()
        .ok_or("The canvas folder could not be found.")?;
    let canonical_parent = fs::canonicalize(parent).map_err(|error| error.to_string())?;
    let root = local_path(workspace)
        .ok()
        .filter(|root| fs::canonicalize(root).is_ok_and(|root| canonical_parent.starts_with(root)));
    Ok(root.unwrap_or_else(|| parent.to_path_buf()))
}

fn resolve_reference(root: &Path, reference: &str) -> Option<PathBuf> {
    let relative = Path::new(reference);
    if relative
        .components()
        .any(|part| !matches!(part, Component::Normal(_) | Component::CurDir))
    {
        return None;
    }
    let canonical_root = fs::canonicalize(root).ok()?;
    let canonical_path = fs::canonicalize(canonical_root.join(relative)).ok()?;
    let relative = canonical_path.strip_prefix(canonical_root).ok()?;
    // Use the ordinary path through the workspace for Qt file URLs on Windows.
    canonical_path.is_file().then(|| root.join(relative))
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
            disk: Some(DiskCanvas {
                path: path.clone(),
                bytes: bytes.clone(),
                reference_root: root.clone(),
            }),
        };

        canvas.save_to(path.clone(), root.clone()).unwrap();
        assert_eq!(fs::read(&path).unwrap(), bytes);
        canvas.save_to(copy.clone(), root.clone()).unwrap();
        assert_eq!(fs::read(&copy).unwrap(), bytes);

        canvas
            .document
            .add(Position { x: -34.0, y: 80.0 }, NewCard::Text);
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
}
