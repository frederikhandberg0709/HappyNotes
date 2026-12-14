use std::{
    path::{Path, PathBuf},
    sync::{Arc, Mutex},
};

use notes_core::{
    controller::{NoteSession as CoreNoteSession, NotesController as CoreNotesController},
    editor_session::{
        active_formats_utf16, apply_format_action_utf16, apply_slash_command_utf16,
        code_block_content_at_utf16, code_block_enter_utf16, code_block_tab_utf16,
        collect_document_media_sequence, context_menu_selection_utf16, cut_paragraph_utf16,
        duplicate_paragraph_utf16, format_table_utf16, heading_tap_position,
        insert_code_block_utf16, insert_line_utf16, insert_note_link_utf16, insert_table_utf16,
        is_in_table_utf16, list_backspace_utf16, list_enter_utf16, list_line_content_start_utf16,
        list_shift_enter_utf16, list_tab_utf16, move_paragraph_utf16, note_link_destination,
        position_after_table_utf16, position_before_table_utf16, reading_selected_text_utf16,
        set_code_block_language_utf16, set_table_cell_utf16, source_table_selection_utf16,
        table_add_column_utf16, table_add_row_utf16, table_append_column_utf16,
        table_append_row_utf16, table_delete_column_utf16, table_delete_row_utf16,
        table_delete_table_utf16, table_enter_utf16, table_insert_line_break_utf16,
        table_move_column_utf16, table_tab_utf16, toggle_checkbox_at_utf16, toggle_format_utf16,
        toggle_list_utf16, toggle_task_completion_utf16, PresentationRequest, Utf16TextEdit,
    },
    workspace::{collect_document_attachments, path_to_file_url},
};

use crate::{
    dto::{GroupedAttachmentDto, SearchOptionsDto},
    editor_dto::{
        ActiveFormatsDto, ColumnSideDto, CutParagraphResultDto, DocumentMediaSequenceDto,
        EditorPresentationDto, EditorSearchResponseDto, InlineFormatDto, LineInsertPositionDto,
        ListToggleKindDto, LivePreviewTableSelectionDto, MarkdownFormattingDto, OutlineEntryDto,
        ParagraphDuplicateDirectionDto, ParagraphMoveDirectionDto, PresentationRequestDto,
        ResolvedMediaLinkDto, TableAppendResultDto, TableArrowEntryDto, TableCellPositionDto,
        ToggleHeadingResultDto, Utf16ListTabResultDto, Utf16SelectionDto, Utf16TableTabResultDto,
        Utf16TextEditDto,
    },
    error::NotesError,
};

/// Active note + live Markdown editor session handle backed by [`NotesController`].
#[derive(uniffi::Object)]
pub struct NoteSession {
    pub(crate) id: u64,
    pub(crate) controller: Arc<Mutex<CoreNotesController>>,
}

impl NoteSession {
    fn with_session<R>(
        &self,
        f: impl FnOnce(&CoreNoteSession, Option<&Path>) -> R,
    ) -> Result<R, NotesError> {
        let guard = self.controller.lock().unwrap_or_else(|e| e.into_inner());
        let workspace = guard.active_workspace();
        let session = guard
            .note_session(self.id)
            .ok_or(NotesError::SessionNotFound {
                session_id: self.id,
            })?;
        Ok(f(session, workspace))
    }

    fn with_session_mut<R>(
        &self,
        f: impl FnOnce(&mut CoreNoteSession, Option<PathBuf>) -> R,
    ) -> Result<R, NotesError> {
        let mut guard = self.controller.lock().unwrap_or_else(|e| e.into_inner());
        let workspace = guard.active_workspace().map(Path::to_path_buf);
        let session = guard
            .note_session_mut(self.id)
            .ok_or(NotesError::SessionNotFound {
                session_id: self.id,
            })?;
        Ok(f(session, workspace))
    }
}

#[uniffi::export]
impl NoteSession {
    pub fn id(&self) -> u64 {
        self.id
    }

    pub fn path(&self) -> Result<Option<String>, NotesError> {
        self.with_session(|s, _| {
            s.file
                .path()
                .map(|p| p.to_string_lossy().into_owned())
        })
    }

    pub fn file_url(&self) -> Result<Option<String>, NotesError> {
        self.with_session(|s, _| s.file.path().and_then(path_to_file_url))
    }

    pub fn source(&self) -> Result<String, NotesError> {
        self.with_session(|s, _| s.source.clone())
    }

    pub fn set_source(&self, source: String) -> Result<u64, NotesError> {
        self.with_session_mut(|s, _| {
            s.set_source(source);
            s.document_revision
        })
    }

    pub fn apply_utf16_edit(&self, edit: Utf16TextEditDto) -> Result<bool, NotesError> {
        let core_edit: Utf16TextEdit = edit.into();
        self.with_session_mut(|s, _| s.apply_utf16_edit(&core_edit))
    }

    pub fn document_revision(&self) -> Result<u64, NotesError> {
        self.with_session(|s, _| s.document_revision)
    }

    pub fn is_modified(&self) -> Result<bool, NotesError> {
        self.with_session(|s, _| s.is_modified())
    }

    pub fn disk_changed(&self) -> Result<bool, NotesError> {
        self.with_session(|s, _| s.disk_changed())
    }

    pub fn save(&self) -> Result<u64, NotesError> {
        self.with_session_mut(|s, _| {
            s.save()?;
            Ok(s.document_revision)
        })?
    }

    pub fn save_as(&self, path: String) -> Result<u64, NotesError> {
        self.with_session_mut(|s, _| {
            s.save_as(PathBuf::from(path))?;
            Ok(s.document_revision)
        })?
    }

    pub fn close_session(&self) -> bool {
        let mut guard = self.controller.lock().unwrap_or_else(|e| e.into_inner());
        guard.close_note_session(self.id)
    }

    // -------------------------------------------------------------------------
    // Presentation, outline, media & attachments
    // -------------------------------------------------------------------------

    pub fn source_formatting(&self) -> Result<MarkdownFormattingDto, NotesError> {
        self.with_session_mut(|s, workspace| {
            let note_dir = s.file.path().and_then(Path::parent).map(Path::to_path_buf);
            let formatting = s.editor.update_source_formatting(
                &s.source,
                note_dir.as_deref(),
                workspace.as_deref(),
            );
            MarkdownFormattingDto::from(formatting)
        })
    }

    pub fn live_presentation(
        &self,
        request: PresentationRequestDto,
    ) -> Result<EditorPresentationDto, NotesError> {
        self.with_session_mut(|s, workspace| {
            let note_dir = s.file.path().and_then(Path::parent).map(Path::to_path_buf);
            let presentation = s.editor.update_live_presentation(PresentationRequest {
                source: &s.source,
                selection_start: request.selection_start,
                selection_end: request.selection_end,
                reading_mode: request.reading_mode,
                table_heights: &request.table_heights,
                media_heights: &request.media_heights,
                link_color_hex: &request.link_color_hex,
                note_dir: note_dir.as_deref(),
                workspace_dir: workspace.as_deref(),
                math_size: request.math_size,
                math_ink_color: &request.math_ink_color,
                text_width: request.text_width,
                device_pixel_ratio: request.device_pixel_ratio,
            });
            presentation.into()
        })
    }

    pub fn invalidate_formatting_cache(&self) -> Result<(), NotesError> {
        self.with_session_mut(|s, _| s.editor.invalidate_formatting_cache())
    }

    pub fn reset_media_state(&self) -> Result<(), NotesError> {
        self.with_session_mut(|s, _| s.editor.reset_media_state())
    }

    pub fn document_outline(&self) -> Result<Vec<OutlineEntryDto>, NotesError> {
        self.with_session(|s, _| {
            s.editor
                .document_outline(&s.source)
                .into_iter()
                .map(Into::into)
                .collect()
        })
    }

    pub fn document_attachments(&self) -> Result<Vec<GroupedAttachmentDto>, NotesError> {
        self.with_session(|s, workspace| {
            let note_dir = s.file.path().and_then(Path::parent);
            collect_document_attachments(&s.source, note_dir, workspace)
                .into_iter()
                .map(Into::into)
                .collect()
        })
    }

    pub fn document_media(&self, start: i32) -> Result<DocumentMediaSequenceDto, NotesError> {
        self.with_session(|s, workspace| {
            let note_dir = s.file.path().and_then(Path::parent);
            let (items, index) =
                collect_document_media_sequence(&s.source, start, note_dir, workspace);
            DocumentMediaSequenceDto {
                items: items.into_iter().map(Into::into).collect(),
                index,
            }
        })
    }

    pub fn paragraph_focus_range(
        &self,
        start: i32,
        end: i32,
    ) -> Result<Option<Utf16SelectionDto>, NotesError> {
        self.with_session_mut(|s, _| {
            s.editor
                .paragraph_focus_range(&s.source, start, end)
                .map(|(start, end)| Utf16SelectionDto { start, end })
        })
    }

    pub fn link_at_position(&self, utf16_position: i32) -> Result<Option<String>, NotesError> {
        self.with_session_mut(|s, _| s.editor.link_at_position(&s.source, utf16_position))
    }

    pub fn media_link_at_position(
        &self,
        utf16_position: i32,
        allow_remote_media: bool,
    ) -> Result<Option<ResolvedMediaLinkDto>, NotesError> {
        self.with_session_mut(|s, workspace| {
            let note_dir = s.file.path().and_then(Path::parent).map(Path::to_path_buf);
            s.editor
                .media_link_at_position(
                    &s.source,
                    utf16_position,
                    note_dir.as_deref(),
                    workspace.as_deref(),
                    allow_remote_media,
                )
                .map(Into::into)
        })
    }

    // -------------------------------------------------------------------------
    // Heading collapse
    // -------------------------------------------------------------------------

    pub fn toggle_heading_collapse(
        &self,
        heading_index: i32,
        selection_start: i32,
        selection_end: i32,
    ) -> Result<Option<ToggleHeadingResultDto>, NotesError> {
        self.with_session_mut(|s, _| {
            s.editor
                .toggle_heading_collapse(&s.source, heading_index, selection_start, selection_end)
                .map(Into::into)
        })
    }

    pub fn collapsed_arrow_target(
        &self,
        position: i32,
        direction: String,
    ) -> Result<i32, NotesError> {
        self.with_session(|s, _| s.editor.collapsed_arrow_target(&s.source, position, &direction))
    }

    pub fn repair_collapsed_caret(
        &self,
        position: i32,
        previous_position: i32,
    ) -> Result<i32, NotesError> {
        self.with_session(|s, _| {
            s.editor
                .repair_collapsed_caret(&s.source, position, previous_position)
        })
    }

    pub fn reconcile_collapsed_state(&self) -> Result<bool, NotesError> {
        self.with_session_mut(|s, _| s.editor.reconcile_collapsed_state(&s.source))
    }

    pub fn expand_headings_for_range(&self, start: i32, end: i32) -> Result<bool, NotesError> {
        self.with_session_mut(|s, _| s.editor.expand_headings_for_range(&s.source, start, end))
    }

    // -------------------------------------------------------------------------
    // In-document search & replace
    // -------------------------------------------------------------------------

    #[allow(clippy::too_many_arguments)]
    pub fn update_search(
        &self,
        query: String,
        options: SearchOptionsDto,
        reading_mode: bool,
        anchor_pos: i32,
        preserve_active: bool,
        auto_expand: bool,
        match_bg_css: String,
        active_bg_css: String,
        active_fg_css: String,
    ) -> Result<EditorSearchResponseDto, NotesError> {
        self.with_session_mut(|s, _| {
            s.editor
                .update_search(
                    &s.source,
                    &query,
                    options.into(),
                    reading_mode,
                    anchor_pos,
                    preserve_active,
                    auto_expand,
                    match_bg_css,
                    active_bg_css,
                    active_fg_css,
                )
                .into()
        })
    }

    pub fn navigate_search(
        &self,
        delta: i32,
        match_bg_css: String,
        active_bg_css: String,
        active_fg_css: String,
    ) -> Result<EditorSearchResponseDto, NotesError> {
        self.with_session_mut(|s, _| {
            s.editor
                .navigate_search(&s.source, delta, match_bg_css, active_bg_css, active_fg_css)
                .into()
        })
    }

    pub fn clear_search(&self) -> Result<bool, NotesError> {
        self.with_session_mut(|s, _| s.editor.clear_search())
    }

    pub fn replace_active_match(
        &self,
        replacement: String,
        match_bg_css: String,
        active_bg_css: String,
        active_fg_css: String,
    ) -> Result<Option<EditorSearchResponseDto>, NotesError> {
        self.with_session_mut(|s, _| {
            let (edit, next_anchor_byte) =
                s.editor.compute_replace_active_match(&s.source, &replacement)?;
            if !s.apply_utf16_edit(&edit) {
                return None;
            }
            Some(
                s.editor
                    .finish_replace_active_match(
                        &s.source,
                        next_anchor_byte,
                        match_bg_css,
                        active_bg_css,
                        active_fg_css,
                    )
                    .into(),
            )
        })
    }

    pub fn replace_all_matches(
        &self,
        replacement: String,
        match_bg_css: String,
        active_bg_css: String,
        active_fg_css: String,
    ) -> Result<Option<EditorSearchResponseDto>, NotesError> {
        self.with_session_mut(|s, _| {
            let (edit, replaced_count) =
                s.editor.compute_replace_all_matches(&s.source, &replacement)?;
            if !s.apply_utf16_edit(&edit) {
                return None;
            }
            Some(
                s.editor
                    .finish_replace_all_matches(
                        &s.source,
                        replaced_count,
                        match_bg_css,
                        active_bg_css,
                        active_fg_css,
                    )
                    .into(),
            )
        })
    }

    // -------------------------------------------------------------------------
    // UTF-16 edit & navigation commands
    // -------------------------------------------------------------------------

    pub fn active_formats(
        &self,
        start: i32,
        end: i32,
    ) -> Result<Option<ActiveFormatsDto>, NotesError> {
        self.with_session(|s, _| active_formats_utf16(&s.source, start, end).map(Into::into))
    }

    pub fn apply_format_action(
        &self,
        start: i32,
        end: i32,
        action: String,
    ) -> Result<Option<Utf16TextEditDto>, NotesError> {
        self.with_session(|s, _| {
            apply_format_action_utf16(&s.source, start, end, &action).map(Into::into)
        })
    }

    pub fn toggle_inline_format(
        &self,
        start: i32,
        end: i32,
        format: InlineFormatDto,
    ) -> Result<Option<Utf16TextEditDto>, NotesError> {
        self.with_session(|s, _| {
            toggle_format_utf16(&s.source, start, end, format.into()).map(Into::into)
        })
    }

    pub fn toggle_list(
        &self,
        start: i32,
        end: i32,
        kind: ListToggleKindDto,
    ) -> Result<Option<Utf16TextEditDto>, NotesError> {
        self.with_session(|s, _| {
            toggle_list_utf16(&s.source, start, end, kind.into()).map(Into::into)
        })
    }

    pub fn toggle_task_completion(
        &self,
        start: i32,
        end: i32,
    ) -> Result<Option<Utf16TextEditDto>, NotesError> {
        self.with_session(|s, _| {
            toggle_task_completion_utf16(&s.source, start, end).map(Into::into)
        })
    }

    pub fn toggle_checkbox_at(
        &self,
        line_start: i32,
        selection_start: i32,
        selection_end: i32,
    ) -> Result<Option<Utf16TextEditDto>, NotesError> {
        self.with_session(|s, _| {
            toggle_checkbox_at_utf16(&s.source, line_start, selection_start, selection_end)
                .map(Into::into)
        })
    }

    pub fn list_enter(
        &self,
        start: i32,
        end: i32,
    ) -> Result<Option<Utf16TextEditDto>, NotesError> {
        self.with_session(|s, _| list_enter_utf16(&s.source, start, end).map(Into::into))
    }

    pub fn list_shift_enter(
        &self,
        start: i32,
        end: i32,
    ) -> Result<Option<Utf16TextEditDto>, NotesError> {
        self.with_session(|s, _| list_shift_enter_utf16(&s.source, start, end).map(Into::into))
    }

    pub fn list_backspace(&self, position: i32) -> Result<Option<Utf16TextEditDto>, NotesError> {
        self.with_session(|s, _| list_backspace_utf16(&s.source, position).map(Into::into))
    }

    pub fn list_tab(
        &self,
        start: i32,
        end: i32,
        backwards: bool,
    ) -> Result<Utf16ListTabResultDto, NotesError> {
        self.with_session(|s, _| list_tab_utf16(&s.source, start, end, backwards).into())
    }

    pub fn list_line_content_start(&self, position: i32) -> Result<i32, NotesError> {
        self.with_session(|s, _| list_line_content_start_utf16(&s.source, position))
    }

    pub fn insert_line(
        &self,
        start: i32,
        end: i32,
        position: LineInsertPositionDto,
    ) -> Result<Option<Utf16TextEditDto>, NotesError> {
        self.with_session(|s, _| {
            insert_line_utf16(&s.source, start, end, position.into()).map(Into::into)
        })
    }

    pub fn move_paragraph(
        &self,
        start: i32,
        end: i32,
        direction: ParagraphMoveDirectionDto,
    ) -> Result<Option<Utf16TextEditDto>, NotesError> {
        self.with_session(|s, _| {
            move_paragraph_utf16(&s.source, start, end, direction.into()).map(Into::into)
        })
    }

    pub fn duplicate_paragraph(
        &self,
        start: i32,
        end: i32,
        direction: ParagraphDuplicateDirectionDto,
    ) -> Result<Option<Utf16TextEditDto>, NotesError> {
        self.with_session(|s, _| {
            duplicate_paragraph_utf16(&s.source, start, end, direction.into()).map(Into::into)
        })
    }

    pub fn cut_paragraph(
        &self,
        position: i32,
    ) -> Result<Option<CutParagraphResultDto>, NotesError> {
        self.with_session(|s, _| {
            cut_paragraph_utf16(&s.source, position).map(|(edit, clipboard)| {
                CutParagraphResultDto {
                    edit: edit.into(),
                    clipboard,
                }
            })
        })
    }

    #[allow(clippy::too_many_arguments)]
    pub fn context_menu_selection(
        &self,
        selection_start: i32,
        selection_end: i32,
        formatted_start: i32,
        formatted_end: i32,
        source_mode: bool,
        on_text: bool,
        hit_position: i32,
    ) -> Result<Option<Utf16SelectionDto>, NotesError> {
        self.with_session(|s, _| {
            context_menu_selection_utf16(
                &s.source,
                selection_start,
                selection_end,
                formatted_start,
                formatted_end,
                source_mode,
                on_text,
                hit_position,
            )
            .map(|(start, end)| Utf16SelectionDto { start, end })
        })
    }

    pub fn heading_tap_position(
        &self,
        position: i32,
        previous_start: i32,
        previous_end: i32,
    ) -> Result<i32, NotesError> {
        self.with_session(|s, _| {
            heading_tap_position(&s.source, position, previous_start..previous_end)
        })
    }

    pub fn is_in_table(&self, start: i32, end: i32) -> Result<bool, NotesError> {
        self.with_session(|s, _| is_in_table_utf16(&s.source, start, end))
    }

    pub fn insert_table(
        &self,
        start: i32,
        end: i32,
        columns: i32,
        rows: i32,
    ) -> Result<Option<Utf16TextEditDto>, NotesError> {
        self.with_session(|s, _| {
            insert_table_utf16(&s.source, start, end, columns, rows).map(Into::into)
        })
    }

    pub fn set_table_cell(
        &self,
        table_start: i32,
        row: i32,
        col: i32,
        text: String,
    ) -> Result<Option<Utf16TextEditDto>, NotesError> {
        self.with_session(|s, _| {
            set_table_cell_utf16(&s.source, table_start, row, col, &text).map(Into::into)
        })
    }

    pub fn table_append_column(
        &self,
        table_start: i32,
    ) -> Result<Option<TableAppendResultDto>, NotesError> {
        self.with_session(|s, _| {
            table_append_column_utf16(&s.source, table_start).map(|(edit, index)| {
                TableAppendResultDto {
                    edit: edit.into(),
                    index,
                }
            })
        })
    }

    pub fn table_append_row(
        &self,
        table_start: i32,
    ) -> Result<Option<TableAppendResultDto>, NotesError> {
        self.with_session(|s, _| {
            table_append_row_utf16(&s.source, table_start).map(|(edit, index)| {
                TableAppendResultDto {
                    edit: edit.into(),
                    index,
                }
            })
        })
    }

    pub fn table_move_column(
        &self,
        table_start: i32,
        from_col: i32,
        to_col: i32,
    ) -> Result<Option<Utf16TextEditDto>, NotesError> {
        self.with_session(|s, _| {
            table_move_column_utf16(&s.source, table_start, from_col, to_col).map(Into::into)
        })
    }

    pub fn table_arrow_entry(
        &self,
        position: i32,
        direction: String,
    ) -> Result<Option<TableArrowEntryDto>, NotesError> {
        self.with_session(|s, _| {
            s.editor
                .table_arrow_entry(&s.source, position, &direction)
                .map(Into::into)
        })
    }

    pub fn cell_at_position(
        &self,
        position: i32,
    ) -> Result<Option<TableCellPositionDto>, NotesError> {
        self.with_session(|s, _| s.editor.cell_at_position(&s.source, position).map(Into::into))
    }

    pub fn source_table_selection(
        &self,
        table_start: i32,
        row: i32,
        col: i32,
        start: i32,
        end: i32,
    ) -> Result<Option<Utf16SelectionDto>, NotesError> {
        self.with_session(|s, _| {
            source_table_selection_utf16(&s.source, table_start, row, col, start, end)
                .map(|(start, end)| Utf16SelectionDto { start, end })
        })
    }

    pub fn prepare_live_preview(
        &self,
        start: i32,
        end: i32,
    ) -> Result<Option<LivePreviewTableSelectionDto>, NotesError> {
        self.with_session_mut(|s, _| {
            s.editor
                .prepare_live_preview(&s.source, start, end)
                .map(Into::into)
        })
    }

    pub fn position_before_table(&self, table_start: i32) -> Result<i32, NotesError> {
        self.with_session(|s, _| position_before_table_utf16(&s.source, table_start))
    }

    pub fn position_after_table(&self, table_end: i32) -> Result<i32, NotesError> {
        self.with_session(|s, _| position_after_table_utf16(&s.source, table_end))
    }

    pub fn table_tab(
        &self,
        start: i32,
        end: i32,
        backwards: bool,
    ) -> Result<Option<Utf16TableTabResultDto>, NotesError> {
        self.with_session(|s, _| table_tab_utf16(&s.source, start, end, backwards).map(Into::into))
    }

    pub fn table_enter(
        &self,
        start: i32,
        end: i32,
    ) -> Result<Option<Utf16TextEditDto>, NotesError> {
        self.with_session(|s, _| table_enter_utf16(&s.source, start, end).map(Into::into))
    }

    pub fn table_insert_line_break(
        &self,
        start: i32,
        end: i32,
    ) -> Result<Option<Utf16TextEditDto>, NotesError> {
        self.with_session(|s, _| {
            table_insert_line_break_utf16(&s.source, start, end).map(Into::into)
        })
    }

    pub fn table_add_row(
        &self,
        start: i32,
        end: i32,
        position: LineInsertPositionDto,
    ) -> Result<Option<Utf16TextEditDto>, NotesError> {
        self.with_session(|s, _| {
            table_add_row_utf16(&s.source, start, end, position.into()).map(Into::into)
        })
    }

    pub fn table_delete_row(
        &self,
        start: i32,
        end: i32,
    ) -> Result<Option<Utf16TextEditDto>, NotesError> {
        self.with_session(|s, _| table_delete_row_utf16(&s.source, start, end).map(Into::into))
    }

    pub fn table_delete_table(
        &self,
        start: i32,
        end: i32,
    ) -> Result<Option<Utf16TextEditDto>, NotesError> {
        self.with_session(|s, _| table_delete_table_utf16(&s.source, start, end).map(Into::into))
    }

    pub fn table_add_column(
        &self,
        start: i32,
        end: i32,
        side: ColumnSideDto,
    ) -> Result<Option<Utf16TextEditDto>, NotesError> {
        self.with_session(|s, _| {
            table_add_column_utf16(&s.source, start, end, side.into()).map(Into::into)
        })
    }

    pub fn table_delete_column(
        &self,
        start: i32,
        end: i32,
    ) -> Result<Option<Utf16TextEditDto>, NotesError> {
        self.with_session(|s, _| table_delete_column_utf16(&s.source, start, end).map(Into::into))
    }

    pub fn format_table(
        &self,
        start: i32,
        end: i32,
    ) -> Result<Option<Utf16TextEditDto>, NotesError> {
        self.with_session(|s, _| format_table_utf16(&s.source, start, end).map(Into::into))
    }

    pub fn insert_code_block(
        &self,
        start: i32,
        end: i32,
    ) -> Result<Option<Utf16TextEditDto>, NotesError> {
        self.with_session(|s, _| insert_code_block_utf16(&s.source, start, end).map(Into::into))
    }

    pub fn set_code_block_language(
        &self,
        block_start: i32,
        language: String,
        selection_start: i32,
        selection_end: i32,
    ) -> Result<Option<Utf16TextEditDto>, NotesError> {
        self.with_session(|s, _| {
            set_code_block_language_utf16(
                &s.source,
                block_start,
                &language,
                selection_start,
                selection_end,
            )
            .map(Into::into)
        })
    }

    pub fn code_block_enter(
        &self,
        start: i32,
        end: i32,
    ) -> Result<Option<Utf16TextEditDto>, NotesError> {
        self.with_session(|s, _| code_block_enter_utf16(&s.source, start, end).map(Into::into))
    }

    pub fn code_block_tab(
        &self,
        start: i32,
        end: i32,
        backwards: bool,
    ) -> Result<Option<Utf16TextEditDto>, NotesError> {
        self.with_session(|s, _| {
            code_block_tab_utf16(&s.source, start, end, backwards).map(Into::into)
        })
    }

    pub fn code_block_content_at(&self, block_start: i32) -> Result<Option<String>, NotesError> {
        self.with_session(|s, _| code_block_content_at_utf16(&s.source, block_start))
    }

    pub fn apply_slash_command(
        &self,
        start: i32,
        end: i32,
        command: String,
    ) -> Result<Option<Utf16TextEditDto>, NotesError> {
        self.with_session(|s, _| {
            apply_slash_command_utf16(&s.source, start, end, &command).map(Into::into)
        })
    }

    pub fn insert_note_link(
        &self,
        start: i32,
        end: i32,
        target_path: String,
        label: String,
    ) -> Result<Option<Utf16TextEditDto>, NotesError> {
        self.with_session(|s, _| {
            let note_dir = s.file.path().and_then(Path::parent);
            let destination = note_link_destination(note_dir, Path::new(&target_path))?;
            insert_note_link_utf16(&s.source, start, end, &label, &destination).map(Into::into)
        })
    }

    pub fn reading_selected_text(&self, start: i32, end: i32) -> Result<String, NotesError> {
        self.with_session(|s, _| reading_selected_text_utf16(&s.source, start, end))
    }
}
