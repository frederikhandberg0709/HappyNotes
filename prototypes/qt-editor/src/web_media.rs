use std::{
    fs::{self, File, OpenOptions},
    io::{self, Read, Seek, SeekFrom, Write},
    path::{Component, Path, PathBuf},
};

use cxx_qt_lib::{QMap, QMapPair_QString_QVariant, QString, QStringList, QUrl, QVariant};
use notes_core::web_media::{
    build_sanitized_filename, decode_data_uri, extract_drop_candidates,
    extract_filename_from_content_disposition, extract_filename_from_url,
    format_markdown_media_embed, validate_media_bytes, MediaFormat,
};

use crate::local_note::{local_path, path_url};

const DEFAULT_MEDIA_FOLDER_NAME: &str = "Media";
const SNIFF_HEADER_BYTES: usize = 8192;
const MAX_COLLISION_ATTEMPTS: usize = 10_000;

type VariantMap = QMap<QMapPair_QString_QVariant>;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum MediaFolderMode {
    SpaceSubfolder = 0,
    SpaceRoot = 1,
    CurrentFileFolder = 2,
    CurrentFileSubfolder = 3,
}

impl MediaFolderMode {
    fn from_i32(value: i32) -> Self {
        match value {
            1 => Self::SpaceRoot,
            2 => Self::CurrentFileFolder,
            3 => Self::CurrentFileSubfolder,
            _ => Self::SpaceSubfolder,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
struct MediaDestination {
    mode: MediaFolderMode,
    subfolder: String,
}

impl Default for MediaDestination {
    fn default() -> Self {
        Self {
            mode: MediaFolderMode::SpaceSubfolder,
            subfolder: DEFAULT_MEDIA_FOLDER_NAME.to_string(),
        }
    }
}

#[cxx_qt::bridge]
mod ffi {
    unsafe extern "C++" {
        include!("cxx-qt-lib/qstring.h");
        type QString = cxx_qt_lib::QString;
        include!("cxx-qt-lib/qstringlist.h");
        type QStringList = cxx_qt_lib::QStringList;
        include!("cxx-qt-lib/qvariant.h");
        type QVariant = cxx_qt_lib::QVariant;
    }

    extern "RustQt" {
        #[qobject]
        #[qml_element]
        #[qproperty(i32, media_folder_mode, cxx_name = "mediaFolderMode")]
        #[qproperty(QString, media_folder_path, cxx_name = "mediaFolderPath")]
        type WebMediaStore = super::WebMediaStoreRust;

        #[qinvokable]
        #[cxx_name = "extractCandidates"]
        fn extract_candidates(
            self: &WebMediaStore,
            html: &QString,
            urls: &QStringList,
            text: &QString,
            has_direct_payload: bool,
            direct_mime: &QString,
        ) -> QString;

        #[qinvokable]
        #[cxx_name = "finalizeDownloadedFile"]
        fn finalize_downloaded_file(
            self: &WebMediaStore,
            temp_path: &QString,
            target_root: &QString,
            original_url: &QString,
            content_disposition: &QString,
            content_type: &QString,
            alt: &QString,
            note_dir: &QString,
            workspace_dir: &QString,
        ) -> QVariant;

        #[qinvokable]
        #[cxx_name = "saveDataUri"]
        fn save_data_uri(
            self: &WebMediaStore,
            data_uri: &QString,
            target_root: &QString,
            alt: &QString,
            note_dir: &QString,
            workspace_dir: &QString,
        ) -> QVariant;

        #[qinvokable]
        #[cxx_name = "importLocalFile"]
        fn import_local_file(
            self: &WebMediaStore,
            local_url: &QString,
            target_root: &QString,
            alt: &QString,
            note_dir: &QString,
            workspace_dir: &QString,
        ) -> QVariant;
    }
}

pub struct WebMediaStoreRust {
    media_folder_mode: i32,
    media_folder_path: QString,
}

impl Default for WebMediaStoreRust {
    fn default() -> Self {
        Self {
            media_folder_mode: MediaFolderMode::SpaceSubfolder as i32,
            media_folder_path: QString::from(DEFAULT_MEDIA_FOLDER_NAME),
        }
    }
}

struct SavedMediaResult {
    path: PathBuf,
    file_name: String,
    markdown_embed: String,
    is_video: bool,
}

impl ffi::WebMediaStore {
    fn media_destination(&self) -> MediaDestination {
        MediaDestination {
            mode: MediaFolderMode::from_i32(*self.media_folder_mode()),
            subfolder: String::from(self.media_folder_path()),
        }
    }

    fn extract_candidates(
        &self,
        html: &QString,
        urls: &QStringList,
        text: &QString,
        has_direct_payload: bool,
        direct_mime: &QString,
    ) -> QString {
        let html_str = String::from(html);
        let text_str = String::from(text);
        let direct_mime_str = String::from(direct_mime);
        let url_list: Vec<String> = urls.iter().map(String::from).collect();
        let candidates = extract_drop_candidates(
            &html_str,
            &url_list,
            &text_str,
            has_direct_payload,
            &direct_mime_str,
        );
        QString::from(serde_json::to_string(&candidates).unwrap_or_else(|_| "[]".into()))
    }

    #[allow(clippy::too_many_arguments)]
    fn finalize_downloaded_file(
        &self,
        temp_path: &QString,
        target_root: &QString,
        original_url: &QString,
        content_disposition: &QString,
        content_type: &QString,
        alt: &QString,
        note_dir: &QString,
        workspace_dir: &QString,
    ) -> QVariant {
        let temp = PathBuf::from(String::from(temp_path));
        let destination = self.media_destination();
        let result = finalize_temp_file_impl(
            &temp,
            &String::from(target_root),
            &String::from(original_url),
            &String::from(content_disposition),
            &String::from(content_type),
            &String::from(alt),
            &String::from(note_dir),
            &String::from(workspace_dir),
            &destination,
        );
        let _ = fs::remove_file(&temp);
        saved_result_to_variant(result)
    }

    fn save_data_uri(
        &self,
        data_uri: &QString,
        target_root: &QString,
        alt: &QString,
        note_dir: &QString,
        workspace_dir: &QString,
    ) -> QVariant {
        let destination = self.media_destination();
        let result = save_data_uri_impl(
            &String::from(data_uri),
            &String::from(target_root),
            &String::from(alt),
            &String::from(note_dir),
            &String::from(workspace_dir),
            &destination,
        );
        saved_result_to_variant(result)
    }

    fn import_local_file(
        &self,
        local_url: &QString,
        target_root: &QString,
        alt: &QString,
        note_dir: &QString,
        workspace_dir: &QString,
    ) -> QVariant {
        let destination = self.media_destination();
        let result = import_local_file_impl(
            &String::from(local_url),
            &String::from(target_root),
            &String::from(alt),
            &String::from(note_dir),
            &String::from(workspace_dir),
            &destination,
        );
        saved_result_to_variant(result)
    }
}

fn saved_result_to_variant(result: Result<SavedMediaResult, String>) -> QVariant {
    let mut map = VariantMap::default();
    match result {
        Ok(saved) => {
            let file_url = path_url(&saved.path).unwrap_or_default();
            map.insert(QString::from("ok"), QVariant::from(&true));
            map.insert(QString::from("fileUrl"), QVariant::from(&file_url));
            map.insert(
                QString::from("fileName"),
                QVariant::from(&QString::from(saved.file_name)),
            );
            map.insert(
                QString::from("markdownEmbed"),
                QVariant::from(&QString::from(saved.markdown_embed)),
            );
            map.insert(QString::from("isVideo"), QVariant::from(&saved.is_video));
        }
        Err(error) => {
            map.insert(QString::from("ok"), QVariant::from(&false));
            map.insert(QString::from("error"), QVariant::from(&QString::from(error)));
        }
    }
    QVariant::from(&map)
}

#[allow(clippy::too_many_arguments)]
fn finalize_temp_file_impl(
    temp_path: &Path,
    target_root: &str,
    original_url: &str,
    content_disposition: &str,
    content_type: &str,
    alt: &str,
    note_dir: &str,
    workspace_dir: &str,
    destination: &MediaDestination,
) -> Result<SavedMediaResult, String> {
    let root = resolve_directory_path(target_root)?
        .ok_or_else(|| "Save the document or open a Space before dropping media.".to_string())?;
    let document_dir = resolve_directory_path(note_dir).ok().flatten();
    let mut src = File::open(temp_path)
        .map_err(|err| format!("Could not read downloaded media: {err}"))?;

    let mut header = vec![0u8; SNIFF_HEADER_BYTES];
    let read_len = read_prefix(&mut src, &mut header)
        .map_err(|err| format!("Could not inspect downloaded media: {err}"))?;
    header.truncate(read_len);

    let preferred_name = extract_filename_from_content_disposition(content_disposition)
        .or_else(|| extract_filename_from_url(original_url));
    let content_type_hint = (!content_type.trim().is_empty()).then_some(content_type);
    let format = validate_media_bytes(&header, content_type_hint, preferred_name.as_deref())?;

    src.seek(SeekFrom::Start(0))
        .map_err(|err| format!("Could not rewind downloaded media: {err}"))?;

    let saved_path = save_stream_to_media_folder(
        &root,
        document_dir.as_deref(),
        destination,
        preferred_name.as_deref(),
        format,
        &mut src,
    )?;
    build_saved_result(saved_path, format, alt, note_dir, workspace_dir)
}

fn save_data_uri_impl(
    data_uri: &str,
    target_root: &str,
    alt: &str,
    note_dir: &str,
    workspace_dir: &str,
    destination: &MediaDestination,
) -> Result<SavedMediaResult, String> {
    let root = resolve_directory_path(target_root)?
        .ok_or_else(|| "Save the document or open a Space before dropping media.".to_string())?;
    let document_dir = resolve_directory_path(note_dir).ok().flatten();
    let decoded = decode_data_uri(data_uri)?;
    let format = validate_media_bytes(&decoded.bytes, Some(&decoded.mime_type), None)?;
    let mut cursor = io::Cursor::new(&decoded.bytes);
    let saved_path = save_stream_to_media_folder(
        &root,
        document_dir.as_deref(),
        destination,
        None,
        format,
        &mut cursor,
    )?;
    build_saved_result(saved_path, format, alt, note_dir, workspace_dir)
}

fn import_local_file_impl(
    local_url: &str,
    target_root: &str,
    alt: &str,
    note_dir: &str,
    workspace_dir: &str,
    destination: &MediaDestination,
) -> Result<SavedMediaResult, String> {
    let root = resolve_directory_path(target_root)?
        .ok_or_else(|| "Save the document or open a Space before dropping media.".to_string())?;
    let document_dir = resolve_directory_path(note_dir).ok().flatten();
    let source_path = resolve_file_path(local_url)?;
    let mut src = File::open(&source_path)
        .map_err(|err| format!("Could not open dropped file: {err}"))?;
    let mut header = vec![0u8; SNIFF_HEADER_BYTES];
    let read_len = read_prefix(&mut src, &mut header)
        .map_err(|err| format!("Could not inspect dropped file: {err}"))?;
    header.truncate(read_len);

    let preferred_name = source_path
        .file_name()
        .and_then(|name| name.to_str())
        .map(ToOwned::to_owned);
    let format = validate_media_bytes(&header, None, preferred_name.as_deref())?;

    // If the file already lives inside this workspace/root, reference it directly without duplicating.
    if let (Ok(canon_src), Ok(canon_root)) = (fs::canonicalize(&source_path), fs::canonicalize(&root))
    {
        if canon_src.starts_with(&canon_root) {
            return build_saved_result(canon_src, format, alt, note_dir, workspace_dir);
        }
    }

    src.seek(SeekFrom::Start(0))
        .map_err(|err| format!("Could not read dropped file: {err}"))?;
    let saved_path = save_stream_to_media_folder(
        &root,
        document_dir.as_deref(),
        destination,
        preferred_name.as_deref(),
        format,
        &mut src,
    )?;
    build_saved_result(saved_path, format, alt, note_dir, workspace_dir)
}

fn build_saved_result(
    saved_path: PathBuf,
    format: MediaFormat,
    alt: &str,
    note_dir: &str,
    workspace_dir: &str,
) -> Result<SavedMediaResult, String> {
    let file_name = saved_path
        .file_name()
        .and_then(|name| name.to_str())
        .unwrap_or("")
        .to_string();

    let note_base = resolve_directory_path(note_dir).ok().flatten();
    let workspace_base = resolve_directory_path(workspace_dir).ok().flatten();
    let base_dir = note_base.as_deref().or(workspace_base.as_deref());

    let relative = compute_relative_markdown_path(&saved_path, base_dir);
    let markdown_embed = format_markdown_media_embed(&relative, alt);

    Ok(SavedMediaResult {
        path: saved_path,
        file_name,
        markdown_embed,
        is_video: format.is_video(),
    })
}

fn parse_media_subfolder(raw: &str) -> Result<Vec<String>, String> {
    let normalized = raw.replace('\\', "/");
    let mut segments = Vec::new();
    for raw_part in normalized.split('/') {
        let part = raw_part.trim();
        if part.is_empty() || part == "." {
            continue;
        }
        if part == ".." {
            return Err("Media folder path cannot contain \"..\".".into());
        }
        if part.ends_with('.') {
            return Err("Media folder names cannot end with a period.".into());
        }
        if part
            .chars()
            .any(|ch| ch.is_control() || matches!(ch, ':' | '*' | '?' | '"' | '<' | '>' | '|'))
        {
            return Err("Media folder name contains unsupported characters.".into());
        }
        segments.push(part.to_string());
    }
    if segments.is_empty() {
        return Ok(vec![DEFAULT_MEDIA_FOLDER_NAME.to_string()]);
    }
    if segments[0].eq_ignore_ascii_case(".happynotes") {
        return Err("The .happynotes folder is reserved by HappyNotes.".into());
    }
    Ok(segments)
}

fn resolve_media_target_dir<'a>(
    root: &'a Path,
    document_dir: Option<&'a Path>,
    destination: &MediaDestination,
) -> Result<(&'a Path, Vec<String>, String), String> {
    let valid_document_dir = document_dir.filter(|dir| dir.is_dir());
    match destination.mode {
        MediaFolderMode::SpaceSubfolder => {
            let segments = parse_media_subfolder(&destination.subfolder)?;
            let label = format!("/{}", segments.join("/"));
            Ok((root, segments, label))
        }
        MediaFolderMode::SpaceRoot => Ok((root, Vec::new(), "the Space folder".to_string())),
        MediaFolderMode::CurrentFileFolder => {
            let base = valid_document_dir.unwrap_or(root);
            let label = if valid_document_dir.is_some() {
                "the current file's folder".to_string()
            } else {
                "the Space folder".to_string()
            };
            Ok((base, Vec::new(), label))
        }
        MediaFolderMode::CurrentFileSubfolder => {
            let segments = parse_media_subfolder(&destination.subfolder)?;
            let base = valid_document_dir.unwrap_or(root);
            let label = if valid_document_dir.is_some() {
                format!("./{}", segments.join("/"))
            } else {
                format!("/{}", segments.join("/"))
            };
            Ok((base, segments, label))
        }
    }
}

fn ensure_media_folder(
    base_dir: &Path,
    segments: &[String],
    display_label: &str,
) -> Result<PathBuf, String> {
    if !base_dir.is_dir() {
        return Err("The target folder could not be found.".into());
    }
    let mut current = base_dir.to_path_buf();
    for segment in segments {
        current.push(segment);
        match fs::symlink_metadata(&current) {
            Ok(meta) => {
                if meta.file_type().is_symlink() || !meta.is_dir() {
                    return Err(format!(
                        "Could not use {display_label} because a non-folder item already exists there."
                    ));
                }
            }
            Err(err) if err.kind() == io::ErrorKind::NotFound => {
                fs::create_dir(&current).map_err(|err| {
                    format!("Could not create the media folder ({display_label}): {err}")
                })?;
            }
            Err(err) => {
                return Err(format!(
                    "Could not access the media folder ({display_label}): {err}"
                ));
            }
        }
    }
    Ok(current)
}

fn save_stream_to_media_folder<R: Read>(
    root: &Path,
    document_dir: Option<&Path>,
    destination: &MediaDestination,
    preferred_name: Option<&str>,
    format: MediaFormat,
    reader: &mut R,
) -> Result<PathBuf, String> {
    let (base_dir, segments, display_label) =
        resolve_media_target_dir(root, document_dir, destination)?;
    let media_dir = ensure_media_folder(base_dir, &segments, &display_label)?;
    let (stem, ext) = build_sanitized_filename(preferred_name, format);

    for suffix in 0..MAX_COLLISION_ATTEMPTS {
        let candidate_name = if suffix == 0 {
            format!("{stem}.{ext}")
        } else {
            format!("{stem}-{suffix}.{ext}")
        };
        let candidate_path = media_dir.join(&candidate_name);
        match OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(&candidate_path)
        {
            Ok(mut dest) => {
                if let Err(err) = io::copy(reader, &mut dest).and_then(|_| dest.flush()) {
                    drop(dest);
                    let _ = fs::remove_file(&candidate_path);
                    return Err(format!("Could not save media file: {err}"));
                }
                return Ok(candidate_path);
            }
            Err(err) if err.kind() == io::ErrorKind::AlreadyExists => continue,
            Err(err) => return Err(format!("Could not create media file: {err}")),
        }
    }

    Err(format!(
        "Could not choose a unique filename in {display_label}."
    ))
}

fn compute_relative_markdown_path(target: &Path, base_dir: Option<&Path>) -> String {
    if let Some(base) = base_dir {
        let canon_target = fs::canonicalize(target).unwrap_or_else(|_| target.to_path_buf());
        let canon_base = fs::canonicalize(base).unwrap_or_else(|_| base.to_path_buf());
        if let Some(rel) = relative_posix_path(&canon_base, &canon_target) {
            return rel;
        }
    }
    target
        .to_string_lossy()
        .replace(std::path::MAIN_SEPARATOR, "/")
}

pub(crate) fn relative_posix_path(from_dir: &Path, to_file: &Path) -> Option<String> {
    let from_comps: Vec<_> = from_dir.components().collect();
    let to_comps: Vec<_> = to_file.components().collect();

    // Must share the same root/prefix (important on Windows drive letters).
    if from_comps.first() != to_comps.first() {
        return None;
    }

    let mut common = 0usize;
    while common < from_comps.len()
        && common < to_comps.len()
        && from_comps[common] == to_comps[common]
    {
        common += 1;
    }

    let mut parts: Vec<String> = Vec::new();
    for comp in &from_comps[common..] {
        if matches!(comp, Component::Normal(_)) {
            parts.push("..".to_string());
        }
    }
    for comp in &to_comps[common..] {
        match comp {
            Component::Normal(seg) => parts.push(seg.to_str()?.to_string()),
            Component::CurDir => {}
            _ => return None,
        }
    }
    if parts.is_empty() {
        return None;
    }
    Some(parts.join("/"))
}

fn resolve_directory_path(raw: &str) -> Result<Option<PathBuf>, String> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return Ok(None);
    }
    if trimmed.len() >= 5 && trimmed[..5].eq_ignore_ascii_case("file:") {
        let url = QUrl::from(&QString::from(trimmed));
        return local_path(&url).map(Some);
    }
    Ok(Some(PathBuf::from(trimmed)))
}

fn resolve_file_path(raw: &str) -> Result<PathBuf, String> {
    let trimmed = raw.trim();
    if trimmed.len() >= 5 && trimmed[..5].eq_ignore_ascii_case("file:") {
        let url = QUrl::from(&QString::from(trimmed));
        return local_path(&url);
    }
    Ok(PathBuf::from(trimmed))
}

fn read_prefix<R: Read>(reader: &mut R, buf: &mut [u8]) -> io::Result<usize> {
    let mut total = 0;
    while total < buf.len() {
        let n = reader.read(&mut buf[total..])?;
        if n == 0 {
            break;
        }
        total += n;
    }
    Ok(total)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::{SystemTime, UNIX_EPOCH};

    fn temp_workspace(tag: &str) -> PathBuf {
        let stamp = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let dir = std::env::temp_dir().join(format!("notes_web_media_{tag}_{stamp}"));
        fs::create_dir_all(&dir).unwrap();
        dir
    }

    #[test]
    fn saves_to_media_folder_and_appends_unique_suffix_on_collision() {
        let root = temp_workspace("collision");
        let sub_note_dir = root.join("Projects").join("Notes");
        fs::create_dir_all(&sub_note_dir).unwrap();

        let png_bytes = b"\x89PNG\r\n\x1a\nfake-png-payload";
        let tmp1 = root.join("dl1.tmp");
        let tmp2 = root.join("dl2.tmp");
        let tmp3 = root.join("dl3.tmp");
        fs::write(&tmp1, png_bytes).unwrap();
        fs::write(&tmp2, png_bytes).unwrap();
        fs::write(&tmp3, png_bytes).unwrap();

        let r1 = finalize_temp_file_impl(
            &tmp1,
            root.to_str().unwrap(),
            "https://example.com/assets/hero.png",
            "",
            "image/png",
            "Hero shot",
            root.to_str().unwrap(),
            root.to_str().unwrap(),
            &MediaDestination::default(),
        )
        .unwrap();
        assert_eq!(r1.file_name, "hero.png");
        assert_eq!(r1.markdown_embed, "![Hero shot](Media/hero.png)");
        assert!(root.join("Media/hero.png").is_file());

        let r2 = finalize_temp_file_impl(
            &tmp2,
            root.to_str().unwrap(),
            "https://example.com/assets/hero.png",
            "",
            "image/png",
            "",
            sub_note_dir.to_str().unwrap(),
            root.to_str().unwrap(),
            &MediaDestination::default(),
        )
        .unwrap();
        assert_eq!(r2.file_name, "hero-1.png");
        assert_eq!(r2.markdown_embed, "![](../../Media/hero-1.png)");
        assert!(root.join("Media/hero-1.png").is_file());

        let r3 = finalize_temp_file_impl(
            &tmp3,
            root.to_str().unwrap(),
            "https://example.com/assets/hero.png",
            "",
            "image/png",
            "Third",
            "",
            root.to_str().unwrap(),
            &MediaDestination::default(),
        )
        .unwrap();
        assert_eq!(r3.file_name, "hero-2.png");
        assert_eq!(r3.markdown_embed, "![Third](Media/hero-2.png)");
        assert!(root.join("Media/hero-2.png").is_file());

        // Existing assets were never overwritten and all three exist.
        assert_eq!(fs::read(root.join("Media/hero.png")).unwrap(), png_bytes);
        assert_eq!(fs::read(root.join("Media/hero-1.png")).unwrap(), png_bytes);
        assert_eq!(fs::read(root.join("Media/hero-2.png")).unwrap(), png_bytes);

        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn saves_data_uri_svg_and_rejects_html_payload() {
        let root = temp_workspace("data_uri");
        let svg_uri = "data:image/svg+xml,%3Csvg%20xmlns%3D%22http%3A%2F%2Fwww.w3.org%2F2000%2Fsvg%22%3E%3C%2Fsvg%3E";
        let saved = save_data_uri_impl(
            svg_uri,
            root.to_str().unwrap(),
            "Vector icon",
            root.to_str().unwrap(),
            root.to_str().unwrap(),
            &MediaDestination::default(),
        )
        .unwrap();
        assert_eq!(saved.file_name, "image.svg");
        assert_eq!(saved.markdown_embed, "![Vector icon](Media/image.svg)");
        assert!(!saved.is_video);

        let html_tmp = root.join("blocked.tmp");
        fs::write(&html_tmp, b"<!DOCTYPE html><html><body>Forbidden</body></html>").unwrap();
        let err = finalize_temp_file_impl(
            &html_tmp,
            root.to_str().unwrap(),
            "https://example.com/pic.png",
            "",
            "text/html",
            "",
            root.to_str().unwrap(),
            root.to_str().unwrap(),
            &MediaDestination::default(),
        )
        .err()
        .unwrap();
        assert!(err.contains("webpage"));

        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn saves_video_and_preserves_content_disposition_filename() {
        let root = temp_workspace("video");
        let mp4_tmp = root.join("clip.tmp");
        fs::write(&mp4_tmp, b"\x00\x00\x00\x18ftypmp42\x00\x00\x00\x00isommp42").unwrap();

        let saved = finalize_temp_file_impl(
            &mp4_tmp,
            root.to_str().unwrap(),
            "https://cdn.example.com/stream?id=42",
            r#"attachment; filename="Product Demo: v2?.mp4""#,
            "video/mp4",
            "Demo",
            root.to_str().unwrap(),
            root.to_str().unwrap(),
            &MediaDestination::default(),
        )
        .unwrap();
        assert!(saved.is_video);
        assert_eq!(saved.file_name, "Product Demo- v2.mp4");
        assert_eq!(
            saved.markdown_embed,
            "![Demo](<Media/Product%20Demo-%20v2.mp4>)"
        );
        // Ensure the generated Markdown embed parses and resolves back to the saved file!
        let spans = notes_core::document_spans(&saved.markdown_embed);
        assert_eq!(spans.media.len(), 1);
        let resolved = crate::local_note::resolve_local_media_path(
            &spans.media[0].reference,
            false,
            Some(&root),
            Some(&root),
        )
        .unwrap();
        assert!(crate::local_note::same_path(&resolved, &saved.path));

        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn respects_configured_media_folder_modes_and_nested_paths() {
        let root = temp_workspace("modes");
        let note_dir = root.join("Projects").join("Specs");
        fs::create_dir_all(&note_dir).unwrap();
        let png_bytes = b"\x89PNG\r\n\x1a\nfake-png-payload";

        let write_tmp = |name: &str| {
            let path = root.join(name);
            fs::write(&path, png_bytes).unwrap();
            path
        };

        // 1. Nested subfolder in Space
        let nested_dest = MediaDestination {
            mode: MediaFolderMode::SpaceSubfolder,
            subfolder: "/Assets/Images/".to_string(),
        };
        let nested = finalize_temp_file_impl(
            &write_tmp("t1.tmp"),
            root.to_str().unwrap(),
            "https://example.com/diagram.png",
            "",
            "image/png",
            "Diagram",
            note_dir.to_str().unwrap(),
            root.to_str().unwrap(),
            &nested_dest,
        )
        .unwrap();
        assert!(root.join("Assets/Images/diagram.png").is_file());
        assert_eq!(nested.markdown_embed, "![Diagram](../../Assets/Images/diagram.png)");

        // 2. Space root directly
        let root_dest = MediaDestination {
            mode: MediaFolderMode::SpaceRoot,
            subfolder: String::new(),
        };
        let at_root = finalize_temp_file_impl(
            &write_tmp("t2.tmp"),
            root.to_str().unwrap(),
            "https://example.com/cover.png",
            "",
            "image/png",
            "",
            note_dir.to_str().unwrap(),
            root.to_str().unwrap(),
            &root_dest,
        )
        .unwrap();
        assert!(root.join("cover.png").is_file());
        assert_eq!(at_root.markdown_embed, "![](../../cover.png)");

        // 3. Same folder as current file
        let same_dir_dest = MediaDestination {
            mode: MediaFolderMode::CurrentFileFolder,
            subfolder: String::new(),
        };
        let same_dir = finalize_temp_file_impl(
            &write_tmp("t3.tmp"),
            root.to_str().unwrap(),
            "https://example.com/local.png",
            "",
            "image/png",
            "",
            note_dir.to_str().unwrap(),
            root.to_str().unwrap(),
            &same_dir_dest,
        )
        .unwrap();
        assert!(note_dir.join("local.png").is_file());
        assert_eq!(same_dir.markdown_embed, "![](local.png)");

        // 4. Same folder as current file falls back to Space root when note is unsaved
        let untitled_same_dir = finalize_temp_file_impl(
            &write_tmp("t4.tmp"),
            root.to_str().unwrap(),
            "https://example.com/untitled.png",
            "",
            "image/png",
            "",
            "",
            root.to_str().unwrap(),
            &same_dir_dest,
        )
        .unwrap();
        assert!(root.join("untitled.png").is_file());
        assert_eq!(untitled_same_dir.markdown_embed, "![](untitled.png)");

        // 5. Subfolder in current file's folder
        let local_sub_dest = MediaDestination {
            mode: MediaFolderMode::CurrentFileSubfolder,
            subfolder: "attachments".to_string(),
        };
        let local_sub = finalize_temp_file_impl(
            &write_tmp("t5.tmp"),
            root.to_str().unwrap(),
            "https://example.com/sketch.png",
            "",
            "image/png",
            "Sketch",
            note_dir.to_str().unwrap(),
            root.to_str().unwrap(),
            &local_sub_dest,
        )
        .unwrap();
        assert!(note_dir.join("attachments/sketch.png").is_file());
        assert_eq!(local_sub.markdown_embed, "![Sketch](attachments/sketch.png)");

        // 6. Subfolder in current file's folder falls back to Space subfolder when unsaved
        let untitled_sub = finalize_temp_file_impl(
            &write_tmp("t6.tmp"),
            root.to_str().unwrap(),
            "https://example.com/fallback.png",
            "",
            "image/png",
            "",
            "",
            root.to_str().unwrap(),
            &local_sub_dest,
        )
        .unwrap();
        assert!(root.join("attachments/fallback.png").is_file());
        assert_eq!(untitled_sub.markdown_embed, "![](attachments/fallback.png)");

        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn validates_and_rejects_unsafe_media_subfolders() {
        assert_eq!(parse_media_subfolder("").unwrap(), vec!["Media"]);
        assert_eq!(parse_media_subfolder(" /./Media/ ").unwrap(), vec!["Media"]);
        assert_eq!(
            parse_media_subfolder(r"Assets\Images\2026").unwrap(),
            vec!["Assets", "Images", "2026"]
        );
        assert!(parse_media_subfolder("../escape").is_err());
        assert!(parse_media_subfolder("Assets/../escape").is_err());
        assert!(parse_media_subfolder(".happynotes/media").is_err());
        assert!(parse_media_subfolder(".HappyNotes").is_err());
        assert!(parse_media_subfolder("bad:name").is_err());
        assert!(parse_media_subfolder("trailing.").is_err());
    }
}
