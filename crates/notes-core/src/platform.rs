//! Small platform traits for OS-only hooks (HTTP fetching, system trash).
//!
//! Frontends (Qt desktop, iOS UIKit, Android Compose) supply lightweight
//! implementations backed by their native OS APIs so `notes-core` never pulls
//! in TLS stacks or desktop-only OS crates.

use std::path::Path;

/// Response returned by an [`HttpFetcher`] implementation.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct HttpResponse {
    pub status: u16,
    pub content_type: Option<String>,
    pub final_url: Option<String>,
    pub body: Vec<u8>,
}

/// Platform-provided HTTP GET fetcher (e.g., Qt `QNetworkAccessManager`,
/// Apple `URLSession`, Android `HttpURLConnection`/`OkHttp`).
pub trait HttpFetcher: Send + Sync {
    /// Fetches `url`, stopping once `max_bytes` have been read.
    fn get(&self, url: &str, max_bytes: usize) -> Result<HttpResponse, String>;
}

impl<T: HttpFetcher + ?Sized> HttpFetcher for std::sync::Arc<T> {
    fn get(&self, url: &str, max_bytes: usize) -> Result<HttpResponse, String> {
        (**self).get(url, max_bytes)
    }
}

/// Offline / headless [`HttpFetcher`] that always reports network fetching unavailable.
#[derive(Debug, Default, Clone, Copy)]
pub struct NoopHttpFetcher;

impl HttpFetcher for NoopHttpFetcher {
    fn get(&self, _url: &str, _max_bytes: usize) -> Result<HttpResponse, String> {
        Err("HTTP fetching is not configured.".to_string())
    }
}

/// Platform-provided hook for moving a file or folder to the OS Trash / Recycle Bin.
pub trait TrashProvider: Send + Sync {
    /// Moves `path` to the platform Trash. Returns `Err` if trashing failed.
    fn trash_path(&self, path: &Path) -> Result<(), String>;
}

/// Default [`TrashProvider`] used when no OS trash bridge is attached.
#[derive(Debug, Default, Clone, Copy)]
pub struct UnsupportedTrashProvider;

impl TrashProvider for UnsupportedTrashProvider {
    fn trash_path(&self, _path: &Path) -> Result<(), String> {
        Err("Moving items to Trash is not configured on this platform.".to_string())
    }
}
