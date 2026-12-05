use std::ops::Range;

use pulldown_cmark::{Event, LinkType, Options, Parser, Tag, TagEnd};

use crate::with_collapsed_suffix;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum AttachmentSyntax {
    /// Standard Markdown image (`![alt](dest)`, reference-style `![alt][id]`, `![id][]`, `![id]`).
    MarkdownImage,
    /// Wiki embed (`![[name]]`, `![[name|width]]`, `![[name|UUID]]`, `![[name|UUID|width]]`).
    WikiEmbed,
    /// Markdown link referencing a local file or remote media/document asset (`[label](dest)`).
    MarkdownLink,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct AttachmentOccurrence {
    pub syntax: AttachmentSyntax,
    /// Full construct range in UTF-8 bytes.
    pub source: Range<usize>,
    /// Destination path or URL (or wiki embed target name).
    pub reference: String,
    /// Alt text (for Markdown images) or link text (for Markdown links), empty for wiki embeds.
    pub label: String,
    /// Optional wiki attachment UUID preserved from `![[name|UUID]]` / `![[name|UUID|width]]`.
    pub uuid: Option<String>,
}

struct PendingConstruct {
    syntax: AttachmentSyntax,
    source: Range<usize>,
    reference: String,
    label: String,
    depth: usize,
}

/// Discover all media and file attachments referenced in a Markdown document, in source order.
///
/// Includes:
/// - Standard Markdown images (standalone, inline, or inside lists, blockquotes, tables, headings)
/// - Wiki embeds (`![[...]]`) outside code blocks, inline code, links, and images
/// - Markdown links to local files or remote URLs whose path has a media/document/archive extension
pub fn document_attachments(source: &str) -> Vec<AttachmentOccurrence> {
    let mut attachments = Vec::new();
    let mut excluded_wiki_ranges: Vec<Range<usize>> = Vec::new();
    let mut pending_images: Vec<PendingConstruct> = Vec::new();
    let mut pending_links: Vec<PendingConstruct> = Vec::new();
    let mut in_code_block = false;

    let parser = Parser::new_ext(
        source,
        Options::ENABLE_STRIKETHROUGH
            | Options::ENABLE_TABLES
            | Options::ENABLE_TASKLISTS
            | Options::ENABLE_MATH,
    );

    for (event, range) in parser.into_offset_iter() {
        match event {
            Event::Start(Tag::CodeBlock(_)) => {
                in_code_block = true;
                excluded_wiki_ranges.push(range);
            }
            Event::End(TagEnd::CodeBlock) => {
                in_code_block = false;
            }
            Event::Code(text) if !in_code_block => {
                excluded_wiki_ranges.push(range);
                if let Some(img) = pending_images.last_mut() {
                    img.label.push_str(&text);
                }
                if let Some(link) = pending_links.last_mut() {
                    link.label.push_str(&text);
                }
            }
            Event::Html(_) | Event::InlineHtml(_) | Event::InlineMath(_) | Event::DisplayMath(_)
                if !in_code_block =>
            {
                excluded_wiki_ranges.push(range);
            }
            Event::Start(Tag::Image {
                link_type,
                dest_url,
                ..
            }) if !in_code_block => {
                let full_range = with_collapsed_suffix(source, range, link_type);
                excluded_wiki_ranges.push(full_range.clone());
                if let Some(img) = pending_images.last_mut() {
                    img.depth += 1;
                } else {
                    pending_images.push(PendingConstruct {
                        syntax: AttachmentSyntax::MarkdownImage,
                        source: full_range,
                        reference: dest_url.into_string(),
                        label: String::new(),
                        depth: 1,
                    });
                }
            }
            Event::End(TagEnd::Image) if !in_code_block => {
                if let Some(mut img) = pending_images.pop() {
                    img.depth -= 1;
                    if img.depth == 0 {
                        let reference = img.reference.trim().to_string();
                        if !reference.is_empty() {
                            attachments.push(AttachmentOccurrence {
                                syntax: img.syntax,
                                source: img.source,
                                reference,
                                label: img.label.trim().to_string(),
                                uuid: None,
                            });
                        }
                    } else {
                        pending_images.push(img);
                    }
                }
            }
            Event::Start(Tag::Link {
                link_type,
                dest_url,
                ..
            }) if !in_code_block => {
                let full_range = with_collapsed_suffix(source, range, link_type);
                excluded_wiki_ranges.push(full_range.clone());
                if link_type != LinkType::Email {
                    pending_links.push(PendingConstruct {
                        syntax: AttachmentSyntax::MarkdownLink,
                        source: full_range,
                        reference: dest_url.into_string(),
                        label: String::new(),
                        depth: 1,
                    });
                }
            }
            Event::End(TagEnd::Link) if !in_code_block => {
                if let Some(link) = pending_links.pop() {
                    let reference = link.reference.trim().to_string();
                    if is_link_attachment_reference(&reference) {
                        attachments.push(AttachmentOccurrence {
                            syntax: link.syntax,
                            source: link.source,
                            reference,
                            label: link.label.trim().to_string(),
                            uuid: None,
                        });
                    }
                }
            }
            Event::Text(text) if !in_code_block => {
                if let Some(img) = pending_images.last_mut() {
                    img.label.push_str(&text);
                }
                if let Some(link) = pending_links.last_mut() {
                    link.label.push_str(&text);
                }
            }
            _ => {}
        }
    }

    // Merge overlapping/adjacent excluded ranges so the wiki scanner can skip them in O(n).
    excluded_wiki_ranges.sort_by_key(|r| (r.start, r.end));
    let mut merged_excluded: Vec<Range<usize>> = Vec::with_capacity(excluded_wiki_ranges.len());
    for range in excluded_wiki_ranges {
        if let Some(last) = merged_excluded.last_mut() {
            if range.start <= last.end {
                last.end = last.end.max(range.end);
                continue;
            }
        }
        merged_excluded.push(range);
    }

    scan_wiki_embeds(source, &merged_excluded, &mut attachments);
    scan_relaxed_markdown_images(source, &merged_excluded, &mut attachments);

    attachments.sort_by_key(|item| (item.source.start, item.source.end));
    attachments.dedup_by(|a, b| a.source == b.source && a.syntax == b.syntax);
    attachments
}

fn scan_relaxed_markdown_images(
    source: &str,
    excluded: &[Range<usize>],
    out: &mut Vec<AttachmentOccurrence>,
) {
    for line_range in crate::media::line_ranges(source, 0..source.len()) {
        let trimmed = crate::media::trim_whitespace_range(source, line_range.clone());
        if trimmed.is_empty() {
            continue;
        }
        let overlaps_excluded = excluded
            .iter()
            .any(|r| r.start < trimmed.end && trimmed.start < r.end);
        if overlaps_excluded {
            continue;
        }
        if let Some(span) = crate::media::parse_relaxed_markdown_image(source, trimmed, line_range)
        {
            out.push(AttachmentOccurrence {
                syntax: AttachmentSyntax::MarkdownImage,
                source: span.source,
                reference: span.reference,
                label: span.alt.trim().to_string(),
                uuid: None,
            });
        }
    }
}

fn scan_wiki_embeds(
    source: &str,
    excluded: &[Range<usize>],
    out: &mut Vec<AttachmentOccurrence>,
) {
    let bytes = source.as_bytes();
    let len = bytes.len();
    let mut excl_idx = 0usize;
    let mut i = 0usize;

    while i + 5 <= len {
        while excl_idx < excluded.len() && excluded[excl_idx].end <= i {
            excl_idx += 1;
        }
        if excl_idx < excluded.len() && excluded[excl_idx].start <= i {
            i = excluded[excl_idx].end;
            continue;
        }

        if bytes[i] == b'!' && bytes[i + 1] == b'[' && bytes[i + 2] == b'[' {
            // Skip backslash-escaped `\![[...]]`.
            let backslashes = bytes[..i]
                .iter()
                .rev()
                .take_while(|&&b| b == b'\\')
                .count();
            if backslashes % 2 == 1 {
                i += 3;
                continue;
            }

            let scan_limit = excluded
                .get(excl_idx)
                .map_or(len, |r| r.start.min(len));
            let rest = &source[i + 3..scan_limit];
            let line_end = rest.find(['\r', '\n']).unwrap_or(rest.len());
            let line_slice = &rest[..line_end];

            if let Some(close_rel) = line_slice.find("]]") {
                let end = i + 3 + close_rel + 2;
                if let Some(span) = crate::media::parse_wiki_embed(source, i..end, i..end) {
                    out.push(AttachmentOccurrence {
                        syntax: AttachmentSyntax::WikiEmbed,
                        source: span.source,
                        reference: span.reference,
                        label: String::new(),
                        uuid: span.uuid,
                    });
                    i = end;
                    continue;
                }
            }
            i += 3;
            continue;
        }
        i += 1;
    }
}

/// Decide whether a Markdown link destination (`[label](dest)`) references a file/media attachment
/// rather than a webpage hyperlink, heading anchor, or email/protocol link.
fn is_link_attachment_reference(reference: &str) -> bool {
    let trimmed = reference.trim();
    if trimmed.is_empty() || trimmed.starts_with('#') {
        return false;
    }

    if let Some(scheme) = url_scheme(trimmed) {
        if scheme.eq_ignore_ascii_case("file") {
            return !trimmed.ends_with('/');
        }
        if scheme.eq_ignore_ascii_case("http") || scheme.eq_ignore_ascii_case("https") {
            return remote_url_has_attachment_extension(trimmed);
        }
        return false;
    }

    // Local relative or absolute path: strip optional `#fragment` and `?query` before checking.
    let path_part = strip_query_and_fragment(trimmed);
    if path_part.is_empty() || path_part.ends_with('/') || path_part.ends_with('\\') {
        return false;
    }
    true
}

fn remote_url_has_attachment_extension(url: &str) -> bool {
    let without_qf = strip_query_and_fragment(url);
    let Some(scheme_end) = without_qf.find("://") else {
        return false;
    };
    let after_scheme = &without_qf[scheme_end + 3..];
    let Some(path_start) = after_scheme.find('/') else {
        return false;
    };
    let path = &after_scheme[path_start + 1..];
    let file_name = path.rsplit('/').next().unwrap_or("");
    let Some((_, ext)) = file_name.rsplit_once('.') else {
        return false;
    };
    is_remote_attachment_extension(ext)
}

fn strip_query_and_fragment(value: &str) -> &str {
    let end = value.find(['?', '#']).unwrap_or(value.len());
    &value[..end]
}

fn url_scheme(value: &str) -> Option<&str> {
    let colon = value.find(':')?;
    if colon < 2 {
        return None;
    }
    let scheme = &value[..colon];
    let mut bytes = scheme.bytes();
    let first = bytes.next()?;
    if !first.is_ascii_alphabetic() {
        return None;
    }
    if bytes.all(|b| b.is_ascii_alphanumeric() || matches!(b, b'+' | b'-' | b'.')) {
        Some(scheme)
    } else {
        None
    }
}

fn is_remote_attachment_extension(extension: &str) -> bool {
    matches!(
        extension.to_ascii_lowercase().as_str(),
        // Images
        "png" | "jpg" | "jpeg" | "gif" | "webp" | "bmp" | "ico" | "tif" | "tiff"
            | "avif" | "heic" | "heif" | "svg"
            // Videos
            | "mp4" | "mov" | "avi" | "mkv" | "m4v" | "webm"
            // Audio
            | "mp3" | "wav" | "m4a" | "ogg" | "flac" | "aac" | "opus"
            // Documents & archives
            | "pdf" | "doc" | "docx" | "xls" | "xlsx" | "ppt" | "pptx"
            | "odt" | "ods" | "odp" | "rtf" | "csv" | "epub"
            | "zip" | "tar" | "gz" | "tgz" | "7z" | "rar"
            | "pages" | "numbers" | "key"
    )
}

#[cfg(test)]
mod tests {
    use super::{document_attachments, AttachmentSyntax};

    #[test]
    fn discovers_standalone_inline_and_nested_images_and_wiki_embeds() {
        let source = "\
# Gallery

![Hero](images/hero.png)

Inline ![icon](icons/star.svg) and ![[clips/demo.mp4|320]] in prose.

- List item with ![bullet](a.jpg) and ![[b.webp|550e8400-e29b-41d4-a716-446655440000]]
> Quoted ![[quote.png]]

| Col |
| --- |
| ![cell](cell.gif) ![[table.mov]] |

![Ref pic][logo]

[logo]: https://cdn.example.com/logo.png";

        let items = document_attachments(source);
        let summary: Vec<(AttachmentSyntax, &str, &str)> = items
            .iter()
            .map(|i| (i.syntax, i.reference.as_str(), i.label.as_str()))
            .collect();

        assert_eq!(
            summary,
            vec![
                (AttachmentSyntax::MarkdownImage, "images/hero.png", "Hero"),
                (AttachmentSyntax::MarkdownImage, "icons/star.svg", "icon"),
                (AttachmentSyntax::WikiEmbed, "clips/demo.mp4", ""),
                (AttachmentSyntax::MarkdownImage, "a.jpg", "bullet"),
                (AttachmentSyntax::WikiEmbed, "b.webp", ""),
                (AttachmentSyntax::WikiEmbed, "quote.png", ""),
                (AttachmentSyntax::MarkdownImage, "cell.gif", "cell"),
                (AttachmentSyntax::WikiEmbed, "table.mov", ""),
                (
                    AttachmentSyntax::MarkdownImage,
                    "https://cdn.example.com/logo.png",
                    "Ref pic",
                ),
            ]
        );
        assert_eq!(
            items[4].uuid.as_deref(),
            Some("550e8400-e29b-41d4-a716-446655440000")
        );
        assert_eq!(&source[items[2].source.clone()], "![[clips/demo.mp4|320]]");
        assert_eq!(&source[items[8].source.clone()], "![Ref pic][logo]");
    }

    #[test]
    fn distinguishes_file_and_media_links_from_regular_web_links() {
        let source = "\
See [Website](https://example.com/docs/intro) and [Anchor](#section) and <user@example.com>.
Download [Report](./docs/q4-report.pdf) or [Deck](https://cdn.example.com/slides.pdf?v=2#page=1).
Watch [Clip](https://cdn.example.com/demo.mp4) and check [Local File](file:///tmp/data.csv).
Ignore [Folder](./assets/) and [Mail](mailto:test@example.com) and [Custom](obsidian://open).";

        let items = document_attachments(source);
        let refs: Vec<(AttachmentSyntax, &str, &str)> = items
            .iter()
            .map(|i| (i.syntax, i.reference.as_str(), i.label.as_str()))
            .collect();

        assert_eq!(
            refs,
            vec![
                (AttachmentSyntax::MarkdownLink, "./docs/q4-report.pdf", "Report"),
                (
                    AttachmentSyntax::MarkdownLink,
                    "https://cdn.example.com/slides.pdf?v=2#page=1",
                    "Deck",
                ),
                (
                    AttachmentSyntax::MarkdownLink,
                    "https://cdn.example.com/demo.mp4",
                    "Clip",
                ),
                (
                    AttachmentSyntax::MarkdownLink,
                    "file:///tmp/data.csv",
                    "Local File",
                ),
            ]
        );
    }

    #[test]
    fn ignores_code_blocks_inline_code_escapes_and_malformed_embeds() {
        let source = "\
`![inline](code.png)` `![[code.mp4]]` `[doc](code.pdf)`

\\!\\[escaped](esc.png) \\[escaped](esc.pdf) \\![[esc.png]]

```markdown
![fenced](fenced.png)
![[fenced.mp4]]
[fenced](fenced.pdf)
```

    ![indented](indented.png)
    ![[indented.png]]

![empty]() ![[]] ![[bad|0]] ![[escaped-end.png\\]]

Real: ![ok](ok.png) and ![[ok.mp4]]";

        let items = document_attachments(source);
        assert_eq!(items.len(), 2);
        assert_eq!(items[0].reference, "ok.png");
        assert_eq!(items[1].reference, "ok.mp4");
    }

    #[test]
    fn preserves_exact_byte_ranges_with_utf8_and_crlf() {
        let source = "📝 Intro\r\n![Café](café/photo.png)\r\n![[vidéo.mp4]]\r\n";
        let items = document_attachments(source);
        assert_eq!(items.len(), 2);
        assert_eq!(&source[items[0].source.clone()], "![Café](café/photo.png)");
        assert_eq!(&source[items[1].source.clone()], "![[vidéo.mp4]]");
    }
}
