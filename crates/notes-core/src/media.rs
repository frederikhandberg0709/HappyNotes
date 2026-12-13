use std::ops::Range;

use crate::range_is_active;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum MediaSyntax {
    /// Standard Markdown image (`![alt](dest)`, reference-style `![alt][id]`, `![id][]`, `![id]`).
    Markdown,
    /// Wiki embed (`![[name]]`, `![[name|width]]`, `![[name|UUID|width]]`, `![[name|UUID]]`).
    Wiki,
}

#[derive(Clone, Debug, PartialEq)]
pub struct MediaSpan {
    pub syntax: MediaSyntax,
    /// Complete media construct in UTF-8 bytes.
    pub source: Range<usize>,
    /// Containing top-level paragraph range, excluding trailing `\r` / `\n`, in UTF-8 bytes.
    pub paragraph: Range<usize>,
    /// Alt-text range inside a Markdown image (`![label](...)`), in UTF-8 bytes.
    pub label: Option<Range<usize>>,
    /// Target path/URL range inside a wiki embed (`![[target]]`) or inline Markdown image (`![alt](target)`), in UTF-8 bytes.
    pub target: Option<Range<usize>>,
    /// Decoded Markdown destination or wiki embed target name.
    pub reference: String,
    /// Markdown alt text (empty for wiki embeds).
    pub alt: String,
    /// Optional wiki attachment UUID preserved for future indexing.
    pub uuid: Option<String>,
    /// Optional finite positive requested width in logical units.
    pub requested_width: Option<f64>,
}

impl MediaSpan {
    /// A caret inside the media paragraph (including boundaries) or any overlapping selection
    /// reveals the source above the preview.
    pub fn is_active(&self, selection: &Range<usize>) -> bool {
        range_is_active(&self.paragraph, selection)
    }

    /// The target path/URL range styled as a link when a media embed's source is visible.
    pub fn editable_target(&self) -> Option<Range<usize>> {
        self.target.clone()
    }

    /// The syntax delimiters styled as faded syntax markers when a media embed's source is visible.
    pub fn delimiters(&self) -> Vec<Range<usize>> {
        match self.syntax {
            MediaSyntax::Wiki => {
                if let Some(target) = self.target.clone() {
                    vec![self.source.start..target.start, target.end..self.source.end]
                } else {
                    Vec::new()
                }
            }
            MediaSyntax::Markdown => {
                if let Some(label) = self.label.clone() {
                    if let Some(target) = self.target.clone() {
                        vec![
                            self.source.start..label.start,
                            label.end..target.start,
                            target.end..self.source.end,
                        ]
                    } else {
                        vec![self.source.start..label.start, label.end..self.source.end]
                    }
                } else {
                    Vec::new()
                }
            }
        }
    }
}

pub(crate) fn trim_line_breaks(source: &str, range: Range<usize>) -> Range<usize> {
    let bytes = source.as_bytes();
    let mut start = range.start;
    while start > 0 && matches!(bytes[start - 1], b' ' | b'\t') {
        start -= 1;
    }
    let text = &source[start..range.end];
    let trimmed = text.trim_end_matches(['\r', '\n']);
    start..start + trimmed.len()
}

pub(crate) fn trim_whitespace_range(source: &str, range: Range<usize>) -> Range<usize> {
    let text = &source[range.clone()];
    let leading = text.len() - text.trim_start().len();
    let trimmed = text[leading..].trim_end();
    let start = range.start + leading;
    start..start + trimmed.len()
}

/// Split `range` into individual line ranges, excluding trailing `\r` / `\n` characters.
pub(crate) fn line_ranges(source: &str, range: Range<usize>) -> Vec<Range<usize>> {
    let bytes = source.as_bytes();
    let mut lines = Vec::new();
    let mut line_start = range.start;
    let mut i = range.start;
    while i < range.end {
        if bytes[i] == b'\r' {
            lines.push(line_start..i);
            if i + 1 < range.end && bytes[i + 1] == b'\n' {
                i += 2;
            } else {
                i += 1;
            }
            line_start = i;
        } else if bytes[i] == b'\n' {
            lines.push(line_start..i);
            i += 1;
            line_start = i;
        } else {
            i += 1;
        }
    }
    if line_start <= range.end {
        lines.push(line_start..range.end);
    }
    lines
}

/// Parse a standalone wiki embed when `trimmed` is the sole non-whitespace content
/// of a top-level paragraph and contains no inline code or raw HTML.
pub(crate) fn parse_wiki_embed(
    source: &str,
    trimmed: Range<usize>,
    paragraph: Range<usize>,
) -> Option<MediaSpan> {
    let raw = &source[trimmed.clone()];
    if raw.len() < 5 || !raw.starts_with("![[") || !raw.ends_with("]]") {
        return None;
    }
    if raw.contains(['\r', '\n']) {
        return None;
    }
    let inner = &raw[3..raw.len() - 2];
    if inner.contains("[[") || inner.contains("]]") {
        return None;
    }
    // Reject escaped closing delimiter like `![[foo\]]`.
    if inner
        .bytes()
        .rev()
        .take_while(|&b| b == b'\\')
        .count()
        % 2
        != 0
    {
        return None;
    }

    let parts: Vec<&str> = inner.split('|').collect();
    let (reference, uuid, requested_width) = match parts.as_slice() {
        [name] => {
            let name = name.trim();
            if name.is_empty() {
                return None;
            }
            (name.to_string(), None, None)
        }
        [name, second] => {
            let name = name.trim();
            let second = second.trim();
            if name.is_empty() || second.is_empty() {
                return None;
            }
            if let Some(width) = parse_positive_width(second) {
                (name.to_string(), None, Some(width))
            } else if is_uuid(second) {
                (name.to_string(), Some(second.to_string()), None)
            } else {
                return None;
            }
        }
        [name, uuid_part, width_part] => {
            let name = name.trim();
            let uuid_part = uuid_part.trim();
            let width_part = width_part.trim();
            if name.is_empty() || uuid_part.is_empty() {
                return None;
            }
            let width = parse_positive_width(width_part)?;
            (name.to_string(), Some(uuid_part.to_string()), Some(width))
        }
        _ => return None,
    };

    let name_part = parts[0];
    let leading_ws = name_part.len() - name_part.trim_start().len();
    let target_start = trimmed.start + 3 + leading_ws;
    let target_end = target_start + reference.len();

    Some(MediaSpan {
        syntax: MediaSyntax::Wiki,
        source: trimmed,
        paragraph,
        label: None,
        target: Some(target_start..target_end),
        reference,
        alt: String::new(),
        uuid,
        requested_width,
    })
}

/// Extract the `(label, target)` byte ranges for a `pulldown-cmark`-parsed Markdown image.
pub(crate) fn markdown_image_parts(
    source: &str,
    range: Range<usize>,
) -> (Option<Range<usize>>, Option<Range<usize>>) {
    let raw = &source[range.clone()];
    if !raw.starts_with("![") {
        return (None, None);
    }
    let Some(close_bracket) = find_closing_bracket(raw) else {
        return (None, None);
    };
    let label = range.start + 2..range.start + close_bracket;
    let suffix = &raw[close_bracket..];
    let target = crate::link_destination(suffix, label.end);
    (Some(label), target)
}

fn find_closing_bracket(raw: &str) -> Option<usize> {
    let bytes = raw.as_bytes();
    let mut i = 2;
    let mut bracket_depth = 0usize;
    while i < bytes.len() {
        match bytes[i] {
            b'\\' if i + 1 < bytes.len() => {
                i += 2;
                continue;
            }
            b'[' => bracket_depth += 1,
            b']' => {
                if bracket_depth == 0 {
                    return Some(i);
                }
                bracket_depth -= 1;
            }
            _ => {}
        }
        i += 1;
    }
    None
}

/// Parse a standalone Markdown inline image `![alt](destination)` whose destination
/// contains unescaped spaces (which strict CommonMark rejects unless wrapped in `<...>`
/// or percent-encoded).
pub(crate) fn parse_relaxed_markdown_image(
    source: &str,
    trimmed: Range<usize>,
    paragraph: Range<usize>,
) -> Option<MediaSpan> {
    let raw = &source[trimmed.clone()];
    if raw.len() < 5 || !raw.starts_with("![") || raw.starts_with("![[") || !raw.ends_with(')') {
        return None;
    }
    if raw.contains(['\r', '\n']) {
        return None;
    }

    let bytes = raw.as_bytes();
    let close_bracket = find_closing_bracket(raw)?;
    if bytes.get(close_bracket + 1) != Some(&b'(') {
        return None;
    }

    let dest_start = close_bracket + 2;
    let dest_end = raw.len() - 1;
    let mut paren_depth = 0usize;
    let mut j = dest_start;
    while j < dest_end {
        match bytes[j] {
            b'\\' if j + 1 < dest_end => {
                j += 2;
                continue;
            }
            b'(' => paren_depth += 1,
            b')' => {
                if paren_depth == 0 {
                    return None;
                }
                paren_depth -= 1;
            }
            _ => {}
        }
        j += 1;
    }
    if paren_depth != 0 {
        return None;
    }

    let raw_dest = &raw[dest_start..dest_end];
    let leading_ws = raw_dest.len() - raw_dest.trim_start().len();
    let mut target_start = trimmed.start + dest_start + leading_ws;
    let mut reference = raw_dest[leading_ws..].trim_end();
    if reference.starts_with('<') && reference.ends_with('>') && reference.len() >= 2 {
        let inner = &reference[1..reference.len() - 1];
        let inner_leading = inner.len() - inner.trim_start().len();
        target_start += 1 + inner_leading;
        reference = inner[inner_leading..].trim_end();
    }
    if reference.is_empty() || reference.contains(['<', '>']) {
        return None;
    }
    let target_end = target_start + reference.len();

    let alt = extract_alt_text(&raw[2..close_bracket]);

    Some(MediaSpan {
        syntax: MediaSyntax::Markdown,
        source: trimmed.clone(),
        paragraph,
        label: Some(trimmed.start + 2..trimmed.start + close_bracket),
        target: Some(target_start..target_end),
        reference: reference.to_string(),
        alt,
        uuid: None,
        requested_width: None,
    })
}

fn extract_alt_text(raw_alt: &str) -> String {
    if raw_alt.is_empty() {
        return String::new();
    }
    let parser = pulldown_cmark::Parser::new_ext(
        raw_alt,
        pulldown_cmark::Options::ENABLE_STRIKETHROUGH | pulldown_cmark::Options::ENABLE_MATH,
    );
    let mut out = String::new();
    for event in parser {
        match event {
            pulldown_cmark::Event::Text(text) | pulldown_cmark::Event::Code(text) => {
                out.push_str(&text);
            }
            pulldown_cmark::Event::SoftBreak | pulldown_cmark::Event::HardBreak => {
                out.push(' ');
            }
            _ => {}
        }
    }
    out
}

fn parse_positive_width(value: &str) -> Option<f64> {
    let parsed = value.parse::<f64>().ok()?;
    (parsed.is_finite() && parsed > 0.0).then_some(parsed)
}

fn is_uuid(value: &str) -> bool {
    let bytes = value.as_bytes();
    if bytes.len() != 36 {
        return false;
    }
    bytes.iter().enumerate().all(|(idx, &byte)| match idx {
        8 | 13 | 18 | 23 => byte == b'-',
        _ => byte.is_ascii_hexdigit(),
    })
}

/// Largest size a media provider decodes before display scaling (logical units).
pub const MEDIA_PROVIDER_MAX_WIDTH: f64 = 800.0;
pub const MEDIA_PROVIDER_MAX_HEIGHT: f64 = 400.0;
/// Narrowest width an explicitly sized or tiny preview is shown at.
pub const MEDIA_MIN_EXPLICIT_WIDTH: f64 = 50.0;
/// Tallest a media block (preview plus caption) may grow before it is scaled down.
pub const MEDIA_MAX_BLOCK_HEIGHT: f64 = 400.0;
pub const MEDIA_BASE_CAPTION_HEIGHT: f64 = 25.0;
pub const MEDIA_BASE_CAPTION_FONT_SIZE: f64 = 13.0;

/// Display size of an inline media preview inside a note, in logical units.
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct MediaLayout {
    pub media_width: f64,
    pub media_height: f64,
    pub caption_height: f64,
    pub caption_font_size: f64,
    /// `media_height + caption_height`: the height a frontend reports back through
    /// `PresentationRequest::media_heights`.
    pub total_height: f64,
}

/// Sizes an inline image or video preview from its natural pixel size, the text
/// column width, and the width requested in the source (`![[name|300]]`).
///
/// Every frontend uses this so a note lays out media identically on desktop and mobile.
/// Returns an all-zero layout for unknown natural sizes or a collapsed column.
pub fn compute_media_layout(
    natural_width: f64,
    natural_height: f64,
    available_width: f64,
    requested_width: f64,
    is_wiki: bool,
    has_caption: bool,
    clamp_block_height: bool,
) -> MediaLayout {
    if !(natural_width > 0.0 && natural_height > 0.0 && available_width > 0.0) {
        return MediaLayout::default();
    }
    let provider_scale = 1.0_f64
        .min(MEDIA_PROVIDER_MAX_WIDTH / natural_width)
        .min(MEDIA_PROVIDER_MAX_HEIGHT / natural_height);
    let base_width = natural_width * provider_scale;
    let base_height = natural_height * provider_scale;
    let base_caption = if has_caption { MEDIA_BASE_CAPTION_HEIGHT } else { 0.0 };
    let base_total = base_height + base_caption;

    let desired_width = if is_wiki && requested_width > 0.0 {
        requested_width.max(MEDIA_MIN_EXPLICIT_WIDTH).min(available_width)
    } else if is_wiki {
        base_width.min(available_width)
    } else {
        base_width.max(MEDIA_MIN_EXPLICIT_WIDTH).min(available_width)
    };

    let mut scale = desired_width / base_width;
    if clamp_block_height && base_total * scale > MEDIA_MAX_BLOCK_HEIGHT {
        scale = MEDIA_MAX_BLOCK_HEIGHT / base_total;
    }

    let media_height = base_height * scale;
    let caption_height = base_caption * scale;
    MediaLayout {
        media_width: base_width * scale,
        media_height,
        caption_height,
        caption_font_size: if has_caption {
            (MEDIA_BASE_CAPTION_FONT_SIZE * scale).max(1.0)
        } else {
            0.0
        },
        total_height: media_height + caption_height,
    }
}

#[cfg(test)]
mod tests {
    use crate::{document_spans, MediaSyntax};

    #[test]
    fn parses_standalone_markdown_images_including_reference_styles() {
        let source = "📝 Intro\n\n\
            ![A **caption**](images/my%20photo.png)\n\n\
            ![](<folder/space name.jpg> \"title\")\n\n\
            ![Ref caption][pic]\n\n\
            ![pic][]\n\n\
            ![pic]\n\n\
            [pic]: ./assets/ref.webp";
        let spans = document_spans(source);
        assert_eq!(spans.media.len(), 5);

        assert_eq!(spans.media[0].syntax, MediaSyntax::Markdown);
        assert_eq!(
            &source[spans.media[0].source.clone()],
            "![A **caption**](images/my%20photo.png)"
        );
        assert_eq!(spans.media[0].reference, "images/my%20photo.png");
        assert_eq!(spans.media[0].alt, "A caption");
        assert_eq!(spans.media[0].uuid, None);
        assert_eq!(spans.media[0].requested_width, None);

        assert_eq!(spans.media[1].reference, "folder/space name.jpg");
        assert_eq!(spans.media[1].alt, "");

        assert_eq!(
            &source[spans.media[2].source.clone()],
            "![Ref caption][pic]"
        );
        assert_eq!(spans.media[2].reference, "./assets/ref.webp");
        assert_eq!(spans.media[2].alt, "Ref caption");

        assert_eq!(&source[spans.media[3].source.clone()], "![pic][]");
        assert_eq!(spans.media[3].reference, "./assets/ref.webp");
        assert_eq!(spans.media[3].alt, "pic");

        assert_eq!(&source[spans.media[4].source.clone()], "![pic]");
        assert_eq!(spans.media[4].reference, "./assets/ref.webp");
        assert_eq!(spans.media[4].alt, "pic");
    }

    #[test]
    fn parses_wiki_embeds_with_optional_uuid_and_width() {
        let source = "📝\n\n\
            ![[my_photo_1.png]]\n\n  \
            ![[folder/shot.jpg|320]]  \n\n\
            ![[clip.png|550e8400-e29b-41d4-a716-446655440000|240.5]]\n\n\
            ![[only_uuid.png|550e8400-e29b-41d4-a716-446655440000]]";
        let spans = document_spans(source);
        assert_eq!(spans.media.len(), 4);
        // Underscores inside wiki embed filenames must not create spurious emphasis spans.
        assert!(spans.inlines.is_empty());

        assert_eq!(spans.media[0].syntax, MediaSyntax::Wiki);
        assert_eq!(spans.media[0].reference, "my_photo_1.png");
        assert_eq!(
            &source[spans.media[0].editable_target().unwrap()],
            "my_photo_1.png"
        );
        let delims0 = spans.media[0].delimiters();
        assert_eq!(delims0.len(), 2);
        assert_eq!(&source[delims0[0].clone()], "![[");
        assert_eq!(&source[delims0[1].clone()], "]]");
        assert_eq!(spans.media[0].uuid, None);
        assert_eq!(spans.media[0].requested_width, None);

        assert_eq!(
            &source[spans.media[1].source.clone()],
            "![[folder/shot.jpg|320]]"
        );
        assert_eq!(
            &source[spans.media[1].editable_target().unwrap()],
            "folder/shot.jpg"
        );
        let delims1 = spans.media[1].delimiters();
        assert_eq!(delims1.len(), 2);
        assert_eq!(&source[delims1[0].clone()], "![[");
        assert_eq!(&source[delims1[1].clone()], "|320]]");
        assert_eq!(
            &source[spans.media[1].paragraph.clone()],
            "  ![[folder/shot.jpg|320]]  "
        );
        assert_eq!(spans.media[1].reference, "folder/shot.jpg");
        assert_eq!(spans.media[1].requested_width, Some(320.0));

        assert_eq!(spans.media[2].reference, "clip.png");
        assert_eq!(
            spans.media[2].uuid.as_deref(),
            Some("550e8400-e29b-41d4-a716-446655440000")
        );
        assert_eq!(spans.media[2].requested_width, Some(240.5));

        assert_eq!(spans.media[3].reference, "only_uuid.png");
        assert_eq!(
            spans.media[3].uuid.as_deref(),
            Some("550e8400-e29b-41d4-a716-446655440000")
        );
        assert_eq!(spans.media[3].requested_width, None);
    }

    #[test]
    fn excludes_inline_nested_escaped_code_and_malformed_media() {
        let source = "\
Inline ![alt](a.png) text

![[a.png]] and more

> ![quoted](a.png)

> ![[quoted.png]]

- ![listed](a.png)

- ![[listed.png]]

| Col |
| --- |
| ![in table](a.png) |

| Col |
| --- |
| ![[in-table.png]] |

\\![escaped](a.png)

\\![[escaped.png]]

`![inline code](a.png)`

`![[inline-code.png]]`

![[`code.png`]]

```
![fenced](a.png)
![[fenced.png]]
```

    ![indented](a.png)
    ![[indented.png]]

![empty]()

![[]]

![[a.png|0]]

![[a.png|-50]]

![[a.png|NaN]]

![[a.png|inf]]

![[a.png|not-a-width]]

![[a.png|uuid|bad]]

![[a.png|uuid|100|extra]]

![[a.png]] ![[b.png]]

![[unclosed.png

![[escaped-end.png\\]]";
        let spans = document_spans(source);
        assert!(
            spans.media.is_empty(),
            "unexpected media spans: {:?}",
            spans.media
        );
    }

    #[test]
    fn activates_media_by_caret_and_selection_rules() {
        let source = "Before\n\n![alt](photo.png)\n\nAfter";
        let spans = document_spans(source);
        assert_eq!(spans.media.len(), 1);
        let media = &spans.media[0];

        assert!(!media.is_active(&(0..0)));
        assert!(!media.is_active(&(media.paragraph.start - 1..media.paragraph.start - 1)));
        assert!(media.is_active(&(media.paragraph.start..media.paragraph.start)));
        assert!(media.is_active(&(media.paragraph.start + 5..media.paragraph.start + 5)));
        assert!(media.is_active(&(media.paragraph.end..media.paragraph.end)));
        assert!(!media.is_active(&(media.paragraph.end + 1..media.paragraph.end + 1)));

        // Nonempty selection overlapping vs non-overlapping
        assert!(!media.is_active(&(0..media.paragraph.start)));
        assert!(media.is_active(&(0..media.paragraph.start + 1)));
        assert!(media.is_active(&(media.paragraph.end - 1..source.len())));
        assert!(!media.is_active(&(media.paragraph.end..source.len())));
    }

    #[test]
    fn parses_standalone_media_lines_without_blank_lines() {
        let source = "\
# New feature
It's now possible to **collapse headings** in `Markdown` files.
![[Behind the Seams- How We Create Durable, Stylish Denim.mp4]]
## A heading
Some content below the heading.
  ![[assets/CleanShot 2026-06-05 at 10.20.29.mp4]]  
![Photo](photo.png)
Lorem ipsum dolor sit amet.";
        let spans = document_spans(source);
        assert_eq!(spans.media.len(), 3);

        assert_eq!(spans.media[0].syntax, MediaSyntax::Wiki);
        assert_eq!(
            spans.media[0].reference,
            "Behind the Seams- How We Create Durable, Stylish Denim.mp4"
        );
        assert_eq!(
            &source[spans.media[0].paragraph.clone()],
            "![[Behind the Seams- How We Create Durable, Stylish Denim.mp4]]"
        );

        assert_eq!(spans.media[1].syntax, MediaSyntax::Wiki);
        assert_eq!(
            spans.media[1].reference,
            "assets/CleanShot 2026-06-05 at 10.20.29.mp4"
        );
        assert_eq!(
            &source[spans.media[1].paragraph.clone()],
            "  ![[assets/CleanShot 2026-06-05 at 10.20.29.mp4]]  "
        );
        assert_eq!(
            &source[spans.media[1].source.clone()],
            "![[assets/CleanShot 2026-06-05 at 10.20.29.mp4]]"
        );

        assert_eq!(spans.media[2].syntax, MediaSyntax::Markdown);
        assert_eq!(spans.media[2].reference, "photo.png");
        assert_eq!(spans.media[2].alt, "Photo");
        assert_eq!(&source[spans.media[2].paragraph.clone()], "![Photo](photo.png)");

        // Caret on adjacent text lines in the same Markdown paragraph must not activate the embed.
        let before_line_end = spans.media[1].paragraph.start - 1;
        assert!(!spans.media[1].is_active(&(before_line_end..before_line_end)));
        assert!(spans.media[1].is_active(&(spans.media[1].paragraph.start..spans.media[1].paragraph.start)));
        assert!(!spans.media[1].is_active(&(spans.media[2].paragraph.start..spans.media[2].paragraph.start)));
    }

    #[test]
    fn parses_adjacent_media_lines_with_crlf_and_still_excludes_code_on_same_line() {
        let source = "Intro\r\n![[clip.mp4]]\r\n![[`code.mp4`]]\r\n![alt](img.png)\r\nOutro";
        let spans = document_spans(source);
        assert_eq!(spans.media.len(), 2);
        assert_eq!(spans.media[0].reference, "clip.mp4");
        assert_eq!(&source[spans.media[0].paragraph.clone()], "![[clip.mp4]]");
        assert_eq!(spans.media[1].reference, "img.png");
        assert_eq!(&source[spans.media[1].paragraph.clone()], "![alt](img.png)");
    }

    #[test]
    fn parses_standalone_markdown_images_with_unescaped_spaces_in_destination() {
        let source = "\
![alt](Assets/Behind the Seams- How We Create Durable, Stylish Denim.mp4)

![A **caption**](Assets/My (Final) Shot.png)

![first](a b.png) ![second](c d.png)

\\![escaped](a b.png)

Inline ![alt](a b.png) text";
        let spans = document_spans(source);
        assert_eq!(spans.media.len(), 2);

        assert_eq!(spans.media[0].syntax, MediaSyntax::Markdown);
        assert_eq!(
            spans.media[0].reference,
            "Assets/Behind the Seams- How We Create Durable, Stylish Denim.mp4"
        );
        assert_eq!(spans.media[0].alt, "alt");
        assert_eq!(
            &source[spans.media[0].editable_target().unwrap()],
            "Assets/Behind the Seams- How We Create Durable, Stylish Denim.mp4"
        );
        let delims: Vec<&str> = spans.media[0]
            .delimiters()
            .into_iter()
            .map(|r| &source[r])
            .collect();
        assert_eq!(delims, vec!["![", "](", ")"]);

        assert_eq!(spans.media[1].syntax, MediaSyntax::Markdown);
        assert_eq!(spans.media[1].reference, "Assets/My (Final) Shot.png");
        assert_eq!(spans.media[1].alt, "A caption");

        let attachments = crate::document_attachments(source);
        assert_eq!(attachments.len(), 2);
        assert_eq!(
            attachments[0].reference,
            "Assets/Behind the Seams- How We Create Durable, Stylish Denim.mp4"
        );
        assert_eq!(attachments[0].label, "alt");
        assert_eq!(attachments[1].reference, "Assets/My (Final) Shot.png");
        assert_eq!(attachments[1].label, "A caption");
    }

    #[test]
    fn media_layout_matches_desktop_sizing_rules() {
        use super::compute_media_layout;

        // A large photo is capped by the provider box, then by the 400pt block height.
        let photo = compute_media_layout(4000.0, 3000.0, 700.0, 0.0, false, false, true);
        assert!((photo.media_height - 400.0).abs() < 1e-9);
        assert!((photo.media_width - 533.333_333_333).abs() < 1e-6);
        assert_eq!(photo.total_height, photo.media_height);

        // A narrow column scales the preview down to fit.
        let narrow = compute_media_layout(800.0, 400.0, 300.0, 0.0, false, true, true);
        assert!((narrow.media_width - 300.0).abs() < 1e-9);
        assert!((narrow.media_height - 150.0).abs() < 1e-9);
        assert!(narrow.caption_height > 0.0 && narrow.caption_font_size > 0.0);

        // Wiki embeds honour an explicit width, never below the minimum.
        let wiki = compute_media_layout(400.0, 200.0, 700.0, 10.0, true, false, true);
        assert!((wiki.media_width - 50.0).abs() < 1e-9);
        let tiny = compute_media_layout(20.0, 20.0, 700.0, 0.0, true, false, true);
        assert!((tiny.media_width - 20.0).abs() < 1e-9);

        assert_eq!(
            compute_media_layout(0.0, 10.0, 700.0, 0.0, false, false, true).total_height,
            0.0
        );
    }
}
