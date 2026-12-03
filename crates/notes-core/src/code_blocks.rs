use std::ops::Range;

use pulldown_cmark::{CodeBlockKind, Event, Options, Parser, Tag, TagEnd};

use crate::{
    document_spans, range_is_active,
    syntax::{canonical_language_id, language_display_name},
    TextEdit,
};

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct CodeBlockSpan {
    /// Full fenced code block range excluding trailing line break after the closing fence.
    pub source: Range<usize>,
    /// Opening fence line range (excluding its line break), e.g. `` ```rust ``.
    pub opening_fence_line: Range<usize>,
    /// Opening fence marker characters including up to 3 leading spaces, e.g. `` ``` `` or `~~~`.
    pub opening_fence: Range<usize>,
    /// Byte range of the first info-string token (the language tag), or an empty range
    /// immediately after `opening_fence` when no language is specified.
    pub language_range: Range<usize>,
    /// Raw language token (e.g. `"rust"`, `"py"`, `""` if unspecified).
    pub language: String,
    /// Code body byte range between the opening fence line break and the closing fence line
    /// (excluding the line break right before the closing fence). Empty when there are no body lines.
    pub content: Range<usize>,
    /// Closing fence line range (excluding its line break), if the block is closed.
    pub closing_fence_line: Option<Range<usize>>,
    /// The fence character (`b'`'` or `b'~'`).
    pub fence_char: u8,
    /// Number of fence characters in the opening fence (>= 3).
    pub fence_len: usize,
}

impl CodeBlockSpan {
    pub fn is_active(&self, selection: &Range<usize>) -> bool {
        range_is_active(&self.source, selection)
    }

    pub fn is_opening_fence_active(&self, selection: &Range<usize>) -> bool {
        range_is_active(&self.opening_fence_line, selection)
    }

    pub fn is_closing_fence_active(&self, selection: &Range<usize>) -> bool {
        self.closing_fence_line
            .as_ref()
            .is_some_and(|line| range_is_active(line, selection))
    }

    pub fn display_language(&self) -> String {
        language_display_name(&self.language)
    }

    pub fn canonical_language(&self) -> String {
        canonical_language_id(&self.language)
    }

    pub fn code_text<'a>(&self, source: &'a str) -> &'a str {
        source.get(self.content.clone()).unwrap_or("")
    }
}

pub struct CodePreviewBlock {
    pub source: Range<usize>,
    pub language: String,
    pub code: String,
}

/// Read top-level fenced and indented code blocks with Markdown indentation removed.
pub fn code_preview_blocks(source: &str) -> Vec<CodePreviewBlock> {
    let mut blocks = Vec::new();
    let mut current: Option<CodePreviewBlock> = None;
    let mut depth = 0;
    let parser = Parser::new_ext(source, Options::ENABLE_TABLES | Options::ENABLE_MATH);
    for (event, range) in parser.into_offset_iter() {
        match event {
            Event::Start(tag) => {
                if let Tag::CodeBlock(kind) = tag {
                    if depth == 0 {
                        let language = match kind {
                            CodeBlockKind::Fenced(info) => {
                                info.split_whitespace().next().unwrap_or("").to_owned()
                            }
                            CodeBlockKind::Indented => String::new(),
                        };
                        current = Some(CodePreviewBlock {
                            source: range,
                            language,
                            code: String::new(),
                        });
                    }
                }
                depth += 1;
            }
            Event::End(tag) => {
                depth -= 1;
                if tag == TagEnd::CodeBlock {
                    if let Some(mut block) = current.take() {
                        if block.code.ends_with('\n') {
                            block.code.pop();
                        }
                        blocks.push(block);
                    }
                }
            }
            Event::Text(text) => {
                if let Some(block) = &mut current {
                    block.code.push_str(&text);
                }
            }
            _ => {}
        }
    }
    blocks
}

/// Parse exact fence, language, and content ranges from a fenced `Tag::CodeBlock` byte range.
pub(crate) fn parse_code_block_span(source: &str, range: Range<usize>) -> Option<CodeBlockSpan> {
    if range.start >= range.end || range.end > source.len() {
        return None;
    }

    // Trim a single trailing line break that pulldown-cmark includes after a closed fence.
    let mut block_end = range.end;
    let slice = &source[range.start..block_end];
    if slice.ends_with("\r\n") {
        block_end -= 2;
    } else if slice.ends_with('\n') || slice.ends_with('\r') {
        block_end -= 1;
    }

    let first_line_break = find_line_break(source, range.start, block_end);
    let opening_line_end = first_line_break.map_or(block_end, |(pos, _)| pos);
    let opening_line = &source[range.start..opening_line_end];

    let leading_spaces = opening_line
        .bytes()
        .take_while(|&b| b == b' ')
        .count();
    if leading_spaces > 3 {
        return None;
    }
    let after_indent = &opening_line[leading_spaces..];
    let fence_char = *after_indent.as_bytes().first()?;
    if !matches!(fence_char, b'`' | b'~') {
        return None;
    }
    let fence_len = after_indent
        .bytes()
        .take_while(|&b| b == fence_char)
        .count();
    if fence_len < 3 {
        return None;
    }

    let opening_fence_end = range.start + leading_spaces + fence_len;
    let info_raw = &source[opening_fence_end..opening_line_end];
    let ws_before_lang = info_raw
        .bytes()
        .take_while(|&b| b == b' ' || b == b'\t')
        .count();
    let after_ws = &info_raw[ws_before_lang..];
    let lang_len = after_ws
        .bytes()
        .take_while(|&b| !matches!(b, b' ' | b'\t'))
        .count();

    let (language_range, language) = if lang_len > 0 {
        let lang_start = opening_fence_end + ws_before_lang;
        let lang_end = lang_start + lang_len;
        (lang_start..lang_end, source[lang_start..lang_end].to_string())
    } else {
        (opening_fence_end..opening_fence_end, String::new())
    };

    let Some((_, opening_break_len)) = first_line_break else {
        // Single-line unclosed opening fence (e.g. "```rust" with no trailing newline).
        return Some(CodeBlockSpan {
            source: range.start..opening_line_end,
            opening_fence_line: range.start..opening_line_end,
            opening_fence: range.start..opening_fence_end,
            language_range,
            language,
            content: opening_line_end..opening_line_end,
            closing_fence_line: None,
            fence_char,
            fence_len,
        });
    };

    let body_start = opening_line_end + opening_break_len;

    // Check if the final line inside `body_start..block_end` is a valid CommonMark closing fence.
    let last_line_start = rfind_line_start(source, body_start, block_end);
    let last_line = &source[last_line_start..block_end];
    let is_closing_fence = is_valid_closing_fence(last_line, fence_char, fence_len);

    if is_closing_fence {
        let closing_fence_line = last_line_start..block_end;
        let content_end = if last_line_start > body_start {
            strip_single_preceding_line_break(source, body_start, last_line_start)
        } else {
            body_start
        };
        Some(CodeBlockSpan {
            source: range.start..block_end,
            opening_fence_line: range.start..opening_line_end,
            opening_fence: range.start..opening_fence_end,
            language_range,
            language,
            content: body_start..content_end,
            closing_fence_line: Some(closing_fence_line),
            fence_char,
            fence_len,
        })
    } else {
        // Unclosed fenced code block extending to EOF (or end of container).
        Some(CodeBlockSpan {
            source: range.start..block_end,
            opening_fence_line: range.start..opening_line_end,
            opening_fence: range.start..opening_fence_end,
            language_range,
            language,
            content: body_start..block_end,
            closing_fence_line: None,
            fence_char,
            fence_len,
        })
    }
}

fn is_valid_closing_fence(line: &str, fence_char: u8, min_len: usize) -> bool {
    let leading_spaces = line.bytes().take_while(|&b| b == b' ').count();
    if leading_spaces > 3 {
        return false;
    }
    let after_indent = &line[leading_spaces..];
    let count = after_indent
        .bytes()
        .take_while(|&b| b == fence_char)
        .count();
    if count < min_len {
        return false;
    }
    after_indent[count..]
        .bytes()
        .all(|b| b == b' ' || b == b'\t')
}

fn find_line_break(source: &str, start: usize, end: usize) -> Option<(usize, usize)> {
    let bytes = source.as_bytes();
    let mut i = start;
    while i < end {
        if bytes[i] == b'\r' {
            let len = if i + 1 < end && bytes[i + 1] == b'\n' {
                2
            } else {
                1
            };
            return Some((i, len));
        }
        if bytes[i] == b'\n' {
            return Some((i, 1));
        }
        i += 1;
    }
    None
}

fn rfind_line_start(source: &str, floor: usize, end: usize) -> usize {
    let bytes = source.as_bytes();
    let mut i = end;
    while i > floor {
        if matches!(bytes[i - 1], b'\n' | b'\r') {
            return i;
        }
        i -= 1;
    }
    floor
}

fn strip_single_preceding_line_break(source: &str, floor: usize, pos: usize) -> usize {
    let bytes = source.as_bytes();
    if pos > floor && bytes[pos - 1] == b'\n' {
        if pos - 1 > floor && bytes[pos - 2] == b'\r' {
            return pos - 2;
        }
        return pos - 1;
    }
    if pos > floor && bytes[pos - 1] == b'\r' {
        return pos - 1;
    }
    pos
}

/// Update the programming language on the opening fence of the code block starting at
/// (or containing) `block_start`, preserving any extra info-string metadata and adjusting
/// `current_selection` for the byte-length change.
pub fn set_code_block_language(
    source: &str,
    block_start: usize,
    language: &str,
    current_selection: Range<usize>,
) -> Option<TextEdit> {
    if block_start > source.len() || !source.is_char_boundary(block_start) {
        return None;
    }

    let spans = document_spans(source);
    let block = spans
        .code_blocks
        .iter()
        .find(|cb| cb.source.start == block_start)
        .or_else(|| {
            spans
                .code_blocks
                .iter()
                .find(|cb| cb.source.start <= block_start && block_start <= cb.source.end)
        })?;

    // Sanitize the target language token (strip whitespace and fence backticks).
    let cleaned: String = language
        .trim()
        .chars()
        .filter(|c| !c.is_whitespace() && *c != '`')
        .collect();

    if block.language == cleaned {
        return None;
    }

    let (edit_range, replacement) = if cleaned.is_empty() {
        let trailing = &source[block.language_range.end..block.opening_fence_line.end];
        if trailing.trim().is_empty() {
            // Remove language and any padding spaces after the opening fence: "```  rust " -> "```"
            (block.opening_fence.end..block.opening_fence_line.end, String::new())
        } else {
            // Preserve trailing metadata separated from the fence: "```rust title=foo" -> "``` title=foo"
            (block.language_range.clone(), String::new())
        }
    } else if block.language_range.is_empty() {
        let trailing = &source[block.opening_fence.end..block.opening_fence_line.end];
        if trailing.trim().is_empty() {
            (block.opening_fence.end..block.opening_fence_line.end, cleaned)
        } else {
            (
                block.opening_fence.end..block.opening_fence.end,
                format!("{cleaned} "),
            )
        }
    } else {
        (block.language_range.clone(), cleaned)
    };

    let adjusted_selection = adjust_selection_for_edit(&current_selection, &edit_range, replacement.len(), source.len());

    Some(TextEdit {
        range: edit_range,
        replacement,
        selection: adjusted_selection,
    })
}

fn adjust_selection_for_edit(
    selection: &Range<usize>,
    edit_range: &Range<usize>,
    replacement_len: usize,
    source_len: usize,
) -> Range<usize> {
    let norm_start = selection.start.min(selection.end).min(source_len);
    let norm_end = selection.start.max(selection.end).min(source_len);
    let map_offset = |pos: usize| -> usize {
        if pos <= edit_range.start {
            pos
        } else if pos >= edit_range.end {
            pos + replacement_len - edit_range.len()
        } else {
            edit_range.start + replacement_len
        }
    };
    let s = map_offset(norm_start);
    let e = map_offset(norm_end).max(s);
    s..e
}

/// Insert a fenced code block at `selection`, wrapping any selected text.
pub fn insert_code_block(
    source: &str,
    selection: Range<usize>,
    language: &str,
) -> Option<TextEdit> {
    if selection.start > selection.end
        || selection.end > source.len()
        || !source.is_char_boundary(selection.start)
        || !source.is_char_boundary(selection.end)
    {
        return None;
    }

    let nl = detect_line_ending(source);
    let lang: String = language
        .trim()
        .chars()
        .filter(|c| !c.is_whitespace() && *c != '`')
        .collect();

    let needs_leading_nl = selection.start > 0
        && !matches!(source.as_bytes()[selection.start - 1], b'\n' | b'\r');
    let needs_trailing_nl = selection.end < source.len()
        && !matches!(source.as_bytes()[selection.end], b'\n' | b'\r');

    let prefix = if needs_leading_nl { nl } else { "" };
    let suffix = if needs_trailing_nl { nl } else { "" };
    let selected = &source[selection.clone()];

    // Choose a fence longer than any run of backticks inside the selected text.
    let fence_len = max_backtick_run(selected).max(2) + 1;
    let fence: String = "`".repeat(fence_len);

    let opening = format!("{prefix}{fence}{lang}{nl}");
    let caret_start = selection.start + opening.len();

    let (replacement, new_selection) = if selected.is_empty() {
        let rep = format!("{opening}{nl}{fence}{suffix}");
        (rep, caret_start..caret_start)
    } else {
        let trimmed_body = selected.trim_end_matches(['\r', '\n']);
        let rep = format!("{opening}{trimmed_body}{nl}{fence}{suffix}");
        let caret_end = caret_start + trimmed_body.len();
        (rep, caret_start..caret_end)
    };

    Some(TextEdit {
        range: selection,
        replacement,
        selection: new_selection,
    })
}

/// Handle `Enter` inside a fenced code block:
/// - Pressing Enter at the end of an unclosed empty opening fence auto-inserts the closing fence.
/// - Pressing Enter on an indented body line preserves that line's leading indentation.
pub fn code_block_enter(source: &str, selection: Range<usize>) -> Option<TextEdit> {
    if selection.start > selection.end
        || selection.end > source.len()
        || !source.is_char_boundary(selection.start)
        || !source.is_char_boundary(selection.end)
    {
        return None;
    }

    let spans = document_spans(source);
    let block = spans
        .code_blocks
        .iter()
        .find(|cb| cb.source.start <= selection.start && selection.end <= cb.source.end)?;

    let nl = detect_line_ending(source);

    // Case 1: Caret at the end of a fresh unclosed opening fence line with no body text yet.
    if selection.is_empty()
        && block.closing_fence_line.is_none()
        && block.content.is_empty()
        && selection.start == block.opening_fence_line.end
    {
        let indent_len = source[block.opening_fence_line.clone()]
            .bytes()
            .take_while(|&b| b == b' ')
            .count();
        let fence_indent = &source[block.opening_fence_line.start..block.opening_fence_line.start + indent_len];
        let fence_char = char::from(block.fence_char);
        let fence: String = std::iter::repeat_n(fence_char, block.fence_len).collect();
        let replacement = format!("{nl}{nl}{fence_indent}{fence}");
        let caret = selection.start + nl.len();
        return Some(TextEdit {
            range: selection,
            replacement,
            selection: caret..caret,
        });
    }

    // Case 2: Selection strictly inside code body (not on opening or closing fence lines).
    if selection.start <= block.opening_fence_line.end {
        return None;
    }
    if let Some(closing) = &block.closing_fence_line {
        if selection.end >= closing.start {
            return None;
        }
    }

    let line_start = line_start_offset(source, selection.start);
    let leading_ws_len = source[line_start..selection.start]
        .bytes()
        .take_while(|&b| b == b' ' || b == b'\t')
        .count();
    if leading_ws_len == 0 {
        return None;
    }
    let indent = &source[line_start..line_start + leading_ws_len];
    let replacement = format!("{nl}{indent}");
    let caret = selection.start + replacement.len();
    Some(TextEdit {
        range: selection,
        replacement,
        selection: caret..caret,
    })
}

/// Handle `Tab` / `Shift+Tab` inside a fenced code block's body (4-space indentation).
pub fn code_block_tab(
    source: &str,
    selection: Range<usize>,
    backwards: bool,
) -> Option<TextEdit> {
    if selection.start > selection.end
        || selection.end > source.len()
        || !source.is_char_boundary(selection.start)
        || !source.is_char_boundary(selection.end)
    {
        return None;
    }

    let spans = document_spans(source);
    let block = spans
        .code_blocks
        .iter()
        .find(|cb| cb.source.start <= selection.start && selection.end <= cb.source.end)?;

    // Only intercept Tab inside body lines, not on opening/closing fence lines.
    if selection.start <= block.opening_fence_line.end {
        return None;
    }
    if let Some(closing) = &block.closing_fence_line {
        if selection.end >= closing.start {
            return None;
        }
    }

    const TAB_SPACES: &str = "    ";

    if !backwards && selection.is_empty() {
        let caret = selection.start + TAB_SPACES.len();
        return Some(TextEdit {
            range: selection,
            replacement: TAB_SPACES.to_string(),
            selection: caret..caret,
        });
    }

    let first_line_start = line_start_offset(source, selection.start);
    let effective_end = if !selection.is_empty()
        && selection.end > first_line_start
        && matches!(source.as_bytes()[selection.end - 1], b'\n' | b'\r')
    {
        selection.end - 1
    } else {
        selection.end
    };
    let last_line_end = line_end_offset(source, effective_end);
    let region = first_line_start..last_line_end;
    let slice = &source[region.clone()];

    let mut replacement = String::with_capacity(slice.len() + 16);
    let mut new_sel_start = selection.start;
    let mut new_sel_end = selection.end;
    let mut offset = first_line_start;
    let mut any_changed = false;

    for (line_idx, raw_line) in slice.split_inclusive('\n').enumerate() {
        let line_end = offset + raw_line.len();
        if !backwards {
            replacement.push_str(TAB_SPACES);
            replacement.push_str(raw_line);
            any_changed = true;
            if line_idx == 0 {
                new_sel_start += TAB_SPACES.len();
            }
            new_sel_end += TAB_SPACES.len();
        } else {
            let remove_len = if raw_line.starts_with('\t') {
                1
            } else {
                raw_line
                    .bytes()
                    .take(TAB_SPACES.len())
                    .take_while(|&b| b == b' ')
                    .count()
            };
            if remove_len > 0 {
                any_changed = true;
                replacement.push_str(&raw_line[remove_len..]);
                if line_idx == 0 {
                    let delta = remove_len.min(selection.start.saturating_sub(offset));
                    new_sel_start = new_sel_start.saturating_sub(delta);
                }
                let end_delta = remove_len.min(selection.end.saturating_sub(offset));
                new_sel_end = new_sel_end.saturating_sub(end_delta);
            } else {
                replacement.push_str(raw_line);
            }
        }
        offset = line_end;
    }

    if !any_changed {
        // Still consume Shift+Tab as a no-op edit preserving caret so focus doesn't leave editor.
        return Some(TextEdit {
            range: selection.start..selection.start,
            replacement: String::new(),
            selection,
        });
    }

    let new_sel_end = new_sel_end.max(new_sel_start);
    Some(TextEdit {
        range: region,
        replacement,
        selection: new_sel_start..new_sel_end,
    })
}

fn max_backtick_run(text: &str) -> usize {
    let mut max_run = 0usize;
    let mut run = 0usize;
    for b in text.bytes() {
        if b == b'`' {
            run += 1;
            max_run = max_run.max(run);
        } else {
            run = 0;
        }
    }
    max_run
}

fn line_start_offset(source: &str, pos: usize) -> usize {
    let bytes = source.as_bytes();
    let mut i = pos;
    while i > 0 {
        if matches!(bytes[i - 1], b'\n' | b'\r') {
            return i;
        }
        i -= 1;
    }
    0
}

fn line_end_offset(source: &str, pos: usize) -> usize {
    let bytes = source.as_bytes();
    let mut i = pos;
    while i < bytes.len() {
        if matches!(bytes[i], b'\n' | b'\r') {
            return i;
        }
        i += 1;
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

    #[test]
    fn preview_blocks_keep_top_level_code_and_strip_markdown_indentation() {
        let source = "Intro\r\n\r\n~~~rs title=demo\r\n  let x = 1;\r\n~~~\r\n\r\n    plain\r\n\r\n> ```js\r\n> nested\r\n> ```";
        let blocks = code_preview_blocks(source);
        assert_eq!(blocks.len(), 2);
        assert_eq!(blocks[0].language, "rs");
        assert_eq!(blocks[0].code, "  let x = 1;");
        assert!(source[blocks[0].source.clone()].starts_with("~~~rs"));
        assert_eq!(blocks[1].language, "");
        assert_eq!(blocks[1].code, "plain");
    }

    #[test]
    fn parses_closed_unclosed_tilde_and_empty_code_blocks() {
        let source = "Intro\n\n```rust\nfn main() {}\n```\n\n~~~py title=\"a\"\nprint(1)\n~~~\n\n```js\nconst x = 1;";
        let spans = document_spans(source);
        assert_eq!(spans.code_blocks.len(), 3);

        let first = &spans.code_blocks[0];
        assert_eq!(&source[first.source.clone()], "```rust\nfn main() {}\n```");
        assert_eq!(&source[first.opening_fence_line.clone()], "```rust");
        assert_eq!(&source[first.language_range.clone()], "rust");
        assert_eq!(first.language, "rust");
        assert_eq!(first.display_language(), "Rust");
        assert_eq!(first.code_text(source), "fn main() {}");
        assert_eq!(
            first.closing_fence_line.clone().map(|r| &source[r]),
            Some("```")
        );

        let second = &spans.code_blocks[1];
        assert_eq!(second.fence_char, b'~');
        assert_eq!(second.language, "py");
        assert_eq!(second.display_language(), "Python");
        assert_eq!(second.canonical_language(), "python");
        assert_eq!(second.code_text(source), "print(1)");

        let third = &spans.code_blocks[2];
        assert_eq!(third.language, "js");
        assert_eq!(third.display_language(), "JavaScript");
        assert_eq!(third.code_text(source), "const x = 1;");
        assert_eq!(third.closing_fence_line, None);
    }

    #[test]
    fn updates_code_block_language_preserving_metadata_and_caret() {
        let source = "```rust title=\"demo\"\nfn main() {}\n```";
        let caret_in_body = source.find("main").unwrap();
        let edit = set_code_block_language(source, 0, "python", caret_in_body..caret_in_body)
            .expect("expected edit");
        let updated = edit.apply(source);
        assert_eq!(updated, "```python title=\"demo\"\nfn main() {}\n```");
        assert_eq!(&updated[edit.selection.start..edit.selection.start + 4], "main");

        // Switching to Plain Text removes language while preserving metadata.
        let edit2 = set_code_block_language(&updated, 0, "", edit.selection.clone())
            .expect("expected edit");
        let plain = edit2.apply(&updated);
        assert_eq!(plain, "``` title=\"demo\"\nfn main() {}\n```");

        // On a plain fence without metadata, setting and clearing stays clean.
        let simple = "```\nhello\n```";
        let e1 = set_code_block_language(simple, 0, "ts", 5..5).unwrap();
        let with_ts = e1.apply(simple);
        assert_eq!(with_ts, "```ts\nhello\n```");
        assert_eq!(set_code_block_language(&with_ts, 0, "ts", 7..7), None);

        let e2 = set_code_block_language(&with_ts, 0, "", 7..7).unwrap();
        assert_eq!(e2.apply(&with_ts), "```\nhello\n```");
    }

    #[test]
    fn inserts_code_block_empty_and_wrapping_selection_with_crlf() {
        let edit = insert_code_block("Hello", 5..5, "rust").unwrap();
        assert_eq!(edit.apply("Hello"), "Hello\n```rust\n\n```");
        assert_eq!(edit.selection, 14..14);

        let crlf = "line1\r\nlet x = 1;\r\nline3";
        let sel_start = crlf.find("let").unwrap();
        let sel_end = sel_start + "let x = 1;".len();
        let wrap = insert_code_block(crlf, sel_start..sel_end, "").unwrap();
        assert_eq!(wrap.apply(crlf), "line1\r\n```\r\nlet x = 1;\r\n```\r\nline3");
    }

    #[test]
    fn enter_auto_closes_empty_fence_and_auto_indents_body_lines() {
        let fresh = "```rust";
        let edit = code_block_enter(fresh, fresh.len()..fresh.len()).unwrap();
        assert_eq!(edit.apply(fresh), "```rust\n\n```");
        assert_eq!(edit.selection, 8..8);

        let body = "```rust\n    let x = 1;\n```";
        let pos = body.find(';').unwrap() + 1;
        let indent_edit = code_block_enter(body, pos..pos).unwrap();
        assert_eq!(indent_edit.apply(body), "```rust\n    let x = 1;\n    \n```");
        assert_eq!(indent_edit.selection, pos + 5..pos + 5);
    }

    #[test]
    fn tab_and_shift_tab_indent_and_outdent_code_block_lines() {
        let source = "```py\nx = 1\ny = 2\n```";
        let x_pos = source.find('x').unwrap();
        let y_end = source.find('2').unwrap() + 1;

        let indent = code_block_tab(source, x_pos..x_pos, false).unwrap();
        assert_eq!(indent.apply(source), "```py\n    x = 1\ny = 2\n```");

        let multi_indent = code_block_tab(source, x_pos..y_end, false).unwrap();
        let indented = multi_indent.apply(source);
        assert_eq!(indented, "```py\n    x = 1\n    y = 2\n```");

        let outdent = code_block_tab(&indented, multi_indent.selection, true).unwrap();
        assert_eq!(outdent.apply(&indented), source);
    }
}
