//! Window tab stack, navigation history, recent files, and file-identity
//! relocation/trash handling.

use std::{
    fs,
    path::{Path, PathBuf},
};

use crate::{
    session::{SavedTab, SavedTabKind, SavedWindowTabs},
    workspace::{parse_file_display_name, path_to_file_url},
};

pub const MAX_RECENT_FILES: usize = 20;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum TabKind {
    Empty,
    Note,
    Image,
    Video,
    Canvas,
}

impl TabKind {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Empty => "empty",
            Self::Note => "note",
            Self::Image => "image",
            Self::Video => "video",
            Self::Canvas => "canvas",
        }
    }

    pub fn from_file_kind(kind: &str) -> Self {
        if kind.eq_ignore_ascii_case("image") {
            Self::Image
        } else if kind.eq_ignore_ascii_case("video") {
            Self::Video
        } else if kind.eq_ignore_ascii_case("canvas") {
            Self::Canvas
        } else {
            Self::Note
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CloseShortcutAction {
    CloseTab,
    ConfirmCloseWindow,
    CloseWindow,
}

impl CloseShortcutAction {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::CloseTab => "close_tab",
            Self::ConfirmCloseWindow => "confirm_close_window",
            Self::CloseWindow => "close_window",
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct FileIdentity {
    pub url: String,
    pub local_path: Option<PathBuf>,
    pub canonical_key: Option<PathBuf>,
}

impl FileIdentity {
    pub fn from_path(path: PathBuf) -> Self {
        let url = path_to_file_url(&path)
            .unwrap_or_else(|| format!("file://{}", path.to_string_lossy()));
        let canonical_key = canonical_path_key(&path);
        Self {
            url,
            local_path: Some(path),
            canonical_key: Some(canonical_key),
        }
    }

    pub fn matches(&self, other: &Self) -> bool {
        match (&self.canonical_key, &other.canonical_key) {
            (Some(a), Some(b)) => a == b,
            _ => !self.url.is_empty() && self.url == other.url,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TabRecord {
    pub id: i32,
    pub kind: TabKind,
    pub title: String,
    pub file: Option<FileIdentity>,
    pub modified: bool,
    /// This tab's own back/forward list (see [`TabNavigation`]).
    pub navigation: TabNavigation,
}

/// A tab's own history, like a browser tab's: the files it showed before the
/// current one (`back`, oldest first) and the ones left by going back
/// (`forward`, the next one last). Opening a file in the tab with
/// [`WindowTabs::open_file_in_selected_tab`] adds to it; the window-wide
/// [`NavigationHistory`] (desktop's back/forward across tabs) is separate.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct TabNavigation {
    pub back: Vec<FileLocation>,
    pub forward: Vec<FileLocation>,
}

impl TabNavigation {
    fn entries_mut(&mut self) -> impl Iterator<Item = &mut FileLocation> {
        self.back.iter_mut().chain(self.forward.iter_mut())
    }
}

impl TabRecord {
    pub fn display_parts(&self) -> (&str, &str, String) {
        if self.file.is_some() {
            let display = parse_file_display_name(&self.title);
            (
                display.base_name,
                display.visible_extension,
                display.display_title(),
            )
        } else {
            (self.title.as_str(), "", self.title.clone())
        }
    }

    pub fn file_location(&self) -> Option<FileLocation> {
        Some(FileLocation {
            identity: self.file.clone()?,
            name: self.title.clone(),
            kind: self.kind,
        })
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct FileLocation {
    pub identity: FileIdentity,
    pub name: String,
    pub kind: TabKind,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum HistoryLocation {
    Home,
    Tab(i32),
    File(FileLocation),
}

impl HistoryLocation {
    pub fn matches(&self, other: &Self) -> bool {
        match (self, other) {
            (Self::File(a), Self::File(b)) => a.identity.matches(&b.identity),
            _ => self == other,
        }
    }

    pub fn file_mut(&mut self) -> Option<&mut FileLocation> {
        match self {
            Self::File(file) => Some(file),
            _ => None,
        }
    }
}

#[derive(Debug, Default)]
pub struct NavigationHistory {
    pub back: Vec<HistoryLocation>,
    pub forward: Vec<HistoryLocation>,
}

impl NavigationHistory {
    pub fn entries(&self, forward: bool) -> impl Iterator<Item = &HistoryLocation> {
        let stack = if forward { &self.forward } else { &self.back };
        stack.iter().rev()
    }

    pub fn entries_mut(&mut self) -> impl Iterator<Item = &mut HistoryLocation> {
        self.back.iter_mut().chain(&mut self.forward)
    }

    pub fn visit(&mut self, previous: HistoryLocation) {
        self.back.push(previous);
        self.forward.clear();
    }

    pub fn retain(&mut self, mut keep: impl FnMut(&HistoryLocation) -> bool) {
        self.back.retain(&mut keep);
        self.forward.retain(keep);
    }

    pub fn normalize(&mut self, current: &HistoryLocation) {
        for stack in [&mut self.back, &mut self.forward] {
            stack.dedup_by(|a, b| a.matches(b));
            if stack.last().is_some_and(|entry| entry.matches(current)) {
                stack.pop();
            }
        }
    }

    pub fn jump(
        &mut self,
        current: HistoryLocation,
        forward: bool,
        index: usize,
    ) -> Option<HistoryLocation> {
        let (from, to) = if forward {
            (&mut self.forward, &mut self.back)
        } else {
            (&mut self.back, &mut self.forward)
        };
        let target = from.len().checked_sub(index)?.checked_sub(1)?;
        to.push(current);
        to.extend(from.drain(target + 1..).rev());
        from.pop()
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct OpenFileTabResult {
    pub tab_id: i32,
    pub reused_existing: bool,
    pub replaced_empty: bool,
    pub created_new: bool,
    pub kind: TabKind,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CloseTabResult {
    pub closed: bool,
    pub selected_tab_id: i32,
    pub is_home_selected: bool,
}

#[derive(Debug)]
pub struct WindowTabs {
    next_id: i32,
    pub tabs: Vec<TabRecord>,
    pub is_home_selected: bool,
    pub selected_tab_id: i32,
    pub recent_files: Vec<FileLocation>,
    pub history: NavigationHistory,
}

impl Default for WindowTabs {
    fn default() -> Self {
        Self {
            next_id: 0,
            tabs: Vec::new(),
            is_home_selected: true,
            selected_tab_id: 0,
            recent_files: Vec::new(),
            history: NavigationHistory::default(),
        }
    }
}

impl WindowTabs {
    fn allocate_id(&mut self) -> i32 {
        self.next_id += 1;
        self.next_id
    }

    pub fn open_empty_tab(&mut self) -> i32 {
        let id = self.allocate_id();
        self.tabs.push(TabRecord {
            id,
            kind: TabKind::Empty,
            title: "New tab".into(),
            file: None,
            modified: false,
            navigation: TabNavigation::default(),
        });
        self.visit_tab(id);
        id
    }

    pub fn open_untitled_tab(&mut self, title: &str) -> i32 {
        let id = self.allocate_id();
        let trimmed = title.trim();
        self.tabs.push(TabRecord {
            id,
            kind: TabKind::Note,
            title: if trimmed.is_empty() {
                "Untitled".into()
            } else {
                trimmed.into()
            },
            file: None,
            modified: false,
            navigation: TabNavigation::default(),
        });
        self.visit_tab(id);
        id
    }

    pub fn open_file_tab(
        &mut self,
        identity: FileIdentity,
        file_name: &str,
        kind: TabKind,
    ) -> OpenFileTabResult {
        self.open_file_tab_with_options(identity, file_name, kind, true)
    }

    pub fn append_file_tab(
        &mut self,
        identity: FileIdentity,
        file_name: &str,
        kind: TabKind,
    ) -> OpenFileTabResult {
        self.open_file_tab_with_options(identity, file_name, kind, false)
    }

    fn open_file_tab_with_options(
        &mut self,
        identity: FileIdentity,
        file_name: &str,
        kind: TabKind,
        replace_empty: bool,
    ) -> OpenFileTabResult {
        let kind = if kind == TabKind::Empty {
            TabKind::Note
        } else {
            kind
        };
        let title = if file_name.trim().is_empty() {
            "Untitled".to_string()
        } else {
            file_name.to_string()
        };

        self.record_recent_file(identity.clone(), title.clone(), kind);

        if let Some(existing) = self
            .tabs
            .iter_mut()
            .find(|tab| tab.file.as_ref().is_some_and(|f| f.matches(&identity)))
        {
            existing.title = title;
            existing.file = Some(identity);
            let existing_id = existing.id;
            let existing_kind = existing.kind;
            self.visit_tab(existing_id);
            return OpenFileTabResult {
                tab_id: existing_id,
                reused_existing: true,
                replaced_empty: false,
                created_new: false,
                kind: existing_kind,
            };
        }

        if replace_empty {
            let empty_index = self
                .tabs
                .iter()
                .position(|tab| tab.id == self.selected_tab_id && tab.kind == TabKind::Empty)
                .or_else(|| self.tabs.iter().position(|tab| tab.kind == TabKind::Empty));

            if let Some(index) = empty_index {
                let tab = &mut self.tabs[index];
                tab.kind = kind;
                tab.title = title;
                tab.file = Some(identity);
                tab.modified = false;
                let tab_id = tab.id;
                self.update_history_location(tab_id);
                if self.selected_tab_id == tab_id {
                    self.history.forward.clear();
                }
                self.visit_tab(tab_id);
                return OpenFileTabResult {
                    tab_id,
                    reused_existing: false,
                    replaced_empty: true,
                    created_new: false,
                    kind,
                };
            }
        }

        let id = self.add_file_tab(FileLocation {
            identity,
            name: title,
            kind,
        });
        self.visit_tab(id);
        OpenFileTabResult {
            tab_id: id,
            reused_existing: false,
            replaced_empty: false,
            created_new: true,
            kind,
        }
    }

    /// Opens a file in the selected tab, the way following a link replaces the
    /// page in a browser tab. A file that is already open in a tab selects that
    /// tab instead, and with no tab selected (Home) the file gets a new tab.
    /// The file the tab showed before goes on the tab's own back list (and the
    /// window history), and its forward list is cleared.
    pub fn open_file_in_selected_tab(
        &mut self,
        identity: FileIdentity,
        file_name: &str,
        kind: TabKind,
    ) -> OpenFileTabResult {
        let selected_index = self
            .selected_tab()
            .map(|tab| tab.id)
            .and_then(|id| self.tabs.iter().position(|tab| tab.id == id));
        let (Some(index), None) = (selected_index, self.find_tab_id_by_identity(&identity)) else {
            return self.open_file_tab(identity, file_name, kind);
        };

        let kind = if kind == TabKind::Empty {
            TabKind::Note
        } else {
            kind
        };
        let title = if file_name.trim().is_empty() {
            "Untitled".to_string()
        } else {
            file_name.to_string()
        };
        self.record_recent_file(identity.clone(), title.clone(), kind);
        self.history.visit(self.current_location());

        let tab = &mut self.tabs[index];
        let replaced_empty = tab.kind == TabKind::Empty;
        if let Some(previous) = tab.file_location() {
            tab.navigation.back.push(previous);
        }
        tab.navigation.forward.clear();
        tab.kind = kind;
        tab.title = title;
        tab.file = Some(identity);
        tab.modified = false;
        let tab_id = tab.id;
        self.history.normalize(&self.current_location());

        OpenFileTabResult {
            tab_id,
            reused_existing: false,
            replaced_empty,
            created_new: false,
            kind,
        }
    }

    /// Moves tab `tab_id` `steps` files back in its own history. Returns false
    /// (and changes nothing) when the tab has fewer files to go back to.
    pub fn go_back_in_tab(&mut self, tab_id: i32, steps: usize) -> bool {
        self.step_tab_navigation(tab_id, steps, false)
    }

    /// Moves tab `tab_id` `steps` files forward in its own history.
    pub fn go_forward_in_tab(&mut self, tab_id: i32, steps: usize) -> bool {
        self.step_tab_navigation(tab_id, steps, true)
    }

    /// Takes tab `tab_id` back past its first file, to where it started: an
    /// empty tab, which iOS shows as the Files list (like going back to a
    /// browser tab's start page). Its files go on the forward list, so Forward
    /// reopens them. Returns false when the tab has no file to leave.
    pub fn return_tab_to_start(&mut self, tab_id: i32) -> bool {
        let Some(tab) = self.tabs.iter_mut().find(|tab| tab.id == tab_id) else {
            return false;
        };
        let Some(current) = tab.file_location() else {
            return false;
        };
        let navigation = &mut tab.navigation;
        navigation.forward.push(current);
        navigation.forward.extend(navigation.back.drain(..).rev());
        tab.kind = TabKind::Empty;
        tab.title = "New tab".into();
        tab.file = None;
        tab.modified = false;
        true
    }

    fn step_tab_navigation(&mut self, tab_id: i32, steps: usize, forward: bool) -> bool {
        let Some(tab) = self.tabs.iter_mut().find(|tab| tab.id == tab_id) else {
            return false;
        };
        let available = if forward {
            tab.navigation.forward.len()
        } else {
            tab.navigation.back.len()
        };
        // An empty tab that went back to its start can only go forward.
        let at_start = tab.file.is_none() && tab.kind == TabKind::Empty;
        if steps == 0 || available < steps || (tab.file.is_none() && !(forward && at_start)) {
            return false;
        }
        for _ in 0..steps {
            let Some(target) = (if forward {
                tab.navigation.forward.pop()
            } else {
                tab.navigation.back.pop()
            }) else {
                break;
            };
            if let Some(current) = tab.file_location() {
                if forward {
                    tab.navigation.back.push(current);
                } else {
                    tab.navigation.forward.push(current);
                }
            }
            tab.kind = target.kind;
            tab.title = target.name;
            tab.file = Some(target.identity);
            tab.modified = false;
        }
        if let Some(location) = tab.file_location() {
            self.record_recent_file(location.identity, location.name, location.kind);
        }
        true
    }

    /// Rebuilds tabs from a Space's saved tabs (file-backed tabs only), selecting
    /// the saved selection or Home. Recent files start with the restored tabs.
    pub fn from_saved(saved: &SavedWindowTabs) -> Self {
        let mut tabs = Self::default();
        let mut selected = 0;
        for (index, entry) in saved.tabs.iter().enumerate() {
            let Some(path) = entry.path.as_deref().filter(|_| entry.kind.is_file_backed()) else {
                continue;
            };
            let kind = match entry.kind {
                SavedTabKind::Image => TabKind::Image,
                SavedTabKind::Video => TabKind::Video,
                SavedTabKind::Canvas => TabKind::Canvas,
                _ => TabKind::Note,
            };
            let identity = FileIdentity::from_path(PathBuf::from(path));
            if tabs.find_tab_id_by_identity(&identity).is_some() {
                continue;
            }
            let name = if entry.title.trim().is_empty() {
                Path::new(path)
                    .file_name()
                    .map(|name| name.to_string_lossy().into_owned())
                    .unwrap_or_else(|| "Untitled".into())
            } else {
                entry.title.clone()
            };
            let id = tabs.add_file_tab(FileLocation {
                identity,
                name,
                kind,
            });
            if saved.selected_tab_index == Some(index) || selected == 0 {
                selected = id;
            }
        }
        if saved.selected_tab_index.is_none() {
            selected = 0;
        }
        tabs.select_location(selected);
        tabs.recent_files = tabs
            .tabs
            .iter()
            .rev()
            .filter_map(TabRecord::file_location)
            .collect();
        tabs
    }

    fn add_file_tab(&mut self, file: FileLocation) -> i32 {
        let id = self.allocate_id();
        self.tabs.push(TabRecord {
            id,
            kind: file.kind,
            title: file.name,
            file: Some(file.identity),
            modified: false,
            navigation: TabNavigation::default(),
        });
        id
    }

    pub fn current_location(&self) -> HistoryLocation {
        self.selected_tab().map_or(HistoryLocation::Home, |tab| {
            tab.file_location()
                .map_or(HistoryLocation::Tab(tab.id), HistoryLocation::File)
        })
    }

    fn update_history_location(&mut self, tab_id: i32) {
        let Some(location) = self.tab_by_id(tab_id).and_then(TabRecord::file_location) else {
            return;
        };
        for entry in self.history.entries_mut() {
            if *entry == HistoryLocation::Tab(tab_id) {
                *entry = HistoryLocation::File(location.clone());
            }
        }
        self.history.normalize(&self.current_location());
    }

    fn select_location(&mut self, tab_id: i32) {
        self.is_home_selected = tab_id == 0;
        self.selected_tab_id = tab_id;
    }

    fn visit_tab(&mut self, tab_id: i32) {
        if self.selected_tab_id != tab_id {
            self.history.visit(self.current_location());
            self.select_location(tab_id);
        }
    }

    pub fn jump_to_history_entry(&mut self, forward: bool, index: usize) -> Option<i32> {
        let current = self.current_location();
        let location = self.history.jump(current, forward, index)?;
        let tab_id = match location {
            HistoryLocation::Home => 0,
            HistoryLocation::Tab(id) => id,
            HistoryLocation::File(file) => {
                self.record_recent_file(file.identity.clone(), file.name.clone(), file.kind);
                self.find_tab_id_by_identity(&file.identity)
                    .unwrap_or_else(|| self.add_file_tab(file))
            }
        };
        self.select_location(tab_id);
        Some(tab_id)
    }

    pub fn to_saved_window_tabs(&self) -> SavedWindowTabs {
        let mut saved_tabs = Vec::with_capacity(self.tabs.len());
        let mut surviving_orig_indices = Vec::with_capacity(self.tabs.len());
        let selected_orig_index = if self.is_home_selected || self.selected_tab_id <= 0 {
            None
        } else {
            self.tabs
                .iter()
                .position(|tab| tab.id == self.selected_tab_id)
        };

        for (orig_idx, tab) in self.tabs.iter().enumerate() {
            let entry = match tab.kind {
                TabKind::Empty => Some(SavedTab {
                    kind: SavedTabKind::Empty,
                    path: None,
                    title: tab.title.clone(),
                }),
                TabKind::Note => match tab.file.as_ref() {
                    Some(identity) => identity
                        .local_path
                        .as_ref()
                        .or(identity.canonical_key.as_ref())
                        .and_then(|p| p.to_str())
                        .map(|path_str| SavedTab {
                            kind: SavedTabKind::Note,
                            path: Some(path_str.to_string()),
                            title: tab.title.clone(),
                        }),
                    None => {
                        if tab.modified {
                            None
                        } else {
                            Some(SavedTab {
                                kind: SavedTabKind::Untitled,
                                path: None,
                                title: tab.title.clone(),
                            })
                        }
                    }
                },
                TabKind::Image | TabKind::Video | TabKind::Canvas => tab
                    .file
                    .as_ref()
                    .and_then(|id| id.local_path.as_ref().or(id.canonical_key.as_ref()))
                    .and_then(|p| p.to_str())
                    .map(|path_str| SavedTab {
                        kind: match tab.kind {
                            TabKind::Image => SavedTabKind::Image,
                            TabKind::Video => SavedTabKind::Video,
                            _ => SavedTabKind::Canvas,
                        },
                        path: Some(path_str.to_string()),
                        title: tab.title.clone(),
                    }),
            };

            if let Some(saved) = entry {
                saved_tabs.push(saved);
                surviving_orig_indices.push(orig_idx);
            }
        }

        let selected_tab_index = selected_orig_index.and_then(|orig| {
            if surviving_orig_indices.is_empty() {
                return None;
            }
            if let Some(exact) = surviving_orig_indices.iter().position(|&i| i == orig) {
                return Some(exact);
            }
            if let Some(prev) = surviving_orig_indices.iter().rposition(|&i| i < orig) {
                return Some(prev);
            }
            Some(0)
        });

        SavedWindowTabs {
            tabs: saved_tabs,
            selected_tab_index,
        }
    }

    pub fn convert_empty_tab_to_untitled(&mut self, tab_id: i32, title: &str) -> bool {
        let Some(tab) = self
            .tabs
            .iter_mut()
            .find(|tab| tab.id == tab_id && tab.kind == TabKind::Empty)
        else {
            return false;
        };
        let trimmed = title.trim();
        tab.kind = TabKind::Note;
        tab.title = if trimmed.is_empty() {
            "Untitled".into()
        } else {
            trimmed.into()
        };
        tab.file = None;
        tab.modified = false;
        self.visit_tab(tab_id);
        true
    }

    pub fn select_home(&mut self) {
        self.visit_tab(0);
    }

    pub fn select_tab(&mut self, tab_id: i32) -> bool {
        if !self.tabs.iter().any(|tab| tab.id == tab_id) {
            return false;
        }
        self.visit_tab(tab_id);
        true
    }

    pub fn close_tab(&mut self, tab_id: i32) -> CloseTabResult {
        let Some(index) = self.tabs.iter().position(|tab| tab.id == tab_id) else {
            return CloseTabResult {
                closed: false,
                selected_tab_id: self.selected_tab_id,
                is_home_selected: self.is_home_selected,
            };
        };

        if self.selected_tab_id == tab_id {
            let next_tab_id = if index > 0 {
                self.tabs[index - 1].id
            } else {
                self.tabs.get(1).map_or(0, |tab| tab.id)
            };
            self.history.back.push(self.current_location());
            self.select_location(next_tab_id);
        }

        self.tabs.remove(index);
        self.history
            .retain(|entry| *entry != HistoryLocation::Tab(tab_id));
        self.history.normalize(&self.current_location());

        CloseTabResult {
            closed: true,
            selected_tab_id: self.selected_tab_id,
            is_home_selected: self.is_home_selected,
        }
    }

    pub fn update_tab(
        &mut self,
        tab_id: i32,
        title: &str,
        file: Option<FileIdentity>,
        modified: bool,
    ) -> bool {
        let Some(tab) = self.tabs.iter_mut().find(|tab| tab.id == tab_id) else {
            return false;
        };
        let trimmed = title.trim();
        let next_title = if !trimmed.is_empty() {
            trimmed.to_string()
        } else if tab.kind == TabKind::Empty {
            "New tab".to_string()
        } else {
            "Untitled".to_string()
        };
        let gained_file = tab.file.is_none() && file.is_some();
        let tab_kind = tab.kind;
        tab.title = next_title.clone();
        tab.file = file.clone();
        tab.modified = modified;
        if gained_file {
            self.update_history_location(tab_id);
        }
        if let Some(identity) = file {
            if tab_kind != TabKind::Empty {
                self.record_recent_file(identity, next_title, tab_kind);
            }
        }
        true
    }

    pub fn set_tab_modified(&mut self, tab_id: i32, modified: bool) -> bool {
        let Some(tab) = self.tabs.iter_mut().find(|tab| tab.id == tab_id) else {
            return false;
        };
        if tab.modified == modified {
            return false;
        }
        tab.modified = modified;
        true
    }

    pub fn move_tab(&mut self, from_index: usize, to_index: usize) -> bool {
        if from_index >= self.tabs.len() || to_index >= self.tabs.len() || from_index == to_index {
            return false;
        }
        let tab = self.tabs.remove(from_index);
        self.tabs.insert(to_index, tab);
        true
    }

    pub fn insert_transferred_tab(&mut self, mut tab: TabRecord, index: usize) -> Option<i32> {
        if let Some(file) = &tab.file {
            if self.find_tab_id_by_identity(file).is_some() {
                return None;
            }
            self.record_recent_file(file.clone(), tab.title.clone(), tab.kind);
        }

        tab.id = self.allocate_id();
        let id = tab.id;
        self.tabs.insert(index.min(self.tabs.len()), tab);
        self.select_tab(id);
        Some(id)
    }

    pub fn switch_to_shortcut_index(&mut self, index: i32) {
        if index <= 0 || self.tabs.is_empty() {
            self.select_home();
            return;
        }
        let array_index = (index - 1) as usize;
        let target = if array_index < self.tabs.len() {
            self.tabs[array_index].id
        } else {
            self.tabs[self.tabs.len() - 1].id
        };
        self.select_tab(target);
    }

    pub fn switch_to_previous_tab(&mut self) {
        if self.tabs.is_empty() {
            return;
        }
        if self.is_home_selected {
            let last_id = self.tabs[self.tabs.len() - 1].id;
            self.select_tab(last_id);
            return;
        }
        let Some(current_index) = self
            .tabs
            .iter()
            .position(|tab| tab.id == self.selected_tab_id)
        else {
            let last_id = self.tabs[self.tabs.len() - 1].id;
            self.select_tab(last_id);
            return;
        };
        if current_index > 0 {
            let prev_id = self.tabs[current_index - 1].id;
            self.select_tab(prev_id);
        } else {
            self.select_home();
        }
    }

    pub fn switch_to_next_tab(&mut self) {
        if self.tabs.is_empty() {
            return;
        }
        if self.is_home_selected {
            let first_id = self.tabs[0].id;
            self.select_tab(first_id);
            return;
        }
        let Some(current_index) = self
            .tabs
            .iter()
            .position(|tab| tab.id == self.selected_tab_id)
        else {
            let first_id = self.tabs[0].id;
            self.select_tab(first_id);
            return;
        };
        if current_index + 1 < self.tabs.len() {
            let next_id = self.tabs[current_index + 1].id;
            self.select_tab(next_id);
        } else {
            self.select_home();
        }
    }

    pub fn close_shortcut_action(&self) -> CloseShortcutAction {
        if !self.is_home_selected && self.selected_tab_id > 0 {
            CloseShortcutAction::CloseTab
        } else if !self.tabs.is_empty() {
            CloseShortcutAction::ConfirmCloseWindow
        } else {
            CloseShortcutAction::CloseWindow
        }
    }

    pub fn find_tab_id_by_identity(&self, identity: &FileIdentity) -> Option<i32> {
        self.tabs
            .iter()
            .find(|tab| tab.file.as_ref().is_some_and(|f| f.matches(identity)))
            .map(|tab| tab.id)
    }

    pub fn tab_by_id(&self, tab_id: i32) -> Option<&TabRecord> {
        self.tabs.iter().find(|tab| tab.id == tab_id)
    }

    pub fn selected_tab(&self) -> Option<&TabRecord> {
        if self.is_home_selected || self.selected_tab_id <= 0 {
            return None;
        }
        self.tab_by_id(self.selected_tab_id)
    }

    pub fn modified_tab_ids(&self) -> Vec<i32> {
        self.tabs
            .iter()
            .filter(|tab| tab.modified)
            .map(|tab| tab.id)
            .collect()
    }

    pub fn has_modified_tabs(&self) -> bool {
        self.tabs.iter().any(|tab| tab.modified)
    }

    pub fn other_tab_ids(&self, keep_tab_id: i32) -> Vec<i32> {
        self.tabs
            .iter()
            .filter(|tab| tab.id != keep_tab_id)
            .map(|tab| tab.id)
            .collect()
    }

    pub fn all_tab_ids(&self) -> Vec<i32> {
        self.tabs.iter().map(|tab| tab.id).collect()
    }

    pub fn record_recent_file(&mut self, identity: FileIdentity, name: String, kind: TabKind) {
        if identity.url.is_empty() {
            return;
        }
        self.recent_files
            .retain(|entry| !entry.identity.matches(&identity));
        self.recent_files.insert(
            0,
            FileLocation {
                identity,
                name,
                kind,
            },
        );
        if self.recent_files.len() > MAX_RECENT_FILES {
            self.recent_files.truncate(MAX_RECENT_FILES);
        }
    }

    pub fn relocate_file(
        &mut self,
        old_identity: &FileIdentity,
        new_identity: FileIdentity,
        new_title: &str,
    ) -> Option<TabRecord> {
        let trimmed = new_title.trim();
        let resolved_title = if trimmed.is_empty() {
            "Untitled".to_string()
        } else {
            trimmed.to_string()
        };

        for entry in self
            .recent_files
            .iter_mut()
            .chain(
                self.history
                    .entries_mut()
                    .filter_map(HistoryLocation::file_mut),
            )
            .chain(self.tabs.iter_mut().flat_map(|tab| tab.navigation.entries_mut()))
        {
            if entry.identity.matches(old_identity) {
                entry.identity = new_identity.clone();
                entry.name = resolved_title.clone();
            }
        }

        let tab = self
            .tabs
            .iter_mut()
            .find(|tab| tab.file.as_ref().is_some_and(|f| f.matches(old_identity)))?;
        tab.file = Some(new_identity);
        tab.title = resolved_title;
        Some(tab.clone())
    }

    pub fn relocate_folder<F>(
        &mut self,
        old_folder_key: &Path,
        new_folder: &Path,
        new_folder_key: &Path,
        format_url: F,
    ) -> Vec<&TabRecord>
    where
        F: Fn(&Path) -> Option<String>,
    {
        let mut updated = Vec::new();

        for entry in self
            .recent_files
            .iter_mut()
            .chain(
                self.history
                    .entries_mut()
                    .filter_map(HistoryLocation::file_mut),
            )
            .chain(self.tabs.iter_mut().flat_map(|tab| tab.navigation.entries_mut()))
        {
            if let Some(new_id) = relocate_identity_in_folder(
                &entry.identity,
                old_folder_key,
                new_folder,
                new_folder_key,
                &format_url,
            ) {
                entry.identity = new_id;
            }
        }

        for tab in &mut self.tabs {
            let Some(ref current) = tab.file else {
                continue;
            };
            if let Some(new_id) = relocate_identity_in_folder(
                current,
                old_folder_key,
                new_folder,
                new_folder_key,
                &format_url,
            ) {
                tab.file = Some(new_id);
                updated.push(&*tab);
            }
        }

        updated
    }

    pub fn handle_item_trashed(
        &mut self,
        target_identity: &FileIdentity,
        target_folder_key: Option<&Path>,
        is_dir: bool,
    ) -> Vec<i32> {
        let matches_target = |identity: &FileIdentity| -> bool {
            if !is_dir {
                return identity.matches(target_identity);
            }
            let Some(folder_key) = target_folder_key else {
                return false;
            };
            identity
                .canonical_key
                .as_ref()
                .is_some_and(|key| key == folder_key || key.starts_with(folder_key))
        };

        let affected: Vec<i32> = self
            .tabs
            .iter()
            .filter(|tab| tab.file.as_ref().is_some_and(&matches_target))
            .map(|tab| tab.id)
            .collect();
        for &tab_id in &affected {
            self.close_tab(tab_id);
        }

        self.recent_files
            .retain(|entry| !matches_target(&entry.identity));
        for tab in &mut self.tabs {
            tab.navigation
                .back
                .retain(|entry| !matches_target(&entry.identity));
            tab.navigation
                .forward
                .retain(|entry| !matches_target(&entry.identity));
        }
        self.history.retain(|entry| match entry {
            HistoryLocation::File(file) => !matches_target(&file.identity),
            _ => true,
        });
        self.history.normalize(&self.current_location());
        affected
    }
}

pub fn relocate_identity_in_folder<F>(
    identity: &FileIdentity,
    old_folder_key: &Path,
    new_folder: &Path,
    new_folder_key: &Path,
    format_url: &F,
) -> Option<FileIdentity>
where
    F: Fn(&Path) -> Option<String>,
{
    let key = identity.canonical_key.as_ref()?;
    let rel = key.strip_prefix(old_folder_key).ok()?;
    let next_path = new_folder.join(rel);
    let next_key = new_folder_key.join(rel);
    let next_url = format_url(&next_path)
        .or_else(|| path_to_file_url(&next_path))
        .unwrap_or_else(|| format!("file://{}", next_path.to_string_lossy()));
    Some(FileIdentity {
        url: next_url,
        local_path: Some(next_path),
        canonical_key: Some(next_key),
    })
}

pub fn canonical_path_key(path: &Path) -> PathBuf {
    if let Ok(canon) = fs::canonicalize(path) {
        return canon;
    }
    let mut missing_components = Vec::new();
    let mut cursor = path;
    while let Some(name) = cursor.file_name() {
        missing_components.push(name.to_os_string());
        let Some(parent) = cursor.parent() else {
            break;
        };
        if let Ok(mut resolved) = fs::canonicalize(parent) {
            for component in missing_components.into_iter().rev() {
                resolved.push(component);
            }
            return resolved;
        }
        cursor = parent;
    }
    path.to_path_buf()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn file(path: &str) -> FileIdentity {
        FileIdentity {
            url: format!("file://{path}"),
            local_path: Some(PathBuf::from(path)),
            canonical_key: Some(PathBuf::from(path)),
        }
    }

    #[test]
    fn starts_on_home_and_opens_and_closes_tabs_with_history() {
        let mut tabs = WindowTabs::default();
        assert!(tabs.is_home_selected);
        assert_eq!(tabs.close_shortcut_action(), CloseShortcutAction::CloseWindow);

        let t1 = tabs.open_empty_tab();
        assert!(!tabs.is_home_selected);
        assert_eq!(tabs.selected_tab_id, t1);
        assert_eq!(tabs.close_shortcut_action(), CloseShortcutAction::CloseTab);

        let opened = tabs.open_file_tab(file("/notes/Plan.md"), "Plan.md", TabKind::Note);
        assert!(opened.replaced_empty);
        assert_eq!(opened.tab_id, t1);

        let reopened = tabs.open_file_tab(file("/notes/Plan.md"), "Plan.md", TabKind::Note);
        assert!(reopened.reused_existing);
        assert_eq!(reopened.tab_id, t1);

        let t2 = tabs
            .open_file_tab(file("/notes/Board.canvas.json"), "Board.canvas.json", TabKind::Canvas)
            .tab_id;
        assert_eq!(tabs.selected_tab_id, t2);
        assert_eq!(tabs.jump_to_history_entry(false, 0), Some(t1));
        assert_eq!(tabs.jump_to_history_entry(true, 0), Some(t2));

        let closed = tabs.close_tab(t2);
        assert!(closed.closed);
        assert_eq!(closed.selected_tab_id, t1);
    }

    #[test]
    fn relocates_and_trashes_tabs_and_recents() {
        let mut tabs = WindowTabs::default();
        let t1 = tabs
            .open_file_tab(file("/ws/Dir/a.md"), "a.md", TabKind::Note)
            .tab_id;
        let updated = tabs.relocate_folder(
            Path::new("/ws/Dir"),
            Path::new("/ws/Archive"),
            Path::new("/ws/Archive"),
            path_to_file_url,
        );
        assert_eq!(updated.len(), 1);
        assert_eq!(
            tabs.tab_by_id(t1).unwrap().file.as_ref().unwrap().local_path,
            Some(PathBuf::from("/ws/Archive/a.md"))
        );

        let affected = tabs.handle_item_trashed(
            &file("/ws/Archive"),
            Some(Path::new("/ws/Archive")),
            true,
        );
        assert_eq!(affected, vec![t1]);
        assert!(tabs.tabs.is_empty());
        assert!(tabs.recent_files.is_empty());
    }

    #[test]
    fn open_in_selected_tab_replaces_the_file_and_keeps_one_tab_per_file() {
        let mut tabs = WindowTabs::default();

        // Home: the file gets a new tab.
        let first = tabs.open_file_in_selected_tab(file("/ws/a.md"), "a.md", TabKind::Note);
        assert!(first.created_new);
        assert_eq!(tabs.tabs.len(), 1);

        // A tab is selected: the next file replaces it.
        let second = tabs.open_file_in_selected_tab(file("/ws/b.md"), "b.md", TabKind::Note);
        assert_eq!(second.tab_id, first.tab_id);
        assert!(!second.created_new && !second.reused_existing);
        assert_eq!(tabs.tabs.len(), 1);
        assert_eq!(tabs.selected_tab().unwrap().title, "b.md");
        assert_eq!(tabs.recent_files[0].name, "b.md");
        assert_eq!(tabs.recent_files[1].name, "a.md");
        // The replaced file is still in history.
        assert!(matches!(
            tabs.history.back.last(),
            Some(HistoryLocation::File(location)) if location.name == "a.md"
        ));

        // A file that is open in another tab selects that tab.
        let other = tabs.append_file_tab(file("/ws/c.md"), "c.md", TabKind::Note).tab_id;
        let again = tabs.open_file_in_selected_tab(file("/ws/b.md"), "b.md", TabKind::Note);
        assert!(again.reused_existing);
        assert_eq!(again.tab_id, first.tab_id);
        assert_eq!(tabs.tabs.len(), 2);
        assert_ne!(tabs.selected_tab_id, other);

        // An empty selected tab is filled.
        let empty = tabs.open_empty_tab();
        let filled = tabs.open_file_in_selected_tab(file("/ws/d.png"), "d.png", TabKind::Image);
        assert_eq!(filled.tab_id, empty);
        assert!(filled.replaced_empty);
        assert_eq!(tabs.tab_by_id(empty).unwrap().kind, TabKind::Image);
    }

    #[test]
    fn each_tab_has_its_own_back_and_forward_history() {
        let mut tabs = WindowTabs::default();
        let first = tabs
            .open_file_in_selected_tab(file("/ws/a.md"), "a.md", TabKind::Note)
            .tab_id;
        tabs.open_file_in_selected_tab(file("/ws/b.md"), "b.md", TabKind::Note);
        tabs.open_file_in_selected_tab(file("/ws/c.png"), "c.png", TabKind::Image);
        let names = |tabs: &WindowTabs, id: i32| -> (Vec<String>, String, Vec<String>) {
            let tab = tabs.tab_by_id(id).unwrap();
            (
                tab.navigation.back.iter().map(|l| l.name.clone()).collect(),
                tab.title.clone(),
                tab.navigation.forward.iter().map(|l| l.name.clone()).collect(),
            )
        };
        assert_eq!(names(&tabs, first), (vec!["a.md".into(), "b.md".into()], "c.png".into(), vec![]));

        // A second tab keeps its own, separate history.
        let second = tabs.append_file_tab(file("/ws/x.md"), "x.md", TabKind::Note).tab_id;
        tabs.open_file_in_selected_tab(file("/ws/y.md"), "y.md", TabKind::Note);
        assert_eq!(names(&tabs, second), (vec!["x.md".into()], "y.md".into(), vec![]));
        assert_eq!(names(&tabs, first).0.len(), 2);

        // Back two steps in the first tab, then forward one.
        assert!(tabs.go_back_in_tab(first, 2));
        assert_eq!(names(&tabs, first), (vec![], "a.md".into(), vec!["c.png".into(), "b.md".into()]));
        assert_eq!(tabs.tab_by_id(first).unwrap().kind, TabKind::Note);
        assert!(!tabs.go_back_in_tab(first, 1));
        assert!(tabs.go_forward_in_tab(first, 1));
        assert_eq!(names(&tabs, first), (vec!["a.md".into()], "b.md".into(), vec!["c.png".into()]));
        assert_eq!(tabs.recent_files[0].name, "b.md");

        // Opening a file clears the forward list.
        tabs.select_tab(first);
        tabs.open_file_in_selected_tab(file("/ws/d.md"), "d.md", TabKind::Note);
        assert_eq!(names(&tabs, first), (vec!["a.md".into(), "b.md".into()], "d.md".into(), vec![]));

        // Renames and trash reach the history too.
        tabs.relocate_file(&file("/ws/a.md"), file("/ws/z.md"), "z.md");
        assert_eq!(names(&tabs, first).0, vec!["z.md".to_string(), "b.md".to_string()]);
        tabs.handle_item_trashed(&file("/ws/b.md"), None, false);
        assert_eq!(names(&tabs, first).0, vec!["z.md".to_string()]);
    }

    #[test]
    fn going_back_past_the_first_file_returns_the_tab_to_its_start() {
        let mut tabs = WindowTabs::default();
        let id = tabs
            .open_file_in_selected_tab(file("/ws/a.md"), "a.md", TabKind::Note)
            .tab_id;
        tabs.open_file_in_selected_tab(file("/ws/b.md"), "b.md", TabKind::Note);

        assert!(tabs.return_tab_to_start(id));
        let tab = tabs.tab_by_id(id).unwrap();
        assert_eq!(tab.kind, TabKind::Empty);
        assert!(tab.file.is_none());
        assert!(tab.navigation.back.is_empty());
        let forward: Vec<_> = tab.navigation.forward.iter().map(|l| l.name.as_str()).collect();
        assert_eq!(forward, ["b.md", "a.md"]);
        assert_eq!(tabs.selected_tab_id, id);
        // Already at the start: nothing more to leave, and no Back.
        assert!(!tabs.return_tab_to_start(id));
        assert!(!tabs.go_back_in_tab(id, 1));

        // Forward reopens the files in order.
        assert!(tabs.go_forward_in_tab(id, 1));
        let tab = tabs.tab_by_id(id).unwrap();
        assert_eq!((tab.kind, tab.title.as_str()), (TabKind::Note, "a.md"));
        assert!(tab.navigation.back.is_empty());
        assert!(tabs.return_tab_to_start(id));

        // Opening a file from the start fills the tab and drops the forward list.
        let opened = tabs.open_file_in_selected_tab(file("/ws/a.md"), "a.md", TabKind::Note);
        assert_eq!(opened.tab_id, id);
        assert!(opened.replaced_empty);
        let tab = tabs.tab_by_id(id).unwrap();
        assert!(tab.navigation.back.is_empty() && tab.navigation.forward.is_empty());
    }

    #[test]
    fn from_saved_restores_file_tabs_and_selection() {
        let saved = SavedWindowTabs {
            tabs: vec![
                SavedTab {
                    kind: SavedTabKind::Note,
                    path: Some("/ws/a.md".into()),
                    title: "a.md".into(),
                },
                SavedTab {
                    kind: SavedTabKind::Empty,
                    path: None,
                    title: "New tab".into(),
                },
                SavedTab {
                    kind: SavedTabKind::Image,
                    path: Some("/ws/b.png".into()),
                    title: String::new(),
                },
                SavedTab {
                    kind: SavedTabKind::Note,
                    path: Some("/ws/a.md".into()),
                    title: "a.md".into(),
                },
            ],
            selected_tab_index: Some(2),
        };
        let tabs = WindowTabs::from_saved(&saved);
        assert_eq!(tabs.tabs.len(), 2);
        assert_eq!(tabs.tabs[1].kind, TabKind::Image);
        assert_eq!(tabs.tabs[1].title, "b.png");
        assert_eq!(tabs.selected_tab_id, tabs.tabs[1].id);
        assert!(!tabs.is_home_selected);
        assert_eq!(tabs.recent_files.len(), 2);
        assert_eq!(tabs.recent_files[0].name, "b.png");

        let home = WindowTabs::from_saved(&SavedWindowTabs {
            tabs: saved.tabs.clone(),
            selected_tab_index: None,
        });
        assert!(home.is_home_selected);

        // Saving and restoring keeps the tabs and the selection.
        let round_trip = WindowTabs::from_saved(&tabs.to_saved_window_tabs());
        assert_eq!(round_trip.tabs.len(), 2);
        assert_eq!(round_trip.selected_tab_id, round_trip.tabs[1].id);
    }
}
