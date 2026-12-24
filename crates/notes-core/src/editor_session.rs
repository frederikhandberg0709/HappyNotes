//! Toolkit-independent editor session state, UTF-8 ↔ UTF-16 boundary conversion,
//! edit command dispatch, link/media resolution, search/collapse tracking, and
//! presentation snapshot generation.
//!
//! Shared across Desktop (Qt/QML), iOS (UIKit `UITextView`), and Android
//! (Jetpack Compose `BasicTextField`). All positions in presentation DTOs and
//! `*_utf16` helpers are measured in UTF-16 code units.

use std::{
    collections::{HashMap, HashSet},
    ops::Range,
    path::{Path, PathBuf},
};

use crate::{
    active_formats, apply_slash_command, code_block_enter, code_block_tab, collapsed_arrow_target,
    collapsed_body_ranges, context_menu_selection, cut_paragraph, delete_table,
    document_attachments, document_outline, document_spans, duplicate_paragraph, find_matches,
    find_reading_matches, format_table,
    heading_collapse::{
        load_collapsed_headings, normalize_note_key, relocate_collapsed_headings,
        save_collapsed_headings,
    },
    heading_sections, highlight_code, highlight_math, insert_block, insert_code_block,
    insert_new_line, insert_note_link, insert_table, is_offset_hidden_by_collapse,
    is_range_hidden_by_collapse, list_backspace, list_enter, list_line_content_start,
    list_shift_enter, list_tab,
    math::{MathRenderCache, RenderedMathOverlay},
    move_paragraph, position_after_table, position_before_table, range_is_active,
    reading::source_line_range,
    reading_selected_text,
    reading_spans, reconcile_collapsed_on_edit, render_cell_html_with_search,
    render_cell_plain_text, repair_collapsed_caret, replace_all_matches, replace_match,
    set_block_type, set_code_block_language, source_context_menu_selection,
    storage::{file_freshness_key, StoragePaths},
    table_add_column, table_add_row, table_append_column, table_append_row, table_arrow_entry,
    table_delete_column, table_delete_row, table_enter, table_insert_line_break, table_move_column,
    table_set_cell, table_tab, toggle_checkbox_at_line, toggle_inline_format, toggle_link,
    toggle_list, toggle_task_completion, unescape_cell_text, unescaped_cell_chars,
    web_media::relative_posix_path,
    workspace::{
        classify_attachment, extract_remote_url_parts, is_video_path, parse_file_url,
        path_to_file_url, resolve_attachment_reference, resolve_local_media_path,
        AttachmentResolution,
    },
    ActiveFormats, ArrowDirection, AttachmentSyntax, BlockType, CodeBlockSpan,
    CollapseArrowDirection, ColumnSide, ContextMenuTarget, DocumentSpans, HeadingId,
    HeadingSection, HeadingSpan, InlineFormat, InlineKind, InlineSpan, LineInsertPosition,
    ListKind, ListTabResult, ListToggleKind, MathSpan, MediaSpan, MediaSyntax, OutlineHeading,
    ParagraphDuplicateDirection, ParagraphMoveDirection, ReadingSpans, SearchMatch, SearchOptions,
    SyntaxToken, TableLocation, TableNavigation, TableSearchHighlight, TableSpan, TextEdit,
    NOTE_LINK_TRIGGER,
};

pub const MEDIA_TOP_PADDING: i32 = 12;
pub const MEDIA_BOTTOM_PADDING: i32 = 12;
pub const MEDIA_REVEALED_GAP: i32 = 8;
const RULE_RESERVED_HEIGHT: i32 = 18;
const RULE_VERTICAL_MARGIN: i32 = 4;
pub const HEADING_TOP_PADDING: [i32; 6] = [18, 14, 11, 8, 6, 4];
pub const HEADING_BOTTOM_PADDING: [i32; 6] = [8, 6, 5, 4, 3, 2];
pub const LIST_BASE_GUTTER: i32 = 24;
pub const LIST_EXTRA_DIGIT_WIDTH: i32 = 8;

// -----------------------------------------------------------------------------
// Formatting & presentation DTOs (platform-neutral, UTF-16 coordinates)
// -----------------------------------------------------------------------------

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct HeadingFormat {
    pub start: i32,
    pub end: i32,
    pub level: u8,
    pub top_margin: i32,
    pub bottom_margin: i32,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ListBlockFormat {
    pub start: i32,
    pub end: i32,
    pub left_margin: i32,
    pub separator_pos: i32,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct TableBlockFormat {
    pub start: i32,
    pub end: i32,
    pub header_start: i32,
    pub header_end: i32,
    pub delimiter_start: i32,
    pub delimiter_end: i32,
    pub active: bool,
    pub rendered_height: i32,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct MediaBlockFormat {
    pub start: i32,
    pub end: i32,
    pub active: bool,
    pub reserved_height: i32,
    pub top_margin: i32,
    pub bottom_margin: i32,
}

#[derive(Clone, Debug, PartialEq)]
pub struct InlineMathFormat {
    pub start: i32,
    pub end: i32,
    pub width: f64,
    pub ascent: f64,
    pub descent: f64,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct CodeBlockFormat {
    pub has_card: bool,
    pub start: i32,
    pub end: i32,
    pub opening_start: i32,
    pub opening_end: i32,
    pub opening_active: bool,
    pub closing_start: i32,
    pub closing_end: i32,
    pub closing_active: bool,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SyntaxHighlightSpan {
    pub start: i32,
    pub end: i32,
    pub kind: u8,
}

/// Block chrome drawn by the frontend in Live Preview and Reading Mode.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ReadingDecoration {
    /// `quote` or `rule`.
    pub kind: String,
    pub start: i32,
    pub end: i32,
    /// Number of blockquotes around a `quote`.
    pub depth: i32,
}

#[derive(Default, Debug)]
pub struct MarkdownFormatting {
    pub headings: Vec<HeadingFormat>,
    pub list_blocks: Vec<ListBlockFormat>,
    pub tables: Vec<TableBlockFormat>,
    pub media: Vec<MediaBlockFormat>,
    pub code_blocks: Vec<CodeBlockFormat>,
    pub syntax_tokens: Vec<SyntaxHighlightSpan>,
    pub inline_code: Vec<i32>,
    pub inline_math: Vec<InlineMathFormat>,
    pub math_source: Vec<i32>,
    pub math_tokens: Vec<SyntaxHighlightSpan>,
    pub(crate) math: Vec<(MathSpan, bool)>,
    pub table_pipes: Vec<i32>,
    pub bold: Vec<i32>,
    pub italic: Vec<i32>,
    pub highlight: Vec<i32>,
    pub strikethrough: Vec<i32>,
    pub checked_tasks: Vec<i32>,
    pub links: Vec<i32>,
    pub broken_links: Vec<i32>,
    pub revealed: Vec<i32>,
    pub hidden: Vec<i32>,
    pub collapsed_ranges: Vec<i32>,
    pub reading_decorations: Vec<ReadingDecoration>,
}

impl MarkdownFormatting {
    pub(crate) fn add_heading(
        &mut self,
        heading: &HeadingSpan,
        show_markers: bool,
        utf16_range: &impl Fn(Range<usize>) -> Range<i32>,
    ) {
        let range = utf16_range(heading.source.clone());
        let (top_margin, bottom_margin) = heading_vertical_padding(heading.level);
        self.headings.push(HeadingFormat {
            start: range.start,
            end: range.end,
            level: heading.level,
            top_margin,
            bottom_margin,
        });
        self.add_markers(
            show_markers,
            heading.markers.iter().cloned().map(utf16_range),
        );
    }

    pub(crate) fn add_emphasis(
        &mut self,
        span: &InlineSpan,
        show_markers: bool,
        utf16_range: &impl Fn(Range<usize>) -> Range<i32>,
    ) {
        let style = match span.kind {
            InlineKind::Bold => &mut self.bold,
            InlineKind::Italic => &mut self.italic,
            InlineKind::Highlight => &mut self.highlight,
            InlineKind::Strikethrough => &mut self.strikethrough,
            InlineKind::Link => return,
        };
        let Some([opening, closing]) = span.emphasis_markers() else {
            return;
        };
        let content = utf16_range(opening.end..closing.start);
        style.extend([content.start, content.end]);
        self.add_markers(
            show_markers,
            [opening, closing].into_iter().map(utf16_range),
        );
    }

    pub(crate) fn add_code_highlighting(
        &mut self,
        block: &CodeBlockSpan,
        source: &str,
        content_start: i32,
    ) {
        let body = block.code_text(source);
        append_syntax_spans(
            &mut self.syntax_tokens,
            body,
            content_start,
            highlight_code(body, &block.language),
        );
    }

    pub(crate) fn add_math_highlighting(
        &mut self,
        range: Range<usize>,
        display: bool,
        source: &str,
        position: &impl Fn(usize) -> i32,
    ) {
        let delimiter_width = if display { 2 } else { 1 };
        let body = &source[range.start + delimiter_width..range.end - delimiter_width];
        let start = position(range.start);
        let end = position(range.end);
        let delimiter_width = delimiter_width as i32;
        self.math_source.extend([start, end]);
        self.add_markers(
            true,
            [start..start + delimiter_width, end - delimiter_width..end],
        );
        append_syntax_spans(
            &mut self.math_tokens,
            body,
            start + delimiter_width,
            highlight_math(body),
        );
    }

    fn is_collapsed_at(&self, position: i32) -> bool {
        self.collapsed_ranges
            .chunks_exact(2)
            .any(|hidden| (hidden[0]..hidden[1]).contains(&position))
    }

    fn add_rule(&mut self, range: Range<i32>) {
        self.media.push(MediaBlockFormat {
            start: range.start,
            end: range.end,
            active: false,
            reserved_height: RULE_RESERVED_HEIGHT,
            top_margin: RULE_VERTICAL_MARGIN,
            bottom_margin: RULE_VERTICAL_MARGIN,
        });
        self.reading_decorations.push(ReadingDecoration {
            kind: "rule".to_string(),
            start: range.start,
            end: range.end,
            depth: 0,
        });
    }

    pub(crate) fn add_markers(
        &mut self,
        visible: bool,
        markers: impl IntoIterator<Item = Range<i32>>,
    ) {
        let target = if visible {
            &mut self.revealed
        } else {
            &mut self.hidden
        };
        for marker in markers {
            if !marker.is_empty() {
                target.extend([marker.start, marker.end]);
            }
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct RenderedCell {
    pub row: i32,
    pub col: i32,
    pub is_header: bool,
    pub html: String,
    pub raw_text: String,
    pub plain_text: String,
    pub edit_position: i32,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct RenderedTable {
    pub key: String,
    pub start: i32,
    pub end: i32,
    pub columns: i32,
    pub row_count: i32,
    pub cells: Vec<RenderedCell>,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct RenderedListMarker {
    pub line_start: i32,
    pub content_start: i32,
    pub depth: i32,
    pub is_ordered: bool,
    pub is_task: bool,
    pub is_checked: bool,
    pub label: String,
    pub gutter_width: i32,
}

#[derive(Clone, Debug, PartialEq)]
pub struct RenderedMedia {
    pub occurrence_id: String,
    pub start: i32,
    pub end: i32,
    pub paragraph_start: i32,
    pub paragraph_end: i32,
    pub active: bool,
    pub is_wiki: bool,
    pub is_video: bool,
    pub reference: String,
    pub file_url: String,
    pub file_name: String,
    pub freshness_key: String,
    pub alt: String,
    pub uuid: String,
    pub requested_width: f64,
    pub reserved_height: i32,
    pub stack_offset: i32,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct RenderedHeading {
    pub key: String,
    pub heading_index: i32,
    pub level: i32,
    pub start: i32,
    pub end: i32,
    pub content_start: i32,
    pub trailing_end: i32,
    pub body_start: i32,
    pub body_end: i32,
    pub collapsed: bool,
    pub title: String,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct RenderedCodeBlock {
    pub key: String,
    pub start: i32,
    pub end: i32,
    pub opening_start: i32,
    pub opening_end: i32,
    pub opening_active: bool,
    pub has_closing_fence: bool,
    pub closing_start: i32,
    pub closing_end: i32,
    pub closing_active: bool,
    pub language: String,
    pub canonical_language: String,
    pub display_language: String,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct OutlineEntryUtf16 {
    pub key: String,
    pub heading_index: i32,
    pub level: i32,
    pub depth: i32,
    pub parent_index: i32,
    pub has_children: bool,
    pub title: String,
    pub raw_markdown: String,
    pub start: i32,
    pub end: i32,
    pub content_start: i32,
    pub content_end: i32,
    pub section_start: i32,
    pub section_end: i32,
    pub line_number: i32,
    pub collapsible: bool,
    pub section_collapsed: bool,
}

/// Complete live/reading presentation snapshot for a Markdown document.
#[derive(Debug, Default)]
pub struct EditorPresentation {
    pub formatting: MarkdownFormatting,
    pub math: Vec<RenderedMathOverlay>,
    pub tables: Vec<RenderedTable>,
    pub media: Vec<RenderedMedia>,
    pub list_markers: Vec<RenderedListMarker>,
    pub headings: Vec<RenderedHeading>,
    pub code_blocks: Vec<RenderedCodeBlock>,
}

/// Input parameters for [`EditorSession::update_live_presentation`].
pub struct PresentationRequest<'a> {
    pub source: &'a str,
    pub selection_start: i32,
    pub selection_end: i32,
    pub reading_mode: bool,
    pub table_heights: &'a HashMap<String, i32>,
    pub media_heights: &'a HashMap<String, i32>,
    pub link_color_hex: &'a str,
    pub note_dir: Option<&'a Path>,
    pub workspace_dir: Option<&'a Path>,
    pub math_size: f64,
    pub math_ink_color: &'a str,
    pub text_width: f64,
    pub device_pixel_ratio: f64,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Utf16TextEdit {
    pub start: i32,
    pub end: i32,
    pub replacement: String,
    pub selection_start: i32,
    pub selection_end: i32,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Utf16ListTabResult {
    NotInList,
    ConsumedNoOp,
    Edit(Utf16TextEdit),
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Utf16TableTabResult {
    MoveSelection(i32, i32),
    Edit(Utf16TextEdit),
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct TableArrowEntryUtf16 {
    pub table_index: i32,
    pub row: i32,
    pub col: i32,
    pub at_end: bool,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct TableCellPositionUtf16 {
    pub table_index: i32,
    pub row: i32,
    pub col: i32,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct LivePreviewTableSelection {
    pub table_index: i32,
    pub row: i32,
    pub col: i32,
    pub start: i32,
    pub end: i32,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ToggleHeadingOutcome {
    pub collapsed: bool,
    pub move_cursor_to: Option<usize>,
    pub body_start: usize,
    pub body_end: usize,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ToggleHeadingUtf16Outcome {
    pub collapsed: bool,
    pub move_cursor_to: i32,
    pub body_start: i32,
    pub body_end: i32,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SearchResponse {
    pub count: i32,
    pub active_index: i32,
    pub active_start: i32,
    pub active_end: i32,
    pub error: String,
    pub table_index: i32,
    pub table_row: i32,
    pub table_col: i32,
    pub needs_table_refresh: bool,
    pub expanded_heading: bool,
    pub replaced_count: Option<i32>,
    pub match_utf16_ranges: Vec<i32>,
    pub active_utf16_ranges: Vec<i32>,
}

// -----------------------------------------------------------------------------
// Stateful trackers: OccurrenceTracker, HeadingCollapseTracker, SearchState
// -----------------------------------------------------------------------------

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct TrackedMediaOccurrence {
    pub id: String,
    pub start: usize,
    pub end: usize,
    pub reference: String,
}

#[derive(Default, Debug)]
pub struct OccurrenceTracker {
    next_id: u64,
    previous_source: String,
    previous: Vec<TrackedMediaOccurrence>,
}

impl OccurrenceTracker {
    pub fn reset(&mut self) {
        self.previous_source.clear();
        self.previous.clear();
    }

    /// Assign stable occurrence IDs to `spans`, matching existing occurrences by
    /// edit-adjusted byte range and reference so identical adjacent embeds keep
    /// independent input state.
    pub fn assign_ids(&mut self, source: &str, spans: &[MediaSpan]) -> Vec<String> {
        let adjusted = adjust_previous_ranges(&self.previous_source, source, &self.previous);
        let mut used = vec![false; adjusted.len()];
        let mut ids = vec![String::new(); spans.len()];

        // Pass 1: exact adjusted range and identical reference.
        for (i, span) in spans.iter().enumerate() {
            if let Some(prev_idx) = adjusted.iter().enumerate().position(|(idx, prev)| {
                !used[idx]
                    && prev.start == span.source.start
                    && prev.end == span.source.end
                    && prev.reference == span.reference
            }) {
                used[prev_idx] = true;
                ids[i] = adjusted[prev_idx].id.clone();
            }
        }

        // Pass 2: same adjusted start and same reference (e.g. width or alt edit).
        for (i, span) in spans.iter().enumerate() {
            if !ids[i].is_empty() {
                continue;
            }
            if let Some(prev_idx) = adjusted.iter().enumerate().position(|(idx, prev)| {
                !used[idx] && prev.start == span.source.start && prev.reference == span.reference
            }) {
                used[prev_idx] = true;
                ids[i] = adjusted[prev_idx].id.clone();
            }
        }

        // Pass 3: overlapping adjusted range and same reference.
        for (i, span) in spans.iter().enumerate() {
            if !ids[i].is_empty() {
                continue;
            }
            if let Some(prev_idx) = adjusted.iter().enumerate().position(|(idx, prev)| {
                !used[idx]
                    && prev.reference == span.reference
                    && prev.start < span.source.end
                    && span.source.start < prev.end
            }) {
                used[prev_idx] = true;
                ids[i] = adjusted[prev_idx].id.clone();
            }
        }

        // Pass 4: overlapping adjusted range (user edited the destination/alt inside one embed).
        for (i, span) in spans.iter().enumerate() {
            if !ids[i].is_empty() {
                continue;
            }
            if let Some(prev_idx) = adjusted.iter().enumerate().position(|(idx, prev)| {
                !used[idx] && prev.start < span.source.end && span.source.start < prev.end
            }) {
                used[prev_idx] = true;
                ids[i] = adjusted[prev_idx].id.clone();
            }
        }

        // Assign fresh IDs to unmatched occurrences.
        for id in &mut ids {
            if id.is_empty() {
                self.next_id += 1;
                *id = format!("m{}", self.next_id);
            }
        }

        self.previous_source.clear();
        self.previous_source.push_str(source);
        self.previous = spans
            .iter()
            .zip(ids.iter())
            .map(|(span, id)| TrackedMediaOccurrence {
                id: id.clone(),
                start: span.source.start,
                end: span.source.end,
                reference: span.reference.clone(),
            })
            .collect();

        ids
    }
}

pub fn adjust_previous_ranges(
    old_source: &str,
    new_source: &str,
    previous: &[TrackedMediaOccurrence],
) -> Vec<TrackedMediaOccurrence> {
    if previous.is_empty() || old_source == new_source {
        return previous.to_vec();
    }
    let old_bytes = old_source.as_bytes();
    let new_bytes = new_source.as_bytes();
    let min_len = old_bytes.len().min(new_bytes.len());
    let mut prefix = 0usize;
    while prefix < min_len && old_bytes[prefix] == new_bytes[prefix] {
        prefix += 1;
    }
    let mut old_end = old_bytes.len();
    let mut new_end = new_bytes.len();
    while old_end > prefix && new_end > prefix && old_bytes[old_end - 1] == new_bytes[new_end - 1] {
        old_end -= 1;
        new_end -= 1;
    }
    let delta = new_end as isize - old_end as isize;
    previous
        .iter()
        .map(|occ| {
            let (start, end) = if occ.end <= prefix {
                (occ.start, occ.end)
            } else if occ.start >= old_end {
                (
                    (occ.start as isize + delta).max(0) as usize,
                    (occ.end as isize + delta).max(0) as usize,
                )
            } else {
                let adj_start = occ.start.min(prefix);
                let adj_end = if occ.end >= old_end {
                    (occ.end as isize + delta).max(adj_start as isize) as usize
                } else {
                    new_end.max(adj_start)
                };
                (adj_start, adj_end)
            };
            TrackedMediaOccurrence {
                id: occ.id.clone(),
                start,
                end,
                reference: occ.reference.clone(),
            }
        })
        .collect()
}

#[derive(Default, Debug)]
pub struct HeadingCollapseTracker {
    pub collapsed_ids: HashSet<HeadingId>,
    note_key: Option<String>,
    pub store_path: Option<PathBuf>,
    previous_source: String,
    previous_sections: Vec<HeadingSection>,
    has_previous: bool,
}

impl HeadingCollapseTracker {
    pub fn new(store_path: Option<PathBuf>) -> Self {
        Self {
            store_path,
            ..Default::default()
        }
    }

    pub fn with_storage(paths: &StoragePaths) -> Self {
        Self::new(Some(paths.heading_collapse_path.clone()))
    }

    pub fn has_synced_source(&self, source: &str) -> bool {
        self.has_previous && self.previous_source == source
    }

    pub fn note_key(&self) -> Option<&str> {
        self.note_key.as_deref()
    }

    fn persist(&self) {
        let (Some(store_path), Some(note_key)) =
            (self.store_path.as_deref(), self.note_key.as_deref())
        else {
            return;
        };
        let _ = save_collapsed_headings(store_path, note_key, &self.collapsed_ids);
    }

    pub fn set_note_key(&mut self, key: Option<String>) {
        self.previous_source.clear();
        self.previous_sections.clear();
        self.has_previous = false;
        self.note_key = key;
        self.collapsed_ids = match (self.store_path.as_deref(), self.note_key.as_deref()) {
            (Some(store_path), Some(note_key)) => load_collapsed_headings(store_path, note_key),
            _ => HashSet::new(),
        };
    }

    pub fn bind_note_key(&mut self, key: Option<String>) {
        self.note_key = key;
        self.persist();
    }

    pub fn relocate_note_key(&mut self, old_key: Option<String>, new_key: Option<String>) {
        if let (Some(store_path), Some(new_k)) = (self.store_path.as_deref(), new_key.as_deref()) {
            let old_k = old_key
                .as_deref()
                .or(self.note_key.as_deref())
                .unwrap_or("");
            let _ = relocate_collapsed_headings(store_path, old_k, new_k, &self.collapsed_ids);
        }
        self.note_key = new_key;
    }

    pub fn reconcile(&mut self, source: &str, new_sections: &[HeadingSection]) -> bool {
        let mut changed = false;
        if self.has_previous && self.previous_source != source {
            changed = reconcile_collapsed_on_edit(
                &self.previous_source,
                source,
                &self.previous_sections,
                new_sections,
                &mut self.collapsed_ids,
            );
            if changed {
                self.persist();
            }
        }
        self.previous_source.clear();
        self.previous_source.push_str(source);
        self.previous_sections.clear();
        self.previous_sections.extend_from_slice(new_sections);
        self.has_previous = true;
        changed
    }

    pub fn expand_for_selection(
        &mut self,
        source_len: usize,
        sections: &[HeadingSection],
        selection: &Range<usize>,
    ) {
        let previous_count = self.collapsed_ids.len();
        for section in sections {
            let contains_selection = if selection.is_empty() {
                is_offset_hidden_by_collapse(
                    selection.start,
                    source_len,
                    std::slice::from_ref(&section.body),
                )
            } else {
                selection.start < section.body.end && section.body.start < selection.end
            };
            if contains_selection {
                self.collapsed_ids.remove(&section.id);
            }
        }
        if self.collapsed_ids.len() != previous_count {
            self.persist();
        }
    }

    pub fn toggle(
        &mut self,
        source: &str,
        heading_index: usize,
        selection: Option<Range<usize>>,
    ) -> Option<ToggleHeadingOutcome> {
        let spans = document_spans(source);
        let sections = heading_sections(source, &spans.headings);
        self.reconcile(source, &sections);

        let section = sections
            .iter()
            .find(|s| s.heading_index == heading_index && s.is_collapsible())?;

        let now_collapsed = if self.collapsed_ids.contains(&section.id) {
            self.collapsed_ids.remove(&section.id);
            false
        } else {
            self.collapsed_ids.insert(section.id.clone());
            true
        };
        self.persist();

        let move_cursor_to = if now_collapsed {
            let selection_in_body = selection.is_some_and(|sel| {
                let single_range = [section.body.clone()];
                if sel.is_empty() {
                    is_offset_hidden_by_collapse(sel.start, source.len(), &single_range)
                } else {
                    sel.start < section.body.end && section.body.start < sel.end
                }
            });
            selection_in_body.then_some(section.heading.end)
        } else {
            None
        };

        Some(ToggleHeadingOutcome {
            collapsed: now_collapsed,
            move_cursor_to,
            body_start: section.body.start,
            body_end: section.body.end,
        })
    }
}

#[derive(Default, Debug)]
pub struct SearchState {
    pub active: bool,
    pub query: String,
    pub options: SearchOptions,
    pub reading_mode: bool,
    pub matches: Vec<SearchMatch>,
    pub active_index: Option<usize>,
    pub error: Option<String>,
    pub match_bg_css: String,
    pub active_bg_css: String,
    pub active_fg_css: String,
    pub had_table_matches: bool,
}

impl SearchState {
    pub fn reset(&mut self) {
        self.active = false;
        self.query.clear();
        self.matches.clear();
        self.active_index = None;
        self.error = None;
        self.had_table_matches = false;
    }

    pub fn all_visible_byte_ranges(&self) -> Vec<Range<usize>> {
        self.matches
            .iter()
            .flat_map(|m| m.visible_ranges.iter().cloned())
            .collect()
    }

    pub fn active_visible_byte_ranges(&self) -> Vec<Range<usize>> {
        self.active_index
            .and_then(|idx| self.matches.get(idx))
            .map(|m| m.visible_ranges.clone())
            .unwrap_or_default()
    }
}

pub fn select_match_index(matches: &[SearchMatch], anchor_byte: Option<usize>) -> Option<usize> {
    if matches.is_empty() {
        return None;
    }
    let Some(anchor) = anchor_byte else {
        return Some(0);
    };
    let idx = matches.partition_point(|m| m.range.start < anchor);
    Some(if idx < matches.len() { idx } else { 0 })
}

pub fn expand_collapsed_for_active_match(
    source: &str,
    collapse: &mut HeadingCollapseTracker,
    state: &SearchState,
) -> bool {
    if collapse.collapsed_ids.is_empty() {
        return false;
    }
    let Some(active) = state.active_index.and_then(|idx| state.matches.get(idx)) else {
        return false;
    };
    let spans = document_spans(source);
    let sections = heading_sections(source, &spans.headings);
    collapse.reconcile(source, &sections);
    let before = collapse.collapsed_ids.len();
    collapse.expand_for_selection(source.len(), &sections, &active.range);
    collapse.collapsed_ids.len() != before
}

pub fn build_search_response(
    source: &str,
    state: &mut SearchState,
    collapse: &HeadingCollapseTracker,
    prev_had_table_matches: bool,
    expanded_heading: bool,
    replaced_count: Option<i32>,
) -> SearchResponse {
    let spans = document_spans(source);
    let sections = heading_sections(source, &spans.headings);
    let collapsed_byte_ranges = collapsed_body_ranges(&sections, &collapse.collapsed_ids);

    let has_table_matches = !spans.tables.is_empty()
        && state.matches.iter().any(|m| {
            spans
                .tables
                .iter()
                .any(|t| t.source.start < m.range.end && m.range.start < t.source.end)
        });
    state.had_table_matches = has_table_matches;
    let needs_table_refresh = has_table_matches || prev_had_table_matches;

    let mut active_start = -1i32;
    let mut active_end = -1i32;
    let mut table_index = -1i32;
    let mut table_row = -1i32;
    let mut table_col = -1i32;

    if let Some(active) = state.active_index.and_then(|idx| state.matches.get(idx)) {
        active_start = source[..active.range.start].encode_utf16().count() as i32;
        active_end = active_start + source[active.range.clone()].encode_utf16().count() as i32;

        for (raw_idx, table) in spans.tables.iter().enumerate() {
            if active.range.start >= table.source.start && active.range.start <= table.source.end {
                if let Some(vis_idx) =
                    visible_table_index_for_raw(&spans.tables, &collapsed_byte_ranges, raw_idx)
                {
                    table_index = vis_idx as i32;
                    match table.location_at(source, active.range.start) {
                        Some(TableLocation::Header(col)) | Some(TableLocation::Delimiter(col)) => {
                            table_row = 0;
                            table_col = col as i32;
                        }
                        Some(TableLocation::Body { row, col }) => {
                            table_row = (row + 1) as i32;
                            table_col = col as i32;
                        }
                        None => {}
                    }
                }
                break;
            }
        }
    }

    let match_utf16_ranges = collect_utf16_ranges(
        source,
        state
            .matches
            .iter()
            .flat_map(|m| m.visible_ranges.iter().cloned()),
    );
    let active_utf16_ranges = match state.active_index.and_then(|idx| state.matches.get(idx)) {
        Some(active) => collect_utf16_ranges(source, active.visible_ranges.iter().cloned()),
        None => Vec::new(),
    };

    SearchResponse {
        count: state.matches.len() as i32,
        active_index: state.active_index.map_or(-1, |idx| idx as i32),
        active_start,
        active_end,
        error: state.error.clone().unwrap_or_default(),
        table_index,
        table_row,
        table_col,
        needs_table_refresh,
        expanded_heading,
        replaced_count,
        match_utf16_ranges,
        active_utf16_ranges,
    }
}

// -----------------------------------------------------------------------------
// Link & media resolution
// -----------------------------------------------------------------------------

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ParsedMediaLink {
    pub range: Range<i32>,
    pub syntax: AttachmentSyntax,
    pub reference: String,
    pub alt: String,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ResolvedMediaLink {
    pub start: i32,
    pub end: i32,
    pub file_url: String,
    pub file_name: String,
    pub alt: String,
    pub kind: String,
    pub is_video: bool,
    pub is_remote: bool,
    pub is_missing: bool,
    pub can_preview: bool,
}

#[derive(Debug)]
pub struct ParsedReadingSpans {
    pub spans: ReadingSpans,
    pub links: Vec<(Range<i32>, String)>,
    pub media_links: Vec<ParsedMediaLink>,
}

pub fn collect_link_targets(source: &str) -> ParsedReadingSpans {
    let mut spans = reading_spans(source);
    let mut links = Vec::new();
    for link in document_spans(source).links {
        let url = if link.label == link.source {
            let label = &source[link.label.clone()];
            let url = if label.starts_with("www.") {
                format!("https://{label}")
            } else if label.contains('@') && !label.contains(':') {
                format!("mailto:{label}")
            } else {
                label.to_owned()
            };
            spans.links.push((link.source.clone(), url.clone()));
            url
        } else {
            let Some((_, url)) = spans.links.iter().find(|(range, _)| *range == link.source) else {
                continue;
            };
            url.clone()
        };
        let destination = link.editable_url().filter(|range| *range != link.label);
        for range in std::iter::once(link.label).chain(destination) {
            let start = source[..range.start].encode_utf16().count() as i32;
            let end = start + source[range].encode_utf16().count() as i32;
            links.push((start..end, url.clone()));
        }
    }

    let mut media_links = Vec::new();
    let mut cursor_byte = 0usize;
    let mut cursor_utf16 = 0i32;
    for occ in document_attachments(source) {
        if occ.source.start >= cursor_byte && occ.source.start <= source.len() {
            cursor_utf16 += source[cursor_byte..occ.source.start]
                .encode_utf16()
                .count() as i32;
            cursor_byte = occ.source.start;
        }
        let start = if occ.source.start == cursor_byte {
            cursor_utf16
        } else {
            source[..occ.source.start].encode_utf16().count() as i32
        };
        let end = start + source[occ.source.clone()].encode_utf16().count() as i32;
        media_links.push(ParsedMediaLink {
            range: start..end,
            syntax: occ.syntax,
            reference: occ.reference,
            alt: occ.label,
        });
    }

    ParsedReadingSpans {
        spans,
        links,
        media_links,
    }
}

pub fn resolve_media_link(
    link: &ParsedMediaLink,
    note_dir: Option<&Path>,
    workspace_dir: Option<&Path>,
    allow_remote_media: bool,
) -> Option<ResolvedMediaLink> {
    let is_wiki = link.syntax == AttachmentSyntax::WikiEmbed;
    let resolution =
        resolve_attachment_reference(&link.reference, is_wiki, note_dir, workspace_dir);

    let (file_name, file_url, is_remote, is_missing) = match resolution {
        AttachmentResolution::LocalExisting(path) => {
            let name = path
                .file_name()
                .map(|n| n.to_string_lossy().into_owned())
                .filter(|s| !s.is_empty())
                .unwrap_or_else(|| link.reference.clone());
            let url = path_to_file_url(&path).unwrap_or_default();
            (name, url, false, false)
        }
        AttachmentResolution::Remote(url) => {
            if link.syntax == AttachmentSyntax::MarkdownLink || !allow_remote_media {
                return None;
            }
            let (host, url_file_name) = extract_remote_url_parts(&url);
            let name = if !url_file_name.is_empty() {
                url_file_name
            } else if !link.alt.is_empty() {
                link.alt.clone()
            } else if !host.is_empty() {
                host
            } else {
                url.clone()
            };
            (name, url, true, false)
        }
        AttachmentResolution::LocalMissing { candidate, .. } => {
            let stripped = link
                .reference
                .find(['?', '#'])
                .map_or(link.reference.as_str(), |idx| &link.reference[..idx]);
            let name = candidate
                .as_deref()
                .and_then(|p| p.file_name())
                .map(|n| n.to_string_lossy().into_owned())
                .filter(|s| !s.is_empty())
                .or_else(|| {
                    Path::new(stripped)
                        .file_name()
                        .map(|n| n.to_string_lossy().into_owned())
                        .filter(|s| !s.is_empty())
                })
                .unwrap_or_else(|| link.reference.clone());
            (name, String::new(), false, true)
        }
    };

    let (kind, _, is_image, is_video, _) = classify_attachment(&file_name, link.syntax);
    if !is_image && !is_video {
        return None;
    }

    let can_preview = !is_missing && !file_url.is_empty();
    Some(ResolvedMediaLink {
        start: link.range.start,
        end: link.range.end,
        file_url,
        file_name,
        alt: link.alt.clone(),
        kind: kind.to_string(),
        is_video,
        is_remote,
        is_missing,
        can_preview,
    })
}

pub fn find_media_link_at_position(
    source: &str,
    utf16_position: i32,
    note_dir: Option<&Path>,
    workspace_dir: Option<&Path>,
    allow_remote_media: bool,
) -> Option<ResolvedMediaLink> {
    let parsed = collect_link_targets(source);
    let link = parsed
        .media_links
        .iter()
        .find(|link| link.range.contains(&utf16_position))?;
    resolve_media_link(link, note_dir, workspace_dir, allow_remote_media)
}

pub fn local_media_info(path: &Path) -> Option<(String, String, bool)> {
    let url = path_to_file_url(path)?;
    let name = path.file_name()?.to_string_lossy().into_owned();
    Some((url, name, is_video_path(path)))
}

pub fn remote_media_info(reference: &str) -> Option<(String, String, bool)> {
    let trimmed = reference.trim();
    let rest = if trimmed.len() >= 8 && trimmed[..8].eq_ignore_ascii_case("https://") {
        &trimmed[8..]
    } else if trimmed.len() >= 7 && trimmed[..7].eq_ignore_ascii_case("http://") {
        &trimmed[7..]
    } else {
        return None;
    };
    let without_qf = rest.find(['?', '#']).map_or(rest, |idx| &rest[..idx]);
    let path_str = without_qf.find('/').map_or("", |idx| &without_qf[idx..]);
    let path = Path::new(path_str);
    let name = path
        .file_name()
        .unwrap_or_default()
        .to_string_lossy()
        .into_owned();
    Some((trimmed.to_string(), name, is_video_path(path)))
}

pub fn collect_document_media_sequence(
    source: &str,
    start: i32,
    note_dir: Option<&Path>,
    workspace_dir: Option<&Path>,
) -> (Vec<ResolvedMediaLink>, i32) {
    let parsed = collect_link_targets(source);
    let mut index = -1;
    let mut items = Vec::new();
    for link in &parsed.media_links {
        let Some(resolved) = resolve_media_link(link, note_dir, workspace_dir, true) else {
            continue;
        };
        if !resolved.can_preview {
            continue;
        }
        if resolved.start == start {
            index = items.len() as i32;
        }
        items.push(resolved);
    }
    (items, index)
}

pub fn is_missing_local_media(
    reference: &str,
    is_wiki: bool,
    note_dir: Option<&Path>,
    workspace_dir: Option<&Path>,
) -> bool {
    matches!(
        resolve_attachment_reference(reference, is_wiki, note_dir, workspace_dir),
        AttachmentResolution::LocalMissing { .. }
    )
}

/// Link to `target` relative to `note_directory`, or by `file://` URL when the note is unsaved.
pub fn note_link_destination(note_directory: Option<&Path>, target: &Path) -> Option<String> {
    if let Some(dir) = note_directory.filter(|d| !d.as_os_str().is_empty()) {
        let canonical =
            |path: &Path| std::fs::canonicalize(path).unwrap_or_else(|_| path.to_path_buf());
        if let Some(relative) = relative_posix_path(&canonical(dir), &canonical(target)) {
            return Some(relative);
        }
    }
    // Leave the URL unencoded; the Markdown formatter encodes the destination once.
    let path = target.to_str()?.replace(std::path::MAIN_SEPARATOR, "/");
    let separator = if path.starts_with('/') { "" } else { "/" };
    Some(format!("file://{separator}{path}"))
}

/// Convenience variant accepting a `file://` URL or local path string for `target_url`.
pub fn note_link_destination_from_url(
    note_directory: Option<&Path>,
    target_url: &str,
) -> Option<String> {
    let trimmed = target_url.trim();
    if trimmed.is_empty() {
        return None;
    }
    let target = if let Some(path) = parse_file_url(trimmed) {
        path
    } else if !trimmed.contains("://") {
        PathBuf::from(trimmed)
    } else {
        return None;
    };
    note_link_destination(note_directory, &target)
}

// -----------------------------------------------------------------------------
// UTF-8 <-> UTF-16 conversion & edit commands
// -----------------------------------------------------------------------------

pub fn byte_offset(text: &str, utf16_offset: i32) -> Option<usize> {
    let mut remaining = usize::try_from(utf16_offset).ok()?;
    for (byte, character) in text.char_indices() {
        if remaining == 0 {
            return Some(byte);
        }
        remaining = remaining.checked_sub(character.len_utf16())?;
    }
    (remaining == 0).then_some(text.len())
}

pub fn utf16_offset(text: &str, byte_pos: usize) -> i32 {
    text[..byte_pos.min(text.len())].encode_utf16().count() as i32
}

pub fn collect_utf16_ranges(
    source: &str,
    byte_ranges: impl Iterator<Item = Range<usize>>,
) -> Vec<i32> {
    let mut out = Vec::new();
    let mut prev_byte = 0usize;
    let mut prev_utf16 = 0i32;
    for range in byte_ranges {
        if range.start >= range.end || range.end > source.len() {
            continue;
        }
        let start = if range.start >= prev_byte {
            prev_utf16 + source[prev_byte..range.start].encode_utf16().count() as i32
        } else {
            source[..range.start].encode_utf16().count() as i32
        };
        let end = start + source[range.start..range.end].encode_utf16().count() as i32;
        prev_byte = range.end;
        prev_utf16 = end;
        out.push(start);
        out.push(end);
    }
    out
}

pub fn utf16_edit_from_core(source: &str, edit: TextEdit) -> Utf16TextEdit {
    let updated = edit.apply(source);
    Utf16TextEdit {
        start: utf16_offset(source, edit.range.start),
        end: utf16_offset(source, edit.range.end),
        replacement: edit.replacement,
        selection_start: utf16_offset(&updated, edit.selection.start),
        selection_end: utf16_offset(&updated, edit.selection.end),
    }
}

pub fn text_edit_utf16(
    source: &str,
    start: i32,
    end: i32,
    compute: impl FnOnce(&str, Range<usize>) -> Option<TextEdit>,
) -> Option<Utf16TextEdit> {
    let (start, end) = if start <= end {
        (start, end)
    } else {
        (end, start)
    };
    let byte_start = byte_offset(source, start)?;
    let byte_end = byte_offset(source, end)?;
    let edit = compute(source, byte_start..byte_end)?;
    Some(utf16_edit_from_core(source, edit))
}

pub fn cut_paragraph_utf16(source: &str, position: i32) -> Option<(Utf16TextEdit, String)> {
    let byte_pos = byte_offset(source, position)?;
    let cut = cut_paragraph(source, byte_pos)?;
    Some((utf16_edit_from_core(source, cut.edit), cut.clipboard))
}

#[allow(clippy::too_many_arguments)]
pub fn context_menu_selection_utf16(
    source: &str,
    selection_start: i32,
    selection_end: i32,
    formatted_start: i32,
    formatted_end: i32,
    source_mode: bool,
    on_text: bool,
    hit_position: i32,
) -> Option<(i32, i32)> {
    let current_start = byte_offset(source, selection_start)?;
    let current_end = byte_offset(source, selection_end)?;
    let hit_byte = byte_offset(source, hit_position)?;
    let target = if on_text {
        ContextMenuTarget::Character(hit_byte)
    } else {
        ContextMenuTarget::EmptySpace(hit_byte)
    };
    let resolved = if source_mode {
        source_context_menu_selection(source, current_start..current_end, target)?
    } else {
        let formatted = byte_offset(source, formatted_start)
            .zip(byte_offset(source, formatted_end))
            .map(|(s, e)| s..e);
        context_menu_selection(source, current_start..current_end, formatted, target)?
    };
    let utf16_start = source[..resolved.start].encode_utf16().count() as i32;
    let utf16_end = source[..resolved.end].encode_utf16().count() as i32;
    Some((utf16_start, utf16_end))
}

pub fn toggle_format_utf16(
    source: &str,
    start: i32,
    end: i32,
    format: InlineFormat,
) -> Option<Utf16TextEdit> {
    text_edit_utf16(source, start, end, |s, selection| {
        toggle_inline_format(s, selection, format)
    })
}

pub fn insert_line_utf16(
    source: &str,
    start: i32,
    end: i32,
    position: LineInsertPosition,
) -> Option<Utf16TextEdit> {
    text_edit_utf16(source, start, end, |s, selection| {
        insert_new_line(s, selection, position)
    })
}

pub fn move_paragraph_utf16(
    source: &str,
    start: i32,
    end: i32,
    direction: ParagraphMoveDirection,
) -> Option<Utf16TextEdit> {
    text_edit_utf16(source, start, end, |s, selection| {
        move_paragraph(s, selection, direction)
    })
}

pub fn duplicate_paragraph_utf16(
    source: &str,
    start: i32,
    end: i32,
    direction: ParagraphDuplicateDirection,
) -> Option<Utf16TextEdit> {
    text_edit_utf16(source, start, end, |s, selection| {
        duplicate_paragraph(s, selection, direction)
    })
}

/// UTF-16 boundaries shared by the table cell editor and the source document.
pub fn table_cell_offsets(raw: &str) -> Vec<(i32, i32)> {
    let mut previous_raw_end = 0;
    let mut raw_pos = 0;
    let mut cell_pos = 0;
    std::iter::once((0, 0))
        .chain(unescaped_cell_chars(raw).map(|(raw_end, ch)| {
            raw_pos += raw[previous_raw_end..raw_end].encode_utf16().count() as i32;
            previous_raw_end = raw_end;
            cell_pos += ch.len_utf16() as i32;
            (raw_pos, cell_pos)
        }))
        .collect()
}

pub fn heading_tap_position(source: &str, position: i32, previous: Range<i32>) -> i32 {
    let Some(byte) = byte_offset(source, position) else {
        return position;
    };
    let previous_selection = byte_offset(source, previous.start)
        .zip(byte_offset(source, previous.end))
        .map(|(start, end)| start..end);
    let spans = document_spans(source);
    for heading in spans.headings {
        let [opening, closing @ ..] = heading.markers.as_slice() else {
            continue;
        };
        let content_end = closing
            .first()
            .map_or(heading.source.end, |marker| marker.start);
        if opening.contains(&byte)
            && opening.end < content_end
            && !previous_selection
                .as_ref()
                .is_some_and(|selection| heading.is_active(selection))
        {
            return source[..opening.end].encode_utf16().count() as i32;
        }
    }
    for item in spans.list_items {
        if item.prefix().contains(&byte)
            && !previous_selection
                .as_ref()
                .is_some_and(|selection| item.is_raw_marker_active(selection))
        {
            return source[..item.content.start].encode_utf16().count() as i32;
        }
        for cont in item.continuation_lines {
            if cont.indent.contains(&byte)
                && !previous_selection
                    .as_ref()
                    .is_some_and(|selection| cont.is_raw_indent_active(selection))
            {
                return source[..cont.indent.end].encode_utf16().count() as i32;
            }
        }
    }
    position
}

pub fn is_in_table_utf16(source: &str, start: i32, end: i32) -> bool {
    let (start, end) = if start <= end {
        (start, end)
    } else {
        (end, start)
    };
    let Some(selection) = byte_offset(source, start)
        .zip(byte_offset(source, end))
        .map(|(s, e)| s..e)
    else {
        return false;
    };
    document_spans(source)
        .tables
        .iter()
        .any(|table| table.is_active(&selection))
}

pub fn active_formats_utf16(source: &str, start: i32, end: i32) -> Option<ActiveFormats> {
    let (start, end) = if start <= end {
        (start, end)
    } else {
        (end, start)
    };
    let selection = byte_offset(source, start)
        .zip(byte_offset(source, end))
        .map(|(s, e)| s..e)?;
    Some(active_formats(source, selection))
}

/// Bitmask encoding of [`ActiveFormats`] matching the formatting toolbar contract.
pub fn active_formats_bitmask_utf16(source: &str, start: i32, end: i32) -> i32 {
    let Some(formats) = active_formats_utf16(source, start, end) else {
        return 0;
    };
    let block = match formats.block {
        BlockType::Paragraph => 0,
        BlockType::Heading(level) => i32::from(level),
        BlockType::Quote => 7,
        BlockType::BulletList => 8,
        BlockType::NumberedList => 9,
        BlockType::Checklist => 10,
        BlockType::Code => 11,
        BlockType::Mixed => 12,
    };
    [
        formats.bold,
        formats.italic,
        formats.bullet_list,
        formats.numbered_list,
        formats.checklist,
        formats.strikethrough,
        formats.highlight,
        formats.link,
    ]
    .into_iter()
    .enumerate()
    .fold(block << 8, |mask, (bit, active)| {
        if active {
            mask | (1 << bit)
        } else {
            mask
        }
    })
}

pub fn apply_format_action_utf16(
    source: &str,
    start: i32,
    end: i32,
    action: &str,
) -> Option<Utf16TextEdit> {
    text_edit_utf16(source, start, end, |source, selection| {
        let block = match action {
            "strikethrough" => {
                return toggle_inline_format(source, selection, InlineFormat::Strikethrough);
            }
            "highlight" => {
                return toggle_inline_format(source, selection, InlineFormat::Highlight);
            }
            "link" => return toggle_link(source, selection),
            // Type the picker trigger at the caret; the frontend opens the note picker after it.
            "note" => {
                let caret = selection.start + NOTE_LINK_TRIGGER.len();
                return Some(TextEdit {
                    range: selection,
                    replacement: NOTE_LINK_TRIGGER.to_string(),
                    selection: caret..caret,
                });
            }
            "text" => BlockType::Paragraph,
            "h1" => BlockType::Heading(1),
            "h2" => BlockType::Heading(2),
            "h3" => BlockType::Heading(3),
            "quote" => BlockType::Quote,
            "bullet" => BlockType::BulletList,
            "numbered" => BlockType::NumberedList,
            "task" => BlockType::Checklist,
            command => return insert_block(source, selection, command),
        };
        set_block_type(source, selection, block)
    })
}

pub fn toggle_list_utf16(
    source: &str,
    start: i32,
    end: i32,
    kind: ListToggleKind,
) -> Option<Utf16TextEdit> {
    text_edit_utf16(source, start, end, |s, sel| toggle_list(s, sel, kind))
}

pub fn toggle_task_completion_utf16(source: &str, start: i32, end: i32) -> Option<Utf16TextEdit> {
    text_edit_utf16(source, start, end, toggle_task_completion)
}

pub fn toggle_checkbox_at_utf16(
    source: &str,
    line_start: i32,
    selection_start: i32,
    selection_end: i32,
) -> Option<Utf16TextEdit> {
    let byte_line_start = byte_offset(source, line_start)?;
    let (norm_start, norm_end) = if selection_start <= selection_end {
        (selection_start, selection_end)
    } else {
        (selection_end, selection_start)
    };
    let current_sel = byte_offset(source, norm_start)
        .zip(byte_offset(source, norm_end))
        .map(|(s, e)| s..e)
        .unwrap_or(byte_line_start..byte_line_start);
    let edit = toggle_checkbox_at_line(source, byte_line_start, current_sel)?;
    Some(utf16_edit_from_core(source, edit))
}

pub fn list_enter_utf16(source: &str, start: i32, end: i32) -> Option<Utf16TextEdit> {
    text_edit_utf16(source, start, end, list_enter)
}

pub fn list_shift_enter_utf16(source: &str, start: i32, end: i32) -> Option<Utf16TextEdit> {
    text_edit_utf16(source, start, end, list_shift_enter)
}

pub fn list_backspace_utf16(source: &str, position: i32) -> Option<Utf16TextEdit> {
    text_edit_utf16(source, position, position, |s, sel| {
        list_backspace(s, sel.start)
    })
}

pub fn list_tab_utf16(
    source: &str,
    start: i32,
    end: i32,
    backwards: bool,
) -> Utf16ListTabResult {
    let (norm_start, norm_end) = if start <= end {
        (start, end)
    } else {
        (end, start)
    };
    let (Some(byte_start), Some(byte_end)) = (
        byte_offset(source, norm_start),
        byte_offset(source, norm_end),
    ) else {
        return Utf16ListTabResult::NotInList;
    };
    match list_tab(source, byte_start..byte_end, backwards) {
        ListTabResult::NotInList => Utf16ListTabResult::NotInList,
        ListTabResult::ConsumedNoOp => Utf16ListTabResult::ConsumedNoOp,
        ListTabResult::Edit(edit) => Utf16ListTabResult::Edit(utf16_edit_from_core(source, edit)),
    }
}

pub fn list_line_content_start_utf16(source: &str, position: i32) -> i32 {
    let Some(byte_pos) = byte_offset(source, position) else {
        return -1;
    };
    match list_line_content_start(source, byte_pos) {
        Some(pos) => utf16_offset(source, pos),
        None => -1,
    }
}

pub fn insert_table_utf16(
    source: &str,
    start: i32,
    end: i32,
    columns: i32,
    rows: i32,
) -> Option<Utf16TextEdit> {
    let cols = usize::try_from(columns).unwrap_or(3).max(1);
    let body_rows = usize::try_from(rows).unwrap_or(2);
    text_edit_utf16(source, start, end, |s, sel| {
        insert_table(s, sel, cols, body_rows)
    })
}

pub fn set_table_cell_utf16(
    source: &str,
    table_start: i32,
    row: i32,
    col: i32,
    text: &str,
) -> Option<Utf16TextEdit> {
    let row = usize::try_from(row).ok()?;
    let col = usize::try_from(col).ok()?;
    let byte_start = byte_offset(source, table_start)?;
    let edit = table_set_cell(source, byte_start, row, col, text)?;
    Some(utf16_edit_from_core(source, edit))
}

pub fn table_append_column_utf16(
    source: &str,
    table_start: i32,
) -> Option<(Utf16TextEdit, i32)> {
    let byte_start = byte_offset(source, table_start)?;
    let (edit, new_col) = table_append_column(source, byte_start)?;
    Some((utf16_edit_from_core(source, edit), new_col as i32))
}

pub fn table_append_row_utf16(source: &str, table_start: i32) -> Option<(Utf16TextEdit, i32)> {
    let byte_start = byte_offset(source, table_start)?;
    let (edit, new_row) = table_append_row(source, byte_start)?;
    Some((utf16_edit_from_core(source, edit), new_row as i32))
}

pub fn table_move_column_utf16(
    source: &str,
    table_start: i32,
    from_col: i32,
    to_col: i32,
) -> Option<Utf16TextEdit> {
    let from = usize::try_from(from_col).ok()?;
    let to = usize::try_from(to_col).ok()?;
    let byte_start = byte_offset(source, table_start)?;
    let edit = table_move_column(source, byte_start, from, to)?;
    Some(utf16_edit_from_core(source, edit))
}

pub fn source_table_selection_utf16(
    source: &str,
    table_start: i32,
    row: i32,
    col: i32,
    start: i32,
    end: i32,
) -> Option<(i32, i32)> {
    let table_start = byte_offset(source, table_start)?;
    let spans = document_spans(source);
    let row = spans
        .tables
        .iter()
        .find(|table| table.source.start == table_start)
        .and_then(|table| table.all_rows().nth(row as usize))?;
    let Some(cell) = row.cells.get(col as usize) else {
        let caret = utf16_offset(source, row.cell_edit_offset(col as usize));
        return Some((caret, caret));
    };
    let base = utf16_offset(source, cell.content.start);
    let offsets = table_cell_offsets(&source[cell.content.clone()]);
    let to_source = |position| {
        offsets
            .iter()
            .rev()
            .find(|(_, editable)| *editable <= position)
            .map_or(base, |(raw, _)| base + raw)
    };
    Some((to_source(start), to_source(end)))
}

pub fn position_before_table_utf16(source: &str, table_start: i32) -> i32 {
    let Some(byte_start) = byte_offset(source, table_start) else {
        return -1;
    };
    match position_before_table(source, byte_start) {
        Some(pos) => utf16_offset(source, pos),
        None => -1,
    }
}

pub fn position_after_table_utf16(source: &str, table_end: i32) -> i32 {
    let Some(byte_end) = byte_offset(source, table_end) else {
        return -1;
    };
    match position_after_table(source, byte_end) {
        Some(pos) => utf16_offset(source, pos),
        None => -1,
    }
}

pub fn table_tab_utf16(
    source: &str,
    start: i32,
    end: i32,
    backwards: bool,
) -> Option<Utf16TableTabResult> {
    let (norm_start, norm_end) = if start <= end {
        (start, end)
    } else {
        (end, start)
    };
    let byte_start = byte_offset(source, norm_start)?;
    let byte_end = byte_offset(source, norm_end)?;
    let nav = table_tab(source, byte_start..byte_end, backwards)?;
    match nav {
        TableNavigation::MoveSelection(range) => Some(Utf16TableTabResult::MoveSelection(
            utf16_offset(source, range.start),
            utf16_offset(source, range.end),
        )),
        TableNavigation::Edit(edit) => {
            Some(Utf16TableTabResult::Edit(utf16_edit_from_core(source, edit)))
        }
    }
}

pub fn table_enter_utf16(source: &str, start: i32, end: i32) -> Option<Utf16TextEdit> {
    text_edit_utf16(source, start, end, table_enter)
}

pub fn table_insert_line_break_utf16(source: &str, start: i32, end: i32) -> Option<Utf16TextEdit> {
    text_edit_utf16(source, start, end, table_insert_line_break)
}

pub fn table_add_row_utf16(
    source: &str,
    start: i32,
    end: i32,
    position: LineInsertPosition,
) -> Option<Utf16TextEdit> {
    text_edit_utf16(source, start, end, |s, sel| table_add_row(s, sel, position))
}

pub fn table_delete_row_utf16(source: &str, start: i32, end: i32) -> Option<Utf16TextEdit> {
    text_edit_utf16(source, start, end, table_delete_row)
}

pub fn table_delete_table_utf16(source: &str, start: i32, end: i32) -> Option<Utf16TextEdit> {
    text_edit_utf16(source, start, end, delete_table)
}

pub fn table_add_column_utf16(
    source: &str,
    start: i32,
    end: i32,
    side: ColumnSide,
) -> Option<Utf16TextEdit> {
    text_edit_utf16(source, start, end, |s, sel| table_add_column(s, sel, side))
}

pub fn table_delete_column_utf16(source: &str, start: i32, end: i32) -> Option<Utf16TextEdit> {
    text_edit_utf16(source, start, end, table_delete_column)
}

pub fn format_table_utf16(source: &str, start: i32, end: i32) -> Option<Utf16TextEdit> {
    text_edit_utf16(source, start, end, format_table)
}

pub fn set_code_block_language_utf16(
    source: &str,
    block_start: i32,
    language: &str,
    selection_start: i32,
    selection_end: i32,
) -> Option<Utf16TextEdit> {
    let byte_block_start = byte_offset(source, block_start)?;
    let (norm_start, norm_end) = if selection_start <= selection_end {
        (selection_start, selection_end)
    } else {
        (selection_end, selection_start)
    };
    let current_sel = byte_offset(source, norm_start)
        .zip(byte_offset(source, norm_end))
        .map(|(s, e)| s..e)
        .unwrap_or(byte_block_start..byte_block_start);
    let edit = set_code_block_language(source, byte_block_start, language, current_sel)?;
    Some(utf16_edit_from_core(source, edit))
}

pub fn insert_code_block_utf16(source: &str, start: i32, end: i32) -> Option<Utf16TextEdit> {
    text_edit_utf16(source, start, end, |s, sel| insert_code_block(s, sel, ""))
}

pub fn code_block_enter_utf16(source: &str, start: i32, end: i32) -> Option<Utf16TextEdit> {
    text_edit_utf16(source, start, end, code_block_enter)
}

pub fn code_block_tab_utf16(
    source: &str,
    start: i32,
    end: i32,
    backwards: bool,
) -> Option<Utf16TextEdit> {
    text_edit_utf16(source, start, end, |s, sel| {
        code_block_tab(s, sel, backwards)
    })
}

pub fn apply_slash_command_utf16(
    source: &str,
    start: i32,
    end: i32,
    command: &str,
) -> Option<Utf16TextEdit> {
    text_edit_utf16(source, start, end, |s, range| {
        apply_slash_command(s, range, command)
    })
}

pub fn insert_note_link_utf16(
    source: &str,
    start: i32,
    end: i32,
    label: &str,
    destination: &str,
) -> Option<Utf16TextEdit> {
    text_edit_utf16(source, start, end, |s, range| {
        insert_note_link(s, range, label, destination)
    })
}

pub fn code_block_content_at_utf16(source: &str, block_start: i32) -> Option<String> {
    let byte_start = byte_offset(source, block_start)?;
    let spans = document_spans(source);
    let block = spans
        .code_blocks
        .iter()
        .find(|cb| cb.source.start == byte_start)
        .or_else(|| {
            spans
                .code_blocks
                .iter()
                .find(|cb| cb.source.start <= byte_start && byte_start <= cb.source.end)
        })?;
    Some(block.code_text(source).to_owned())
}

pub fn reading_selected_text_utf16(source: &str, start: i32, end: i32) -> String {
    let (norm_start, norm_end) = if start <= end {
        (start, end)
    } else {
        (end, start)
    };
    let Some((byte_start, byte_end)) =
        byte_offset(source, norm_start).zip(byte_offset(source, norm_end))
    else {
        return String::new();
    };
    reading_selected_text(source, byte_start..byte_end)
}

pub fn active_spans_summary_utf16(source: &str, start: i32, end: i32) -> String {
    let (Some(start), Some(end)) = (byte_offset(source, start), byte_offset(source, end)) else {
        return String::from("Selection is outside text boundaries");
    };
    let selection = start..end;
    let spans = document_spans(source);
    let headings = spans.headings.into_iter().filter_map(|heading| {
        heading
            .is_active(&selection)
            .then(|| (heading.source, format!("Heading {}", heading.level)))
    });
    let lists = spans.list_items.into_iter().filter_map(|item| {
        item.is_active(&selection).then(|| {
            let label = if item.is_task() {
                String::from("Checkbox")
            } else if item.is_ordered() {
                String::from("Numbered List")
            } else {
                String::from("Bullet List")
            };
            (item.line, label)
        })
    });
    let tables = spans.tables.into_iter().filter_map(|table| {
        table
            .is_active(&selection)
            .then(|| (table.source, String::from("Table")))
    });
    let media = spans.media.into_iter().filter_map(|media| {
        media
            .is_active(&selection)
            .then(|| (media.source, String::from("Media")))
    });
    let code_blocks = spans.code_blocks.into_iter().filter_map(|cb| {
        cb.is_active(&selection)
            .then(|| (cb.source, String::from("Code Block")))
    });
    let inlines = spans
        .inlines
        .into_iter()
        .filter(|span| span.is_active(&selection))
        .map(|span| {
            let kind = match span.kind {
                InlineKind::Bold => "Bold",
                InlineKind::Italic => "Italic",
                InlineKind::Highlight => "Highlight",
                InlineKind::Strikethrough => "Strikethrough",
                InlineKind::Link => "Link",
            };
            (span.source, kind.into())
        });
    let mut active: Vec<_> = headings
        .chain(lists)
        .chain(tables)
        .chain(media)
        .chain(code_blocks)
        .chain(inlines)
        .collect();
    if active.is_empty() {
        String::from("No active spans")
    } else {
        active.sort_by_key(|(range, _)| range.start);
        let labels: Vec<_> = active
            .into_iter()
            .map(|(range, kind)| format!("{kind} ({}–{})", range.start, range.end))
            .collect();
        labels.join(" · ")
    }
}

// -----------------------------------------------------------------------------
// Presentation snapshot generation
// -----------------------------------------------------------------------------

pub fn heading_vertical_padding(level: u8) -> (i32, i32) {
    let idx = usize::from(level.clamp(1, 6) - 1);
    (HEADING_TOP_PADDING[idx], HEADING_BOTTOM_PADDING[idx])
}

pub fn parse_keyed_heights(encoded: &str) -> HashMap<String, i32> {
    let mut map = HashMap::new();
    for entry in encoded.split(';') {
        if let Some((key, val)) = entry.split_once('=') {
            if !key.is_empty() {
                if let Ok(height) = val.trim().parse::<i32>() {
                    if height > 0 {
                        map.insert(key.to_string(), height);
                    }
                }
            }
        }
    }
    map
}

pub fn append_syntax_spans(
    target: &mut Vec<SyntaxHighlightSpan>,
    body: &str,
    content_start: i32,
    tokens: Vec<SyntaxToken>,
) {
    let mut previous_byte = 0;
    let mut end = content_start;
    for token in tokens {
        // The token ranges are sorted, so each byte is converted at most once.
        let start = end + body[previous_byte..token.range.start].encode_utf16().count() as i32;
        end = start + body[token.range.clone()].encode_utf16().count() as i32;
        previous_byte = token.range.end;
        if start < end {
            target.push(SyntaxHighlightSpan {
                start,
                end,
                kind: token.kind as u8,
            });
        }
    }
}

pub fn visible_table_index_for_raw(
    tables: &[TableSpan],
    collapsed_ranges: &[Range<usize>],
    raw_table_index: usize,
) -> Option<usize> {
    let mut visible_idx = 0usize;
    for (idx, table) in tables.iter().enumerate() {
        if is_range_hidden_by_collapse(&table.source, collapsed_ranges) {
            if idx == raw_table_index {
                return None;
            }
            continue;
        }
        if idx == raw_table_index {
            return Some(visible_idx);
        }
        visible_idx += 1;
    }
    None
}

pub fn collect_document_outline_utf16(
    source: &str,
    collapsed_ids: &HashSet<HeadingId>,
) -> Vec<OutlineEntryUtf16> {
    let outline: Vec<OutlineHeading> = document_outline(source);
    if outline.is_empty() {
        return Vec::new();
    }

    let mut utf16_cursor_byte = 0usize;
    let mut utf16_cursor_pos = 0i32;
    let mut to_utf16 = |byte: usize| -> i32 {
        let clamped = byte.min(source.len());
        if clamped >= utf16_cursor_byte {
            utf16_cursor_pos += source[utf16_cursor_byte..clamped]
                .encode_utf16()
                .count() as i32;
            utf16_cursor_byte = clamped;
            utf16_cursor_pos
        } else {
            source[..clamped].encode_utf16().count() as i32
        }
    };

    outline
        .into_iter()
        .map(|entry| {
            let start = to_utf16(entry.heading.start);
            let content_start = to_utf16(entry.content.start);
            let content_end = to_utf16(entry.content.end);
            let end = to_utf16(entry.heading.end);
            let section_start = start;
            let section_end = source[..entry.section.end.min(source.len())]
                .encode_utf16()
                .count() as i32;
            let section_collapsed = entry
                .heading_id
                .as_ref()
                .is_some_and(|id| entry.collapsible && collapsed_ids.contains(id));

            OutlineEntryUtf16 {
                key: entry.key,
                heading_index: entry.heading_index.map_or(-1, |idx| idx as i32),
                level: i32::from(entry.level),
                depth: entry.depth as i32,
                parent_index: entry.parent_index.map_or(-1, |idx| idx as i32),
                has_children: entry.has_children,
                title: entry.title,
                raw_markdown: entry.raw_markdown,
                start,
                end,
                content_start,
                content_end,
                section_start,
                section_end,
                line_number: entry.line_number as i32,
                collapsible: entry.collapsible,
                section_collapsed,
            }
        })
        .collect()
}

pub fn apply_reading_formatting(
    source: &str,
    spans: &ReadingSpans,
    ranges: &mut MarkdownFormatting,
) {
    let position = |byte| source[..byte].encode_utf16().count() as i32;
    let utf16_range = |range: Range<usize>| position(range.start)..position(range.end);
    for code in spans.inline_code.iter().cloned() {
        let markup = &source[code.clone()];
        let opening = markup.bytes().take_while(|&b| b == b'`').count();
        let closing = markup.bytes().rev().take_while(|&b| b == b'`').count();
        let body = utf16_range(code.start + opening..code.end - closing);
        ranges.inline_code.extend([body.start, body.end]);
        ranges.add_markers(
            false,
            [
                utf16_range(code.start..code.start + opening),
                utf16_range(code.end - closing..code.end),
            ],
        );
    }

    for heading in &spans.headings {
        ranges.add_heading(heading, false, &utf16_range);
    }
    ranges.add_markers(
        false,
        spans.hidden_markers.iter().cloned().map(utf16_range),
    );
    for hidden in &spans.hidden_blocks {
        let prefix = source[..hidden.start].rsplit(['\r', '\n']).next().unwrap();
        let range = utf16_range(hidden.start - prefix.len()..hidden.end);
        ranges.collapsed_ranges.extend([range.start, range.end]);
    }

    for rule in &spans.rules {
        let range = utf16_range(rule.clone());
        if ranges.is_collapsed_at(range.start) {
            continue;
        }
        ranges.add_rule(range);
    }
}

pub fn source_markdown_formatting(
    source: &str,
    note_dir: Option<&Path>,
    workspace_dir: Option<&Path>,
) -> MarkdownFormatting {
    let spans = document_spans(source);
    let mut ranges = MarkdownFormatting::default();
    let position = |byte| source[..byte].encode_utf16().count() as i32;
    let utf16_range = |range: Range<usize>| position(range.start)..position(range.end);

    for math in &spans.math {
        ranges.add_math_highlighting(
            math.source.clone(),
            math.block.is_some(),
            source,
            &position,
        );
    }
    for heading in &spans.headings {
        ranges.add_heading(heading, true, &utf16_range);
    }
    for span in &spans.inlines {
        ranges.add_emphasis(span, true, &utf16_range);
    }
    for code in spans.inline_code {
        let range = utf16_range(code.clone());
        ranges.inline_code.extend([range.start, range.end]);
        let width = source[code.clone()]
            .bytes()
            .take_while(|&ch| ch == b'`')
            .count();
        ranges.add_markers(
            true,
            [
                utf16_range(code.start..code.start + width),
                utf16_range(code.end - width..code.end),
            ],
        );
    }

    for link in &spans.links {
        ranges.add_markers(true, link.delimiters().map(utf16_range));
        let label = utf16_range(link.label.clone());
        ranges.links.extend([label.start, label.end]);
        if let Some(url) = link.editable_url().filter(|url| url != &link.label) {
            let url = utf16_range(url);
            ranges.links.extend([url.start, url.end]);
        }
    }
    for item in &spans.list_items {
        ranges.add_markers(true, [utf16_range(item.prefix())]);
        if item.is_checked() {
            let content = utf16_range(item.content.clone());
            ranges.checked_tasks.extend([content.start, content.end]);
            for line in &item.continuation_lines {
                let content = utf16_range(line.indent.end..line.line.end);
                ranges.checked_tasks.extend([content.start, content.end]);
            }
        }
    }

    ranges.add_markers(true, spans.quote_markers.iter().cloned().map(utf16_range));

    for table in &spans.tables {
        ranges.add_markers(true, [utf16_range(table.delimiter.clone())]);
        for row in table.all_rows() {
            ranges.add_markers(true, row.pipes.iter().cloned().map(utf16_range));
        }
    }
    for media in &spans.media {
        ranges.add_markers(true, media.delimiters().into_iter().map(utf16_range));
        if let Some(target) = media.editable_target().map(utf16_range) {
            let is_wiki = media.syntax == MediaSyntax::Wiki;
            if is_missing_local_media(&media.reference, is_wiki, note_dir, workspace_dir) {
                ranges.broken_links.extend([target.start, target.end]);
            } else {
                ranges.links.extend([target.start, target.end]);
            }
        }
    }

    for block in &spans.code_blocks {
        let range = utf16_range(block.source.clone());
        let opening = utf16_range(block.opening_fence_line.clone());
        let (closing_start, closing_end) = block
            .closing_fence_line
            .clone()
            .map(utf16_range)
            .map_or((-1, -1), |closing| (closing.start, closing.end));
        ranges.code_blocks.push(CodeBlockFormat {
            has_card: false,
            start: range.start,
            end: range.end,
            opening_start: opening.start,
            opening_end: opening.end,
            opening_active: true,
            closing_start,
            closing_end,
            closing_active: closing_start >= 0,
        });
        ranges.add_code_highlighting(block, source, position(block.content.start));
    }
    ranges
}

/// Format the original source buffer in place so displayed and source positions
/// use the same UTF-16 coordinates even for hidden markers.
#[allow(clippy::too_many_arguments)]
pub fn markdown_formatting_with_collapse(
    source: &str,
    start: i32,
    end: i32,
    table_heights: &HashMap<String, i32>,
    media_heights: &HashMap<String, i32>,
    link_color_hex: &str,
    note_dir: Option<&Path>,
    workspace_dir: Option<&Path>,
    tracker: &mut OccurrenceTracker,
    collapse_tracker: &mut HeadingCollapseTracker,
    reading: Option<&ReadingSpans>,
    links: &[(Range<usize>, String)],
    search: Option<&SearchState>,
) -> (
    MarkdownFormatting,
    Vec<RenderedTable>,
    Vec<RenderedMedia>,
    Vec<RenderedListMarker>,
    Vec<RenderedHeading>,
    Vec<RenderedCodeBlock>,
) {
    let selection = if reading.is_some() {
        None
    } else {
        byte_offset(source, start)
            .zip(byte_offset(source, end))
            .map(|(start, end)| start..end)
    };
    let mut ranges = MarkdownFormatting::default();
    let mut rendered_tables = Vec::new();
    let mut rendered_media = Vec::new();
    let mut rendered_list_markers = Vec::new();
    let mut rendered_headings = Vec::new();
    let mut rendered_code_blocks = Vec::new();
    let position = |byte| source[..byte].encode_utf16().count() as i32;
    let utf16_range = |range: Range<usize>| position(range.start)..position(range.end);
    let spans = document_spans(source);

    let sections = heading_sections(source, &spans.headings);
    collapse_tracker.reconcile(source, &sections);
    let collapsed_byte_ranges = collapsed_body_ranges(&sections, &collapse_tracker.collapsed_ids);
    for collapsed in &collapsed_byte_ranges {
        let range = utf16_range(collapsed.clone());
        ranges.collapsed_ranges.extend([range.start, range.end]);
    }

    for (idx, code_block) in spans.code_blocks.iter().enumerate() {
        if is_range_hidden_by_collapse(&code_block.source, &collapsed_byte_ranges) {
            continue;
        }
        let block_utf16 = utf16_range(code_block.source.clone());
        let opening_utf16 = utf16_range(code_block.opening_fence_line.clone());
        let opening_active = selection
            .as_ref()
            .is_some_and(|sel| code_block.is_opening_fence_active(sel));
        let (has_closing_fence, closing_start, closing_end, closing_active) =
            if let Some(closing) = &code_block.closing_fence_line {
                let closing_utf16 = utf16_range(closing.clone());
                let active = selection
                    .as_ref()
                    .is_some_and(|sel| code_block.is_closing_fence_active(sel));
                (true, closing_utf16.start, closing_utf16.end, active)
            } else {
                (false, -1, -1, false)
            };

        ranges.code_blocks.push(CodeBlockFormat {
            has_card: true,
            start: block_utf16.start,
            end: block_utf16.end,
            opening_start: opening_utf16.start,
            opening_end: opening_utf16.end,
            opening_active,
            closing_start,
            closing_end,
            closing_active,
        });

        ranges.add_code_highlighting(code_block, source, position(code_block.content.start));

        rendered_code_blocks.push(RenderedCodeBlock {
            key: format!("c{idx}"),
            start: block_utf16.start,
            end: block_utf16.end,
            opening_start: opening_utf16.start,
            opening_end: opening_utf16.end,
            opening_active,
            has_closing_fence,
            closing_start,
            closing_end,
            closing_active,
            language: code_block.language.clone(),
            canonical_language: code_block.canonical_language(),
            display_language: code_block.display_language(),
        });
    }

    let search_match_ranges = search.map(SearchState::all_visible_byte_ranges);
    let search_active_ranges = search.map(SearchState::active_visible_byte_ranges);
    let table_search = search.and_then(|s| {
        if s.matches.is_empty() {
            return None;
        }
        Some(TableSearchHighlight {
            match_ranges: search_match_ranges.as_deref().unwrap_or(&[]),
            active_ranges: search_active_ranges.as_deref().unwrap_or(&[]),
            match_bg: &s.match_bg_css,
            active_bg: &s.active_bg_css,
            active_fg: &s.active_fg_css,
        })
    });

    for (idx, table) in spans.tables.iter().enumerate() {
        if is_range_hidden_by_collapse(&table.source, &collapsed_byte_ranges) {
            continue;
        }
        let key = format!("t{idx}");
        let rendered_height = table_heights.get(&key).copied().unwrap_or(0);
        let range = utf16_range(table.source.clone());
        let header_range = utf16_range(table.header.source.clone());
        let delim_range = utf16_range(table.delimiter.clone());

        // Keep tables rendered as interactive visual grids rather than switching to raw syntax.
        ranges.tables.push(TableBlockFormat {
            start: range.start,
            end: range.end,
            header_start: header_range.start,
            header_end: header_range.end,
            delimiter_start: delim_range.start,
            delimiter_end: delim_range.end,
            active: false,
            rendered_height,
        });

        rendered_tables.push(build_rendered_table(
            source,
            table,
            &spans,
            key,
            range,
            link_color_hex,
            &position,
            links,
            table_search.as_ref(),
        ));
    }

    let mut media_spans = spans.media.clone();
    if let Some(reading) = reading {
        media_spans.extend(
            reading
                .inline_media
                .iter()
                .filter(|media| {
                    !spans
                        .tables
                        .iter()
                        .any(|table| table.source.contains(&media.source.start))
                })
                .cloned(),
        );
        media_spans.sort_by_key(|media| media.source.start);
    }
    let occurrence_ids = tracker.assign_ids(source, &media_spans);
    let mut inline_reservations: HashMap<i32, usize> = HashMap::new();
    for (media, occurrence_id) in media_spans.iter().zip(occurrence_ids) {
        if is_range_hidden_by_collapse(&media.paragraph, &collapsed_byte_ranges) {
            continue;
        }
        let is_wiki = media.syntax == MediaSyntax::Wiki;
        let inline = reading.is_some()
            && source[media.paragraph.clone()].trim() != &source[media.source.clone()];
        let active = inline
            || selection
                .as_ref()
                .is_some_and(|selection| media.is_active(selection));
        let resolved_path =
            resolve_local_media_path(&media.reference, is_wiki, note_dir, workspace_dir);

        if reading.is_none() && (active || resolved_path.is_none()) {
            if let Some(target) = media.editable_target().map(&utf16_range) {
                let is_missing = resolved_path.is_none()
                    && is_missing_local_media(&media.reference, is_wiki, note_dir, workspace_dir);
                if is_missing {
                    ranges.broken_links.extend([target.start, target.end]);
                } else {
                    ranges.links.extend([target.start, target.end]);
                }
            }
            ranges.add_markers(true, media.delimiters().into_iter().map(&utf16_range));
        }

        let resolved = resolved_path
            .as_deref()
            .and_then(|path| Some((local_media_info(path)?, file_freshness_key(path)?)));
        let ((file_url, file_name, is_video), freshness_key) = match resolved {
            Some(info) => info,
            None if reading.is_some() => (
                remote_media_info(&media.reference).unwrap_or_default(),
                String::new(),
            ),
            None => continue,
        };

        let src_range = utf16_range(media.source.clone());
        let para_range = utf16_range(media.paragraph.clone());
        let preview_height = media_heights
            .get(&occurrence_id)
            .copied()
            .unwrap_or(if reading.is_some() { 30 } else { 0 });
        if inline {
            ranges.add_markers(false, [src_range.clone()]);
        }

        let (reserved_height, top_margin, bottom_margin) = if preview_height > 0 {
            if active {
                let bottom = MEDIA_REVEALED_GAP + preview_height + MEDIA_BOTTOM_PADDING;
                (bottom, if inline { 0 } else { MEDIA_TOP_PADDING }, bottom)
            } else {
                (preview_height, MEDIA_TOP_PADDING, MEDIA_BOTTOM_PADDING)
            }
        } else {
            (0, 0, 0)
        };

        let mut stack_offset = 0;
        if reserved_height > 0 {
            if let Some(index) = inline_reservations
                .get(&para_range.start)
                .copied()
                .filter(|_| inline)
            {
                let block = &mut ranges.media[index];
                stack_offset = block.bottom_margin - MEDIA_REVEALED_GAP;
                block.bottom_margin += preview_height + MEDIA_BOTTOM_PADDING;
                block.reserved_height = block.bottom_margin;
            } else {
                if inline {
                    inline_reservations.insert(para_range.start, ranges.media.len());
                }
                ranges.media.push(MediaBlockFormat {
                    start: para_range.start,
                    end: para_range.end,
                    active,
                    reserved_height,
                    top_margin,
                    bottom_margin,
                });
            }
        }

        rendered_media.push(RenderedMedia {
            occurrence_id,
            start: src_range.start,
            end: src_range.end,
            paragraph_start: para_range.start,
            paragraph_end: para_range.end,
            active,
            is_wiki,
            is_video,
            reference: media.reference.clone(),
            file_url,
            file_name,
            freshness_key,
            alt: media.alt.clone(),
            uuid: media.uuid.clone().unwrap_or_default(),
            reserved_height,
            stack_offset,
            requested_width: media.requested_width.unwrap_or(0.0),
        });
    }

    // Compute uniform gutter width per list container so multi-digit ordered items
    // (e.g. `1.`..`12.`) align their content column cleanly.
    let mut list_gutter_widths: HashMap<usize, i32> = HashMap::new();
    for item in &spans.list_items {
        let width = match item.kind {
            ListKind::Bullet { .. } | ListKind::Task { .. } => LIST_BASE_GUTTER,
            ListKind::Ordered { number, .. } => {
                let digits = number.to_string().len() as i32;
                LIST_BASE_GUTTER + (digits - 1).max(0) * LIST_EXTRA_DIGIT_WIDTH
            }
        };
        list_gutter_widths
            .entry(item.list_id)
            .and_modify(|existing| *existing = (*existing).max(width))
            .or_insert(width);
    }

    let mut item_left_margins: Vec<i32> = Vec::with_capacity(spans.list_items.len());
    for item in &spans.list_items {
        let parent_margin = item
            .parent_index
            .and_then(|p| item_left_margins.get(p).copied())
            .unwrap_or(0);
        let gutter = list_gutter_widths
            .get(&item.list_id)
            .copied()
            .unwrap_or(LIST_BASE_GUTTER);
        let left_margin = parent_margin + gutter;
        item_left_margins.push(left_margin);

        if is_range_hidden_by_collapse(&item.line, &collapsed_byte_ranges) {
            continue;
        }

        let raw_active = selection
            .as_ref()
            .is_some_and(|sel| item.is_raw_marker_active(sel));
        let prefix_utf16 = utf16_range(item.prefix());
        let line_utf16 = utf16_range(item.line.clone());

        if raw_active {
            ranges.add_markers(true, [prefix_utf16]);
        } else {
            ranges.add_markers(false, [prefix_utf16]);
            let content_start_utf16 = position(item.content.start);
            let separator_pos = if content_start_utf16 > line_utf16.start {
                content_start_utf16 - 1
            } else {
                -1
            };
            ranges.list_blocks.push(ListBlockFormat {
                start: line_utf16.start,
                end: line_utf16.end,
                left_margin,
                separator_pos,
            });
            rendered_list_markers.push(RenderedListMarker {
                line_start: line_utf16.start,
                content_start: content_start_utf16,
                depth: i32::from(item.depth),
                is_ordered: item.is_ordered(),
                is_task: item.is_task(),
                is_checked: item.is_checked(),
                label: item.formatted_marker(),
                gutter_width: gutter,
            });
        }

        if item.is_checked() && !item.content.is_empty() {
            let content_utf16 = utf16_range(item.content.clone());
            ranges
                .checked_tasks
                .extend([content_utf16.start, content_utf16.end]);
        }

        for cont in &item.continuation_lines {
            let cont_raw_active = selection
                .as_ref()
                .is_some_and(|sel| cont.is_raw_indent_active(sel));
            let cont_line_utf16 = utf16_range(cont.line.clone());
            if cont_raw_active {
                ranges.add_markers(true, [utf16_range(cont.indent.clone())]);
            } else if !raw_active {
                let indent_utf16 = utf16_range(cont.indent.clone());
                let separator_pos = if indent_utf16.end > indent_utf16.start {
                    indent_utf16.end - 1
                } else {
                    -1
                };
                ranges.add_markers(false, [indent_utf16]);
                ranges.list_blocks.push(ListBlockFormat {
                    start: cont_line_utf16.start,
                    end: cont_line_utf16.end,
                    left_margin,
                    separator_pos,
                });
            }
            if item.is_checked() && cont.indent.end < cont.line.end {
                let cont_content_utf16 = utf16_range(cont.indent.end..cont.line.end);
                ranges
                    .checked_tasks
                    .extend([cont_content_utf16.start, cont_content_utf16.end]);
            }
        }
    }

    for (heading, section) in spans.headings.iter().zip(sections.iter()) {
        if is_range_hidden_by_collapse(&heading.source, &collapsed_byte_ranges) {
            continue;
        }
        let visible = selection
            .as_ref()
            .is_some_and(|selection| heading.is_active(selection));
        let range = utf16_range(heading.source.clone());
        ranges.add_heading(heading, visible, &utf16_range);

        if section.is_collapsible() {
            rendered_headings.push(RenderedHeading {
                key: section.id.key(),
                heading_index: section.heading_index as i32,
                level: i32::from(section.level),
                start: range.start,
                end: range.end,
                content_start: position(section.content.start),
                trailing_end: position(section.trailing_end(source, visible)),
                body_start: position(section.body.start),
                body_end: position(section.body.end),
                collapsed: collapse_tracker.collapsed_ids.contains(&section.id),
                title: section.id.text.clone(),
            });
        }
    }

    // Horizontal rules: drawn as a line unless the caret is on them, in which case
    // the raw `---` is shown as syntax. Reading mode adds its own.
    if reading.is_none() {
        for rule in &spans.rules {
            if is_range_hidden_by_collapse(rule, &collapsed_byte_ranges) {
                continue;
            }
            let range = utf16_range(rule.clone());
            let active = selection
                .as_ref()
                .is_some_and(|selection| range_is_active(rule, selection));
            if active {
                ranges.add_markers(true, [range]);
                continue;
            }
            ranges.add_rule(range);
        }
    }

    // Inline code: monospace body with hidden backticks, or the whole span with its
    // backticks shown as syntax while the caret is in it. Reading mode adds its own.
    if reading.is_none() {
        for code in &spans.inline_code {
            if is_range_hidden_by_collapse(code, &collapsed_byte_ranges) {
                continue;
            }
            let markup = &source[code.clone()];
            let opening = markup.bytes().take_while(|&b| b == b'`').count();
            let closing = markup.bytes().rev().take_while(|&b| b == b'`').count();
            let markers = [
                utf16_range(code.start..code.start + opening),
                utf16_range(code.end - closing..code.end),
            ];
            let visible = selection
                .as_ref()
                .is_some_and(|selection| range_is_active(code, selection));
            let styled = if visible {
                utf16_range(code.clone())
            } else {
                utf16_range(code.start + opening..code.end - closing)
            };
            ranges.inline_code.extend([styled.start, styled.end]);
            ranges.add_markers(visible, markers);
        }
    }

    for span in &spans.inlines {
        let visible = selection
            .as_ref()
            .is_some_and(|selection| span.is_active(selection));
        ranges.add_emphasis(span, visible, &utf16_range);
    }

    for link in &spans.links {
        let visible = selection
            .as_ref()
            .is_some_and(|selection| link.is_active(selection));
        let styled_range = if visible {
            ranges.add_markers(true, link.delimiters().map(utf16_range));
            link.editable_url()
        } else {
            ranges.add_markers(false, link.markers().into_iter().map(utf16_range));
            Some(link.label.clone())
        };
        if let Some(styled_range) = styled_range.map(utf16_range) {
            ranges.links.extend([styled_range.start, styled_range.end]);
        }
    }
    if let Some(reading) = reading {
        apply_reading_formatting(source, reading, &mut ranges);
    }

    // Blockquotes: `>` markers are hidden except on lines touched by the caret or selection.
    // Reading mode hides its own.
    for quote in &spans.quotes {
        let range = utf16_range(quote.source.clone());
        if ranges.is_collapsed_at(range.start) {
            continue;
        }
        ranges.reading_decorations.push(ReadingDecoration {
            kind: "quote".to_string(),
            start: range.start,
            end: range.end,
            depth: quote.depth as i32,
        });
    }
    if reading.is_none() {
        for marker in &spans.quote_markers {
            if is_range_hidden_by_collapse(marker, &collapsed_byte_ranges) {
                continue;
            }
            let line = source_line_range(source, marker.clone());
            let visible = selection
                .as_ref()
                .is_some_and(|selection| range_is_active(&line, selection));
            ranges.add_markers(visible, [utf16_range(marker.clone())]);
        }
    }
    ranges.math = spans
        .math
        .into_iter()
        .filter(|math| {
            let start = position(math.source.start);
            !spans
                .tables
                .iter()
                .any(|table| table.source.contains(&math.source.start))
                && !media_spans
                    .iter()
                    .any(|media| media.source.contains(&math.source.start))
                && !ranges
                    .collapsed_ranges
                    .chunks_exact(2)
                    .any(|range| (range[0]..range[1]).contains(&start))
        })
        .map(|math| {
            let active = selection
                .as_ref()
                .is_some_and(|selection| math.is_active(selection));
            (math, active)
        })
        .collect();
    (
        ranges,
        rendered_tables,
        rendered_media,
        rendered_list_markers,
        rendered_headings,
        rendered_code_blocks,
    )
}

#[allow(clippy::too_many_arguments)]
pub fn build_rendered_table(
    source: &str,
    table: &TableSpan,
    spans: &DocumentSpans,
    key: String,
    utf16_range: Range<i32>,
    link_color_hex: &str,
    position: &impl Fn(usize) -> i32,
    links: &[(Range<usize>, String)],
    search: Option<&TableSearchHighlight<'_>>,
) -> RenderedTable {
    let cols = table.column_count();
    let row_count = 1 + table.rows.len();
    let mut cells = Vec::with_capacity(row_count * cols);
    for (row_idx, row) in table.all_rows().enumerate() {
        for col_idx in 0..cols {
            let (html, raw_text, plain_text) = match row.cells.get(col_idx) {
                Some(cell) => (
                    render_cell_html_with_search(
                        source,
                        cell,
                        spans,
                        link_color_hex,
                        links,
                        search,
                    ),
                    unescape_cell_text(&source[cell.content.clone()]),
                    render_cell_plain_text(source, cell, spans),
                ),
                None => (String::new(), String::new(), String::new()),
            };
            let edit_position = position(row.cell_edit_offset(col_idx));
            cells.push(RenderedCell {
                row: row_idx as i32,
                col: col_idx as i32,
                is_header: row.is_header,
                html,
                raw_text,
                plain_text,
                edit_position,
            });
        }
    }
    RenderedTable {
        key,
        start: utf16_range.start,
        end: utf16_range.end,
        columns: cols as i32,
        row_count: row_count as i32,
        cells,
    }
}

#[allow(clippy::too_many_arguments)]
pub fn markdown_formatting_with_overlays(
    source: &str,
    start: i32,
    end: i32,
    table_heights: &HashMap<String, i32>,
    media_heights: &HashMap<String, i32>,
    link_color_hex: &str,
    note_dir: Option<&Path>,
    workspace_dir: Option<&Path>,
    tracker: &mut OccurrenceTracker,
) -> (
    MarkdownFormatting,
    Vec<RenderedTable>,
    Vec<RenderedMedia>,
    Vec<RenderedListMarker>,
) {
    let mut collapse = HeadingCollapseTracker::default();
    let (ranges, tables, media, list_markers, _, _) = markdown_formatting_with_collapse(
        source,
        start,
        end,
        table_heights,
        media_heights,
        link_color_hex,
        note_dir,
        workspace_dir,
        tracker,
        &mut collapse,
        None,
        &[],
        None,
    );
    (ranges, tables, media, list_markers)
}

pub fn markdown_formatting(source: &str, start: i32, end: i32) -> MarkdownFormatting {
    let mut tracker = OccurrenceTracker::default();
    markdown_formatting_with_overlays(
        source,
        start,
        end,
        &HashMap::new(),
        &HashMap::new(),
        "#1a73e8",
        None,
        None,
        &mut tracker,
    )
    .0
}

pub fn markdown_formatting_with_tables(
    source: &str,
    start: i32,
    end: i32,
    table_heights: &HashMap<String, i32>,
    link_color_hex: &str,
) -> (MarkdownFormatting, Vec<RenderedTable>) {
    let mut tracker = OccurrenceTracker::default();
    let (fmt, tables, _, _) = markdown_formatting_with_overlays(
        source,
        start,
        end,
        table_heights,
        &HashMap::new(),
        link_color_hex,
        None,
        None,
        &mut tracker,
    );
    (fmt, tables)
}

// -----------------------------------------------------------------------------
// Pure-Rust EditorSession
// -----------------------------------------------------------------------------

type SourceFormattingCacheKey = (String, Option<PathBuf>, Option<PathBuf>);

/// Stateful, toolkit-independent Markdown editor session owning occurrence
/// tracking, heading collapse persistence, in-document search, math render
/// caching, and UTF-16 presentation computation.
#[derive(Default, Debug)]
pub struct EditorSession {
    source_formatting: Option<(SourceFormattingCacheKey, MarkdownFormatting)>,
    reading_spans: Option<(String, ParsedReadingSpans)>,
    math_cache: MathRenderCache,
    media_tracker: OccurrenceTracker,
    heading_collapse: HeadingCollapseTracker,
    search_state: SearchState,
    note_path: Option<PathBuf>,
    workspace_dir: Option<PathBuf>,
}

impl EditorSession {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn with_collapse_store_path(store_path: Option<PathBuf>) -> Self {
        Self {
            heading_collapse: HeadingCollapseTracker::new(store_path),
            ..Default::default()
        }
    }

    pub fn with_storage(paths: &StoragePaths) -> Self {
        Self::with_collapse_store_path(Some(paths.heading_collapse_path.clone()))
    }

    pub fn note_path(&self) -> Option<&Path> {
        self.note_path.as_deref()
    }

    pub fn note_dir(&self) -> Option<&Path> {
        self.note_path.as_deref().and_then(Path::parent)
    }

    pub fn workspace_dir(&self) -> Option<&Path> {
        self.workspace_dir.as_deref()
    }

    pub fn set_workspace_dir(&mut self, workspace_dir: Option<PathBuf>) {
        self.workspace_dir = workspace_dir;
        self.source_formatting = None;
    }

    pub fn heading_collapse(&self) -> &HeadingCollapseTracker {
        &self.heading_collapse
    }

    pub fn heading_collapse_mut(&mut self) -> &mut HeadingCollapseTracker {
        &mut self.heading_collapse
    }

    pub fn search_state(&self) -> &SearchState {
        &self.search_state
    }

    pub fn reset_media_state(&mut self) {
        self.media_tracker.reset();
    }

    pub fn invalidate_formatting_cache(&mut self) {
        self.source_formatting = None;
    }

    pub fn set_note_path(&mut self, path: Option<PathBuf>) {
        let key = path.as_deref().map(normalize_note_key);
        self.note_path = path;
        self.heading_collapse.set_note_key(key);
    }

    pub fn bind_note_path(&mut self, path: Option<PathBuf>) {
        let key = path.as_deref().map(normalize_note_key);
        self.note_path = path;
        self.heading_collapse.bind_note_key(key);
    }

    pub fn relocate_note_path(&mut self, old_path: Option<PathBuf>, new_path: Option<PathBuf>) {
        let old_key = old_path.as_deref().map(normalize_note_key);
        let new_key = new_path.as_deref().map(normalize_note_key);
        self.note_path = new_path;
        self.heading_collapse.relocate_note_key(old_key, new_key);
    }

    pub fn set_note_key(&mut self, key: Option<String>) {
        self.heading_collapse.set_note_key(key);
    }

    pub fn bind_note_key(&mut self, key: Option<String>) {
        self.heading_collapse.bind_note_key(key);
    }

    pub fn relocate_note_key(&mut self, old_key: Option<String>, new_key: Option<String>) {
        self.heading_collapse.relocate_note_key(old_key, new_key);
    }

    fn parsed_reading_spans<'a>(
        cache: &'a mut Option<(String, ParsedReadingSpans)>,
        source: &str,
    ) -> &'a ParsedReadingSpans {
        if cache.as_ref().is_some_and(|(cached, _)| cached != source) {
            *cache = None;
        }
        &cache
            .get_or_insert_with(|| (source.to_owned(), collect_link_targets(source)))
            .1
    }

    /// Computes or returns cached source-mode syntax formatting.
    pub fn update_source_formatting(
        &mut self,
        source: &str,
        note_dir: Option<&Path>,
        workspace_dir: Option<&Path>,
    ) -> &MarkdownFormatting {
        let needs_rebuild = self.source_formatting.as_ref().is_none_or(
            |((cached_src, cached_note, cached_ws), _)| {
                cached_src != source
                    || cached_note.as_deref() != note_dir
                    || cached_ws.as_deref() != workspace_dir
            },
        );
        if needs_rebuild {
            let formatting = source_markdown_formatting(source, note_dir, workspace_dir);
            self.source_formatting = Some((
                (
                    source.to_owned(),
                    note_dir.map(Path::to_path_buf),
                    workspace_dir.map(Path::to_path_buf),
                ),
                formatting,
            ));
        }
        &self.source_formatting.as_ref().unwrap().1
    }

    /// Computes a full live-preview or reading-mode presentation snapshot.
    pub fn update_live_presentation(&mut self, req: PresentationRequest<'_>) -> EditorPresentation {
        self.source_formatting = None;
        let spans = &Self::parsed_reading_spans(&mut self.reading_spans, req.source).spans;
        let (
            mut formatting,
            tables,
            media,
            list_markers,
            headings,
            code_blocks,
        ) = markdown_formatting_with_collapse(
            req.source,
            req.selection_start,
            req.selection_end,
            req.table_heights,
            req.media_heights,
            req.link_color_hex,
            req.note_dir,
            req.workspace_dir,
            &mut self.media_tracker,
            &mut self.heading_collapse,
            req.reading_mode.then_some(spans),
            &spans.links,
            self.search_state.active.then_some(&self.search_state),
        );
        let math = self.math_cache.format(
            req.source,
            &mut formatting,
            req.math_size,
            req.math_ink_color,
            req.text_width,
            req.device_pixel_ratio,
        );
        EditorPresentation {
            formatting,
            math,
            tables,
            media,
            list_markers,
            headings,
            code_blocks,
        }
    }

    pub fn paragraph_focus_range(
        &mut self,
        source: &str,
        start: i32,
        end: i32,
    ) -> Option<(i32, i32)> {
        if start < 0 || start > end {
            return None;
        }
        let (byte_start, byte_end) = byte_offset(source, start).zip(byte_offset(source, end))?;
        let spans = &Self::parsed_reading_spans(&mut self.reading_spans, source).spans;
        let range = spans.focus_range(source, byte_start..byte_end);
        let utf16_start = source[..range.start].encode_utf16().count() as i32;
        let utf16_end = utf16_start + source[range].encode_utf16().count() as i32;
        Some((utf16_start, utf16_end))
    }

    pub fn link_at_position(&mut self, source: &str, utf16_position: i32) -> Option<String> {
        let parsed = Self::parsed_reading_spans(&mut self.reading_spans, source);
        parsed
            .links
            .iter()
            .find(|(range, _)| range.contains(&utf16_position))
            .map(|(_, url)| url.clone())
    }

    pub fn media_link_at_position(
        &mut self,
        source: &str,
        utf16_position: i32,
        note_dir: Option<&Path>,
        workspace_dir: Option<&Path>,
        allow_remote_media: bool,
    ) -> Option<ResolvedMediaLink> {
        let parsed = Self::parsed_reading_spans(&mut self.reading_spans, source);
        let link = parsed
            .media_links
            .iter()
            .find(|link| link.range.contains(&utf16_position))?;
        resolve_media_link(link, note_dir, workspace_dir, allow_remote_media)
    }

    pub fn document_outline(&self, source: &str) -> Vec<OutlineEntryUtf16> {
        collect_document_outline_utf16(source, &self.heading_collapse.collapsed_ids)
    }

    pub fn toggle_heading_collapse(
        &mut self,
        source: &str,
        heading_index: i32,
        selection_start: i32,
        selection_end: i32,
    ) -> Option<ToggleHeadingUtf16Outcome> {
        let heading_index = usize::try_from(heading_index).ok()?;
        let (norm_start, norm_end) = if selection_start <= selection_end {
            (selection_start, selection_end)
        } else {
            (selection_end, selection_start)
        };
        let selection = byte_offset(source, norm_start)
            .zip(byte_offset(source, norm_end))
            .map(|(s, e)| s..e);
        let outcome = self
            .heading_collapse
            .toggle(source, heading_index, selection)?;
        Some(ToggleHeadingUtf16Outcome {
            collapsed: outcome.collapsed,
            move_cursor_to: outcome
                .move_cursor_to
                .map_or(-1, |byte| utf16_offset(source, byte)),
            body_start: utf16_offset(source, outcome.body_start),
            body_end: utf16_offset(source, outcome.body_end),
        })
    }

    pub fn collapsed_arrow_target(&self, source: &str, position: i32, direction: &str) -> i32 {
        if self.heading_collapse.collapsed_ids.is_empty() {
            return -1;
        }
        let dir = match direction {
            "left" => CollapseArrowDirection::Left,
            "right" => CollapseArrowDirection::Right,
            "up" => CollapseArrowDirection::Up,
            "down" => CollapseArrowDirection::Down,
            _ => return -1,
        };
        let Some(byte_pos) = byte_offset(source, position) else {
            return -1;
        };
        let spans = document_spans(source);
        let sections = heading_sections(source, &spans.headings);
        match collapsed_arrow_target(
            source,
            &sections,
            &self.heading_collapse.collapsed_ids,
            byte_pos,
            dir,
        ) {
            Some(target) => utf16_offset(source, target),
            None => -1,
        }
    }

    pub fn repair_collapsed_caret(
        &self,
        source: &str,
        position: i32,
        previous_position: i32,
    ) -> i32 {
        if self.heading_collapse.collapsed_ids.is_empty() {
            return -1;
        }
        if !self.heading_collapse.has_synced_source(source) {
            // A text edit is in flight and has not been reconciled yet; never snap
            // the caret against stale collapse state during an edit.
            return -1;
        }
        let Some(byte_pos) = byte_offset(source, position) else {
            return -1;
        };
        let prev_byte = if previous_position >= 0 {
            byte_offset(source, previous_position)
        } else {
            None
        };
        let spans = document_spans(source);
        let sections = heading_sections(source, &spans.headings);
        match repair_collapsed_caret(
            source,
            &sections,
            &self.heading_collapse.collapsed_ids,
            byte_pos,
            prev_byte,
        ) {
            Some(target) => utf16_offset(source, target),
            None => -1,
        }
    }

    pub fn reconcile_collapsed_state(&mut self, source: &str) -> bool {
        if self.heading_collapse.collapsed_ids.is_empty() {
            return false;
        }
        let spans = document_spans(source);
        let sections = heading_sections(source, &spans.headings);
        self.heading_collapse.reconcile(source, &sections)
    }

    pub fn expand_headings_for_range(&mut self, source: &str, start: i32, end: i32) -> bool {
        if self.heading_collapse.collapsed_ids.is_empty() {
            return false;
        }
        let (start, end) = if start <= end {
            (start, end)
        } else {
            (end, start)
        };
        let Some(byte_start) = byte_offset(source, start) else {
            return false;
        };
        let byte_end = byte_offset(source, end).unwrap_or(byte_start);
        let spans = document_spans(source);
        let sections = heading_sections(source, &spans.headings);
        let before = self.heading_collapse.collapsed_ids.len();
        self.heading_collapse
            .expand_for_selection(source.len(), &sections, &(byte_start..byte_end));
        self.heading_collapse.collapsed_ids.len() != before
    }

    pub fn table_arrow_entry(
        &self,
        source: &str,
        position: i32,
        direction: &str,
    ) -> Option<TableArrowEntryUtf16> {
        let dir = match direction {
            "up" => ArrowDirection::Up,
            "down" => ArrowDirection::Down,
            "left" => ArrowDirection::Left,
            "right" => ArrowDirection::Right,
            _ => return None,
        };
        let byte_pos = byte_offset(source, position)?;
        let entry = table_arrow_entry(source, byte_pos, dir)?;
        let spans = document_spans(source);
        let sections = heading_sections(source, &spans.headings);
        let collapsed = collapsed_body_ranges(&sections, &self.heading_collapse.collapsed_ids);
        let visible_table_index =
            visible_table_index_for_raw(&spans.tables, &collapsed, entry.table_index)?;
        Some(TableArrowEntryUtf16 {
            table_index: visible_table_index as i32,
            row: entry.row as i32,
            col: entry.col as i32,
            at_end: entry.at_end,
        })
    }

    pub fn cell_at_position(
        &self,
        source: &str,
        position: i32,
    ) -> Option<TableCellPositionUtf16> {
        let byte_pos = byte_offset(source, position)?;
        let spans = document_spans(source);
        let sections = heading_sections(source, &spans.headings);
        let collapsed = collapsed_body_ranges(&sections, &self.heading_collapse.collapsed_ids);
        let mut visible_idx = 0i32;
        for table in &spans.tables {
            if is_range_hidden_by_collapse(&table.source, &collapsed) {
                continue;
            }
            if let Some(loc) = table.location_at(source, byte_pos) {
                let (row, col) = match loc {
                    TableLocation::Header(c) => (0i32, c as i32),
                    TableLocation::Delimiter(c) => (0i32, c as i32),
                    TableLocation::Body { row, col } => ((row + 1) as i32, col as i32),
                };
                return Some(TableCellPositionUtf16 {
                    table_index: visible_idx,
                    row,
                    col,
                });
            }
            visible_idx += 1;
        }
        None
    }

    pub fn prepare_live_preview(
        &mut self,
        source: &str,
        start: i32,
        end: i32,
    ) -> Option<LivePreviewTableSelection> {
        let (start, end) = byte_offset(source, start).zip(byte_offset(source, end))?;
        let selection = start.min(end)..start.max(end);
        let spans = document_spans(source);
        let sections = heading_sections(source, &spans.headings);
        self.heading_collapse.reconcile(source, &sections);
        self.heading_collapse
            .expand_for_selection(source.len(), &sections, &selection);

        let collapsed = collapsed_body_ranges(&sections, &self.heading_collapse.collapsed_ids);
        let tables = spans
            .tables
            .iter()
            .filter(|table| !is_range_hidden_by_collapse(&table.source, &collapsed));
        for (index, table) in tables.enumerate() {
            if selection.start < table.source.start || selection.end > table.source.end {
                continue;
            }
            for (row_index, row) in table.all_rows().enumerate() {
                for (col_index, cell) in row.cells.iter().enumerate() {
                    if selection.start < cell.content.start || selection.end > cell.content.end {
                        continue;
                    }
                    let offsets = table_cell_offsets(&source[cell.content.clone()]);
                    let to_cell = |byte| {
                        let raw = source[cell.content.start..byte].encode_utf16().count() as i32;
                        offsets
                            .iter()
                            .rev()
                            .find(|(offset, _)| *offset <= raw)
                            .map_or(0, |(_, editable)| *editable)
                    };
                    return Some(LivePreviewTableSelection {
                        table_index: index as i32,
                        row: row_index as i32,
                        col: col_index as i32,
                        start: to_cell(start),
                        end: to_cell(end),
                    });
                }
            }
        }
        None
    }

    // -------------------------------------------------------------------------
    // In-document search & replace
    // -------------------------------------------------------------------------

    #[allow(clippy::too_many_arguments)]
    pub fn update_search(
        &mut self,
        source: &str,
        query: &str,
        options: SearchOptions,
        reading_mode: bool,
        anchor_pos: i32,
        preserve_active: bool,
        auto_expand: bool,
        match_bg_css: String,
        active_bg_css: String,
        active_fg_css: String,
    ) -> SearchResponse {
        let result = if reading_mode {
            find_reading_matches(source, query, options)
        } else {
            find_matches(source, query, options)
        };

        let prev_active_byte = self
            .search_state
            .active_index
            .and_then(|idx| self.search_state.matches.get(idx))
            .map(|m| m.range.start);
        let prev_had_table_matches = self.search_state.had_table_matches;

        let target_byte = if preserve_active {
            prev_active_byte.or_else(|| byte_offset(source, anchor_pos))
        } else {
            byte_offset(source, anchor_pos)
        };
        let active_index = select_match_index(&result.matches, target_byte);

        self.search_state.active = true;
        self.search_state.query = query.to_owned();
        self.search_state.options = options;
        self.search_state.reading_mode = reading_mode;
        self.search_state.matches = result.matches;
        self.search_state.active_index = active_index;
        self.search_state.error = result.error;
        self.search_state.match_bg_css = match_bg_css;
        self.search_state.active_bg_css = active_bg_css;
        self.search_state.active_fg_css = active_fg_css;

        let expanded = if auto_expand {
            expand_collapsed_for_active_match(source, &mut self.heading_collapse, &self.search_state)
        } else {
            false
        };
        build_search_response(
            source,
            &mut self.search_state,
            &self.heading_collapse,
            prev_had_table_matches,
            expanded,
            None,
        )
    }

    pub fn navigate_search(
        &mut self,
        source: &str,
        delta: i32,
        match_bg_css: String,
        active_bg_css: String,
        active_fg_css: String,
    ) -> SearchResponse {
        let prev_had_table_matches = self.search_state.had_table_matches;
        let count = self.search_state.matches.len();
        if count == 0 {
            self.search_state.active_index = None;
            return build_search_response(
                source,
                &mut self.search_state,
                &self.heading_collapse,
                prev_had_table_matches,
                false,
                None,
            );
        }

        let current = self.search_state.active_index.unwrap_or(0) as isize;
        let step = delta as isize;
        let next = (current + step).rem_euclid(count as isize) as usize;
        self.search_state.active_index = Some(next);
        self.search_state.match_bg_css = match_bg_css;
        self.search_state.active_bg_css = active_bg_css;
        self.search_state.active_fg_css = active_fg_css;

        let expanded = expand_collapsed_for_active_match(
            source,
            &mut self.heading_collapse,
            &self.search_state,
        );
        build_search_response(
            source,
            &mut self.search_state,
            &self.heading_collapse,
            prev_had_table_matches,
            expanded,
            None,
        )
    }

    pub fn clear_search(&mut self) -> bool {
        let had_table = self.search_state.had_table_matches;
        self.search_state.reset();
        had_table
    }

    /// Computes the UTF-16 edit and next-match anchor byte for replacing the active search match.
    pub fn compute_replace_active_match(
        &self,
        source: &str,
        replacement: &str,
    ) -> Option<(Utf16TextEdit, usize)> {
        if !self.search_state.active
            || self.search_state.reading_mode
            || self.search_state.query.is_empty()
        {
            return None;
        }
        let active_idx = self.search_state.active_index?;
        let edit = replace_match(
            source,
            &self.search_state.query,
            replacement,
            self.search_state.options,
            active_idx,
        )?;
        let next_anchor_byte = edit.range.start + edit.replacement.len();
        Some((utf16_edit_from_core(source, edit), next_anchor_byte))
    }

    /// Recomputes search matches after the frontend applied [`Self::compute_replace_active_match`].
    pub fn finish_replace_active_match(
        &mut self,
        new_source: &str,
        next_anchor_byte: usize,
        match_bg_css: String,
        active_bg_css: String,
        active_fg_css: String,
    ) -> SearchResponse {
        let result = find_matches(
            new_source,
            &self.search_state.query,
            self.search_state.options,
        );
        let next_index = select_match_index(&result.matches, Some(next_anchor_byte));

        let prev_had_table_matches = self.search_state.had_table_matches;
        self.search_state.matches = result.matches;
        self.search_state.active_index = next_index;
        self.search_state.error = result.error;
        self.search_state.match_bg_css = match_bg_css;
        self.search_state.active_bg_css = active_bg_css;
        self.search_state.active_fg_css = active_fg_css;

        let expanded = expand_collapsed_for_active_match(
            new_source,
            &mut self.heading_collapse,
            &self.search_state,
        );
        build_search_response(
            new_source,
            &mut self.search_state,
            &self.heading_collapse,
            prev_had_table_matches,
            expanded,
            Some(1),
        )
    }

    /// Computes the UTF-16 edit and replacement count for replacing all search matches.
    pub fn compute_replace_all_matches(
        &self,
        source: &str,
        replacement: &str,
    ) -> Option<(Utf16TextEdit, usize)> {
        if !self.search_state.active
            || self.search_state.reading_mode
            || self.search_state.query.is_empty()
        {
            return None;
        }
        let (edit, replaced_count) = replace_all_matches(
            source,
            &self.search_state.query,
            replacement,
            self.search_state.options,
        )?;
        Some((utf16_edit_from_core(source, edit), replaced_count))
    }

    /// Recomputes search matches after the frontend applied [`Self::compute_replace_all_matches`].
    pub fn finish_replace_all_matches(
        &mut self,
        new_source: &str,
        replaced_count: usize,
        match_bg_css: String,
        active_bg_css: String,
        active_fg_css: String,
    ) -> SearchResponse {
        let result = find_matches(
            new_source,
            &self.search_state.query,
            self.search_state.options,
        );
        let next_index = (!result.matches.is_empty()).then_some(0);

        let prev_had_table_matches = self.search_state.had_table_matches;
        self.search_state.matches = result.matches;
        self.search_state.active_index = next_index;
        self.search_state.error = result.error;
        self.search_state.match_bg_css = match_bg_css;
        self.search_state.active_bg_css = active_bg_css;
        self.search_state.active_fg_css = active_fg_css;

        build_search_response(
            new_source,
            &mut self.search_state,
            &self.heading_collapse,
            prev_had_table_matches,
            false,
            Some(replaced_count as i32),
        )
    }
}

#[cfg(test)]
mod tests {
    use std::collections::{HashMap, HashSet};

    use super::{
        byte_offset, collect_document_media_sequence, collect_document_outline_utf16,
        collect_link_targets, collect_utf16_ranges, context_menu_selection_utf16,
        cut_paragraph_utf16, duplicate_paragraph_utf16, expand_collapsed_for_active_match,
        find_media_link_at_position, heading_tap_position, insert_line_utf16, markdown_formatting,
        markdown_formatting_with_collapse, markdown_formatting_with_overlays,
        markdown_formatting_with_tables, move_paragraph_utf16, note_link_destination,
        parse_keyed_heights, select_match_index, source_markdown_formatting, table_cell_offsets,
        text_edit_utf16, toggle_format_utf16, visible_table_index_for_raw, EditorSession,
        HeadingCollapseTracker, HeadingFormat, OccurrenceTracker, PresentationRequest, SearchState,
        Utf16TextEdit, MEDIA_BOTTOM_PADDING, MEDIA_REVEALED_GAP, MEDIA_TOP_PADDING,
    };
    use crate::{
        collapsed_body_ranges, document_spans, find_matches, format_table, heading_sections,
        insert_table, list_enter, math::MathRenderCache, reading_spans, toggle_checkbox_at_line,
        toggle_list,
        workspace::{collect_document_attachments, format_file_size},
        InlineFormat, LineInsertPosition, ListToggleKind, ParagraphDuplicateDirection,
        ParagraphMoveDirection, SearchOptions, SyntaxTokenKind,
    };

    #[test]
    fn live_horizontal_rules_render_until_the_caret_enters_them() {
        let source = "Above\n\n---\n\nBelow\n\nTitle\n---\n";
        let rule = (7, 10);

        let formatting = markdown_formatting(source, 0, 0);
        let rules: Vec<_> = formatting
            .reading_decorations
            .iter()
            .filter(|decoration| decoration.kind == "rule")
            .map(|decoration| (decoration.start, decoration.end))
            .collect();
        // The setext underline belongs to a heading, not a rule.
        assert_eq!(rules, vec![rule]);
        let block = formatting
            .media
            .iter()
            .find(|block| (block.start, block.end) == rule)
            .expect("rule reserves a collapsed block");
        assert!(!block.active);
        assert!(block.reserved_height > 0);

        let formatting = markdown_formatting(source, 8, 8);
        assert!(formatting.reading_decorations.is_empty());
        assert!(formatting.media.is_empty());
        assert!(formatting.revealed.chunks_exact(2).any(|r| (r[0], r[1]) == rule));
    }

    #[test]
    fn live_blockquotes_hide_markers_except_on_the_caret_line() {
        let source = "Mission 🌿:\n> **Our mission**\n> > nested\n\nAfter\n\n# Folded\n> secret\n";
        let text = |ranges: &[i32]| -> Vec<&str> {
            ranges
                .chunks_exact(2)
                .map(|r| {
                    &source[byte_offset(source, r[0]).unwrap()..byte_offset(source, r[1]).unwrap()]
                })
                .collect()
        };
        let quotes = |formatting: &super::MarkdownFormatting| -> Vec<(String, i32)> {
            formatting
                .reading_decorations
                .iter()
                .filter(|decoration| decoration.kind == "quote")
                .map(|d| (text(&[d.start, d.end])[0].to_string(), d.depth))
                .collect()
        };
        let expected = vec![
            ("> **Our mission**\n> > nested".to_string(), 0),
            ("> > nested".to_string(), 1),
            ("> secret".to_string(), 0),
        ];

        let formatting = markdown_formatting(source, 0, 0);
        assert_eq!(quotes(&formatting), expected);
        let hidden = text(&formatting.hidden);
        assert_eq!(hidden.iter().filter(|marker| **marker == "> ").count(), 2);
        assert!(hidden.contains(&"> > "));
        assert!(text(&formatting.revealed).is_empty());

        // The caret reveals its own line only; the quote stays decorated.
        let caret = super::utf16_offset(source, source.find("mission**").unwrap());
        let formatting = markdown_formatting(source, caret, caret);
        assert_eq!(quotes(&formatting), expected);
        assert!(text(&formatting.revealed).contains(&"> "));
        assert!(text(&formatting.hidden).contains(&"> > "));

        // Quotes in collapsed sections aren't drawn.
        let mut session = EditorSession::new();
        session.toggle_heading_collapse(source, 0, 0, 0).unwrap();
        let heights = HashMap::new();
        for reading_mode in [false, true] {
            let presentation = session.update_live_presentation(PresentationRequest {
                source,
                selection_start: 0,
                selection_end: 0,
                reading_mode,
                table_heights: &heights,
                media_heights: &heights,
                link_color_hex: "#000000",
                note_dir: None,
                workspace_dir: None,
                math_size: 16.0,
                math_ink_color: "#000000",
                text_width: 400.0,
                device_pixel_ratio: 1.0,
            });
            assert_eq!(quotes(&presentation.formatting), expected[..2]);
        }

        let formatting = source_markdown_formatting(source, None, None);
        assert!(formatting.hidden.is_empty() && formatting.reading_decorations.is_empty());
        assert!(text(&formatting.revealed).contains(&"> > "));
    }

    #[test]
    fn reading_mode_keeps_markup_hidden_during_selection_and_reserves_rendered_blocks() {
        let source = concat!(
            "# Reading 😀\n\n",
            "**Bold** and `code` with [a link][target].\n\n",
            "[target]: https://example.com\n\n",
            "$$\n\\frac{1}{2}\n$$\n\n",
            "before ![image](missing.png) after\n",
        );
        let spans = reading_spans(source);
        let mut tracker = OccurrenceTracker::default();
        let mut collapse = HeadingCollapseTracker::default();
        let (mut formatting, _, media, _, _, _) = markdown_formatting_with_collapse(
            source,
            0,
            source.encode_utf16().count() as i32,
            &HashMap::new(),
            &HashMap::new(),
            "#000000",
            None,
            None,
            &mut tracker,
            &mut collapse,
            Some(&spans),
            &spans.links,
            None,
        );
        let hidden: Vec<&str> = formatting
            .hidden
            .chunks_exact(2)
            .map(|r| {
                &source[byte_offset(source, r[0]).unwrap()..byte_offset(source, r[1]).unwrap()]
            })
            .collect();
        assert!(formatting.revealed.is_empty());
        assert!(hidden.contains(&"# "));
        assert!(hidden.contains(&"**"));
        assert!(hidden.contains(&"`"));
        assert!(hidden.contains(&"][target]"));
        assert!(hidden.contains(&"![image](missing.png)"));
        assert_eq!(formatting.collapsed_ranges.len(), 2);
        let pictures = MathRenderCache::default().format(
            source,
            &mut formatting,
            16.0,
            "#000000",
            400.0,
            1.0,
        );
        assert_eq!(pictures.len(), 1);
        assert_eq!(formatting.media.len(), 2);
        assert_eq!(media.len(), 1);
        assert_eq!(media[0].alt, "image");
        assert!(media[0].active);
    }

    #[test]
    fn source_mode_styles_markdown_without_hiding_syntax_or_reserving_overlay_space() {
        let source = concat!(
            "# Title\n\n",
            "😀 **bold** _italic_ ==mark== ~~strike~~ ``inline ` code`` [label](https://example.com)\n\n",
            "- [x] done\n\n",
            "![alt](image.png)\n\n![[video.mov]]\n\n",
            "| Table | Cell |\n| --- | --- |\n| one | two |\n\n",
            "```rust\nlet value = 2;\n```\n",
        );
        let formatting = source_markdown_formatting(source, None, None);
        let text_ranges = |ranges: &[i32]| -> Vec<&str> {
            ranges
                .chunks_exact(2)
                .map(|range| {
                    let start = byte_offset(source, range[0]).unwrap();
                    let end = byte_offset(source, range[1]).unwrap();
                    &source[start..end]
                })
                .collect()
        };

        assert_eq!(formatting.headings[0].level, 1);
        assert_eq!(text_ranges(&formatting.bold), ["bold"]);
        assert_eq!(text_ranges(&formatting.italic), ["italic"]);
        assert_eq!(text_ranges(&formatting.highlight), ["mark"]);
        assert_eq!(text_ranges(&formatting.strikethrough), ["strike"]);
        assert_eq!(text_ranges(&formatting.inline_code), ["``inline ` code``"]);
        assert_eq!(text_ranges(&formatting.checked_tasks), ["done"]);
        assert_eq!(
            text_ranges(&formatting.links),
            ["label", "https://example.com"]
        );
        assert_eq!(
            text_ranges(&formatting.broken_links),
            ["image.png", "video.mov"]
        );

        let markers = text_ranges(&formatting.revealed);
        for marker in ["# ", "**", "_", "==", "~~", "``", "](", "- [x] ", "|", "![["] {
            assert!(markers.contains(&marker), "missing marker {marker:?}");
        }
        let block = &formatting.code_blocks[0];
        assert!(block.opening_active && block.closing_active && !block.has_card);
        assert!(!formatting.syntax_tokens.is_empty());
        assert!(formatting.hidden.is_empty());
        assert!(formatting.collapsed_ranges.is_empty());
        assert!(formatting.list_blocks.is_empty());
        assert!(formatting.tables.is_empty());
        assert!(formatting.media.is_empty());
    }

    #[test]
    fn resolves_only_link_labels_and_destinations() {
        let source =
            "📝 [site](https://example.com) www.youtube.com. https://youtube.com `https://example.org`";
        let parsed = collect_link_targets(source);
        let targets: Vec<_> = parsed
            .links
            .iter()
            .map(|(range, url)| {
                let start = byte_offset(source, range.start).unwrap();
                let end = byte_offset(source, range.end).unwrap();
                (&source[start..end], url.as_str())
            })
            .collect();
        assert_eq!(
            targets,
            [
                ("site", "https://example.com"),
                ("https://example.com", "https://example.com"),
                ("www.youtube.com", "https://www.youtube.com"),
                ("https://youtube.com", "https://youtube.com"),
            ]
        );
    }

    #[test]
    fn live_preview_styles_inline_code_and_reveals_backticks_at_the_caret() {
        let source = "Use `code` and ``a ` b`` here.";
        let inactive = markdown_formatting(source, 0, 0);
        assert_eq!(inactive.inline_code, [5, 9, 17, 22]);
        assert_eq!(inactive.hidden, [4, 5, 9, 10, 15, 17, 22, 24]);
        assert!(inactive.revealed.is_empty());

        let active = markdown_formatting(source, 6, 6);
        assert_eq!(active.inline_code, [4, 10, 17, 22]);
        assert_eq!(active.revealed, [4, 5, 9, 10]);
        assert_eq!(active.hidden, [15, 17, 22, 24]);
    }

    #[test]
    fn keeps_autolinks_styled_when_revealing_angle_brackets() {
        let source = "<https://example.com> www.example.com";
        let active = markdown_formatting(source, 4, 4);
        assert_eq!(active.links, [1, 20, 22, 37]);
        assert_eq!(active.revealed, [0, 1, 20, 21]);
        assert!(active.hidden.is_empty());

        let bare_active = markdown_formatting(source, 25, 25);
        assert_eq!(bare_active.links, active.links);
        assert_eq!(bare_active.hidden, active.revealed);
        assert!(bare_active.revealed.is_empty());
    }

    #[test]
    fn reveals_link_syntax_independently_of_inline_markers() {
        let source = "📝 [*one*](a(b)) [two](b)";
        let inactive = markdown_formatting(source, 0, 0);
        assert_eq!(inactive.links, [4, 9, 18, 21]);
        assert_eq!(inactive.hidden, [4, 5, 8, 9, 3, 4, 9, 16, 17, 18, 21, 25]);

        let destination_active = markdown_formatting(source, 13, 13);
        assert_eq!(destination_active.links, [11, 15, 18, 21]);
        assert_eq!(destination_active.revealed, [3, 4, 9, 11, 15, 16]);
        assert_eq!(destination_active.hidden, [4, 5, 8, 9, 17, 18, 21, 25]);

        let label_selected = markdown_formatting(source, 6, 7);
        assert_eq!(label_selected.revealed, [4, 5, 8, 9, 3, 4, 9, 11, 15, 16]);
        assert_eq!(label_selected.links, [11, 15, 18, 21]);
        assert_eq!(label_selected.italic, inactive.italic);
    }

    #[test]
    fn reveals_heading_and_inline_markers_independently() {
        let source = "📝\n## A *title* ##\nBody";
        let inactive = markdown_formatting(source, 0, 0);
        assert_eq!(
            inactive.headings,
            [HeadingFormat {
                start: 3,
                end: 18,
                level: 2,
                top_margin: 14,
                bottom_margin: 6,
            }]
        );
        assert_eq!(inactive.italic, [9, 14]);
        assert_eq!(inactive.hidden, [3, 6, 15, 18, 8, 9, 14, 15]);

        let heading_active = markdown_formatting(source, 7, 7);
        assert_eq!(heading_active.revealed, [3, 6, 15, 18]);
        assert_eq!(heading_active.hidden, [8, 9, 14, 15]);

        let inline_selected = markdown_formatting(source, 10, 11);
        assert_eq!(inline_selected.revealed, inactive.hidden);
        assert!(inline_selected.hidden.is_empty());
        assert_eq!(inline_selected.headings, inactive.headings);
        assert_eq!(inline_selected.italic, inactive.italic);
    }

    #[test]
    fn table_cell_selection_offsets_preserve_escaped_markup_and_unicode() {
        let raw = r"😀\|<br />`<br>`";
        assert_eq!(
            table_cell_offsets(raw),
            vec![
                (0, 0),
                (2, 2),
                (4, 3),
                (10, 4),
                (11, 5),
                (12, 6),
                (13, 7),
                (14, 8),
                (15, 9),
                (16, 10)
            ]
        );
    }

    #[test]
    fn keeps_tables_rendered_as_interactive_grids_with_utf16_offsets() {
        let source = "📝 Intro\n\n| Name | Role |\n| --- | --- |\n| **Ada** | Eng |\n\nAfter";
        let table_start_utf16 = source[..source.find('|').unwrap()].encode_utf16().count() as i32;
        let heights = parse_keyed_heights("t0=104");

        let (fmt, rendered) = markdown_formatting_with_tables(source, 0, 0, &heights, "#0066cc");
        assert_eq!(fmt.tables.len(), 1);
        assert!(!fmt.tables[0].active);
        assert_eq!(fmt.tables[0].start, table_start_utf16);
        assert_eq!(fmt.tables[0].rendered_height, 104);

        assert_eq!(rendered.len(), 1);
        assert_eq!(rendered[0].key, "t0");
        assert_eq!(rendered[0].columns, 2);
        assert_eq!(rendered[0].row_count, 2);
        assert_eq!(rendered[0].cells.len(), 4);
        assert_eq!(rendered[0].cells[0].html, "Name");
        assert_eq!(rendered[0].cells[0].raw_text, "Name");
        assert_eq!(rendered[0].cells[0].plain_text, "Name");
        assert!(rendered[0].cells[0].is_header);
        assert_eq!(rendered[0].cells[2].html, "<b>Ada</b>");
        assert_eq!(rendered[0].cells[2].raw_text, "**Ada**");
        assert_eq!(rendered[0].cells[2].plain_text, "Ada");
        assert!(!rendered[0].cells[2].is_header);

        // Even when selection is inside the table, it stays rendered (no switch to raw syntax mode).
        let ada_pos = rendered[0].cells[2].edit_position;
        let (inside_fmt, inside_rendered) =
            markdown_formatting_with_tables(source, ada_pos, ada_pos, &HashMap::new(), "#0066cc");
        assert!(!inside_fmt.tables[0].active);
        assert_eq!(inside_rendered.len(), 1);
    }

    #[test]
    fn converts_table_edits_to_utf16_positions() {
        let source = "📝\n| a | b |\n| - | - |\n| 1 | 2 |";
        let edit = text_edit_utf16(source, 5, 5, format_table).unwrap();
        assert_eq!(edit.start, 3);
        assert!(edit.replacement.contains("| --- | --- |"));

        let inserted = text_edit_utf16("📝", 2, 2, |s, sel| insert_table(s, sel, 2, 1)).unwrap();
        assert_eq!(inserted.start, 2);
        assert_eq!(inserted.end, 2);
        assert_eq!(inserted.selection_start, 6);
        assert_eq!(inserted.selection_end, 14);
    }

    #[test]
    fn taps_in_heading_prefix_land_at_the_start_of_the_title() {
        let source = "# First\n📝\n##\tSecond ##\n# ###\n##\n#tag";
        for (tap, expected) in [
            (0, 2),
            (1, 2),
            (2, 2),
            (5, 5),
            (11, 14),
            (13, 14),
            (20, 20),
            (24, 24),
            (30, 30),
            (33, 33),
        ] {
            assert_eq!(
                heading_tap_position(source, tap, 8..8),
                expected,
                "tap at {tap}"
            );
        }
    }

    #[test]
    fn taps_in_visible_heading_prefix_allow_editing_the_hashes() {
        let source = "# First\n📝\n## Second";
        assert_eq!(heading_tap_position(source, 0, 4..4), 0);
        assert_eq!(heading_tap_position(source, 11, 15..15), 11);
        assert_eq!(heading_tap_position(source, 12, 15..17), 12);
        assert_eq!(heading_tap_position(source, 12, 4..4), 14);
        assert_eq!(heading_tap_position(source, 0, 15..15), 2);
    }

    #[test]
    fn converts_utf16_positions_without_splitting_surrogates() {
        let text = "📝e\u{301}";
        assert_eq!(byte_offset(text, 0), Some(0));
        assert_eq!(byte_offset(text, 1), None);
        assert_eq!(byte_offset(text, 2), Some(4));
        assert_eq!(byte_offset(text, 3), Some(5));
        assert_eq!(byte_offset(text, 4), Some(7));
        assert_eq!(byte_offset(text, 5), None);
        assert_eq!(byte_offset(text, -1), None);
    }

    #[test]
    fn reveals_only_selected_bold_markers_and_keeps_the_content_bold() {
        let source = "📝 **one** and __two__";
        let inactive = markdown_formatting(source, 0, 0);
        assert_eq!(inactive.bold, [5, 8, 17, 20]);
        assert!(inactive.italic.is_empty());
        assert_eq!(inactive.hidden, [3, 5, 8, 10, 15, 17, 20, 22]);
        let active = markdown_formatting(source, 6, 6);
        assert_eq!(active.bold, inactive.bold);
        assert_eq!(active.revealed, [3, 5, 8, 10]);
        assert_eq!(active.hidden, [15, 17, 20, 22]);
        assert!(markdown_formatting(source, 6, 18).hidden.is_empty());
    }

    #[test]
    fn reveals_nested_emphasis_independently() {
        let source = "📝 ***one* two** and _three_";
        let inactive = markdown_formatting(source, 0, 0);
        assert_eq!(inactive.bold, [5, 14]);
        assert_eq!(inactive.italic, [6, 9, 22, 27]);
        assert!(inactive.revealed.is_empty());
        assert_eq!(inactive.hidden, [3, 5, 14, 16, 5, 6, 9, 10, 21, 22, 27, 28]);
        assert_eq!(
            markdown_formatting(source, 11, 11).hidden,
            [5, 6, 9, 10, 21, 22, 27, 28]
        );
        let nested_active = markdown_formatting(source, 7, 7);
        assert_eq!(nested_active.hidden, [21, 22, 27, 28]);
        assert_eq!(nested_active.revealed, [3, 5, 14, 16, 5, 6, 9, 10]);
        assert!(markdown_formatting(source, 7, 23).hidden.is_empty());
    }

    #[test]
    fn reveals_highlight_and_strikethrough_markers_without_removing_styles() {
        let source = "📝 ==one ~~two~~== and ~~three~~";
        let inactive = markdown_formatting(source, 0, 0);
        assert_eq!(inactive.highlight, [5, 16]);
        assert_eq!(inactive.strikethrough, [11, 14, 25, 30]);
        assert_eq!(
            inactive.hidden,
            [3, 5, 16, 18, 9, 11, 14, 16, 23, 25, 30, 32]
        );

        let outer_active = markdown_formatting(source, 6, 6);
        assert_eq!(outer_active.hidden, [9, 11, 14, 16, 23, 25, 30, 32]);
        assert_eq!(outer_active.revealed, [3, 5, 16, 18]);

        let nested_active = markdown_formatting(source, 12, 12);
        assert_eq!(nested_active.highlight, inactive.highlight);
        assert_eq!(nested_active.strikethrough, inactive.strikethrough);
        assert_eq!(nested_active.hidden, [23, 25, 30, 32]);
        assert_eq!(nested_active.revealed, [3, 5, 16, 18, 9, 11, 14, 16]);
        assert!(markdown_formatting(source, 12, 26).hidden.is_empty());
    }

    #[test]
    fn converts_bold_and_italic_edits_to_utf16_positions() {
        let source = "📝 cafe\u{301} world";
        let bold = toggle_format_utf16(source, 3, 8, InlineFormat::Bold).unwrap();
        assert_eq!(
            bold,
            Utf16TextEdit {
                start: 3,
                end: 8,
                replacement: "**cafe\u{301}**".into(),
                selection_start: 5,
                selection_end: 10,
            }
        );

        let italic_source = "📝 *cafe\u{301}* world";
        let unwrap = toggle_format_utf16(italic_source, 9, 4, InlineFormat::Italic).unwrap();
        assert_eq!(
            unwrap,
            Utf16TextEdit {
                start: 3,
                end: 10,
                replacement: "cafe\u{301}".into(),
                selection_start: 3,
                selection_end: 8,
            }
        );

        assert_eq!(toggle_format_utf16(source, 1, 1, InlineFormat::Bold), None);
    }

    #[test]
    fn converts_insert_line_edits_to_utf16_positions() {
        let source = "📝 cafe\u{301}\nsecond\n📝 end";

        assert_eq!(
            insert_line_utf16(source, 4, 4, LineInsertPosition::Below),
            Some(Utf16TextEdit {
                start: 8,
                end: 8,
                replacement: "\n".into(),
                selection_start: 9,
                selection_end: 9,
            })
        );
        assert_eq!(
            insert_line_utf16(source, 4, 4, LineInsertPosition::Above),
            Some(Utf16TextEdit {
                start: 0,
                end: 0,
                replacement: "\n".into(),
                selection_start: 0,
                selection_end: 0,
            })
        );

        assert_eq!(
            insert_line_utf16(source, 19, 10, LineInsertPosition::Below),
            Some(Utf16TextEdit {
                start: 22,
                end: 22,
                replacement: "\n".into(),
                selection_start: 23,
                selection_end: 23,
            })
        );
        assert_eq!(
            insert_line_utf16(source, 19, 10, LineInsertPosition::Above),
            Some(Utf16TextEdit {
                start: 9,
                end: 9,
                replacement: "\n".into(),
                selection_start: 9,
                selection_end: 9,
            })
        );

        assert_eq!(
            insert_line_utf16(source, 1, 1, LineInsertPosition::Below),
            None
        );
        assert_eq!(
            insert_line_utf16(source, 17, 17, LineInsertPosition::Above),
            None
        );
    }

    #[test]
    fn converts_cut_paragraph_edits_to_utf16_positions() {
        let source = "📝 cafe\u{301}\nsecond\n📝 end";

        assert_eq!(
            cut_paragraph_utf16(source, 4),
            Some((
                Utf16TextEdit {
                    start: 0,
                    end: 9,
                    replacement: String::new(),
                    selection_start: 0,
                    selection_end: 0,
                },
                "📝 cafe\u{301}\n".into(),
            ))
        );

        assert_eq!(
            cut_paragraph_utf16(source, 12),
            Some((
                Utf16TextEdit {
                    start: 9,
                    end: 16,
                    replacement: String::new(),
                    selection_start: 9,
                    selection_end: 9,
                },
                "second\n".into(),
            ))
        );

        assert_eq!(
            cut_paragraph_utf16(source, 19),
            Some((
                Utf16TextEdit {
                    start: 15,
                    end: 22,
                    replacement: String::new(),
                    selection_start: 15,
                    selection_end: 15,
                },
                "📝 end\n".into(),
            ))
        );

        assert_eq!(cut_paragraph_utf16(source, 1), None);
        assert_eq!(cut_paragraph_utf16(source, 17), None);
        assert_eq!(cut_paragraph_utf16("", 0), None);
    }

    #[test]
    fn converts_move_paragraph_edits_to_utf16_positions() {
        let source = "first\n📝 cafe\u{301}\nlast";

        let down = move_paragraph_utf16(source, 9, 14, ParagraphMoveDirection::Down).unwrap();
        assert_eq!(
            down,
            Utf16TextEdit {
                start: 6,
                end: 19,
                replacement: "last\n📝 cafe\u{301}".into(),
                selection_start: 14,
                selection_end: 19,
            }
        );

        let up = move_paragraph_utf16(source, 14, 9, ParagraphMoveDirection::Up).unwrap();
        assert_eq!(
            up,
            Utf16TextEdit {
                start: 0,
                end: 15,
                replacement: "📝 cafe\u{301}\nfirst\n".into(),
                selection_start: 3,
                selection_end: 8,
            }
        );

        let last_up = move_paragraph_utf16(source, 19, 19, ParagraphMoveDirection::Up).unwrap();
        assert_eq!(
            last_up,
            Utf16TextEdit {
                start: 6,
                end: 19,
                replacement: "last\n📝 cafe\u{301}".into(),
                selection_start: 10,
                selection_end: 10,
            }
        );

        assert_eq!(
            move_paragraph_utf16(source, 0, 0, ParagraphMoveDirection::Up),
            None
        );
        assert_eq!(
            move_paragraph_utf16(source, 19, 19, ParagraphMoveDirection::Down),
            None
        );
        assert_eq!(
            move_paragraph_utf16(source, 7, 7, ParagraphMoveDirection::Up),
            None
        );
        assert_eq!(
            move_paragraph_utf16("", 0, 0, ParagraphMoveDirection::Up),
            None
        );
    }

    #[test]
    fn converts_duplicate_paragraph_edits_to_utf16_positions() {
        let source = "first\n📝 cafe\u{301}\nlast";

        assert_eq!(
            duplicate_paragraph_utf16(source, 9, 14, ParagraphDuplicateDirection::Down),
            Some(Utf16TextEdit {
                start: 14,
                end: 14,
                replacement: "\n📝 cafe\u{301}".into(),
                selection_start: 18,
                selection_end: 23,
            })
        );

        assert_eq!(
            duplicate_paragraph_utf16(source, 14, 9, ParagraphDuplicateDirection::Up),
            Some(Utf16TextEdit {
                start: 6,
                end: 6,
                replacement: "📝 cafe\u{301}\n".into(),
                selection_start: 9,
                selection_end: 14,
            })
        );

        assert_eq!(
            duplicate_paragraph_utf16(source, 19, 19, ParagraphDuplicateDirection::Down),
            Some(Utf16TextEdit {
                start: 19,
                end: 19,
                replacement: "\nlast".into(),
                selection_start: 24,
                selection_end: 24,
            })
        );

        assert_eq!(
            duplicate_paragraph_utf16(source, 9, 17, ParagraphDuplicateDirection::Down),
            Some(Utf16TextEdit {
                start: 19,
                end: 19,
                replacement: "\n📝 cafe\u{301}\nlast".into(),
                selection_start: 23,
                selection_end: 31,
            })
        );

        assert_eq!(
            duplicate_paragraph_utf16(source, 7, 7, ParagraphDuplicateDirection::Up),
            None
        );
        assert_eq!(
            duplicate_paragraph_utf16(source, 0, 99, ParagraphDuplicateDirection::Down),
            None
        );
    }

    #[test]
    fn converts_context_menu_selections_to_utf16_positions() {
        let source = "📝 **cafe\u{301}** and world";
        let len = source.encode_utf16().count() as i32;
        let cafe_start = source[..source.find("cafe").unwrap()]
            .encode_utf16()
            .count() as i32;
        let cafe_end = cafe_start + "cafe\u{301}".encode_utf16().count() as i32;
        let world_start = source[..source.find("world").unwrap()]
            .encode_utf16()
            .count() as i32;
        let world_end = world_start + 5;

        assert_eq!(
            context_menu_selection_utf16(source, 0, 0, len, len, false, true, cafe_start + 2),
            Some((cafe_start, cafe_end))
        );
        assert_eq!(
            context_menu_selection_utf16(source, 0, 0, len, len, false, true, cafe_start - 2),
            Some((cafe_start, cafe_end))
        );
        assert_eq!(
            context_menu_selection_utf16(source, 0, 0, len, len, true, true, cafe_start + 2),
            Some((cafe_start, cafe_end))
        );
        assert_eq!(
            context_menu_selection_utf16(source, 0, 0, len, len, true, true, cafe_start - 2),
            Some((cafe_start - 2, cafe_start - 2))
        );
        assert_eq!(
            context_menu_selection_utf16(
                source,
                cafe_start,
                world_end,
                cafe_start,
                world_end,
                false,
                true,
                world_start + 1
            ),
            Some((cafe_start, world_end))
        );
        assert_eq!(
            context_menu_selection_utf16(
                source,
                cafe_start,
                cafe_end,
                cafe_start,
                cafe_end,
                false,
                true,
                world_start + 2
            ),
            Some((world_start, world_end))
        );
        assert_eq!(
            context_menu_selection_utf16(
                source,
                cafe_start,
                cafe_end,
                cafe_start,
                cafe_end,
                false,
                false,
                len
            ),
            Some((len, len))
        );
        assert_eq!(
            context_menu_selection_utf16(source, 0, 0, 0, 0, false, true, 1),
            None
        );
    }

    #[test]
    fn links_notes_relative_to_the_note_folder_or_by_file_url() {
        use std::{
            fs,
            time::{SystemTime, UNIX_EPOCH},
        };

        let stamp = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let dir = std::env::temp_dir().join(format!("notes_core_editor_note_link_{stamp}"));
        fs::create_dir_all(dir.join("Daily")).unwrap();
        fs::create_dir_all(dir.join("Projects/Q1 plans")).unwrap();
        let target = dir.join("Projects/Q1 plans/Road map.md");
        fs::write(&target, b"# Road map").unwrap();

        let daily = dir.join("Daily");
        assert_eq!(
            note_link_destination(Some(&daily), &target).as_deref(),
            Some("../Projects/Q1 plans/Road map.md")
        );
        assert_eq!(
            note_link_destination(Some(&dir), &target).as_deref(),
            Some("Projects/Q1 plans/Road map.md")
        );
        let unsaved = note_link_destination(None, &target).unwrap();
        assert!(unsaved.starts_with("file:///"));
        assert!(unsaved.ends_with("/Projects/Q1 plans/Road map.md"));

        fs::remove_dir_all(&dir).ok();
    }

    #[test]
    fn tracks_stable_media_occurrence_ids_and_utf16_ranges_across_edits() {
        use std::{
            fs,
            time::{SystemTime, UNIX_EPOCH},
        };

        let stamp = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let dir = std::env::temp_dir().join(format!("notes_core_editor_media_{stamp}"));
        fs::create_dir_all(&dir).unwrap();
        let img = dir.join("photo.png");
        fs::write(&img, b"fake").unwrap();

        let mut tracker = OccurrenceTracker::default();
        let source1 = "📝 Intro\n\n![[photo.png]]\n\n![[photo.png]]\n\nAfter";
        let (_, _, media1, _) = markdown_formatting_with_overlays(
            source1,
            0,
            0,
            &HashMap::new(),
            &HashMap::new(),
            "#0066cc",
            Some(&dir),
            Some(&dir),
            &mut tracker,
        );
        assert_eq!(media1.len(), 2);
        assert_ne!(media1[0].occurrence_id, media1[1].occurrence_id);
        let first_id = media1[0].occurrence_id.clone();
        let second_id = media1[1].occurrence_id.clone();
        assert!(!media1[0].active);
        assert!(!media1[1].active);
        let expected_start = source1[..source1.find("![[").unwrap()]
            .encode_utf16()
            .count() as i32;
        assert_eq!(media1[0].start, expected_start);

        let source2 = "📝 Longer intro line\n\n![[photo.png]]\n\n![[photo.png]]\n\nAfter";
        let mut heights = HashMap::new();
        heights.insert(first_id.clone(), 200);
        heights.insert(second_id.clone(), 200);

        let first_embed_utf16 = source2[..source2.find("![[").unwrap()]
            .encode_utf16()
            .count() as i32;
        let (fmt2, _, media2, _) = markdown_formatting_with_overlays(
            source2,
            first_embed_utf16 + 3,
            first_embed_utf16 + 3,
            &HashMap::new(),
            &heights,
            "#0066cc",
            Some(&dir),
            Some(&dir),
            &mut tracker,
        );
        assert_eq!(media2.len(), 2);
        assert_eq!(media2[0].occurrence_id, first_id);
        assert_eq!(media2[1].occurrence_id, second_id);
        assert!(media2[0].active);
        assert!(!media2[1].active);
        assert_eq!(fmt2.media.len(), 2);
        assert!(fmt2.media[0].active);
        assert_eq!(fmt2.media[0].reserved_height, 220);
        assert_eq!(fmt2.media[0].top_margin, 12);
        assert_eq!(fmt2.media[0].bottom_margin, 220);
        assert!(!fmt2.media[1].active);
        assert_eq!(fmt2.media[1].reserved_height, 200);
        assert_eq!(fmt2.media[1].top_margin, 12);
        assert_eq!(fmt2.media[1].bottom_margin, 12);

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn classifies_supported_video_extensions_in_rendered_media() {
        use std::{
            fs,
            time::{SystemTime, UNIX_EPOCH},
        };

        let stamp = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let dir = std::env::temp_dir().join(format!("notes_core_editor_video_{stamp}"));
        fs::create_dir_all(&dir).unwrap();
        for name in [
            "clip.mp4",
            "demo.MOV",
            "old.avi",
            "movie.mkv",
            "apple.m4v",
            "web.webm",
            "still.png",
        ] {
            fs::write(dir.join(name), b"data").unwrap();
        }

        let source = "\
![Demo](clip.mp4)\n\n\
![[demo.MOV|320]]\n\n\
![[old.avi]]\n\n\
![[movie.mkv]]\n\n\
![[apple.m4v]]\n\n\
![[web.webm]]\n\n\
![Photo](still.png)";

        let mut tracker = OccurrenceTracker::default();
        let (_, _, media, _) = markdown_formatting_with_overlays(
            source,
            0,
            0,
            &HashMap::new(),
            &HashMap::new(),
            "#0066cc",
            Some(&dir),
            Some(&dir),
            &mut tracker,
        );
        assert_eq!(media.len(), 7);
        for item in &media[..6] {
            assert!(item.is_video, "expected video for {}", item.file_name);
        }
        assert!(!media[6].is_video);

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn hides_all_syntax_when_unfocused() {
        use std::{
            fs,
            time::{SystemTime, UNIX_EPOCH},
        };

        let stamp = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let dir = std::env::temp_dir().join(format!("notes_core_editor_unfocused_{stamp}"));
        fs::create_dir_all(&dir).unwrap();
        fs::write(dir.join("photo.png"), b"data").unwrap();

        let source = "# Heading\n\n- Bullet item\n1. Numbered item\n\n**Bold** *italic* ==mark== ~~strike~~ [link](https://example.com)\n\n![Photo](photo.png)";
        let mut tracker = OccurrenceTracker::default();
        let (fmt, _, media, list_markers) = markdown_formatting_with_overlays(
            source,
            -1,
            -1,
            &HashMap::new(),
            &HashMap::new(),
            "#0066cc",
            Some(&dir),
            Some(&dir),
            &mut tracker,
        );

        assert!(
            fmt.revealed.is_empty(),
            "expected no revealed markers when unfocused"
        );
        assert!(
            !fmt.hidden.is_empty(),
            "expected syntax markers to be hidden when unfocused"
        );
        assert_eq!(
            list_markers.len(),
            2,
            "expected bullet and numbered markers rendered when unfocused"
        );
        assert_eq!(media.len(), 1);
        assert!(
            !media[0].active,
            "expected media source to be collapsed when unfocused"
        );

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn renders_list_markers_indentation_and_raw_marker_reveal_in_utf16() {
        let source = "- 📝 One\n  - Nested\n\n1. First\n10. Tenth";
        let mut tracker = OccurrenceTracker::default();
        let (fmt, _, _, markers) = markdown_formatting_with_overlays(
            source,
            2,
            2,
            &HashMap::new(),
            &HashMap::new(),
            "#0066cc",
            None,
            None,
            &mut tracker,
        );
        assert_eq!(markers.len(), 4);
        assert!(!markers[0].is_ordered);
        assert_eq!(markers[0].content_start, 2);
        assert_eq!(markers[0].depth, 0);
        assert_eq!(markers[1].depth, 1);
        assert_eq!(fmt.list_blocks[0].left_margin, 24);
        assert_eq!(fmt.list_blocks[0].separator_pos, 1);
        assert_eq!(fmt.list_blocks[1].left_margin, 48);
        assert_eq!(fmt.list_blocks[1].separator_pos, 12);
        assert!(markers[2].is_ordered);
        assert_eq!(markers[2].label, "1.");
        assert_eq!(markers[2].gutter_width, 32);
        assert_eq!(markers[3].label, "10.");
        assert_eq!(markers[3].gutter_width, 32);
        assert_eq!(fmt.list_blocks[2].left_margin, 32);
        assert_eq!(fmt.list_blocks[3].left_margin, 32);

        let (empty_fmt, _, _, empty_markers) = markdown_formatting_with_overlays(
            "- ",
            2,
            2,
            &HashMap::new(),
            &HashMap::new(),
            "#0066cc",
            None,
            None,
            &mut tracker,
        );
        assert_eq!(empty_markers.len(), 1);
        assert_eq!(empty_markers[0].content_start, 2);
        assert_eq!(empty_fmt.list_blocks[0].separator_pos, 1);

        let (raw_fmt, _, _, raw_markers) = markdown_formatting_with_overlays(
            source,
            0,
            0,
            &HashMap::new(),
            &HashMap::new(),
            "#0066cc",
            None,
            None,
            &mut tracker,
        );
        assert_eq!(raw_markers.len(), 3);
        assert_eq!(raw_fmt.revealed, [0, 2]);

        assert_eq!(heading_tap_position(source, 0, 5..5), 2);
        assert_eq!(heading_tap_position(source, 0, 1..1), 0);
    }

    #[test]
    fn converts_list_edits_to_utf16_positions() {
        let source = "1. 📝 One\n2. Two";
        let end_first = source[..source.find('\n').unwrap()].encode_utf16().count() as i32;
        let enter_edit = text_edit_utf16(source, end_first, end_first, list_enter).unwrap();
        let utf16_units: Vec<u16> = source.encode_utf16().collect();
        let mut applied_units = utf16_units[..enter_edit.start as usize].to_vec();
        applied_units.extend(enter_edit.replacement.encode_utf16());
        applied_units.extend_from_slice(&utf16_units[enter_edit.end as usize..]);
        assert_eq!(
            String::from_utf16(&applied_units).unwrap(),
            "1. 📝 One\n2. \n3. Two"
        );
        assert_eq!(enter_edit.selection_start, end_first + 4);
        assert_eq!(enter_edit.selection_end, end_first + 4);

        let toggled = text_edit_utf16("📝 Item", 2, 2, |s, sel| {
            toggle_list(s, sel, ListToggleKind::Bullet)
        })
        .unwrap();
        assert_eq!(toggled.start, 0);
        assert_eq!(toggled.end, 0);
        assert_eq!(toggled.replacement, "- ");
        assert_eq!(toggled.selection_start, 4);
        assert_eq!(toggled.selection_end, 4);
    }

    #[test]
    fn renders_and_toggles_checkboxes_with_checked_task_styling_in_utf16() {
        let source = "- [ ] 📝 Todo\n  - [x] Done";
        let mut tracker = OccurrenceTracker::default();
        let (fmt, _, _, markers) = markdown_formatting_with_overlays(
            source,
            6,
            6,
            &HashMap::new(),
            &HashMap::new(),
            "#0066cc",
            None,
            None,
            &mut tracker,
        );
        assert_eq!(markers.len(), 2);
        assert!(markers[0].is_task);
        assert!(!markers[0].is_checked);
        assert_eq!(markers[0].content_start, 6);
        assert_eq!(fmt.list_blocks[0].separator_pos, 5);
        assert!(markers[1].is_task);
        assert!(markers[1].is_checked);
        assert_eq!(markers[1].depth, 1);
        assert_eq!(fmt.list_blocks[1].left_margin, 48);
        let done_start = source[..source.find("Done").unwrap()]
            .encode_utf16()
            .count() as i32;
        assert_eq!(fmt.checked_tasks, [done_start, done_start + 4]);

        let edit = text_edit_utf16(source, 8, 8, |s, sel| toggle_checkbox_at_line(s, 0, sel))
            .unwrap();
        assert_eq!(edit.start, 3);
        assert_eq!(edit.end, 4);
        assert_eq!(edit.replacement, "x");
        assert_eq!(edit.selection_start, 8);
        assert_eq!(edit.selection_end, 8);
    }

    #[test]
    fn styles_markdown_media_link_path_as_link_and_delimiters_as_faded_markers() {
        use std::{
            fs,
            time::{SystemTime, UNIX_EPOCH},
        };

        let stamp = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let dir = std::env::temp_dir().join(format!("notes_core_md_media_style_{stamp}"));
        fs::create_dir_all(&dir).unwrap();
        fs::write(dir.join("my clip.mp4"), b"data").unwrap();

        let source =
            "Intro\n![alt](my clip.mp4)\n![missing](gone.mp4)\n![remote](https://example.com/pic.png)";
        let clip_start = source.find("![alt](my clip.mp4)").unwrap() as i32;
        let missing_start = source.find("![missing](gone.mp4)").unwrap() as i32;
        let remote_start = source
            .find("![remote](https://example.com/pic.png)")
            .unwrap() as i32;
        let mut tracker = OccurrenceTracker::default();

        let (fmt_active, _, _, _) = markdown_formatting_with_overlays(
            source,
            clip_start + 3,
            clip_start + 3,
            &HashMap::new(),
            &HashMap::new(),
            "#0066cc",
            Some(&dir),
            Some(&dir),
            &mut tracker,
        );
        assert_eq!(
            fmt_active.links,
            [
                clip_start + 7,
                clip_start + 18,
                remote_start + 10,
                remote_start + 37,
            ]
        );
        assert_eq!(
            fmt_active.broken_links,
            [missing_start + 11, missing_start + 19]
        );
        assert_eq!(
            fmt_active.revealed,
            [
                clip_start,
                clip_start + 2,
                clip_start + 5,
                clip_start + 7,
                clip_start + 18,
                clip_start + 19,
                missing_start,
                missing_start + 2,
                missing_start + 9,
                missing_start + 11,
                missing_start + 19,
                missing_start + 20,
                remote_start,
                remote_start + 2,
                remote_start + 8,
                remote_start + 10,
                remote_start + 37,
                remote_start + 38,
            ]
        );

        let fmt_source = source_markdown_formatting(source, Some(&dir), Some(&dir));
        assert_eq!(
            fmt_source.links,
            [
                clip_start + 7,
                clip_start + 18,
                remote_start + 10,
                remote_start + 37,
            ]
        );
        assert_eq!(
            fmt_source.broken_links,
            [missing_start + 11, missing_start + 19]
        );

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn styles_wiki_media_embed_path_as_link_and_delimiters_as_faded_markers() {
        use std::{
            fs,
            time::{SystemTime, UNIX_EPOCH},
        };

        let stamp = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let dir = std::env::temp_dir().join(format!("notes_core_wiki_style_{stamp}"));
        fs::create_dir_all(&dir).unwrap();
        fs::write(dir.join("clip.mp4"), b"data").unwrap();

        let source = "Intro\n![[clip.mp4|320]]\n![[missing.mp4]]";
        let clip_embed_start = source.find("![[clip.mp4").unwrap() as i32;
        let missing_embed_start = source.find("![[missing.mp4").unwrap() as i32;
        let mut tracker = OccurrenceTracker::default();

        let (fmt_active, _, _, _) = markdown_formatting_with_overlays(
            source,
            clip_embed_start + 4,
            clip_embed_start + 4,
            &HashMap::new(),
            &HashMap::new(),
            "#0066cc",
            Some(&dir),
            Some(&dir),
            &mut tracker,
        );
        assert_eq!(
            fmt_active.links,
            [clip_embed_start + 3, clip_embed_start + 11]
        );
        assert_eq!(
            fmt_active.broken_links,
            [missing_embed_start + 3, missing_embed_start + 14]
        );
        assert_eq!(
            fmt_active.revealed,
            [
                clip_embed_start,
                clip_embed_start + 3,
                clip_embed_start + 11,
                clip_embed_start + 17,
                missing_embed_start,
                missing_embed_start + 3,
                missing_embed_start + 14,
                missing_embed_start + 16,
            ]
        );

        let (fmt_inactive, _, _, _) = markdown_formatting_with_overlays(
            source,
            0,
            0,
            &HashMap::new(),
            &HashMap::new(),
            "#0066cc",
            Some(&dir),
            Some(&dir),
            &mut tracker,
        );
        assert!(fmt_inactive.links.is_empty());
        assert_eq!(
            fmt_inactive.broken_links,
            [missing_embed_start + 3, missing_embed_start + 14]
        );
        assert_eq!(
            fmt_inactive.revealed,
            [
                missing_embed_start,
                missing_embed_start + 3,
                missing_embed_start + 14,
                missing_embed_start + 16,
            ]
        );

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn heading_collapse_filters_hidden_overlays_preserves_nested_state_and_remaps_tables() {
        use std::fs;
        use std::time::{SystemTime, UNIX_EPOCH};

        let stamp = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let dir = std::env::temp_dir().join(format!("notes_core_heading_collapse_{stamp}"));
        fs::create_dir_all(&dir).unwrap();
        fs::write(dir.join("pic.png"), b"png").unwrap();

        let source = concat!(
            "# Parent 📝\n",
            "- item\n",
            "\n",
            "| A | B |\n",
            "| - | - |\n",
            "| 1 | 2 |\n",
            "\n",
            "![img](pic.png)\n",
            "## Child\n",
            "child body\n",
            "# Next\n",
            "| C | D |\n",
            "| - | - |\n",
            "| 3 | 4 |\n",
            "# Empty"
        );

        let mut media_tracker = OccurrenceTracker::default();
        let mut collapse = HeadingCollapseTracker::new(Some(dir.join("heading_collapse.json")));
        collapse.set_note_key(Some("/tmp/sample-note.md".into()));

        let (fmt0, tables0, media0, lists0, headings0, _) = markdown_formatting_with_collapse(
            source,
            -1,
            -1,
            &HashMap::new(),
            &HashMap::new(),
            "#0066cc",
            Some(&dir),
            Some(&dir),
            &mut media_tracker,
            &mut collapse,
            None,
            &[],
            None,
        );
        assert!(fmt0.collapsed_ranges.is_empty());
        assert_eq!(tables0.len(), 2);
        assert_eq!(media0.len(), 1);
        assert_eq!(lists0.len(), 1);
        assert_eq!(headings0.len(), 3);
        assert_eq!(headings0[0].title, "Parent 📝");
        assert!(!headings0[0].collapsed);
        let original_media_occ_id = media0[0].occurrence_id.clone();

        let child_toggle = collapse
            .toggle(source, 1, None)
            .expect("child heading should toggle");
        assert!(child_toggle.collapsed);

        let inside_parent_body = source.find("- item").unwrap();
        let parent_toggle = collapse
            .toggle(source, 0, Some(inside_parent_body..inside_parent_body))
            .expect("parent heading should toggle");
        assert!(parent_toggle.collapsed);
        assert_eq!(parent_toggle.move_cursor_to, Some("# Parent 📝".len()));

        let (fmt1, tables1, media1, lists1, headings1, _) = markdown_formatting_with_collapse(
            source,
            -1,
            -1,
            &HashMap::new(),
            &HashMap::new(),
            "#0066cc",
            Some(&dir),
            Some(&dir),
            &mut media_tracker,
            &mut collapse,
            None,
            &[],
            None,
        );
        assert_eq!(fmt1.collapsed_ranges.len(), 2);
        assert_eq!(tables1.len(), 1);
        assert_eq!(media1.len(), 0);
        assert_eq!(lists1.len(), 0);
        assert_eq!(headings1.len(), 2);
        assert_eq!(headings1[0].title, "Parent 📝");
        assert!(headings1[0].collapsed);
        assert_eq!(headings1[1].title, "Next");
        assert!(!headings1[1].collapsed);

        let spans = document_spans(source);
        let sections = heading_sections(source, &spans.headings);
        let collapsed_bytes = collapsed_body_ranges(&sections, &collapse.collapsed_ids);
        assert_eq!(
            visible_table_index_for_raw(&spans.tables, &collapsed_bytes, 0),
            None
        );
        assert_eq!(
            visible_table_index_for_raw(&spans.tables, &collapsed_bytes, 1),
            Some(0)
        );

        let mut reopened = HeadingCollapseTracker::new(Some(dir.join("heading_collapse.json")));
        reopened.set_note_key(Some("/tmp/sample-note.md".into()));
        assert_eq!(reopened.collapsed_ids.len(), 2);

        let expand_parent = reopened
            .toggle(source, 0, Some(0..0))
            .expect("expand parent");
        assert!(!expand_parent.collapsed);
        assert_eq!(expand_parent.move_cursor_to, None);

        let (_fmt2, tables2, media2, lists2, headings2, _) = markdown_formatting_with_collapse(
            source,
            -1,
            -1,
            &HashMap::new(),
            &HashMap::new(),
            "#0066cc",
            Some(&dir),
            Some(&dir),
            &mut media_tracker,
            &mut reopened,
            None,
            &[],
            None,
        );
        assert_eq!(tables2.len(), 2);
        assert_eq!(media2.len(), 1);
        assert_eq!(media2[0].occurrence_id, original_media_occ_id);
        assert_eq!(lists2.len(), 1);
        assert_eq!(headings2.len(), 3);
        assert!(!headings2[0].collapsed);
        assert!(headings2[1].collapsed);
        assert!(!headings2[2].collapsed);

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn assigns_dynamic_heading_padding_by_level_and_media_padding_for_images_and_videos() {
        use std::{
            fs,
            time::{SystemTime, UNIX_EPOCH},
        };

        let heading_source = "\
# H1
## H2
### H3
#### H4
##### H5
###### H6";
        let heading_fmt = markdown_formatting(heading_source, -1, -1);
        assert_eq!(heading_fmt.headings.len(), 6);
        let expected_margins = [(18, 8), (14, 6), (11, 5), (8, 4), (6, 3), (4, 2)];
        for (idx, (heading, &(expected_top, expected_bottom))) in heading_fmt
            .headings
            .iter()
            .zip(expected_margins.iter())
            .enumerate()
        {
            assert_eq!(heading.level, (idx + 1) as u8);
            assert_eq!(heading.top_margin, expected_top);
            assert_eq!(heading.bottom_margin, expected_bottom);
            assert!(heading.top_margin > heading.bottom_margin);
            assert!(heading.bottom_margin > 0);
            if idx > 0 {
                let prev = &heading_fmt.headings[idx - 1];
                assert!(prev.top_margin > heading.top_margin);
                assert!(prev.bottom_margin > heading.bottom_margin);
            }
        }

        let stamp = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let dir = std::env::temp_dir().join(format!("notes_core_media_padding_{stamp}"));
        fs::create_dir_all(&dir).unwrap();
        fs::write(dir.join("photo.png"), b"img").unwrap();
        fs::write(dir.join("clip.mp4"), b"vid").unwrap();

        let media_source = "Intro\n\n![Photo](photo.png)\n\n![[clip.mp4]]\n\nOutro";
        let mut tracker = OccurrenceTracker::default();
        let (_, _, initial_media, _) = markdown_formatting_with_overlays(
            media_source,
            -1,
            -1,
            &HashMap::new(),
            &HashMap::new(),
            "#0066cc",
            Some(&dir),
            Some(&dir),
            &mut tracker,
        );
        assert_eq!(initial_media.len(), 2);
        assert!(!initial_media[0].is_video);
        assert!(initial_media[1].is_video);

        let mut heights = HashMap::new();
        heights.insert(initial_media[0].occurrence_id.clone(), 180);
        heights.insert(initial_media[1].occurrence_id.clone(), 240);

        let video_start = media_source[..media_source.find("![[").unwrap()]
            .encode_utf16()
            .count() as i32;
        let (fmt, _, rendered, _) = markdown_formatting_with_overlays(
            media_source,
            video_start + 2,
            video_start + 2,
            &HashMap::new(),
            &heights,
            "#0066cc",
            Some(&dir),
            Some(&dir),
            &mut tracker,
        );
        assert_eq!(rendered.len(), 2);
        assert_eq!(fmt.media.len(), 2);

        assert!(!fmt.media[0].active);
        assert_eq!(fmt.media[0].reserved_height, 180);
        assert_eq!(fmt.media[0].top_margin, MEDIA_TOP_PADDING);
        assert_eq!(fmt.media[0].bottom_margin, MEDIA_BOTTOM_PADDING);

        assert!(fmt.media[1].active);
        assert_eq!(fmt.media[1].top_margin, MEDIA_TOP_PADDING);
        assert_eq!(
            fmt.media[1].bottom_margin,
            MEDIA_REVEALED_GAP + 240 + MEDIA_BOTTOM_PADDING
        );
        assert_eq!(fmt.media[1].reserved_height, fmt.media[1].bottom_margin);

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn formats_fenced_code_blocks_with_utf16_syntax_tokens_and_respects_heading_collapse() {
        let source =
            "# Section\n\n🚀\n\n```rs\nfn hi() {\n    let s = \"👋\";\n    let n = 42;\n}\n```";
        let mut tracker = OccurrenceTracker::default();
        let mut collapse = HeadingCollapseTracker::default();

        let (fmt, _, _, _, _, code_blocks) = markdown_formatting_with_collapse(
            source,
            0,
            0,
            &HashMap::new(),
            &HashMap::new(),
            "#0066cc",
            None,
            None,
            &mut tracker,
            &mut collapse,
            None,
            &[],
            None,
        );
        assert_eq!(fmt.code_blocks.len(), 1);
        assert_eq!(code_blocks.len(), 1);
        assert!(!fmt.code_blocks[0].opening_active);
        assert!(!fmt.code_blocks[0].closing_active);
        assert_eq!(code_blocks[0].language, "rs");
        assert_eq!(code_blocks[0].canonical_language, "rust");
        assert_eq!(code_blocks[0].display_language, "Rust");
        assert!(code_blocks[0].has_closing_fence);

        let utf16_units: Vec<u16> = source.encode_utf16().collect();
        let token_slices: Vec<(String, u8)> = fmt
            .syntax_tokens
            .iter()
            .map(|tok| {
                let s = String::from_utf16(&utf16_units[tok.start as usize..tok.end as usize])
                    .expect("valid UTF-16 slice");
                (s, tok.kind)
            })
            .collect();
        assert!(token_slices.contains(&(String::from("fn"), SyntaxTokenKind::Keyword as u8)));
        assert!(token_slices.contains(&(String::from("hi"), SyntaxTokenKind::Function as u8)));
        assert!(token_slices.contains(&(String::from("\"👋\""), SyntaxTokenKind::String as u8)));
        assert!(token_slices.contains(&(String::from("42"), SyntaxTokenKind::Number as u8)));

        let open_pos = code_blocks[0].opening_start + 2;
        let (fmt_open, _, _, _, _, _) = markdown_formatting_with_collapse(
            source,
            open_pos,
            open_pos,
            &HashMap::new(),
            &HashMap::new(),
            "#0066cc",
            None,
            None,
            &mut tracker,
            &mut collapse,
            None,
            &[],
            None,
        );
        assert!(fmt_open.code_blocks[0].opening_active);
        assert!(!fmt_open.code_blocks[0].closing_active);

        let spans = document_spans(source);
        let sections = heading_sections(source, &spans.headings);
        collapse.collapsed_ids.insert(sections[0].id.clone());
        let (fmt_collapsed, _, _, _, _, collapsed_cbs) = markdown_formatting_with_collapse(
            source,
            0,
            0,
            &HashMap::new(),
            &HashMap::new(),
            "#0066cc",
            None,
            None,
            &mut tracker,
            &mut collapse,
            None,
            &[],
            None,
        );
        assert!(fmt_collapsed.code_blocks.is_empty());
        assert!(fmt_collapsed.syntax_tokens.is_empty());
        assert!(collapsed_cbs.is_empty());
    }

    #[test]
    fn collects_groups_and_classifies_local_remote_and_missing_attachments() {
        let dir = std::env::temp_dir().join(format!(
            "notes_core_attachments_test_{}",
            std::process::id()
        ));
        let _ = std::fs::remove_dir_all(&dir);
        let assets = dir.join("assets");
        std::fs::create_dir_all(&assets).unwrap();

        let photo_path = assets.join("photo.png");
        std::fs::write(&photo_path, vec![0u8; 2048]).unwrap();
        let video_path = dir.join("clip.mp4");
        std::fs::write(&video_path, vec![0u8; 512]).unwrap();
        let pdf_path = dir.join("spec.pdf");
        std::fs::write(&pdf_path, vec![0u8; 1500]).unwrap();

        let source = "\
📝 Intro

![](assets/photo.png)

Again ![Hero](assets/photo.png) and ![[assets/photo.png|300]]

![[clip.mp4]]

See [Spec](./spec.pdf#page=2) and ![Remote](https://cdn.example.com/banner.webp?w=800)

Broken: ![Missing](assets/missing.jpg) and ![Missing2](./assets/missing.jpg)";

        let grouped = collect_document_attachments(source, Some(&dir), Some(&dir));
        assert_eq!(grouped.len(), 5);

        assert_eq!(grouped[0].file_name, "photo.png");
        assert_eq!(grouped[0].format, "PNG");
        assert_eq!(grouped[0].kind, "image");
        assert_eq!(grouped[0].category, "image");
        assert!(grouped[0].is_image);
        assert!(!grouped[0].is_video);
        assert!(!grouped[0].is_missing);
        assert!(!grouped[0].is_remote);
        assert!(grouped[0].can_preview);
        assert_eq!(grouped[0].size_bytes, 2048);
        assert_eq!(grouped[0].size_text, "2.0 KB");
        assert_eq!(grouped[0].alt, "Hero");
        assert_eq!(grouped[0].occurrences.len(), 3);
        assert_eq!(grouped[0].occurrences[0].line, 3);
        assert_eq!(grouped[0].occurrences[1].line, 5);
        assert_eq!(grouped[0].occurrences[2].line, 5);
        let expected_start = source[..source.find("![](assets/photo.png)").unwrap()]
            .encode_utf16()
            .count() as i32;
        assert_eq!(grouped[0].occurrences[0].start, expected_start);

        assert_eq!(grouped[1].file_name, "clip.mp4");
        assert_eq!(grouped[1].format, "MP4");
        assert_eq!(grouped[1].kind, "video");
        assert_eq!(grouped[1].category, "document");
        assert!(grouped[1].is_video);
        assert!(grouped[1].can_preview);
        assert_eq!(grouped[1].size_text, "512 B");

        assert_eq!(grouped[2].file_name, "spec.pdf");
        assert_eq!(grouped[2].format, "PDF");
        assert_eq!(grouped[2].kind, "document");
        assert_eq!(grouped[2].category, "document");
        assert!(!grouped[2].is_missing);
        assert!(!grouped[2].can_preview);
        assert_eq!(grouped[2].size_bytes, 1500);

        assert_eq!(grouped[3].file_name, "banner.webp");
        assert_eq!(grouped[3].format, "WEBP");
        assert_eq!(grouped[3].kind, "image");
        assert_eq!(grouped[3].category, "image");
        assert!(grouped[3].is_remote);
        assert!(!grouped[3].is_missing);
        assert!(grouped[3].can_preview);
        assert_eq!(grouped[3].host, "cdn.example.com");
        assert_eq!(grouped[3].size_bytes, -1);

        assert_eq!(grouped[4].file_name, "missing.jpg");
        assert_eq!(grouped[4].format, "JPG");
        assert_eq!(grouped[4].kind, "image");
        assert_eq!(grouped[4].category, "image");
        assert!(grouped[4].is_missing);
        assert!(!grouped[4].can_preview);
        assert_eq!(grouped[4].occurrences.len(), 2);

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn formats_file_sizes_cleanly() {
        assert_eq!(format_file_size(0), "0 B");
        assert_eq!(format_file_size(999), "999 B");
        assert_eq!(format_file_size(1024), "1.0 KB");
        assert_eq!(format_file_size(1536), "1.5 KB");
        assert_eq!(format_file_size(250 * 1024), "250 KB");
        assert_eq!(format_file_size(3 * 1024 * 1024 + 512 * 1024), "3.5 MB");
        assert_eq!(format_file_size(2 * 1024 * 1024 * 1024), "2.00 GB");
    }

    #[test]
    fn converts_search_matches_with_surrogate_pairs_to_utf16_and_renders_table_highlights() {
        let source =
            "📝 alpha\n\n| Col1 | Col2 |\n| --- | --- |\n| **alpha** | beta |\n\n# Section\nHidden alpha";
        let res = find_matches(source, "alpha", SearchOptions::default());
        assert_eq!(res.matches.len(), 3);

        let utf16 = collect_utf16_ranges(
            source,
            res.matches
                .iter()
                .flat_map(|m| m.visible_ranges.iter().cloned()),
        );
        let expected_first = source[..res.matches[0].range.start]
            .encode_utf16()
            .count() as i32;
        assert_eq!(utf16[0], expected_first);
        assert_eq!(utf16[1], expected_first + 5);
        assert_eq!(utf16.len(), 6);

        assert_eq!(select_match_index(&res.matches, Some(0)), Some(0));
        assert_eq!(
            select_match_index(&res.matches, Some(res.matches[1].range.start)),
            Some(1)
        );
        assert_eq!(
            select_match_index(&res.matches, Some(source.len())),
            Some(0)
        );

        let mut collapse = HeadingCollapseTracker::default();
        collapse.toggle(source, 0, None);
        assert_eq!(collapse.collapsed_ids.len(), 1);
        let state = SearchState {
            active: true,
            query: "alpha".into(),
            options: SearchOptions::default(),
            reading_mode: false,
            matches: res.matches.clone(),
            active_index: Some(2),
            error: None,
            match_bg_css: "rgba(66, 117, 214, 0.250)".into(),
            active_bg_css: "rgba(66, 117, 214, 0.920)".into(),
            active_fg_css: "rgb(255, 255, 255)".into(),
            had_table_matches: true,
        };
        assert!(expand_collapsed_for_active_match(
            source,
            &mut collapse,
            &state
        ));
        assert!(collapse.collapsed_ids.is_empty());

        let mut tracker = OccurrenceTracker::default();
        let (_, tables, _, _, _, _) = markdown_formatting_with_collapse(
            source,
            -1,
            -1,
            &HashMap::new(),
            &HashMap::new(),
            "#0054a8",
            None,
            None,
            &mut tracker,
            &mut collapse,
            None,
            &[],
            Some(&state),
        );
        assert_eq!(tables.len(), 1);
        let alpha_cell = tables[0]
            .cells
            .iter()
            .find(|c| c.row == 1 && c.col == 0)
            .unwrap();
        assert!(
            alpha_cell.html.contains("rgba(66, 117, 214, 0.250)"),
            "expected search highlight in table cell html, got: {}",
            alpha_cell.html
        );
    }

    #[test]
    fn collects_document_outline_with_utf16_offsets_and_collapse_state() {
        let source = "# 🚀 **Launch**\nbody line\n## Next\ntail\n";
        let spans = document_spans(source);
        let sections = heading_sections(source, &spans.headings);
        let collapsed = HashSet::from([sections[0].id.clone()]);

        let entries = collect_document_outline_utf16(source, &collapsed);
        assert_eq!(entries.len(), 2);

        assert_eq!(entries[0].title, "🚀 Launch");
        assert_eq!(entries[0].level, 1);
        assert_eq!(entries[0].depth, 0);
        assert_eq!(entries[0].parent_index, -1);
        assert!(entries[0].has_children);
        assert_eq!(entries[0].start, 0);
        assert_eq!(entries[0].content_start, 2);
        assert_eq!(entries[0].end, 15);
        assert!(entries[0].collapsible);
        assert!(entries[0].section_collapsed);

        assert_eq!(entries[1].title, "Next");
        assert_eq!(entries[1].level, 2);
        assert_eq!(entries[1].depth, 1);
        assert_eq!(entries[1].parent_index, 0);
        assert!(!entries[1].has_children);
        assert!(!entries[1].section_collapsed);
        assert_eq!(entries[1].start, 26);
        assert_eq!(entries[1].content_start, 29);
    }

    #[test]
    fn resolves_source_mode_media_links_for_hover_and_viewer_sequence() {
        let stamp = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let dir = std::env::temp_dir().join(format!("notes_core_source_media_{stamp}"));
        std::fs::create_dir_all(dir.join("images")).unwrap();
        std::fs::create_dir_all(dir.join("clips")).unwrap();
        std::fs::create_dir_all(dir.join("docs")).unwrap();
        std::fs::write(dir.join("images/hero.png"), b"png").unwrap();
        std::fs::write(dir.join("clips/demo.mp4"), b"mp4").unwrap();
        std::fs::write(dir.join("docs/report.pdf"), b"pdf").unwrap();
        std::fs::write(dir.join("other.md"), b"# note").unwrap();

        let source = "\
📝 Intro\n\
![Hero](images/hero.png)\n\
- Inline ![[clips/demo.mp4|320]] video\n\
See [Snapshot](images/hero.png) and [Report](docs/report.pdf) and ![[other.md]].\n\
![Banner](https://cdn.example.com/banner.webp)\n\
[Remote clip](https://cdn.example.com/demo.mp4)\n\
![Missing](images/missing.jpg)\n\
`![InCode](images/hero.png)`";

        let utf16_of = |needle: &str| {
            let byte = source.find(needle).unwrap();
            source[..byte].encode_utf16().count() as i32
        };

        assert!(find_media_link_at_position(source, 0, Some(&dir), Some(&dir), true).is_none());

        let hero_pos = utf16_of("![Hero](images/hero.png)");
        let hero =
            find_media_link_at_position(source, hero_pos + 3, Some(&dir), Some(&dir), true)
                .expect("expected markdown image");
        assert_eq!(hero.start, hero_pos);
        assert_eq!(hero.kind, "image");
        assert!(!hero.is_video);
        assert!(!hero.is_remote);
        assert!(!hero.is_missing);
        assert!(hero.can_preview);
        assert_eq!(hero.file_name, "hero.png");
        assert_eq!(hero.alt, "Hero");
        assert!(hero.file_url.starts_with("file://"));

        let clip_pos = utf16_of("![[clips/demo.mp4|320]]");
        let clip =
            find_media_link_at_position(source, clip_pos + 6, Some(&dir), Some(&dir), true)
                .expect("expected wiki video");
        assert_eq!(clip.start, clip_pos);
        assert_eq!(clip.kind, "video");
        assert!(clip.is_video);
        assert!(clip.can_preview);
        assert_eq!(clip.file_name, "demo.mp4");

        let local_link_pos = utf16_of("[Snapshot](images/hero.png)");
        let local_link =
            find_media_link_at_position(source, local_link_pos + 2, Some(&dir), Some(&dir), true)
                .expect("expected local image link");
        assert_eq!(local_link.kind, "image");
        assert!(local_link.can_preview);
        assert_eq!(local_link.alt, "Snapshot");

        let pdf_pos = utf16_of("[Report](docs/report.pdf)");
        assert!(
            find_media_link_at_position(source, pdf_pos + 2, Some(&dir), Some(&dir), true)
                .is_none()
        );
        let note_embed_pos = utf16_of("![[other.md]]");
        assert!(
            find_media_link_at_position(source, note_embed_pos + 4, Some(&dir), Some(&dir), true)
                .is_none()
        );

        let banner_pos = utf16_of("![Banner](https://cdn.example.com/banner.webp)");
        let banner =
            find_media_link_at_position(source, banner_pos + 5, Some(&dir), Some(&dir), true)
                .expect("expected remote image when allowed");
        assert_eq!(banner.kind, "image");
        assert!(banner.is_remote);
        assert!(banner.can_preview);
        assert_eq!(banner.file_url, "https://cdn.example.com/banner.webp");
        assert!(
            find_media_link_at_position(source, banner_pos + 5, Some(&dir), Some(&dir), false)
                .is_none()
        );

        let remote_link_pos = utf16_of("[Remote clip](https://cdn.example.com/demo.mp4)");
        assert!(
            find_media_link_at_position(source, remote_link_pos + 4, Some(&dir), Some(&dir), true)
                .is_none()
        );

        let missing_pos = utf16_of("![Missing](images/missing.jpg)");
        let missing =
            find_media_link_at_position(source, missing_pos + 4, Some(&dir), Some(&dir), true)
                .expect("expected missing media info");
        assert_eq!(missing.kind, "image");
        assert!(missing.is_missing);
        assert!(!missing.can_preview);
        assert!(missing.file_url.is_empty());

        let code_pos = utf16_of("![InCode](images/hero.png)");
        assert!(
            find_media_link_at_position(source, code_pos + 3, Some(&dir), Some(&dir), true)
                .is_none()
        );

        let (items, idx) =
            collect_document_media_sequence(source, clip.start, Some(&dir), Some(&dir));
        assert_eq!(items.len(), 4);
        assert_eq!(idx, 1);
        assert_eq!(items[0].file_name, "hero.png");
        assert_eq!(items[1].file_name, "demo.mp4");
        assert_eq!(items[2].file_name, "hero.png");
        assert_eq!(items[3].file_name, "banner.webp");

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn editor_session_end_to_end_live_presentation_search_and_collapse() {
        let mut session = EditorSession::new();
        let source = "# Title\n\nBody with $x^2$ and alpha.\n\n## Sub\nHidden alpha\n";
        let empty = HashMap::new();

        // Live presentation renders headings, math overlay, and outline.
        let pres = session.update_live_presentation(PresentationRequest {
            source,
            selection_start: -1,
            selection_end: -1,
            reading_mode: false,
            table_heights: &empty,
            media_heights: &empty,
            link_color_hex: "#0066cc",
            note_dir: None,
            workspace_dir: None,
            math_size: 16.0,
            math_ink_color: "#112233",
            text_width: 500.0,
            device_pixel_ratio: 2.0,
        });
        assert_eq!(pres.headings.len(), 2);
        assert_eq!(pres.math.len(), 1);
        assert!(pres.math[0].data_uri.starts_with("data:image/svg+xml,"));
        assert_eq!(session.document_outline(source).len(), 2);

        // Collapse Sub heading, then search and navigate to match inside it to auto-expand.
        let toggle = session
            .toggle_heading_collapse(source, 1, 0, 0)
            .expect("toggle sub heading");
        assert!(toggle.collapsed);

        let first = session.update_search(
            source,
            "alpha",
            SearchOptions::default(),
            false,
            0,
            false,
            true,
            "rgba(0, 0, 255, 0.2)".into(),
            "rgba(0, 0, 255, 0.8)".into(),
            "rgb(255, 255, 255)".into(),
        );
        assert_eq!(first.count, 2);
        assert_eq!(first.active_index, 0);
        assert!(!first.expanded_heading);
        assert_eq!(first.match_utf16_ranges.len(), 4);

        let second = session.navigate_search(
            source,
            1,
            "rgba(0, 0, 255, 0.2)".into(),
            "rgba(0, 0, 255, 0.8)".into(),
            "rgb(255, 255, 255)".into(),
        );
        assert_eq!(second.active_index, 1);
        assert!(second.expanded_heading);
        assert!(session.heading_collapse().collapsed_ids.is_empty());
    }
}
