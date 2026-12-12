//! Workspace-wide text and canvas search with an in-memory file cache and
//! live open-tab overlay merging.

use std::{
    cmp::Ordering,
    collections::{HashMap, HashSet},
    fs,
    path::{Path, PathBuf},
    time::UNIX_EPOCH,
};

use serde_json::Value;

use crate::{
    canvas::CanvasDocument,
    normalize_line_endings,
    workspace::{classify_file_kind, parse_file_display_name, parse_file_url, path_to_file_url, EntryKind},
    CompiledGlobalSearch, GlobalSearchLineMatch, SearchOptions,
};

const MAX_SCANNED_FILES: usize = 5_000;
const MAX_SCAN_DEPTH: usize = 24;
const MAX_FILE_BYTES: u64 = 4 * 1024 * 1024;
const MAX_MATCHES_PER_FILE: usize = 50;
const MAX_RESULT_FILES: usize = 200;
const MAX_TOTAL_DISPLAYED_MATCHES: usize = 1_000;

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

fn load_cached_file<'a>(
    cache: &'a mut HashMap<PathBuf, CachedDiskFile>,
    path: &Path,
    canon: &Path,
    meta: &fs::Metadata,
    kind: EntryKind,
) -> Option<&'a CachedContent> {
    if matches!(kind, EntryKind::Folder | EntryKind::Image | EntryKind::Video)
        || meta.len() > MAX_FILE_BYTES
    {
        return None;
    }
    let modified_ms = file_modified_ms(meta);
    let byte_len = meta.len();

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
        });
    }

    response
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
}
