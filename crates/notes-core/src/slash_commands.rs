use std::ops::Range;

use crate::{editing::detect_line_ending, insert_code_block, insert_table, TextEdit};

/// Replace the active slash query and place the caret or selection in the inserted Markdown.
pub fn apply_slash_command(source: &str, range: Range<usize>, command: &str) -> Option<TextEdit> {
    let query = source.get(range.clone())?.strip_prefix('/')?;
    let before = &source[..range.start];
    let after = &source[range.end..];
    if (!before.is_empty() && !before.ends_with([' ', '\r', '\n']))
        || query
            .chars()
            .any(|c| c == '/' || (c.is_whitespace() && c != ' '))
    {
        return None;
    }

    if matches!(command, "code" | "table") {
        // Generate the block in its final context, but keep the query in the edit's undo range.
        let context = format!("{before}{after}");
        let caret = range.start..range.start;
        let mut edit = if command == "code" {
            insert_code_block(&context, caret, "")
        } else {
            insert_table(&context, caret, 3, 2)
        }?;
        edit.range = range;
        return Some(edit);
    }

    let nl = detect_line_ending(source);
    let block_prefix = if before.is_empty() || before.ends_with(['\r', '\n']) {
        ""
    } else {
        nl
    };
    let (replacement, selection) = match command {
        "image" | "link" => {
            let (label, destination) = if command == "image" {
                ("![Alt text](", "image.png")
            } else {
                ("[Link text](", "https://")
            };
            (
                format!("{label}{destination})"),
                label.len()..label.len() + destination.len(),
            )
        }
        // Open the note link picker, which completes `[[` into a Markdown link.
        "note" => (crate::NOTE_LINK_TRIGGER.to_string(), 2..2),
        "divider" => {
            // Separate the rule from preceding prose so it cannot become a Setext heading.
            let previous_line = before
                .strip_suffix("\r\n")
                .or_else(|| before.strip_suffix(['\r', '\n']))
                .unwrap_or(before)
                .rsplit(['\r', '\n'])
                .next()
                .unwrap_or("");
            let separator = if previous_line.trim().is_empty() {
                ""
            } else {
                nl
            };
            let following_break = if after.starts_with("\r\n") {
                2
            } else {
                usize::from(after.starts_with(['\r', '\n']))
            };
            let suffix = if following_break == 0 { nl } else { "" };
            let rule = format!("{block_prefix}{separator}---{suffix}");
            let caret = rule.len() + following_break;
            (rule, caret..caret)
        }
        _ => {
            let marker = match command {
                "h1" => "# ",
                "h2" => "## ",
                "h3" => "### ",
                "bullet" => "- ",
                "numbered" => "1. ",
                "task" => "- [ ] ",
                "quote" => "> ",
                "callout" => &format!("> [!NOTE]{nl}> "),
                _ => return None,
            };
            let block = format!("{block_prefix}{marker}");
            let caret = block.len();
            (block, caret..caret)
        }
    };

    Some(TextEdit {
        selection: range.start + selection.start..range.start + selection.end,
        range,
        replacement,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn block_inserts_after_prose_and_rule_does_not_turn_prose_into_a_heading() {
        let source = "😀 words /h2rest";
        let start = source.find('/').unwrap();
        let heading = apply_slash_command(source, start..start + 3, "h2").unwrap();
        assert_eq!(heading.apply(source), "😀 words \n## rest");
        assert_eq!(heading.selection, start + 4..start + 4);

        let source = "Paragraph\r\n/hr\r\nNext";
        let rule = apply_slash_command(source, 11..14, "divider").unwrap();
        let updated = rule.apply(source);
        assert_eq!(updated, "Paragraph\r\n\r\n---\r\nNext");
        assert_eq!(&updated[rule.selection.start..], "Next");
    }

    #[test]
    fn templates_replace_the_query_and_select_their_editable_content() {
        let source = "Prose /link suffix";
        let link = apply_slash_command(source, 6..11, "link").unwrap();
        let updated = link.apply(source);
        assert_eq!(updated, "Prose [Link text](https://) suffix");
        assert_eq!(&updated[link.selection], "https://");

        let note = apply_slash_command(source, 6..11, "note").unwrap();
        let updated = note.apply(source);
        assert_eq!(updated, "Prose [[ suffix");
        assert_eq!(note.selection, 8..8);

        let code = apply_slash_command("/code", 0..5, "code").unwrap();
        assert_eq!(code.apply("/code"), "```\n\n```");
        assert_eq!(code.selection, 4..4);

        let image = apply_slash_command("/img", 0..4, "image").unwrap();
        let updated = image.apply("/img");
        assert_eq!(updated, "![Alt text](image.png)");
        assert_eq!(&updated[image.selection], "image.png");

        let table = apply_slash_command("/table", 0..6, "table").unwrap();
        assert_eq!(table.range, 0..6);
        let updated = table.apply("/table");
        assert_eq!(&updated[table.selection], "Column 1");
    }
}
