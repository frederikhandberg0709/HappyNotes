use std::ops::Range;

use pulldown_cmark::{Event, LinkType, Options, Parser, Tag, TagEnd};

use crate::{MediaSpan, MediaSyntax};

#[derive(Debug)]
pub struct ReadingSpans {
    pub hidden_blocks: Vec<Range<usize>>,
    pub links: Vec<(Range<usize>, String)>,
    pub inline_media: Vec<MediaSpan>,
    pub inline_code: Vec<Range<usize>>,
    pub hidden_markers: Vec<Range<usize>>,
    pub headings: Vec<crate::HeadingSpan>,
    pub quotes: Vec<Range<usize>>,
    pub rules: Vec<Range<usize>>,
    focus_blocks: Vec<Range<usize>>,
}

impl ReadingSpans {
    /// Full source lines of every Markdown block touched by the selection or caret.
    pub fn focus_range(&self, source: &str, selection: Range<usize>) -> Range<usize> {
        let first = self.focus_block_at(source, selection.start);
        if selection.is_empty() {
            return first;
        }
        // The end is exclusive, including when it sits at the start of the next block.
        let (last, _) = source[selection.clone()].char_indices().next_back().unwrap();
        first.start..self.focus_block_at(source, selection.start + last).end
    }

    fn focus_block_at(&self, source: &str, caret: usize) -> Range<usize> {
        let index = self.focus_blocks.partition_point(|block| block.end < caret);
        if let Some(block) = self
            .focus_blocks
            .get(index)
            .filter(|block| block.start <= caret)
        {
            return block.clone();
        }
        source_line_range(source, caret..caret)
    }
}

fn source_line_range(source: &str, range: Range<usize>) -> Range<usize> {
    let start = source[..range.start]
        .rfind(['\r', '\n'])
        .map_or(0, |pos| pos + 1);
    let end = source[range.end..]
        .find(['\r', '\n'])
        .map_or(source.len(), |pos| range.end + pos);
    start..end
}

pub fn reading_spans(source: &str) -> ReadingSpans {
    let parser = Parser::new_ext(
        source,
        Options::ENABLE_MATH | Options::ENABLE_TABLES | Options::ENABLE_STRIKETHROUGH,
    );
    let mut result = ReadingSpans {
        hidden_blocks: parser
            .reference_definitions()
            .iter()
            .map(|(_, def)| def.span.clone())
            .collect(),
        links: Vec::new(),
        inline_media: Vec::new(),
        inline_code: Vec::new(),
        hidden_markers: Vec::new(),
        headings: Vec::new(),
        quotes: Vec::new(),
        rules: Vec::new(),
        focus_blocks: Vec::new(),
    };
    let mut image: Option<MediaSpan> = None;
    let mut quote_end = 0;
    for (event, range) in parser.into_offset_iter() {
        if range.is_empty() {
            continue;
        }
        if matches!(
            event,
            Event::Start(Tag::Paragraph | Tag::Heading { .. } | Tag::CodeBlock(_) | Tag::Table(_))
        ) {
            let block = crate::media::trim_line_breaks(source, range.clone());
            result.focus_blocks.push(source_line_range(source, block));
        }
        match event {
            Event::Start(Tag::Link {
                dest_url,
                link_type,
                ..
            }) => {
                let url = if link_type == LinkType::Email {
                    format!("mailto:{dest_url}")
                } else {
                    dest_url.into_string()
                };
                result.links.push((range, url));
            }
            Event::Start(Tag::Heading { level, .. }) => {
                if crate::atx_heading(source, range.clone(), level as u8).is_none() {
                    let mut lines = crate::media::line_ranges(source, range.clone());
                    let underline = lines
                        .pop()
                        .filter(|line| !line.is_empty())
                        .or_else(|| lines.pop());
                    if let Some(underline) = underline.filter(|line| {
                        !source[line.clone()].trim().is_empty()
                            && source[line.clone()]
                                .trim()
                                .bytes()
                                .all(|b| matches!(b, b'=' | b'-'))
                    }) {
                        result.headings.push(crate::HeadingSpan {
                            level: level as u8,
                            source: range.start
                                ..lines.last().map_or(underline.start, |line| line.end),
                            markers: Vec::new(),
                        });
                        result.hidden_blocks.push(underline);
                    }
                }
            }
            Event::Start(Tag::BlockQuote(_)) if range.end > quote_end => {
                quote_end = range.end;
                for line in crate::media::line_ranges(source, range.clone()) {
                    let prefix = source[line.clone()].trim_start_matches([' ', '\t']);
                    let mut end = line.end - prefix.len();
                    while source.as_bytes().get(end) == Some(&b'>') {
                        end += 1;
                        if source.as_bytes().get(end) == Some(&b' ') {
                            end += 1;
                        }
                    }
                    if end > line.start && prefix.starts_with('>') {
                        result.hidden_markers.push(line.start..end);
                    }
                }
                result.quotes.push(range);
            }
            Event::Rule => result
                .rules
                .push(crate::media::trim_line_breaks(source, range)),
            Event::Start(Tag::Image { dest_url, .. }) if image.is_none() => {
                let before = source[..range.start].rsplit(['\r', '\n']).next().unwrap();
                let after = source[range.end..].split(['\r', '\n']).next().unwrap();
                if !dest_url.is_empty() && (!before.trim().is_empty() || !after.trim().is_empty()) {
                    let (label, target) = crate::media::markdown_image_parts(source, range.clone());
                    image = Some(MediaSpan {
                        syntax: MediaSyntax::Markdown,
                        paragraph: range.start - before.len()..range.end + after.len(),
                        source: range,
                        label,
                        target,
                        reference: dest_url.into_string(),
                        alt: String::new(),
                        uuid: None,
                        requested_width: None,
                    });
                }
            }
            Event::End(TagEnd::Image) => {
                if image.as_ref().is_some_and(|image| image.source == range) {
                    result.inline_media.push(image.take().unwrap());
                }
            }
            Event::Text(text) | Event::Code(text) if image.is_some() => {
                image.as_mut().unwrap().alt.push_str(&text);
            }
            Event::Text(_)
                if range.start > 0
                    && source.as_bytes()[range.start - 1] == b'\\'
                    && source.as_bytes()[range.start].is_ascii_punctuation() =>
            {
                let slash_count = source.as_bytes()[..range.start]
                    .iter()
                    .rev()
                    .take_while(|&&byte| byte == b'\\')
                    .count();
                if slash_count % 2 == 1 {
                    result.hidden_markers.push(range.start - 1..range.start);
                }
            }
            Event::Code(_) => result.inline_code.push(range),
            _ => {}
        }
    }
    result
}

#[cfg(test)]
mod tests {
    use super::reading_spans;

    #[test]
    fn focus_range_keeps_multiline_markdown_blocks_together() {
        let source = "# Heading\r\n\r\nFirst line 🌿\r\nsecond line\r\n\r\n```\r\ncode\r\n```";
        let spans = reading_spans(source);
        for line in ["First", "second", "🌿"] {
            let pos = source.find(line).unwrap();
            let range = spans.focus_range(source, pos..pos);
            assert_eq!(&source[range], "First line 🌿\r\nsecond line");
        }
        assert_eq!(&source[spans.focus_range(source, 0..0)], "# Heading");
        assert_eq!(spans.focus_range(source, 11..11), 11..11);
        assert_eq!(
            &source[spans.focus_range(source, source.len()..source.len())],
            "```\r\ncode\r\n```"
        );
    }

    #[test]
    fn focus_range_expands_a_selection_without_including_its_exclusive_end() {
        let source = "First line\nstill first\n\nSecond 🌿 paragraph\n\nThird paragraph";
        let spans = reading_spans(source);
        let second = source.find("Second").unwrap();
        let emoji_end = source.find('🌿').unwrap() + '🌿'.len_utf8();
        assert_eq!(
            &source[spans.focus_range(source, 2..emoji_end)],
            "First line\nstill first\n\nSecond 🌿 paragraph"
        );
        assert_eq!(
            &source[spans.focus_range(source, 2..second)],
            "First line\nstill first\n"
        );
    }
}
