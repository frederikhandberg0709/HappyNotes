//! Disk persistence for Markdown notes: UTF-8 BOM/line-ending preservation,
//! byte-exact unchanged saves, external-edit conflict detection, and snapshot
//! freshness revision computation.

use std::path::{Path, PathBuf};

use serde_json::{json, Map, Value};

use crate::{
    document_spans, reading_spans,
    storage::{file_contents_match, file_freshness_key, read_file, same_path, sha256_hex, write_file_atomically},
    workspace::resolve_local_media_path,
    MediaSyntax,
};

/// On-disk identity and last-known bytes of an opened note file.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DiskNote {
    pub path: PathBuf,
    pub bytes: Vec<u8>,
}

/// Pure-Rust stateful file session for a single Markdown note.
#[derive(Debug, Default, Clone)]
pub struct NoteFile {
    saved_source: String,
    file: Option<DiskNote>,
}

impl NoteFile {
    pub fn new() -> Self {
        Self::default()
    }

    /// Opens `path`, validates UTF-8 text, records its exact on-disk bytes, and
    /// returns the decoded text (with optional UTF-8 BOM stripped).
    pub fn open(&mut self, path: PathBuf) -> Result<String, String> {
        let bytes = read_file(&path)?;
        let source = decode_source(&bytes)?.to_string();
        self.saved_source = source.clone();
        self.file = Some(DiskNote { path, bytes });
        Ok(source)
    }

    /// Records the editor's normalized baseline text for `is_modified` checks.
    pub fn remember_source(&mut self, source: impl Into<String>) {
        self.saved_source = source.into();
    }

    pub fn saved_source(&self) -> &str {
        &self.saved_source
    }

    pub fn is_modified(&self, current_source: &str) -> bool {
        self.saved_source != current_source
    }

    pub fn disk_changed(&self) -> bool {
        self.file
            .as_ref()
            .is_some_and(|file| !file_contents_match(&file.path, &file.bytes))
    }

    pub fn disk_note(&self) -> Option<&DiskNote> {
        self.file.as_ref()
    }

    pub fn path(&self) -> Option<&Path> {
        self.file.as_ref().map(|file| file.path.as_path())
    }

    pub fn file_name(&self) -> Option<&str> {
        self.file
            .as_ref()
            .and_then(|file| file.path.file_name())
            .and_then(|name| name.to_str())
    }

    pub fn note_directory(&self) -> Option<&Path> {
        self.file.as_ref().and_then(|file| file.path.parent())
    }

    pub fn rebind_file_path(&mut self, new_path: PathBuf) -> bool {
        let Some(file) = self.file.as_mut() else {
            return false;
        };
        file.path = new_path;
        true
    }

    /// Saves `current_source` to the currently opened path.
    pub fn save(&mut self, current_source: &str) -> Result<(), String> {
        let Some(path) = self.file.as_ref().map(|file| file.path.clone()) else {
            return Err("Choose a location for this note.".into());
        };
        self.save_to(path, current_source)
    }

    /// Saves `current_source` to `path` (Save or Save As):
    /// - Checks for external on-disk modifications when saving over the same file.
    /// - Leaves the original file untouched when unchanged and saving in-place.
    /// - Preserves original bytes verbatim on Save As of an unchanged note.
    /// - Preserves UTF-8 BOM and original first line-ending when writing edits.
    pub fn save_to(&mut self, path: PathBuf, current_source: &str) -> Result<(), String> {
        let original = self.file.as_ref();
        if let Some(file) = original.filter(|file| same_path(&file.path, &path)) {
            if !file_contents_match(&path, &file.bytes) {
                return Err("The file changed on disk or can no longer be read. Use Save As to keep your edits in a different file.".into());
            }
            if current_source == self.saved_source {
                return Ok(());
            }
        }

        let bytes = match original {
            Some(file) if current_source == self.saved_source => file.bytes.clone(),
            _ => encode_source(current_source, original.map(|file| file.bytes.as_slice())),
        };
        write_file_atomically(&path, &bytes)?;

        self.saved_source = current_source.to_string();
        self.file = Some(DiskNote { path, bytes });
        Ok(())
    }
}

/// Decodes a UTF-8 note payload, stripping an optional UTF-8 BOM and rejecting NUL bytes.
pub fn decode_source(bytes: &[u8]) -> Result<&str, String> {
    if bytes.contains(&0) {
        return Err("This file is not UTF-8 text.".into());
    }
    std::str::from_utf8(bytes.strip_prefix(b"\xef\xbb\xbf").unwrap_or(bytes))
        .map_err(|_| "This file is not UTF-8 text.".into())
}

/// Encodes `source` back to bytes, preserving the UTF-8 BOM and first line-ending convention
/// from `original` when present.
pub fn encode_source(source: &str, original: Option<&[u8]>) -> Vec<u8> {
    let original = original.unwrap_or_default();
    let first_line_break = original
        .iter()
        .position(|byte| matches!(byte, b'\r' | b'\n'));
    let line_ending = match first_line_break.map(|index| &original[index..]) {
        Some([b'\r', b'\n', ..]) => "\r\n",
        Some([b'\r', ..]) => "\r",
        _ => "\n",
    };
    let mut bytes = Vec::new();
    if original.starts_with(b"\xef\xbb\xbf") {
        bytes.extend_from_slice(b"\xef\xbb\xbf");
    }
    if line_ending == "\n" {
        bytes.extend_from_slice(source.as_bytes());
    } else {
        bytes.extend_from_slice(source.replace('\n', line_ending).as_bytes());
    }
    bytes
}

/// Computes a JSON snapshot revision token covering the note's bytes and every local
/// Markdown/wiki media attachment it references.
pub fn markdown_snapshot_revision(file: &DiskNote, workspace_dir: Option<&Path>) -> Option<Value> {
    let source = decode_source(&file.bytes)
        .ok()?
        .replace("\r\n", "\n")
        .replace('\r', "\n");
    let mut markdown = Map::new();
    let mut wiki = Map::new();
    for span in document_spans(&source)
        .media
        .into_iter()
        .chain(reading_spans(&source).inline_media)
    {
        let is_wiki = span.syntax == MediaSyntax::Wiki;
        let references = if is_wiki { &mut wiki } else { &mut markdown };
        references
            .entry(span.reference.to_string())
            .or_insert_with(|| {
                json!(attachment_version(
                    &span.reference,
                    is_wiki,
                    &file.path,
                    workspace_dir
                ))
            });
    }
    Some(json!({
        "source": sha256_hex(&file.bytes),
        "markdown": markdown,
        "wiki": wiki,
    }))
}

/// Returns `true` when `revision` still matches `bytes` and every referenced local attachment.
pub fn markdown_snapshot_is_current(
    path: &Path,
    bytes: &[u8],
    workspace_dir: Option<&Path>,
    revision: &Value,
) -> bool {
    revision["source"].as_str() == Some(sha256_hex(bytes).as_str())
        && [("markdown", false), ("wiki", true)]
            .into_iter()
            .all(|(syntax, is_wiki)| {
                revision[syntax].as_object().is_some_and(|references| {
                    references.iter().all(|(reference, value)| {
                        *value == json!(attachment_version(reference, is_wiki, path, workspace_dir))
                    })
                })
            })
}

fn attachment_version(
    reference: &str,
    is_wiki: bool,
    path: &Path,
    workspace_dir: Option<&Path>,
) -> Option<String> {
    let attachment = resolve_local_media_path(reference, is_wiki, path.parent(), workspace_dir)?;
    file_freshness_key(&attachment)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;

    #[test]
    fn decodes_utf8_with_optional_bom_and_rejects_invalid_bytes() {
        assert_eq!(
            decode_source(b"\xef\xbb\xbf# Heading\r\n"),
            Ok("# Heading\r\n")
        );
        assert_eq!(decode_source("📝".as_bytes()), Ok("📝"));
        assert!(decode_source(b"\xef\xbb\xbf\xff").is_err());
        assert!(decode_source(b"binary\x00data").is_err());
    }

    #[test]
    fn writes_edited_notes_using_the_original_bom_and_first_line_ending() {
        let source = "# Edited\n\u{a0}📝\n";
        assert_eq!(
            encode_source(source, Some(b"\xef\xbb\xbf# Original\r\n\n\r")),
            "\u{feff}# Edited\r\n\u{a0}📝\r\n".as_bytes()
        );
        assert_eq!(
            encode_source(source, Some(b"original\rtext\n")),
            "# Edited\r\u{a0}📝\r".as_bytes()
        );
        assert_eq!(encode_source(source, None), source.as_bytes());
    }

    #[test]
    fn note_file_preserves_unchanged_bytes_and_detects_external_conflicts() {
        let dir = std::env::temp_dir().join(format!(
            "notes_core_notefile_{}",
            uuid::Uuid::new_v4().simple()
        ));
        fs::create_dir_all(&dir).unwrap();
        let original = dir.join("Note.md");
        let copy = dir.join("Copy.md");
        let raw_bytes = b"\xef\xbb\xbfLine 1\r\nLine 2\n";
        fs::write(&original, raw_bytes).unwrap();

        let mut note = NoteFile::new();
        let text = note.open(original.clone()).unwrap();
        assert_eq!(text, "Line 1\r\nLine 2\n");
        assert!(!note.is_modified(&text));
        assert!(!note.disk_changed());

        // Save As of an unchanged note copies bytes verbatim.
        note.save_to(copy.clone(), &text).unwrap();
        assert_eq!(fs::read(&copy).unwrap(), raw_bytes);

        // External disk edit triggers conflict detection.
        fs::write(&copy, b"external change").unwrap();
        assert!(note.disk_changed());
        assert!(note.save("Line 1\nEdited\n").is_err());

        // Save As to a new path succeeds and preserves BOM + CRLF from original bytes.
        let recovered = dir.join("Recovered.md");
        note.save_to(recovered.clone(), "Line 1\nEdited\n").unwrap();
        assert_eq!(fs::read(&recovered).unwrap(), b"\xef\xbb\xbfLine 1\r\nEdited\r\n");

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn markdown_snapshot_expires_when_saved_bytes_or_local_attachments_change() {
        let root = std::env::temp_dir().join(format!(
            "happynotes-core-markdown-{}",
            uuid::Uuid::new_v4().simple()
        ));
        let folder = root.join("notes");
        fs::create_dir_all(&folder).unwrap();
        let file = DiskNote {
            path: folder.join("Plan.md"),
            bytes: b"\xef\xbb\xbf# Plan\r\n\r\nSee ![image](local.png).\r\n\r\n![[workspace.png]]"
                .to_vec(),
        };
        let local_image = folder.join("local.png");
        let wiki_image = root.join("workspace.png");
        fs::write(&local_image, b"local image").unwrap();
        let revision = markdown_snapshot_revision(&file, Some(&root)).unwrap();
        let is_current =
            |bytes| markdown_snapshot_is_current(&file.path, bytes, Some(&root), &revision);

        assert!(is_current(&file.bytes));
        let mut edited = file.bytes.clone();
        edited[5] = b'F';
        assert!(!is_current(&edited));
        assert!(!is_current(&file.bytes[3..]));

        fs::write(&wiki_image, b"new workspace image").unwrap();
        assert!(!is_current(&file.bytes));
        fs::remove_file(wiki_image).unwrap();
        assert!(is_current(&file.bytes));

        fs::write(local_image, b"updated local image").unwrap();
        assert!(!is_current(&file.bytes));
        let _ = fs::remove_dir_all(root);
    }
}
