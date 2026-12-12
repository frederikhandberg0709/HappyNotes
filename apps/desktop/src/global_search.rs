use std::{env, path::PathBuf, pin::Pin};

use cxx_qt::CxxQtType;
use cxx_qt_lib::{QList, QMap, QMapPair_QString_QVariant, QString, QUrl, QVariant};
use notes_core::{
    search_service::{parse_open_tabs_json, GlobalSearchResponse, SearchService},
    SearchOptions,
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
        type GlobalSearchController = super::GlobalSearchControllerRust;

        #[qinvokable]
        #[cxx_name = "search"]
        fn search(
            self: Pin<&mut GlobalSearchController>,
            workspace_url: &QUrl,
            open_tabs_json: &QString,
            active_file_url: &QString,
            query: &QString,
            case_sensitive: bool,
            whole_word: bool,
            use_regex: bool,
        ) -> QVariant;

        #[qinvokable]
        #[cxx_name = "clearCache"]
        fn clear_cache(self: Pin<&mut GlobalSearchController>);
    }
}

#[derive(Default)]
pub struct GlobalSearchControllerRust {
    service: SearchService,
}

impl ffi::GlobalSearchController {
    #[allow(clippy::too_many_arguments)]
    fn search(
        mut self: Pin<&mut Self>,
        workspace_url: &QUrl,
        open_tabs_json: &QString,
        active_file_url: &QString,
        query: &QString,
        case_sensitive: bool,
        whole_word: bool,
        use_regex: bool,
    ) -> QVariant {
        let workspace_dir = local_path(workspace_url).ok().filter(|p| p.is_dir());
        let open_tabs = parse_open_tabs_json(&String::from(open_tabs_json));
        let active_url_str = String::from(active_file_url);
        let active_path = (!active_url_str.is_empty())
            .then(|| local_path(&QUrl::from(active_url_str.as_str())).ok())
            .flatten();
        let home_dir = desktop_home_dir();
        let query_str = String::from(query);
        let options = SearchOptions {
            case_sensitive,
            whole_word,
            use_regex,
        };

        let response = self.as_mut().rust_mut().service.search(
            workspace_dir.as_deref(),
            &open_tabs,
            active_path.as_deref(),
            home_dir.as_deref(),
            &query_str,
            options,
        );

        encode_response(&response)
    }

    fn clear_cache(mut self: Pin<&mut Self>) {
        self.as_mut().rust_mut().service.clear_cache();
    }
}

fn desktop_home_dir() -> Option<PathBuf> {
    env::var_os("HOME")
        .or_else(|| env::var_os("USERPROFILE"))
        .map(PathBuf::from)
}

fn encode_response(resp: &GlobalSearchResponse) -> QVariant {
    let groups: QList<QVariant> = resp
        .groups
        .iter()
        .map(|g| {
            let matches: QList<QVariant> = g
                .matches
                .iter()
                .map(|m| {
                    let line_number = m.line_number.min(i32::MAX as usize) as i32;
                    let utf16_start = m.utf16_start.min(i32::MAX as usize) as i32;
                    let utf16_end = m.utf16_end.min(i32::MAX as usize) as i32;
                    let highlight_start = m.highlight_start.min(i32::MAX as usize) as i32;
                    let highlight_end = m.highlight_end.min(i32::MAX as usize) as i32;
                    let mut m_map = VariantMap::default();
                    m_map.insert(QString::from("lineNumber"), QVariant::from(&line_number));
                    m_map.insert(QString::from("utf16Start"), QVariant::from(&utf16_start));
                    m_map.insert(QString::from("utf16End"), QVariant::from(&utf16_end));
                    m_map.insert(
                        QString::from("snippet"),
                        QVariant::from(&QString::from(&m.snippet)),
                    );
                    m_map.insert(
                        QString::from("highlightStart"),
                        QVariant::from(&highlight_start),
                    );
                    m_map.insert(
                        QString::from("highlightEnd"),
                        QVariant::from(&highlight_end),
                    );
                    m_map.insert(
                        QString::from("cardId"),
                        QVariant::from(&QString::from(&m.card_id)),
                    );
                    QVariant::from(&m_map)
                })
                .collect();

            let url = g
                .path
                .as_deref()
                .and_then(path_url)
                .unwrap_or_else(|| QString::from(&g.url));
            let key = if g.path.is_some() {
                url.clone()
            } else {
                QString::from(&g.key)
            };
            let match_count = g.match_count.min(i32::MAX as usize) as i32;
            let mut g_map = VariantMap::default();
            g_map.insert(QString::from("key"), QVariant::from(&key));
            g_map.insert(QString::from("url"), QVariant::from(&url));
            g_map.insert(QString::from("tabId"), QVariant::from(&g.tab_id));
            g_map.insert(QString::from("name"), QVariant::from(&QString::from(&g.name)));
            g_map.insert(
                QString::from("baseName"),
                QVariant::from(&QString::from(&g.base_name)),
            );
            g_map.insert(
                QString::from("visibleExtension"),
                QVariant::from(&QString::from(&g.visible_extension)),
            );
            g_map.insert(
                QString::from("relativeDir"),
                QVariant::from(&QString::from(&g.relative_dir)),
            );
            g_map.insert(QString::from("kind"), QVariant::from(&QString::from(&g.kind)));
            g_map.insert(QString::from("isOpenTab"), QVariant::from(&g.is_open_tab));
            g_map.insert(
                QString::from("isActiveTab"),
                QVariant::from(&g.is_active_tab),
            );
            g_map.insert(QString::from("matchCount"), QVariant::from(&match_count));
            g_map.insert(QString::from("truncated"), QVariant::from(&g.truncated));
            g_map.insert(QString::from("matches"), QVariant::from(&matches));
            QVariant::from(&g_map)
        })
        .collect();

    let total_matches = resp.total_matches.min(i32::MAX as usize) as i32;
    let total_files = resp.total_files.min(i32::MAX as usize) as i32;
    let scanned_files = resp.scanned_files.min(i32::MAX as usize) as i32;
    let error = resp.error.as_deref().unwrap_or("");

    let mut out = VariantMap::default();
    out.insert(QString::from("error"), QVariant::from(&QString::from(error)));
    out.insert(
        QString::from("totalMatches"),
        QVariant::from(&total_matches),
    );
    out.insert(QString::from("totalFiles"), QVariant::from(&total_files));
    out.insert(
        QString::from("scannedFiles"),
        QVariant::from(&scanned_files),
    );
    out.insert(QString::from("truncated"), QVariant::from(&resp.truncated));
    out.insert(QString::from("groups"), QVariant::from(&groups));
    QVariant::from(&out)
}
