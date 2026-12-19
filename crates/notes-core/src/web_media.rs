use std::collections::HashSet;

use serde::{Deserialize, Serialize};

/// Supported web image and video formats for drag-and-drop import.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum MediaFormat {
    Png,
    Jpeg,
    Webp,
    Gif,
    Svg,
    Avif,
    Mp4,
    Webm,
    Mov,
}

impl MediaFormat {
    pub fn is_video(self) -> bool {
        matches!(self, Self::Mp4 | Self::Webm | Self::Mov)
    }

    pub fn is_image(self) -> bool {
        !self.is_video()
    }

    pub fn default_extension(self) -> &'static str {
        match self {
            Self::Png => "png",
            Self::Jpeg => "jpg",
            Self::Webp => "webp",
            Self::Gif => "gif",
            Self::Svg => "svg",
            Self::Avif => "avif",
            Self::Mp4 => "mp4",
            Self::Webm => "webm",
            Self::Mov => "mov",
        }
    }

    pub fn mime_type(self) -> &'static str {
        match self {
            Self::Png => "image/png",
            Self::Jpeg => "image/jpeg",
            Self::Webp => "image/webp",
            Self::Gif => "image/gif",
            Self::Svg => "image/svg+xml",
            Self::Avif => "image/avif",
            Self::Mp4 => "video/mp4",
            Self::Webm => "video/webm",
            Self::Mov => "video/quicktime",
        }
    }

    pub fn accepts_extension(self, ext: &str) -> bool {
        match self {
            Self::Jpeg => ext.eq_ignore_ascii_case("jpg") || ext.eq_ignore_ascii_case("jpeg"),
            _ => ext.eq_ignore_ascii_case(self.default_extension()),
        }
    }

    pub fn from_extension(ext: &str) -> Option<Self> {
        match ext.trim().trim_start_matches('.').to_ascii_lowercase().as_str() {
            "png" => Some(Self::Png),
            "jpg" | "jpeg" => Some(Self::Jpeg),
            "webp" => Some(Self::Webp),
            "gif" => Some(Self::Gif),
            "svg" => Some(Self::Svg),
            "avif" => Some(Self::Avif),
            "mp4" => Some(Self::Mp4),
            "webm" => Some(Self::Webm),
            "mov" => Some(Self::Mov),
            _ => None,
        }
    }

    pub fn from_mime(mime: &str) -> Option<Self> {
        let essence = mime.split(';').next().unwrap_or("").trim().to_ascii_lowercase();
        match essence.as_str() {
            "image/png" => Some(Self::Png),
            "image/jpeg" | "image/jpg" | "image/pjpeg" => Some(Self::Jpeg),
            "image/webp" => Some(Self::Webp),
            "image/gif" => Some(Self::Gif),
            "image/svg+xml" => Some(Self::Svg),
            "image/avif" => Some(Self::Avif),
            "video/mp4" => Some(Self::Mp4),
            "video/webm" => Some(Self::Webm),
            "video/quicktime" => Some(Self::Mov),
            _ => None,
        }
    }
}

/// Kind of drag-and-drop media candidate extracted from a drop payload.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum DropCandidateKind {
    Remote,
    DataUri,
    Direct,
    LocalFile,
}

/// One media item extracted from a browser or desktop drag-and-drop payload.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DropCandidate {
    pub kind: DropCandidateKind,
    pub url: String,
    pub alt: String,
    pub label: String,
    pub is_video: bool,
    pub referer: String,
}

/// Decoded contents of a `data:` URI.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct DecodedDataUri {
    pub mime_type: String,
    pub bytes: Vec<u8>,
}

/// Detect whether raw bytes look like an HTML document (e.g. a hotlink-blocked or login page).
pub fn looks_like_html_document(bytes: &[u8]) -> bool {
    let prefix = skip_utf8_bom_and_ws(bytes);
    if prefix.is_empty() {
        return false;
    }
    let sample_len = prefix.len().min(512);
    let lower = String::from_utf8_lossy(&prefix[..sample_len]).to_ascii_lowercase();
    let trimmed = lower.trim_start();
    trimmed.starts_with("<!doctype html")
        || trimmed.starts_with("<html")
        || trimmed.starts_with("<head")
        || trimmed.starts_with("<body")
        || (trimmed.starts_with("<?xml") && trimmed.contains("<html"))
}

/// Detect a supported image or video format from its binary magic bytes, using optional MIME
/// and extension hints only for ambiguous containers (e.g. EBML or legacy QuickTime atoms).
pub fn detect_format_from_bytes(
    bytes: &[u8],
    content_type_hint: Option<&str>,
    filename_hint: Option<&str>,
) -> Option<MediaFormat> {
    if bytes.is_empty() {
        return None;
    }

    // PNG: 89 50 4E 47 0D 0A 1A 0A
    if bytes.len() >= 8 && bytes[..8] == [0x89, b'P', b'N', b'G', 0x0D, 0x0A, 0x1A, 0x0A] {
        return Some(MediaFormat::Png);
    }

    // JPEG: FF D8 FF
    if bytes.len() >= 3 && bytes[..3] == [0xFF, 0xD8, 0xFF] {
        return Some(MediaFormat::Jpeg);
    }

    // GIF: GIF87a / GIF89a
    if bytes.len() >= 6 && (&bytes[..6] == b"GIF87a" || &bytes[..6] == b"GIF89a") {
        return Some(MediaFormat::Gif);
    }

    // WebP: RIFF....WEBP
    if bytes.len() >= 12 && &bytes[..4] == b"RIFF" && &bytes[8..12] == b"WEBP" {
        return Some(MediaFormat::Webp);
    }

    // ISO Base Media File Format: AVIF, MOV, MP4 (`ftyp` box at offset 4..8)
    if bytes.len() >= 12 && &bytes[4..8] == b"ftyp" {
        if let Some(format) = detect_isobmff_format(bytes) {
            return Some(format);
        }
    }

    // Legacy QuickTime MOV files that begin with `wide`, `moov`, `mdat`, or `free` atoms.
    if bytes.len() >= 8
        && matches!(&bytes[4..8], b"wide" | b"moov" | b"mdat" | b"free")
        && (content_type_hint.and_then(MediaFormat::from_mime) == Some(MediaFormat::Mov)
            || filename_hint.and_then(format_from_filename) == Some(MediaFormat::Mov))
    {
        return Some(MediaFormat::Mov);
    }

    // WebM: EBML header 1A 45 DF A3
    if bytes.len() >= 4 && bytes[..4] == [0x1A, 0x45, 0xDF, 0xA3] {
        let header_len = bytes.len().min(128);
        let has_webm_doctype = bytes[..header_len]
            .windows(4)
            .any(|w| w.eq_ignore_ascii_case(b"webm"));
        if has_webm_doctype
            || content_type_hint.and_then(MediaFormat::from_mime) == Some(MediaFormat::Webm)
            || filename_hint.and_then(format_from_filename) == Some(MediaFormat::Webm)
        {
            return Some(MediaFormat::Webm);
        }
    }

    // SVG: XML/SVG text starting with `<svg` (after optional BOM/whitespace/XML declaration/comments/DOCTYPE).
    if looks_like_svg(bytes) {
        return Some(MediaFormat::Svg);
    }

    None
}

/// Validate and resolve the media format of downloaded or dropped bytes.
pub fn validate_media_bytes(
    bytes: &[u8],
    content_type_hint: Option<&str>,
    filename_hint: Option<&str>,
) -> Result<MediaFormat, String> {
    if bytes.is_empty() {
        return Err("The downloaded media file was empty.".into());
    }

    if let Some(format) = detect_format_from_bytes(bytes, content_type_hint, filename_hint) {
        return Ok(format);
    }

    if let Some(mime) = content_type_hint {
        let essence = mime.split(';').next().unwrap_or("").trim().to_ascii_lowercase();
        if essence == "text/html" || essence == "application/xhtml+xml" {
            return Err("The remote server returned a webpage instead of a supported image or video.".into());
        }
    }

    if looks_like_html_document(bytes) {
        return Err("The remote server returned a webpage instead of a supported image or video.".into());
    }

    Err("Unsupported media format. Supported formats: PNG, JPEG, WebP, GIF, SVG, AVIF, MP4, WebM, and MOV.".into())
}

fn detect_isobmff_format(bytes: &[u8]) -> Option<MediaFormat> {
    let box_size = u32::from_be_bytes([bytes[0], bytes[1], bytes[2], bytes[3]]) as usize;
    let end = if box_size >= 12 {
        box_size.min(bytes.len()).min(256)
    } else {
        bytes.len().min(64)
    };

    let major = &bytes[8..12];
    let mut brands: Vec<&[u8]> = vec![major];
    let mut offset = 16;
    while offset + 4 <= end {
        brands.push(&bytes[offset..offset + 4]);
        offset += 4;
    }

    if brands.iter().any(|b| matches!(*b, b"avif" | b"avis")) {
        return Some(MediaFormat::Avif);
    }
    if major == b"qt  " {
        return Some(MediaFormat::Mov);
    }
    if brands.iter().any(|b| {
        matches!(
            *b,
            b"isom"
                | b"iso2"
                | b"iso3"
                | b"iso4"
                | b"iso5"
                | b"iso6"
                | b"mp41"
                | b"mp42"
                | b"mp71"
                | b"avc1"
                | b"M4V "
                | b"M4VH"
                | b"M4VP"
                | b"dash"
                | b"msnv"
                | b"f4v "
                | b"3gp4"
                | b"3gp5"
        )
    }) {
        return Some(MediaFormat::Mp4);
    }
    if brands.contains(&&b"qt  "[..]) {
        return Some(MediaFormat::Mov);
    }
    None
}

fn skip_utf8_bom_and_ws(bytes: &[u8]) -> &[u8] {
    let bytes = bytes.strip_prefix(&[0xEF, 0xBB, 0xBF]).unwrap_or(bytes);
    let start = bytes
        .iter()
        .position(|b| !matches!(b, b' ' | b'\t' | b'\r' | b'\n'))
        .unwrap_or(bytes.len());
    &bytes[start..]
}

fn looks_like_svg(bytes: &[u8]) -> bool {
    let sample_len = bytes.len().min(8192);
    // Reject obvious binary payloads containing NUL bytes in the header.
    if bytes[..sample_len].contains(&0) {
        return false;
    }
    let Ok(text) = std::str::from_utf8(&bytes[..sample_len]) else {
        return false;
    };
    let mut rest = text.trim_start_matches('\u{feff}').trim_start();
    // Skip XML declarations, comments, and `<!DOCTYPE svg ...>` preambles.
    loop {
        if let Some(after) = rest.strip_prefix("<?xml") {
            let Some(end) = after.find("?>") else {
                return false;
            };
            rest = after[end + 2..].trim_start();
        } else if let Some(after) = rest.strip_prefix("<!--") {
            let Some(end) = after.find("-->") else {
                return false;
            };
            rest = after[end + 3..].trim_start();
        } else if rest.len() >= 9 && rest[..9].eq_ignore_ascii_case("<!doctype") {
            let Some(end) = rest.find('>') else {
                return false;
            };
            let doctype = &rest[..end + 1];
            if !doctype.to_ascii_lowercase().contains("svg") {
                return false;
            }
            rest = rest[end + 1..].trim_start();
        } else {
            break;
        }
    }

    if rest.len() < 4 || !rest[..4].eq_ignore_ascii_case("<svg") {
        return false;
    }
    matches!(rest.as_bytes().get(4), Some(b' ' | b'\t' | b'\r' | b'\n' | b'>' | b'/'))
}

fn format_from_filename(name: &str) -> Option<MediaFormat> {
    let clean = strip_query_and_fragment(name);
    let file = clean.rsplit(['/', '\\']).next().unwrap_or(clean);
    let (_, ext) = file.rsplit_once('.')?;
    MediaFormat::from_extension(ext)
}

/// Parse an X/Twitter status media URL such as:
/// - `https://x.com/<user>/status/<id>/video/<index>`
/// - `https://x.com/<user>/status/<id>/photo/<index>`
/// - `https://twitter.com/<user>/status/<id>/video/<index>`
/// Returns `(status_id, is_video, one_based_index)`.
pub fn parse_x_media_link(url: &str) -> Option<(String, bool, usize)> {
    let trimmed = url.trim();
    if !starts_with_http_scheme(trimmed) {
        return None;
    }
    let without_qf = strip_query_and_fragment(trimmed);
    let after_scheme = without_qf.find("://").map(|i| &without_qf[i + 3..])?;
    let slash = after_scheme.find('/')?;
    let host = after_scheme[..slash].to_ascii_lowercase();
    let is_x_host = matches!(
        host.as_str(),
        "x.com" | "www.x.com" | "mobile.x.com" | "twitter.com" | "www.twitter.com" | "mobile.twitter.com"
    );
    if !is_x_host {
        return None;
    }
    let segments: Vec<&str> = after_scheme[slash + 1..]
        .split('/')
        .filter(|s| !s.is_empty())
        .collect();
    // Expect `<user>/status/<numeric_id>/(video|photo)/<index>` or `i/status/<numeric_id>/(video|photo)/<index>`.
    if segments.len() < 5 {
        return None;
    }
    let status_pos = segments
        .iter()
        .position(|s| s.eq_ignore_ascii_case("status") || s.eq_ignore_ascii_case("statuses"))?;
    let id = *segments.get(status_pos + 1)?;
    if id.is_empty() || !id.bytes().all(|b| b.is_ascii_digit()) {
        return None;
    }
    let kind = *segments.get(status_pos + 2)?;
    let is_video = if kind.eq_ignore_ascii_case("video") {
        true
    } else if kind.eq_ignore_ascii_case("photo") {
        false
    } else {
        return None;
    };
    let index = segments
        .get(status_pos + 3)
        .and_then(|s| s.parse::<usize>().ok())
        .filter(|&n| n >= 1)
        .unwrap_or(1);
    Some((id.to_string(), is_video, index))
}

/// A post, reel or IGTV link on Instagram, such as:
/// - `https://www.instagram.com/reel/<shortcode>/`
/// - `https://www.instagram.com/p/<shortcode>/?img_index=2`
/// - `https://www.instagram.com/<user>/reel/<shortcode>/`
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct InstagramMediaLink {
    pub shortcode: String,
    /// True for reels and IGTV; a `/p/` post can be either, so it counts as an image.
    pub is_video: bool,
    /// The carousel item from `img_index` (1 when absent).
    pub one_based_index: usize,
}

pub fn parse_instagram_media_link(url: &str) -> Option<InstagramMediaLink> {
    let trimmed = url.trim();
    if !starts_with_http_scheme(trimmed) {
        return None;
    }
    let after_scheme = trimmed.find("://").map(|i| &trimmed[i + 3..])?;
    let slash = after_scheme.find('/')?;
    let host = after_scheme[..slash].to_ascii_lowercase();
    if !matches!(
        host.as_str(),
        "instagram.com" | "www.instagram.com" | "m.instagram.com"
    ) {
        return None;
    }
    let rest = &after_scheme[slash..];
    let path = strip_query_and_fragment(rest);
    let segments: Vec<&str> = path.split('/').filter(|s| !s.is_empty()).collect();
    let kind_pos = segments.iter().take(2).position(|s| {
        matches!(
            s.to_ascii_lowercase().as_str(),
            "p" | "reel" | "reels" | "tv"
        )
    })?;
    let shortcode = *segments.get(kind_pos + 1)?;
    if shortcode.is_empty()
        || !shortcode
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b == b'_' || b == b'-')
    {
        return None;
    }
    let is_video = !segments[kind_pos].eq_ignore_ascii_case("p");
    let one_based_index = rest
        .split_once('?')
        .map(|(_, q)| q.split('#').next().unwrap_or(q))
        .and_then(|query| {
            query.split('&').find_map(|pair| {
                let (key, value) = pair.split_once('=')?;
                key.eq_ignore_ascii_case("img_index")
                    .then(|| value.parse::<usize>().ok())
                    .flatten()
            })
        })
        .filter(|&n| n >= 1)
        .unwrap_or(1);
    Some(InstagramMediaLink {
        shortcode: shortcode.to_string(),
        is_video,
        one_based_index,
    })
}

/// Instagram's public embed page for a post. Requested with a non-browser User-Agent it is
/// rendered on the server and carries the post's media URLs, so no login is needed.
pub fn instagram_embed_url(shortcode: &str) -> String {
    format!("https://www.instagram.com/p/{shortcode}/embed/captioned/")
}

const INSTAGRAM_RESTRICTED: &str =
    "Could not get the media from this Instagram post (the post may be private, or Instagram may require a login).";

/// Picks the media URL to download from an Instagram embed page (see [`instagram_embed_url`]):
/// the video for a video, or the full-size image for a photo. For a carousel,
/// `one_based_index` selects the item. Returns `(url, is_video)`.
///
/// Most videos carry their data in the page's `contextJSON`; many photo posts leave it
/// `null` and only render the photo as an `<img class="EmbeddedMediaImage">`, which is used
/// instead unless `link_is_video` (a reel's `<img>` is only its poster frame).
pub fn pick_instagram_media_url(
    embed_html: &[u8],
    one_based_index: usize,
    link_is_video: bool,
) -> Result<(String, bool), String> {
    let html = String::from_utf8_lossy(embed_html);
    match instagram_context_media_url(&html, one_based_index) {
        Ok(found) => Ok(found),
        Err(error) if link_is_video => Err(error),
        Err(error) => instagram_embedded_image_url(&html)
            .map(|url| (url, false))
            .ok_or(error),
    }
}

/// The largest image of the embed page's `<img class="EmbeddedMediaImage">`.
fn instagram_embedded_image_url(html: &str) -> Option<String> {
    let mut rest = html;
    while let Some(pos) = rest.find("<img") {
        let tag_slice = &rest[pos..];
        let end = find_tag_end(tag_slice)?;
        let attrs = parse_html_attributes(&tag_slice[4..end]);
        rest = &tag_slice[end..];
        let is_embedded_media = attrs
            .get("class")
            .is_some_and(|class| class.split_whitespace().any(|c| c == "EmbeddedMediaImage"));
        if !is_embedded_media {
            continue;
        }
        let attr = |name: &str| decode_html_entities(attrs.get(name).map_or("", String::as_str));
        return pick_best_srcset_url(&attr("srcset"), None)
            .or_else(|| resolve_html_url(&attr("src"), None))
            .filter(|url| starts_with_http_scheme(url));
    }
    None
}

fn instagram_context_media_url(
    html: &str,
    one_based_index: usize,
) -> Result<(String, bool), String> {
    const KEY: &str = "\"contextJSON\":";
    let start = html.find(KEY).ok_or(INSTAGRAM_RESTRICTED)? + KEY.len();
    // `contextJSON` is a JSON string holding another JSON document.
    let context_json: String = serde_json::Deserializer::from_str(&html[start..])
        .into_iter::<String>()
        .next()
        .and_then(Result::ok)
        .ok_or(INSTAGRAM_RESTRICTED)?;
    let context: serde_json::Value =
        serde_json::from_str(&context_json).map_err(|_| INSTAGRAM_RESTRICTED.to_string())?;
    let media = context
        .pointer("/gql_data/shortcode_media")
        .filter(|m| m.is_object())
        .ok_or(INSTAGRAM_RESTRICTED)?;

    fn media_url(node: &serde_json::Value) -> Option<(String, bool)> {
        let is_video = node
            .get("is_video")
            .and_then(|v| v.as_bool())
            .unwrap_or(false);
        let key = if is_video { "video_url" } else { "display_url" };
        node.get(key)
            .and_then(|v| v.as_str())
            .filter(|url| starts_with_http_scheme(url))
            .map(|url| (url.to_string(), is_video))
    }

    let children = media
        .pointer("/edge_sidecar_to_children/edges")
        .and_then(|v| v.as_array())
        .filter(|edges| !edges.is_empty());
    let resolved = match children {
        Some(edges) => {
            let index = one_based_index.saturating_sub(1).min(edges.len() - 1);
            edges[index].get("node").and_then(media_url)
        }
        None => media_url(media),
    };
    resolved
        .ok_or_else(|| "No downloadable image or video was found on this Instagram post.".into())
}

/// Largest image download accepted from a remote URL.
pub const MAX_REMOTE_IMAGE_BYTES: u64 = 50 * 1024 * 1024;
/// Largest video download accepted from a remote URL.
pub const MAX_REMOTE_VIDEO_BYTES: u64 = 250 * 1024 * 1024;
/// Largest X syndication API response read while resolving a post's media.
pub const MAX_X_SYNDICATION_BYTES: usize = 4 * 1024 * 1024;
/// Largest Instagram embed page read while resolving a post's media.
pub const MAX_INSTAGRAM_EMBED_BYTES: usize = 4 * 1024 * 1024;

/// Public syndication endpoint (the one X's embed widget uses) that describes a post's
/// media without a login.
pub fn x_syndication_api_url(status_id: &str) -> String {
    format!(
        "https://cdn.syndication.twimg.com/tweet-result?id={status_id}&lang=en&token={}",
        x_syndication_token(status_id)
    )
}

/// The `token` query value the syndication endpoint expects, matching widgets.js:
/// `(id / 1e15 * π)` in base 36 with every `0` removed.
fn x_syndication_token(status_id: &str) -> String {
    const DIGITS: &[u8; 36] = b"0123456789abcdefghijklmnopqrstuvwxyz";
    let Ok(id) = status_id.parse::<f64>() else {
        return "4".into();
    };
    if id <= 0.0 {
        return "4".into();
    }
    let scaled = (id / 1e15) * std::f64::consts::PI;
    let mut whole = scaled.floor() as u64;
    let mut frac = scaled - scaled.floor();
    let mut integer_digits = Vec::new();
    while whole > 0 {
        integer_digits.push(DIGITS[(whole % 36) as usize]);
        whole /= 36;
    }
    integer_digits.reverse();
    let mut out = String::from_utf8(integer_digits).unwrap_or_default();
    for _ in 0..10 {
        if frac <= 1e-12 {
            break;
        }
        frac *= 36.0;
        let digit = (frac.floor() as usize).min(35);
        out.push(DIGITS[digit] as char);
        frac -= digit as f64;
    }
    out.retain(|c| c != '0');
    if out.is_empty() {
        "4".into()
    } else {
        out
    }
}

/// Picks the media URL to download from an X syndication API response: the highest-bitrate
/// MP4/WebM variant for a video, or the full-size image for a photo.
pub fn pick_x_media_url(
    syndication_json: &[u8],
    want_video: bool,
    one_based_index: usize,
) -> Result<String, String> {
    let root: serde_json::Value = serde_json::from_slice(syndication_json).map_err(|_| {
        "Could not extract media from this X post (the post may be private or restricted)."
            .to_string()
    })?;

    fn best_video_variant(variants: Option<&serde_json::Value>) -> Option<String> {
        let mut best: Option<(i64, String)> = None;
        for variant in variants?.as_array()? {
            let content_type = variant
                .get("content_type")
                .and_then(|v| v.as_str())
                .unwrap_or("")
                .to_ascii_lowercase();
            if content_type != "video/mp4" && content_type != "video/webm" {
                continue;
            }
            let Some(url) = variant.get("url").and_then(|v| v.as_str()) else {
                continue;
            };
            if !starts_with_http_scheme(url) {
                continue;
            }
            let bitrate = variant.get("bitrate").and_then(|v| v.as_i64()).unwrap_or(0);
            if best.as_ref().is_none_or(|(b, _)| bitrate >= *b) {
                best = Some((bitrate, url.to_string()));
            }
        }
        best.map(|(_, url)| url)
    }

    let mut resolved = None;
    if let Some(details) = root.get("mediaDetails").and_then(|v| v.as_array()) {
        if !details.is_empty() {
            let index = one_based_index.saturating_sub(1).min(details.len() - 1);
            let item = &details[index];
            resolved = if want_video {
                best_video_variant(item.get("video_info").and_then(|v| v.get("variants")))
            } else {
                item.get("media_url_https")
                    .and_then(|v| v.as_str())
                    .filter(|url| starts_with_http_scheme(url))
                    .map(ToOwned::to_owned)
            };
        }
    }
    if resolved.is_none() && want_video {
        resolved = best_video_variant(root.get("video").and_then(|v| v.get("variants")));
    }
    resolved.ok_or_else(|| {
        format!(
            "No downloadable {} was found on this X post.",
            if want_video { "video" } else { "image" }
        )
    })
}

/// The URL to download for a pasted or dropped media link: an X or Instagram post link is
/// resolved to its video/image file through `fetcher` (blocking); any other link is returned
/// as is.
pub fn resolve_media_download_url(
    fetcher: &dyn crate::platform::HttpFetcher,
    url: &str,
) -> Result<String, String> {
    let trimmed = url.trim();
    if let Some(link) = parse_instagram_media_link(trimmed) {
        let response = fetcher
            .get(
                &instagram_embed_url(&link.shortcode),
                MAX_INSTAGRAM_EMBED_BYTES,
            )
            .map_err(|_| INSTAGRAM_RESTRICTED.to_string())?;
        if !(200..300).contains(&response.status) || response.body.is_empty() {
            return Err(INSTAGRAM_RESTRICTED.into());
        }
        return pick_instagram_media_url(&response.body, link.one_based_index, link.is_video)
            .map(|(url, _)| url);
    }
    let Some((status_id, want_video, index)) = parse_x_media_link(trimmed) else {
        if !starts_with_http_scheme(trimmed) {
            return Err("Only HTTP and HTTPS media URLs can be downloaded.".into());
        }
        return Ok(trimmed.to_string());
    };
    let restricted =
        "Could not extract media from this X post (the post may be private or restricted).";
    let response = fetcher
        .get(&x_syndication_api_url(&status_id), MAX_X_SYNDICATION_BYTES)
        .map_err(|_| restricted.to_string())?;
    if !(200..300).contains(&response.status) || response.body.is_empty() {
        return Err(restricted.into());
    }
    pick_x_media_url(&response.body, want_video, index)
}

/// Short "where it came from" text for a media link, as the desktop download prompt shows
/// it: the URL without scheme, `www.`, query or trailing slash, and `x.com/<user>` for posts.
pub fn media_link_source_label(url: &str) -> String {
    let trimmed = url.trim();
    let mut rest = strip_prefix_ignore_ascii_case(trimmed, "https://")
        .or_else(|| strip_prefix_ignore_ascii_case(trimmed, "http://"))
        .unwrap_or(trimmed);
    if let Some(stripped) = strip_prefix_ignore_ascii_case(rest, "www.") {
        rest = stripped;
    }
    let cleaned = strip_query_and_fragment(rest).trim_end_matches('/');
    if let Some(link) = parse_instagram_media_link(trimmed) {
        let kind = if link.is_video { "reel" } else { "p" };
        return format!("instagram.com/{kind}/{}", link.shortcode);
    }
    if parse_x_media_link(trimmed).is_some() {
        let mut segments = cleaned.split('/');
        if let (Some(host), Some(user)) = (segments.next(), segments.next()) {
            return format!("{host}/{user}");
        }
    }
    if cleaned.is_empty() {
        trimmed.to_string()
    } else {
        cleaned.to_string()
    }
}

/// Remote image/video links in pasted plain text. Empty unless every non-empty line is one,
/// so pasting prose that merely contains a link keeps its normal paste.
pub fn pasted_text_media_links(text: &str) -> Vec<DropCandidate> {
    let candidates = extract_drop_candidates("", &[], text, false, "");
    if candidates
        .iter()
        .any(|candidate| candidate.kind != DropCandidateKind::Remote)
    {
        return Vec::new();
    }
    candidates
}

/// Check if an HTTP(S) URL looks like a direct image or video asset URL (either by file
/// extension, common image/video CDN query parameters, or an X/Twitter media link).
pub fn url_looks_like_media(url: &str) -> bool {
    let trimmed = url.trim();
    if !(starts_with_http_scheme(trimmed) || is_supported_data_uri(trimmed)) {
        return false;
    }
    if is_supported_data_uri(trimmed) {
        return true;
    }
    if parse_x_media_link(trimmed).is_some() || parse_instagram_media_link(trimmed).is_some() {
        return true;
    }
    if format_from_url_path(trimmed).is_some() {
        return true;
    }
    // Check common CDN format query parameters such as `?format=webp`, `?fm=jpg`, `?f=avif`.
    if let Some(q_idx) = trimmed.find('?') {
        let after_q = &trimmed[q_idx + 1..];
        let query = after_q.split('#').next().unwrap_or(after_q);
        for pair in query.split('&') {
            if let Some((key, val)) = pair.split_once('=') {
                let key = key.to_ascii_lowercase();
                if matches!(key.as_str(), "format" | "fm" | "ext" | "f" | "output") {
                    let val_lower = val.to_ascii_lowercase();
                    if MediaFormat::from_extension(&val_lower).is_some() || val_lower == "auto" {
                        return true;
                    }
                }
            }
        }
    }
    false
}

/// Return true if `url` is an HTTP(S) URL whose path/query indicates a supported video.
pub fn url_is_likely_video(url: &str) -> bool {
    let trimmed = url.trim();
    if let Some(rest) = strip_prefix_ignore_ascii_case(trimmed, "data:") {
        let header = rest.split(',').next().unwrap_or("");
        return MediaFormat::from_mime(header).is_some_and(MediaFormat::is_video);
    }
    if let Some((_, is_video, _)) = parse_x_media_link(trimmed) {
        return is_video;
    }
    if let Some(link) = parse_instagram_media_link(trimmed) {
        return link.is_video;
    }
    if let Some(fmt) = format_from_url_path(trimmed) {
        return fmt.is_video();
    }
    if let Some(q_idx) = trimmed.find('?') {
        let after_q = &trimmed[q_idx + 1..];
        let query = after_q.split('#').next().unwrap_or(after_q);
        for pair in query.split('&') {
            if let Some((key, val)) = pair.split_once('=') {
                if matches!(key.to_ascii_lowercase().as_str(), "format" | "fm" | "ext" | "f") {
                    if MediaFormat::from_extension(val).is_some_and(MediaFormat::is_video) {
                        return true;
                    }
                }
            }
        }
    }
    false
}

pub fn format_from_url_path(url: &str) -> Option<MediaFormat> {
    let without_qf = strip_query_and_fragment(url);
    let after_scheme = without_qf
        .find("://")
        .map_or(without_qf, |idx| &without_qf[idx + 3..]);
    let path_start = after_scheme.find('/')?;
    let path = &after_scheme[path_start + 1..];
    format_from_filename(path)
}

pub fn is_supported_data_uri(value: &str) -> bool {
    let Some(rest) = strip_prefix_ignore_ascii_case(value.trim(), "data:") else {
        return false;
    };
    let Some((header, _)) = rest.split_once(',') else {
        return false;
    };
    let mime = header.split(';').next().unwrap_or("").trim();
    MediaFormat::from_mime(mime).is_some()
}

/// Decode a `data:` URI (base64 or percent-encoded) into its MIME type and raw bytes.
pub fn decode_data_uri(uri: &str) -> Result<DecodedDataUri, String> {
    let trimmed = uri.trim();
    let rest = strip_prefix_ignore_ascii_case(trimmed, "data:")
        .ok_or_else(|| "Invalid data URI.".to_string())?;
    let (header, payload) = rest
        .split_once(',')
        .ok_or_else(|| "Malformed data URI.".to_string())?;
    let parts: Vec<&str> = header.split(';').map(str::trim).collect();
    let mime_type = parts.first().copied().unwrap_or("").to_ascii_lowercase();
    if MediaFormat::from_mime(&mime_type).is_none() {
        return Err("Unsupported data URI media format.".into());
    }
    let is_base64 = parts
        .iter()
        .skip(1)
        .any(|part| part.eq_ignore_ascii_case("base64"));
    let bytes = if is_base64 {
        decode_base64(payload)?
    } else {
        percent_decode_bytes(payload)
    };
    Ok(DecodedDataUri { mime_type, bytes })
}

/// Extract ordered media drop candidates from a browser or OS drag-and-drop payload.
pub fn extract_drop_candidates(
    html: &str,
    urls: &[String],
    text: &str,
    has_direct_payload: bool,
    direct_mime: &str,
) -> Vec<DropCandidate> {
    let direct_is_video = MediaFormat::from_mime(direct_mime).is_some_and(MediaFormat::is_video);
    let page_base = extract_source_url(html).or_else(|| {
        urls.iter()
            .map(|u| u.trim())
            .find(|u| starts_with_http_scheme(u) && !url_looks_like_media(u))
            .map(ToOwned::to_owned)
    });

    // 1. Parse `<img>` and `<video>` elements from `text/html`.
    let html_items = extract_html_media(html, page_base.as_deref());
    let mut candidates = Vec::new();
    let mut seen_urls = HashSet::new();
    let mut saw_blob_alt: Option<String> = None;

    for item in html_items {
        if strip_prefix_ignore_ascii_case(&item.url, "blob:").is_some() {
            if saw_blob_alt.is_none() {
                saw_blob_alt = Some(item.alt);
            }
            continue;
        }
        if !seen_urls.insert(item.url.clone()) {
            continue;
        }
        if is_supported_data_uri(&item.url) {
            let is_video = item.is_video || url_is_likely_video(&item.url);
            candidates.push(DropCandidate {
                kind: DropCandidateKind::DataUri,
                label: default_label(is_video),
                url: item.url,
                alt: item.alt,
                is_video,
                referer: String::new(),
            });
        } else if starts_with_http_scheme(&item.url) {
            let is_video = item.is_video || url_is_likely_video(&item.url);
            let label = label_from_url(&item.url, is_video);
            let referer = page_base
                .clone()
                .or_else(|| url_origin(&item.url))
                .unwrap_or_default();
            candidates.push(DropCandidate {
                kind: DropCandidateKind::Remote,
                url: item.url,
                alt: item.alt,
                label,
                is_video,
                referer,
            });
        }
    }

    if !candidates.is_empty() {
        return candidates;
    }

    // If HTML only had a `blob:` image and we have a direct image payload, save it directly.
    if saw_blob_alt.is_some() && has_direct_payload {
        let alt = saw_blob_alt.unwrap_or_default();
        return vec![DropCandidate {
            kind: DropCandidateKind::Direct,
            url: String::new(),
            label: if alt.is_empty() {
                default_label(direct_is_video)
            } else {
                alt.clone()
            },
            alt,
            is_video: direct_is_video,
            referer: String::new(),
        }];
    }

    // 2. Inspect `text/uri-list` URLs.
    let mut remote_media = Vec::new();
    let mut remote_any = Vec::new();
    let mut data_uris = Vec::new();
    let mut local_media = Vec::new();

    for raw in urls {
        let u = normalize_url_candidate(raw.trim());
        if u.is_empty() || !seen_urls.insert(u.clone()) {
            continue;
        }
        if is_supported_data_uri(&u) {
            let is_video = url_is_likely_video(&u);
            data_uris.push(DropCandidate {
                kind: DropCandidateKind::DataUri,
                url: u,
                alt: String::new(),
                label: default_label(is_video),
                is_video,
                referer: String::new(),
            });
        } else if starts_with_http_scheme(&u) {
            let is_video = url_is_likely_video(&u);
            let candidate = DropCandidate {
                kind: DropCandidateKind::Remote,
                label: label_from_url(&u, is_video),
                referer: url_origin(&u).unwrap_or_default(),
                url: u.clone(),
                alt: String::new(),
                is_video,
            };
            if url_looks_like_media(&u) {
                remote_media.push(candidate);
            } else {
                remote_any.push(candidate);
            }
        } else if strip_prefix_ignore_ascii_case(&u, "file:").is_some() {
            if let Some(fmt) = format_from_url_path(&u) {
                local_media.push(DropCandidate {
                    kind: DropCandidateKind::LocalFile,
                    label: label_from_url(&u, fmt.is_video()),
                    url: u,
                    alt: String::new(),
                    is_video: fmt.is_video(),
                    referer: String::new(),
                });
            }
        }
    }

    if !remote_media.is_empty() || !data_uris.is_empty() {
        candidates.extend(remote_media);
        candidates.extend(data_uris);
        return candidates;
    }

    // Safari often drags an extensionless remote image URL alongside a direct image payload.
    if !remote_any.is_empty() && has_direct_payload {
        return remote_any;
    }

    if !local_media.is_empty() {
        return local_media;
    }

    // 3. Inspect `text/plain` when it consists strictly of supported media URLs or data URIs.
    let trimmed_text = text.trim();
    if !trimmed_text.is_empty() {
        let mut text_candidates = Vec::new();
        let mut all_valid = true;
        for line in trimmed_text.lines() {
            let line = line.trim();
            if line.is_empty() || line.starts_with('#') {
                continue;
            }
            let normalized = normalize_url_candidate(line);
            if is_supported_data_uri(&normalized) {
                if seen_urls.insert(normalized.clone()) {
                    let is_video = url_is_likely_video(&normalized);
                    text_candidates.push(DropCandidate {
                        kind: DropCandidateKind::DataUri,
                        url: normalized,
                        alt: String::new(),
                        label: default_label(is_video),
                        is_video,
                        referer: String::new(),
                    });
                }
            } else if starts_with_http_scheme(&normalized) && url_looks_like_media(&normalized) {
                if seen_urls.insert(normalized.clone()) {
                    let is_video = url_is_likely_video(&normalized);
                    text_candidates.push(DropCandidate {
                        kind: DropCandidateKind::Remote,
                        label: label_from_url(&normalized, is_video),
                        referer: url_origin(&normalized).unwrap_or_default(),
                        url: normalized,
                        alt: String::new(),
                        is_video,
                    });
                }
            } else {
                all_valid = false;
                break;
            }
        }
        if all_valid && !text_candidates.is_empty() {
            return text_candidates;
        }
    }

    // 4. Direct image/video payload (e.g. raw `image/png`, `video/mp4`, or `QImage`).
    if has_direct_payload {
        return vec![DropCandidate {
            kind: DropCandidateKind::Direct,
            url: String::new(),
            alt: String::new(),
            label: default_label(direct_is_video),
            is_video: direct_is_video,
            referer: String::new(),
        }];
    }

    Vec::new()
}

#[derive(Clone, Debug, PartialEq, Eq)]
struct HtmlMediaItem {
    url: String,
    alt: String,
    is_video: bool,
}

fn extract_html_media(html: &str, base_url: Option<&str>) -> Vec<HtmlMediaItem> {
    if html.is_empty() {
        return Vec::new();
    }

    let mut items = Vec::new();
    let bytes = html.as_bytes();
    let mut i = 0;
    let mut in_video = false;
    let mut current_video_alt = String::new();
    let mut current_video_sources: Vec<(String, String)> = Vec::new();

    while i < bytes.len() {
        if bytes[i] != b'<' {
            i += 1;
            continue;
        }
        // Skip HTML comments `<!-- ... -->`.
        if html[i..].starts_with("<!--") {
            if let Some(end) = html[i + 4..].find("-->") {
                i += 4 + end + 3;
                continue;
            }
            break;
        }
        let Some(tag_end_rel) = find_tag_end(&html[i..]) else {
            break;
        };
        let tag_raw = &html[i + 1..i + tag_end_rel];
        i += tag_end_rel + 1;

        let trimmed = tag_raw.trim();
        if trimmed.is_empty() {
            continue;
        }

        if let Some(closing) = trimmed.strip_prefix('/') {
            let name = closing
                .split(|c: char| c.is_ascii_whitespace() || c == '>')
                .next()
                .unwrap_or("");
            if name.eq_ignore_ascii_case("video") && in_video {
                if let Some(url) = pick_best_video_source(&current_video_sources, base_url) {
                    items.push(HtmlMediaItem {
                        url,
                        alt: current_video_alt.clone(),
                        is_video: true,
                    });
                }
                in_video = false;
                current_video_alt.clear();
                current_video_sources.clear();
            }
            continue;
        }

        let name_end = trimmed
            .find(|c: char| c.is_ascii_whitespace() || c == '/')
            .unwrap_or(trimmed.len());
        let tag_name = &trimmed[..name_end];
        let attrs_raw = &trimmed[name_end..];

        if tag_name.eq_ignore_ascii_case("img") {
            let attrs = parse_html_attributes(attrs_raw);
            let src = attrs
                .get("src")
                .map(|s| decode_html_entities(s))
                .unwrap_or_default();
            let srcset = attrs
                .get("srcset")
                .map(|s| decode_html_entities(s))
                .unwrap_or_default();
            let alt = attrs
                .get("alt")
                .map(|s| sanitize_alt_text(&decode_html_entities(s)))
                .unwrap_or_default();

            let chosen = pick_best_image_url(&src, &srcset, base_url);
            if let Some(url) = chosen {
                items.push(HtmlMediaItem {
                    url,
                    alt,
                    is_video: false,
                });
            }
        } else if tag_name.eq_ignore_ascii_case("video") {
            let attrs = parse_html_attributes(attrs_raw);
            let alt = attrs
                .get("title")
                .or_else(|| attrs.get("aria-label"))
                .map(|s| sanitize_alt_text(&decode_html_entities(s)))
                .unwrap_or_default();
            let mut sources = Vec::new();
            if let Some(src) = attrs.get("src") {
                sources.push((decode_html_entities(src), String::new()));
            }
            let self_closing = trimmed.ends_with('/');
            if self_closing {
                if let Some(url) = pick_best_video_source(&sources, base_url) {
                    items.push(HtmlMediaItem {
                        url,
                        alt,
                        is_video: true,
                    });
                }
            } else {
                // Flush any unclosed previous `<video>` block first.
                if in_video {
                    if let Some(url) = pick_best_video_source(&current_video_sources, base_url) {
                        items.push(HtmlMediaItem {
                            url,
                            alt: current_video_alt.clone(),
                            is_video: true,
                        });
                    }
                }
                in_video = true;
                current_video_alt = alt;
                current_video_sources = sources;
            }
        } else if tag_name.eq_ignore_ascii_case("source") && in_video {
            let attrs = parse_html_attributes(attrs_raw);
            if let Some(src) = attrs.get("src") {
                let mime = attrs
                    .get("type")
                    .map(|s| decode_html_entities(s))
                    .unwrap_or_default();
                current_video_sources.push((decode_html_entities(src), mime));
            }
        }
    }

    if in_video {
        if let Some(url) = pick_best_video_source(&current_video_sources, base_url) {
            items.push(HtmlMediaItem {
                url,
                alt: current_video_alt,
                is_video: true,
            });
        }
    }

    items
}

fn find_tag_end(slice: &str) -> Option<usize> {
    let bytes = slice.as_bytes();
    let mut quote: Option<u8> = None;
    for (idx, &b) in bytes.iter().enumerate().skip(1) {
        if let Some(q) = quote {
            if b == q {
                quote = None;
            }
        } else if b == b'"' || b == b'\'' {
            quote = Some(b);
        } else if b == b'>' {
            return Some(idx);
        }
    }
    None
}

fn parse_html_attributes(input: &str) -> std::collections::HashMap<String, String> {
    let mut map = std::collections::HashMap::new();
    let bytes = input.as_bytes();
    let mut i = 0;
    while i < bytes.len() {
        while i < bytes.len() && (bytes[i].is_ascii_whitespace() || bytes[i] == b'/') {
            i += 1;
        }
        if i >= bytes.len() {
            break;
        }
        let name_start = i;
        while i < bytes.len()
            && !bytes[i].is_ascii_whitespace()
            && bytes[i] != b'='
            && bytes[i] != b'/'
            && bytes[i] != b'>'
        {
            i += 1;
        }
        let name = input[name_start..i].to_ascii_lowercase();
        while i < bytes.len() && bytes[i].is_ascii_whitespace() {
            i += 1;
        }
        if i < bytes.len() && bytes[i] == b'=' {
            i += 1;
            while i < bytes.len() && bytes[i].is_ascii_whitespace() {
                i += 1;
            }
            if i >= bytes.len() {
                break;
            }
            let value = if bytes[i] == b'"' || bytes[i] == b'\'' {
                let q = bytes[i];
                i += 1;
                let start = i;
                while i < bytes.len() && bytes[i] != q {
                    i += 1;
                }
                let val = &input[start..i];
                if i < bytes.len() {
                    i += 1;
                }
                val
            } else {
                let start = i;
                while i < bytes.len() && !bytes[i].is_ascii_whitespace() && bytes[i] != b'>' {
                    i += 1;
                }
                &input[start..i]
            };
            if !name.is_empty() {
                map.entry(name).or_insert_with(|| value.to_string());
            }
        }
    }
    map
}

fn pick_best_image_url(src: &str, srcset: &str, base_url: Option<&str>) -> Option<String> {
    let resolved_src = resolve_html_url(src, base_url);
    let src_is_placeholder = resolved_src
        .as_deref()
        .is_some_and(|u| u.starts_with("data:image/gif;") && u.len() < 120);

    if let Some(ref url) = resolved_src {
        if !src_is_placeholder
            && (starts_with_http_scheme(url)
                || is_supported_data_uri(url)
                || strip_prefix_ignore_ascii_case(url, "blob:").is_some())
        {
            return Some(url.clone());
        }
    }

    if !srcset.trim().is_empty() {
        if let Some(from_srcset) = pick_best_srcset_url(srcset, base_url) {
            return Some(from_srcset);
        }
    }

    resolved_src.filter(|u| {
        starts_with_http_scheme(u)
            || is_supported_data_uri(u)
            || strip_prefix_ignore_ascii_case(u, "blob:").is_some()
    })
}

fn pick_best_srcset_url(srcset: &str, base_url: Option<&str>) -> Option<String> {
    let mut best: Option<(f64, String)> = None;
    for candidate in srcset.split(',') {
        let trimmed = candidate.trim();
        if trimmed.is_empty() {
            continue;
        }
        let mut parts = trimmed.split_whitespace();
        let Some(raw_url) = parts.next() else {
            continue;
        };
        let Some(url) = resolve_html_url(raw_url, base_url) else {
            continue;
        };
        if !(starts_with_http_scheme(&url) || is_supported_data_uri(&url)) {
            continue;
        }
        let score = parts
            .next()
            .and_then(|desc| {
                if let Some(w) = desc.strip_suffix('w') {
                    w.parse::<f64>().ok()
                } else if let Some(x) = desc.strip_suffix('x') {
                    x.parse::<f64>().ok().map(|v| v * 1000.0)
                } else {
                    None
                }
            })
            .unwrap_or(1000.0);
        if best.as_ref().is_none_or(|(best_score, _)| score > *best_score) {
            best = Some((score, url));
        }
    }
    best.map(|(_, url)| url)
}

fn pick_best_video_source(sources: &[(String, String)], base_url: Option<&str>) -> Option<String> {
    let mut fallback = None;
    for (raw_src, mime) in sources {
        let Some(url) = resolve_html_url(raw_src, base_url) else {
            continue;
        };
        if !(starts_with_http_scheme(&url) || is_supported_data_uri(&url)) {
            continue;
        }
        let supported_mime = !mime.is_empty()
            && MediaFormat::from_mime(mime).is_some_and(MediaFormat::is_video);
        let supported_ext = format_from_url_path(&url).is_some_and(MediaFormat::is_video);
        if supported_mime || supported_ext {
            return Some(url);
        }
        if fallback.is_none() {
            fallback = Some(url);
        }
    }
    fallback
}

fn resolve_html_url(raw: &str, base_url: Option<&str>) -> Option<String> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return None;
    }
    if trimmed.starts_with("//") {
        return Some(format!("https:{trimmed}"));
    }
    if starts_with_http_scheme(trimmed)
        || is_supported_data_uri(trimmed)
        || strip_prefix_ignore_ascii_case(trimmed, "blob:").is_some()
    {
        return Some(trimmed.to_string());
    }
    let base = base_url.filter(|b| starts_with_http_scheme(b))?;
    resolve_relative_http_url(base, trimmed)
}

fn resolve_relative_http_url(base: &str, relative: &str) -> Option<String> {
    let origin = url_origin(base)?;
    if relative.starts_with('/') {
        return Some(format!("{origin}{relative}"));
    }
    let without_qf = strip_query_and_fragment(base);
    let scheme_end = without_qf.find("://")? + 3;
    let base_dir = match without_qf[scheme_end..].rfind('/') {
        Some(slash_rel) => &without_qf[..scheme_end + slash_rel + 1],
        None => return Some(format!("{origin}/{relative}")),
    };
    Some(format!("{base_dir}{relative}"))
}

fn extract_source_url(html: &str) -> Option<String> {
    for line in html.lines().take(12) {
        let trimmed = line.trim();
        if let Some(rest) = trimmed.strip_prefix("SourceURL:") {
            let url = rest.trim();
            if starts_with_http_scheme(url) {
                return Some(url.to_string());
            }
        }
    }
    None
}

fn normalize_url_candidate(raw: &str) -> String {
    let trimmed = raw.trim();
    if trimmed.starts_with("//") {
        format!("https:{trimmed}")
    } else {
        trimmed.to_string()
    }
}

pub fn starts_with_http_scheme(url: &str) -> bool {
    strip_prefix_ignore_ascii_case(url, "https://").is_some()
        || strip_prefix_ignore_ascii_case(url, "http://").is_some()
}

fn url_origin(url: &str) -> Option<String> {
    let scheme_end = url.find("://")?;
    let after_scheme = &url[scheme_end + 3..];
    let host_end = after_scheme
        .find(['/', '?', '#'])
        .unwrap_or(after_scheme.len());
    if host_end == 0 {
        return None;
    }
    Some(url[..scheme_end + 3 + host_end].to_string())
}

/// Extract a filename from an HTTP `Content-Disposition` header, preferring RFC 5987 `filename*`.
pub fn extract_filename_from_content_disposition(header: &str) -> Option<String> {
    if header.trim().is_empty() {
        return None;
    }
    let mut plain_filename: Option<String> = None;
    for part in header.split(';').skip(1) {
        let part = part.trim();
        let Some((key, val)) = part.split_once('=') else {
            continue;
        };
        let key = key.trim();
        let val = val.trim();
        if key.eq_ignore_ascii_case("filename*") {
            let unquoted = val.trim_matches('"');
            let encoded = unquoted
                .splitn(3, '\'')
                .nth(2)
                .unwrap_or(unquoted);
            let decoded = percent_decode_utf8(encoded);
            if !decoded.trim().is_empty() {
                return Some(decoded);
            }
        } else if key.eq_ignore_ascii_case("filename") && plain_filename.is_none() {
            let unquoted = unquote_header_value(val);
            if !unquoted.trim().is_empty() {
                plain_filename = Some(unquoted);
            }
        }
    }
    plain_filename
}

fn unquote_header_value(val: &str) -> String {
    let trimmed = val.trim();
    if trimmed.len() >= 2 && trimmed.starts_with('"') && trimmed.ends_with('"') {
        let inner = &trimmed[1..trimmed.len() - 1];
        let mut out = String::with_capacity(inner.len());
        let mut chars = inner.chars();
        while let Some(ch) = chars.next() {
            if ch == '\\' {
                if let Some(next) = chars.next() {
                    out.push(next);
                }
            } else {
                out.push(ch);
            }
        }
        out
    } else {
        trimmed.to_string()
    }
}

/// Extract the percent-decoded filename segment from a URL path.
pub fn extract_filename_from_url(url: &str) -> Option<String> {
    let without_qf = strip_query_and_fragment(url.trim());
    let after_scheme = without_qf
        .find("://")
        .map_or(without_qf, |idx| &without_qf[idx + 3..]);
    let path_start = after_scheme.find('/')?;
    let path = &after_scheme[path_start + 1..];
    let segment = path.rsplit('/').find(|seg| !seg.is_empty())?;
    let decoded = percent_decode_utf8(segment);
    let trimmed = decoded.trim();
    if trimmed.is_empty() || trimmed == "." || trimmed == ".." {
        None
    } else {
        Some(trimmed.to_string())
    }
}

/// Build a sanitized `(stem, extension)` pair for saving into `/Media`, reconciling the original
/// filename (if any) with the authoritative detected `format`.
pub fn build_sanitized_filename(
    preferred_name: Option<&str>,
    format: MediaFormat,
) -> (String, String) {
    let fallback_stem = if format.is_video() { "video" } else { "image" };
    let mut chosen_ext = format.default_extension().to_string();

    let raw_leaf = preferred_name
        .map(|name| name.rsplit(['/', '\\']).next().unwrap_or(name).trim())
        .filter(|name| !name.is_empty());

    let raw_stem = match raw_leaf {
        Some(leaf) => {
            if let Some((stem_part, ext_part)) = leaf.rsplit_once('.') {
                if !stem_part.is_empty() && !ext_part.is_empty() && ext_part.len() <= 10 {
                    if format.accepts_extension(ext_part) {
                        chosen_ext = ext_part.to_ascii_lowercase();
                        stem_part
                    } else if MediaFormat::from_extension(ext_part).is_some()
                        || is_generic_web_endpoint_extension(ext_part)
                    {
                        stem_part
                    } else {
                        leaf
                    }
                } else {
                    leaf
                }
            } else {
                leaf
            }
        }
        None => fallback_stem,
    };

    let stem = sanitize_filename_stem(raw_stem, fallback_stem);
    (stem, chosen_ext)
}

fn is_generic_web_endpoint_extension(ext: &str) -> bool {
    matches!(
        ext.to_ascii_lowercase().as_str(),
        "php" | "ashx" | "aspx" | "jsp" | "cgi" | "bin" | "tmp" | "octet" | "image" | "img"
    )
}

/// Sanitize a filename stem so it is safe across macOS, Windows, Linux, and Markdown paths.
pub fn sanitize_filename_stem(raw: &str, fallback: &str) -> String {
    let mut out = String::with_capacity(raw.len().min(120));
    let mut last_was_space = false;
    let mut last_was_dash = false;

    for ch in raw.chars() {
        if ch.is_control()
            || matches!(ch, '/' | '\\' | ':' | '*' | '?' | '"' | '<' | '>' | '|')
        {
            if !out.is_empty() && !last_was_dash && !last_was_space {
                out.push('-');
                last_was_dash = true;
            }
            continue;
        }
        if ch.is_whitespace() {
            if !out.is_empty() && !last_was_space {
                out.push(' ');
                last_was_space = true;
                last_was_dash = false;
            }
            continue;
        }
        out.push(ch);
        last_was_space = false;
        last_was_dash = ch == '-';
    }

    let trimmed = out
        .trim_matches(|c: char| c.is_whitespace() || c == '.' || c == '-')
        .to_string();

    if trimmed.is_empty() {
        return fallback.to_string();
    }

    // Truncate to at most 120 Unicode scalar values.
    let mut truncated: String = trimmed.chars().take(120).collect();
    truncated = truncated
        .trim_matches(|c: char| c.is_whitespace() || c == '.' || c == '-')
        .to_string();

    if truncated.is_empty() {
        return fallback.to_string();
    }

    if is_windows_reserved_name(&truncated) {
        return format!("{fallback}-{truncated}");
    }

    truncated
}

fn is_windows_reserved_name(stem: &str) -> bool {
    let upper = stem.to_ascii_uppercase();
    matches!(
        upper.as_str(),
        "CON"
            | "PRN"
            | "AUX"
            | "NUL"
            | "COM1"
            | "COM2"
            | "COM3"
            | "COM4"
            | "COM5"
            | "COM6"
            | "COM7"
            | "COM8"
            | "COM9"
            | "LPT1"
            | "LPT2"
            | "LPT3"
            | "LPT4"
            | "LPT5"
            | "LPT6"
            | "LPT7"
            | "LPT8"
            | "LPT9"
    )
}

/// Sanitize alt text for insertion inside `![alt](...)`.
pub fn sanitize_alt_text(raw: &str) -> String {
    let mut out = String::with_capacity(raw.len());
    let mut last_was_space = false;
    for ch in raw.chars() {
        if ch.is_control() || ch.is_whitespace() {
            if !out.is_empty() && !last_was_space {
                out.push(' ');
                last_was_space = true;
            }
        } else {
            out.push(ch);
            last_was_space = false;
        }
    }
    out.trim().chars().take(200).collect()
}

/// Format a Markdown embed `![alt](relative/path/to/file.ext)` that cleanly round-trips through
/// `notes_core::document_spans` and local media resolution.
pub fn format_markdown_media_embed(relative_path: &str, alt: &str) -> String {
    let clean_alt = sanitize_alt_text(alt)
        .replace('\\', "\\\\")
        .replace('[', "\\[")
        .replace(']', "\\]");

    format!("![{clean_alt}]({})", crate::markdown_destination(relative_path))
}

fn default_label(is_video: bool) -> String {
    if is_video {
        "video".to_string()
    } else {
        "image".to_string()
    }
}

fn label_from_url(url: &str, is_video: bool) -> String {
    if let Some(link) = parse_instagram_media_link(url) {
        let ext = if link.is_video { "mp4" } else { "jpg" };
        return format!("instagram-{}.{ext}", link.shortcode);
    }
    if let Some((id, video, _)) = parse_x_media_link(url) {
        return if video {
            format!("x-{id}.mp4")
        } else {
            format!("x-{id}.jpg")
        };
    }
    extract_filename_from_url(url).unwrap_or_else(|| default_label(is_video))
}

fn strip_query_and_fragment(value: &str) -> &str {
    let end = value.find(['?', '#']).unwrap_or(value.len());
    &value[..end]
}

fn strip_prefix_ignore_ascii_case<'a>(value: &'a str, prefix: &str) -> Option<&'a str> {
    if value.len() < prefix.len() {
        return None;
    }
    if value[..prefix.len()].eq_ignore_ascii_case(prefix) {
        Some(&value[prefix.len()..])
    } else {
        None
    }
}

fn decode_html_entities(input: &str) -> String {
    if !input.contains('&') {
        return input.to_string();
    }
    let mut out = String::with_capacity(input.len());
    let mut rest = input;
    while let Some(amp) = rest.find('&') {
        out.push_str(&rest[..amp]);
        let after = &rest[amp + 1..];
        if let Some(semi) = after.find(';').filter(|&idx| idx > 0 && idx <= 12) {
            let entity = &after[..semi];
            let decoded = match entity {
                "amp" => Some('&'),
                "lt" => Some('<'),
                "gt" => Some('>'),
                "quot" => Some('"'),
                "apos" => Some('\''),
                "nbsp" => Some(' '),
                _ if entity.starts_with("#x") || entity.starts_with("#X") => {
                    u32::from_str_radix(&entity[2..], 16)
                        .ok()
                        .and_then(char::from_u32)
                }
                _ if entity.starts_with('#') => entity[1..]
                    .parse::<u32>()
                    .ok()
                    .and_then(char::from_u32),
                _ => None,
            };
            if let Some(ch) = decoded {
                out.push(ch);
                rest = &after[semi + 1..];
                continue;
            }
        }
        out.push('&');
        rest = after;
    }
    out.push_str(rest);
    out
}

fn percent_decode_bytes(input: &str) -> Vec<u8> {
    let bytes = input.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'%' && i + 2 < bytes.len() {
            if let (Some(hi), Some(lo)) = (hex_value(bytes[i + 1]), hex_value(bytes[i + 2])) {
                out.push((hi << 4) | lo);
                i += 3;
                continue;
            }
        }
        out.push(bytes[i]);
        i += 1;
    }
    out
}

fn percent_decode_utf8(input: &str) -> String {
    String::from_utf8(percent_decode_bytes(input)).unwrap_or_else(|_| input.to_string())
}

fn hex_value(b: u8) -> Option<u8> {
    match b {
        b'0'..=b'9' => Some(b - b'0'),
        b'a'..=b'f' => Some(b - b'a' + 10),
        b'A'..=b'F' => Some(b - b'A' + 10),
        _ => None,
    }
}

fn decode_base64(input: &str) -> Result<Vec<u8>, String> {
    let mut out = Vec::with_capacity(input.len() * 3 / 4);
    let mut buf: u32 = 0;
    let mut bits: u8 = 0;

    for b in input.bytes() {
        if b.is_ascii_whitespace() {
            continue;
        }
        if b == b'=' {
            break;
        }
        let val = match b {
            b'A'..=b'Z' => b - b'A',
            b'a'..=b'z' => b - b'a' + 26,
            b'0'..=b'9' => b - b'0' + 52,
            b'+' | b'-' => 62,
            b'/' | b'_' => 63,
            _ => return Err("Invalid base64 data in media URI.".into()),
        };
        buf = (buf << 6) | u32::from(val);
        bits += 6;
        if bits >= 8 {
            bits -= 8;
            out.push(((buf >> bits) & 0xFF) as u8);
        }
    }
    Ok(out)
}

pub const DEFAULT_MEDIA_FOLDER_NAME: &str = "Media";
const SNIFF_HEADER_BYTES: usize = 8192;
const MAX_COLLISION_ATTEMPTS: usize = 10_000;

/// Configures where dropped or imported media assets are saved inside a workspace.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum MediaFolderMode {
    SpaceSubfolder = 0,
    SpaceRoot = 1,
    CurrentFileFolder = 2,
    CurrentFileSubfolder = 3,
}

impl MediaFolderMode {
    pub fn from_i32(value: i32) -> Self {
        match value {
            1 => Self::SpaceRoot,
            2 => Self::CurrentFileFolder,
            3 => Self::CurrentFileSubfolder,
            _ => Self::SpaceSubfolder,
        }
    }
}

/// Destination policy for saving media assets.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct MediaDestination {
    pub mode: MediaFolderMode,
    pub subfolder: String,
}

impl Default for MediaDestination {
    fn default() -> Self {
        Self {
            mode: MediaFolderMode::SpaceSubfolder,
            subfolder: DEFAULT_MEDIA_FOLDER_NAME.to_string(),
        }
    }
}

/// Outcome of importing or finalizing a media file on disk.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SavedMediaResult {
    pub path: std::path::PathBuf,
    pub file_name: String,
    pub markdown_embed: String,
    pub is_video: bool,
    pub copied: bool,
}

/// Validates a temporary downloaded file, saves it into the configured media folder
/// using collision-safe `O_EXCL` creation, and returns the resulting path and Markdown embed.
#[allow(clippy::too_many_arguments)]
pub fn finalize_downloaded_file(
    temp_path: &std::path::Path,
    target_root: &str,
    original_url: &str,
    content_disposition: &str,
    content_type: &str,
    alt: &str,
    note_dir: &str,
    workspace_dir: &str,
    destination: &MediaDestination,
) -> Result<SavedMediaResult, String> {
    use std::io::{Seek, SeekFrom};

    let root = resolve_directory_path(target_root)?
        .ok_or_else(|| "Save the document or open a Space before dropping media.".to_string())?;
    let document_dir = resolve_directory_path(note_dir).ok().flatten();
    let mut src = std::fs::File::open(temp_path)
        .map_err(|err| format!("Could not read downloaded media: {err}"))?;

    let mut header = vec![0u8; SNIFF_HEADER_BYTES];
    let read_len = read_prefix(&mut src, &mut header)
        .map_err(|err| format!("Could not inspect downloaded media: {err}"))?;
    header.truncate(read_len);

    let preferred_name = extract_filename_from_content_disposition(content_disposition)
        .or_else(|| extract_filename_from_url(original_url));
    let content_type_hint = (!content_type.trim().is_empty()).then_some(content_type);
    let format = validate_media_bytes(&header, content_type_hint, preferred_name.as_deref())?;

    src.seek(SeekFrom::Start(0))
        .map_err(|err| format!("Could not rewind downloaded media: {err}"))?;

    let saved_path = save_stream_to_media_folder(
        &root,
        document_dir.as_deref(),
        destination,
        preferred_name.as_deref(),
        format,
        &mut src,
    )?;
    build_saved_result(saved_path, format, alt, note_dir, workspace_dir, true)
}

/// Decodes a `data:` URI, validates its bytes as an allowed image/video format, saves it into
/// the configured media folder, and returns the resulting path and Markdown embed.
pub fn save_data_uri(
    data_uri: &str,
    target_root: &str,
    alt: &str,
    note_dir: &str,
    workspace_dir: &str,
    destination: &MediaDestination,
) -> Result<SavedMediaResult, String> {
    let root = resolve_directory_path(target_root)?
        .ok_or_else(|| "Save the document or open a Space before dropping media.".to_string())?;
    let document_dir = resolve_directory_path(note_dir).ok().flatten();
    let decoded = decode_data_uri(data_uri)?;
    let format = validate_media_bytes(&decoded.bytes, Some(&decoded.mime_type), None)?;
    let mut cursor = std::io::Cursor::new(&decoded.bytes);
    let saved_path = save_stream_to_media_folder(
        &root,
        document_dir.as_deref(),
        destination,
        None,
        format,
        &mut cursor,
    )?;
    build_saved_result(saved_path, format, alt, note_dir, workspace_dir, true)
}

/// Imports a local file (path or `file:` URL) into the configured media folder unless it
/// already resides inside `target_root`, in which case it is referenced directly.
pub fn import_local_file(
    local_url: &str,
    target_root: &str,
    alt: &str,
    note_dir: &str,
    workspace_dir: &str,
    destination: &MediaDestination,
) -> Result<SavedMediaResult, String> {
    use std::io::{Seek, SeekFrom};

    let root = resolve_directory_path(target_root)?
        .ok_or_else(|| "Save the document or open a Space before dropping media.".to_string())?;
    let document_dir = resolve_directory_path(note_dir).ok().flatten();
    let source_path = resolve_file_path(local_url)?;
    let mut src = std::fs::File::open(&source_path)
        .map_err(|err| format!("Could not open dropped file: {err}"))?;
    let mut header = vec![0u8; SNIFF_HEADER_BYTES];
    let read_len = read_prefix(&mut src, &mut header)
        .map_err(|err| format!("Could not inspect dropped file: {err}"))?;
    header.truncate(read_len);

    let preferred_name = source_path
        .file_name()
        .and_then(|name| name.to_str())
        .map(ToOwned::to_owned);
    let format = validate_media_bytes(&header, None, preferred_name.as_deref())?;

    if let (Ok(canon_src), Ok(canon_root)) =
        (std::fs::canonicalize(&source_path), std::fs::canonicalize(&root))
    {
        if canon_src.starts_with(&canon_root) {
            return build_saved_result(canon_src, format, alt, note_dir, workspace_dir, false);
        }
    }

    src.seek(SeekFrom::Start(0))
        .map_err(|err| format!("Could not read dropped file: {err}"))?;
    let saved_path = save_stream_to_media_folder(
        &root,
        document_dir.as_deref(),
        destination,
        preferred_name.as_deref(),
        format,
        &mut src,
    )?;
    build_saved_result(saved_path, format, alt, note_dir, workspace_dir, true)
}

/// Validates and splits a configured media subfolder path into clean segments.
pub fn parse_media_subfolder(raw: &str) -> Result<Vec<String>, String> {
    let normalized = raw.replace('\\', "/");
    let mut segments = Vec::new();
    for raw_part in normalized.split('/') {
        let part = raw_part.trim();
        if part.is_empty() || part == "." {
            continue;
        }
        if part == ".." {
            return Err("Media folder path cannot contain \"..\".".into());
        }
        if part.ends_with('.') {
            return Err("Media folder names cannot end with a period.".into());
        }
        if part
            .chars()
            .any(|ch| ch.is_control() || matches!(ch, ':' | '*' | '?' | '"' | '<' | '>' | '|'))
        {
            return Err("Media folder name contains unsupported characters.".into());
        }
        segments.push(part.to_string());
    }
    if segments.is_empty() {
        return Ok(vec![DEFAULT_MEDIA_FOLDER_NAME.to_string()]);
    }
    if segments[0].eq_ignore_ascii_case(".happynotes") {
        return Err("The .happynotes folder is reserved by HappyNotes.".into());
    }
    Ok(segments)
}

/// Computes a POSIX-style relative path from directory `from_dir` to file `to_file`.
pub fn relative_posix_path(
    from_dir: &std::path::Path,
    to_file: &std::path::Path,
) -> Option<String> {
    use std::path::Component;

    let from_comps: Vec<_> = from_dir.components().collect();
    let to_comps: Vec<_> = to_file.components().collect();

    if from_comps.first() != to_comps.first() {
        return None;
    }

    let mut common = 0usize;
    while common < from_comps.len()
        && common < to_comps.len()
        && from_comps[common] == to_comps[common]
    {
        common += 1;
    }

    let mut parts: Vec<String> = Vec::new();
    for comp in &from_comps[common..] {
        if matches!(comp, Component::Normal(_)) {
            parts.push("..".to_string());
        }
    }
    for comp in &to_comps[common..] {
        match comp {
            Component::Normal(seg) => parts.push(seg.to_str()?.to_string()),
            Component::CurDir => {}
            _ => return None,
        }
    }
    if parts.is_empty() {
        return None;
    }
    Some(parts.join("/"))
}

fn build_saved_result(
    saved_path: std::path::PathBuf,
    format: MediaFormat,
    alt: &str,
    note_dir: &str,
    workspace_dir: &str,
    copied: bool,
) -> Result<SavedMediaResult, String> {
    let file_name = saved_path
        .file_name()
        .and_then(|name| name.to_str())
        .unwrap_or("")
        .to_string();

    let note_base = resolve_directory_path(note_dir).ok().flatten();
    let workspace_base = resolve_directory_path(workspace_dir).ok().flatten();
    let base_dir = note_base.as_deref().or(workspace_base.as_deref());

    let relative = compute_relative_markdown_path(&saved_path, base_dir);
    let markdown_embed = format_markdown_media_embed(&relative, alt);

    Ok(SavedMediaResult {
        path: saved_path,
        file_name,
        markdown_embed,
        is_video: format.is_video(),
        copied,
    })
}

fn resolve_media_target_dir<'a>(
    root: &'a std::path::Path,
    document_dir: Option<&'a std::path::Path>,
    destination: &MediaDestination,
) -> Result<(&'a std::path::Path, Vec<String>, String), String> {
    let valid_document_dir = document_dir.filter(|dir| dir.is_dir());
    match destination.mode {
        MediaFolderMode::SpaceSubfolder => {
            let segments = parse_media_subfolder(&destination.subfolder)?;
            let label = format!("/{}", segments.join("/"));
            Ok((root, segments, label))
        }
        MediaFolderMode::SpaceRoot => Ok((root, Vec::new(), "the Space folder".to_string())),
        MediaFolderMode::CurrentFileFolder => {
            let base = valid_document_dir.unwrap_or(root);
            let label = if valid_document_dir.is_some() {
                "the current file's folder".to_string()
            } else {
                "the Space folder".to_string()
            };
            Ok((base, Vec::new(), label))
        }
        MediaFolderMode::CurrentFileSubfolder => {
            let segments = parse_media_subfolder(&destination.subfolder)?;
            let base = valid_document_dir.unwrap_or(root);
            let label = if valid_document_dir.is_some() {
                format!("./{}", segments.join("/"))
            } else {
                format!("/{}", segments.join("/"))
            };
            Ok((base, segments, label))
        }
    }
}

fn ensure_media_folder(
    base_dir: &std::path::Path,
    segments: &[String],
    display_label: &str,
) -> Result<std::path::PathBuf, String> {
    if !base_dir.is_dir() {
        return Err("The target folder could not be found.".into());
    }
    let mut current = base_dir.to_path_buf();
    for segment in segments {
        current.push(segment);
        match std::fs::symlink_metadata(&current) {
            Ok(meta) => {
                if meta.file_type().is_symlink() || !meta.is_dir() {
                    return Err(format!(
                        "Could not use {display_label} because a non-folder item already exists there."
                    ));
                }
            }
            Err(err) if err.kind() == std::io::ErrorKind::NotFound => {
                std::fs::create_dir(&current).map_err(|err| {
                    format!("Could not create the media folder ({display_label}): {err}")
                })?;
            }
            Err(err) => {
                return Err(format!(
                    "Could not access the media folder ({display_label}): {err}"
                ));
            }
        }
    }
    Ok(current)
}

fn save_stream_to_media_folder<R: std::io::Read>(
    root: &std::path::Path,
    document_dir: Option<&std::path::Path>,
    destination: &MediaDestination,
    preferred_name: Option<&str>,
    format: MediaFormat,
    reader: &mut R,
) -> Result<std::path::PathBuf, String> {
    use std::io::Write;

    let (base_dir, segments, display_label) =
        resolve_media_target_dir(root, document_dir, destination)?;
    let media_dir = ensure_media_folder(base_dir, &segments, &display_label)?;
    let (stem, ext) = build_sanitized_filename(preferred_name, format);

    for suffix in 0..MAX_COLLISION_ATTEMPTS {
        let candidate_name = if suffix == 0 {
            format!("{stem}.{ext}")
        } else {
            format!("{stem}-{suffix}.{ext}")
        };
        let candidate_path = media_dir.join(&candidate_name);
        match std::fs::OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(&candidate_path)
        {
            Ok(mut dest) => {
                if let Err(err) = std::io::copy(reader, &mut dest).and_then(|_| dest.flush()) {
                    drop(dest);
                    let _ = std::fs::remove_file(&candidate_path);
                    return Err(format!("Could not save media file: {err}"));
                }
                return Ok(candidate_path);
            }
            Err(err) if err.kind() == std::io::ErrorKind::AlreadyExists => continue,
            Err(err) => return Err(format!("Could not create media file: {err}")),
        }
    }

    Err(format!(
        "Could not choose a unique filename in {display_label}."
    ))
}

fn compute_relative_markdown_path(
    target: &std::path::Path,
    base_dir: Option<&std::path::Path>,
) -> String {
    if let Some(base) = base_dir {
        let canon_target = std::fs::canonicalize(target).unwrap_or_else(|_| target.to_path_buf());
        let canon_base = std::fs::canonicalize(base).unwrap_or_else(|_| base.to_path_buf());
        if let Some(rel) = relative_posix_path(&canon_base, &canon_target) {
            return rel;
        }
    }
    target
        .to_string_lossy()
        .replace(std::path::MAIN_SEPARATOR, "/")
}

fn resolve_directory_path(raw: &str) -> Result<Option<std::path::PathBuf>, String> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return Ok(None);
    }
    if trimmed.len() >= 5 && trimmed[..5].eq_ignore_ascii_case("file:") {
        return crate::workspace::parse_file_url(trimmed)
            .map(Some)
            .ok_or_else(|| "Choose a local file or folder.".to_string());
    }
    Ok(Some(std::path::PathBuf::from(trimmed)))
}

fn resolve_file_path(raw: &str) -> Result<std::path::PathBuf, String> {
    let trimmed = raw.trim();
    if trimmed.len() >= 5 && trimmed[..5].eq_ignore_ascii_case("file:") {
        return crate::workspace::parse_file_url(trimmed)
            .ok_or_else(|| "Choose a local file or folder.".to_string());
    }
    Ok(std::path::PathBuf::from(trimmed))
}

fn read_prefix<R: std::io::Read>(reader: &mut R, buf: &mut [u8]) -> std::io::Result<usize> {
    let mut total = 0;
    while total < buf.len() {
        let n = reader.read(&mut buf[total..])?;
        if n == 0 {
            break;
        }
        total += n;
    }
    Ok(total)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn sniffs_all_supported_image_and_video_formats() {
        assert_eq!(
            detect_format_from_bytes(b"\x89PNG\r\n\x1a\nxxxx", None, None),
            Some(MediaFormat::Png)
        );
        assert_eq!(
            detect_format_from_bytes(&[0xFF, 0xD8, 0xFF, 0xE0, 0x00], None, None),
            Some(MediaFormat::Jpeg)
        );
        assert_eq!(
            detect_format_from_bytes(b"RIFF\x24\x00\x00\x00WEBPVP8 ", None, None),
            Some(MediaFormat::Webp)
        );
        assert_eq!(
            detect_format_from_bytes(b"GIF89a\x01\x00\x01\x00", None, None),
            Some(MediaFormat::Gif)
        );
        assert_eq!(
            detect_format_from_bytes(
                b"<?xml version=\"1.0\"?>\n<!-- comment --><svg xmlns=\"http://www.w3.org/2000/svg\"></svg>",
                None,
                None
            ),
            Some(MediaFormat::Svg)
        );
        assert_eq!(
            detect_format_from_bytes(b"\x00\x00\x00\x1cftypavif\x00\x00\x00\x00mif1avif", None, None),
            Some(MediaFormat::Avif)
        );
        assert_eq!(
            detect_format_from_bytes(b"\x00\x00\x00\x18ftypmp42\x00\x00\x00\x00isommp42", None, None),
            Some(MediaFormat::Mp4)
        );
        assert_eq!(
            detect_format_from_bytes(b"\x00\x00\x00\x14ftypqt  \x00\x00\x00\x00qt  ", None, None),
            Some(MediaFormat::Mov)
        );
        assert_eq!(
            detect_format_from_bytes(b"\x1a\x45\xdf\xa3\x9f\x42\x86\x81\x01\x42\x82\x84webm", None, None),
            Some(MediaFormat::Webm)
        );
    }

    #[test]
    fn rejects_html_error_pages_disguised_as_media() {
        let html = b"<!DOCTYPE html><html><body>403 Forbidden</body></html>";
        let err = validate_media_bytes(html, Some("image/png"), Some("photo.png")).unwrap_err();
        assert!(err.contains("webpage"));
    }

    #[test]
    fn extracts_img_and_video_from_html_including_entities_and_srcset() {
        let html = r#"SourceURL:https://blog.example.com/posts/1
<!--StartFragment-->
<a href="https://blog.example.com/full">
  <img src="https://cdn.example.com/pic.webp?w=800&amp;q=90" alt="Mountain &amp; Lake" />
</a>
<img src="data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7"
     srcset="/media/small.jpg 400w, //img.example.com/large.avif 1200w" alt="Hero" />
<video title="Demo clip">
  <source src="/clips/demo.webm" type="video/webm">
  <source src="/clips/demo.mp4" type="video/mp4">
</video>
<!--EndFragment-->"#;

        let candidates = extract_drop_candidates(
            html,
            &["https://blog.example.com/full".into()],
            "",
            false,
            "",
        );
        assert_eq!(candidates.len(), 3);

        assert_eq!(candidates[0].kind, DropCandidateKind::Remote);
        assert_eq!(candidates[0].url, "https://cdn.example.com/pic.webp?w=800&q=90");
        assert_eq!(candidates[0].alt, "Mountain & Lake");
        assert!(!candidates[0].is_video);
        assert_eq!(candidates[0].referer, "https://blog.example.com/posts/1");

        assert_eq!(candidates[1].url, "https://img.example.com/large.avif");
        assert_eq!(candidates[1].alt, "Hero");
        assert!(!candidates[1].is_video);

        assert_eq!(candidates[2].url, "https://blog.example.com/clips/demo.webm");
        assert_eq!(candidates[2].alt, "Demo clip");
        assert!(candidates[2].is_video);
    }

    #[test]
    fn extracts_uri_list_media_and_ignores_plain_webpages() {
        let page_only = extract_drop_candidates(
            "",
            &["https://example.com/article".into()],
            "https://example.com/article",
            false,
            "",
        );
        assert!(page_only.is_empty());

        let cdn_image = extract_drop_candidates(
            "",
            &["https://pbs.twimg.com/media/abc123?format=jpg&name=large".into()],
            "",
            false,
            "",
        );
        assert_eq!(cdn_image.len(), 1);
        assert_eq!(cdn_image[0].kind, DropCandidateKind::Remote);
        assert!(!cdn_image[0].is_video);

        // Safari drag with extensionless URL + direct image payload.
        let safari_drag = extract_drop_candidates(
            "",
            &["https://lh3.googleusercontent.com/a/ACg8oc".into()],
            "",
            true,
            "image/png",
        );
        assert_eq!(safari_drag.len(), 1);
        assert_eq!(safari_drag[0].kind, DropCandidateKind::Remote);
    }

    #[test]
    fn decodes_base64_and_svg_data_uris() {
        let png_uri = "data:image/png;base64,iVBORw0KGgo=";
        let decoded = decode_data_uri(png_uri).unwrap();
        assert_eq!(decoded.mime_type, "image/png");
        assert_eq!(&decoded.bytes[..4], b"\x89PNG");

        let svg_uri = "data:image/svg+xml,%3Csvg%20xmlns%3D%22http%3A%2F%2Fwww.w3.org%2F2000%2Fsvg%22%3E%3C%2Fsvg%3E";
        let decoded_svg = decode_data_uri(svg_uri).unwrap();
        assert_eq!(decoded_svg.mime_type, "image/svg+xml");
        assert_eq!(
            validate_media_bytes(&decoded_svg.bytes, Some(&decoded_svg.mime_type), None).unwrap(),
            MediaFormat::Svg
        );
    }

    #[test]
    fn sanitizes_filenames_and_reconciles_extensions() {
        assert_eq!(
            build_sanitized_filename(Some("sunset: photo*?.jpeg"), MediaFormat::Jpeg),
            ("sunset- photo".into(), "jpeg".into())
        );
        // Server returned WebP for a `.jpg` URL -> update extension to `.webp`.
        assert_eq!(
            build_sanitized_filename(Some("banner.jpg"), MediaFormat::Webp),
            ("banner".into(), "webp".into())
        );
        // Endpoint filename `.php` -> replace extension with actual format.
        assert_eq!(
            build_sanitized_filename(Some("download.php"), MediaFormat::Png),
            ("download".into(), "png".into())
        );
        // Path traversal / invalid chars / Windows reserved names.
        assert_eq!(
            build_sanitized_filename(Some("../../CON.png"), MediaFormat::Png),
            ("image-CON".into(), "png".into())
        );
        assert_eq!(
            build_sanitized_filename(Some("..."), MediaFormat::Mp4),
            ("video".into(), "mp4".into())
        );
    }

    #[test]
    fn extracts_content_disposition_filenames() {
        assert_eq!(
            extract_filename_from_content_disposition(
                r#"attachment; filename="fallback.png"; filename*=UTF-8''caf%C3%A9%20shot.png"#
            ),
            Some("café shot.png".into())
        );
        assert_eq!(
            extract_filename_from_content_disposition(r#"inline; filename="hero-1.webp""#),
            Some("hero-1.webp".into())
        );
    }

    #[test]
    fn formats_clean_markdown_embeds() {
        assert_eq!(
            format_markdown_media_embed("Media/photo.png", "A sunset"),
            "![A sunset](Media/photo.png)"
        );
    }

    #[test]
    fn recognizes_x_and_twitter_video_and_photo_links() {
        let x_vid = "https://x.com/user/status/1876543210987654321/video/1";
        assert!(url_looks_like_media(x_vid));
        assert!(url_is_likely_video(x_vid));
        let cands = extract_drop_candidates("", &[], x_vid, false, "");
        assert_eq!(cands.len(), 1);
        assert_eq!(cands[0].kind, DropCandidateKind::Remote);
        assert!(cands[0].is_video);
        assert_eq!(cands[0].label, "x-1876543210987654321.mp4");

        let x_photo = "https://twitter.com/user/status/1876543210987654321/photo/2";
        assert!(url_looks_like_media(x_photo));
        assert!(!url_is_likely_video(x_photo));
        assert_eq!(
            parse_x_media_link(x_photo),
            Some(("1876543210987654321".into(), false, 2))
        );
    }

    #[test]
    fn builds_x_syndication_token_like_widgets_js() {
        // Accepted by cdn.syndication.twimg.com for this post.
        assert_eq!(x_syndication_token("2133150408675598827"), "565hml8u9o73w");
        assert_eq!(x_syndication_token("not-a-number"), "4");
        assert!(x_syndication_api_url("2133150408675598827")
            .ends_with("tweet-result?id=2133150408675598827&lang=en&token=565hml8u9o73w"));
    }

    #[test]
    fn picks_highest_bitrate_x_video_and_full_photo() {
        let json = br#"{
            "mediaDetails": [
                {"type": "photo", "media_url_https": "https://pbs.twimg.com/media/a.jpg"},
                {"type": "video", "video_info": {"variants": [
                    {"content_type": "application/x-mpegURL", "url": "https://video.twimg.com/pl/x.m3u8"},
                    {"content_type": "video/mp4", "bitrate": 256000, "url": "https://video.twimg.com/vid/low.mp4"},
                    {"content_type": "video/mp4", "bitrate": 2176000, "url": "https://video.twimg.com/vid/high.mp4"},
                    {"content_type": "video/mp4", "bitrate": 832000, "url": "https://video.twimg.com/vid/mid.mp4"}
                ]}}
            ]
        }"#;
        assert_eq!(
            pick_x_media_url(json, true, 2).unwrap(),
            "https://video.twimg.com/vid/high.mp4"
        );
        assert_eq!(
            pick_x_media_url(json, false, 1).unwrap(),
            "https://pbs.twimg.com/media/a.jpg"
        );
        // An index past the end falls back to the last item.
        assert_eq!(
            pick_x_media_url(json, true, 9).unwrap(),
            "https://video.twimg.com/vid/high.mp4"
        );
        assert!(pick_x_media_url(br#"{"mediaDetails": []}"#, true, 1).is_err());
        assert!(pick_x_media_url(b"<html>", true, 1).is_err());
    }

    #[test]
    fn resolves_x_links_through_the_fetcher_and_passes_other_links_through() {
        use crate::platform::{HttpFetcher, HttpResponse};
        use std::sync::Mutex;

        struct Fake(Mutex<Vec<String>>);
        impl HttpFetcher for Fake {
            fn get(&self, url: &str, _max_bytes: usize) -> Result<HttpResponse, String> {
                self.0.lock().unwrap().push(url.to_string());
                Ok(HttpResponse {
                    status: 200,
                    content_type: Some("application/json".into()),
                    final_url: None,
                    body: br#"{"mediaDetails":[{"video_info":{"variants":[
                        {"content_type":"video/mp4","bitrate":1,"url":"https://video.twimg.com/v.mp4"}
                    ]}}]}"#
                        .to_vec(),
                })
            }
        }

        let fetcher = Fake(Mutex::new(Vec::new()));
        assert_eq!(
            resolve_media_download_url(
                &fetcher,
                "https://x.com/pavel_macek/status/2133150408675598827/video/1"
            )
            .unwrap(),
            "https://video.twimg.com/v.mp4"
        );
        assert_eq!(
            fetcher.0.lock().unwrap().as_slice(),
            [x_syndication_api_url("2133150408675598827")]
        );
        assert_eq!(
            resolve_media_download_url(&fetcher, " https://example.com/clip.mp4 ").unwrap(),
            "https://example.com/clip.mp4"
        );
        assert!(resolve_media_download_url(&fetcher, "ftp://example.com/a.png").is_err());
        assert_eq!(fetcher.0.lock().unwrap().len(), 1);
    }

    #[test]
    fn recognizes_instagram_post_reel_and_tv_links() {
        let reel = "https://www.instagram.com/reel/DaKhfduO-z0/?hvrq=cjYwazV0OGgza3k1";
        assert!(url_looks_like_media(reel));
        assert!(url_is_likely_video(reel));
        assert_eq!(
            parse_instagram_media_link(reel),
            Some(InstagramMediaLink {
                shortcode: "DaKhfduO-z0".into(),
                is_video: true,
                one_based_index: 1,
            })
        );
        let cands = extract_drop_candidates("", &[], reel, false, "");
        assert_eq!(cands.len(), 1);
        assert!(cands[0].is_video);
        assert_eq!(cands[0].label, "instagram-DaKhfduO-z0.mp4");
        assert_eq!(
            media_link_source_label(reel),
            "instagram.com/reel/DaKhfduO-z0"
        );

        let post =
            parse_instagram_media_link("https://instagram.com/p/Cx_1-a/?img_index=3").unwrap();
        assert_eq!(
            (post.shortcode.as_str(), post.is_video, post.one_based_index),
            ("Cx_1-a", false, 3)
        );
        assert!(
            parse_instagram_media_link("https://www.instagram.com/someuser/reel/ABC123/").is_some()
        );
        assert!(
            parse_instagram_media_link("https://m.instagram.com/tv/ABC123")
                .unwrap()
                .is_video
        );

        assert!(parse_instagram_media_link("https://www.instagram.com/someuser/").is_none());
        assert!(parse_instagram_media_link("https://www.instagram.com/explore/tags/p/").is_none());
        assert!(parse_instagram_media_link("https://example.com/reel/ABC123/").is_none());
        assert!(!url_looks_like_media("https://www.instagram.com/someuser/"));
    }

    fn instagram_embed_page(shortcode_media: &str) -> Vec<u8> {
        let context = format!(
            r#"{{"context":{{"type":"GraphVideo"}},"gql_data":{{"shortcode_media":{shortcode_media}}}}}"#
        );
        let encoded = serde_json::to_string(&context).unwrap();
        format!(
            r#"<script>s.handle({{"isSidecar":false,"contextJSON":{encoded},"x":1}});</script>"#
        )
        .into_bytes()
    }

    #[test]
    fn picks_instagram_video_photo_and_carousel_item() {
        let video = instagram_embed_page(
            r#"{"__typename":"GraphVideo","is_video":true,
                "display_url":"https://scontent.cdninstagram.com/poster.jpg",
                "video_url":"https://scontent.cdninstagram.com/o1/v/clip.mp4?_nc_cat=1&oe=6B"}"#,
        );
        assert_eq!(
            pick_instagram_media_url(&video, 1, false).unwrap(),
            (
                "https://scontent.cdninstagram.com/o1/v/clip.mp4?_nc_cat=1&oe=6B".into(),
                true
            )
        );

        let photo = instagram_embed_page(
            r#"{"is_video":false,"display_url":"https://scontent.cdninstagram.com/full.jpg"}"#,
        );
        assert_eq!(
            pick_instagram_media_url(&photo, 1, false).unwrap(),
            ("https://scontent.cdninstagram.com/full.jpg".into(), false)
        );

        let carousel = instagram_embed_page(
            r#"{"is_video":false,"display_url":"https://cdn.example/cover.jpg",
                "edge_sidecar_to_children":{"edges":[
                    {"node":{"is_video":false,"display_url":"https://cdn.example/1.jpg"}},
                    {"node":{"is_video":true,"display_url":"https://cdn.example/2.jpg","video_url":"https://cdn.example/2.mp4"}}
                ]}}"#,
        );
        assert_eq!(
            pick_instagram_media_url(&carousel, 1, false).unwrap().0,
            "https://cdn.example/1.jpg"
        );
        assert_eq!(
            pick_instagram_media_url(&carousel, 2, false).unwrap().0,
            "https://cdn.example/2.mp4"
        );
        assert_eq!(
            pick_instagram_media_url(&carousel, 9, false).unwrap().0,
            "https://cdn.example/2.mp4"
        );

        // A login wall or an embed without media data.
        assert!(pick_instagram_media_url(b"<html>Log in</html>", 1, false).is_err());
        assert!(pick_instagram_media_url(br#"{"contextJSON":null}"#, 1, false).is_err());
        assert!(pick_instagram_media_url(&instagram_embed_page("null"), 1, false).is_err());

        // A photo post whose embed has no `contextJSON` data, only the rendered `<img>`.
        let photo_only = br#"<div class="EmbeddedMedia"><img class="EmbeddedMediaImage" alt="Instagram post"
            src="https://cdn.example/p.jpg?stp=dst-jpegr_e35_p640x640&amp;_nc_cat=1"
            srcset="https://cdn.example/p.jpg?stp=dst-jpegr_e35_tt6&amp;_nc_cat=1 3072w,https://cdn.example/p.jpg?stp=dst-jpegr_e35_p1080x1080&amp;_nc_cat=1 1080w"
            /></div><script>{"isSidecar":false,"contextJSON":null}</script>"#;
        assert_eq!(
            pick_instagram_media_url(photo_only, 1, false).unwrap(),
            ("https://cdn.example/p.jpg?stp=dst-jpegr_e35_tt6&_nc_cat=1".into(), false)
        );
        // For a reel that `<img>` is only the poster frame.
        assert!(pick_instagram_media_url(photo_only, 1, true).is_err());
    }

    #[test]
    fn resolves_instagram_links_through_the_embed_page() {
        use crate::platform::{HttpFetcher, HttpResponse};
        use std::sync::Mutex;

        struct Fake(Mutex<Vec<String>>, Vec<u8>);
        impl HttpFetcher for Fake {
            fn get(&self, url: &str, _max_bytes: usize) -> Result<HttpResponse, String> {
                self.0.lock().unwrap().push(url.to_string());
                Ok(HttpResponse {
                    status: 200,
                    content_type: Some("text/html".into()),
                    final_url: None,
                    body: self.1.clone(),
                })
            }
        }

        let fetcher = Fake(
            Mutex::new(Vec::new()),
            instagram_embed_page(r#"{"is_video":true,"video_url":"https://cdn.example/v.mp4"}"#),
        );
        assert_eq!(
            resolve_media_download_url(
                &fetcher,
                "https://www.instagram.com/reel/DaKhfduO-z0/?hvrq=x"
            )
            .unwrap(),
            "https://cdn.example/v.mp4"
        );
        assert_eq!(
            fetcher.0.lock().unwrap().as_slice(),
            ["https://www.instagram.com/p/DaKhfduO-z0/embed/captioned/"]
        );
    }

    #[test]
    fn finds_media_links_only_in_link_only_pasted_text() {
        let links = pasted_text_media_links(
            "https://x.com/pavel_macek/status/2133150408675598827/video/1\n",
        );
        assert_eq!(links.len(), 1);
        assert!(links[0].is_video);
        assert_eq!(media_link_source_label(&links[0].url), "x.com/pavel_macek");

        let two = pasted_text_media_links(
            "https://example.com/a.png\n\nhttps://cdn.example.com/b.mp4?x=1",
        );
        assert_eq!(two.len(), 2);
        assert!(!two[0].is_video && two[1].is_video);

        assert!(pasted_text_media_links("look at https://example.com/a.png").is_empty());
        assert!(pasted_text_media_links("https://example.com/a.png\nhello").is_empty());
        assert!(pasted_text_media_links("https://example.com/page").is_empty());
        assert!(pasted_text_media_links("data:image/png;base64,iVBORw0KGgo=").is_empty());
        assert_eq!(
            media_link_source_label("https://www.example.com/img/a.png?w=2#top"),
            "example.com/img/a.png"
        );
    }

    #[test]
    fn formats_markdown_embeds_with_escaping() {
        assert_eq!(
            format_markdown_media_embed("../Media/my photo (1).png", "Bracket [alt]"),
            "![Bracket \\[alt\\]](<../Media/my%20photo%20(1).png>)"
        );
        // Verify round-trip through document_spans!
        let embed = format_markdown_media_embed("Media/my photo #1 & 2.png", "Caption");
        let spans = crate::document_spans(&embed);
        assert_eq!(spans.media.len(), 1);
        assert_eq!(spans.media[0].alt, "Caption");
    }

    fn temp_media_workspace(tag: &str) -> std::path::PathBuf {
        let dir = std::env::temp_dir().join(format!(
            "notes_core_web_media_{tag}_{}",
            uuid::Uuid::new_v4().simple()
        ));
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }

    #[test]
    fn saves_to_media_folder_and_appends_unique_suffix_on_collision() {
        let root = temp_media_workspace("collision");
        let sub_note_dir = root.join("Projects").join("Notes");
        std::fs::create_dir_all(&sub_note_dir).unwrap();

        let png_bytes = b"\x89PNG\r\n\x1a\nfake-png-payload";
        let tmp1 = root.join("dl1.tmp");
        let tmp2 = root.join("dl2.tmp");
        let tmp3 = root.join("dl3.tmp");
        std::fs::write(&tmp1, png_bytes).unwrap();
        std::fs::write(&tmp2, png_bytes).unwrap();
        std::fs::write(&tmp3, png_bytes).unwrap();

        let r1 = finalize_downloaded_file(
            &tmp1,
            root.to_str().unwrap(),
            "https://example.com/assets/hero.png",
            "",
            "image/png",
            "Hero shot",
            root.to_str().unwrap(),
            root.to_str().unwrap(),
            &MediaDestination::default(),
        )
        .unwrap();
        assert_eq!(r1.file_name, "hero.png");
        assert_eq!(r1.markdown_embed, "![Hero shot](Media/hero.png)");
        assert!(root.join("Media/hero.png").is_file());

        let r2 = finalize_downloaded_file(
            &tmp2,
            root.to_str().unwrap(),
            "https://example.com/assets/hero.png",
            "",
            "image/png",
            "",
            sub_note_dir.to_str().unwrap(),
            root.to_str().unwrap(),
            &MediaDestination::default(),
        )
        .unwrap();
        assert_eq!(r2.file_name, "hero-1.png");
        assert_eq!(r2.markdown_embed, "![](../../Media/hero-1.png)");

        let r3 = finalize_downloaded_file(
            &tmp3,
            root.to_str().unwrap(),
            "https://example.com/assets/hero.png",
            "",
            "image/png",
            "Third",
            "",
            root.to_str().unwrap(),
            &MediaDestination::default(),
        )
        .unwrap();
        assert_eq!(r3.file_name, "hero-2.png");
        assert_eq!(r3.markdown_embed, "![Third](Media/hero-2.png)");

        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn saves_data_uri_svg_and_rejects_html_payload() {
        let root = temp_media_workspace("data_uri");
        let svg_uri = "data:image/svg+xml,%3Csvg%20xmlns%3D%22http%3A%2F%2Fwww.w3.org%2F2000%2Fsvg%22%3E%3C%2Fsvg%3E";
        let saved = save_data_uri(
            svg_uri,
            root.to_str().unwrap(),
            "Vector icon",
            root.to_str().unwrap(),
            root.to_str().unwrap(),
            &MediaDestination::default(),
        )
        .unwrap();
        assert_eq!(saved.file_name, "image.svg");
        assert_eq!(saved.markdown_embed, "![Vector icon](Media/image.svg)");
        assert!(!saved.is_video);

        let html_tmp = root.join("blocked.tmp");
        std::fs::write(&html_tmp, b"<!DOCTYPE html><html><body>Forbidden</body></html>").unwrap();
        let err = finalize_downloaded_file(
            &html_tmp,
            root.to_str().unwrap(),
            "https://example.com/pic.png",
            "",
            "text/html",
            "",
            root.to_str().unwrap(),
            root.to_str().unwrap(),
            &MediaDestination::default(),
        )
        .err()
        .unwrap();
        assert!(err.contains("webpage"));

        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn respects_configured_media_folder_modes_and_validates_subfolders() {
        let root = temp_media_workspace("modes");
        let note_dir = root.join("Projects").join("Specs");
        std::fs::create_dir_all(&note_dir).unwrap();
        let png_bytes = b"\x89PNG\r\n\x1a\nfake-png-payload";

        let write_tmp = |name: &str| {
            let path = root.join(name);
            std::fs::write(&path, png_bytes).unwrap();
            path
        };

        let nested = finalize_downloaded_file(
            &write_tmp("t1.tmp"),
            root.to_str().unwrap(),
            "https://example.com/diagram.png",
            "",
            "image/png",
            "Diagram",
            note_dir.to_str().unwrap(),
            root.to_str().unwrap(),
            &MediaDestination {
                mode: MediaFolderMode::SpaceSubfolder,
                subfolder: "/Assets/Images/".to_string(),
            },
        )
        .unwrap();
        assert!(root.join("Assets/Images/diagram.png").is_file());
        assert_eq!(
            nested.markdown_embed,
            "![Diagram](../../Assets/Images/diagram.png)"
        );

        let local_sub = finalize_downloaded_file(
            &write_tmp("t2.tmp"),
            root.to_str().unwrap(),
            "https://example.com/sketch.png",
            "",
            "image/png",
            "Sketch",
            note_dir.to_str().unwrap(),
            root.to_str().unwrap(),
            &MediaDestination {
                mode: MediaFolderMode::CurrentFileSubfolder,
                subfolder: "attachments".to_string(),
            },
        )
        .unwrap();
        assert!(note_dir.join("attachments/sketch.png").is_file());
        assert_eq!(local_sub.markdown_embed, "![Sketch](attachments/sketch.png)");

        assert_eq!(parse_media_subfolder("").unwrap(), vec!["Media"]);
        assert!(parse_media_subfolder("../escape").is_err());
        assert!(parse_media_subfolder(".happynotes/media").is_err());
        assert!(parse_media_subfolder("bad:name").is_err());

        let _ = std::fs::remove_dir_all(&root);
    }
}
