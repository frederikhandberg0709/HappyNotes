use std::ops::Range;

use crate::TextEdit;

/// The characters that open the note link picker.
pub const NOTE_LINK_TRIGGER: &str = "[[";

/// Format a Markdown link destination so it round-trips through the parser.
///
/// Destinations with whitespace or characters that would end or confuse the link are
/// percent-encoded where needed and wrapped in angle brackets.
pub fn markdown_destination(destination: &str) -> String {
    let needs_angle_brackets = destination.is_empty()
        || destination.chars().any(|c| {
            c.is_whitespace() || c.is_control() || matches!(c, '(' | ')' | '<' | '>' | '#' | '%' | '&')
        });
    if !needs_angle_brackets {
        return destination.to_string();
    }

    let mut encoded = String::with_capacity(destination.len() + 8);
    for ch in destination.chars() {
        match ch {
            '%' => encoded.push_str("%25"),
            '#' => encoded.push_str("%23"),
            '&' => encoded.push_str("%26"),
            '<' => encoded.push_str("%3C"),
            '>' => encoded.push_str("%3E"),
            ' ' => encoded.push_str("%20"),
            _ => encoded.push(ch),
        }
    }
    format!("<{encoded}>")
}

/// Escape text so it stays literal inside a Markdown link label.
pub fn escape_link_label(label: &str) -> String {
    let mut escaped = String::with_capacity(label.len());
    for ch in label.chars() {
        match ch {
            '\r' | '\n' | '\t' => escaped.push(' '),
            // Escape only what would end the label or start code or emphasis.
            '\\' | '[' | ']' | '*' | '`' => {
                escaped.push('\\');
                escaped.push(ch);
            }
            _ => escaped.push(ch),
        }
    }
    escaped.trim().to_string()
}

/// Format a standard Markdown link `[label](destination)`.
pub fn format_markdown_link(label: &str, destination: &str) -> String {
    format!(
        "[{}]({})",
        escape_link_label(label),
        markdown_destination(destination)
    )
}

/// Replace the active `[[query` in `range` with a Markdown link to a note.
///
/// A closing `]]` typed directly after the query is consumed as well. The caret lands
/// after the inserted link.
pub fn insert_note_link(
    source: &str,
    range: Range<usize>,
    label: &str,
    destination: &str,
) -> Option<TextEdit> {
    let query = source.get(range.clone())?.strip_prefix(NOTE_LINK_TRIGGER)?;
    if query.contains(['\r', '\n', ']']) {
        return None;
    }
    let mut range = range;
    if source[range.end..].starts_with("]]") {
        range.end += 2;
    }
    let label = if label.trim().is_empty() { destination } else { label };
    let replacement = format_markdown_link(label, destination);
    let caret = range.start + replacement.len();
    Some(TextEdit {
        range,
        replacement,
        selection: caret..caret,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::document_spans;

    fn apply(source: &str, range: Range<usize>, label: &str, destination: &str) -> (String, usize) {
        let edit = insert_note_link(source, range, label, destination).unwrap();
        let caret = edit.selection.start;
        (edit.apply(source), caret)
    }

    #[test]
    fn replaces_trigger_with_relative_markdown_link() {
        let (result, caret) = apply("See [[arch", 4..10, "Architecture", "docs/Architecture.md");
        assert_eq!(result, "See [Architecture](docs/Architecture.md)");
        assert_eq!(caret, result.len());
    }

    #[test]
    fn consumes_typed_closing_brackets_and_keeps_suffix() {
        let (result, caret) = apply("a [[x]] b", 2..5, "Note", "Note.md");
        assert_eq!(result, "a [Note](Note.md) b");
        assert_eq!(&result[caret..], " b");
    }

    #[test]
    fn encodes_destinations_with_spaces_and_escapes_labels() {
        let (result, _) = apply("[[", 0..2, "My [draft] *note*", "../Meeting notes/Q1 #2.md");
        assert_eq!(
            result,
            r"[My \[draft\] \*note\*](<../Meeting%20notes/Q1%20%232.md>)"
        );
        let spans = document_spans(&result);
        assert_eq!(spans.links.len(), 1);
    }

    #[test]
    fn rejects_ranges_without_trigger_or_spanning_lines() {
        assert!(insert_note_link("[x", 0..2, "a", "a.md").is_none());
        assert!(insert_note_link("[[a\nb", 0..5, "a", "a.md").is_none());
        assert!(insert_note_link("[[a]b", 0..4, "a", "a.md").is_none());
    }

    #[test]
    fn falls_back_to_destination_for_empty_label() {
        let (result, _) = apply("[[", 0..2, "  ", "a.md");
        assert_eq!(result, "[a.md](a.md)");
    }
}
