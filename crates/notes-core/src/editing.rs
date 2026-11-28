use std::ops::Range;

use crate::{document_spans, formatting::is_word_char, InlineKind, TextEdit};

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
    let current = normalize_range(source, current_selection)?;
    let formatted = formatted_selection.and_then(|range| normalize_range(source, range));

    match target {
        ContextMenuTarget::EmptySpace(pos) => {
            if !is_valid_offset(source, pos) {
                return None;
            }
            if !current.is_empty() && empty_space_inside_selection(source, &current, pos) {
                return Some(current);
            }
            let hidden = hidden_markers(source, formatted.as_ref());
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

            let hidden = hidden_markers(source, formatted.as_ref());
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

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct CutEdit {
    pub edit: TextEdit,
    pub clipboard: String,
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
}
