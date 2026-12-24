use std::ops::Range;

use pulldown_cmark::{CodeBlockKind, Event, LinkType, Options, Parser, Tag, TagEnd};

mod attachments;
mod autolinks;
mod block_formatting;
pub mod bookmarks;
pub mod canvas;
pub mod canvas_guides;
pub mod canvas_store;
mod code_blocks;
pub mod controller;
mod editing;
pub mod editor_session;
mod formatting;
mod global_search;
pub mod heading_collapse;
mod headings;
pub mod link_preview;
mod lists;
pub mod math;
mod media;
pub mod note_file;
mod note_links;
pub mod platform;
mod quick_open;
pub mod quick_open_service;
mod quotes;
mod reading;
mod search;
pub mod search_service;
pub mod session;
pub mod settings;
mod slash_commands;
pub mod spaces;
pub mod storage;
mod syntax;
mod tables;
pub mod tabs;
pub mod web_media;
pub mod workspace;

pub use attachments::{document_attachments, AttachmentOccurrence, AttachmentSyntax};

pub use block_formatting::{insert_block, set_block_type, toggle_link, BlockType};
pub use code_blocks::{
    code_block_enter, code_block_tab, code_preview_blocks, insert_code_block, set_code_block_language,
    CodeBlockSpan, CodePreviewBlock,
};
pub use editing::{
    context_menu_selection, cut_paragraph, duplicate_paragraph, insert_new_line, move_paragraph,
    source_context_menu_selection, ContextMenuTarget, CutEdit, LineInsertPosition,
    ParagraphDuplicateDirection, ParagraphMoveDirection,
};
pub use formatting::{active_formats, toggle_inline_format, ActiveFormats, InlineFormat, TextEdit};
pub use global_search::{
    normalize_line_endings, CompiledGlobalSearch, GlobalSearchDocumentResult, GlobalSearchLineMatch,
};
pub use headings::{
    collapsed_arrow_target, collapsed_body_ranges, document_outline, document_outline_from_spans,
    heading_sections, is_offset_hidden_by_collapse, is_range_hidden_by_collapse,
    reconcile_collapsed_on_edit, repair_collapsed_caret, CollapseArrowDirection, HeadingId,
    HeadingSection, OutlineHeading,
};
pub use lists::{
    list_backspace, list_enter, list_kind_active, list_line_content_start, list_shift_enter, list_tab,
    toggle_checkbox_at_line, toggle_list, toggle_task_completion, BulletMarker,
    ListContinuationLine, ListItemSpan, ListKind, ListTabResult, ListToggleKind, OrderedDelimiter,
};
pub use media::{compute_media_layout, MediaLayout, MediaSpan, MediaSyntax};
pub use note_links::{
    escape_link_label, format_markdown_link, insert_note_link, markdown_destination, NOTE_LINK_TRIGGER,
};
pub use quick_open::{
    rank_quick_open, search_quick_open, QuickOpenCandidate, QuickOpenMatch, QuickOpenSearchResult,
};
pub use quotes::QuoteSpan;
pub use reading::{reading_spans, ReadingSpans};
pub use search::{
    find_matches, find_reading_matches, reading_selected_text, replace_all_matches, replace_match,
    SearchMatch, SearchOptions, SearchResult,
};
pub use slash_commands::apply_slash_command;
pub use syntax::{
    canonical_language_id, highlight_code, highlight_math, language_display_name, resolve_language,
    LanguageInfo, SyntaxToken, SyntaxTokenKind, SUPPORTED_LANGUAGES,
};
pub use tables::{
    delete_table, escape_cell_text, format_table, insert_table, position_after_table,
    position_before_table, render_cell_html, render_cell_html_with_links,
    render_cell_html_with_search, render_cell_plain_text, table_add_column,
    table_add_row, table_append_column, table_append_row, table_arrow_entry, table_delete_column,
    table_delete_row, table_enter, table_insert_line_break, table_move_column, table_set_alignment,
    table_set_cell, table_tab, unescape_cell_text, unescaped_cell_chars, ArrowDirection, ColumnSide,
    TableAlignment, TableCell, TableEntry, TableLocation, TableNavigation, TableRow,
    TableSearchHighlight, TableSpan,
};

/// Returns the semantic version of `notes-core`.
pub fn core_version() -> &'static str {
    env!("CARGO_PKG_VERSION")
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum InlineKind {
    Bold,
    Italic,
    Highlight,
    Strikethrough,
    Link,
}

#[derive(Debug, PartialEq, Eq)]
pub struct InlineSpan {
    pub kind: InlineKind,
    /// The full construct, including its syntax, in UTF-8 bytes.
    pub source: Range<usize>,
}

impl InlineSpan {
    /// Return the opening and closing delimiter ranges of an inline style.
    pub fn emphasis_markers(&self) -> Option<[Range<usize>; 2]> {
        let width = match self.kind {
            InlineKind::Bold | InlineKind::Highlight | InlineKind::Strikethrough => 2,
            InlineKind::Italic => 1,
            InlineKind::Link => return None,
        };
        if self.source.len() < 2 * width {
            return None;
        }
        Some([
            self.source.start..self.source.start + width,
            self.source.end - width..self.source.end,
        ])
    }

    /// A caret activates its containing spans, including their closing boundary.
    /// A nonempty selection activates every span it overlaps.
    pub fn is_active(&self, selection: &Range<usize>) -> bool {
        range_is_active(&self.source, selection)
    }
}

#[derive(Debug, PartialEq, Eq)]
pub struct HeadingSpan {
    pub level: u8,
    /// The heading line, excluding its line break, in UTF-8 bytes.
    pub source: Range<usize>,
    /// The opening and optional closing syntax, including adjoining whitespace.
    pub markers: Vec<Range<usize>>,
}

impl HeadingSpan {
    pub fn is_active(&self, selection: &Range<usize>) -> bool {
        range_is_active(&self.source, selection)
    }

    /// The heading content between opening `#` markers and optional closing `#` markers.
    pub fn content_range(&self) -> Range<usize> {
        let start = self
            .markers
            .first()
            .map_or(self.source.start, |marker| marker.end);
        let end = self
            .markers
            .get(1)
            .map_or(self.source.end, |marker| marker.start);
        start..end.max(start)
    }

    /// Trimmed heading label text.
    pub fn label<'a>(&self, source: &'a str) -> &'a str {
        source[self.content_range()].trim()
    }
}

#[derive(Debug, PartialEq, Eq)]
pub struct LinkSpan {
    /// The full link in UTF-8 bytes.
    pub source: Range<usize>,
    /// The link label, including any nested inline syntax, in UTF-8 bytes.
    pub label: Range<usize>,
    syntax: LinkSyntax,
}

#[derive(Debug, PartialEq, Eq)]
enum LinkSyntax {
    Inline { destination: Range<usize> },
    Reference,
    Autolink,
}

impl LinkSpan {
    pub fn is_active(&self, selection: &Range<usize>) -> bool {
        range_is_active(&self.source, selection)
    }

    /// The source that collapses when only the label is displayed.
    pub fn markers(&self) -> [Range<usize>; 2] {
        [
            self.source.start..self.label.start,
            self.label.end..self.source.end,
        ]
    }

    /// The punctuation styled as syntax while the link is being edited.
    pub fn delimiters(&self) -> impl Iterator<Item = Range<usize>> {
        let [opening, suffix] = self.markers();
        let (closing, final_paren) = if matches!(self.syntax, LinkSyntax::Inline { .. }) {
            (
                suffix.start..suffix.start + 2,
                Some(suffix.end - 1..suffix.end),
            )
        } else {
            (suffix, None)
        };
        [Some(opening), Some(closing), final_paren]
            .into_iter()
            .flatten()
    }

    /// The URL text that retains link styling while the source is visible.
    pub fn editable_url(&self) -> Option<Range<usize>> {
        match &self.syntax {
            LinkSyntax::Inline { destination } => Some(destination.clone()),
            LinkSyntax::Autolink => Some(self.label.clone()),
            LinkSyntax::Reference => None,
        }
    }
}

pub(crate) fn range_is_active(source: &Range<usize>, selection: &Range<usize>) -> bool {
    if selection.is_empty() {
        (source.start..=source.end).contains(&selection.start)
    } else {
        selection.start < source.end && source.start < selection.end
    }
}

#[derive(Default)]
pub struct DocumentSpans {
    pub headings: Vec<HeadingSpan>,
    /// Bullet and ordered list items in source order.
    pub list_items: Vec<ListItemSpan>,
    pub inlines: Vec<InlineSpan>,
    /// Inline code spans including their backtick delimiters, in UTF-8 bytes.
    pub inline_code: Vec<Range<usize>>,
    /// Label and marker ranges for inline links that can be rendered in place.
    pub links: Vec<LinkSpan>,
    /// GFM tables in source order.
    pub tables: Vec<TableSpan>,
    /// Standalone top-level media references in source order.
    pub media: Vec<MediaSpan>,
    /// Top-level fenced code blocks in source order.
    pub code_blocks: Vec<CodeBlockSpan>,
    /// Inline and standalone display formulas in source order.
    pub math: Vec<MathSpan>,
    /// Top-level thematic breaks (`---`, `***`, `___`) without their line breaks.
    pub rules: Vec<Range<usize>>,
    /// Blockquotes in source order, outer quotes before the ones nested in them.
    pub quotes: Vec<QuoteSpan>,
    /// The `>` markers of `quotes` with their indentation and following space.
    pub quote_markers: Vec<Range<usize>>,
}

#[derive(Debug)]
pub struct MathSpan {
    /// Full UTF-8 source range, including the dollar delimiters.
    pub source: Range<usize>,
    /// Complete source lines for standalone display math.
    pub block: Option<Range<usize>>,
    pub tex: String,
}

impl MathSpan {
    pub fn is_active(&self, selection: &Range<usize>) -> bool {
        range_is_active(self.block.as_ref().unwrap_or(&self.source), selection)
    }
}

struct ParagraphTracker {
    range: Range<usize>,
    code_or_html_ranges: Vec<Range<usize>>,
    images: Vec<(Range<usize>, String, String)>,
}

struct PendingImage {
    source: Range<usize>,
    reference: String,
    alt: String,
    depth: usize,
}

/// Discover the inline constructs used by the editor prototype, in source order.
pub fn inline_spans(source: &str) -> impl Iterator<Item = InlineSpan> + '_ {
    document_spans(source).inlines.into_iter()
}

pub fn document_spans(source: &str) -> DocumentSpans {
    let mut spans = DocumentSpans::default();
    let mut highlight_openings = Vec::new();
    let mut pending_links: Vec<(Range<usize>, usize, LinkType)> = Vec::new();
    let mut prose: Vec<Range<usize>> = Vec::new();
    let mut link_or_image_depth = 0;
    let mut blockquote_depth = 0usize;
    let mut quote_ranges: Vec<Range<usize>> = Vec::new();
    let mut list_depth = 0usize;
    let mut next_list_id = 0usize;
    let mut list_stack: Vec<(usize, bool)> = Vec::new();
    let mut item_stack: Vec<Option<usize>> = Vec::new();
    let mut excluded_list_ranges: Vec<Range<usize>> = Vec::new();
    let mut table_depth = 0usize;
    let mut in_code_block = false;
    let mut current_paragraph: Option<ParagraphTracker> = None;
    let mut pending_image: Option<PendingImage> = None;
    for (event, mut range) in Parser::new_ext(
        source,
        Options::ENABLE_STRIKETHROUGH
            | Options::ENABLE_TABLES
            | Options::ENABLE_TASKLISTS
            | Options::ENABLE_MATH,
    )
    .into_offset_iter()
    {
        if let Some((link, label_end, _)) = pending_links.last_mut() {
            // The parser emits child ranges for the label only. Use them to
            // skip any `](` sequences in nested brackets, escapes, or code.
            if *link != range {
                *label_end = (*label_end).max(range.end);
            } else if matches!(event, Event::End(TagEnd::Link)) {
                let (link, label_end, kind) = pending_links.pop().unwrap();
                if let Some(span) = labeled_link(source, link, label_end, kind) {
                    spans.links.push(span);
                }
            }
        }
        match event {
            Event::Start(tag) => {
                // Pair highlight markers at the same nesting level so that they
                // can wrap other inline spans without crossing their boundaries.
                highlight_openings.push(None);
                let kind = match tag {
                    Tag::Paragraph => {
                        if blockquote_depth == 0
                            && list_depth == 0
                            && table_depth == 0
                            && !in_code_block
                        {
                            current_paragraph = Some(ParagraphTracker {
                                range: media::trim_line_breaks(source, range),
                                code_or_html_ranges: Vec::new(),
                                images: Vec::new(),
                            });
                        } else if blockquote_depth == 0
                            && table_depth == 0
                            && !in_code_block
                        {
                            if let Some(Some(item_idx)) = item_stack.last() {
                                lists::add_continuation_lines_from_range(
                                    source,
                                    &mut spans.list_items[*item_idx],
                                    range,
                                );
                            }
                        }
                        continue;
                    }
                    Tag::Heading { level, .. } => {
                        if let Some(mut heading) = atx_heading(source, range, level as u8) {
                            if blockquote_depth == 0 && list_depth == 0 {
                                let line_start = source[..heading.source.start]
                                    .rfind('\n')
                                    .map_or(0, |index| index + 1);
                                let leading = &source[line_start..heading.source.start];
                                if !leading.is_empty()
                                    && leading.len() <= 3
                                    && leading.bytes().all(|byte| byte == b' ')
                                {
                                    heading.source.start = line_start;
                                    if let Some(opening) = heading.markers.first_mut() {
                                        opening.start = line_start;
                                    }
                                }
                            }
                            spans.headings.push(heading);
                        }
                        continue;
                    }
                    Tag::BlockQuote(_) => {
                        blockquote_depth += 1;
                        quote_ranges.push(range.clone());
                        excluded_list_ranges.push(range);
                        continue;
                    }
                    Tag::List(start_number) => {
                        list_depth += 1;
                        if blockquote_depth == 0 && table_depth == 0 && !in_code_block {
                            let list_id = next_list_id;
                            next_list_id += 1;
                            list_stack.push((list_id, start_number.is_some()));
                        }
                        continue;
                    }
                    Tag::Item => {
                        if blockquote_depth == 0 && table_depth == 0 && !in_code_block {
                            if let Some(&(list_id, ordered)) = list_stack.last() {
                                let depth = (list_stack.len().saturating_sub(1))
                                    .min(usize::from(u8::MAX)) as u8;
                                let parent_index = item_stack.last().copied().flatten();
                                if let Some(item) = lists::parse_list_item(
                                    source,
                                    range,
                                    depth,
                                    list_id,
                                    parent_index,
                                    ordered,
                                ) {
                                    let idx = spans.list_items.len();
                                    spans.list_items.push(item);
                                    item_stack.push(Some(idx));
                                } else {
                                    item_stack.push(None);
                                }
                            }
                        }
                        continue;
                    }
                    Tag::Table(alignments) => {
                        table_depth += 1;
                        excluded_list_ranges.push(range.clone());
                        if blockquote_depth == 0 {
                            let alignments = alignments
                                .into_iter()
                                .map(TableAlignment::from_cmark)
                                .collect();
                            if let Some(table) = tables::parse_table_span(source, range, alignments)
                            {
                                spans.tables.push(table);
                            }
                        }
                        continue;
                    }
                    Tag::Strong => InlineKind::Bold,
                    Tag::Emphasis => InlineKind::Italic,
                    Tag::Strikethrough
                        if source[range.clone()].starts_with("~~")
                            && source[range.clone()].ends_with("~~") =>
                    {
                        InlineKind::Strikethrough
                    }
                    Tag::Link {
                        link_type,
                        dest_url,
                        ..
                    } => {
                        link_or_image_depth += 1;
                        match link_type {
                            LinkType::Autolink | LinkType::Email => spans.links.push(LinkSpan {
                                label: range.start + 1..range.end - 1,
                                source: range.clone(),
                                syntax: LinkSyntax::Autolink,
                            }),
                            LinkType::Inline
                            | LinkType::Reference
                            | LinkType::Collapsed
                            | LinkType::Shortcut
                                if !dest_url.is_empty()
                                    && !source[range.clone()].contains(['\r', '\n']) =>
                            {
                                pending_links.push((range.clone(), range.start + 1, link_type));
                            }
                            _ => {}
                        }
                        range = with_collapsed_suffix(source, range, link_type);
                        InlineKind::Link
                    }
                    Tag::Image {
                        link_type,
                        dest_url,
                        ..
                    } => {
                        link_or_image_depth += 1;
                        if let Some(img) = pending_image.as_mut() {
                            img.depth += 1;
                        } else if current_paragraph.is_some() {
                            let full_range = with_collapsed_suffix(source, range, link_type);
                            pending_image = Some(PendingImage {
                                source: full_range,
                                reference: dest_url.into_string(),
                                alt: String::new(),
                                depth: 1,
                            });
                        }
                        continue;
                    }
                    Tag::CodeBlock(kind) => {
                        in_code_block = true;
                        excluded_list_ranges.push(range.clone());
                        if matches!(kind, CodeBlockKind::Fenced(_))
                            && blockquote_depth == 0
                            && list_depth == 0
                            && table_depth == 0
                        {
                            if let Some(code_block) =
                                code_blocks::parse_code_block_span(source, range)
                            {
                                spans.code_blocks.push(code_block);
                            }
                        }
                        continue;
                    }
                    _ => continue,
                };
                spans.inlines.push(InlineSpan {
                    kind,
                    source: range,
                });
            }
            Event::End(tag) => {
                highlight_openings.pop();
                if tag == TagEnd::Paragraph {
                    if let Some(para) = current_paragraph.take() {
                        let para_trimmed = media::trim_whitespace_range(source, para.range.clone());
                        if para.images.len() == 1 && para.images[0].0 == para_trimmed {
                            let (img_range, reference, alt) = para.images.into_iter().next().unwrap();
                            if !reference.is_empty() {
                                let (label, target) =
                                    media::markdown_image_parts(source, img_range.clone());
                                spans.media.push(MediaSpan {
                                    syntax: MediaSyntax::Markdown,
                                    source: img_range,
                                    paragraph: para.range,
                                    label,
                                    target,
                                    reference,
                                    alt,
                                    uuid: None,
                                    requested_width: None,
                                });
                            }
                        } else {
                            for line_range in media::line_ranges(source, para.range) {
                                let trimmed =
                                    media::trim_whitespace_range(source, line_range.clone());
                                if trimmed.is_empty() {
                                    continue;
                                }
                                if let Some((img_range, reference, alt)) = para
                                    .images
                                    .iter()
                                    .find(|(img_range, _, _)| *img_range == trimmed)
                                {
                                    if !reference.is_empty() {
                                        let (label, target) =
                                            media::markdown_image_parts(source, img_range.clone());
                                        spans.media.push(MediaSpan {
                                            syntax: MediaSyntax::Markdown,
                                            source: img_range.clone(),
                                            paragraph: line_range,
                                            label,
                                            target,
                                            reference: reference.clone(),
                                            alt: alt.clone(),
                                            uuid: None,
                                            requested_width: None,
                                        });
                                    }
                                    continue;
                                }
                                let line_has_image = para.images.iter().any(|(img_range, _, _)| {
                                    img_range.start < line_range.end
                                        && line_range.start < img_range.end
                                });
                                let line_has_code_or_html =
                                    para.code_or_html_ranges.iter().any(|r| {
                                        r.start < line_range.end && line_range.start < r.end
                                    });
                                if !line_has_image && !line_has_code_or_html {
                                    if let Some(media_span) =
                                        media::parse_wiki_embed(source, trimmed.clone(), line_range.clone())
                                            .or_else(|| {
                                                media::parse_relaxed_markdown_image(
                                                    source,
                                                    trimmed,
                                                    line_range,
                                                )
                                            })
                                    {
                                        spans.media.push(media_span);
                                    }
                                }
                            }
                        }
                    }
                }
                if matches!(tag, TagEnd::BlockQuote(_)) {
                    blockquote_depth = blockquote_depth.saturating_sub(1);
                }
                if matches!(tag, TagEnd::List(_)) {
                    if blockquote_depth == 0 && table_depth == 0 && !in_code_block {
                        list_stack.pop();
                    }
                    list_depth = list_depth.saturating_sub(1);
                }
                if tag == TagEnd::Item
                    && blockquote_depth == 0
                    && table_depth == 0
                    && !in_code_block
                {
                    item_stack.pop();
                }
                if tag == TagEnd::Table {
                    table_depth = table_depth.saturating_sub(1);
                }
                if tag == TagEnd::CodeBlock {
                    in_code_block = false;
                }
                if tag == TagEnd::Image {
                    if let Some(mut img) = pending_image.take() {
                        img.depth -= 1;
                        if img.depth == 0 {
                            if let Some(para) = current_paragraph.as_mut() {
                                para.images.push((img.source, img.reference, img.alt));
                            }
                        } else {
                            pending_image = Some(img);
                        }
                    }
                }
                if matches!(tag, TagEnd::Link | TagEnd::Image) {
                    link_or_image_depth -= 1;
                }
            }
            Event::Text(text) if !in_code_block => {
                if let Some(img) = pending_image.as_mut() {
                    img.alt.push_str(&text);
                }
                if let Some(opening) = highlight_openings.last_mut() {
                    scan_highlights(source, range.clone(), opening, &mut spans.inlines);
                }
                if link_or_image_depth == 0 {
                    // Entities and plain text can arrive as adjacent text events.
                    match prose.last_mut() {
                        Some(previous) if previous.end == range.start => previous.end = range.end,
                        _ => prose.push(range),
                    }
                }
            }
            Event::Code(code) => {
                spans.inline_code.push(range.clone());
                if let Some(img) = pending_image.as_mut() {
                    img.alt.push_str(&code);
                } else if let Some(para) = current_paragraph.as_mut() {
                    para.code_or_html_ranges.push(range);
                }
            }
            Event::InlineMath(tex) | Event::DisplayMath(tex) => {
                if let Some(img) = pending_image.as_mut() {
                    img.alt.push_str(&source[range]);
                    continue;
                }
                let display = source[range.clone()].starts_with("$$");
                let block = if display {
                    let before = source[..range.start].rsplit(['\r', '\n']).next().unwrap();
                    let after = source[range.end..].split(['\r', '\n']).next().unwrap();
                    // A display overlay replaces complete lines, so it cannot share
                    // a line with prose or a Markdown container's opening marker.
                    if !before.trim().is_empty() || !after.trim().is_empty() {
                        continue;
                    }
                    let lines = range.start - before.len()..range.end + after.len();
                    excluded_list_ranges.push(lines.clone());
                    Some(lines)
                } else {
                    if source[range.clone()].contains(['\r', '\n']) {
                        continue;
                    }
                    None
                };
                spans.math.push(MathSpan {
                    source: range,
                    block,
                    tex: tex.into_string(),
                });
            }
            Event::Html(_) => {
                excluded_list_ranges.push(range.clone());
                if let Some(para) = current_paragraph.as_mut() {
                    para.code_or_html_ranges.push(range);
                }
            }
            Event::Rule => {
                if blockquote_depth == 0 && list_depth == 0 && table_depth == 0 {
                    spans.rules.push(media::trim_line_breaks(source, range));
                }
            }
            Event::InlineHtml(_) => {
                if let Some(para) = current_paragraph.as_mut() {
                    para.code_or_html_ranges.push(range);
                }
            }
            Event::SoftBreak | Event::HardBreak => {
                if let Some(img) = pending_image.as_mut() {
                    img.alt.push(' ');
                }
                if blockquote_depth == 0 && table_depth == 0 && !in_code_block {
                    if let Some(Some(item_idx)) = item_stack.last() {
                        lists::add_continuation_line_after_break(
                            source,
                            &mut spans.list_items[*item_idx],
                            range.end,
                        );
                    }
                }
                highlight_openings.fill(None);
            }
            _ => {}
        }
    }
    (spans.quotes, spans.quote_markers) = quotes::quote_spans(source, &quote_ranges);
    lists::augment_empty_list_items(
        source,
        &mut spans.list_items,
        &excluded_list_ranges,
        &mut next_list_id,
    );
    for range in prose {
        for source in autolinks::bare_links(source, range) {
            spans.inlines.push(InlineSpan {
                kind: InlineKind::Link,
                source: source.clone(),
            });
            spans.links.push(LinkSpan {
                label: source.clone(),
                source,
                syntax: LinkSyntax::Autolink,
            });
        }
    }
    if !spans.media.is_empty() {
        let inside_media = |range: &Range<usize>| {
            spans
                .media
                .iter()
                .any(|m| m.source.start <= range.start && range.end <= m.source.end)
        };
        spans.inlines.retain(|span| !inside_media(&span.source));
        spans.links.retain(|link| !inside_media(&link.source));
    }
    spans.inlines.sort_by_key(|span| span.source.start);
    spans.links.sort_by_key(|span| span.source.start);
    spans.media.sort_by_key(|span| span.source.start);
    spans
}

fn labeled_link(
    source: &str,
    link: Range<usize>,
    label_end: usize,
    kind: LinkType,
) -> Option<LinkSpan> {
    let after_label = source[label_end..link.end].trim_start_matches([' ', '\t']);
    let label = link.start + 1..link.end - after_label.len();
    if source[label.clone()].trim().is_empty() || !after_label.starts_with(']') {
        return None;
    }
    let syntax = if kind == LinkType::Inline {
        LinkSyntax::Inline {
            destination: link_destination(after_label, label.end)?,
        }
    } else {
        LinkSyntax::Reference
    };
    Some(LinkSpan {
        source: with_collapsed_suffix(source, link, kind),
        label,
        syntax,
    })
}

fn with_collapsed_suffix(source: &str, mut range: Range<usize>, kind: LinkType) -> Range<usize> {
    // pulldown-cmark identifies the collapsed link but leaves `[]` out of its range.
    if kind == LinkType::Collapsed && source[range.end..].starts_with("[]") {
        range.end += 2;
    }
    range
}

fn link_destination(suffix: &str, offset: usize) -> Option<Range<usize>> {
    let inner = suffix.strip_prefix("](")?.strip_suffix(')')?;
    let target = inner.trim_start_matches([' ', '\t', '\x0b', '\x0c']);
    let start = offset + 2 + inner.len() - target.len();

    // The parser has already validated the link, including balanced parentheses.
    if let Some(wrapped) = target.strip_prefix('<') {
        let mut chars = wrapped.char_indices();
        while let Some((end, ch)) = chars.next() {
            match ch {
                '\\' => {
                    chars.next();
                }
                '>' => return Some(start + 1..start + 1 + end),
                _ => {}
            }
        }
        return None;
    }

    let end = target.find(|ch| ch <= ' ').unwrap_or(target.len());
    Some(start..start + end)
}

fn atx_heading(source: &str, range: Range<usize>, level: u8) -> Option<HeadingSpan> {
    let line = source[range.clone()].trim_end_matches(['\r', '\n']);
    let prefix = line.bytes().take_while(|&byte| byte == b'#').count();
    // The parser also emits Heading events for Setext headings.
    if prefix != usize::from(level) || line.contains(['\r', '\n']) {
        return None;
    }
    let after_prefix = &line[prefix..];
    if !after_prefix.is_empty() && !after_prefix.starts_with([' ', '\t']) {
        return None;
    }
    let content = after_prefix.trim_start_matches([' ', '\t']);
    let opening_end = line.len() - content.len();
    let mut markers = Vec::with_capacity(2);
    markers.push(range.start..range.start + opening_end);

    let trimmed = content.trim_end_matches([' ', '\t']);
    let before_closing = trimmed.trim_end_matches('#');
    if before_closing.len() < trimmed.len()
        && (before_closing.is_empty() || before_closing.ends_with([' ', '\t']))
    {
        let closing_start = opening_end + before_closing.trim_end_matches([' ', '\t']).len();
        markers.push(range.start + closing_start..range.start + line.len());
    }

    Some(HeadingSpan {
        level,
        source: range.start..range.start + line.len(),
        markers,
    })
}

fn scan_highlights(
    source: &str,
    range: Range<usize>,
    opening: &mut Option<usize>,
    spans: &mut Vec<InlineSpan>,
) {
    // Only scan source bytes covered by Markdown text events. Inline code,
    // link destinations, HTML tags, and encoded equals signs stay literal.
    for (offset, _) in source[range.clone()].match_indices("==") {
        let start = range.start + offset;
        let end = start + 2;
        let before = &source[..start];
        if before.ends_with('=')
            || before
                .bytes()
                .rev()
                .take_while(|&byte| byte == b'\\')
                .count()
                % 2
                != 0
        {
            continue;
        }

        if let Some(open) = *opening {
            let content = &source[open + 2..start];
            if content.ends_with(|ch: char| !ch.is_whitespace()) && !content.contains(['\r', '\n'])
            {
                spans.push(InlineSpan {
                    kind: InlineKind::Highlight,
                    source: open..end,
                });
                *opening = None;
                continue;
            }
        }

        let can_open = source[end..].starts_with(|ch: char| ch != '=' && !ch.is_whitespace());
        *opening = can_open.then_some(start);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn finds_math_without_treating_code_or_escaped_dollars_as_formulas() {
        let source = concat!(
            "📝 $a_b$ costs $5 or $10.\n\n",
            "Escaped \\$x$ and inline code `$y$`.\n\n",
            "$$\n\\frac{1}{2}\n$$\n\n",
            "Prose before $$z$$ stays intact.\n\n",
            "```text\n$$w$$\n```\n",
        );
        let spans = document_spans(source);
        assert_eq!(spans.math.len(), 2);
        assert_eq!(&source[spans.math[0].source.clone()], "$a_b$");
        assert!(spans.math[0].block.is_none());
        let block = spans.math[1].block.clone().unwrap();
        assert_eq!(&source[block], "$$\n\\frac{1}{2}\n$$");
        assert_eq!(spans.math[1].tex.trim(), "\\frac{1}{2}");
    }

    #[test]
    fn finds_link_labels_without_scanning_inside_them_or_the_destination() {
        let source = r#"📝 [**label** [brackets] and `](`](<https://example.com/a(b)> "a ]( title") [x\]y](a(b))"#;
        let links = document_spans(source).links;
        let label_and_markers: Vec<_> = links
            .iter()
            .map(|link| {
                let [opening, closing] = link.markers();
                (
                    &source[link.label.clone()],
                    &source[opening],
                    &source[closing],
                )
            })
            .collect();
        assert_eq!(
            label_and_markers,
            [
                (
                    "**label** [brackets] and `](`",
                    "[",
                    r#"](<https://example.com/a(b)> "a ]( title")"#
                ),
                (r"x\]y", "[", "](a(b))"),
            ]
        );
        assert_eq!(
            &source[links[0].editable_url().unwrap()],
            "https://example.com/a(b)"
        );
        assert_eq!(&source[links[1].editable_url().unwrap()], "a(b)");
    }

    #[test]
    fn isolates_the_raw_destination_from_link_titles_and_wrappers() {
        let source = r#"[one]( https\://example.com "title") [two](<a\>📝 b> 'title')"#;
        let links = document_spans(source).links;
        let destinations: Vec<_> = links
            .into_iter()
            .map(|link| &source[link.editable_url().unwrap()])
            .collect();
        assert_eq!(destinations, [r"https\://example.com", r"a\>📝 b"]);
    }

    #[test]
    fn leaves_incomplete_links_and_code_literal() {
        let source =
            "[incomplete](url [unknown][id] ` https://example.com ` ![www.example.com](url)\n\n\
                      [](url) [empty]() [line\nbreak](url)\n\n```\nhttps://example.com\n```";
        assert!(document_spans(source).links.is_empty());
    }

    #[test]
    fn finds_commonmark_reference_links_and_angle_autolinks() {
        let source = "[**label**][id] [id][] [id] <https://example.com/a> <me@example.com>\n\n[id]: https://example.com";
        let links = document_spans(source).links;
        assert_eq!(
            links
                .iter()
                .map(|link| &source[link.source.clone()])
                .collect::<Vec<_>>(),
            [
                "[**label**][id]",
                "[id][]",
                "[id]",
                "<https://example.com/a>",
                "<me@example.com>"
            ]
        );
        assert_eq!(
            links
                .iter()
                .map(|link| &source[link.label.clone()])
                .collect::<Vec<_>>(),
            [
                "**label**",
                "id",
                "id",
                "https://example.com/a",
                "me@example.com"
            ]
        );
        assert!(links[0].editable_url().is_none());
        assert_eq!(&source[links[4].editable_url().unwrap()], "me@example.com");
    }

    #[test]
    fn finds_gfm_autolinks_and_excludes_trailing_punctuation() {
        let source = "📝 youtube.com www.youtube.com. (https://example.com/a(b))). http://example.com/a&amp;b\n\
                      https://example.com/a&hl; https://bad_domain.com hello@mail+xyz.example\n\
                      **hello+tag@example.com** mailto:a.b-c_d@a.b. xmpp:foo@bar.baz/txt@bin.com/bin\n\
                      [https://label.example](https://destination.example)";
        let links = document_spans(source).links;
        assert_eq!(
            links
                .iter()
                .map(|link| &source[link.source.clone()])
                .collect::<Vec<_>>(),
            [
                "www.youtube.com",
                "https://example.com/a(b)",
                "http://example.com/a&amp;b",
                "https://example.com/a",
                "hello+tag@example.com",
                "mailto:a.b-c_d@a.b",
                "xmpp:foo@bar.baz/txt@bin.com",
                "[https://label.example](https://destination.example)",
            ]
        );
    }

    #[test]
    fn reports_heading_levels_and_marker_ranges() {
        let source = "# 📝 **One** ###\r\n## Two#\n  ###\tThree \\#\n> #### Four\n##### Five\n###### Six\n# ###\n##";
        let spans = document_spans(source);
        let headings: Vec<_> = spans
            .headings
            .iter()
            .map(|heading| {
                let markers: Vec<_> = heading
                    .markers
                    .iter()
                    .map(|range| &source[range.clone()])
                    .collect();
                (heading.level, &source[heading.source.clone()], markers)
            })
            .collect();
        assert_eq!(
            headings,
            [
                (1, "# 📝 **One** ###", vec!["# ", " ###"]),
                (2, "## Two#", vec!["## "]),
                (3, "  ###\tThree \\#", vec!["  ###\t"]),
                (4, "#### Four", vec!["#### "]),
                (5, "##### Five", vec!["##### "]),
                (6, "###### Six", vec!["###### "]),
                (1, "# ###", vec!["# ", "###"]),
                (2, "##", vec!["##"]),
            ]
        );
        assert_eq!(spans.inlines[0].kind, InlineKind::Bold);
        assert!(spans.headings[0]
            .is_active(&(spans.headings[0].source.end..spans.headings[0].source.end)));
        assert!(!spans.headings[0]
            .is_active(&(spans.headings[1].source.start..spans.headings[1].source.start)));
    }

    #[test]
    fn ignores_heading_like_text_outside_atx_headings() {
        let source = "#hashtag\n========\n\nSetext\n------\n\n\\# escaped\n\n####### too many\n\n    ## indented code\n\n```\n## fenced code\n```";
        assert!(document_spans(source).headings.is_empty());
    }

    #[test]
    fn reports_full_constructs_in_utf8_byte_ranges() {
        let source =
            "📝 **bold** and _cafe\u{301}_ at [site](https://example.com/a(b)) `*literal*`";
        let spans: Vec<_> = inline_spans(source)
            .map(|span| (span.kind, &source[span.source]))
            .collect();
        assert_eq!(
            spans,
            [
                (InlineKind::Bold, "**bold**"),
                (InlineKind::Italic, "_cafe\u{301}_"),
                (InlineKind::Link, "[site](https://example.com/a(b))"),
            ]
        );
    }

    #[test]
    fn parses_highlight_and_strikethrough_in_source_order() {
        let source = "📝 ==~~**both**~~== and ~~==café==~~ plus ==`code`==";
        let spans: Vec<_> = inline_spans(source)
            .map(|span| {
                let [open, close] = span.emphasis_markers().unwrap();
                (
                    span.kind,
                    &source[span.source],
                    &source[open],
                    &source[close],
                )
            })
            .collect();
        assert_eq!(
            spans,
            [
                (InlineKind::Highlight, "==~~**both**~~==", "==", "=="),
                (InlineKind::Strikethrough, "~~**both**~~", "~~", "~~"),
                (InlineKind::Bold, "**both**", "**", "**"),
                (InlineKind::Strikethrough, "~~==café==~~", "~~", "~~"),
                (InlineKind::Highlight, "==café==", "==", "=="),
                (InlineKind::Highlight, "==`code`==", "==", "=="),
            ]
        );
    }

    #[test]
    fn leaves_literal_and_unpaired_markers_visible() {
        let source = "\\==escaped==, \\~~escaped~~, `==code== ~~code~~`, ~single~, ~~longer~~~\n\n\
                      ==unclosed\nnext line==\n\n\
                      ```\n==fenced== ~~fenced~~\n```\n\n\
                      [link](https://example.com/==destination==) and &#61;&#61;encoded==";
        let spans: Vec<_> = inline_spans(source).map(|span| span.kind).collect();
        assert_eq!(spans, [InlineKind::Link]);
    }

    #[test]
    fn activates_nested_spans_independently() {
        let source = "to ***collapse* headings** in";
        let active = |text| {
            let offset = source.rfind(text).unwrap();
            inline_spans(source)
                .filter(|span| span.is_active(&(offset..offset)))
                .map(|span| span.kind)
                .collect::<Vec<_>>()
        };
        assert_eq!(active("headings"), [InlineKind::Bold]);
        assert_eq!(active("collapse"), [InlineKind::Bold, InlineKind::Italic]);
        assert_eq!(active(" in"), [InlineKind::Bold]);
        assert!(active("in").is_empty());
    }

    #[test]
    fn identifies_markers_for_nested_emphasis_and_underscores() {
        let source = "***collapse* headings** and _italic_";
        let markers: Vec<_> = inline_spans(source)
            .filter_map(|span| span.emphasis_markers())
            .collect();
        assert_eq!(markers, [[0..2, 21..23], [2..3, 11..12], [28..29, 35..36]]);
    }

    #[test]
    fn activates_only_ranges_overlapping_a_selection() {
        let source = "**one**\r\n\r\n_two_ [three](url)";
        let second = source.find('_').unwrap();
        let third = source.find('[').unwrap();
        let active: Vec<_> = inline_spans(source)
            .filter(|span| span.is_active(&(6..third)))
            .map(|span| span.kind)
            .collect();
        assert_eq!(active, [InlineKind::Bold, InlineKind::Italic]);
        assert!(!inline_spans(source).any(|span| span.is_active(&(7..second))));
    }
}
