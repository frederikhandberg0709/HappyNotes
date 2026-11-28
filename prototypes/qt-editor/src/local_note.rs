use std::{
    fs,
    path::{Path, PathBuf},
    pin::Pin,
    time::UNIX_EPOCH,
};

use cxx_qt::CxxQtType;
use cxx_qt_lib::{QByteArray, QList, QMap, QMapPair_QString_QVariant, QString, QUrl, QVariant};

type VariantMap = QMap<QMapPair_QString_QVariant>;

#[cxx_qt::bridge]
mod ffi {
    unsafe extern "C++" {
        include!("cxx-qt-lib/qbytearray.h");
        type QByteArray = cxx_qt_lib::QByteArray;
        include!("cxx-qt-lib/qstring.h");
        type QString = cxx_qt_lib::QString;
        include!("cxx-qt-lib/qurl.h");
        type QUrl = cxx_qt_lib::QUrl;
        include!("cxx-qt-lib/qvariant.h");
        type QVariant = cxx_qt_lib::QVariant;

        include!("editor_document.h");
        #[cxx_name = "noteText"]
        fn note_text(document: &QVariant) -> QString;
        #[cxx_name = "writeNoteFile"]
        fn write_note_file(path: &QString, bytes: &QByteArray) -> QString;

        include!("workspace_watcher.h");
        #[cxx_name = "registerWorkspaceQmlTypes"]
        pub fn register_workspace_qml_types();
        #[allow(dead_code)]
        #[cxx_name = "watchedLocalPathFromUrl"]
        fn watched_local_path_from_url(url_or_path: &QString) -> QString;
    }

    extern "RustQt" {
        #[qobject]
        #[qml_element]
        type LocalNote = super::LocalNoteRust;

        #[qinvokable]
        #[cxx_name = "rememberSource"]
        fn remember_source(self: Pin<&mut LocalNote>, document: &QVariant);

        #[qinvokable]
        #[cxx_name = "isModified"]
        fn is_modified(self: &LocalNote, document: &QVariant) -> bool;

        #[qinvokable]
        #[cxx_name = "fileName"]
        fn file_name(self: &LocalNote) -> QString;

        #[qinvokable]
        #[cxx_name = "fileUrl"]
        fn file_url(self: &LocalNote) -> QString;

        #[qinvokable]
        #[cxx_name = "noteDirectory"]
        fn note_directory(self: &LocalNote) -> QString;

        #[qinvokable]
        #[cxx_name = "workspaceDirectory"]
        fn workspace_directory(self: &LocalNote) -> QString;

        #[qinvokable]
        #[cxx_name = "listFolder"]
        fn list_folder(self: Pin<&mut LocalNote>, url: &QUrl) -> QVariant;

        #[qinvokable]
        #[cxx_name = "listDirectory"]
        fn list_directory(self: &LocalNote, url: &QUrl) -> QVariant;

        #[qinvokable]
        #[cxx_name = "ancestorFolders"]
        fn ancestor_folders(self: &LocalNote, url: &QUrl) -> QVariant;

        #[qinvokable]
        #[cxx_name = "fileKind"]
        fn file_kind(self: &LocalNote, url: &QUrl) -> QString;

        #[qinvokable]
        #[cxx_name = "openFile"]
        fn open_file(self: Pin<&mut LocalNote>, url: &QUrl) -> QVariant;

        #[qinvokable]
        #[cxx_name = "saveFile"]
        fn save_file(self: Pin<&mut LocalNote>, document: &QVariant) -> QString;

        #[qinvokable]
        #[cxx_name = "saveFileAs"]
        fn save_file_as(self: Pin<&mut LocalNote>, url: &QUrl, document: &QVariant) -> QString;
    }
}

pub fn register_workspace_qml_types() {
    ffi::register_workspace_qml_types();
}

#[derive(Default)]
pub struct LocalNoteRust {
    saved_source: QString,
    file: Option<DiskNote>,
    workspace_folder: Option<PathBuf>,
}

struct DiskNote {
    path: PathBuf,
    bytes: Vec<u8>,
}

impl ffi::LocalNote {
    fn remember_source(mut self: Pin<&mut Self>, document: &QVariant) {
        self.as_mut().rust_mut().saved_source = ffi::note_text(document);
    }

    fn is_modified(&self, document: &QVariant) -> bool {
        self.saved_source != ffi::note_text(document)
    }

    fn file_name(&self) -> QString {
        self.file
            .as_ref()
            .and_then(|file| file.path.file_name())
            .and_then(|name| name.to_str())
            .map_or_else(QString::default, QString::from)
    }

    fn file_url(&self) -> QString {
        self.file
            .as_ref()
            .and_then(|file| path_url(&file.path))
            .unwrap_or_default()
    }

    fn note_directory(&self) -> QString {
        self.file
            .as_ref()
            .and_then(|file| file.path.parent())
            .and_then(|dir| dir.to_str())
            .map_or_else(QString::default, QString::from)
    }

    fn workspace_directory(&self) -> QString {
        self.workspace_folder
            .as_ref()
            .and_then(|dir| dir.to_str())
            .map_or_else(QString::default, QString::from)
    }

    fn list_folder(mut self: Pin<&mut Self>, url: &QUrl) -> QVariant {
        let result = local_path(url).and_then(|folder| {
            let response = build_directory_response(&folder)?;
            Ok((folder, response))
        });
        match result {
            Ok((folder, response)) => {
                self.as_mut().rust_mut().workspace_folder = Some(folder);
                QVariant::from(&response)
            }
            Err(error) => result_field("error", &QString::from(&error)),
        }
    }

    fn list_directory(&self, url: &QUrl) -> QVariant {
        match local_path(url).and_then(|folder| build_directory_response(&folder)) {
            Ok(response) => QVariant::from(&response),
            Err(error) => result_field("error", &QString::from(&error)),
        }
    }

    fn ancestor_folders(&self, url: &QUrl) -> QVariant {
        let Some(workspace) = self.workspace_folder.as_ref() else {
            return QVariant::from(&QList::<QVariant>::default());
        };
        let Ok(path) = local_path(url) else {
            return QVariant::from(&QList::<QVariant>::default());
        };
        let ancestors: QList<QVariant> = ancestor_folder_paths(workspace, &path)
            .into_iter()
            .filter_map(|ancestor| path_url(&ancestor).map(|url| QVariant::from(&url)))
            .collect();
        QVariant::from(&ancestors)
    }

    fn file_kind(&self, url: &QUrl) -> QString {
        let Ok(path) = local_path(url) else {
            return QString::from("file");
        };
        if path.is_dir() {
            return QString::from(EntryKind::Folder.as_str());
        }
        QString::from(classify_file_kind(&path).as_str())
    }

    fn open_file(mut self: Pin<&mut Self>, url: &QUrl) -> QVariant {
        let result: Result<QString, String> = (|| {
            let path = local_path(url)?;
            let bytes = read_file(&path)?;
            let source = QString::from(decode_source(&bytes)?);
            self.as_mut().rust_mut().file = Some(DiskNote { path, bytes });
            Ok(source)
        })();
        let (key, value) = match result {
            Ok(source) => ("source", source),
            Err(error) => ("error", QString::from(&error)),
        };
        result_field(key, &value)
    }

    fn save_file(self: Pin<&mut Self>, document: &QVariant) -> QString {
        let Some(path) = self.file.as_ref().map(|file| file.path.clone()) else {
            return QString::from("Choose a location for this note.");
        };
        error_message(self.save_to(path, document))
    }

    fn save_file_as(self: Pin<&mut Self>, url: &QUrl, document: &QVariant) -> QString {
        error_message(local_path(url).and_then(|path| self.save_to(path, document)))
    }

    fn save_to(mut self: Pin<&mut Self>, path: PathBuf, document: &QVariant) -> Result<(), String> {
        let source = ffi::note_text(document);
        let original = self.file.as_ref();
        if let Some(file) = original.filter(|file| same_path(&file.path, &path)) {
            if read_file(&path).as_ref() != Ok(&file.bytes) {
                return Err("The file changed on disk or can no longer be read. Use Save As to keep your edits in a different file.".into());
            }
            if source == self.saved_source {
                return Ok(());
            }
        }

        let bytes = match original {
            Some(file) if source == self.saved_source => file.bytes.clone(),
            _ => encode_source(
                &String::from(&source),
                original.map(|file| file.bytes.as_slice()),
            ),
        };
        let error = ffi::write_note_file(
            &QString::from(path.to_str().ok_or("The file path is not valid Unicode.")?),
            &QByteArray::from(bytes.as_slice()),
        );
        if !error.is_empty() {
            return Err(String::from(&error));
        }

        let mut note = self.as_mut().rust_mut();
        note.saved_source = source;
        note.file = Some(DiskNote { path, bytes });
        Ok(())
    }
}

pub(crate) fn local_path(url: &QUrl) -> Result<PathBuf, String> {
    url.to_local_file()
        .map(|path| PathBuf::from(String::from(&path)))
        .ok_or_else(|| "Choose a local file or folder.".into())
}

pub(crate) fn path_url(path: &Path) -> Option<QString> {
    let url = QUrl::from_local_file(&QString::from(path.to_str()?));
    // Provide one encoded form for both the list and the open note's identity in QML.
    Some(QString::from(url.to_encoded().to_string()))
}

/// Resolve a Markdown or wiki media reference to an existing local regular file.
///
/// - Standard Markdown relative destinations resolve against `note_dir`.
/// - Wiki names resolve against `workspace_dir`, falling back to `note_dir` when no workspace is open.
/// - Absolute local paths and `file:` URLs are supported for both syntaxes.
/// - URL path escapes are decoded at most once while keeping literal filename characters intact.
pub(crate) fn resolve_local_media_path(
    reference: &str,
    is_wiki: bool,
    note_dir: Option<&Path>,
    workspace_dir: Option<&Path>,
) -> Option<PathBuf> {
    let trimmed = reference.trim();
    if trimmed.is_empty() {
        return None;
    }

    if let Some(scheme) = url_scheme(trimmed) {
        if scheme.eq_ignore_ascii_case("file") {
            let path = parse_file_url(trimmed)?;
            return is_regular_file(&path).then_some(path);
        }
        return None;
    }

    let base_dir = if is_wiki {
        workspace_dir.or(note_dir)
    } else {
        note_dir
    };

    if is_wiki {
        let candidate = resolve_candidate(trimmed, base_dir)?;
        return is_regular_file(&candidate).then_some(candidate);
    }

    // Standard Markdown: decode URL percent-escapes once first, then fall back to the
    // literal filename if a file on disk literally contains `%XX`.
    let decoded = percent_decode_once(trimmed);
    if let Some(candidate) = resolve_candidate(&decoded, base_dir) {
        if is_regular_file(&candidate) {
            return Some(candidate);
        }
    }
    if decoded != trimmed {
        if let Some(candidate) = resolve_candidate(trimmed, base_dir) {
            if is_regular_file(&candidate) {
                return Some(candidate);
            }
        }
    }
    None
}

/// Return a freshness key combining canonical path, file size, and modification time.
pub(crate) fn file_freshness_key(path: &Path) -> Option<String> {
    let meta = fs::metadata(path).ok()?;
    if !meta.is_file() {
        return None;
    }
    let canonical = fs::canonicalize(path).unwrap_or_else(|_| path.to_path_buf());
    let modified_ns = meta
        .modified()
        .ok()
        .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
        .map_or(0, |d| d.as_nanos());
    Some(format!(
        "{}|{}|{}",
        canonical.to_string_lossy(),
        meta.len(),
        modified_ns
    ))
}

fn resolve_candidate(raw_path: &str, base_dir: Option<&Path>) -> Option<PathBuf> {
    let path = Path::new(raw_path);
    if path.is_absolute() {
        Some(path.to_path_buf())
    } else {
        base_dir.map(|base| base.join(path))
    }
}

fn is_regular_file(path: &Path) -> bool {
    fs::metadata(path).is_ok_and(|meta| meta.is_file())
}

/// Return a URL scheme if `value` begins with `<scheme>:` (length >= 2 so Windows drive
/// letters like `C:\foo` are not mistaken for URL schemes).
fn url_scheme(value: &str) -> Option<&str> {
    let colon = value.find(':')?;
    if colon < 2 {
        return None;
    }
    let scheme = &value[..colon];
    let mut bytes = scheme.bytes();
    if !bytes.next()?.is_ascii_alphabetic() {
        return None;
    }
    if bytes.all(|b| b.is_ascii_alphanumeric() || matches!(b, b'+' | b'-' | b'.')) {
        Some(scheme)
    } else {
        None
    }
}

fn parse_file_url(url: &str) -> Option<PathBuf> {
    let rest = url.get(5..)?; // after `file:`
    let raw_path = if let Some(after_slashes) = rest.strip_prefix("//") {
        let slash = after_slashes.find('/')?;
        let authority = &after_slashes[..slash];
        if !authority.is_empty() && !authority.eq_ignore_ascii_case("localhost") {
            return None;
        }
        &after_slashes[slash..]
    } else if rest.starts_with('/') {
        rest
    } else {
        return None;
    };

    let mut decoded = percent_decode_once(raw_path);
    if cfg!(windows) {
        let bytes = decoded.as_bytes();
        if bytes.len() >= 3
            && bytes[0] == b'/'
            && bytes[1].is_ascii_alphabetic()
            && bytes[2] == b':'
        {
            decoded.remove(0);
        }
    }
    if decoded.is_empty() {
        return None;
    }
    Some(PathBuf::from(decoded))
}

fn percent_decode_once(input: &str) -> String {
    let bytes = input.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'%' && i + 2 < bytes.len() {
            if let (Some(hi), Some(lo)) = (hex_value(bytes[i + 1]), hex_value(bytes[i + 2])) {
                out.push((hi << 4) | lo);
                i += 3;
                continue;
            }
        }
        out.push(bytes[i]);
        i += 1;
    }
    String::from_utf8(out).unwrap_or_else(|_| input.to_string())
}

fn hex_value(byte: u8) -> Option<u8> {
    match byte {
        b'0'..=b'9' => Some(byte - b'0'),
        b'a'..=b'f' => Some(byte - b'a' + 10),
        b'A'..=b'F' => Some(byte - b'A' + 10),
        _ => None,
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum EntryKind {
    Folder,
    Markdown,
    Image,
    Video,
    File,
}

impl EntryKind {
    fn as_str(self) -> &'static str {
        match self {
            Self::Folder => "folder",
            Self::Markdown => "markdown",
            Self::Image => "image",
            Self::Video => "video",
            Self::File => "file",
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
struct DirectoryEntry {
    name: String,
    path: PathBuf,
    is_dir: bool,
    kind: EntryKind,
}

fn build_directory_response(folder: &Path) -> Result<VariantMap, String> {
    let entries = directory_entries(folder).map_err(|error| error.to_string())?;
    let entries: QList<QVariant> = entries
        .into_iter()
        .filter_map(|entry| {
            let url = path_url(&entry.path)?;
            let mut item = VariantMap::default();
            item.insert(
                QString::from("name"),
                QVariant::from(&QString::from(entry.name.as_str())),
            );
            item.insert(QString::from("url"), QVariant::from(&url));
            item.insert(QString::from("isDir"), QVariant::from(&entry.is_dir));
            item.insert(
                QString::from("kind"),
                QVariant::from(&QString::from(entry.kind.as_str())),
            );
            Some(QVariant::from(&item))
        })
        .collect();
    let folder_url =
        path_url(folder).ok_or_else(|| "The folder path is not valid Unicode.".to_string())?;
    let name = folder.file_name().unwrap_or(folder.as_os_str());
    let mut response = VariantMap::default();
    response.insert(
        QString::from("name"),
        QVariant::from(&QString::from(name.to_string_lossy().as_ref())),
    );
    response.insert(QString::from("url"), QVariant::from(&folder_url));
    response.insert(QString::from("entries"), QVariant::from(&entries));
    Ok(response)
}

fn directory_entries(folder: &Path) -> std::io::Result<Vec<DirectoryEntry>> {
    let mut entries = Vec::new();
    for entry in fs::read_dir(folder)? {
        let entry = entry?;
        let Ok(name) = entry.file_name().into_string() else {
            continue;
        };
        if is_hidden_entry(&name) {
            continue;
        }
        let path = entry.path();
        let Ok(metadata) = fs::metadata(&path) else {
            continue;
        };
        let is_dir = metadata.is_dir();
        if !is_dir && !metadata.is_file() {
            continue;
        }
        let kind = if is_dir {
            EntryKind::Folder
        } else {
            classify_file_kind(&path)
        };
        entries.push(DirectoryEntry {
            name,
            path,
            is_dir,
            kind,
        });
    }
    entries.sort_by_cached_key(|entry| {
        (!entry.is_dir, entry.name.to_lowercase(), entry.name.clone())
    });
    Ok(entries)
}

fn is_hidden_entry(name: &str) -> bool {
    name.starts_with('.')
}

fn classify_file_kind(path: &Path) -> EntryKind {
    let Some(extension) = path.extension().and_then(|ext| ext.to_str()) else {
        return EntryKind::File;
    };
    if extension.eq_ignore_ascii_case("md") || extension.eq_ignore_ascii_case("markdown") {
        EntryKind::Markdown
    } else if is_image_extension(extension) {
        EntryKind::Image
    } else if is_video_extension(extension) {
        EntryKind::Video
    } else {
        EntryKind::File
    }
}

fn is_image_extension(extension: &str) -> bool {
    matches!(
        extension.to_ascii_lowercase().as_str(),
        "png"
            | "jpg"
            | "jpeg"
            | "gif"
            | "webp"
            | "bmp"
            | "ico"
            | "tif"
            | "tiff"
            | "avif"
            | "heic"
            | "heif"
    )
}

pub(crate) fn is_video_extension(extension: &str) -> bool {
    matches!(
        extension.to_ascii_lowercase().as_str(),
        "mp4" | "mov" | "avi" | "mkv" | "m4v" | "webm"
    )
}

pub(crate) fn is_video_path(path: &Path) -> bool {
    path.extension()
        .and_then(|ext| ext.to_str())
        .is_some_and(is_video_extension)
}

fn ancestor_folder_paths(workspace: &Path, target: &Path) -> Vec<PathBuf> {
    let Some(parent) = target.parent() else {
        return Vec::new();
    };
    let rel = if let Ok(rel) = parent.strip_prefix(workspace) {
        Some(rel.to_path_buf())
    } else if let (Ok(canon_workspace), Ok(canon_parent)) =
        (fs::canonicalize(workspace), fs::canonicalize(parent))
    {
        canon_parent
            .strip_prefix(&canon_workspace)
            .ok()
            .map(Path::to_path_buf)
    } else {
        None
    };
    let Some(rel) = rel else {
        return Vec::new();
    };
    let mut current = workspace.to_path_buf();
    let mut ancestors = Vec::new();
    for component in rel.components() {
        current.push(component);
        ancestors.push(current.clone());
    }
    ancestors
}

fn result_field(key: &str, value: &QString) -> QVariant {
    let mut response = VariantMap::default();
    response.insert(QString::from(key), QVariant::from(value));
    QVariant::from(&response)
}

fn same_path(first: &Path, second: &Path) -> bool {
    first == second
        || fs::canonicalize(first)
            .ok()
            .zip(fs::canonicalize(second).ok())
            .is_some_and(|(first, second)| first == second)
}

fn read_file(path: &Path) -> Result<Vec<u8>, String> {
    let read = || {
        if !fs::metadata(path)?.is_file() {
            return Err(std::io::Error::other(
                "The selection is not a regular file.",
            ));
        }
        fs::read(path)
    };
    read().map_err(|error| error.to_string())
}

fn decode_source(bytes: &[u8]) -> Result<&str, String> {
    if bytes.contains(&0) {
        return Err("This file is not UTF-8 text.".into());
    }
    std::str::from_utf8(bytes.strip_prefix(b"\xef\xbb\xbf").unwrap_or(bytes))
        .map_err(|_| "This file is not UTF-8 text.".into())
}

fn encode_source(source: &str, original: Option<&[u8]>) -> Vec<u8> {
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

fn error_message(result: Result<(), String>) -> QString {
    result
        .err()
        .map_or_else(QString::default, |error| QString::from(&error))
}

#[cfg(test)]
mod tests {
    use super::{
        ancestor_folder_paths, decode_source, directory_entries, encode_source, ffi,
        file_freshness_key, local_path, path_url, percent_decode_once, resolve_local_media_path,
        EntryKind,
    };
    use cxx_qt_lib::QUrl;
    use std::{
        fs,
        path::Path,
        time::{SystemTime, UNIX_EPOCH},
    };

    #[test]
    fn workspace_note_url_round_trips_a_filename_with_reserved_characters() {
        let path = if cfg!(windows) {
            Path::new("C:/Notes/My #100% 📓.md")
        } else {
            Path::new("/Notes/My #100% 📓.md")
        };
        let url = path_url(path).unwrap();
        assert!(String::from(&url).ends_with("/My%20%23100%25%20%F0%9F%93%93.md"));
        assert_eq!(local_path(&QUrl::from(&url)).unwrap(), path);
    }

    #[test]
    fn decodes_percent_escapes_once_and_keeps_literal_characters() {
        assert_eq!(percent_decode_once("My%20%23100%25.png"), "My #100%.png");
        assert_eq!(percent_decode_once("file%2520name.png"), "file%20name.png");
        assert_eq!(percent_decode_once("100% ok #1.png"), "100% ok #1.png");
    }

    #[test]
    fn resolves_markdown_and_wiki_local_media_paths() {
        let stamp = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let root = std::env::temp_dir().join(format!("notes_media_resolve_{stamp}"));
        let note_dir = root.join("notes");
        let workspace_dir = root.join("workspace");
        fs::create_dir_all(note_dir.join("sub")).unwrap();
        fs::create_dir_all(&workspace_dir).unwrap();

        let md_file = note_dir.join("sub").join("My #100% photo.png");
        let literal_pct = note_dir.join("file%20name.png");
        let ws_file = workspace_dir.join("shot.png");
        let note_only_wiki = note_dir.join("local-only.png");
        fs::write(&md_file, b"png").unwrap();
        fs::write(&literal_pct, b"png").unwrap();
        fs::write(&ws_file, b"png").unwrap();
        fs::write(&note_only_wiki, b"png").unwrap();

        // Standard Markdown resolves relative to note_dir, decoding URL escapes once.
        assert_eq!(
            resolve_local_media_path(
                "sub/My%20%23100%25%20photo.png",
                false,
                Some(&note_dir),
                Some(&workspace_dir)
            ),
            Some(md_file.clone())
        );
        // Literal `#` and `%` in Markdown destinations stay intact.
        assert_eq!(
            resolve_local_media_path(
                "sub/My #100% photo.png",
                false,
                Some(&note_dir),
                Some(&workspace_dir)
            ),
            Some(md_file.clone())
        );
        // `%2520` decodes once to `%20`, matching a literal `file%20name.png`.
        assert_eq!(
            resolve_local_media_path("file%2520name.png", false, Some(&note_dir), None),
            Some(literal_pct.clone())
        );
        // Wiki resolves against workspace_dir when open.
        assert_eq!(
            resolve_local_media_path("shot.png", true, Some(&note_dir), Some(&workspace_dir)),
            Some(ws_file.clone())
        );
        // Wiki falls back to note_dir when no workspace is open.
        assert_eq!(
            resolve_local_media_path("local-only.png", true, Some(&note_dir), None),
            Some(note_only_wiki.clone())
        );
        // Absolute path and file: URL work for both syntaxes.
        assert_eq!(
            resolve_local_media_path(ws_file.to_str().unwrap(), false, None, None),
            Some(ws_file.clone())
        );
        let file_url = String::from(&path_url(&md_file).unwrap());
        assert_eq!(
            resolve_local_media_path(&file_url, true, None, None),
            Some(md_file.clone())
        );
        // Unsupported schemes, missing files, and directories return None.
        assert_eq!(
            resolve_local_media_path("https://example.com/a.png", false, Some(&note_dir), None),
            None
        );
        assert_eq!(
            resolve_local_media_path("missing.png", false, Some(&note_dir), Some(&workspace_dir)),
            None
        );
        assert_eq!(
            resolve_local_media_path("sub", false, Some(&note_dir), None),
            None
        );
        assert!(file_freshness_key(&md_file).is_some());

        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn lists_subfolders_and_all_files_sorted_folders_first_skipping_dotfiles() {
        let stamp = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let root = std::env::temp_dir().join(format!("notes_dir_listing_{stamp}"));
        let sub_zebra = root.join("Zebra");
        let sub_assets = root.join("assets");
        let sub_nested = sub_assets.join("My #100% Sub");
        let hidden_dir = root.join(".git");
        fs::create_dir_all(&sub_zebra).unwrap();
        fs::create_dir_all(&sub_nested).unwrap();
        fs::create_dir_all(&hidden_dir).unwrap();

        fs::write(root.join("README.md"), b"# Hello").unwrap();
        fs::write(root.join("notes.markdown"), b"# Notes").unwrap();
        fs::write(root.join("photo.PNG"), b"png").unwrap();
        fs::write(root.join("data.json"), b"{}").unwrap();
        fs::write(root.join("LICENSE"), b"MIT").unwrap();
        fs::write(root.join(".DS_Store"), b"hidden").unwrap();
        fs::write(sub_nested.join("child.txt"), b"nested").unwrap();

        #[cfg(unix)]
        let _ = std::os::unix::fs::symlink(root.join("does-not-exist"), root.join("broken-link"));

        let entries = directory_entries(&root).unwrap();
        let summary: Vec<(&str, bool, EntryKind)> = entries
            .iter()
            .map(|entry| (entry.name.as_str(), entry.is_dir, entry.kind))
            .collect();
        assert_eq!(
            summary,
            vec![
                ("assets", true, EntryKind::Folder),
                ("Zebra", true, EntryKind::Folder),
                ("data.json", false, EntryKind::File),
                ("LICENSE", false, EntryKind::File),
                ("notes.markdown", false, EntryKind::Markdown),
                ("photo.PNG", false, EntryKind::Image),
                ("README.md", false, EntryKind::Markdown),
            ]
        );

        // Nested subfolder listing and URL round-tripping with reserved characters.
        let sub_url = path_url(&sub_nested).unwrap();
        let round_tripped = local_path(&QUrl::from(&sub_url)).unwrap();
        let nested_entries = directory_entries(&round_tripped).unwrap();
        assert_eq!(nested_entries.len(), 1);
        assert_eq!(nested_entries[0].name, "child.txt");
        assert!(!nested_entries[0].is_dir);
        assert_eq!(nested_entries[0].kind, EntryKind::File);

        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn finds_ancestor_folders_inside_workspace() {
        let stamp = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let root = std::env::temp_dir().join(format!("notes_ancestors_{stamp}"));
        let workspace = root.join("workspace");
        let deep = workspace.join("projects").join("2026");
        let outside = root.join("other");
        fs::create_dir_all(&deep).unwrap();
        fs::create_dir_all(&outside).unwrap();

        let top_file = workspace.join("index.md");
        let nested_file = deep.join("plan.txt");
        let outside_file = outside.join("elsewhere.md");
        fs::write(&top_file, b"").unwrap();
        fs::write(&nested_file, b"").unwrap();
        fs::write(&outside_file, b"").unwrap();

        assert!(ancestor_folder_paths(&workspace, &top_file).is_empty());
        assert_eq!(
            ancestor_folder_paths(&workspace, &nested_file),
            vec![workspace.join("projects"), deep.clone()]
        );
        assert!(ancestor_folder_paths(&workspace, &outside_file).is_empty());

        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn resolves_encoded_folder_urls_for_workspace_watcher() {
        let path = if cfg!(windows) {
            Path::new("C:/Notes/My #100% Folder 📓")
        } else {
            Path::new("/Notes/My #100% Folder 📓")
        };
        let url = path_url(path).unwrap();
        let watched = ffi::watched_local_path_from_url(&url);
        assert_eq!(Path::new(String::from(&watched).as_str()), path);
    }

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
}
