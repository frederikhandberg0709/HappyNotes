use std::{
    collections::{HashMap, HashSet},
    env, fs,
    ops::Range,
    path::{Path, PathBuf},
    pin::Pin,
    time::UNIX_EPOCH,
};

use cxx_qt::CxxQtType;
use cxx_qt_lib::{QList, QMap, QMapPair_QString_QVariant, QString, QUrl, QVariant};
use notes_core::{search_quick_open, QuickOpenCandidate};
use serde_json::Value;

use crate::local_note::{classify_file_kind, local_path, parse_file_display_name, path_url};

type VariantMap = QMap<QMapPair_QString_QVariant>;

const MAX_INDEXED_FILES: usize = 10_000;
const MAX_SCAN_DEPTH: usize = 24;
const DEFAULT_SEARCH_LIMIT: usize = 50;

#[cxx_qt::bridge]
mod ffi {
    unsafe extern "C++" {
        include!("cxx-qt-lib/qstring.h");
        type QString = cxx_qt_lib::QString;
        include!("cxx-qt-lib/qurl.h");
        type QUrl = cxx_qt_lib::QUrl;
        include!("cxx-qt-lib/qvariant.h");
        type QVariant = cxx_qt_lib::QVariant;
    }

    extern "RustQt" {
        #[qobject]
        #[qml_element]
        #[qproperty(i32, indexed_count, cxx_name = "indexedCount")]
        type QuickOpenController = super::QuickOpenControllerRust;

        #[qinvokable]
        #[cxx_name = "refreshIndex"]
        fn refresh_index(
            self: Pin<&mut QuickOpenController>,
            workspace_url: &QUrl,
            open_tabs_json: &QString,
            recent_files_json: &QString,
            active_tab_id: i32,
            active_file_url: &QString,
        ) -> i32;

        #[qinvokable]
        #[cxx_name = "search"]
        fn search(self: &QuickOpenController, query: &QString, limit: i32) -> QVariant;

        /// Index the files under a local folder path, without tabs or recent files.
        #[qinvokable]
        #[cxx_name = "refreshDirectoryIndex"]
        fn refresh_directory_index(self: Pin<&mut QuickOpenController>, directory: &QString) -> i32;

        /// Search only entries of one file kind (e.g. `"markdown"`), excluding `exclude_url`.
        #[qinvokable]
        #[cxx_name = "searchKind"]
        fn search_kind(
            self: &QuickOpenController,
            query: &QString,
            kind: &QString,
            exclude_url: &QString,
            limit: i32,
        ) -> QVariant;

        #[qinvokable]
        #[cxx_name = "clearIndex"]
        fn clear_index(self: Pin<&mut QuickOpenController>);
    }
}

#[derive(Clone, Debug)]
struct IndexedEntry {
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
    is_recent: bool,
    in_workspace: bool,
    recent_rank: Option<usize>,
    modified_ms: u64,
}

#[derive(Default)]
pub struct QuickOpenControllerRust {
    indexed_count: i32,
    entries: Vec<IndexedEntry>,
    candidates: Vec<QuickOpenCandidate>,
}

#[derive(Debug)]
struct TabInput {
    id: i32,
    kind: String,
    title: String,
    file_url: String,
}

#[derive(Debug)]
struct RecentInput {
    url: String,
    name: String,
    kind: String,
}

impl ffi::QuickOpenController {
    fn refresh_index(
        self: Pin<&mut Self>,
        workspace_url: &QUrl,
        open_tabs_json: &QString,
        recent_files_json: &QString,
        active_tab_id: i32,
        active_file_url: &QString,
    ) -> i32 {
        let workspace_dir = local_path(workspace_url).ok().filter(|p| p.is_dir());
        let open_tabs = parse_tabs_json(&String::from(open_tabs_json));
        let recent_files = parse_recents_json(&String::from(recent_files_json));
        let active_url_str = String::from(active_file_url);

        let entries = build_index(
            workspace_dir.as_deref(),
            &open_tabs,
            &recent_files,
            active_tab_id,
            &active_url_str,
        );
        self.store_index(entries)
    }

    fn refresh_directory_index(self: Pin<&mut Self>, directory: &QString) -> i32 {
        let directory = String::from(directory);
        let root = (!directory.is_empty())
            .then(|| PathBuf::from(directory))
            .filter(|path| path.is_dir());
        let entries = build_index(root.as_deref(), &[], &[], -1, "");
        self.store_index(entries)
    }

    fn store_index(mut self: Pin<&mut Self>, entries: Vec<IndexedEntry>) -> i32 {
        let candidates: Vec<QuickOpenCandidate> = entries.iter().map(to_candidate).collect();
        let count = entries.len().min(i32::MAX as usize) as i32;
        {
            let mut rust = self.as_mut().rust_mut();
            rust.entries = entries;
            rust.candidates = candidates;
        }
        self.as_mut().set_indexed_count(count);
        count
    }

    fn search(&self, query: &QString, limit: i32) -> QVariant {
        let indices: Vec<usize> = (0..self.entries.len()).collect();
        self.search_entries(&indices, &self.candidates, query, limit)
    }

    fn search_kind(
        &self,
        query: &QString,
        kind: &QString,
        exclude_url: &QString,
        limit: i32,
    ) -> QVariant {
        let kind = String::from(kind);
        let excluded = String::from(exclude_url);
        let excluded = (!excluded.is_empty())
            .then(|| local_path(&QUrl::from(&excluded)).ok())
            .flatten()
            .map(|path| canonical_key(&path));
        let indices: Vec<usize> = self
            .entries
            .iter()
            .enumerate()
            .filter(|(_, entry)| entry.kind == kind)
            .filter(|(_, entry)| {
                excluded.as_ref().is_none_or(|excluded| {
                    local_path(&QUrl::from(&entry.url))
                        .map_or(true, |path| canonical_key(&path) != *excluded)
                })
            })
            .map(|(index, _)| index)
            .collect();
        let candidates: Vec<QuickOpenCandidate> =
            indices.iter().map(|&index| self.candidates[index].clone()).collect();
        self.search_entries(&indices, &candidates, query, limit)
    }

    /// Rank `candidates`, whose positions map to `self.entries` through `indices`.
    fn search_entries(
        &self,
        indices: &[usize],
        candidates: &[QuickOpenCandidate],
        query: &QString,
        limit: i32,
    ) -> QVariant {
        let max_results = if limit <= 0 {
            DEFAULT_SEARCH_LIMIT
        } else {
            (limit as usize).min(200)
        };
        let query_str = String::from(query);
        let result = search_quick_open(candidates, &query_str, max_results);

        let items: QList<QVariant> = result
            .matches
            .into_iter()
            .filter_map(|m| {
                let entry = self.entries.get(*indices.get(m.candidate_index)?)?;
                let mut map = VariantMap::default();
                map.insert(QString::from("key"), QVariant::from(&QString::from(&entry.key)));
                map.insert(QString::from("url"), QVariant::from(&QString::from(&entry.url)));
                map.insert(QString::from("tabId"), QVariant::from(&entry.tab_id));
                map.insert(
                    QString::from("name"),
                    QVariant::from(&QString::from(&entry.name)),
                );
                map.insert(
                    QString::from("baseName"),
                    QVariant::from(&QString::from(&entry.base_name)),
                );
                map.insert(
                    QString::from("visibleExtension"),
                    QVariant::from(&QString::from(&entry.visible_extension)),
                );
                map.insert(
                    QString::from("relativeDir"),
                    QVariant::from(&QString::from(&entry.relative_dir)),
                );
                map.insert(
                    QString::from("kind"),
                    QVariant::from(&QString::from(&entry.kind)),
                );
                map.insert(QString::from("isOpenTab"), QVariant::from(&entry.is_open_tab));
                map.insert(
                    QString::from("isActiveTab"),
                    QVariant::from(&entry.is_active_tab),
                );
                map.insert(QString::from("isRecent"), QVariant::from(&entry.is_recent));
                map.insert(
                    QString::from("inWorkspace"),
                    QVariant::from(&entry.in_workspace),
                );
                map.insert(
                    QString::from("baseMatches"),
                    QVariant::from(&encode_ranges(&m.base_matches)),
                );
                map.insert(
                    QString::from("extMatches"),
                    QVariant::from(&encode_ranges(&m.extension_matches)),
                );
                map.insert(
                    QString::from("dirMatches"),
                    QVariant::from(&encode_ranges(&m.dir_matches)),
                );
                Some(QVariant::from(&map))
            })
            .collect();

        let total_matches = result.total_matches.min(i32::MAX as usize) as i32;
        let mut response = VariantMap::default();
        response.insert(QString::from("items"), QVariant::from(&items));
        response.insert(QString::from("totalMatches"), QVariant::from(&total_matches));
        QVariant::from(&response)
    }

    fn clear_index(mut self: Pin<&mut Self>) {
        {
            let mut rust = self.as_mut().rust_mut();
            rust.entries.clear();
            rust.candidates.clear();
        }
        self.as_mut().set_indexed_count(0);
    }
}

fn encode_ranges(ranges: &[Range<usize>]) -> QList<QVariant> {
    let mut out = QList::<QVariant>::default();
    for range in ranges {
        let start = range.start.min(i32::MAX as usize) as i32;
        let end = range.end.min(i32::MAX as usize) as i32;
        out.append(QVariant::from(&start));
        out.append(QVariant::from(&end));
    }
    out
}

fn to_candidate(entry: &IndexedEntry) -> QuickOpenCandidate {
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

fn parse_tabs_json(raw: &str) -> Vec<TabInput> {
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
            Some(TabInput {
                id,
                kind,
                title,
                file_url,
            })
        })
        .collect()
}

fn parse_recents_json(raw: &str) -> Vec<RecentInput> {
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
            Some(RecentInput { url, name, kind })
        })
        .collect()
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

fn format_external_dir(parent: &Path) -> String {
    let home = env::var_os("HOME")
        .or_else(|| env::var_os("USERPROFILE"))
        .map(PathBuf::from);
    if let Some(home_dir) = home {
        if let Ok(stripped) = parent.strip_prefix(&home_dir) {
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
    entries: &mut Vec<IndexedEntry>,
    by_path: &mut HashMap<PathBuf, usize>,
    workspace_canon: Option<&Path>,
    url_str: &str,
    fallback_name: &str,
    fallback_kind: &str,
) -> Option<usize> {
    if url_str.is_empty() {
        return None;
    }
    let path = local_path(&QUrl::from(url_str)).ok()?;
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
    let url = path_url(&path)
        .map(|q| String::from(&q))
        .unwrap_or_else(|| url_str.to_owned());
    let (relative_dir, in_workspace) = match (workspace_canon, path.parent()) {
        (Some(ws), Some(parent)) => {
            let parent_canon = canonical_key(parent);
            if let Ok(rel) = parent_canon.strip_prefix(ws) {
                (format_relative_dir(rel), true)
            } else {
                (format_external_dir(parent), false)
            }
        }
        (None, Some(parent)) => (format_external_dir(parent), false),
        (_, None) => (String::new(), false),
    };
    let kind = map_tab_kind(fallback_kind, Some(&path));
    let idx = entries.len();
    by_path.insert(canon, idx);
    entries.push(IndexedEntry {
        key: url.clone(),
        url,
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

fn build_index(
    workspace_dir: Option<&Path>,
    open_tabs: &[TabInput],
    recent_files: &[RecentInput],
    active_tab_id: i32,
    active_file_url: &str,
) -> Vec<IndexedEntry> {
    let mut entries: Vec<IndexedEntry> = Vec::new();
    let mut by_path: HashMap<PathBuf, usize> = HashMap::new();

    let workspace_canon = workspace_dir.map(canonical_key);

    // 1. Recursively index workspace files.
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
                    let Some(url_qstr) = path_url(&path) else {
                        continue;
                    };
                    let url = String::from(&url_qstr);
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
                    entries.push(IndexedEntry {
                        key: url.clone(),
                        url,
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

    let active_canon = if active_file_url.is_empty() {
        None
    } else {
        local_path(&QUrl::from(active_file_url))
            .ok()
            .map(|p| canonical_key(&p))
    };

    // 2. Merge recent files with recency ranks.
    for (rank, recent) in recent_files.iter().enumerate() {
        if let Some(idx) = ensure_file_entry(
            &mut entries,
            &mut by_path,
            workspace_canon.as_deref(),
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

    // 3. Merge open tabs (both file-backed and untitled note tabs).
    for tab in open_tabs {
        if !tab.file_url.is_empty() {
            if let Some(idx) = ensure_file_entry(
                &mut entries,
                &mut by_path,
                workspace_canon.as_deref(),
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
            entries.push(IndexedEntry {
                key: format!("tab:{}", tab.id),
                url: String::new(),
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

    // Mark active file even if `active_tab_id` wasn't matched.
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
    use std::time::{SystemTime, UNIX_EPOCH};

    fn make_temp_workspace(label: &str) -> PathBuf {
        let nanos = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let dir = env::temp_dir().join(format!("happynotes-quick-open-{label}-{nanos}"));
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

        let root_url = String::from(&path_url(&root_note).unwrap());
        let nested_url = String::from(&path_url(&nested_canvas).unwrap());
        let ext_url = String::from(&path_url(&ext_note).unwrap());

        let tabs = vec![
            TabInput {
                id: 7,
                kind: "note".into(),
                title: "Welcome.md".into(),
                file_url: root_url.clone(),
            },
            TabInput {
                id: 9,
                kind: "note".into(),
                title: "Untitled".into(),
                file_url: String::new(),
            },
        ];
        let recents = vec![
            RecentInput {
                url: nested_url.clone(),
                name: "Roadmap.canvas.json".into(),
                kind: "canvas".into(),
            },
            RecentInput {
                url: ext_url.clone(),
                name: "Scratchpad.md".into(),
                kind: "markdown".into(),
            },
        ];

        let entries = build_index(Some(&ws), &tabs, &recents, 7, &root_url);
        let names: HashSet<&str> = entries.iter().map(|e| e.name.as_str()).collect();
        assert!(names.contains("Welcome.md"));
        assert!(names.contains("Roadmap.canvas.json"));
        assert!(names.contains("Scratchpad.md"));
        assert!(names.contains("Untitled"));
        assert!(!names.contains(".DS_Store"));
        assert!(!names.contains("HEAD"));
        assert_eq!(entries.len(), 4);

        let welcome = entries.iter().find(|e| e.name == "Welcome.md").unwrap();
        assert!(welcome.is_open_tab);
        assert!(welcome.is_active_tab);
        assert_eq!(welcome.tab_id, 7);
        assert_eq!(welcome.relative_dir, "");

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

        let scratch = entries.iter().find(|e| e.name == "Scratchpad.md").unwrap();
        assert!(!scratch.in_workspace);
        assert!(scratch.is_recent);
        assert_eq!(scratch.recent_rank, Some(1));

        let _ = fs::remove_dir_all(&ws);
        let _ = fs::remove_dir_all(&ext_dir);
    }
}
