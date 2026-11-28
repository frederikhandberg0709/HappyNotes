use std::ops::Range;

use pulldown_cmark::{Event, LinkType, Options, Parser, Tag, TagEnd};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum InlineKind {
    Bold,
    Italic,
    Highlight,
    Strikethrough,
    Link,
}

#[derive(Debug, PartialEq, Eq)]
pub struct InlineSpan {
    pub kind: InlineKind,
    /// The full construct, including its syntax, in UTF-8 bytes.
    pub source: Range<usize>,
}

impl InlineSpan {
    /// Return the opening and closing delimiter ranges of an inline style.
    pub fn emphasis_markers(&self) -> Option<[Range<usize>; 2]> {
        let width = match self.kind {
            InlineKind::Bold | InlineKind::Highlight | InlineKind::Strikethrough => 2,
            InlineKind::Italic => 1,
            InlineKind::Link => return None,
        };
        if self.source.len() < 2 * width {
            return None;
        }
        Some([
            self.source.start..self.source.start + width,
            self.source.end - width..self.source.end,
        ])
    }

    /// A caret activates its containing spans, including their closing boundary.
    /// A nonempty selection activates every span it overlaps.
    pub fn is_active(&self, selection: &Range<usize>) -> bool {
        if selection.is_empty() {
            (self.source.start..=self.source.end).contains(&selection.start)
        } else {
            selection.start < self.source.end && self.source.start < selection.end
        }
    }
}

/// Discover the inline constructs used by the editor prototype, in source order.
pub fn inline_spans(source: &str) -> impl Iterator<Item = InlineSpan> + '_ {
    let mut spans = Vec::new();
    let mut highlight_openings = Vec::new();
    let mut in_code_block = false;
    for (event, range) in Parser::new_ext(source, Options::ENABLE_STRIKETHROUGH).into_offset_iter()
    {
        match event {
            Event::Start(tag) => {
                // Pair highlight markers at the same nesting level so that they
                // can wrap other inline spans without crossing their boundaries.
                highlight_openings.push(None);
                let kind = match tag {
                    Tag::Strong => InlineKind::Bold,
                    Tag::Emphasis => InlineKind::Italic,
                    Tag::Strikethrough
                        if source[range.clone()].starts_with("~~")
                            && source[range.clone()].ends_with("~~") =>
                    {
                        InlineKind::Strikethrough
                    }
                    Tag::Link {
                        link_type: LinkType::Inline,
                        ..
                    } => InlineKind::Link,
                    Tag::CodeBlock(_) => {
                        in_code_block = true;
                        continue;
                    }
                    _ => continue,
                };
                spans.push(InlineSpan {
                    kind,
                    source: range,
                });
            }
            Event::End(tag) => {
                highlight_openings.pop();
                if tag == TagEnd::CodeBlock {
                    in_code_block = false;
                }
            }
            Event::Text(_) if !in_code_block => {
                if let Some(opening) = highlight_openings.last_mut() {
                    scan_highlights(source, range, opening, &mut spans);
                }
            }
            Event::SoftBreak | Event::HardBreak => highlight_openings.fill(None),
            _ => {}
        }
    }
    spans.sort_by_key(|span| span.source.start);
    spans.into_iter()
}

fn scan_highlights(
    source: &str,
    range: Range<usize>,
    opening: &mut Option<usize>,
    spans: &mut Vec<InlineSpan>,
) {
    // Only scan source bytes covered by Markdown text events. Inline code,
    // link destinations, HTML tags, and encoded equals signs stay literal.
    for (offset, _) in source[range.clone()].match_indices("==") {
        let start = range.start + offset;
        let end = start + 2;
        let before = &source[..start];
        if before.ends_with('=')
            || before
                .bytes()
                .rev()
                .take_while(|&byte| byte == b'\\')
                .count()
                % 2
                != 0
        {
            continue;
        }

        if let Some(open) = *opening {
            let content = &source[open + 2..start];
            if content.ends_with(|ch: char| !ch.is_whitespace()) && !content.contains(['\r', '\n'])
            {
                spans.push(InlineSpan {
                    kind: InlineKind::Highlight,
                    source: open..end,
                });
                *opening = None;
                continue;
            }
        }

        let can_open = source[end..].starts_with(|ch: char| ch != '=' && !ch.is_whitespace());
        *opening = can_open.then_some(start);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reports_full_constructs_in_utf8_byte_ranges() {
        let source =
            "📝 **bold** and _cafe\u{301}_ at [site](https://example.com/a(b)) `*literal*`";
        let spans: Vec<_> = inline_spans(source)
            .map(|span| (span.kind, &source[span.source]))
            .collect();
        assert_eq!(
            spans,
            [
                (InlineKind::Bold, "**bold**"),
                (InlineKind::Italic, "_cafe\u{301}_"),
                (InlineKind::Link, "[site](https://example.com/a(b))"),
            ]
        );
    }

    #[test]
    fn parses_highlight_and_strikethrough_in_source_order() {
        let source = "📝 ==~~**both**~~== and ~~==café==~~ plus ==`code`==";
        let spans: Vec<_> = inline_spans(source)
            .map(|span| {
                let [open, close] = span.emphasis_markers().unwrap();
                (
                    span.kind,
                    &source[span.source],
                    &source[open],
                    &source[close],
                )
            })
            .collect();
        assert_eq!(
            spans,
            [
                (InlineKind::Highlight, "==~~**both**~~==", "==", "=="),
                (InlineKind::Strikethrough, "~~**both**~~", "~~", "~~"),
                (InlineKind::Bold, "**both**", "**", "**"),
                (InlineKind::Strikethrough, "~~==café==~~", "~~", "~~"),
                (InlineKind::Highlight, "==café==", "==", "=="),
                (InlineKind::Highlight, "==`code`==", "==", "=="),
            ]
        );
    }

    #[test]
    fn leaves_literal_and_unpaired_markers_visible() {
        let source = "\\==escaped==, \\~~escaped~~, `==code== ~~code~~`, ~single~, ~~longer~~~\n\n\
                      ==unclosed\nnext line==\n\n\
                      ```\n==fenced== ~~fenced~~\n```\n\n\
                      [link](https://example.com/==destination==) and &#61;&#61;encoded==";
        let spans: Vec<_> = inline_spans(source).map(|span| span.kind).collect();
        assert_eq!(spans, [InlineKind::Link]);
    }

    #[test]
    fn activates_nested_spans_independently() {
        let source = "to ***collapse* headings** in";
        let active = |text| {
            let offset = source.rfind(text).unwrap();
            inline_spans(source)
                .filter(|span| span.is_active(&(offset..offset)))
                .map(|span| span.kind)
                .collect::<Vec<_>>()
        };
        assert_eq!(active("headings"), [InlineKind::Bold]);
        assert_eq!(active("collapse"), [InlineKind::Bold, InlineKind::Italic]);
        assert_eq!(active(" in"), [InlineKind::Bold]);
        assert!(active("in").is_empty());
    }

    #[test]
    fn identifies_markers_for_nested_emphasis_and_underscores() {
        let source = "***collapse* headings** and _italic_";
        let markers: Vec<_> = inline_spans(source)
            .filter_map(|span| span.emphasis_markers())
            .collect();
        assert_eq!(markers, [[0..2, 21..23], [2..3, 11..12], [28..29, 35..36]]);
    }

    #[test]
    fn activates_only_ranges_overlapping_a_selection() {
        let source = "**one**\r\n\r\n_two_ [three](url)";
        let second = source.find('_').unwrap();
        let third = source.find('[').unwrap();
        let active: Vec<_> = inline_spans(source)
            .filter(|span| span.is_active(&(6..third)))
            .map(|span| span.kind)
            .collect();
        assert_eq!(active, [InlineKind::Bold, InlineKind::Italic]);
        assert!(!inline_spans(source).any(|span| span.is_active(&(7..second))));
    }
}
