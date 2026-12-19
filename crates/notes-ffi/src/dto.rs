use std::path::{Path, PathBuf};

use notes_core::{
    bookmarks::BookmarkItem,
    canvas_store::{ClosedCanvasRewriteReport, ReferenceRelocation},
    controller::ControllerRevisions,
    link_preview::CachedLinkPreview,
    platform::{HttpFetcher, HttpResponse, TrashProvider},
    quick_open_service::{
        QuickOpenHit, QuickOpenRecentInput, QuickOpenResponse, QuickOpenTabInput,
    },
    search_service::{
        FileSearchGroup, GlobalSearchResponse, MultiSpaceSearchResponse, OpenTabSearchInput,
        PathSearchMatch, SpaceSearchResult,
    },
    settings::{
        AppSettings, AppearanceSettings, BackgroundShades, ChosenMediaFolder, GeneralSettings,
        MarkdownEditorSettings, MediaAlignment, MediaFolderModeSetting, PrimaryColorPreset,
        ThemeMode, ValidatedMediaFolder, WindowStyle,
    },
    spaces::{display_path, folder_name, load_space_icon, SpaceEntry, SpaceIcon},
    tabs::{CloseTabResult, FileLocation, OpenFileTabResult, TabKind, TabRecord, WindowTabs},
    web_media::SavedMediaResult,
    workspace::{
        parse_file_display_name, path_to_file_url, AttachmentOccurrenceEntry, DirectoryEntry,
        EntryKind, FolderStats, GroupedAttachment, MoveItemsOutcome, MovedItem,
    },
    GlobalSearchLineMatch, SearchOptions,
};

use crate::error::NotesError;

// -----------------------------------------------------------------------------
// Platform callback interfaces (iOS URLSession / Android OkHttp & OS Trash)
// -----------------------------------------------------------------------------

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct HttpResponseDto {
    pub status: u16,
    pub content_type: Option<String>,
    pub final_url: Option<String>,
    pub body: Vec<u8>,
}

#[uniffi::export(callback_interface)]
pub trait PlatformHttpFetcher: Send + Sync {
    fn get(&self, url: String, max_bytes: u64) -> Result<HttpResponseDto, NotesError>;
}

#[uniffi::export(callback_interface)]
pub trait PlatformTrashProvider: Send + Sync {
    fn trash_path(&self, path: String) -> Result<(), NotesError>;
}

pub(crate) struct HttpFetcherBridge(pub Box<dyn PlatformHttpFetcher>);

impl HttpFetcher for HttpFetcherBridge {
    fn get(&self, url: &str, max_bytes: usize) -> Result<HttpResponse, String> {
        let resp = self
            .0
            .get(url.to_string(), max_bytes as u64)
            .map_err(|err| err.to_string())?;
        Ok(HttpResponse {
            status: resp.status,
            content_type: resp.content_type,
            final_url: resp.final_url,
            body: resp.body,
        })
    }
}

pub(crate) struct TrashProviderBridge(pub Box<dyn PlatformTrashProvider>);

impl TrashProvider for TrashProviderBridge {
    fn trash_path(&self, path: &Path) -> Result<(), String> {
        self.0
            .trash_path(path.to_string_lossy().into_owned())
            .map_err(|err| err.to_string())
    }
}

// -----------------------------------------------------------------------------
// Revisions & Spaces
// -----------------------------------------------------------------------------

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Record)]
pub struct ControllerRevisionsDto {
    pub spaces: u64,
    pub workspace: u64,
    pub bookmarks: u64,
    pub settings: u64,
    pub tabs: u64,
}

impl From<ControllerRevisions> for ControllerRevisionsDto {
    fn from(value: ControllerRevisions) -> Self {
        Self {
            spaces: value.spaces,
            workspace: value.workspace,
            bookmarks: value.bookmarks,
            settings: value.settings,
            tabs: value.tabs,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum SpaceIconDto {
    None,
    Emoji { emoji: String },
    Image { path: String },
}

impl From<Option<SpaceIcon>> for SpaceIconDto {
    fn from(value: Option<SpaceIcon>) -> Self {
        match value {
            Some(SpaceIcon::Emoji(emoji)) => Self::Emoji { emoji },
            Some(SpaceIcon::Image(path)) => Self::Image { path },
            None => Self::None,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct SpaceDto {
    pub path: String,
    pub name: String,
    pub display_path: String,
    pub last_opened_ms: i64,
    pub pinned: bool,
    pub icon: SpaceIconDto,
}

impl SpaceDto {
    pub(crate) fn from_entry(entry: &SpaceEntry) -> Self {
        let icon = load_space_icon(&entry.path).into();
        Self {
            path: entry.path.to_string_lossy().into_owned(),
            name: folder_name(&entry.path),
            display_path: display_path(&entry.path, None),
            last_opened_ms: entry.last_opened_ms,
            pinned: entry.pinned,
            icon,
        }
    }
}

// -----------------------------------------------------------------------------
// Workspace & Files
// -----------------------------------------------------------------------------

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum EntryKindDto {
    Folder,
    Markdown,
    Canvas,
    Image,
    Video,
    File,
}

impl From<EntryKind> for EntryKindDto {
    fn from(value: EntryKind) -> Self {
        match value {
            EntryKind::Folder => Self::Folder,
            EntryKind::Markdown => Self::Markdown,
            EntryKind::Canvas => Self::Canvas,
            EntryKind::Image => Self::Image,
            EntryKind::Video => Self::Video,
            EntryKind::File => Self::File,
        }
    }
}

impl From<EntryKindDto> for EntryKind {
    fn from(value: EntryKindDto) -> Self {
        match value {
            EntryKindDto::Folder => Self::Folder,
            EntryKindDto::Markdown => Self::Markdown,
            EntryKindDto::Canvas => Self::Canvas,
            EntryKindDto::Image => Self::Image,
            EntryKindDto::Video => Self::Video,
            EntryKindDto::File => Self::File,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FileEntryDto {
    pub name: String,
    pub base_name: String,
    pub visible_extension: String,
    pub path: String,
    pub file_url: String,
    pub is_dir: bool,
    pub kind: EntryKindDto,
}

impl From<DirectoryEntry> for FileEntryDto {
    fn from(entry: DirectoryEntry) -> Self {
        let display = parse_file_display_name(&entry.name);
        let file_url = path_to_file_url(&entry.path).unwrap_or_default();
        Self {
            base_name: display.base_name.to_string(),
            visible_extension: display.visible_extension.to_string(),
            name: entry.name,
            path: entry.path.to_string_lossy().into_owned(),
            file_url,
            is_dir: entry.is_dir,
            kind: entry.kind.into(),
        }
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct MediaUsagesDto {
    pub documents: Vec<FileEntryDto>,
    pub incomplete: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Record)]
pub struct FolderStatsDto {
    pub file_count: u64,
    pub folder_count: u64,
}

impl From<FolderStats> for FolderStatsDto {
    fn from(value: FolderStats) -> Self {
        Self {
            file_count: value.file_count as u64,
            folder_count: value.folder_count as u64,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct MovedItemDto {
    pub old_path: String,
    pub new_path: String,
    pub name: String,
    pub is_dir: bool,
    pub kind: EntryKindDto,
}

impl From<MovedItem> for MovedItemDto {
    fn from(item: MovedItem) -> Self {
        Self {
            old_path: item.old_path.to_string_lossy().into_owned(),
            new_path: item.new_path.to_string_lossy().into_owned(),
            name: item.name,
            is_dir: item.is_dir,
            kind: item.kind.into(),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct MoveItemsOutcomeDto {
    pub moved: Vec<MovedItemDto>,
    pub error: Option<String>,
}

impl From<MoveItemsOutcome> for MoveItemsOutcomeDto {
    fn from(value: MoveItemsOutcome) -> Self {
        Self {
            moved: value.moved.into_iter().map(Into::into).collect(),
            error: value.error,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ReferenceRelocationDto {
    pub old_path: String,
    pub new_path: String,
    pub is_dir: bool,
}

impl From<ReferenceRelocationDto> for ReferenceRelocation {
    fn from(value: ReferenceRelocationDto) -> Self {
        Self {
            old_path: PathBuf::from(value.old_path),
            new_path: PathBuf::from(value.new_path),
            is_dir: value.is_dir,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Record)]
pub struct ClosedCanvasRewriteReportDto {
    pub scanned: u64,
    pub updated: u64,
    pub skipped_open: u64,
    pub skipped_unreadable: u64,
}

impl From<ClosedCanvasRewriteReport> for ClosedCanvasRewriteReportDto {
    fn from(value: ClosedCanvasRewriteReport) -> Self {
        Self {
            scanned: value.scanned as u64,
            updated: value.updated as u64,
            skipped_open: value.skipped_open as u64,
            skipped_unreadable: value.skipped_unreadable as u64,
        }
    }
}

// -----------------------------------------------------------------------------
// Bookmarks
// -----------------------------------------------------------------------------

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct BookmarkDto {
    pub path: String,
    pub absolute_path: String,
    pub name: String,
    pub base_name: String,
    pub visible_extension: String,
    pub relative_dir: String,
    pub kind: EntryKindDto,
    pub bookmarked_at: String,
    pub exists: bool,
}

impl From<BookmarkItem> for BookmarkDto {
    fn from(item: BookmarkItem) -> Self {
        Self {
            path: item.path,
            absolute_path: item.absolute_path.to_string_lossy().into_owned(),
            name: item.name,
            base_name: item.base_name,
            visible_extension: item.visible_extension,
            relative_dir: item.relative_dir,
            kind: item.kind.into(),
            bookmarked_at: item.bookmarked_at,
            exists: item.exists,
        }
    }
}

// -----------------------------------------------------------------------------
// Settings
// -----------------------------------------------------------------------------

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum WindowStyleDto {
    Solid,
    Blur,
    LiquidGlass,
}

impl From<WindowStyle> for WindowStyleDto {
    fn from(value: WindowStyle) -> Self {
        match value {
            WindowStyle::Solid => Self::Solid,
            WindowStyle::Blur => Self::Blur,
            WindowStyle::LiquidGlass => Self::LiquidGlass,
        }
    }
}

impl From<WindowStyleDto> for WindowStyle {
    fn from(value: WindowStyleDto) -> Self {
        match value {
            WindowStyleDto::Solid => Self::Solid,
            WindowStyleDto::Blur => Self::Blur,
            WindowStyleDto::LiquidGlass => Self::LiquidGlass,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum ThemeModeDto {
    System,
    Light,
    Dark,
}

impl From<ThemeMode> for ThemeModeDto {
    fn from(value: ThemeMode) -> Self {
        match value {
            ThemeMode::System => Self::System,
            ThemeMode::Light => Self::Light,
            ThemeMode::Dark => Self::Dark,
        }
    }
}

impl From<ThemeModeDto> for ThemeMode {
    fn from(value: ThemeModeDto) -> Self {
        match value {
            ThemeModeDto::System => Self::System,
            ThemeModeDto::Light => Self::Light,
            ThemeModeDto::Dark => Self::Dark,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum MediaAlignmentDto {
    Left,
    Center,
}

impl From<MediaAlignment> for MediaAlignmentDto {
    fn from(value: MediaAlignment) -> Self {
        match value {
            MediaAlignment::Left => Self::Left,
            MediaAlignment::Center => Self::Center,
        }
    }
}

impl From<MediaAlignmentDto> for MediaAlignment {
    fn from(value: MediaAlignmentDto) -> Self {
        match value {
            MediaAlignmentDto::Left => Self::Left,
            MediaAlignmentDto::Center => Self::Center,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum MediaFolderModeDto {
    SpaceSubfolder,
    SpaceRoot,
    CurrentFileFolder,
    CurrentFileSubfolder,
}

impl From<MediaFolderModeSetting> for MediaFolderModeDto {
    fn from(value: MediaFolderModeSetting) -> Self {
        match value {
            MediaFolderModeSetting::SpaceSubfolder => Self::SpaceSubfolder,
            MediaFolderModeSetting::SpaceRoot => Self::SpaceRoot,
            MediaFolderModeSetting::CurrentFileFolder => Self::CurrentFileFolder,
            MediaFolderModeSetting::CurrentFileSubfolder => Self::CurrentFileSubfolder,
        }
    }
}

impl From<MediaFolderModeDto> for MediaFolderModeSetting {
    fn from(value: MediaFolderModeDto) -> Self {
        match value {
            MediaFolderModeDto::SpaceSubfolder => Self::SpaceSubfolder,
            MediaFolderModeDto::SpaceRoot => Self::SpaceRoot,
            MediaFolderModeDto::CurrentFileFolder => Self::CurrentFileFolder,
            MediaFolderModeDto::CurrentFileSubfolder => Self::CurrentFileSubfolder,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Record)]
pub struct BackgroundShadesDto {
    pub app: i32,
    pub panels: i32,
}

impl From<BackgroundShades> for BackgroundShadesDto {
    fn from(value: BackgroundShades) -> Self {
        Self {
            app: value.app,
            panels: value.panels,
        }
    }
}

impl From<BackgroundShadesDto> for BackgroundShades {
    fn from(value: BackgroundShadesDto) -> Self {
        Self {
            app: value.app,
            panels: value.panels,
        }
    }
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct GeneralSettingsDto {
    pub auto_save: bool,
    pub media_folder_mode: MediaFolderModeDto,
    pub media_folder_path: String,
    pub full_width_toolbar: bool,
    pub floating_sidebars: bool,
    pub sidebar_blur: bool,
    pub sidebar_blur_radius: i32,
    pub sidebar_opacity: f64,
    pub sidebar_border_opacity: f64,
    pub space_switcher_in_sidebar: bool,
    pub canvas_name_labels: bool,
}

impl From<GeneralSettings> for GeneralSettingsDto {
    fn from(value: GeneralSettings) -> Self {
        Self {
            auto_save: value.auto_save,
            media_folder_mode: value.media_folder_mode.into(),
            media_folder_path: value.media_folder_path,
            full_width_toolbar: value.full_width_toolbar,
            floating_sidebars: value.floating_sidebars,
            sidebar_blur: value.sidebar_blur,
            sidebar_blur_radius: value.sidebar_blur_radius,
            sidebar_opacity: value.sidebar_opacity,
            sidebar_border_opacity: value.sidebar_border_opacity,
            space_switcher_in_sidebar: value.space_switcher_in_sidebar,
            canvas_name_labels: value.canvas_name_labels,
        }
    }
}

impl From<GeneralSettingsDto> for GeneralSettings {
    fn from(value: GeneralSettingsDto) -> Self {
        Self {
            auto_save: value.auto_save,
            media_folder_mode: value.media_folder_mode.into(),
            media_folder_path: value.media_folder_path,
            full_width_toolbar: value.full_width_toolbar,
            floating_sidebars: value.floating_sidebars,
            sidebar_blur: value.sidebar_blur,
            sidebar_blur_radius: value.sidebar_blur_radius,
            sidebar_opacity: value.sidebar_opacity,
            sidebar_border_opacity: value.sidebar_border_opacity,
            space_switcher_in_sidebar: value.space_switcher_in_sidebar,
            canvas_name_labels: value.canvas_name_labels,
            // Desktop only, so mobile settings leave it at its default.
            canvas_minimap: GeneralSettings::default().canvas_minimap,
        }
    }
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct AppearanceSettingsDto {
    pub window_style: WindowStyleDto,
    pub theme: ThemeModeDto,
    pub light_backgrounds: BackgroundShadesDto,
    pub dark_backgrounds: BackgroundShadesDto,
    pub panel_background_opacity: f64,
    pub primary_color: String,
    pub blur_background_opacity: Option<f64>,
    pub glass_tint: f64,
    pub hover_background_opacity: f64,
    pub selected_background_opacity: f64,
    pub click_background_opacity: f64,
    pub preferred_sidebar_width: i32,
    pub sidebar_shown: bool,
    pub canvas_hover_labels: bool,
    pub canvas_hover_scale: bool,
    pub canvas_object_guidelines: bool,
    pub canvas_grid_dots: bool,
    pub canvas_markdown_syntax: bool,
    pub canvas_corner_radius: i32,
}

impl From<AppearanceSettings> for AppearanceSettingsDto {
    fn from(value: AppearanceSettings) -> Self {
        Self {
            window_style: value.window_style.into(),
            theme: value.theme.into(),
            light_backgrounds: value.light_backgrounds.into(),
            dark_backgrounds: value.dark_backgrounds.into(),
            panel_background_opacity: value.panel_background_opacity,
            primary_color: value.primary_color,
            blur_background_opacity: value.blur_background_opacity,
            glass_tint: value.glass_tint,
            hover_background_opacity: value.hover_background_opacity,
            selected_background_opacity: value.selected_background_opacity,
            click_background_opacity: value.click_background_opacity,
            preferred_sidebar_width: value.preferred_sidebar_width,
            sidebar_shown: value.sidebar_shown,
            canvas_hover_labels: value.canvas_hover_labels,
            canvas_hover_scale: value.canvas_hover_scale,
            canvas_object_guidelines: value.canvas_object_guidelines,
            canvas_grid_dots: value.canvas_grid_dots,
            canvas_markdown_syntax: value.canvas_markdown_syntax,
            canvas_corner_radius: value.canvas_corner_radius,
        }
    }
}

impl From<AppearanceSettingsDto> for AppearanceSettings {
    fn from(value: AppearanceSettingsDto) -> Self {
        Self {
            window_style: value.window_style.into(),
            theme: value.theme.into(),
            light_backgrounds: value.light_backgrounds.into(),
            dark_backgrounds: value.dark_backgrounds.into(),
            panel_background_opacity: value.panel_background_opacity,
            primary_color: value.primary_color,
            blur_background_opacity: value.blur_background_opacity,
            glass_tint: value.glass_tint,
            hover_background_opacity: value.hover_background_opacity,
            selected_background_opacity: value.selected_background_opacity,
            click_background_opacity: value.click_background_opacity,
            preferred_sidebar_width: value.preferred_sidebar_width,
            sidebar_shown: value.sidebar_shown,
            canvas_hover_labels: value.canvas_hover_labels,
            canvas_hover_scale: value.canvas_hover_scale,
            canvas_object_guidelines: value.canvas_object_guidelines,
            canvas_grid_dots: value.canvas_grid_dots,
            canvas_markdown_syntax: value.canvas_markdown_syntax,
            canvas_corner_radius: value.canvas_corner_radius,
        }
    }
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct MarkdownEditorSettingsDto {
    pub text_scale: f64,
    pub default_source_mode: bool,
    pub media_alignment: MediaAlignmentDto,
    pub paginated_editor_width: f64,
    pub single_page_editor_width: f64,
    pub full_width_editor_width: f64,
}

impl From<MarkdownEditorSettings> for MarkdownEditorSettingsDto {
    fn from(value: MarkdownEditorSettings) -> Self {
        Self {
            text_scale: value.text_scale,
            default_source_mode: value.default_source_mode,
            media_alignment: value.media_alignment.into(),
            paginated_editor_width: value.paginated_editor_width,
            single_page_editor_width: value.single_page_editor_width,
            full_width_editor_width: value.full_width_editor_width,
        }
    }
}

impl From<MarkdownEditorSettingsDto> for MarkdownEditorSettings {
    fn from(value: MarkdownEditorSettingsDto) -> Self {
        Self {
            text_scale: value.text_scale,
            default_source_mode: value.default_source_mode,
            media_alignment: value.media_alignment.into(),
            paginated_editor_width: value.paginated_editor_width,
            single_page_editor_width: value.single_page_editor_width,
            full_width_editor_width: value.full_width_editor_width,
        }
    }
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct SettingsDto {
    pub version: u32,
    pub general: GeneralSettingsDto,
    pub appearance: AppearanceSettingsDto,
    pub markdown_editor: MarkdownEditorSettingsDto,
}

impl From<AppSettings> for SettingsDto {
    fn from(value: AppSettings) -> Self {
        Self {
            version: value.version,
            general: value.general.into(),
            appearance: value.appearance.into(),
            markdown_editor: value.markdown_editor.into(),
        }
    }
}

impl From<SettingsDto> for AppSettings {
    fn from(value: SettingsDto) -> Self {
        Self {
            version: value.version,
            general: value.general.into(),
            appearance: value.appearance.into(),
            markdown_editor: value.markdown_editor.into(),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct PrimaryColorPresetDto {
    pub name: String,
    pub hex: String,
}

impl From<&PrimaryColorPreset> for PrimaryColorPresetDto {
    fn from(value: &PrimaryColorPreset) -> Self {
        Self {
            name: value.name.to_string(),
            hex: value.hex.to_string(),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ValidatedMediaFolderDto {
    pub normalized: String,
    pub used_default: bool,
}

impl From<ValidatedMediaFolder> for ValidatedMediaFolderDto {
    fn from(value: ValidatedMediaFolder) -> Self {
        Self {
            normalized: value.normalized,
            used_default: value.used_default,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ChosenMediaFolderDto {
    pub is_space_root: bool,
    pub relative_path: String,
}

impl From<ChosenMediaFolder> for ChosenMediaFolderDto {
    fn from(value: ChosenMediaFolder) -> Self {
        Self {
            is_space_root: value.is_space_root,
            relative_path: value.relative_path,
        }
    }
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct SettingsConstantsDto {
    pub default_media_folder_path: String,
    pub default_primary_color_hex: String,
    pub grayscale_primary_color_hex: String,
    pub default_text_scale: f64,
    pub min_text_scale: f64,
    pub max_text_scale: f64,
    pub text_scale_step: f64,
    pub default_canvas_corner_radius: i32,
    pub min_canvas_corner_radius: i32,
    pub max_canvas_corner_radius: i32,
}

// -----------------------------------------------------------------------------
// Workspace Search & Quick Open
// -----------------------------------------------------------------------------

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, uniffi::Record)]
pub struct SearchOptionsDto {
    pub case_sensitive: bool,
    pub whole_word: bool,
    pub use_regex: bool,
}

impl From<SearchOptionsDto> for SearchOptions {
    fn from(value: SearchOptionsDto) -> Self {
        Self {
            case_sensitive: value.case_sensitive,
            whole_word: value.whole_word,
            use_regex: value.use_regex,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct OpenTabSearchInputDto {
    pub id: i32,
    pub kind: String,
    pub title: String,
    pub file_url: String,
    pub text: Option<String>,
}

impl From<OpenTabSearchInputDto> for OpenTabSearchInput {
    fn from(value: OpenTabSearchInputDto) -> Self {
        Self {
            id: value.id,
            kind: value.kind,
            title: value.title,
            file_url: value.file_url,
            text: value.text,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct GlobalSearchLineMatchDto {
    pub line_number: u64,
    pub utf16_start: u64,
    pub utf16_end: u64,
    pub snippet: String,
    pub highlight_start: u64,
    pub highlight_end: u64,
    pub card_id: String,
}

impl From<GlobalSearchLineMatch> for GlobalSearchLineMatchDto {
    fn from(value: GlobalSearchLineMatch) -> Self {
        Self {
            line_number: value.line_number as u64,
            utf16_start: value.utf16_start as u64,
            utf16_end: value.utf16_end as u64,
            snippet: value.snippet,
            highlight_start: value.highlight_start as u64,
            highlight_end: value.highlight_end as u64,
            card_id: value.card_id,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FileSearchGroupDto {
    pub key: String,
    pub url: String,
    pub path: Option<String>,
    pub tab_id: i32,
    pub name: String,
    pub base_name: String,
    pub visible_extension: String,
    pub relative_dir: String,
    pub kind: String,
    pub is_open_tab: bool,
    pub is_active_tab: bool,
    pub match_count: u64,
    pub truncated: bool,
    pub matches: Vec<GlobalSearchLineMatchDto>,
    pub base_matches: Vec<TextRangeDto>,
    pub extension_matches: Vec<TextRangeDto>,
}

impl From<FileSearchGroup> for FileSearchGroupDto {
    fn from(value: FileSearchGroup) -> Self {
        Self {
            key: value.key,
            url: value.url,
            path: value.path.map(|p| p.to_string_lossy().into_owned()),
            tab_id: value.tab_id,
            name: value.name,
            base_name: value.base_name,
            visible_extension: value.visible_extension,
            relative_dir: value.relative_dir,
            kind: value.kind,
            is_open_tab: value.is_open_tab,
            is_active_tab: value.is_active_tab,
            match_count: value.match_count as u64,
            truncated: value.truncated,
            matches: value.matches.into_iter().map(Into::into).collect(),
            base_matches: value
                .base_matches
                .into_iter()
                .map(|r| TextRangeDto {
                    start: r.start as u32,
                    end: r.end as u32,
                })
                .collect(),
            extension_matches: value
                .extension_matches
                .into_iter()
                .map(|r| TextRangeDto {
                    start: r.start as u32,
                    end: r.end as u32,
                })
                .collect(),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct PathSearchMatchDto {
    pub key: String,
    pub url: String,
    pub path: String,
    pub name: String,
    pub base_name: String,
    pub visible_extension: String,
    pub relative_dir: String,
    pub is_dir: bool,
    pub kind: EntryKindDto,
    pub base_matches: Vec<TextRangeDto>,
    pub extension_matches: Vec<TextRangeDto>,
}

impl From<PathSearchMatch> for PathSearchMatchDto {
    fn from(value: PathSearchMatch) -> Self {
        Self {
            key: value.key,
            url: value.url,
            path: value.path.to_string_lossy().into_owned(),
            name: value.name,
            base_name: value.base_name,
            visible_extension: value.visible_extension,
            relative_dir: value.relative_dir,
            is_dir: value.is_dir,
            kind: value.kind.into(),
            base_matches: value
                .base_matches
                .into_iter()
                .map(|r| TextRangeDto {
                    start: r.start as u32,
                    end: r.end as u32,
                })
                .collect(),
            extension_matches: value
                .extension_matches
                .into_iter()
                .map(|r| TextRangeDto {
                    start: r.start as u32,
                    end: r.end as u32,
                })
                .collect(),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct SpaceSearchResultDto {
    pub space_path: String,
    pub space_name: String,
    pub is_open_space: bool,
    pub icon: SpaceIconDto,
    pub item_matches: Vec<PathSearchMatchDto>,
    pub content_groups: Vec<FileSearchGroupDto>,
    pub total_item_matches: u64,
    pub total_content_matches: u64,
    pub total_content_files: u64,
    pub scanned_files: u64,
    pub truncated: bool,
}

impl From<SpaceSearchResult> for SpaceSearchResultDto {
    fn from(value: SpaceSearchResult) -> Self {
        let icon = load_space_icon(&value.space_path).into();
        Self {
            space_path: value.space_path.to_string_lossy().into_owned(),
            space_name: value.space_name,
            is_open_space: value.is_open_space,
            icon,
            item_matches: value.item_matches.into_iter().map(Into::into).collect(),
            content_groups: value.content_groups.into_iter().map(Into::into).collect(),
            total_item_matches: value.total_item_matches as u64,
            total_content_matches: value.total_content_matches as u64,
            total_content_files: value.total_content_files as u64,
            scanned_files: value.scanned_files as u64,
            truncated: value.truncated,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct MultiSpaceSearchResponseDto {
    pub error: Option<String>,
    pub open_space_path: Option<String>,
    pub open_space_name: Option<String>,
    pub total_item_matches: u64,
    pub total_content_matches: u64,
    pub total_content_files: u64,
    pub scanned_files: u64,
    pub truncated: bool,
    pub spaces: Vec<SpaceSearchResultDto>,
}

impl From<MultiSpaceSearchResponse> for MultiSpaceSearchResponseDto {
    fn from(value: MultiSpaceSearchResponse) -> Self {
        Self {
            error: value.error,
            open_space_path: value
                .open_space_path
                .map(|p| p.to_string_lossy().into_owned()),
            open_space_name: value.open_space_name,
            total_item_matches: value.total_item_matches as u64,
            total_content_matches: value.total_content_matches as u64,
            total_content_files: value.total_content_files as u64,
            scanned_files: value.scanned_files as u64,
            truncated: value.truncated,
            spaces: value.spaces.into_iter().map(Into::into).collect(),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct SearchResponseDto {
    pub error: Option<String>,
    pub total_matches: u64,
    pub total_files: u64,
    pub scanned_files: u64,
    pub truncated: bool,
    pub groups: Vec<FileSearchGroupDto>,
}

impl From<GlobalSearchResponse> for SearchResponseDto {
    fn from(value: GlobalSearchResponse) -> Self {
        Self {
            error: value.error,
            total_matches: value.total_matches as u64,
            total_files: value.total_files as u64,
            scanned_files: value.scanned_files as u64,
            truncated: value.truncated,
            groups: value.groups.into_iter().map(Into::into).collect(),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct QuickOpenTabInputDto {
    pub id: i32,
    pub kind: String,
    pub title: String,
    pub file_url: String,
}

impl From<QuickOpenTabInputDto> for QuickOpenTabInput {
    fn from(value: QuickOpenTabInputDto) -> Self {
        Self {
            id: value.id,
            kind: value.kind,
            title: value.title,
            file_url: value.file_url,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct QuickOpenRecentInputDto {
    pub url: String,
    pub name: String,
    pub kind: String,
}

impl From<QuickOpenRecentInputDto> for QuickOpenRecentInput {
    fn from(value: QuickOpenRecentInputDto) -> Self {
        Self {
            url: value.url,
            name: value.name,
            kind: value.kind,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Record)]
pub struct TextRangeDto {
    pub start: u32,
    pub end: u32,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct QuickOpenHitDto {
    pub key: String,
    pub url: String,
    pub path: Option<String>,
    pub tab_id: i32,
    pub name: String,
    pub base_name: String,
    pub visible_extension: String,
    pub relative_dir: String,
    pub kind: String,
    pub is_open_tab: bool,
    pub is_active_tab: bool,
    pub is_recent: bool,
    pub in_workspace: bool,
    pub modified_ms: u64,
    pub base_matches: Vec<TextRangeDto>,
    pub extension_matches: Vec<TextRangeDto>,
    pub dir_matches: Vec<TextRangeDto>,
}

impl From<QuickOpenHit> for QuickOpenHitDto {
    fn from(value: QuickOpenHit) -> Self {
        let entry = value.entry;
        Self {
            key: entry.key,
            url: entry.url,
            path: entry.path.map(|p| p.to_string_lossy().into_owned()),
            tab_id: entry.tab_id,
            name: entry.name,
            base_name: entry.base_name,
            visible_extension: entry.visible_extension,
            relative_dir: entry.relative_dir,
            kind: entry.kind,
            is_open_tab: entry.is_open_tab,
            is_active_tab: entry.is_active_tab,
            is_recent: entry.is_recent,
            in_workspace: entry.in_workspace,
            modified_ms: entry.modified_ms,
            base_matches: value
                .base_matches
                .into_iter()
                .map(|r| TextRangeDto {
                    start: r.start as u32,
                    end: r.end as u32,
                })
                .collect(),
            extension_matches: value
                .extension_matches
                .into_iter()
                .map(|r| TextRangeDto {
                    start: r.start as u32,
                    end: r.end as u32,
                })
                .collect(),
            dir_matches: value
                .dir_matches
                .into_iter()
                .map(|r| TextRangeDto {
                    start: r.start as u32,
                    end: r.end as u32,
                })
                .collect(),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct QuickOpenResponseDto {
    pub items: Vec<QuickOpenHitDto>,
    pub total_matches: u64,
}

impl From<QuickOpenResponse> for QuickOpenResponseDto {
    fn from(value: QuickOpenResponse) -> Self {
        Self {
            items: value.items.into_iter().map(Into::into).collect(),
            total_matches: value.total_matches as u64,
        }
    }
}

// -----------------------------------------------------------------------------
// Tabs
// -----------------------------------------------------------------------------

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum TabKindDto {
    Empty,
    Note,
    Image,
    Video,
    Canvas,
}

impl From<TabKind> for TabKindDto {
    fn from(value: TabKind) -> Self {
        match value {
            TabKind::Empty => Self::Empty,
            TabKind::Note => Self::Note,
            TabKind::Image => Self::Image,
            TabKind::Video => Self::Video,
            TabKind::Canvas => Self::Canvas,
        }
    }
}

/// Which tab `open_file_tab` opens a file in. A file already open in a tab
/// always selects that tab.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum TabPlacementDto {
    /// Replace the selected tab's file, like following a link in a browser tab.
    SelectedTab,
    /// Add a tab after the others.
    NewTab,
    /// Fill an empty tab if there is one, otherwise add a tab.
    Reuse,
}

impl From<TabPlacementDto> for notes_core::controller::TabPlacement {
    fn from(value: TabPlacementDto) -> Self {
        match value {
            TabPlacementDto::SelectedTab => Self::SelectedTab,
            TabPlacementDto::NewTab => Self::NewTab,
            TabPlacementDto::Reuse => Self::Reuse,
        }
    }
}

/// A file in a tab's own history.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct TabHistoryEntryDto {
    pub kind: TabKindDto,
    pub title: String,
    pub base_name: String,
    pub visible_extension: String,
    pub path: Option<String>,
    pub file_url: String,
}

impl From<&FileLocation> for TabHistoryEntryDto {
    fn from(location: &FileLocation) -> Self {
        let display = parse_file_display_name(&location.name);
        Self {
            kind: location.kind.into(),
            title: location.name.clone(),
            base_name: display.base_name.to_string(),
            visible_extension: display.visible_extension.to_string(),
            path: location
                .identity
                .local_path
                .as_ref()
                .or(location.identity.canonical_key.as_ref())
                .map(|path| path.to_string_lossy().into_owned()),
            file_url: location.identity.url.clone(),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct TabDto {
    pub id: i32,
    pub kind: TabKindDto,
    /// File name (with extension) for file tabs, "New tab" for empty tabs.
    pub title: String,
    pub base_name: String,
    pub visible_extension: String,
    pub path: Option<String>,
    pub file_url: Option<String>,
    pub modified: bool,
    /// Files this tab showed before the current one, oldest first.
    pub back: Vec<TabHistoryEntryDto>,
    /// Files left by going back, the next one first.
    pub forward: Vec<TabHistoryEntryDto>,
}

impl From<&TabRecord> for TabDto {
    fn from(tab: &TabRecord) -> Self {
        let (base_name, visible_extension, _) = tab.display_parts();
        let file = tab.file.as_ref();
        Self {
            id: tab.id,
            kind: tab.kind.into(),
            title: tab.title.clone(),
            base_name: base_name.to_string(),
            visible_extension: visible_extension.to_string(),
            path: file
                .and_then(|file| file.local_path.as_ref().or(file.canonical_key.as_ref()))
                .map(|path| path.to_string_lossy().into_owned()),
            file_url: file.map(|file| file.url.clone()),
            modified: tab.modified,
            back: tab.navigation.back.iter().map(Into::into).collect(),
            forward: tab.navigation.forward.iter().rev().map(Into::into).collect(),
        }
    }
}

/// The open tabs in order. `selected_tab_id` is 0 when Home (no tab) is selected.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct TabsStateDto {
    pub tabs: Vec<TabDto>,
    pub selected_tab_id: i32,
    pub is_home_selected: bool,
}

impl From<&WindowTabs> for TabsStateDto {
    fn from(tabs: &WindowTabs) -> Self {
        let selected = tabs.selected_tab().map_or(0, |tab| tab.id);
        Self {
            tabs: tabs.tabs.iter().map(Into::into).collect(),
            selected_tab_id: selected,
            is_home_selected: selected == 0,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct OpenFileTabResultDto {
    pub tab_id: i32,
    pub reused_existing: bool,
    pub replaced_empty: bool,
    pub created_new: bool,
    pub kind: TabKindDto,
}

impl From<OpenFileTabResult> for OpenFileTabResultDto {
    fn from(value: OpenFileTabResult) -> Self {
        Self {
            tab_id: value.tab_id,
            reused_existing: value.reused_existing,
            replaced_empty: value.replaced_empty,
            created_new: value.created_new,
            kind: value.kind.into(),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct CloseTabResultDto {
    pub closed: bool,
    pub selected_tab_id: i32,
    pub is_home_selected: bool,
}

impl From<CloseTabResult> for CloseTabResultDto {
    fn from(value: CloseTabResult) -> Self {
        Self {
            closed: value.closed,
            selected_tab_id: if value.is_home_selected {
                0
            } else {
                value.selected_tab_id
            },
            is_home_selected: value.is_home_selected,
        }
    }
}

// -----------------------------------------------------------------------------
// Link Previews & Attachments
// -----------------------------------------------------------------------------

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct CachedLinkPreviewDto {
    pub title: String,
    pub website: String,
    pub image_path: Option<String>,
    pub has_details: bool,
    pub no_image_recorded: bool,
}

impl From<CachedLinkPreview> for CachedLinkPreviewDto {
    fn from(value: CachedLinkPreview) -> Self {
        Self {
            title: value.title,
            website: value.website,
            image_path: value.image_path.map(|p| p.to_string_lossy().into_owned()),
            has_details: value.has_details,
            no_image_recorded: value.no_image_recorded,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct AttachmentOccurrenceDto {
    pub start: i32,
    pub end: i32,
    pub line: i32,
    pub raw_markdown: String,
    pub reference: String,
    pub card_id: String,
}

impl From<AttachmentOccurrenceEntry> for AttachmentOccurrenceDto {
    fn from(value: AttachmentOccurrenceEntry) -> Self {
        Self {
            start: value.start,
            end: value.end,
            line: value.line,
            raw_markdown: value.raw_markdown,
            reference: value.reference,
            card_id: value.card_id,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct GroupedAttachmentDto {
    pub id: String,
    pub file_name: String,
    pub display_path: String,
    pub reference: String,
    pub markdown_syntax: String,
    pub file_url: String,
    pub local_path: String,
    pub freshness_key: String,
    pub format: String,
    pub size_bytes: i64,
    pub size_text: String,
    pub kind: String,
    pub category: String,
    pub is_image: bool,
    pub is_video: bool,
    pub is_remote: bool,
    pub is_missing: bool,
    pub can_preview: bool,
    pub host: String,
    pub alt: String,
    pub occurrences: Vec<AttachmentOccurrenceDto>,
}

impl From<GroupedAttachment> for GroupedAttachmentDto {
    fn from(value: GroupedAttachment) -> Self {
        Self {
            id: value.id,
            file_name: value.file_name,
            display_path: value.display_path,
            reference: value.reference,
            markdown_syntax: value.markdown_syntax,
            file_url: value.file_url,
            local_path: value.local_path,
            freshness_key: value.freshness_key,
            format: value.format,
            size_bytes: value.size_bytes,
            size_text: value.size_text,
            kind: value.kind,
            category: value.category,
            is_image: value.is_image,
            is_video: value.is_video,
            is_remote: value.is_remote,
            is_missing: value.is_missing,
            can_preview: value.can_preview,
            host: value.host,
            alt: value.alt,
            occurrences: value.occurrences.into_iter().map(Into::into).collect(),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ImportedMediaDto {
    pub path: String,
    pub file_name: String,
    pub markdown_embed: String,
    pub is_video: bool,
    pub copied: bool,
}

/// A pasted image or video link the app can download (see `pasted_media_links`).
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct PastedMediaLinkDto {
    /// The pasted URL; resolve it with `resolve_media_download_url` before downloading.
    pub url: String,
    /// File-like name for progress text, e.g. `x-1876543210987654321.mp4`.
    pub label: String,
    /// Where it came from, for the download prompt, e.g. `x.com/user`.
    pub source: String,
    /// `Referer` to retry with when the server refuses a plain request (HTTP 401/403).
    pub referer: String,
    pub is_video: bool,
    /// Largest download accepted for this link.
    pub max_bytes: u64,
}

impl From<SavedMediaResult> for ImportedMediaDto {
    fn from(value: SavedMediaResult) -> Self {
        Self {
            path: value.path.to_string_lossy().into_owned(),
            file_name: value.file_name,
            markdown_embed: value.markdown_embed,
            is_video: value.is_video,
            copied: value.copied,
        }
    }
}
