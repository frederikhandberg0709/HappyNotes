use std::{
    collections::{BTreeMap, HashSet},
    fs,
    path::{Path, PathBuf},
};

use notes_core::HeadingId;

use crate::session::{default_session_file_path, find_field, write_json_string, JsonParser, JsonValue};

const STORE_VERSION: u32 = 1;

pub fn default_heading_collapse_file_path() -> Option<PathBuf> {
    default_session_file_path().map(|path| path.with_file_name("heading_collapse.json"))
}

pub fn normalize_note_key(path: &Path) -> String {
    let canonical = fs::canonicalize(path).unwrap_or_else(|_| path.to_path_buf());
    canonical.to_string_lossy().into_owned()
}

pub fn load_collapsed_headings(store_path: &Path, note_key: &str) -> HashSet<HeadingId> {
    if note_key.is_empty() {
        return HashSet::new();
    }
    let map = load_all_from_path(store_path).unwrap_or_default();
    map.get(note_key)
        .map(|items| items.iter().cloned().collect())
        .unwrap_or_default()
}

pub fn save_collapsed_headings(
    store_path: &Path,
    note_key: &str,
    collapsed: &HashSet<HeadingId>,
) -> Result<(), String> {
    if note_key.is_empty() {
        return Ok(());
    }
    let mut map = load_all_from_path(store_path).unwrap_or_default();
    if collapsed.is_empty() {
        if map.remove(note_key).is_none() {
            return Ok(());
        }
    } else {
        let mut sorted: Vec<HeadingId> = collapsed.iter().cloned().collect();
        sorted.sort_by(|a, b| {
            (a.level, &a.text, a.occurrence).cmp(&(b.level, &b.text, b.occurrence))
        });
        map.insert(note_key.to_string(), sorted);
    }
    save_all_to_path(store_path, &map)
}

pub fn relocate_collapsed_headings(
    store_path: &Path,
    old_key: &str,
    new_key: &str,
    fallback: &HashSet<HeadingId>,
) -> Result<(), String> {
    if new_key.is_empty() || old_key == new_key {
        return Ok(());
    }
    let mut map = load_all_from_path(store_path).unwrap_or_default();
    let migrated = if !old_key.is_empty() {
        map.remove(old_key)
    } else {
        None
    };
    if !fallback.is_empty() {
        let mut sorted: Vec<HeadingId> = fallback.iter().cloned().collect();
        sorted.sort_by(|a, b| {
            (a.level, &a.text, a.occurrence).cmp(&(b.level, &b.text, b.occurrence))
        });
        map.insert(new_key.to_string(), sorted);
    } else if let Some(items) = migrated {
        map.insert(new_key.to_string(), items);
    } else {
        map.remove(new_key);
    }
    save_all_to_path(store_path, &map)
}

fn load_all_from_path(path: &Path) -> Option<BTreeMap<String, Vec<HeadingId>>> {
    let raw = fs::read_to_string(path).ok()?;
    parse_store(&raw)
}

fn save_all_to_path(path: &Path, map: &BTreeMap<String, Vec<HeadingId>>) -> Result<(), String> {
    if let Some(parent) = path.parent() {
        if !parent.as_os_str().is_empty() {
            fs::create_dir_all(parent).map_err(|e| e.to_string())?;
        }
    }
    let json = serialize_store(map);
    let tmp_name = format!(
        ".{}.tmp.{}",
        path.file_name()
            .and_then(|n| n.to_str())
            .unwrap_or("heading_collapse.json"),
        std::process::id()
    );
    let tmp_path = path.with_file_name(tmp_name);
    fs::write(&tmp_path, json.as_bytes()).map_err(|e| e.to_string())?;

    if let Err(rename_err) = fs::rename(&tmp_path, path) {
        #[cfg(target_os = "windows")]
        {
            let _ = fs::remove_file(path);
            if fs::rename(&tmp_path, path).is_ok() {
                return Ok(());
            }
        }
        let _ = fs::remove_file(&tmp_path);
        return Err(rename_err.to_string());
    }
    Ok(())
}

fn serialize_store(map: &BTreeMap<String, Vec<HeadingId>>) -> String {
    let mut out = String::new();
    out.push_str("{\n");
    out.push_str(&format!("  \"version\": {STORE_VERSION},\n"));
    out.push_str("  \"documents\": {");
    for (idx, (doc_key, ids)) in map.iter().enumerate() {
        if idx > 0 {
            out.push(',');
        }
        out.push_str("\n    ");
        write_json_string(&mut out, doc_key);
        out.push_str(": [");
        for (i, id) in ids.iter().enumerate() {
            if i > 0 {
                out.push(',');
            }
            out.push_str("{\"level\":");
            out.push_str(&id.level.to_string());
            out.push_str(",\"text\":");
            write_json_string(&mut out, &id.text);
            out.push_str(",\"occurrenceIndex\":");
            out.push_str(&id.occurrence.to_string());
            out.push('}');
        }
        out.push(']');
    }
    if !map.is_empty() {
        out.push_str("\n  ");
    }
    out.push_str("}\n}\n");
    out
}

fn parse_store(input: &str) -> Option<BTreeMap<String, Vec<HeadingId>>> {
    let value = JsonParser::new(input).parse_complete()?;
    let JsonValue::Object(entries) = value else {
        return None;
    };
    let version = find_field(&entries, "version")
        .and_then(JsonValue::as_u32)
        .unwrap_or(0);
    if version != STORE_VERSION {
        return None;
    }
    let docs = find_field(&entries, "documents")?.as_object()?;
    let mut map = BTreeMap::new();
    for (doc_key, raw_ids) in docs {
        let Some(arr) = raw_ids.as_array() else {
            continue;
        };
        let mut ids = Vec::new();
        for item in arr {
            let Some(obj) = item.as_object() else {
                continue;
            };
            let Some(level_u32) = find_field(obj, "level").and_then(JsonValue::as_u32) else {
                continue;
            };
            if !(1..=6).contains(&level_u32) {
                continue;
            }
            let Some(text) = find_field(obj, "text").and_then(JsonValue::as_str) else {
                continue;
            };
            let Some(occurrence) = find_field(obj, "occurrenceIndex").and_then(JsonValue::as_usize)
            else {
                continue;
            };
            ids.push(HeadingId {
                level: level_u32 as u8,
                text: text.to_string(),
                occurrence,
            });
        }
        if !ids.is_empty() {
            map.insert(doc_key.clone(), ids);
        }
    }
    Some(map)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::{SystemTime, UNIX_EPOCH};

    fn temp_store_path(label: &str) -> PathBuf {
        let nanos = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .expect("system clock")
            .as_nanos();
        std::env::temp_dir()
            .join(format!("notes-heading-collapse-{label}-{}-{nanos}", std::process::id()))
            .join("heading_collapse.json")
    }

    #[test]
    fn round_trips_saves_clears_and_relocates_collapsed_headings() {
        let store = temp_store_path("roundtrip");
        let _cleanup = store.parent().map(Path::to_path_buf);

        let id1 = HeadingId {
            level: 1,
            text: "Intro \"A\"".into(),
            occurrence: 0,
        };
        let id2 = HeadingId {
            level: 2,
            text: "Child 📝".into(),
            occurrence: 1,
        };
        let set = HashSet::from([id1.clone(), id2.clone()]);
        save_collapsed_headings(&store, "/tmp/note-a.md", &set).expect("save");
        assert_eq!(load_collapsed_headings(&store, "/tmp/note-a.md"), set);

        // Relocating moves state to the new key and removes the old key.
        relocate_collapsed_headings(&store, "/tmp/note-a.md", "/tmp/note-b.md", &set)
            .expect("relocate");
        assert!(load_collapsed_headings(&store, "/tmp/note-a.md").is_empty());
        assert_eq!(load_collapsed_headings(&store, "/tmp/note-b.md"), set);

        // Saving empty set removes the entry cleanly.
        save_collapsed_headings(&store, "/tmp/note-b.md", &HashSet::new()).expect("clear");
        assert!(load_collapsed_headings(&store, "/tmp/note-b.md").is_empty());

        if let Some(dir) = _cleanup {
            let _ = fs::remove_dir_all(dir);
        }
    }
}
