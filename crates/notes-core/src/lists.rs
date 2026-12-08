use std::ops::Range;

use crate::{document_spans, range_is_active, DocumentSpans, LineInsertPosition, TextEdit};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum BulletMarker {
    Dash,
    Asterisk,
    Plus,
}

impl BulletMarker {
    pub fn as_char(self) -> char {
        match self {
            Self::Dash => '-',
            Self::Asterisk => '*',
            Self::Plus => '+',
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum OrderedDelimiter {
    Period,
    Paren,
}

impl OrderedDelimiter {
    pub fn as_char(self) -> char {
        match self {
            Self::Period => '.',
            Self::Paren => ')',
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ListKind {
    Bullet {
        marker: BulletMarker,
    },
    Ordered {
        number: u64,
        delimiter: OrderedDelimiter,
    },
    Task {
        marker: BulletMarker,
        checked: bool,
    },
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ListToggleKind {
    Bullet,
    Ordered,
    Task,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ListContinuationLine {
    /// Full line excluding trailing `\r` / `\n`, in UTF-8 bytes.
    pub line: Range<usize>,
    /// Leading horizontal whitespace on this continuation line (`line.start..content_start`).
    pub indent: Range<usize>,
}

impl ListContinuationLine {
    /// True when the caret is inside the leading indent or a non-empty selection overlaps it.
    pub fn is_raw_indent_active(&self, selection: &Range<usize>) -> bool {
        if self.indent.is_empty() {
            return false;
        }
        if selection.is_empty() {
            self.indent.start <= selection.start && selection.start < self.indent.end
        } else {
            selection.start < self.indent.end && self.indent.start < selection.end
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ListItemSpan {
    /// 0-based nesting depth (0 = top-level list, 1 = nested once, ...).
    pub depth: u8,
    /// Stable per-parse identifier for the containing `Tag::List` container.
    pub list_id: usize,
    /// Index of the parent `ListItemSpan` in `DocumentSpans::list_items`, if nested.
    pub parent_index: Option<usize>,
    /// Bullet or ordered metadata parsed from this item's line.
    pub kind: ListKind,
    /// Full first line of the list item, excluding trailing `\r` / `\n`, in UTF-8 bytes.
    pub line: Range<usize>,
    /// Leading indentation before the marker (`line.start..marker.start`).
    pub indent: Range<usize>,
    /// The raw list marker (`-`, `*`, `+`, `1.`, `2)`), excluding trailing whitespace.
    pub marker: Range<usize>,
    /// The marker plus its required trailing space/tab (`marker.start..content.start`).
    pub marker_with_space: Range<usize>,
    /// First-line content after the marker separator (`marker_with_space.end..line.end`).
    pub content: Range<usize>,
    /// Visual column width of `indent` (spaces = 1, tab stops at multiples of 4).
    pub indent_columns: usize,
    /// Continuation lines belonging directly to this item (wrapped/soft-break or loose paragraphs).
    pub continuation_lines: Vec<ListContinuationLine>,
}

impl ListItemSpan {
    /// Full prefix from start of line through the marker separator (`line.start..marker_with_space.end`).
    pub fn prefix(&self) -> Range<usize> {
        self.line.start..self.marker_with_space.end
    }

    /// True when the selection overlaps any part of this item's first line.
    pub fn is_active(&self, selection: &Range<usize>) -> bool {
        range_is_active(&self.line, selection)
    }

    /// True when the raw Markdown marker prefix should be revealed instead of rendered:
    /// - Caret strictly inside `line.start..marker_with_space.end` (so caret at `content.start`
    ///   keeps the bullet/number cleanly rendered while typing).
    /// - Non-empty selection overlapping `line.start..marker_with_space.end`.
    pub fn is_raw_marker_active(&self, selection: &Range<usize>) -> bool {
        let prefix = self.prefix();
        if selection.is_empty() {
            prefix.start <= selection.start && selection.start < prefix.end
        } else {
            selection.start < prefix.end && prefix.start < selection.end
        }
    }

    /// Visual column where nested children begin in CommonMark (indent + list marker width).
    /// Note that for GFM task items (`- [ ] `), the list marker is `- ` (2 columns), while
    /// `[ ] ` is parsed as part of the item content.
    pub fn content_column(&self) -> usize {
        self.indent_columns
            + match self.kind {
                ListKind::Bullet { .. } | ListKind::Task { .. } => 2,
                ListKind::Ordered { .. } => self.marker_with_space.len(),
            }
    }

    /// Display label for ordered lists (e.g. `"1."`, `"10)"`), or empty string for bullets/tasks.
    pub fn formatted_marker(&self) -> String {
        match self.kind {
            ListKind::Bullet { .. } | ListKind::Task { .. } => String::new(),
            ListKind::Ordered { number, delimiter } => format!("{number}{}", delimiter.as_char()),
        }
    }

    pub fn is_ordered(&self) -> bool {
        matches!(self.kind, ListKind::Ordered { .. })
    }

    pub fn is_task(&self) -> bool {
        matches!(self.kind, ListKind::Task { .. })
    }

    pub fn is_checked(&self) -> bool {
        matches!(self.kind, ListKind::Task { checked: true, .. })
    }

    /// Byte offset of the `' '` / `'x'` / `'X'` state character inside `[ ]` / `[x]`,
    /// for `ListKind::Task` items.
    pub fn task_state_offset(&self) -> Option<usize> {
        if self.is_task() && self.marker.len() >= 5 {
            Some(self.marker.end - 2)
        } else {
            None
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum ListTabResult {
    Edit(TextEdit),
    ConsumedNoOp,
    NotInList,
}

pub(crate) fn visual_indent_width(indent: &str) -> usize {
    let mut col = 0;
    for byte in indent.bytes() {
        if byte == b'\t' {
            col += 4 - (col % 4);
        } else {
            col += 1;
        }
    }
    col
}

pub(crate) fn parse_list_item(
    source: &str,
    item_range: Range<usize>,
    depth: u8,
    list_id: usize,
    parent_index: Option<usize>,
    ordered: bool,
) -> Option<ListItemSpan> {
    if item_range.start >= source.len() || !source.is_char_boundary(item_range.start) {
        return None;
    }

    let l_start = line_start(source, item_range.start);
    let l_end = line_end(source, item_range.start);
    // pulldown-cmark may include leading indentation in `item_range.start` for top-level items.
    let leading_ws = source[item_range.start..l_end]
        .bytes()
        .take_while(|&b| b == b' ' || b == b'\t')
        .count();
    let marker_start = item_range.start + leading_ws;
    let indent_str = &source[l_start..marker_start];
    if !indent_str.bytes().all(|b| b == b' ' || b == b'\t') {
        return None;
    }

    let rest = &source[marker_start..l_end];
    let (kind, marker_len) = if ordered {
        let digits = rest.bytes().take_while(|b| b.is_ascii_digit()).count();
        if digits == 0 || digits > 9 {
            return None;
        }
        let delim_byte = *rest.as_bytes().get(digits)?;
        let delimiter = match delim_byte {
            b'.' => OrderedDelimiter::Period,
            b')' => OrderedDelimiter::Paren,
            _ => return None,
        };
        let number = rest[..digits].parse::<u64>().ok()?;
        (ListKind::Ordered { number, delimiter }, digits + 1)
    } else {
        let first = *rest.as_bytes().first()?;
        let marker = match first {
            b'-' => BulletMarker::Dash,
            b'*' => BulletMarker::Asterisk,
            b'+' => BulletMarker::Plus,
            _ => return None,
        };
        (ListKind::Bullet { marker }, 1)
    };

    let marker_end = marker_start + marker_len;
    // Require at least one space or tab after the marker so typing `-`, `---`,
    // `*bold*`, or `1.5` never prematurely triggers list rendering.
    let sep = *source.as_bytes().get(marker_end)?;
    if sep != b' ' && sep != b'\t' {
        return None;
    }

    let (kind, full_marker_end, content_start) = match kind {
        ListKind::Bullet { marker } => {
            if let Some(checked) = parse_task_box_with_space(&source[marker_end + 1..l_end]) {
                let box_end = marker_end + 4;
                (
                    ListKind::Task { marker, checked },
                    box_end,
                    (box_end + 1).min(l_end),
                )
            } else {
                (kind, marker_end, (marker_end + 1).min(l_end))
            }
        }
        other => (other, marker_end, (marker_end + 1).min(l_end)),
    };
    let indent_columns = visual_indent_width(indent_str);

    Some(ListItemSpan {
        depth,
        list_id,
        parent_index,
        kind,
        line: l_start..l_end,
        indent: l_start..marker_start,
        marker: marker_start..full_marker_end,
        marker_with_space: marker_start..content_start,
        content: content_start..l_end,
        indent_columns,
        continuation_lines: Vec::new(),
    })
}

/// Match `[ ] `, `[x] `, or `[X] ` (or tab separator) at the start of `text`.
fn parse_task_box_with_space(text: &str) -> Option<bool> {
    let b = text.as_bytes();
    if b.len() < 4 || b[0] != b'[' || b[2] != b']' || (b[3] != b' ' && b[3] != b'\t') {
        return None;
    }
    match b[1] {
        b' ' => Some(false),
        b'x' | b'X' => Some(true),
        _ => None,
    }
}

pub(crate) fn add_continuation_lines_from_range(
    source: &str,
    item: &mut ListItemSpan,
    range: Range<usize>,
) {
    let mut pos = range.start;
    while pos < range.end {
        let l_start = line_start(source, pos);
        let l_end = line_end(source, pos);
        if l_start > item.line.start {
            let line_str = &source[l_start..l_end];
            if !line_str.trim().is_empty()
                && !item
                    .continuation_lines
                    .iter()
                    .any(|c| c.line.start == l_start)
            {
                let indent_len = line_str
                    .bytes()
                    .take_while(|&b| b == b' ' || b == b'\t')
                    .count();
                if indent_len > 0 {
                    item.continuation_lines.push(ListContinuationLine {
                        line: l_start..l_end,
                        indent: l_start..l_start + indent_len,
                    });
                }
            }
        }
        let next = l_end + line_break_len_at(source, l_end);
        if next <= pos {
            break;
        }
        pos = next;
    }
}

pub(crate) fn add_continuation_line_after_break(
    source: &str,
    item: &mut ListItemSpan,
    break_end: usize,
) {
    if break_end >= source.len() {
        return;
    }
    let l_start = line_start(source, break_end);
    let l_end = line_end(source, break_end);
    if l_start <= item.line.start {
        return;
    }
    let line_str = &source[l_start..l_end];
    if line_str.trim().is_empty() {
        return;
    }
    if item
        .continuation_lines
        .iter()
        .any(|c| c.line.start == l_start)
    {
        return;
    }
    let indent_len = line_str
        .bytes()
        .take_while(|&b| b == b' ' || b == b'\t')
        .count();
    if indent_len > 0 {
        item.continuation_lines.push(ListContinuationLine {
            line: l_start..l_end,
            indent: l_start..l_start + indent_len,
        });
    }
}

/// CommonMark §5.2 forbids empty list items (`- `, `1. `, `  - `) from interrupting a
/// paragraph, so `pulldown-cmark` omits them when typed directly below prose or a parent
/// item before any text is entered. Augment `list_items` with empty list lines (outside
/// code blocks, blockquotes, tables, and HTML blocks) so they render and respond to list
/// editing immediately as soon as the space after the marker is typed.
pub(crate) fn augment_empty_list_items(
    source: &str,
    items: &mut Vec<ListItemSpan>,
    excluded_ranges: &[Range<usize>],
    next_list_id: &mut usize,
) {
    let mut pos = 0usize;
    while pos < source.len() {
        let l_start = pos;
        let l_end = line_end(source, pos);
        let next_pos = l_end + line_break_len_at(source, l_end);

        let already_item = items.iter().any(|item| item.line.start == l_start);
        let excluded = excluded_ranges
            .iter()
            .any(|r| r.start <= l_start && l_start < r.end);

        if !already_item && !excluded {
            if let Some((indent_len, marker_len, kind)) = parse_empty_list_line(&source[l_start..l_end])
            {
                let indent_str = &source[l_start..l_start + indent_len];
                let indent_columns = visual_indent_width(indent_str);
                let marker_start = l_start + indent_len;
                let marker_end = marker_start + marker_len;
                let content_start = marker_end + 1;

                // Remove this line from any item's continuation_lines (e.g. when pulldown-cmark
                // parsed an indented empty `- ` under `- Parent` as a lazy continuation line).
                for existing in items.iter_mut() {
                    existing
                        .continuation_lines
                        .retain(|c| c.line.start != l_start);
                }

                let insert_idx = items.partition_point(|it| it.line.start < l_start);
                let placement = resolve_empty_item_placement(
                    source,
                    &items[..insert_idx],
                    items.get(insert_idx),
                    l_start,
                    l_end,
                    indent_columns,
                    kind,
                    next_list_id,
                );

                // Indented code block guard: >= 4 columns of indentation is only a list item
                // if it belongs inside a contiguous preceding list item.
                if let Some((depth, list_id, parent_index)) = placement {
                    let new_item = ListItemSpan {
                        depth,
                        list_id,
                        parent_index,
                        kind,
                        line: l_start..l_end,
                        indent: l_start..marker_start,
                        marker: marker_start..marker_end,
                        marker_with_space: marker_start..content_start,
                        content: content_start..l_end,
                        indent_columns,
                        continuation_lines: Vec::new(),
                    };

                    for existing in items.iter_mut() {
                        if let Some(p) = existing.parent_index.as_mut() {
                            if *p >= insert_idx {
                                *p += 1;
                            }
                        }
                    }
                    items.insert(insert_idx, new_item);
                }
            }
        }

        if next_pos <= pos {
            break;
        }
        pos = next_pos;
    }
}

fn parse_empty_list_line(line: &str) -> Option<(usize, usize, ListKind)> {
    let bytes = line.as_bytes();
    let indent_len = bytes
        .iter()
        .take_while(|&&b| b == b' ' || b == b'\t')
        .count();
    let rest = &line[indent_len..];
    let rest_bytes = rest.as_bytes();
    let &first = rest_bytes.first()?;

    let (kind, marker_len) = if matches!(first, b'-' | b'*' | b'+') {
        let marker = match first {
            b'-' => BulletMarker::Dash,
            b'*' => BulletMarker::Asterisk,
            _ => BulletMarker::Plus,
        };
        (ListKind::Bullet { marker }, 1)
    } else if first.is_ascii_digit() {
        let digits = rest_bytes
            .iter()
            .take_while(|b| b.is_ascii_digit())
            .count();
        if digits == 0 || digits > 9 {
            return None;
        }
        let delim = match *rest_bytes.get(digits)? {
            b'.' => OrderedDelimiter::Period,
            b')' => OrderedDelimiter::Paren,
            _ => return None,
        };
        let number = rest[..digits].parse::<u64>().ok()?;
        (
            ListKind::Ordered {
                number,
                delimiter: delim,
            },
            digits + 1,
        )
    } else {
        return None;
    };

    // Must have a trailing space or tab separator, and nothing but horizontal whitespace after it
    // (or a GFM task box `[ ] ` / `[x] ` followed by horizontal whitespace only).
    let sep = *rest_bytes.get(marker_len)?;
    if sep != b' ' && sep != b'\t' {
        return None;
    }
    let after_sep = &rest[marker_len + 1..];
    if let ListKind::Bullet { marker } = kind {
        if let Some(checked) = parse_task_box_with_space(after_sep) {
            if after_sep[4..].trim().is_empty() {
                return Some((indent_len, marker_len + 4, ListKind::Task { marker, checked }));
            }
            return None;
        }
    }
    if !after_sep.trim().is_empty() {
        return None;
    }

    Some((indent_len, marker_len, kind))
}

#[allow(clippy::too_many_arguments)]
fn resolve_empty_item_placement(
    source: &str,
    preceding: &[ListItemSpan],
    following: Option<&ListItemSpan>,
    line_start_pos: usize,
    line_end_pos: usize,
    indent_columns: usize,
    kind: ListKind,
    next_list_id: &mut usize,
) -> Option<(u8, usize, Option<usize>)> {
    let same_kind = |other: ListKind| match (other, kind) {
        (ListKind::Bullet { marker: a }, ListKind::Bullet { marker: b })
        | (ListKind::Task { marker: a, .. }, ListKind::Task { marker: b, .. })
        | (ListKind::Bullet { marker: a }, ListKind::Task { marker: b, .. })
        | (ListKind::Task { marker: a, .. }, ListKind::Bullet { marker: b }) => a == b,
        (ListKind::Ordered { delimiter: a, .. }, ListKind::Ordered { delimiter: b, .. }) => a == b,
        _ => false,
    };

    let matching_following_list_id = |depth: u8, parent_index: Option<usize>| -> Option<usize> {
        let next = following?;
        if next.depth == depth
            && next.parent_index == parent_index
            && next.indent_columns == indent_columns
            && same_kind(next.kind)
            && gap_is_blank_lines(source, line_end_pos, next.line.start)
        {
            Some(next.list_id)
        } else {
            None
        }
    };

    if let Some((last_idx, last)) = preceding.iter().enumerate().last() {
        if lines_are_contiguous_to_offset(source, last, line_start_pos) {
            // Walk back across contiguous items in this list block to find either a matching
            // parent (content_column <= indent_columns) or a same-level sibling.
            for idx in (0..=last_idx).rev() {
                let candidate = &preceding[idx];
                if idx < last_idx
                    && !lines_are_list_contiguous(source, candidate, &preceding[idx + 1])
                {
                    break;
                }
                if candidate.indent_columns == indent_columns {
                    let list_id = if same_kind(candidate.kind) {
                        candidate.list_id
                    } else if let Some(id) =
                        matching_following_list_id(candidate.depth, candidate.parent_index)
                    {
                        id
                    } else {
                        let id = *next_list_id;
                        *next_list_id += 1;
                        id
                    };
                    return Some((candidate.depth, list_id, candidate.parent_index));
                }
                if candidate.content_column() <= indent_columns {
                    let depth = candidate.depth.saturating_add(1);
                    let list_id = matching_following_list_id(depth, Some(idx)).unwrap_or_else(|| {
                        let id = *next_list_id;
                        *next_list_id += 1;
                        id
                    });
                    return Some((depth, list_id, Some(idx)));
                }
            }
        }
    }

    // Outside a parent list, 4+ columns of indentation is an indented code block, not a list.
    if indent_columns >= 4 {
        return None;
    }

    let list_id = matching_following_list_id(0, None).unwrap_or_else(|| {
        let id = *next_list_id;
        *next_list_id += 1;
        id
    });
    Some((0, list_id, None))
}

fn gap_is_blank_lines(source: &str, start: usize, end: usize) -> bool {
    start <= end && source[start..end].trim().is_empty()
}

fn lines_are_contiguous_to_offset(
    source: &str,
    prev: &ListItemSpan,
    target_line_start: usize,
) -> bool {
    if prev.line.end >= target_line_start {
        return false;
    }
    let between = &source[prev.line.end..target_line_start];
    let mut offset = prev.line.end;
    for raw in between.split_inclusive('\n') {
        let l_start = offset;
        let l_end = offset + raw.trim_end_matches(['\r', '\n']).len();
        offset += raw.len();
        if l_start == prev.line.end {
            continue;
        }
        let text = &source[l_start..l_end];
        if text.trim().is_empty() {
            continue;
        }
        let is_prev_cont = prev
            .continuation_lines
            .iter()
            .any(|c| c.line.start == l_start);
        if !is_prev_cont {
            return false;
        }
    }
    true
}

/// Insert a new sibling list item above or below the list item containing `selection`
/// (without modifying existing item text) and place the caret after the new item's marker.
/// Returns `None` if the anchor line is not inside a list item.
pub(crate) fn insert_list_item_line(
    source: &str,
    selection: Range<usize>,
    position: LineInsertPosition,
) -> Option<TextEdit> {
    if !valid_selection(source, &selection) {
        return None;
    }

    let spans = document_spans(source);
    if spans.list_items.is_empty() {
        return None;
    }

    let anchor = match position {
        LineInsertPosition::Above => selection.start,
        LineInsertPosition::Below => {
            if selection.is_empty() {
                selection.end
            } else {
                let selected = &source[selection.clone()];
                if selected.ends_with("\r\n") {
                    selection.end - 2
                } else if selected.ends_with('\n') || selected.ends_with('\r') {
                    selection.end - 1
                } else {
                    selection.end
                }
            }
        }
    };

    let anchor_line_start = line_start(source, anchor);
    let anchor_line_end = line_end(source, anchor);
    let item = spans.list_items.iter().find(|item| {
        item.line.start == anchor_line_start
            || item
                .continuation_lines
                .iter()
                .any(|c| c.line.start == anchor_line_start)
    })?;

    let line_ending = detect_line_ending(source);
    let indent_str = &source[item.indent.clone()];

    match position {
        LineInsertPosition::Above => {
            let offset = item.line.start;
            let new_prefix = match item.kind {
                ListKind::Bullet { marker } => format!("{indent_str}{} ", marker.as_char()),
                ListKind::Task { marker, .. } => format!("{indent_str}{} [ ] ", marker.as_char()),
                ListKind::Ordered { number, delimiter } => {
                    format!("{indent_str}{number}{} ", delimiter.as_char())
                }
            };
            let inserted = format!("{new_prefix}{line_ending}");
            let mut draft = replace_slice(source, offset..offset, &inserted);
            let caret = offset + new_prefix.len();
            let mut sel = caret..caret;
            if item.is_ordered() {
                renumber_ordered_at_line(&mut draft, offset, None, &mut sel);
            }
            Some(text_edit_from_diff(source, draft, sel))
        }
        LineInsertPosition::Below => {
            let offset = anchor_line_end;
            let new_prefix = match item.kind {
                ListKind::Bullet { marker } => format!("{indent_str}{} ", marker.as_char()),
                ListKind::Task { marker, .. } => format!("{indent_str}{} [ ] ", marker.as_char()),
                ListKind::Ordered { number, delimiter } => {
                    format!("{indent_str}{}{} ", number + 1, delimiter.as_char())
                }
            };
            let inserted = format!("{line_ending}{new_prefix}");
            let mut draft = replace_slice(source, offset..offset, &inserted);
            let new_line_start = offset + line_ending.len();
            let caret = new_line_start + new_prefix.len();
            let mut sel = caret..caret;
            if item.is_ordered() {
                renumber_ordered_at_line(&mut draft, new_line_start, None, &mut sel);
            }
            Some(text_edit_from_diff(source, draft, sel))
        }
    }
}

/// Handle `Enter` inside a list item:
/// - On a non-empty item (caret at or after `content.start`): splits the line and continues
///   the list with the next bullet or incremented number, renumbering subsequent siblings.
/// - On an empty nested item: outdents one level (matching the parent list's style).
/// - On an empty top-level item: removes the marker to exit the list cleanly.
pub fn list_enter(source: &str, selection: Range<usize>) -> Option<TextEdit> {
    if !valid_selection(source, &selection) {
        return None;
    }

    let spans = document_spans(source);
    let (item_idx, item) = spans
        .list_items
        .iter()
        .enumerate()
        .find(|(_, item)| item.line.start <= selection.start && selection.start <= item.line.end)?;

    // Only handle single-line selections/carets starting at or after content start.
    if selection.end > item.line.end || selection.start < item.content.start {
        return None;
    }

    let is_empty_item = selection.is_empty() && source[item.content.clone()].trim().is_empty();
    if is_empty_item {
        if item.depth > 0 {
            // Outdent nested empty item to parent level, matching parent list style.
            let parent = item
                .parent_index
                .and_then(|idx| spans.list_items.get(idx))?;
            let parent_indent = &source[parent.indent.clone()];
            let (new_prefix, parent_list_id) = match parent.kind {
                ListKind::Bullet { marker } => {
                    (format!("{parent_indent}{} ", marker.as_char()), None)
                }
                ListKind::Task { marker, .. } => {
                    (format!("{parent_indent}{} [ ] ", marker.as_char()), None)
                }
                ListKind::Ordered { number, delimiter } => (
                    format!("{parent_indent}{}{} ", number + 1, delimiter.as_char()),
                    Some(parent.list_id),
                ),
            };
            let mut draft = replace_slice(source, item.line.clone(), &new_prefix);
            let new_caret = item.line.start + new_prefix.len();
            let mut sel = new_caret..new_caret;
            if parent_list_id.is_some() {
                renumber_ordered_at_line(&mut draft, item.line.start, None, &mut sel);
            }
            // If there were remaining ordered siblings below this empty nested item,
            // they are now a fresh sublist (or split). Leave or renumber cleanly.
            return Some(text_edit_from_diff(source, draft, sel));
        }

        // Top-level empty item: remove marker and exit list.
        let draft = replace_slice(source, item.line.clone(), "");
        let caret = item.line.start;
        return Some(text_edit_from_diff(source, draft, caret..caret));
    }

    let line_ending = detect_line_ending(source);
    let indent_str = &source[item.indent.clone()];
    let next_prefix = match item.kind {
        ListKind::Bullet { marker } => format!("{indent_str}{} ", marker.as_char()),
        ListKind::Task { marker, .. } => format!("{indent_str}{} [ ] ", marker.as_char()),
        ListKind::Ordered { number, delimiter } => {
            format!("{indent_str}{}{} ", number + 1, delimiter.as_char())
        }
    };
    let inserted = format!("{line_ending}{next_prefix}");
    let mut draft = replace_slice(source, selection.clone(), &inserted);
    let caret = selection.start + inserted.len();
    let mut sel = caret..caret;

    if item.is_ordered() {
        let new_line_start = selection.start + line_ending.len();
        let _ = item_idx;
        renumber_ordered_at_line(&mut draft, new_line_start, None, &mut sel);
    }

    Some(text_edit_from_diff(source, draft, sel))
}

/// Handle `Shift+Enter` inside a list item or its continuation line: inserts a soft-break
/// continuation line indented to align with the item's content column.
pub fn list_shift_enter(source: &str, selection: Range<usize>) -> Option<TextEdit> {
    if !valid_selection(source, &selection) {
        return None;
    }

    let spans = document_spans(source);
    let item = spans.list_items.iter().find(|item| {
        if item.line.start <= selection.start
            && selection.end <= item.line.end
            && selection.start >= item.content.start
        {
            return true;
        }
        item.continuation_lines.iter().any(|cont| {
            cont.line.start <= selection.start
                && selection.end <= cont.line.end
                && selection.start >= cont.indent.end
        })
    })?;

    let line_ending = detect_line_ending(source);
    let cont_indent = " ".repeat(item.content_column());
    let inserted = format!("{line_ending}{cont_indent}");
    let draft = replace_slice(source, selection.clone(), &inserted);
    let caret = selection.start + inserted.len();
    Some(text_edit_from_diff(source, draft, caret..caret))
}

/// Handle `Backspace` with no selection when the caret is right at `content.start` of a list item
/// (or right after a continuation line's leading indent):
/// - Nested list item at `content.start`: outdents one level.
/// - Top-level list item at `content.start`: removes the list marker (and renumbers following
///   siblings if the first ordered item was removed).
/// - Continuation line right after its indent: joins back with the preceding line.
pub fn list_backspace(source: &str, pos: usize) -> Option<TextEdit> {
    if pos > source.len() || !source.is_char_boundary(pos) {
        return None;
    }

    let spans = document_spans(source);
    for (idx, item) in spans.list_items.iter().enumerate() {
        if pos == item.content.start {
            if item.depth > 0 {
                return outdent_items(source, &spans.list_items, &[idx], pos..pos);
            }

            let was_ordered = item.is_ordered();
            let following_same_list = spans
                .list_items
                .get(idx + 1)
                .filter(|next| next.list_id == item.list_id && next.is_ordered());
            let is_first_in_list = idx == 0
                || spans
                    .list_items
                    .get(idx - 1)
                    .is_none_or(|prev| prev.list_id != item.list_id);

            let prefix = item.prefix();
            let mut edits: Vec<(Range<usize>, String)> = vec![(prefix, String::new())];
            let mut next_line_start = None;
            if was_ordered && is_first_in_list {
                if let Some(next) = following_same_list {
                    // CommonMark only allows ordered lists starting with `1.` to interrupt
                    // a preceding paragraph, so rewrite the new first item's digits to `1`
                    // before re-parsing and renumbering subsequent siblings.
                    let digits_range = next.marker.start..next.marker.end - 1;
                    edits.push((digits_range, String::from("1")));
                    next_line_start = Some(next.line.start);
                }
            }
            let (mut draft, mut sel) = apply_replacements(source, &edits, item.line.start..item.line.start);
            if let Some(orig_next_start) = next_line_start {
                let shifted_next = orig_next_start.saturating_sub(item.prefix().len());
                renumber_ordered_at_line(&mut draft, shifted_next, Some(1), &mut sel);
            }
            return Some(text_edit_from_diff(source, draft, sel));
        }

        for cont in &item.continuation_lines {
            if pos == cont.indent.end && !cont.indent.is_empty() {
                let prev_break = line_break_len_before(source, cont.line.start);
                if prev_break > 0 {
                    let remove_start = cont.line.start - prev_break;
                    let draft = replace_slice(source, remove_start..cont.indent.end, "");
                    return Some(text_edit_from_diff(
                        source,
                        draft,
                        remove_start..remove_start,
                    ));
                }
            }
        }
    }

    None
}

/// Return the content start offset if `pos` is strictly inside a list item's text content
/// (for macOS `Cmd+Backspace` so deleting to start of line stops before the bullet/number).
pub fn list_line_content_start(source: &str, pos: usize) -> Option<usize> {
    if pos > source.len() || !source.is_char_boundary(pos) {
        return None;
    }
    let spans = document_spans(source);
    spans
        .list_items
        .iter()
        .find(|item| item.content.start < pos && pos <= item.line.end)
        .map(|item| item.content.start)
}

/// Handle `Tab` (indent) and `Shift+Tab` (outdent) on one or more list items.
pub fn list_tab(source: &str, selection: Range<usize>, backwards: bool) -> ListTabResult {
    if !valid_selection(source, &selection) {
        return ListTabResult::NotInList;
    }

    let spans = document_spans(source);
    if spans.list_items.is_empty() {
        return ListTabResult::NotInList;
    }

    let touched_lines = selected_line_ranges(source, &selection);
    if touched_lines.is_empty() {
        return ListTabResult::NotInList;
    }

    let mut indices = Vec::new();
    let mut has_non_blank_non_list = false;
    for &(l_start, l_end) in &touched_lines {
        if let Some(idx) = spans
            .list_items
            .iter()
            .position(|item| item.line.start == l_start)
        {
            indices.push(idx);
        } else if !source[l_start..l_end].trim().is_empty() {
            // Check if this line is a continuation line of an already-touched list item.
            let is_cont_of_selected = indices.iter().any(|&i| {
                spans.list_items[i]
                    .continuation_lines
                    .iter()
                    .any(|c| c.line.start == l_start)
            });
            if !is_cont_of_selected {
                has_non_blank_non_list = true;
            }
        }
    }

    if indices.is_empty() || has_non_blank_non_list {
        return ListTabResult::NotInList;
    }

    if backwards {
        match outdent_items(source, &spans.list_items, &indices, selection) {
            Some(edit) => ListTabResult::Edit(edit),
            None => ListTabResult::ConsumedNoOp,
        }
    } else {
        match indent_items(source, &spans.list_items, &indices, selection) {
            Some(edit) => ListTabResult::Edit(edit),
            None => ListTabResult::ConsumedNoOp,
        }
    }
}

fn indent_items(
    source: &str,
    items: &[ListItemSpan],
    indices: &[usize],
    selection: Range<usize>,
) -> Option<TextEdit> {
    let first_idx = *indices.first()?;
    let first = &items[first_idx];

    // Must have an immediately preceding sibling item at the same depth (or deeper, meaning
    // we find the nearest preceding item at `first.depth` without intervening non-list blocks).
    if first_idx == 0 {
        return None;
    }
    let prev = &items[first_idx - 1];
    if !lines_are_list_contiguous(source, prev, first) {
        return None;
    }
    if first.depth > prev.depth {
        // Already nested one level deeper than the immediately preceding item.
        return None;
    }

    // Find the item at `first.depth` that will become the parent of `first`.
    let target_parent = (0..first_idx)
        .rev()
        .map(|i| &items[i])
        .find(|candidate| candidate.depth == first.depth)?;

    // CommonMark requires child indentation >= parent's content column.
    let needed_indent = target_parent
        .content_column()
        .saturating_sub(first.indent_columns)
        .max(2);
    let pad = " ".repeat(needed_indent);

    // Did `first` join an existing ordered sublist immediately above it?
    let joined_existing_ordered_sublist = prev.depth == first.depth + 1 && prev.is_ordered();

    // Collect every line start that needs `pad` prepended (selected items + their continuation lines).
    let mut insert_positions = Vec::new();
    for &idx in indices {
        let item = &items[idx];
        insert_positions.push(item.line.start);
        for cont in &item.continuation_lines {
            insert_positions.push(cont.line.start);
        }
    }
    insert_positions.sort_unstable();
    insert_positions.dedup();

    // Build sorted non-overlapping edits; when starting a brand-new nested ordered sublist,
    // immediately set `first`'s digits to `1` so CommonMark recognizes it as interrupting
    // the parent item's paragraph.
    let mut edits: Vec<(Range<usize>, String)> = insert_positions
        .iter()
        .map(|&pos| (pos..pos, pad.clone()))
        .collect();
    if first.is_ordered() && !joined_existing_ordered_sublist {
        let digits_range = first.marker.start..first.marker.end - 1;
        edits.push((digits_range, String::from("1")));
    }
    edits.sort_by_key(|(r, _)| (r.start, r.end));

    let (mut draft, mut sel) = apply_replacements(source, &edits, selection);

    // Track line starts of affected items in `draft` for clean ordered renumbering.
    let new_first_line_start = shift_offset_after_edits(first.line.start, &edits);

    // 1. Renumber the newly nested ordered list (starting at 1 if it's a brand-new sublist).
    if first.is_ordered() {
        let forced = (!joined_existing_ordered_sublist).then_some(1);
        renumber_ordered_at_line(&mut draft, new_first_line_start, forced, &mut sel);
    }

    // 2. Renumber the original parent-level ordered list (starting from `target_parent`).
    if target_parent.is_ordered() {
        renumber_ordered_at_line(&mut draft, target_parent.line.start, None, &mut sel);
    }

    // 3. If other ordered items inside `indices` had nested ordered sublists, renumber them too.
    for &idx in indices.iter().skip(1) {
        if items[idx].is_ordered() {
            let shifted = shift_offset_after_edits(items[idx].line.start, &edits);
            renumber_ordered_at_line(&mut draft, shifted, None, &mut sel);
        }
    }

    Some(text_edit_from_diff(source, draft, sel))
}

fn outdent_items(
    source: &str,
    items: &[ListItemSpan],
    indices: &[usize],
    selection: Range<usize>,
) -> Option<TextEdit> {
    let any_indented = indices
        .iter()
        .any(|&idx| items[idx].depth > 0 || !items[idx].indent.is_empty());
    if !any_indented {
        return None;
    }

    // Compute per-line edits (indent slice to remove from each line start, plus resetting
    // any newly orphaned ordered sublist's first item to `1` so CommonMark still nests it).
    let mut edits: Vec<(Range<usize>, String)> = Vec::new();
    let mut parent_line_starts: Vec<usize> = Vec::new();
    let mut next_sibling_line_starts: Vec<usize> = Vec::new();

    for &idx in indices {
        let item = &items[idx];
        if item.indent.is_empty() {
            continue;
        }
        let target_indent = item
            .parent_index
            .and_then(|p| items.get(p))
            .map(|parent| {
                parent_line_starts.push(parent.line.start);
                &source[parent.indent.clone()]
            })
            .unwrap_or("");

        let current_indent = &source[item.indent.clone()];
        let remove_bytes = if current_indent.len() > target_indent.len() {
            current_indent.len() - target_indent.len()
        } else {
            current_indent.len()
        };
        if remove_bytes == 0 {
            continue;
        }

        // Remove from start of line, leaving `target_indent`.
        edits.push((item.line.start..item.line.start + remove_bytes, String::new()));
        for cont in &item.continuation_lines {
            let cont_remove = remove_bytes.min(cont.indent.len());
            if cont_remove > 0 {
                edits.push((cont.line.start..cont.line.start + cont_remove, String::new()));
            }
        }

        // Track immediately following item in the old list that is NOT also being outdented.
        if let Some(next) = items.get(idx + 1) {
            if next.list_id == item.list_id && !indices.contains(&(idx + 1)) {
                next_sibling_line_starts.push(next.line.start);
                if next.is_ordered() {
                    let digits_range = next.marker.start..next.marker.end - 1;
                    edits.push((digits_range, String::from("1")));
                }
            }
        }
    }

    if edits.is_empty() {
        return None;
    }
    edits.sort_by_key(|(r, _)| (r.start, r.end));

    let (mut draft, mut sel) = apply_replacements(source, &edits, selection);

    // Renumber:
    // 1. Any parent ordered list we outdented into.
    for p_start in parent_line_starts {
        let shifted = shift_offset_after_edits(p_start, &edits);
        renumber_ordered_at_line(&mut draft, shifted, None, &mut sel);
    }

    // 2. The outdented items themselves (in case they became top-level ordered lists).
    for &idx in indices {
        if items[idx].is_ordered() {
            let shifted = shift_offset_after_edits(items[idx].line.start, &edits);
            renumber_ordered_at_line(&mut draft, shifted, None, &mut sel);
        }
    }

    // 3. Any remaining items that were below an outdented item in its old sublist
    //    now start a fresh nested sublist at `1.`.
    for next_start in next_sibling_line_starts {
        let shifted = shift_offset_after_edits(next_start, &edits);
        let post_spans = document_spans(&draft);
        if let Some(pos_idx) = post_spans
            .list_items
            .iter()
            .position(|it| it.line.start == shifted && it.is_ordered())
        {
            let is_first = pos_idx == 0
                || post_spans.list_items[pos_idx - 1].list_id
                    != post_spans.list_items[pos_idx].list_id;
            let forced = is_first.then_some(1);
            renumber_ordered_at_line(&mut draft, shifted, forced, &mut sel);
        }
    }

    Some(text_edit_from_diff(source, draft, sel))
}

/// Lines a list toggle acts on: the current line, or every non-blank selected line.
pub(crate) fn list_toggle_target_lines(source: &str, selection: &Range<usize>) -> Option<Vec<(usize, usize)>> {
    if !valid_selection(source, selection) {
        return None;
    }

    let all_lines = selected_line_ranges(source, selection);
    if all_lines.is_empty() {
        return None;
    }

    // For multi-line selections, skip completely blank lines; for a single empty line, toggle it.
    if all_lines.len() == 1 {
        return Some(all_lines);
    }
    let non_blank: Vec<_> = all_lines
        .iter()
        .copied()
        .filter(|&(s, e)| !source[s..e].trim().is_empty())
        .collect();
    Some(if non_blank.is_empty() { all_lines } else { non_blank })
}

fn all_lines_match_list_kind(
    spans: &DocumentSpans,
    target_lines: &[(usize, usize)],
    target: ListToggleKind,
) -> bool {
    target_lines.iter().all(|&(l_start, _)| {
        spans
            .list_items
            .iter()
            .find(|item| item.line.start == l_start)
            .is_some_and(|item| match target {
                ListToggleKind::Bullet => matches!(item.kind, ListKind::Bullet { .. }),
                ListToggleKind::Ordered => item.is_ordered(),
                ListToggleKind::Task => item.is_task(),
            })
    })
}

/// Whether every line `toggle_list` would act on already has the `target` list kind,
/// i.e. whether toggling would remove the list formatting.
pub fn list_kind_active(
    source: &str,
    spans: &DocumentSpans,
    selection: &Range<usize>,
    target: ListToggleKind,
) -> bool {
    list_toggle_target_lines(source, selection)
        .is_some_and(|lines| all_lines_match_list_kind(spans, &lines, target))
}

/// Toggle bulleted or numbered list formatting on the current line or all selected lines.
pub fn toggle_list(
    source: &str,
    selection: Range<usize>,
    target: ListToggleKind,
) -> Option<TextEdit> {
    let target_lines = list_toggle_target_lines(source, &selection)?;

    let spans = document_spans(source);
    let item_for_line = |l_start: usize| {
        spans
            .list_items
            .iter()
            .find(|item| item.line.start == l_start)
    };

    if all_lines_match_list_kind(&spans, &target_lines, target) {
        // Remove list markers from all target lines.
        let removals: Vec<Range<usize>> = target_lines
            .iter()
            .filter_map(|&(l_start, _)| item_for_line(l_start).map(|item| item.prefix()))
            .collect();
        if removals.is_empty() {
            return None;
        }
        let (draft, sel) = remove_ranges(source, &removals, selection);
        return Some(text_edit_from_diff(source, draft, sel));
    }

    // Convert or add markers on each target line.
    // Track per-depth numbering and parent content columns so nested bullet->ordered
    // conversions maintain valid CommonMark indentation (e.g. `1. ` requires >= 3 spaces).
    let mut depth_numbers: Vec<(u8, u64)> = Vec::new();
    let mut depth_content_cols: Vec<(u8, usize)> = Vec::new();
    let mut edits: Vec<(Range<usize>, String)> = Vec::new();

    for &(l_start, l_end) in &target_lines {
        let existing = item_for_line(l_start);
        let (depth, base_indent, replace_range) = if let Some(item) = existing {
            (item.depth, source[item.indent.clone()].to_string(), item.prefix())
        } else {
            let line_str = &source[l_start..l_end];
            let ws_len = line_str
                .bytes()
                .take_while(|&b| b == b' ' || b == b'\t')
                .count();
            (0u8, source[l_start..l_start + ws_len].to_string(), l_start..l_start + ws_len)
        };

        // Prune deeper levels from tracking stacks.
        depth_numbers.retain(|&(d, _)| d <= depth);
        depth_content_cols.retain(|&(d, _)| d < depth);

        let effective_indent = if depth > 0 {
            if let Some(&(_, parent_col)) = depth_content_cols.last() {
                if visual_indent_width(&base_indent) < parent_col {
                    " ".repeat(parent_col)
                } else {
                    base_indent
                }
            } else {
                base_indent
            }
        } else {
            base_indent
        };

        let replacement = match target {
            ListToggleKind::Bullet => {
                let marker_char = existing
                    .and_then(|it| match it.kind {
                        ListKind::Bullet { marker } | ListKind::Task { marker, .. } => {
                            Some(marker.as_char())
                        }
                        ListKind::Ordered { .. } => None,
                    })
                    .unwrap_or('-');
                let res = format!("{effective_indent}{marker_char} ");
                depth_content_cols.push((depth, visual_indent_width(&effective_indent) + 2));
                res
            }
            ListToggleKind::Task => {
                let (marker_char, checked) = existing
                    .and_then(|it| match it.kind {
                        ListKind::Task { marker, checked } => Some((marker.as_char(), checked)),
                        ListKind::Bullet { marker } => Some((marker.as_char(), false)),
                        ListKind::Ordered { .. } => None,
                    })
                    .unwrap_or(('-', false));
                let box_char = if checked { 'x' } else { ' ' };
                let res = format!("{effective_indent}{marker_char} [{box_char}] ");
                depth_content_cols.push((depth, visual_indent_width(&effective_indent) + 2));
                res
            }
            ListToggleKind::Ordered => {
                let next_num = if let Some(entry) =
                    depth_numbers.iter_mut().find(|(d, _)| *d == depth)
                {
                    entry.1 += 1;
                    entry.1
                } else {
                    depth_numbers.push((depth, 1));
                    1
                };
                let delim = existing
                    .and_then(|it| match it.kind {
                        ListKind::Ordered { delimiter, .. } => Some(delimiter.as_char()),
                        ListKind::Bullet { .. } | ListKind::Task { .. } => None,
                    })
                    .unwrap_or('.');
                let marker_part = format!("{next_num}{delim} ");
                depth_content_cols
                    .push((depth, visual_indent_width(&effective_indent) + marker_part.len()));
                format!("{effective_indent}{marker_part}")
            }
        };

        edits.push((replace_range, replacement));
    }

    let (mut draft, mut sel) = apply_replacements(source, &edits, selection);

    // If we converted to an ordered list and it connects to an ordered list directly above/below,
    // renumber the combined ordered list cleanly.
    if target == ListToggleKind::Ordered {
        if let Some(&(first_l_start, _)) = target_lines.first() {
            renumber_ordered_at_line(&mut draft, first_l_start, None, &mut sel);
        }
    }

    Some(text_edit_from_diff(source, draft, sel))
}

/// Toggle the checked state (`[ ]` ↔ `[x]`) of the task list item starting at `line_start_pos`,
/// preserving the caller's existing selection unchanged.
pub fn toggle_checkbox_at_line(
    source: &str,
    line_start_pos: usize,
    current_selection: Range<usize>,
) -> Option<TextEdit> {
    if line_start_pos >= source.len() || !source.is_char_boundary(line_start_pos) {
        return None;
    }
    let spans = document_spans(source);
    let item = spans
        .list_items
        .iter()
        .find(|item| item.line.start == line_start_pos && item.is_task())?;
    let state_offset = item.task_state_offset()?;
    let replacement = if item.is_checked() { " " } else { "x" };
    let selection = if valid_selection(source, &current_selection) {
        current_selection
    } else {
        item.content.start..item.content.start
    };
    Some(TextEdit {
        range: state_offset..state_offset + 1,
        replacement: replacement.to_string(),
        selection,
    })
}

/// Toggle task completion across the current line or selected lines:
/// - If every non-blank touched line is a task item: unchecks all if all are checked,
///   otherwise checks all unchecked ones.
/// - Otherwise converts the touched line(s) into unchecked task items (`- [ ] `).
pub fn toggle_task_completion(source: &str, selection: Range<usize>) -> Option<TextEdit> {
    if !valid_selection(source, &selection) {
        return None;
    }

    let all_lines = selected_line_ranges(source, &selection);
    if all_lines.is_empty() {
        return None;
    }

    let target_lines: Vec<(usize, usize)> = if all_lines.len() == 1 {
        all_lines
    } else {
        let non_blank: Vec<_> = all_lines
            .iter()
            .copied()
            .filter(|&(s, e)| !source[s..e].trim().is_empty())
            .collect();
        if non_blank.is_empty() {
            all_lines
        } else {
            non_blank
        }
    };

    let spans = document_spans(source);
    let tasks: Vec<&ListItemSpan> = target_lines
        .iter()
        .filter_map(|&(l_start, _)| {
            spans
                .list_items
                .iter()
                .find(|item| item.line.start == l_start && item.is_task())
        })
        .collect();

    if tasks.len() == target_lines.len() {
        let all_checked = tasks.iter().all(|item| item.is_checked());
        let next_char = if all_checked { " " } else { "x" };
        let edits: Vec<(Range<usize>, String)> = tasks
            .iter()
            .filter_map(|item| {
                let offset = item.task_state_offset()?;
                if (all_checked && item.is_checked()) || (!all_checked && !item.is_checked()) {
                    Some((offset..offset + 1, next_char.to_string()))
                } else {
                    None
                }
            })
            .collect();
        if edits.is_empty() {
            return None;
        }
        let (draft, sel) = apply_replacements(source, &edits, selection);
        return Some(text_edit_from_diff(source, draft, sel));
    }

    toggle_list(source, selection, ListToggleKind::Task)
}

fn renumber_ordered_at_line(
    draft: &mut String,
    target_line_start: usize,
    forced_start: Option<u64>,
    selection: &mut Range<usize>,
) {
    let spans = document_spans(draft);
    let Some(anchor) = spans
        .list_items
        .iter()
        .find(|item| item.line.start == target_line_start && item.is_ordered())
    else {
        return;
    };
    let list_id = anchor.list_id;

    let siblings: Vec<&ListItemSpan> = spans
        .list_items
        .iter()
        .filter(|item| item.list_id == list_id && item.is_ordered())
        .collect();
    let Some(first) = siblings.first() else {
        return;
    };

    let start_number = forced_start.unwrap_or(match first.kind {
        ListKind::Ordered { number, .. } => number,
        ListKind::Bullet { .. } | ListKind::Task { .. } => 1,
    });

    let mut replacements: Vec<(Range<usize>, String)> = Vec::new();
    for (idx, item) in siblings.iter().enumerate() {
        let ListKind::Ordered { number, .. } = item.kind else {
            continue;
        };
        let expected = start_number.saturating_add(idx as u64);
        if number != expected {
            // Replace only the digits before `.` or `)`.
            let digits_range = item.marker.start..item.marker.end - 1;
            replacements.push((digits_range, expected.to_string()));
        }
    }

    if replacements.is_empty() {
        return;
    }

    let (updated, new_sel) = apply_replacements(draft, &replacements, selection.clone());
    *draft = updated;
    *selection = new_sel;
}

fn lines_are_list_contiguous(source: &str, prev: &ListItemSpan, current: &ListItemSpan) -> bool {
    if prev.line.end >= current.line.start {
        return false;
    }
    let between = &source[prev.line.end..current.line.start];
    let mut offset = prev.line.end;
    for raw in between.split_inclusive('\n') {
        let l_start = offset;
        let l_end = offset + raw.trim_end_matches(['\r', '\n']).len();
        offset += raw.len();
        if l_start == prev.line.end {
            continue;
        }
        let text = &source[l_start..l_end];
        if text.trim().is_empty() {
            continue;
        }
        let is_prev_cont = prev
            .continuation_lines
            .iter()
            .any(|c| c.line.start == l_start);
        if !is_prev_cont {
            return false;
        }
    }
    true
}

fn selected_line_ranges(source: &str, selection: &Range<usize>) -> Vec<(usize, usize)> {
    let first_start = line_start(source, selection.start);
    let anchor_end = if selection.is_empty() {
        selection.end
    } else {
        let selected = &source[selection.clone()];
        if selected.ends_with("\r\n") {
            selection.end - 2
        } else if selected.ends_with('\n') || selected.ends_with('\r') {
            selection.end - 1
        } else {
            selection.end
        }
    };
    let last_end = line_end(source, anchor_end);

    let mut lines = Vec::new();
    let mut pos = first_start;
    loop {
        let l_start = line_start(source, pos);
        let l_end = line_end(source, pos);
        lines.push((l_start, l_end));
        if l_end >= last_end {
            break;
        }
        let brk = line_break_len_at(source, l_end);
        if brk == 0 {
            break;
        }
        pos = l_end + brk;
    }
    lines
}

fn replace_slice(source: &str, range: Range<usize>, replacement: &str) -> String {
    let mut out = String::with_capacity(source.len() - range.len() + replacement.len());
    out.push_str(&source[..range.start]);
    out.push_str(replacement);
    out.push_str(&source[range.end..]);
    out
}

fn remove_ranges(
    source: &str,
    removals: &[Range<usize>],
    selection: Range<usize>,
) -> (String, Range<usize>) {
    let edits: Vec<(Range<usize>, String)> = removals
        .iter()
        .map(|r| (r.clone(), String::new()))
        .collect();
    apply_replacements(source, &edits, selection)
}

pub(crate) fn apply_replacements(
    source: &str,
    edits: &[(Range<usize>, String)],
    selection: Range<usize>,
) -> (String, Range<usize>) {
    let mut result = String::with_capacity(source.len());
    let mut cursor = 0usize;
    let mut sel_start = selection.start;
    let mut sel_end = selection.end;
    let mut cumulative_delta: isize = 0;

    let adjust_point = |point: usize,
                        edit_start: usize,
                        edit_end: usize,
                        rep_len: usize,
                        prev_delta: isize|
     -> usize {
        if point < edit_start {
            (point as isize + prev_delta).max(0) as usize
        } else if point <= edit_end {
            // Point was inside (or at boundary of) the replaced range; place at end of replacement.
            ((edit_start as isize + prev_delta) + rep_len as isize).max(0) as usize
        } else {
            let delta = rep_len as isize - (edit_end - edit_start) as isize;
            (point as isize + prev_delta + delta).max(0) as usize
        }
    };

    // Track original selection boundaries independently through sequential sorted non-overlapping edits.
    let mut start_resolved = false;
    let mut end_resolved = false;
    let orig_start = selection.start;
    let orig_end = selection.end;

    for (range, replacement) in edits {
        if range.start < cursor {
            continue;
        }
        if !start_resolved && orig_start <= range.end {
            sel_start = adjust_point(
                orig_start,
                range.start,
                range.end,
                replacement.len(),
                cumulative_delta,
            );
            start_resolved = true;
        }
        if !end_resolved && orig_end <= range.end {
            sel_end = adjust_point(
                orig_end,
                range.start,
                range.end,
                replacement.len(),
                cumulative_delta,
            );
            end_resolved = true;
        }

        result.push_str(&source[cursor..range.start]);
        result.push_str(replacement);
        cumulative_delta += replacement.len() as isize - range.len() as isize;
        cursor = range.end;
    }

    if !start_resolved {
        sel_start = (orig_start as isize + cumulative_delta).max(0) as usize;
    }
    if !end_resolved {
        sel_end = (orig_end as isize + cumulative_delta).max(0) as usize;
    }
    result.push_str(&source[cursor..]);

    let sel_start = sel_start.min(result.len());
    let sel_end = sel_end.min(result.len()).max(sel_start);
    (result, sel_start..sel_end)
}

fn shift_offset_after_edits(offset: usize, edits: &[(Range<usize>, String)]) -> usize {
    let mut delta: isize = 0;
    for (range, replacement) in edits {
        if range.end <= offset {
            if range.start == offset && range.end == offset {
                // Pure insertion right at `offset` (e.g. prepending indent at line start)
                // leaves the line start at `offset + prev_delta`.
                continue;
            }
            delta += replacement.len() as isize - range.len() as isize;
        } else if range.start < offset {
            delta -= (offset - range.start) as isize;
        }
    }
    (offset as isize + delta).max(0) as usize
}

pub(crate) fn text_edit_from_diff(source: &str, updated: String, selection: Range<usize>) -> TextEdit {
    let old_bytes = source.as_bytes();
    let new_bytes = updated.as_bytes();
    let min_len = old_bytes.len().min(new_bytes.len());

    let mut prefix = 0;
    while prefix < min_len && old_bytes[prefix] == new_bytes[prefix] {
        prefix += 1;
    }
    while prefix > 0 && (!source.is_char_boundary(prefix) || !updated.is_char_boundary(prefix)) {
        prefix -= 1;
    }

    let mut old_end = old_bytes.len();
    let mut new_end = new_bytes.len();
    while old_end > prefix && new_end > prefix && old_bytes[old_end - 1] == new_bytes[new_end - 1] {
        old_end -= 1;
        new_end -= 1;
    }
    while old_end < old_bytes.len()
        && new_end < new_bytes.len()
        && (!source.is_char_boundary(old_end) || !updated.is_char_boundary(new_end))
    {
        old_end += 1;
        new_end += 1;
    }

    TextEdit {
        range: prefix..old_end,
        replacement: updated[prefix..new_end].to_string(),
        selection,
    }
}

fn valid_selection(source: &str, selection: &Range<usize>) -> bool {
    selection.start <= selection.end
        && selection.end <= source.len()
        && source.is_char_boundary(selection.start)
        && source.is_char_boundary(selection.end)
}

fn normalize_crlf_pos(source: &str, pos: usize) -> usize {
    let bytes = source.as_bytes();
    if pos > 0 && pos < bytes.len() && bytes[pos - 1] == b'\r' && bytes[pos] == b'\n' {
        pos - 1
    } else {
        pos
    }
}

fn line_start(source: &str, pos: usize) -> usize {
    let pos = normalize_crlf_pos(source, pos);
    let bytes = source.as_bytes();
    let mut index = pos;
    while index > 0 {
        if matches!(bytes[index - 1], b'\n' | b'\r') {
            return index;
        }
        index -= 1;
    }
    0
}

fn line_end(source: &str, pos: usize) -> usize {
    let pos = normalize_crlf_pos(source, pos);
    let bytes = source.as_bytes();
    let mut index = pos;
    while index < bytes.len() {
        if matches!(bytes[index], b'\n' | b'\r') {
            return index;
        }
        index += 1;
    }
    bytes.len()
}

fn line_break_len_at(source: &str, pos: usize) -> usize {
    let bytes = source.as_bytes();
    match bytes.get(pos) {
        Some(&b'\r') => {
            if bytes.get(pos + 1) == Some(&b'\n') {
                2
            } else {
                1
            }
        }
        Some(&b'\n') => 1,
        _ => 0,
    }
}

fn line_break_len_before(source: &str, pos: usize) -> usize {
    let bytes = source.as_bytes();
    if pos == 0 {
        return 0;
    }
    match bytes[pos - 1] {
        b'\n' => {
            if pos >= 2 && bytes[pos - 2] == b'\r' {
                2
            } else {
                1
            }
        }
        b'\r' => 1,
        _ => 0,
    }
}

fn detect_line_ending(source: &str) -> &'static str {
    let bytes = source.as_bytes();
    for (index, &byte) in bytes.iter().enumerate() {
        if byte == b'\r' {
            return if bytes.get(index + 1) == Some(&b'\n') {
                "\r\n"
            } else {
                "\r"
            };
        }
        if byte == b'\n' {
            return "\n";
        }
    }
    "\n"
}

#[cfg(test)]
mod tests {
    use super::*;

    fn apply_enter(source: &str, sel: Range<usize>) -> (String, Range<usize>) {
        let edit = list_enter(source, sel).expect("expected list_enter edit");
        (edit.apply(source), edit.selection)
    }

    fn apply_shift_enter(source: &str, sel: Range<usize>) -> (String, Range<usize>) {
        let edit = list_shift_enter(source, sel).expect("expected list_shift_enter edit");
        (edit.apply(source), edit.selection)
    }

    fn apply_backspace(source: &str, pos: usize) -> (String, Range<usize>) {
        let edit = list_backspace(source, pos).expect("expected list_backspace edit");
        (edit.apply(source), edit.selection)
    }

    fn apply_tab(source: &str, sel: Range<usize>, backwards: bool) -> (String, Range<usize>) {
        match list_tab(source, sel, backwards) {
            ListTabResult::Edit(edit) => (edit.apply(source), edit.selection),
            other => panic!("expected Edit, got {other:?}"),
        }
    }

    fn apply_toggle(
        source: &str,
        sel: Range<usize>,
        kind: ListToggleKind,
    ) -> (String, Range<usize>) {
        let edit = toggle_list(source, sel, kind).expect("expected toggle_list edit");
        (edit.apply(source), edit.selection)
    }

    #[test]
    fn parses_bullet_and_ordered_lists_including_nesting_and_continuations() {
        let source = "\
- 📝 **One**
  * Nested star
    + Deep plus
- Continued
  second line

1. First
   1) Sub one
   2) Sub two
2. Second";
        let spans = document_spans(source);
        let summary: Vec<_> = spans
            .list_items
            .iter()
            .map(|item| {
                (
                    item.depth,
                    item.kind,
                    &source[item.indent.clone()],
                    &source[item.marker_with_space.clone()],
                    &source[item.content.clone()],
                    item.continuation_lines
                        .iter()
                        .map(|c| &source[c.line.clone()])
                        .collect::<Vec<_>>(),
                )
            })
            .collect();

        assert_eq!(
            summary,
            vec![
                (
                    0,
                    ListKind::Bullet {
                        marker: BulletMarker::Dash
                    },
                    "",
                    "- ",
                    "📝 **One**",
                    vec![]
                ),
                (
                    1,
                    ListKind::Bullet {
                        marker: BulletMarker::Asterisk
                    },
                    "  ",
                    "* ",
                    "Nested star",
                    vec![]
                ),
                (
                    2,
                    ListKind::Bullet {
                        marker: BulletMarker::Plus
                    },
                    "    ",
                    "+ ",
                    "Deep plus",
                    vec![]
                ),
                (
                    0,
                    ListKind::Bullet {
                        marker: BulletMarker::Dash
                    },
                    "",
                    "- ",
                    "Continued",
                    vec!["  second line"]
                ),
                (
                    0,
                    ListKind::Ordered {
                        number: 1,
                        delimiter: OrderedDelimiter::Period
                    },
                    "",
                    "1. ",
                    "First",
                    vec![]
                ),
                (
                    1,
                    ListKind::Ordered {
                        number: 1,
                        delimiter: OrderedDelimiter::Paren
                    },
                    "   ",
                    "1) ",
                    "Sub one",
                    vec![]
                ),
                (
                    1,
                    ListKind::Ordered {
                        number: 2,
                        delimiter: OrderedDelimiter::Paren
                    },
                    "   ",
                    "2) ",
                    "Sub two",
                    vec![]
                ),
                (
                    0,
                    ListKind::Ordered {
                        number: 2,
                        delimiter: OrderedDelimiter::Period
                    },
                    "",
                    "2. ",
                    "Second",
                    vec![]
                ),
            ]
        );
    }

    #[test]
    fn ignores_non_list_constructs_and_requires_separator_space() {
        let source = "\
-
---
* * *
1.
1.5
*italic*
> - quoted item
```
- fenced
1. fenced
```
    - indented code";
        assert!(document_spans(source).list_items.is_empty());
    }

    #[test]
    fn raw_marker_activation_keeps_marker_rendered_while_typing_in_content() {
        let source = "  - Hello\n- ";
        let items = document_spans(source).list_items;
        assert_eq!(items.len(), 2);

        // Item 0: "  - Hello" (prefix 0..4, content 4..9).
        assert!(items[0].is_raw_marker_active(&(0..0)));
        assert!(items[0].is_raw_marker_active(&(2..2)));
        assert!(items[0].is_raw_marker_active(&(3..3)));
        assert!(!items[0].is_raw_marker_active(&(4..4)));
        assert!(!items[0].is_raw_marker_active(&(7..7)));
        assert!(!items[0].is_raw_marker_active(&(4..9)));
        assert!(items[0].is_raw_marker_active(&(2..6)));

        // Item 1: empty "- " at bytes 10..12 (prefix 10..12, content 12..12).
        assert!(items[1].is_raw_marker_active(&(10..10)));
        assert!(items[1].is_raw_marker_active(&(11..11)));
        assert!(!items[1].is_raw_marker_active(&(12..12)));
    }

    #[test]
    fn enter_continues_splits_outdents_and_exits_bullet_and_ordered_lists() {
        // Split bullet item mid-line.
        let (s, sel) = apply_enter("- Hello world", 7..7);
        assert_eq!((s.as_str(), sel), ("- Hello\n-  world", 10..10));

        // Continue ordered list and renumber following siblings.
        let ordered = "1. First\n2. Second\n3. Third";
        let (s, sel) = apply_enter(ordered, 8..8);
        assert_eq!(
            (s.as_str(), sel),
            ("1. First\n2. \n3. Second\n4. Third", 12..12)
        );

        // Enter on empty nested item outdents to parent style (numbered parent -> next number).
        let nested_empty = "1. Parent\n   - child\n   - \n2. Next";
        let caret = nested_empty.find("   - \n").unwrap() + 5;
        let (s, sel) = apply_enter(nested_empty, caret..caret);
        assert_eq!(s, "1. Parent\n   - child\n2. \n3. Next");
        assert_eq!(sel, 24..24);

        // Enter on empty top-level item removes the marker and leaves a blank line.
        let top_empty = "- First\n- ";
        let (s, sel) = apply_enter(top_empty, 10..10);
        assert_eq!((s.as_str(), sel), ("- First\n", 8..8));

        // Enter at column 0 before marker returns None (default newline pushes item down).
        assert_eq!(list_enter("- First", 0..0), None);
    }

    #[test]
    fn shift_enter_inserts_aligned_continuation_line() {
        let (s, sel) = apply_shift_enter("- First line", 12..12);
        assert_eq!((s.as_str(), sel), ("- First line\n  ", 15..15));

        let (s, sel) = apply_shift_enter("1. Numbered", 11..11);
        assert_eq!((s.as_str(), sel), ("1. Numbered\n   ", 15..15));
    }

    #[test]
    fn backspace_at_content_start_outdents_nested_and_strips_top_level() {
        // Nested item: outdents one level.
        let nested = "- Parent\n  - Child";
        let pos = nested.find("Child").unwrap();
        let (s, sel) = apply_backspace(nested, pos);
        assert_eq!((s.as_str(), sel), ("- Parent\n- Child", 11..11));

        // Top-level item: removes marker.
        let (s, sel) = apply_backspace("- Hello", 2);
        assert_eq!((s.as_str(), sel), ("Hello", 0..0));

        // Removing first ordered item renumbers following sibling to 1.
        let (s, sel) = apply_backspace("1. First\n2. Second\n3. Third", 3);
        assert_eq!((s.as_str(), sel), ("First\n1. Second\n2. Third", 0..0));

        // Backspace in middle of text or inside raw marker is not intercepted.
        assert_eq!(list_backspace("- Hello", 4), None);
        assert_eq!(list_backspace("- Hello", 1), None);

        // Backspace right after continuation indent merges back to previous line.
        let cont = "- First\n  second";
        let (s, sel) = apply_backspace(cont, 10);
        assert_eq!((s.as_str(), sel), ("- Firstsecond", 7..7));
    }

    #[test]
    fn tab_and_shift_tab_indent_outdent_and_renumber_ordered_lists() {
        // Cannot indent first item of a list.
        assert_eq!(list_tab("- First\n- Second", 2..2, false), ListTabResult::ConsumedNoOp);

        // Indent second bullet under first (2 spaces).
        let (s, sel) = apply_tab("- First\n- Second", 10..10, false);
        assert_eq!((s.as_str(), sel.clone()), ("- First\n  - Second", 12..12));

        // Outdent back to depth 0.
        let (s, sel) = apply_tab(&s, sel, true);
        assert_eq!((s.as_str(), sel.clone()), ("- First\n- Second", 10..10));

        // Shift+Tab at depth 0 is a consumed no-op (does not strip marker).
        assert_eq!(list_tab(&s, sel, true), ListTabResult::ConsumedNoOp);

        // Ordered list: indenting `2. Second` under `1. First` uses 3 spaces (CommonMark!)
        // and renumbers nested item to `1.` and `3. Third` to `2.`.
        let ordered = "1. First\n2. Second\n3. Third";
        let pos = ordered.find("Second").unwrap();
        let (s, sel) = apply_tab(ordered, pos..pos, false);
        assert_eq!(s, "1. First\n   1. Second\n2. Third");
        assert_eq!(sel, 15..15);

        // Outdenting `1. Second` back to top level restores `2. Second` and `3. Third`.
        let (s, sel) = apply_tab(&s, sel, true);
        assert_eq!(s, "1. First\n2. Second\n3. Third");
        assert_eq!(sel, 12..12);

        // Plain paragraph returns NotInList.
        assert_eq!(list_tab("Just text", 4..4, false), ListTabResult::NotInList);
    }

    #[test]
    fn toggles_between_plain_bullet_and_ordered_lists_single_and_multiline() {
        // Empty line -> bullet -> empty line.
        let (s, sel) = apply_toggle("", 0..0, ListToggleKind::Bullet);
        assert_eq!((s.as_str(), sel.clone()), ("- ", 2..2));
        let (s, sel) = apply_toggle(&s, sel, ListToggleKind::Bullet);
        assert_eq!((s.as_str(), sel), ("", 0..0));

        // Multi-line plain -> bullet -> ordered -> plain.
        let plain = "Alpha\nBeta\nGamma";
        let (bullet, sel) = apply_toggle(plain, 0..plain.len(), ListToggleKind::Bullet);
        assert_eq!(bullet, "- Alpha\n- Beta\n- Gamma");

        let (ordered, sel) = apply_toggle(&bullet, sel, ListToggleKind::Ordered);
        assert_eq!(ordered, "1. Alpha\n2. Beta\n3. Gamma");

        let (back, _) = apply_toggle(&ordered, sel, ListToggleKind::Ordered);
        assert_eq!(back, plain);

        // Nested bullet -> nested ordered preserves hierarchy with CommonMark 3-space indent!
        let nested_bullet = "- One\n  - Sub A\n  - Sub B\n- Two";
        let (nested_ord, _) = apply_toggle(
            nested_bullet,
            0..nested_bullet.len(),
            ListToggleKind::Ordered,
        );
        assert_eq!(nested_ord, "1. One\n   1. Sub A\n   2. Sub B\n2. Two");
        let parsed = document_spans(&nested_ord);
        assert_eq!(
            parsed.list_items.iter().map(|i| i.depth).collect::<Vec<_>>(),
            vec![0, 1, 1, 0]
        );
    }

    #[test]
    fn preserves_crlf_and_multibyte_utf8_in_list_operations() {
        let crlf = "1. 📝 One\r\n2. Two";
        let end_first = crlf.find("\r\n").unwrap();
        let (s, sel) = apply_enter(crlf, end_first..end_first);
        assert_eq!(s, "1. 📝 One\r\n2. \r\n3. Two");
        assert_eq!(sel, end_first + 5..end_first + 5);
    }

    #[test]
    fn parses_empty_list_items_interrupting_paragraphs_and_nested_under_items() {
        // Standalone empty bullet and numbered items.
        let single_bullet = document_spans("- ");
        assert_eq!(single_bullet.list_items.len(), 1);
        assert_eq!(single_bullet.list_items[0].depth, 0);
        assert!(!single_bullet.list_items[0].is_ordered());
        assert_eq!(single_bullet.list_items[0].content, 2..2);

        let single_num = document_spans("1. ");
        assert_eq!(single_num.list_items.len(), 1);
        assert!(single_num.list_items[0].is_ordered());

        // Empty list item directly after a paragraph (without blank line).
        let after_para = "Hello world\n- ";
        let spans = document_spans(after_para);
        assert_eq!(spans.list_items.len(), 1);
        assert_eq!(&after_para[spans.list_items[0].line.clone()], "- ");
        assert_eq!(spans.list_items[0].depth, 0);

        let num_after_para = "Hello world\n1. ";
        let spans = document_spans(num_after_para);
        assert_eq!(spans.list_items.len(), 1);
        assert_eq!(&num_after_para[spans.list_items[0].line.clone()], "1. ");
        assert!(spans.list_items[0].is_ordered());

        // Empty nested list items directly after a parent item (e.g. after Enter + Tab).
        let nested_bullet = "- Parent\n  - ";
        let spans = document_spans(nested_bullet);
        assert_eq!(spans.list_items.len(), 2);
        assert_eq!(spans.list_items[0].depth, 0);
        assert!(spans.list_items[0].continuation_lines.is_empty());
        assert_eq!(spans.list_items[1].depth, 1);
        assert_eq!(spans.list_items[1].parent_index, Some(0));

        let nested_ordered = "1. First\n   1. ";
        let spans = document_spans(nested_ordered);
        assert_eq!(spans.list_items.len(), 2);
        assert_eq!(spans.list_items[0].depth, 0);
        assert_eq!(spans.list_items[1].depth, 1);
        assert_eq!(spans.list_items[1].parent_index, Some(0));
        assert!(spans.list_items[1].is_ordered());

        // Indented 4-space empty `- ` at top level or inside code/blockquote stays excluded.
        assert!(document_spans("    - ").list_items.is_empty());
        assert!(document_spans("```\n- \n```").list_items.is_empty());
        assert!(document_spans("> - ").list_items.is_empty());
    }

    #[test]
    fn insert_new_line_above_and_below_inserts_list_items_and_renumbers() {
        use crate::insert_new_line;

        let apply_nl = |source: &str, sel: Range<usize>, pos: LineInsertPosition| {
            let edit = insert_new_line(source, sel, pos).expect("expected edit");
            (edit.apply(source), edit.selection)
        };

        // Bullet list: Above and Below from middle of item without splitting text.
        assert_eq!(
            apply_nl("- First\n- Second", 4..4, LineInsertPosition::Below),
            ("- First\n- \n- Second".into(), 10..10)
        );
        assert_eq!(
            apply_nl("- First\n- Second", 4..4, LineInsertPosition::Above),
            ("- \n- First\n- Second".into(), 2..2)
        );

        // Nested bullet list preserves indentation and marker character (`*`).
        assert_eq!(
            apply_nl("- Parent\n  * Child", 15..15, LineInsertPosition::Below),
            ("- Parent\n  * Child\n  * ".into(), 23..23)
        );
        assert_eq!(
            apply_nl("- Parent\n  * Child", 15..15, LineInsertPosition::Above),
            ("- Parent\n  * \n  * Child".into(), 13..13)
        );

        // Ordered list: Below inserts next number and renumbers following items.
        assert_eq!(
            apply_nl("1. First\n2. Second", 4..4, LineInsertPosition::Below),
            ("1. First\n2. \n3. Second".into(), 12..12)
        );

        // Ordered list: Above inserts at current item's number and renumbers current + following.
        assert_eq!(
            apply_nl("1. First\n2. Second", 4..4, LineInsertPosition::Above),
            ("1. \n2. First\n3. Second".into(), 3..3)
        );
        assert_eq!(
            apply_nl("1. First\n2. Second\n3. Third", 13..13, LineInsertPosition::Above),
            ("1. First\n2. \n3. Second\n4. Third".into(), 12..12)
        );

        // Nested ordered list: Above on first nested item renumbers nested sublist cleanly.
        assert_eq!(
            apply_nl("1. Parent\n   1. Sub A\n   2. Sub B", 18..18, LineInsertPosition::Above),
            ("1. Parent\n   1. \n   2. Sub A\n   3. Sub B".into(), 16..16)
        );

        // Ordered list directly below paragraph without blank line: Above still renumbers cleanly.
        assert_eq!(
            apply_nl("Intro\n1. First\n2. Second", 10..10, LineInsertPosition::Above),
            ("Intro\n1. \n2. First\n3. Second".into(), 9..9)
        );

        // Continuation line: Below inserts after continuation line; Above inserts before the item.
        assert_eq!(
            apply_nl("- First\n  continued", 14..14, LineInsertPosition::Below),
            ("- First\n  continued\n- ".into(), 22..22)
        );
        assert_eq!(
            apply_nl("- First\n  continued", 14..14, LineInsertPosition::Above),
            ("- \n- First\n  continued".into(), 2..2)
        );

        // CRLF line endings preserved.
        assert_eq!(
            apply_nl("1. First\r\n2. Second", 4..4, LineInsertPosition::Below),
            ("1. First\r\n2. \r\n3. Second".into(), 13..13)
        );
    }

    #[test]
    fn parses_toggles_and_edits_checkbox_task_lists() {
        use crate::insert_new_line;

        // Parse unchecked, checked (x/X), nested, and empty checkboxes (including after prose).
        let source = "\
- [ ] Buy milk
  - [x] Oat milk
  - [X] Almond milk
- [ ] 
Hello
- [ ] ";
        let spans = document_spans(source);
        let summary: Vec<_> = spans
            .list_items
            .iter()
            .map(|it| {
                (
                    it.depth,
                    it.is_task(),
                    it.is_checked(),
                    &source[it.marker_with_space.clone()],
                    &source[it.content.clone()],
                )
            })
            .collect();
        assert_eq!(
            summary,
            vec![
                (0, true, false, "- [ ] ", "Buy milk"),
                (1, true, true, "- [x] ", "Oat milk"),
                (1, true, true, "- [X] ", "Almond milk"),
                (0, true, false, "- [ ] ", ""),
                (0, true, false, "- [ ] ", ""),
            ]
        );

        // Toggle checkbox directly at line start (1-byte flip preserving selection).
        let edit = toggle_checkbox_at_line("- [ ] Buy milk", 0, 8..8).unwrap();
        assert_eq!(edit.apply("- [ ] Buy milk"), "- [x] Buy milk");
        assert_eq!(edit.selection, 8..8);
        let edit2 = toggle_checkbox_at_line("- [x] Buy milk", 0, 8..8).unwrap();
        assert_eq!(edit2.apply("- [x] Buy milk"), "- [ ] Buy milk");
        assert_eq!(edit2.selection, 8..8);

        // Enter on a checked task inserts an unchecked task.
        let (s, sel) = apply_enter("- [x] Done", 10..10);
        assert_eq!((s.as_str(), sel), ("- [x] Done\n- [ ] ", 17..17));

        // Enter on empty nested task outdents to parent task style; Enter on empty top-level exits.
        let (s, sel) = apply_enter("- [ ] Parent\n  - [ ] ", 21..21);
        assert_eq!((s.as_str(), sel.clone()), ("- [ ] Parent\n- [ ] ", 19..19));
        let (s, sel) = apply_enter(&s, sel);
        assert_eq!((s.as_str(), sel), ("- [ ] Parent\n", 13..13));

        // Tab under a task uses 2 spaces (CommonMark marker width of `- `, not 6).
        let (s, sel) = apply_tab("- [ ] Parent\n- [ ] Child", 19..19, false);
        assert_eq!((s.as_str(), sel.clone()), ("- [ ] Parent\n  - [ ] Child", 21..21));
        assert_eq!(document_spans(&s).list_items[1].depth, 1);
        let (s, sel) = apply_tab(&s, sel, true);
        assert_eq!((s.as_str(), sel), ("- [ ] Parent\n- [ ] Child", 19..19));

        // Backspace at content start outdents nested task and removes marker at depth 0.
        let (s, sel) = apply_backspace("- [ ] Parent\n  - [x] Child", 21);
        assert_eq!((s.as_str(), sel), ("- [ ] Parent\n- [x] Child", 19..19));
        let (s, sel) = apply_backspace("- [x] Done", 6);
        assert_eq!((s.as_str(), sel), ("Done", 0..0));

        // Cmd+Enter / Cmd+Shift+Enter inside a task inserts a new unchecked task below/above.
        let below = insert_new_line("- [x] Done", 7..7, LineInsertPosition::Below).unwrap();
        assert_eq!((below.apply("- [x] Done").as_str(), below.selection), ("- [x] Done\n- [ ] ", 17..17));
        let above = insert_new_line("- [x] Done", 7..7, LineInsertPosition::Above).unwrap();
        assert_eq!((above.apply("- [x] Done").as_str(), above.selection), ("- [ ] \n- [x] Done", 6..6));

        // toggle_list with ListToggleKind::Task converts plain/bullet/ordered <-> task.
        let (s, sel) = apply_toggle("One\nTwo", 0..7, ListToggleKind::Task);
        assert_eq!(s, "- [ ] One\n- [ ] Two");
        let (s, _) = apply_toggle(&s, sel, ListToggleKind::Task);
        assert_eq!(s, "One\nTwo");

        // toggle_task_completion converts non-task -> unchecked task, then flips [ ] <-> [x].
        let e1 = toggle_task_completion("Write docs", 3..3).unwrap();
        let s1 = e1.apply("Write docs");
        assert_eq!((s1.as_str(), e1.selection.clone()), ("- [ ] Write docs", 9..9));
        let e2 = toggle_task_completion(&s1, e1.selection).unwrap();
        let s2 = e2.apply(&s1);
        assert_eq!((s2.as_str(), e2.selection.clone()), ("- [x] Write docs", 9..9));
        let e3 = toggle_task_completion(&s2, e2.selection).unwrap();
        assert_eq!(e3.apply(&s2), "- [ ] Write docs");
    }
}
