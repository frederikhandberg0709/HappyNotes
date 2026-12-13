use std::{fs, path::PathBuf};

use cxx_qt_lib::{QMap, QMapPair_QString_QVariant, QString, QStringList, QVariant};
use notes_core::web_media::{
    extract_drop_candidates, finalize_downloaded_file as core_finalize_downloaded_file,
    import_local_file as core_import_local_file, save_data_uri as core_save_data_uri,
    MediaDestination, MediaFolderMode, SavedMediaResult, DEFAULT_MEDIA_FOLDER_NAME,
};

pub(crate) use notes_core::web_media::relative_posix_path;

use crate::local_note::path_url;

type VariantMap = QMap<QMapPair_QString_QVariant>;

#[cxx_qt::bridge]
mod ffi {
    unsafe extern "C++" {
        include!("cxx-qt-lib/qstring.h");
        type QString = cxx_qt_lib::QString;
        include!("cxx-qt-lib/qstringlist.h");
        type QStringList = cxx_qt_lib::QStringList;
        include!("cxx-qt-lib/qvariant.h");
        type QVariant = cxx_qt_lib::QVariant;
    }

    extern "RustQt" {
        #[qobject]
        #[qml_element]
        #[qproperty(i32, media_folder_mode, cxx_name = "mediaFolderMode")]
        #[qproperty(QString, media_folder_path, cxx_name = "mediaFolderPath")]
        type WebMediaStore = super::WebMediaStoreRust;

        #[qinvokable]
        #[cxx_name = "extractCandidates"]
        fn extract_candidates(
            self: &WebMediaStore,
            html: &QString,
            urls: &QStringList,
            text: &QString,
            has_direct_payload: bool,
            direct_mime: &QString,
        ) -> QString;

        #[qinvokable]
        #[cxx_name = "finalizeDownloadedFile"]
        fn finalize_downloaded_file(
            self: &WebMediaStore,
            temp_path: &QString,
            target_root: &QString,
            original_url: &QString,
            content_disposition: &QString,
            content_type: &QString,
            alt: &QString,
            note_dir: &QString,
            workspace_dir: &QString,
        ) -> QVariant;

        #[qinvokable]
        #[cxx_name = "saveDataUri"]
        fn save_data_uri(
            self: &WebMediaStore,
            data_uri: &QString,
            target_root: &QString,
            alt: &QString,
            note_dir: &QString,
            workspace_dir: &QString,
        ) -> QVariant;

        #[qinvokable]
        #[cxx_name = "importLocalFile"]
        fn import_local_file(
            self: &WebMediaStore,
            local_url: &QString,
            target_root: &QString,
            alt: &QString,
            note_dir: &QString,
            workspace_dir: &QString,
        ) -> QVariant;
    }
}

pub struct WebMediaStoreRust {
    media_folder_mode: i32,
    media_folder_path: QString,
}

impl Default for WebMediaStoreRust {
    fn default() -> Self {
        Self {
            media_folder_mode: MediaFolderMode::SpaceSubfolder as i32,
            media_folder_path: QString::from(DEFAULT_MEDIA_FOLDER_NAME),
        }
    }
}

impl ffi::WebMediaStore {
    fn media_destination(&self) -> MediaDestination {
        MediaDestination {
            mode: MediaFolderMode::from_i32(*self.media_folder_mode()),
            subfolder: String::from(self.media_folder_path()),
        }
    }

    fn extract_candidates(
        &self,
        html: &QString,
        urls: &QStringList,
        text: &QString,
        has_direct_payload: bool,
        direct_mime: &QString,
    ) -> QString {
        let html_str = String::from(html);
        let text_str = String::from(text);
        let direct_mime_str = String::from(direct_mime);
        let url_list: Vec<String> = urls.iter().map(String::from).collect();
        let candidates = extract_drop_candidates(
            &html_str,
            &url_list,
            &text_str,
            has_direct_payload,
            &direct_mime_str,
        );
        QString::from(serde_json::to_string(&candidates).unwrap_or_else(|_| "[]".into()))
    }

    #[allow(clippy::too_many_arguments)]
    fn finalize_downloaded_file(
        &self,
        temp_path: &QString,
        target_root: &QString,
        original_url: &QString,
        content_disposition: &QString,
        content_type: &QString,
        alt: &QString,
        note_dir: &QString,
        workspace_dir: &QString,
    ) -> QVariant {
        let temp = PathBuf::from(String::from(temp_path));
        let destination = self.media_destination();
        let result = core_finalize_downloaded_file(
            &temp,
            &String::from(target_root),
            &String::from(original_url),
            &String::from(content_disposition),
            &String::from(content_type),
            &String::from(alt),
            &String::from(note_dir),
            &String::from(workspace_dir),
            &destination,
        );
        let _ = fs::remove_file(&temp);
        saved_result_to_variant(result)
    }

    fn save_data_uri(
        &self,
        data_uri: &QString,
        target_root: &QString,
        alt: &QString,
        note_dir: &QString,
        workspace_dir: &QString,
    ) -> QVariant {
        let destination = self.media_destination();
        let result = core_save_data_uri(
            &String::from(data_uri),
            &String::from(target_root),
            &String::from(alt),
            &String::from(note_dir),
            &String::from(workspace_dir),
            &destination,
        );
        saved_result_to_variant(result)
    }

    fn import_local_file(
        &self,
        local_url: &QString,
        target_root: &QString,
        alt: &QString,
        note_dir: &QString,
        workspace_dir: &QString,
    ) -> QVariant {
        let destination = self.media_destination();
        let result = core_import_local_file(
            &String::from(local_url),
            &String::from(target_root),
            &String::from(alt),
            &String::from(note_dir),
            &String::from(workspace_dir),
            &destination,
        );
        saved_result_to_variant(result)
    }
}

fn saved_result_to_variant(result: Result<SavedMediaResult, String>) -> QVariant {
    let mut map = VariantMap::default();
    match result {
        Ok(saved) => {
            let file_url = path_url(&saved.path).unwrap_or_default();
            map.insert(QString::from("ok"), QVariant::from(&true));
            map.insert(QString::from("fileUrl"), QVariant::from(&file_url));
            map.insert(
                QString::from("fileName"),
                QVariant::from(&QString::from(saved.file_name)),
            );
            map.insert(
                QString::from("markdownEmbed"),
                QVariant::from(&QString::from(saved.markdown_embed)),
            );
            map.insert(QString::from("isVideo"), QVariant::from(&saved.is_video));
            map.insert(QString::from("copied"), QVariant::from(&saved.copied));
        }
        Err(error) => {
            map.insert(QString::from("ok"), QVariant::from(&false));
            map.insert(QString::from("error"), QVariant::from(&QString::from(error)));
        }
    }
    QVariant::from(&map)
}
