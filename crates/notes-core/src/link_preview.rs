//! Link preview URL validation, HTML `<head>` OpenGraph / Twitter metadata
//! extraction, symlink-safe `.happynotes/link-previews/` cache management, and
//! [`HttpFetcher`]-backed preview fetching.

use std::{
    collections::HashMap,
    fs,
    path::{Path, PathBuf},
    sync::OnceLock,
};

use regex::Regex;
use serde_json::{json, Value};

use crate::{
    platform::HttpFetcher,
    storage::{sha256_hex, write_file_atomically},
};

pub const HTML_FETCH_LIMIT: usize = 1024 * 1024;
pub const IMAGE_FETCH_LIMIT: usize = 5 * 1024 * 1024;
pub const LINK_PREVIEW_SUBDIR: &str = ".happynotes/link-previews";

/// Parsed metadata extracted from an HTML page's `<head>`.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct PagePreview {
    pub title: String,
    pub website: String,
    pub image_url: Option<String>,
}

/// Cached link preview entry on disk.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct CachedLinkPreview {
    pub title: String,
    pub website: String,
    pub image_path: Option<PathBuf>,
    pub has_details: bool,
    pub no_image_recorded: bool,
}

impl CachedLinkPreview {
    pub fn exists(&self) -> bool {
        self.has_details || self.image_path.is_some()
    }

    pub fn is_complete(&self) -> bool {
        self.has_details && (self.image_path.is_some() || self.no_image_recorded)
    }
}

/// Validates that `url` is a fetchable `http://` or `https://` URL with a non-empty host
/// and no embedded userinfo credentials.
pub fn is_preview_url(raw: &str) -> bool {
    parse_http_url_parts(raw).is_some()
}

/// Validates that a redirect from `from_url` to `to_url` is a fetchable HTTP(S) URL
/// and does not downgrade from `https://` to `http://`.
pub fn is_allowed_preview_redirect(from_url: &str, to_url: &str) -> bool {
    let Some(to_parts) = parse_http_url_parts(to_url) else {
        return false;
    };
    let from_is_https = parse_http_url_parts(from_url).is_some_and(|p| p.scheme == "https");
    !from_is_https || to_parts.scheme == "https"
}

/// Computes the deterministic SHA-256 cache key for a page URL (stripping `#fragment`).
pub fn preview_cache_key(page_url: &str) -> String {
    let without_fragment = strip_fragment(page_url);
    sha256_hex(without_fragment.as_bytes())
}

/// Returns the vault cache directory `<workspace>/.happynotes/link-previews`.
pub fn vault_preview_dir(workspace_root: &Path) -> PathBuf {
    workspace_root.join(".happynotes").join("link-previews")
}

/// Extracts OpenGraph, Twitter Card, and `<title>` metadata from an HTML document's `<head>`.
pub fn extract_page_preview(html: &[u8], page_url: &str) -> PagePreview {
    let source = String::from_utf8_lossy(html);
    let page_parts = parse_http_url_parts(page_url);
    let page_host = page_parts.as_ref().map(|p| p.host.as_str()).unwrap_or("");
    let page_is_https = page_parts
        .as_ref()
        .is_some_and(|p| p.scheme == "https");

    let mut metadata: HashMap<String, String> = HashMap::new();
    let mut html_title = String::new();
    let mut base_url = page_url.to_string();
    let mut has_base = false;

    for caps in head_tag_regex().captures_iter(&source) {
        if html_title.is_empty() {
            if let Some(title_match) = caps.name("title") {
                html_title = collapse_whitespace(&decode_html_entities(title_match.as_str()));
                continue;
            }
        }
        let Some(tag_match) = caps.name("tag") else {
            continue;
        };
        let full = caps.get(0).map_or("", |m| m.as_str());
        let name = tag_match.as_str().to_ascii_lowercase();
        if name == "body" || (name == "head" && full.starts_with("</")) {
            break;
        }
        if name != "meta" && (name != "base" || has_base) {
            continue;
        }

        let attrs_text = caps.name("attrs").map_or("", |m| m.as_str());
        let mut key = String::new();
        let mut content = String::new();
        for attr in attr_regex().captures_iter(attrs_text) {
            let attr_name = attr.get(1).map_or("", |m| m.as_str()).to_ascii_lowercase();
            let value = attr
                .get(2)
                .or_else(|| attr.get(3))
                .or_else(|| attr.get(4))
                .map_or("", |m| m.as_str());
            if value.is_empty() {
                continue;
            }
            if attr_name == "property" || (attr_name == "name" && key.is_empty()) {
                key = value.trim().to_ascii_lowercase();
            } else if (name == "meta" && attr_name == "content")
                || (name == "base" && attr_name == "href")
            {
                content = value.trim().to_string();
            }
        }

        if content.is_empty() {
            continue;
        }
        let value = decode_html_entities(&content).trim().to_string();
        if value.is_empty() {
            continue;
        }
        if name == "base" {
            if let Some(resolved) = resolve_url_against(&base_url, &value) {
                if is_preview_url(&resolved) {
                    base_url = resolved;
                    has_base = true;
                }
            }
        } else if !key.is_empty() && !metadata.contains_key(&key) {
            metadata.insert(key, value);
        }
    }

    let title = metadata
        .get("og:title")
        .or_else(|| metadata.get("twitter:title"))
        .cloned()
        .unwrap_or(html_title);
    let title = collapse_whitespace(&title);

    let website = metadata
        .get("og:site_name")
        .or_else(|| metadata.get("application-name"))
        .cloned()
        .unwrap_or_else(|| page_host.to_string());
    let website = collapse_whitespace(&website);

    let mut image_url = None;
    for key in [
        "og:image:secure_url",
        "og:image",
        "twitter:image",
        "twitter:image:src",
    ] {
        if let Some(raw_img) = metadata.get(key) {
            if let Some(resolved) = resolve_url_against(&base_url, raw_img) {
                if let Some(parts) = parse_http_url_parts(&resolved) {
                    if !page_is_https || parts.scheme == "https" {
                        image_url = Some(resolved);
                        break;
                    }
                }
            }
        }
    }

    PagePreview {
        title,
        website,
        image_url,
    }
}

/// Reads a cached link preview entry from `cache_dir` without following symlinks.
pub fn read_cached_preview(cache_dir: &Path, key: &str) -> CachedLinkPreview {
    let mut entry = CachedLinkPreview::default();
    let json_path = cache_dir.join(format!("{key}.json"));
    let mut declared_image: Option<String> = None;

    if is_plain_file(&json_path) {
        if let Ok(raw) = fs::read_to_string(&json_path) {
            if let Ok(Value::Object(obj)) = serde_json::from_str::<Value>(&raw) {
                if let Some(title) = obj.get("title").and_then(Value::as_str) {
                    entry.title = title.to_string();
                    entry.has_details = true;
                }
                if let Some(website) = obj.get("website").and_then(Value::as_str) {
                    entry.website = website.to_string();
                }
                if let Some(img) = obj.get("image").and_then(Value::as_str) {
                    if img.is_empty() {
                        entry.no_image_recorded = true;
                    } else {
                        declared_image = Some(img.to_string());
                    }
                }
            }
        }
    }

    let expected_jpg = format!("{key}.jpg");
    let expected_png = format!("{key}.png");
    let candidates: Vec<String> = match declared_image {
        Some(name) => vec![name],
        None => vec![expected_jpg.clone(), expected_png.clone()],
    };
    for name in candidates {
        if name == expected_jpg || name == expected_png {
            let candidate_path = cache_dir.join(&name);
            if is_plain_file(&candidate_path) {
                entry.image_path = Some(candidate_path);
                break;
            }
        }
    }
    entry
}

/// Writes link preview metadata atomically into `<workspace>/.happynotes/link-previews/<key>.json`
/// without following symlinks out of the workspace.
pub fn write_cached_preview_metadata(
    workspace_root: &Path,
    key: &str,
    title: &str,
    website: &str,
    image_file_name: Option<&str>,
) -> Result<PathBuf, String> {
    let cache_dir = ensure_vault_preview_dir(workspace_root)?;
    write_cached_preview_metadata_into(&cache_dir, key, title, website, image_file_name)
}

/// Writes link preview metadata atomically into `cache_dir/<key>.json`.
/// When `is_vault_dir` is true, creates `<parent>` and `cache_dir` without following symlinks.
pub fn write_cached_preview_metadata_in_dir(
    cache_dir: &Path,
    is_vault_dir: bool,
    key: &str,
    title: &str,
    website: &str,
    image_file_name: Option<&str>,
) -> Result<PathBuf, String> {
    ensure_preview_cache_dir(cache_dir, is_vault_dir)?;
    write_cached_preview_metadata_into(cache_dir, key, title, website, image_file_name)
}

/// Writes an encoded thumbnail image (`ext` must be `"jpg"` or `"png"`) into `cache_dir/<key>.<ext>`
/// without overwriting symlinks, removing any stale sibling `.png`/`.jpg` for the same key.
pub fn write_cached_preview_image_in_dir(
    cache_dir: &Path,
    is_vault_dir: bool,
    key: &str,
    ext: &str,
    bytes: &[u8],
) -> Result<String, String> {
    if ext != "jpg" && ext != "png" {
        return Err("Unsupported preview image extension.".into());
    }
    ensure_preview_cache_dir(cache_dir, is_vault_dir)?;
    let name = format!("{key}.{ext}");
    let path = cache_dir.join(&name);
    if fs::symlink_metadata(&path).is_ok_and(|m| m.file_type().is_symlink()) {
        return Err("Refusing to overwrite symlinked link-preview image.".into());
    }
    write_file_atomically(&path, bytes)?;
    let other_ext = if ext == "jpg" { "png" } else { "jpg" };
    let other_path = cache_dir.join(format!("{key}.{other_ext}"));
    if is_plain_file(&other_path) {
        let _ = fs::remove_file(&other_path);
    }
    Ok(name)
}

fn write_cached_preview_metadata_into(
    cache_dir: &Path,
    key: &str,
    title: &str,
    website: &str,
    image_file_name: Option<&str>,
) -> Result<PathBuf, String> {
    let mut obj = serde_json::Map::new();
    obj.insert("title".into(), json!(truncate_chars(title, 512)));
    obj.insert("website".into(), json!(truncate_chars(website, 256)));
    if let Some(img) = image_file_name {
        obj.insert("image".into(), json!(img));
    }
    let json_path = cache_dir.join(format!("{key}.json"));
    if fs::symlink_metadata(&json_path).is_ok_and(|m| m.file_type().is_symlink()) {
        return Err("Refusing to overwrite symlinked link-preview metadata.".into());
    }
    let bytes = serde_json::to_vec(&Value::Object(obj)).map_err(|err| err.to_string())?;
    write_file_atomically(&json_path, &bytes)?;
    Ok(json_path)
}

/// Fetches a page via `fetcher`, extracts OpenGraph/Twitter metadata, and persists it into
/// the workspace's `.happynotes/link-previews/` cache.
pub fn fetch_and_cache_preview(
    fetcher: &dyn HttpFetcher,
    workspace_root: &Path,
    page_url: &str,
) -> Result<CachedLinkPreview, String> {
    if !is_preview_url(page_url) {
        return Err("URL is not a supported HTTP(S) preview URL.".into());
    }
    let key = preview_cache_key(page_url);
    let cache_dir = vault_preview_dir(workspace_root);
    let existing = read_cached_preview(&cache_dir, &key);
    if existing.is_complete() {
        return Ok(existing);
    }

    let response = fetcher.get(strip_fragment(page_url), HTML_FETCH_LIMIT)?;
    if !(200..300).contains(&response.status) {
        return Err(format!("HTTP error {}", response.status));
    }
    let final_url = response.final_url.as_deref().unwrap_or(page_url);
    let preview = extract_page_preview(&response.body, final_url);

    let saved_image_name = if let Some(ref img_url) = preview.image_url {
        match fetcher.get(img_url, IMAGE_FETCH_LIMIT) {
            Ok(img_resp) if (200..300).contains(&img_resp.status) && !img_resp.body.is_empty() => {
                let ext = if img_resp.body.starts_with(b"\x89PNG\r\n\x1a\n") {
                    Some("png")
                } else if img_resp.body.starts_with(&[0xFF, 0xD8, 0xFF]) {
                    Some("jpg")
                } else {
                    None
                };
                if let Some(ext) = ext {
                    let dir = ensure_vault_preview_dir(workspace_root)?;
                    let name = format!("{key}.{ext}");
                    let path = dir.join(&name);
                    if !fs::symlink_metadata(&path).is_ok_and(|m| m.file_type().is_symlink())
                        && write_file_atomically(&path, &img_resp.body).is_ok()
                    {
                        Some(name)
                    } else {
                        None
                    }
                } else {
                    Some(String::new())
                }
            }
            _ => None,
        }
    } else {
        Some(String::new())
    };

    write_cached_preview_metadata(
        workspace_root,
        &key,
        &preview.title,
        &preview.website,
        saved_image_name.as_deref(),
    )?;
    Ok(read_cached_preview(&cache_dir, &key))
}

fn ensure_preview_cache_dir(cache_dir: &Path, is_vault_dir: bool) -> Result<(), String> {
    if cache_dir.as_os_str().is_empty() {
        return Err("Link preview cache directory is empty.".into());
    }
    if !is_vault_dir {
        fs::create_dir_all(cache_dir).map_err(|err| err.to_string())?;
        return Ok(());
    }
    let Some(parent) = cache_dir.parent() else {
        return Err("Link preview cache directory has no parent.".into());
    };
    for dir in [parent, cache_dir] {
        match fs::create_dir(dir) {
            Ok(()) => {}
            Err(err) if err.kind() == std::io::ErrorKind::AlreadyExists => {}
            Err(err) => return Err(err.to_string()),
        }
        let meta = fs::symlink_metadata(dir).map_err(|err| err.to_string())?;
        if meta.file_type().is_symlink() || !meta.is_dir() {
            return Err("Link preview cache directory is not a regular folder.".into());
        }
    }
    Ok(())
}

fn ensure_vault_preview_dir(workspace_root: &Path) -> Result<PathBuf, String> {
    let cache_dir = vault_preview_dir(workspace_root);
    ensure_preview_cache_dir(&cache_dir, true)?;
    Ok(cache_dir)
}

fn is_plain_file(path: &Path) -> bool {
    fs::symlink_metadata(path).is_ok_and(|meta| meta.file_type().is_file())
}

fn truncate_chars(s: &str, max_chars: usize) -> String {
    s.chars().take(max_chars).collect()
}

fn strip_fragment(url: &str) -> &str {
    url.split('#').next().unwrap_or(url)
}

#[derive(Debug, Clone, PartialEq, Eq)]
struct HttpUrlParts {
    scheme: String,
    host: String,
    port: Option<String>,
    path: String,
}

fn parse_http_url_parts(raw: &str) -> Option<HttpUrlParts> {
    let trimmed = raw.trim();
    if trimmed.is_empty() || trimmed.chars().any(|ch| ch.is_whitespace() || ch.is_control()) {
        return None;
    }
    let sep = trimmed.find("://")?;
    let scheme = trimmed[..sep].to_ascii_lowercase();
    if scheme != "http" && scheme != "https" {
        return None;
    }
    let rest = &trimmed[sep + 3..];
    let authority_end = rest.find(['/', '?', '#']).unwrap_or(rest.len());
    let authority = &rest[..authority_end];
    if authority.is_empty() || authority.contains('@') {
        return None;
    }
    let (host, port) = if let Some(after_bracket) = authority.strip_prefix('[') {
        let end = after_bracket.find(']')?;
        let host = &after_bracket[..end];
        let tail = &after_bracket[end + 1..];
        let port = if tail.is_empty() {
            None
        } else {
            let p = tail.strip_prefix(':')?;
            if p.is_empty() || !p.bytes().all(|b| b.is_ascii_digit()) {
                return None;
            }
            Some(p.to_string())
        };
        (format!("[{host}]"), port)
    } else if let Some((h, p)) = authority.split_once(':') {
        if h.is_empty() || p.is_empty() || !p.bytes().all(|b| b.is_ascii_digit()) {
            return None;
        }
        (h.to_ascii_lowercase(), Some(p.to_string()))
    } else {
        (authority.to_ascii_lowercase(), None)
    };
    if host.is_empty() {
        return None;
    }
    let path_and_more = &rest[authority_end..];
    let path = path_and_more
        .split(['?', '#'])
        .next()
        .unwrap_or("")
        .to_string();
    Some(HttpUrlParts {
        scheme,
        host,
        port,
        path: if path.is_empty() { "/".into() } else { path },
    })
}

fn resolve_url_against(base: &str, reference: &str) -> Option<String> {
    let trimmed = reference.trim();
    if trimmed.is_empty() {
        return None;
    }
    if trimmed.contains("://") {
        return Some(trimmed.to_string());
    }
    let base_parts = parse_http_url_parts(base)?;
    if let Some(after_slashes) = trimmed.strip_prefix("//") {
        return Some(format!("{}:{after_slashes}", base_parts.scheme).replace(':', "://"));
    }
    let origin = match &base_parts.port {
        Some(port) => format!("{}://{}:{port}", base_parts.scheme, base_parts.host),
        None => format!("{}://{}", base_parts.scheme, base_parts.host),
    };
    if trimmed.starts_with('/') {
        return Some(format!("{origin}{trimmed}"));
    }
    if trimmed.starts_with('?') || trimmed.starts_with('#') {
        return Some(format!("{origin}{}{trimmed}", base_parts.path));
    }
    let base_dir = match base_parts.path.rfind('/') {
        Some(idx) => &base_parts.path[..=idx],
        None => "/",
    };
    Some(format!("{origin}{base_dir}{trimmed}"))
}

fn head_tag_regex() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| {
        Regex::new(
            r#"(?is)<!--[\s\S]*?(?:-->|$)|<(?:script|style)\b(?:[^"'<>]|"[^"]*"|'[^']*')*>[\s\S]*?(?:</(?:script|style)\s*>|$)|<title\b[^>]*>(?P<title>[\s\S]*?)</title\s*>|</?(?P<tag>[\w:-]+)\b(?P<attrs>(?:[^"'<>]|"[^"]*"|'[^']*')*)>"#,
        )
        .expect("valid head tag regex")
    })
}

fn attr_regex() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| {
        Regex::new(r#"([^\s=/"'<>]+)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'<>]+)))?"#)
            .expect("valid html attribute regex")
    })
}

fn collapse_whitespace(input: &str) -> String {
    input.split_whitespace().collect::<Vec<_>>().join(" ")
}

fn decode_html_entities(input: &str) -> String {
    let mut out = String::with_capacity(input.len());
    let mut rest = input;
    while let Some(amp) = rest.find('&') {
        out.push_str(&rest[..amp]);
        let after = &rest[amp + 1..];
        if let Some(semi) = after.find(';') {
            let entity = &after[..semi];
            if let Some(decoded) = decode_entity(entity) {
                out.push_str(&decoded);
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

fn decode_entity(entity: &str) -> Option<String> {
    match entity {
        "amp" => Some("&".into()),
        "lt" => Some("<".into()),
        "gt" => Some(">".into()),
        "quot" => Some("\"".into()),
        "apos" | "#39" => Some("'".into()),
        "nbsp" => Some(" ".into()),
        "mdash" => Some("—".into()),
        "ndash" => Some("–".into()),
        "lsquo" => Some("‘".into()),
        "rsquo" => Some("’".into()),
        "ldquo" => Some("“".into()),
        "rdquo" => Some("”".into()),
        "laquo" => Some("«".into()),
        "raquo" => Some("»".into()),
        "hellip" => Some("…".into()),
        "middot" => Some("·".into()),
        "bull" => Some("•".into()),
        "copy" => Some("©".into()),
        _ if entity.starts_with("#x") || entity.starts_with("#X") => {
            u32::from_str_radix(&entity[2..], 16)
                .ok()
                .and_then(char::from_u32)
                .map(|c| c.to_string())
        }
        _ if entity.starts_with('#') => entity[1..]
            .parse::<u32>()
            .ok()
            .and_then(char::from_u32)
            .map(|c| c.to_string()),
        _ => None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::platform::HttpResponse;

    struct FakeFetcher;

    impl HttpFetcher for FakeFetcher {
        fn get(&self, url: &str, _max_bytes: usize) -> Result<HttpResponse, String> {
            if url.ends_with(".png") {
                Ok(HttpResponse {
                    status: 200,
                    content_type: Some("image/png".into()),
                    final_url: Some(url.to_string()),
                    body: b"\x89PNG\r\n\x1a\nfake-png".to_vec(),
                })
            } else {
                Ok(HttpResponse {
                    status: 200,
                    content_type: Some("text/html".into()),
                    final_url: Some(url.to_string()),
                    body: br#"<!doctype html>
<html>
<head>
  <title>Fallback &amp; Title</title>
  <meta property="og:title" content="HappyNotes &mdash; Local-first" />
  <meta property="og:site_name" content="HappyNotes" />
  <meta property="og:image" content="/assets/og.png" />
</head>
<body><meta property="og:title" content="Ignored Body Meta" /></body>
</html>"#
                        .to_vec(),
                })
            }
        }
    }

    #[test]
    fn validates_preview_urls_and_rejects_userinfo_or_non_http() {
        assert!(is_preview_url("https://example.com/page"));
        assert!(is_preview_url("http://localhost:8080/test"));
        assert!(!is_preview_url("https://user:pass@example.com/"));
        assert!(!is_preview_url("javascript:alert(1)"));
        assert!(!is_preview_url("file:///etc/passwd"));
    }

    #[test]
    fn extracts_og_metadata_resolves_relative_image_and_stops_at_body() {
        let html = br#"<html><head>
            <title>Fallback</title>
            <meta property="og:title" content="  Hello &amp; World  ">
            <meta name="twitter:image" content="img/card.png">
        </head><body>
            <meta property="og:site_name" content="Should Not Be Read">
        </body></html>"#;
        let preview = extract_page_preview(html, "https://docs.example.com/guide/intro.html");
        assert_eq!(preview.title, "Hello & World");
        assert_eq!(preview.website, "docs.example.com");
        assert_eq!(
            preview.image_url.as_deref(),
            Some("https://docs.example.com/guide/img/card.png")
        );
    }

    #[test]
    fn blocks_https_to_http_image_downgrade() {
        let html = br#"<head><meta property="og:image" content="http://insecure.example.com/a.png"></head>"#;
        let preview = extract_page_preview(html, "https://secure.example.com/");
        assert_eq!(preview.image_url, None);
    }

    #[test]
    fn fetches_and_caches_preview_in_vault_safely() {
        let root = std::env::temp_dir().join(format!(
            "notes_core_link_preview_{}",
            uuid::Uuid::new_v4().simple()
        ));
        fs::create_dir_all(&root).unwrap();

        let cached = fetch_and_cache_preview(&FakeFetcher, &root, "https://happynotes.app/docs#intro")
            .unwrap();
        assert!(cached.is_complete());
        assert_eq!(cached.title, "HappyNotes — Local-first");
        assert_eq!(cached.website, "HappyNotes");
        assert!(cached.image_path.as_ref().is_some_and(|p| p.is_file()));

        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn validates_redirects_and_replaces_sibling_preview_image() {
        assert!(is_allowed_preview_redirect(
            "https://example.com/a",
            "https://other.example.com/b"
        ));
        assert!(!is_allowed_preview_redirect(
            "https://example.com/a",
            "http://example.com/b"
        ));
        assert!(is_allowed_preview_redirect(
            "http://example.com/a",
            "https://example.com/b"
        ));

        let root = std::env::temp_dir().join(format!(
            "notes_core_link_img_{}",
            uuid::Uuid::new_v4().simple()
        ));
        fs::create_dir_all(&root).unwrap();
        let cache_dir = vault_preview_dir(&root);
        let key = preview_cache_key("https://example.com/post");

        let png_name =
            write_cached_preview_image_in_dir(&cache_dir, true, &key, "png", b"png-bytes")
                .unwrap();
        assert_eq!(png_name, format!("{key}.png"));
        assert!(cache_dir.join(&png_name).is_file());

        let jpg_name =
            write_cached_preview_image_in_dir(&cache_dir, true, &key, "jpg", b"jpg-bytes")
                .unwrap();
        assert_eq!(jpg_name, format!("{key}.jpg"));
        assert!(cache_dir.join(&jpg_name).is_file());
        assert!(!cache_dir.join(&png_name).exists());

        let _ = fs::remove_dir_all(&root);
    }
}
