use std::ops::Range;

use pulldown_cmark::{Event, LinkType, Parser, Tag};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum InlineKind {
    Bold,
    Italic,
    Link,
}

#[derive(Debug, PartialEq, Eq)]
pub struct InlineSpan {
    pub kind: InlineKind,
    /// The full construct, including its syntax, in UTF-8 bytes.
    pub source: Range<usize>,
}

impl InlineSpan {
    /// Return the two delimiter ranges of a parser-confirmed bold span.
    pub fn bold_markers(&self) -> Option<[Range<usize>; 2]> {
        if self.kind != InlineKind::Bold || self.source.len() < 4 {
            return None;
        }
        Some([
            self.source.start..self.source.start + 2,
            self.source.end - 2..self.source.end,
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
    Parser::new(source)
        .into_offset_iter()
        .filter_map(|(event, source)| {
            let kind = match event {
                Event::Start(Tag::Strong) => InlineKind::Bold,
                Event::Start(Tag::Emphasis) => InlineKind::Italic,
                Event::Start(Tag::Link {
                    link_type: LinkType::Inline,
                    ..
                }) => InlineKind::Link,
                _ => return None,
            };
            Some(InlineSpan { kind, source })
        })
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
    fn bold_markers_exclude_adjacent_italic_delimiters() {
        let source = "***collapse* headings** and __bold__";
        let markers: Vec<_> = inline_spans(source)
            .filter_map(|span| span.bold_markers())
            .collect();
        assert_eq!(markers, [[0..2, 21..23], [28..30, 34..36]]);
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
