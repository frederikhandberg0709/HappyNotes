use std::{env, ops::Range, path::PathBuf, pin::Pin};

use cxx_qt::CxxQtType;
use cxx_qt_lib::{QList, QMap, QMapPair_QString_QVariant, QString, QUrl, QVariant};
use notes_core::quick_open_service::{
    parse_quick_open_recents_json, parse_quick_open_tabs_json, QuickOpenResponse, QuickOpenService,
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
    }

    extern "RustQt" {
        #[qobject]
        #[qml_element]
        #[qproperty(i32, indexed_count, cxx_name = "indexedCount")]
        type QuickOpenController = super::QuickOpenControllerRust;

        #[qinvokable]
        #[cxx_name = "refreshIndex"]
        fn refresh_index(
            self: Pin<&mut QuickOpenController>,
            workspace_url: &QUrl,
            open_tabs_json: &QString,
            recent_files_json: &QString,
            active_tab_id: i32,
            active_file_url: &QString,
        ) -> i32;

        #[qinvokable]
        #[cxx_name = "search"]
        fn search(self: &QuickOpenController, query: &QString, limit: i32) -> QVariant;

        #[qinvokable]
        #[cxx_name = "refreshDirectoryIndex"]
        fn refresh_directory_index(self: Pin<&mut QuickOpenController>, directory: &QString) -> i32;

        #[qinvokable]
        #[cxx_name = "searchKind"]
        fn search_kind(
            self: &QuickOpenController,
            query: &QString,
            kind: &QString,
            exclude_url: &QString,
            limit: i32,
        ) -> QVariant;

        #[qinvokable]
        #[cxx_name = "clearIndex"]
        fn clear_index(self: Pin<&mut QuickOpenController>);
    }
}

#[derive(Default)]
pub struct QuickOpenControllerRust {
    indexed_count: i32,
    service: QuickOpenService,
}

impl ffi::QuickOpenController {
    fn refresh_index(
        mut self: Pin<&mut Self>,
        workspace_url: &QUrl,
        open_tabs_json: &QString,
        recent_files_json: &QString,
        active_tab_id: i32,
        active_file_url: &QString,
    ) -> i32 {
        let workspace_dir = local_path(workspace_url).ok().filter(|p| p.is_dir());
        let open_tabs = parse_quick_open_tabs_json(&String::from(open_tabs_json));
        let recent_files = parse_quick_open_recents_json(&String::from(recent_files_json));
        let active_url_str = String::from(active_file_url);
        let active_path = (!active_url_str.is_empty())
            .then(|| local_path(&QUrl::from(active_url_str.as_str())).ok())
            .flatten();
        let home_dir = desktop_home_dir();

        let count = self.as_mut().rust_mut().service.refresh_index(
            workspace_dir.as_deref(),
            &open_tabs,
            &recent_files,
            active_tab_id,
            active_path.as_deref(),
            home_dir.as_deref(),
        );
        let count_i32 = count.min(i32::MAX as usize) as i32;
        self.as_mut().set_indexed_count(count_i32);
        count_i32
    }

    fn refresh_directory_index(mut self: Pin<&mut Self>, directory: &QString) -> i32 {
        let directory = String::from(directory);
        let root = (!directory.is_empty()).then(|| PathBuf::from(directory));
        let count = self
            .as_mut()
            .rust_mut()
            .service
            .refresh_directory_index(root.as_deref());
        let count_i32 = count.min(i32::MAX as usize) as i32;
        self.as_mut().set_indexed_count(count_i32);
        count_i32
    }

    fn search(&self, query: &QString, limit: i32) -> QVariant {
        let max_results = if limit <= 0 { 0 } else { limit as usize };
        let resp = self.service.search(&String::from(query), max_results);
        encode_quick_open_response(&resp)
    }

    fn search_kind(
        &self,
        query: &QString,
        kind: &QString,
        exclude_url: &QString,
        limit: i32,
    ) -> QVariant {
        let excluded_str = String::from(exclude_url);
        let excluded_path = (!excluded_str.is_empty())
            .then(|| local_path(&QUrl::from(&excluded_str)).ok())
            .flatten();
        let max_results = if limit <= 0 { 0 } else { limit as usize };
        let resp = self.service.search_kind(
            &String::from(query),
            &String::from(kind),
            excluded_path.as_deref(),
            max_results,
        );
        encode_quick_open_response(&resp)
    }

    fn clear_index(mut self: Pin<&mut Self>) {
        self.as_mut().rust_mut().service.clear_index();
        self.as_mut().set_indexed_count(0);
    }
}

fn desktop_home_dir() -> Option<PathBuf> {
    env::var_os("HOME")
        .or_else(|| env::var_os("USERPROFILE"))
        .map(PathBuf::from)
}

fn encode_quick_open_response(result: &QuickOpenResponse) -> QVariant {
    let items: QList<QVariant> = result
        .items
        .iter()
        .map(|hit| {
            let entry = &hit.entry;
            let url = entry
                .path
                .as_deref()
                .and_then(path_url)
                .unwrap_or_else(|| QString::from(&entry.url));
            let key = if entry.path.is_some() {
                url.clone()
            } else {
                QString::from(&entry.key)
            };
            let mut map = VariantMap::default();
            map.insert(QString::from("key"), QVariant::from(&key));
            map.insert(QString::from("url"), QVariant::from(&url));
            map.insert(QString::from("tabId"), QVariant::from(&entry.tab_id));
            map.insert(
                QString::from("name"),
                QVariant::from(&QString::from(&entry.name)),
            );
            map.insert(
                QString::from("baseName"),
                QVariant::from(&QString::from(&entry.base_name)),
            );
            map.insert(
                QString::from("visibleExtension"),
                QVariant::from(&QString::from(&entry.visible_extension)),
            );
            map.insert(
                QString::from("relativeDir"),
                QVariant::from(&QString::from(&entry.relative_dir)),
            );
            map.insert(
                QString::from("kind"),
                QVariant::from(&QString::from(&entry.kind)),
            );
            map.insert(
                QString::from("isOpenTab"),
                QVariant::from(&entry.is_open_tab),
            );
            map.insert(
                QString::from("isActiveTab"),
                QVariant::from(&entry.is_active_tab),
            );
            map.insert(QString::from("isRecent"), QVariant::from(&entry.is_recent));
            map.insert(
                QString::from("inWorkspace"),
                QVariant::from(&entry.in_workspace),
            );
            map.insert(
                QString::from("baseMatches"),
                QVariant::from(&encode_ranges(&hit.base_matches)),
            );
            map.insert(
                QString::from("extMatches"),
                QVariant::from(&encode_ranges(&hit.extension_matches)),
            );
            map.insert(
                QString::from("dirMatches"),
                QVariant::from(&encode_ranges(&hit.dir_matches)),
            );
            QVariant::from(&map)
        })
        .collect();

    let total_matches = result.total_matches.min(i32::MAX as usize) as i32;
    let mut response = VariantMap::default();
    response.insert(QString::from("items"), QVariant::from(&items));
    response.insert(
        QString::from("totalMatches"),
        QVariant::from(&total_matches),
    );
    QVariant::from(&response)
}

fn encode_ranges(ranges: &[Range<usize>]) -> QList<QVariant> {
    let mut out = QList::<QVariant>::default();
    for range in ranges {
        let start = range.start.min(i32::MAX as usize) as i32;
        let end = range.end.min(i32::MAX as usize) as i32;
        out.append(QVariant::from(&start));
        out.append(QVariant::from(&end));
    }
    out
}
