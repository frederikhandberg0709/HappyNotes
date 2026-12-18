use std::{
    path::Path,
    sync::{Mutex, OnceLock},
};

use notes_core::{
    settings::{
        self, AppearanceSettings, BackgroundShades, GeneralSettings, MarkdownEditorSettings,
        MediaAlignment, MediaFolderModeSetting, SettingsStore, ThemeMode, WindowStyle,
        DEFAULT_CANVAS_CORNER_RADIUS, DEFAULT_CLICK_BACKGROUND_OPACITY,
        DEFAULT_FULL_WIDTH_EDITOR_WIDTH, DEFAULT_GLASS_TINT, DEFAULT_HOVER_BACKGROUND_OPACITY,
        DEFAULT_PAGE_EDITOR_WIDTH, DEFAULT_PANEL_BACKGROUND_OPACITY,
        DEFAULT_SELECTED_BACKGROUND_OPACITY, DEFAULT_SIDEBAR_BLUR_RADIUS,
        DEFAULT_SIDEBAR_BORDER_OPACITY, DEFAULT_SIDEBAR_OPACITY, DEFAULT_TEXT_SCALE,
        EDITOR_WIDTH_STEP, MAX_CANVAS_CORNER_RADIUS, MAX_EDITOR_WIDTH, MAX_SIDEBAR_BLUR_RADIUS,
        MAX_TEXT_SCALE, MIN_CANVAS_CORNER_RADIUS, MIN_EDITOR_WIDTH, MIN_SIDEBAR_BLUR_RADIUS,
        MIN_TEXT_SCALE, PRIMARY_COLOR_PRESETS, TEXT_SCALE_STEP,
    },
    web_media::DEFAULT_MEDIA_FOLDER_NAME,
};

use crate::session::default_storage_paths;

#[cxx::bridge(namespace = "notes_settings")]
mod ffi {
    struct SettingsConstants {
        default_media_folder_path: String,
        default_sidebar_blur_radius: i32,
        min_sidebar_blur_radius: i32,
        max_sidebar_blur_radius: i32,
        default_sidebar_opacity: f64,
        default_sidebar_border_opacity: f64,
        default_panel_background_opacity: f64,
        default_glass_tint: f64,
        default_hover_background_opacity: f64,
        default_selected_background_opacity: f64,
        default_click_background_opacity: f64,
        default_canvas_corner_radius: i32,
        min_canvas_corner_radius: i32,
        max_canvas_corner_radius: i32,
        default_text_scale: f64,
        min_text_scale: f64,
        max_text_scale: f64,
        text_scale_step: f64,
        min_editor_width: f64,
        max_editor_width: f64,
        default_page_editor_width: f64,
        default_full_width_editor_width: f64,
        editor_width_step: f64,
    }

    struct GeneralSettingsSnapshot {
        auto_save: bool,
        media_folder_mode: i32,
        media_folder_path: String,
        full_width_toolbar: bool,
        floating_sidebars: bool,
        sidebar_blur: bool,
        sidebar_blur_radius: i32,
        sidebar_opacity: f64,
        sidebar_border_opacity: f64,
        space_switcher_in_sidebar: bool,
        canvas_name_labels: bool,
        canvas_minimap: bool,
    }

    struct AppearanceSettingsSnapshot {
        window_style: i32,
        theme: i32,
        light_app_shade: i32,
        light_panel_shade: i32,
        dark_app_shade: i32,
        dark_panel_shade: i32,
        panel_background_opacity: f64,
        primary_color: String,
        has_blur_background_opacity: bool,
        blur_background_opacity: f64,
        glass_tint: f64,
        hover_background_opacity: f64,
        selected_background_opacity: f64,
        click_background_opacity: f64,
        preferred_sidebar_width: i32,
        sidebar_shown: bool,
        canvas_hover_labels: bool,
        canvas_hover_scale: bool,
        canvas_object_guidelines: bool,
        canvas_grid_dots: bool,
        canvas_markdown_syntax: bool,
        canvas_corner_radius: i32,
    }

    struct MarkdownEditorSettingsSnapshot {
        text_scale: f64,
        default_source_mode: bool,
        media_alignment: i32,
        paginated_editor_width: f64,
        single_page_editor_width: f64,
        full_width_editor_width: f64,
    }

    struct MediaFolderValidation {
        ok: bool,
        normalized: String,
        used_default: bool,
        error: String,
    }

    struct ChosenMediaFolderResult {
        ok: bool,
        is_space_root: bool,
        relative_path: String,
        error: String,
    }

    struct PrimaryColorPresetEntry {
        name: String,
        hex: String,
    }

    extern "Rust" {
        fn settings_constants() -> SettingsConstants;
        fn load_general_settings() -> GeneralSettingsSnapshot;
        fn save_general_settings(snapshot: &GeneralSettingsSnapshot) -> GeneralSettingsSnapshot;
        fn validate_media_folder(raw: &str) -> MediaFolderValidation;
        fn resolve_chosen_media_folder(
            workspace_path: &str,
            chosen_path: &str,
        ) -> ChosenMediaFolderResult;

        fn load_appearance_settings() -> AppearanceSettingsSnapshot;
        fn save_appearance_settings(
            snapshot: &AppearanceSettingsSnapshot,
        ) -> AppearanceSettingsSnapshot;
        fn closest_primary_color(raw: &str) -> String;
        fn uses_grayscale_color(raw: &str) -> bool;
        fn primary_color_presets() -> Vec<PrimaryColorPresetEntry>;
        fn min_background_shade(dark: bool) -> i32;
        fn max_background_shade(dark: bool) -> i32;
        fn is_valid_background_shade(shade: i32, dark: bool, allow_match: bool) -> bool;

        fn load_markdown_editor_settings() -> MarkdownEditorSettingsSnapshot;
        fn save_markdown_editor_settings(
            snapshot: &MarkdownEditorSettingsSnapshot,
        ) -> MarkdownEditorSettingsSnapshot;
    }
}

fn shared_store() -> &'static Mutex<SettingsStore> {
    static STORE: OnceLock<Mutex<SettingsStore>> = OnceLock::new();
    STORE.get_or_init(|| {
        let store = match default_storage_paths() {
            Some(paths) => SettingsStore::from_storage(&paths),
            None => SettingsStore::at_path(std::env::temp_dir().join("happynotes-settings.json")),
        };
        Mutex::new(store)
    })
}

fn settings_constants() -> ffi::SettingsConstants {
    ffi::SettingsConstants {
        default_media_folder_path: DEFAULT_MEDIA_FOLDER_NAME.to_string(),
        default_sidebar_blur_radius: DEFAULT_SIDEBAR_BLUR_RADIUS,
        min_sidebar_blur_radius: MIN_SIDEBAR_BLUR_RADIUS,
        max_sidebar_blur_radius: MAX_SIDEBAR_BLUR_RADIUS,
        default_sidebar_opacity: DEFAULT_SIDEBAR_OPACITY,
        default_sidebar_border_opacity: DEFAULT_SIDEBAR_BORDER_OPACITY,
        default_panel_background_opacity: DEFAULT_PANEL_BACKGROUND_OPACITY,
        default_glass_tint: DEFAULT_GLASS_TINT,
        default_hover_background_opacity: DEFAULT_HOVER_BACKGROUND_OPACITY,
        default_selected_background_opacity: DEFAULT_SELECTED_BACKGROUND_OPACITY,
        default_click_background_opacity: DEFAULT_CLICK_BACKGROUND_OPACITY,
        default_canvas_corner_radius: DEFAULT_CANVAS_CORNER_RADIUS,
        min_canvas_corner_radius: MIN_CANVAS_CORNER_RADIUS,
        max_canvas_corner_radius: MAX_CANVAS_CORNER_RADIUS,
        default_text_scale: DEFAULT_TEXT_SCALE,
        min_text_scale: MIN_TEXT_SCALE,
        max_text_scale: MAX_TEXT_SCALE,
        text_scale_step: TEXT_SCALE_STEP,
        min_editor_width: MIN_EDITOR_WIDTH,
        max_editor_width: MAX_EDITOR_WIDTH,
        default_page_editor_width: DEFAULT_PAGE_EDITOR_WIDTH,
        default_full_width_editor_width: DEFAULT_FULL_WIDTH_EDITOR_WIDTH,
        editor_width_step: EDITOR_WIDTH_STEP,
    }
}

fn general_to_snapshot(s: &GeneralSettings) -> ffi::GeneralSettingsSnapshot {
    ffi::GeneralSettingsSnapshot {
        auto_save: s.auto_save,
        media_folder_mode: s.media_folder_mode.to_index(),
        media_folder_path: s.media_folder_path.clone(),
        full_width_toolbar: s.full_width_toolbar,
        floating_sidebars: s.floating_sidebars,
        sidebar_blur: s.sidebar_blur,
        sidebar_blur_radius: s.sidebar_blur_radius,
        sidebar_opacity: s.sidebar_opacity,
        sidebar_border_opacity: s.sidebar_border_opacity,
        space_switcher_in_sidebar: s.space_switcher_in_sidebar,
        canvas_name_labels: s.canvas_name_labels,
        canvas_minimap: s.canvas_minimap,
    }
}

fn general_from_snapshot(s: &ffi::GeneralSettingsSnapshot) -> GeneralSettings {
    GeneralSettings {
        auto_save: s.auto_save,
        media_folder_mode: MediaFolderModeSetting::from_index(s.media_folder_mode),
        media_folder_path: s.media_folder_path.clone(),
        full_width_toolbar: s.full_width_toolbar,
        floating_sidebars: s.floating_sidebars,
        sidebar_blur: s.sidebar_blur,
        sidebar_blur_radius: s.sidebar_blur_radius,
        sidebar_opacity: s.sidebar_opacity,
        sidebar_border_opacity: s.sidebar_border_opacity,
        space_switcher_in_sidebar: s.space_switcher_in_sidebar,
        canvas_name_labels: s.canvas_name_labels,
        canvas_minimap: s.canvas_minimap,
    }
    .normalized()
}

fn load_general_settings() -> ffi::GeneralSettingsSnapshot {
    let store = shared_store().lock().expect("settings store lock");
    general_to_snapshot(&store.settings().general)
}

fn save_general_settings(
    snapshot: &ffi::GeneralSettingsSnapshot,
) -> ffi::GeneralSettingsSnapshot {
    let mut store = shared_store().lock().expect("settings store lock");
    let next = general_from_snapshot(snapshot);
    let _ = store.mutate(|all| all.general = next);
    general_to_snapshot(&store.settings().general)
}

fn validate_media_folder(raw: &str) -> ffi::MediaFolderValidation {
    match settings::validate_media_folder_path(raw) {
        Ok(res) => ffi::MediaFolderValidation {
            ok: true,
            normalized: res.normalized,
            used_default: res.used_default,
            error: String::new(),
        },
        Err(error) => ffi::MediaFolderValidation {
            ok: false,
            normalized: String::new(),
            used_default: false,
            error,
        },
    }
}

fn resolve_chosen_media_folder(
    workspace_path: &str,
    chosen_path: &str,
) -> ffi::ChosenMediaFolderResult {
    if workspace_path.is_empty() || chosen_path.is_empty() {
        return ffi::ChosenMediaFolderResult {
            ok: false,
            is_space_root: false,
            relative_path: String::new(),
            error: "Could not read the chosen folder.".into(),
        };
    }
    match settings::resolve_chosen_media_folder(Path::new(workspace_path), Path::new(chosen_path)) {
        Ok(res) => ffi::ChosenMediaFolderResult {
            ok: true,
            is_space_root: res.is_space_root,
            relative_path: res.relative_path,
            error: String::new(),
        },
        Err(error) => ffi::ChosenMediaFolderResult {
            ok: false,
            is_space_root: false,
            relative_path: String::new(),
            error,
        },
    }
}

fn appearance_to_snapshot(s: &AppearanceSettings) -> ffi::AppearanceSettingsSnapshot {
    ffi::AppearanceSettingsSnapshot {
        window_style: s.window_style.to_index(),
        theme: s.theme.to_index(),
        light_app_shade: s.light_backgrounds.app,
        light_panel_shade: s.light_backgrounds.panels,
        dark_app_shade: s.dark_backgrounds.app,
        dark_panel_shade: s.dark_backgrounds.panels,
        panel_background_opacity: s.panel_background_opacity,
        primary_color: s.primary_color.clone(),
        has_blur_background_opacity: s.blur_background_opacity.is_some(),
        blur_background_opacity: s.blur_background_opacity.unwrap_or(0.0),
        glass_tint: s.glass_tint,
        hover_background_opacity: s.hover_background_opacity,
        selected_background_opacity: s.selected_background_opacity,
        click_background_opacity: s.click_background_opacity,
        preferred_sidebar_width: s.preferred_sidebar_width,
        sidebar_shown: s.sidebar_shown,
        canvas_hover_labels: s.canvas_hover_labels,
        canvas_hover_scale: s.canvas_hover_scale,
        canvas_object_guidelines: s.canvas_object_guidelines,
        canvas_grid_dots: s.canvas_grid_dots,
        canvas_markdown_syntax: s.canvas_markdown_syntax,
        canvas_corner_radius: s.canvas_corner_radius,
    }
}

fn appearance_from_snapshot(s: &ffi::AppearanceSettingsSnapshot) -> AppearanceSettings {
    AppearanceSettings {
        window_style: WindowStyle::from_index(s.window_style),
        theme: ThemeMode::from_index(s.theme),
        light_backgrounds: BackgroundShades {
            app: s.light_app_shade,
            panels: s.light_panel_shade,
        },
        dark_backgrounds: BackgroundShades {
            app: s.dark_app_shade,
            panels: s.dark_panel_shade,
        },
        panel_background_opacity: s.panel_background_opacity,
        primary_color: s.primary_color.clone(),
        blur_background_opacity: s
            .has_blur_background_opacity
            .then_some(s.blur_background_opacity),
        glass_tint: s.glass_tint,
        hover_background_opacity: s.hover_background_opacity,
        selected_background_opacity: s.selected_background_opacity,
        click_background_opacity: s.click_background_opacity,
        preferred_sidebar_width: s.preferred_sidebar_width,
        sidebar_shown: s.sidebar_shown,
        canvas_hover_labels: s.canvas_hover_labels,
        canvas_hover_scale: s.canvas_hover_scale,
        canvas_object_guidelines: s.canvas_object_guidelines,
        canvas_grid_dots: s.canvas_grid_dots,
        canvas_markdown_syntax: s.canvas_markdown_syntax,
        canvas_corner_radius: s.canvas_corner_radius,
    }
    .normalized()
}

fn load_appearance_settings() -> ffi::AppearanceSettingsSnapshot {
    let store = shared_store().lock().expect("settings store lock");
    appearance_to_snapshot(&store.settings().appearance)
}

fn save_appearance_settings(
    snapshot: &ffi::AppearanceSettingsSnapshot,
) -> ffi::AppearanceSettingsSnapshot {
    let mut store = shared_store().lock().expect("settings store lock");
    let next = appearance_from_snapshot(snapshot);
    let _ = store.mutate(|all| all.appearance = next);
    appearance_to_snapshot(&store.settings().appearance)
}

fn closest_primary_color(raw: &str) -> String {
    settings::closest_primary_color_hex(raw).to_string()
}

fn uses_grayscale_color(raw: &str) -> bool {
    settings::is_grayscale_primary_color(raw)
}

fn primary_color_presets() -> Vec<ffi::PrimaryColorPresetEntry> {
    PRIMARY_COLOR_PRESETS
        .iter()
        .map(|preset| ffi::PrimaryColorPresetEntry {
            name: preset.name.to_string(),
            hex: preset.hex.to_string(),
        })
        .collect()
}

fn min_background_shade(dark: bool) -> i32 {
    settings::min_background_shade(dark)
}

fn max_background_shade(dark: bool) -> i32 {
    settings::max_background_shade(dark)
}

fn is_valid_background_shade(shade: i32, dark: bool, allow_match: bool) -> bool {
    settings::is_valid_background_shade(shade, dark, allow_match)
}

fn markdown_to_snapshot(s: &MarkdownEditorSettings) -> ffi::MarkdownEditorSettingsSnapshot {
    ffi::MarkdownEditorSettingsSnapshot {
        text_scale: s.text_scale,
        default_source_mode: s.default_source_mode,
        media_alignment: s.media_alignment.to_index(),
        paginated_editor_width: s.paginated_editor_width,
        single_page_editor_width: s.single_page_editor_width,
        full_width_editor_width: s.full_width_editor_width,
    }
}

fn markdown_from_snapshot(s: &ffi::MarkdownEditorSettingsSnapshot) -> MarkdownEditorSettings {
    MarkdownEditorSettings {
        text_scale: s.text_scale,
        default_source_mode: s.default_source_mode,
        media_alignment: MediaAlignment::from_index(s.media_alignment),
        paginated_editor_width: s.paginated_editor_width,
        single_page_editor_width: s.single_page_editor_width,
        full_width_editor_width: s.full_width_editor_width,
    }
    .normalized()
}

fn load_markdown_editor_settings() -> ffi::MarkdownEditorSettingsSnapshot {
    let store = shared_store().lock().expect("settings store lock");
    markdown_to_snapshot(&store.settings().markdown_editor)
}

fn save_markdown_editor_settings(
    snapshot: &ffi::MarkdownEditorSettingsSnapshot,
) -> ffi::MarkdownEditorSettingsSnapshot {
    let mut store = shared_store().lock().expect("settings store lock");
    let next = markdown_from_snapshot(snapshot);
    let _ = store.mutate(|all| all.markdown_editor = next);
    markdown_to_snapshot(&store.settings().markdown_editor)
}
