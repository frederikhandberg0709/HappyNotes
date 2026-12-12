//! Thin `cxx-qt` bridge over [`notes_core::tabs::WindowTabs`].

use std::pin::Pin;

use cxx_qt::CxxQtType;
use cxx_qt_lib::{QList, QMap, QMapPair_QString_QVariant, QString, QUrl, QVariant};
use notes_core::{
    session::serialize_window_tabs,
    tabs::{
        canonical_path_key, FileIdentity, HistoryLocation, NavigationHistory, TabKind, TabRecord,
        WindowTabs,
    },
    workspace::parse_file_display_name,
};

use crate::local_note::{local_path, path_url};

type VariantMap = QMap<QMapPair_QString_QVariant>;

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

    unsafe fn import_tab(
        mut self: Pin<&mut Self>,
        source: *mut Self,
        tab_id: i32,
        index: i32,
    ) -> i32 {
        if std::ptr::eq(self.as_ref().get_ref(), source) {
            return 0;
        }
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
        self.as_mut()
            .rust_mut()
            .state
            .switch_to_shortcut_index(index);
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
        let updated = rust.state.relocate_folder(&old_key, &new_path, &new_key, |p| {
            path_url(p).map(|u| String::from(&u))
        });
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
