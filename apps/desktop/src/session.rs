use std::{env, path::PathBuf};

pub use notes_core::session::*;
use notes_core::storage::StoragePaths;

/// Resolves the OS-standard desktop application data directory for HappyNotes.
pub fn default_data_dir() -> Option<PathBuf> {
    #[cfg(target_os = "macos")]
    {
        let home = env::var_os("HOME")?;
        let mut dir = PathBuf::from(home);
        dir.push("Library");
        dir.push("Application Support");
        dir.push("Notes");
        Some(dir)
    }

    #[cfg(target_os = "windows")]
    {
        let base = env::var_os("APPDATA").or_else(|| env::var_os("LOCALAPPDATA"))?;
        let mut dir = PathBuf::from(base);
        dir.push("Notes");
        Some(dir)
    }

    #[cfg(all(not(target_os = "macos"), not(target_os = "windows")))]
    {
        if let Some(state_home) = env::var_os("XDG_STATE_HOME").filter(|v| !v.is_empty()) {
            let mut dir = PathBuf::from(state_home);
            dir.push("notes");
            return Some(dir);
        }
        if let Some(data_home) = env::var_os("XDG_DATA_HOME").filter(|v| !v.is_empty()) {
            let mut dir = PathBuf::from(data_home);
            dir.push("notes");
            return Some(dir);
        }
        let home = env::var_os("HOME")?;
        let mut dir = PathBuf::from(home);
        dir.push(".local");
        dir.push("share");
        dir.push("notes");
        Some(dir)
    }
}

pub fn default_storage_paths() -> Option<StoragePaths> {
    default_data_dir().map(StoragePaths::in_dir)
}

pub fn default_session_file_path() -> Option<PathBuf> {
    default_storage_paths().map(|paths| paths.session_path)
}
