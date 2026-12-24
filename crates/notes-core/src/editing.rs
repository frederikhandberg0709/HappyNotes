use std::ops::Range;

use crate::{
    document_spans, formatting::is_word_char, range_is_active, reading::source_line_range, InlineKind,
    TextEdit,
};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ContextMenuTarget {
    /// Pointer landed on the character starting at this UTF-8 byte offset.
    Character(usize),
    /// Pointer landed outside text (empty space past line end, margin, or above/below text),
    /// with the nearest caret offset in UTF-8 bytes.
    EmptySpace(usize),
}

/// Resolve the selection to apply before opening a context menu.
///
/// - Right-clicking inside an existing non-empty selection preserves that selection.
/// - Right-clicking on a word outside the selection selects that word (snapping past
///   hidden Markdown syntax markers that are collapsed under the displayed layout).
/// - Right-clicking on whitespace, punctuation, or empty space outside the selection
///   clears the selection and places the caret at the clicked offset.
pub fn context_menu_selection(
    source: &str,
    current_selection: Range<usize>,
    formatted_selection: Option<Range<usize>>,
    target: ContextMenuTarget,
) -> Option<Range<usize>> {
    resolve_context_menu_selection(source, current_selection, Some(formatted_selection), target)
}

/// Resolve the selection to apply before opening a context menu in Source Mode,
/// where all Markdown syntax markers are visible and none are snapped past.
///
/// - Right-clicking inside an existing non-empty selection preserves that selection.
/// - Right-clicking on a word outside the selection selects that word.
/// - Right-clicking on whitespace, punctuation, visible syntax markers, or empty space
///   outside the selection clears the selection and places the caret at the clicked offset.
pub fn source_context_menu_selection(
    source: &str,
    current_selection: Range<usize>,
    target: ContextMenuTarget,
) -> Option<Range<usize>> {
    resolve_context_menu_selection(source, current_selection, None, target)
}

fn resolve_context_menu_selection(
    source: &str,
    current_selection: Range<usize>,
    formatted_selection: Option<Option<Range<usize>>>,
    target: ContextMenuTarget,
) -> Option<Range<usize>> {
    let current = normalize_range(source, current_selection)?;
    let compute_hidden = || match &formatted_selection {
        Some(active) => {
            let formatted = active
                .as_ref()
                .and_then(|range| normalize_range(source, range.clone()));
            hidden_markers(source, formatted.as_ref())
        }
        None => Vec::new(),
    };

    match target {
        ContextMenuTarget::EmptySpace(pos) => {
            if !is_valid_offset(source, pos) {
                return None;
            }
            if !current.is_empty() && empty_space_inside_selection(source, &current, pos) {
                return Some(current);
            }
            let hidden = compute_hidden();
            let snapped = snap_empty_space_caret(source, pos, &hidden);
            Some(snapped..snapped)
        }
        ContextMenuTarget::Character(raw_pos) => {
            if !is_valid_offset(source, raw_pos) {
                return None;
            }
            if !current.is_empty() && current.start <= raw_pos && raw_pos < current.end {
                return Some(current);
            }

            let hidden = compute_hidden();
            let resolved = resolve_hidden_character_hit(source, raw_pos, &hidden);

            if !current.is_empty() && current.start <= resolved && resolved < current.end {
                return Some(current);
            }

            if let Some(word) = word_range_at_character(source, resolved) {
                return Some(word);
            }

            Some(resolved..resolved)
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum MarkerSide {
    Opening,
    Closing,
}

#[derive(Clone, Debug, PartialEq, Eq)]
struct HiddenMarker {
    range: Range<usize>,
    side: MarkerSide,
}

fn normalize_range(source: &str, range: Range<usize>) -> Option<Range<usize>> {
    let (start, end) = if range.start <= range.end {
        (range.start, range.end)
    } else {
        (range.end, range.start)
    };
    (is_valid_offset(source, start) && is_valid_offset(source, end)).then_some(start..end)
}

fn is_valid_offset(source: &str, offset: usize) -> bool {
    offset <= source.len() && source.is_char_boundary(offset)
}

fn empty_space_inside_selection(source: &str, selection: &Range<usize>, pos: usize) -> bool {
    if selection.start < pos && pos < selection.end {
        return true;
    }
    // An empty line at the very start of a multi-line selection starts with a line break.
    pos == selection.start
        && pos < selection.end
        && source[pos..].starts_with(['\n', '\r'])
}

fn hidden_markers(source: &str, formatted_selection: Option<&Range<usize>>) -> Vec<HiddenMarker> {
    let spans = document_spans(source);
    let mut markers = Vec::new();

    for heading in &spans.headings {
        let visible = formatted_selection.is_some_and(|sel| heading.is_active(sel));
        if !visible {
            if let Some(opening) = heading.markers.first() {
                if !opening.is_empty() {
                    markers.push(HiddenMarker {
                        range: opening.clone(),
                        side: MarkerSide::Opening,
                    });
                }
            }
            if let Some(closing) = heading.markers.get(1) {
                if !closing.is_empty() {
                    markers.push(HiddenMarker {
                        range: closing.clone(),
                        side: MarkerSide::Closing,
                    });
                }
            }
        }
    }

    for item in &spans.list_items {
        let raw_visible = formatted_selection.is_some_and(|sel| item.is_raw_marker_active(sel));
        if !raw_visible {
            let prefix = item.prefix();
            if !prefix.is_empty() {
                markers.push(HiddenMarker {
                    range: prefix,
                    side: MarkerSide::Opening,
                });
            }
        }
        for cont in &item.continuation_lines {
            let cont_visible =
                formatted_selection.is_some_and(|sel| cont.is_raw_indent_active(sel));
            if !cont_visible && !cont.indent.is_empty() {
                markers.push(HiddenMarker {
                    range: cont.indent.clone(),
                    side: MarkerSide::Opening,
                });
            }
        }
    }

    for marker in &spans.quote_markers {
        let line = source_line_range(source, marker.clone());
        if !formatted_selection.is_some_and(|sel| range_is_active(&line, sel)) {
            markers.push(HiddenMarker {
                range: marker.clone(),
                side: MarkerSide::Opening,
            });
        }
    }

    for span in &spans.inlines {
        if span.kind == InlineKind::Link {
            continue;
        }
        let Some([opening, closing]) = span.emphasis_markers() else {
            continue;
        };
        let visible = formatted_selection.is_some_and(|sel| span.is_active(sel));
        if !visible {
            if !opening.is_empty() {
                markers.push(HiddenMarker {
                    range: opening,
                    side: MarkerSide::Opening,
                });
            }
            if !closing.is_empty() {
                markers.push(HiddenMarker {
                    range: closing,
                    side: MarkerSide::Closing,
                });
            }
        }
    }

    for link in &spans.links {
        let visible = formatted_selection.is_some_and(|sel| link.is_active(sel));
        if !visible {
            let [opening, closing] = link.markers();
            if !opening.is_empty() {
                markers.push(HiddenMarker {
                    range: opening,
                    side: MarkerSide::Opening,
                });
            }
            if !closing.is_empty() {
                markers.push(HiddenMarker {
                    range: closing,
                    side: MarkerSide::Closing,
                });
            }
        }
    }

    markers
}

fn snap_empty_space_caret(source: &str, mut pos: usize, hidden: &[HiddenMarker]) -> usize {
    // If clicking in the left margin of a collapsed heading landed inside its hidden prefix,
    // place the caret at the start of the visible heading text.
    while let Some(marker) = hidden
        .iter()
        .find(|m| m.side == MarkerSide::Opening && m.range.start <= pos && pos < m.range.end)
    {
        pos = marker.range.end;
    }
    pos.min(source.len())
}

fn resolve_hidden_character_hit(source: &str, raw_pos: usize, hidden: &[HiddenMarker]) -> usize {
    if let Some(initial) = hidden
        .iter()
        .find(|m| m.range.start <= raw_pos && raw_pos < m.range.end)
    {
        match initial.side {
            MarkerSide::Opening => {
                let mut pos = initial.range.end;
                while let Some(next) = hidden
                    .iter()
                    .find(|m| m.side == MarkerSide::Opening && m.range.start <= pos && pos < m.range.end)
                {
                    pos = next.range.end;
                }
                return pos.min(source.len());
            }
            MarkerSide::Closing => {
                let mut boundary = initial.range.start;
                while let Some(prev) = hidden
                    .iter()
                    .find(|m| m.side == MarkerSide::Closing && m.range.start < boundary && boundary <= m.range.end)
                {
                    boundary = prev.range.start;
                }
                if let Some((prev_idx, _)) = source[..boundary].char_indices().next_back() {
                    return prev_idx;
                }
                return boundary;
            }
        }
    }
    raw_pos
}

fn word_range_at_character(source: &str, char_pos: usize) -> Option<Range<usize>> {
    let ch = source.get(char_pos..)?.chars().next()?;
    if !is_word_char(ch) && !is_intraword_apostrophe(source, char_pos) {
        return None;
    }

    let mut start = char_pos;
    for (idx, prev) in source[..char_pos].char_indices().rev() {
        if is_word_char(prev) || is_intraword_apostrophe(source, idx) {
            start = idx;
        } else {
            break;
        }
    }

    let scan_start = char_pos + ch.len_utf8();
    let mut end = scan_start;
    for (offset, next) in source[scan_start..].char_indices() {
        let abs = scan_start + offset;
        if is_word_char(next) || is_intraword_apostrophe(source, abs) {
            end = abs + next.len_utf8();
        } else {
            break;
        }
    }

    Some(start..end)
}

fn is_intraword_apostrophe(source: &str, idx: usize) -> bool {
    let Some(ch) = source.get(idx..).and_then(|s| s.chars().next()) else {
        return false;
    };
    if !matches!(ch, '\'' | '\u{2019}') {
        return false;
    }
    let has_prev = source[..idx]
        .chars()
        .next_back()
        .is_some_and(is_word_char);
    let has_next = source[idx + ch.len_utf8()..]
        .chars()
        .next()
        .is_some_and(is_word_char);
    has_prev && has_next
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum LineInsertPosition {
    Above,
    Below,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ParagraphDuplicateDirection {
    Up,
    Down,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ParagraphMoveDirection {
    Up,
    Down,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct CutEdit {
    pub edit: TextEdit,
    pub clipboard: String,
}

/// Duplicate the paragraph(s) intersecting `selection` above (`Up`) or below
/// (`Down`), preserving the relative caret offset or selection range in the
/// upper (`Up`) or lower (`Down`) copy.
pub fn duplicate_paragraph(
    source: &str,
    selection: Range<usize>,
    direction: ParagraphDuplicateDirection,
) -> Option<TextEdit> {
    let selection = normalize_range(source, selection)?;
    let sel_start = normalize_crlf_pos(source, selection.start);
    let sel_end = normalize_crlf_pos(source, selection.end);
    let normalized = sel_start..sel_end;

    let block_start = line_start(source, normalized.start);
    let anchor = below_anchor(source, &normalized);
    let block_end = line_end(source, anchor);
    let block_text = &source[block_start..block_end];
    let line_ending = paragraph_line_ending(source, block_start, block_end);

    match direction {
        ParagraphDuplicateDirection::Up => Some(TextEdit {
            range: block_start..block_start,
            replacement: format!("{block_text}{line_ending}"),
            selection: normalized,
        }),
        ParagraphDuplicateDirection::Down => {
            let shift = block_text.len() + line_ending.len();
            Some(TextEdit {
                range: block_end..block_end,
                replacement: format!("{line_ending}{block_text}"),
                selection: (normalized.start + shift)..(normalized.end + shift),
            })
        }
    }
}

fn paragraph_line_ending(source: &str, block_start: usize, block_end: usize) -> &str {
    let trailing = line_break_len_at(source, block_end);
    if trailing > 0 {
        return &source[block_end..block_end + trailing];
    }
    let preceding = line_break_len_before(source, block_start);
    if preceding > 0 {
        return &source[block_start - preceding..block_start];
    }
    detect_line_ending(source)
}

/// Move the paragraph(s) intersecting `selection` up or down by swapping with the
/// adjacent paragraph, preserving the caret offset or selection range within the
/// moved text and keeping an unterminated final paragraph unterminated.
///
/// Returns `None` if `selection` is invalid or the paragraph(s) are already at the
/// requested document boundary.
pub fn move_paragraph(
    source: &str,
    selection: Range<usize>,
    direction: ParagraphMoveDirection,
) -> Option<TextEdit> {
    let selection = normalize_range(source, selection)?;
    let current = paragraph_range(source, &selection);
    let up = direction == ParagraphMoveDirection::Up;
    if up {
        if current.start == 0 {
            return None;
        }
    } else if current.end >= source.len() {
        return None;
    }

    let neighbor_pos = if up { current.start - 1 } else { current.end };
    let neighbor = paragraph_range(source, &(neighbor_pos..neighbor_pos));
    let (first, second) = if up {
        (neighbor, current.clone())
    } else {
        (current.clone(), neighbor)
    };

    let mut first_text = source[first.clone()].to_string();
    let mut second_text = source[second.clone()].to_string();

    // Keep an unterminated final paragraph unterminated by moving the complete
    // line terminator (including full CRLF) from `first` to `second`.
    let first_ending = trailing_line_break(&first_text);
    if !first_ending.is_empty() && trailing_line_break(&second_text).is_empty() {
        let ending = first_ending.to_string();
        first_text.truncate(first_text.len() - ending.len());
        second_text.push_str(&ending);
    }

    let union_start = first.start;
    let union_end = second.end;
    let moved_len = if up { second_text.len() } else { first_text.len() };
    let normalized_sel_start = normalize_crlf_pos(source, selection.start);
    let offset = normalized_sel_start.saturating_sub(current.start).min(moved_len);
    let new_start = union_start + if up { 0 } else { second_text.len() } + offset;
    let new_len = selection.len().min(moved_len - offset);

    let mut replacement = String::with_capacity(second_text.len() + first_text.len());
    replacement.push_str(&second_text);
    replacement.push_str(&first_text);

    Some(TextEdit {
        range: union_start..union_end,
        replacement,
        selection: new_start..new_start + new_len,
    })
}

fn paragraph_range(source: &str, selection: &Range<usize>) -> Range<usize> {
    let start = line_start(source, selection.start);
    let anchor = below_anchor(source, selection);
    let content_end = line_end(source, anchor);
    let end = content_end + line_break_len_at(source, content_end);
    start..end
}

fn trailing_line_break(text: &str) -> &str {
    if text.ends_with("\r\n") {
        "\r\n"
    } else if text.ends_with('\n') {
        "\n"
    } else if text.ends_with('\r') {
        "\r"
    } else {
        ""
    }
}

/// Cut the current paragraph (line) containing the caret and return both the
/// document edit and the text to place on the clipboard.
pub fn cut_paragraph(source: &str, pos: usize) -> Option<CutEdit> {
    if source.is_empty() || pos > source.len() || !source.is_char_boundary(pos) {
        return None;
    }

    let start = line_start(source, pos);
    let end = line_end(source, pos);
    let line_text = &source[start..end];

    let trailing_break_len = line_break_len_at(source, end);
    if trailing_break_len > 0 {
        let remove_end = end + trailing_break_len;
        return Some(CutEdit {
            edit: TextEdit {
                range: start..remove_end,
                replacement: String::new(),
                selection: start..start,
            },
            clipboard: source[start..remove_end].to_string(),
        });
    }

    let preceding_break_len = line_break_len_before(source, start);
    if preceding_break_len > 0 {
        let remove_start = start - preceding_break_len;
        let line_ending = &source[remove_start..start];
        return Some(CutEdit {
            edit: TextEdit {
                range: remove_start..end,
                replacement: String::new(),
                selection: remove_start..remove_start,
            },
            clipboard: format!("{line_text}{line_ending}"),
        });
    }

    Some(CutEdit {
        edit: TextEdit {
            range: start..end,
            replacement: String::new(),
            selection: start..start,
        },
        clipboard: line_text.to_string(),
    })
}

/// Insert a new empty line above or below the current line(s) without modifying existing text,
/// and place the caret at the start of the inserted line.
pub fn insert_new_line(
    source: &str,
    selection: Range<usize>,
    position: LineInsertPosition,
) -> Option<TextEdit> {
    if selection.start > selection.end
        || selection.end > source.len()
        || !source.is_char_boundary(selection.start)
        || !source.is_char_boundary(selection.end)
    {
        return None;
    }

    if let Some(edit) = crate::lists::insert_list_item_line(source, selection.clone(), position) {
        return Some(edit);
    }

    let line_ending = detect_line_ending(source);
    match position {
        LineInsertPosition::Above => {
            let offset = line_start(source, selection.start);
            Some(TextEdit {
                range: offset..offset,
                replacement: line_ending.to_string(),
                selection: offset..offset,
            })
        }
        LineInsertPosition::Below => {
            let anchor = below_anchor(source, &selection);
            let offset = line_end(source, anchor);
            let caret = offset + line_ending.len();
            Some(TextEdit {
                range: offset..offset,
                replacement: line_ending.to_string(),
                selection: caret..caret,
            })
        }
    }
}

fn below_anchor(source: &str, selection: &Range<usize>) -> usize {
    if selection.is_empty() {
        return selection.end;
    }

    let selected = &source[selection.clone()];
    if selected.ends_with("\r\n") {
        selection.end - 2
    } else if selected.ends_with('\n') || selected.ends_with('\r') {
        selection.end - 1
    } else {
        selection.end
    }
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

pub(crate) fn detect_line_ending(source: &str) -> &'static str {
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

    fn apply(
        source: &str,
        selection: Range<usize>,
        position: LineInsertPosition,
    ) -> (String, Range<usize>) {
        let edit = insert_new_line(source, selection, position).expect("expected edit");
        (edit.apply(source), edit.selection)
    }

    #[test]
    fn inserts_line_below_from_start_middle_and_end_of_lines() {
        let source = "first\nsecond\nthird";

        // First line: start, middle, end.
        for pos in [0, 2, 5] {
            assert_eq!(
                apply(source, pos..pos, LineInsertPosition::Below),
                ("first\n\nsecond\nthird".into(), 6..6)
            );
        }

        // Middle line: start, middle, end.
        for pos in [6, 9, 12] {
            assert_eq!(
                apply(source, pos..pos, LineInsertPosition::Below),
                ("first\nsecond\n\nthird".into(), 13..13)
            );
        }

        // Last line: start, middle, end.
        for pos in [13, 15, 18] {
            assert_eq!(
                apply(source, pos..pos, LineInsertPosition::Below),
                ("first\nsecond\nthird\n".into(), 19..19)
            );
        }
    }

    #[test]
    fn inserts_line_above_from_start_middle_and_end_of_lines() {
        let source = "first\nsecond\nthird";

        // First line: start, middle, end.
        for pos in [0, 2, 5] {
            assert_eq!(
                apply(source, pos..pos, LineInsertPosition::Above),
                ("\nfirst\nsecond\nthird".into(), 0..0)
            );
        }

        // Middle line: start, middle, end.
        for pos in [6, 9, 12] {
            assert_eq!(
                apply(source, pos..pos, LineInsertPosition::Above),
                ("first\n\nsecond\nthird".into(), 6..6)
            );
        }

        // Last line: start, middle, end.
        for pos in [13, 15, 18] {
            assert_eq!(
                apply(source, pos..pos, LineInsertPosition::Above),
                ("first\nsecond\n\nthird".into(), 13..13)
            );
        }
    }

    #[test]
    fn handles_empty_document_and_empty_lines() {
        assert_eq!(
            apply("", 0..0, LineInsertPosition::Below),
            ("\n".into(), 1..1)
        );
        assert_eq!(
            apply("", 0..0, LineInsertPosition::Above),
            ("\n".into(), 0..0)
        );

        assert_eq!(
            apply("a\n\nb", 2..2, LineInsertPosition::Below),
            ("a\n\n\nb".into(), 3..3)
        );
        assert_eq!(
            apply("a\n\nb", 2..2, LineInsertPosition::Above),
            ("a\n\n\nb".into(), 2..2)
        );

        assert_eq!(
            apply("a\n", 2..2, LineInsertPosition::Below),
            ("a\n\n".into(), 3..3)
        );
        assert_eq!(
            apply("a\n", 2..2, LineInsertPosition::Above),
            ("a\n\n".into(), 2..2)
        );
    }

    #[test]
    fn preserves_selected_text_and_respects_multiline_selections() {
        let source = "first\nsecond\nthird";

        // Single-line selection does not delete selected text.
        assert_eq!(
            apply(source, 7..11, LineInsertPosition::Below),
            ("first\nsecond\n\nthird".into(), 13..13)
        );
        assert_eq!(
            apply(source, 7..11, LineInsertPosition::Above),
            ("first\n\nsecond\nthird".into(), 6..6)
        );

        // Multi-line selection inserts below the last selected line or above the first.
        assert_eq!(
            apply(source, 2..9, LineInsertPosition::Below),
            ("first\nsecond\n\nthird".into(), 13..13)
        );
        assert_eq!(
            apply(source, 2..9, LineInsertPosition::Above),
            ("\nfirst\nsecond\nthird".into(), 0..0)
        );

        // Full-line selection including trailing newline targets that line, not the next.
        assert_eq!(
            apply(source, 6..13, LineInsertPosition::Below),
            ("first\nsecond\n\nthird".into(), 13..13)
        );
        assert_eq!(
            apply(source, 6..13, LineInsertPosition::Above),
            ("first\n\nsecond\nthird".into(), 6..6)
        );

        // Selection including a following empty line inserts below that empty line.
        let with_blank = "first\nsecond\n\nthird";
        assert_eq!(
            apply(with_blank, 6..14, LineInsertPosition::Below),
            ("first\nsecond\n\n\nthird".into(), 14..14)
        );
    }

    #[test]
    fn preserves_markdown_constructs_and_multibyte_utf8() {
        let source = "# 📝 **Heading**\nBody";
        let inside_bold = source.find("Heading").unwrap() + 3;
        let expected_caret = "# 📝 **Heading**\n".len();
        assert_eq!(
            apply(source, inside_bold..inside_bold, LineInsertPosition::Below),
            ("# 📝 **Heading**\n\nBody".into(), expected_caret..expected_caret)
        );
        assert_eq!(
            apply(source, inside_bold..inside_bold, LineInsertPosition::Above),
            ("\n# 📝 **Heading**\nBody".into(), 0..0)
        );
    }

    #[test]
    fn preserves_crlf_and_cr_line_endings() {
        let crlf = "first\r\nsecond\r\nthird";
        assert_eq!(
            apply(crlf, 9..9, LineInsertPosition::Below),
            ("first\r\nsecond\r\n\r\nthird".into(), 15..15)
        );
        assert_eq!(
            apply(crlf, 9..9, LineInsertPosition::Above),
            ("first\r\n\r\nsecond\r\nthird".into(), 7..7)
        );
        // Full-line CRLF selection.
        assert_eq!(
            apply(crlf, 7..15, LineInsertPosition::Below),
            ("first\r\nsecond\r\n\r\nthird".into(), 15..15)
        );
        // Caret between \r and \n stays on the preceding line without splitting \r\n.
        assert_eq!(
            apply(crlf, 6..6, LineInsertPosition::Below),
            ("first\r\n\r\nsecond\r\nthird".into(), 7..7)
        );
        assert_eq!(
            apply(crlf, 6..6, LineInsertPosition::Above),
            ("\r\nfirst\r\nsecond\r\nthird".into(), 0..0)
        );

        let cr = "first\rsecond";
        assert_eq!(
            apply(cr, 2..2, LineInsertPosition::Below),
            ("first\r\rsecond".into(), 6..6)
        );
        assert_eq!(
            apply(cr, 8..8, LineInsertPosition::Above),
            ("first\r\rsecond".into(), 6..6)
        );
    }

    #[test]
    fn rejects_invalid_selections() {
        let source = "📝 hi";
        assert_eq!(insert_new_line(source, 5..4, LineInsertPosition::Below), None);
        assert_eq!(insert_new_line(source, 0..100, LineInsertPosition::Below), None);
        assert_eq!(insert_new_line(source, 1..1, LineInsertPosition::Above), None);
        assert_eq!(insert_new_line(source, 0..2, LineInsertPosition::Below), None);
    }

    fn apply_cut(source: &str, pos: usize) -> (String, Range<usize>, String) {
        let cut = cut_paragraph(source, pos).expect("expected cut edit");
        (cut.edit.apply(source), cut.edit.selection, cut.clipboard)
    }

    #[test]
    fn cuts_first_middle_and_last_paragraphs_at_caret() {
        let source = "first\nsecond\nthird";

        for pos in [0, 2, 5] {
            assert_eq!(
                apply_cut(source, pos),
                ("second\nthird".into(), 0..0, "first\n".into())
            );
        }

        for pos in [6, 9, 12] {
            assert_eq!(
                apply_cut(source, pos),
                ("first\nthird".into(), 6..6, "second\n".into())
            );
        }

        for pos in [13, 15, 18] {
            assert_eq!(
                apply_cut(source, pos),
                ("first\nsecond".into(), 12..12, "third\n".into())
            );
        }
    }

    #[test]
    fn cuts_single_line_and_empty_lines_and_ignores_empty_document() {
        assert_eq!(cut_paragraph("", 0), None);

        assert_eq!(
            apply_cut("only line", 4),
            (String::new(), 0..0, "only line".into())
        );

        assert_eq!(
            apply_cut("first\n\nthird", 6),
            ("first\nthird".into(), 6..6, "\n".into())
        );

        assert_eq!(
            apply_cut("first\n", 6),
            ("first".into(), 5..5, "\n".into())
        );

        assert_eq!(apply_cut("\n", 0), (String::new(), 0..0, "\n".into()));
        assert_eq!(apply_cut("\n", 1), (String::new(), 0..0, "\n".into()));
    }

    #[test]
    fn cuts_markdown_paragraph_with_multibyte_utf8_and_crlf() {
        let source = "# 📝 **Heading**\nBody";
        let inside = source.find("Heading").unwrap() + 2;
        assert_eq!(
            apply_cut(source, inside),
            ("Body".into(), 0..0, "# 📝 **Heading**\n".into())
        );

        let crlf = "first\r\nsecond\r\nthird";
        assert_eq!(
            apply_cut(crlf, 9),
            ("first\r\nthird".into(), 7..7, "second\r\n".into())
        );
        assert_eq!(
            apply_cut(crlf, 17),
            ("first\r\nsecond".into(), 13..13, "third\r\n".into())
        );
        // Caret between \r and \n targets the preceding line without splitting \r\n.
        assert_eq!(
            apply_cut(crlf, 6),
            ("second\r\nthird".into(), 0..0, "first\r\n".into())
        );

        // Rejects out-of-bounds and non-char-boundary offsets.
        assert_eq!(cut_paragraph("📝 hi", 1), None);
        assert_eq!(cut_paragraph("📝 hi", 100), None);
    }

    #[test]
    fn context_menu_keeps_existing_selection_when_clicked_inside() {
        let source = "Hello world today";
        let sel = 0..11; // "Hello world"

        // Clicking any character inside the selection keeps the selection intact.
        for pos in [0, 4, 5, 6, 10] {
            assert_eq!(
                context_menu_selection(source, sel.clone(), Some(sel.clone()), ContextMenuTarget::Character(pos)),
                Some(sel.clone()),
                "char pos {pos}"
            );
        }

        // Reverse selection range is normalized and kept.
        assert_eq!(
            context_menu_selection(
                source,
                Range { start: 11, end: 0 },
                Some(0..11),
                ContextMenuTarget::Character(3)
            ),
            Some(0..11)
        );

        // Multi-line selection keeps selection when clicking trailing empty space of a selected line.
        let multi = "first\n\nsecond\nthird";
        let multi_sel = 0..13; // "first\n\nsecond"
        assert_eq!(
            context_menu_selection(multi, multi_sel.clone(), Some(multi_sel.clone()), ContextMenuTarget::EmptySpace(5)),
            Some(multi_sel.clone())
        );
        assert_eq!(
            context_menu_selection(multi, multi_sel.clone(), Some(multi_sel.clone()), ContextMenuTarget::EmptySpace(6)),
            Some(multi_sel.clone())
        );

        // Clicking empty space on the first empty line of a selection starting there keeps it.
        let leading_blank = "\nsecond";
        assert_eq!(
            context_menu_selection(leading_blank, 0..7, Some(0..7), ContextMenuTarget::EmptySpace(0)),
            Some(0..7)
        );
    }

    #[test]
    fn context_menu_selects_word_when_clicked_outside_selection_or_without_selection() {
        let source = "Hello, don't stop user\u{2019}s 'quoted' cafe\u{301}!";

        // Right-clicking any character of a word selects the full word.
        assert_eq!(
            context_menu_selection(source, 0..0, Some(0..0), ContextMenuTarget::Character(0)),
            Some(0..5)
        );
        assert_eq!(
            context_menu_selection(source, 0..0, Some(0..0), ContextMenuTarget::Character(4)),
            Some(0..5)
        );

        // Clicking a word outside an existing selection replaces the selection with that word.
        let dont_start = source.find("don't").unwrap();
        let dont_end = dont_start + "don't".len();
        for pos in [dont_start, dont_start + 3, dont_start + 4] {
            assert_eq!(
                context_menu_selection(source, 0..5, Some(0..5), ContextMenuTarget::Character(pos)),
                Some(dont_start..dont_end),
                "pos {pos}"
            );
        }

        // Curly apostrophe inside a word is included, outer single quotes are excluded.
        let users_start = source.find("user\u{2019}s").unwrap();
        let users_end = users_start + "user\u{2019}s".len();
        assert_eq!(
            context_menu_selection(source, 0..0, Some(0..0), ContextMenuTarget::Character(users_start + 4)),
            Some(users_start..users_end)
        );

        let quote_pos = source.find("'quoted'").unwrap();
        assert_eq!(
            context_menu_selection(source, 0..0, Some(0..0), ContextMenuTarget::Character(quote_pos)),
            Some(quote_pos..quote_pos)
        );
        assert_eq!(
            context_menu_selection(source, 0..0, Some(0..0), ContextMenuTarget::Character(quote_pos + 1)),
            Some(quote_pos + 1..quote_pos + 7)
        );

        // Combining marks stay attached to their word.
        let cafe_start = source.find("cafe\u{301}").unwrap();
        let cafe_end = cafe_start + "cafe\u{301}".len();
        assert_eq!(
            context_menu_selection(source, 0..0, Some(0..0), ContextMenuTarget::Character(cafe_start + 4)),
            Some(cafe_start..cafe_end)
        );
    }

    #[test]
    fn context_menu_handles_whitespace_punctuation_and_empty_space() {
        let source = "Hello, world!";

        // Clicking comma, space, or exclamation mark does not select an adjacent word.
        for pos in [5, 6, 12] {
            assert_eq!(
                context_menu_selection(source, 0..5, Some(0..5), ContextMenuTarget::Character(pos)),
                Some(pos..pos),
                "non-word pos {pos}"
            );
        }

        // Clicking empty space past end of line or in left margin clears selection and places caret.
        assert_eq!(
            context_menu_selection(source, 0..5, Some(0..5), ContextMenuTarget::EmptySpace(source.len())),
            Some(source.len()..source.len())
        );
        assert_eq!(
            context_menu_selection(source, 0..5, Some(0..5), ContextMenuTarget::EmptySpace(0)),
            Some(0..0)
        );
    }

    #[test]
    fn context_menu_handles_markdown_markers_and_hidden_syntax() {
        let source = "# Heading\n\n**Bold** and _italic_ and ==~~both~~== and [link](https://example.com) end";
        let inactive = Some(source.len()..source.len());

        // Clicking inside formatted words selects only the word, never Markdown delimiters.
        let bold_start = source.find("Bold").unwrap();
        assert_eq!(
            context_menu_selection(source, 0..0, inactive.clone(), ContextMenuTarget::Character(bold_start + 1)),
            Some(bold_start..bold_start + 4)
        );
        let italic_start = source.find("italic").unwrap();
        assert_eq!(
            context_menu_selection(source, 0..0, inactive.clone(), ContextMenuTarget::Character(italic_start + 2)),
            Some(italic_start..italic_start + 6)
        );

        // Clicking on hidden opening/closing markers snaps into the adjacent visible word.
        assert_eq!(
            context_menu_selection(source, 0..0, inactive.clone(), ContextMenuTarget::Character(0)),
            Some(2..9) // "# Heading" -> "Heading"
        );
        assert_eq!(
            context_menu_selection(source, 0..0, inactive.clone(), ContextMenuTarget::Character(bold_start - 2)),
            Some(bold_start..bold_start + 4)
        );
        assert_eq!(
            context_menu_selection(source, 0..0, inactive.clone(), ContextMenuTarget::Character(bold_start + 5)),
            Some(bold_start..bold_start + 4)
        );

        // Nested hidden markers `==~~both~~==` snap across all nested delimiters.
        let both_open = source.find("==~~both~~==").unwrap();
        let both_word = both_open + 4;
        assert_eq!(
            context_menu_selection(source, 0..0, inactive.clone(), ContextMenuTarget::Character(both_open)),
            Some(both_word..both_word + 4)
        );
        assert_eq!(
            context_menu_selection(source, 0..0, inactive.clone(), ContextMenuTarget::Character(both_word + 6)),
            Some(both_word..both_word + 4)
        );

        // Hidden link brackets/destination snap to the visible link label word.
        let link_open = source.find("[link]").unwrap();
        let link_word = link_open + 1;
        assert_eq!(
            context_menu_selection(source, 0..0, inactive.clone(), ContextMenuTarget::Character(link_open)),
            Some(link_word..link_word + 4)
        );
        assert_eq!(
            context_menu_selection(source, 0..0, inactive, ContextMenuTarget::Character(link_word + 5)),
            Some(link_word..link_word + 4)
        );

        // When markers are revealed (active span), clicking directly on `*` does not snap.
        let bold_active = Some(bold_start..bold_start);
        assert_eq!(
            context_menu_selection(source, bold_start..bold_start, bold_active, ContextMenuTarget::Character(bold_start - 2)),
            Some((bold_start - 2)..(bold_start - 2))
        );

        // When unfocused (formatted_selection is None), all markers are hidden and clicking snaps past them.
        assert_eq!(
            context_menu_selection(source, 0..0, None, ContextMenuTarget::Character(0)),
            Some(2..9)
        );
        assert_eq!(
            context_menu_selection(source, 0..0, None, ContextMenuTarget::Character(bold_start - 2)),
            Some(bold_start..bold_start + 4)
        );

        // Rejects invalid byte boundaries.
        assert_eq!(
            context_menu_selection("📝 hi", 0..0, Some(0..0), ContextMenuTarget::Character(1)),
            None
        );
        assert_eq!(
            context_menu_selection("📝 hi", 0..0, Some(0..0), ContextMenuTarget::EmptySpace(100)),
            None
        );
    }

    #[test]
    fn context_menu_snaps_past_collapsed_list_markers() {
        let source = "- First item\n1. Second item";
        let end = source.len();
        // Clicking inside collapsed `- ` snaps to "First".
        assert_eq!(
            context_menu_selection(
                source,
                end..end,
                Some(end..end),
                ContextMenuTarget::Character(0)
            ),
            Some(2..7)
        );
        // Clicking empty space in the margin snaps to content start (`2`).
        assert_eq!(
            context_menu_selection(
                source,
                end..end,
                Some(end..end),
                ContextMenuTarget::EmptySpace(0)
            ),
            Some(2..2)
        );
        // Clicking inside collapsed `1. ` snaps to "Second".
        let num_start = source.find("1. ").unwrap();
        assert_eq!(
            context_menu_selection(
                source,
                0..0,
                Some(end..end),
                ContextMenuTarget::Character(num_start)
            ),
            Some(num_start + 3..num_start + 9)
        );
    }

    #[test]
    fn source_context_menu_selects_words_without_snapping_visible_markers() {
        let source = "# Heading\n- **bold** and [link](https://example.com) don't café";
        let heading_start = source.find("Heading").unwrap();
        let bold_start = source.find("bold").unwrap();
        let link_start = source.find("link").unwrap();
        let dont_start = source.find("don't").unwrap();
        let cafe_start = source.find("café").unwrap();

        // Clicking inside words selects the whole word (even inside Markdown syntax).
        assert_eq!(
            source_context_menu_selection(
                source,
                0..0,
                ContextMenuTarget::Character(heading_start + 2)
            ),
            Some(heading_start..heading_start + "Heading".len())
        );
        assert_eq!(
            source_context_menu_selection(
                source,
                0..0,
                ContextMenuTarget::Character(bold_start + 1)
            ),
            Some(bold_start..bold_start + "bold".len())
        );
        assert_eq!(
            source_context_menu_selection(
                source,
                0..0,
                ContextMenuTarget::Character(link_start + 2)
            ),
            Some(link_start..link_start + "link".len())
        );
        assert_eq!(
            source_context_menu_selection(
                source,
                0..0,
                ContextMenuTarget::Character(dont_start + 3)
            ),
            Some(dont_start..dont_start + "don't".len())
        );
        assert_eq!(
            source_context_menu_selection(
                source,
                0..0,
                ContextMenuTarget::Character(cafe_start + 3)
            ),
            Some(cafe_start..cafe_start + "café".len())
        );

        // Clicking visible Markdown syntax markers places the caret there without snapping.
        assert_eq!(
            source_context_menu_selection(source, 0..0, ContextMenuTarget::Character(0)),
            Some(0..0)
        );
        assert_eq!(
            source_context_menu_selection(
                source,
                0..0,
                ContextMenuTarget::Character(bold_start - 2)
            ),
            Some((bold_start - 2)..(bold_start - 2))
        );
        let list_start = source.find("- ").unwrap();
        assert_eq!(
            source_context_menu_selection(source, 0..0, ContextMenuTarget::Character(list_start)),
            Some(list_start..list_start)
        );
        let link_open = link_start - 1;
        assert_eq!(
            source_context_menu_selection(source, 0..0, ContextMenuTarget::Character(link_open)),
            Some(link_open..link_open)
        );

        // Clicking empty space in the margin of a heading or list does not snap past `# ` or `- `.
        assert_eq!(
            source_context_menu_selection(source, 0..0, ContextMenuTarget::EmptySpace(0)),
            Some(0..0)
        );
        assert_eq!(
            source_context_menu_selection(source, 0..0, ContextMenuTarget::EmptySpace(list_start)),
            Some(list_start..list_start)
        );

        // Existing selection is preserved when right-clicking inside it.
        let sel = (bold_start - 2)..(bold_start + 6);
        assert_eq!(
            source_context_menu_selection(
                source,
                sel.clone(),
                ContextMenuTarget::Character(bold_start + 1)
            ),
            Some(sel)
        );
    }

    fn apply_move(
        source: &str,
        selection: Range<usize>,
        direction: ParagraphMoveDirection,
    ) -> (String, Range<usize>) {
        let edit = move_paragraph(source, selection, direction).expect("expected move edit");
        let updated = edit.apply(source);
        assert!(updated.is_char_boundary(edit.selection.start));
        assert!(updated.is_char_boundary(edit.selection.end));
        (updated, edit.selection)
    }

    #[test]
    fn moves_paragraph_up_and_down_preserving_caret_and_selection() {
        let source = "first\n😀 [[Page|opaque-id]] words\nlast";
        let words_start = source.find("words").unwrap();
        let words_end = words_start + "words".len();

        // Move middle paragraph down, preserving selected word.
        let (moved_down, down_sel) =
            apply_move(source, words_start..words_end, ParagraphMoveDirection::Down);
        assert_eq!(moved_down, "first\nlast\n😀 [[Page|opaque-id]] words");
        assert_eq!(&moved_down[down_sel.clone()], "words");

        // Move back up restores original document and selection.
        let (moved_up, up_sel) =
            apply_move(&moved_down, down_sel, ParagraphMoveDirection::Up);
        assert_eq!(moved_up, source);
        assert_eq!(up_sel, words_start..words_end);

        // Move caret on first line down and back up.
        let (first_down, caret_down) = apply_move("first\nsecond\nthird", 2..2, ParagraphMoveDirection::Down);
        assert_eq!(first_down, "second\nfirst\nthird");
        assert_eq!(caret_down, 9..9);
        assert_eq!(
            apply_move(&first_down, caret_down, ParagraphMoveDirection::Up),
            ("first\nsecond\nthird".into(), 2..2)
        );
    }

    #[test]
    fn moves_multiline_selections_and_respects_boundaries_for_lf_and_crlf() {
        for sep in ["\n", "\r\n"] {
            let source = ["first", "second", "third", "last"].join(sep);
            let start = source.find("second").unwrap();
            let end = source.find("third").unwrap() + "third".len();

            let (moved_up, up_sel) =
                apply_move(&source, start..end, ParagraphMoveDirection::Up);
            assert_eq!(moved_up, ["second", "third", "first", "last"].join(sep));
            assert_eq!(&moved_up[up_sel.clone()], format!("second{sep}third"));

            // Top boundary returns None.
            assert_eq!(
                move_paragraph(&moved_up, up_sel.clone(), ParagraphMoveDirection::Up),
                None
            );

            // Moving back down restores original document and selection.
            let (restored, restored_sel) =
                apply_move(&moved_up, up_sel, ParagraphMoveDirection::Down);
            assert_eq!(restored, source);
            assert_eq!(restored_sel, start..end);

            // Full-line selection including trailing line break targets only that line.
            let line_end_with_sep = start + "second".len() + sep.len();
            let (single_up, single_sel) = apply_move(
                &source,
                start..line_end_with_sep,
                ParagraphMoveDirection::Up,
            );
            assert_eq!(single_up, ["second", "first", "third", "last"].join(sep));
            assert_eq!(&single_up[single_sel], format!("second{sep}"));
        }
    }

    #[test]
    fn keeps_final_paragraph_unterminated_and_preserves_end_caret() {
        for sep in ["\n", "\r\n", "\r"] {
            let source = format!("😀 first{sep}last");
            let end = source.len();

            let (moved_up, up_sel) =
                apply_move(&source, end..end, ParagraphMoveDirection::Up);
            assert_eq!(moved_up, format!("last{sep}😀 first"));
            assert_eq!(up_sel, 4..4);

            let (moved_down, down_sel) =
                apply_move(&moved_up, up_sel, ParagraphMoveDirection::Down);
            assert_eq!(moved_down, source);
            assert_eq!(down_sel, end..end);

            // Bottom boundary returns None.
            assert_eq!(
                move_paragraph(&moved_down, down_sel, ParagraphMoveDirection::Down),
                None
            );
        }
    }

    #[test]
    fn handles_empty_documents_single_lines_blank_lines_and_invalid_ranges() {
        assert_eq!(move_paragraph("", 0..0, ParagraphMoveDirection::Up), None);
        assert_eq!(move_paragraph("", 0..0, ParagraphMoveDirection::Down), None);

        assert_eq!(
            move_paragraph("only line", 4..4, ParagraphMoveDirection::Up),
            None
        );
        assert_eq!(
            move_paragraph("only line", 4..4, ParagraphMoveDirection::Down),
            None
        );

        // Trailing newline: line above it cannot move down; empty trailing line can move up and back down.
        assert_eq!(
            move_paragraph("first\n", 0..0, ParagraphMoveDirection::Down),
            None
        );
        let (blank_up, sel) = apply_move("first\n", 6..6, ParagraphMoveDirection::Up);
        assert_eq!(blank_up, "\nfirst");
        assert_eq!(sel, 0..0);
        let (blank_down, sel_down) = apply_move(&blank_up, sel, ParagraphMoveDirection::Down);
        assert_eq!(blank_down, "first\n");
        assert_eq!(sel_down, 6..6);

        // Blank line between paragraphs round-trips cleanly.
        let (across_blank, caret) =
            apply_move("first\n\nthird", 7..7, ParagraphMoveDirection::Up);
        assert_eq!(across_blank, "first\nthird\n");
        assert_eq!(caret, 6..6);
        let (across_first, caret2) =
            apply_move(&across_blank, caret, ParagraphMoveDirection::Up);
        assert_eq!(across_first, "third\nfirst\n");
        assert_eq!(caret2, 0..0);

        // Selection including trailing newline moved to last line clamps cleanly without trailing break.
        let (to_last, to_last_sel) =
            apply_move("first\nsecond", 0..6, ParagraphMoveDirection::Down);
        assert_eq!(to_last, "second\nfirst");
        assert_eq!(to_last_sel, 7..12);

        // Caret between \r and \n does not split CRLF.
        let (crlf_down, crlf_sel) =
            apply_move("first\r\nsecond\r\nthird", 6..6, ParagraphMoveDirection::Down);
        assert_eq!(crlf_down, "second\r\nfirst\r\nthird");
        assert_eq!(crlf_sel, 13..13);

        // Reversed range is normalized; out-of-bounds and non-char-boundary offsets return None.
        let (rev_up, rev_sel) = apply_move("first\nsecond", 12..6, ParagraphMoveDirection::Up);
        assert_eq!(rev_up, "second\nfirst");
        assert_eq!(rev_sel, 0..6);

        assert_eq!(
            move_paragraph("📝 hi\nnext", 1..1, ParagraphMoveDirection::Down),
            None
        );
        assert_eq!(
            move_paragraph("📝 hi\nnext", 0..100, ParagraphMoveDirection::Down),
            None
        );
    }

    fn apply_duplicate(
        source: &str,
        selection: Range<usize>,
        direction: ParagraphDuplicateDirection,
    ) -> (String, Range<usize>) {
        let edit = duplicate_paragraph(source, selection, direction).expect("expected duplicate edit");
        (edit.apply(source), edit.selection)
    }

    #[test]
    fn duplicates_first_middle_and_last_paragraphs_preserving_caret() {
        let source = "first\nsecond\nthird";

        // First paragraph: start, middle, end.
        for pos in [0, 2, 5] {
            assert_eq!(
                apply_duplicate(source, pos..pos, ParagraphDuplicateDirection::Up),
                ("first\nfirst\nsecond\nthird".into(), pos..pos)
            );
            assert_eq!(
                apply_duplicate(source, pos..pos, ParagraphDuplicateDirection::Down),
                ("first\nfirst\nsecond\nthird".into(), (pos + 6)..(pos + 6))
            );
        }

        // Middle paragraph: start, middle, end.
        for pos in [6, 9, 12] {
            assert_eq!(
                apply_duplicate(source, pos..pos, ParagraphDuplicateDirection::Up),
                ("first\nsecond\nsecond\nthird".into(), pos..pos)
            );
            assert_eq!(
                apply_duplicate(source, pos..pos, ParagraphDuplicateDirection::Down),
                ("first\nsecond\nsecond\nthird".into(), (pos + 7)..(pos + 7))
            );
        }

        // Last paragraph (unterminated): start, middle, end.
        for pos in [13, 15, 18] {
            assert_eq!(
                apply_duplicate(source, pos..pos, ParagraphDuplicateDirection::Up),
                ("first\nsecond\nthird\nthird".into(), pos..pos)
            );
            assert_eq!(
                apply_duplicate(source, pos..pos, ParagraphDuplicateDirection::Down),
                ("first\nsecond\nthird\nthird".into(), (pos + 6)..(pos + 6))
            );
        }
    }

    #[test]
    fn duplicates_single_line_empty_doc_and_empty_lines() {
        assert_eq!(
            apply_duplicate("", 0..0, ParagraphDuplicateDirection::Up),
            ("\n".into(), 0..0)
        );
        assert_eq!(
            apply_duplicate("", 0..0, ParagraphDuplicateDirection::Down),
            ("\n".into(), 1..1)
        );

        assert_eq!(
            apply_duplicate("only line", 4..4, ParagraphDuplicateDirection::Up),
            ("only line\nonly line".into(), 4..4)
        );
        assert_eq!(
            apply_duplicate("only line", 4..4, ParagraphDuplicateDirection::Down),
            ("only line\nonly line".into(), 14..14)
        );

        assert_eq!(
            apply_duplicate("first\n\nthird", 6..6, ParagraphDuplicateDirection::Up),
            ("first\n\n\nthird".into(), 6..6)
        );
        assert_eq!(
            apply_duplicate("first\n\nthird", 6..6, ParagraphDuplicateDirection::Down),
            ("first\n\n\nthird".into(), 7..7)
        );

        assert_eq!(
            apply_duplicate("first\n", 6..6, ParagraphDuplicateDirection::Up),
            ("first\n\n".into(), 6..6)
        );
        assert_eq!(
            apply_duplicate("first\n", 6..6, ParagraphDuplicateDirection::Down),
            ("first\n\n".into(), 7..7)
        );
    }

    #[test]
    fn duplicates_single_and_multiline_selections() {
        let source = "first\nsecond\nthird\nfourth";

        // Single-line selection stays on upper or moves to lower copy.
        assert_eq!(
            apply_duplicate(source, 7..11, ParagraphDuplicateDirection::Up),
            ("first\nsecond\nsecond\nthird\nfourth".into(), 7..11)
        );
        assert_eq!(
            apply_duplicate(source, 7..11, ParagraphDuplicateDirection::Down),
            ("first\nsecond\nsecond\nthird\nfourth".into(), 14..18)
        );

        // Multi-line selection duplicates all spanned paragraphs.
        assert_eq!(
            apply_duplicate(source, 2..10, ParagraphDuplicateDirection::Up),
            ("first\nsecond\nfirst\nsecond\nthird\nfourth".into(), 2..10)
        );
        assert_eq!(
            apply_duplicate(source, 2..10, ParagraphDuplicateDirection::Down),
            ("first\nsecond\nfirst\nsecond\nthird\nfourth".into(), 15..23)
        );

        // Full-line selection including trailing newline targets only that paragraph.
        assert_eq!(
            apply_duplicate(source, 6..13, ParagraphDuplicateDirection::Up),
            ("first\nsecond\nsecond\nthird\nfourth".into(), 6..13)
        );
        assert_eq!(
            apply_duplicate(source, 6..13, ParagraphDuplicateDirection::Down),
            ("first\nsecond\nsecond\nthird\nfourth".into(), 13..20)
        );

        // Multi-line selection ending with an empty line duplicates both.
        let with_blank = "first\n\nthird";
        assert_eq!(
            apply_duplicate(with_blank, 0..7, ParagraphDuplicateDirection::Up),
            ("first\n\nfirst\n\nthird".into(), 0..7)
        );
        assert_eq!(
            apply_duplicate(with_blank, 0..7, ParagraphDuplicateDirection::Down),
            ("first\n\nfirst\n\nthird".into(), 7..14)
        );

        // Reversed range is normalized.
        assert_eq!(
            apply_duplicate(source, 11..7, ParagraphDuplicateDirection::Down),
            ("first\nsecond\nsecond\nthird\nfourth".into(), 14..18)
        );
    }

    #[test]
    fn duplicates_markdown_multibyte_and_crlf_and_rejects_invalid_ranges() {
        let md = "# 📝 **Heading**\nBody";
        let inside = md.find("Heading").unwrap() + 3;
        let line_shift = "# 📝 **Heading**\n".len();
        assert_eq!(
            apply_duplicate(md, inside..inside, ParagraphDuplicateDirection::Up),
            ("# 📝 **Heading**\n# 📝 **Heading**\nBody".into(), inside..inside)
        );
        assert_eq!(
            apply_duplicate(md, inside..inside, ParagraphDuplicateDirection::Down),
            (
                "# 📝 **Heading**\n# 📝 **Heading**\nBody".into(),
                (inside + line_shift)..(inside + line_shift)
            )
        );

        // CRLF line endings (middle, last, full-line selection, and caret between \r and \n).
        let crlf = "first\r\nsecond\r\nthird";
        assert_eq!(
            apply_duplicate(crlf, 9..9, ParagraphDuplicateDirection::Down),
            ("first\r\nsecond\r\nsecond\r\nthird".into(), 17..17)
        );
        assert_eq!(
            apply_duplicate(crlf, 17..17, ParagraphDuplicateDirection::Down),
            ("first\r\nsecond\r\nthird\r\nthird".into(), 24..24)
        );
        assert_eq!(
            apply_duplicate(crlf, 7..15, ParagraphDuplicateDirection::Up),
            ("first\r\nsecond\r\nsecond\r\nthird".into(), 7..15)
        );
        assert_eq!(
            apply_duplicate(crlf, 7..15, ParagraphDuplicateDirection::Down),
            ("first\r\nsecond\r\nsecond\r\nthird".into(), 15..23)
        );
        assert_eq!(
            apply_duplicate(crlf, 6..6, ParagraphDuplicateDirection::Up),
            ("first\r\nfirst\r\nsecond\r\nthird".into(), 5..5)
        );
        assert_eq!(
            apply_duplicate(crlf, 6..6, ParagraphDuplicateDirection::Down),
            ("first\r\nfirst\r\nsecond\r\nthird".into(), 12..12)
        );

        // Mixed line endings preserve the target paragraph's terminator.
        let mixed = "first\nsecond\r\nthird";
        assert_eq!(
            apply_duplicate(mixed, 6..14, ParagraphDuplicateDirection::Up),
            ("first\nsecond\r\nsecond\r\nthird".into(), 6..14)
        );
        assert_eq!(
            apply_duplicate(mixed, 6..14, ParagraphDuplicateDirection::Down),
            ("first\nsecond\r\nsecond\r\nthird".into(), 14..22)
        );

        // Standalone CR line endings.
        let cr = "first\rsecond";
        assert_eq!(
            apply_duplicate(cr, 2..2, ParagraphDuplicateDirection::Down),
            ("first\rfirst\rsecond".into(), 8..8)
        );

        // Out-of-bounds and non-char-boundary offsets return None.
        assert_eq!(
            duplicate_paragraph("📝 hi\nnext", 1..1, ParagraphDuplicateDirection::Down),
            None
        );
        assert_eq!(
            duplicate_paragraph("📝 hi\nnext", 0..100, ParagraphDuplicateDirection::Up),
            None
        );
    }
}
