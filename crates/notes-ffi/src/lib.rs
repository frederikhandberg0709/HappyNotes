//! UniFFI facade over `notes-core` generating strongly-typed Swift (iOS/macOS)
//! and Kotlin (Android) bindings from a single Rust crate.

use std::sync::Arc;

uniffi::setup_scaffolding!();

/// Top-level facade exposed to Swift and Kotlin frontends.
#[derive(Debug, Default, uniffi::Object)]
pub struct NotesController;

#[uniffi::export]
impl NotesController {
    /// Creates a new `NotesController` instance.
    #[uniffi::constructor]
    pub fn new() -> Arc<Self> {
        Arc::new(Self)
    }

    /// Returns the semantic version of the underlying `notes-core` crate.
    pub fn version(&self) -> String {
        notes_core::core_version().to_string()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn controller_reports_core_version() {
        let controller = NotesController::new();
        assert_eq!(controller.version(), notes_core::core_version());
        assert!(!controller.version().is_empty());
    }
}
