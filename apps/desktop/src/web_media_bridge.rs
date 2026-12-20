//! Plain C++ entry points into `notes_core::web_media` for `WebMediaDropArea`, which does
//! its own networking with `QNetworkAccessManager` but shares the parsing with iOS and Android.

use notes_core::web_media;

#[cxx::bridge(namespace = "notes_web_media")]
mod ffi {
    struct ResolvedMediaDto {
        url: String,
        is_video: bool,
        /// Empty on success.
        error: String,
    }

    extern "Rust" {
        fn is_instagram_media_link(url: &str) -> bool;
        fn instagram_embed_url(url: &str) -> String;
        fn instagram_embed_fetch_limit() -> usize;
        fn pick_instagram_media_url(url: &str, embed_html: &[u8]) -> ResolvedMediaDto;
        fn x_post_api_url(status_id: &str) -> String;
        fn x_post_fetch_limit() -> usize;
        fn pick_x_media_url(
            post_json: &[u8],
            want_video: bool,
            one_based_index: usize,
        ) -> ResolvedMediaDto;
    }
}

fn is_instagram_media_link(url: &str) -> bool {
    web_media::parse_instagram_media_link(url).is_some()
}

/// The embed page to fetch for an Instagram post link, or empty for any other link.
fn instagram_embed_url(url: &str) -> String {
    web_media::parse_instagram_media_link(url)
        .map(|link| web_media::instagram_embed_url(&link.shortcode))
        .unwrap_or_default()
}

fn instagram_embed_fetch_limit() -> usize {
    web_media::MAX_INSTAGRAM_EMBED_BYTES
}

fn pick_instagram_media_url(url: &str, embed_html: &[u8]) -> ffi::ResolvedMediaDto {
    let (index, link_is_video) = web_media::parse_instagram_media_link(url)
        .map_or((1, false), |link| (link.one_based_index, link.is_video));
    match web_media::pick_instagram_media_url(embed_html, index, link_is_video) {
        Ok((url, is_video)) => ffi::ResolvedMediaDto {
            url,
            is_video,
            error: String::new(),
        },
        Err(error) => ffi::ResolvedMediaDto {
            url: String::new(),
            is_video: false,
            error,
        },
    }
}

/// The JSON lookup to fetch for an X post's media.
fn x_post_api_url(status_id: &str) -> String {
    web_media::x_post_api_url(status_id)
}

fn x_post_fetch_limit() -> usize {
    web_media::MAX_X_POST_JSON_BYTES
}

fn pick_x_media_url(
    post_json: &[u8],
    want_video: bool,
    one_based_index: usize,
) -> ffi::ResolvedMediaDto {
    match web_media::pick_x_media_url(post_json, want_video, one_based_index) {
        Ok(url) => ffi::ResolvedMediaDto {
            url,
            is_video: want_video,
            error: String::new(),
        },
        Err(error) => ffi::ResolvedMediaDto {
            url: String::new(),
            is_video: false,
            error,
        },
    }
}
