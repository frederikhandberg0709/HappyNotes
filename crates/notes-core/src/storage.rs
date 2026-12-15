//! Filesystem storage paths, pure-Rust atomic file writes, content hashing,
//! and snapshot path resolution.
//!
//! `notes-core` never reads desktop environment variables (`HOME`, `APPDATA`,
//! `XDG_DATA_HOME`). Callers inject the application data root via
//! [`StoragePaths`].

use std::{
    fs::{self, OpenOptions},
    io::Write,
    path::{Path, PathBuf},
    time::UNIX_EPOCH,
};

use uuid::Uuid;

/// Injected application storage locations used by `notes-core` services.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct StoragePaths {
    /// Root application data directory (e.g. `Application Support/Notes`,
    /// iOS Application Support, Android `filesDir`, or a temp dir in tests).
    pub data_dir: PathBuf,
    /// Multi-window/tab session state (`session.json`).
    pub session_path: PathBuf,
    /// Collapsed heading state per note (`heading_collapse.json`).
    pub heading_collapse_path: PathBuf,
    /// Multi-space registry (`spaces.json`).
    pub spaces_path: PathBuf,
    /// Application settings (`settings.json`).
    pub settings_path: PathBuf,
    /// Cache directory for link thumbnails and ephemeral caches.
    pub cache_dir: PathBuf,
}

impl StoragePaths {
    /// Places all persisted state files inside `data_dir` and caches under
    /// `data_dir/cache`.
    pub fn in_dir(data_dir: impl AsRef<Path>) -> Self {
        let data_dir = data_dir.as_ref().to_path_buf();
        let cache_dir = data_dir.join("cache");
        Self::with_cache_dir(data_dir, cache_dir)
    }

    /// Places persisted state files inside `data_dir` and caches inside
    /// `cache_dir`.
    pub fn with_cache_dir(data_dir: impl AsRef<Path>, cache_dir: impl AsRef<Path>) -> Self {
        let data_dir = data_dir.as_ref().to_path_buf();
        let cache_dir = cache_dir.as_ref().to_path_buf();
        Self {
            session_path: data_dir.join("session.json"),
            heading_collapse_path: data_dir.join("heading_collapse.json"),
            spaces_path: data_dir.join("spaces.json"),
            settings_path: data_dir.join("settings.json"),
            data_dir,
            cache_dir,
        }
    }
}

/// Atomically writes `bytes` to `path` by writing to a unique sibling temporary
/// file in the same directory, syncing it to disk, and renaming it into place.
pub fn write_file_atomically(path: &Path, bytes: &[u8]) -> Result<(), String> {
    let file_name = path
        .file_name()
        .and_then(|name| name.to_str())
        .ok_or_else(|| "The file path does not have a valid file name.".to_string())?;
    let parent = match path.parent() {
        Some(parent) if !parent.as_os_str().is_empty() => parent,
        _ => Path::new("."),
    };
    if !parent.is_dir() {
        return Err(format!(
            "The parent directory `{}` does not exist.",
            parent.display()
        ));
    }
    if let Ok(meta) = fs::metadata(path) {
        if meta.is_dir() {
            return Err("Cannot overwrite a directory with a file.".to_string());
        }
    }

    let existing_permissions = fs::symlink_metadata(path)
        .ok()
        .filter(|meta| meta.file_type().is_file())
        .map(|meta| meta.permissions());

    let mut temp_path = None;
    let mut file = None;
    for _ in 0..16 {
        let candidate = parent.join(format!(".{file_name}.{}.tmp", Uuid::new_v4().simple()));
        match OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(&candidate)
        {
            Ok(opened) => {
                temp_path = Some(candidate);
                file = Some(opened);
                break;
            }
            Err(error) if error.kind() == std::io::ErrorKind::AlreadyExists => continue,
            Err(error) => return Err(error.to_string()),
        }
    }

    let (temp_path, mut file) = match (temp_path, file) {
        (Some(p), Some(f)) => (p, f),
        _ => return Err("Could not create a temporary file for atomic save.".to_string()),
    };

    let write_result = (|| -> std::io::Result<()> {
        file.write_all(bytes)?;
        file.sync_all()?;
        if let Some(permissions) = existing_permissions {
            let _ = file.set_permissions(permissions);
        }
        Ok(())
    })();

    drop(file);

    if let Err(error) = write_result {
        let _ = fs::remove_file(&temp_path);
        return Err(error.to_string());
    }

    if let Err(error) = fs::rename(&temp_path, path) {
        let _ = fs::remove_file(&temp_path);
        return Err(error.to_string());
    }

    Ok(())
}

/// Atomically writes `bytes` to `path`, creating missing parent directories first.
pub fn write_file_atomically_creating_parents(path: &Path, bytes: &[u8]) -> Result<(), String> {
    if let Some(parent) = path.parent() {
        if !parent.as_os_str().is_empty() {
            fs::create_dir_all(parent).map_err(|error| error.to_string())?;
        }
    }
    write_file_atomically(path, bytes)
}

/// Reads a regular file's bytes from disk.
pub fn read_file(path: &Path) -> Result<Vec<u8>, String> {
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

/// Apple APFS / File Provider flag marking cloud-evicted (dataless) files whose
/// contents are not downloaded locally.
#[cfg(any(target_os = "ios", target_os = "macos"))]
const SF_DATALESS: u32 = 0x4000_0000;

/// Returns `true` when `meta` describes a file whose contents live only in the cloud
/// (iCloud Drive, Dropbox and other File Providers evict files to save space).
///
/// Reading such a file blocks the calling thread until the provider has downloaded it,
/// so callers on a UI thread must check this first and download it elsewhere. Reading
/// the metadata itself never downloads anything.
#[cfg(target_os = "macos")]
pub fn is_dataless(meta: &fs::Metadata) -> bool {
    use std::os::macos::fs::MetadataExt;
    (meta.st_flags() & SF_DATALESS) != 0
}

#[cfg(target_os = "ios")]
pub fn is_dataless(meta: &fs::Metadata) -> bool {
    use std::os::ios::fs::MetadataExt;
    (meta.st_flags() & SF_DATALESS) != 0
}

/// Windows Cloud Files placeholders (OneDrive, iCloud for Windows, Google Drive) whose
/// contents are fetched when the file is read.
#[cfg(windows)]
pub fn is_dataless(meta: &fs::Metadata) -> bool {
    use std::os::windows::fs::MetadataExt;
    const FILE_ATTRIBUTE_OFFLINE: u32 = 0x0000_1000;
    const FILE_ATTRIBUTE_RECALL_ON_OPEN: u32 = 0x0004_0000;
    const FILE_ATTRIBUTE_RECALL_ON_DATA_ACCESS: u32 = 0x0040_0000;
    meta.file_attributes()
        & (FILE_ATTRIBUTE_OFFLINE
            | FILE_ATTRIBUTE_RECALL_ON_OPEN
            | FILE_ATTRIBUTE_RECALL_ON_DATA_ACCESS)
        != 0
}

#[cfg(not(any(target_os = "ios", target_os = "macos", windows)))]
pub fn is_dataless(_meta: &fs::Metadata) -> bool {
    false
}

/// Returns `true` when the file at `path` exists but is not downloaded locally.
/// See [`is_dataless`].
pub fn path_is_dataless(path: &Path) -> bool {
    fs::metadata(path).is_ok_and(|meta| meta.is_file() && is_dataless(&meta))
}

/// Returns `true` when `path` is readable as a regular file and its bytes match `expected`.
pub fn file_contents_match(path: &Path, expected: &[u8]) -> bool {
    read_file(path).is_ok_and(|bytes| bytes == expected)
}

/// Returns `true` when `first` and `second` are equal or canonicalize to the same path.
pub fn same_path(first: &Path, second: &Path) -> bool {
    first == second
        || fs::canonicalize(first)
            .ok()
            .zip(fs::canonicalize(second).ok())
            .is_some_and(|(first, second)| first == second)
}

/// Returns `(file_size, modified_nanos_since_unix_epoch)` for a regular file.
pub fn file_size_and_modified_ns(path: &Path) -> Option<(u64, u128)> {
    let metadata = fs::metadata(path).ok()?;
    if !metadata.is_file() {
        return None;
    }
    let modified_ns = metadata
        .modified()
        .ok()
        .and_then(|time| time.duration_since(UNIX_EPOCH).ok())
        .map_or(0, |duration| duration.as_nanos());
    Some((metadata.len(), modified_ns))
}

/// Builds a freshness key combining canonical path, file size, and modification time.
pub fn file_freshness_key(path: &Path) -> Option<String> {
    let (size, modified_ns) = file_size_and_modified_ns(path)?;
    let canonical = fs::canonicalize(path).unwrap_or_else(|_| path.to_path_buf());
    Some(format!(
        "{}|{size}|{modified_ns}",
        canonical.to_string_lossy()
    ))
}

/// Resolves the snapshot root directory for `path`, preferring `workspace` when
/// `path`'s canonical parent resides inside it, otherwise falling back to `path`'s parent.
pub fn snapshot_root(path: &Path, workspace: Option<&Path>) -> Result<PathBuf, String> {
    let parent = path.parent().ok_or("The file folder could not be found.")?;
    let canonical_parent = fs::canonicalize(parent).map_err(|error| error.to_string())?;
    let root = workspace.filter(|root| {
        fs::canonicalize(root).is_ok_and(|canon_root| canonical_parent.starts_with(canon_root))
    });
    Ok(root.unwrap_or(parent).to_path_buf())
}

/// Computes the symlink-safe snapshot PNG path `<root>/.happynotes/snapshots/<sha256>.png`
/// for `path` relative to `root`.
pub fn snapshot_path(path: &Path, root: &Path, create: bool) -> Option<PathBuf> {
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
    let key = sha256_hex(relative.as_bytes());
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

/// Computes the lowercase hexadecimal SHA-256 digest of `data` (FIPS 180-4).
pub fn sha256_hex(data: &[u8]) -> String {
    let digest = sha256_bytes(data);
    let mut out = String::with_capacity(64);
    for byte in digest {
        use std::fmt::Write as _;
        let _ = write!(&mut out, "{byte:02x}");
    }
    out
}

/// Computes the 32-byte SHA-256 digest of `data`.
pub fn sha256_bytes(data: &[u8]) -> [u8; 32] {
    const K: [u32; 64] = [
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4,
        0xab1c5ed5, 0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe,
        0x9bdc06a7, 0xc19bf174, 0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f,
        0x4a7484aa, 0x5cb0a9dc, 0x76f988da, 0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7,
        0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967, 0x27b70a85, 0x2e1b2138, 0x4d2c6dfc,
        0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85, 0xa2bfe8a1, 0xa81a664b,
        0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070, 0x19a4c116,
        0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
        0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7,
        0xc67178f2,
    ];

    let mut state: [u32; 8] = [
        0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab,
        0x5be0cd19,
    ];

    let bit_len = (data.len() as u64).wrapping_mul(8);
    let mut padded = Vec::with_capacity(data.len() + 72);
    padded.extend_from_slice(data);
    padded.push(0x80);
    while (padded.len() % 64) != 56 {
        padded.push(0);
    }
    padded.extend_from_slice(&bit_len.to_be_bytes());

    for chunk in padded.chunks_exact(64) {
        let mut w = [0u32; 64];
        for (i, word) in chunk.chunks_exact(4).enumerate() {
            w[i] = u32::from_be_bytes([word[0], word[1], word[2], word[3]]);
        }
        for i in 16..64 {
            let s0 = w[i - 15].rotate_right(7) ^ w[i - 15].rotate_right(18) ^ (w[i - 15] >> 3);
            let s1 = w[i - 2].rotate_right(17) ^ w[i - 2].rotate_right(19) ^ (w[i - 2] >> 10);
            w[i] = w[i - 16]
                .wrapping_add(s0)
                .wrapping_add(w[i - 7])
                .wrapping_add(s1);
        }

        let [mut a, mut b, mut c, mut d, mut e, mut f, mut g, mut h] = state;
        for i in 0..64 {
            let s1 = e.rotate_right(6) ^ e.rotate_right(11) ^ e.rotate_right(25);
            let ch = (e & f) ^ ((!e) & g);
            let temp1 = h
                .wrapping_add(s1)
                .wrapping_add(ch)
                .wrapping_add(K[i])
                .wrapping_add(w[i]);
            let s0 = a.rotate_right(2) ^ a.rotate_right(13) ^ a.rotate_right(22);
            let maj = (a & b) ^ (a & c) ^ (b & c);
            let temp2 = s0.wrapping_add(maj);

            h = g;
            g = f;
            f = e;
            e = d.wrapping_add(temp1);
            d = c;
            c = b;
            b = a;
            a = temp1.wrapping_add(temp2);
        }

        state[0] = state[0].wrapping_add(a);
        state[1] = state[1].wrapping_add(b);
        state[2] = state[2].wrapping_add(c);
        state[3] = state[3].wrapping_add(d);
        state[4] = state[4].wrapping_add(e);
        state[5] = state[5].wrapping_add(f);
        state[6] = state[6].wrapping_add(g);
        state[7] = state[7].wrapping_add(h);
    }

    let mut out = [0u8; 32];
    for (i, word) in state.iter().enumerate() {
        out[i * 4..i * 4 + 4].copy_from_slice(&word.to_be_bytes());
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    fn temp_dir(prefix: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("{prefix}_{}", Uuid::new_v4().simple()));
        fs::create_dir_all(&dir).unwrap();
        dir
    }

    #[test]
    fn storage_paths_in_dir_builds_expected_paths() {
        let paths = StoragePaths::in_dir("/tmp/happynotes-test");
        assert_eq!(paths.data_dir, PathBuf::from("/tmp/happynotes-test"));
        assert_eq!(
            paths.session_path,
            PathBuf::from("/tmp/happynotes-test/session.json")
        );
        assert_eq!(
            paths.heading_collapse_path,
            PathBuf::from("/tmp/happynotes-test/heading_collapse.json")
        );
        assert_eq!(
            paths.spaces_path,
            PathBuf::from("/tmp/happynotes-test/spaces.json")
        );
        assert_eq!(
            paths.settings_path,
            PathBuf::from("/tmp/happynotes-test/settings.json")
        );
        assert_eq!(paths.cache_dir, PathBuf::from("/tmp/happynotes-test/cache"));
    }

    #[test]
    fn local_files_folders_and_missing_paths_are_not_dataless() {
        let dir = temp_dir("notes_core_dataless");
        let file = dir.join("photo.png");
        fs::write(&file, b"png").unwrap();

        assert!(!path_is_dataless(&file));
        assert!(!path_is_dataless(&dir));
        assert!(!path_is_dataless(&dir.join("missing.png")));

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn atomic_write_creates_replaces_and_leaves_no_temp_files() {
        let dir = temp_dir("notes_core_atomic");
        let file = dir.join("note.md");

        write_file_atomically(&file, b"hello").unwrap();
        assert!(file_contents_match(&file, b"hello"));

        write_file_atomically(&file, b"updated content").unwrap();
        assert!(file_contents_match(&file, b"updated content"));
        assert!(!file_contents_match(&file, b"hello"));

        let entries: Vec<_> = fs::read_dir(&dir)
            .unwrap()
            .filter_map(|entry| entry.ok())
            .collect();
        assert_eq!(entries.len(), 1);
        assert_eq!(entries[0].file_name(), "note.md");

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn atomic_write_rejects_directories_and_missing_parents() {
        let dir = temp_dir("notes_core_atomic_err");
        assert!(write_file_atomically(&dir, b"x").is_err());
        assert!(write_file_atomically(&dir.join("missing/file.md"), b"x").is_err());
        write_file_atomically_creating_parents(&dir.join("nested/file.md"), b"ok").unwrap();
        assert!(file_contents_match(&dir.join("nested/file.md"), b"ok"));
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn sha256_matches_nist_vectors() {
        assert_eq!(
            sha256_hex(b""),
            "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
        );
        assert_eq!(
            sha256_hex(b"abc"),
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        );
        assert_eq!(
            sha256_hex(b"abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq"),
            "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1"
        );
    }

    #[test]
    fn snapshot_root_and_path_work_within_workspace() {
        let dir = temp_dir("notes_core_snap");
        let sub = dir.join("Projects");
        fs::create_dir_all(&sub).unwrap();
        let note = sub.join("Plan.md");
        fs::write(&note, b"# Plan\n").unwrap();

        let root = snapshot_root(&note, Some(&dir)).unwrap();
        assert_eq!(root, dir);

        assert!(snapshot_path(&note, &root, false).is_none());
        let created = snapshot_path(&note, &root, true).unwrap();
        assert!(created.starts_with(dir.join(".happynotes/snapshots")));
        assert!(created
            .file_name()
            .unwrap()
            .to_str()
            .unwrap()
            .ends_with(".png"));

        let _ = fs::remove_dir_all(&dir);
    }
}
