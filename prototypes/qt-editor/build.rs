use cxx_qt_build::{CxxQtBuilder, QmlModule};

fn main() {
    println!("cargo:rerun-if-changed=src/editor_document.h");
    println!("cargo:rerun-if-changed=src/editor_document.cpp");
    let builder = CxxQtBuilder::new_qml_module(
        QmlModule::new("Notes.Editor")
            .qml_file("qml/EditorContextMenu.qml")
            .qml_file("qml/Main.qml")
            .qml_file("qml/NoteSidebar.qml")
            .qml_file("qml/RenderedTable.qml"),
    )
    .qt_module("Network")
    .qt_module("Quick")
    .include_dir("src")
    .files(["src/editor.rs", "src/local_note.rs"]);
    // Compile the Qt document helpers with the same headers and flags as the bridge.
    unsafe {
        builder.cc_builder(|cc| {
            cc.file("src/editor_document.cpp");
        })
    }
    .build();
}
