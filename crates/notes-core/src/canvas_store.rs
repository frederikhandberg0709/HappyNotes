//! Pure-Rust persistence, path-jailed reference resolution, attachment collection,
//! clipboard rebasing, snapshot freshness, and snapping-guide session for infinite canvases.

use std::{
    collections::HashSet,
    fs,
    io::Read,
    path::{Component, Path, PathBuf},
};

use serde_json::{json, Map, Value};
use uuid::Uuid;

use crate::{
    canvas::{CanvasDocument, Card, NewCard, Position},
    canvas_guides::{
        measure_distances, snap_free_resize, snap_move, snap_uniform_resize, GuideRect,
    },
    reading_selected_text,
    storage::{
        file_contents_match, file_size_and_modified_ns, read_file, same_path, snapshot_root,
        write_file_atomically,
    },
    workspace::{
        classify_file_kind, parse_file_display_name, path_to_file_url, rename_local_item,
        AttachmentGroups, AttachmentOccurrenceEntry, AttachmentResolution, EntryKind,
        GroupedAttachment,
    },
    AttachmentSyntax,
};

/// Folder relative to the canvas reference root where website-card screenshots are stored.
pub const WEB_PREVIEW_FOLDER: &str = ".happynotes/web-previews";
/// Maximum pixel dimension allowed for a website-card preview image.
pub const WEB_PREVIEW_MAX_PIXELS: i32 = 1024;

/// Copied cards with the canonical folder that their relative paths start from.
pub type CopiedCards = (Option<PathBuf>, Vec<Card>);

/// On-disk identity and symlink-jailed reference root for an opened canvas.
#[derive(Debug, Clone)]
pub struct DiskCanvas {
    pub path: PathBuf,
    pub bytes: Vec<u8>,
    pub reference_root: PathBuf,
    pub canonical_root: Option<PathBuf>,
}

impl DiskCanvas {
    pub fn new(path: PathBuf, bytes: Vec<u8>, reference_root: PathBuf) -> Self {
        let canonical_root = fs::canonicalize(&reference_root).ok();
        Self {
            path,
            bytes,
            reference_root,
            canonical_root,
        }
    }
}

/// Outcome of renaming a canvas card (which may also rename the referenced file on disk).
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum RenameCardOutcome {
    Unchanged,
    CardRenamed,
    FileRenamed {
        old_path: PathBuf,
        new_path: PathBuf,
        new_name: String,
    },
}

/// Prepared clipboard payload for copying canvas cards.
#[derive(Debug, Clone)]
pub struct CopyPayload {
    pub serialized_cards: String,
    pub plain_text: String,
    pub file_paths: Vec<PathBuf>,
}

/// Result of pasting serialized canvas cards.
#[derive(Debug, Clone)]
pub struct PasteOutcome {
    pub ids: Vec<Uuid>,
    pub skipped: usize,
}

/// Stateful pure-Rust controller for a single open canvas board.
#[derive(Default)]
pub struct CanvasStore {
    pub document: CanvasDocument,
    pub disk: Option<DiskCanvas>,
    pub guide_references: Vec<GuideRect>,
    pub guide_viewport: Option<GuideRect>,
}

impl CanvasStore {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn load(&mut self, path: PathBuf, workspace: Option<&Path>) -> Result<(), String> {
        let bytes = read_file(&path)?;
        let document = CanvasDocument::read(&bytes)?;
        let reference_root = snapshot_root(&path, workspace)?;
        self.disk = Some(DiskCanvas::new(path, bytes, reference_root));
        self.document = document;
        Ok(())
    }

    pub fn save(&mut self) -> Result<(), String> {
        let Some(disk) = self.disk.as_ref() else {
            return Err("Choose a location for this canvas.".into());
        };
        let path = disk.path.clone();
        let root = disk.reference_root.clone();
        self.save_to(path, root)
    }

    pub fn save_as(&mut self, raw_path: PathBuf, workspace: Option<&Path>) -> Result<(), String> {
        let path = canvas_destination(&raw_path)?;
        if path != raw_path && path.exists() {
            return Err(
                "That canvas already exists. Choose the full file name to replace it.".into(),
            );
        }
        let root = snapshot_root(&path, workspace)?;
        self.save_to(path, root)
    }

    pub fn save_to(&mut self, path: PathBuf, reference_root: PathBuf) -> Result<(), String> {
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

    pub fn relocate(&mut self, path: PathBuf, workspace: Option<&Path>) -> bool {
        let Ok(reference_root) = snapshot_root(&path, workspace) else {
            return false;
        };
        let Some(disk) = &mut self.disk else {
            return false;
        };
        disk.path = path;
        disk.canonical_root = fs::canonicalize(&reference_root).ok();
        disk.reference_root = reference_root;
        true
    }

    pub fn is_modified(&self) -> bool {
        self.document.is_modified()
    }

    pub fn disk_changed(&self) -> bool {
        self.disk
            .as_ref()
            .is_some_and(|disk| !file_contents_match(&disk.path, &disk.bytes))
    }

    pub fn resolve_reference(&self, reference: &str) -> Option<PathBuf> {
        let disk = self.disk.as_ref()?;
        let canonical_root = disk.canonical_root.as_deref()?;
        resolve_reference_with_canonical(&disk.reference_root, canonical_root, reference)
    }

    /// Files shown by cards and media or files mentioned in text cards, in reading order.
    pub fn collect_attachments(&self, workspace_dir: Option<&Path>) -> Vec<GroupedAttachment> {
        let Some(disk) = &self.disk else {
            return Vec::new();
        };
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

    /// Serializes top-level cards and folder members into presentation JSON.
    pub fn cards_presentation<F>(&self, path_to_url: F) -> Value
    where
        F: Fn(&Path) -> Option<String>,
    {
        let presentation: Vec<_> = self
            .document
            .top_level_cards()
            .into_iter()
            .map(|(card, members)| {
                let mut presentation = self.card_presentation(card, &path_to_url);
                if card.is_folder() {
                    presentation["members"] = members
                        .into_iter()
                        .map(|member| self.card_presentation(member, &path_to_url))
                        .collect();
                }
                presentation
            })
            .collect();
        json!(presentation)
    }

    pub fn card_presentation<F>(&self, card: &Card, path_to_url: &F) -> Value
    where
        F: Fn(&Path) -> Option<String>,
    {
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
                    .and_then(|path| path_to_url(&path))
            })
            .unwrap_or_default();
        let relative_path = reference.unwrap_or_default();
        let (folder, filename) = relative_path
            .rsplit_once('/')
            .unwrap_or((reference_root_name, relative_path));
        let display_name = parse_file_display_name(filename);
        let rotation = match card.kind.as_str() {
            "image" | "video" => card
                .fields
                .get("rotation")
                .and_then(|angle| angle.as_f64())
                .unwrap_or_default(),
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

    pub fn snapshot_revision(&self) -> Option<Value> {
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
        Some(json!({ "board": board, "references": references }))
    }

    /// Saves pre-encoded PNG preview bytes for a web card into `<reference_root>/.happynotes/web-previews/<id>.png`.
    pub fn save_web_preview_bytes(&self, id: Uuid, png_bytes: &[u8]) -> Option<PathBuf> {
        let disk = self.disk.as_ref()?;
        let mut directory = disk.reference_root.clone();
        for name in WEB_PREVIEW_FOLDER.split('/') {
            directory.push(name);
            match fs::create_dir(&directory) {
                Ok(()) => {}
                Err(error) if error.kind() == std::io::ErrorKind::AlreadyExists => {}
                Err(_) => return None,
            }
            if !fs::symlink_metadata(&directory).ok()?.is_dir() {
                return None;
            }
        }
        let path = directory.join(format!("{id}.png"));
        write_file_atomically(&path, png_bytes).ok()?;
        Some(path)
    }

    pub fn insert_card(
        &mut self,
        kind: &str,
        value: &str,
        file_path: Option<&Path>,
        position: Position,
        scale: f64,
    ) -> Result<Uuid, String> {
        let id = match kind {
            "text" => {
                let text = if value.is_empty() { "Text" } else { value };
                self.document.add_scaled(position, NewCard::Text(text), scale)
            }
            "link" => {
                let url = http_url(value.trim()).ok_or("Enter an HTTP or HTTPS URL.")?;
                self.document
                    .add_scaled(position, NewCard::Link(&url), scale)
            }
            "folder" => self.document.add_scaled(position, NewCard::Folder, scale),
            "web" => {
                let url = normalize_web_url(value).ok_or("Enter an HTTP or HTTPS URL.")?;
                self.document
                    .add_scaled(position, NewCard::Web(&url), scale)
            }
            "file" => {
                let raw_path = file_path.ok_or("Choose a local file or folder.")?;
                let path = fs::canonicalize(raw_path).map_err(|error| error.to_string())?;
                let root = &self
                    .disk
                    .as_ref()
                    .ok_or("Open a canvas first.")?
                    .reference_root;
                let canonical_root =
                    fs::canonicalize(root).map_err(|error| error.to_string())?;
                let relative = relative_reference(&path, &canonical_root)
                    .ok_or("Choose a file inside the canvas workspace or folder.")?;
                let entry_kind = classify_file_kind(&path);
                if !path.is_file()
                    || !matches!(
                        entry_kind,
                        EntryKind::Image | EntryKind::Video | EntryKind::Markdown
                    )
                {
                    return Err("Choose an image, video, or Markdown file.".into());
                }
                self.document.add_scaled(
                    position,
                    NewCard::File {
                        kind: entry_kind.as_str(),
                        relative_path: &relative,
                    },
                    scale,
                )
            }
            _ => None,
        };
        id.ok_or_else(|| "Could not add the canvas card.".into())
    }

    pub fn update_web_card(&mut self, id: Uuid, mut changes: Map<String, Value>) -> bool {
        if let Some(url_value) = changes.get("url") {
            let Some(url) = url_value.as_str().and_then(http_url) else {
                return false;
            };
            changes.insert("url".into(), Value::String(url));
        }
        self.document.update_web_card(id, changes)
    }

    pub fn rename_card(&mut self, id: Uuid, raw_name: &str) -> Result<RenameCardOutcome, String> {
        let trimmed = raw_name.trim();
        if trimmed.is_empty() {
            return Ok(RenameCardOutcome::Unchanged);
        }

        let card_info = self.document.cards().iter().find(|card| card.id == id).map(|card| {
            (
                card.kind.clone(),
                card.field("relativePath").map(str::to_owned),
            )
        });
        let Some((kind, relative_path)) = card_info else {
            return Ok(RenameCardOutcome::Unchanged);
        };

        if matches!(kind.as_str(), "folder" | "text" | "link" | "web") {
            return if self.document.rename_card(id, trimmed) {
                Ok(RenameCardOutcome::CardRenamed)
            } else {
                Ok(RenameCardOutcome::Unchanged)
            };
        }

        if matches!(kind.as_str(), "image" | "video" | "markdown" | "note") {
            let old_relative = relative_path
                .ok_or("The referenced file could not be found in this workspace.")?;
            let current_path = self
                .resolve_reference(&old_relative)
                .ok_or("The referenced file could not be found in this workspace.")?;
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
                rename_local_item(&current_path, &full_name)?;
            if unchanged {
                return Ok(RenameCardOutcome::Unchanged);
            }
            let new_relative = match old_relative.rsplit_once('/') {
                Some((dir, _)) => format!("{dir}/{clean_name}"),
                None => clean_name.clone(),
            };
            self.document
                .replace_reference(&old_relative, &new_relative);
            return Ok(RenameCardOutcome::FileRenamed {
                old_path: current_path,
                new_path,
                new_name: clean_name,
            });
        }

        Ok(RenameCardOutcome::Unchanged)
    }

    pub fn relocate_reference(&mut self, old_path: &Path, new_path: &Path, is_dir: bool) -> bool {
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
            let (Some(old_rel), Some(new_rel)) = (to_relative(old_path), to_relative(new_path))
            else {
                return false;
            };
            (old_rel, new_rel)
        };
        if is_dir {
            self.document
                .replace_reference_prefix(&old_relative, &new_relative)
        } else {
            self.document
                .replace_reference(&old_relative, &new_relative)
        }
    }

    /// Reads the beginning of a referenced Markdown note as plain text.
    pub fn note_excerpt(&self, reference: &str) -> Option<String> {
        const EXCERPT_BYTES: u64 = 2048;
        let file = fs::File::open(self.resolve_reference(reference)?).ok()?;
        let mut bytes = Vec::new();
        file.take(EXCERPT_BYTES).read_to_end(&mut bytes).ok()?;
        let source = String::from_utf8_lossy(&bytes).replace("\r\n", "\n");
        let source = source
            .trim_start_matches('\u{feff}')
            .trim_end_matches('\u{fffd}');
        Some(reading_selected_text(source, 0..source.len()))
    }

    pub fn build_copy_payload(&self, ids: &HashSet<Uuid>) -> Option<CopyPayload> {
        let ids = self.document.with_folder_contents(ids);
        let mut cards: Vec<_> = self
            .document
            .cards()
            .iter()
            .filter(|card| ids.contains(&card.id))
            .cloned()
            .collect();
        if cards.is_empty() {
            return None;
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
        let file_paths: Vec<PathBuf> = cards
            .iter()
            .filter_map(|card| {
                card.field("relativePath")
                    .and_then(|reference| self.resolve_reference(reference))
            })
            .collect();
        let root = self
            .disk
            .as_ref()
            .and_then(|disk| disk.canonical_root.clone());
        let copied: CopiedCards = (root, cards);
        let serialized_cards = serde_json::to_string(&copied).ok()?;
        Some(CopyPayload {
            serialized_cards,
            plain_text: text.join("\n\n"),
            file_paths,
        })
    }

    pub fn paste_cards_payload(&mut self, serialized: &str, position: Position) -> Option<PasteOutcome> {
        let copied = serde_json::from_str::<CopiedCards>(serialized).ok()?;
        let total = copied.1.len();
        let cards = rebase_cards(
            copied,
            self.disk
                .as_ref()
                .and_then(|disk| disk.canonical_root.as_deref()),
        );
        let ids = self.document.paste(cards, position).unwrap_or_default();
        Some(PasteOutcome {
            skipped: total.saturating_sub(ids.len()),
            ids,
        })
    }

    pub fn begin_guide_session(&mut self, references: Vec<GuideRect>) {
        self.guide_references = references;
    }

    pub fn set_guide_viewport(&mut self, rect: GuideRect) {
        self.guide_viewport = rect.is_valid().then_some(rect);
    }

    pub fn end_guide_session(&mut self) {
        self.guide_references.clear();
        self.guide_viewport = None;
    }

    pub fn snap_move_json(&self, rect: GuideRect, threshold: f64) -> String {
        let result = snap_move(rect, &self.guide_references, threshold, self.guide_viewport);
        serde_json::to_string(&result).unwrap_or_default()
    }

    pub fn snap_resize_json(&self, req: &Value) -> Option<String> {
        let x = req.get("x").and_then(Value::as_f64)?;
        let y = req.get("y").and_then(Value::as_f64)?;
        let width = req.get("width").and_then(Value::as_f64)?;
        let height = req.get("height").and_then(Value::as_f64)?;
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
        serde_json::to_string(&result).ok()
    }

    pub fn measure_distances_json(&self, source: GuideRect, target: GuideRect) -> String {
        let result = measure_distances(source, target);
        serde_json::to_string(&result).unwrap_or_default()
    }
}

/// Ensures a save-as path ends with `.canvas.json`.
pub fn canvas_destination(path: &Path) -> Result<PathBuf, String> {
    if classify_file_kind(path) == EntryKind::Canvas {
        return Ok(path.to_path_buf());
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

/// Validates and normalizes an `http://` or `https://` URL without depending on a UI toolkit.
pub fn http_url(value: &str) -> Option<String> {
    let trimmed = value.trim();
    if trimmed.is_empty() || trimmed.chars().any(|ch| ch.is_whitespace() || ch.is_control()) {
        return None;
    }
    let sep = trimmed.find("://")?;
    let scheme = &trimmed[..sep];
    let lower_scheme = if scheme.eq_ignore_ascii_case("http") {
        "http"
    } else if scheme.eq_ignore_ascii_case("https") {
        "https"
    } else {
        return None;
    };
    let rest = &trimmed[sep + 3..];
    let authority_end = rest.find(['/', '?', '#']).unwrap_or(rest.len());
    let authority = &rest[..authority_end];
    if authority.is_empty() {
        return None;
    }
    let host_port = authority.rsplit('@').next().unwrap_or(authority);
    if host_port.is_empty() {
        return None;
    }
    let host = if let Some(after_bracket) = host_port.strip_prefix('[') {
        let end_bracket = after_bracket.find(']')?;
        let ipv6 = &after_bracket[..end_bracket];
        let tail = &after_bracket[end_bracket + 1..];
        if !tail.is_empty() {
            let port = tail.strip_prefix(':')?;
            if port.is_empty() || !port.bytes().all(|b| b.is_ascii_digit()) {
                return None;
            }
        }
        ipv6
    } else if let Some((h, port)) = host_port.split_once(':') {
        if port.is_empty() || !port.bytes().all(|b| b.is_ascii_digit()) {
            return None;
        }
        h
    } else {
        host_port
    };
    if host.is_empty() || host.starts_with('.') || host.ends_with('.') || host.contains("..") {
        return None;
    }
    Some(format!("{lower_scheme}://{rest}"))
}

/// Normalizes a user-typed website URL (adding `https://` or `http://` for `localhost`/`127.0.0.1`).
pub fn normalize_web_url(value: &str) -> Option<String> {
    let trimmed = value.trim();
    if trimmed.is_empty() || trimmed.chars().any(char::is_whitespace) {
        return None;
    }
    if trimmed.contains("://") {
        return http_url(trimmed);
    }
    // Reject non-HTTP schemes like `javascript:alert(1)` or `mailto:...`.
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

pub fn reference_version_with_canonical(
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

pub fn reference_version(root: &Path, reference: &str) -> Option<String> {
    let canonical_root = fs::canonicalize(root).ok()?;
    reference_version_with_canonical(root, &canonical_root, reference)
}

pub fn snapshot_file_version(path: &Path) -> Option<String> {
    let (size, modified_ns) = file_size_and_modified_ns(path)?;
    Some(format!("{size}|{modified_ns}"))
}

pub fn snapshot_is_current(path: &Path, root: &Path, revision: &Value) -> bool {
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

/// Resolves a canvas card's `relativePath` strictly inside `canonical_root`, rejecting
/// parent traversal (`..`) and symlinks that escape the workspace root.
pub fn resolve_reference_with_canonical(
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
    canonical_path.is_file().then(|| root.join(relative))
}

/// Points copied file references at `root`, dropping cards whose file is outside it.
pub fn rebase_cards((source, cards): CopiedCards, root: Option<&Path>) -> Vec<Card> {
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

pub fn relative_reference(path: &Path, root: &Path) -> Option<String> {
    let relative = path.strip_prefix(root).ok()?.to_str()?;
    Some(relative.replace(std::path::MAIN_SEPARATOR, "/"))
}

pub fn web_preview_reference(id: Uuid) -> String {
    format!("{WEB_PREVIEW_FOLDER}/{id}.png")
}

/// Convenience helper for converting a canvas file path to a `file://` URL in pure Rust.
pub fn default_path_url(path: &Path) -> Option<String> {
    path_to_file_url(path)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn snapshot_revision_tracks_changes_to_referenced_files() {
        let root = std::env::temp_dir().join(format!(
            "happynotes-core-snapshot-{}",
            Uuid::new_v4().simple()
        ));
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
        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn keeps_unchanged_bytes_and_rejects_an_external_edit() {
        let root = std::env::temp_dir().join(format!(
            "happynotes-core-canvas-{}",
            Uuid::new_v4().simple()
        ));
        fs::create_dir(&root).unwrap();
        let path = root.join("Original.canvas.json");
        let copy = root.join("Copy.canvas.json");
        let mut bytes = CanvasDocument::default().encode().unwrap();
        bytes.extend_from_slice(b"  \n\t");
        fs::write(&path, &bytes).unwrap();
        let mut canvas = CanvasStore {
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
        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn attachments_group_cards_and_text_references_in_reading_order() {
        let root = std::env::temp_dir().join(format!(
            "happynotes-core-attached-{}",
            Uuid::new_v4().simple()
        ));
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
        let canvas = CanvasStore {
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
        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn pasted_cards_keep_pointing_at_their_files() {
        let root = std::env::temp_dir().join(format!(
            "happynotes-core-paste-{}",
            Uuid::new_v4().simple()
        ));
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
        let _ = fs::remove_dir_all(&root);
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
