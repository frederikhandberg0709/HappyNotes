use cxx_qt_build::{CxxQtBuilder, QmlModule};

fn main() {
    println!("cargo:rerun-if-changed=src/emphasis_highlighter.h");
    println!("cargo:rerun-if-changed=src/emphasis_highlighter.cpp");
    let builder =
        CxxQtBuilder::new_qml_module(QmlModule::new("Notes.Editor").qml_file("qml/Main.qml"))
            .qt_module("Network")
            .qt_module("Quick")
            .include_dir("src")
            .files(["src/editor.rs"]);
    // Compile the highlighter with the same Qt headers and flags as the bridge.
    unsafe {
        builder.cc_builder(|cc| {
            cc.file("src/emphasis_highlighter.cpp");
        })
    }
    .build();
}
