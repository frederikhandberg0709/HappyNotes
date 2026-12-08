use std::ops::Range;

use crate::{
    apply_slash_command, document_spans,
    editing::detect_line_ending,
    formatting::{trim_block_markers, word_range_at},
    lists::{apply_replacements, list_toggle_target_lines, text_edit_from_diff},
    toggle_list, DocumentSpans, LinkSpan, ListKind, ListToggleKind, TextEdit,
};

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum BlockType {
    #[default]
    Paragraph,
    /// An ATX heading with its level.
    Heading(u8),
    Quote,
    BulletList,
    NumberedList,
    Checklist,
    /// Fenced code. Reported for the selection, but never a conversion target.
    Code,
    /// The selected lines have different types. Never a conversion target.
    Mixed,
}

/// Length of the `>` marker and its optional space at the start of `text`.
fn quote_marker_len(text: &str) -> Option<usize> {
    let indent = text.len() - text.trim_start_matches(' ').len();
    let rest = text[indent..].strip_prefix('>')?;
    (indent <= 3).then(|| indent + 1 + usize::from(rest.starts_with(' ')))
}

/// Level and marker length of an ATX heading at the start of `text`.
fn heading_marker(text: &str) -> Option<(u8, usize)> {
    let indent = text.len() - text.trim_start_matches(' ').len();
    let rest = text[indent..].trim_start_matches('#');
    let level = text.len() - indent - rest.len();
    if indent > 3 || !(1..=6).contains(&level) || !(rest.is_empty() || rest.starts_with([' ', '\t'])) {
        return None;
    }
    let content = rest.trim_start_matches([' ', '\t']);
    Some((level as u8, text.len() - content.len()))
}

fn overlaps_code(spans: &DocumentSpans, line: (usize, usize)) -> bool {
    spans
        .code_blocks
        .iter()
        .any(|block| block.source.start <= line.1 && line.0 < block.source.end)
}

pub(crate) fn block_type_at(
    source: &str,
    spans: &DocumentSpans,
    selection: &Range<usize>,
) -> BlockType {
    let mut types = list_toggle_target_lines(source, selection)
        .unwrap_or_default()
        .into_iter()
        .map(|(start, end)| {
            if overlaps_code(spans, (start, end)) {
                return BlockType::Code;
            }
            if let Some(item) = spans.list_items.iter().find(|item| item.line.start == start) {
                return match item.kind {
                    ListKind::Bullet { .. } => BlockType::BulletList,
                    ListKind::Ordered { .. } => BlockType::NumberedList,
                    ListKind::Task { .. } => BlockType::Checklist,
                };
            }
            let line = &source[start..end];
            if quote_marker_len(line).is_some() {
                BlockType::Quote
            } else if let Some((level, _)) = heading_marker(line) {
                BlockType::Heading(level)
            } else {
                BlockType::Paragraph
            }
        });
    let first = types.next().unwrap_or_default();
    if types.all(|block| block == first) {
        first
    } else {
        BlockType::Mixed
    }
}

/// Convert the current line, or every selected line, to `target`, replacing its current marker.
pub fn set_block_type(source: &str, selection: Range<usize>, target: BlockType) -> Option<TextEdit> {
    let lines = list_toggle_target_lines(source, &selection)?;
    let spans = document_spans(source);
    if block_type_at(source, &spans, &selection) == target
        || lines.iter().any(|&line| {
            overlaps_code(&spans, line)
                || spans
                    .tables
                    .iter()
                    .any(|table| table.source.start <= line.0 && line.0 < table.source.end)
        })
    {
        return None;
    }

    let (marker, list) = match target {
        BlockType::Paragraph => (String::new(), None),
        BlockType::Heading(level @ 1..=6) => ("#".repeat(level.into()) + " ", None),
        BlockType::Quote => ("> ".to_string(), None),
        BlockType::BulletList => (String::new(), Some(ListToggleKind::Bullet)),
        BlockType::NumberedList => (String::new(), Some(ListToggleKind::Ordered)),
        BlockType::Checklist => (String::new(), Some(ListToggleKind::Task)),
        BlockType::Heading(_) | BlockType::Code | BlockType::Mixed => return None,
    };

    let mut edits = Vec::new();
    for (start, end) in lines {
        let item = spans.list_items.iter().find(|item| item.line.start == start);
        // `toggle_list` converts list markers itself and keeps their nesting.
        let keeps_item = list.is_some() && item.is_some();
        let prefix_start = match item {
            Some(item) if keeps_item => item.prefix().end,
            _ => start,
        };
        let mut content = item.map_or(start, |item| item.prefix().end);
        while let Some(len) = quote_marker_len(&source[content..end]) {
            content += len;
        }
        if let Some((_, len)) = heading_marker(&source[content..end]) {
            content += len;
        }
        if prefix_start < content || !marker.is_empty() {
            edits.push((prefix_start..content, marker.clone()));
        }
        // Drop an optional closing `#` sequence along with the opening one.
        if let Some(closing) = spans
            .headings
            .iter()
            .find(|heading| start <= heading.source.start && heading.source.end <= end)
            .and_then(|heading| heading.markers.get(1))
            .filter(|closing| closing.start >= content)
        {
            edits.push((closing.clone(), String::new()));
        }
    }

    let (mut draft, mut selection) = apply_replacements(source, &edits, selection);
    if let Some(edit) = list.and_then(|kind| {
        // Toggling lines that already have the marker would remove it.
        let wanted = block_type_at(&draft, &document_spans(&draft), &selection) != target;
        wanted.then(|| toggle_list(&draft, selection.clone(), kind)).flatten()
    }) {
        draft = edit.apply(&draft);
        selection = edit.selection;
    }
    (draft != source).then(|| text_edit_from_diff(source, draft, selection))
}

/// Insert the block of a slash command below the line at the end of the selection,
/// or on that line when it is blank.
pub fn insert_block(source: &str, selection: Range<usize>, command: &str) -> Option<TextEdit> {
    let (line_start, line_end) = *list_toggle_target_lines(source, &(selection.end..selection.end))?.first()?;
    if overlaps_code(&document_spans(source), (line_start, line_end)) {
        return None;
    }
    let nl = detect_line_ending(source);
    let blank = source[line_start..line_end].trim().is_empty();
    let range = if blank { line_start..line_end } else { line_end..line_end };
    let prefix = if blank { String::new() } else { nl.repeat(2) };
    let after = &source[range.end..];
    // Keep following text from joining a callout or an image paragraph.
    let next_line = after
        .strip_prefix("\r\n")
        .or_else(|| after.strip_prefix(['\r', '\n']))
        .unwrap_or("");
    let next_has_text = !next_line.split(['\r', '\n']).next().unwrap_or("").trim().is_empty();
    let suffix = if matches!(command, "callout" | "image") && next_has_text { nl } else { "" };

    let before = format!("{}{prefix}", &source[..range.start]);
    let draft = format!("{before}/{suffix}{after}");
    let edit = apply_slash_command(&draft, before.len()..before.len() + 1, command)?;
    Some(TextEdit {
        range,
        replacement: format!("{prefix}{}{suffix}", edit.replacement),
        selection: edit.selection,
    })
}

pub(crate) fn link_at<'a>(spans: &'a DocumentSpans, selection: &Range<usize>) -> Option<&'a LinkSpan> {
    spans
        .links
        .iter()
        .find(|link| link.source.start <= selection.start && selection.end <= link.source.end && link.label != link.source)
}

/// Remove the link around the selection and keep its label, or turn the selection or the
/// word at the caret into a link and select the part left to fill in.
pub fn toggle_link(source: &str, selection: Range<usize>) -> Option<TextEdit> {
    source.get(selection.clone())?;
    let spans = document_spans(source);
    if let Some(link) = link_at(&spans, &selection) {
        let clamp = |pos: usize| {
            link.source.start + pos.clamp(link.label.start, link.label.end) - link.label.start
        };
        return Some(TextEdit {
            range: link.source.clone(),
            replacement: source[link.label.clone()].to_string(),
            selection: clamp(selection.start)..clamp(selection.end),
        });
    }

    let range = if selection.is_empty() {
        word_range_at(source, selection.start).unwrap_or(selection)
    } else {
        trim_block_markers(source, selection, &spans)?
    };
    let text = &source[range.clone()];
    if text.contains(['\r', '\n']) {
        return None;
    }
    let is_url = (text.starts_with("https://") || text.starts_with("http://"))
        && !text.contains(char::is_whitespace);
    let label = if text.is_empty() || is_url { "Link text" } else { text };
    let destination = if is_url { text } else { "https://" };
    let label_start = range.start + 1;
    let destination_start = label_start + label.len() + 2;
    Some(TextEdit {
        selection: if is_url {
            label_start..label_start + label.len()
        } else {
            destination_start..destination_start + destination.len()
        },
        replacement: format!("[{label}]({destination})"),
        range,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::active_formats;

    fn convert(source: &str, selection: Range<usize>, target: BlockType) -> String {
        set_block_type(source, selection, target).expect("expected edit").apply(source)
    }

    #[test]
    fn replaces_the_current_block_marker() {
        for (source, target, expected) in [
            ("word", BlockType::Heading(2), "## word"),
            ("# word", BlockType::Heading(3), "### word"),
            ("## word ##", BlockType::Paragraph, "word"),
            ("- [ ] word", BlockType::Heading(1), "# word"),
            ("# word", BlockType::BulletList, "- word"),
            ("> word", BlockType::Checklist, "- [ ] word"),
            ("- word", BlockType::NumberedList, "1. word"),
            ("- word", BlockType::Quote, "> word"),
            ("> # word", BlockType::Paragraph, "word"),
            ("", BlockType::Heading(1), "# "),
            ("#tag", BlockType::Quote, "> #tag"),
        ] {
            assert_eq!(convert(source, source.len()..source.len(), target), expected, "{source}");
        }
        assert!(set_block_type("# word", 3..3, BlockType::Heading(1)).is_none());
    }

    #[test]
    fn keeps_the_caret_in_the_text() {
        let edit = set_block_type("one\nt😀wo", 9..9, BlockType::Heading(2)).unwrap();
        assert_eq!(edit.apply("one\nt😀wo"), "one\n## t😀wo");
        assert_eq!(edit.selection, 12..12);
    }

    #[test]
    fn converts_selected_lines_and_skips_blank_ones() {
        assert_eq!(convert("# a\r\n\r\nb\r\n- c", 0..13, BlockType::BulletList), "- a\r\n\r\n- b\r\n- c");
        assert_eq!(convert("> a\n> b", 0..7, BlockType::Paragraph), "a\nb");
    }

    #[test]
    fn leaves_code_and_tables_alone() {
        let code = "```\n# code\n```";
        assert_eq!(active_formats(code, 6..6).block, BlockType::Code);
        assert!(set_block_type(code, 6..6, BlockType::Paragraph).is_none());
        assert!(insert_block(code, 6..6, "divider").is_none());
        assert!(set_block_type("| a |\n| --- |\n| b |", 2..2, BlockType::Quote).is_none());
    }

    #[test]
    fn reports_block_types() {
        for (source, expected) in [
            ("text", BlockType::Paragraph),
            ("### text", BlockType::Heading(3)),
            ("> text", BlockType::Quote),
            ("1. text", BlockType::NumberedList),
            ("# a\nb", BlockType::Mixed),
        ] {
            assert_eq!(active_formats(source, 0..source.len()).block, expected, "{source}");
        }
        assert_eq!(active_formats("```\na\n```\nafter", 12..12).block, BlockType::Paragraph);
    }

    #[test]
    fn inserts_blocks_without_splitting_the_line() {
        let insert = |source: &str, pos, command| {
            let edit = insert_block(source, pos..pos, command).unwrap();
            (edit.apply(source), edit.selection)
        };
        assert_eq!(insert("one two", 3, "divider").0, "one two\n\n---\n");
        assert_eq!(insert("one\nnext", 1, "image").0, "one\n\n![Alt text](image.png)\n\nnext");
        assert_eq!(insert("one\nnext", 1, "callout"), ("one\n\n> [!NOTE]\n> \n\nnext".into(), 17..17));
        assert_eq!(insert("", 0, "code"), ("```\n\n```".into(), 4..4));
        let (table, selection) = insert("one\nnext", 1, "table");
        assert!(table.starts_with("one\n\n| Column 1 |") && table.ends_with("|\n\nnext"));
        assert_eq!(&table[selection], "Column 1");
    }

    #[test]
    fn toggles_links() {
        let toggle = |source: &str, selection| {
            let edit = toggle_link(source, selection).unwrap();
            let result = edit.apply(source);
            let selected = result[edit.selection].to_string();
            (result, selected)
        };
        assert_eq!(toggle("a word", 3..3), ("a [word](https://)".into(), "https://".into()));
        assert_eq!(toggle("- item", 0..6), ("- [item](https://)".into(), "https://".into()));
        assert_eq!(toggle("", 0..0), ("[Link text](https://)".into(), "https://".into()));
        assert_eq!(
            toggle("https://a.b", 0..11),
            ("[Link text](https://a.b)".into(), "Link text".into())
        );
        assert_eq!(toggle("a [word](https://a.b)", 3..7), ("a word".into(), "word".into()));
        assert!(active_formats("a [word](https://a.b)", 4..4).link);
    }
}
