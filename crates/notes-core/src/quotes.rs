use std::ops::Range;

use crate::media::line_ranges;

/// A blockquote, covering whole source lines without the final line break.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct QuoteSpan {
    pub source: Range<usize>,
    /// Number of blockquotes around this one.
    pub depth: usize,
}

/// Turn the parser's blockquote ranges, outer before nested, into spans and the ranges of
/// their `>` markers. Every quote owns at most one marker per line, so a `>` in quoted code
/// stays text. Adjacent markers on a line (`> > `) are merged into one range.
pub(crate) fn quote_spans(
    source: &str,
    ranges: &[Range<usize>],
) -> (Vec<QuoteSpan>, Vec<Range<usize>>) {
    let mut quotes = Vec::with_capacity(ranges.len());
    let mut markers: Vec<Range<usize>> = Vec::new();
    let mut open_ends: Vec<usize> = Vec::new();
    // Markers of the outermost quote being read; nested quotes only touch lines within it.
    let mut group_start = 0;

    for range in ranges {
        open_ends.retain(|&end| end > range.start);
        if open_ends.is_empty() {
            group_start = markers.len();
        }
        let first_line = source[..range.start]
            .rfind(['\r', '\n'])
            .map_or(0, |pos| pos + 1);
        let end = range.start + source[range.clone()].trim_end_matches(['\r', '\n']).len();
        quotes.push(QuoteSpan {
            source: first_line..end,
            depth: open_ends.len(),
        });
        open_ends.push(range.end);

        for (index, line) in line_ranges(source, range.start..end).into_iter().enumerate() {
            let line_start = if index == 0 { first_line } else { line.start };
            // The group is sorted, so the last marker before the line's end is the only candidate.
            let next = group_start
                + markers[group_start..].partition_point(|marker| marker.start < line.end);
            let previous = next
                .checked_sub(1)
                .filter(|&i| i >= group_start && markers[i].start >= line_start);
            let from = previous.map_or(line_start, |i| markers[i].end);
            let base = from.max(line.start);
            let text = &source[base..line.end.max(base)];
            let start = base + text.len() - text.trim_start_matches([' ', '\t']).len();
            let Some(rest) = source[start..end].strip_prefix('>') else {
                continue;
            };
            let marker_end = start + 1 + usize::from(rest.starts_with(' '));
            // A list marker can sit between the line start or an outer quote and this one.
            let leads = source[from..start].trim().is_empty();
            match previous {
                Some(i) if leads => markers[i].end = marker_end,
                _ => markers.insert(next, if leads { from } else { start }..marker_end),
            }
        }
    }
    (quotes, markers)
}

#[cfg(test)]
mod tests {
    use crate::document_spans;

    fn parse(source: &str) -> (Vec<(&str, usize)>, Vec<&str>) {
        let spans = document_spans(source);
        (
            spans
                .quotes
                .iter()
                .map(|quote| (&source[quote.source.clone()], quote.depth))
                .collect(),
            spans
                .quote_markers
                .iter()
                .map(|marker| &source[marker.clone()])
                .collect(),
        )
    }

    #[test]
    fn quotes_cover_whole_lines_including_lazy_continuations() {
        let (quotes, markers) = parse("Intro:\r\n > **one** 🌿\r\n>two\r\nlazy\r\n>\r\n\r\nAfter");
        assert_eq!(quotes, [(" > **one** 🌿\r\n>two\r\nlazy\r\n>", 0)]);
        assert_eq!(markers, [" > ", ">", ">"]);
    }

    #[test]
    fn nested_quotes_report_their_depth_and_merge_adjacent_markers() {
        let (quotes, markers) = parse("> a\n> > b\n>> c\n>\n> d\n\n> e");
        assert_eq!(
            quotes,
            [("> a\n> > b\n>> c\n>\n> d", 0), ("> > b\n>> c", 1), ("> e", 0)]
        );
        assert_eq!(markers, ["> ", "> > ", ">> ", ">", "> ", "> "]);
    }

    #[test]
    fn quote_markers_leave_quoted_code_and_list_prefixes_alone() {
        let (_, markers) = parse("> ```\n> > code\n> ```");
        assert_eq!(markers, ["> ", "> ", "> "]);

        let source = "- > in list\n  > more\n\n> - > nested";
        let spans = document_spans(source);
        let starts: Vec<_> = spans.quote_markers.iter().map(|m| m.start).collect();
        assert_eq!(starts, [2, 12, 22, 26]);
        assert_eq!(spans.quotes[1].depth, 0);
        assert_eq!(spans.quotes[2].depth, 1);

        assert!(document_spans("```\n> code\n```\n\n\\> text\n").quotes.is_empty());
    }
}
