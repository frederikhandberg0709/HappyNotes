//! Pure-Rust LaTeX math typesetting and render caching via `leaf-math`.
//!
//! Produces platform-neutral SVG, data-URI, metric, and baseline DTOs so Qt,
//! UIKit, and Jetpack Compose can render inline and display formulas identically.

use std::collections::HashMap;

use crate::{
    editor_session::{
        InlineMathFormat, MarkdownFormatting, MediaBlockFormat, MEDIA_BOTTOM_PADDING,
        MEDIA_REVEALED_GAP, MEDIA_TOP_PADDING,
    },
    MathSpan,
};

const MAX_IMAGE_DIMENSION: f64 = 4096.0;

/// Parses a CSS hex or `rgb(...)` / `rgba(...)` color string into `[r, g, b, a]`.
///
/// Supports `#rgb`, `#rgba`, `#rrggbb`, `#rrggbbaa`, `rgb(r, g, b)`, and
/// `rgba(r, g, b, a)`. Falls back to opaque black `[0, 0, 0, 255]` on invalid input.
pub fn parse_color_rgba(color: &str) -> [u8; 4] {
    let trimmed = color.trim();
    if let Some(hex) = trimmed.strip_prefix('#') {
        let bytes = hex.as_bytes();
        match bytes.len() {
            3 => {
                if let (Some(r), Some(g), Some(b)) = (
                    parse_hex_nibble(bytes[0]),
                    parse_hex_nibble(bytes[1]),
                    parse_hex_nibble(bytes[2]),
                ) {
                    return [r * 17, g * 17, b * 17, 255];
                }
            }
            4 => {
                if let (Some(r), Some(g), Some(b), Some(a)) = (
                    parse_hex_nibble(bytes[0]),
                    parse_hex_nibble(bytes[1]),
                    parse_hex_nibble(bytes[2]),
                    parse_hex_nibble(bytes[3]),
                ) {
                    return [r * 17, g * 17, b * 17, a * 17];
                }
            }
            6 => {
                if let (Ok(r), Ok(g), Ok(b)) = (
                    u8::from_str_radix(&hex[0..2], 16),
                    u8::from_str_radix(&hex[2..4], 16),
                    u8::from_str_radix(&hex[4..6], 16),
                ) {
                    return [r, g, b, 255];
                }
            }
            8 => {
                if let (Ok(r), Ok(g), Ok(b), Ok(a)) = (
                    u8::from_str_radix(&hex[0..2], 16),
                    u8::from_str_radix(&hex[2..4], 16),
                    u8::from_str_radix(&hex[4..6], 16),
                    u8::from_str_radix(&hex[6..8], 16),
                ) {
                    return [r, g, b, a];
                }
            }
            _ => {}
        }
    } else if let Some(inner) = trimmed
        .strip_prefix("rgba(")
        .or_else(|| trimmed.strip_prefix("RGBA("))
        .and_then(|s| s.strip_suffix(')'))
    {
        let parts: Vec<&str> = inner.split(',').map(str::trim).collect();
        if parts.len() == 4 {
            if let (Ok(r), Ok(g), Ok(b), Ok(a)) = (
                parts[0].parse::<i32>(),
                parts[1].parse::<i32>(),
                parts[2].parse::<i32>(),
                parts[3].parse::<f64>(),
            ) {
                let alpha = if a <= 1.0 {
                    (a.clamp(0.0, 1.0) * 255.0).round() as u8
                } else {
                    a.clamp(0.0, 255.0).round() as u8
                };
                return [
                    r.clamp(0, 255) as u8,
                    g.clamp(0, 255) as u8,
                    b.clamp(0, 255) as u8,
                    alpha,
                ];
            }
        }
    } else if let Some(inner) = trimmed
        .strip_prefix("rgb(")
        .or_else(|| trimmed.strip_prefix("RGB("))
        .and_then(|s| s.strip_suffix(')'))
    {
        let parts: Vec<&str> = inner.split(',').map(str::trim).collect();
        if parts.len() == 3 {
            if let (Ok(r), Ok(g), Ok(b)) = (
                parts[0].parse::<i32>(),
                parts[1].parse::<i32>(),
                parts[2].parse::<i32>(),
            ) {
                return [
                    r.clamp(0, 255) as u8,
                    g.clamp(0, 255) as u8,
                    b.clamp(0, 255) as u8,
                    255,
                ];
            }
        }
    }
    [0, 0, 0, 255]
}

fn parse_hex_nibble(byte: u8) -> Option<u8> {
    match byte {
        b'0'..=b'9' => Some(byte - b'0'),
        b'a'..=b'f' => Some(byte - b'a' + 10),
        b'A'..=b'F' => Some(byte - b'A' + 10),
        _ => None,
    }
}

/// Percent-encodes raw SVG markup for safe embedding in a `data:image/svg+xml,` URI.
pub fn encode_svg_data(svg: &str) -> String {
    use std::fmt::Write as _;
    let mut encoded = String::with_capacity(svg.len());
    for byte in svg.bytes() {
        if byte.is_ascii_alphanumeric() || matches!(byte, b'-' | b'.' | b'_' | b'~') {
            encoded.push(char::from(byte));
        } else {
            let _ = write!(encoded, "%{byte:02X}");
        }
    }
    encoded
}

/// Platform-neutral typeset formula with SVG markup and baseline metrics.
#[derive(Clone, Debug)]
pub struct RenderedFormula {
    pub svg: String,
    cached_data_uri: Option<((u32, u32), String)>,
    pub width: f64,
    pub ascent: f64,
    pub descent: f64,
}

impl RenderedFormula {
    /// Typesets `tex` using an ink color string (`#rrggbb`, `#rrggbbaa`, `rgb(...)`, or `rgba(...)`).
    pub fn new(tex: &str, display: bool, size: f64, ink_color: &str) -> Option<Self> {
        Self::from_rgba(tex, display, size, parse_color_rgba(ink_color))
    }

    /// Typesets `tex` using an explicit `[r, g, b, a]` ink color.
    pub fn from_rgba(tex: &str, display: bool, size: f64, rgba: [u8; 4]) -> Option<Self> {
        let picture = leaf_math::typeset(tex, display, size, rgba).ok()?;
        let width = picture.px_width(size);
        let height = picture.px_height(size);
        if !width.is_finite() || !height.is_finite() || width <= 0.0 || height <= 0.0 {
            return None;
        }
        Some(Self {
            svg: picture.svg,
            cached_data_uri: None,
            width,
            ascent: picture.height * size,
            descent: picture.depth * size,
        })
    }

    /// Total logical height (`ascent + descent`).
    pub fn height(&self) -> f64 {
        self.ascent + self.descent
    }

    /// Produces SVG markup sized in device pixels while keeping the vector `viewBox` intact.
    pub fn scaled_svg(&self, width: f64, height: f64, device_pixel_ratio: f64) -> Option<(u32, u32, String)> {
        let (pixel_width, pixel_height) = scaled_pixel_size(width, height, device_pixel_ratio);
        let (header, body) = self.svg.split_at(self.svg.find('>')?);
        let mut svg = header.to_owned();
        for (attribute, pixels) in [(" width=\"", pixel_width), (" height=\"", pixel_height)] {
            let start = svg.find(attribute)? + attribute.len();
            let end = start + svg[start..].find('"')?;
            svg.replace_range(start..end, &pixels.to_string());
        }
        svg.push_str(body);
        Some((pixel_width, pixel_height, svg))
    }

    /// Returns a cached `data:image/svg+xml,...` URI sized in device pixels.
    pub fn data_uri(&mut self, width: f64, height: f64, device_pixel_ratio: f64) -> Option<&str> {
        let size = scaled_pixel_size(width, height, device_pixel_ratio);
        if self
            .cached_data_uri
            .as_ref()
            .is_none_or(|(cached_size, _)| *cached_size != size)
        {
            let (_, _, svg) = self.scaled_svg(width, height, device_pixel_ratio)?;
            let uri = format!("data:image/svg+xml,{}", encode_svg_data(&svg));
            self.cached_data_uri = Some((size, uri));
        }
        self.cached_data_uri.as_ref().map(|(_, uri)| uri.as_str())
    }
}

fn scaled_pixel_size(width: f64, height: f64, device_pixel_ratio: f64) -> (u32, u32) {
    let scale = device_pixel_ratio
        .max(1.0)
        .min(MAX_IMAGE_DIMENSION / width.max(height));
    let pixel_width = (width * scale).ceil().max(1.0) as u32;
    let pixel_height = (height * scale).ceil().max(1.0) as u32;
    (pixel_width, pixel_height)
}

/// Platform-neutral presentation DTO for a rendered inline or display math overlay.
#[derive(Clone, Debug, PartialEq)]
pub struct RenderedMathOverlay {
    pub start: i32,
    pub edit_position: i32,
    pub display: bool,
    pub svg: String,
    pub data_uri: String,
    pub width: f64,
    pub height: f64,
    pub ascent: f64,
    pub descent: f64,
    pub preview_end: Option<i32>,
    pub preview_offset: Option<i32>,
}

/// Caches typeset formulas across presentation refreshes while font size & ink color stay stable.
#[derive(Default, Debug)]
pub struct MathRenderCache {
    style: Option<(f64, [u8; 4])>,
    formulas: HashMap<(String, bool), Option<RenderedFormula>>,
}

impl MathRenderCache {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn clear(&mut self) {
        self.style = None;
        self.formulas.clear();
    }

    /// Formats all pending math spans in `ranges`, mutating `ranges` to add inline/block
    /// math reservations, syntax highlighting for active/invalid formulas, and returning
    /// platform-neutral overlay DTOs.
    pub fn format(
        &mut self,
        source: &str,
        ranges: &mut MarkdownFormatting,
        size: f64,
        ink_color: &str,
        text_width: f64,
        device_pixel_ratio: f64,
    ) -> Vec<RenderedMathOverlay> {
        let mut overlays = Vec::new();
        let position = |byte: usize| source[..byte].encode_utf16().count() as i32;
        let math_spans = std::mem::take(&mut ranges.math);
        if size <= 0.0 || text_width <= 1.0 {
            for (math, _) in math_spans {
                ranges.add_math_highlighting(
                    math.source,
                    math.block.is_some(),
                    source,
                    &position,
                );
            }
            return overlays;
        }
        let rgba = parse_color_rgba(ink_color);
        let mut previous = std::mem::take(&mut self.formulas);
        if self
            .style
            .as_ref()
            .is_none_or(|(last_size, last_rgba)| *last_size != size || *last_rgba != rgba)
        {
            previous.clear();
            self.style = Some((size, rgba));
        }

        let mut active_previews = HashMap::<i32, usize>::new();
        for (
            MathSpan {
                source: source_range,
                block,
                tex,
            },
            active,
        ) in math_spans
        {
            let display = block.is_some();
            let formula = self.formulas.entry((tex, display)).or_insert_with_key(|key| {
                previous
                    .remove(key)
                    .unwrap_or_else(|| RenderedFormula::from_rgba(&key.0, display, size, rgba))
            });
            if active || formula.is_none() {
                ranges.add_math_highlighting(source_range.clone(), display, source, &position);
            }
            let Some(formula) = formula else {
                continue;
            };

            let start = position(source_range.start);
            let indent = ranges
                .list_blocks
                .iter()
                .find(|line| (line.start..line.end).contains(&start))
                .map_or(0.0, |line| f64::from(line.left_margin));
            let scale = ((text_width - indent).max(1.0) / formula.width).min(1.0);
            let width = formula.width * scale;
            let ascent = formula.ascent * scale;
            let descent = formula.descent * scale;
            let height = ascent + descent;
            let Some(data_uri) = formula
                .data_uri(width, height, device_pixel_ratio)
                .map(str::to_owned)
            else {
                continue;
            };
            let svg = formula.svg.clone();
            let reserved_height = height.ceil() as i32;

            let mut preview_end_out = None;
            let mut preview_offset_out = None;

            let anchor = if active {
                let (preview_start, preview_end) = if let Some(block) = block {
                    (position(block.start), position(block.end))
                } else {
                    // Place the preview after the whole paragraph, including any wrapped lines.
                    let end = source_range.end
                        + source[source_range.end..]
                            .find(['\r', '\n'])
                            .unwrap_or(source.len() - source_range.end);
                    (start, position(end))
                };
                let offset = if let Some(&index) = active_previews.get(&preview_end) {
                    let media = &mut ranges.media[index];
                    let offset = media.bottom_margin;
                    media.bottom_margin += reserved_height + MEDIA_BOTTOM_PADDING;
                    media.reserved_height = media.bottom_margin;
                    offset
                } else {
                    active_previews.insert(preview_end, ranges.media.len());
                    let bottom_margin = MEDIA_REVEALED_GAP + reserved_height + MEDIA_BOTTOM_PADDING;
                    ranges.media.push(MediaBlockFormat {
                        start: preview_start,
                        end: preview_end,
                        active: true,
                        reserved_height: bottom_margin,
                        top_margin: if display { MEDIA_TOP_PADDING } else { 0 },
                        bottom_margin,
                    });
                    MEDIA_REVEALED_GAP
                };
                preview_end_out = Some(preview_end);
                preview_offset_out = Some(offset);
                preview_start
            } else if let Some(block) = block {
                let first_line_end = block.start
                    + source[block.clone()]
                        .find(['\r', '\n'])
                        .unwrap_or(block.len());
                let block_start = position(block.start);
                ranges.media.push(MediaBlockFormat {
                    start: block_start,
                    end: position(first_line_end),
                    active: false,
                    reserved_height,
                    top_margin: MEDIA_TOP_PADDING,
                    bottom_margin: MEDIA_BOTTOM_PADDING,
                });
                if first_line_end < block.end {
                    let line_break_width = if source[first_line_end..].starts_with("\r\n") {
                        2
                    } else {
                        1
                    };
                    ranges.collapsed_ranges.extend([
                        position(first_line_end + line_break_width),
                        position(block.end),
                    ]);
                }
                block_start
            } else {
                ranges.inline_math.push(InlineMathFormat {
                    start,
                    end: position(source_range.end),
                    width,
                    ascent,
                    descent,
                });
                start
            };

            let edit_position = start + if display { 2 } else { 1 };
            overlays.push(RenderedMathOverlay {
                start: anchor,
                edit_position,
                display,
                svg,
                data_uri,
                width,
                height,
                ascent,
                descent,
                preview_end: preview_end_out,
                preview_offset: preview_offset_out,
            });
        }
        overlays
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::editor_session::{
        byte_offset, markdown_formatting, source_markdown_formatting, MEDIA_REVEALED_GAP,
    };

    #[test]
    fn parses_hex_and_css_rgb_colors() {
        assert_eq!(parse_color_rgba("#1a2b3c"), [0x1a, 0x2b, 0x3c, 255]);
        assert_eq!(parse_color_rgba("#1a2b3c80"), [0x1a, 0x2b, 0x3c, 0x80]);
        assert_eq!(parse_color_rgba("#f0a"), [0xff, 0x00, 0xaa, 255]);
        assert_eq!(parse_color_rgba("rgb(10, 20, 30)"), [10, 20, 30, 255]);
        assert_eq!(
            parse_color_rgba("rgba(10, 20, 30, 0.500)"),
            [10, 20, 30, 128]
        );
        assert_eq!(parse_color_rgba("invalid"), [0, 0, 0, 255]);
    }

    #[test]
    fn encodes_svg_data_preserving_unreserved_characters() {
        assert_eq!(
            encode_svg_data("<svg width=\"10\"></svg>"),
            "%3Csvg%20width%3D%2210%22%3E%3C%2Fsvg%3E"
        );
        assert_eq!(encode_svg_data("a-b.c_d~9"), "a-b.c_d~9");
    }

    #[test]
    fn live_math_keeps_previews_below_editable_source_and_skips_invalid_formulas() {
        let source = "😀 $x^2$ and $\\invalidcommand$\n\n$$\n\\frac{1}{2}\n$$\nnext";
        let mut cache = MathRenderCache::default();
        let ink = "#000000";
        let mut inactive = markdown_formatting(source, -1, -1);
        let overlays = cache.format(source, &mut inactive, 16.0, ink, 400.0, 1.0);
        assert_eq!(overlays.len(), 2);
        assert!(overlays[0].data_uri.starts_with("data:image/svg+xml,"));
        assert!(overlays[0].svg.contains("<svg"));
        assert_eq!(inactive.inline_math.len(), 1);
        assert_eq!(inactive.inline_math[0].start, 3);
        assert_eq!(inactive.inline_math[0].end, 8);
        assert_eq!(inactive.media.len(), 1);
        let collapsed = &inactive.collapsed_ranges;
        assert_eq!(
            &source[byte_offset(source, collapsed[0]).unwrap()
                ..byte_offset(source, collapsed[1]).unwrap()],
            "\\frac{1}{2}\n$$",
        );

        let mut inline_active = markdown_formatting(source, 4, 4);
        assert_eq!(
            cache
                .format(source, &mut inline_active, 16.0, ink, 400.0, 1.0)
                .len(),
            2
        );
        assert!(inline_active.inline_math.is_empty());
        assert!(inline_active
            .math_source
            .chunks_exact(2)
            .any(|range| range == [3, 8]));
        assert!(inline_active.math_tokens.iter().any(|token| {
            (token.start, token.end, token.kind)
                == (6, 7, crate::SyntaxTokenKind::Number as u8)
        }));
        assert!(source_markdown_formatting(source, None, None)
            .math_source
            .chunks_exact(2)
            .any(|range| range == [3, 8]));
        assert!(inline_active.media[0].active);
        assert_eq!(
            byte_offset(source, inline_active.media[0].end),
            source.find('\n')
        );
        assert!(inline_active.media[0].bottom_margin > MEDIA_REVEALED_GAP);

        let start = source[..source.find("\\frac").unwrap()]
            .encode_utf16()
            .count() as i32;
        let mut block_selected = markdown_formatting(source, start, start + 2);
        assert_eq!(
            cache
                .format(source, &mut block_selected, 16.0, ink, 400.0, 1.0)
                .len(),
            2
        );
        assert_eq!(block_selected.media.len(), 1);
        assert!(block_selected.media[0].active);
        assert_eq!(
            &source[byte_offset(source, block_selected.media[0].end).unwrap()..],
            "\nnext"
        );
        assert!(block_selected.collapsed_ranges.is_empty());
    }

    #[test]
    fn selected_inline_formulas_share_one_margin_for_their_previews() {
        let source = "$x$ and $y$\nnext";
        let ink = "rgb(0, 0, 0)";
        let mut cache = MathRenderCache::default();
        let mut one = markdown_formatting(source, 1, 1);
        cache.format(source, &mut one, 16.0, ink, 400.0, 1.0);

        let mut both = markdown_formatting(source, 0, 11);
        assert_eq!(
            cache.format(source, &mut both, 16.0, ink, 400.0, 1.0).len(),
            2
        );
        assert!(both.inline_math.is_empty());
        assert_eq!(both.media.len(), 1);
        assert!(both.media[0].bottom_margin > one.media[0].bottom_margin);
    }
}
