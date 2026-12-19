//! UniFFI 0.33 facade over `notes-core` generating strongly-typed Swift (iOS/macOS)
//! and Kotlin (Android) bindings from a single pure-Rust backend.
//!
//! Zero business logic lives in this crate: every method validates/converts FFI DTOs
//! and delegates directly to [`notes_core::controller::NotesController`],
//! [`notes_core::editor_session`], and [`notes_core::canvas_store`].

pub mod canvas_dto;
pub mod canvas_session;
pub mod dto;
pub mod editor_dto;
pub mod error;
pub mod note_session;

use std::{
    path::{Path, PathBuf},
    sync::{
        atomic::{AtomicU64, Ordering},
        Arc, Mutex,
    },
};

use notes_core::{
    controller::NotesController as CoreNotesController,
    platform::{HttpFetcher, NoopHttpFetcher, TrashProvider, UnsupportedTrashProvider},
    search_service::SearchService,
    settings::{
        self, DEFAULT_CANVAS_CORNER_RADIUS, DEFAULT_PRIMARY_COLOR_HEX, DEFAULT_TEXT_SCALE,
        GRAYSCALE_PRIMARY_COLOR_HEX, MAX_CANVAS_CORNER_RADIUS, MAX_TEXT_SCALE,
        MIN_CANVAS_CORNER_RADIUS, MIN_TEXT_SCALE, PRIMARY_COLOR_PRESETS, TEXT_SCALE_STEP,
    },
    storage::StoragePaths,
    web_media::{self, DEFAULT_MEDIA_FOLDER_NAME},
    workspace::EntryKind,
    SUPPORTED_LANGUAGES,
};

pub use canvas_dto::{
    AlignmentGuideDto, CanvasCardDto, CanvasCopyPayloadDto, CanvasGuideResultDto,
    CanvasPasteResultDto, CanvasPositionDto, CanvasRelinkResultDto, CanvasRenameCardResultDto,
    CanvasSizeDto, CanvasStateDto, ExtensionLineDto, GuideOrientationDto, GuideRectDto,
    NewCanvasCardDto, SpacingGuideDto,
};
pub use canvas_session::CanvasSession;
pub use dto::{
    AppearanceSettingsDto, AttachmentOccurrenceDto, BackgroundShadesDto, BookmarkDto,
    CachedLinkPreviewDto, ChosenMediaFolderDto, ClosedCanvasRewriteReportDto,
    ControllerRevisionsDto, EntryKindDto, FileEntryDto, FileSearchGroupDto, FolderStatsDto,
    GeneralSettingsDto, GlobalSearchLineMatchDto, GroupedAttachmentDto, HttpResponseDto,
    ImportedMediaDto, MarkdownEditorSettingsDto, MediaAlignmentDto, MediaFolderModeDto, MediaUsagesDto,
    PastedMediaLinkDto,
    MoveItemsOutcomeDto,
    MovedItemDto, MultiSpaceSearchResponseDto, OpenTabSearchInputDto, PathSearchMatchDto,
    PlatformHttpFetcher, PlatformTrashProvider, PrimaryColorPresetDto, QuickOpenHitDto,
    QuickOpenRecentInputDto, QuickOpenResponseDto, QuickOpenTabInputDto, ReferenceRelocationDto,
    SearchOptionsDto, SearchResponseDto, SettingsConstantsDto, SettingsDto, SpaceDto, SpaceIconDto,
    SpaceSearchResultDto, TextRangeDto, ThemeModeDto, ValidatedMediaFolderDto, WindowStyleDto,
    CloseTabResultDto, OpenFileTabResultDto, TabDto, TabHistoryEntryDto, TabKindDto, TabPlacementDto,
    TabsStateDto,
};
pub use editor_dto::{
    ActiveFormatsDto, BlockTypeDto, CodeBlockFormatDto, CodeLanguageInfoDto, ColumnSideDto,
    CutParagraphResultDto, DocumentMediaSequenceDto, EditorPresentationDto,
    EditorSearchResponseDto, HeadingFormatDto, InlineFormatDto, InlineMathFormatDto,
    LineInsertPositionDto, ListBlockFormatDto, MediaLayoutDto, ListToggleKindDto, LivePreviewTableSelectionDto,
    MarkdownFormattingDto, MediaBlockFormatDto, OutlineEntryDto, ParagraphDuplicateDirectionDto,
    ParagraphMoveDirectionDto, PresentationRequestDto, ReadingDecorationDto, RenderedCellDto,
    RenderedCodeBlockDto, RenderedHeadingDto, RenderedListMarkerDto, RenderedMathOverlayDto,
    RenderedMediaDto, RenderedTableDto, ResolvedMediaLinkDto, SyntaxHighlightSpanDto,
    TableAppendResultDto, TableArrowEntryDto, TableBlockFormatDto, TableCellPositionDto,
    ToggleHeadingResultDto, Utf16ListTabResultDto, Utf16SelectionDto, Utf16TableTabResultDto,
    Utf16TextEditDto,
};
pub use error::NotesError;
pub use note_session::NoteSession;

use dto::{HttpFetcherBridge, TrashProviderBridge};

uniffi::setup_scaffolding!();

/// Sizes an inline media preview exactly like the desktop editor, from the media's
/// natural pixel size, the text column width, and the source's requested width.
#[uniffi::export]
pub fn compute_media_layout(
    natural_width: f64,
    natural_height: f64,
    available_width: f64,
    requested_width: f64,
    is_wiki: bool,
    has_caption: bool,
) -> MediaLayoutDto {
    notes_core::compute_media_layout(
        natural_width,
        natural_height,
        available_width,
        requested_width,
        is_wiki,
        has_caption,
        true,
    )
    .into()
}

/// Canonical settings defaults and bounds from `notes-core`.
#[uniffi::export]
pub fn settings_constants() -> SettingsConstantsDto {
    SettingsConstantsDto {
        default_media_folder_path: DEFAULT_MEDIA_FOLDER_NAME.to_string(),
        default_primary_color_hex: DEFAULT_PRIMARY_COLOR_HEX.to_string(),
        grayscale_primary_color_hex: GRAYSCALE_PRIMARY_COLOR_HEX.to_string(),
        default_text_scale: DEFAULT_TEXT_SCALE,
        min_text_scale: MIN_TEXT_SCALE,
        max_text_scale: MAX_TEXT_SCALE,
        text_scale_step: TEXT_SCALE_STEP,
        default_canvas_corner_radius: DEFAULT_CANVAS_CORNER_RADIUS,
        min_canvas_corner_radius: MIN_CANVAS_CORNER_RADIUS,
        max_canvas_corner_radius: MAX_CANVAS_CORNER_RADIUS,
    }
}

/// Canonical accent-color presets shared across desktop and mobile.
#[uniffi::export]
pub fn primary_color_presets() -> Vec<PrimaryColorPresetDto> {
    PRIMARY_COLOR_PRESETS.iter().map(Into::into).collect()
}

/// Validates and normalizes a relative media subfolder path using `notes-core` rules.
#[uniffi::export]
pub fn validate_media_folder_path(raw: String) -> Result<ValidatedMediaFolderDto, NotesError> {
    settings::validate_media_folder_path(&raw)
        .map(Into::into)
        .map_err(NotesError::from)
}

/// Resolves a user-chosen existing folder inside `workspace_dir` to a Space-relative
/// media subfolder path (or indicates that the Space root itself was chosen).
#[uniffi::export]
pub fn resolve_chosen_media_folder(
    workspace_dir: String,
    chosen_dir: String,
) -> Result<ChosenMediaFolderDto, NotesError> {
    settings::resolve_chosen_media_folder(Path::new(&workspace_dir), Path::new(&chosen_dir))
        .map(Into::into)
        .map_err(NotesError::from)
}

/// Top-level UniFFI facade coordinating storage, spaces, workspace CRUD, bookmarks,
/// settings, search, quick-open, link previews, and open note/canvas sessions.
#[derive(uniffi::Object)]
pub struct NotesController {
    inner: Arc<Mutex<CoreNotesController>>,
    /// Dedicated lock for multi-Space and workspace search scans so slow
    /// background filesystem crawls never stall main-thread editor calls.
    search_service: Mutex<SearchService>,
    /// Monotonic token incremented whenever a new search starts or `cancel_search`
    /// is called so any in-flight scan aborts cooperatively and releases its lock.
    search_generation: AtomicU64,
    /// Shared with the core controller so slow media-link lookups run without
    /// holding `inner`'s lock.
    http_fetcher: Arc<dyn HttpFetcher>,
}

#[uniffi::export]
impl NotesController {
    /// Creates a new `NotesController` storing app data inside `data_dir`.
    #[uniffi::constructor]
    pub fn new(data_dir: String) -> Arc<Self> {
        let storage = StoragePaths::in_dir(Path::new(&data_dir));
        Arc::new(Self {
            inner: Arc::new(Mutex::new(CoreNotesController::new(storage))),
            search_service: Mutex::new(SearchService::new()),
            search_generation: AtomicU64::new(0),
            http_fetcher: Arc::new(NoopHttpFetcher),
        })
    }

    /// Creates a new `NotesController` with platform-supplied HTTP fetcher and OS Trash hooks.
    #[uniffi::constructor]
    pub fn with_platform_hooks(
        data_dir: String,
        http_fetcher: Option<Box<dyn PlatformHttpFetcher>>,
        trash_provider: Option<Box<dyn PlatformTrashProvider>>,
    ) -> Arc<Self> {
        let storage = StoragePaths::in_dir(Path::new(&data_dir));
        let fetcher: Arc<dyn HttpFetcher> = match http_fetcher {
            Some(f) => Arc::new(HttpFetcherBridge(f)),
            None => Arc::new(NoopHttpFetcher),
        };
        let trash: Box<dyn TrashProvider> = match trash_provider {
            Some(t) => Box::new(TrashProviderBridge(t)),
            None => Box::new(UnsupportedTrashProvider),
        };
        Arc::new(Self {
            inner: Arc::new(Mutex::new(CoreNotesController::with_platform_hooks(
                storage,
                Box::new(Arc::clone(&fetcher)),
                trash,
            ))),
            search_service: Mutex::new(SearchService::new()),
            search_generation: AtomicU64::new(0),
            http_fetcher: fetcher,
        })
    }

    /// Returns the semantic version of the underlying `notes-core` crate.
    pub fn version(&self) -> String {
        notes_core::core_version().to_string()
    }

    /// Monotonic revision counters for each state slice (for frontend cache invalidation).
    pub fn revisions(&self) -> ControllerRevisionsDto {
        let guard = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        guard.revisions().into()
    }

    /// Supported syntax-highlighting languages for fenced code blocks.
    pub fn supported_code_languages(&self) -> Vec<CodeLanguageInfoDto> {
        SUPPORTED_LANGUAGES
            .iter()
            .map(|info| CodeLanguageInfoDto {
                id: info.id.to_string(),
                display_name: info.display_name.to_string(),
                aliases: info.aliases.iter().map(|s| (*s).to_string()).collect(),
            })
            .collect()
    }

    // -------------------------------------------------------------------------
    // Spaces & active workspace
    // -------------------------------------------------------------------------

    pub fn spaces(&self) -> Vec<SpaceDto> {
        let guard = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        guard
            .spaces()
            .into_iter()
            .map(SpaceDto::from_entry)
            .collect()
    }

    pub fn create_space(&self, parent_dir: String, name: String) -> Result<String, NotesError> {
        let mut guard = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        let path = guard.create_space(Path::new(&parent_dir), &name)?;
        Ok(path.to_string_lossy().into_owned())
    }

    pub fn open_workspace(&self, folder: String) -> Result<(), NotesError> {
        let mut guard = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        guard.open_workspace(PathBuf::from(folder))?;
        Ok(())
    }

    pub fn active_workspace(&self) -> Option<String> {
        let guard = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        guard
            .active_workspace()
            .map(|p| p.to_string_lossy().into_owned())
    }

    pub fn set_space_pinned(&self, path: String, pinned: bool) {
        let mut guard = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        guard.spaces_mut().set_pinned(Path::new(&path), pinned);
    }

    pub fn remove_space(&self, path: String) {
        let mut guard = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        guard.spaces_mut().remove(Path::new(&path));
    }

    pub fn set_space_emoji(&self, folder: String, emoji: String) -> Result<(), NotesError> {
        let mut guard = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        guard
            .spaces_mut()
            .set_space_emoji(Path::new(&folder), &emoji)?;
        Ok(())
    }

    pub fn set_space_image(&self, folder: String, image_path: String) -> Result<(), NotesError> {
        let mut guard = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        guard
            .spaces_mut()
            .set_space_image(Path::new(&folder), Path::new(&image_path))?;
        Ok(())
    }

    pub fn clear_space_icon(&self, folder: String) -> Result<(), NotesError> {
        let mut guard = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        guard.spaces_mut().clear_space_icon(Path::new(&folder))?;
        Ok(())
    }

    pub fn reload_spaces(&self) {
        let mut guard = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        guard.spaces_mut().reload();
    }

    // -------------------------------------------------------------------------
    // Workspace filesystem operations
    // -------------------------------------------------------------------------

    pub fn list_directory(&self, folder: String) -> Result<Vec<FileEntryDto>, NotesError> {
        let entries = notes_core::workspace::directory_entries(Path::new(&folder))
            .map_err(|err| NotesError::from(err.to_string()))?;
        Ok(entries.into_iter().map(Into::into).collect())
    }

    pub fn media_usages(&self, folder: String, path: String) -> Result<MediaUsagesDto, NotesError> {
        let (documents, incomplete) =
            notes_core::workspace::media_usages(Path::new(&folder), Path::new(&path))
                .map_err(|err| NotesError::from(err.to_string()))?;
        Ok(MediaUsagesDto {
            documents: documents.into_iter().map(Into::into).collect(),
            incomplete,
        })
    }

    pub fn folder_stats(&self, folder: String) -> Result<FolderStatsDto, NotesError> {
        let stats = notes_core::workspace::count_folder_contents(Path::new(&folder))
            .map_err(|err| NotesError::from(err.to_string()))?;
        Ok(stats.into())
    }

    pub fn ancestor_folders(&self, path: String) -> Vec<String> {
        let guard = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        guard
            .ancestor_folders(Path::new(&path))
            .into_iter()
            .map(|p| p.to_string_lossy().into_owned())
            .collect()
    }

    pub fn create_markdown_file(&self, folder: String) -> Result<FileEntryDto, NotesError> {
        let mut guard = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        Ok(guard.create_markdown_file(Path::new(&folder))?.into())
    }

    pub fn create_canvas_file(&self, folder: String) -> Result<FileEntryDto, NotesError> {
        let mut guard = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        Ok(guard.create_canvas_file(Path::new(&folder))?.into())
    }

    pub fn create_folder(&self, parent: String) -> Result<FileEntryDto, NotesError> {
        let mut guard = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        Ok(guard.create_folder(Path::new(&parent))?.into())
    }

    pub fn rename_item(&self, current_path: String, new_name: String) -> Result<String, NotesError> {
        let mut guard = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        let new_path = guard.rename_item(Path::new(&current_path), &new_name)?;
        Ok(new_path.to_string_lossy().into_owned())
    }

    pub fn move_items(
        &self,
        source_paths: Vec<String>,
        destination_dir: String,
    ) -> MoveItemsOutcomeDto {
        let mut guard = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        let sources: Vec<PathBuf> = source_paths.into_iter().map(PathBuf::from).collect();
        guard
            .move_items(&sources, Path::new(&destination_dir))
            .into()
    }

    pub fn duplicate_item(&self, source_path: String) -> Result<FileEntryDto, NotesError> {
        let mut guard = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        Ok(guard.duplicate_item(Path::new(&source_path))?.into())
    }

    pub fn trash_item(&self, path: String) -> Result<(), NotesError> {
        let mut guard = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        guard.trash_item(Path::new(&path))?;
        Ok(())
    }

    pub fn rewrite_closed_canvases(
        &self,
        relocations: Vec<ReferenceRelocationDto>,
    ) -> ClosedCanvasRewriteReportDto {
        let guard = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        let core_relocations: Vec<_> = relocations.into_iter().map(Into::into).collect();
        guard.rewrite_closed_canvases(&core_relocations).into()
    }

    // -------------------------------------------------------------------------
    // Bookmarks
    // -------------------------------------------------------------------------

    pub fn bookmarks(&self) -> Vec<BookmarkDto> {
        let guard = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        guard.bookmarks().into_iter().map(Into::into).collect()
    }

    pub fn is_bookmarked(&self, path: String) -> bool {
        let guard = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        guard.is_bookmarked(Path::new(&path))
    }

    pub fn add_bookmark(&self, path: String) -> Result<(), NotesError> {
        let mut guard = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        guard.add_bookmark(Path::new(&path))?;
        Ok(())
    }

    pub fn remove_bookmark(&self, path: String) -> Result<(), NotesError> {
        let mut guard = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        guard.remove_bookmark(Path::new(&path))?;
        Ok(())
    }

    /// Re-reads the active workspace's `bookmarks.json` after outside changes (another
    /// app or a sync). Returns whether the list changed; `revisions().bookmarks` moves
    /// only then.
    pub fn refresh_bookmarks(&self) -> bool {
        let mut guard = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        guard.refresh_bookmarks()
    }

    /// Whether `path` is bookmarked in the Space at `space_root` (any registered Space,
    /// not only the active one).
    pub fn is_bookmarked_in_space(&self, space_root: String, path: String) -> bool {
        let guard = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        guard.is_bookmarked_in_space(Path::new(&space_root), Path::new(&path))
    }

    /// Adds or removes a bookmark in the Space at `space_root`. For the active
    /// workspace this is `add_bookmark` / `remove_bookmark`; another Space has its own
    /// `bookmarks.json` updated.
    pub fn set_bookmarked_in_space(
        &self,
        space_root: String,
        path: String,
        bookmarked: bool,
    ) -> Result<(), NotesError> {
        let mut guard = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        guard.set_bookmarked_in_space(Path::new(&space_root), Path::new(&path), bookmarked)?;
        Ok(())
    }

    // -------------------------------------------------------------------------
    // Settings
    // -------------------------------------------------------------------------

    pub fn settings(&self) -> SettingsDto {
        let guard = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        guard.settings().clone().into()
    }

    pub fn update_settings(&self, settings: SettingsDto) -> Result<SettingsDto, NotesError> {
        let mut guard = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        guard.update_settings(settings.into())?;
        Ok(guard.settings().clone().into())
    }

    // -------------------------------------------------------------------------
    // Search & Quick Open
    // -------------------------------------------------------------------------

    pub fn search_workspace(
        &self,
        open_tabs: Vec<OpenTabSearchInputDto>,
        active_file: Option<String>,
        query: String,
        options: SearchOptionsDto,
    ) -> SearchResponseDto {
        let workspace_dir = {
            let guard = self.inner.lock().unwrap_or_else(|e| e.into_inner());
            guard.active_workspace().map(Path::to_path_buf)
        };
        let core_tabs: Vec<_> = open_tabs.into_iter().map(Into::into).collect();
        let active_path = active_file.map(PathBuf::from);
        let mut search_guard = self
            .search_service
            .lock()
            .unwrap_or_else(|e| e.into_inner());
        search_guard
            .search(
                workspace_dir.as_deref(),
                &core_tabs,
                active_path.as_deref(),
                None,
                &query,
                options.into(),
            )
            .into()
    }

    /// Cooperatively cancels any in-flight multi-Space search scan.
    pub fn cancel_search(&self) {
        self.search_generation.fetch_add(1, Ordering::SeqCst);
    }

    /// Searches files, folders, and full-text note/canvas contents across all
    /// registered Spaces (or only the open Space when `current_space_only` is
    /// true), prioritizing the open Space first. A non-empty `file_kinds` keeps
    /// only files of those kinds (no folders). Snapshots controller state
    /// briefly and releases the main controller mutex before scanning disk.
    pub fn search_all_spaces(
        &self,
        open_tabs: Vec<OpenTabSearchInputDto>,
        active_file: Option<String>,
        query: String,
        options: SearchOptionsDto,
        current_space_only: bool,
        file_kinds: Vec<EntryKindDto>,
    ) -> MultiSpaceSearchResponseDto {
        // Bump generation BEFORE acquiring `search_service` so any in-flight
        // older scan aborts immediately and yields the lock.
        let generation = self.search_generation.fetch_add(1, Ordering::SeqCst) + 1;

        let extra_tabs: Vec<_> = open_tabs.into_iter().map(Into::into).collect();
        let (spaces, merged_tabs) = {
            let guard = self.inner.lock().unwrap_or_else(|e| e.into_inner());
            guard.snapshot_multi_space_search_inputs(&extra_tabs, current_space_only)
        };
        let active_path = active_file.map(PathBuf::from);
        let file_kinds: Vec<EntryKind> = file_kinds.into_iter().map(Into::into).collect();
        let mut search_guard = self
            .search_service
            .lock()
            .unwrap_or_else(|e| e.into_inner());
        search_guard
            .search_spaces_cancellable(
                &spaces,
                &merged_tabs,
                active_path.as_deref(),
                &query,
                options.into(),
                &file_kinds,
                || self.search_generation.load(Ordering::Relaxed) != generation,
            )
            .into()
    }

    pub fn refresh_quick_open(
        &self,
        open_tabs: Vec<QuickOpenTabInputDto>,
        recent_files: Vec<QuickOpenRecentInputDto>,
        active_tab_id: i32,
        active_file: Option<String>,
    ) -> u64 {
        let mut guard = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        let tabs: Vec<_> = open_tabs.into_iter().map(Into::into).collect();
        let recents: Vec<_> = recent_files.into_iter().map(Into::into).collect();
        let active_path = active_file.map(PathBuf::from);
        guard.refresh_quick_open(&tabs, &recents, active_tab_id, active_path.as_deref()) as u64
    }

    pub fn search_quick_open(&self, query: String, limit: u32) -> QuickOpenResponseDto {
        let guard = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        guard.search_quick_open(&query, limit as usize).into()
    }

    /// Re-indexes the active Space for quick open, adding the open tabs and
    /// recent files kept by the controller (`tabs_state`), so an empty query
    /// lists recent and open files first.
    pub fn refresh_quick_open_from_tabs(&self, active_file: Option<String>) -> u64 {
        let mut guard = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        let active_path = active_file.map(PathBuf::from);
        guard.refresh_quick_open_from_tabs(active_path.as_deref()) as u64
    }

    // -------------------------------------------------------------------------
    // Tabs (the active Space's open documents, saved per Space)
    // -------------------------------------------------------------------------

    pub fn tabs_state(&self) -> TabsStateDto {
        let guard = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        guard.tabs().into()
    }

    /// Whether `path` can be opened in a tab (notes, canvases, images, videos).
    pub fn can_open_in_tab(&self, path: String) -> bool {
        CoreNotesController::tab_kind_for_path(Path::new(&path)).is_some()
    }

    /// Opens `path` in a tab picked by `placement`. Fails for folders and files
    /// that open outside tabs.
    pub fn open_file_tab(
        &self,
        path: String,
        placement: TabPlacementDto,
    ) -> Result<OpenFileTabResultDto, NotesError> {
        let mut guard = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        Ok(guard
            .open_file_tab(Path::new(&path), placement.into())?
            .into())
    }

    pub fn open_empty_tab(&self) -> i32 {
        let mut guard = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        guard.open_empty_tab()
    }

    pub fn select_tab(&self, tab_id: i32) -> bool {
        let mut guard = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        guard.select_tab(tab_id)
    }

    /// Closes `tab_ids` in order. When the selected tab closes, the tab before it
    /// (or after it, or Home) is selected, as on desktop.
    pub fn close_tabs(&self, tab_ids: Vec<i32>) -> CloseTabResultDto {
        let mut guard = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        guard.close_tabs(&tab_ids).into()
    }

    /// Goes `steps` files back in tab `tab_id`'s own history. False when the tab
    /// has fewer files to go back to.
    pub fn tab_go_back(&self, tab_id: i32, steps: u32) -> bool {
        let mut guard = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        guard.step_tab_history(tab_id, steps as usize, false)
    }

    /// Goes `steps` files forward in tab `tab_id`'s own history.
    pub fn tab_go_forward(&self, tab_id: i32, steps: u32) -> bool {
        let mut guard = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        guard.step_tab_history(tab_id, steps as usize, true)
    }

    /// Takes tab `tab_id` back past its first file to where it started (an
    /// empty tab, shown as the Files list on iPhone). Its files stay on the
    /// forward list.
    pub fn tab_return_to_start(&self, tab_id: i32) -> bool {
        let mut guard = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        guard.return_tab_to_start(tab_id)
    }

    /// Selects the next or previous tab (⌥⌘→ / ⌥⌘← on desktop); past either end
    /// is Home.
    pub fn select_adjacent_tab(&self, forward: bool) {
        let mut guard = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        guard.select_adjacent_tab(forward);
    }

    pub fn move_tab(&self, from_index: u32, to_index: u32) -> bool {
        let mut guard = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        guard.move_tab(from_index as usize, to_index as usize)
    }

    // -------------------------------------------------------------------------
    // Link previews
    // -------------------------------------------------------------------------

    pub fn fetch_link_preview(&self, page_url: String) -> Result<CachedLinkPreviewDto, NotesError> {
        let guard = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        Ok(guard.fetch_link_preview(&page_url)?.into())
    }

    /// Imports a local image or video into the active Space's configured media
    /// folder (or references it directly if it already lives inside the Space).
    pub fn import_local_media(
        &self,
        source_path: String,
        target_document_path: Option<String>,
        alt: String,
    ) -> Result<ImportedMediaDto, NotesError> {
        let target = self.media_import_target(target_document_path.as_deref());
        let saved = web_media::import_local_file(
            &source_path,
            &target.root,
            &alt,
            &target.note_dir,
            &target.workspace_dir,
            &target.destination,
        )
        .map_err(NotesError::from)?;
        Ok(saved.into())
    }

    /// The file URL to download for a pasted media link (see [`pasted_media_links`]).
    /// An X post link is looked up through the platform HTTP fetcher, so this blocks:
    /// call it off the main thread.
    pub fn resolve_media_download_url(&self, url: String) -> Result<String, NotesError> {
        web_media::resolve_media_download_url(self.http_fetcher.as_ref(), &url)
            .map_err(NotesError::from)
    }

    /// Validates a media file the platform downloaded to `temp_path` and saves it into
    /// the configured media folder, as desktop does for pasted and dropped web media.
    /// `final_url`, `content_disposition` and `content_type` come from the HTTP
    /// response and name the file. The temporary file is left for the caller to delete.
    pub fn save_downloaded_media(
        &self,
        temp_path: String,
        final_url: String,
        content_disposition: String,
        content_type: String,
        target_document_path: Option<String>,
        alt: String,
    ) -> Result<ImportedMediaDto, NotesError> {
        let target = self.media_import_target(target_document_path.as_deref());
        let saved = web_media::finalize_downloaded_file(
            Path::new(&temp_path),
            &target.root,
            &final_url,
            &content_disposition,
            &content_type,
            &alt,
            &target.note_dir,
            &target.workspace_dir,
            &target.destination,
        )
        .map_err(NotesError::from)?;
        Ok(saved.into())
    }

    // -------------------------------------------------------------------------
    // Active Note & Canvas Sessions
    // -------------------------------------------------------------------------

    pub fn open_note_session(&self, path: String) -> Result<Arc<NoteSession>, NotesError> {
        let id = {
            let mut guard = self.inner.lock().unwrap_or_else(|e| e.into_inner());
            guard.open_note_session(PathBuf::from(path))?
        };
        Ok(Arc::new(NoteSession {
            id,
            controller: Arc::clone(&self.inner),
        }))
    }

    pub fn close_note_session(&self, session_id: u64) -> bool {
        let mut guard = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        guard.close_note_session(session_id)
    }

    pub fn open_canvas_session(&self, path: String) -> Result<Arc<CanvasSession>, NotesError> {
        let id = {
            let mut guard = self.inner.lock().unwrap_or_else(|e| e.into_inner());
            guard.open_canvas_session(PathBuf::from(path))?
        };
        Ok(Arc::new(CanvasSession {
            id,
            controller: Arc::clone(&self.inner),
        }))
    }

    pub fn close_canvas_session(&self, session_id: u64) -> bool {
        let mut guard = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        guard.close_canvas_session(session_id)
    }
}

/// Where imported media for a document goes: the active Space (or the document's
/// folder when there is none) and the configured media folder inside it.
struct MediaImportTarget {
    root: String,
    note_dir: String,
    workspace_dir: String,
    destination: web_media::MediaDestination,
}

impl NotesController {
    fn media_import_target(&self, target_document_path: Option<&str>) -> MediaImportTarget {
        let (workspace_dir, destination) = {
            let guard = self.inner.lock().unwrap_or_else(|e| e.into_inner());
            (
                guard
                    .active_workspace()
                    .map(|p| p.to_string_lossy().into_owned()),
                guard.media_destination(),
            )
        };
        let note_dir = target_document_path
            .and_then(|p| Path::new(p).parent())
            .map(|p| p.to_string_lossy().into_owned())
            .unwrap_or_default();
        let root = workspace_dir
            .clone()
            .filter(|p| !p.is_empty())
            .unwrap_or_else(|| note_dir.clone());
        MediaImportTarget {
            root,
            note_dir,
            workspace_dir: workspace_dir.unwrap_or_default(),
            destination,
        }
    }
}

/// Image and video links in pasted plain text, which the app offers to download
/// instead of pasting the URL. Empty unless every non-empty line is such a link.
#[uniffi::export]
pub fn pasted_media_links(text: String) -> Vec<PastedMediaLinkDto> {
    web_media::pasted_text_media_links(&text)
        .into_iter()
        .map(|candidate| PastedMediaLinkDto {
            source: web_media::media_link_source_label(&candidate.url),
            max_bytes: if candidate.is_video {
                web_media::MAX_REMOTE_VIDEO_BYTES
            } else {
                web_media::MAX_REMOTE_IMAGE_BYTES
            },
            url: candidate.url,
            label: candidate.label,
            referer: candidate.referer,
            is_video: candidate.is_video,
        })
        .collect()
}
