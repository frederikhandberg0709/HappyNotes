use std::path::PathBuf;

pub use notes_core::heading_collapse::{
    load_collapsed_headings, normalize_note_key, relocate_collapsed_headings,
    save_collapsed_headings,
};

use crate::session::default_storage_paths;

pub fn default_heading_collapse_file_path() -> Option<PathBuf> {
    default_storage_paths().map(|paths| paths.heading_collapse_path)
}
