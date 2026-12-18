//! Canonical application settings (General, Appearance, Markdown Editor),
//! clamping/validation rules, and JSON persistence parameterized by [`StoragePaths`].

use std::{
    fs,
    path::{Path, PathBuf},
};

use serde::{Deserialize, Serialize};

use crate::{
    storage::{write_file_atomically_creating_parents, StoragePaths},
    web_media::{parse_media_subfolder, MediaFolderMode, DEFAULT_MEDIA_FOLDER_NAME},
};

pub const SETTINGS_VERSION: u32 = 1;

// General defaults & bounds
pub const DEFAULT_SIDEBAR_BLUR_RADIUS: i32 = 48;
pub const MIN_SIDEBAR_BLUR_RADIUS: i32 = 4;
pub const MAX_SIDEBAR_BLUR_RADIUS: i32 = 64;
pub const DEFAULT_SIDEBAR_OPACITY: f64 = 0.72;
pub const DEFAULT_SIDEBAR_BORDER_OPACITY: f64 = 0.14;

// Appearance defaults & bounds
pub const DEFAULT_PANEL_BACKGROUND_OPACITY: f64 = 0.65;
pub const DEFAULT_GLASS_TINT: f64 = 0.5;
pub const DEFAULT_HOVER_BACKGROUND_OPACITY: f64 = 0.07;
pub const DEFAULT_SELECTED_BACKGROUND_OPACITY: f64 = 0.12;
pub const DEFAULT_CLICK_BACKGROUND_OPACITY: f64 = 0.04;
pub const DEFAULT_CANVAS_CORNER_RADIUS: i32 = 5;
pub const MIN_CANVAS_CORNER_RADIUS: i32 = 0;
pub const MAX_CANVAS_CORNER_RADIUS: i32 = 50;
pub const DEFAULT_PRIMARY_COLOR_HEX: &str = "#4275d6";
pub const GRAYSCALE_PRIMARY_COLOR_HEX: &str = "#777777";
pub const SHADE_THEME_DEFAULT: i32 = -1;
pub const SHADE_MATCH_APP: i32 = -2;

// Markdown editor defaults & bounds
pub const DEFAULT_TEXT_SCALE: f64 = 1.0;
pub const MIN_TEXT_SCALE: f64 = 0.75;
pub const MAX_TEXT_SCALE: f64 = 2.0;
pub const TEXT_SCALE_STEP: f64 = 0.05;
pub const MIN_EDITOR_WIDTH: f64 = 480.0;
pub const MAX_EDITOR_WIDTH: f64 = 1600.0;
pub const DEFAULT_PAGE_EDITOR_WIDTH: f64 = 850.0;
pub const DEFAULT_FULL_WIDTH_EDITOR_WIDTH: f64 = MAX_EDITOR_WIDTH;
pub const EDITOR_WIDTH_STEP: f64 = 10.0;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct PrimaryColorPreset {
    pub name: &'static str,
    pub hex: &'static str,
    pub rgb: (u8, u8, u8),
}

pub const PRIMARY_COLOR_PRESETS: &[PrimaryColorPreset] = &[
    PrimaryColorPreset { name: "Blue", hex: "#4275d6", rgb: (0x42, 0x75, 0xd6) },
    PrimaryColorPreset { name: "Cyan", hex: "#18a5bf", rgb: (0x18, 0xa5, 0xbf) },
    PrimaryColorPreset { name: "Green", hex: "#299760", rgb: (0x29, 0x97, 0x60) },
    PrimaryColorPreset { name: "Pink", hex: "#d54d92", rgb: (0xd5, 0x4d, 0x92) },
    PrimaryColorPreset { name: "Purple", hex: "#5139b5", rgb: (0x51, 0x39, 0xb5) },
    PrimaryColorPreset { name: "Orange", hex: "#e27832", rgb: (0xe2, 0x78, 0x32) },
    PrimaryColorPreset { name: "Red", hex: "#d54a54", rgb: (0xd5, 0x4a, 0x54) },
    PrimaryColorPreset { name: "Yellow", hex: "#e6b52e", rgb: (0xe6, 0xb5, 0x2e) },
    PrimaryColorPreset { name: "Grayscale", hex: "#777777", rgb: (0x77, 0x77, 0x77) },
];

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(rename_all = "camelCase")]
pub enum WindowStyle {
    #[default]
    Solid,
    Blur,
    LiquidGlass,
}

impl WindowStyle {
    pub fn from_index(index: i32) -> Self {
        match index {
            1 => Self::Blur,
            2 => Self::LiquidGlass,
            _ => Self::Solid,
        }
    }

    pub fn to_index(self) -> i32 {
        match self {
            Self::Solid => 0,
            Self::Blur => 1,
            Self::LiquidGlass => 2,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(rename_all = "camelCase")]
pub enum ThemeMode {
    #[default]
    System,
    Light,
    Dark,
}

impl ThemeMode {
    pub fn from_index(index: i32) -> Self {
        match index {
            1 => Self::Light,
            2 => Self::Dark,
            _ => Self::System,
        }
    }

    pub fn to_index(self) -> i32 {
        match self {
            Self::System => 0,
            Self::Light => 1,
            Self::Dark => 2,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(rename_all = "camelCase")]
pub enum MediaAlignment {
    #[default]
    Left,
    Center,
}

impl MediaAlignment {
    pub fn from_index(index: i32) -> Self {
        match index {
            1 => Self::Center,
            _ => Self::Left,
        }
    }

    pub fn to_index(self) -> i32 {
        match self {
            Self::Left => 0,
            Self::Center => 1,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(rename_all = "camelCase")]
pub enum MediaFolderModeSetting {
    #[default]
    SpaceSubfolder,
    SpaceRoot,
    CurrentFileFolder,
    CurrentFileSubfolder,
}

impl MediaFolderModeSetting {
    pub fn from_index(index: i32) -> Self {
        match index {
            1 => Self::SpaceRoot,
            2 => Self::CurrentFileFolder,
            3 => Self::CurrentFileSubfolder,
            _ => Self::SpaceSubfolder,
        }
    }

    pub fn to_index(self) -> i32 {
        match self {
            Self::SpaceSubfolder => 0,
            Self::SpaceRoot => 1,
            Self::CurrentFileFolder => 2,
            Self::CurrentFileSubfolder => 3,
        }
    }
}

impl From<MediaFolderModeSetting> for MediaFolderMode {
    fn from(value: MediaFolderModeSetting) -> Self {
        match value {
            MediaFolderModeSetting::SpaceSubfolder => Self::SpaceSubfolder,
            MediaFolderModeSetting::SpaceRoot => Self::SpaceRoot,
            MediaFolderModeSetting::CurrentFileFolder => Self::CurrentFileFolder,
            MediaFolderModeSetting::CurrentFileSubfolder => Self::CurrentFileSubfolder,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(default, rename_all = "camelCase")]
pub struct GeneralSettings {
    pub auto_save: bool,
    pub media_folder_mode: MediaFolderModeSetting,
    pub media_folder_path: String,
    pub full_width_toolbar: bool,
    pub floating_sidebars: bool,
    pub sidebar_blur: bool,
    pub sidebar_blur_radius: i32,
    pub sidebar_opacity: f64,
    pub sidebar_border_opacity: f64,
    pub space_switcher_in_sidebar: bool,
    pub canvas_name_labels: bool,
    pub canvas_minimap: bool,
}

impl Default for GeneralSettings {
    fn default() -> Self {
        Self {
            auto_save: true,
            media_folder_mode: MediaFolderModeSetting::SpaceSubfolder,
            media_folder_path: DEFAULT_MEDIA_FOLDER_NAME.to_string(),
            full_width_toolbar: false,
            floating_sidebars: false,
            sidebar_blur: true,
            sidebar_blur_radius: DEFAULT_SIDEBAR_BLUR_RADIUS,
            sidebar_opacity: DEFAULT_SIDEBAR_OPACITY,
            sidebar_border_opacity: DEFAULT_SIDEBAR_BORDER_OPACITY,
            space_switcher_in_sidebar: false,
            canvas_name_labels: false,
            canvas_minimap: true,
        }
    }
}

impl GeneralSettings {
    pub fn normalized(mut self) -> Self {
        self.media_folder_path = validate_media_folder_path(&self.media_folder_path)
            .map(|res| res.normalized)
            .unwrap_or_else(|_| DEFAULT_MEDIA_FOLDER_NAME.to_string());
        self.sidebar_blur_radius = self
            .sidebar_blur_radius
            .clamp(MIN_SIDEBAR_BLUR_RADIUS, MAX_SIDEBAR_BLUR_RADIUS);
        self.sidebar_opacity = clamp_unit(self.sidebar_opacity, DEFAULT_SIDEBAR_OPACITY);
        self.sidebar_border_opacity =
            clamp_unit(self.sidebar_border_opacity, DEFAULT_SIDEBAR_BORDER_OPACITY);
        self
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default, rename_all = "camelCase")]
pub struct BackgroundShades {
    pub app: i32,
    pub panels: i32,
}

impl Default for BackgroundShades {
    fn default() -> Self {
        Self {
            app: SHADE_THEME_DEFAULT,
            panels: SHADE_THEME_DEFAULT,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(default, rename_all = "camelCase")]
pub struct AppearanceSettings {
    pub window_style: WindowStyle,
    pub theme: ThemeMode,
    pub light_backgrounds: BackgroundShades,
    pub dark_backgrounds: BackgroundShades,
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

impl Default for AppearanceSettings {
    fn default() -> Self {
        Self {
            window_style: WindowStyle::Solid,
            theme: ThemeMode::System,
            light_backgrounds: BackgroundShades::default(),
            dark_backgrounds: BackgroundShades::default(),
            panel_background_opacity: DEFAULT_PANEL_BACKGROUND_OPACITY,
            primary_color: DEFAULT_PRIMARY_COLOR_HEX.to_string(),
            blur_background_opacity: None,
            glass_tint: DEFAULT_GLASS_TINT,
            hover_background_opacity: DEFAULT_HOVER_BACKGROUND_OPACITY,
            selected_background_opacity: DEFAULT_SELECTED_BACKGROUND_OPACITY,
            click_background_opacity: DEFAULT_CLICK_BACKGROUND_OPACITY,
            preferred_sidebar_width: 0,
            sidebar_shown: true,
            canvas_hover_labels: true,
            canvas_hover_scale: true,
            canvas_object_guidelines: true,
            canvas_grid_dots: true,
            canvas_markdown_syntax: true,
            canvas_corner_radius: DEFAULT_CANVAS_CORNER_RADIUS,
        }
    }
}

impl AppearanceSettings {
    pub fn normalized(mut self) -> Self {
        self.light_backgrounds.app = normalize_shade(self.light_backgrounds.app, false, false);
        self.light_backgrounds.panels =
            normalize_shade(self.light_backgrounds.panels, false, true);
        self.dark_backgrounds.app = normalize_shade(self.dark_backgrounds.app, true, false);
        self.dark_backgrounds.panels = normalize_shade(self.dark_backgrounds.panels, true, true);
        self.panel_background_opacity = clamp_unit(
            self.panel_background_opacity,
            DEFAULT_PANEL_BACKGROUND_OPACITY,
        );
        self.primary_color = closest_primary_color_hex(&self.primary_color).to_string();
        self.blur_background_opacity = self
            .blur_background_opacity
            .filter(|v| v.is_finite())
            .map(|v| v.clamp(0.0, 1.0));
        self.glass_tint = clamp_unit(self.glass_tint, DEFAULT_GLASS_TINT);
        self.hover_background_opacity = clamp_unit(
            self.hover_background_opacity,
            DEFAULT_HOVER_BACKGROUND_OPACITY,
        );
        self.selected_background_opacity = clamp_unit(
            self.selected_background_opacity,
            DEFAULT_SELECTED_BACKGROUND_OPACITY,
        );
        self.click_background_opacity = clamp_unit(
            self.click_background_opacity,
            DEFAULT_CLICK_BACKGROUND_OPACITY,
        );
        self.preferred_sidebar_width = self.preferred_sidebar_width.max(0);
        self.canvas_corner_radius = self
            .canvas_corner_radius
            .clamp(MIN_CANVAS_CORNER_RADIUS, MAX_CANVAS_CORNER_RADIUS);
        self
    }

    pub fn uses_grayscale(&self) -> bool {
        self.primary_color
            .eq_ignore_ascii_case(GRAYSCALE_PRIMARY_COLOR_HEX)
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(default, rename_all = "camelCase")]
pub struct MarkdownEditorSettings {
    pub text_scale: f64,
    pub default_source_mode: bool,
    pub media_alignment: MediaAlignment,
    pub paginated_editor_width: f64,
    pub single_page_editor_width: f64,
    pub full_width_editor_width: f64,
}

impl Default for MarkdownEditorSettings {
    fn default() -> Self {
        Self {
            text_scale: DEFAULT_TEXT_SCALE,
            default_source_mode: false,
            media_alignment: MediaAlignment::Left,
            paginated_editor_width: DEFAULT_PAGE_EDITOR_WIDTH,
            single_page_editor_width: DEFAULT_PAGE_EDITOR_WIDTH,
            full_width_editor_width: DEFAULT_FULL_WIDTH_EDITOR_WIDTH,
        }
    }
}

impl MarkdownEditorSettings {
    pub fn normalized(mut self) -> Self {
        self.text_scale = bound_text_scale(self.text_scale);
        self.paginated_editor_width =
            bound_editor_width(self.paginated_editor_width, DEFAULT_PAGE_EDITOR_WIDTH);
        self.single_page_editor_width =
            bound_editor_width(self.single_page_editor_width, DEFAULT_PAGE_EDITOR_WIDTH);
        self.full_width_editor_width = bound_editor_width(
            self.full_width_editor_width,
            DEFAULT_FULL_WIDTH_EDITOR_WIDTH,
        );
        self
    }
}

/// Complete persisted application settings document (`settings.json`).
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(default, rename_all = "camelCase")]
pub struct AppSettings {
    pub version: u32,
    pub general: GeneralSettings,
    pub appearance: AppearanceSettings,
    pub markdown_editor: MarkdownEditorSettings,
}

impl Default for AppSettings {
    fn default() -> Self {
        Self {
            version: SETTINGS_VERSION,
            general: GeneralSettings::default(),
            appearance: AppearanceSettings::default(),
            markdown_editor: MarkdownEditorSettings::default(),
        }
    }
}

impl AppSettings {
    pub fn normalized(mut self) -> Self {
        self.version = SETTINGS_VERSION;
        self.general = self.general.normalized();
        self.appearance = self.appearance.normalized();
        self.markdown_editor = self.markdown_editor.normalized();
        self
    }
}

/// Stateful JSON-backed settings store parameterized by [`StoragePaths`].
#[derive(Debug, Clone)]
pub struct SettingsStore {
    path: PathBuf,
    settings: AppSettings,
    revision: u64,
}

impl SettingsStore {
    pub fn from_storage(paths: &StoragePaths) -> Self {
        Self::at_path(paths.settings_path.clone())
    }

    pub fn at_path(path: PathBuf) -> Self {
        let settings = load_settings_from_path(&path).unwrap_or_default();
        Self {
            path,
            settings,
            revision: 0,
        }
    }

    pub fn settings(&self) -> &AppSettings {
        &self.settings
    }

    pub fn revision(&self) -> u64 {
        self.revision
    }

    pub fn reload(&mut self) {
        let next = load_settings_from_path(&self.path).unwrap_or_default();
        if self.settings != next {
            self.settings = next;
            self.revision = self.revision.wrapping_add(1);
        }
    }

    pub fn update(&mut self, next: AppSettings) -> Result<(), String> {
        let normalized = next.normalized();
        if self.settings == normalized {
            return Ok(());
        }
        save_settings_to_path(&self.path, &normalized)?;
        self.settings = normalized;
        self.revision = self.revision.wrapping_add(1);
        Ok(())
    }

    pub fn mutate(&mut self, f: impl FnOnce(&mut AppSettings)) -> Result<(), String> {
        let mut next = self.settings.clone();
        f(&mut next);
        self.update(next)
    }
}

pub fn load_settings_from_path(path: &Path) -> Option<AppSettings> {
    let raw = fs::read_to_string(path).ok()?;
    let parsed: AppSettings = serde_json::from_str(&raw).ok()?;
    Some(parsed.normalized())
}

pub fn save_settings_to_path(path: &Path, settings: &AppSettings) -> Result<(), String> {
    let normalized = settings.clone().normalized();
    let mut bytes = serde_json::to_vec_pretty(&normalized).map_err(|err| err.to_string())?;
    bytes.push(b'\n');
    write_file_atomically_creating_parents(path, &bytes)
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ValidatedMediaFolder {
    pub normalized: String,
    pub used_default: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ChosenMediaFolder {
    pub is_space_root: bool,
    pub relative_path: String,
}

/// Validates and normalizes a relative media subfolder path.
pub fn validate_media_folder_path(raw: &str) -> Result<ValidatedMediaFolder, String> {
    let trimmed = raw.trim();
    let segments = parse_media_subfolder(trimmed)?;
    let used_default = trimmed
        .replace('\\', "/")
        .split('/')
        .map(str::trim)
        .all(|p| p.is_empty() || p == ".");
    Ok(ValidatedMediaFolder {
        normalized: segments.join("/"),
        used_default,
    })
}

/// Resolves a user-chosen existing folder inside `workspace_dir` to a normalized
/// Space-relative media subfolder path (or indicates the Space root was chosen).
pub fn resolve_chosen_media_folder(
    workspace_dir: &Path,
    chosen_dir: &Path,
) -> Result<ChosenMediaFolder, String> {
    if !workspace_dir.is_dir() || !chosen_dir.is_dir() {
        return Err("Choose an existing folder inside the current Space.".into());
    }
    let canonical_workspace = fs::canonicalize(workspace_dir)
        .map_err(|_| "Could not resolve the chosen folder.".to_string())?;
    let canonical_chosen = fs::canonicalize(chosen_dir)
        .map_err(|_| "Could not resolve the chosen folder.".to_string())?;
    let Ok(rel) = canonical_chosen.strip_prefix(&canonical_workspace) else {
        return Err("Choose a folder inside the current Space.".into());
    };
    if rel.as_os_str().is_empty() {
        return Ok(ChosenMediaFolder {
            is_space_root: true,
            relative_path: String::new(),
        });
    }
    let rel_str = rel
        .to_str()
        .ok_or_else(|| "Could not resolve the chosen folder.".to_string())?
        .replace(std::path::MAIN_SEPARATOR, "/");
    let validated = validate_media_folder_path(&rel_str)?;
    Ok(ChosenMediaFolder {
        is_space_root: false,
        relative_path: validated.normalized,
    })
}

pub fn min_background_shade(dark: bool) -> i32 {
    if dark { 0 } else { 224 }
}

pub fn max_background_shade(dark: bool) -> i32 {
    if dark { 64 } else { 255 }
}

pub fn is_valid_background_shade(shade: i32, dark: bool, allow_match: bool) -> bool {
    shade == SHADE_THEME_DEFAULT
        || (allow_match && shade == SHADE_MATCH_APP)
        || (shade >= min_background_shade(dark) && shade <= max_background_shade(dark))
}

pub fn is_grayscale_primary_color(raw: &str) -> bool {
    closest_primary_color_hex(raw).eq_ignore_ascii_case(GRAYSCALE_PRIMARY_COLOR_HEX)
}

pub fn bound_text_scale(scale: f64) -> f64 {
    if scale.is_finite() {
        scale.clamp(MIN_TEXT_SCALE, MAX_TEXT_SCALE)
    } else {
        DEFAULT_TEXT_SCALE
    }
}

pub fn bound_editor_width(width: f64, fallback: f64) -> f64 {
    if !width.is_finite() {
        return fallback;
    }
    let snapped = (width / EDITOR_WIDTH_STEP).round() * EDITOR_WIDTH_STEP;
    snapped.clamp(MIN_EDITOR_WIDTH, MAX_EDITOR_WIDTH)
}

pub fn closest_primary_color_hex(raw: &str) -> &'static str {
    let Some((r, g, b)) = parse_hex_rgb(raw) else {
        return DEFAULT_PRIMARY_COLOR_HEX;
    };
    if r == g && g == b {
        return GRAYSCALE_PRIMARY_COLOR_HEX;
    }
    PRIMARY_COLOR_PRESETS
        .iter()
        .min_by_key(|preset| {
            let dr = i32::from(r) - i32::from(preset.rgb.0);
            let dg = i32::from(g) - i32::from(preset.rgb.1);
            let db = i32::from(b) - i32::from(preset.rgb.2);
            dr * dr + dg * dg + db * db
        })
        .map_or(DEFAULT_PRIMARY_COLOR_HEX, |preset| preset.hex)
}

fn parse_hex_rgb(raw: &str) -> Option<(u8, u8, u8)> {
    let hex = raw.trim().strip_prefix('#')?;
    let hex = if hex.len() == 8 { &hex[2..] } else { hex };
    if hex.len() != 6 {
        return None;
    }
    let r = u8::from_str_radix(&hex[0..2], 16).ok()?;
    let g = u8::from_str_radix(&hex[2..4], 16).ok()?;
    let b = u8::from_str_radix(&hex[4..6], 16).ok()?;
    Some((r, g, b))
}

fn clamp_unit(value: f64, fallback: f64) -> f64 {
    if value.is_finite() {
        value.clamp(0.0, 1.0)
    } else {
        fallback
    }
}

fn normalize_shade(shade: i32, dark: bool, allow_match: bool) -> i32 {
    if is_valid_background_shade(shade, dark, allow_match) {
        shade
    } else {
        SHADE_THEME_DEFAULT
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn settings_store_round_trips_and_clamps_out_of_range_values() {
        let dir = std::env::temp_dir().join(format!(
            "notes_core_settings_{}",
            uuid::Uuid::new_v4().simple()
        ));
        fs::create_dir_all(&dir).unwrap();
        let paths = StoragePaths::in_dir(&dir);

        let mut store = SettingsStore::from_storage(&paths);
        assert_eq!(store.revision(), 0);
        assert!(store.settings().general.auto_save);

        store
            .mutate(|s| {
                s.general.auto_save = false;
                s.general.sidebar_blur_radius = 999;
                s.general.media_folder_path = "/Assets/Media/".into();
                s.appearance.theme = ThemeMode::Dark;
                s.appearance.primary_color = "#808080".into();
                s.appearance.canvas_corner_radius = 120;
                s.markdown_editor.text_scale = 5.0;
                s.markdown_editor.paginated_editor_width = 714.0;
            })
            .unwrap();

        assert_eq!(store.revision(), 1);
        let reloaded = SettingsStore::from_storage(&paths);
        let s = reloaded.settings();
        assert!(!s.general.auto_save);
        assert_eq!(s.general.sidebar_blur_radius, MAX_SIDEBAR_BLUR_RADIUS);
        assert_eq!(s.general.media_folder_path, "Assets/Media");
        assert_eq!(s.appearance.theme, ThemeMode::Dark);
        assert_eq!(s.appearance.primary_color, GRAYSCALE_PRIMARY_COLOR_HEX);
        assert!(s.appearance.uses_grayscale());
        assert_eq!(s.appearance.canvas_corner_radius, MAX_CANVAS_CORNER_RADIUS);
        assert_eq!(s.markdown_editor.text_scale, MAX_TEXT_SCALE);
        assert_eq!(s.markdown_editor.paginated_editor_width, 710.0);

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn closest_primary_color_snaps_to_presets() {
        assert_eq!(closest_primary_color_hex("#4275d6"), "#4275d6");
        assert_eq!(closest_primary_color_hex("#4070d0"), "#4275d6");
        assert_eq!(closest_primary_color_hex("#222222"), "#777777");
        assert_eq!(closest_primary_color_hex("invalid"), "#4275d6");
        assert!(is_grayscale_primary_color("#777777"));
        assert!(!is_grayscale_primary_color("#4275d6"));
    }

    #[test]
    fn resolves_chosen_media_folder_and_validates_shades() {
        let root = std::env::temp_dir().join(format!(
            "notes_core_media_choice_{}",
            uuid::Uuid::new_v4().simple()
        ));
        let space = root.join("space");
        let assets = space.join("Assets").join("Images");
        let reserved = space.join(".happynotes");
        let outside = root.join("outside");
        fs::create_dir_all(&assets).unwrap();
        fs::create_dir_all(&reserved).unwrap();
        fs::create_dir_all(&outside).unwrap();

        let root_choice = resolve_chosen_media_folder(&space, &space).unwrap();
        assert!(root_choice.is_space_root);
        assert!(root_choice.relative_path.is_empty());

        let sub_choice = resolve_chosen_media_folder(&space, &assets).unwrap();
        assert!(!sub_choice.is_space_root);
        assert_eq!(sub_choice.relative_path, "Assets/Images");

        assert!(resolve_chosen_media_folder(&space, &reserved).is_err());
        assert!(resolve_chosen_media_folder(&space, &outside).is_err());

        assert!(is_valid_background_shade(SHADE_THEME_DEFAULT, true, false));
        assert!(!is_valid_background_shade(SHADE_MATCH_APP, true, false));
        assert!(is_valid_background_shade(SHADE_MATCH_APP, true, true));
        assert!(is_valid_background_shade(32, true, false));
        assert!(!is_valid_background_shade(240, true, false));
        assert!(is_valid_background_shade(240, false, false));

        let _ = fs::remove_dir_all(&root);
    }
}
