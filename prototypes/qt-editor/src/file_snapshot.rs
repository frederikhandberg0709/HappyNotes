use std::{
    fs,
    path::{Path, PathBuf},
};

use cxx_qt_lib::{QByteArray, QImage, QString, QUrl};
use serde_json::{json, Value};
use uuid::Uuid;

use crate::local_note::{local_path, write_file_atomically};

#[cxx::bridge]
mod ffi {
    unsafe extern "C++" {
        include!("cxx-qt-lib/qbytearray.h");
        type QByteArray = cxx_qt_lib::QByteArray;
        include!("cxx-qt-lib/qimage.h");
        type QImage = cxx_qt_lib::QImage;
        include!("cxx-qt-lib/qstring.h");
        type QString = cxx_qt_lib::QString;

        include!("editor_document.h");
        #[cxx_name = "snapshotContentHash"]
        fn snapshot_content_hash(bytes: &QByteArray) -> QString;
        #[cxx_name = "readSnapshotMetadata"]
        fn read_snapshot_metadata(path: &QString) -> QString;
        #[cxx_name = "encodeSnapshot"]
        fn encode_snapshot(
            image: &QImage,
            metadata: &QString,
            width: i32,
            height: i32,
            corner_radius: f64,
        ) -> QByteArray;
    }
}

pub(crate) fn content_hash(bytes: &[u8]) -> QString {
    ffi::snapshot_content_hash(&QByteArray::from(bytes))
}

/// Encodes `image` as a PNG scaled to `size`.
pub(crate) fn encode_png(image: &QImage, (width, height): (i32, i32)) -> Option<Vec<u8>> {
    let bytes = ffi::encode_snapshot(image, &QString::from("{}"), width, height, 0.0);
    (!bytes.is_empty()).then(|| bytes.as_slice().to_vec())
}

pub(crate) fn read_snapshot(
    path: &Path,
    root: &Path,
    version: u64,
    style: &QString,
    revision_is_current: impl FnOnce(&Value) -> bool,
) -> Option<QString> {
    let snapshot = snapshot_path(path, root, false)?;
    let metadata: Value = serde_json::from_str(&String::from(&ffi::read_snapshot_metadata(
        &QString::from(snapshot.to_str()?),
    )))
    .ok()?;
    if metadata["version"].as_u64() != Some(version)
        || metadata["style"].as_str()? != String::from(style)
        || !revision_is_current(&metadata["revision"])
    {
        return None;
    }
    if metadata["empty"].as_bool()? {
        return Some(QString::from("empty"));
    }
    let pixel_width = metadata["pixelWidth"].as_u64()?;
    let pixel_height = metadata["pixelHeight"].as_u64()?;
    if !(1..=1024).contains(&pixel_width) || !(1..=1024).contains(&pixel_height) {
        return None;
    }
    let url = snapshot_url(&snapshot, metadata["id"].as_str()?)?;
    Some(QString::from(
        json!({
            "status": "ready",
            "url": String::from(&url),
            "pixelWidth": pixel_width,
            "pixelHeight": pixel_height,
        })
        .to_string(),
    ))
}

pub(crate) fn write_snapshot(
    path: &Path,
    root: &Path,
    image: &QImage,
    size: (i32, i32),
    corner_radius: f64,
    mut metadata: Value,
) -> Option<QString> {
    let (width, height) = size;
    if !(1..=1024).contains(&width) || !(1..=1024).contains(&height) {
        return None;
    }
    let id = Uuid::new_v4().to_string();
    metadata["id"] = json!(id);
    metadata["pixelWidth"] = json!(width);
    metadata["pixelHeight"] = json!(height);
    let bytes = ffi::encode_snapshot(
        image,
        &QString::from(metadata.to_string()),
        width,
        height,
        corner_radius,
    );
    if bytes.is_empty() {
        return None;
    }
    let saved_url = snapshot_path(path, root, true).and_then(|snapshot| {
        write_file_atomically(&snapshot, bytes.as_slice()).ok()?;
        snapshot_url(&snapshot, &id)
    });
    if metadata["empty"].as_bool()? {
        Some(QString::from("empty"))
    } else if saved_url.is_none() && corner_radius > 0.0 {
        // Keep the clipped image available when the workspace cache cannot be written.
        Some(QString::from(format!(
            "data:image/png;base64,{}",
            bytes.to_base64(Default::default())
        )))
    } else {
        saved_url
    }
}

pub(crate) fn snapshot_root(path: &Path, workspace: &QUrl) -> Result<PathBuf, String> {
    let parent = path.parent().ok_or("The file folder could not be found.")?;
    let canonical_parent = fs::canonicalize(parent).map_err(|error| error.to_string())?;
    let root = local_path(workspace)
        .ok()
        .filter(|root| fs::canonicalize(root).is_ok_and(|root| canonical_parent.starts_with(root)));
    Ok(root.unwrap_or_else(|| parent.to_path_buf()))
}

fn snapshot_path(path: &Path, root: &Path, create: bool) -> Option<PathBuf> {
    let canonical_root = fs::canonicalize(root).ok()?;
    let parent = fs::canonicalize(path.parent()?).ok()?;
    let relative = parent
        .strip_prefix(&canonical_root)
        .ok()?
        .join(path.file_name()?);
    let relative = relative
        .components()
        .map(|component| component.as_os_str().to_str())
        .collect::<Option<Vec<_>>>()?
        .join("/");
    let key = content_hash(relative.as_bytes());
    let mut directory = root.to_path_buf();
    for name in [".happynotes", "snapshots"] {
        directory.push(name);
        if create {
            match fs::create_dir(&directory) {
                Ok(()) => {}
                Err(error) if error.kind() == std::io::ErrorKind::AlreadyExists => {}
                Err(_) => return None,
            }
        }
        if !fs::symlink_metadata(&directory).ok()?.is_dir() {
            return None;
        }
    }
    let snapshot = directory.join(format!("{key}.png"));
    match fs::symlink_metadata(&snapshot) {
        Ok(metadata) if metadata.is_file() => Some(snapshot),
        Err(error) if create && error.kind() == std::io::ErrorKind::NotFound => Some(snapshot),
        _ => None,
    }
}

fn snapshot_url(path: &Path, id: &str) -> Option<QString> {
    let mut url = QUrl::from_local_file(&QString::from(path.to_str()?));
    url.set_query(&QString::from(id));
    Some(QString::from(url.to_encoded().to_string()))
}
