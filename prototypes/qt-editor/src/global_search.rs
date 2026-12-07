use std::{
    cmp::Ordering,
    collections::{HashMap, HashSet},
    env, fs,
    path::{Path, PathBuf},
    pin::Pin,
    time::UNIX_EPOCH,
};

use cxx_qt::CxxQtType;
use cxx_qt_lib::{QList, QMap, QMapPair_QString_QVariant, QString, QUrl, QVariant};
use notes_core::{
    canvas::CanvasDocument, normalize_line_endings, CompiledGlobalSearch, GlobalSearchLineMatch,
    SearchOptions,
};
use serde_json::Value;

use crate::local_note::{
    classify_file_kind, local_path, parse_file_display_name, path_url, EntryKind,
};

type VariantMap = QMap<QMapPair_QString_QVariant>;

const MAX_SCANNED_FILES: usize = 5_000;
const MAX_SCAN_DEPTH: usize = 24;
const MAX_FILE_BYTES: u64 = 4 * 1024 * 1024;
const MAX_MATCHES_PER_FILE: usize = 50;
const MAX_RESULT_FILES: usize = 200;
const MAX_TOTAL_DISPLAYED_MATCHES: usize = 1_000;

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
        type GlobalSearchController = super::GlobalSearchControllerRust;

        #[qinvokable]
        #[cxx_name = "search"]
        fn search(
            self: Pin<&mut GlobalSearchController>,
            workspace_url: &QUrl,
            open_tabs_json: &QString,
            active_file_url: &QString,
            query: &QString,
            case_sensitive: bool,
            whole_word: bool,
            use_regex: bool,
        ) -> QVariant;

        #[qinvokable]
        #[cxx_name = "clearCache"]
        fn clear_cache(self: Pin<&mut GlobalSearchController>);
    }
}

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

#[derive(Default)]
pub struct GlobalSearchControllerRust {
    cache: HashMap<PathBuf, CachedDiskFile>,
}

#[derive(Debug, Clone)]
struct OpenTabInput {
    id: i32,
    kind: String,
    title: String,
    file_url: String,
    text: Option<String>,
}

#[derive(Debug)]
struct FileSearchGroup {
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
    match_count: usize,
    truncated: bool,
    matches: Vec<GlobalSearchLineMatch>,
}

#[derive(Debug, Default)]
struct GlobalSearchResponse {
    error: Option<String>,
    total_matches: usize,
    total_files: usize,
    scanned_files: usize,
    truncated: bool,
    groups: Vec<FileSearchGroup>,
}

impl ffi::GlobalSearchController {
    #[allow(clippy::too_many_arguments)]
    fn search(
        mut self: Pin<&mut Self>,
        workspace_url: &QUrl,
        open_tabs_json: &QString,
        active_file_url: &QString,
        query: &QString,
        case_sensitive: bool,
        whole_word: bool,
        use_regex: bool,
    ) -> QVariant {
        let workspace_dir = local_path(workspace_url).ok().filter(|p| p.is_dir());
        let open_tabs = parse_open_tabs_json(&String::from(open_tabs_json));
        let active_url_str = String::from(active_file_url);
        let query_str = String::from(query);
        let options = SearchOptions {
            case_sensitive,
            whole_word,
            use_regex,
        };

        let response = {
            let mut rust = self.as_mut().rust_mut();
            execute_global_search(
                &mut rust.cache,
                workspace_dir.as_deref(),
                &open_tabs,
                &active_url_str,
                &query_str,
                options,
            )
        };

        encode_response(&response)
    }

    fn clear_cache(mut self: Pin<&mut Self>) {
        self.as_mut().rust_mut().cache.clear();
    }
}

fn encode_response(resp: &GlobalSearchResponse) -> QVariant {
    let groups: QList<QVariant> = resp
        .groups
        .iter()
        .map(|g| {
            let matches: QList<QVariant> = g
                .matches
                .iter()
                .map(|m| {
                    let line_number = m.line_number.min(i32::MAX as usize) as i32;
                    let utf16_start = m.utf16_start.min(i32::MAX as usize) as i32;
                    let utf16_end = m.utf16_end.min(i32::MAX as usize) as i32;
                    let highlight_start = m.highlight_start.min(i32::MAX as usize) as i32;
                    let highlight_end = m.highlight_end.min(i32::MAX as usize) as i32;
                    let mut m_map = VariantMap::default();
                    m_map.insert(QString::from("lineNumber"), QVariant::from(&line_number));
                    m_map.insert(QString::from("utf16Start"), QVariant::from(&utf16_start));
                    m_map.insert(QString::from("utf16End"), QVariant::from(&utf16_end));
                    m_map.insert(
                        QString::from("snippet"),
                        QVariant::from(&QString::from(&m.snippet)),
                    );
                    m_map.insert(
                        QString::from("highlightStart"),
                        QVariant::from(&highlight_start),
                    );
                    m_map.insert(
                        QString::from("highlightEnd"),
                        QVariant::from(&highlight_end),
                    );
                    m_map.insert(
                        QString::from("cardId"),
                        QVariant::from(&QString::from(&m.card_id)),
                    );
                    QVariant::from(&m_map)
                })
                .collect();

            let match_count = g.match_count.min(i32::MAX as usize) as i32;
            let mut g_map = VariantMap::default();
            g_map.insert(QString::from("key"), QVariant::from(&QString::from(&g.key)));
            g_map.insert(QString::from("url"), QVariant::from(&QString::from(&g.url)));
            g_map.insert(QString::from("tabId"), QVariant::from(&g.tab_id));
            g_map.insert(QString::from("name"), QVariant::from(&QString::from(&g.name)));
            g_map.insert(
                QString::from("baseName"),
                QVariant::from(&QString::from(&g.base_name)),
            );
            g_map.insert(
                QString::from("visibleExtension"),
                QVariant::from(&QString::from(&g.visible_extension)),
            );
            g_map.insert(
                QString::from("relativeDir"),
                QVariant::from(&QString::from(&g.relative_dir)),
            );
            g_map.insert(QString::from("kind"), QVariant::from(&QString::from(&g.kind)));
            g_map.insert(QString::from("isOpenTab"), QVariant::from(&g.is_open_tab));
            g_map.insert(QString::from("isActiveTab"), QVariant::from(&g.is_active_tab));
            g_map.insert(QString::from("matchCount"), QVariant::from(&match_count));
            g_map.insert(QString::from("truncated"), QVariant::from(&g.truncated));
            g_map.insert(QString::from("matches"), QVariant::from(&matches));
            QVariant::from(&g_map)
        })
        .collect();

    let total_matches = resp.total_matches.min(i32::MAX as usize) as i32;
    let total_files = resp.total_files.min(i32::MAX as usize) as i32;
    let scanned_files = resp.scanned_files.min(i32::MAX as usize) as i32;
    let error = resp.error.as_deref().unwrap_or("");

    let mut out = VariantMap::default();
    out.insert(QString::from("error"), QVariant::from(&QString::from(error)));
    out.insert(QString::from("totalMatches"), QVariant::from(&total_matches));
    out.insert(QString::from("totalFiles"), QVariant::from(&total_files));
    out.insert(QString::from("scannedFiles"), QVariant::from(&scanned_files));
    out.insert(QString::from("truncated"), QVariant::from(&resp.truncated));
    out.insert(QString::from("groups"), QVariant::from(&groups));
    QVariant::from(&out)
}

fn parse_open_tabs_json(raw: &str) -> Vec<OpenTabInput> {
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
            Some(OpenTabInput {
                id,
                kind,
                title,
                file_url,
                text,
            })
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

fn execute_global_search(
    cache: &mut HashMap<PathBuf, CachedDiskFile>,
    workspace_dir: Option<&Path>,
    open_tabs: &[OpenTabInput],
    active_file_url: &str,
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
    let active_canon = if active_file_url.is_empty() {
        None
    } else {
        local_path(&QUrl::from(active_file_url))
            .ok()
            .map(|p| canonical_key(&p))
    };

    let mut targets: Vec<SearchTarget> = Vec::new();
    let mut by_canon: HashMap<PathBuf, usize> = HashMap::new();
    let mut seen_canons: HashSet<PathBuf> = HashSet::new();

    // 1. Recursively collect searchable files in the workspace.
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
                    let Some(url_qstr) = path_url(&path) else {
                        continue;
                    };
                    let url = String::from(&url_qstr);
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

    // 2. Merge open tabs (overlaying unsaved editor text and including external/untitled tabs).
    for tab in open_tabs {
        if !tab.file_url.is_empty() {
            let Ok(path) = local_path(&QUrl::from(tab.file_url.as_str())) else {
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
                let url = path_url(&path)
                    .map(|q| String::from(&q))
                    .unwrap_or_else(|| tab.file_url.clone());
                let relative_dir = match (workspace_canon.as_deref(), path.parent()) {
                    (Some(ws), Some(parent)) => {
                        let parent_canon = canonical_key(parent);
                        if let Ok(rel) = parent_canon.strip_prefix(ws) {
                            format_relative_dir(rel)
                        } else {
                            format_external_dir(parent)
                        }
                    }
                    (None, Some(parent)) => format_external_dir(parent),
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

    // Prune cache entries for deleted or out-of-workspace files so cache never grows unboundedly.
    cache.retain(|path, _| seen_canons.contains(path));

    // Sort targets deterministically: active file first, then open tabs, then alphabetical by path.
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
    use std::time::{SystemTime, UNIX_EPOCH};

    fn make_temp_dir(label: &str) -> PathBuf {
        let nanos = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let dir = env::temp_dir().join(format!("happynotes-global-search-{label}-{nanos}"));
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
            .add(
                notes_core::canvas::Position { x: 0.0, y: 0.0 },
                notes_core::canvas::NewCard::Text("Text"),
            )
            .unwrap();
        let mut changes = serde_json::Map::new();
        changes.insert(
            "markdown".into(),
            Value::String("Canvas card with keyword inside".into()),
        );
        canvas_doc.update_text_card(card_id, changes);
        fs::write(&canvas_path, canvas_doc.encode().unwrap()).unwrap();

        let note_a_url = String::from(&path_url(&note_a).unwrap());
        let note_b_url = String::from(&path_url(&note_b).unwrap());

        // Pass unsaved live edit for note_a plus an untitled note tab.
        let open_tabs = vec![
            OpenTabInput {
                id: 3,
                kind: "note".into(),
                title: "Alpha.md".into(),
                file_url: note_a_url.clone(),
                text: Some("# Alpha\nUnsaved keyword one\nUnsaved keyword two".into()),
            },
            OpenTabInput {
                id: 4,
                kind: "note".into(),
                title: "Untitled".into(),
                file_url: String::new(),
                text: Some("Scratchpad keyword".into()),
            },
        ];

        let mut cache = HashMap::new();
        let resp = execute_global_search(
            &mut cache,
            Some(&ws),
            &open_tabs,
            &note_b_url,
            "keyword",
            SearchOptions::default(),
        );

        assert_eq!(resp.error, None);
        assert_eq!(resp.total_files, 4);
        assert_eq!(resp.total_matches, 5);
        // Active file (`Spec.md`) is ordered first.
        assert_eq!(resp.groups[0].name, "Spec.md");
        assert!(resp.groups[0].is_active_tab);

        let alpha = resp.groups.iter().find(|g| g.name == "Alpha.md").unwrap();
        assert_eq!(alpha.match_count, 2);
        assert_eq!(alpha.tab_id, 3);
        assert!(alpha.matches[0].snippet.contains("Unsaved keyword one"));

        let board = resp
            .groups
            .iter()
            .find(|g| g.name == "Board.canvas.json")
            .unwrap();
        assert_eq!(board.kind, "canvas");
        assert_eq!(board.matches.len(), 1);
        assert_eq!(board.matches[0].card_id, card_id.to_string());

        let untitled = resp.groups.iter().find(|g| g.name == "Untitled").unwrap();
        assert_eq!(untitled.tab_id, 4);
        assert_eq!(untitled.matches.len(), 1);

        // Second search reuses the populated disk cache and produces identical counts.
        let resp2 = execute_global_search(
            &mut cache,
            Some(&ws),
            &open_tabs,
            &note_b_url,
            "keyword",
            SearchOptions::default(),
        );
        assert_eq!(resp2.total_matches, 5);

        let _ = fs::remove_dir_all(&ws);
    }
}
