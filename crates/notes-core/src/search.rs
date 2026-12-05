use std::ops::Range;

use regex::{Regex, RegexBuilder};

use crate::{document_spans, reading_spans, TextEdit};

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct SearchOptions {
    pub case_sensitive: bool,
    pub whole_word: bool,
    pub use_regex: bool,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SearchMatch {
    /// Bounding UTF-8 byte range in the original Markdown source.
    pub range: Range<usize>,
    /// Visible UTF-8 byte sub-ranges in the source to highlight.
    /// In editable modes this is `[range]`; in Reading Mode it omits hidden
    /// syntax delimiters that fall inside a match spanning formatted runs.
    pub visible_ranges: Vec<Range<usize>>,
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct SearchResult {
    pub matches: Vec<SearchMatch>,
    pub error: Option<String>,
}

fn is_word_char(ch: char) -> bool {
    ch.is_alphanumeric() || ch == '_'
}

fn format_regex_error(err: &regex::Error) -> String {
    match err {
        regex::Error::Syntax(msg) => {
            for line in msg.lines().rev() {
                let trimmed = line.trim();
                if let Some(rest) = trimmed.strip_prefix("error:") {
                    return rest.trim().to_owned();
                }
            }
            msg.lines()
                .next()
                .unwrap_or("Invalid regular expression")
                .trim()
                .to_owned()
        }
        regex::Error::CompiledTooBig(_) => "Regular expression is too complex".to_owned(),
        _ => err.to_string(),
    }
}

pub(crate) fn compile_search_regex(query: &str, options: SearchOptions) -> Result<Regex, String> {
    let pattern = if options.use_regex {
        if options.whole_word {
            format!(r"\b(?:{query})\b")
        } else {
            query.to_owned()
        }
    } else {
        let escaped = regex::escape(query);
        if options.whole_word {
            let prefix = if query.chars().next().is_some_and(is_word_char) {
                r"\b"
            } else {
                ""
            };
            let suffix = if query.chars().next_back().is_some_and(is_word_char) {
                r"\b"
            } else {
                ""
            };
            format!("{prefix}{escaped}{suffix}")
        } else {
            escaped
        }
    };

    RegexBuilder::new(&pattern)
        .case_insensitive(!options.case_sensitive)
        .multi_line(true)
        .build()
        .map_err(|err| format_regex_error(&err))
}

/// Find all non-empty matches in raw Markdown source (Live Preview and Source Mode).
pub fn find_matches(source: &str, query: &str, options: SearchOptions) -> SearchResult {
    if query.is_empty() {
        return SearchResult::default();
    }
    let regex = match compile_search_regex(query, options) {
        Ok(regex) => regex,
        Err(error) => {
            return SearchResult {
                matches: Vec::new(),
                error: Some(error),
            };
        }
    };

    let matches = regex
        .find_iter(source)
        .filter(|m| m.start() < m.end())
        .map(|m| {
            let range = m.start()..m.end();
            SearchMatch {
                visible_ranges: vec![range.clone()],
                range,
            }
        })
        .collect();

    SearchResult {
        matches,
        error: None,
    }
}

#[derive(Debug)]
struct VisibleSegment {
    visible: Range<usize>,
    source: Range<usize>,
}

struct ReadingProjection {
    text: String,
    segments: Vec<VisibleSegment>,
}

fn mark_hidden(hidden: &mut [bool], range: Range<usize>) {
    let start = range.start.min(hidden.len());
    let end = range.end.min(hidden.len());
    for slot in &mut hidden[start..end] {
        *slot = true;
    }
}

fn match_html_br_len(s: &str) -> Option<usize> {
    let bytes = s.as_bytes();
    if bytes.len() < 4 || bytes[0] != b'<' {
        return None;
    }
    if !(bytes[1].eq_ignore_ascii_case(&b'b') && bytes[2].eq_ignore_ascii_case(&b'r')) {
        return None;
    }
    let mut i = 3;
    while i < bytes.len() && bytes[i] == b' ' {
        i += 1;
    }
    if i < bytes.len() && bytes[i] == b'/' {
        i += 1;
    }
    if i < bytes.len() && bytes[i] == b'>' {
        Some(i + 1)
    } else {
        None
    }
}

fn build_reading_projection(source: &str) -> ReadingProjection {
    let doc = document_spans(source);
    let reading = reading_spans(source);
    let len = source.len();
    let mut hidden = vec![false; len];
    let mut break_before = vec![false; len];

    // Hidden blocks (reference definitions, setext heading underlines).
    for range in &reading.hidden_blocks {
        let prefix = source[..range.start].rsplit(['\r', '\n']).next().unwrap();
        mark_hidden(&mut hidden, range.start - prefix.len()..range.end);
    }

    // Horizontal rules.
    for range in &reading.rules {
        mark_hidden(&mut hidden, range.clone());
    }

    // Media syntax (rendered as preview/placeholder in Reading Mode).
    for media in &doc.media {
        mark_hidden(&mut hidden, media.source.clone());
    }
    for media in &reading.inline_media {
        mark_hidden(&mut hidden, media.source.clone());
    }

    // Math syntax (rendered as SVG in Reading Mode).
    for math in &doc.math {
        mark_hidden(
            &mut hidden,
            math.block.clone().unwrap_or_else(|| math.source.clone()),
        );
    }

    // Code block fences (body content stays visible).
    for block in &doc.code_blocks {
        mark_hidden(&mut hidden, block.opening_fence_line.clone());
        if let Some(closing) = &block.closing_fence_line {
            mark_hidden(&mut hidden, closing.clone());
        }
    }

    // Tables: hide everything (pipes, delimiter row, padding), then un-hide cell contents.
    for table in &doc.tables {
        mark_hidden(&mut hidden, table.source.clone());
        for row in table.all_rows() {
            for cell in &row.cells {
                let start = cell.content.start.min(len);
                let end = cell.content.end.min(len);
                if start < end {
                    for slot in &mut hidden[start..end] {
                        *slot = false;
                    }
                    break_before[start] = true;
                }
            }
        }
    }

    // List prefixes and continuation indents.
    for item in &doc.list_items {
        mark_hidden(&mut hidden, item.prefix());
        for cont in &item.continuation_lines {
            mark_hidden(&mut hidden, cont.indent.clone());
        }
    }

    // Heading markers (`# ` and closing ` ##`).
    for heading in &doc.headings {
        for marker in &heading.markers {
            mark_hidden(&mut hidden, marker.clone());
        }
    }

    // Blockquote `> ` prefixes and escaped punctuation backslashes.
    for marker in &reading.hidden_markers {
        mark_hidden(&mut hidden, marker.clone());
    }

    // Inline emphasis delimiters (`**`, `*`, `==`, `~~`).
    for span in &doc.inlines {
        if let Some(markers) = span.emphasis_markers() {
            for marker in markers {
                mark_hidden(&mut hidden, marker);
            }
        }
    }

    // Link delimiters (`[`, `](url)`, `<`, `>`).
    for link in &doc.links {
        for marker in link.markers() {
            mark_hidden(&mut hidden, marker);
        }
    }

    // Inline code backticks (including inside table cells).
    for code in &reading.inline_code {
        let markup = &source[code.clone()];
        let opening = markup.bytes().take_while(|&b| b == b'`').count();
        let closing = markup.bytes().rev().take_while(|&b| b == b'`').count();
        if opening + closing <= markup.len() {
            mark_hidden(&mut hidden, code.start..code.start + opening);
            mark_hidden(&mut hidden, code.end - closing..code.end);
        }
    }

    // Hide `<br>` tags and `\|` escape backslashes inside table cells (outside inline code).
    for table in &doc.tables {
        for row in table.all_rows() {
            for cell in &row.cells {
                let cell_range = &cell.content;
                let mut i = cell_range.start;
                while i < cell_range.end {
                    if hidden[i] {
                        let ch = source[i..].chars().next().unwrap();
                        i += ch.len_utf8();
                        continue;
                    }
                    let in_code = reading
                        .inline_code
                        .iter()
                        .any(|c| c.start <= i && i < c.end);
                    if !in_code {
                        if let Some(br_len) = match_html_br_len(&source[i..cell_range.end]) {
                            mark_hidden(&mut hidden, i..i + br_len);
                            if i + br_len < cell_range.end {
                                break_before[i + br_len] = true;
                            }
                            i += br_len;
                            continue;
                        }
                    }
                    if source[i..cell_range.end].starts_with(r"\|") {
                        hidden[i] = true;
                        i += 2;
                        continue;
                    }
                    let ch = source[i..].chars().next().unwrap();
                    i += ch.len_utf8();
                }
            }
        }
    }

    let mut text = String::with_capacity(len);
    let mut segments: Vec<VisibleSegment> = Vec::new();
    for (byte_idx, ch) in source.char_indices() {
        if hidden[byte_idx] {
            continue;
        }
        if break_before[byte_idx] && !text.is_empty() && !text.ends_with('\n') {
            text.push('\n');
        }
        let vis_start = text.len();
        text.push(ch);
        let vis_end = text.len();
        let src_end = byte_idx + ch.len_utf8();
        if let Some(last) = segments.last_mut() {
            if last.visible.end == vis_start && last.source.end == byte_idx {
                last.visible.end = vis_end;
                last.source.end = src_end;
                continue;
            }
        }
        segments.push(VisibleSegment {
            visible: vis_start..vis_end,
            source: byte_idx..src_end,
        });
    }

    ReadingProjection { text, segments }
}

/// Map a byte range in `projection.text` back to source visible sub-ranges.
/// Returns `None` if the range crosses a synthetic boundary (e.g., between two table cells).
fn map_visible_range(
    projection: &ReadingProjection,
    vis_range: Range<usize>,
) -> Option<Vec<Range<usize>>> {
    if vis_range.is_empty() {
        return None;
    }
    let idx = projection
        .segments
        .partition_point(|seg| seg.visible.end <= vis_range.start);
    let mut ranges = Vec::new();
    let mut cursor = vis_range.start;

    for seg in &projection.segments[idx..] {
        if seg.visible.start >= vis_range.end {
            break;
        }
        // Reject matches that cross a synthetic separator (e.g. between table cells).
        if seg.visible.start > cursor {
            return None;
        }
        let overlap_start = vis_range.start.max(seg.visible.start);
        let overlap_end = vis_range.end.min(seg.visible.end);
        let src_start = seg.source.start + (overlap_start - seg.visible.start);
        let src_end = seg.source.start + (overlap_end - seg.visible.start);
        ranges.push(src_start..src_end);
        cursor = overlap_end;
        if cursor >= vis_range.end {
            break;
        }
    }

    if cursor < vis_range.end || ranges.is_empty() {
        return None;
    }
    Some(ranges)
}

/// Find all non-empty matches in the visible rendered text of Reading Mode.
pub fn find_reading_matches(source: &str, query: &str, options: SearchOptions) -> SearchResult {
    if query.is_empty() {
        return SearchResult::default();
    }
    let regex = match compile_search_regex(query, options) {
        Ok(regex) => regex,
        Err(error) => {
            return SearchResult {
                matches: Vec::new(),
                error: Some(error),
            };
        }
    };

    let projection = build_reading_projection(source);
    let mut matches = Vec::new();
    for m in regex.find_iter(&projection.text) {
        if m.start() >= m.end() {
            continue;
        }
        if let Some(visible_ranges) = map_visible_range(&projection, m.start()..m.end()) {
            let start = visible_ranges.first().unwrap().start;
            let end = visible_ranges.last().unwrap().end;
            matches.push(SearchMatch {
                range: start..end,
                visible_ranges,
            });
        }
    }

    SearchResult {
        matches,
        error: None,
    }
}

/// Extract rendered text inside `selection` for pre-filling the search input in Reading Mode.
pub fn reading_selected_text(source: &str, selection: Range<usize>) -> String {
    if selection.is_empty() {
        return String::new();
    }
    let projection = build_reading_projection(source);
    let mut out = String::new();
    for seg in &projection.segments {
        if seg.source.end <= selection.start {
            continue;
        }
        if seg.source.start >= selection.end {
            break;
        }
        let s = seg.source.start.max(selection.start);
        let e = seg.source.end.min(selection.end);
        if s < e {
            out.push_str(&source[s..e]);
        }
    }
    out
}

/// Compute a `TextEdit` replacing the `match_index`-th match in `source`.
pub fn replace_match(
    source: &str,
    query: &str,
    replacement: &str,
    options: SearchOptions,
    match_index: usize,
) -> Option<TextEdit> {
    if query.is_empty() {
        return None;
    }
    let regex = compile_search_regex(query, options).ok()?;
    let caps = regex
        .captures_iter(source)
        .filter(|c| {
            let m = c.get(0).unwrap();
            m.start() < m.end()
        })
        .nth(match_index)?;
    let m = caps.get(0)?;
    let mut expanded = String::new();
    if options.use_regex {
        caps.expand(replacement, &mut expanded);
    } else {
        expanded.push_str(replacement);
    }
    let sel_end = m.start() + expanded.len();
    Some(TextEdit {
        range: m.start()..m.end(),
        replacement: expanded,
        selection: m.start()..sel_end,
    })
}

/// Compute a single atomic `TextEdit` replacing every match in `source`, along
/// with the number of replacements made.
pub fn replace_all_matches(
    source: &str,
    query: &str,
    replacement: &str,
    options: SearchOptions,
) -> Option<(TextEdit, usize)> {
    if query.is_empty() {
        return None;
    }
    let regex = compile_search_regex(query, options).ok()?;
    let mut first_start: Option<usize> = None;
    let mut last_end = 0usize;
    let mut count = 0usize;
    let mut combined = String::new();

    for caps in regex.captures_iter(source) {
        let m = caps.get(0).unwrap();
        if m.start() >= m.end() {
            continue;
        }
        if let Some(_) = first_start {
            combined.push_str(&source[last_end..m.start()]);
        } else {
            first_start = Some(m.start());
        }
        if options.use_regex {
            caps.expand(replacement, &mut combined);
        } else {
            combined.push_str(replacement);
        }
        last_end = m.end();
        count += 1;
    }

    let start = first_start?;
    let caret = start + combined.len();
    Some((
        TextEdit {
            range: start..last_end,
            replacement: combined,
            selection: caret..caret,
        },
        count,
    ))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn finds_case_insensitive_and_case_sensitive_matches() {
        let source = "Hello world, hello WORLD, HeLLo!";
        let insensitive = find_matches(source, "hello", SearchOptions::default());
        assert_eq!(insensitive.error, None);
        assert_eq!(insensitive.matches.len(), 3);
        assert_eq!(insensitive.matches[0].range, 0..5);
        assert_eq!(insensitive.matches[1].range, 13..18);
        assert_eq!(insensitive.matches[2].range, 26..31);

        let sensitive = find_matches(
            source,
            "hello",
            SearchOptions {
                case_sensitive: true,
                ..Default::default()
            },
        );
        assert_eq!(sensitive.matches.len(), 1);
        assert_eq!(sensitive.matches[0].range, 13..18);
    }

    #[test]
    fn whole_word_respects_boundaries_and_non_word_suffixes() {
        let source = "cat catalog scatter cat_1 (cat) c++ ac++";
        let cat = find_matches(
            source,
            "cat",
            SearchOptions {
                whole_word: true,
                ..Default::default()
            },
        );
        let texts: Vec<_> = cat
            .matches
            .iter()
            .map(|m| (m.range.clone(), &source[m.range.clone()]))
            .collect();
        assert_eq!(texts, vec![(0..3, "cat"), (27..30, "cat")]);

        let cpp = find_matches(
            source,
            "c++",
            SearchOptions {
                whole_word: true,
                ..Default::default()
            },
        );
        assert_eq!(cpp.matches.len(), 1);
        assert_eq!(&source[cpp.matches[0].range.clone()], "c++");
        assert_eq!(cpp.matches[0].range.start, 32);
    }

    #[test]
    fn regex_search_handles_patterns_errors_and_skips_empty_matches() {
        let source = "item-1\nitem-22\nother\nitem-333";
        let res = find_matches(
            source,
            r"^item-\d+$",
            SearchOptions {
                use_regex: true,
                ..Default::default()
            },
        );
        assert_eq!(res.error, None);
        let matched: Vec<_> = res.matches.iter().map(|m| &source[m.range.clone()]).collect();
        assert_eq!(matched, vec!["item-1", "item-22", "item-333"]);

        let empty_matches = find_matches(
            "abc",
            "z*",
            SearchOptions {
                use_regex: true,
                ..Default::default()
            },
        );
        assert_eq!(empty_matches.error, None);
        assert!(empty_matches.matches.is_empty());

        let invalid = find_matches(
            source,
            "[unclosed",
            SearchOptions {
                use_regex: true,
                ..Default::default()
            },
        );
        assert!(invalid.matches.is_empty());
        assert!(invalid.error.is_some());
    }

    #[test]
    fn reading_mode_ignores_hidden_syntax_and_matches_across_inline_formatting() {
        let source = concat!(
            "# Hello **world** [docs](https://example.com)\n\n",
            "> Quote with `code` and ==mark==\n\n",
            "- [x] Task item\n\n",
            "```rust\nfn hello() {}\n```\n\n",
            "| Col1 | Col2 |\n| --- | --- |\n| **Alpha** | Beta |\n\n",
            "[ref]: https://hidden.example\n",
        );

        // Hidden link URL, reference definition, bold markers, heading hashes, and fence language are ignored.
        assert!(find_reading_matches(source, "example.com", SearchOptions::default())
            .matches
            .is_empty());
        assert!(find_reading_matches(source, "hidden.example", SearchOptions::default())
            .matches
            .is_empty());
        assert!(find_reading_matches(source, "**", SearchOptions::default())
            .matches
            .is_empty());
        assert!(find_reading_matches(source, "rust", SearchOptions::default())
            .matches
            .is_empty());
        assert!(find_reading_matches(source, "---", SearchOptions::default())
            .matches
            .is_empty());

        // Cross-format match maps back to visible sub-ranges omitting `**`.
        let cross = find_reading_matches(source, "Hello world", SearchOptions::default());
        assert_eq!(cross.matches.len(), 1);
        let m = &cross.matches[0];
        assert_eq!(m.visible_ranges.len(), 2);
        assert_eq!(&source[m.visible_ranges[0].clone()], "Hello ");
        assert_eq!(&source[m.visible_ranges[1].clone()], "world");

        // Table cell matches work without crossing cell boundaries.
        let alpha = find_reading_matches(source, "Alpha", SearchOptions::default());
        assert_eq!(alpha.matches.len(), 1);
        assert_eq!(&source[alpha.matches[0].range.clone()], "Alpha");

        let cross_cell = find_reading_matches(source, "AlphaBeta", SearchOptions::default());
        assert!(cross_cell.matches.is_empty());

        // Code body content is searchable.
        let fn_hello = find_reading_matches(source, "fn hello", SearchOptions::default());
        assert_eq!(fn_hello.matches.len(), 1);
        assert_eq!(&source[fn_hello.matches[0].range.clone()], "fn hello");
    }

    #[test]
    fn reading_selected_text_strips_hidden_markers() {
        let source = "See **bold** [link](https://example.com) now";
        let end = source.find(" now").unwrap();
        assert_eq!(reading_selected_text(source, 0..end), "See bold link");
    }

    #[test]
    fn replace_match_and_replace_all_handle_literals_and_regex_captures() {
        let source = "foo 12, foo 34, bar 56";
        let single = replace_match(source, "foo", "baz", SearchOptions::default(), 1).unwrap();
        let mut s = source.to_owned();
        s.replace_range(single.range.clone(), &single.replacement);
        assert_eq!(s, "foo 12, baz 34, bar 56");

        let (all_edit, count) = replace_all_matches(
            source,
            r"(foo) (\d+)",
            "$2:$1",
            SearchOptions {
                use_regex: true,
                ..Default::default()
            },
        )
        .unwrap();
        assert_eq!(count, 2);
        let mut s2 = source.to_owned();
        s2.replace_range(all_edit.range.clone(), &all_edit.replacement);
        assert_eq!(s2, "12:foo, 34:foo, bar 56");
    }

    #[test]
    fn replace_literal_does_not_expand_dollar_groups() {
        let source = "price is foo";
        let (edit, count) =
            replace_all_matches(source, "foo", "$100", SearchOptions::default()).unwrap();
        assert_eq!(count, 1);
        let mut out = source.to_owned();
        out.replace_range(edit.range, &edit.replacement);
        assert_eq!(out, "price is $100");
    }
}
