use std::{
    env, fs,
    path::{Path, PathBuf},
    process::Command,
};

use cxx_qt_build::{CxxQtBuilder, QmlModule};

fn find_qsb() -> PathBuf {
    if let Ok(qsb) = env::var("QSB") {
        let path = PathBuf::from(qsb);
        if path.is_file() {
            return path;
        }
    }

    let qsb_name = if cfg!(windows) { "qsb.exe" } else { "qsb" };
    let qmake_candidates = [
        env::var("QMAKE").ok(),
        Some("qmake6".to_string()),
        Some("qmake".to_string()),
    ];

    for qmake in qmake_candidates.into_iter().flatten() {
        for prop in ["QT_INSTALL_BINS", "QT_INSTALL_LIBEXECS"] {
            if let Ok(output) = Command::new(&qmake).args(["-query", prop]).output() {
                if output.status.success() {
                    let dir = String::from_utf8_lossy(&output.stdout).trim().to_string();
                    if !dir.is_empty() {
                        let candidate = Path::new(&dir).join(qsb_name);
                        if candidate.is_file() {
                            return candidate;
                        }
                    }
                }
            }
        }
    }

    PathBuf::from(qsb_name)
}

fn compile_shaders(out_dir: &Path) -> PathBuf {
    let qsb = find_qsb();
    let shader_out_dir = out_dir.join("shaders");
    fs::create_dir_all(&shader_out_dir).expect("failed to create shader output directory");

    let shaders = [
        "shaders/content_mask.frag",
        "shaders/canvas_grid_dots.frag",
        "shaders/folder_glass.frag",
        "shaders/kawase_blur.frag",
        "shaders/progressive_blur.frag",
        "shaders/rounded_media_image.vert",
        "shaders/rounded_media_image.frag",
        "shaders/soft_shadow.frag",
        "shaders/window_cutout.vert",
        "shaders/window_cutout.frag",
    ];
    let mut qrc_entries = String::new();

    for shader_rel in shaders {
        println!("cargo:rerun-if-changed={shader_rel}");
        let src_path = Path::new(shader_rel);
        let file_name = src_path
            .file_name()
            .expect("shader path missing filename")
            .to_string_lossy();
        let qsb_name = format!("{file_name}.qsb");
        let out_path = shader_out_dir.join(&qsb_name);

        let mut qsb_cmd = Command::new(&qsb);
        qsb_cmd.arg("--qt6");
        if src_path.extension().and_then(|ext| ext.to_str()) == Some("vert") {
            qsb_cmd.arg("--batchable");
        }
        let status = qsb_cmd
            .arg("-o")
            .arg(&out_path)
            .arg(src_path)
            .status()
            .unwrap_or_else(|err| {
                panic!(
                    "failed to execute Qt shader baker `{}` for `{shader_rel}`: {err}",
                    qsb.display()
                )
            });

        assert!(
            status.success(),
            "qsb failed while compiling `{shader_rel}` (exit status: {status})"
        );

        let canonical_out = fs::canonicalize(&out_path).unwrap_or(out_path);
        qrc_entries.push_str(&format!(
            "    <file alias=\"{qsb_name}\">{}</file>\n",
            canonical_out.display()
        ));
    }

    let qrc_content = format!(
        "<RCC>\n  <qresource prefix=\"/qt/qml/Notes/Editor/shaders\">\n{qrc_entries}  </qresource>\n</RCC>\n"
    );
    let qrc_path = out_dir.join("shaders.qrc");
    let needs_write = fs::read_to_string(&qrc_path)
        .map(|existing| existing != qrc_content)
        .unwrap_or(true);
    if needs_write {
        fs::write(&qrc_path, qrc_content).expect("failed to write shaders.qrc");
    }
    qrc_path
}

fn main() {
    println!("cargo:rerun-if-env-changed=QSB");
    println!("cargo:rerun-if-env-changed=QMAKE");
    println!("cargo:rerun-if-changed=src/editor_document.h");
    println!("cargo:rerun-if-changed=src/editor_document.cpp");
    println!("cargo:rerun-if-changed=src/link_thumbnail.h");
    println!("cargo:rerun-if-changed=src/link_thumbnail.cpp");
    println!("cargo:rerun-if-changed=src/cloud_files.h");
    println!("cargo:rerun-if-changed=src/cloud_files.cpp");
    println!("cargo:rerun-if-changed=src/media_image.h");
    println!("cargo:rerun-if-changed=src/media_image.cpp");
    println!("cargo:rerun-if-changed=src/media_viewer_scroll.h");
    println!("cargo:rerun-if-changed=src/media_viewer_scroll.cpp");
    println!("cargo:rerun-if-changed=src/media_viewer_scroll.mm");
    println!("cargo:rerun-if-changed=src/trackpad_horizontal_swipe.h");
    println!("cargo:rerun-if-changed=src/trackpad_horizontal_swipe.cpp");
    println!("cargo:rerun-if-changed=src/trackpad_horizontal_swipe.mm");
    println!("cargo:rerun-if-changed=src/workspace_watcher.h");
    println!("cargo:rerun-if-changed=src/workspace_watcher.cpp");
    println!("cargo:rerun-if-changed=src/app_lifecycle.h");
    println!("cargo:rerun-if-changed=src/app_lifecycle.cpp");
    println!("cargo:rerun-if-changed=src/macos_window_menu.h");
    println!("cargo:rerun-if-changed=src/macos_window_menu.mm");
    println!("cargo:rerun-if-changed=src/macos_window_menu_stub.cpp");
    println!("cargo:rerun-if-changed=src/macos_video_thumbnail.h");
    println!("cargo:rerun-if-changed=src/macos_video_thumbnail.mm");
    println!("cargo:rerun-if-changed=src/macos_image_io.h");
    println!("cargo:rerun-if-changed=src/macos_image_io.json");
    println!("cargo:rerun-if-changed=src/macos_image_io.mm");
    println!("cargo:rerun-if-changed=src/trackpad_feedback.h");
    println!("cargo:rerun-if-changed=src/trackpad_feedback.mm");
    println!("cargo:rerun-if-changed=src/window_backdrop.h");
    println!("cargo:rerun-if-changed=src/window_backdrop.mm");
    println!("cargo:rerun-if-changed=src/window_backdrop.cpp");
    println!("cargo:rerun-if-changed=src/web_engine.h");
    println!("cargo:rerun-if-changed=src/web_engine.cpp");
    println!("cargo:rerun-if-changed=src/web_media_drop.h");
    println!("cargo:rerun-if-changed=src/web_media_drop.cpp");

    let out_dir = PathBuf::from(env::var("OUT_DIR").expect("OUT_DIR not set"));
    let shaders_qrc = compile_shaders(&out_dir);

    let target_os = env::var("CARGO_CFG_TARGET_OS").unwrap_or_default();
    let kde_backdrop = target_os == "linux" && cfg!(feature = "kde-backdrop");
    let mut builder = CxxQtBuilder::new_qml_module(
        QmlModule::new("Notes.Editor")
            .qml_file("qml/ActionButton.qml")
            .qml_file("qml/AppearanceWindow.qml")
            .qml_file("qml/AttachmentsPanel.qml")
            .qml_file("qml/BookmarksPanel.qml")
            .qml_file("qml/ButtonTooltip.qml")
            .qml_file("qml/CanvasFolderCard.qml")
            .qml_file("qml/CanvasFolderFlight.qml")
            .qml_file("qml/CanvasFolderThumbnail.qml")
            .qml_file("qml/CanvasGuidelinesOverlay.qml")
            .qml_file("qml/CanvasGlassSurface.qml")
            .qml_file("qml/CanvasHoverLabel.qml")
            .qml_file("qml/CanvasMinimap.qml")
            .qml_file("qml/CanvasNameLabel.qml")
            .qml_file("qml/CanvasTabView.qml")
            .qml_file("qml/CanvasTextToolbar.qml")
            .qml_file("qml/CanvasWebCard.qml")
            .qml_file("qml/CanvasWebToolbar.qml")
            .qml_file("qml/CodeLanguagePopup.qml")
            .qml_file("qml/DocumentAutoSave.qml")
            .qml_file("qml/DocumentDiskMonitor.qml")
            .qml_file("qml/DocumentSearchBar.qml")
            .qml_file("qml/DropdownMenu.qml")
            .qml_file("qml/EditorContextMenu.qml")
            .qml_file("qml/EditorWindow.qml")
            .qml_file("qml/EmptyTabView.qml")
            .qml_file("qml/FileDisplayNameLabel.qml")
            .qml_file("qml/FileSnapshots.qml")
            .qml_file("qml/FileKindIcon.qml")
            .qml_file("qml/FolderTooltipOverlay.qml")
            .qml_file("qml/FormattingToolbar.qml")
            .qml_file("qml/GlobalSearchPanel.qml")
            .qml_file("qml/HeadingCollapseOverlay.qml")
            .qml_file("qml/HelpDialogs.qml")
            .qml_file("qml/HelpMenu.qml")
            .qml_file("qml/HomeTabView.qml")
            .qml_file("qml/ImageTabView.qml")
            .qml_file("qml/LaunchWindow.qml")
            .qml_file("qml/LinkMouseArea.qml")
            .qml_file("qml/Main.qml")
            .qml_file("qml/MediaViewer.qml")
            .qml_file("qml/ModalDialog.qml")
            .qml_file("qml/ModalTextField.qml")
            .qml_file("qml/NavigationButton.qml")
            .qml_file("qml/NoteLinkPopup.qml")
            .qml_file("qml/NoteSidebar.qml")
            .qml_file("qml/NoteTabView.qml")
            .qml_file("qml/OpenQuicklyOverlay.qml")
            .qml_file("qml/OutlinePanel.qml")
            .qml_file("qml/OverlayScrollBar.qml")
            .qml_file("qml/PointerActivity.qml")
            .qml_file("qml/PreviewOverlay.qml")
            .qml_file("qml/ProgressiveBlurOverlay.qml")
            .qml_file("qml/RenderedMedia.qml")
            .qml_file("qml/RenderedTable.qml")
            .qml_file("qml/RightSidebarToolbar.qml")
            .qml_file("qml/ScrollEdgeHairline.qml")
            .qml_file("qml/SearchField.qml")
            .qml_file("qml/SearchFieldBackground.qml")
            .qml_file("qml/SelectionColors.qml")
            .qml_file("qml/SpaceLogo.qml")
            .qml_file("qml/SpaceMenu.qml")
            .qml_file("qml/SpaceSwitcherButton.qml")
            .qml_file("qml/SpaceSwitcherOverlay.qml")
            .qml_file("qml/SettingsWindow.qml")
            .qml_file("qml/SidebarBackground.qml")
            .qml_file("qml/FloatingCardShadow.qml")
            .qml_file("qml/SidebarBlurBackdrop.qml")
            .qml_file("qml/SidebarToggleButton.qml")
            .qml_file("qml/SlashCommandPopup.qml")
            .qml_file("qml/TabBarView.qml")
            .qml_file("qml/ToastOverlay.qml")
            .qml_file("qml/VideoControls.qml")
            .qml_file("qml/VideoPlayGlyph.qml")
            .qml_file("qml/VideoTabView.qml")
            .qml_file("qml/WindowDragArea.qml")
            .qml_file("qml/WindowMenu.qml"),
    )
    .qrc(shaders_qrc)
    .qrc_resources([
        "assets/happynotes-logo.svg",
        "assets/hidden-syntax.ttf",
        "assets/lucide/bold.svg",
        "assets/lucide/bookmark.svg",
        "assets/lucide/bookmark-solid.svg",
        "assets/lucide/check.svg",
        "assets/lucide/chevron-right.svg",
        "assets/lucide/chevron-right-thick.svg",
        "assets/lucide/chevrons-down-up.svg",
        "assets/lucide/chevrons-up-down.svg",
        "assets/lucide/circle-alert.svg",
        "assets/lucide/code-xml.svg",
        "assets/lucide/download.svg",
        "assets/lucide/file-search-corner.svg",
        "assets/lucide/file-text.svg",
        "assets/lucide/file.svg",
        "assets/lucide/flask-conical.svg",
        "assets/lucide/folder.svg",
        "assets/lucide/folder-solid.svg",
        "assets/lucide/heading-1.svg",
        "assets/lucide/heading-2.svg",
        "assets/lucide/heading-3.svg",
        "assets/lucide/highlighter.svg",
        "assets/lucide/image-play.svg",
        "assets/lucide/image.svg",
        "assets/lucide/info.svg",
        "assets/lucide/italic.svg",
        "assets/lucide/layout-dashboard.svg",
        "assets/lucide/link.svg",
        "assets/lucide/list-ordered.svg",
        "assets/lucide/list-todo.svg",
        "assets/lucide/list.svg",
        "assets/lucide/maximize-2.svg",
        "assets/lucide/minus.svg",
        "assets/lucide/paperclip.svg",
        "assets/lucide/pause.svg",
        "assets/lucide/pilcrow.svg",
        "assets/lucide/play.svg",
        "assets/lucide/plus.svg",
        "assets/lucide/search.svg",
        "assets/lucide/settings.svg",
        "assets/lucide/sliders-horizontal.svg",
        "assets/lucide/strikethrough.svg",
        "assets/lucide/sun.svg",
        "assets/lucide/table-of-contents.svg",
        "assets/lucide/table.svg",
        "assets/lucide/text-align-center.svg",
        "assets/lucide/text-align-end.svg",
        "assets/lucide/text-align-start.svg",
        "assets/lucide/text-quote.svg",
        "assets/lucide/trash-2.svg",
        "assets/lucide/triangle-alert.svg",
        "assets/lucide/video.svg",
        "assets/lucide/x.svg",
        "assets/play-circle.svg",
        "assets/volume/mute.svg",
        "assets/volume/speaker.svg",
        "assets/volume/wave-1.svg",
        "assets/volume/wave-2.svg",
        "assets/volume/wave-3.svg",
    ])
    .qt_module("Multimedia")
    .qt_module("Network")
    .qt_module("Quick")
    .qt_module("WebEngineQuick")
    .include_dir("src")
    .cpp_files([
        "src/app_lifecycle.h",
        "src/app_lifecycle.cpp",
        "src/appearance_settings.h",
        "src/appearance_settings.cpp",
        "src/cloud_files.h",
        "src/cloud_files.cpp",
        "src/general_settings.h",
        "src/general_settings.cpp",
        "src/link_thumbnail.h",
        "src/link_thumbnail.cpp",
        "src/markdown_editor_settings.h",
        "src/markdown_editor_settings.cpp",
        "src/media_image.h",
        "src/media_image.cpp",
        "src/media_viewer_scroll.h",
        "src/media_viewer_scroll.cpp",
        "src/native_blur_region.h",
        "src/native_blur_region.cpp",
        "src/trackpad_horizontal_swipe.h",
        "src/trackpad_horizontal_swipe.cpp",
        "src/web_engine.h",
        "src/web_engine.cpp",
        "src/web_media_drop.h",
        "src/web_media_drop.cpp",
        "src/window_title_bar.h",
        "src/window_title_bar.cpp",
        "src/workspace_watcher.h",
        "src/workspace_watcher.cpp",
    ])
    .files([
        "src/bookmarks.rs",
        "src/canvas_file.rs",
        "src/editor.rs",
        "src/file_snapshot.rs",
        "src/global_search.rs",
        "src/link_preview_bridge.rs",
        "src/local_note.rs",
        "src/preview_overlay.rs",
        "src/quick_open.rs",
        "src/settings_bridge.rs",
        "src/spaces.rs",
        "src/tab_manager.rs",
        "src/web_media.rs",
        "src/web_media_bridge.rs",
        "src/window_manager.rs",
    ]);
    match target_os.as_str() {
        "macos" => {
            println!("cargo:rustc-link-lib=framework=AppKit");
            println!("cargo:rustc-link-lib=framework=AVFoundation");
            println!("cargo:rustc-link-lib=framework=CoreMedia");
            println!("cargo:rustc-link-lib=framework=CoreGraphics");
            println!("cargo:rustc-link-lib=framework=ImageIO");
            println!("cargo:rustc-link-lib=framework=QuartzCore");
        }
        "windows" => println!("cargo:rustc-link-lib=dwmapi"),
        _ => {}
    }
    if target_os == "macos" {
        // The AVIF image plugin; moc gives it the static plugin entry point media_image.cpp imports.
        builder = builder.cpp_file("src/macos_image_io.h");
    }
    if kde_backdrop {
        builder = builder.qt_module("Widgets");
        println!("cargo:rustc-link-lib=KF6WindowSystem");
    }

    // Compile the Qt document and platform menu helpers with the same headers and flags as the bridge.
    unsafe {
        builder.cc_builder(|cc| {
            cc.file("src/editor_document.cpp");
            if target_os == "macos" {
                cc.file("src/macos_window_menu.mm");
                cc.file("src/macos_video_thumbnail.mm");
                cc.file("src/macos_image_io.mm");
                cc.file("src/media_viewer_scroll.mm");
                cc.file("src/trackpad_horizontal_swipe.mm");
                cc.file("src/window_backdrop.mm");
                cc.file("src/trackpad_feedback.mm");
            } else {
                cc.file("src/macos_window_menu_stub.cpp");
                cc.file("src/window_backdrop.cpp");
                if kde_backdrop {
                    cc.define("NOTES_KDE_BACKDROP", None);
                }
            }
        })
    }
    .build();
}
