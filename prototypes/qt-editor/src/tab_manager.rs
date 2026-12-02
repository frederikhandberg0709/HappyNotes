use std::{
    fs,
    path::{Path, PathBuf},
    pin::Pin,
};

use cxx_qt::CxxQtType;
use cxx_qt_lib::{QList, QMap, QMapPair_QString_QVariant, QString, QUrl, QVariant};

use crate::local_note::{local_path, parse_file_display_name, path_url};
use crate::session::{serialize_window_tabs, SavedTab, SavedTabKind, SavedWindowTabs};

type VariantMap = QMap<QMapPair_QString_QVariant>;

const MAX_RECENT_FILES: usize = 20;

#[cxx_qt::bridge]
mod ffi {
    unsafe extern "C++" {
        include!("cxx-qt-lib/qstring.h");
        type QString = cxx_qt_lib::QString;
        include!("cxx-qt-lib/qurl.h");
        type QUrl = cxx_qt_lib::QUrl;
        include!("cxx-qt-lib/qvariant.h");
        type QVariant = cxx_qt_lib::QVariant;

        include!("editor_document.h");
        #[cxx_name = "setClosedHandOverrideCursor"]
        fn set_closed_hand_override_cursor(active: bool);

        include!("trackpad_feedback.h");
        #[cxx_name = "performTrackpadHaptic"]
        fn perform_trackpad_haptic(alignment: bool);
    }

    extern "RustQt" {
        #[qobject]
        #[qml_element]
        #[qproperty(bool, is_home_selected, cxx_name = "isHomeSelected")]
        #[qproperty(i32, selected_tab_id, cxx_name = "selectedTabId")]
        #[qproperty(i32, tab_count, cxx_name = "tabCount")]
        #[qproperty(bool, has_modified_tabs, cxx_name = "hasModifiedTabs")]
        #[qproperty(i32, revision)]
        type TabManager = super::TabManagerRust;

        #[qinvokable]
        #[cxx_name = "openEmptyTab"]
        fn open_empty_tab(self: Pin<&mut TabManager>) -> i32;

        #[qinvokable]
        #[cxx_name = "openUntitledTab"]
        fn open_untitled_tab(self: Pin<&mut TabManager>, title: &QString) -> i32;

        #[qinvokable]
        #[cxx_name = "openFileTab"]
        fn open_file_tab(
            self: Pin<&mut TabManager>,
            file_url: &QUrl,
            file_name: &QString,
            kind: &QString,
        ) -> QVariant;

        #[qinvokable]
        #[cxx_name = "appendFileTab"]
        fn append_file_tab(
            self: Pin<&mut TabManager>,
            file_url: &QUrl,
            file_name: &QString,
            kind: &QString,
        ) -> QVariant;

        #[qinvokable]
        #[cxx_name = "historyEntries"]
        fn history_entries(self: &TabManager, forward: bool) -> QVariant;

        #[qinvokable]
        #[cxx_name = "jumpToHistoryEntry"]
        fn jump_to_history_entry(self: Pin<&mut TabManager>, forward: bool, index: i32) -> i32;

        #[qinvokable]
        #[cxx_name = "resetHistory"]
        fn reset_history(self: Pin<&mut TabManager>);

        #[qinvokable]
        #[cxx_name = "serializeSessionTabs"]
        fn serialize_session_tabs(self: &TabManager) -> QString;

        #[qinvokable]
        #[cxx_name = "convertEmptyTabToUntitled"]
        fn convert_empty_tab_to_untitled(
            self: Pin<&mut TabManager>,
            tab_id: i32,
            title: &QString,
        ) -> bool;

        #[qinvokable]
        #[cxx_name = "selectHome"]
        fn select_home(self: Pin<&mut TabManager>);

        #[qinvokable]
        #[cxx_name = "selectTab"]
        fn select_tab(self: Pin<&mut TabManager>, tab_id: i32) -> bool;

        #[qinvokable]
        #[cxx_name = "closeTab"]
        fn close_tab(self: Pin<&mut TabManager>, tab_id: i32) -> QVariant;

        #[qinvokable]
        #[cxx_name = "updateTab"]
        fn update_tab(
            self: Pin<&mut TabManager>,
            tab_id: i32,
            title: &QString,
            file_url: &QUrl,
            modified: bool,
        ) -> bool;

        #[qinvokable]
        #[cxx_name = "setTabModified"]
        fn set_tab_modified(self: Pin<&mut TabManager>, tab_id: i32, modified: bool) -> bool;

        #[qinvokable]
        #[cxx_name = "moveTab"]
        fn move_tab(self: Pin<&mut TabManager>, from_index: i32, to_index: i32) -> bool;

        #[qinvokable]
        #[cxx_name = "importTab"]
        unsafe fn import_tab(
            self: Pin<&mut TabManager>,
            source: *mut TabManager,
            tab_id: i32,
            index: i32,
        ) -> i32;

        #[qinvokable]
        #[cxx_name = "setDragCursorActive"]
        fn set_drag_cursor_active(self: Pin<&mut TabManager>, active: bool);

        #[qinvokable]
        #[cxx_name = "tabDragHaptic"]
        fn tab_drag_haptic(self: &TabManager, snapped: bool);

        #[qinvokable]
        #[cxx_name = "switchToShortcutIndex"]
        fn switch_to_shortcut_index(self: Pin<&mut TabManager>, index: i32);

        #[qinvokable]
        #[cxx_name = "switchToPreviousTab"]
        fn switch_to_previous_tab(self: Pin<&mut TabManager>);

        #[qinvokable]
        #[cxx_name = "switchToNextTab"]
        fn switch_to_next_tab(self: Pin<&mut TabManager>);

        #[qinvokable]
        #[cxx_name = "closeShortcutAction"]
        fn close_shortcut_action(self: &TabManager) -> QString;

        #[qinvokable]
        #[cxx_name = "findTabIdByUrl"]
        fn find_tab_id_by_url(self: &TabManager, file_url: &QUrl) -> i32;

        #[qinvokable]
        #[cxx_name = "tabs"]
        fn tabs(self: &TabManager) -> QVariant;

        #[qinvokable]
        #[cxx_name = "tabById"]
        fn tab_by_id(self: &TabManager, tab_id: i32) -> QVariant;

        #[qinvokable]
        #[cxx_name = "selectedTab"]
        fn selected_tab(self: &TabManager) -> QVariant;

        #[qinvokable]
        #[cxx_name = "modifiedTabIds"]
        fn modified_tab_ids(self: &TabManager) -> QVariant;

        #[qinvokable]
        #[cxx_name = "modifiedTabCount"]
        fn modified_tab_count(self: &TabManager) -> i32;

        #[qinvokable]
        #[cxx_name = "otherTabIds"]
        fn other_tab_ids(self: &TabManager, keep_tab_id: i32) -> QVariant;

        #[qinvokable]
        #[cxx_name = "allTabIds"]
        fn all_tab_ids(self: &TabManager) -> QVariant;

        #[qinvokable]
        #[cxx_name = "recentFiles"]
        fn recent_files(self: &TabManager) -> QVariant;

        #[qinvokable]
        #[cxx_name = "relocateFile"]
        fn relocate_file(
            self: Pin<&mut TabManager>,
            old_url: &QUrl,
            new_url: &QUrl,
            new_title: &QString,
        ) -> QVariant;

        #[qinvokable]
        #[cxx_name = "relocateFolder"]
        fn relocate_folder(
            self: Pin<&mut TabManager>,
            old_folder_url: &QUrl,
            new_folder_url: &QUrl,
        ) -> QVariant;

        #[qinvokable]
        #[cxx_name = "handleItemTrashed"]
        fn handle_item_trashed(
            self: Pin<&mut TabManager>,
            target_url: &QUrl,
            is_dir: bool,
        ) -> QVariant;
    }
}

pub struct TabManagerRust {
    is_home_selected: bool,
    selected_tab_id: i32,
    tab_count: i32,
    has_modified_tabs: bool,
    revision: i32,
    drag_cursor_active: bool,
    state: WindowTabs,
}

impl Default for TabManagerRust {
    fn default() -> Self {
        Self {
            is_home_selected: true,
            selected_tab_id: 0,
            tab_count: 0,
            has_modified_tabs: false,
            revision: 0,
            drag_cursor_active: false,
            state: WindowTabs::default(),
        }
    }
}

impl Drop for TabManagerRust {
    fn drop(&mut self) {
        if self.drag_cursor_active {
            ffi::set_closed_hand_override_cursor(false);
            self.drag_cursor_active = false;
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum TabKind {
    Empty,
    Note,
    Image,
    Video,
}

impl TabKind {
    fn as_str(self) -> &'static str {
        match self {
            Self::Empty => "empty",
            Self::Note => "note",
            Self::Image => "image",
            Self::Video => "video",
        }
    }

    fn from_file_kind(kind: &str) -> Self {
        if kind.eq_ignore_ascii_case("image") {
            Self::Image
        } else if kind.eq_ignore_ascii_case("video") {
            Self::Video
        } else {
            Self::Note
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum CloseShortcutAction {
    CloseTab,
    ConfirmCloseWindow,
    CloseWindow,
}

impl CloseShortcutAction {
    fn as_str(self) -> &'static str {
        match self {
            Self::CloseTab => "close_tab",
            Self::ConfirmCloseWindow => "confirm_close_window",
            Self::CloseWindow => "close_window",
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
struct FileIdentity {
    url: String,
    local_path: Option<PathBuf>,
    canonical_key: Option<PathBuf>,
}

impl FileIdentity {
    fn matches(&self, other: &Self) -> bool {
        match (&self.canonical_key, &other.canonical_key) {
            (Some(a), Some(b)) => a == b,
            _ => !self.url.is_empty() && self.url == other.url,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
struct TabRecord {
    id: i32,
    kind: TabKind,
    title: String,
    file: Option<FileIdentity>,
    modified: bool,
}

impl TabRecord {
    /// Keep tab labels consistent with the Files sidebar: file tabs format
    /// their filename via `FileDisplayName` (hiding `.json` on `.note.json` and
    /// `.canvas.json`), while non-file tabs render their title verbatim.
    fn display_parts(&self) -> (&str, &str, String) {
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

    fn file_location(&self) -> Option<FileLocation> {
        Some(FileLocation {
            identity: self.file.clone()?,
            name: self.title.clone(),
            kind: self.kind,
        })
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
struct FileLocation {
    identity: FileIdentity,
    name: String,
    kind: TabKind,
}

#[derive(Debug, Clone, PartialEq, Eq)]
enum HistoryLocation {
    Home,
    Tab(i32),
    File(FileLocation),
}

impl HistoryLocation {
    fn matches(&self, other: &Self) -> bool {
        match (self, other) {
            (Self::File(a), Self::File(b)) => a.identity.matches(&b.identity),
            _ => self == other,
        }
    }

    fn file_mut(&mut self) -> Option<&mut FileLocation> {
        match self {
            Self::File(file) => Some(file),
            _ => None,
        }
    }
}

#[derive(Debug, Default)]
struct NavigationHistory {
    back: Vec<HistoryLocation>,
    forward: Vec<HistoryLocation>,
}

impl NavigationHistory {
    fn entries(&self, forward: bool) -> impl Iterator<Item = &HistoryLocation> {
        let stack = if forward { &self.forward } else { &self.back };
        stack.iter().rev()
    }

    fn entries_mut(&mut self) -> impl Iterator<Item = &mut HistoryLocation> {
        self.back.iter_mut().chain(&mut self.forward)
    }

    fn visit(&mut self, previous: HistoryLocation) {
        self.back.push(previous);
        self.forward.clear();
    }

    fn retain(&mut self, mut keep: impl FnMut(&HistoryLocation) -> bool) {
        self.back.retain(&mut keep);
        self.forward.retain(keep);
    }

    fn normalize(&mut self, current: &HistoryLocation) {
        for stack in [&mut self.back, &mut self.forward] {
            stack.dedup_by(|a, b| a.matches(b));
            if stack.last().is_some_and(|entry| entry.matches(current)) {
                stack.pop();
            }
        }
    }

    fn jump(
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
        // Move skipped entries to the opposite stack in the order they were crossed.
        to.push(current);
        to.extend(from.drain(target + 1..).rev());
        from.pop()
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
struct OpenFileTabResult {
    tab_id: i32,
    reused_existing: bool,
    replaced_empty: bool,
    created_new: bool,
    kind: TabKind,
}

#[derive(Debug, Clone, PartialEq, Eq)]
struct CloseTabResult {
    closed: bool,
    selected_tab_id: i32,
    is_home_selected: bool,
}

#[derive(Debug)]
struct WindowTabs {
    next_id: i32,
    tabs: Vec<TabRecord>,
    is_home_selected: bool,
    selected_tab_id: i32,
    recent_files: Vec<FileLocation>,
    history: NavigationHistory,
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

    fn open_empty_tab(&mut self) -> i32 {
        let id = self.allocate_id();
        self.tabs.push(TabRecord {
            id,
            kind: TabKind::Empty,
            title: "New tab".into(),
            file: None,
            modified: false,
        });
        self.visit_tab(id);
        id
    }

    fn open_untitled_tab(&mut self, title: &str) -> i32 {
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
        });
        self.visit_tab(id);
        id
    }

    fn open_file_tab(
        &mut self,
        identity: FileIdentity,
        file_name: &str,
        kind: TabKind,
    ) -> OpenFileTabResult {
        self.open_file_tab_with_options(identity, file_name, kind, true)
    }

    fn append_file_tab(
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
        let kind = match kind {
            TabKind::Image => TabKind::Image,
            TabKind::Video => TabKind::Video,
            TabKind::Empty | TabKind::Note => TabKind::Note,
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
            // Prefer replacing the currently selected empty tab; otherwise replace
            // the first empty tab in the window (matching AppKit's TabsViewModel).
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

    fn add_file_tab(&mut self, file: FileLocation) -> i32 {
        let id = self.allocate_id();
        self.tabs.push(TabRecord {
            id,
            kind: file.kind,
            title: file.name,
            file: Some(file.identity),
            modified: false,
        });
        id
    }

    fn current_location(&self) -> HistoryLocation {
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

    fn jump_to_history_entry(&mut self, forward: bool, index: usize) -> Option<i32> {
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

    fn to_saved_window_tabs(&self) -> SavedWindowTabs {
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
                TabKind::Image => tab
                    .file
                    .as_ref()
                    .and_then(|id| id.local_path.as_ref().or(id.canonical_key.as_ref()))
                    .and_then(|p| p.to_str())
                    .map(|path_str| SavedTab {
                        kind: SavedTabKind::Image,
                        path: Some(path_str.to_string()),
                        title: tab.title.clone(),
                    }),
                TabKind::Video => tab
                    .file
                    .as_ref()
                    .and_then(|id| id.local_path.as_ref().or(id.canonical_key.as_ref()))
                    .and_then(|p| p.to_str())
                    .map(|path_str| SavedTab {
                        kind: SavedTabKind::Video,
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

    fn convert_empty_tab_to_untitled(&mut self, tab_id: i32, title: &str) -> bool {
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

    fn select_home(&mut self) {
        self.visit_tab(0);
    }

    fn select_tab(&mut self, tab_id: i32) -> bool {
        if !self.tabs.iter().any(|tab| tab.id == tab_id) {
            return false;
        }
        self.visit_tab(tab_id);
        true
    }

    fn close_tab(&mut self, tab_id: i32) -> CloseTabResult {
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

    fn update_tab(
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

    fn set_tab_modified(&mut self, tab_id: i32, modified: bool) -> bool {
        let Some(tab) = self.tabs.iter_mut().find(|tab| tab.id == tab_id) else {
            return false;
        };
        if tab.modified == modified {
            return false;
        }
        tab.modified = modified;
        true
    }

    fn move_tab(&mut self, from_index: usize, to_index: usize) -> bool {
        if from_index >= self.tabs.len() || to_index >= self.tabs.len() || from_index == to_index {
            return false;
        }
        let tab = self.tabs.remove(from_index);
        self.tabs.insert(to_index, tab);
        true
    }

    fn insert_transferred_tab(&mut self, mut tab: TabRecord, index: usize) -> Option<i32> {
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

    fn switch_to_shortcut_index(&mut self, index: i32) {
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

    fn switch_to_previous_tab(&mut self) {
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

    fn switch_to_next_tab(&mut self) {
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

    fn close_shortcut_action(&self) -> CloseShortcutAction {
        if !self.is_home_selected && self.selected_tab_id > 0 {
            CloseShortcutAction::CloseTab
        } else if !self.tabs.is_empty() {
            CloseShortcutAction::ConfirmCloseWindow
        } else {
            CloseShortcutAction::CloseWindow
        }
    }

    fn find_tab_id_by_identity(&self, identity: &FileIdentity) -> Option<i32> {
        self.tabs
            .iter()
            .find(|tab| tab.file.as_ref().is_some_and(|f| f.matches(identity)))
            .map(|tab| tab.id)
    }

    fn tab_by_id(&self, tab_id: i32) -> Option<&TabRecord> {
        self.tabs.iter().find(|tab| tab.id == tab_id)
    }

    fn selected_tab(&self) -> Option<&TabRecord> {
        if self.is_home_selected || self.selected_tab_id <= 0 {
            return None;
        }
        self.tab_by_id(self.selected_tab_id)
    }

    fn modified_tab_ids(&self) -> Vec<i32> {
        self.tabs
            .iter()
            .filter(|tab| tab.modified)
            .map(|tab| tab.id)
            .collect()
    }

    fn has_modified_tabs(&self) -> bool {
        self.tabs.iter().any(|tab| tab.modified)
    }

    fn other_tab_ids(&self, keep_tab_id: i32) -> Vec<i32> {
        self.tabs
            .iter()
            .filter(|tab| tab.id != keep_tab_id)
            .map(|tab| tab.id)
            .collect()
    }

    fn all_tab_ids(&self) -> Vec<i32> {
        self.tabs.iter().map(|tab| tab.id).collect()
    }

    fn record_recent_file(&mut self, identity: FileIdentity, name: String, kind: TabKind) {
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

    fn relocate_file(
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

        for entry in self.recent_files.iter_mut().chain(
            self.history
                .entries_mut()
                .filter_map(HistoryLocation::file_mut),
        ) {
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

    fn relocate_folder(
        &mut self,
        old_folder_key: &Path,
        new_folder: &Path,
        new_folder_key: &Path,
    ) -> Vec<&TabRecord> {
        let mut updated = Vec::new();

        for entry in self.recent_files.iter_mut().chain(
            self.history
                .entries_mut()
                .filter_map(HistoryLocation::file_mut),
        ) {
            if let Some(new_id) = relocate_identity_in_folder(
                &entry.identity,
                old_folder_key,
                new_folder,
                new_folder_key,
            ) {
                entry.identity = new_id;
            }
        }

        for tab in &mut self.tabs {
            let Some(ref current) = tab.file else {
                continue;
            };
            if let Some(new_id) =
                relocate_identity_in_folder(current, old_folder_key, new_folder, new_folder_key)
            {
                tab.file = Some(new_id);
                updated.push(&*tab);
            }
        }

        updated
    }

    fn handle_item_trashed(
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
        self.history.retain(|entry| match entry {
            HistoryLocation::File(file) => !matches_target(&file.identity),
            _ => true,
        });
        self.history.normalize(&self.current_location());
        affected
    }
}

fn relocate_identity_in_folder(
    identity: &FileIdentity,
    old_folder_key: &Path,
    new_folder: &Path,
    new_folder_key: &Path,
) -> Option<FileIdentity> {
    let key = identity.canonical_key.as_ref()?;
    let rel = key.strip_prefix(old_folder_key).ok()?;
    let next_path = new_folder.join(rel);
    let next_key = new_folder_key.join(rel);
    let next_url = path_url(&next_path)
        .map(|u| String::from(&u))
        .unwrap_or_else(|| format!("file://{}", next_path.to_string_lossy()));
    Some(FileIdentity {
        url: next_url,
        local_path: Some(next_path),
        canonical_key: Some(next_key),
    })
}

fn canonical_path_key(path: &Path) -> PathBuf {
    if let Ok(canon) = fs::canonicalize(path) {
        return canon;
    }
    // Resolve the deepest existing ancestor so missing paths (e.g. just renamed or
    // trashed) still normalize symlinks like /var -> /private/var on macOS.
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

fn file_identity_from_url(url: &QUrl) -> Option<FileIdentity> {
    let raw = url.to_encoded().to_string();
    if raw.is_empty() {
        return None;
    }
    if let Ok(path) = local_path(url) {
        let encoded_url = path_url(&path).map_or(raw, |u| String::from(&u));
        let canonical_key = canonical_path_key(&path);
        return Some(FileIdentity {
            url: encoded_url,
            local_path: Some(path),
            canonical_key: Some(canonical_key),
        });
    }
    Some(FileIdentity {
        url: raw,
        local_path: None,
        canonical_key: None,
    })
}

fn fallback_file_name(url: &QUrl, file_name: &QString) -> String {
    let explicit = String::from(file_name);
    if !explicit.trim().is_empty() {
        return explicit;
    }
    if let Ok(path) = local_path(url) {
        if let Some(name) = path.file_name().and_then(|n| n.to_str()) {
            return name.to_string();
        }
    }
    "Untitled".into()
}

fn tab_to_variant(tab: &TabRecord) -> QVariant {
    let mut map = VariantMap::default();
    let (base_name, visible_extension, display_title) = tab.display_parts();
    map.insert(QString::from("id"), QVariant::from(&tab.id));
    map.insert(
        QString::from("kind"),
        QVariant::from(&QString::from(tab.kind.as_str())),
    );
    map.insert(
        QString::from("title"),
        QVariant::from(&QString::from(tab.title.as_str())),
    );
    map.insert(
        QString::from("baseName"),
        QVariant::from(&QString::from(base_name)),
    );
    map.insert(
        QString::from("visibleExtension"),
        QVariant::from(&QString::from(visible_extension)),
    );
    map.insert(
        QString::from("displayTitle"),
        QVariant::from(&QString::from(display_title.as_str())),
    );
    let url = tab
        .file
        .as_ref()
        .map(|f| f.url.as_str())
        .unwrap_or_default();
    map.insert(QString::from("fileUrl"), QVariant::from(&QString::from(url)));
    map.insert(QString::from("modified"), QVariant::from(&tab.modified));
    QVariant::from(&map)
}

impl ffi::TabManager {
    fn sync_properties(mut self: Pin<&mut Self>) {
        let is_home = self.state.is_home_selected;
        let selected_id = self.state.selected_tab_id;
        let count = self.state.tabs.len() as i32;
        let has_modified = self.state.has_modified_tabs();
        let next_revision = *self.revision() + 1;

        self.as_mut().set_is_home_selected(is_home);
        self.as_mut().set_selected_tab_id(selected_id);
        self.as_mut().set_tab_count(count);
        self.as_mut().set_has_modified_tabs(has_modified);
        self.as_mut().set_revision(next_revision);
    }

    fn open_empty_tab(mut self: Pin<&mut Self>) -> i32 {
        let id = self.as_mut().rust_mut().state.open_empty_tab();
        self.sync_properties();
        id
    }

    fn open_untitled_tab(mut self: Pin<&mut Self>, title: &QString) -> i32 {
        let title_str = String::from(title);
        let id = self.as_mut().rust_mut().state.open_untitled_tab(&title_str);
        self.sync_properties();
        id
    }

    fn open_file_tab(
        self: Pin<&mut Self>,
        file_url: &QUrl,
        file_name: &QString,
        kind: &QString,
    ) -> QVariant {
        self.open_file_tab_impl(file_url, file_name, kind, true)
    }

    fn append_file_tab(
        self: Pin<&mut Self>,
        file_url: &QUrl,
        file_name: &QString,
        kind: &QString,
    ) -> QVariant {
        self.open_file_tab_impl(file_url, file_name, kind, false)
    }

    fn history_entries(&self, forward: bool) -> QVariant {
        let list: QList<QVariant> = self
            .state
            .history
            .entries(forward)
            .map(|entry| {
                let (tab_id, name, title, url, kind) = match entry {
                    HistoryLocation::Home => (0, "", String::new(), "", "home"),
                    HistoryLocation::Tab(id) => {
                        let tab = self.state.tab_by_id(*id).expect("live history tab");
                        (
                            *id,
                            tab.title.as_str(),
                            tab.title.clone(),
                            "",
                            tab.kind.as_str(),
                        )
                    }
                    HistoryLocation::File(file) => (
                        self.state
                            .find_tab_id_by_identity(&file.identity)
                            .unwrap_or(-1),
                        file.name.as_str(),
                        parse_file_display_name(&file.name).display_title(),
                        file.identity.url.as_str(),
                        file.kind.as_str(),
                    ),
                };
                let mut map = VariantMap::default();
                map.insert(QString::from("tabId"), QVariant::from(&tab_id));
                map.insert(
                    QString::from("title"),
                    QVariant::from(&QString::from(title.as_str())),
                );
                map.insert(QString::from("name"), QVariant::from(&QString::from(name)));
                map.insert(QString::from("url"), QVariant::from(&QString::from(url)));
                map.insert(QString::from("kind"), QVariant::from(&QString::from(kind)));
                QVariant::from(&map)
            })
            .collect();
        QVariant::from(&list)
    }

    fn jump_to_history_entry(mut self: Pin<&mut Self>, forward: bool, index: i32) -> i32 {
        let Ok(index) = usize::try_from(index) else {
            return -1;
        };
        let Some(tab_id) = self
            .as_mut()
            .rust_mut()
            .state
            .jump_to_history_entry(forward, index)
        else {
            return -1;
        };
        self.sync_properties();
        tab_id
    }

    fn reset_history(mut self: Pin<&mut Self>) {
        self.as_mut().rust_mut().state.history = NavigationHistory::default();
        self.sync_properties();
    }

    fn open_file_tab_impl(
        mut self: Pin<&mut Self>,
        file_url: &QUrl,
        file_name: &QString,
        kind: &QString,
        replace_empty: bool,
    ) -> QVariant {
        let Some(identity) = file_identity_from_url(file_url) else {
            return QVariant::default();
        };
        let resolved_name = fallback_file_name(file_url, file_name);
        let kind_str = String::from(kind);
        let parsed_kind = TabKind::from_file_kind(&kind_str);
        let result = if replace_empty {
            self.as_mut()
                .rust_mut()
                .state
                .open_file_tab(identity, &resolved_name, parsed_kind)
        } else {
            self.as_mut()
                .rust_mut()
                .state
                .append_file_tab(identity, &resolved_name, parsed_kind)
        };
        self.sync_properties();

        let mut map = VariantMap::default();
        map.insert(QString::from("tabId"), QVariant::from(&result.tab_id));
        map.insert(
            QString::from("reusedExisting"),
            QVariant::from(&result.reused_existing),
        );
        map.insert(
            QString::from("replacedEmpty"),
            QVariant::from(&result.replaced_empty),
        );
        map.insert(
            QString::from("createdNew"),
            QVariant::from(&result.created_new),
        );
        map.insert(
            QString::from("kind"),
            QVariant::from(&QString::from(result.kind.as_str())),
        );
        QVariant::from(&map)
    }

    fn serialize_session_tabs(&self) -> QString {
        let saved = self.state.to_saved_window_tabs();
        QString::from(serialize_window_tabs(&saved).as_str())
    }

    fn convert_empty_tab_to_untitled(
        mut self: Pin<&mut Self>,
        tab_id: i32,
        title: &QString,
    ) -> bool {
        let title_str = String::from(title);
        let changed = self
            .as_mut()
            .rust_mut()
            .state
            .convert_empty_tab_to_untitled(tab_id, &title_str);
        if changed {
            self.sync_properties();
        }
        changed
    }

    fn select_home(mut self: Pin<&mut Self>) {
        self.as_mut().rust_mut().state.select_home();
        self.sync_properties();
    }

    fn select_tab(mut self: Pin<&mut Self>, tab_id: i32) -> bool {
        let changed = self.as_mut().rust_mut().state.select_tab(tab_id);
        if changed {
            self.sync_properties();
        }
        changed
    }

    fn close_tab(mut self: Pin<&mut Self>, tab_id: i32) -> QVariant {
        let result = self.as_mut().rust_mut().state.close_tab(tab_id);
        if result.closed {
            self.sync_properties();
        }
        let mut map = VariantMap::default();
        map.insert(QString::from("closed"), QVariant::from(&result.closed));
        map.insert(
            QString::from("selectedTabId"),
            QVariant::from(&result.selected_tab_id),
        );
        map.insert(
            QString::from("isHomeSelected"),
            QVariant::from(&result.is_home_selected),
        );
        QVariant::from(&map)
    }

    fn update_tab(
        mut self: Pin<&mut Self>,
        tab_id: i32,
        title: &QString,
        file_url: &QUrl,
        modified: bool,
    ) -> bool {
        let title_str = String::from(title);
        let identity = file_identity_from_url(file_url);
        let changed = self
            .as_mut()
            .rust_mut()
            .state
            .update_tab(tab_id, &title_str, identity, modified);
        if changed {
            self.sync_properties();
        }
        changed
    }

    fn set_tab_modified(mut self: Pin<&mut Self>, tab_id: i32, modified: bool) -> bool {
        let changed = self
            .as_mut()
            .rust_mut()
            .state
            .set_tab_modified(tab_id, modified);
        if changed {
            self.sync_properties();
        }
        changed
    }

    fn move_tab(mut self: Pin<&mut Self>, from_index: i32, to_index: i32) -> bool {
        let (Ok(from), Ok(to)) = (usize::try_from(from_index), usize::try_from(to_index)) else {
            return false;
        };
        let changed = self.as_mut().rust_mut().state.move_tab(from, to);
        if changed {
            self.sync_properties();
        }
        changed
    }

    unsafe fn import_tab(mut self: Pin<&mut Self>, source: *mut Self, tab_id: i32, index: i32) -> i32 {
        if std::ptr::eq(self.as_ref().get_ref(), source) {
            return 0;
        }
        // Qt supplies a live TabManager pointer for the duration of this invocation.
        let Some(source) = (unsafe { source.as_ref() }) else {
            return 0;
        };
        let Some(tab) = source.state.tab_by_id(tab_id).cloned() else {
            return 0;
        };
        let Some(id) = self
            .as_mut()
            .rust_mut()
            .state
            .insert_transferred_tab(tab, index.max(0) as usize)
        else {
            return 0;
        };
        self.sync_properties();
        id
    }

    fn set_drag_cursor_active(mut self: Pin<&mut Self>, active: bool) {
        let mut rust = self.as_mut().rust_mut();
        if rust.drag_cursor_active == active {
            return;
        }
        rust.drag_cursor_active = active;
        ffi::set_closed_hand_override_cursor(active);
    }

    fn tab_drag_haptic(&self, snapped: bool) {
        ffi::perform_trackpad_haptic(snapped);
    }

    fn switch_to_shortcut_index(mut self: Pin<&mut Self>, index: i32) {
        self.as_mut().rust_mut().state.switch_to_shortcut_index(index);
        self.sync_properties();
    }

    fn switch_to_previous_tab(mut self: Pin<&mut Self>) {
        self.as_mut().rust_mut().state.switch_to_previous_tab();
        self.sync_properties();
    }

    fn switch_to_next_tab(mut self: Pin<&mut Self>) {
        self.as_mut().rust_mut().state.switch_to_next_tab();
        self.sync_properties();
    }

    fn close_shortcut_action(&self) -> QString {
        QString::from(self.state.close_shortcut_action().as_str())
    }

    fn find_tab_id_by_url(&self, file_url: &QUrl) -> i32 {
        let Some(identity) = file_identity_from_url(file_url) else {
            return 0;
        };
        self.state.find_tab_id_by_identity(&identity).unwrap_or(0)
    }

    fn tabs(&self) -> QVariant {
        let list: QList<QVariant> = self.state.tabs.iter().map(tab_to_variant).collect();
        QVariant::from(&list)
    }

    fn tab_by_id(&self, tab_id: i32) -> QVariant {
        self.state
            .tab_by_id(tab_id)
            .map(tab_to_variant)
            .unwrap_or_default()
    }

    fn selected_tab(&self) -> QVariant {
        self.state
            .selected_tab()
            .map(tab_to_variant)
            .unwrap_or_default()
    }

    fn modified_tab_ids(&self) -> QVariant {
        let list: QList<QVariant> = self
            .state
            .modified_tab_ids()
            .into_iter()
            .map(|id| QVariant::from(&id))
            .collect();
        QVariant::from(&list)
    }

    fn modified_tab_count(&self) -> i32 {
        self.state.modified_tab_ids().len() as i32
    }

    fn other_tab_ids(&self, keep_tab_id: i32) -> QVariant {
        let list: QList<QVariant> = self
            .state
            .other_tab_ids(keep_tab_id)
            .into_iter()
            .map(|id| QVariant::from(&id))
            .collect();
        QVariant::from(&list)
    }

    fn all_tab_ids(&self) -> QVariant {
        let list: QList<QVariant> = self
            .state
            .all_tab_ids()
            .into_iter()
            .map(|id| QVariant::from(&id))
            .collect();
        QVariant::from(&list)
    }

    fn recent_files(&self) -> QVariant {
        let list: QList<QVariant> = self
            .state
            .recent_files
            .iter()
            .map(|entry| {
                let mut map = VariantMap::default();
                map.insert(
                    QString::from("url"),
                    QVariant::from(&QString::from(entry.identity.url.as_str())),
                );
                map.insert(
                    QString::from("name"),
                    QVariant::from(&QString::from(entry.name.as_str())),
                );
                map.insert(
                    QString::from("kind"),
                    QVariant::from(&QString::from(entry.kind.as_str())),
                );
                QVariant::from(&map)
            })
            .collect();
        QVariant::from(&list)
    }

    fn relocate_file(
        mut self: Pin<&mut Self>,
        old_url: &QUrl,
        new_url: &QUrl,
        new_title: &QString,
    ) -> QVariant {
        let (Some(old_id), Some(new_id)) = (
            file_identity_from_url(old_url),
            file_identity_from_url(new_url),
        ) else {
            return QVariant::default();
        };
        let title_str = fallback_file_name(new_url, new_title);
        let mut rust = self.as_mut().rust_mut();
        let updated = rust.state.relocate_file(&old_id, new_id, &title_str);
        self.sync_properties();
        updated.as_ref().map(tab_to_variant).unwrap_or_default()
    }

    fn relocate_folder(
        mut self: Pin<&mut Self>,
        old_folder_url: &QUrl,
        new_folder_url: &QUrl,
    ) -> QVariant {
        let (Ok(old_path), Ok(new_path)) = (local_path(old_folder_url), local_path(new_folder_url))
        else {
            return QVariant::from(&QList::<QVariant>::default());
        };
        let old_key = canonical_path_key(&old_path);
        let new_key = canonical_path_key(&new_path);
        let mut rust = self.as_mut().rust_mut();
        let updated = rust.state.relocate_folder(&old_key, &new_path, &new_key);
        let list: QList<QVariant> = updated.into_iter().map(tab_to_variant).collect();
        self.sync_properties();
        QVariant::from(&list)
    }

    fn handle_item_trashed(
        mut self: Pin<&mut Self>,
        target_url: &QUrl,
        is_dir: bool,
    ) -> QVariant {
        let Some(identity) = file_identity_from_url(target_url) else {
            return QVariant::from(&QList::<QVariant>::default());
        };
        let folder_key = if is_dir {
            local_path(target_url).ok().map(|p| canonical_path_key(&p))
        } else {
            None
        };
        let affected = self.as_mut().rust_mut().state.handle_item_trashed(
            &identity,
            folder_key.as_deref(),
            is_dir,
        );
        self.sync_properties();
        let list: QList<QVariant> = affected.into_iter().map(|id| QVariant::from(&id)).collect();
        QVariant::from(&list)
    }
}

#[cfg(test)]
mod tests {
    use super::{
        CloseShortcutAction, FileIdentity, HistoryLocation, TabKind, TabRecord, WindowTabs,
    };
    use std::path::PathBuf;

    fn file(path: &str) -> FileIdentity {
        FileIdentity {
            url: format!("file://{path}"),
            local_path: Some(PathBuf::from(path)),
            canonical_key: Some(PathBuf::from(path)),
        }
    }

    #[test]
    fn starts_on_home_and_closes_window_directly_when_no_tabs_exist() {
        let tabs = WindowTabs::default();
        assert!(tabs.is_home_selected);
        assert_eq!(tabs.selected_tab_id, 0);
        assert!(tabs.tabs.is_empty());
        assert_eq!(
            tabs.close_shortcut_action(),
            CloseShortcutAction::CloseWindow
        );
    }

    #[test]
    fn cmd_t_creates_empty_tabs_and_cmd_w_behavior_follows_home_and_tab_rules() {
        let mut tabs = WindowTabs::default();

        // Cmd+T opens an empty tab and selects it.
        let t1 = tabs.open_empty_tab();
        assert!(!tabs.is_home_selected);
        assert_eq!(tabs.selected_tab_id, t1);
        assert_eq!(tabs.tabs.len(), 1);
        assert_eq!(tabs.tabs[0].kind, TabKind::Empty);
        assert_eq!(tabs.tabs[0].title, "New tab");
        assert_eq!(tabs.close_shortcut_action(), CloseShortcutAction::CloseTab);

        // Switching to Home while tabs exist requires confirmation on Cmd+W.
        tabs.select_home();
        assert!(tabs.is_home_selected);
        assert_eq!(tabs.selected_tab_id, 0);
        assert_eq!(
            tabs.close_shortcut_action(),
            CloseShortcutAction::ConfirmCloseWindow
        );

        // Selecting the tab again makes Cmd+W close the tab.
        assert!(tabs.select_tab(t1));
        assert_eq!(tabs.close_shortcut_action(), CloseShortcutAction::CloseTab);

        // Closing the last tab returns to Home; Cmd+W now closes window directly.
        let closed = tabs.close_tab(t1);
        assert!(closed.closed);
        assert!(closed.is_home_selected);
        assert_eq!(closed.selected_tab_id, 0);
        assert!(tabs.tabs.is_empty());
        assert_eq!(
            tabs.close_shortcut_action(),
            CloseShortcutAction::CloseWindow
        );
    }

    #[test]
    fn opening_files_deduplicates_and_replaces_empty_tabs_in_place() {
        let mut tabs = WindowTabs::default();
        let e1 = tabs.open_empty_tab();
        let e2 = tabs.open_empty_tab();
        assert_eq!(tabs.selected_tab_id, e2);

        // Opening a file while an empty tab is selected replaces that selected empty tab.
        let res1 = tabs.open_file_tab(file("/notes/a.md"), "a.md", TabKind::Note);
        assert_eq!(res1.tab_id, e2);
        assert!(res1.replaced_empty);
        assert!(!res1.reused_existing);
        assert!(!res1.created_new);
        assert_eq!(tabs.tabs.len(), 2);
        assert_eq!(tabs.tabs[0].id, e1);
        assert_eq!(tabs.tabs[0].kind, TabKind::Empty);
        assert_eq!(tabs.tabs[1].id, e2);
        assert_eq!(tabs.tabs[1].kind, TabKind::Note);

        // Opening the same file again reuses the existing tab instead of duplicating it.
        let res1_again = tabs.open_file_tab(file("/notes/a.md"), "a.md", TabKind::Note);
        assert_eq!(res1_again.tab_id, e2);
        assert!(res1_again.reused_existing);
        assert_eq!(tabs.tabs.len(), 2);

        // Opening another file replaces the remaining empty tab (e1).
        let res2 = tabs.open_file_tab(file("/notes/photo.png"), "photo.png", TabKind::Image);
        assert_eq!(res2.tab_id, e1);
        assert!(res2.replaced_empty);
        assert_eq!(res2.kind, TabKind::Image);
        assert_eq!(tabs.tabs.len(), 2);

        // With no empty tabs left, opening another file appends a new tab.
        let res3 = tabs.open_file_tab(file("/notes/b.md"), "b.md", TabKind::Note);
        assert!(res3.created_new);
        assert_eq!(tabs.tabs.len(), 3);
        assert_eq!(tabs.selected_tab_id, res3.tab_id);
    }

    #[test]
    fn history_jumps_across_tabs_and_a_new_visit_clears_forward_history() {
        let mut window = WindowTabs::default();
        let a = window
            .open_file_tab(file("/notes/a.md"), "a.md", TabKind::Note)
            .tab_id;
        let b = window
            .open_file_tab(file("/notes/b.png"), "b.png", TabKind::Image)
            .tab_id;
        let c = window
            .open_file_tab(file("/notes/c.mp4"), "c.mp4", TabKind::Video)
            .tab_id;
        let history_names = |window: &WindowTabs, forward| {
            window
                .history
                .entries(forward)
                .map(|entry| match entry {
                    HistoryLocation::Home => "Home".to_string(),
                    HistoryLocation::File(file) => file.name.clone(),
                    HistoryLocation::Tab(id) => window.tab_by_id(*id).unwrap().title.clone(),
                })
                .collect::<Vec<_>>()
        };

        assert_eq!(history_names(&window, false), ["b.png", "a.md", "Home"]);
        assert_eq!(window.jump_to_history_entry(false, 3), None);
        assert_eq!(window.jump_to_history_entry(false, 1), Some(a));
        assert_eq!(history_names(&window, true), ["b.png", "c.mp4"]);
        assert_eq!(window.jump_to_history_entry(true, 1), Some(c));
        assert_eq!(window.jump_to_history_entry(false, 0), Some(b));
        assert!(window.select_tab(b));
        assert_eq!(history_names(&window, true), ["c.mp4"]);

        window.set_tab_modified(a, true);
        assert!(window.select_tab(a));
        assert_eq!(window.tabs.len(), 3);
        assert!(window.selected_tab().unwrap().modified);
        assert_eq!(history_names(&window, false), ["b.png", "a.md", "Home"]);
        assert!(history_names(&window, true).is_empty());
        assert_eq!(window.jump_to_history_entry(false, 2), Some(0));
        assert!(window.is_home_selected);

        assert_eq!(window.jump_to_history_entry(true, 1), Some(b));
        assert!(window.select_tab(c));
        assert_eq!(window.jump_to_history_entry(false, 0), Some(b));
        window.close_tab(b);
        assert_eq!(window.jump_to_history_entry(true, 0), Some(c));
    }

    #[test]
    fn window_history_keeps_closed_files_and_updates_renamed_and_trashed_entries() {
        let mut window = WindowTabs::default();
        let a = window
            .open_file_tab(file("/notes/drafts/a.md"), "a.md", TabKind::Note)
            .tab_id;
        let b = window
            .open_file_tab(file("/notes/b.md"), "b.md", TabKind::Note)
            .tab_id;
        window.close_tab(a);
        assert!(window
            .relocate_file(
                &file("/notes/drafts/a.md"),
                file("/notes/drafts/renamed.md"),
                "renamed.md",
            )
            .is_none());
        assert!(window
            .relocate_folder(
                std::path::Path::new("/notes/drafts"),
                std::path::Path::new("/notes/archive"),
                std::path::Path::new("/notes/archive"),
            )
            .is_empty());

        let reopened = window.jump_to_history_entry(false, 0).unwrap();
        assert_ne!(reopened, a);
        assert_eq!(window.selected_tab().unwrap().title, "renamed.md");
        assert_eq!(
            window.selected_tab().unwrap().file,
            Some(file("/notes/archive/renamed.md"))
        );

        let mut other = WindowTabs::default();
        other
            .insert_transferred_tab(window.selected_tab().unwrap().clone(), 0)
            .unwrap();
        assert_eq!(other.jump_to_history_entry(false, 0), Some(0));
        assert_eq!(other.jump_to_history_entry(false, 0), None);

        assert_eq!(
            window.handle_item_trashed(&file("/notes/b.md"), None, false),
            [b]
        );
        assert_eq!(window.jump_to_history_entry(true, 0), None);

        let blank = window.open_empty_tab();
        let c = window
            .open_file_tab(file("/notes/c.md"), "c.md", TabKind::Note)
            .tab_id;
        assert_eq!(c, blank);
        assert_eq!(window.jump_to_history_entry(false, 0), Some(reopened));
        assert_eq!(window.jump_to_history_entry(true, 0), Some(c));
        assert_eq!(
            window.handle_item_trashed(&file("/notes/c.md"), None, false),
            [c]
        );
        assert_eq!(window.jump_to_history_entry(false, 0), Some(0));
    }

    #[test]
    fn closing_tabs_selects_adjacent_tab_and_preserves_unselected_state() {
        let mut tabs = WindowTabs::default();
        let t1 = tabs
            .open_file_tab(file("/notes/1.md"), "1.md", TabKind::Note)
            .tab_id;
        let t2 = tabs
            .open_file_tab(file("/notes/2.md"), "2.md", TabKind::Note)
            .tab_id;
        let t3 = tabs
            .open_file_tab(file("/notes/3.md"), "3.md", TabKind::Note)
            .tab_id;

        // Closing an unselected tab keeps current selection.
        assert!(tabs.select_tab(t2));
        let closed_unselected = tabs.close_tab(t3);
        assert!(closed_unselected.closed);
        assert_eq!(tabs.selected_tab_id, t2);
        assert!(!tabs.is_home_selected);

        // Closing the first tab while selected moves selection to the next tab.
        assert!(tabs.select_tab(t1));
        let closed_first = tabs.close_tab(t1);
        assert!(closed_first.closed);
        assert_eq!(closed_first.selected_tab_id, t2);
        assert!(!closed_first.is_home_selected);

        // Re-add another tab, select it, and close it -> selects left neighbor.
        let t4 = tabs.open_empty_tab();
        assert_eq!(tabs.selected_tab_id, t4);
        let closed_right = tabs.close_tab(t4);
        assert_eq!(closed_right.selected_tab_id, t2);

        // Closing unselected tab while on Home stays on Home.
        tabs.select_home();
        let closed_from_home = tabs.close_tab(t2);
        assert!(closed_from_home.closed);
        assert!(closed_from_home.is_home_selected);
        assert_eq!(closed_from_home.selected_tab_id, 0);
    }

    #[test]
    fn tabs_are_completely_isolated_per_window_instance() {
        let mut window_a = WindowTabs::default();
        let mut window_b = WindowTabs::default();

        let a1 = window_a
            .open_file_tab(file("/notes/shared.md"), "shared.md", TabKind::Note)
            .tab_id;
        let _a2 = window_a.open_empty_tab();

        assert_eq!(window_a.tabs.len(), 2);
        assert!(window_b.tabs.is_empty());
        assert!(window_b.is_home_selected);

        let b1 = window_b
            .open_file_tab(file("/notes/shared.md"), "shared.md", TabKind::Note)
            .tab_id;
        assert_eq!(window_b.tabs.len(), 1);
        assert_eq!(window_a.tabs.len(), 2);

        window_a.close_tab(a1);
        assert_eq!(window_a.tabs.len(), 1);
        assert_eq!(window_b.tabs.len(), 1);
        assert_eq!(window_b.selected_tab_id, b1);
    }

    #[test]
    fn shortcut_navigation_and_reordering_match_appkit_behavior() {
        let mut tabs = WindowTabs::default();
        let t1 = tabs
            .open_file_tab(file("/notes/1.md"), "1.md", TabKind::Note)
            .tab_id;
        let t2 = tabs
            .open_file_tab(file("/notes/2.md"), "2.md", TabKind::Note)
            .tab_id;
        let t3 = tabs
            .open_file_tab(file("/notes/3.md"), "3.md", TabKind::Note)
            .tab_id;

        // Cmd+1 selects Home, Cmd+2 selects tab 0, Cmd+9 clamps to last tab.
        tabs.switch_to_shortcut_index(0);
        assert!(tabs.is_home_selected);
        tabs.switch_to_shortcut_index(1);
        assert_eq!(tabs.selected_tab_id, t1);
        tabs.switch_to_shortcut_index(8);
        assert_eq!(tabs.selected_tab_id, t3);

        // Next cycles Home -> t1 -> t2 -> t3 -> Home.
        tabs.switch_to_next_tab();
        assert!(tabs.is_home_selected);
        tabs.switch_to_next_tab();
        assert_eq!(tabs.selected_tab_id, t1);

        // Previous cycles t1 -> Home -> t3 -> t2.
        tabs.switch_to_previous_tab();
        assert!(tabs.is_home_selected);
        tabs.switch_to_previous_tab();
        assert_eq!(tabs.selected_tab_id, t3);
        tabs.switch_to_previous_tab();
        assert_eq!(tabs.selected_tab_id, t2);

        // Reorder tabs.
        assert!(tabs.move_tab(2, 0));
        assert_eq!(
            tabs.tabs.iter().map(|t| t.id).collect::<Vec<_>>(),
            vec![t3, t1, t2]
        );
    }

    #[test]
    fn transferred_tab_keeps_metadata_and_rejects_duplicate_file() {
        let mut source = WindowTabs::default();
        let path = file("/notes/draft.md");
        let source_id = source
            .open_file_tab(path.clone(), "draft.md", TabKind::Note)
            .tab_id;
        source.set_tab_modified(source_id, true);
        let tab = source.tab_by_id(source_id).unwrap().clone();

        let mut target = WindowTabs::default();
        let empty_id = target.open_empty_tab();
        let inserted_id = target.insert_transferred_tab(tab.clone(), 0).unwrap();
        assert_ne!(inserted_id, empty_id);
        assert_eq!(
            target.tabs[0],
            TabRecord {
                id: inserted_id,
                ..tab.clone()
            }
        );
        assert_eq!(target.tabs[1].id, empty_id);
        assert_eq!(target.selected_tab_id, inserted_id);
        assert_eq!(target.recent_files[0].identity, path);

        target.select_tab(empty_id);
        assert_eq!(target.insert_transferred_tab(tab, 1), None);
        assert_eq!(target.tabs.len(), 2);
        assert_eq!(target.selected_tab_id, empty_id);
        assert!(source.tab_by_id(source_id).unwrap().modified);
    }

    #[test]
    fn move_tab_reorders_tabs_preserves_selection_and_updates_navigation_order() {
        let mut tabs = WindowTabs::default();
        let t1 = tabs
            .open_file_tab(file("/notes/a.md"), "a.md", TabKind::Note)
            .tab_id;
        let t2 = tabs
            .open_file_tab(file("/notes/b.md"), "b.md", TabKind::Note)
            .tab_id;
        let t3 = tabs
            .open_file_tab(file("/notes/c.md"), "c.md", TabKind::Note)
            .tab_id;
        let t4 = tabs
            .open_file_tab(file("/notes/d.md"), "d.md", TabKind::Note)
            .tab_id;

        // Invalid and no-op moves are rejected without changing state.
        assert!(!tabs.move_tab(1, 1));
        assert!(!tabs.move_tab(4, 0));
        assert!(!tabs.move_tab(0, 4));
        assert_eq!(tabs.selected_tab_id, t4);

        // Move first tab to the end while another tab is selected.
        assert!(tabs.select_tab(t2));
        assert!(tabs.move_tab(0, 3));
        assert_eq!(
            tabs.tabs.iter().map(|t| t.id).collect::<Vec<_>>(),
            vec![t2, t3, t4, t1]
        );
        assert_eq!(tabs.selected_tab_id, t2);
        assert!(!tabs.is_home_selected);

        // Move a tab backward to an adjacent slot while selected.
        assert!(tabs.select_tab(t4));
        assert!(tabs.move_tab(2, 1));
        assert_eq!(
            tabs.tabs.iter().map(|t| t.id).collect::<Vec<_>>(),
            vec![t2, t4, t3, t1]
        );
        assert_eq!(tabs.selected_tab_id, t4);

        // Shortcuts and next/previous navigation reflect the updated order.
        tabs.switch_to_shortcut_index(2);
        assert_eq!(tabs.selected_tab_id, t4);
        tabs.switch_to_next_tab();
        assert_eq!(tabs.selected_tab_id, t3);
        tabs.switch_to_previous_tab();
        assert_eq!(tabs.selected_tab_id, t4);

        // Closing the moved tab selects its new left neighbor.
        let closed = tabs.close_tab(t4);
        assert!(closed.closed);
        assert_eq!(closed.selected_tab_id, t2);
        assert_eq!(
            tabs.tabs.iter().map(|t| t.id).collect::<Vec<_>>(),
            vec![t2, t3, t1]
        );

        // Reordering while Home is selected keeps Home selected.
        tabs.select_home();
        assert!(tabs.move_tab(2, 0));
        assert!(tabs.is_home_selected);
        assert_eq!(tabs.selected_tab_id, 0);
        assert_eq!(
            tabs.tabs.iter().map(|t| t.id).collect::<Vec<_>>(),
            vec![t1, t2, t3]
        );
    }

    #[test]
    fn tracks_modified_tabs_and_recent_files_newest_first() {
        let mut tabs = WindowTabs::default();
        let t1 = tabs
            .open_file_tab(file("/notes/first.md"), "first.md", TabKind::Note)
            .tab_id;
        let t2 = tabs
            .open_file_tab(file("/notes/second.md"), "second.md", TabKind::Note)
            .tab_id;
        tabs.open_file_tab(file("/notes/first.md"), "first.md", TabKind::Note);

        assert_eq!(
            tabs.recent_files
                .iter()
                .map(|r| r.name.as_str())
                .collect::<Vec<_>>(),
            vec!["first.md", "second.md"]
        );

        assert!(!tabs.has_modified_tabs());
        assert!(tabs.set_tab_modified(t1, true));
        assert!(tabs.set_tab_modified(t2, true));
        assert!(tabs.has_modified_tabs());
        assert_eq!(tabs.modified_tab_ids(), vec![t1, t2]);
        assert!(tabs.set_tab_modified(t1, false));
        assert_eq!(tabs.modified_tab_ids(), vec![t2]);
    }

    #[test]
    fn relocates_and_trashes_tabs_and_recent_files_for_renamed_or_deleted_items() {
        let mut tabs = WindowTabs::default();
        let t1 = tabs
            .open_file_tab(file("/notes/sub/a.md"), "a.md", TabKind::Note)
            .tab_id;
        let t2 = tabs
            .open_file_tab(file("/notes/sub/nested/b.md"), "b.md", TabKind::Note)
            .tab_id;
        let t3 = tabs
            .open_file_tab(file("/notes/other.md"), "other.md", TabKind::Note)
            .tab_id;

        // Rename single file updates tab title, identity, and recent list.
        let updated = tabs
            .relocate_file(&file("/notes/other.md"), file("/notes/renamed.md"), "renamed.md")
            .unwrap();
        assert_eq!(updated.id, t3);
        assert_eq!(updated.title, "renamed.md");
        assert_eq!(
            tabs.find_tab_id_by_identity(&file("/notes/renamed.md")),
            Some(t3)
        );
        assert_eq!(tabs.recent_files[0].name, "renamed.md");

        // Rename folder relocates nested tabs and recents while leaving outside files untouched.
        let relocated = tabs.relocate_folder(
            std::path::Path::new("/notes/sub"),
            std::path::Path::new("/notes/sub-renamed"),
            std::path::Path::new("/notes/sub-renamed"),
        );
        assert_eq!(relocated.len(), 2);
        assert_eq!(
            tabs.find_tab_id_by_identity(&file("/notes/sub-renamed/a.md")),
            Some(t1)
        );
        assert_eq!(
            tabs.find_tab_id_by_identity(&file("/notes/sub-renamed/nested/b.md")),
            Some(t2)
        );

        // Trashing folder identifies all descendant tabs and prunes recent files.
        let trashed_folder_tabs = tabs.handle_item_trashed(
            &file("/notes/sub-renamed"),
            Some(std::path::Path::new("/notes/sub-renamed")),
            true,
        );
        assert_eq!(trashed_folder_tabs, vec![t1, t2]);
        assert_eq!(tabs.recent_files.len(), 1);
        assert_eq!(tabs.recent_files[0].name, "renamed.md");

        // Trashing a single file identifies that tab and prunes recent files.
        let trashed_file_tabs = tabs.handle_item_trashed(&file("/notes/renamed.md"), None, false);
        assert_eq!(trashed_file_tabs, vec![t3]);
        assert!(tabs.recent_files.is_empty());
    }

    #[test]
    fn formats_tab_display_names_with_appkit_extension_rules() {
        let mut tabs = WindowTabs::default();
        let empty_id = tabs.open_empty_tab();
        let untitled_id = tabs.open_untitled_tab("Untitled");
        let md_id = tabs
            .open_file_tab(file("/notes/Roadmap.md"), "Roadmap.md", TabKind::Note)
            .tab_id;
        let note_id = tabs
            .open_file_tab(
                file("/notes/Daily.note.json"),
                "Daily.note.json",
                TabKind::Note,
            )
            .tab_id;
        let canvas_id = tabs
            .open_file_tab(
                file("/notes/System.canvas.json"),
                "System.canvas.json",
                TabKind::Note,
            )
            .tab_id;
        let img_id = tabs
            .open_file_tab(file("/notes/photo.png"), "photo.png", TabKind::Image)
            .tab_id;
        let plain_id = tabs
            .open_file_tab(file("/notes/LICENSE"), "LICENSE", TabKind::Note)
            .tab_id;

        // First file tab replaced empty_id; open a fresh empty tab for checking.
        assert_eq!(md_id, empty_id);
        let fresh_empty_id = tabs.open_empty_tab();

        assert_eq!(
            tabs.tab_by_id(fresh_empty_id).unwrap().display_parts(),
            ("New tab", "", "New tab".to_string())
        );
        assert_eq!(
            tabs.tab_by_id(untitled_id).unwrap().display_parts(),
            ("Untitled", "", "Untitled".to_string())
        );
        assert_eq!(
            tabs.tab_by_id(md_id).unwrap().display_parts(),
            ("Roadmap", ".md", "Roadmap.md".to_string())
        );
        assert_eq!(
            tabs.tab_by_id(note_id).unwrap().display_parts(),
            ("Daily", ".note", "Daily.note".to_string())
        );
        assert_eq!(
            tabs.tab_by_id(canvas_id).unwrap().display_parts(),
            ("System", ".canvas", "System.canvas".to_string())
        );
        assert_eq!(
            tabs.tab_by_id(img_id).unwrap().display_parts(),
            ("photo", ".png", "photo.png".to_string())
        );
        assert_eq!(
            tabs.tab_by_id(plain_id).unwrap().display_parts(),
            ("LICENSE", "", "LICENSE".to_string())
        );
    }

    #[test]
    fn relocates_tabs_and_recents_when_files_and_folders_are_moved_into_another_folder() {
        let mut tabs = WindowTabs::default();
        let t_file = tabs
            .open_file_tab(file("/notes/inbox.md"), "inbox.md", TabKind::Note)
            .tab_id;
        let t_nested = tabs
            .open_file_tab(
                file("/notes/projects/2026/plan.md"),
                "plan.md",
                TabKind::Note,
            )
            .tab_id;
        let t_other = tabs
            .open_file_tab(file("/notes/stay.md"), "stay.md", TabKind::Note)
            .tab_id;

        // Move a single file into a subfolder.
        let moved_file = tabs
            .relocate_file(
                &file("/notes/inbox.md"),
                file("/notes/archive/inbox.md"),
                "inbox.md",
            )
            .unwrap();
        assert_eq!(moved_file.id, t_file);
        assert_eq!(
            tabs.find_tab_id_by_identity(&file("/notes/archive/inbox.md")),
            Some(t_file)
        );
        assert_eq!(tabs.find_tab_id_by_identity(&file("/notes/inbox.md")), None);

        // Move a folder into another folder; nested tabs and recent files relocate together.
        let moved_folder = tabs.relocate_folder(
            std::path::Path::new("/notes/projects"),
            std::path::Path::new("/notes/archive/projects"),
            std::path::Path::new("/notes/archive/projects"),
        );
        assert_eq!(moved_folder.len(), 1);
        assert_eq!(moved_folder[0].id, t_nested);
        assert_eq!(
            tabs.find_tab_id_by_identity(&file("/notes/archive/projects/2026/plan.md")),
            Some(t_nested)
        );
        assert_eq!(
            tabs.find_tab_id_by_identity(&file("/notes/stay.md")),
            Some(t_other)
        );
        assert!(tabs
            .recent_files
            .iter()
            .any(|r| r.identity.matches(&file("/notes/archive/projects/2026/plan.md"))));
        assert!(tabs
            .recent_files
            .iter()
            .any(|r| r.identity.matches(&file("/notes/archive/inbox.md"))));
    }

    #[test]
    fn append_file_tab_preserves_preceding_empty_tabs_for_session_restore() {
        let mut tabs = WindowTabs::default();
        let empty_id = tabs.open_empty_tab();
        let note_res = tabs.append_file_tab(file("/notes/a.md"), "a.md", TabKind::Note);
        assert!(note_res.created_new);
        assert!(!note_res.replaced_empty);
        assert_ne!(note_res.tab_id, empty_id);
        assert_eq!(tabs.tabs.len(), 2);
        assert_eq!(tabs.tabs[0].kind, TabKind::Empty);
        assert_eq!(tabs.tabs[1].kind, TabKind::Note);
    }

    #[test]
    fn exports_session_tabs_skipping_dirty_untitled_and_remapping_selection() {
        use crate::session::SavedTabKind;

        let mut tabs = WindowTabs::default();
        let t_empty = tabs.open_empty_tab();
        let t_dirty_untitled = tabs.open_untitled_tab("Untitled");
        tabs.set_tab_modified(t_dirty_untitled, true);
        let t_clean_untitled = tabs.open_untitled_tab("Untitled");
        let t_note = tabs
            .append_file_tab(file("/notes/plan.md"), "plan.md", TabKind::Note)
            .tab_id;
        let t_img = tabs
            .append_file_tab(file("/notes/photo.png"), "photo.png", TabKind::Image)
            .tab_id;

        // Selecting the note tab remaps around the skipped dirty untitled tab.
        assert!(tabs.select_tab(t_note));
        let saved = tabs.to_saved_window_tabs();
        assert_eq!(saved.tabs.len(), 4);
        assert_eq!(saved.tabs[0].kind, SavedTabKind::Empty);
        assert_eq!(saved.tabs[1].kind, SavedTabKind::Untitled);
        assert_eq!(saved.tabs[2].kind, SavedTabKind::Note);
        assert_eq!(saved.tabs[2].path.as_deref(), Some("/notes/plan.md"));
        assert_eq!(saved.tabs[3].kind, SavedTabKind::Image);
        assert_eq!(saved.selected_tab_index, Some(2));

        // Selecting the skipped dirty untitled tab falls back to preceding surviving tab (empty).
        assert!(tabs.select_tab(t_dirty_untitled));
        let saved_dirty_sel = tabs.to_saved_window_tabs();
        assert_eq!(saved_dirty_sel.selected_tab_index, Some(0));

        // Selecting Home exports None.
        tabs.select_home();
        let saved_home = tabs.to_saved_window_tabs();
        assert_eq!(saved_home.selected_tab_index, None);

        // Keep compiler happy about used bindings.
        assert!(t_empty > 0 && t_clean_untitled > 0 && t_img > 0);
    }
}
