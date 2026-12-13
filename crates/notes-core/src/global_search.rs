use regex::Regex;

use crate::{
    canvas::CanvasDocument,
    search::{compile_search_regex, SearchOptions},
};

/// Maximum number of characters of leading context kept before a match in a snippet.
const SNIPPET_BEFORE_CHARS: usize = 36;
/// Maximum number of characters of trailing context kept after a match in a snippet.
const SNIPPET_AFTER_CHARS: usize = 84;
/// Maximum total match display length inside a snippet before clipping the middle/tail.
const SNIPPET_MAX_MATCH_CHARS: usize = 72;

/// A single full-text match within a document or canvas card, ready for UI rendering
/// and direct jump navigation using UTF-16 code unit offsets.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct GlobalSearchLineMatch {
    /// 1-based line number in the source text (or within the canvas text card).
    pub line_number: usize,
    /// Match start offset in UTF-16 code units within the `\n`-normalized source.
    pub utf16_start: usize,
    /// Match end offset in UTF-16 code units within the `\n`-normalized source.
    pub utf16_end: usize,
    /// Single-line context excerpt surrounding the match.
    pub snippet: String,
    /// UTF-16 start offset of the matched substring inside `snippet`.
    pub highlight_start: usize,
    /// UTF-16 end offset of the matched substring inside `snippet`.
    pub highlight_end: usize,
    /// Canvas card UUID when matching inside a canvas file; empty for regular text files.
    pub card_id: String,
}

/// Aggregated matches for a single file or canvas document.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct GlobalSearchDocumentResult {
    /// Matches collected up to the requested per-document limit.
    pub matches: Vec<GlobalSearchLineMatch>,
    /// Total number of non-empty matches found in the document before truncation.
    pub total_matches: usize,
    /// Whether `matches` was capped by `max_matches`.
    pub truncated: bool,
}

/// Pre-compiled search pattern shared across all files in a workspace search pass.
#[derive(Clone, Debug)]
pub struct CompiledGlobalSearch {
    regex: Regex,
}

impl CompiledGlobalSearch {
    /// Compile a global search query.
    ///
    /// Returns `Ok(None)` when `query` is empty, `Ok(Some(_))` when valid, or `Err(message)`
    /// when `options.use_regex` is enabled and the regular expression is invalid.
    pub fn compile(query: &str, options: SearchOptions) -> Result<Option<Self>, String> {
        if query.is_empty() {
            return Ok(None);
        }
        let regex = compile_search_regex(query, options)?;
        Ok(Some(Self { regex }))
    }

    /// Find all non-empty match ranges in `text`, returned as UTF-16 code unit ranges.
    pub fn find_utf16_ranges(&self, text: &str) -> Vec<std::ops::Range<usize>> {
        if text.is_empty() {
            return Vec::new();
        }

        let mut ranges = Vec::new();
        let mut cursor_byte = 0usize;
        let mut cursor_utf16 = 0usize;

        for m in self.regex.find_iter(text) {
            if m.start() >= m.end() {
                continue;
            }
            if m.start() > cursor_byte {
                cursor_utf16 += text[cursor_byte..m.start()].encode_utf16().count();
            }
            let start_u16 = cursor_utf16;
            let len_u16 = text[m.start()..m.end()].encode_utf16().count();
            cursor_utf16 += len_u16;
            cursor_byte = m.end();
            ranges.push(start_u16..cursor_utf16);
        }

        ranges
    }

    /// Search `\n`-normalized UTF-8 source text and collect up to `max_matches` match excerpts.
    ///
    /// Line numbers and UTF-16 offsets are tracked incrementally in a single linear pass so
    /// large documents remain fast even with many matches.
    pub fn search_text(
        &self,
        source: &str,
        card_id: &str,
        max_matches: usize,
    ) -> GlobalSearchDocumentResult {
        let mut result = GlobalSearchDocumentResult::default();
        if source.is_empty() {
            return result;
        }

        let mut cursor_byte = 0usize;
        let mut cursor_utf16 = 0usize;
        let mut cursor_line = 1usize;

        for m in self.regex.find_iter(source) {
            if m.start() >= m.end() {
                continue;
            }
            result.total_matches += 1;

            if result.matches.len() >= max_matches {
                result.truncated = true;
                continue;
            }

            // Advance incremental UTF-16 and line counters to `m.start()`.
            if m.start() > cursor_byte {
                let delta = &source[cursor_byte..m.start()];
                cursor_utf16 += delta.encode_utf16().count();
                cursor_line += delta.as_bytes().iter().filter(|&&b| b == b'\n').count();
                cursor_byte = m.start();
            }

            let match_utf16_start = cursor_utf16;
            let matched_slice = &source[m.start()..m.end()];
            let match_utf16_len = matched_slice.encode_utf16().count();
            let match_utf16_end = match_utf16_start + match_utf16_len;

            let (snippet, highlight_start, highlight_end) =
                build_snippet(source, m.start(), m.end());

            result.matches.push(GlobalSearchLineMatch {
                line_number: cursor_line,
                utf16_start: match_utf16_start,
                utf16_end: match_utf16_end,
                snippet,
                highlight_start,
                highlight_end,
                card_id: card_id.to_owned(),
            });
        }

        result
    }

    /// Search all text cards inside a [`CanvasDocument`], ordering cards top-to-bottom then
    /// left-to-right so results read naturally.
    pub fn search_canvas(
        &self,
        canvas: &CanvasDocument,
        max_matches: usize,
    ) -> GlobalSearchDocumentResult {
        let mut result = GlobalSearchDocumentResult::default();
        let mut cards: Vec<_> = canvas
            .cards()
            .iter()
            .filter(|c| c.kind == "text")
            .collect();
        cards.sort_by(|a, b| {
            a.position
                .y
                .total_cmp(&b.position.y)
                .then_with(|| a.position.x.total_cmp(&b.position.x))
                .then_with(|| a.z_index.cmp(&b.z_index))
        });

        for card in cards {
            let Some(raw) = card.markdown_source() else {
                continue;
            };
            let normalized = normalize_line_endings(&raw);
            let remaining = max_matches.saturating_sub(result.matches.len());
            let card_id = card.id.to_string();
            let card_res = self.search_text(&normalized, &card_id, remaining);
            result.total_matches += card_res.total_matches;
            result.matches.extend(card_res.matches);
            if card_res.truncated || result.matches.len() < result.total_matches {
                result.truncated = true;
            }
        }

        result
    }
}

/// Normalize `\r\n` and `\r` line endings to `\n`, matching Qt's `QTextDocument` indexing.
pub fn normalize_line_endings(text: &str) -> String {
    if !text.contains('\r') {
        return text.to_owned();
    }
    text.replace("\r\n", "\n").replace('\r', "\n")
}

/// Collapse control characters/newlines into clean single spaces for single-line snippet display.
fn sanitize_snippet_segment(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    let mut prev_space = false;
    for ch in s.chars() {
        let mapped = match ch {
            '\n' | '\r' | '\t' => ' ',
            c if c.is_control() => ' ',
            c => c,
        };
        if mapped == ' ' {
            if !prev_space {
                out.push(' ');
                prev_space = true;
            }
        } else {
            out.push(mapped);
            prev_space = false;
        }
    }
    out
}

/// Trim a prefix from the left to at most `max_chars` characters, preferring a word boundary.
/// Returns `(sliced, was_clipped)`.
fn clip_prefix(prefix: &str, max_chars: usize) -> (&str, bool) {
    let char_count = prefix.chars().count();
    if char_count <= max_chars {
        return (prefix, false);
    }
    let skip = char_count - max_chars;
    let mut byte_start = prefix
        .char_indices()
        .nth(skip)
        .map_or(prefix.len(), |(idx, _)| idx);

    // If we landed mid-word, try advancing slightly to the next whitespace boundary so the
    // snippet starts cleanly at a word when enough leading context remains.
    let tail = &prefix[byte_start..];
    if let Some(ws_rel) = tail.find(char::is_whitespace) {
        let ws_chars = tail[..ws_rel].chars().count();
        if ws_chars <= 10 {
            let after_ws = &tail[ws_rel..];
            let trimmed_ws_len = after_ws.len() - after_ws.trim_start().len();
            let candidate = byte_start + ws_rel + trimmed_ws_len;
            if candidate < prefix.len() {
                byte_start = candidate;
            }
        }
    }

    (&prefix[byte_start..], true)
}

/// Trim a suffix from the right to at most `max_chars` characters, preferring a word boundary.
/// Returns `(sliced, was_clipped)`.
fn clip_suffix(suffix: &str, max_chars: usize) -> (&str, bool) {
    let char_count = suffix.chars().count();
    if char_count <= max_chars {
        return (suffix, false);
    }
    let mut byte_end = suffix
        .char_indices()
        .nth(max_chars)
        .map_or(suffix.len(), |(idx, _)| idx);

    let head = &suffix[..byte_end];
    if let Some(ws_rel) = head.rfind(char::is_whitespace) {
        let dropped_chars = head[ws_rel..].chars().count();
        if dropped_chars <= 12 && ws_rel > 0 {
            byte_end = head[..ws_rel].trim_end().len();
        }
    }

    (&suffix[..byte_end], true)
}

/// Build a clean single-line snippet centered around `source[match_start..match_end]`,
/// returning `(snippet, highlight_utf16_start, highlight_utf16_end)`.
fn build_snippet(source: &str, match_start: usize, match_end: usize) -> (String, usize, usize) {
    let line_start = source[..match_start]
        .rfind('\n')
        .map_or(0, |idx| idx + 1);
    let line_end = source[match_end..]
        .find('\n')
        .map_or(source.len(), |rel| match_end + rel);

    // Strip leading indentation on the line before the match.
    let raw_before = &source[line_start..match_start];
    let trimmed_before = raw_before.trim_start();
    let clean_before = sanitize_snippet_segment(trimmed_before);

    let raw_match = &source[match_start..match_end];
    let clean_match_full = sanitize_snippet_segment(raw_match);
    let (clean_match, match_clipped) = if clean_match_full.chars().count() > SNIPPET_MAX_MATCH_CHARS
    {
        let byte_end = clean_match_full
            .char_indices()
            .nth(SNIPPET_MAX_MATCH_CHARS)
            .map_or(clean_match_full.len(), |(idx, _)| idx);
        (&clean_match_full[..byte_end], true)
    } else {
        (clean_match_full.as_str(), false)
    };

    let raw_after = &source[match_end..line_end];
    let trimmed_after = raw_after.trim_end();
    let clean_after = sanitize_snippet_segment(trimmed_after);

    let (before_slice, clipped_left) = clip_prefix(&clean_before, SNIPPET_BEFORE_CHARS);
    let (after_slice, clipped_right) = if match_clipped {
        ("", true)
    } else {
        clip_suffix(&clean_after, SNIPPET_AFTER_CHARS)
    };

    let mut snippet = String::with_capacity(
        before_slice.len() + clean_match.len() + after_slice.len() + 8,
    );
    if clipped_left {
        snippet.push('…');
    }
    snippet.push_str(before_slice);

    let highlight_start = snippet.encode_utf16().count();
    snippet.push_str(clean_match);
    let highlight_end = snippet.encode_utf16().count();

    if match_clipped {
        snippet.push('…');
    } else {
        snippet.push_str(after_slice);
        if clipped_right {
            snippet.push('…');
        }
    }

    (snippet, highlight_start, highlight_end)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn finds_matches_with_accurate_lines_utf16_offsets_and_snippets() {
        let source = "# Welcome\n\nSecond line with 🚀 rocket launch!\nThird line launch again.";
        let compiled = CompiledGlobalSearch::compile("launch", SearchOptions::default())
            .unwrap()
            .unwrap();
        let res = compiled.search_text(source, "", 50);

        assert_eq!(res.total_matches, 2);
        assert!(!res.truncated);
        assert_eq!(res.matches.len(), 2);

        // First match is on line 3 after rocket emoji (2 UTF-16 code units).
        let m0 = &res.matches[0];
        assert_eq!(m0.line_number, 3);
        let expected_start_0 = source[..source.find("launch").unwrap()]
            .encode_utf16()
            .count();
        assert_eq!(m0.utf16_start, expected_start_0);
        assert_eq!(m0.utf16_end, expected_start_0 + 6);
        let snippet_u16: Vec<u16> = m0.snippet.encode_utf16().collect();
        let highlighted =
            String::from_utf16(&snippet_u16[m0.highlight_start..m0.highlight_end]).unwrap();
        assert_eq!(highlighted, "launch");

        // Second match is on line 4.
        let m1 = &res.matches[1];
        assert_eq!(m1.line_number, 4);
        let second_byte = source.rfind("launch").unwrap();
        let expected_start_1 = source[..second_byte].encode_utf16().count();
        assert_eq!(m1.utf16_start, expected_start_1);
        assert_eq!(m1.utf16_end, expected_start_1 + 6);
    }

    #[test]
    fn respects_case_sensitive_whole_word_and_regex_options() {
        let source = "Alpha alpha alphabet 123-alpha";

        let cs = CompiledGlobalSearch::compile(
            "Alpha",
            SearchOptions {
                case_sensitive: true,
                ..Default::default()
            },
        )
        .unwrap()
        .unwrap();
        assert_eq!(cs.search_text(source, "", 50).total_matches, 1);

        let ww = CompiledGlobalSearch::compile(
            "alpha",
            SearchOptions {
                whole_word: true,
                ..Default::default()
            },
        )
        .unwrap()
        .unwrap();
        assert_eq!(ww.search_text(source, "", 50).total_matches, 3);

        let rx = CompiledGlobalSearch::compile(
            r"\d+-alpha",
            SearchOptions {
                use_regex: true,
                ..Default::default()
            },
        )
        .unwrap()
        .unwrap();
        let rx_res = rx.search_text(source, "", 50);
        assert_eq!(rx_res.total_matches, 1);
        assert_eq!(rx_res.matches[0].utf16_end - rx_res.matches[0].utf16_start, 9);

        let err = CompiledGlobalSearch::compile(
            "[unclosed",
            SearchOptions {
                use_regex: true,
                ..Default::default()
            },
        );
        assert!(err.is_err());
    }

    #[test]
    fn windows_long_paragraph_snippets_and_tracks_truncation() {
        let prefix = "word ".repeat(30);
        let suffix = "tail ".repeat(30);
        let source = format!("{prefix}NEEDLE {suffix}\nNEEDLE two\nNEEDLE three");
        let compiled = CompiledGlobalSearch::compile("NEEDLE", SearchOptions::default())
            .unwrap()
            .unwrap();
        let res = compiled.search_text(&source, "", 2);

        assert_eq!(res.total_matches, 3);
        assert!(res.truncated);
        assert_eq!(res.matches.len(), 2);

        let m0 = &res.matches[0];
        assert!(m0.snippet.starts_with('…'));
        assert!(m0.snippet.ends_with('…'));
        let snippet_u16: Vec<u16> = m0.snippet.encode_utf16().collect();
        let highlighted =
            String::from_utf16(&snippet_u16[m0.highlight_start..m0.highlight_end]).unwrap();
        assert_eq!(highlighted, "NEEDLE");
    }

    #[test]
    fn searches_canvas_text_cards_with_card_ids() {
        let mut doc = CanvasDocument::default();
        let id = doc
            .add(
                crate::canvas::Position { x: 10.0, y: 20.0 },
                crate::canvas::NewCard::Text("Text"),
            )
            .unwrap();
        let mut changes = serde_json::Map::new();
        changes.insert(
            "markdown".into(),
            serde_json::Value::String("First card\nContains target keyword here".into()),
        );
        assert!(doc.update_text_card(id, changes));
        let compiled = CompiledGlobalSearch::compile("keyword", SearchOptions::default())
            .unwrap()
            .unwrap();
        let res = compiled.search_canvas(&doc, 20);
        assert_eq!(res.total_matches, 1);
        assert_eq!(res.matches[0].card_id, id.to_string());
        assert_eq!(res.matches[0].line_number, 2);
    }
}
