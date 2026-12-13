//! Workspace-wide text and canvas search with an in-memory file cache and
//! live open-tab overlay merging.

use std::{
    borrow::Cow,
    cmp::Ordering,
    collections::{HashMap, HashSet, VecDeque},
    fs,
    ops::Range,
    path::{Path, PathBuf},
    time::{Duration, Instant, UNIX_EPOCH},
};

use serde_json::Value;

use crate::{
    canvas::CanvasDocument,
    normalize_line_endings,
    workspace::{classify_file_kind, parse_file_display_name, parse_file_url, path_to_file_url, EntryKind},
    CompiledGlobalSearch, GlobalSearchLineMatch, SearchOptions,
};

const MAX_SCANNED_FILES: usize = 5_000;
const MAX_MULTI_SPACE_SCANNED_FILES: usize = 15_000;
const MAX_SCAN_DEPTH: usize = 24;
const MAX_FILE_BYTES: u64 = 4 * 1024 * 1024;
const MAX_MATCHES_PER_FILE: usize = 50;
const MAX_MATCHES_PER_OTHER_SPACE_FILE: usize = 25;
const MAX_RESULT_FILES: usize = 200;
const MAX_RESULT_FILES_PER_OTHER_SPACE: usize = 100;
const MAX_ITEM_MATCHES_PER_SPACE: usize = 100;
const MAX_TOTAL_DISPLAYED_MATCHES: usize = 1_000;
const MAX_CACHE_ENTRIES: usize = 10_000;
/// Soft wall-clock safety budget for a multi-Space scan so slow or unresponsive
/// cloud File Providers (e.g. iCloud Drive) can never spin indefinitely.
const MAX_MULTI_SPACE_SCAN_DURATION: Duration = Duration::from_secs(6);
/// Apple APFS / File Provider flag marking cloud-evicted (dataless) files whose
/// contents are not downloaded locally. Calling `fs::read` on such files blocks
/// synchronously in the kernel waiting for `fileproviderd` to download them.
#[cfg(any(target_os = "ios", target_os = "macos"))]
const SF_DATALESS: u32 = 0x4000_0000;

enum CachedContent {
    Text(String),
    Canvas(CanvasDocument),
    Skip,
}

struct CachedDiskFile {
    modified_ms: u64,
    byte_len: u64,
    content: CachedContent,
}

/// Live open-tab overlay passed into [`SearchService::search`].
#[derive(Debug, Clone)]
pub struct OpenTabSearchInput {
    pub id: i32,
    pub kind: String,
    pub title: String,
    pub file_url: String,
    pub text: Option<String>,
}

/// Grouped search matches for a single file or untitled open tab.
#[derive(Debug, Clone)]
pub struct FileSearchGroup {
    pub key: String,
    pub url: String,
    pub path: Option<PathBuf>,
    pub tab_id: i32,
    pub name: String,
    pub base_name: String,
    pub visible_extension: String,
    pub relative_dir: String,
    pub kind: String,
    pub is_open_tab: bool,
    pub is_active_tab: bool,
    pub match_count: usize,
    pub truncated: bool,
    pub matches: Vec<GlobalSearchLineMatch>,
    /// Non-overlapping UTF-16 match ranges within `base_name` when the filename also matched.
    pub base_matches: Vec<Range<usize>>,
    /// Non-overlapping UTF-16 match ranges within `visible_extension` when the filename also matched.
    pub extension_matches: Vec<Range<usize>>,
}

/// Input describing a Space to scan during a multi-Space global search.
#[derive(Debug, Clone)]
pub struct SpaceSearchInput {
    pub path: PathBuf,
    pub name: String,
    pub is_open_space: bool,
}

/// A folder or file whose display name matched the search query.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PathSearchMatch {
    pub key: String,
    pub url: String,
    pub path: PathBuf,
    pub name: String,
    pub base_name: String,
    pub visible_extension: String,
    pub relative_dir: String,
    pub is_dir: bool,
    pub kind: EntryKind,
    /// Non-overlapping UTF-16 match ranges within `base_name`.
    pub base_matches: Vec<Range<usize>>,
    /// Non-overlapping UTF-16 match ranges within `visible_extension`.
    pub extension_matches: Vec<Range<usize>>,
}

/// Search results scoped to a single Space.
#[derive(Debug, Clone)]
pub struct SpaceSearchResult {
    pub space_path: PathBuf,
    pub space_name: String,
    pub is_open_space: bool,
    /// Folders and name-matched files (excluding files already shown in `content_groups`).
    pub item_matches: Vec<PathSearchMatch>,
    /// Files with full-text content matches (including filename highlight ranges when matched).
    pub content_groups: Vec<FileSearchGroup>,
    pub total_item_matches: usize,
    pub total_content_matches: usize,
    pub total_content_files: usize,
    pub scanned_files: usize,
    pub truncated: bool,
}

/// Aggregated multi-Space global search response, always ordering the open Space first.
#[derive(Debug, Default, Clone)]
pub struct MultiSpaceSearchResponse {
    pub error: Option<String>,
    pub open_space_path: Option<PathBuf>,
    pub open_space_name: Option<String>,
    pub total_item_matches: usize,
    pub total_content_matches: usize,
    pub total_content_files: usize,
    pub scanned_files: usize,
    pub truncated: bool,
    pub spaces: Vec<SpaceSearchResult>,
}

/// Aggregated response from [`SearchService::search`].
#[derive(Debug, Default, Clone)]
pub struct GlobalSearchResponse {
    pub error: Option<String>,
    pub total_matches: usize,
    pub total_files: usize,
    pub scanned_files: usize,
    pub truncated: bool,
    pub groups: Vec<FileSearchGroup>,
}

/// Stateful workspace search service holding a mtime/size-keyed disk cache.
#[derive(Default)]
pub struct SearchService {
    cache: HashMap<PathBuf, CachedDiskFile>,
}

impl SearchService {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn clear_cache(&mut self) {
        self.cache.clear();
    }

    /// Searches all text/Markdown/canvas files inside `workspace_dir`, overlaying
    /// unsaved text from `open_tabs` and prioritizing `active_file_path`.
    #[allow(clippy::too_many_arguments)]
    pub fn search(
        &mut self,
        workspace_dir: Option<&Path>,
        open_tabs: &[OpenTabSearchInput],
        active_file_path: Option<&Path>,
        home_dir: Option<&Path>,
        query: &str,
        options: SearchOptions,
    ) -> GlobalSearchResponse {
        execute_global_search(
            &mut self.cache,
            workspace_dir,
            open_tabs,
            active_file_path,
            home_dir,
            query,
            options,
        )
    }

    /// Searches files, folders, and full-text document/canvas contents across all
    /// supplied Spaces, ordering the open Space first for prominent presentation
    /// while keeping every Space clearly separated.
    pub fn search_spaces(
        &mut self,
        spaces: &[SpaceSearchInput],
        open_tabs: &[OpenTabSearchInput],
        active_file_path: Option<&Path>,
        query: &str,
        options: SearchOptions,
    ) -> MultiSpaceSearchResponse {
        self.search_spaces_cancellable(
            spaces,
            open_tabs,
            active_file_path,
            query,
            options,
            &[],
            || false,
        )
    }

    /// Like [`SearchService::search_spaces`], but checks `is_cancelled`
    /// cooperatively during directory traversal and file scanning so superseded
    /// searches abort immediately.
    ///
    /// A non-empty `file_kinds` keeps only files of those kinds (and drops
    /// folder matches). The filter runs before the result caps, so a narrow
    /// filter still finds files past the first page of unfiltered results.
    #[allow(clippy::too_many_arguments)]
    pub fn search_spaces_cancellable<F>(
        &mut self,
        spaces: &[SpaceSearchInput],
        open_tabs: &[OpenTabSearchInput],
        active_file_path: Option<&Path>,
        query: &str,
        options: SearchOptions,
        file_kinds: &[EntryKind],
        is_cancelled: F,
    ) -> MultiSpaceSearchResponse
    where
        F: Fn() -> bool,
    {
        execute_multi_space_search(
            &mut self.cache,
            spaces,
            open_tabs,
            active_file_path,
            query,
            options,
            file_kinds,
            &is_cancelled,
        )
    }
}

/// Parses the JSON array of open tabs sent from QML or FFI callers.
pub fn parse_open_tabs_json(raw: &str) -> Vec<OpenTabSearchInput> {
    let Ok(Value::Array(items)) = serde_json::from_str::<Value>(raw) else {
        return Vec::new();
    };
    items
        .into_iter()
        .filter_map(|item| {
            let obj = item.as_object()?;
            let id = obj.get("id")?.as_i64()? as i32;
            let kind = obj
                .get("kind")
                .and_then(Value::as_str)
                .unwrap_or("note")
                .to_owned();
            if kind == "empty" || kind == "image" || kind == "video" {
                return None;
            }
            let title = obj
                .get("title")
                .and_then(Value::as_str)
                .unwrap_or("")
                .to_owned();
            let file_url = obj
                .get("fileUrl")
                .and_then(Value::as_str)
                .unwrap_or("")
                .to_owned();
            let text = obj
                .get("text")
                .and_then(Value::as_str)
                .map(ToOwned::to_owned);
            Some(OpenTabSearchInput {
                id,
                kind,
                title,
                file_url,
                text,
            })
        })
        .collect()
}

fn resolve_input_path(raw: &str) -> Option<PathBuf> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return None;
    }
    if trimmed.len() >= 5 && trimmed[..5].eq_ignore_ascii_case("file:") {
        parse_file_url(trimmed)
    } else {
        Some(PathBuf::from(trimmed))
    }
}

fn canonical_key(path: &Path) -> PathBuf {
    fs::canonicalize(path).unwrap_or_else(|_| path.to_path_buf())
}

fn file_modified_ms(meta: &fs::Metadata) -> u64 {
    meta.modified()
        .ok()
        .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
        .map_or(0, |d| d.as_millis().min(u64::MAX as u128) as u64)
}

fn format_relative_dir(rel_parent: &Path) -> String {
    let parts: Vec<String> = rel_parent
        .components()
        .map(|c| c.as_os_str().to_string_lossy().into_owned())
        .filter(|s| !s.is_empty() && s != ".")
        .collect();
    parts.join("/")
}

fn format_external_dir(parent: &Path, home_dir: Option<&Path>) -> String {
    if let Some(home_dir) = home_dir {
        if let Ok(stripped) = parent.strip_prefix(home_dir) {
            let rel = format_relative_dir(stripped);
            return if rel.is_empty() {
                "~".to_owned()
            } else {
                format!("~/{rel}")
            };
        }
    }
    parent.to_string_lossy().into_owned()
}

fn decode_utf8_text(bytes: &[u8]) -> Option<String> {
    if bytes.contains(&0) {
        return None;
    }
    let stripped = bytes.strip_prefix(b"\xef\xbb\xbf").unwrap_or(bytes);
    let text = std::str::from_utf8(stripped).ok()?;
    Some(normalize_line_endings(text))
}

#[cfg(target_os = "ios")]
fn is_dataless_file(meta: &fs::Metadata) -> bool {
    use std::os::ios::fs::MetadataExt;
    (meta.st_flags() & SF_DATALESS) != 0
}

#[cfg(target_os = "macos")]
fn is_dataless_file(meta: &fs::Metadata) -> bool {
    use std::os::macos::fs::MetadataExt;
    (meta.st_flags() & SF_DATALESS) != 0
}

#[cfg(not(any(target_os = "ios", target_os = "macos")))]
fn is_dataless_file(_meta: &fs::Metadata) -> bool {
    false
}

/// Returns true when an `EntryKind::File` has a known plain-text/code extension
/// safe to read for full-text search (skipping PDFs, archives, Office docs,
/// design blobs, audio, fonts, databases, etc.).
fn is_searchable_plain_text_file(path: &Path, byte_len: u64) -> bool {
    let Some(ext) = path.extension().and_then(|e| e.to_str()) else {
        // Allow small extensionless text files (e.g. README, LICENSE, Makefile).
        return byte_len <= 512 * 1024;
    };
    matches!(
        ext.to_ascii_lowercase().as_str(),
        "txt"
            | "text"
            | "md"
            | "markdown"
            | "mdx"
            | "rst"
            | "org"
            | "adoc"
            | "tex"
            | "json"
            | "jsonl"
            | "yaml"
            | "yml"
            | "toml"
            | "ini"
            | "cfg"
            | "conf"
            | "csv"
            | "tsv"
            | "xml"
            | "html"
            | "htm"
            | "css"
            | "scss"
            | "less"
            | "js"
            | "mjs"
            | "cjs"
            | "jsx"
            | "ts"
            | "tsx"
            | "rs"
            | "swift"
            | "py"
            | "rb"
            | "go"
            | "java"
            | "kt"
            | "kts"
            | "c"
            | "h"
            | "cc"
            | "cpp"
            | "cxx"
            | "hpp"
            | "m"
            | "mm"
            | "cs"
            | "php"
            | "sh"
            | "bash"
            | "zsh"
            | "fish"
            | "sql"
            | "graphql"
            | "gql"
            | "log"
            | "env"
            | "qml"
            | "xcconfig"
            | "gradle"
    )
}

fn load_cached_file_with_stat<'a>(
    cache: &'a mut HashMap<PathBuf, CachedDiskFile>,
    path: &Path,
    canon: &Path,
    modified_ms: u64,
    byte_len: u64,
    kind: EntryKind,
) -> Option<&'a CachedContent> {
    if matches!(kind, EntryKind::Folder | EntryKind::Image | EntryKind::Video)
        || byte_len > MAX_FILE_BYTES
    {
        return None;
    }

    let cache_fresh = cache
        .get(canon)
        .is_some_and(|cached| cached.modified_ms == modified_ms && cached.byte_len == byte_len);

    if !cache_fresh {
        let content = match fs::read(path) {
            Ok(bytes) => match kind {
                EntryKind::Canvas => match CanvasDocument::read(&bytes) {
                    Ok(doc) => CachedContent::Canvas(doc),
                    Err(_) => CachedContent::Skip,
                },
                EntryKind::Markdown | EntryKind::File => match decode_utf8_text(&bytes) {
                    Some(text) => CachedContent::Text(text),
                    None => CachedContent::Skip,
                },
                EntryKind::Folder | EntryKind::Image | EntryKind::Video => CachedContent::Skip,
            },
            Err(_) => CachedContent::Skip,
        };

        cache.insert(
            canon.to_path_buf(),
            CachedDiskFile {
                modified_ms,
                byte_len,
                content,
            },
        );
    }

    match &cache.get(canon)?.content {
        CachedContent::Skip => None,
        other => Some(other),
    }
}

fn load_cached_file<'a>(
    cache: &'a mut HashMap<PathBuf, CachedDiskFile>,
    path: &Path,
    canon: &Path,
    meta: &fs::Metadata,
    kind: EntryKind,
) -> Option<&'a CachedContent> {
    if is_dataless_file(meta) {
        return None;
    }
    load_cached_file_with_stat(
        cache,
        path,
        canon,
        file_modified_ms(meta),
        meta.len(),
        kind,
    )
}

struct SearchTarget {
    key: String,
    url: String,
    tab_id: i32,
    name: String,
    base_name: String,
    visible_extension: String,
    relative_dir: String,
    kind: String,
    is_open_tab: bool,
    is_active_tab: bool,
    path: Option<PathBuf>,
    canon: Option<PathBuf>,
    entry_kind: EntryKind,
    live_text: Option<String>,
}

#[allow(clippy::too_many_arguments)]
fn execute_global_search(
    cache: &mut HashMap<PathBuf, CachedDiskFile>,
    workspace_dir: Option<&Path>,
    open_tabs: &[OpenTabSearchInput],
    active_file_path: Option<&Path>,
    home_dir: Option<&Path>,
    query: &str,
    options: SearchOptions,
) -> GlobalSearchResponse {
    let compiled = match CompiledGlobalSearch::compile(query, options) {
        Ok(Some(compiled)) => compiled,
        Ok(None) => return GlobalSearchResponse::default(),
        Err(error) => {
            return GlobalSearchResponse {
                error: Some(error),
                ..Default::default()
            };
        }
    };

    let workspace_canon = workspace_dir.map(canonical_key);
    let active_canon = active_file_path.map(canonical_key);

    let mut targets: Vec<SearchTarget> = Vec::new();
    let mut by_canon: HashMap<PathBuf, usize> = HashMap::new();
    let mut seen_canons: HashSet<PathBuf> = HashSet::new();

    if let Some(root) = workspace_dir {
        let mut visited_dirs: HashSet<PathBuf> = HashSet::new();
        visited_dirs.insert(canonical_key(root));

        let mut stack: Vec<(PathBuf, PathBuf, usize)> = vec![(root.to_path_buf(), PathBuf::new(), 0)];
        while let Some((dir, rel_dir, depth)) = stack.pop() {
            if targets.len() >= MAX_SCANNED_FILES {
                break;
            }
            let Ok(read_dir) = fs::read_dir(&dir) else {
                continue;
            };
            let mut subdirs: Vec<(PathBuf, PathBuf)> = Vec::new();
            for entry in read_dir {
                if targets.len() >= MAX_SCANNED_FILES {
                    break;
                }
                let Ok(entry) = entry else {
                    continue;
                };
                let Ok(name) = entry.file_name().into_string() else {
                    continue;
                };
                if name.starts_with('.') {
                    continue;
                }
                let path = entry.path();
                let Ok(meta) = fs::metadata(&path) else {
                    continue;
                };
                if meta.is_dir() {
                    if depth < MAX_SCAN_DEPTH {
                        let canon = canonical_key(&path);
                        if visited_dirs.insert(canon) {
                            subdirs.push((path, rel_dir.join(&name)));
                        }
                    }
                } else if meta.is_file() {
                    let entry_kind = classify_file_kind(&path);
                    if matches!(entry_kind, EntryKind::Image | EntryKind::Video) {
                        continue;
                    }
                    let Some(url) = path_to_file_url(&path) else {
                        continue;
                    };
                    let canon = canonical_key(&path);
                    seen_canons.insert(canon.clone());
                    let (base_name, visible_extension) = {
                        let display = parse_file_display_name(&name);
                        (
                            display.base_name.to_owned(),
                            display.visible_extension.to_owned(),
                        )
                    };
                    let is_active_tab = active_canon.as_ref().is_some_and(|a| a == &canon);
                    let idx = targets.len();
                    by_canon.insert(canon.clone(), idx);
                    targets.push(SearchTarget {
                        key: url.clone(),
                        url,
                        tab_id: 0,
                        name,
                        base_name,
                        visible_extension,
                        relative_dir: format_relative_dir(&rel_dir),
                        kind: entry_kind.as_str().to_owned(),
                        is_open_tab: false,
                        is_active_tab,
                        path: Some(path),
                        canon: Some(canon),
                        entry_kind,
                        live_text: None,
                    });
                }
            }
            for (subdir, next_rel) in subdirs.into_iter().rev() {
                stack.push((subdir, next_rel, depth + 1));
            }
        }
    }

    for tab in open_tabs {
        if !tab.file_url.is_empty() {
            let Some(path) = resolve_input_path(&tab.file_url) else {
                continue;
            };
            let canon = canonical_key(&path);
            seen_canons.insert(canon.clone());
            if let Some(&idx) = by_canon.get(&canon) {
                let target = &mut targets[idx];
                target.is_open_tab = true;
                target.tab_id = tab.id;
                if let Some(ref text) = tab.text {
                    target.live_text = Some(normalize_line_endings(text));
                }
            } else {
                let entry_kind = classify_file_kind(&path);
                if matches!(entry_kind, EntryKind::Image | EntryKind::Video) {
                    continue;
                }
                let name = path
                    .file_name()
                    .and_then(|n| n.to_str())
                    .filter(|n| !n.is_empty())
                    .unwrap_or(&tab.title)
                    .to_owned();
                let (base_name, visible_extension) = {
                    let display = parse_file_display_name(&name);
                    (
                        display.base_name.to_owned(),
                        display.visible_extension.to_owned(),
                    )
                };
                let url = path_to_file_url(&path).unwrap_or_else(|| tab.file_url.clone());
                let relative_dir = match (workspace_canon.as_deref(), path.parent()) {
                    (Some(ws), Some(parent)) => {
                        let parent_canon = canonical_key(parent);
                        if let Ok(rel) = parent_canon.strip_prefix(ws) {
                            format_relative_dir(rel)
                        } else {
                            format_external_dir(parent, home_dir)
                        }
                    }
                    (None, Some(parent)) => format_external_dir(parent, home_dir),
                    (_, None) => String::new(),
                };
                let is_active_tab = active_canon.as_ref().is_some_and(|a| a == &canon);
                let idx = targets.len();
                by_canon.insert(canon.clone(), idx);
                targets.push(SearchTarget {
                    key: url.clone(),
                    url,
                    tab_id: tab.id,
                    name,
                    base_name,
                    visible_extension,
                    relative_dir,
                    kind: entry_kind.as_str().to_owned(),
                    is_open_tab: true,
                    is_active_tab,
                    path: Some(path),
                    canon: Some(canon),
                    entry_kind,
                    live_text: tab.text.as_deref().map(normalize_line_endings),
                });
            }
        } else if let Some(ref text) = tab.text {
            let title = if tab.title.is_empty() {
                "Untitled".to_owned()
            } else {
                tab.title.clone()
            };
            let (base_name, visible_extension) = {
                let display = parse_file_display_name(&title);
                (
                    display.base_name.to_owned(),
                    display.visible_extension.to_owned(),
                )
            };
            targets.push(SearchTarget {
                key: format!("tab:{}", tab.id),
                url: String::new(),
                tab_id: tab.id,
                name: title,
                base_name,
                visible_extension,
                relative_dir: String::new(),
                kind: if tab.kind == "canvas" {
                    "canvas".to_owned()
                } else {
                    "markdown".to_owned()
                },
                is_open_tab: true,
                is_active_tab: false,
                path: None,
                canon: None,
                entry_kind: EntryKind::Markdown,
                live_text: Some(normalize_line_endings(text)),
            });
        }
    }

    cache.retain(|path, _| seen_canons.contains(path));
    targets.sort_by(compare_targets);

    let mut response = GlobalSearchResponse {
        scanned_files: targets.len(),
        ..Default::default()
    };
    let mut displayed_matches = 0usize;

    for target in targets {
        let doc_result = if let Some(ref live) = target.live_text {
            compiled.search_text(live, "", MAX_MATCHES_PER_FILE)
        } else if let (Some(ref path), Some(ref canon)) = (&target.path, &target.canon) {
            let Ok(meta) = fs::metadata(path) else {
                continue;
            };
            if !meta.is_file() {
                continue;
            }
            let Some(content) = load_cached_file(cache, path, canon, &meta, target.entry_kind) else {
                continue;
            };
            match content {
                CachedContent::Text(text) => compiled.search_text(text, "", MAX_MATCHES_PER_FILE),
                CachedContent::Canvas(canvas) => {
                    compiled.search_canvas(canvas, MAX_MATCHES_PER_FILE)
                }
                CachedContent::Skip => continue,
            }
        } else {
            continue;
        };

        if doc_result.total_matches == 0 {
            continue;
        }

        response.total_files += 1;
        response.total_matches += doc_result.total_matches;

        if response.groups.len() >= MAX_RESULT_FILES
            || displayed_matches >= MAX_TOTAL_DISPLAYED_MATCHES
        {
            response.truncated = true;
            continue;
        }

        let remaining_budget = MAX_TOTAL_DISPLAYED_MATCHES - displayed_matches;
        let mut matches = doc_result.matches;
        let mut group_truncated = doc_result.truncated;
        if matches.len() > remaining_budget {
            matches.truncate(remaining_budget);
            group_truncated = true;
            response.truncated = true;
        }
        if group_truncated {
            response.truncated = true;
        }
        displayed_matches += matches.len();

        response.groups.push(FileSearchGroup {
            key: target.key,
            url: target.url,
            path: target.path,
            tab_id: target.tab_id,
            name: target.name,
            base_name: target.base_name,
            visible_extension: target.visible_extension,
            relative_dir: target.relative_dir,
            kind: target.kind,
            is_open_tab: target.is_open_tab,
            is_active_tab: target.is_active_tab,
            match_count: doc_result.total_matches,
            truncated: group_truncated,
            matches,
            base_matches: Vec::new(),
            extension_matches: Vec::new(),
        });
    }

    response
}

fn match_display_name_ranges(
    compiled: &CompiledGlobalSearch,
    base_name: &str,
    visible_extension: &str,
) -> (Vec<Range<usize>>, Vec<Range<usize>>) {
    let base_u16_len = base_name.encode_utf16().count();
    let full = if visible_extension.is_empty() {
        Cow::Borrowed(base_name)
    } else {
        Cow::Owned(format!("{base_name}{visible_extension}"))
    };
    let ranges = compiled.find_utf16_ranges(&full);
    if ranges.is_empty() {
        return (Vec::new(), Vec::new());
    }

    let mut base_matches = Vec::new();
    let mut extension_matches = Vec::new();
    for range in ranges {
        if range.start < base_u16_len {
            let end = range.end.min(base_u16_len);
            if range.start < end {
                base_matches.push(range.start..end);
            }
        }
        if range.end > base_u16_len {
            let start = range.start.saturating_sub(base_u16_len);
            let end = range.end - base_u16_len;
            if start < end {
                extension_matches.push(start..end);
            }
        }
    }
    (base_matches, extension_matches)
}

struct MultiSpaceFileTarget {
    key: String,
    url: String,
    tab_id: i32,
    name: String,
    base_name: String,
    visible_extension: String,
    relative_dir: String,
    kind: String,
    is_open_tab: bool,
    is_active_tab: bool,
    path: PathBuf,
    canon: PathBuf,
    entry_kind: EntryKind,
    modified_ms: u64,
    byte_len: u64,
    live_text: Option<String>,
    base_matches: Vec<Range<usize>>,
    extension_matches: Vec<Range<usize>>,
}

impl MultiSpaceFileTarget {
    fn has_name_match(&self) -> bool {
        !self.base_matches.is_empty() || !self.extension_matches.is_empty()
    }
}

#[allow(clippy::too_many_arguments)]
fn execute_multi_space_search<F>(
    cache: &mut HashMap<PathBuf, CachedDiskFile>,
    spaces: &[SpaceSearchInput],
    open_tabs: &[OpenTabSearchInput],
    active_file_path: Option<&Path>,
    query: &str,
    options: SearchOptions,
    file_kinds: &[EntryKind],
    is_cancelled: &F,
) -> MultiSpaceSearchResponse
where
    F: Fn() -> bool,
{
    let started_at = Instant::now();
    let open_space_info = spaces
        .iter()
        .find(|s| s.is_open_space)
        .map(|s| (s.path.clone(), s.name.clone()));

    let compiled = match CompiledGlobalSearch::compile(query, options) {
        Ok(Some(compiled)) => compiled,
        Ok(None) => {
            return MultiSpaceSearchResponse {
                open_space_path: open_space_info.as_ref().map(|(p, _)| p.clone()),
                open_space_name: open_space_info.as_ref().map(|(_, n)| n.clone()),
                ..Default::default()
            };
        }
        Err(error) => {
            return MultiSpaceSearchResponse {
                error: Some(error),
                open_space_path: open_space_info.as_ref().map(|(p, _)| p.clone()),
                open_space_name: open_space_info.as_ref().map(|(_, n)| n.clone()),
                ..Default::default()
            };
        }
    };

    if is_cancelled() {
        return MultiSpaceSearchResponse {
            open_space_path: open_space_info.as_ref().map(|(p, _)| p.clone()),
            open_space_name: open_space_info.as_ref().map(|(_, n)| n.clone()),
            ..Default::default()
        };
    }

    // Order spaces with the open Space strictly first, preserving relative order of others
    // and deduplicating by canonical path.
    let mut ordered_spaces: Vec<(&SpaceSearchInput, PathBuf)> = Vec::with_capacity(spaces.len());
    let mut seen_space_canons: HashSet<PathBuf> = HashSet::new();
    for space in spaces
        .iter()
        .filter(|s| s.is_open_space)
        .chain(spaces.iter().filter(|s| !s.is_open_space))
    {
        let canon = canonical_key(&space.path);
        if seen_space_canons.insert(canon.clone()) {
            ordered_spaces.push((space, canon));
        }
    }

    // Index live unsaved open-tab text by canonical path.
    let mut live_tabs_by_canon: HashMap<PathBuf, (i32, Option<String>)> = HashMap::new();
    for tab in open_tabs {
        if let Some(path) = resolve_input_path(&tab.file_url) {
            let canon = canonical_key(&path);
            let live_text = tab.text.as_deref().map(normalize_line_endings);
            live_tabs_by_canon.insert(canon, (tab.id, live_text));
        }
    }

    let active_canon = active_file_path.map(canonical_key);

    let mut response = MultiSpaceSearchResponse {
        open_space_path: open_space_info.as_ref().map(|(p, _)| p.clone()),
        open_space_name: open_space_info.as_ref().map(|(_, n)| n.clone()),
        ..Default::default()
    };

    let mut total_scanned = 0usize;
    let mut total_displayed_matches = 0usize;

    for (space, space_canon) in ordered_spaces {
        if is_cancelled() {
            return response;
        }
        if total_scanned >= MAX_MULTI_SPACE_SCANNED_FILES
            || started_at.elapsed() >= MAX_MULTI_SPACE_SCAN_DURATION
        {
            response.truncated = true;
            break;
        }
        if !space.path.is_dir() {
            continue;
        }

        let per_space_file_cap = MAX_SCANNED_FILES
            .min(MAX_MULTI_SPACE_SCANNED_FILES.saturating_sub(total_scanned));
        let max_matches_per_file = if space.is_open_space {
            MAX_MATCHES_PER_FILE
        } else {
            MAX_MATCHES_PER_OTHER_SPACE_FILE
        };
        let max_result_files = if space.is_open_space {
            MAX_RESULT_FILES
        } else {
            MAX_RESULT_FILES_PER_OTHER_SPACE
        };

        let mut item_matches: Vec<PathSearchMatch> = Vec::new();
        let mut searchable_targets: Vec<MultiSpaceFileTarget> = Vec::new();
        let mut space_scanned = 0usize;
        let mut space_truncated = false;

        let mut visited_dirs: HashSet<PathBuf> = HashSet::new();
        visited_dirs.insert(space_canon.clone());

        // Breadth-first traversal so Space root and shallow folders are discovered
        // immediately before descending into deeply nested trees.
        let mut queue: VecDeque<(PathBuf, PathBuf, usize)> = VecDeque::new();
        queue.push_back((space.path.clone(), PathBuf::new(), 0));

        while let Some((dir, rel_dir, depth)) = queue.pop_front() {
            if is_cancelled() {
                return response;
            }
            if space_scanned >= per_space_file_cap
                || started_at.elapsed() >= MAX_MULTI_SPACE_SCAN_DURATION
            {
                space_truncated = true;
                break;
            }
            let Ok(read_dir) = fs::read_dir(&dir) else {
                continue;
            };
            let relative_dir = format_relative_dir(&rel_dir);

            for entry in read_dir {
                if is_cancelled() {
                    return response;
                }
                if space_scanned >= per_space_file_cap
                    || started_at.elapsed() >= MAX_MULTI_SPACE_SCAN_DURATION
                {
                    space_truncated = true;
                    break;
                }
                let Ok(entry) = entry else {
                    continue;
                };
                let Ok(name) = entry.file_name().into_string() else {
                    continue;
                };
                if name.starts_with('.') {
                    continue;
                }
                let path = entry.path();
                // Use symlink_metadata to avoid following external symlinks and to
                // read APFS st_flags (SF_DATALESS) without triggering cloud downloads.
                let Ok(meta) = fs::symlink_metadata(&path) else {
                    continue;
                };
                if meta.file_type().is_symlink() {
                    continue;
                }

                if meta.is_dir() {
                    // A file-type filter lists files only, but still descends.
                    let (base_matches, _) = if file_kinds.is_empty() {
                        match_display_name_ranges(&compiled, &name, "")
                    } else {
                        (Vec::new(), Vec::new())
                    };
                    if !base_matches.is_empty() {
                        let url = path_to_file_url(&path).unwrap_or_default();
                        let key = if url.is_empty() {
                            path.to_string_lossy().into_owned()
                        } else {
                            url.clone()
                        };
                        item_matches.push(PathSearchMatch {
                            key,
                            url,
                            path: path.clone(),
                            base_name: name.clone(),
                            name: name.clone(),
                            visible_extension: String::new(),
                            relative_dir: relative_dir.clone(),
                            is_dir: true,
                            kind: EntryKind::Folder,
                            base_matches,
                            extension_matches: Vec::new(),
                        });
                    }

                    if depth < MAX_SCAN_DEPTH {
                        let next_rel = rel_dir.join(&name);
                        let dir_key = space_canon.join(&next_rel);
                        if visited_dirs.insert(dir_key) {
                            queue.push_back((path, next_rel, depth + 1));
                        }
                    }
                } else if meta.is_file() {
                    space_scanned += 1;
                    let entry_kind = classify_file_kind(&path);
                    if !file_kinds.is_empty() && !file_kinds.contains(&entry_kind) {
                        continue;
                    }
                    let (base_name, visible_extension) = {
                        let display = parse_file_display_name(&name);
                        (
                            display.base_name.to_owned(),
                            display.visible_extension.to_owned(),
                        )
                    };
                    let (base_matches, extension_matches) =
                        match_display_name_ranges(&compiled, &base_name, &visible_extension);
                    let url = path_to_file_url(&path).unwrap_or_default();
                    let key = if url.is_empty() {
                        path.to_string_lossy().into_owned()
                    } else {
                        url.clone()
                    };

                    let byte_len = meta.len();
                    let canon = space_canon.join(rel_dir.join(&name));
                    let is_active_tab = active_canon.as_ref().is_some_and(|a| a == &canon);
                    let (is_open_tab, tab_id, live_text) =
                        if let Some((tab_id, live)) = live_tabs_by_canon.get(&canon) {
                            (true, *tab_id, live.clone())
                        } else {
                            (false, 0, None)
                        };

                    // Decide whether we can scan file contents without triggering
                    // blocking cloud downloads or reading binary blobs.
                    let can_scan_content = live_text.is_some()
                        || (!is_dataless_file(&meta)
                            && byte_len <= MAX_FILE_BYTES
                            && match entry_kind {
                                EntryKind::Markdown | EntryKind::Canvas => true,
                                EntryKind::File => is_searchable_plain_text_file(&path, byte_len),
                                EntryKind::Folder | EntryKind::Image | EntryKind::Video => false,
                            });

                    if !can_scan_content {
                        if !base_matches.is_empty() || !extension_matches.is_empty() {
                            item_matches.push(PathSearchMatch {
                                key,
                                url,
                                path,
                                name,
                                base_name,
                                visible_extension,
                                relative_dir: relative_dir.clone(),
                                is_dir: false,
                                kind: entry_kind,
                                base_matches,
                                extension_matches,
                            });
                        }
                        continue;
                    }

                    searchable_targets.push(MultiSpaceFileTarget {
                        key,
                        url,
                        tab_id,
                        name,
                        base_name,
                        visible_extension,
                        relative_dir: relative_dir.clone(),
                        kind: entry_kind.as_str().to_owned(),
                        is_open_tab,
                        is_active_tab,
                        path,
                        canon,
                        entry_kind,
                        modified_ms: file_modified_ms(&meta),
                        byte_len,
                        live_text,
                        base_matches,
                        extension_matches,
                    });
                }
            }
        }

        total_scanned += space_scanned;
        response.scanned_files += space_scanned;

        searchable_targets.sort_by(compare_multi_space_targets);

        let mut content_groups: Vec<FileSearchGroup> = Vec::new();
        let mut space_total_content_matches = 0usize;
        let mut space_total_content_files = 0usize;

        for target in searchable_targets {
            if is_cancelled() {
                return response;
            }
            if started_at.elapsed() >= MAX_MULTI_SPACE_SCAN_DURATION {
                space_truncated = true;
                break;
            }

            let doc_result = if let Some(ref live) = target.live_text {
                compiled.search_text(live, "", max_matches_per_file)
            } else {
                match load_cached_file_with_stat(
                    cache,
                    &target.path,
                    &target.canon,
                    target.modified_ms,
                    target.byte_len,
                    target.entry_kind,
                ) {
                    Some(CachedContent::Text(text)) => {
                        compiled.search_text(text, "", max_matches_per_file)
                    }
                    Some(CachedContent::Canvas(canvas)) => {
                        compiled.search_canvas(canvas, max_matches_per_file)
                    }
                    Some(CachedContent::Skip) | None => Default::default(),
                }
            };

            if doc_result.total_matches == 0 {
                // No content matches; if the filename matched, keep it as a file item match.
                if target.has_name_match() {
                    item_matches.push(PathSearchMatch {
                        key: target.key,
                        url: target.url,
                        path: target.path,
                        name: target.name,
                        base_name: target.base_name,
                        visible_extension: target.visible_extension,
                        relative_dir: target.relative_dir,
                        is_dir: false,
                        kind: target.entry_kind,
                        base_matches: target.base_matches,
                        extension_matches: target.extension_matches,
                    });
                }
                continue;
            }

            space_total_content_files += 1;
            space_total_content_matches += doc_result.total_matches;

            if content_groups.len() >= max_result_files
                || total_displayed_matches >= MAX_TOTAL_DISPLAYED_MATCHES
            {
                space_truncated = true;
                continue;
            }

            let remaining_budget = MAX_TOTAL_DISPLAYED_MATCHES - total_displayed_matches;
            let mut matches = doc_result.matches;
            let mut group_truncated = doc_result.truncated;
            if matches.len() > remaining_budget {
                matches.truncate(remaining_budget);
                group_truncated = true;
                space_truncated = true;
            }
            if group_truncated {
                space_truncated = true;
            }
            total_displayed_matches += matches.len();

            content_groups.push(FileSearchGroup {
                key: target.key,
                url: target.url,
                path: Some(target.path),
                tab_id: target.tab_id,
                name: target.name,
                base_name: target.base_name,
                visible_extension: target.visible_extension,
                relative_dir: target.relative_dir,
                kind: target.kind,
                is_open_tab: target.is_open_tab,
                is_active_tab: target.is_active_tab,
                match_count: doc_result.total_matches,
                truncated: group_truncated,
                matches,
                base_matches: target.base_matches,
                extension_matches: target.extension_matches,
            });
        }

        item_matches.sort_by(compare_path_matches);
        let total_item_matches = item_matches.len();
        if item_matches.len() > MAX_ITEM_MATCHES_PER_SPACE {
            item_matches.truncate(MAX_ITEM_MATCHES_PER_SPACE);
            space_truncated = true;
        }

        if total_item_matches == 0 && space_total_content_matches == 0 {
            continue;
        }

        response.total_item_matches += total_item_matches;
        response.total_content_matches += space_total_content_matches;
        response.total_content_files += space_total_content_files;
        if space_truncated {
            response.truncated = true;
        }

        response.spaces.push(SpaceSearchResult {
            space_path: space.path.clone(),
            space_name: space.name.clone(),
            is_open_space: space.is_open_space,
            item_matches,
            content_groups,
            total_item_matches,
            total_content_matches: space_total_content_matches,
            total_content_files: space_total_content_files,
            scanned_files: space_scanned,
            truncated: space_truncated,
        });
    }

    if cache.len() > MAX_CACHE_ENTRIES {
        cache.clear();
    }

    response
}

fn compare_path_matches(a: &PathSearchMatch, b: &PathSearchMatch) -> Ordering {
    let a_prefix = a.base_matches.first().is_some_and(|r| r.start == 0);
    let b_prefix = b.base_matches.first().is_some_and(|r| r.start == 0);
    let a_exact = a_prefix
        && a.base_matches.len() == 1
        && a.base_matches[0].end == a.base_name.encode_utf16().count();
    let b_exact = b_prefix
        && b.base_matches.len() == 1
        && b.base_matches[0].end == b.base_name.encode_utf16().count();
    let a_depth = if a.relative_dir.is_empty() {
        0
    } else {
        a.relative_dir.matches('/').count() + 1
    };
    let b_depth = if b.relative_dir.is_empty() {
        0
    } else {
        b.relative_dir.matches('/').count() + 1
    };

    b.is_dir
        .cmp(&a.is_dir)
        .then_with(|| b_exact.cmp(&a_exact))
        .then_with(|| b_prefix.cmp(&a_prefix))
        .then_with(|| a_depth.cmp(&b_depth))
        .then_with(|| a.base_name.to_lowercase().cmp(&b.base_name.to_lowercase()))
        .then_with(|| a.name.to_lowercase().cmp(&b.name.to_lowercase()))
        .then_with(|| {
            a.relative_dir
                .to_lowercase()
                .cmp(&b.relative_dir.to_lowercase())
        })
        .then_with(|| a.key.cmp(&b.key))
}

fn compare_multi_space_targets(a: &MultiSpaceFileTarget, b: &MultiSpaceFileTarget) -> Ordering {
    b.is_active_tab
        .cmp(&a.is_active_tab)
        .then_with(|| b.has_name_match().cmp(&a.has_name_match()))
        .then_with(|| {
            a.relative_dir
                .to_lowercase()
                .cmp(&b.relative_dir.to_lowercase())
        })
        .then_with(|| a.base_name.to_lowercase().cmp(&b.base_name.to_lowercase()))
        .then_with(|| a.name.to_lowercase().cmp(&b.name.to_lowercase()))
        .then_with(|| a.key.cmp(&b.key))
}

fn compare_targets(a: &SearchTarget, b: &SearchTarget) -> Ordering {
    b.is_active_tab
        .cmp(&a.is_active_tab)
        .then_with(|| {
            a.relative_dir
                .to_lowercase()
                .cmp(&b.relative_dir.to_lowercase())
        })
        .then_with(|| a.base_name.to_lowercase().cmp(&b.base_name.to_lowercase()))
        .then_with(|| a.name.to_lowercase().cmp(&b.name.to_lowercase()))
        .then_with(|| a.key.cmp(&b.key))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::canvas::{NewCard, Position};

    fn make_temp_dir(label: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!(
            "happynotes-core-search-{label}-{}",
            uuid::Uuid::new_v4().simple()
        ));
        fs::create_dir_all(&dir).unwrap();
        dir
    }

    #[test]
    fn searches_workspace_notes_canvases_and_live_open_tabs() {
        let ws = make_temp_dir("workspace");
        let sub = ws.join("Design");
        let hidden = ws.join(".git");
        fs::create_dir_all(&sub).unwrap();
        fs::create_dir_all(&hidden).unwrap();

        let note_a = ws.join("Alpha.md");
        let note_b = sub.join("Spec.md");
        let canvas_path = sub.join("Board.canvas.json");
        let binary_path = ws.join("Binary.dat");
        let hidden_note = hidden.join("secret.md");

        fs::write(&note_a, "# Alpha\r\nDisk keyword line\r\n").unwrap();
        fs::write(&note_b, "Spec mentions keyword once.\nAnother line.").unwrap();
        fs::write(&binary_path, b"\x00\x01keyword\x00").unwrap();
        fs::write(&hidden_note, "keyword inside hidden dir").unwrap();

        let mut canvas_doc = CanvasDocument::default();
        let card_id = canvas_doc
            .add(Position { x: 0.0, y: 0.0 }, NewCard::Text("Text"))
            .unwrap();
        let mut changes = serde_json::Map::new();
        changes.insert(
            "markdown".into(),
            Value::String("Canvas card with keyword inside".into()),
        );
        canvas_doc.update_text_card(card_id, changes);
        fs::write(&canvas_path, canvas_doc.encode().unwrap()).unwrap();

        let note_a_url = path_to_file_url(&note_a).unwrap();

        let open_tabs = vec![
            OpenTabSearchInput {
                id: 3,
                kind: "note".into(),
                title: "Alpha.md".into(),
                file_url: note_a_url,
                text: Some("# Alpha\nUnsaved keyword one\nUnsaved keyword two".into()),
            },
            OpenTabSearchInput {
                id: 4,
                kind: "note".into(),
                title: "Untitled".into(),
                file_url: String::new(),
                text: Some("Scratchpad keyword".into()),
            },
        ];

        let mut service = SearchService::new();
        let resp = service.search(
            Some(&ws),
            &open_tabs,
            Some(&note_b),
            None,
            "keyword",
            SearchOptions::default(),
        );

        assert_eq!(resp.error, None);
        assert_eq!(resp.total_files, 4);
        assert_eq!(resp.total_matches, 5);
        assert_eq!(resp.groups[0].name, "Spec.md");
        assert!(resp.groups[0].is_active_tab);

        let alpha = resp.groups.iter().find(|g| g.name == "Alpha.md").unwrap();
        assert_eq!(alpha.match_count, 2);
        assert!(alpha.is_open_tab);

        let board = resp
            .groups
            .iter()
            .find(|g| g.name == "Board.canvas.json")
            .unwrap();
        assert_eq!(board.match_count, 1);
        assert_eq!(board.matches[0].card_id, card_id.to_string());

        let _ = fs::remove_dir_all(&ws);
    }

    #[test]
    fn multi_space_search_file_kind_filter_keeps_only_those_kinds_and_drops_folders() {
        let root = make_temp_dir("multi-space-kinds");
        let space = root.join("Studio");
        fs::create_dir_all(space.join("Design")).unwrap();
        fs::write(space.join("Design").join("Design Notes.md"), "Design plan.").unwrap();
        fs::write(space.join("Design Board.canvas.json"), r#"{"nodes":[],"edges":[]}"#).unwrap();
        fs::write(space.join("Design Mockup.png"), b"\x89PNG\r\n\x1a\n").unwrap();
        fs::write(space.join("Design Walkthrough.mp4"), b"\0\0\0\x18ftypmp42").unwrap();
        fs::write(space.join("Design Brief.txt"), "Design brief.").unwrap();

        let inputs = vec![SpaceSearchInput {
            path: space.clone(),
            name: "Studio".into(),
            is_open_space: true,
        }];
        let mut service = SearchService::new();
        let mut names = |kinds: &[EntryKind]| -> Vec<String> {
            let resp = service.search_spaces_cancellable(
                &inputs,
                &[],
                None,
                "design",
                SearchOptions::default(),
                kinds,
                || false,
            );
            let mut names: Vec<String> = resp
                .spaces
                .iter()
                .flat_map(|s| {
                    s.item_matches
                        .iter()
                        .map(|i| i.name.clone())
                        .chain(s.content_groups.iter().map(|g| g.name.clone()))
                })
                .collect();
            names.sort();
            names
        };

        // No filter: the folder, every file, and the plain-text file.
        assert_eq!(
            names(&[]),
            vec![
                "Design",
                "Design Board.canvas.json",
                "Design Brief.txt",
                "Design Mockup.png",
                "Design Notes.md",
                "Design Walkthrough.mp4",
            ]
        );
        // Several kinds at once; folders and other files drop out, but files
        // inside matching-name folders are still found.
        assert_eq!(
            names(&[EntryKind::Markdown, EntryKind::Video]),
            vec!["Design Notes.md", "Design Walkthrough.mp4"]
        );
        assert_eq!(names(&[EntryKind::Canvas]), vec!["Design Board.canvas.json"]);
        assert_eq!(names(&[EntryKind::Image]), vec!["Design Mockup.png"]);

        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn multi_space_search_separates_spaces_prioritizes_open_space_and_matches_folders_files_and_content() {
        let root = make_temp_dir("multi-space");
        let work_space = root.join("Work");
        let personal_space = root.join("Personal");
        let archive_space = root.join("Archive");
        fs::create_dir_all(work_space.join("Design")).unwrap();
        fs::create_dir_all(work_space.join("Assets")).unwrap();
        fs::create_dir_all(personal_space.join("Home Design")).unwrap();
        fs::create_dir_all(&archive_space).unwrap();

        // Work (open Space): folder "Design", image "Design Mockup.png",
        // note matching name + content "Design System.md", content-only note "Roadmap.md".
        let work_image = work_space.join("Assets").join("Design Mockup.png");
        let work_name_and_content = work_space.join("Design System.md");
        let work_content_only = work_space.join("Roadmap.md");
        let work_name_only_note = work_space.join("Design Blank.md");
        fs::write(&work_image, b"\x89PNG\r\n\x1a\n").unwrap();
        fs::write(
            &work_name_and_content,
            "# Design System\nConsistent design spacing.",
        )
        .unwrap();
        fs::write(&work_content_only, "Finalize search design soon.").unwrap();
        fs::write(&work_name_only_note, "Nothing matching in body.").unwrap();

        // Personal (other Space): folder "Home Design", note with content match.
        let personal_note = personal_space.join("Kitchen.md");
        fs::write(&personal_note, "Lighting design ideas.").unwrap();

        // Archive (other Space): no matches at all -> should not appear in response.spaces.
        fs::write(archive_space.join("Old.md"), "Unrelated content.").unwrap();

        // Pass Personal before Work to verify the engine ALWAYS orders the open Space first.
        let inputs = vec![
            SpaceSearchInput {
                path: personal_space.clone(),
                name: "Personal".into(),
                is_open_space: false,
            },
            SpaceSearchInput {
                path: work_space.clone(),
                name: "Work".into(),
                is_open_space: true,
            },
            SpaceSearchInput {
                path: archive_space.clone(),
                name: "Archive".into(),
                is_open_space: false,
            },
        ];

        let mut service = SearchService::new();
        let resp = service.search_spaces(&inputs, &[], None, "design", SearchOptions::default());

        assert_eq!(resp.error, None);
        assert_eq!(resp.open_space_name.as_deref(), Some("Work"));
        assert_eq!(resp.spaces.len(), 2);

        // Open Space is first.
        let open = &resp.spaces[0];
        assert!(open.is_open_space);
        assert_eq!(open.space_name, "Work");

        // Folders appear before name-only files; files with content matches appear once in content_groups.
        let item_names: Vec<&str> = open.item_matches.iter().map(|i| i.name.as_str()).collect();
        assert_eq!(item_names, vec!["Design", "Design Blank.md", "Design Mockup.png"]);
        assert!(open.item_matches[0].is_dir);
        assert_eq!(open.item_matches[0].kind, EntryKind::Folder);
        assert_eq!(open.item_matches[0].base_matches, vec![0..6]);
        assert_eq!(open.item_matches[2].kind, EntryKind::Image);
        assert_eq!(open.item_matches[2].relative_dir, "Assets");

        // Content groups prioritize filename-matched note before content-only note, without duplicating it in item_matches.
        let content_names: Vec<&str> = open
            .content_groups
            .iter()
            .map(|g| g.name.as_str())
            .collect();
        assert_eq!(content_names, vec!["Design System.md", "Roadmap.md"]);
        assert_eq!(open.content_groups[0].base_matches, vec![0..6]);
        assert_eq!(open.content_groups[0].match_count, 2);
        assert!(open.content_groups[1].base_matches.is_empty());
        assert_eq!(open.content_groups[1].match_count, 1);

        // Second Space is Personal, clearly separated.
        let other = &resp.spaces[1];
        assert!(!other.is_open_space);
        assert_eq!(other.space_name, "Personal");
        assert_eq!(other.item_matches.len(), 1);
        assert_eq!(other.item_matches[0].name, "Home Design");
        assert!(other.item_matches[0].is_dir);
        assert_eq!(other.item_matches[0].base_matches, vec![5..11]);
        assert_eq!(other.content_groups.len(), 1);
        assert_eq!(other.content_groups[0].name, "Kitchen.md");

        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn multi_space_search_reports_open_space_even_when_only_other_spaces_match() {
        let root = make_temp_dir("other-only");
        let work_space = root.join("Work");
        let personal_space = root.join("Personal");
        fs::create_dir_all(&work_space).unwrap();
        fs::create_dir_all(&personal_space).unwrap();
        fs::write(work_space.join("Notes.md"), "Quarterly planning").unwrap();
        fs::write(personal_space.join("Passport.md"), "Renewal details").unwrap();

        let inputs = vec![
            SpaceSearchInput {
                path: work_space.clone(),
                name: "Work".into(),
                is_open_space: true,
            },
            SpaceSearchInput {
                path: personal_space.clone(),
                name: "Personal".into(),
                is_open_space: false,
            },
        ];

        let mut service = SearchService::new();
        let resp = service.search_spaces(&inputs, &[], None, "passport", SearchOptions::default());

        assert_eq!(resp.open_space_name.as_deref(), Some("Work"));
        assert_eq!(resp.spaces.len(), 1);
        assert!(!resp.spaces[0].is_open_space);
        assert_eq!(resp.spaces[0].space_name, "Personal");
        assert_eq!(resp.spaces[0].item_matches.len(), 1);
        assert_eq!(resp.spaces[0].item_matches[0].name, "Passport.md");

        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn multi_space_search_skips_binary_content_reads_and_respects_cancellation() {
        let root = make_temp_dir("binary-and-cancel");
        let space = root.join("Studio");
        fs::create_dir_all(&space).unwrap();

        // A PDF file containing the ASCII query text should still match by filename,
        // NOT by reading its binary body.
        fs::write(space.join("Denim Catalog.pdf"), b"%PDF-1.4 denim body text").unwrap();
        fs::write(space.join("Invoice.pdf"), b"%PDF-1.4 denim hidden inside binary").unwrap();
        fs::write(space.join("Notes.md"), "Real denim note match.").unwrap();

        let inputs = vec![SpaceSearchInput {
            path: space.clone(),
            name: "Studio".into(),
            is_open_space: true,
        }];

        let mut service = SearchService::new();
        let resp = service.search_spaces(&inputs, &[], None, "denim", SearchOptions::default());

        assert_eq!(resp.spaces.len(), 1);
        assert_eq!(resp.spaces[0].item_matches.len(), 1);
        assert_eq!(resp.spaces[0].item_matches[0].name, "Denim Catalog.pdf");
        assert_eq!(resp.spaces[0].content_groups.len(), 1);
        assert_eq!(resp.spaces[0].content_groups[0].name, "Notes.md");

        // Pre-cancelled search returns empty immediately without scanning.
        let cancelled = service.search_spaces_cancellable(
            &inputs,
            &[],
            None,
            "denim",
            SearchOptions::default(),
            &[],
            || true,
        );
        assert!(cancelled.spaces.is_empty());
        assert_eq!(cancelled.scanned_files, 0);

        let _ = fs::remove_dir_all(&root);
    }
}
