//! Top-level [`NotesController`] facade coordinating storage, spaces,
//! workspace operations, bookmarks, settings, search, quick-open, tabs,
//! and active note/canvas sessions behind monotonic revision counters.

use std::{
    collections::HashMap,
    path::{Path, PathBuf},
};

use crate::{
    bookmarks::{BookmarkItem, BookmarkStore},
    canvas_store::CanvasStore,
    link_preview::{fetch_and_cache_preview, CachedLinkPreview},
    note_file::NoteFile,
    platform::{HttpFetcher, NoopHttpFetcher, TrashProvider, UnsupportedTrashProvider},
    quick_open_service::{
        QuickOpenRecentInput, QuickOpenResponse, QuickOpenService, QuickOpenTabInput,
    },
    search_service::{GlobalSearchResponse, OpenTabSearchInput, SearchService},
    settings::{AppSettings, SettingsStore},
    spaces::{SpaceEntry, SpaceRegistry},
    storage::StoragePaths,
    tabs::WindowTabs,
    workspace::{
        count_folder_contents, create_canvas_file_in, create_folder_in, create_markdown_file_in,
        directory_entries, duplicate_local_item, move_local_items, rename_local_item,
        DirectoryEntry, FolderStats, MoveItemsOutcome,
    },
    SearchOptions,
};

/// Monotonic revision counters for each state slice on [`NotesController`].
///
/// Frontends (Qt, UIKit `NotesStore`, Compose `NotesViewModel`) compare these
/// revisions to refresh only the UI slices that actually changed.
#[derive(Debug, Default, Clone, Copy, PartialEq, Eq)]
pub struct ControllerRevisions {
    pub spaces: u64,
    pub workspace: u64,
    pub bookmarks: u64,
    pub settings: u64,
    pub tabs: u64,
}

/// Active note session handle owned by [`NotesController`].
#[derive(Debug)]
pub struct NoteSession {
    pub id: u64,
    pub file: NoteFile,
    pub source: String,
    pub document_revision: u64,
}

impl NoteSession {
    pub fn open(id: u64, path: PathBuf) -> Result<Self, String> {
        let mut file = NoteFile::new();
        let source = file.open(path)?;
        Ok(Self {
            id,
            file,
            source,
            document_revision: 1,
        })
    }

    pub fn set_source(&mut self, next: String) {
        if self.source != next {
            self.source = next;
            self.document_revision = self.document_revision.wrapping_add(1);
        }
    }

    pub fn is_modified(&self) -> bool {
        self.file.is_modified(&self.source)
    }

    pub fn disk_changed(&self) -> bool {
        self.file.disk_changed()
    }

    pub fn save(&mut self) -> Result<(), String> {
        self.file.save(&self.source)?;
        self.document_revision = self.document_revision.wrapping_add(1);
        Ok(())
    }

    pub fn save_as(&mut self, path: PathBuf) -> Result<(), String> {
        self.file.save_to(path, &self.source)?;
        self.document_revision = self.document_revision.wrapping_add(1);
        Ok(())
    }
}

/// Active canvas session handle owned by [`NotesController`].
pub struct CanvasSession {
    pub id: u64,
    pub store: CanvasStore,
    pub canvas_revision: u64,
}

impl CanvasSession {
    pub fn open(id: u64, path: PathBuf, workspace: Option<&Path>) -> Result<Self, String> {
        let mut store = CanvasStore::new();
        store.load(path, workspace)?;
        Ok(Self {
            id,
            store,
            canvas_revision: 1,
        })
    }

    pub fn bump_revision(&mut self) {
        self.canvas_revision = self.canvas_revision.wrapping_add(1);
    }

    pub fn save(&mut self) -> Result<(), String> {
        self.store.save()?;
        self.bump_revision();
        Ok(())
    }
}

/// Top-level pure-Rust backend controller shared by Desktop, iOS, and Android.
pub struct NotesController {
    storage: StoragePaths,
    spaces: SpaceRegistry,
    bookmarks: BookmarkStore,
    settings: SettingsStore,
    search_service: SearchService,
    quick_open_service: QuickOpenService,
    tabs: WindowTabs,
    active_workspace: Option<PathBuf>,
    workspace_revision: u64,
    tabs_revision: u64,
    next_session_id: u64,
    note_sessions: HashMap<u64, NoteSession>,
    canvas_sessions: HashMap<u64, CanvasSession>,
    http_fetcher: Box<dyn HttpFetcher>,
    trash_provider: Box<dyn TrashProvider>,
}

impl NotesController {
    /// Creates a new controller storing all app state inside `storage`.
    pub fn new(storage: StoragePaths) -> Self {
        Self::with_platform_hooks(
            storage,
            Box::new(NoopHttpFetcher),
            Box::new(UnsupportedTrashProvider),
        )
    }

    /// Creates a controller with platform-supplied HTTP and Trash providers.
    pub fn with_platform_hooks(
        storage: StoragePaths,
        http_fetcher: Box<dyn HttpFetcher>,
        trash_provider: Box<dyn TrashProvider>,
    ) -> Self {
        let spaces = SpaceRegistry::from_storage(&storage);
        let settings = SettingsStore::from_storage(&storage);
        Self {
            storage,
            spaces,
            bookmarks: BookmarkStore::new(),
            settings,
            search_service: SearchService::new(),
            quick_open_service: QuickOpenService::new(),
            tabs: WindowTabs::default(),
            active_workspace: None,
            workspace_revision: 0,
            tabs_revision: 0,
            next_session_id: 1,
            note_sessions: HashMap::new(),
            canvas_sessions: HashMap::new(),
            http_fetcher,
            trash_provider,
        }
    }

    pub fn storage(&self) -> &StoragePaths {
        &self.storage
    }

    pub fn revisions(&self) -> ControllerRevisions {
        ControllerRevisions {
            spaces: self.spaces.revision(),
            workspace: self.workspace_revision,
            bookmarks: self.bookmarks.revision(),
            settings: self.settings.revision(),
            tabs: self.tabs_revision,
        }
    }

    // -------------------------------------------------------------------------
    // Spaces & active workspace
    // -------------------------------------------------------------------------

    pub fn spaces(&self) -> Vec<&SpaceEntry> {
        self.spaces.sorted_entries()
    }

    pub fn spaces_mut(&mut self) -> &mut SpaceRegistry {
        &mut self.spaces
    }

    pub fn create_space(&mut self, parent: &Path, name: &str) -> Result<PathBuf, String> {
        let path = self.spaces.create_space(parent, name)?;
        self.open_workspace(path.clone())?;
        Ok(path)
    }

    pub fn open_workspace(&mut self, folder: PathBuf) -> Result<(), String> {
        if !folder.is_dir() {
            return Err("The selected Space folder does not exist.".into());
        }
        self.spaces.note_opened(&folder);
        self.bookmarks.set_workspace(Some(folder.clone()));
        self.search_service.clear_cache();
        self.quick_open_service
            .refresh_directory_index(Some(&folder));
        self.active_workspace = Some(folder);
        self.workspace_revision = self.workspace_revision.wrapping_add(1);
        Ok(())
    }

    pub fn active_workspace(&self) -> Option<&Path> {
        self.active_workspace.as_deref()
    }

    pub fn list_directory(&self, folder: &Path) -> Result<Vec<DirectoryEntry>, String> {
        directory_entries(folder).map_err(|err| err.to_string())
    }

    pub fn folder_stats(&self, folder: &Path) -> Result<FolderStats, String> {
        count_folder_contents(folder).map_err(|err| err.to_string())
    }

    pub fn create_markdown_file(&mut self, folder: &Path) -> Result<DirectoryEntry, String> {
        let entry = create_markdown_file_in(folder)?;
        self.workspace_revision = self.workspace_revision.wrapping_add(1);
        Ok(entry)
    }

    pub fn create_canvas_file(&mut self, folder: &Path) -> Result<DirectoryEntry, String> {
        let entry = create_canvas_file_in(folder)?;
        self.workspace_revision = self.workspace_revision.wrapping_add(1);
        Ok(entry)
    }

    pub fn create_folder(&mut self, parent: &Path) -> Result<DirectoryEntry, String> {
        let entry = create_folder_in(parent)?;
        self.workspace_revision = self.workspace_revision.wrapping_add(1);
        Ok(entry)
    }

    pub fn rename_item(&mut self, current: &Path, new_name: &str) -> Result<PathBuf, String> {
        let (new_path, _clean_name, is_dir, unchanged) = rename_local_item(current, new_name)?;
        if !unchanged {
            self.bookmarks.relocate(current, Some(&new_path), is_dir);
            for session in self.note_sessions.values_mut() {
                if session.file.path().is_some_and(|p| p == current) {
                    session.file.rebind_file_path(new_path.clone());
                }
            }
            for session in self.canvas_sessions.values_mut() {
                if session.store.relocate_reference(current, &new_path, is_dir) {
                    session.bump_revision();
                }
            }
            self.workspace_revision = self.workspace_revision.wrapping_add(1);
        }
        Ok(new_path)
    }

    pub fn move_items(&mut self, sources: &[PathBuf], destination_dir: &Path) -> MoveItemsOutcome {
        let outcome = move_local_items(sources, destination_dir);
        if !outcome.moved.is_empty() {
            for item in &outcome.moved {
                self.bookmarks
                    .relocate(&item.old_path, Some(&item.new_path), item.is_dir);
                for session in self.canvas_sessions.values_mut() {
                    if session
                        .store
                        .relocate_reference(&item.old_path, &item.new_path, item.is_dir)
                    {
                        session.bump_revision();
                    }
                }
            }
            self.workspace_revision = self.workspace_revision.wrapping_add(1);
        }
        outcome
    }

    pub fn duplicate_item(&mut self, source: &Path) -> Result<DirectoryEntry, String> {
        let entry = duplicate_local_item(source)?;
        self.workspace_revision = self.workspace_revision.wrapping_add(1);
        Ok(entry)
    }

    pub fn trash_item(&mut self, path: &Path) -> Result<(), String> {
        let is_dir = path.is_dir();
        self.trash_provider.trash_path(path)?;
        self.bookmarks.remove_trashed(path, is_dir);
        self.workspace_revision = self.workspace_revision.wrapping_add(1);
        Ok(())
    }

    // -------------------------------------------------------------------------
    // Bookmarks
    // -------------------------------------------------------------------------

    pub fn bookmarks(&self) -> Vec<BookmarkItem> {
        self.bookmarks.items()
    }

    pub fn is_bookmarked(&self, path: &Path) -> bool {
        self.bookmarks.is_bookmarked_path(path)
    }

    pub fn add_bookmark(&mut self, path: &Path) -> Result<(), String> {
        self.bookmarks.add_bookmark(path)
    }

    pub fn remove_bookmark(&mut self, path: &Path) -> Result<(), String> {
        self.bookmarks.remove_bookmark(path)
    }

    // -------------------------------------------------------------------------
    // Settings
    // -------------------------------------------------------------------------

    pub fn settings(&self) -> &AppSettings {
        self.settings.settings()
    }

    pub fn update_settings(&mut self, settings: AppSettings) -> Result<(), String> {
        self.settings.update(settings)
    }

    pub fn mutate_settings(&mut self, f: impl FnOnce(&mut AppSettings)) -> Result<(), String> {
        self.settings.mutate(f)
    }

    // -------------------------------------------------------------------------
    // Search & Quick Open
    // -------------------------------------------------------------------------

    pub fn search_workspace(
        &mut self,
        open_tabs: &[OpenTabSearchInput],
        active_file: Option<&Path>,
        query: &str,
        options: SearchOptions,
    ) -> GlobalSearchResponse {
        self.search_service.search(
            self.active_workspace.as_deref(),
            open_tabs,
            active_file,
            None,
            query,
            options,
        )
    }

    pub fn refresh_quick_open(
        &mut self,
        open_tabs: &[QuickOpenTabInput],
        recent_files: &[QuickOpenRecentInput],
        active_tab_id: i32,
        active_file: Option<&Path>,
    ) -> usize {
        self.quick_open_service.refresh_index(
            self.active_workspace.as_deref(),
            open_tabs,
            recent_files,
            active_tab_id,
            active_file,
            None,
        )
    }

    pub fn search_quick_open(&self, query: &str, limit: usize) -> QuickOpenResponse {
        self.quick_open_service.search(query, limit)
    }

    // -------------------------------------------------------------------------
    // Tabs
    // -------------------------------------------------------------------------

    pub fn tabs(&self) -> &WindowTabs {
        &self.tabs
    }

    pub fn mutate_tabs<R>(&mut self, f: impl FnOnce(&mut WindowTabs) -> R) -> R {
        let out = f(&mut self.tabs);
        self.tabs_revision = self.tabs_revision.wrapping_add(1);
        out
    }

    // -------------------------------------------------------------------------
    // Active Note & Canvas Sessions
    // -------------------------------------------------------------------------

    fn alloc_session_id(&mut self) -> u64 {
        let id = self.next_session_id;
        self.next_session_id = self.next_session_id.wrapping_add(1);
        id
    }

    pub fn open_note_session(&mut self, path: PathBuf) -> Result<u64, String> {
        let id = self.alloc_session_id();
        let session = NoteSession::open(id, path)?;
        self.note_sessions.insert(id, session);
        Ok(id)
    }

    pub fn note_session(&self, id: u64) -> Option<&NoteSession> {
        self.note_sessions.get(&id)
    }

    pub fn note_session_mut(&mut self, id: u64) -> Option<&mut NoteSession> {
        self.note_sessions.get_mut(&id)
    }

    pub fn close_note_session(&mut self, id: u64) -> bool {
        self.note_sessions.remove(&id).is_some()
    }

    pub fn open_canvas_session(&mut self, path: PathBuf) -> Result<u64, String> {
        let id = self.alloc_session_id();
        let session = CanvasSession::open(id, path, self.active_workspace.as_deref())?;
        self.canvas_sessions.insert(id, session);
        Ok(id)
    }

    pub fn canvas_session(&self, id: u64) -> Option<&CanvasSession> {
        self.canvas_sessions.get(&id)
    }

    pub fn canvas_session_mut(&mut self, id: u64) -> Option<&mut CanvasSession> {
        self.canvas_sessions.get_mut(&id)
    }

    pub fn close_canvas_session(&mut self, id: u64) -> bool {
        self.canvas_sessions.remove(&id).is_some()
    }

    // -------------------------------------------------------------------------
    // Link previews
    // -------------------------------------------------------------------------

    pub fn fetch_link_preview(&self, page_url: &str) -> Result<CachedLinkPreview, String> {
        let workspace = self
            .active_workspace
            .as_deref()
            .ok_or_else(|| "Open a Space before fetching link previews.".to_string())?;
        fetch_and_cache_preview(self.http_fetcher.as_ref(), workspace, page_url)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::canvas::{NewCard, Position};
    use crate::settings::ThemeMode;
    use std::fs;

    #[test]
    fn controller_end_to_end_workspace_note_canvas_bookmark_search_and_settings() {
        let root = std::env::temp_dir().join(format!(
            "notes_core_controller_{}",
            uuid::Uuid::new_v4().simple()
        ));
        let data_dir = root.join("app_data");
        let spaces_parent = root.join("spaces");
        fs::create_dir_all(&data_dir).unwrap();
        fs::create_dir_all(&spaces_parent).unwrap();

        let paths = StoragePaths::in_dir(&data_dir);
        let mut controller = NotesController::new(paths.clone());

        let space_path = controller.create_space(&spaces_parent, "Work").unwrap();
        assert_eq!(controller.active_workspace(), Some(space_path.as_path()));
        let rev_after_space = controller.revisions();
        assert!(rev_after_space.spaces > 0);
        assert!(rev_after_space.workspace > 0);

        // Create, edit, and save a note via NoteSession.
        let note_entry = controller.create_markdown_file(&space_path).unwrap();
        let note_id = controller.open_note_session(note_entry.path.clone()).unwrap();
        controller
            .note_session_mut(note_id)
            .unwrap()
            .set_source("# Roadmap\nLaunch mobile apps!\n".into());
        assert!(controller.note_session(note_id).unwrap().is_modified());
        controller.note_session_mut(note_id).unwrap().save().unwrap();
        assert!(!controller.note_session(note_id).unwrap().is_modified());

        // Bookmark and rename note; verify bookmark and session follow.
        controller.add_bookmark(&note_entry.path).unwrap();
        assert!(controller.is_bookmarked(&note_entry.path));
        let renamed_path = controller.rename_item(&note_entry.path, "Roadmap.md").unwrap();
        assert!(controller.is_bookmarked(&renamed_path));
        assert_eq!(
            controller.note_session(note_id).unwrap().file.path(),
            Some(renamed_path.as_path())
        );

        // Search workspace and quick open.
        let search = controller.search_workspace(&[], None, "mobile", SearchOptions::default());
        assert_eq!(search.total_files, 1);
        assert_eq!(search.groups[0].name, "Roadmap.md");

        controller.refresh_quick_open(&[], &[], 0, None);
        let qo = controller.search_quick_open("roadmap", 10);
        assert_eq!(qo.items[0].entry.name, "Roadmap.md");

        // Create and edit a canvas via CanvasSession.
        let canvas_entry = controller.create_canvas_file(&space_path).unwrap();
        let canvas_id = controller.open_canvas_session(canvas_entry.path).unwrap();
        {
            let session = controller.canvas_session_mut(canvas_id).unwrap();
            session
                .store
                .document
                .add(Position { x: 10.0, y: 20.0 }, NewCard::Text("Brainstorm"));
            session.save().unwrap();
        }
        assert_eq!(
            controller
                .canvas_session(canvas_id)
                .unwrap()
                .store
                .document
                .cards()
                .len(),
            1
        );

        // Update settings and verify persistence across reloads.
        controller
            .mutate_settings(|s| {
                s.appearance.theme = ThemeMode::Dark;
                s.general.auto_save = false;
            })
            .unwrap();
        let reloaded = NotesController::new(paths);
        assert_eq!(reloaded.settings().appearance.theme, ThemeMode::Dark);
        assert!(!reloaded.settings().general.auto_save);

        let _ = fs::remove_dir_all(&root);
    }
}
