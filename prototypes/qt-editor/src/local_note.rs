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
        #[cxx_name = "setClipboardText"]
        fn set_clipboard_text(text: &QString);

        include!("workspace_watcher.h");
        #[cxx_name = "registerWorkspaceQmlTypes"]
        pub fn register_workspace_qml_types();
        #[allow(dead_code)]
        #[cxx_name = "watchedLocalPathFromUrl"]
        fn watched_local_path_from_url(url_or_path: &QString) -> QString;
        #[cxx_name = "trashLocalPath"]
        fn trash_local_path(local_path: &QString) -> QString;
        #[cxx_name = "revealLocalPath"]
        fn reveal_local_path(local_path: &QString) -> QString;
        #[cxx_name = "copyFileUrlToClipboard"]
        fn copy_file_url_to_clipboard(local_path: &QString) -> QString;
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

        #[qinvokable]
        #[cxx_name = "rebindFilePath"]
        fn rebind_file_path(self: Pin<&mut LocalNote>, new_url: &QUrl) -> bool;

        #[qinvokable]
        #[cxx_name = "createMarkdownFile"]
        fn create_markdown_file(self: &LocalNote, folder_url: &QUrl) -> QVariant;

        #[qinvokable]
        #[cxx_name = "createFolder"]
        fn create_folder(self: &LocalNote, parent_url: &QUrl) -> QVariant;

        #[qinvokable]
        #[cxx_name = "renameItem"]
        fn rename_item(self: &LocalNote, url: &QUrl, new_name: &QString) -> QVariant;

        #[qinvokable]
        #[cxx_name = "duplicateItem"]
        fn duplicate_item(self: &LocalNote, url: &QUrl) -> QVariant;

        #[qinvokable]
        #[cxx_name = "trashItem"]
        fn trash_item(self: &LocalNote, url: &QUrl) -> QVariant;

        #[qinvokable]
        #[cxx_name = "revealInFileManager"]
        fn reveal_in_file_manager(self: &LocalNote, url: &QUrl) -> QString;

        #[qinvokable]
        #[cxx_name = "copyFileToClipboard"]
        fn copy_file_to_clipboard(self: &LocalNote, url: &QUrl) -> QString;

        #[qinvokable]
        #[cxx_name = "copyTextToClipboard"]
        fn copy_text_to_clipboard(self: &LocalNote, text: &QString);

        #[qinvokable]
        #[cxx_name = "localFilePath"]
        fn local_file_path(self: &LocalNote, url: &QUrl) -> QString;

        #[qinvokable]
        #[cxx_name = "splitFileName"]
        fn split_file_name(self: &LocalNote, name: &QString) -> QVariant;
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

    fn rebind_file_path(mut self: Pin<&mut Self>, new_url: &QUrl) -> bool {
        let Ok(new_path) = local_path(new_url) else {
            return false;
        };
        let mut note = self.as_mut().rust_mut();
        let Some(file) = note.file.as_mut() else {
            return false;
        };
        file.path = new_path;
        true
    }

    fn create_markdown_file(&self, folder_url: &QUrl) -> QVariant {
        let result = local_path(folder_url).and_then(|folder| create_markdown_file_in(&folder));
        match result {
            Ok(entry) => directory_entry_variant(&entry),
            Err(error) => result_field("error", &QString::from(&error)),
        }
    }

    fn create_folder(&self, parent_url: &QUrl) -> QVariant {
        let result = local_path(parent_url).and_then(|parent| create_folder_in(&parent));
        match result {
            Ok(entry) => directory_entry_variant(&entry),
            Err(error) => result_field("error", &QString::from(&error)),
        }
    }

    fn rename_item(&self, url: &QUrl, new_name: &QString) -> QVariant {
        let new_name_str = String::from(new_name);
        let result = local_path(url).and_then(|current| {
            let old_url = path_url(&current)
                .ok_or_else(|| "The item path is not valid Unicode.".to_string())?;
            let (new_path, clean_name, is_dir, unchanged) =
                rename_local_item(&current, &new_name_str)?;
            let new_url = path_url(&new_path)
                .ok_or_else(|| "The renamed path is not valid Unicode.".to_string())?;
            let kind = if is_dir {
                EntryKind::Folder
            } else {
                classify_file_kind(&new_path)
            };
            Ok((old_url, new_url, clean_name, is_dir, kind, unchanged))
        });

        match result {
            Ok((old_url, new_url, name, is_dir, kind, unchanged)) => {
                let mut map = VariantMap::default();
                map.insert(QString::from("oldUrl"), QVariant::from(&old_url));
                map.insert(QString::from("url"), QVariant::from(&new_url));
                map.insert(
                    QString::from("name"),
                    QVariant::from(&QString::from(name.as_str())),
                );
                insert_display_name_fields(&mut map, &name, is_dir);
                map.insert(QString::from("isDir"), QVariant::from(&is_dir));
                map.insert(
                    QString::from("kind"),
                    QVariant::from(&QString::from(kind.as_str())),
                );
                map.insert(QString::from("unchanged"), QVariant::from(&unchanged));
                QVariant::from(&map)
            }
            Err(error) => result_field("error", &QString::from(&error)),
        }
    }

    fn duplicate_item(&self, url: &QUrl) -> QVariant {
        let result = local_path(url).and_then(|source| duplicate_local_item(&source));
        match result {
            Ok(entry) => directory_entry_variant(&entry),
            Err(error) => result_field("error", &QString::from(&error)),
        }
    }

    fn trash_item(&self, url: &QUrl) -> QVariant {
        let result = local_path(url).and_then(|path| {
            let encoded_url = path_url(&path)
                .ok_or_else(|| "The item path is not valid Unicode.".to_string())?;
            let is_dir = fs::metadata(&path).map(|m| m.is_dir()).unwrap_or(false);
            let path_str = path
                .to_str()
                .ok_or_else(|| "The item path is not valid Unicode.".to_string())?;
            let error = ffi::trash_local_path(&QString::from(path_str));
            if !error.is_empty() {
                return Err(String::from(&error));
            }
            Ok((encoded_url, is_dir))
        });

        match result {
            Ok((encoded_url, is_dir)) => {
                let mut map = VariantMap::default();
                let ok = true;
                map.insert(QString::from("ok"), QVariant::from(&ok));
                map.insert(QString::from("url"), QVariant::from(&encoded_url));
                map.insert(QString::from("isDir"), QVariant::from(&is_dir));
                QVariant::from(&map)
            }
            Err(error) => result_field("error", &QString::from(&error)),
        }
    }

    fn reveal_in_file_manager(&self, url: &QUrl) -> QString {
        let result = local_path(url).and_then(|path| {
            let path_str = path
                .to_str()
                .ok_or_else(|| "The item path is not valid Unicode.".to_string())?;
            let error = ffi::reveal_local_path(&QString::from(path_str));
            if !error.is_empty() {
                return Err(String::from(&error));
            }
            Ok(())
        });
        error_message(result)
    }

    fn copy_file_to_clipboard(&self, url: &QUrl) -> QString {
        let result = local_path(url).and_then(|path| {
            let path_str = path
                .to_str()
                .ok_or_else(|| "The item path is not valid Unicode.".to_string())?;
            let error = ffi::copy_file_url_to_clipboard(&QString::from(path_str));
            if !error.is_empty() {
                return Err(String::from(&error));
            }
            Ok(())
        });
        error_message(result)
    }

    fn copy_text_to_clipboard(&self, text: &QString) {
        ffi::set_clipboard_text(text);
    }

    fn local_file_path(&self, url: &QUrl) -> QString {
        local_path(url)
            .ok()
            .and_then(|path| path.to_str().map(QString::from))
            .unwrap_or_default()
    }

    fn split_file_name(&self, name: &QString) -> QVariant {
        let name_str = String::from(name);
        let display = parse_file_display_name(&name_str);
        let mut map = VariantMap::default();
        map.insert(
            QString::from("baseName"),
            QVariant::from(&QString::from(display.base_name)),
        );
        map.insert(
            QString::from("extension"),
            QVariant::from(&QString::from(display.full_extension)),
        );
        map.insert(
            QString::from("visibleExtension"),
            QVariant::from(&QString::from(display.visible_extension)),
        );
        QVariant::from(&map)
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

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) struct FileDisplayName<'a> {
    pub base_name: &'a str,
    pub full_extension: &'a str,
    pub visible_extension: &'a str,
}

impl FileDisplayName<'_> {
    pub(crate) fn display_title(&self) -> String {
        let mut out = String::with_capacity(self.base_name.len() + self.visible_extension.len());
        out.push_str(self.base_name);
        out.push_str(self.visible_extension);
        out
    }
}

/// Parse a filename into its base name, full on-disk extension, and visible display extension.
///
/// Mirrors the AppKit `FileDisplayName` rules:
/// - `.note.json` hides `.json` and displays `.note` while preserving `note.json` on disk.
/// - `.canvas.json` hides `.json` and displays `.canvas` while preserving `canvas.json` on disk.
/// - All other files display their trailing `.ext` extension as-is.
/// - Extensionless names, dotfiles (e.g. `.gitignore`), and trailing dots have no extension.
pub(crate) fn parse_file_display_name(name: &str) -> FileDisplayName<'_> {
    const NOTE_SUFFIX: &str = ".note.json";
    const CANVAS_SUFFIX: &str = ".canvas.json";

    if name.len() > NOTE_SUFFIX.len()
        && name
            .get(name.len() - NOTE_SUFFIX.len()..)
            .is_some_and(|tail| tail.eq_ignore_ascii_case(NOTE_SUFFIX))
    {
        return FileDisplayName {
            base_name: &name[..name.len() - NOTE_SUFFIX.len()],
            full_extension: "note.json",
            visible_extension: ".note",
        };
    }

    if name.len() > CANVAS_SUFFIX.len()
        && name
            .get(name.len() - CANVAS_SUFFIX.len()..)
            .is_some_and(|tail| tail.eq_ignore_ascii_case(CANVAS_SUFFIX))
    {
        return FileDisplayName {
            base_name: &name[..name.len() - CANVAS_SUFFIX.len()],
            full_extension: "canvas.json",
            visible_extension: ".canvas",
        };
    }

    let Some(dot) = name.rfind('.') else {
        return FileDisplayName {
            base_name: name,
            full_extension: "",
            visible_extension: "",
        };
    };
    if dot == 0 || dot + 1 >= name.len() {
        return FileDisplayName {
            base_name: name,
            full_extension: "",
            visible_extension: "",
        };
    }
    FileDisplayName {
        base_name: &name[..dot],
        full_extension: &name[dot + 1..],
        visible_extension: &name[dot..],
    }
}

fn insert_display_name_fields(map: &mut VariantMap, name: &str, is_dir: bool) {
    if is_dir {
        map.insert(QString::from("baseName"), QVariant::from(&QString::from(name)));
        map.insert(
            QString::from("visibleExtension"),
            QVariant::from(&QString::default()),
        );
    } else {
        let display = parse_file_display_name(name);
        map.insert(
            QString::from("baseName"),
            QVariant::from(&QString::from(display.base_name)),
        );
        map.insert(
            QString::from("visibleExtension"),
            QVariant::from(&QString::from(display.visible_extension)),
        );
    }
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
            insert_display_name_fields(&mut item, &entry.name, entry.is_dir);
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

fn directory_entry_variant(entry: &DirectoryEntry) -> QVariant {
    let Some(url) = path_url(&entry.path) else {
        return result_field(
            "error",
            &QString::from("The item path is not valid Unicode."),
        );
    };
    let mut item = VariantMap::default();
    item.insert(
        QString::from("name"),
        QVariant::from(&QString::from(entry.name.as_str())),
    );
    insert_display_name_fields(&mut item, &entry.name, entry.is_dir);
    item.insert(QString::from("url"), QVariant::from(&url));
    item.insert(QString::from("isDir"), QVariant::from(&entry.is_dir));
    item.insert(
        QString::from("kind"),
        QVariant::from(&QString::from(entry.kind.as_str())),
    );
    QVariant::from(&item)
}

fn validate_item_name(raw: &str) -> Result<String, String> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return Err("Name cannot be empty.".into());
    }
    if trimmed == "." || trimmed == ".." {
        return Err("Invalid name.".into());
    }
    if trimmed.contains('/') || trimmed.contains('\\') || trimmed.contains('\0') {
        return Err("Name cannot contain path separators.".into());
    }
    Ok(trimmed.to_string())
}

fn split_name_and_extension(name: &str) -> (&str, &str) {
    let display = parse_file_display_name(name);
    (display.base_name, display.full_extension)
}

fn strip_copy_suffix(base: &str) -> &str {
    if let Some(prefix) = base.strip_suffix(" Copy") {
        return prefix;
    }
    if let Some(pos) = base.rfind(" Copy ") {
        let digits = &base[pos + " Copy ".len()..];
        if !digits.is_empty() && digits.bytes().all(|b| b.is_ascii_digit()) {
            return &base[..pos];
        }
    }
    base
}

fn create_markdown_file_in(folder: &Path) -> Result<DirectoryEntry, String> {
    if !folder.is_dir() {
        return Err("The target location is not a folder.".into());
    }
    let mut counter: u32 = 1;
    loop {
        let name = if counter == 1 {
            "New File.md".to_string()
        } else {
            format!("New File {counter}.md")
        };
        let candidate = folder.join(&name);
        match fs::OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(&candidate)
        {
            Ok(_) => {
                return Ok(DirectoryEntry {
                    name,
                    path: candidate,
                    is_dir: false,
                    kind: EntryKind::Markdown,
                });
            }
            Err(err) if err.kind() == std::io::ErrorKind::AlreadyExists => {
                counter = counter
                    .checked_add(1)
                    .ok_or_else(|| "Could not choose a unique file name.".to_string())?;
            }
            Err(err) => return Err(err.to_string()),
        }
    }
}

fn create_folder_in(parent: &Path) -> Result<DirectoryEntry, String> {
    if !parent.is_dir() {
        return Err("The target location is not a folder.".into());
    }
    let mut counter: u32 = 1;
    loop {
        let name = if counter == 1 {
            "New Folder".to_string()
        } else {
            format!("New Folder {counter}")
        };
        let candidate = parent.join(&name);
        match fs::create_dir(&candidate) {
            Ok(()) => {
                return Ok(DirectoryEntry {
                    name,
                    path: candidate,
                    is_dir: true,
                    kind: EntryKind::Folder,
                });
            }
            Err(err) if err.kind() == std::io::ErrorKind::AlreadyExists => {
                counter = counter
                    .checked_add(1)
                    .ok_or_else(|| "Could not choose a unique folder name.".to_string())?;
            }
            Err(err) => return Err(err.to_string()),
        }
    }
}

fn rename_local_item(
    current: &Path,
    new_name: &str,
) -> Result<(PathBuf, String, bool, bool), String> {
    let metadata = fs::symlink_metadata(current).map_err(|err| err.to_string())?;
    let is_dir = metadata.is_dir();
    let clean_name = validate_item_name(new_name)?;

    if current.file_name().and_then(|n| n.to_str()) == Some(clean_name.as_str()) {
        return Ok((current.to_path_buf(), clean_name, is_dir, true));
    }

    let parent = current
        .parent()
        .ok_or_else(|| "Cannot rename a root path.".to_string())?;
    let target = parent.join(&clean_name);

    if target.exists() {
        if same_path(current, &target) {
            // Capitalization-only rename on a case-insensitive filesystem:
            // move via a temporary sibling so the new casing is applied.
            let mut step: u32 = 0;
            let temp = loop {
                let candidate = parent.join(format!(
                    ".notes_rename_{}_{}",
                    std::process::id(),
                    step
                ));
                if !candidate.exists() {
                    break candidate;
                }
                step += 1;
            };
            fs::rename(current, &temp).map_err(|err| err.to_string())?;
            if let Err(err) = fs::rename(&temp, &target) {
                let _ = fs::rename(&temp, current);
                return Err(err.to_string());
            }
            return Ok((target, clean_name, is_dir, false));
        }
        return Err(format!("An item named “{clean_name}” already exists."));
    }

    fs::rename(current, &target).map_err(|err| err.to_string())?;
    Ok((target, clean_name, is_dir, false))
}

fn duplicate_local_item(source: &Path) -> Result<DirectoryEntry, String> {
    let metadata = fs::metadata(source).map_err(|err| err.to_string())?;
    let is_dir = metadata.is_dir();
    if !is_dir && !metadata.is_file() {
        return Err("Only regular files and folders can be duplicated.".into());
    }

    let parent = source
        .parent()
        .ok_or_else(|| "Cannot duplicate a root path.".to_string())?;
    let name = source
        .file_name()
        .and_then(|n| n.to_str())
        .ok_or_else(|| "The item name is not valid Unicode.".to_string())?;

    let (base, ext) = if is_dir {
        (strip_copy_suffix(name), "")
    } else {
        let (raw_base, ext) = split_name_and_extension(name);
        (strip_copy_suffix(raw_base), ext)
    };

    let mut counter: u32 = 1;
    let (dest_name, dest_path) = loop {
        let stem = if counter == 1 {
            format!("{base} Copy")
        } else {
            format!("{base} Copy {counter}")
        };
        let candidate_name = if ext.is_empty() {
            stem
        } else {
            format!("{stem}.{ext}")
        };
        let candidate_path = parent.join(&candidate_name);
        if !candidate_path.exists() {
            break (candidate_name, candidate_path);
        }
        counter = counter
            .checked_add(1)
            .ok_or_else(|| "Could not choose a unique copy name.".to_string())?;
    };

    if is_dir {
        copy_dir_recursive(source, &dest_path).map_err(|err| err.to_string())?;
        Ok(DirectoryEntry {
            name: dest_name,
            path: dest_path,
            is_dir: true,
            kind: EntryKind::Folder,
        })
    } else {
        fs::copy(source, &dest_path).map_err(|err| err.to_string())?;
        let kind = classify_file_kind(&dest_path);
        Ok(DirectoryEntry {
            name: dest_name,
            path: dest_path,
            is_dir: false,
            kind,
        })
    }
}

fn copy_dir_recursive(src: &Path, dst: &Path) -> std::io::Result<()> {
    fs::create_dir(dst)?;
    for entry in fs::read_dir(src)? {
        let entry = entry?;
        let file_type = entry.file_type()?;
        let src_path = entry.path();
        let dst_path = dst.join(entry.file_name());
        if file_type.is_dir() {
            copy_dir_recursive(&src_path, &dst_path)?;
        } else if file_type.is_file() {
            fs::copy(&src_path, &dst_path)?;
        } else if file_type.is_symlink() {
            // Copy symlink targets safely when pointing to regular files.
            if let Ok(meta) = fs::metadata(&src_path) {
                if meta.is_file() {
                    fs::copy(&src_path, &dst_path)?;
                }
            }
        }
    }
    Ok(())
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

    #[test]
    fn creates_unique_markdown_files_and_folders() {
        let stamp = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let root = std::env::temp_dir().join(format!("notes_create_items_{stamp}"));
        fs::create_dir_all(&root).unwrap();

        let f1 = super::create_markdown_file_in(&root).unwrap();
        let f2 = super::create_markdown_file_in(&root).unwrap();
        assert_eq!(f1.name, "New File.md");
        assert_eq!(f2.name, "New File 2.md");
        assert_eq!(f1.kind, EntryKind::Markdown);
        assert!(f1.path.is_file() && f2.path.is_file());

        let d1 = super::create_folder_in(&root).unwrap();
        let d2 = super::create_folder_in(&root).unwrap();
        assert_eq!(d1.name, "New Folder");
        assert_eq!(d2.name, "New Folder 2");
        assert!(d1.is_dir && d2.is_dir);
        assert!(d1.path.is_dir() && d2.path.is_dir());

        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn duplicates_files_and_folders_with_copy_numbering() {
        let stamp = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let root = std::env::temp_dir().join(format!("notes_duplicate_items_{stamp}"));
        fs::create_dir_all(&root).unwrap();

        let note = root.join("Meeting.md");
        fs::write(&note, b"# Notes").unwrap();
        let copy1 = super::duplicate_local_item(&note).unwrap();
        let copy2 = super::duplicate_local_item(&note).unwrap();
        let copy_of_copy = super::duplicate_local_item(&copy1.path).unwrap();
        assert_eq!(copy1.name, "Meeting Copy.md");
        assert_eq!(copy2.name, "Meeting Copy 2.md");
        assert_eq!(copy_of_copy.name, "Meeting Copy 3.md");
        assert_eq!(fs::read(&copy1.path).unwrap(), b"# Notes");

        let folder = root.join("Projects");
        fs::create_dir_all(folder.join("Sub")).unwrap();
        fs::write(folder.join("Sub").join("todo.md"), b"- item").unwrap();
        let folder_copy = super::duplicate_local_item(&folder).unwrap();
        assert_eq!(folder_copy.name, "Projects Copy");
        assert!(folder_copy.is_dir);
        assert_eq!(
            fs::read(folder_copy.path.join("Sub").join("todo.md")).unwrap(),
            b"- item"
        );

        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn renames_items_validates_names_and_handles_case_changes() {
        let stamp = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let root = std::env::temp_dir().join(format!("notes_rename_items_{stamp}"));
        fs::create_dir_all(&root).unwrap();

        let file_a = root.join("alpha.md");
        let file_b = root.join("beta.md");
        fs::write(&file_a, b"A").unwrap();
        fs::write(&file_b, b"B").unwrap();

        assert!(super::rename_local_item(&file_a, "   ").is_err());
        assert!(super::rename_local_item(&file_a, "a/b.md").is_err());
        assert!(super::rename_local_item(&file_a, "..").is_err());
        assert!(super::rename_local_item(&file_a, "beta.md").is_err());

        // Same name is a clean no-op.
        let (_, _, _, unchanged) = super::rename_local_item(&file_a, "alpha.md").unwrap();
        assert!(unchanged);

        // Capitalization-only rename works even on case-insensitive filesystems.
        let (cased_path, cased_name, is_dir, unchanged) =
            super::rename_local_item(&file_a, "Alpha.md").unwrap();
        assert!(!is_dir);
        assert!(!unchanged);
        assert_eq!(cased_name, "Alpha.md");
        assert_eq!(fs::read(&cased_path).unwrap(), b"A");

        // Regular rename.
        let (renamed_path, renamed_name, _, _) =
            super::rename_local_item(&cased_path, "gamma.md").unwrap();
        assert_eq!(renamed_name, "gamma.md");
        assert!(renamed_path.is_file());
        assert_eq!(fs::read(&renamed_path).unwrap(), b"A");

        // File name splitting preserves extensions and dotfiles, including compound note/canvas suffixes.
        assert_eq!(super::split_name_and_extension("Notes.md"), ("Notes", "md"));
        assert_eq!(super::split_name_and_extension("archive.tar.gz"), ("archive.tar", "gz"));
        assert_eq!(super::split_name_and_extension("README"), ("README", ""));
        assert_eq!(super::split_name_and_extension(".gitignore"), (".gitignore", ""));
        assert_eq!(
            super::split_name_and_extension("Meeting.note.json"),
            ("Meeting", "note.json")
        );
        assert_eq!(
            super::split_name_and_extension("Board.canvas.json"),
            ("Board", "canvas.json")
        );

        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn parses_file_display_names_matching_appkit_extension_rules() {
        let md = super::parse_file_display_name("My Document.md");
        assert_eq!(md.base_name, "My Document");
        assert_eq!(md.full_extension, "md");
        assert_eq!(md.visible_extension, ".md");
        assert_eq!(md.display_title(), "My Document.md");

        let note = super::parse_file_display_name("Project Plan.note.json");
        assert_eq!(note.base_name, "Project Plan");
        assert_eq!(note.full_extension, "note.json");
        assert_eq!(note.visible_extension, ".note");
        assert_eq!(note.display_title(), "Project Plan.note");

        let note_upper = super::parse_file_display_name("Project Plan.NOTE.JSON");
        assert_eq!(note_upper.base_name, "Project Plan");
        assert_eq!(note_upper.full_extension, "note.json");
        assert_eq!(note_upper.visible_extension, ".note");

        let canvas = super::parse_file_display_name("Brainstorm.canvas.json");
        assert_eq!(canvas.base_name, "Brainstorm");
        assert_eq!(canvas.full_extension, "canvas.json");
        assert_eq!(canvas.visible_extension, ".canvas");
        assert_eq!(canvas.display_title(), "Brainstorm.canvas");

        let image = super::parse_file_display_name("Vacation 📓.PNG");
        assert_eq!(image.base_name, "Vacation 📓");
        assert_eq!(image.full_extension, "PNG");
        assert_eq!(image.visible_extension, ".PNG");

        let multi = super::parse_file_display_name("archive.tar.gz");
        assert_eq!(multi.base_name, "archive.tar");
        assert_eq!(multi.full_extension, "gz");
        assert_eq!(multi.visible_extension, ".gz");

        let plain = super::parse_file_display_name("README");
        assert_eq!(plain.base_name, "README");
        assert_eq!(plain.full_extension, "");
        assert_eq!(plain.visible_extension, "");

        let dotfile = super::parse_file_display_name(".gitignore");
        assert_eq!(dotfile.base_name, ".gitignore");
        assert_eq!(dotfile.full_extension, "");
        assert_eq!(dotfile.visible_extension, "");

        let dot_note = super::parse_file_display_name(".note.json");
        assert_eq!(dot_note.base_name, ".note");
        assert_eq!(dot_note.full_extension, "json");
        assert_eq!(dot_note.visible_extension, ".json");

        let dot_json = super::parse_file_display_name(".eslintrc.json");
        assert_eq!(dot_json.base_name, ".eslintrc");
        assert_eq!(dot_json.full_extension, "json");
        assert_eq!(dot_json.visible_extension, ".json");

        let trailing_dot = super::parse_file_display_name("draft.");
        assert_eq!(trailing_dot.base_name, "draft.");
        assert_eq!(trailing_dot.full_extension, "");
        assert_eq!(trailing_dot.visible_extension, "");
    }
}
