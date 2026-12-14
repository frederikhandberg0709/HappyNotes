//! Top-level [`NotesController`] facade coordinating storage, spaces,
//! workspace operations, bookmarks, settings, search, quick-open, tabs,
//! and active note/canvas sessions behind monotonic revision counters.

use std::{
    collections::{HashMap, HashSet},
    path::{Path, PathBuf},
};

use uuid::Uuid;

use crate::{
    bookmarks::{BookmarkItem, BookmarkStore},
    canvas::Position,
    canvas_store::{
        rewrite_closed_canvases as rewrite_closed_canvases_in_workspace, CanvasStore,
        ClosedCanvasRewriteReport, CopyPayload, PasteOutcome, ReferenceRelocation, RelinkOutcome,
        RenameCardOutcome,
    },
    editor_session::{byte_offset, EditorSession, Utf16TextEdit},
    link_preview::{fetch_and_cache_preview, CachedLinkPreview},
    note_file::NoteFile,
    platform::{HttpFetcher, NoopHttpFetcher, TrashProvider, UnsupportedTrashProvider},
    quick_open_service::{
        QuickOpenRecentInput, QuickOpenResponse, QuickOpenService, QuickOpenTabInput,
    },
    search_service::{
        GlobalSearchResponse, MultiSpaceSearchResponse, OpenTabSearchInput, SearchService,
        SpaceSearchInput,
    },
    settings::{AppSettings, SettingsStore},
    spaces::{folder_name, SpaceEntry, SpaceRegistry},
    storage::{same_path, StoragePaths},
    tabs::{
        canonical_path_key, CloseTabResult, FileIdentity, OpenFileTabResult, TabKind, WindowTabs,
    },
    web_media::{MediaDestination, MediaFolderMode},
    workspace::{
        ancestor_folder_paths, count_folder_contents, create_canvas_file_in, create_folder_in,
        classify_file_kind, create_markdown_file_in, directory_entries, duplicate_local_item,
        move_local_items, path_to_file_url, rename_local_item, DirectoryEntry, EntryKind,
        FolderStats, MoveItemsOutcome,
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
    pub editor: EditorSession,
}

impl NoteSession {
    pub fn open(id: u64, path: PathBuf) -> Result<Self, String> {
        Self::open_in(id, path, None, None)
    }

    pub fn open_in(
        id: u64,
        path: PathBuf,
        storage: Option<&StoragePaths>,
        workspace_dir: Option<PathBuf>,
    ) -> Result<Self, String> {
        let mut file = NoteFile::new();
        let source = file.open(path.clone())?;
        let mut editor = match storage {
            Some(paths) => EditorSession::with_storage(paths),
            None => EditorSession::new(),
        };
        editor.set_note_path(Some(path));
        editor.set_workspace_dir(workspace_dir);
        Ok(Self {
            id,
            file,
            source,
            document_revision: 1,
            editor,
        })
    }

    pub fn set_source(&mut self, next: String) {
        if self.source != next {
            self.source = next;
            self.document_revision = self.document_revision.wrapping_add(1);
        }
    }

    /// Applies a UTF-16 edit to `self.source`, bumping `document_revision` on success.
    pub fn apply_utf16_edit(&mut self, edit: &Utf16TextEdit) -> bool {
        let (Some(start), Some(end)) = (
            byte_offset(&self.source, edit.start),
            byte_offset(&self.source, edit.end),
        ) else {
            return false;
        };
        if start > end || end > self.source.len() {
            return false;
        }
        self.source.replace_range(start..end, &edit.replacement);
        self.document_revision = self.document_revision.wrapping_add(1);
        true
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
        let old_path = self.file.path().map(Path::to_path_buf);
        self.file.save_to(path.clone(), &self.source)?;
        self.editor.relocate_note_path(old_path, Some(path));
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

    pub fn relink_card(
        &mut self,
        id: Uuid,
        file_path: &Path,
        media_destination: Option<&MediaDestination>,
    ) -> Result<RelinkOutcome, String> {
        let outcome = self.store.relink_card(id, file_path, media_destination)?;
        if outcome.changed {
            self.bump_revision();
        }
        Ok(outcome)
    }

    pub fn build_copy_payload(&self, ids: &HashSet<Uuid>) -> Option<CopyPayload> {
        self.store.build_copy_payload(ids)
    }

    pub fn paste_cards(
        &mut self,
        serialized: &str,
        position: Position,
        media_destination: Option<&MediaDestination>,
    ) -> Option<PasteOutcome> {
        let outcome = self
            .store
            .paste_cards_payload(serialized, position, media_destination)?;
        if !outcome.ids.is_empty() {
            self.bump_revision();
        }
        Some(outcome)
    }
}

/// Which tab [`NotesController::open_file_tab`] opens a file in.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum TabPlacement {
    SelectedTab,
    NewTab,
    Reuse,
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
    /// Space whose saved tabs `tabs` holds; tab changes are saved back to it.
    tabs_workspace: Option<PathBuf>,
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
            tabs_workspace: None,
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
        // Clear stale quick-open entries without blocking workspace open on a
        // full recursive filesystem crawl (especially expensive on iCloud Drive).
        // Callers populate Quick Open on demand via `refresh_quick_open`.
        self.quick_open_service.clear_index();
        self.switch_tabs_to_workspace(&folder);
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

    pub fn ancestor_folders(&self, path: &Path) -> Vec<PathBuf> {
        let Some(root) = self.active_workspace.as_deref() else {
            return Vec::new();
        };
        ancestor_folder_paths(root, path)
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
            let relocation = ReferenceRelocation {
                old_path: current.to_path_buf(),
                new_path: new_path.clone(),
                is_dir,
            };
            self.apply_relocations(&[relocation], None);
            self.workspace_revision = self.workspace_revision.wrapping_add(1);
        }
        Ok(new_path)
    }

    pub fn move_items(&mut self, sources: &[PathBuf], destination_dir: &Path) -> MoveItemsOutcome {
        let outcome = move_local_items(sources, destination_dir);
        if !outcome.moved.is_empty() {
            let relocations: Vec<ReferenceRelocation> = outcome
                .moved
                .iter()
                .map(|item| ReferenceRelocation {
                    old_path: item.old_path.clone(),
                    new_path: item.new_path.clone(),
                    is_dir: item.is_dir,
                })
                .collect();
            self.apply_relocations(&relocations, None);
            self.workspace_revision = self.workspace_revision.wrapping_add(1);
        }
        outcome
    }

    /// Rewrites `relativePath` references in all closed `.canvas.json` files inside the active
    /// workspace, automatically skipping every canvas currently open in `canvas_sessions`.
    pub fn rewrite_closed_canvases(
        &self,
        relocations: &[ReferenceRelocation],
    ) -> ClosedCanvasRewriteReport {
        let Some(workspace) = self.active_workspace.as_deref() else {
            return ClosedCanvasRewriteReport::default();
        };
        let open_canvas_paths: Vec<PathBuf> = self
            .canvas_sessions
            .values()
            .filter_map(|session| session.store.disk.as_ref().map(|d| d.path.clone()))
            .collect();
        rewrite_closed_canvases_in_workspace(workspace, relocations, &open_canvas_paths)
    }

    fn apply_relocations(
        &mut self,
        relocations: &[ReferenceRelocation],
        skip_canvas_session_id: Option<u64>,
    ) {
        for relocation in relocations {
            self.bookmarks.relocate(
                &relocation.old_path,
                Some(&relocation.new_path),
                relocation.is_dir,
            );
            for session in self.note_sessions.values_mut() {
                if let Some(rebound) = session
                    .file
                    .path()
                    .and_then(|p| relocate_session_path(p, relocation))
                {
                    let old_path = session.file.path().map(Path::to_path_buf);
                    session.file.rebind_file_path(rebound.clone());
                    session.editor.relocate_note_path(old_path, Some(rebound));
                }
            }
            for (&session_id, session) in self.canvas_sessions.iter_mut() {
                if Some(session_id) == skip_canvas_session_id {
                    continue;
                }
                if let Some(rebound) = session
                    .store
                    .disk
                    .as_ref()
                    .and_then(|d| relocate_session_path(&d.path, relocation))
                {
                    if let Some(disk) = session.store.disk.as_mut() {
                        disk.path = rebound;
                    }
                    session.bump_revision();
                }
                if session.store.relocate_reference(
                    &relocation.old_path,
                    &relocation.new_path,
                    relocation.is_dir,
                ) {
                    session.bump_revision();
                }
            }
        }
        let _ = self.rewrite_closed_canvases(relocations);
        self.relocate_tabs(relocations);
    }

    /// Points tabs, recent files and history at renamed or moved files.
    fn relocate_tabs(&mut self, relocations: &[ReferenceRelocation]) {
        if relocations.is_empty() {
            return;
        }
        self.mutate_tabs(|tabs| {
            for relocation in relocations {
                if relocation.is_dir {
                    tabs.relocate_folder(
                        &canonical_path_key(&relocation.old_path),
                        &relocation.new_path,
                        &canonical_path_key(&relocation.new_path),
                        path_to_file_url,
                    );
                } else {
                    let new_name = relocation
                        .new_path
                        .file_name()
                        .map(|name| name.to_string_lossy().into_owned())
                        .unwrap_or_default();
                    tabs.relocate_file(
                        &FileIdentity::from_path(relocation.old_path.clone()),
                        FileIdentity::from_path(relocation.new_path.clone()),
                        &new_name,
                    );
                }
            }
        });
    }

    pub fn duplicate_item(&mut self, source: &Path) -> Result<DirectoryEntry, String> {
        let entry = duplicate_local_item(source)?;
        self.workspace_revision = self.workspace_revision.wrapping_add(1);
        Ok(entry)
    }

    pub fn trash_item(&mut self, path: &Path) -> Result<(), String> {
        let is_dir = path.is_dir();
        let identity = FileIdentity::from_path(path.to_path_buf());
        let folder_key = identity.canonical_key.clone();
        self.trash_provider.trash_path(path)?;
        self.bookmarks.remove_trashed(path, is_dir);
        self.mutate_tabs(|tabs| {
            tabs.handle_item_trashed(&identity, folder_key.as_deref(), is_dir);
        });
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

    /// Re-reads the active workspace's bookmarks from disk; returns whether they changed.
    pub fn refresh_bookmarks(&mut self) -> bool {
        self.bookmarks.refresh_from_disk()
    }

    /// Whether `path` is bookmarked in the Space at `space_root`, which need not be the
    /// active workspace (Global Search lists files from every Space).
    pub fn is_bookmarked_in_space(&self, space_root: &Path, path: &Path) -> bool {
        if self.is_active_workspace(space_root) {
            return self.bookmarks.is_bookmarked_path(path);
        }
        BookmarkStore::for_workspace(space_root.to_path_buf()).is_bookmarked_path(path)
    }

    /// Adds or removes a bookmark in the Space at `space_root`. The active workspace
    /// goes through the live store (moving its revision); any other Space has its own
    /// `bookmarks.json` updated, which loads when that Space is opened.
    pub fn set_bookmarked_in_space(
        &mut self,
        space_root: &Path,
        path: &Path,
        bookmarked: bool,
    ) -> Result<(), String> {
        let mut other_space;
        let store = if self.is_active_workspace(space_root) {
            &mut self.bookmarks
        } else {
            other_space = BookmarkStore::for_workspace(space_root.to_path_buf());
            &mut other_space
        };
        if store.workspace_root().is_none() {
            return Err("The Space folder does not exist.".into());
        }
        if bookmarked {
            store.add_bookmark(path)
        } else {
            store.remove_bookmark(path)
        }
    }

    fn is_active_workspace(&self, folder: &Path) -> bool {
        let Some(active) = self.active_workspace.as_deref() else {
            return false;
        };
        active == folder
            || matches!(
                (std::fs::canonicalize(active), std::fs::canonicalize(folder)),
                (Ok(a), Ok(b)) if a == b
            )
    }

    // -------------------------------------------------------------------------
    // Settings
    // -------------------------------------------------------------------------

    pub fn settings(&self) -> &AppSettings {
        self.settings.settings()
    }

    pub fn media_destination(&self) -> MediaDestination {
        let general = &self.settings.settings().general;
        MediaDestination {
            mode: MediaFolderMode::from(general.media_folder_mode),
            subfolder: general.media_folder_path.clone(),
        }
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

    /// Snapshots ordered Space inputs (open Space first) and live open
    /// `NoteSession` overlays so FFI callers can run multi-Space search
    /// without holding the controller mutex during filesystem scans.
    pub fn snapshot_multi_space_search_inputs(
        &self,
        extra_open_tabs: &[OpenTabSearchInput],
        current_space_only: bool,
    ) -> (Vec<SpaceSearchInput>, Vec<OpenTabSearchInput>) {
        let entries = self.spaces.sorted_entries();
        let mut space_inputs = Vec::with_capacity(entries.len() + 1);

        if let Some(active) = self.active_workspace.as_deref() {
            space_inputs.push(SpaceSearchInput {
                path: active.to_path_buf(),
                name: folder_name(active),
                is_open_space: true,
            });
        }

        if !current_space_only {
            for entry in entries {
                let is_active = self
                    .active_workspace
                    .as_deref()
                    .is_some_and(|active| same_path(&entry.path, active));
                if is_active {
                    continue;
                }
                space_inputs.push(SpaceSearchInput {
                    path: entry.path.clone(),
                    name: folder_name(&entry.path),
                    is_open_space: false,
                });
            }
        }

        let mut merged_tabs = extra_open_tabs.to_vec();
        for session in self.note_sessions.values() {
            let Some(path) = session.file.path() else {
                continue;
            };
            let title = path
                .file_name()
                .and_then(|n| n.to_str())
                .unwrap_or("")
                .to_owned();
            let file_url =
                path_to_file_url(path).unwrap_or_else(|| path.to_string_lossy().into_owned());
            merged_tabs.push(OpenTabSearchInput {
                id: session.id.min(i32::MAX as u64) as i32,
                kind: "note".to_owned(),
                title,
                file_url,
                text: Some(session.source.clone()),
            });
        }

        (space_inputs, merged_tabs)
    }

    /// Searches files, folders, and full-text contents across all registered
    /// Spaces (or only the open Space when `current_space_only` is true),
    /// ordering the open Space first.
    pub fn search_all_spaces(
        &mut self,
        open_tabs: &[OpenTabSearchInput],
        active_file: Option<&Path>,
        query: &str,
        options: SearchOptions,
        current_space_only: bool,
    ) -> MultiSpaceSearchResponse {
        let (spaces, merged_tabs) =
            self.snapshot_multi_space_search_inputs(open_tabs, current_space_only);
        self.search_service
            .search_spaces(&spaces, &merged_tabs, active_file, query, options)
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

    /// Changes the tabs, then saves them as the tab Space's saved tabs.
    pub fn mutate_tabs<R>(&mut self, f: impl FnOnce(&mut WindowTabs) -> R) -> R {
        let out = f(&mut self.tabs);
        self.tabs_revision = self.tabs_revision.wrapping_add(1);
        if let Some(workspace) = self.tabs_workspace.as_deref() {
            self.spaces
                .store_tabs(workspace, self.tabs.to_saved_window_tabs());
        }
        out
    }

    /// Saves the current tabs to their Space and loads `folder`'s saved tabs.
    /// Reopening the Space the tabs already belong to keeps them as they are.
    fn switch_tabs_to_workspace(&mut self, folder: &Path) {
        let key = canonical_path_key(folder);
        if self
            .tabs_workspace
            .as_deref()
            .is_some_and(|current| canonical_path_key(current) == key)
        {
            return;
        }
        if let Some(previous) = self.tabs_workspace.as_deref() {
            self.spaces
                .store_tabs(previous, self.tabs.to_saved_window_tabs());
        }
        let restored = WindowTabs::from_saved(&self.spaces.saved_tabs(folder));
        // Going from no tabs to no tabs (a new Space) changes nothing visible.
        let changed = !self.tabs.tabs.is_empty() || !restored.tabs.is_empty();
        self.tabs = restored;
        self.tabs_workspace = Some(folder.to_path_buf());
        if changed {
            self.tabs_revision = self.tabs_revision.wrapping_add(1);
        }
    }

    /// The tab kind for a file, or `None` for folders and files that open
    /// outside tabs (PDFs, archives and other plain files).
    pub fn tab_kind_for_path(path: &Path) -> Option<TabKind> {
        match classify_file_kind(path) {
            EntryKind::Markdown => Some(TabKind::Note),
            EntryKind::Canvas => Some(TabKind::Canvas),
            EntryKind::Image => Some(TabKind::Image),
            EntryKind::Video => Some(TabKind::Video),
            EntryKind::Folder | EntryKind::File => None,
        }
    }

    /// Opens `path` in a tab. `placement` picks the tab: the selected one
    /// (like a link in a browser tab), a new one, or (`Reuse`) an empty tab
    /// before adding one. A file already open in a tab always selects it.
    pub fn open_file_tab(
        &mut self,
        path: &Path,
        placement: TabPlacement,
    ) -> Result<OpenFileTabResult, String> {
        let kind = Self::tab_kind_for_path(path)
            .ok_or_else(|| "This file can't be opened in a tab.".to_string())?;
        let name = path
            .file_name()
            .map(|name| name.to_string_lossy().into_owned())
            .unwrap_or_default();
        let identity = FileIdentity::from_path(path.to_path_buf());
        Ok(self.mutate_tabs(|tabs| match placement {
            TabPlacement::SelectedTab => tabs.open_file_in_selected_tab(identity, &name, kind),
            TabPlacement::NewTab => tabs.append_file_tab(identity, &name, kind),
            TabPlacement::Reuse => tabs.open_file_tab(identity, &name, kind),
        }))
    }

    pub fn open_empty_tab(&mut self) -> i32 {
        self.mutate_tabs(WindowTabs::open_empty_tab)
    }

    pub fn select_tab(&mut self, tab_id: i32) -> bool {
        self.mutate_tabs(|tabs| tabs.select_tab(tab_id))
    }

    pub fn close_tabs(&mut self, tab_ids: &[i32]) -> CloseTabResult {
        self.mutate_tabs(|tabs| {
            let mut result = CloseTabResult {
                closed: false,
                selected_tab_id: tabs.selected_tab_id,
                is_home_selected: tabs.is_home_selected,
            };
            for &tab_id in tab_ids {
                let closed = tabs.close_tab(tab_id);
                result = CloseTabResult {
                    closed: result.closed || closed.closed,
                    ..closed
                };
            }
            result
        })
    }

    /// Moves tab `tab_id` through its own history (iOS keeps one per tab;
    /// desktop uses the window-wide history). `steps` back, or forward when
    /// `forward` is true. Returns false when there aren't that many files.
    pub fn step_tab_history(&mut self, tab_id: i32, steps: usize, forward: bool) -> bool {
        self.mutate_tabs(|tabs| {
            if forward {
                tabs.go_forward_in_tab(tab_id, steps)
            } else {
                tabs.go_back_in_tab(tab_id, steps)
            }
        })
    }

    /// Takes tab `tab_id` back past its first file to its start (an empty tab;
    /// iOS shows the Files list). Returns false when the tab has no file.
    pub fn return_tab_to_start(&mut self, tab_id: i32) -> bool {
        self.mutate_tabs(|tabs| tabs.return_tab_to_start(tab_id))
    }

    /// Selects the next or previous tab; past either end is Home, as on desktop.
    pub fn select_adjacent_tab(&mut self, forward: bool) {
        self.mutate_tabs(|tabs| {
            if forward {
                tabs.switch_to_next_tab();
            } else {
                tabs.switch_to_previous_tab();
            }
        });
    }

    pub fn move_tab(&mut self, from_index: usize, to_index: usize) -> bool {
        self.mutate_tabs(|tabs| tabs.move_tab(from_index, to_index))
    }

    /// Rebuilds the quick open index from the active Space plus the open tabs
    /// and recent files, so empty queries list recent and open files first.
    pub fn refresh_quick_open_from_tabs(&mut self, active_file: Option<&Path>) -> usize {
        let open_tabs: Vec<QuickOpenTabInput> = self
            .tabs
            .tabs
            .iter()
            .filter(|tab| tab.kind != TabKind::Empty)
            .map(|tab| QuickOpenTabInput {
                id: tab.id,
                kind: tab.kind.as_str().to_string(),
                title: tab.title.clone(),
                file_url: tab
                    .file
                    .as_ref()
                    .map(|file| file.url.clone())
                    .unwrap_or_default(),
            })
            .collect();
        let recents: Vec<QuickOpenRecentInput> = self
            .tabs
            .recent_files
            .iter()
            .map(|recent| QuickOpenRecentInput {
                url: recent.identity.url.clone(),
                name: recent.name.clone(),
                kind: recent.kind.as_str().to_string(),
            })
            .collect();
        let active_tab_id = if self.tabs.is_home_selected {
            -1
        } else {
            self.tabs.selected_tab_id
        };
        self.refresh_quick_open(&open_tabs, &recents, active_tab_id, active_file)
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
        let session = NoteSession::open_in(
            id,
            path,
            Some(&self.storage),
            self.active_workspace.clone(),
        )?;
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

    pub fn save_canvas_session_as(
        &mut self,
        session_id: u64,
        raw_path: PathBuf,
    ) -> Result<(), String> {
        let workspace = self.active_workspace.clone();
        let session = self
            .canvas_sessions
            .get_mut(&session_id)
            .ok_or_else(|| "Canvas session not found.".to_string())?;
        session.store.save_as(raw_path, workspace.as_deref())?;
        session.bump_revision();
        Ok(())
    }

    /// Relinks a file-backed card in `session_id`, importing external images/videos into the
    /// configured media folder when needed.
    pub fn relink_canvas_card(
        &mut self,
        session_id: u64,
        card_id: Uuid,
        file_path: &Path,
    ) -> Result<RelinkOutcome, String> {
        let destination = self.media_destination();
        let session = self
            .canvas_sessions
            .get_mut(&session_id)
            .ok_or_else(|| "Canvas session not found.".to_string())?;
        let outcome = session.relink_card(card_id, file_path, Some(&destination))?;
        if outcome.copied {
            self.workspace_revision = self.workspace_revision.wrapping_add(1);
        }
        Ok(outcome)
    }

    /// Pastes serialized cards into `session_id`, importing external media files across
    /// workspaces using the active `MediaDestination` settings.
    pub fn paste_canvas_cards(
        &mut self,
        session_id: u64,
        serialized: &str,
        position: Position,
    ) -> Result<Option<PasteOutcome>, String> {
        let destination = self.media_destination();
        let session = self
            .canvas_sessions
            .get_mut(&session_id)
            .ok_or_else(|| "Canvas session not found.".to_string())?;
        let outcome = session.paste_cards(serialized, position, Some(&destination));
        if outcome.as_ref().is_some_and(|o| o.imported_files > 0) {
            self.workspace_revision = self.workspace_revision.wrapping_add(1);
        }
        Ok(outcome)
    }

    /// Renames a card in `session_id`; when that renames a file on disk, propagates the
    /// relocation to bookmarks, open sessions, and closed canvases in the active workspace.
    pub fn rename_canvas_card(
        &mut self,
        session_id: u64,
        card_id: Uuid,
        new_name: &str,
    ) -> Result<RenameCardOutcome, String> {
        let outcome = {
            let session = self
                .canvas_sessions
                .get_mut(&session_id)
                .ok_or_else(|| "Canvas session not found.".to_string())?;
            let outcome = session.store.rename_card(card_id, new_name)?;
            if !matches!(outcome, RenameCardOutcome::Unchanged) {
                session.bump_revision();
            }
            outcome
        };
        if let RenameCardOutcome::FileRenamed {
            ref old_path,
            ref new_path,
            ..
        } = outcome
        {
            let relocation = ReferenceRelocation {
                old_path: old_path.clone(),
                new_path: new_path.clone(),
                is_dir: false,
            };
            self.apply_relocations(&[relocation], Some(session_id));
            self.workspace_revision = self.workspace_revision.wrapping_add(1);
        }
        Ok(outcome)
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

fn relocate_session_path(current: &Path, relocation: &ReferenceRelocation) -> Option<PathBuf> {
    if current == relocation.old_path {
        return Some(relocation.new_path.clone());
    }
    if relocation.is_dir {
        if let Ok(suffix) = current.strip_prefix(&relocation.old_path) {
            return Some(relocation.new_path.join(suffix));
        }
    }
    None
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::canvas::{NewCard, Position};
    use crate::settings::ThemeMode;
    use std::fs;

    #[test]
    fn tabs_are_saved_per_space_and_follow_renames_and_trash() {
        let root = std::env::temp_dir().join(format!(
            "notes_core_space_tabs_{}",
            uuid::Uuid::new_v4().simple()
        ));
        let data_dir = root.join("app_data");
        let spaces_parent = root.join("spaces");
        fs::create_dir_all(&data_dir).unwrap();
        fs::create_dir_all(&spaces_parent).unwrap();
        let mut controller = NotesController::with_platform_hooks(
            StoragePaths::in_dir(&data_dir),
            Box::new(NoopHttpFetcher),
            Box::new(DeletingTrash),
        );

        let first = controller.create_space(&spaces_parent, "First").unwrap();
        let note = first.join("Plan.md");
        let image = first.join("Photo.png");
        let pdf = first.join("Paper.pdf");
        fs::write(&note, "# Plan").unwrap();
        fs::write(&image, "png").unwrap();
        fs::write(&pdf, "pdf").unwrap();

        assert!(controller.open_file_tab(&pdf, TabPlacement::NewTab).is_err());
        controller
            .open_file_tab(&note, TabPlacement::SelectedTab)
            .unwrap();
        let revision = controller.revisions().tabs;
        let photo_tab = controller
            .open_file_tab(&image, TabPlacement::NewTab)
            .unwrap()
            .tab_id;
        assert!(controller.revisions().tabs != revision);
        assert_eq!(controller.tabs().tabs.len(), 2);
        assert_eq!(controller.tabs().selected_tab_id, photo_tab);

        // Another Space starts with its own (empty) tabs.
        let second = controller.create_space(&spaces_parent, "Second").unwrap();
        assert!(controller.tabs().tabs.is_empty());
        assert!(controller.tabs().is_home_selected);

        // Coming back restores the first Space's tabs and selection, also after
        // a relaunch.
        controller.open_workspace(first.clone()).unwrap();
        assert_eq!(controller.tabs().tabs.len(), 2);
        assert_eq!(controller.tabs().selected_tab().unwrap().title, "Photo.png");
        let mut relaunched = NotesController::new(StoragePaths::in_dir(&data_dir));
        relaunched.open_workspace(first.clone()).unwrap();
        assert_eq!(relaunched.tabs().tabs.len(), 2);
        assert_eq!(relaunched.tabs().selected_tab().unwrap().title, "Photo.png");

        // Renames update the tab in place. (Tab ids are new after the restore.)
        let plan_tab = controller.tabs().tabs[0].id;
        let renamed = controller.rename_item(&note, "Roadmap.md").unwrap();
        let plan = controller.tabs().tab_by_id(plan_tab).unwrap();
        assert_eq!(plan.title, "Roadmap.md");
        assert_eq!(
            plan.file.as_ref().unwrap().canonical_key,
            Some(canonical_path_key(&renamed))
        );

        // Quick open lists the open tabs, the selected one marked active.
        controller.refresh_quick_open_from_tabs(None);
        let response = controller.search_quick_open("", 50);
        let photo = response
            .items
            .iter()
            .find(|hit| hit.entry.name == "Photo.png")
            .unwrap();
        assert!(photo.entry.is_open_tab && photo.entry.is_active_tab);

        // Trashing a file closes its tab.
        controller.trash_item(&image).unwrap();
        assert_eq!(controller.tabs().tabs.len(), 1);
        assert_eq!(controller.tabs().selected_tab_id, plan_tab);

        let closed = controller.close_tabs(&[plan_tab]);
        assert!(closed.closed && closed.is_home_selected);
        controller.open_workspace(second).unwrap();
        controller.open_workspace(first).unwrap();
        assert!(controller.tabs().tabs.is_empty());
    }

    struct DeletingTrash;

    impl TrashProvider for DeletingTrash {
        fn trash_path(&self, path: &Path) -> Result<(), String> {
            if path.is_dir() {
                fs::remove_dir_all(path)
            } else {
                fs::remove_file(path)
            }
            .map_err(|err| err.to_string())
        }
    }

    #[test]
    fn bookmarks_files_in_spaces_other_than_the_active_one() {
        let root = std::env::temp_dir().join(format!(
            "notes_core_space_bookmarks_{}",
            uuid::Uuid::new_v4().simple()
        ));
        let data_dir = root.join("app_data");
        let spaces_parent = root.join("spaces");
        fs::create_dir_all(&data_dir).unwrap();
        fs::create_dir_all(&spaces_parent).unwrap();
        let mut controller = NotesController::new(StoragePaths::in_dir(&data_dir));

        let other = controller.create_space(&spaces_parent, "Other").unwrap();
        let other_note = other.join("Plan.md");
        fs::write(&other_note, "# Plan").unwrap();
        let active = controller.create_space(&spaces_parent, "Active").unwrap();
        let active_note = active.join("Ideas.md");
        fs::write(&active_note, "# Ideas").unwrap();
        assert_eq!(controller.active_workspace(), Some(active.as_path()));

        // Another Space: written to its own bookmarks.json, active list untouched.
        let revision = controller.revisions().bookmarks;
        controller.set_bookmarked_in_space(&other, &other_note, true).unwrap();
        assert!(controller.is_bookmarked_in_space(&other, &other_note));
        assert!(controller.bookmarks().is_empty());
        assert_eq!(controller.revisions().bookmarks, revision);

        // The active Space goes through the live store.
        controller.set_bookmarked_in_space(&active, &active_note, true).unwrap();
        assert!(controller.is_bookmarked(&active_note));
        assert!(controller.revisions().bookmarks != revision);

        // Opening the other Space shows its bookmark; removing it works there too.
        controller.open_workspace(other.clone()).unwrap();
        assert_eq!(controller.bookmarks().len(), 1);
        controller.set_bookmarked_in_space(&active, &active_note, false).unwrap();
        assert!(!controller.is_bookmarked_in_space(&active, &active_note));
        assert!(controller.set_bookmarked_in_space(&root.join("missing"), &active_note, true).is_err());

        let _ = fs::remove_dir_all(&root);
    }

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

    #[test]
    fn controller_milestone_2_closed_canvas_rewrite_relink_and_cross_workspace_paste() {
        let root = std::env::temp_dir().join(format!(
            "notes_core_controller_m2_{}",
            uuid::Uuid::new_v4().simple()
        ));
        let data_dir = root.join("app_data");
        let spaces_parent = root.join("spaces");
        let external_dir = root.join("external");
        fs::create_dir_all(&data_dir).unwrap();
        fs::create_dir_all(&spaces_parent).unwrap();
        fs::create_dir_all(&external_dir).unwrap();

        let png_bytes = b"\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR\x00\x00\x00\x01\x00\x00\x00\x01\x08\x02\x00\x00\x00\x90wS\xde";

        let paths = StoragePaths::in_dir(&data_dir);
        let mut controller = NotesController::new(paths);

        // Space A with two canvases (one will stay open, one will be closed) and one image.
        let space_a = controller.create_space(&spaces_parent, "SpaceA").unwrap();
        let img_a = space_a.join("photo.png");
        fs::write(&img_a, png_bytes).unwrap();

        let closed_canvas = controller.create_canvas_file(&space_a).unwrap();
        let closed_id = controller
            .open_canvas_session(closed_canvas.path.clone())
            .unwrap();
        {
            let s = controller.canvas_session_mut(closed_id).unwrap();
            s.store.document.add(
                Position { x: 0.0, y: 0.0 },
                NewCard::File {
                    kind: "image",
                    relative_path: "photo.png",
                },
            );
            s.save().unwrap();
        }
        assert!(controller.close_canvas_session(closed_id));

        let open_canvas = controller.create_canvas_file(&space_a).unwrap();
        let open_id = controller
            .open_canvas_session(open_canvas.path.clone())
            .unwrap();
        let open_card_id = {
            let s = controller.canvas_session_mut(open_id).unwrap();
            let id = s
                .store
                .document
                .add(
                    Position { x: 10.0, y: 20.0 },
                    NewCard::File {
                        kind: "image",
                        relative_path: "photo.png",
                    },
                )
                .unwrap();
            s.save().unwrap();
            id
        };

        // Rename photo.png -> renamed.png: both open canvas and closed canvas on disk update!
        let renamed_img = controller.rename_item(&img_a, "renamed.png").unwrap();
        assert_eq!(renamed_img.file_name().unwrap(), "renamed.png");
        assert_eq!(
            controller
                .canvas_session(open_id)
                .unwrap()
                .store
                .document
                .cards()[0]
                .field("relativePath"),
            Some("renamed.png")
        );
        // Reopen closed canvas and verify disk reference was updated automatically.
        let reopened_closed_id = controller
            .open_canvas_session(closed_canvas.path.clone())
            .unwrap();
        assert_eq!(
            controller
                .canvas_session(reopened_closed_id)
                .unwrap()
                .store
                .document
                .cards()[0]
                .field("relativePath"),
            Some("renamed.png")
        );
        controller.close_canvas_session(reopened_closed_id);

        // Relink card on open canvas to an external PNG: imports into Space A's Media folder.
        let ext_png = external_dir.join("outside.png");
        fs::write(&ext_png, png_bytes).unwrap();
        let relink = controller
            .relink_canvas_card(open_id, open_card_id, &ext_png)
            .unwrap();
        assert!(relink.changed);
        assert!(relink.copied);
        assert!(relink.relative_path.starts_with("Media/"));
        assert!(relink.resolved_path.is_file());

        // Copy the relinked image card from Space A and paste into Space B via NotesController.
        let mut copy_ids = HashSet::new();
        copy_ids.insert(open_card_id);
        let payload = controller
            .canvas_session(open_id)
            .unwrap()
            .build_copy_payload(&copy_ids)
            .unwrap();

        let space_b = controller.create_space(&spaces_parent, "SpaceB").unwrap();
        let canvas_b = controller.create_canvas_file(&space_b).unwrap();
        let canvas_b_id = controller.open_canvas_session(canvas_b.path).unwrap();
        let paste = controller
            .paste_canvas_cards(
                canvas_b_id,
                &payload.serialized_cards,
                Position { x: 100.0, y: 100.0 },
            )
            .unwrap()
            .unwrap();
        assert_eq!(paste.ids.len(), 1);
        assert_eq!(paste.skipped, 0);
        assert_eq!(paste.imported_files, 1);
        let pasted_rel = controller
            .canvas_session(canvas_b_id)
            .unwrap()
            .store
            .document
            .cards()[0]
            .field("relativePath")
            .unwrap()
            .to_string();
        assert!(pasted_rel.starts_with("Media/"));
        assert!(space_b.join(&pasted_rel).is_file());

        let _ = fs::remove_dir_all(&root);
    }
}
