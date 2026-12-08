use std::ops::Range;

use crate::{
    block_formatting::{block_type_at, link_at},
    document_spans, list_kind_active, BlockType, DocumentSpans, HeadingSpan, InlineKind, InlineSpan,
    ListItemSpan, ListToggleKind,
};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum InlineFormat {
    Bold,
    Italic,
    Strikethrough,
    Highlight,
}

impl InlineFormat {
    fn kind(self) -> InlineKind {
        match self {
            Self::Bold => InlineKind::Bold,
            Self::Italic => InlineKind::Italic,
            Self::Strikethrough => InlineKind::Strikethrough,
            Self::Highlight => InlineKind::Highlight,
        }
    }

    fn opposite_kind(self) -> Option<InlineKind> {
        match self {
            Self::Bold => Some(InlineKind::Italic),
            Self::Italic => Some(InlineKind::Bold),
            Self::Strikethrough | Self::Highlight => None,
        }
    }

    fn marker(self) -> &'static str {
        match self {
            Self::Bold => "**",
            Self::Italic => "*",
            Self::Strikethrough => "~~",
            Self::Highlight => "==",
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct TextEdit {
    /// Range in the original source (UTF-8 bytes) to replace.
    pub range: Range<usize>,
    /// Replacement text.
    pub replacement: String,
    /// Selection range (UTF-8 bytes) in the resulting source.
    pub selection: Range<usize>,
}

impl TextEdit {
    pub fn apply(&self, source: &str) -> String {
        let mut result = String::with_capacity(
            source.len() - self.range.len() + self.replacement.len(),
        );
        result.push_str(&source[..self.range.start]);
        result.push_str(&self.replacement);
        result.push_str(&source[self.range.end..]);
        result
    }
}

/// Toggle inline Markdown delimiters around the selection or caret.
pub fn toggle_inline_format(
    source: &str,
    selection: Range<usize>,
    format: InlineFormat,
) -> Option<TextEdit> {
    if selection.start > selection.end
        || selection.end > source.len()
        || !source.is_char_boundary(selection.start)
        || !source.is_char_boundary(selection.end)
    {
        return None;
    }

    let spans = document_spans(source);
    if selection.is_empty() {
        toggle_at_caret(source, selection.start, format, &spans)
    } else {
        toggle_selection(source, selection, format, &spans)
    }
}

/// Formatting that applies at the caret or across the selection: each flag is set when the
/// matching toggle would remove that formatting rather than add it.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct ActiveFormats {
    pub bold: bool,
    pub italic: bool,
    pub bullet_list: bool,
    pub numbered_list: bool,
    pub checklist: bool,
    pub strikethrough: bool,
    pub highlight: bool,
    pub link: bool,
    pub block: BlockType,
}

pub fn active_formats(source: &str, selection: Range<usize>) -> ActiveFormats {
    if selection.start > selection.end
        || selection.end > source.len()
        || !source.is_char_boundary(selection.start)
        || !source.is_char_boundary(selection.end)
    {
        return ActiveFormats::default();
    }

    let spans = document_spans(source);
    let inline_active = |format: InlineFormat| {
        if selection.is_empty() {
            return innermost_matching_span(&spans.inlines, format.kind(), |span| {
                span.is_active(&selection)
            })
            .is_some();
        }
        trim_block_markers(source, selection.clone(), &spans).is_some_and(|range| {
                find_enclosing_matching_span(&spans.inlines, format.kind(), &range).is_some()
            })
    };

    ActiveFormats {
        bold: inline_active(InlineFormat::Bold),
        italic: inline_active(InlineFormat::Italic),
        bullet_list: list_kind_active(source, &spans, &selection, ListToggleKind::Bullet),
        numbered_list: list_kind_active(source, &spans, &selection, ListToggleKind::Ordered),
        checklist: list_kind_active(source, &spans, &selection, ListToggleKind::Task),
        strikethrough: inline_active(InlineFormat::Strikethrough),
        highlight: inline_active(InlineFormat::Highlight),
        link: link_at(&spans, &selection).is_some(),
        block: block_type_at(source, &spans, &selection),
    }
}

fn toggle_at_caret(
    source: &str,
    pos: usize,
    format: InlineFormat,
    spans: &DocumentSpans,
) -> Option<TextEdit> {
    let caret = pos..pos;
    if let Some(span) = innermost_matching_span(&spans.inlines, format.kind(), |span| {
        span.is_active(&caret)
    }) {
        let [open, close] = span.emphasis_markers()?;
        let content = open.end..close.start;
        let new_pos = if pos <= open.end {
            span.source.start
        } else if pos >= close.start {
            span.source.start + content.len()
        } else {
            span.source.start + (pos - open.end)
        };
        return Some(TextEdit {
            range: span.source.clone(),
            replacement: source[content].to_string(),
            selection: new_pos..new_pos,
        });
    }

    if let Some(edit) = remove_empty_delimiters(source, pos, format, &spans.inlines) {
        return Some(edit);
    }

    let marker = format.marker();
    if let Some(word) = word_range_at(source, pos) {
        let new_pos = pos + marker.len();
        return Some(TextEdit {
            range: word.clone(),
            replacement: format!("{marker}{}{marker}", &source[word]),
            selection: new_pos..new_pos,
        });
    }

    if let Some(other) = format.opposite_kind().and_then(|kind| {
        innermost_matching_span(&spans.inlines, kind, |span| span.is_active(&caret))
    }) {
        let [open, close] = other.emphasis_markers()?;
        let content = open.end..close.start;
        let new_pos = if pos <= open.end {
            content.start + marker.len()
        } else {
            content.end + marker.len()
        };
        return Some(TextEdit {
            range: content.clone(),
            replacement: format!("{marker}{}{marker}", &source[content]),
            selection: new_pos..new_pos,
        });
    }

    let new_pos = pos + marker.len();
    Some(TextEdit {
        range: pos..pos,
        replacement: format!("{marker}{marker}"),
        selection: new_pos..new_pos,
    })
}

fn remove_empty_delimiters(
    source: &str,
    pos: usize,
    format: InlineFormat,
    inlines: &[InlineSpan],
) -> Option<TextEdit> {
    let byte_in_span = |index: usize| {
        inlines
            .iter()
            .any(|span| span.source.start <= index && index < span.source.end)
    };

    let delimiters: &[u8] = match format {
        InlineFormat::Bold | InlineFormat::Italic => b"*_",
        InlineFormat::Strikethrough => b"~",
        InlineFormat::Highlight => b"=",
    };
    for &delim in delimiters {
        let mut left = 0;
        let bytes = source.as_bytes();
        while left < pos && bytes[pos - 1 - left] == delim && !byte_in_span(pos - 1 - left) {
            left += 1;
        }
        let mut right = 0;
        while pos + right < bytes.len()
            && bytes[pos + right] == delim
            && !byte_in_span(pos + right)
        {
            right += 1;
        }
        let pair = left.min(right);
        let width = match format {
            InlineFormat::Italic if pair % 2 == 1 => 1,
            InlineFormat::Italic => continue,
            _ if pair >= 2 => 2,
            _ => continue,
        };
        let start = pos - width;
        return Some(TextEdit {
            range: start..pos + width,
            replacement: String::new(),
            selection: start..start,
        });
    }
    None
}

fn toggle_selection(
    source: &str,
    selection: Range<usize>,
    format: InlineFormat,
    spans: &DocumentSpans,
) -> Option<TextEdit> {
    let trimmed = trim_block_markers(source, selection, spans)?;

    if let Some(span) = find_enclosing_matching_span(&spans.inlines, format.kind(), &trimmed) {
        return unwrap_or_split_span(source, span, &trimmed, format, &spans.inlines);
    }

    if has_block_break(source, &trimmed, spans) {
        return toggle_multi_block(source, trimmed, format, spans);
    }

    Some(wrap_single_range(source, trimmed, format, &spans.inlines))
}

fn find_enclosing_matching_span<'a>(
    inlines: &'a [InlineSpan],
    kind: InlineKind,
    selection: &Range<usize>,
) -> Option<&'a InlineSpan> {
    if let Some(span) = innermost_matching_span(inlines, kind, |span| {
        span.source.start <= selection.start && selection.end <= span.source.end
    }) {
        return Some(span);
    }

    // Handle selections that include outer emphasis markers (e.g., selecting `***hello***`
    // and toggling Bold when Italic is the outer span).
    let mut inner = selection.clone();
    loop {
        let Some(wrapper) = inlines.iter().find(|span| {
            span.source == inner && span.emphasis_markers().is_some()
        }) else {
            return None;
        };
        if wrapper.kind == kind {
            return Some(wrapper);
        }
        let [open, close] = wrapper.emphasis_markers()?;
        inner = open.end..close.start;
        if let Some(span) = innermost_matching_span(inlines, kind, |span| {
            span.source.start <= inner.start && inner.end <= span.source.end
        }) {
            return Some(span);
        }
    }
}

fn unwrap_or_split_span(
    source: &str,
    span: &InlineSpan,
    selection: &Range<usize>,
    format: InlineFormat,
    inlines: &[InlineSpan],
) -> Option<TextEdit> {
    let [open, close] = span.emphasis_markers()?;
    let span_content = open.end..close.start;

    // Walk through any nested spans that exactly wrap the same content (e.g., Bold inside
    // `***hello world***` when toggling Italic) so we never split another span's delimiters.
    let mut effective_content = span_content.clone();
    while let Some(nested) = inlines.iter().find(|other| {
        other.source == effective_content
            && other.kind != span.kind
            && other.emphasis_markers().is_some()
    }) {
        let [nested_open, nested_close] = nested.emphasis_markers()?;
        effective_content = nested_open.end..nested_close.start;
    }

    let inner_start = selection.start.max(effective_content.start);
    let inner_end = selection.end.min(effective_content.end);
    if inner_start >= inner_end {
        let new_len = span_content.len();
        return Some(TextEdit {
            range: span.source.clone(),
            replacement: source[span_content].to_string(),
            selection: span.source.start..span.source.start + new_len,
        });
    }

    // Expand across markers of nested spans whose entire content matches the selection.
    let (mut split_start, mut split_end) = (inner_start, inner_end);
    loop {
        let Some(nested) = inlines.iter().find(|other| {
            other.source.start >= effective_content.start
                && other.source.end <= effective_content.end
                && other
                    .emphasis_markers()
                    .is_some_and(|[o, c]| o.end == split_start && c.start == split_end)
        }) else {
            break;
        };
        split_start = nested.source.start;
        split_end = nested.source.end;
    }

    let left_raw = &source[effective_content.start..split_start];
    let right_raw = &source[split_end..effective_content.end];

    let straddles_nested = inlines.iter().any(|other| {
        other.source.start >= effective_content.start
            && other.source.end <= effective_content.end
            && ((other.source.start < split_start && split_start < other.source.end)
                || (other.source.start < split_end && split_end < other.source.end))
    });

    if (left_raw.trim().is_empty() && right_raw.trim().is_empty()) || straddles_nested {
        let sel_start = span.source.start + (inner_start - span_content.start);
        let sel_end = span.source.start + (inner_end - span_content.start);
        return Some(TextEdit {
            range: span.source.clone(),
            replacement: source[span_content].to_string(),
            selection: sel_start..sel_end,
        });
    }

    let outer_prefix = &source[span_content.start..effective_content.start];
    let outer_suffix = &source[effective_content.end..span_content.end];
    let original_delim = &source[open];
    let left_trimmed = left_raw.trim_end();
    let left_ws = &left_raw[left_trimmed.len()..];
    let mid = &source[split_start..split_end];
    let right_trimmed = right_raw.trim_start();
    let right_ws = &right_raw[..right_raw.len() - right_trimmed.len()];

    let left_delim = if original_delim.starts_with('_') && left_ws.is_empty() {
        format.marker()
    } else {
        original_delim
    };
    let right_delim = if original_delim.starts_with('_') && right_ws.is_empty() {
        format.marker()
    } else {
        original_delim
    };

    let mut replacement = String::new();
    replacement.push_str(outer_prefix);
    if !left_trimmed.is_empty() {
        replacement.push_str(left_delim);
        replacement.push_str(left_trimmed);
        replacement.push_str(left_delim);
    }
    replacement.push_str(left_ws);
    let mid_offset = replacement.len();
    replacement.push_str(mid);
    replacement.push_str(right_ws);
    if !right_trimmed.is_empty() {
        replacement.push_str(right_delim);
        replacement.push_str(right_trimmed);
        replacement.push_str(right_delim);
    }
    replacement.push_str(outer_suffix);

    let sel_start = span.source.start + mid_offset + (inner_start - split_start);
    let sel_end = sel_start + (inner_end - inner_start);
    Some(TextEdit {
        range: span.source.clone(),
        replacement,
        selection: sel_start..sel_end,
    })
}

fn wrap_single_range(
    source: &str,
    mut target: Range<usize>,
    format: InlineFormat,
    inlines: &[InlineSpan],
) -> TextEdit {
    // If the selection stops at the inner edge of a same-kind span's markers,
    // snap across those markers so we don't leave orphaned delimiters behind.
    for span in inlines.iter().filter(|span| span.kind == format.kind()) {
        let Some([open, close]) = span.emphasis_markers() else {
            continue;
        };
        if open.start < target.start && target.start <= open.end && target.end >= close.start {
            target.start = open.start;
        }
        if close.start <= target.end && target.end < close.end && target.start <= open.end {
            target.end = close.end;
        }
    }

    let mut strip_ranges: Vec<Range<usize>> = inlines
        .iter()
        .filter(|span| {
            span.kind == format.kind()
                && target.start <= span.source.start
                && span.source.end <= target.end
        })
        .filter_map(|span| span.emphasis_markers())
        .flatten()
        .collect();
    strip_ranges.sort_by_key(|range| range.start);

    let mut cleaned = String::with_capacity(target.len());
    let mut cursor = target.start;
    for marker_range in strip_ranges {
        if marker_range.start >= cursor {
            cleaned.push_str(&source[cursor..marker_range.start]);
            cursor = marker_range.end;
        }
    }
    cleaned.push_str(&source[cursor..target.end]);

    let marker = format.marker();
    let replacement = format!("{marker}{cleaned}{marker}");
    let sel_start = target.start + marker.len();
    let sel_end = sel_start + cleaned.len();
    TextEdit {
        range: target,
        replacement,
        selection: sel_start..sel_end,
    }
}

fn has_block_break(source: &str, range: &Range<usize>, spans: &DocumentSpans) -> bool {
    if spans
        .tables
        .iter()
        .any(|t| t.source.start < range.end && range.start < t.source.end)
    {
        // Only treat as a single inline range if the selection stays strictly inside one cell.
        let inside_single_cell = spans.tables.iter().any(|t| {
            t.all_rows().any(|row| {
                row.cells
                    .iter()
                    .any(|cell| cell.source.start <= range.start && range.end <= cell.source.end)
            })
        });
        if !inside_single_cell {
            return true;
        }
    }
    let text = &source[range.clone()];
    if !text.contains('\n') {
        return false;
    }
    let mut lines = text.split('\n');
    if lines.clone().any(|line| line.trim().is_empty()) {
        return true;
    }
    if lines.next().is_some()
        && (spans
            .headings
            .iter()
            .any(|h| h.source.start < range.end && range.start < h.source.end)
            || spans
                .list_items
                .iter()
                .any(|item| item.line.start < range.end && range.start < item.line.end))
    {
        return true;
    }
    false
}

fn toggle_multi_block(
    source: &str,
    range: Range<usize>,
    format: InlineFormat,
    spans: &DocumentSpans,
) -> Option<TextEdit> {
    let chunks = block_chunks(source, &range, spans);
    if chunks.is_empty() {
        return None;
    }

    let all_formatted = chunks.iter().all(|chunk| {
        find_enclosing_matching_span(&spans.inlines, format.kind(), chunk).is_some()
    });

    let mut replacement = String::new();
    let mut cursor = range.start;
    for chunk in chunks {
        let edit = if all_formatted {
            let span = find_enclosing_matching_span(&spans.inlines, format.kind(), &chunk)?;
            unwrap_or_split_span(source, span, &chunk, format, &spans.inlines)?
        } else {
            wrap_single_range(source, chunk, format, &spans.inlines)
        };
        if edit.range.start < cursor {
            continue;
        }
        replacement.push_str(&source[cursor..edit.range.start]);
        replacement.push_str(&edit.replacement);
        cursor = edit.range.end;
    }
    replacement.push_str(&source[cursor..range.end]);

    let sel_end = range.start + replacement.len();
    Some(TextEdit {
        range: range.clone(),
        replacement,
        selection: range.start..sel_end,
    })
}

fn block_chunks(source: &str, range: &Range<usize>, spans: &DocumentSpans) -> Vec<Range<usize>> {
    let headings = &spans.headings;
    let list_items = &spans.list_items;
    let mut chunks = Vec::new();
    let mut current_start: Option<usize> = None;
    let mut current_end = range.start;
    let mut offset = range.start;

    for raw_line in source[range.clone()].split_inclusive('\n') {
        let line_start = offset;
        let line_end = offset + raw_line.len();
        offset = line_end;
        let line_content = raw_line.trim_end_matches(['\r', '\n']);
        let content_end = line_start + line_content.len();

        let table = spans
            .tables
            .iter()
            .find(|t| t.source.start <= line_start && line_start < t.source.end);
        let is_heading = headings
            .iter()
            .any(|h| h.source.start <= line_start && line_start < h.source.end);
        let is_list_item = list_items
            .iter()
            .any(|item| item.line.start <= line_start && line_start < item.line.end);

        if line_content.trim().is_empty() {
            if let Some(start) = current_start.take() {
                if let Some(chunk) = trim_block_markers(source, start..current_end, spans) {
                    chunks.push(chunk);
                }
            }
        } else if let Some(table) = table {
            if let Some(start) = current_start.take() {
                if let Some(chunk) = trim_block_markers(source, start..current_end, spans) {
                    chunks.push(chunk);
                }
            }
            // Format each overlapping cell on this table row; skip the delimiter row.
            if let Some(row) = table
                .all_rows()
                .find(|r| r.source.start <= line_start && line_start <= r.source.end)
            {
                for cell in &row.cells {
                    let s = cell.source.start.max(line_start);
                    let e = cell.source.end.min(content_end);
                    if s < e {
                        if let Some(chunk) = trim_whitespace_range(source, s..e) {
                            chunks.push(chunk);
                        }
                    }
                }
            }
        } else if is_heading || is_list_item {
            if let Some(start) = current_start.take() {
                if let Some(chunk) = trim_block_markers(source, start..current_end, spans) {
                    chunks.push(chunk);
                }
            }
            if let Some(chunk) = trim_block_markers(source, line_start..content_end, spans) {
                chunks.push(chunk);
            }
        } else {
            if current_start.is_none() {
                current_start = Some(line_start);
            }
            current_end = content_end;
        }
    }

    if let Some(start) = current_start {
        if let Some(chunk) = trim_block_markers(source, start..current_end, spans) {
            chunks.push(chunk);
        }
    }

    chunks
}

fn innermost_matching_span<'a>(
    inlines: &'a [InlineSpan],
    kind: InlineKind,
    predicate: impl Fn(&InlineSpan) -> bool,
) -> Option<&'a InlineSpan> {
    inlines
        .iter()
        .filter(|span| span.kind == kind && span.emphasis_markers().is_some() && predicate(span))
        .min_by_key(|span| span.source.len())
}

/// Trim whitespace and list or heading markers from the ends of `range`.
pub(crate) fn trim_block_markers(
    source: &str,
    range: Range<usize>,
    spans: &DocumentSpans,
) -> Option<Range<usize>> {
    trim_whitespace_range(source, range)
        .and_then(|range| trim_list_markers(range, &spans.list_items))
        .and_then(|range| trim_heading_markers(range, &spans.headings))
        .and_then(|range| trim_whitespace_range(source, range))
}

fn trim_whitespace_range(source: &str, range: Range<usize>) -> Option<Range<usize>> {
    let text = &source[range.clone()];
    let trimmed_start = text.trim_start();
    if trimmed_start.is_empty() {
        return None;
    }
    let start = range.start + (text.len() - trimmed_start.len());
    let trimmed = trimmed_start.trim_end();
    let end = start + trimmed.len();
    Some(start..end)
}

fn trim_list_markers(mut range: Range<usize>, list_items: &[ListItemSpan]) -> Option<Range<usize>> {
    for item in list_items {
        if range.start >= item.line.start && range.end <= item.line.end {
            if range.start < item.content.start {
                range.start = item.content.start;
            }
            break;
        }
    }
    (range.start < range.end).then_some(range)
}

fn trim_heading_markers(mut range: Range<usize>, headings: &[HeadingSpan]) -> Option<Range<usize>> {
    for heading in headings {
        if range.start >= heading.source.start && range.end <= heading.source.end {
            if let Some(opening) = heading.markers.first() {
                if range.start < opening.end {
                    range.start = opening.end;
                }
            }
            if let Some(closing) = heading.markers.get(1) {
                if range.end > closing.start {
                    range.end = closing.start;
                }
            }
            break;
        }
    }
    (range.start < range.end).then_some(range)
}

pub(crate) fn word_range_at(source: &str, pos: usize) -> Option<Range<usize>> {
    let mut start = pos;
    for (index, ch) in source[..pos].char_indices().rev() {
        if is_word_char(ch) {
            start = index;
        } else {
            break;
        }
    }

    let mut end = pos;
    for (offset, ch) in source[pos..].char_indices() {
        if is_word_char(ch) {
            end = pos + offset + ch.len_utf8();
        } else {
            break;
        }
    }

    (start < end).then_some(start..end)
}

pub(crate) fn is_word_char(ch: char) -> bool {
    ch.is_alphanumeric() || is_combining_mark(ch)
}

fn is_combining_mark(ch: char) -> bool {
    matches!(
        ch,
        '\u{0300}'..='\u{036F}'
            | '\u{1AB0}'..='\u{1AFF}'
            | '\u{1DC0}'..='\u{1DFF}'
            | '\u{20D0}'..='\u{20FF}'
            | '\u{FE20}'..='\u{FE2F}'
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    fn apply(source: &str, selection: Range<usize>, format: InlineFormat) -> (String, Range<usize>) {
        let edit = toggle_inline_format(source, selection, format).expect("expected edit");
        (edit.apply(source), edit.selection)
    }

    #[test]
    fn active_formats_at_caret() {
        let source = "plain **bold *both*** text";
        assert_eq!(active_formats(source, 2..2), ActiveFormats::default());
        let bold = active_formats(source, 9..9);
        assert!(bold.bold && !bold.italic);
        let both = active_formats(source, 15..15);
        assert!(both.bold && both.italic);
    }

    #[test]
    fn active_formats_for_selection() {
        let source = "**bold words** plain";
        assert!(active_formats(source, 2..12).bold);
        assert!(!active_formats(source, 2..18).bold);
    }

    #[test]
    fn toggles_strikethrough_and_highlight() {
        for (format, marked) in [
            (InlineFormat::Strikethrough, "a ~~word~~"),
            (InlineFormat::Highlight, "a ==word=="),
        ] {
            assert_eq!(apply("a word", 2..6, format), (marked.to_string(), 4..8));
            assert_eq!(apply(marked, 4..8, format), ("a word".to_string(), 2..6));
            assert_eq!(apply(marked, 5..5, format), ("a word".to_string(), 3..3));
            let (empty, caret) = apply("", 0..0, format);
            assert_eq!(apply(&empty, caret, format), (String::new(), 0..0));
        }
        let formats = active_formats("~~a~~ ==b==", 3..3);
        assert!(formats.strikethrough && !formats.highlight);
    }

    #[test]
    fn active_formats_for_lists() {
        let source = "- one\n- two\n1. three\n- [ ] task\nplain";
        let bullet = active_formats(source, 2..2);
        assert!(bullet.bullet_list && !bullet.numbered_list && !bullet.checklist);
        assert!(active_formats(source, 0..9).bullet_list);
        assert!(!active_formats(source, 0..14).bullet_list);
        assert!(active_formats(source, 14..14).numbered_list);
        let task = active_formats(source, 27..27);
        assert!(task.checklist && !task.bullet_list);
        assert_eq!(active_formats(source, source.len()..source.len()), ActiveFormats::default());
    }

    #[test]
    fn wraps_and_unwraps_selected_text_for_bold_and_italic() {
        let (bold, sel) = apply("Hello world", 0..5, InlineFormat::Bold);
        assert_eq!(bold, "**Hello** world");
        assert_eq!(sel, 2..7);

        let (plain, sel) = apply(&bold, sel, InlineFormat::Bold);
        assert_eq!(plain, "Hello world");
        assert_eq!(sel, 0..5);

        let (italic, sel) = apply("Hello world", 6..11, InlineFormat::Italic);
        assert_eq!(italic, "Hello *world*");
        assert_eq!(sel, 7..12);

        let (plain, sel) = apply(&italic, sel, InlineFormat::Italic);
        assert_eq!(plain, "Hello world");
        assert_eq!(sel, 6..11);
    }

    #[test]
    fn combines_and_toggles_nested_bold_and_italic_in_either_order() {
        // Bold then Italic, then unwrap Bold then Italic.
        let (s, sel) = apply("hello", 0..5, InlineFormat::Bold);
        assert_eq!((s.as_str(), sel.clone()), ("**hello**", 2..7));
        let (s, sel) = apply(&s, sel, InlineFormat::Italic);
        assert_eq!((s.as_str(), sel.clone()), ("***hello***", 3..8));
        let (s, sel) = apply(&s, sel, InlineFormat::Bold);
        assert_eq!((s.as_str(), sel.clone()), ("*hello*", 1..6));
        let (s, sel) = apply(&s, sel, InlineFormat::Italic);
        assert_eq!((s.as_str(), sel.clone()), ("hello", 0..5));

        // Italic then Bold, then unwrap Italic then Bold.
        let (s, sel) = apply("hello", 0..5, InlineFormat::Italic);
        assert_eq!((s.as_str(), sel.clone()), ("*hello*", 1..6));
        let (s, sel) = apply(&s, sel, InlineFormat::Bold);
        assert_eq!((s.as_str(), sel.clone()), ("***hello***", 3..8));
        let (s, sel) = apply(&s, sel, InlineFormat::Italic);
        assert_eq!((s.as_str(), sel.clone()), ("**hello**", 2..7));
        let (s, sel) = apply(&s, sel, InlineFormat::Bold);
        assert_eq!((s.as_str(), sel.clone()), ("hello", 0..5));
    }

    #[test]
    fn unwraps_when_selection_includes_delimiters_and_underscores() {
        let (s, sel) = apply("__bold__", 0..8, InlineFormat::Bold);
        assert_eq!((s.as_str(), sel), ("bold", 0..4));

        let (s, sel) = apply("_italic_", 0..8, InlineFormat::Italic);
        assert_eq!((s.as_str(), sel), ("italic", 0..6));

        let (s, sel) = apply("***both***", 0..10, InlineFormat::Bold);
        assert_eq!((s.as_str(), sel), ("*both*", 1..5));

        let (s, sel) = apply("***both***", 0..10, InlineFormat::Italic);
        assert_eq!((s.as_str(), sel), ("**both**", 2..6));
    }

    #[test]
    fn trims_whitespace_around_selection_and_ignores_whitespace_only() {
        let (s, sel) = apply("Hello world", 0..6, InlineFormat::Bold);
        assert_eq!((s.as_str(), sel.clone()), ("**Hello** world", 2..7));
        let (s, sel) = apply(&s, 0..10, InlineFormat::Bold);
        assert_eq!((s.as_str(), sel), ("Hello world", 0..5));

        assert_eq!(toggle_inline_format("   ", 0..3, InlineFormat::Bold), None);
    }

    #[test]
    fn splits_existing_span_when_subrange_is_selected() {
        let (s, sel) = apply("**hello world**", 2..7, InlineFormat::Bold);
        assert_eq!((s.as_str(), sel), ("hello **world**", 0..5));

        let (s, sel) = apply("**hello world**", 8..13, InlineFormat::Bold);
        assert_eq!((s.as_str(), sel), ("**hello** world", 10..15));

        let (s, sel) = apply("**one two three**", 6..9, InlineFormat::Bold);
        assert_eq!((s.as_str(), sel), ("**one** two **three**", 8..11));

        let (s, sel) = apply("***hello world***", 3..8, InlineFormat::Italic);
        assert_eq!((s.as_str(), sel), ("**hello *world***", 2..7));

        let (s, sel) = apply("***hello world***", 3..8, InlineFormat::Bold);
        assert_eq!((s.as_str(), sel), ("*hello **world***", 1..6));

        let (s, sel) = apply("__foobar__", 5..8, InlineFormat::Bold);
        assert_eq!((s.as_str(), sel), ("**foo**bar", 7..10));
    }

    #[test]
    fn merges_inner_matching_spans_when_wrapping_larger_selection() {
        let (s, sel) = apply("one **two** three", 0..17, InlineFormat::Bold);
        assert_eq!((s.as_str(), sel), ("**one two three**", 2..15));

        let (s, sel) = apply("one **two** three", 0..9, InlineFormat::Bold);
        assert_eq!((s.as_str(), sel), ("**one two** three", 2..9));

        let (s, sel) = apply("one *two* three", 0..15, InlineFormat::Bold);
        assert_eq!((s.as_str(), sel), ("**one *two* three**", 2..17));
    }

    #[test]
    fn inserts_and_removes_empty_delimiters_at_caret() {
        let (s, sel) = apply("", 0..0, InlineFormat::Bold);
        assert_eq!((s.as_str(), sel.clone()), ("****", 2..2));
        let (s, sel) = apply(&s, sel, InlineFormat::Bold);
        assert_eq!((s.as_str(), sel), ("", 0..0));

        let (s, sel) = apply("Hello ", 6..6, InlineFormat::Italic);
        assert_eq!((s.as_str(), sel.clone()), ("Hello **", 7..7));
        let (s, sel) = apply(&s, sel, InlineFormat::Italic);
        assert_eq!((s.as_str(), sel), ("Hello ", 6..6));

        // Combine empty bold + italic and peel them back off in any order.
        let (s, sel) = apply("", 0..0, InlineFormat::Bold);
        let (s, sel) = apply(&s, sel, InlineFormat::Italic);
        assert_eq!((s.as_str(), sel.clone()), ("******", 3..3));
        let (s, sel) = apply(&s, sel, InlineFormat::Bold);
        assert_eq!((s.as_str(), sel.clone()), ("**", 1..1));
        let (s, sel) = apply(&s, sel, InlineFormat::Italic);
        assert_eq!((s.as_str(), sel), ("", 0..0));
    }

    #[test]
    fn toggles_word_at_caret_and_unwraps_active_span_at_caret() {
        let (s, sel) = apply("📝 cafe\u{301} test", 8..8, InlineFormat::Bold);
        assert_eq!((s.as_str(), sel.clone()), ("📝 **cafe\u{301}** test", 10..10));
        let (s, sel) = apply(&s, sel, InlineFormat::Bold);
        assert_eq!((s.as_str(), sel), ("📝 cafe\u{301} test", 8..8));

        let (s, sel) = apply("**hello**", 9..9, InlineFormat::Bold);
        assert_eq!((s.as_str(), sel), ("hello", 5..5));

        let (s, sel) = apply("*hello*", 7..7, InlineFormat::Bold);
        assert_eq!((s.as_str(), sel.clone()), ("***hello***", 8..8));
        let (s, sel) = apply(&s, sel, InlineFormat::Bold);
        assert_eq!((s.as_str(), sel), ("*hello*", 6..6));
    }

    #[test]
    fn preserves_heading_markers_and_handles_multi_paragraph_selections() {
        let (s, sel) = apply("# Heading", 0..9, InlineFormat::Italic);
        assert_eq!((s.as_str(), sel), ("# *Heading*", 3..10));
        let (s, sel) = apply(&s, 0..s.len(), InlineFormat::Italic);
        assert_eq!((s.as_str(), sel), ("# Heading", 2..9));

        let (s, sel) = apply("First\n\nSecond", 0..13, InlineFormat::Bold);
        assert_eq!((s.as_str(), sel.clone()), ("**First**\n\n**Second**", 0..21));
        let (s, sel) = apply(&s, sel, InlineFormat::Bold);
        assert_eq!((s.as_str(), sel), ("First\n\nSecond", 0..13));
    }

    #[test]
    fn preserves_table_pipes_and_delimiter_row_when_formatting_across_cells() {
        let source = "| One | Two |\n| --- | --- |\n| Three | Four |";
        let (s, sel) = apply(source, 0..source.len(), InlineFormat::Bold);
        assert_eq!(
            s,
            "| **One** | **Two** |\n| --- | --- |\n| **Three** | **Four** |"
        );
        let (plain, _) = apply(&s, sel, InlineFormat::Bold);
        assert_eq!(plain, source);
    }

    #[test]
    fn preserves_list_markers_when_formatting_single_and_multiple_list_items() {
        let (s, sel) = apply("- Item one", 0..10, InlineFormat::Bold);
        assert_eq!((s.as_str(), sel), ("- **Item one**", 4..12));

        let multi = "- First\n  - Second\n1. Third";
        let (s, sel) = apply(multi, 0..multi.len(), InlineFormat::Italic);
        assert_eq!(s, "- *First*\n  - *Second*\n1. *Third*");
        let (plain, _) = apply(&s, sel, InlineFormat::Italic);
        assert_eq!(plain, multi);
    }
}
