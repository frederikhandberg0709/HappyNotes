use cxx_qt_build::{CxxQtBuilder, QmlModule};

fn main() {
    println!("cargo:rerun-if-changed=src/editor_document.h");
    println!("cargo:rerun-if-changed=src/editor_document.cpp");
    println!("cargo:rerun-if-changed=src/media_image.h");
    println!("cargo:rerun-if-changed=src/media_image.cpp");
    println!("cargo:rerun-if-changed=src/workspace_watcher.h");
    println!("cargo:rerun-if-changed=src/workspace_watcher.cpp");
    let builder = CxxQtBuilder::new_qml_module(
        QmlModule::new("Notes.Editor")
            .qml_file("qml/EditorContextMenu.qml")
            .qml_file("qml/EditorWindow.qml")
            .qml_file("qml/EmptyTabView.qml")
            .qml_file("qml/HomeTabView.qml")
            .qml_file("qml/ImageTabView.qml")
            .qml_file("qml/LaunchWindow.qml")
            .qml_file("qml/Main.qml")
            .qml_file("qml/MediaViewer.qml")
            .qml_file("qml/NoteSidebar.qml")
            .qml_file("qml/NoteTabView.qml")
            .qml_file("qml/RenderedMedia.qml")
            .qml_file("qml/RenderedTable.qml")
            .qml_file("qml/TabBarView.qml")
            .qml_file("qml/VideoTabView.qml"),
    )
    .qt_module("Multimedia")
    .qt_module("Network")
    .qt_module("Quick")
    .include_dir("src")
    .cpp_files([
        "src/media_image.h",
        "src/media_image.cpp",
        "src/workspace_watcher.h",
        "src/workspace_watcher.cpp",
    ])
    .files([
        "src/editor.rs",
        "src/local_note.rs",
        "src/tab_manager.rs",
        "src/window_manager.rs",
    ]);
    // Compile the Qt document helpers with the same headers and flags as the bridge.
    unsafe {
        builder.cc_builder(|cc| {
            cc.file("src/editor_document.cpp");
        })
    }
    .build();
}
