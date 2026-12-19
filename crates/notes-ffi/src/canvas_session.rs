use std::{
    collections::HashSet,
    path::{Path, PathBuf},
    sync::{Arc, Mutex},
};

use notes_core::{
    canvas_guides::GuideRect,
    canvas_store::web_preview_reference,
    controller::{CanvasSession as CoreCanvasSession, NotesController as CoreNotesController},
};
use serde_json::{json, Map, Value};
use uuid::Uuid;

use crate::{
    canvas_dto::{
        CanvasCardDto, CanvasCopyPayloadDto, CanvasGeometryDto, CanvasGuideResultDto,
        CanvasPasteResultDto, CanvasPositionDto, CanvasRelinkResultDto, CanvasRenameCardResultDto,
        CanvasSizeDto, CanvasStateDto, GuideRectDto, NewCanvasCardDto, SpacingGuideDto,
    },
    dto::GroupedAttachmentDto,
    error::{parse_uuid, NotesError},
};

/// Active infinite canvas session handle backed by [`NotesController`].
#[derive(uniffi::Object)]
pub struct CanvasSession {
    pub(crate) id: u64,
    pub(crate) controller: Arc<Mutex<CoreNotesController>>,
}

impl CanvasSession {
    fn with_session<R>(
        &self,
        f: impl FnOnce(&CoreCanvasSession, Option<&Path>) -> R,
    ) -> Result<R, NotesError> {
        let guard = self.controller.lock().unwrap_or_else(|e| e.into_inner());
        let workspace = guard.active_workspace();
        let session = guard
            .canvas_session(self.id)
            .ok_or(NotesError::SessionNotFound {
                session_id: self.id,
            })?;
        Ok(f(session, workspace))
    }

    fn with_session_mut<R>(
        &self,
        f: impl FnOnce(&mut CoreCanvasSession) -> R,
    ) -> Result<R, NotesError> {
        let mut guard = self.controller.lock().unwrap_or_else(|e| e.into_inner());
        let session = guard
            .canvas_session_mut(self.id)
            .ok_or(NotesError::SessionNotFound {
                session_id: self.id,
            })?;
        Ok(f(session))
    }
}

fn parse_uuid_set(ids: &[String]) -> Result<HashSet<Uuid>, NotesError> {
    ids.iter().map(|raw| parse_uuid(raw)).collect()
}

#[uniffi::export]
impl CanvasSession {
    pub fn id(&self) -> u64 {
        self.id
    }

    pub fn state(&self) -> Result<CanvasStateDto, NotesError> {
        self.with_session(|session, _| {
            let cards = session
                .store
                .document
                .cards()
                .iter()
                .map(|card| CanvasCardDto::from_card(card, &session.store))
                .collect();
            CanvasStateDto {
                session_id: session.id,
                path: session
                    .store
                    .disk
                    .as_ref()
                    .map(|d| d.path.to_string_lossy().into_owned()),
                reference_root: session
                    .store
                    .disk
                    .as_ref()
                    .map(|d| d.reference_root.to_string_lossy().into_owned()),
                revision: session.canvas_revision,
                is_modified: session.store.is_modified(),
                disk_changed: session.store.disk_changed(),
                can_undo: session.store.document.can_undo(),
                can_redo: session.store.document.can_redo(),
                cards,
            }
        })
    }

    pub fn revision(&self) -> Result<u64, NotesError> {
        self.with_session(|s, _| s.canvas_revision)
    }

    pub fn is_modified(&self) -> Result<bool, NotesError> {
        self.with_session(|s, _| s.store.is_modified())
    }

    pub fn disk_changed(&self) -> Result<bool, NotesError> {
        self.with_session(|s, _| s.store.disk_changed())
    }

    pub fn can_undo(&self) -> Result<bool, NotesError> {
        self.with_session(|s, _| s.store.document.can_undo())
    }

    pub fn can_redo(&self) -> Result<bool, NotesError> {
        self.with_session(|s, _| s.store.document.can_redo())
    }

    pub fn save(&self) -> Result<u64, NotesError> {
        self.with_session_mut(|s| {
            s.save()?;
            Ok(s.canvas_revision)
        })?
    }

    pub fn save_as(&self, path: String) -> Result<u64, NotesError> {
        let mut guard = self.controller.lock().unwrap_or_else(|e| e.into_inner());
        guard.save_canvas_session_as(self.id, PathBuf::from(path))?;
        let rev = guard
            .canvas_session(self.id)
            .ok_or(NotesError::SessionNotFound {
                session_id: self.id,
            })?
            .canvas_revision;
        Ok(rev)
    }

    pub fn close_session(&self) -> bool {
        let mut guard = self.controller.lock().unwrap_or_else(|e| e.into_inner());
        guard.close_canvas_session(self.id)
    }

    // -------------------------------------------------------------------------
    // Card CRUD, folders, layering & undo/redo
    // -------------------------------------------------------------------------

    pub fn insert_card(
        &self,
        card: NewCanvasCardDto,
        position: CanvasPositionDto,
        scale: f64,
    ) -> Result<String, NotesError> {
        self.with_session_mut(|s| {
            let (kind, value, file_path) = match &card {
                NewCanvasCardDto::Text { text } => ("text", text.as_str(), None),
                NewCanvasCardDto::Link { url } => ("link", url.as_str(), None),
                NewCanvasCardDto::Web { url } => ("web", url.as_str(), None),
                NewCanvasCardDto::Folder => ("folder", "", None),
                NewCanvasCardDto::File { path } => ("file", "", Some(Path::new(path.as_str()))),
            };
            let id = s
                .store
                .insert_card(kind, value, file_path, position.into(), scale)?;
            s.bump_revision();
            Ok(id.to_string())
        })?
    }

    pub fn set_geometry(
        &self,
        card_id: String,
        position: CanvasPositionDto,
        size: CanvasSizeDto,
    ) -> Result<bool, NotesError> {
        let uuid = parse_uuid(&card_id)?;
        self.with_session_mut(|s| {
            let changed = s
                .store
                .document
                .set_geometry(uuid, position.into(), size.into());
            if changed {
                s.bump_revision();
            }
            changed
        })
    }

    /// Sets the geometry of several cards as one undo step (resizing a selection together).
    /// Nothing changes unless every card can take its new geometry.
    pub fn set_geometries(&self, changes: Vec<CanvasGeometryDto>) -> Result<bool, NotesError> {
        let changes = changes
            .into_iter()
            .map(|change| {
                Ok((
                    parse_uuid(&change.card_id)?,
                    change.position.into(),
                    change.size.into(),
                ))
            })
            .collect::<Result<Vec<_>, NotesError>>()?;
        self.with_session_mut(|s| {
            let changed = s.store.document.set_geometries(&changes);
            if changed {
                s.bump_revision();
            }
            changed
        })
    }

    pub fn move_cards(
        &self,
        card_ids: Vec<String>,
        delta: CanvasPositionDto,
    ) -> Result<bool, NotesError> {
        let ids = parse_uuid_set(&card_ids)?;
        self.with_session_mut(|s| {
            let changed = s.store.document.move_cards(&ids, delta.into());
            if changed {
                s.bump_revision();
            }
            changed
        })
    }

    pub fn remove_cards(&self, card_ids: Vec<String>) -> Result<bool, NotesError> {
        let ids = parse_uuid_set(&card_ids)?;
        self.with_session_mut(|s| {
            let changed = s.store.document.remove_cards(&ids);
            if changed {
                s.bump_revision();
            }
            changed
        })
    }

    pub fn duplicate_card(&self, card_id: String) -> Result<Option<String>, NotesError> {
        let uuid = parse_uuid(&card_id)?;
        self.with_session_mut(|s| {
            let duplicated = s.store.document.duplicate(uuid);
            if duplicated.is_some() {
                s.bump_revision();
            }
            duplicated.map(|id| id.to_string())
        })
    }

    pub fn update_text_card(
        &self,
        card_id: String,
        markdown: Option<String>,
        font_size_points: Option<f64>,
        background_color: Option<String>,
        border_color: Option<String>,
    ) -> Result<bool, NotesError> {
        let uuid = parse_uuid(&card_id)?;
        let mut changes = Map::new();
        if let Some(md) = markdown {
            changes.insert("markdown".into(), Value::String(md));
        }
        if let Some(size) = font_size_points {
            changes.insert("fontSizePoints".into(), json!(size));
        }
        if let Some(bg) = background_color {
            changes.insert("backgroundColor".into(), Value::String(bg));
        }
        if let Some(border) = border_color {
            changes.insert("borderColor".into(), Value::String(border));
        }
        self.with_session_mut(|s| {
            let changed = s.store.document.update_text_card(uuid, changes);
            if changed {
                s.bump_revision();
            }
            changed
        })
    }

    pub fn update_web_card(
        &self,
        card_id: String,
        url: Option<String>,
        scroll_offset: Option<CanvasPositionDto>,
        magnification: Option<f64>,
    ) -> Result<bool, NotesError> {
        let uuid = parse_uuid(&card_id)?;
        let mut changes = Map::new();
        if let Some(url) = url {
            changes.insert("url".into(), Value::String(url));
        }
        if let Some(offset) = scroll_offset {
            changes.insert(
                "scrollOffset".into(),
                json!({ "x": offset.x, "y": offset.y }),
            );
        }
        if let Some(mag) = magnification {
            changes.insert("magnification".into(), json!(mag));
        }
        self.with_session_mut(|s| {
            let changed = s.store.update_web_card(uuid, changes);
            if changed {
                s.bump_revision();
            }
            changed
        })
    }

    pub fn update_markdown_card(
        &self,
        card_id: String,
        font_size_points: Option<f64>,
    ) -> Result<bool, NotesError> {
        let uuid = parse_uuid(&card_id)?;
        let mut changes = Map::new();
        match font_size_points {
            Some(size) => {
                changes.insert("fontSizePoints".into(), json!(size));
            }
            None => {
                changes.insert("fontSizePoints".into(), Value::Null);
            }
        }
        self.with_session_mut(|s| {
            let changed = s.store.document.update_markdown_card(uuid, changes);
            if changed {
                s.bump_revision();
            }
            changed
        })
    }

    pub fn rename_card(
        &self,
        card_id: String,
        new_name: String,
    ) -> Result<CanvasRenameCardResultDto, NotesError> {
        let uuid = parse_uuid(&card_id)?;
        let mut guard = self.controller.lock().unwrap_or_else(|e| e.into_inner());
        let outcome = guard.rename_canvas_card(self.id, uuid, &new_name)?;
        Ok(outcome.into())
    }

    pub fn rename_folder(&self, folder_id: String, title: String) -> Result<bool, NotesError> {
        let uuid = parse_uuid(&folder_id)?;
        self.with_session_mut(|s| {
            let changed = s.store.document.rename_folder(uuid, &title);
            if changed {
                s.bump_revision();
            }
            changed
        })
    }

    pub fn relink_card(
        &self,
        card_id: String,
        file_path: String,
    ) -> Result<CanvasRelinkResultDto, NotesError> {
        let uuid = parse_uuid(&card_id)?;
        let mut guard = self.controller.lock().unwrap_or_else(|e| e.into_inner());
        let outcome = guard.relink_canvas_card(self.id, uuid, Path::new(&file_path))?;
        Ok(outcome.into())
    }

    pub fn group_cards(
        &self,
        card_ids: Vec<String>,
        minimum_width: f64,
    ) -> Result<Option<String>, NotesError> {
        let ids = parse_uuid_set(&card_ids)?;
        self.with_session_mut(|s| {
            let folder_id = s.store.document.group(&ids, minimum_width);
            if folder_id.is_some() {
                s.bump_revision();
            }
            folder_id.map(|id| id.to_string())
        })
    }

    pub fn add_to_folder(
        &self,
        folder_id: String,
        card_ids: Vec<String>,
    ) -> Result<bool, NotesError> {
        let folder = parse_uuid(&folder_id)?;
        let ids = parse_uuid_set(&card_ids)?;
        self.with_session_mut(|s| {
            let changed = s.store.document.add_to_folder(folder, &ids);
            if changed {
                s.bump_revision();
            }
            changed
        })
    }

    pub fn take_out_of_folder(
        &self,
        card_id: String,
        position: CanvasPositionDto,
    ) -> Result<bool, NotesError> {
        let uuid = parse_uuid(&card_id)?;
        self.with_session_mut(|s| {
            let changed = s.store.document.take_out_of_folder(uuid, position.into());
            if changed {
                s.bump_revision();
            }
            changed
        })
    }

    pub fn ungroup_cards(&self, card_ids: Vec<String>) -> Result<Vec<String>, NotesError> {
        let ids = parse_uuid_set(&card_ids)?;
        self.with_session_mut(|s| {
            let released = s.store.document.ungroup(&ids);
            if !released.is_empty() {
                s.bump_revision();
            }
            released.into_iter().map(|id| id.to_string()).collect()
        })
    }

    pub fn reorder_card(&self, card_id: String, to_front: bool) -> Result<bool, NotesError> {
        let uuid = parse_uuid(&card_id)?;
        self.with_session_mut(|s| {
            let changed = s.store.document.reorder(uuid, to_front);
            if changed {
                s.bump_revision();
            }
            changed
        })
    }

    pub fn reorder_card_step(&self, card_id: String, forward: bool) -> Result<bool, NotesError> {
        let uuid = parse_uuid(&card_id)?;
        self.with_session_mut(|s| {
            let changed = s.store.document.reorder_step(uuid, forward);
            if changed {
                s.bump_revision();
            }
            changed
        })
    }

    pub fn undo(&self) -> Result<bool, NotesError> {
        self.with_session_mut(|s| {
            let changed = s.store.document.undo();
            if changed {
                s.bump_revision();
            }
            changed
        })
    }

    pub fn redo(&self) -> Result<bool, NotesError> {
        self.with_session_mut(|s| {
            let changed = s.store.document.redo();
            if changed {
                s.bump_revision();
            }
            changed
        })
    }

    // -------------------------------------------------------------------------
    // Clipboard, attachments & references
    // -------------------------------------------------------------------------

    pub fn build_copy_payload(
        &self,
        card_ids: Vec<String>,
    ) -> Result<Option<CanvasCopyPayloadDto>, NotesError> {
        let ids = parse_uuid_set(&card_ids)?;
        self.with_session(|s, _| s.build_copy_payload(&ids).map(Into::into))
    }

    pub fn paste_cards(
        &self,
        serialized: String,
        position: CanvasPositionDto,
    ) -> Result<Option<CanvasPasteResultDto>, NotesError> {
        let mut guard = self.controller.lock().unwrap_or_else(|e| e.into_inner());
        let outcome = guard.paste_canvas_cards(self.id, &serialized, position.into())?;
        Ok(outcome.map(Into::into))
    }

    pub fn collect_attachments(&self) -> Result<Vec<GroupedAttachmentDto>, NotesError> {
        self.with_session(|s, workspace| {
            s.store
                .collect_attachments(workspace)
                .into_iter()
                .map(Into::into)
                .collect()
        })
    }

    pub fn note_excerpt(&self, reference: String) -> Result<Option<String>, NotesError> {
        self.with_session(|s, _| s.store.note_excerpt(&reference))
    }

    pub fn resolve_reference(&self, reference: String) -> Result<Option<String>, NotesError> {
        self.with_session(|s, _| {
            s.store
                .resolve_reference(&reference)
                .map(|p| p.to_string_lossy().into_owned())
        })
    }

    /// Saves a pre-encoded PNG snapshot for a web card inside
    /// `<reference_root>/.happynotes/web-previews/<card_id>.png`.
    pub fn save_web_preview_bytes(
        &self,
        card_id: String,
        png_bytes: Vec<u8>,
    ) -> Result<Option<String>, NotesError> {
        let uuid = parse_uuid(&card_id)?;
        self.with_session(|s, _| {
            s.store
                .save_web_preview_bytes(uuid, &png_bytes)
                .map(|p| p.to_string_lossy().into_owned())
        })
    }

    /// Resolves the cached PNG snapshot path for a web card if one exists.
    pub fn web_preview_path(&self, card_id: String) -> Result<Option<String>, NotesError> {
        let uuid = parse_uuid(&card_id)?;
        let reference = web_preview_reference(uuid);
        self.with_session(|s, _| {
            s.store
                .resolve_reference(&reference)
                .filter(|p| p.is_file())
                .map(|p| p.to_string_lossy().into_owned())
        })
    }

    // -------------------------------------------------------------------------
    // Snapping & alignment guide session
    // -------------------------------------------------------------------------

    pub fn begin_guide_session(&self, references: Vec<GuideRectDto>) -> Result<(), NotesError> {
        let rects: Vec<GuideRect> = references.into_iter().map(Into::into).collect();
        self.with_session_mut(|s| s.store.begin_guide_session(rects))
    }

    pub fn set_guide_viewport(&self, rect: GuideRectDto) -> Result<(), NotesError> {
        self.with_session_mut(|s| s.store.set_guide_viewport(rect.into()))
    }

    pub fn end_guide_session(&self) -> Result<(), NotesError> {
        self.with_session_mut(|s| s.store.end_guide_session())
    }

    pub fn snap_move(
        &self,
        rect: GuideRectDto,
        threshold: f64,
    ) -> Result<CanvasGuideResultDto, NotesError> {
        let guide_rect: GuideRect = rect.into();
        self.with_session(|s, _| {
            let res = s.store.snap_move(guide_rect, threshold);
            CanvasGuideResultDto::from_move(guide_rect, res)
        })
    }

    pub fn snap_free_resize(
        &self,
        rect: GuideRectDto,
        edge_x: i32,
        edge_y: i32,
        min_width: f64,
        min_height: f64,
        threshold: f64,
    ) -> Result<CanvasGuideResultDto, NotesError> {
        self.with_session(|s, _| {
            let res = s.store.snap_free_resize(
                rect.into(),
                edge_x,
                edge_y,
                min_width,
                min_height,
                threshold,
            );
            CanvasGuideResultDto::from_resize(res)
        })
    }

    #[allow(clippy::too_many_arguments)]
    pub fn snap_uniform_resize(
        &self,
        rect: GuideRectDto,
        raw_scale: f64,
        min_scale: f64,
        edge_x: i32,
        edge_y: i32,
        from_center: bool,
        threshold: f64,
    ) -> Result<CanvasGuideResultDto, NotesError> {
        self.with_session(|s, _| {
            let res = s.store.snap_uniform_resize(
                rect.into(),
                raw_scale,
                min_scale,
                edge_x,
                edge_y,
                from_center,
                threshold,
            );
            CanvasGuideResultDto::from_resize(res)
        })
    }

    pub fn measure_distances(
        &self,
        source: GuideRectDto,
        target: GuideRectDto,
    ) -> Result<Vec<SpacingGuideDto>, NotesError> {
        self.with_session(|s, _| {
            s.store
                .measure_distances(source.into(), target.into())
                .spacing_guides
                .into_iter()
                .map(Into::into)
                .collect()
        })
    }
}
