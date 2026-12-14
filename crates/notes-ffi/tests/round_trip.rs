use std::{
    collections::HashMap,
    fs,
    path::{Path, PathBuf},
    sync::{Arc, Mutex},
};

use notes_ffi::{
    compute_media_layout, primary_color_presets, resolve_chosen_media_folder, settings_constants,
    validate_media_folder_path, CanvasPositionDto, CanvasRelinkResultDto,
    CanvasRenameCardResultDto, CanvasSizeDto, EntryKindDto, GuideRectDto, HttpResponseDto,
    InlineFormatDto, MediaAlignmentDto, MediaFolderModeDto, NewCanvasCardDto, NotesController,
    NotesError, PlatformHttpFetcher, PlatformTrashProvider, PresentationRequestDto,
    SearchOptionsDto, SpaceIconDto, TabKindDto, TabPlacementDto, ThemeModeDto, Utf16TextEditDto,
};

const TINY_PNG: &[u8] = b"\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR\x00\x00\x00\x01\x00\x00\x00\x01\x08\x02\x00\x00\x00\x90wS\xde";

struct TempWorkspace {
    root: PathBuf,
}

impl TempWorkspace {
    fn new(label: &str) -> Self {
        let root = std::env::temp_dir().join(format!(
            "notes_ffi_{label}_{}",
            uuid::Uuid::new_v4().simple()
        ));
        fs::create_dir_all(&root).unwrap();
        Self { root }
    }

    fn path(&self) -> &Path {
        &self.root
    }
}

impl Drop for TempWorkspace {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.root);
    }
}

#[test]
fn end_to_end_space_note_editor_search_canvas_relink_and_closed_canvas_rewrite() {
    let tmp = TempWorkspace::new("round_trip");
    let data_dir = tmp.path().join("app_data");
    let spaces_parent = tmp.path().join("spaces");
    let external_dir = tmp.path().join("external");
    fs::create_dir_all(&data_dir).unwrap();
    fs::create_dir_all(&spaces_parent).unwrap();
    fs::create_dir_all(&external_dir).unwrap();

    let controller = NotesController::new(data_dir.to_string_lossy().into_owned());
    assert_eq!(controller.version(), notes_core::core_version());
    assert!(!controller.supported_code_languages().is_empty());

    // 1. Create and open a Space, set an emoji icon, verify SpaceDto & revisions.
    let space_path = controller
        .create_space(spaces_parent.to_string_lossy().into_owned(), "Work".into())
        .expect("create space");
    assert_eq!(controller.active_workspace().as_deref(), Some(space_path.as_str()));
    controller
        .set_space_emoji(space_path.clone(), "📝".into())
        .expect("set emoji");
    let spaces = controller.spaces();
    assert_eq!(spaces.len(), 1);
    assert_eq!(spaces[0].name, "Work");
    assert_eq!(
        spaces[0].icon,
        SpaceIconDto::Emoji {
            emoji: "📝".into()
        }
    );
    let rev0 = controller.revisions();
    assert!(rev0.spaces > 0);
    assert!(rev0.workspace > 0);

    // 2. Create a note, open a NoteSession, edit with UTF-16 commands, render live presentation + math,
    //    collapse a heading, search & replace inside the note, and save.
    let note_entry = controller
        .create_markdown_file(space_path.clone())
        .expect("create note");
    assert_eq!(note_entry.kind, EntryKindDto::Markdown);

    let note = controller
        .open_note_session(note_entry.path.clone())
        .expect("open note");
    let initial_source = "# Roadmap 🚀\n\nLaunch mobile apps with $E = mc^2$.\n\n## Details\nKeep beta targets aligned.\n";
    let rev_after_edit = note
        .set_source(initial_source.to_string())
        .expect("set source");
    assert!(rev_after_edit > 1);
    assert!(note.is_modified().unwrap());

    // Apply a UTF-16 inline bold edit on "Launch" (starts after "# Roadmap 🚀\n\n" = 14 UTF-16 units).
    let launch_start = initial_source[..initial_source.find("Launch").unwrap()]
        .encode_utf16()
        .count() as i32;
    let bold_edit = note
        .toggle_inline_format(launch_start, launch_start + 6, InlineFormatDto::Bold)
        .expect("toggle bold")
        .expect("expected edit");
    assert!(note.apply_utf16_edit(bold_edit).unwrap());
    assert!(note.source().unwrap().contains("**Launch**"));

    // Live presentation produces headings, outline, and typeset math SVG/data URI.
    let presentation = note
        .live_presentation(PresentationRequestDto {
            selection_start: -1,
            selection_end: -1,
            reading_mode: false,
            table_heights: HashMap::new(),
            media_heights: HashMap::new(),
            link_color_hex: "#4275d6".into(),
            math_size: 16.0,
            math_ink_color: "#111111ff".into(),
            text_width: 600.0,
            device_pixel_ratio: 2.0,
        })
        .expect("live presentation");
    assert_eq!(presentation.headings.len(), 2);
    assert_eq!(presentation.math.len(), 1);
    assert!(presentation.math[0]
        .data_uri
        .starts_with("data:image/svg+xml,"));
    assert!(presentation.math[0].svg.contains("<svg"));
    assert_eq!(note.document_outline().unwrap().len(), 2);

    // Collapse the second heading, then search for "beta" to auto-expand it and replace with "GA".
    let toggle = note
        .toggle_heading_collapse(1, 0, 0)
        .unwrap()
        .expect("collapsible heading");
    assert!(toggle.collapsed);

    let search_hit = note
        .update_search(
            "beta".into(),
            SearchOptionsDto::default(),
            false,
            0,
            false,
            true,
            "rgba(66,117,214,0.2)".into(),
            "rgba(66,117,214,0.9)".into(),
            "rgb(255,255,255)".into(),
        )
        .unwrap();
    assert_eq!(search_hit.count, 1);
    assert!(search_hit.expanded_heading);

    let replaced = note
        .replace_active_match(
            "GA".into(),
            "rgba(66,117,214,0.2)".into(),
            "rgba(66,117,214,0.9)".into(),
            "rgb(255,255,255)".into(),
        )
        .unwrap()
        .expect("replaced active match");
    assert_eq!(replaced.replaced_count, Some(1));
    assert!(note.source().unwrap().contains("GA targets"));

    note.save().expect("save note");
    assert!(!note.is_modified().unwrap());

    // Bookmark the note and rename it; verify bookmark and open NoteSession follow.
    controller
        .add_bookmark(note_entry.path.clone())
        .expect("bookmark");
    assert!(controller.is_bookmarked(note_entry.path.clone()));
    let renamed_note_path = controller
        .rename_item(note_entry.path.clone(), "Roadmap.md".into())
        .expect("rename note");
    assert!(controller.is_bookmarked(renamed_note_path.clone()));
    assert_eq!(note.path().unwrap().as_deref(), Some(renamed_note_path.as_str()));

    // 3. Workspace search & Quick Open find the renamed, saved note.
    let ws_search = controller.search_workspace(
        vec![],
        None,
        "GA targets".into(),
        SearchOptionsDto::default(),
    );
    assert_eq!(ws_search.total_files, 1);
    assert_eq!(ws_search.groups[0].name, "Roadmap.md");

    let indexed = controller.refresh_quick_open(vec![], vec![], 0, None);
    assert!(indexed >= 1);
    let qo = controller.search_quick_open("roadmap".into(), 10);
    assert_eq!(qo.items[0].name, "Roadmap.md");

    // 4. Create two canvases referencing a workspace image + the note:
    //    one closed on disk, one open in CanvasSession.
    let img_path = Path::new(&space_path).join("diagram.png");
    fs::write(&img_path, TINY_PNG).unwrap();
    let ext_img_path = external_dir.join("updated.png");
    fs::write(&ext_img_path, TINY_PNG).unwrap();

    let closed_canvas_entry = controller
        .create_canvas_file(space_path.clone())
        .expect("create closed canvas");
    let closed_canvas = controller
        .open_canvas_session(closed_canvas_entry.path.clone())
        .expect("open closed canvas");
    let closed_card_id = closed_canvas
        .insert_card(
            NewCanvasCardDto::File {
                path: renamed_note_path.clone(),
            },
            CanvasPositionDto { x: 0.0, y: 0.0 },
            1.0,
        )
        .expect("insert markdown card");
    assert!(!closed_card_id.is_empty());
    closed_canvas.save().expect("save closed canvas");
    assert!(closed_canvas.close_session());
    // Calling a method on a closed session handle returns SessionNotFound.
    assert!(matches!(
        closed_canvas.state(),
        Err(NotesError::SessionNotFound { .. })
    ));

    let open_canvas_entry = controller
        .create_canvas_file(space_path.clone())
        .expect("create open canvas");
    let open_canvas = controller
        .open_canvas_session(open_canvas_entry.path.clone())
        .expect("open canvas");
    let text_card_id = open_canvas
        .insert_card(
            NewCanvasCardDto::Text {
                text: "Architecture".into(),
            },
            CanvasPositionDto { x: 100.0, y: 100.0 },
            1.0,
        )
        .expect("insert text card");
    let img_card_id = open_canvas
        .insert_card(
            NewCanvasCardDto::File {
                path: img_path.to_string_lossy().into_owned(),
            },
            CanvasPositionDto { x: 400.0, y: 100.0 },
            1.0,
        )
        .expect("insert image card");
    let note_card_id = open_canvas
        .insert_card(
            NewCanvasCardDto::File {
                path: renamed_note_path.clone(),
            },
            CanvasPositionDto { x: 100.0, y: 400.0 },
            1.0,
        )
        .expect("insert note card");

    // Verify geometry edit, undo/redo, and snapping guide session.
    assert!(open_canvas
        .set_geometry(
            text_card_id.clone(),
            CanvasPositionDto { x: 120.0, y: 100.0 },
            CanvasSizeDto {
                width: 240.0,
                height: 160.0
            },
        )
        .unwrap());
    assert!(open_canvas.can_undo().unwrap());
    assert!(open_canvas.undo().unwrap());
    assert!(open_canvas.can_redo().unwrap());
    assert!(open_canvas.redo().unwrap());

    open_canvas
        .begin_guide_session(vec![GuideRectDto {
            x: 120.0,
            y: 100.0,
            width: 240.0,
            height: 160.0,
        }])
        .unwrap();
    let snapped = open_canvas
        .snap_move(
            GuideRectDto {
                x: 122.0,
                y: 300.0,
                width: 200.0,
                height: 120.0,
            },
            6.0,
        )
        .unwrap();
    assert!(snapped.snapped_x);
    assert!((snapped.x - 120.0).abs() < 1e-6);
    assert!(!snapped.alignment_guides.is_empty());
    open_canvas.end_guide_session().unwrap();

    // Relink the image card to an external PNG — should import into the Space's media folder.
    let relink: CanvasRelinkResultDto = open_canvas
        .relink_card(
            img_card_id.clone(),
            ext_img_path.to_string_lossy().into_owned(),
        )
        .expect("relink card");
    assert!(relink.changed);
    assert!(relink.copied);
    assert!(Path::new(&relink.resolved_path).is_file());
    open_canvas.save().expect("save open canvas");

    // 5. Rename the referenced note via controller.rename_item -> updates BOTH the open canvas
    //    and the closed canvas on disk!
    let renamed_again = controller
        .rename_item(renamed_note_path.clone(), "LaunchPlan.md".into())
        .expect("rename note again");
    assert_eq!(note.path().unwrap().as_deref(), Some(renamed_again.as_str()));

    let open_state = open_canvas.state().unwrap();
    let open_note_card = open_state
        .cards
        .iter()
        .find(|c| c.id == note_card_id)
        .expect("note card in open canvas");
    assert_eq!(
        open_note_card.relative_path.as_deref(),
        Some("LaunchPlan.md")
    );

    // Reopen the closed canvas from disk and verify its reference was rewritten automatically.
    let reopened_closed = controller
        .open_canvas_session(closed_canvas_entry.path.clone())
        .expect("reopen closed canvas");
    let closed_state = reopened_closed.state().unwrap();
    assert_eq!(closed_state.cards.len(), 1);
    assert_eq!(
        closed_state.cards[0].relative_path.as_deref(),
        Some("LaunchPlan.md")
    );

    // Also rename a file-backed card from inside CanvasSession (base name preserves `.md`)
    // and verify FileRenamed propagation to the other open canvas.
    let rename_outcome = open_canvas
        .rename_card(note_card_id.clone(), "FinalPlan".into())
        .expect("rename card");
    assert!(matches!(
        rename_outcome,
        CanvasRenameCardResultDto::FileRenamed { .. }
    ));
    let reopened_state = reopened_closed.state().unwrap();
    assert_eq!(
        reopened_state.cards[0].relative_path.as_deref(),
        Some("FinalPlan.md")
    );

    // Cross-workspace copy & paste of a file-backed image card imports the media into Space B.
    let copy_payload = open_canvas
        .build_copy_payload(vec![img_card_id.clone()])
        .unwrap()
        .expect("copy payload");
    assert!(!copy_payload.serialized_cards.is_empty());

    let space_b = controller
        .create_space(spaces_parent.to_string_lossy().into_owned(), "Personal".into())
        .expect("create space B");
    let canvas_b_entry = controller
        .create_canvas_file(space_b.clone())
        .expect("create canvas B");
    let canvas_b = controller
        .open_canvas_session(canvas_b_entry.path.clone())
        .expect("open canvas B");
    let pasted = canvas_b
        .paste_cards(
            copy_payload.serialized_cards,
            CanvasPositionDto { x: 50.0, y: 50.0 },
        )
        .expect("paste cards")
        .expect("paste result");
    assert_eq!(pasted.ids.len(), 1);
    assert_eq!(pasted.imported_files, 1);
    let state_b = canvas_b.state().unwrap();
    assert_eq!(state_b.cards.len(), 1);
    assert!(state_b.cards[0]
        .resolved_path
        .as_deref()
        .is_some_and(|p| Path::new(p).is_file()));

    // 6. Update settings and verify persistence across controller restart.
    let mut settings = controller.settings();
    settings.appearance.theme = ThemeModeDto::Dark;
    settings.general.auto_save = false;
    let updated_settings = controller
        .update_settings(settings)
        .expect("update settings");
    assert_eq!(updated_settings.appearance.theme, ThemeModeDto::Dark);

    let reloaded = NotesController::new(data_dir.to_string_lossy().into_owned());
    assert_eq!(reloaded.settings().appearance.theme, ThemeModeDto::Dark);
    assert!(!reloaded.settings().general.auto_save);
    assert_eq!(reloaded.spaces().len(), 2);
}

#[test]
fn platform_callback_hooks_power_link_previews_and_trash() {
    struct MockHttp;
    impl PlatformHttpFetcher for MockHttp {
        fn get(&self, url: String, _max_bytes: u64) -> Result<HttpResponseDto, NotesError> {
            Ok(HttpResponseDto {
                status: 200,
                content_type: Some("text/html; charset=utf-8".into()),
                final_url: Some(url),
                body: b"<html><head><meta property=\"og:title\" content=\"HappyNotes Mobile\"></head></html>"
                    .to_vec(),
            })
        }
    }

    struct MockTrash {
        trashed: Arc<Mutex<Vec<String>>>,
    }
    impl PlatformTrashProvider for MockTrash {
        fn trash_path(&self, path: String) -> Result<(), NotesError> {
            self.trashed.lock().unwrap().push(path.clone());
            let _ = fs::remove_file(&path);
            Ok(())
        }
    }

    let tmp = TempWorkspace::new("callbacks");
    let data_dir = tmp.path().join("data");
    let spaces_dir = tmp.path().join("spaces");
    fs::create_dir_all(&data_dir).unwrap();
    fs::create_dir_all(&spaces_dir).unwrap();

    let trashed_log = Arc::new(Mutex::new(Vec::new()));
    let controller = NotesController::with_platform_hooks(
        data_dir.to_string_lossy().into_owned(),
        Some(Box::new(MockHttp)),
        Some(Box::new(MockTrash {
            trashed: Arc::clone(&trashed_log),
        })),
    );
    let space = controller
        .create_space(spaces_dir.to_string_lossy().into_owned(), "Hooks".into())
        .unwrap();

    // Link preview uses the platform HTTP callback and caches in `.happynotes/link-previews`.
    let preview = controller
        .fetch_link_preview("https://example.com/article".into())
        .expect("fetch preview");
    assert_eq!(preview.title, "HappyNotes Mobile");
    assert_eq!(preview.website, "example.com");
    assert!(preview.has_details);

    // Trashing a bookmarked note invokes the platform trash callback and prunes the bookmark.
    let note = controller.create_markdown_file(space).unwrap();
    controller.add_bookmark(note.path.clone()).unwrap();
    assert!(controller.is_bookmarked(note.path.clone()));
    controller.trash_item(note.path.clone()).unwrap();
    assert!(!controller.is_bookmarked(note.path.clone()));
    assert_eq!(trashed_log.lock().unwrap().as_slice(), &[note.path]);
}

#[test]
fn search_all_spaces_prioritizes_open_space_and_overlays_unsaved_sessions() {
    let tmp = TempWorkspace::new("multi_space_search");
    let data_dir = tmp.path().join("data");
    let spaces_dir = tmp.path().join("spaces");
    fs::create_dir_all(&data_dir).unwrap();
    fs::create_dir_all(&spaces_dir).unwrap();

    let controller = NotesController::new(data_dir.to_string_lossy().into_owned());
    let work_path = controller
        .create_space(spaces_dir.to_string_lossy().into_owned(), "Work".into())
        .unwrap();
    let personal_path = controller
        .create_space(spaces_dir.to_string_lossy().into_owned(), "Personal".into())
        .unwrap();

    // Switch back to Work as the open Space.
    controller.open_workspace(work_path.clone()).unwrap();
    controller
        .set_space_emoji(work_path.clone(), "💼".into())
        .unwrap();
    controller
        .set_space_emoji(personal_path.clone(), "🏡".into())
        .unwrap();

    // Create a matching folder and an unsaved open note in Work.
    let work_folder = PathBuf::from(&work_path).join("Travel Plans");
    fs::create_dir_all(&work_folder).unwrap();
    let work_note_entry = controller.create_markdown_file(work_path.clone()).unwrap();
    let work_note_path = controller
        .rename_item(work_note_entry.path, "Itinerary.md".into())
        .unwrap();
    let work_session = controller.open_note_session(work_note_path.clone()).unwrap();
    work_session
        .set_source("# Unsaved Travel Note\nBook travel tickets soon.".into())
        .unwrap();

    // Create a matching folder, image, and saved note in Personal.
    let personal_folder = PathBuf::from(&personal_path).join("Travel Photos");
    fs::create_dir_all(&personal_folder).unwrap();
    fs::write(personal_folder.join("TravelMap.png"), TINY_PNG).unwrap();
    fs::write(
        PathBuf::from(&personal_path).join("Packing.md"),
        "Pack travel adapter.",
    )
    .unwrap();

    // Search across all Spaces.
    let all = controller.search_all_spaces(
        Vec::new(),
        Some(work_note_path.clone()),
        "travel".into(),
        SearchOptionsDto::default(),
        false,
        Vec::new(),
    );
    assert_eq!(all.error, None);
    assert_eq!(all.open_space_name.as_deref(), Some("Work"));
    assert_eq!(all.spaces.len(), 2);

    // Open Space ("Work") comes first with its icon, folder match, and unsaved NoteSession match.
    assert!(all.spaces[0].is_open_space);
    assert_eq!(all.spaces[0].space_name, "Work");
    assert_eq!(
        all.spaces[0].icon,
        SpaceIconDto::Emoji {
            emoji: "💼".into()
        }
    );
    assert_eq!(all.spaces[0].item_matches.len(), 1);
    assert!(all.spaces[0].item_matches[0].is_dir);
    assert_eq!(all.spaces[0].item_matches[0].name, "Travel Plans");
    assert_eq!(all.spaces[0].content_groups.len(), 1);
    assert_eq!(all.spaces[0].content_groups[0].name, "Itinerary.md");
    assert!(all.spaces[0].content_groups[0].is_active_tab);
    assert_eq!(all.spaces[0].content_groups[0].match_count, 2);

    // Other Space ("Personal") is separated in second position.
    assert!(!all.spaces[1].is_open_space);
    assert_eq!(all.spaces[1].space_name, "Personal");
    assert_eq!(
        all.spaces[1].icon,
        SpaceIconDto::Emoji {
            emoji: "🏡".into()
        }
    );
    assert_eq!(all.spaces[1].item_matches.len(), 2);
    assert_eq!(all.spaces[1].item_matches[0].kind, EntryKindDto::Folder);
    assert_eq!(all.spaces[1].item_matches[1].kind, EntryKindDto::Image);
    assert_eq!(all.spaces[1].content_groups.len(), 1);
    assert_eq!(all.spaces[1].content_groups[0].name, "Packing.md");

    // current_space_only restricts results to the open Space.
    let open_only = controller.search_all_spaces(
        Vec::new(),
        Some(work_note_path),
        "travel".into(),
        SearchOptionsDto::default(),
        true,
        Vec::new(),
    );
    assert_eq!(open_only.spaces.len(), 1);
    assert!(open_only.spaces[0].is_open_space);
    assert_eq!(open_only.spaces[0].space_name, "Work");
}

fn presentation_request(start: i32, end: i32) -> PresentationRequestDto {
    PresentationRequestDto {
        selection_start: start,
        selection_end: end,
        reading_mode: false,
        table_heights: HashMap::new(),
        media_heights: HashMap::new(),
        link_color_hex: "#4275d6".into(),
        math_size: 16.0,
        math_ink_color: "#111111".into(),
        text_width: 600.0,
        device_pixel_ratio: 2.0,
    }
}

fn utf16_len(text: &str) -> i32 {
    text.encode_utf16().count() as i32
}

/// The mobile rich-block flow (iOS Milestone 4): slash commands, tables edited cell by
/// cell, code block languages, note links, media sizing, and outline/attachments.
#[test]
fn rich_block_editing_round_trips_through_the_ffi() {
    let tmp = TempWorkspace::new("rich_blocks");
    let data_dir = tmp.path().join("app_data");
    let spaces_parent = tmp.path().join("spaces");
    fs::create_dir_all(&data_dir).unwrap();
    fs::create_dir_all(&spaces_parent).unwrap();
    let controller = NotesController::new(data_dir.to_string_lossy().into_owned());
    let space = controller
        .create_space(spaces_parent.to_string_lossy().into_owned(), "Blocks".into())
        .unwrap();
    fs::write(Path::new(&space).join("photo.png"), TINY_PNG).unwrap();
    let target = controller.create_markdown_file(space.clone()).unwrap();
    let entry = controller.create_markdown_file(space.clone()).unwrap();
    let note = controller.open_note_session(entry.path.clone()).unwrap();

    let apply = |edit: Utf16TextEditDto| assert!(note.apply_utf16_edit(edit).unwrap());

    // `/table` replaces the slash query with a 3x2 table and selects the first header.
    note.set_source("/table".into()).unwrap();
    apply(note.apply_slash_command(0, 6, "table".into()).unwrap().unwrap());
    let presentation = note.live_presentation(presentation_request(-1, -1)).unwrap();
    assert_eq!(presentation.tables.len(), 1);
    let table = presentation.tables[0].clone();
    assert_eq!((table.columns, table.row_count), (3, 3));
    assert_eq!(presentation.formatting.tables.len(), 1);

    // Edit a body cell, append a row and a column, then reorder columns.
    apply(note.set_table_cell(table.start, 1, 0, "Δ | pipe".into()).unwrap().unwrap());
    assert!(note.source().unwrap().contains(r"Δ \| pipe"));
    let appended = note.table_append_row(table.start).unwrap().unwrap();
    apply(appended.edit);
    assert_eq!(appended.index, 3);
    let appended = note.table_append_column(table.start).unwrap().unwrap();
    apply(appended.edit);
    assert_eq!(appended.index, 3);
    apply(note.table_move_column(table.start, 0, 1).unwrap().unwrap());
    let table = note.live_presentation(presentation_request(-1, -1)).unwrap().tables[0].clone();
    assert_eq!((table.columns, table.row_count), (4, 4));
    let moved = table.cells.iter().find(|c| c.row == 1 && c.col == 1).unwrap();
    assert_eq!(moved.raw_text, "Δ | pipe");

    // A caret inside the cell source maps back to the live cell editor and out again.
    let in_cell = moved.edit_position;
    let live = note.prepare_live_preview(in_cell, in_cell).unwrap().unwrap();
    assert_eq!((live.table_index, live.row, live.col), (0, 1, 1));
    let source_sel = note
        .source_table_selection(table.start, 1, 1, 2, 2)
        .unwrap()
        .unwrap();
    assert!(source_sel.start > table.start && source_sel.end <= table.end);
    assert!(note.position_after_table(table.end).unwrap() < 0);
    // Rust keeps tables aligned after every cell edit, so formatting is a no-op here.
    if let Some(edit) = note.format_table(in_cell, in_cell).unwrap() {
        apply(edit);
    }

    // A code block after the table: language picker, Enter, and copy.
    let len = utf16_len(&note.source().unwrap());
    apply(Utf16TextEditDto {
        start: len,
        end: len,
        replacement: "\n/code".into(),
        selection_start: len + 6,
        selection_end: len + 6,
    });
    apply(note.apply_slash_command(len + 1, len + 6, "code".into()).unwrap().unwrap());
    let blocks = note.live_presentation(presentation_request(-1, -1)).unwrap().code_blocks;
    assert_eq!(blocks.len(), 1);
    apply(
        note.set_code_block_language(blocks[0].start, "rust".into(), -1, -1)
            .unwrap()
            .unwrap(),
    );
    let block = note.live_presentation(presentation_request(-1, -1)).unwrap().code_blocks[0].clone();
    assert_eq!(block.canonical_language, "rust");
    let body = block.opening_end + 1;
    apply(Utf16TextEditDto {
        start: body,
        end: body,
        replacement: "    main();".into(),
        selection_start: body + 11,
        selection_end: body + 11,
    });
    assert_eq!(
        note.code_block_content_at(block.start).unwrap().as_deref(),
        Some("    main();")
    );
    // Return inside the body keeps the line's indentation.
    let enter = note.code_block_enter(body + 11, body + 11).unwrap().unwrap();
    assert_eq!(enter.replacement, "\n    ");

    // `[[` note links resolve to a relative Markdown link to the chosen note.
    let len = utf16_len(&note.source().unwrap());
    apply(Utf16TextEditDto {
        start: len,
        end: len,
        replacement: "\n\n# Links\n[[Unt".into(),
        selection_start: len + 15,
        selection_end: len + 15,
    });
    let len = utf16_len(&note.source().unwrap());
    apply(
        note.insert_note_link(len - 5, len, target.path.clone(), "Target".into())
            .unwrap()
            .unwrap(),
    );
    let linked = note.source().unwrap();
    assert!(linked.contains("[Target]("), "{linked}");
    assert!(!linked.contains("[[Unt"), "{linked}");

    // Media resolves next to the note and is sized with the shared layout rules.
    let len = utf16_len(&note.source().unwrap());
    apply(Utf16TextEditDto {
        start: len,
        end: len,
        replacement: "\n\n![Photo](photo.png)\n".into(),
        selection_start: len,
        selection_end: len,
    });
    let presentation = note.live_presentation(presentation_request(0, 0)).unwrap();
    assert_eq!(presentation.media.len(), 1);
    let media = &presentation.media[0];
    assert!(!media.is_video && !media.active);
    let layout = compute_media_layout(1.0, 1.0, 600.0, media.requested_width, media.is_wiki, false);
    assert_eq!(layout.media_width, 50.0);
    let mut request = presentation_request(0, 0);
    request
        .media_heights
        .insert(media.occurrence_id.clone(), layout.total_height.ceil() as i32);
    let reserved = note.live_presentation(request).unwrap();
    assert_eq!(reserved.formatting.media[0].reserved_height, 50);
    assert_eq!(note.document_media(media.start).unwrap().items.len(), 1);
    let attachments = note.document_attachments().unwrap();
    assert!(attachments.iter().any(|a| a.is_image && a.file_name == "photo.png"));

    // Outline lists the heading; reading mode exposes rendered text for copy.
    let outline = note.document_outline().unwrap();
    assert_eq!(outline.len(), 1);
    assert_eq!(outline[0].title, "Links");
    let source = note.source().unwrap();
    let start = utf16_len(&source[..source.find("# Links").unwrap()]);
    assert_eq!(note.reading_selected_text(start, start + 7).unwrap(), "Links");
}

#[test]
fn settings_helpers_and_persistence_round_trip_through_ffi() {
    let tmp = TempWorkspace::new("settings_helpers");
    let data_dir = tmp.path().join("app_data");
    let space = tmp.path().join("space");
    let assets = space.join("Assets").join("Images");
    let reserved = space.join(".happynotes");
    let outside = tmp.path().join("outside");
    fs::create_dir_all(&data_dir).unwrap();
    fs::create_dir_all(&assets).unwrap();
    fs::create_dir_all(&reserved).unwrap();
    fs::create_dir_all(&outside).unwrap();

    let constants = settings_constants();
    assert_eq!(constants.default_media_folder_path, "Media");
    assert_eq!(constants.default_text_scale, 1.0);
    assert!(constants.min_text_scale < constants.default_text_scale);
    assert!(constants.max_text_scale > constants.default_text_scale);

    let presets = primary_color_presets();
    assert!(presets.len() >= 9);
    assert!(presets
        .iter()
        .any(|p| p.hex.eq_ignore_ascii_case(&constants.default_primary_color_hex)));
    assert!(presets
        .iter()
        .any(|p| p.hex.eq_ignore_ascii_case(&constants.grayscale_primary_color_hex)));

    let normalized = validate_media_folder_path(" /Assets\\Images/ ".into()).unwrap();
    assert_eq!(normalized.normalized, "Assets/Images");
    assert!(!normalized.used_default);

    let fallback = validate_media_folder_path("   ".into()).unwrap();
    assert_eq!(fallback.normalized, constants.default_media_folder_path);
    assert!(fallback.used_default);

    assert!(validate_media_folder_path("../escape".into()).is_err());
    assert!(validate_media_folder_path(".happynotes/media".into()).is_err());

    let root_choice = resolve_chosen_media_folder(
        space.to_string_lossy().into_owned(),
        space.to_string_lossy().into_owned(),
    )
    .unwrap();
    assert!(root_choice.is_space_root);
    assert!(root_choice.relative_path.is_empty());

    let sub_choice = resolve_chosen_media_folder(
        space.to_string_lossy().into_owned(),
        assets.to_string_lossy().into_owned(),
    )
    .unwrap();
    assert!(!sub_choice.is_space_root);
    assert_eq!(sub_choice.relative_path, "Assets/Images");

    assert!(resolve_chosen_media_folder(
        space.to_string_lossy().into_owned(),
        reserved.to_string_lossy().into_owned(),
    )
    .is_err());
    assert!(resolve_chosen_media_folder(
        space.to_string_lossy().into_owned(),
        outside.to_string_lossy().into_owned(),
    )
    .is_err());

    let controller = NotesController::new(data_dir.to_string_lossy().into_owned());
    let mut settings = controller.settings();
    settings.appearance.theme = ThemeModeDto::Dark;
    settings.appearance.primary_color = "#299760".into();
    settings.markdown_editor.text_scale = 1.25;
    settings.markdown_editor.default_source_mode = true;
    settings.markdown_editor.media_alignment = MediaAlignmentDto::Center;
    settings.general.media_folder_mode = MediaFolderModeDto::CurrentFileSubfolder;
    settings.general.media_folder_path = "/Attachments/".into();

    let saved = controller.update_settings(settings).unwrap();
    assert_eq!(saved.general.media_folder_path, "Attachments");
    assert_eq!(saved.appearance.theme, ThemeModeDto::Dark);
    assert_eq!(saved.appearance.primary_color, "#299760");
    assert_eq!(saved.markdown_editor.text_scale, 1.25);
    assert!(saved.markdown_editor.default_source_mode);
    assert_eq!(saved.markdown_editor.media_alignment, MediaAlignmentDto::Center);
    assert_eq!(
        saved.general.media_folder_mode,
        MediaFolderModeDto::CurrentFileSubfolder
    );

    // Reloading from the same data directory preserves all settings.
    let reloaded = NotesController::new(data_dir.to_string_lossy().into_owned());
    assert_eq!(reloaded.settings(), saved);
}

#[test]
fn tabs_open_select_close_move_and_feed_quick_open_through_ffi() {
    let tmp = TempWorkspace::new("tabs");
    let data_dir = tmp.path().join("app_data");
    let spaces_parent = tmp.path().join("spaces");
    fs::create_dir_all(&data_dir).unwrap();
    fs::create_dir_all(&spaces_parent).unwrap();
    let controller = NotesController::new(data_dir.to_string_lossy().into_owned());
    let space = controller
        .create_space(spaces_parent.to_string_lossy().into_owned(), "Tabs".into())
        .unwrap();
    let note = Path::new(&space).join("Ideas.md");
    let photo = Path::new(&space).join("Photo.png");
    let paper = Path::new(&space).join("Paper.pdf");
    fs::write(&note, "# Ideas").unwrap();
    fs::write(&photo, TINY_PNG).unwrap();
    fs::write(&paper, "pdf").unwrap();
    let path = |p: &Path| p.to_string_lossy().into_owned();

    let state = controller.tabs_state();
    assert!(state.tabs.is_empty() && state.is_home_selected);
    assert!(controller.can_open_in_tab(path(&note)));
    assert!(!controller.can_open_in_tab(path(&paper)));
    assert!(controller
        .open_file_tab(path(&paper), TabPlacementDto::NewTab)
        .is_err());

    let revision = controller.revisions().tabs;
    let ideas = controller
        .open_file_tab(path(&note), TabPlacementDto::SelectedTab)
        .unwrap();
    assert!(ideas.created_new);
    assert!(controller.revisions().tabs != revision);
    let empty = controller.open_empty_tab();
    let filled = controller
        .open_file_tab(path(&photo), TabPlacementDto::Reuse)
        .unwrap();
    assert_eq!(filled.tab_id, empty);
    assert_eq!(filled.kind, TabKindDto::Image);

    let state = controller.tabs_state();
    assert_eq!(state.tabs.len(), 2);
    assert_eq!(state.selected_tab_id, empty);
    assert_eq!(state.tabs[0].base_name, "Ideas");
    assert_eq!(state.tabs[0].visible_extension, ".md");
    assert_eq!(state.tabs[1].kind, TabKindDto::Image);
    assert!(state.tabs[0].path.as_deref().unwrap().ends_with("Ideas.md"));

    assert!(controller.move_tab(1, 0));
    assert_eq!(controller.tabs_state().tabs[0].id, empty);
    assert!(controller.select_tab(ideas.tab_id));
    controller.select_adjacent_tab(false);
    assert_eq!(controller.tabs_state().selected_tab_id, empty);
    controller.select_adjacent_tab(true);
    assert_eq!(controller.tabs_state().selected_tab_id, ideas.tab_id);

    controller.refresh_quick_open_from_tabs(None);
    let hits = controller.search_quick_open(String::new(), 20).items;
    let active = hits.iter().find(|hit| hit.is_active_tab).unwrap();
    assert_eq!(active.name, "Ideas.md");

    // Each tab has its own history: opening the photo in the Ideas tab pushes Ideas.
    let notes2 = Path::new(&space).join("Plan.md");
    fs::write(&notes2, "# Plan").unwrap();
    controller
        .open_file_tab(path(&notes2), TabPlacementDto::SelectedTab)
        .unwrap();
    let tab = controller
        .tabs_state()
        .tabs
        .into_iter()
        .find(|tab| tab.id == ideas.tab_id)
        .unwrap();
    assert_eq!(tab.title, "Plan.md");
    assert_eq!(tab.back.len(), 1);
    assert_eq!(tab.back[0].title, "Ideas.md");
    assert_eq!(tab.back[0].base_name, "Ideas");
    assert!(controller.tab_go_back(ideas.tab_id, 1));
    assert!(!controller.tab_go_back(ideas.tab_id, 1));
    let tab = controller.tabs_state().tabs.into_iter().find(|tab| tab.id == ideas.tab_id).unwrap();
    assert_eq!(tab.title, "Ideas.md");
    assert_eq!(tab.forward[0].title, "Plan.md");
    assert!(controller.tab_go_forward(ideas.tab_id, 1));

    let closed = controller.close_tabs(vec![ideas.tab_id]);
    assert!(closed.closed);
    assert_eq!(closed.selected_tab_id, empty);
    let closed = controller.close_tabs(vec![empty]);
    assert!(closed.is_home_selected);
    assert_eq!(closed.selected_tab_id, 0);
    assert!(controller.tabs_state().tabs.is_empty());
}

#[test]
fn media_import_and_canvas_web_preview_round_trip_through_ffi() {
    let tmp = TempWorkspace::new("canvas_media_ffi");
    let data_dir = tmp.path().join("app_data");
    let spaces_parent = tmp.path().join("spaces");
    let external_dir = tmp.path().join("external");
    fs::create_dir_all(&data_dir).unwrap();
    fs::create_dir_all(&spaces_parent).unwrap();
    fs::create_dir_all(&external_dir).unwrap();

    let controller = NotesController::new(data_dir.to_string_lossy().into_owned());
    let space = controller
        .create_space(spaces_parent.to_string_lossy().into_owned(), "Board".into())
        .unwrap();

    let external_png = external_dir.join("photo.png");
    fs::write(&external_png, TINY_PNG).unwrap();

    let canvas_entry = controller.create_canvas_file(space.clone()).unwrap();
    let imported = controller
        .import_local_media(
            external_png.to_string_lossy().into_owned(),
            Some(canvas_entry.path.clone()),
            "Photo".into(),
        )
        .expect("import external png");
    assert!(imported.copied);
    assert!(!imported.is_video);
    assert!(Path::new(&imported.path).is_file());
    assert!(imported.markdown_embed.contains("Photo"));

    let canvas = controller
        .open_canvas_session(canvas_entry.path.clone())
        .unwrap();
    let web_id = canvas
        .insert_card(
            NewCanvasCardDto::Web {
                url: "https://example.com".into(),
            },
            CanvasPositionDto { x: 40.0, y: 60.0 },
            1.0,
        )
        .unwrap();
    assert_eq!(canvas.web_preview_path(web_id.clone()).unwrap(), None);

    let saved_preview = canvas
        .save_web_preview_bytes(web_id.clone(), TINY_PNG.to_vec())
        .unwrap()
        .expect("saved preview path");
    assert!(Path::new(&saved_preview).is_file());
    assert_eq!(
        canvas.web_preview_path(web_id).unwrap().as_deref(),
        Some(saved_preview.as_str())
    );
}
