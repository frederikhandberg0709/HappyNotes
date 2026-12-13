mod bookmarks;
mod canvas_file;
mod editor;
mod file_snapshot;
mod global_search;
mod heading_collapse_store;
mod link_preview_bridge;
mod local_note;
mod preview_overlay;
mod quick_open;
mod session;
mod settings_bridge;
mod spaces;
mod tab_manager;
mod web_media;
mod window_manager;

use std::{
    process::ExitCode,
    sync::{
        atomic::{AtomicBool, Ordering},
        Arc,
    },
};

use cxx_qt_lib::{QGuiApplication, QQmlApplicationEngine, QString, QUrl};

fn main() -> ExitCode {
    canvas_file::initialize_web_engine();
    let mut app = QGuiApplication::new();
    app.pin_mut()
        .set_application_version(&QString::from(env!("CARGO_PKG_VERSION")));
    window_manager::install_native_window_menu();
    window_manager::register_app_lifecycle_qml_types();
    window_manager::register_general_settings_qml_type();
    window_manager::register_appearance_settings_qml_type();
    window_manager::register_markdown_editor_settings_qml_type();
    editor::register_media_qml_types();
    local_note::register_workspace_qml_types();
    canvas_file::register_web_engine_qml_types();
    let mut engine = QQmlApplicationEngine::new();
    let failed = Arc::new(AtomicBool::new(false));
    let _connection = engine.pin_mut().on_object_creation_failed({
        let failed = Arc::clone(&failed);
        move |_, _| failed.store(true, Ordering::Relaxed)
    });

    engine
        .pin_mut()
        .load(&QUrl::from("qrc:/qt/qml/Notes/Editor/qml/Main.qml"));
    if failed.load(Ordering::Relaxed) || app.pin_mut().exec() != 0 {
        return ExitCode::FAILURE;
    }
    ExitCode::SUCCESS
}
