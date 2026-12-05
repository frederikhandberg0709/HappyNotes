use std::{
    env, fs,
    path::{Path, PathBuf},
};

pub const SESSION_VERSION: u32 = 1;
const MIN_WINDOW_WIDTH: i32 = 320;
const MIN_WINDOW_HEIGHT: i32 = 240;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SavedWindowGeometry {
    pub x: i32,
    pub y: i32,
    pub width: i32,
    pub height: i32,
}

impl SavedWindowGeometry {
    pub fn is_valid(&self) -> bool {
        self.width >= MIN_WINDOW_WIDTH && self.height >= MIN_WINDOW_HEIGHT
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SavedTabKind {
    Empty,
    Untitled,
    Note,
    Image,
    Video,
    Canvas,
}

impl SavedTabKind {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Empty => "empty",
            Self::Untitled => "untitled",
            Self::Note => "note",
            Self::Image => "image",
            Self::Video => "video",
            Self::Canvas => "canvas",
        }
    }

    pub fn parse(value: &str) -> Option<Self> {
        match value {
            "empty" => Some(Self::Empty),
            "untitled" => Some(Self::Untitled),
            "note" => Some(Self::Note),
            "image" => Some(Self::Image),
            "video" => Some(Self::Video),
            "canvas" => Some(Self::Canvas),
            _ => None,
        }
    }

    pub fn is_file_backed(self) -> bool {
        matches!(self, Self::Note | Self::Image | Self::Video | Self::Canvas)
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SavedTab {
    pub kind: SavedTabKind,
    pub path: Option<String>,
    pub title: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct SavedWindowTabs {
    pub tabs: Vec<SavedTab>,
    pub selected_tab_index: Option<usize>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SavedFloatingRect {
    pub x: i32,
    pub y: i32,
    pub width: i32,
    pub height: i32,
}

impl SavedFloatingRect {
    pub fn is_valid(&self) -> bool {
        self.width >= 200 && self.height >= 160
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SavedFloatingPos {
    pub x: i32,
    pub y: i32,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SavedWindowPanels {
    pub attachments_open: bool,
    pub attachments_docked: bool,
    pub search_open: bool,
    pub search_docked: bool,
    pub outline_open: bool,
    pub outline_docked: bool,
    pub global_search_open: bool,
    pub global_search_docked: bool,
    pub right_sidebar_shown: bool,
    pub active_right_sidebar_panel: String,
    pub right_sidebar_panel_order: Vec<String>,
    pub preferred_right_sidebar_width: i32,
    pub top_floating_panel: String,
    pub attachments_float: Option<SavedFloatingRect>,
    pub search_float: Option<SavedFloatingPos>,
    pub outline_float: Option<SavedFloatingRect>,
    pub global_search_float: Option<SavedFloatingRect>,
}

impl Default for SavedWindowPanels {
    fn default() -> Self {
        Self {
            attachments_open: false,
            attachments_docked: false,
            search_open: false,
            search_docked: false,
            outline_open: false,
            outline_docked: false,
            global_search_open: false,
            global_search_docked: false,
            right_sidebar_shown: true,
            active_right_sidebar_panel: "attachments".into(),
            right_sidebar_panel_order: Vec::new(),
            preferred_right_sidebar_width: 0,
            top_floating_panel: "search".into(),
            attachments_float: None,
            search_float: None,
            outline_float: None,
            global_search_float: None,
        }
    }
}

impl SavedWindowPanels {
    pub fn normalized(self) -> Self {
        let mut order: Vec<String> = Vec::new();
        for name in self.right_sidebar_panel_order {
            let valid = (name == "attachments" && self.attachments_docked)
                || (name == "search" && self.search_docked)
                || (name == "outline" && self.outline_docked)
                || (name == "globalSearch" && self.global_search_docked);
            if valid && !order.contains(&name) {
                order.push(name);
            }
        }
        if self.attachments_docked && !order.iter().any(|s| s == "attachments") {
            order.push("attachments".into());
        }
        if self.search_docked && !order.iter().any(|s| s == "search") {
            order.push("search".into());
        }
        if self.outline_docked && !order.iter().any(|s| s == "outline") {
            order.push("outline".into());
        }
        if self.global_search_docked && !order.iter().any(|s| s == "globalSearch") {
            order.push("globalSearch".into());
        }

        let active_right_sidebar_panel = if order.iter().any(|s| s == &self.active_right_sidebar_panel) {
            self.active_right_sidebar_panel
        } else if let Some(first) = order.first() {
            first.clone()
        } else if matches!(
            self.active_right_sidebar_panel.as_str(),
            "attachments" | "search" | "outline" | "globalSearch"
        ) {
            self.active_right_sidebar_panel
        } else {
            "attachments".into()
        };

        let top_floating_panel = match self.top_floating_panel.as_str() {
            "attachments" => "attachments".into(),
            "outline" => "outline".into(),
            "globalSearch" => "globalSearch".into(),
            _ => "search".into(),
        };

        Self {
            attachments_open: self.attachments_open,
            attachments_docked: self.attachments_docked,
            search_open: self.search_open,
            search_docked: self.search_docked,
            outline_open: self.outline_open,
            outline_docked: self.outline_docked,
            global_search_open: self.global_search_open,
            global_search_docked: self.global_search_docked,
            right_sidebar_shown: self.right_sidebar_shown,
            active_right_sidebar_panel,
            right_sidebar_panel_order: order,
            preferred_right_sidebar_width: self.preferred_right_sidebar_width.max(0),
            top_floating_panel,
            attachments_float: self.attachments_float.filter(SavedFloatingRect::is_valid),
            search_float: self.search_float,
            outline_float: self.outline_float.filter(SavedFloatingRect::is_valid),
            global_search_float: self.global_search_float.filter(SavedFloatingRect::is_valid),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SavedWindow {
    pub folder_path: Option<String>,
    pub tabs: Vec<SavedTab>,
    pub selected_tab_index: Option<usize>,
    pub geometry: Option<SavedWindowGeometry>,
    pub sidebar_shown: bool,
    pub panels: SavedWindowPanels,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SavedSession {
    pub version: u32,
    pub editor_layout_mode: String,
    pub active_window_index: Option<usize>,
    pub windows: Vec<SavedWindow>,
}

impl Default for SavedSession {
    fn default() -> Self {
        Self {
            version: SESSION_VERSION,
            editor_layout_mode: "page".into(),
            active_window_index: None,
            windows: Vec::new(),
        }
    }
}

pub fn normalize_layout_mode(mode: &str) -> String {
    match mode {
        "singlePage" | "continuous" => mode.into(),
        _ => "page".into(),
    }
}

pub fn default_session_file_path() -> Option<PathBuf> {
    #[cfg(target_os = "macos")]
    {
        let home = env::var_os("HOME")?;
        let mut dir = PathBuf::from(home);
        dir.push("Library");
        dir.push("Application Support");
        dir.push("Notes");
        dir.push("session.json");
        Some(dir)
    }

    #[cfg(target_os = "windows")]
    {
        let base = env::var_os("APPDATA").or_else(|| env::var_os("LOCALAPPDATA"))?;
        let mut dir = PathBuf::from(base);
        dir.push("Notes");
        dir.push("session.json");
        Some(dir)
    }

    #[cfg(all(not(target_os = "macos"), not(target_os = "windows")))]
    {
        if let Some(state_home) = env::var_os("XDG_STATE_HOME").filter(|v| !v.is_empty()) {
            let mut dir = PathBuf::from(state_home);
            dir.push("notes");
            dir.push("session.json");
            return Some(dir);
        }
        if let Some(data_home) = env::var_os("XDG_DATA_HOME").filter(|v| !v.is_empty()) {
            let mut dir = PathBuf::from(data_home);
            dir.push("notes");
            dir.push("session.json");
            return Some(dir);
        }
        let home = env::var_os("HOME")?;
        let mut dir = PathBuf::from(home);
        dir.push(".local");
        dir.push("share");
        dir.push("notes");
        dir.push("session.json");
        Some(dir)
    }
}

pub fn save_session_to_path(path: &Path, session: &SavedSession) -> Result<(), String> {
    if let Some(parent) = path.parent() {
        if !parent.as_os_str().is_empty() {
            fs::create_dir_all(parent).map_err(|e| e.to_string())?;
        }
    }

    let json = serialize_session(session);
    let tmp_name = format!(
        ".{}.tmp.{}",
        path.file_name()
            .and_then(|n| n.to_str())
            .unwrap_or("session.json"),
        std::process::id()
    );
    let tmp_path = path.with_file_name(tmp_name);
    fs::write(&tmp_path, json.as_bytes()).map_err(|e| e.to_string())?;

    if let Err(rename_err) = fs::rename(&tmp_path, path) {
        #[cfg(target_os = "windows")]
        {
            let _ = fs::remove_file(path);
            if fs::rename(&tmp_path, path).is_ok() {
                return Ok(());
            }
        }
        let _ = fs::remove_file(&tmp_path);
        return Err(rename_err.to_string());
    }
    Ok(())
}

pub fn load_session_from_path(path: &Path) -> Option<SavedSession> {
    let raw = fs::read_to_string(path).ok()?;
    parse_session(&raw)
}

/// Validate a saved session against the current filesystem, filtering out
/// deleted files and missing folders while remapping tab/window selection indices.
pub fn resolve_restorable_session(session: SavedSession) -> SavedSession {
    let layout_mode = normalize_layout_mode(&session.editor_layout_mode);
    let mut restored_windows = Vec::new();
    let mut next_active_window_index: Option<usize> = None;

    for (orig_win_idx, win) in session.windows.into_iter().enumerate() {
        let valid_folder = win.folder_path.filter(|folder| is_readable_dir(Path::new(folder)));

        let mut surviving_tabs = Vec::new();
        let mut surviving_orig_indices = Vec::new();
        for (orig_tab_idx, tab) in win.tabs.into_iter().enumerate() {
            if tab.kind.is_file_backed() {
                let Some(ref file_path) = tab.path else {
                    continue;
                };
                if file_path.is_empty() || !is_regular_file(Path::new(file_path)) {
                    continue;
                }
            }
            surviving_tabs.push(tab);
            surviving_orig_indices.push(orig_tab_idx);
        }

        // Skip windows that have neither a readable folder nor any surviving tabs.
        if valid_folder.is_none() && surviving_tabs.is_empty() {
            continue;
        }

        let remapped_tab_index = remap_selected_index(
            win.selected_tab_index,
            &surviving_orig_indices,
        );

        let valid_geometry = win.geometry.filter(SavedWindowGeometry::is_valid);

        let new_win_idx = restored_windows.len();
        if session.active_window_index == Some(orig_win_idx) {
            next_active_window_index = Some(new_win_idx);
        }

        restored_windows.push(SavedWindow {
            folder_path: valid_folder,
            tabs: surviving_tabs,
            selected_tab_index: remapped_tab_index,
            geometry: valid_geometry,
            sidebar_shown: win.sidebar_shown,
            panels: win.panels.normalized(),
        });
    }

    if next_active_window_index.is_none() && !restored_windows.is_empty() {
        next_active_window_index = Some(restored_windows.len() - 1);
    }

    SavedSession {
        version: SESSION_VERSION,
        editor_layout_mode: layout_mode,
        active_window_index: next_active_window_index,
        windows: restored_windows,
    }
}

fn remap_selected_index(
    original_selected: Option<usize>,
    surviving_orig_indices: &[usize],
) -> Option<usize> {
    let orig = original_selected?;
    if surviving_orig_indices.is_empty() {
        return None;
    }
    if let Some(exact) = surviving_orig_indices.iter().position(|&i| i == orig) {
        return Some(exact);
    }
    // If the previously selected tab was dropped, prefer the nearest preceding
    // surviving tab; otherwise fall back to the first surviving tab.
    if let Some(prev) = surviving_orig_indices.iter().rposition(|&i| i < orig) {
        return Some(prev);
    }
    Some(0)
}

fn is_readable_dir(path: &Path) -> bool {
    fs::metadata(path).is_ok_and(|meta| meta.is_dir()) && fs::read_dir(path).is_ok()
}

fn is_regular_file(path: &Path) -> bool {
    fs::metadata(path).is_ok_and(|meta| meta.is_file())
}

// ---------------------------------------------------------------------------
// Minimal, zero-dependency JSON serialization & parsing for SavedSession
// ---------------------------------------------------------------------------

pub fn serialize_window_tabs(tabs: &SavedWindowTabs) -> String {
    let mut out = String::new();
    out.push('{');
    out.push_str("\"selectedTabIndex\":");
    match tabs.selected_tab_index {
        Some(idx) => out.push_str(&idx.to_string()),
        None => out.push_str("null"),
    }
    out.push_str(",\"tabs\":[");
    for (i, tab) in tabs.tabs.iter().enumerate() {
        if i > 0 {
            out.push(',');
        }
        write_tab_json(&mut out, tab);
    }
    out.push_str("]}");
    out
}

pub fn parse_window_tabs(input: &str) -> Option<SavedWindowTabs> {
    let value = JsonParser::new(input).parse_complete()?;
    let JsonValue::Object(entries) = value else {
        return None;
    };
    parse_window_tabs_fields(&entries)
}

pub fn parse_window_panels(input: &str) -> Option<SavedWindowPanels> {
    let value = JsonParser::new(input).parse_complete()?;
    let JsonValue::Object(entries) = value else {
        return None;
    };
    Some(parse_window_panels_fields(&entries))
}

pub fn serialize_session(session: &SavedSession) -> String {
    let mut out = String::new();
    out.push_str("{\n");
    out.push_str(&format!("  \"version\": {},\n", session.version));
    out.push_str("  \"editorLayoutMode\": ");
    write_json_string(&mut out, &normalize_layout_mode(&session.editor_layout_mode));
    out.push_str(",\n  \"activeWindowIndex\": ");
    match session.active_window_index {
        Some(idx) => out.push_str(&idx.to_string()),
        None => out.push_str("null"),
    }
    out.push_str(",\n  \"windows\": [");
    for (i, win) in session.windows.iter().enumerate() {
        if i > 0 {
            out.push(',');
        }
        out.push_str("\n    {");
        out.push_str("\"folderPath\":");
        match &win.folder_path {
            Some(p) => write_json_string(&mut out, p),
            None => out.push_str("null"),
        }
        out.push_str(",\"selectedTabIndex\":");
        match win.selected_tab_index {
            Some(idx) => out.push_str(&idx.to_string()),
            None => out.push_str("null"),
        }
        out.push_str(",\"geometry\":");
        match &win.geometry {
            Some(g) => {
                out.push_str(&format!(
                    "{{\"x\":{},\"y\":{},\"width\":{},\"height\":{}}}",
                    g.x, g.y, g.width, g.height
                ));
            }
            None => out.push_str("null"),
        }
        out.push_str(",\"sidebarShown\":");
        out.push_str(if win.sidebar_shown { "true" } else { "false" });
        out.push_str(",\"panels\":");
        write_window_panels_json(&mut out, &win.panels);
        out.push_str(",\"tabs\":[");
        for (j, tab) in win.tabs.iter().enumerate() {
            if j > 0 {
                out.push(',');
            }
            write_tab_json(&mut out, tab);
        }
        out.push_str("]}");
    }
    if !session.windows.is_empty() {
        out.push_str("\n  ");
    }
    out.push_str("]\n}\n");
    out
}

pub fn parse_session(input: &str) -> Option<SavedSession> {
    let value = JsonParser::new(input).parse_complete()?;
    let JsonValue::Object(entries) = value else {
        return None;
    };

    let version = find_field(&entries, "version")
        .and_then(JsonValue::as_u32)
        .unwrap_or(0);
    if version != SESSION_VERSION {
        return None;
    }

    let editor_layout_mode = find_field(&entries, "editorLayoutMode")
        .and_then(JsonValue::as_str)
        .map(normalize_layout_mode)
        .unwrap_or_else(|| SavedSession::default().editor_layout_mode);

    let active_window_index = find_field(&entries, "activeWindowIndex")
        .and_then(JsonValue::as_usize);

    let windows_arr = find_field(&entries, "windows")?.as_array()?;
    let mut windows = Vec::with_capacity(windows_arr.len());
    for item in windows_arr {
        let JsonValue::Object(win_entries) = item else {
            continue;
        };
        let folder_path = find_field(win_entries, "folderPath")
            .and_then(JsonValue::as_str)
            .filter(|s| !s.is_empty())
            .map(ToString::to_string);

        let tabs_state = parse_window_tabs_fields(win_entries).unwrap_or_default();

        let geometry = find_field(win_entries, "geometry")
            .and_then(JsonValue::as_object)
            .and_then(|g| {
                Some(SavedWindowGeometry {
                    x: find_field(g, "x")?.as_i32()?,
                    y: find_field(g, "y")?.as_i32()?,
                    width: find_field(g, "width")?.as_i32()?,
                    height: find_field(g, "height")?.as_i32()?,
                })
            })
            .filter(SavedWindowGeometry::is_valid);

        let panels = find_field(win_entries, "panels")
            .and_then(JsonValue::as_object)
            .map(parse_window_panels_fields)
            .unwrap_or_default();

        windows.push(SavedWindow {
            folder_path,
            tabs: tabs_state.tabs,
            selected_tab_index: tabs_state.selected_tab_index,
            geometry,
            sidebar_shown: !matches!(
                find_field(win_entries, "sidebarShown"),
                Some(JsonValue::Bool(false))
            ),
            panels,
        });
    }

    let active_window_index = active_window_index.filter(|&idx| idx < windows.len());

    Some(SavedSession {
        version,
        editor_layout_mode,
        active_window_index,
        windows,
    })
}

fn write_window_panels_json(out: &mut String, panels: &SavedWindowPanels) {
    let p = panels.clone().normalized();
    out.push('{');
    out.push_str("\"attachmentsOpen\":");
    out.push_str(if p.attachments_open { "true" } else { "false" });
    out.push_str(",\"attachmentsDocked\":");
    out.push_str(if p.attachments_docked { "true" } else { "false" });
    out.push_str(",\"searchOpen\":");
    out.push_str(if p.search_open { "true" } else { "false" });
    out.push_str(",\"searchDocked\":");
    out.push_str(if p.search_docked { "true" } else { "false" });
    out.push_str(",\"outlineOpen\":");
    out.push_str(if p.outline_open { "true" } else { "false" });
    out.push_str(",\"outlineDocked\":");
    out.push_str(if p.outline_docked { "true" } else { "false" });
    out.push_str(",\"globalSearchOpen\":");
    out.push_str(if p.global_search_open { "true" } else { "false" });
    out.push_str(",\"globalSearchDocked\":");
    out.push_str(if p.global_search_docked { "true" } else { "false" });
    out.push_str(",\"rightSidebarShown\":");
    out.push_str(if p.right_sidebar_shown { "true" } else { "false" });
    out.push_str(",\"activeRightSidebarPanel\":");
    write_json_string(out, &p.active_right_sidebar_panel);
    out.push_str(",\"rightSidebarPanelOrder\":[");
    for (i, name) in p.right_sidebar_panel_order.iter().enumerate() {
        if i > 0 {
            out.push(',');
        }
        write_json_string(out, name);
    }
    out.push_str(&format!(
        "],\"preferredRightSidebarWidth\":{}",
        p.preferred_right_sidebar_width
    ));
    out.push_str(",\"topFloatingPanel\":");
    write_json_string(out, &p.top_floating_panel);
    out.push_str(",\"attachmentsFloat\":");
    match &p.attachments_float {
        Some(r) => {
            out.push_str(&format!(
                "{{\"x\":{},\"y\":{},\"width\":{},\"height\":{}}}",
                r.x, r.y, r.width, r.height
            ));
        }
        None => out.push_str("null"),
    }
    out.push_str(",\"searchFloat\":");
    match &p.search_float {
        Some(pos) => {
            out.push_str(&format!("{{\"x\":{},\"y\":{}}}", pos.x, pos.y));
        }
        None => out.push_str("null"),
    }
    out.push_str(",\"outlineFloat\":");
    match &p.outline_float {
        Some(r) => {
            out.push_str(&format!(
                "{{\"x\":{},\"y\":{},\"width\":{},\"height\":{}}}",
                r.x, r.y, r.width, r.height
            ));
        }
        None => out.push_str("null"),
    }
    out.push_str(",\"globalSearchFloat\":");
    match &p.global_search_float {
        Some(r) => {
            out.push_str(&format!(
                "{{\"x\":{},\"y\":{},\"width\":{},\"height\":{}}}",
                r.x, r.y, r.width, r.height
            ));
        }
        None => out.push_str("null"),
    }
    out.push('}');
}

fn parse_window_panels_fields(entries: &[(String, JsonValue)]) -> SavedWindowPanels {
    let default = SavedWindowPanels::default();
    let attachments_open = matches!(
        find_field(entries, "attachmentsOpen"),
        Some(JsonValue::Bool(true))
    );
    let attachments_docked = matches!(
        find_field(entries, "attachmentsDocked"),
        Some(JsonValue::Bool(true))
    );
    let search_open = matches!(
        find_field(entries, "searchOpen"),
        Some(JsonValue::Bool(true))
    );
    let search_docked = matches!(
        find_field(entries, "searchDocked"),
        Some(JsonValue::Bool(true))
    );
    let outline_open = matches!(
        find_field(entries, "outlineOpen"),
        Some(JsonValue::Bool(true))
    );
    let outline_docked = matches!(
        find_field(entries, "outlineDocked"),
        Some(JsonValue::Bool(true))
    );
    let global_search_open = matches!(
        find_field(entries, "globalSearchOpen"),
        Some(JsonValue::Bool(true))
    );
    let global_search_docked = matches!(
        find_field(entries, "globalSearchDocked"),
        Some(JsonValue::Bool(true))
    );
    let right_sidebar_shown = !matches!(
        find_field(entries, "rightSidebarShown"),
        Some(JsonValue::Bool(false))
    );
    let active_right_sidebar_panel = find_field(entries, "activeRightSidebarPanel")
        .and_then(JsonValue::as_str)
        .map(ToString::to_string)
        .unwrap_or(default.active_right_sidebar_panel);
    let right_sidebar_panel_order = find_field(entries, "rightSidebarPanelOrder")
        .and_then(JsonValue::as_array)
        .map(|arr| {
            arr.iter()
                .filter_map(|v| v.as_str().map(ToString::to_string))
                .collect()
        })
        .unwrap_or(default.right_sidebar_panel_order);
    let preferred_right_sidebar_width = find_field(entries, "preferredRightSidebarWidth")
        .and_then(JsonValue::as_i32)
        .unwrap_or(default.preferred_right_sidebar_width);
    let top_floating_panel = find_field(entries, "topFloatingPanel")
        .and_then(JsonValue::as_str)
        .map(ToString::to_string)
        .unwrap_or(default.top_floating_panel);
    let attachments_float = find_field(entries, "attachmentsFloat")
        .and_then(JsonValue::as_object)
        .and_then(|r| {
            Some(SavedFloatingRect {
                x: find_field(r, "x")?.as_i32()?,
                y: find_field(r, "y")?.as_i32()?,
                width: find_field(r, "width")?.as_i32()?,
                height: find_field(r, "height")?.as_i32()?,
            })
        });
    let search_float = find_field(entries, "searchFloat")
        .and_then(JsonValue::as_object)
        .and_then(|p| {
            Some(SavedFloatingPos {
                x: find_field(p, "x")?.as_i32()?,
                y: find_field(p, "y")?.as_i32()?,
            })
        });
    let outline_float = find_field(entries, "outlineFloat")
        .and_then(JsonValue::as_object)
        .and_then(|r| {
            Some(SavedFloatingRect {
                x: find_field(r, "x")?.as_i32()?,
                y: find_field(r, "y")?.as_i32()?,
                width: find_field(r, "width")?.as_i32()?,
                height: find_field(r, "height")?.as_i32()?,
            })
        });
    let global_search_float = find_field(entries, "globalSearchFloat")
        .and_then(JsonValue::as_object)
        .and_then(|r| {
            Some(SavedFloatingRect {
                x: find_field(r, "x")?.as_i32()?,
                y: find_field(r, "y")?.as_i32()?,
                width: find_field(r, "width")?.as_i32()?,
                height: find_field(r, "height")?.as_i32()?,
            })
        });

    SavedWindowPanels {
        attachments_open,
        attachments_docked,
        search_open,
        search_docked,
        outline_open,
        outline_docked,
        global_search_open,
        global_search_docked,
        right_sidebar_shown,
        active_right_sidebar_panel,
        right_sidebar_panel_order,
        preferred_right_sidebar_width,
        top_floating_panel,
        attachments_float,
        search_float,
        outline_float,
        global_search_float,
    }
    .normalized()
}

fn write_tab_json(out: &mut String, tab: &SavedTab) {
    out.push_str("{\"kind\":");
    write_json_string(out, tab.kind.as_str());
    out.push_str(",\"path\":");
    match &tab.path {
        Some(p) => write_json_string(out, p),
        None => out.push_str("null"),
    }
    out.push_str(",\"title\":");
    write_json_string(out, &tab.title);
    out.push('}');
}

pub(crate) fn write_json_string(out: &mut String, value: &str) {
    out.push('"');
    for ch in value.chars() {
        match ch {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\u{08}' => out.push_str("\\b"),
            '\u{0C}' => out.push_str("\\f"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            c if (c as u32) < 0x20 => {
                out.push_str(&format!("\\u{:04x}", c as u32));
            }
            c => out.push(c),
        }
    }
    out.push('"');
}

fn parse_window_tabs_fields(entries: &[(String, JsonValue)]) -> Option<SavedWindowTabs> {
    let tabs_arr = find_field(entries, "tabs")?.as_array()?;
    let mut tabs = Vec::with_capacity(tabs_arr.len());
    for item in tabs_arr {
        let Some(obj) = item.as_object() else {
            continue;
        };
        let Some(kind_str) = find_field(obj, "kind").and_then(JsonValue::as_str) else {
            continue;
        };
        let Some(kind) = SavedTabKind::parse(kind_str) else {
            continue;
        };
        let path = find_field(obj, "path")
            .and_then(JsonValue::as_str)
            .filter(|s| !s.is_empty())
            .map(ToString::to_string);
        if kind.is_file_backed() && path.is_none() {
            continue;
        }
        let title = find_field(obj, "title")
            .and_then(JsonValue::as_str)
            .unwrap_or_default()
            .to_string();
        tabs.push(SavedTab { kind, path, title });
    }
    let selected_tab_index = find_field(entries, "selectedTabIndex")
        .and_then(JsonValue::as_usize)
        .filter(|&idx| idx < tabs.len());

    Some(SavedWindowTabs {
        tabs,
        selected_tab_index,
    })
}

pub(crate) fn find_field<'a>(entries: &'a [(String, JsonValue)], key: &str) -> Option<&'a JsonValue> {
    entries.iter().find(|(k, _)| k == key).map(|(_, v)| v)
}

#[derive(Debug, PartialEq)]
pub(crate) enum JsonValue {
    Null,
    Bool(bool),
    Int(i64),
    Float(f64),
    String(String),
    Array(Vec<JsonValue>),
    Object(Vec<(String, JsonValue)>),
}

impl JsonValue {
    pub(crate) fn as_str(&self) -> Option<&str> {
        match self {
            Self::String(s) => Some(s.as_str()),
            _ => None,
        }
    }

    pub(crate) fn as_i32(&self) -> Option<i32> {
        match self {
            Self::Int(n) => i32::try_from(*n).ok(),
            _ => None,
        }
    }

    pub(crate) fn as_u32(&self) -> Option<u32> {
        match self {
            Self::Int(n) => u32::try_from(*n).ok(),
            _ => None,
        }
    }

    pub(crate) fn as_usize(&self) -> Option<usize> {
        match self {
            Self::Int(n) => usize::try_from(*n).ok(),
            _ => None,
        }
    }

    pub(crate) fn as_array(&self) -> Option<&[JsonValue]> {
        match self {
            Self::Array(arr) => Some(arr.as_slice()),
            _ => None,
        }
    }

    pub(crate) fn as_object(&self) -> Option<&[(String, JsonValue)]> {
        match self {
            Self::Object(obj) => Some(obj.as_slice()),
            _ => None,
        }
    }
}

pub(crate) struct JsonParser<'a> {
    bytes: &'a [u8],
    pos: usize,
}

impl<'a> JsonParser<'a> {
    pub(crate) fn new(input: &'a str) -> Self {
        Self {
            bytes: input.as_bytes(),
            pos: 0,
        }
    }

    pub(crate) fn parse_complete(mut self) -> Option<JsonValue> {
        self.skip_ws();
        let val = self.parse_value(0)?;
        self.skip_ws();
        if self.pos == self.bytes.len() {
            Some(val)
        } else {
            None
        }
    }

    fn skip_ws(&mut self) {
        while self.pos < self.bytes.len()
            && matches!(self.bytes[self.pos], b' ' | b'\t' | b'\n' | b'\r')
        {
            self.pos += 1;
        }
    }

    fn peek(&self) -> Option<u8> {
        self.bytes.get(self.pos).copied()
    }

    fn parse_value(&mut self, depth: usize) -> Option<JsonValue> {
        if depth > 64 {
            return None;
        }
        self.skip_ws();
        match self.peek()? {
            b'{' => self.parse_object(depth + 1),
            b'[' => self.parse_array(depth + 1),
            b'"' => self.parse_string().map(JsonValue::String),
            b't' => self.consume_literal(b"true").map(|()| JsonValue::Bool(true)),
            b'f' => self.consume_literal(b"false").map(|()| JsonValue::Bool(false)),
            b'n' => self.consume_literal(b"null").map(|()| JsonValue::Null),
            b'-' | b'0'..=b'9' => self.parse_number(),
            _ => None,
        }
    }

    fn consume_literal(&mut self, lit: &[u8]) -> Option<()> {
        if self.bytes.get(self.pos..self.pos + lit.len()) == Some(lit) {
            self.pos += lit.len();
            Some(())
        } else {
            None
        }
    }

    fn parse_object(&mut self, depth: usize) -> Option<JsonValue> {
        self.pos += 1; // '{'
        self.skip_ws();
        let mut entries = Vec::new();
        if self.peek() == Some(b'}') {
            self.pos += 1;
            return Some(JsonValue::Object(entries));
        }
        loop {
            self.skip_ws();
            if self.peek() != Some(b'"') {
                return None;
            }
            let key = self.parse_string()?;
            self.skip_ws();
            if self.peek() != Some(b':') {
                return None;
            }
            self.pos += 1;
            let value = self.parse_value(depth)?;
            entries.push((key, value));
            self.skip_ws();
            match self.peek()? {
                b',' => self.pos += 1,
                b'}' => {
                    self.pos += 1;
                    return Some(JsonValue::Object(entries));
                }
                _ => return None,
            }
        }
    }

    fn parse_array(&mut self, depth: usize) -> Option<JsonValue> {
        self.pos += 1; // '['
        self.skip_ws();
        let mut items = Vec::new();
        if self.peek() == Some(b']') {
            self.pos += 1;
            return Some(JsonValue::Array(items));
        }
        loop {
            let value = self.parse_value(depth)?;
            items.push(value);
            self.skip_ws();
            match self.peek()? {
                b',' => self.pos += 1,
                b']' => {
                    self.pos += 1;
                    return Some(JsonValue::Array(items));
                }
                _ => return None,
            }
        }
    }

    fn parse_string(&mut self) -> Option<String> {
        if self.peek() != Some(b'"') {
            return None;
        }
        self.pos += 1;
        let mut out = String::new();
        while self.pos < self.bytes.len() {
            let b = self.bytes[self.pos];
            if b == b'"' {
                self.pos += 1;
                return Some(out);
            }
            if b == b'\\' {
                self.pos += 1;
                let esc = *self.bytes.get(self.pos)?;
                self.pos += 1;
                match esc {
                    b'"' => out.push('"'),
                    b'\\' => out.push('\\'),
                    b'/' => out.push('/'),
                    b'b' => out.push('\u{08}'),
                    b'f' => out.push('\u{0C}'),
                    b'n' => out.push('\n'),
                    b'r' => out.push('\r'),
                    b't' => out.push('\t'),
                    b'u' => {
                        let unit = self.parse_hex4()?;
                        if (0xD800..=0xDBFF).contains(&unit) {
                            // High surrogate must be followed by \uXXXX low surrogate.
                            if self.bytes.get(self.pos..self.pos + 2) != Some(b"\\u") {
                                return None;
                            }
                            self.pos += 2;
                            let low = self.parse_hex4()?;
                            if !(0xDC00..=0xDFFF).contains(&low) {
                                return None;
                            }
                            let cp = 0x10000
                                + (((unit as u32 - 0xD800) << 10) | (low as u32 - 0xDC00));
                            out.push(char::from_u32(cp)?);
                        } else {
                            out.push(char::from_u32(unit as u32)?);
                        }
                    }
                    _ => return None,
                }
                continue;
            }
            if b < 0x20 {
                return None;
            }
            let slice = std::str::from_utf8(&self.bytes[self.pos..]).ok()?;
            let ch = slice.chars().next()?;
            out.push(ch);
            self.pos += ch.len_utf8();
        }
        None
    }

    fn parse_hex4(&mut self) -> Option<u16> {
        let slice = self.bytes.get(self.pos..self.pos + 4)?;
        let s = std::str::from_utf8(slice).ok()?;
        let val = u16::from_str_radix(s, 16).ok()?;
        self.pos += 4;
        Some(val)
    }

    fn parse_number(&mut self) -> Option<JsonValue> {
        let start = self.pos;
        if self.peek() == Some(b'-') {
            self.pos += 1;
        }
        match self.peek()? {
            b'0' => self.pos += 1,
            b'1'..=b'9' => {
                while self.pos < self.bytes.len() && self.bytes[self.pos].is_ascii_digit() {
                    self.pos += 1;
                }
            }
            _ => return None,
        }
        let mut is_float = false;
        if self.peek() == Some(b'.') {
            is_float = true;
            self.pos += 1;
            if !self.peek().is_some_and(|b| b.is_ascii_digit()) {
                return None;
            }
            while self.pos < self.bytes.len() && self.bytes[self.pos].is_ascii_digit() {
                self.pos += 1;
            }
        }
        if matches!(self.peek(), Some(b'e' | b'E')) {
            is_float = true;
            self.pos += 1;
            if matches!(self.peek(), Some(b'+' | b'-')) {
                self.pos += 1;
            }
            if !self.peek().is_some_and(|b| b.is_ascii_digit()) {
                return None;
            }
            while self.pos < self.bytes.len() && self.bytes[self.pos].is_ascii_digit() {
                self.pos += 1;
            }
        }
        let raw = std::str::from_utf8(&self.bytes[start..self.pos]).ok()?;
        if is_float {
            raw.parse::<f64>().ok().map(JsonValue::Float)
        } else {
            raw.parse::<i64>().ok().map(JsonValue::Int)
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::{SystemTime, UNIX_EPOCH};

    fn unique_temp_dir(label: &str) -> PathBuf {
        let nanos = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .expect("system clock after epoch")
            .as_nanos();
        let dir = std::env::temp_dir().join(format!(
            "notes-session-{label}-{}-{nanos}",
            std::process::id()
        ));
        fs::create_dir_all(&dir).expect("create temp dir");
        dir
    }

    #[test]
    fn round_trips_full_session_with_special_characters_and_negative_coordinates() {
        let session = SavedSession {
            version: SESSION_VERSION,
            editor_layout_mode: "page".into(),
            active_window_index: Some(0),
            windows: vec![
                SavedWindow {
                    folder_path: Some("/Users/test/My \"Notes\" \\ 📝".into()),
                    tabs: vec![
                        SavedTab {
                            kind: SavedTabKind::Note,
                            path: Some("/Users/test/My \"Notes\" \\ 📝/hello\tworld.md".into()),
                            title: "hello\tworld.md".into(),
                        },
                        SavedTab {
                            kind: SavedTabKind::Empty,
                            path: None,
                            title: "New tab".into(),
                        },
                        SavedTab {
                            kind: SavedTabKind::Untitled,
                            path: None,
                            title: "Untitled".into(),
                        },
                        SavedTab {
                            kind: SavedTabKind::Image,
                            path: Some("/Users/test/pic.png".into()),
                            title: "pic.png".into(),
                        },
                        SavedTab {
                            kind: SavedTabKind::Video,
                            path: Some("/Users/test/clip.mp4".into()),
                            title: "clip.mp4".into(),
                        },
                        SavedTab {
                            kind: SavedTabKind::Canvas,
                            path: Some("/Users/test/board.canvas.json".into()),
                            title: "board.canvas.json".into(),
                        },
                    ],
                    selected_tab_index: Some(3),
                    sidebar_shown: false,
                    geometry: Some(SavedWindowGeometry {
                        x: -1280,
                        y: 42,
                        width: 1024,
                        height: 768,
                    }),
                    panels: SavedWindowPanels {
                        attachments_open: true,
                        attachments_docked: true,
                        search_open: true,
                        search_docked: true,
                        outline_open: true,
                        outline_docked: true,
                        global_search_open: true,
                        global_search_docked: true,
                        right_sidebar_shown: true,
                        active_right_sidebar_panel: "outline".into(),
                        right_sidebar_panel_order: vec![
                            "outline".into(),
                            "globalSearch".into(),
                            "search".into(),
                            "attachments".into(),
                        ],
                        preferred_right_sidebar_width: 312,
                        top_floating_panel: "globalSearch".into(),
                        attachments_float: Some(SavedFloatingRect {
                            x: 120,
                            y: 64,
                            width: 320,
                            height: 440,
                        }),
                        search_float: Some(SavedFloatingPos { x: 240, y: 52 }),
                        outline_float: Some(SavedFloatingRect {
                            x: 80,
                            y: 72,
                            width: 280,
                            height: 400,
                        }),
                        global_search_float: Some(SavedFloatingRect {
                            x: 60,
                            y: 68,
                            width: 340,
                            height: 460,
                        }),
                    },
                },
                SavedWindow {
                    folder_path: None,
                    tabs: vec![],
                    selected_tab_index: None,
                    geometry: None,
                    sidebar_shown: true,
                    panels: SavedWindowPanels::default(),
                },
            ],
        };

        let json = serialize_session(&session);
        let parsed = parse_session(&json).expect("valid serialized session");
        assert_eq!(parsed, session);
    }

    #[test]
    fn rejects_corrupted_or_unknown_version_json() {
        assert_eq!(parse_session(""), None);
        assert_eq!(parse_session("{not valid json"), None);
        assert_eq!(
            parse_session(r#"{"version": 999, "windows": []}"#),
            None
        );
    }

    #[test]
    fn shows_sidebar_for_a_legacy_window_without_saved_visibility() {
        let session =
            parse_session(r#"{"version":1,"windows":[{"tabs":[]}]}"#).expect("legacy session");
        assert!(session.windows[0].sidebar_shown);
    }

    #[test]
    fn defaults_to_page_layout_and_restores_existing_continuous_layout() {
        assert_eq!(SavedSession::default().editor_layout_mode, "page");
        assert_eq!(
            parse_session(r#"{"version": 1, "windows": []}"#)
                .expect("legacy session without editor layout")
                .editor_layout_mode,
            "page"
        );
        assert_eq!(
            parse_session(r#"{"version": 1, "editorLayoutMode": "continuous", "windows": []}"#)
                .expect("session with a saved layout")
                .editor_layout_mode,
            "continuous"
        );
    }

    #[test]
    fn round_trips_single_page_layout() {
        let session = SavedSession {
            editor_layout_mode: "singlePage".into(),
            ..SavedSession::default()
        };
        let parsed = parse_session(&serialize_session(&session)).expect("saved session");
        assert_eq!(resolve_restorable_session(parsed), session);
    }

    #[test]
    fn saves_and_loads_session_atomically() {
        let root = unique_temp_dir("atomic");
        let path = root.join("nested").join("session.json");

        let session = SavedSession {
            version: SESSION_VERSION,
            editor_layout_mode: "continuous".into(),
            active_window_index: Some(0),
            windows: vec![SavedWindow {
                folder_path: Some(root.to_string_lossy().into_owned()),
                tabs: vec![SavedTab {
                    kind: SavedTabKind::Empty,
                    path: None,
                    title: "New tab".into(),
                }],
                selected_tab_index: Some(0),
                geometry: Some(SavedWindowGeometry {
                    x: 100,
                    y: 120,
                    width: 900,
                    height: 600,
                }),
                sidebar_shown: true,
                panels: SavedWindowPanels::default(),
            }],
        };

        save_session_to_path(&path, &session).expect("save session");
        assert_eq!(load_session_from_path(&path), Some(session));

        // Overwriting with an empty session clears previously saved windows.
        let empty = SavedSession::default();
        save_session_to_path(&path, &empty).expect("save empty session");
        assert_eq!(load_session_from_path(&path), Some(empty));

        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn resolves_restorable_session_filtering_missing_paths_and_remapping_indices() {
        let root = unique_temp_dir("resolve");
        let folder_a = root.join("folder-a");
        fs::create_dir_all(&folder_a).unwrap();
        let existing_note = folder_a.join("keep.md");
        let existing_img = folder_a.join("photo.png");
        fs::write(&existing_note, "# Keep").unwrap();
        fs::write(&existing_img, [0u8, 1, 2]).unwrap();
        let missing_note = folder_a.join("deleted.md");
        let missing_folder = root.join("gone-folder");

        let session = SavedSession {
            version: SESSION_VERSION,
            editor_layout_mode: "page".into(),
            active_window_index: Some(2),
            windows: vec![
                // Window 0: missing folder + only missing file -> should be dropped.
                SavedWindow {
                    folder_path: Some(missing_folder.to_string_lossy().into_owned()),
                    tabs: vec![SavedTab {
                        kind: SavedTabKind::Note,
                        path: Some(missing_note.to_string_lossy().into_owned()),
                        title: "deleted.md".into(),
                    }],
                    selected_tab_index: Some(0),
                    geometry: None,
                    sidebar_shown: true,
                    panels: SavedWindowPanels::default(),
                },
                // Window 1: valid folder, 0 tabs (Home selected) -> should survive.
                SavedWindow {
                    folder_path: Some(folder_a.to_string_lossy().into_owned()),
                    tabs: vec![],
                    selected_tab_index: None,
                    sidebar_shown: false,
                    geometry: Some(SavedWindowGeometry {
                        x: 50,
                        y: 60,
                        width: 860,
                        height: 480,
                    }),
                    panels: SavedWindowPanels::default(),
                },
                // Window 2: valid folder, [missing, keep.md, photo.png], selected=2 -> remaps to 1.
                SavedWindow {
                    folder_path: Some(folder_a.to_string_lossy().into_owned()),
                    tabs: vec![
                        SavedTab {
                            kind: SavedTabKind::Note,
                            path: Some(missing_note.to_string_lossy().into_owned()),
                            title: "deleted.md".into(),
                        },
                        SavedTab {
                            kind: SavedTabKind::Note,
                            path: Some(existing_note.to_string_lossy().into_owned()),
                            title: "keep.md".into(),
                        },
                        SavedTab {
                            kind: SavedTabKind::Image,
                            path: Some(existing_img.to_string_lossy().into_owned()),
                            title: "photo.png".into(),
                        },
                    ],
                    selected_tab_index: Some(2),
                    geometry: None,
                    sidebar_shown: true,
                    panels: SavedWindowPanels::default(),
                },
                // Window 3: folderless window with 1 missing + 1 empty tab, selected=0 -> remaps to 0 (empty).
                SavedWindow {
                    folder_path: None,
                    tabs: vec![
                        SavedTab {
                            kind: SavedTabKind::Note,
                            path: Some(missing_note.to_string_lossy().into_owned()),
                            title: "deleted.md".into(),
                        },
                        SavedTab {
                            kind: SavedTabKind::Empty,
                            path: None,
                            title: "New tab".into(),
                        },
                    ],
                    selected_tab_index: Some(0),
                    geometry: None,
                    sidebar_shown: true,
                    panels: SavedWindowPanels::default(),
                },
            ],
        };

        let resolved = resolve_restorable_session(session);
        assert_eq!(resolved.editor_layout_mode, "page");
        assert_eq!(resolved.windows.len(), 3);
        // Original active window index 2 shifted to 1 after window 0 was dropped.
        assert_eq!(resolved.active_window_index, Some(1));

        // Window 0 (formerly 1): valid folder, Home selected.
        assert_eq!(
            resolved.windows[0].folder_path.as_deref(),
            Some(folder_a.to_string_lossy().as_ref())
        );
        assert!(resolved.windows[0].tabs.is_empty());
        assert_eq!(resolved.windows[0].selected_tab_index, None);
        assert!(!resolved.windows[0].sidebar_shown);
        assert!(resolved.windows[1].sidebar_shown);

        // Window 1 (formerly 2): missing tab dropped, selected index 2 -> 1 (photo.png).
        assert_eq!(resolved.windows[1].tabs.len(), 2);
        assert_eq!(resolved.windows[1].tabs[0].title, "keep.md");
        assert_eq!(resolved.windows[1].tabs[1].title, "photo.png");
        assert_eq!(resolved.windows[1].selected_tab_index, Some(1));

        // Window 2 (formerly 3): folderless window kept because Empty tab survived.
        assert_eq!(resolved.windows[2].folder_path, None);
        assert_eq!(resolved.windows[2].tabs.len(), 1);
        assert_eq!(resolved.windows[2].tabs[0].kind, SavedTabKind::Empty);
        assert_eq!(resolved.windows[2].selected_tab_index, Some(0));

        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn round_trips_window_tabs_json() {
        let tabs = SavedWindowTabs {
            tabs: vec![
                SavedTab {
                    kind: SavedTabKind::Empty,
                    path: None,
                    title: "New tab".into(),
                },
                SavedTab {
                    kind: SavedTabKind::Note,
                    path: Some("/tmp/a.md".into()),
                    title: "a.md".into(),
                },
            ],
            selected_tab_index: Some(1),
        };
        let encoded = serialize_window_tabs(&tabs);
        assert_eq!(parse_window_tabs(&encoded), Some(tabs));
    }
}
