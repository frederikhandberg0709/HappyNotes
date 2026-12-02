use std::ops::Range;

use pulldown_cmark::{Event, LinkType, Options, Parser, Tag, TagEnd};

use crate::{MediaSpan, MediaSyntax};

pub struct DisplayMath {
    pub source: Range<usize>,
    pub tex: String,
}

pub struct ReadingSpans {
    pub hidden_blocks: Vec<Range<usize>>,
    pub links: Vec<(Range<usize>, String)>,
    pub inline_media: Vec<MediaSpan>,
    pub inline_code: Vec<Range<usize>>,
    pub hidden_markers: Vec<Range<usize>>,
    pub headings: Vec<crate::HeadingSpan>,
    pub quotes: Vec<Range<usize>>,
    pub rules: Vec<Range<usize>>,
    pub math_blocks: Vec<DisplayMath>,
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
        math_blocks: Vec::new(),
    };
    let mut image: Option<MediaSpan> = None;
    let mut quote_end = 0;
    for (event, range) in parser.into_offset_iter() {
        if range.is_empty() {
            continue;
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
                    image = Some(MediaSpan {
                        syntax: MediaSyntax::Markdown,
                        paragraph: range.start - before.len()..range.end + after.len(),
                        source: range,
                        reference: dest_url.into_string(),
                        target: None,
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
            Event::DisplayMath(tex) => {
                // A block overlay claims complete document lines. Leave adjacent
                // prose alone when a display expression shares a line with it.
                let before = source[..range.start].rsplit(['\r', '\n']).next().unwrap();
                let after = source[range.end..].split(['\r', '\n']).next().unwrap();
                if before.trim().is_empty() && after.trim().is_empty() {
                    result.math_blocks.push(DisplayMath {
                        source: range.start - before.len()..range.end + after.len(),
                        tex: tex.into_string(),
                    });
                }
            }
            _ => {}
        }
    }
    result
}
