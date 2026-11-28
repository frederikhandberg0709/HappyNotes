use std::ops::Range;

use crate::TextEdit;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum LineInsertPosition {
    Above,
    Below,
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
}
