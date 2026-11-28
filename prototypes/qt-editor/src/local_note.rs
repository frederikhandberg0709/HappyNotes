use std::{
    fs,
    path::{Path, PathBuf},
    pin::Pin,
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
        #[cxx_name = "listFolder"]
        fn list_folder(self: &LocalNote, url: &QUrl) -> QVariant;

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

#[derive(Default)]
pub struct LocalNoteRust {
    saved_source: QString,
    file: Option<DiskNote>,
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

    fn list_folder(&self, url: &QUrl) -> QVariant {
        let result = local_path(url).and_then(|folder| {
            let notes = markdown_files(&folder).map_err(|error| error.to_string())?;
            let notes: QList<QVariant> = notes
                .into_iter()
                .filter_map(|(name, path)| {
                    let url = path_url(&path)?;
                    let mut note = VariantMap::default();
                    note.insert(
                        QString::from("name"),
                        QVariant::from(&QString::from(name.as_str())),
                    );
                    note.insert(QString::from("url"), QVariant::from(&url));
                    Some(QVariant::from(&note))
                })
                .collect();
            let name = folder.file_name().unwrap_or(folder.as_os_str());
            let mut response = VariantMap::default();
            response.insert(
                QString::from("name"),
                QVariant::from(&QString::from(name.to_string_lossy().as_ref())),
            );
            response.insert(QString::from("notes"), QVariant::from(&notes));
            Ok(response)
        });
        match result {
            Ok(response) => QVariant::from(&response),
            Err(error) => result_field("error", &QString::from(&error)),
        }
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

fn local_path(url: &QUrl) -> Result<PathBuf, String> {
    url.to_local_file()
        .map(|path| PathBuf::from(String::from(&path)))
        .ok_or_else(|| "Choose a local file or folder.".into())
}

fn path_url(path: &Path) -> Option<QString> {
    let url = QUrl::from_local_file(&QString::from(path.to_str()?));
    // Provide one encoded form for both the list and the open note's identity in QML.
    Some(QString::from(url.to_encoded().to_string()))
}

fn markdown_files(folder: &Path) -> std::io::Result<Vec<(String, PathBuf)>> {
    let mut notes = Vec::new();
    for entry in fs::read_dir(folder)? {
        let entry = entry?;
        let path = entry.path();
        let is_markdown = path
            .extension()
            .and_then(|extension| extension.to_str())
            .is_some_and(|extension| {
                extension.eq_ignore_ascii_case("md") || extension.eq_ignore_ascii_case("markdown")
            });
        if is_markdown && path.is_file() {
            if let Ok(name) = entry.file_name().into_string() {
                notes.push((name, path));
            }
        }
    }
    notes.sort_by_cached_key(|(name, _)| (name.to_lowercase(), name.clone()));
    Ok(notes)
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
    std::str::from_utf8(bytes.strip_prefix(b"\xef\xbb\xbf").unwrap_or(bytes))
        .map_err(|_| "This file is not UTF-8 Markdown.".into())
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
    use super::{decode_source, encode_source, local_path, path_url};
    use cxx_qt_lib::QUrl;
    use std::path::Path;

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
    fn decodes_utf8_with_optional_bom_and_rejects_invalid_bytes() {
        assert_eq!(
            decode_source(b"\xef\xbb\xbf# Heading\r\n"),
            Ok("# Heading\r\n")
        );
        assert_eq!(decode_source("📝".as_bytes()), Ok("📝"));
        assert!(decode_source(b"\xef\xbb\xbf\xff").is_err());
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
