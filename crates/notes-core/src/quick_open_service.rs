//! Workspace file discovery, open-tab/recent merging, and fuzzy ranking
//! orchestration over [`crate::quick_open`].

use std::{
    collections::{HashMap, HashSet},
    fs,
    ops::Range,
    path::{Path, PathBuf},
    time::UNIX_EPOCH,
};

use serde_json::Value;

use crate::{
    search_quick_open,
    workspace::{classify_file_kind, parse_file_display_name, parse_file_url, path_to_file_url},
    QuickOpenCandidate,
};

const MAX_INDEXED_FILES: usize = 10_000;
const MAX_SCAN_DEPTH: usize = 24;
pub const DEFAULT_QUICK_OPEN_LIMIT: usize = 50;

#[derive(Clone, Debug)]
pub struct QuickOpenIndexedEntry {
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
    pub is_recent: bool,
    pub in_workspace: bool,
    pub recent_rank: Option<usize>,
    pub modified_ms: u64,
}

#[derive(Debug, Clone)]
pub struct QuickOpenTabInput {
    pub id: i32,
    pub kind: String,
    pub title: String,
    pub file_url: String,
}

#[derive(Debug, Clone)]
pub struct QuickOpenRecentInput {
    pub url: String,
    pub name: String,
    pub kind: String,
}

#[derive(Debug, Clone)]
pub struct QuickOpenHit {
    pub entry: QuickOpenIndexedEntry,
    pub base_matches: Vec<Range<usize>>,
    pub extension_matches: Vec<Range<usize>>,
    pub dir_matches: Vec<Range<usize>>,
}

#[derive(Debug, Default, Clone)]
pub struct QuickOpenResponse {
    pub items: Vec<QuickOpenHit>,
    pub total_matches: usize,
}

/// Stateful workspace quick-open indexer and fuzzy matcher.
#[derive(Default)]
pub struct QuickOpenService {
    entries: Vec<QuickOpenIndexedEntry>,
    candidates: Vec<QuickOpenCandidate>,
}

impl QuickOpenService {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn indexed_count(&self) -> usize {
        self.entries.len()
    }

    pub fn entries(&self) -> &[QuickOpenIndexedEntry] {
        &self.entries
    }

    pub fn clear_index(&mut self) {
        self.entries.clear();
        self.candidates.clear();
    }

    pub fn refresh_index(
        &mut self,
        workspace_dir: Option<&Path>,
        open_tabs: &[QuickOpenTabInput],
        recent_files: &[QuickOpenRecentInput],
        active_tab_id: i32,
        active_file_path: Option<&Path>,
        home_dir: Option<&Path>,
    ) -> usize {
        let entries = build_index(
            workspace_dir,
            open_tabs,
            recent_files,
            active_tab_id,
            active_file_path,
            home_dir,
        );
        self.store_index(entries)
    }

    pub fn refresh_directory_index(&mut self, directory: Option<&Path>) -> usize {
        let root = directory.filter(|path| path.is_dir());
        let entries = build_index(root, &[], &[], -1, None, None);
        self.store_index(entries)
    }

    fn store_index(&mut self, entries: Vec<QuickOpenIndexedEntry>) -> usize {
        self.candidates = entries.iter().map(to_candidate).collect();
        self.entries = entries;
        self.entries.len()
    }

    pub fn search(&self, query: &str, limit: usize) -> QuickOpenResponse {
        let indices: Vec<usize> = (0..self.entries.len()).collect();
        self.search_entries(&indices, &self.candidates, query, limit)
    }

    pub fn search_kind(
        &self,
        query: &str,
        kind: &str,
        exclude_path: Option<&Path>,
        limit: usize,
    ) -> QuickOpenResponse {
        let excluded = exclude_path.map(canonical_key);
        let indices: Vec<usize> = self
            .entries
            .iter()
            .enumerate()
            .filter(|(_, entry)| entry.kind == kind)
            .filter(|(_, entry)| {
                excluded.as_ref().is_none_or(|excluded| {
                    entry
                        .path
                        .as_deref()
                        .map_or(true, |path| canonical_key(path) != *excluded)
                })
            })
            .map(|(index, _)| index)
            .collect();
        let candidates: Vec<QuickOpenCandidate> = indices
            .iter()
            .map(|&index| self.candidates[index].clone())
            .collect();
        self.search_entries(&indices, &candidates, query, limit)
    }

    fn search_entries(
        &self,
        indices: &[usize],
        candidates: &[QuickOpenCandidate],
        query: &str,
        limit: usize,
    ) -> QuickOpenResponse {
        let max_results = if limit == 0 {
            DEFAULT_QUICK_OPEN_LIMIT
        } else {
            limit.min(200)
        };
        let result = search_quick_open(candidates, query, max_results);
        let items = result
            .matches
            .into_iter()
            .filter_map(|m| {
                let entry = self.entries.get(*indices.get(m.candidate_index)?)?.clone();
                Some(QuickOpenHit {
                    entry,
                    base_matches: m.base_matches,
                    extension_matches: m.extension_matches,
                    dir_matches: m.dir_matches,
                })
            })
            .collect();
        QuickOpenResponse {
            items,
            total_matches: result.total_matches,
        }
    }
}

pub fn parse_quick_open_tabs_json(raw: &str) -> Vec<QuickOpenTabInput> {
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
            if kind == "empty" {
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
            Some(QuickOpenTabInput {
                id,
                kind,
                title,
                file_url,
            })
        })
        .collect()
}

pub fn parse_quick_open_recents_json(raw: &str) -> Vec<QuickOpenRecentInput> {
    let Ok(Value::Array(items)) = serde_json::from_str::<Value>(raw) else {
        return Vec::new();
    };
    items
        .into_iter()
        .filter_map(|item| {
            let obj = item.as_object()?;
            let url = obj.get("url").and_then(Value::as_str)?.to_owned();
            if url.is_empty() {
                return None;
            }
            let name = obj
                .get("name")
                .and_then(Value::as_str)
                .unwrap_or("")
                .to_owned();
            let kind = obj
                .get("kind")
                .and_then(Value::as_str)
                .unwrap_or("file")
                .to_owned();
            Some(QuickOpenRecentInput { url, name, kind })
        })
        .collect()
}

fn to_candidate(entry: &QuickOpenIndexedEntry) -> QuickOpenCandidate {
    QuickOpenCandidate {
        id: entry.key.clone(),
        base_name: entry.base_name.clone(),
        visible_extension: entry.visible_extension.clone(),
        relative_dir: entry.relative_dir.clone(),
        recent_rank: entry.recent_rank,
        is_open_tab: entry.is_open_tab,
        is_active_tab: entry.is_active_tab,
        modified_ms: entry.modified_ms,
    }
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

fn map_tab_kind(kind: &str, path: Option<&Path>) -> String {
    if let Some(path) = path {
        return classify_file_kind(path).as_str().to_owned();
    }
    match kind {
        "note" | "markdown" => "markdown".to_owned(),
        "canvas" => "canvas".to_owned(),
        "image" => "image".to_owned(),
        "video" => "video".to_owned(),
        _ => "file".to_owned(),
    }
}

fn ensure_file_entry(
    entries: &mut Vec<QuickOpenIndexedEntry>,
    by_path: &mut HashMap<PathBuf, usize>,
    workspace_canon: Option<&Path>,
    home_dir: Option<&Path>,
    url_str: &str,
    fallback_name: &str,
    fallback_kind: &str,
) -> Option<usize> {
    if url_str.is_empty() {
        return None;
    }
    let path = resolve_input_path(url_str)?;
    let canon = canonical_key(&path);
    if let Some(&idx) = by_path.get(&canon) {
        return Some(idx);
    }
    let meta = fs::metadata(&path).ok()?;
    if !meta.is_file() {
        return None;
    }
    let name = path
        .file_name()
        .and_then(|n| n.to_str())
        .filter(|n| !n.is_empty())
        .unwrap_or(fallback_name)
        .to_owned();
    let (base_name, visible_extension) = {
        let display = parse_file_display_name(&name);
        (
            display.base_name.to_owned(),
            display.visible_extension.to_owned(),
        )
    };
    let url = path_to_file_url(&path).unwrap_or_else(|| url_str.to_owned());
    let (relative_dir, in_workspace) = match (workspace_canon, path.parent()) {
        (Some(ws), Some(parent)) => {
            let parent_canon = canonical_key(parent);
            if let Ok(rel) = parent_canon.strip_prefix(ws) {
                (format_relative_dir(rel), true)
            } else {
                (format_external_dir(parent, home_dir), false)
            }
        }
        (None, Some(parent)) => (format_external_dir(parent, home_dir), false),
        (_, None) => (String::new(), false),
    };
    let kind = map_tab_kind(fallback_kind, Some(&path));
    let idx = entries.len();
    by_path.insert(canon, idx);
    entries.push(QuickOpenIndexedEntry {
        key: url.clone(),
        url,
        path: Some(path),
        tab_id: 0,
        name,
        base_name,
        visible_extension,
        relative_dir,
        kind,
        is_open_tab: false,
        is_active_tab: false,
        is_recent: false,
        in_workspace,
        recent_rank: None,
        modified_ms: file_modified_ms(&meta),
    });
    Some(idx)
}

pub fn build_index(
    workspace_dir: Option<&Path>,
    open_tabs: &[QuickOpenTabInput],
    recent_files: &[QuickOpenRecentInput],
    active_tab_id: i32,
    active_file_path: Option<&Path>,
    home_dir: Option<&Path>,
) -> Vec<QuickOpenIndexedEntry> {
    let mut entries: Vec<QuickOpenIndexedEntry> = Vec::new();
    let mut by_path: HashMap<PathBuf, usize> = HashMap::new();

    let workspace_canon = workspace_dir.map(canonical_key);

    if let Some(root) = workspace_dir {
        let mut visited_dirs: HashSet<PathBuf> = HashSet::new();
        visited_dirs.insert(canonical_key(root));

        let mut stack: Vec<(PathBuf, PathBuf, usize)> = vec![(root.to_path_buf(), PathBuf::new(), 0)];
        while let Some((dir, rel_dir, depth)) = stack.pop() {
            if entries.len() >= MAX_INDEXED_FILES {
                break;
            }
            let Ok(read_dir) = fs::read_dir(&dir) else {
                continue;
            };
            let mut subdirs: Vec<(PathBuf, PathBuf)> = Vec::new();
            for entry in read_dir {
                if entries.len() >= MAX_INDEXED_FILES {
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
                    let Some(url) = path_to_file_url(&path) else {
                        continue;
                    };
                    let (base_name, visible_extension) = {
                        let display = parse_file_display_name(&name);
                        (
                            display.base_name.to_owned(),
                            display.visible_extension.to_owned(),
                        )
                    };
                    let kind = classify_file_kind(&path).as_str().to_owned();
                    let rel_dir_str = format_relative_dir(&rel_dir);
                    let canon = canonical_key(&path);
                    let idx = entries.len();
                    by_path.insert(canon, idx);
                    entries.push(QuickOpenIndexedEntry {
                        key: url.clone(),
                        url,
                        path: Some(path),
                        tab_id: 0,
                        name,
                        base_name,
                        visible_extension,
                        relative_dir: rel_dir_str,
                        kind,
                        is_open_tab: false,
                        is_active_tab: false,
                        is_recent: false,
                        in_workspace: true,
                        recent_rank: None,
                        modified_ms: file_modified_ms(&meta),
                    });
                }
            }
            for (subdir, next_rel) in subdirs.into_iter().rev() {
                stack.push((subdir, next_rel, depth + 1));
            }
        }
    }

    let active_canon = active_file_path.map(canonical_key);

    for (rank, recent) in recent_files.iter().enumerate() {
        if let Some(idx) = ensure_file_entry(
            &mut entries,
            &mut by_path,
            workspace_canon.as_deref(),
            home_dir,
            &recent.url,
            &recent.name,
            &recent.kind,
        ) {
            let entry = &mut entries[idx];
            entry.is_recent = true;
            if entry.recent_rank.is_none() {
                entry.recent_rank = Some(rank);
            }
        }
    }

    for tab in open_tabs {
        if !tab.file_url.is_empty() {
            if let Some(idx) = ensure_file_entry(
                &mut entries,
                &mut by_path,
                workspace_canon.as_deref(),
                home_dir,
                &tab.file_url,
                &tab.title,
                &tab.kind,
            ) {
                let entry = &mut entries[idx];
                entry.is_open_tab = true;
                entry.tab_id = tab.id;
                if tab.id == active_tab_id {
                    entry.is_active_tab = true;
                }
            }
        } else {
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
            entries.push(QuickOpenIndexedEntry {
                key: format!("tab:{}", tab.id),
                url: String::new(),
                path: None,
                tab_id: tab.id,
                name: title,
                base_name,
                visible_extension,
                relative_dir: String::new(),
                kind: map_tab_kind(&tab.kind, None),
                is_open_tab: true,
                is_active_tab: tab.id == active_tab_id,
                is_recent: false,
                in_workspace: false,
                recent_rank: None,
                modified_ms: 0,
            });
        }
    }

    if let Some(canon) = active_canon {
        if let Some(&idx) = by_path.get(&canon) {
            entries[idx].is_active_tab = true;
        }
    }

    entries
}

#[cfg(test)]
mod tests {
    use super::*;

    fn make_temp_workspace(label: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!(
            "happynotes-core-quick-open-{label}-{}",
            uuid::Uuid::new_v4().simple()
        ));
        fs::create_dir_all(&dir).unwrap();
        dir
    }

    #[test]
    fn scans_workspace_recursively_skips_hidden_and_merges_tabs_and_recents() {
        let ws = make_temp_workspace("scan");
        let sub = ws.join("Projects").join("2026");
        let hidden_dir = ws.join(".git");
        fs::create_dir_all(&sub).unwrap();
        fs::create_dir_all(&hidden_dir).unwrap();

        let root_note = ws.join("Welcome.md");
        let nested_canvas = sub.join("Roadmap.canvas.json");
        let hidden_file = ws.join(".DS_Store");
        let hidden_nested = hidden_dir.join("HEAD");
        fs::write(&root_note, "# Welcome").unwrap();
        fs::write(&nested_canvas, "{}").unwrap();
        fs::write(&hidden_file, "x").unwrap();
        fs::write(&hidden_nested, "ref").unwrap();

        let ext_dir = make_temp_workspace("external");
        let ext_note = ext_dir.join("Scratchpad.md");
        fs::write(&ext_note, "external").unwrap();

        let root_url = path_to_file_url(&root_note).unwrap();
        let nested_url = path_to_file_url(&nested_canvas).unwrap();
        let ext_url = path_to_file_url(&ext_note).unwrap();

        let tabs = vec![
            QuickOpenTabInput {
                id: 7,
                kind: "note".into(),
                title: "Welcome.md".into(),
                file_url: root_url,
            },
            QuickOpenTabInput {
                id: 9,
                kind: "note".into(),
                title: "Untitled".into(),
                file_url: String::new(),
            },
        ];
        let recents = vec![
            QuickOpenRecentInput {
                url: nested_url,
                name: "Roadmap.canvas.json".into(),
                kind: "canvas".into(),
            },
            QuickOpenRecentInput {
                url: ext_url,
                name: "Scratchpad.md".into(),
                kind: "markdown".into(),
            },
        ];

        let mut service = QuickOpenService::new();
        let count = service.refresh_index(Some(&ws), &tabs, &recents, 7, Some(&root_note), None);
        assert_eq!(count, 4);

        let entries = service.entries();
        let names: HashSet<&str> = entries.iter().map(|e| e.name.as_str()).collect();
        assert!(names.contains("Welcome.md"));
        assert!(names.contains("Roadmap.canvas.json"));
        assert!(names.contains("Scratchpad.md"));
        assert!(names.contains("Untitled"));
        assert!(!names.contains(".DS_Store"));
        assert!(!names.contains("HEAD"));

        let welcome = entries.iter().find(|e| e.name == "Welcome.md").unwrap();
        assert!(welcome.is_open_tab);
        assert!(welcome.is_active_tab);
        assert_eq!(welcome.tab_id, 7);

        let roadmap = entries
            .iter()
            .find(|e| e.name == "Roadmap.canvas.json")
            .unwrap();
        assert_eq!(roadmap.base_name, "Roadmap");
        assert_eq!(roadmap.visible_extension, ".canvas");
        assert_eq!(roadmap.relative_dir, "Projects/2026");
        assert_eq!(roadmap.kind, "canvas");
        assert!(roadmap.is_recent);
        assert_eq!(roadmap.recent_rank, Some(0));

        let hits = service.search("roadmap", 10);
        assert_eq!(hits.total_matches, 1);
        assert_eq!(hits.items[0].entry.name, "Roadmap.canvas.json");

        let _ = fs::remove_dir_all(&ws);
        let _ = fs::remove_dir_all(&ext_dir);
    }
}
