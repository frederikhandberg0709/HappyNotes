use std::path::Path;

use notes_core::link_preview;

#[cxx::bridge(namespace = "notes_link_preview")]
mod ffi {
    struct PagePreviewDto {
        title: String,
        website: String,
        image_url: String,
    }

    struct CachedPreviewDto {
        title: String,
        website: String,
        image_path: String,
        has_details: bool,
        complete: bool,
    }

    extern "Rust" {
        fn html_fetch_limit() -> usize;
        fn image_fetch_limit() -> usize;
        fn is_preview_url(raw: &str) -> bool;
        fn is_allowed_preview_redirect(from_url: &str, to_url: &str) -> bool;
        fn preview_cache_key(page_url: &str) -> String;
        fn vault_preview_dir(workspace_path: &str) -> String;
        fn extract_page_preview(html: &[u8], page_url: &str) -> PagePreviewDto;
        fn read_cached_preview(cache_dir: &str, key: &str) -> CachedPreviewDto;
        fn write_cached_preview_metadata(
            cache_dir: &str,
            is_vault_dir: bool,
            key: &str,
            title: &str,
            website: &str,
            has_image: bool,
            image_file_name: &str,
        ) -> bool;
        fn write_cached_preview_image(
            cache_dir: &str,
            is_vault_dir: bool,
            key: &str,
            ext: &str,
            bytes: &[u8],
        ) -> String;
    }
}

fn html_fetch_limit() -> usize {
    link_preview::HTML_FETCH_LIMIT
}

fn image_fetch_limit() -> usize {
    link_preview::IMAGE_FETCH_LIMIT
}

fn is_preview_url(raw: &str) -> bool {
    link_preview::is_preview_url(raw)
}

fn is_allowed_preview_redirect(from_url: &str, to_url: &str) -> bool {
    link_preview::is_allowed_preview_redirect(from_url, to_url)
}

fn preview_cache_key(page_url: &str) -> String {
    link_preview::preview_cache_key(page_url)
}

fn vault_preview_dir(workspace_path: &str) -> String {
    if workspace_path.is_empty() {
        return String::new();
    }
    link_preview::vault_preview_dir(Path::new(workspace_path))
        .to_string_lossy()
        .into_owned()
}

fn extract_page_preview(html: &[u8], page_url: &str) -> ffi::PagePreviewDto {
    let preview = link_preview::extract_page_preview(html, page_url);
    ffi::PagePreviewDto {
        title: preview.title,
        website: preview.website,
        image_url: preview.image_url.unwrap_or_default(),
    }
}

fn read_cached_preview(cache_dir: &str, key: &str) -> ffi::CachedPreviewDto {
    if cache_dir.is_empty() {
        return ffi::CachedPreviewDto {
            title: String::new(),
            website: String::new(),
            image_path: String::new(),
            has_details: false,
            complete: false,
        };
    }
    let cached = link_preview::read_cached_preview(Path::new(cache_dir), key);
    let complete = cached.is_complete();
    ffi::CachedPreviewDto {
        title: cached.title,
        website: cached.website,
        image_path: cached
            .image_path
            .map(|p| p.to_string_lossy().into_owned())
            .unwrap_or_default(),
        has_details: cached.has_details,
        complete,
    }
}

fn write_cached_preview_metadata(
    cache_dir: &str,
    is_vault_dir: bool,
    key: &str,
    title: &str,
    website: &str,
    has_image: bool,
    image_file_name: &str,
) -> bool {
    let image = has_image.then_some(image_file_name);
    link_preview::write_cached_preview_metadata_in_dir(
        Path::new(cache_dir),
        is_vault_dir,
        key,
        title,
        website,
        image,
    )
    .is_ok()
}

fn write_cached_preview_image(
    cache_dir: &str,
    is_vault_dir: bool,
    key: &str,
    ext: &str,
    bytes: &[u8],
) -> String {
    link_preview::write_cached_preview_image_in_dir(
        Path::new(cache_dir),
        is_vault_dir,
        key,
        ext,
        bytes,
    )
    .unwrap_or_default()
}
