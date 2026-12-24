use std::{
    path::{Path, PathBuf},
    pin::Pin,
};

use cxx_qt::CxxQtType;
use cxx_qt_lib::{QColor, QList, QMap, QMapPair_QString_QVariant, QString, QUrl, QVariant};
use notes_core::{
    editor_session::{
        active_formats_bitmask_utf16, active_spans_summary_utf16, apply_format_action_utf16,
        apply_slash_command_utf16, code_block_content_at_utf16, code_block_enter_utf16,
        code_block_tab_utf16, collect_document_media_sequence, context_menu_selection_utf16,
        cut_paragraph_utf16, duplicate_paragraph_utf16, format_table_utf16, heading_tap_position,
        insert_code_block_utf16, insert_line_utf16, insert_note_link_utf16, insert_table_utf16,
        is_in_table_utf16, list_backspace_utf16, list_enter_utf16, list_line_content_start_utf16,
        list_shift_enter_utf16, list_tab_utf16, move_paragraph_utf16, note_link_destination,
        parse_keyed_heights, position_after_table_utf16, position_before_table_utf16,
        reading_selected_text_utf16, set_code_block_language_utf16, set_table_cell_utf16,
        source_table_selection_utf16, table_add_column_utf16, table_add_row_utf16,
        table_append_column_utf16, table_append_row_utf16, table_delete_column_utf16,
        table_delete_row_utf16, table_delete_table_utf16, table_enter_utf16,
        table_insert_line_break_utf16, table_move_column_utf16, table_tab_utf16,
        toggle_checkbox_at_utf16, toggle_format_utf16, toggle_list_utf16,
        toggle_task_completion_utf16, EditorSession, MarkdownFormatting, OutlineEntryUtf16,
        PresentationRequest, ReadingDecoration, RenderedCodeBlock, RenderedHeading,
        RenderedListMarker, RenderedMedia, RenderedTable, ResolvedMediaLink, SearchResponse,
        Utf16ListTabResult, Utf16TableTabResult, Utf16TextEdit,
    },
    math::RenderedMathOverlay,
    workspace::{collect_document_attachments, GroupedAttachment},
    ColumnSide, InlineFormat, LineInsertPosition, ListToggleKind, ParagraphDuplicateDirection,
    ParagraphMoveDirection, SearchOptions, SUPPORTED_LANGUAGES,
};

use crate::{local_note::local_path, session::default_storage_paths};

type VariantMap = QMap<QMapPair_QString_QVariant>;

#[cxx_qt::bridge]
mod ffi {
    #[derive(Debug, PartialEq, Eq)]
    struct HeadingFormat {
        start: i32,
        end: i32,
        level: u8,
        top_margin: i32,
        bottom_margin: i32,
    }

    #[derive(Debug, PartialEq, Eq)]
    struct ListBlockFormat {
        start: i32,
        end: i32,
        left_margin: i32,
        separator_pos: i32,
    }

    #[derive(Debug, PartialEq, Eq)]
    struct TableBlockFormat {
        start: i32,
        end: i32,
        header_start: i32,
        header_end: i32,
        delimiter_start: i32,
        delimiter_end: i32,
        active: bool,
        rendered_height: i32,
    }

    #[derive(Debug, PartialEq, Eq)]
    struct MediaBlockFormat {
        start: i32,
        end: i32,
        active: bool,
        reserved_height: i32,
        top_margin: i32,
        bottom_margin: i32,
    }

    #[derive(Debug, PartialEq)]
    struct InlineMathFormat {
        start: i32,
        end: i32,
        width: f64,
        ascent: f64,
        descent: f64,
    }

    #[derive(Debug, PartialEq, Eq)]
    struct CodeBlockFormat {
        has_card: bool,
        start: i32,
        end: i32,
        opening_start: i32,
        opening_end: i32,
        opening_active: bool,
        closing_start: i32,
        closing_end: i32,
        closing_active: bool,
    }

    #[derive(Debug, PartialEq, Eq)]
    struct SyntaxHighlightSpan {
        start: i32,
        end: i32,
        kind: u8,
    }

    #[derive(Debug, PartialEq, Eq)]
    struct ContextMenuHit {
        on_text: bool,
        position: i32,
    }

    struct FormattingRanges<'a> {
        headings: &'a [HeadingFormat],
        list_blocks: &'a [ListBlockFormat],
        tables: &'a [TableBlockFormat],
        media: &'a [MediaBlockFormat],
        code_blocks: &'a [CodeBlockFormat],
        syntax_tokens: &'a [SyntaxHighlightSpan],
        inline_code: &'a [i32],
        inline_math: &'a [InlineMathFormat],
        math_source: &'a [i32],
        math_tokens: &'a [SyntaxHighlightSpan],
        table_pipes: &'a [i32],
        bold: &'a [i32],
        italic: &'a [i32],
        highlight: &'a [i32],
        strikethrough: &'a [i32],
        checked_tasks: &'a [i32],
        links: &'a [i32],
        broken_links: &'a [i32],
        revealed: &'a [i32],
        hidden: &'a [i32],
        collapsed_ranges: &'a [i32],
        quotes: &'a [i32],
    }

    unsafe extern "C++" {
        include!("cxx-qt-lib/qcolor.h");
        type QColor = cxx_qt_lib::QColor;
        include!("cxx-qt-lib/qstring.h");
        type QString = cxx_qt_lib::QString;
        include!("cxx-qt-lib/qvariant.h");
        type QVariant = cxx_qt_lib::QVariant;

        include!("media_image.h");
        #[cxx_name = "registerMediaQmlTypes"]
        pub fn register_media_qml_types();

        include!("editor_document.h");
        #[cxx_name = "noteText"]
        fn note_text(document: &QVariant) -> QString;
        #[cxx_name = "replaceDocumentRange"]
        fn replace_document_range(
            document: &QVariant,
            start: i32,
            end: i32,
            replacement: &QString,
        ) -> bool;
        #[cxx_name = "setClipboardText"]
        fn set_clipboard_text(text: &QString);
        #[cxx_name = "copyReadingSelection"]
        fn copy_reading_selection(document: &QVariant, start: i32, end: i32);
        #[cxx_name = "initDocumentUndo"]
        fn init_document_undo(document: &QVariant);
        #[cxx_name = "resetDocumentUndo"]
        fn reset_document_undo(document: &QVariant);
        #[cxx_name = "canUndoDocument"]
        fn can_undo_document(document: &QVariant) -> bool;
        #[cxx_name = "canRedoDocument"]
        fn can_redo_document(document: &QVariant) -> bool;
        #[cxx_name = "undoDocument"]
        fn undo_document(document: &QVariant) -> i32;
        #[cxx_name = "redoDocument"]
        fn redo_document(document: &QVariant) -> i32;
        #[cxx_name = "visualLineStart"]
        fn visual_line_start(document: &QVariant, position: i32) -> i32;
        #[cxx_name = "isOnFirstVisualLine"]
        fn is_on_first_visual_line(document: &QVariant, position: i32) -> bool;
        #[cxx_name = "isOnLastVisualLine"]
        fn is_on_last_visual_line(document: &QVariant, position: i32) -> bool;
        #[cxx_name = "mathLineAscent"]
        fn math_line_ascent(document: &QVariant, position: i32) -> f64;
        #[cxx_name = "mediaSourceHeight"]
        fn media_source_height(document: &QVariant, position: i32) -> f64;
        #[cxx_name = "hitTestDocument"]
        fn hit_test_document(
            document: &QVariant,
            caret_position: i32,
            click_x: f64,
            click_y: f64,
            caret_x: f64,
            caret_y: f64,
            caret_height: f64,
        ) -> ContextMenuHit;
        #[cxx_name = "installContextMenuFilter"]
        fn install_context_menu_filter(item: &QVariant);
        #[cxx_name = "installOverscrollFilter"]
        fn install_overscroll_filter(item: &QVariant);
        #[cxx_name = "layoutDocument"]
        fn layout_document(document: &QVariant, page_height: f64) -> f64;

        #[cxx_name = "applyMarkdownFormatting"]
        fn apply_markdown_formatting(
            document: &QVariant,
            ranges: &FormattingRanges,
            marker_color: &QColor,
            link_color: &QColor,
            dark_mode: bool,
            reading_mode: bool,
        );
        #[cxx_name = "setParagraphFocus"]
        fn set_paragraph_focus(document: &QVariant, start: i32, end: i32, text_color: &QColor);
        #[cxx_name = "setSearchHighlights"]
        fn set_search_highlights(
            document: &QVariant,
            match_ranges: &[i32],
            active_ranges: &[i32],
            match_background: &QColor,
            active_background: &QColor,
            active_foreground: &QColor,
        );
    }

    extern "RustQt" {
        #[qobject]
        #[qml_element]
        type SpanInspector = super::SpanInspectorRust;

        #[qinvokable]
        #[cxx_name = "activeSpans"]
        fn active_spans(self: &SpanInspector, source: &QString, start: i32, end: i32) -> QString;

        #[qinvokable]
        #[cxx_name = "visualLineStart"]
        fn visual_line_start(self: &SpanInspector, document: &QVariant, position: i32) -> i32;

        #[qinvokable]
        #[cxx_name = "isOnFirstVisualLine"]
        fn is_on_first_visual_line(
            self: &SpanInspector,
            document: &QVariant,
            position: i32,
        ) -> bool;

        #[qinvokable]
        #[cxx_name = "isOnLastVisualLine"]
        fn is_on_last_visual_line(
            self: &SpanInspector,
            document: &QVariant,
            position: i32,
        ) -> bool;

        #[qinvokable]
        #[cxx_name = "headingTapPosition"]
        fn heading_tap_position(
            self: &SpanInspector,
            source: &QString,
            position: i32,
            previous_start: i32,
            previous_end: i32,
        ) -> i32;

        #[qinvokable]
        #[cxx_name = "installContextMenuFilter"]
        fn install_context_menu_filter(self: &SpanInspector, item: &QVariant);

        #[qinvokable]
        #[cxx_name = "installOverscrollFilter"]
        fn install_overscroll_filter(self: &SpanInspector, item: &QVariant);

        #[qinvokable]
        #[cxx_name = "contextMenuSelection"]
        fn context_menu_selection(
            self: &SpanInspector,
            document: &QVariant,
            selection_start: i32,
            selection_end: i32,
            formatted_start: i32,
            formatted_end: i32,
            source_mode: bool,
            caret_position: i32,
            click_x: f64,
            click_y: f64,
            caret_x: f64,
            caret_y: f64,
            caret_height: f64,
        ) -> QVariant;

        #[qinvokable]
        #[cxx_name = "isInTable"]
        fn is_in_table(self: &SpanInspector, source: &QString, start: i32, end: i32) -> bool;

        /// Bitmask of formatting active at the selection: 1 bold, 2 italic,
        /// 4 bullet list, 8 numbered list, 16 checklist, 32 strikethrough, 64 highlight, 128 link.
        /// Bits 8 and up hold the block type: 0 paragraph, 1 to 6 heading level, 7 quote,
        /// 8 bullet list, 9 numbered list, 10 checklist, 11 code, 12 mixed.
        #[qinvokable]
        #[cxx_name = "activeFormats"]
        fn active_formats(self: &SpanInspector, document: &QVariant, start: i32, end: i32) -> i32;

        /// Run a formatting toolbar action: an inline style, a link, a block type, or a block to insert.
        #[qinvokable]
        #[cxx_name = "applyFormat"]
        fn apply_format(
            self: &SpanInspector,
            document: &QVariant,
            start: i32,
            end: i32,
            action: &QString,
        ) -> QVariant;

        #[qinvokable]
        #[cxx_name = "toggleBold"]
        fn toggle_bold(
            self: &SpanInspector,
            document: &QVariant,
            start: i32,
            end: i32,
        ) -> QVariant;

        #[qinvokable]
        #[cxx_name = "toggleItalic"]
        fn toggle_italic(
            self: &SpanInspector,
            document: &QVariant,
            start: i32,
            end: i32,
        ) -> QVariant;

        #[qinvokable]
        #[cxx_name = "toggleBulletList"]
        fn toggle_bullet_list(
            self: &SpanInspector,
            document: &QVariant,
            start: i32,
            end: i32,
        ) -> QVariant;

        #[qinvokable]
        #[cxx_name = "toggleNumberedList"]
        fn toggle_numbered_list(
            self: &SpanInspector,
            document: &QVariant,
            start: i32,
            end: i32,
        ) -> QVariant;

        #[qinvokable]
        #[cxx_name = "toggleChecklist"]
        fn toggle_checklist(
            self: &SpanInspector,
            document: &QVariant,
            start: i32,
            end: i32,
        ) -> QVariant;

        #[qinvokable]
        #[cxx_name = "toggleTaskCompletion"]
        fn toggle_task_completion(
            self: &SpanInspector,
            document: &QVariant,
            start: i32,
            end: i32,
        ) -> QVariant;

        #[qinvokable]
        #[cxx_name = "toggleCheckboxAt"]
        fn toggle_checkbox_at(
            self: &SpanInspector,
            document: &QVariant,
            line_start: i32,
            selection_start: i32,
            selection_end: i32,
        ) -> QVariant;

        #[qinvokable]
        #[cxx_name = "listEnter"]
        fn list_enter(
            self: &SpanInspector,
            document: &QVariant,
            start: i32,
            end: i32,
        ) -> QVariant;

        #[qinvokable]
        #[cxx_name = "listShiftEnter"]
        fn list_shift_enter(
            self: &SpanInspector,
            document: &QVariant,
            start: i32,
            end: i32,
        ) -> QVariant;

        #[qinvokable]
        #[cxx_name = "listBackspace"]
        fn list_backspace(self: &SpanInspector, document: &QVariant, position: i32) -> QVariant;

        #[qinvokable]
        #[cxx_name = "listTab"]
        fn list_tab(
            self: &SpanInspector,
            document: &QVariant,
            start: i32,
            end: i32,
            backwards: bool,
        ) -> QVariant;

        #[qinvokable]
        #[cxx_name = "listLineContentStart"]
        fn list_line_content_start(self: &SpanInspector, source: &QString, position: i32) -> i32;

        #[qinvokable]
        #[cxx_name = "insertLineBelow"]
        fn insert_line_below(
            self: &SpanInspector,
            document: &QVariant,
            start: i32,
            end: i32,
        ) -> QVariant;

        #[qinvokable]
        #[cxx_name = "insertLineAbove"]
        fn insert_line_above(
            self: &SpanInspector,
            document: &QVariant,
            start: i32,
            end: i32,
        ) -> QVariant;

        #[qinvokable]
        #[cxx_name = "moveParagraphUp"]
        fn move_paragraph_up(
            self: &SpanInspector,
            document: &QVariant,
            start: i32,
            end: i32,
        ) -> QVariant;

        #[qinvokable]
        #[cxx_name = "moveParagraphDown"]
        fn move_paragraph_down(
            self: &SpanInspector,
            document: &QVariant,
            start: i32,
            end: i32,
        ) -> QVariant;

        #[qinvokable]
        #[cxx_name = "duplicateParagraphUp"]
        fn duplicate_paragraph_up(
            self: &SpanInspector,
            document: &QVariant,
            start: i32,
            end: i32,
        ) -> QVariant;

        #[qinvokable]
        #[cxx_name = "duplicateParagraphDown"]
        fn duplicate_paragraph_down(
            self: &SpanInspector,
            document: &QVariant,
            start: i32,
            end: i32,
        ) -> QVariant;

        #[qinvokable]
        #[cxx_name = "cutParagraph"]
        fn cut_paragraph(self: &SpanInspector, document: &QVariant, position: i32) -> QVariant;

        #[qinvokable]
        #[cxx_name = "insertTable"]
        fn insert_table(
            self: &SpanInspector,
            document: &QVariant,
            start: i32,
            end: i32,
            columns: i32,
            rows: i32,
        ) -> QVariant;

        #[qinvokable]
        #[cxx_name = "setTableCell"]
        fn set_table_cell(
            self: &SpanInspector,
            document: &QVariant,
            table_start: i32,
            row: i32,
            col: i32,
            text: &QString,
        ) -> bool;

        #[qinvokable]
        #[cxx_name = "tableAppendColumn"]
        fn table_append_column(
            self: &SpanInspector,
            document: &QVariant,
            table_start: i32,
        ) -> QVariant;

        #[qinvokable]
        #[cxx_name = "tableAppendRow"]
        fn table_append_row(
            self: &SpanInspector,
            document: &QVariant,
            table_start: i32,
        ) -> QVariant;

        #[qinvokable]
        #[cxx_name = "tableMoveColumn"]
        fn table_move_column(
            self: &SpanInspector,
            document: &QVariant,
            table_start: i32,
            from_col: i32,
            to_col: i32,
        ) -> bool;

        #[qinvokable]
        #[cxx_name = "tableArrowEntry"]
        fn table_arrow_entry(
            self: &SpanInspector,
            source: &QString,
            position: i32,
            direction: &QString,
        ) -> QVariant;

        #[qinvokable]
        #[cxx_name = "cellAtPosition"]
        fn cell_at_position(self: &SpanInspector, source: &QString, position: i32) -> QVariant;

        #[qinvokable]
        #[cxx_name = "sourceTableSelection"]
        fn source_table_selection(
            self: &SpanInspector,
            source: &QString,
            table_start: i32,
            row: i32,
            col: i32,
            start: i32,
            end: i32,
        ) -> QVariant;

        #[qinvokable]
        #[cxx_name = "prepareLivePreview"]
        fn prepare_live_preview(
            self: Pin<&mut SpanInspector>,
            source: &QString,
            start: i32,
            end: i32,
        ) -> QVariant;

        #[qinvokable]
        #[cxx_name = "positionBeforeTable"]
        fn position_before_table(
            self: &SpanInspector,
            source: &QString,
            table_start: i32,
        ) -> i32;

        #[qinvokable]
        #[cxx_name = "positionAfterTable"]
        fn position_after_table(self: &SpanInspector, source: &QString, table_end: i32) -> i32;

        #[qinvokable]
        #[cxx_name = "tableTab"]
        fn table_tab(
            self: &SpanInspector,
            document: &QVariant,
            start: i32,
            end: i32,
            backwards: bool,
        ) -> QVariant;

        #[qinvokable]
        #[cxx_name = "tableEnter"]
        fn table_enter(
            self: &SpanInspector,
            document: &QVariant,
            start: i32,
            end: i32,
        ) -> QVariant;

        #[qinvokable]
        #[cxx_name = "tableInsertLineBreak"]
        fn table_insert_line_break(
            self: &SpanInspector,
            document: &QVariant,
            start: i32,
            end: i32,
        ) -> QVariant;

        #[qinvokable]
        #[cxx_name = "tableAddRowAbove"]
        fn table_add_row_above(
            self: &SpanInspector,
            document: &QVariant,
            start: i32,
            end: i32,
        ) -> QVariant;

        #[qinvokable]
        #[cxx_name = "tableAddRowBelow"]
        fn table_add_row_below(
            self: &SpanInspector,
            document: &QVariant,
            start: i32,
            end: i32,
        ) -> QVariant;

        #[qinvokable]
        #[cxx_name = "tableDeleteRow"]
        fn table_delete_row(
            self: &SpanInspector,
            document: &QVariant,
            start: i32,
            end: i32,
        ) -> QVariant;

        #[qinvokable]
        #[cxx_name = "tableDeleteTable"]
        fn table_delete_table(
            self: &SpanInspector,
            document: &QVariant,
            start: i32,
            end: i32,
        ) -> QVariant;

        #[qinvokable]
        #[cxx_name = "tableAddColumnLeft"]
        fn table_add_column_left(
            self: &SpanInspector,
            document: &QVariant,
            start: i32,
            end: i32,
        ) -> QVariant;

        #[qinvokable]
        #[cxx_name = "tableAddColumnRight"]
        fn table_add_column_right(
            self: &SpanInspector,
            document: &QVariant,
            start: i32,
            end: i32,
        ) -> QVariant;

        #[qinvokable]
        #[cxx_name = "tableDeleteColumn"]
        fn table_delete_column(
            self: &SpanInspector,
            document: &QVariant,
            start: i32,
            end: i32,
        ) -> QVariant;

        #[qinvokable]
        #[cxx_name = "formatTable"]
        fn format_table(
            self: &SpanInspector,
            document: &QVariant,
            start: i32,
            end: i32,
        ) -> QVariant;

        #[qinvokable]
        #[cxx_name = "mediaSourceHeight"]
        fn media_source_height(self: &SpanInspector, document: &QVariant, position: i32) -> f64;

        #[qinvokable]
        #[cxx_name = "initDocumentUndo"]
        fn init_document_undo(self: &SpanInspector, document: &QVariant);

        #[qinvokable]
        #[cxx_name = "resetDocumentUndo"]
        fn reset_document_undo(self: &SpanInspector, document: &QVariant);

        #[qinvokable]
        #[cxx_name = "canUndoDocument"]
        fn can_undo_document(self: &SpanInspector, document: &QVariant) -> bool;

        #[qinvokable]
        #[cxx_name = "canRedoDocument"]
        fn can_redo_document(self: &SpanInspector, document: &QVariant) -> bool;

        #[qinvokable]
        #[cxx_name = "undoDocument"]
        fn undo_document(self: &SpanInspector, document: &QVariant) -> i32;

        #[qinvokable]
        #[cxx_name = "redoDocument"]
        fn redo_document(self: &SpanInspector, document: &QVariant) -> i32;

        #[qinvokable]
        #[cxx_name = "resetMediaState"]
        fn reset_media_state(self: Pin<&mut SpanInspector>);

        #[qinvokable]
        #[cxx_name = "setNoteFileUrl"]
        fn set_note_file_url(self: Pin<&mut SpanInspector>, url: &QString);

        #[qinvokable]
        #[cxx_name = "bindNoteFileUrl"]
        fn bind_note_file_url(self: Pin<&mut SpanInspector>, url: &QString);

        #[qinvokable]
        #[cxx_name = "relocateNoteFileUrl"]
        fn relocate_note_file_url(
            self: Pin<&mut SpanInspector>,
            old_url: &QString,
            new_url: &QString,
        );

        #[qinvokable]
        #[cxx_name = "toggleHeadingCollapse"]
        fn toggle_heading_collapse(
            self: Pin<&mut SpanInspector>,
            source: &QString,
            heading_index: i32,
            selection_start: i32,
            selection_end: i32,
        ) -> QVariant;

        #[qinvokable]
        #[cxx_name = "collapsedArrowTarget"]
        fn collapsed_arrow_target(
            self: &SpanInspector,
            source: &QString,
            position: i32,
            direction: &QString,
        ) -> i32;

        #[qinvokable]
        #[cxx_name = "repairCollapsedCaret"]
        fn repair_collapsed_caret(
            self: &SpanInspector,
            document: &QVariant,
            position: i32,
            previous_position: i32,
        ) -> i32;

        #[qinvokable]
        #[cxx_name = "reconcileCollapsedState"]
        fn reconcile_collapsed_state(self: Pin<&mut SpanInspector>, source: &QString) -> bool;

        #[qinvokable]
        #[cxx_name = "expandHeadingsForRange"]
        fn expand_headings_for_range(
            self: Pin<&mut SpanInspector>,
            source: &QString,
            start: i32,
            end: i32,
        ) -> bool;

        #[qinvokable]
        #[cxx_name = "codeLanguages"]
        fn code_languages(self: &SpanInspector) -> QVariant;

        #[qinvokable]
        #[cxx_name = "setCodeBlockLanguage"]
        fn set_code_block_language(
            self: &SpanInspector,
            document: &QVariant,
            block_start: i32,
            language: &QString,
            selection_start: i32,
            selection_end: i32,
        ) -> QVariant;

        #[qinvokable]
        #[cxx_name = "insertCodeBlock"]
        fn insert_code_block(
            self: &SpanInspector,
            document: &QVariant,
            start: i32,
            end: i32,
        ) -> QVariant;

        #[qinvokable]
        #[cxx_name = "insertNoteLink"]
        fn insert_note_link(
            self: &SpanInspector,
            document: &QVariant,
            start: i32,
            end: i32,
            note_directory: &QString,
            target_url: &QString,
            label: &QString,
        ) -> QVariant;

        #[qinvokable]
        #[cxx_name = "applySlashCommand"]
        fn apply_slash_command(
            self: &SpanInspector,
            document: &QVariant,
            start: i32,
            end: i32,
            command: &QString,
        ) -> QVariant;

        #[qinvokable]
        #[cxx_name = "codeBlockEnter"]
        fn code_block_enter(
            self: &SpanInspector,
            document: &QVariant,
            start: i32,
            end: i32,
        ) -> QVariant;

        #[qinvokable]
        #[cxx_name = "codeBlockTab"]
        fn code_block_tab(
            self: &SpanInspector,
            document: &QVariant,
            start: i32,
            end: i32,
            backwards: bool,
        ) -> QVariant;

        #[qinvokable]
        #[cxx_name = "copyCodeBlockContent"]
        fn copy_code_block_content(
            self: &SpanInspector,
            document: &QVariant,
            block_start: i32,
        ) -> bool;

        #[qinvokable]
        #[cxx_name = "layoutDocument"]
        fn layout_document(self: &SpanInspector, document: &QVariant, page_height: f64) -> f64;

        #[qinvokable]
        #[cxx_name = "documentMedia"]
        fn document_media(
            self: &SpanInspector,
            source: &QString,
            start: i32,
            note_dir: &QString,
            workspace_dir: &QString,
        ) -> QVariant;

        #[qinvokable]
        #[cxx_name = "documentAttachments"]
        fn document_attachments(
            self: &SpanInspector,
            source: &QString,
            note_dir: &QString,
            workspace_dir: &QString,
        ) -> QVariant;

        #[qinvokable]
        #[cxx_name = "documentOutline"]
        fn document_outline(self: &SpanInspector, source: &QString) -> QVariant;

        #[qinvokable]
        #[cxx_name = "updateParagraphFocus"]
        fn update_paragraph_focus(
            self: Pin<&mut SpanInspector>,
            document: &QVariant,
            source: &QString,
            start: i32,
            end: i32,
            text_color: &QColor,
        ) -> QVariant;

        #[qinvokable]
        #[cxx_name = "updateMarkdown"]
        fn update_markdown(
            self: Pin<&mut SpanInspector>,
            document: &QVariant,
            source: &QString,
            start: i32,
            end: i32,
            source_mode: bool,
            reading_mode: bool,
            marker_color: &QColor,
            link_color: &QColor,
            dark_mode: bool,
            table_heights: &QString,
            media_heights: &QString,
            note_dir: &QString,
            workspace_dir: &QString,
            math_size: f64,
            math_ink: &QColor,
            text_width: f64,
            device_pixel_ratio: f64,
        ) -> QVariant;

        #[qinvokable]
        #[cxx_name = "invalidateFormattingCache"]
        fn invalidate_formatting_cache(self: Pin<&mut SpanInspector>);

        #[qinvokable]
        #[cxx_name = "copyReadingSelection"]
        fn copy_reading_selection(self: &SpanInspector, document: &QVariant, start: i32, end: i32);

        #[qinvokable]
        #[cxx_name = "linkAt"]
        fn link_at(
            self: Pin<&mut SpanInspector>,
            document: &QVariant,
            source: &QString,
            note_url: &QString,
            position: i32,
            x: f64,
            y: f64,
            caret_x: f64,
            caret_y: f64,
            caret_height: f64,
        ) -> QString;

        #[qinvokable]
        #[cxx_name = "mediaLinkAt"]
        fn media_link_at(
            self: Pin<&mut SpanInspector>,
            document: &QVariant,
            source: &QString,
            note_dir: &QString,
            workspace_dir: &QString,
            allow_remote_media: bool,
            position: i32,
            x: f64,
            y: f64,
            caret_x: f64,
            caret_y: f64,
            caret_height: f64,
        ) -> QVariant;

        #[qinvokable]
        #[cxx_name = "resolveLink"]
        fn resolve_link(self: &SpanInspector, url: &QString, note_url: &QString) -> QString;

        #[qinvokable]
        #[cxx_name = "mathLineAscent"]
        fn math_line_ascent(self: &SpanInspector, document: &QVariant, position: i32) -> f64;

        #[qinvokable]
        #[cxx_name = "updateSearch"]
        fn update_search(
            self: Pin<&mut SpanInspector>,
            document: &QVariant,
            source: &QString,
            query: &QString,
            case_sensitive: bool,
            whole_word: bool,
            use_regex: bool,
            reading_mode: bool,
            anchor_pos: i32,
            preserve_active: bool,
            auto_expand: bool,
            match_bg: &QColor,
            active_bg: &QColor,
            active_fg: &QColor,
        ) -> QVariant;

        #[qinvokable]
        #[cxx_name = "navigateSearch"]
        fn navigate_search(
            self: Pin<&mut SpanInspector>,
            document: &QVariant,
            source: &QString,
            delta: i32,
            match_bg: &QColor,
            active_bg: &QColor,
            active_fg: &QColor,
        ) -> QVariant;

        #[qinvokable]
        #[cxx_name = "clearSearch"]
        fn clear_search(self: Pin<&mut SpanInspector>, document: &QVariant) -> bool;

        #[qinvokable]
        #[cxx_name = "replaceActiveMatch"]
        fn replace_active_match(
            self: Pin<&mut SpanInspector>,
            document: &QVariant,
            replacement: &QString,
            match_bg: &QColor,
            active_bg: &QColor,
            active_fg: &QColor,
        ) -> QVariant;

        #[qinvokable]
        #[cxx_name = "replaceAllMatches"]
        fn replace_all_matches(
            self: Pin<&mut SpanInspector>,
            document: &QVariant,
            replacement: &QString,
            match_bg: &QColor,
            active_bg: &QColor,
            active_fg: &QColor,
        ) -> QVariant;

        #[qinvokable]
        #[cxx_name = "readingSelectedText"]
        fn reading_selected_text(
            self: &SpanInspector,
            source: &QString,
            start: i32,
            end: i32,
        ) -> QString;
    }
}

pub fn register_media_qml_types() {
    ffi::register_media_qml_types();
}

pub struct SpanInspectorRust {
    session: EditorSession,
}

impl Default for SpanInspectorRust {
    fn default() -> Self {
        let collapse_path = default_storage_paths().map(|paths| paths.heading_collapse_path);
        Self {
            session: EditorSession::with_collapse_store_path(collapse_path),
        }
    }
}

impl ffi::SpanInspector {
    fn visual_line_start(&self, document: &QVariant, position: i32) -> i32 {
        ffi::visual_line_start(document, position)
    }

    fn is_on_first_visual_line(&self, document: &QVariant, position: i32) -> bool {
        ffi::is_on_first_visual_line(document, position)
    }

    fn is_on_last_visual_line(&self, document: &QVariant, position: i32) -> bool {
        ffi::is_on_last_visual_line(document, position)
    }

    fn media_source_height(&self, document: &QVariant, position: i32) -> f64 {
        ffi::media_source_height(document, position)
    }

    fn init_document_undo(&self, document: &QVariant) {
        ffi::init_document_undo(document);
    }

    fn reset_document_undo(&self, document: &QVariant) {
        ffi::reset_document_undo(document);
    }

    fn can_undo_document(&self, document: &QVariant) -> bool {
        ffi::can_undo_document(document)
    }

    fn can_redo_document(&self, document: &QVariant) -> bool {
        ffi::can_redo_document(document)
    }

    fn undo_document(&self, document: &QVariant) -> i32 {
        ffi::undo_document(document)
    }

    fn redo_document(&self, document: &QVariant) -> i32 {
        ffi::redo_document(document)
    }

    fn reset_media_state(mut self: Pin<&mut Self>) {
        self.as_mut().rust_mut().session.reset_media_state();
    }

    fn set_note_file_url(mut self: Pin<&mut Self>, url: &QString) {
        let path = note_path_from_url_qstring(url);
        self.as_mut().rust_mut().session.set_note_path(path);
    }

    fn bind_note_file_url(mut self: Pin<&mut Self>, url: &QString) {
        let path = note_path_from_url_qstring(url);
        self.as_mut().rust_mut().session.bind_note_path(path);
    }

    fn relocate_note_file_url(mut self: Pin<&mut Self>, old_url: &QString, new_url: &QString) {
        let old_path = note_path_from_url_qstring(old_url);
        let new_path = note_path_from_url_qstring(new_url);
        self.as_mut()
            .rust_mut()
            .session
            .relocate_note_path(old_path, new_path);
    }

    fn toggle_heading_collapse(
        mut self: Pin<&mut Self>,
        source: &QString,
        heading_index: i32,
        selection_start: i32,
        selection_end: i32,
    ) -> QVariant {
        let source = String::from(source);
        let Some(outcome) = self.as_mut().rust_mut().session.toggle_heading_collapse(
            &source,
            heading_index,
            selection_start,
            selection_end,
        ) else {
            return QVariant::default();
        };
        let toggled = true;
        let mut map = VariantMap::default();
        map.insert(QString::from("toggled"), QVariant::from(&toggled));
        map.insert(QString::from("collapsed"), QVariant::from(&outcome.collapsed));
        map.insert(
            QString::from("moveCursorTo"),
            QVariant::from(&outcome.move_cursor_to),
        );
        map.insert(
            QString::from("bodyStart"),
            QVariant::from(&outcome.body_start),
        );
        map.insert(QString::from("bodyEnd"), QVariant::from(&outcome.body_end));
        QVariant::from(&map)
    }

    fn collapsed_arrow_target(
        &self,
        source: &QString,
        position: i32,
        direction: &QString,
    ) -> i32 {
        self.session
            .collapsed_arrow_target(&String::from(source), position, &String::from(direction))
    }

    fn repair_collapsed_caret(
        &self,
        document: &QVariant,
        position: i32,
        previous_position: i32,
    ) -> i32 {
        let source = String::from(&ffi::note_text(document));
        self.session
            .repair_collapsed_caret(&source, position, previous_position)
    }

    fn reconcile_collapsed_state(mut self: Pin<&mut Self>, source: &QString) -> bool {
        self.as_mut()
            .rust_mut()
            .session
            .reconcile_collapsed_state(&String::from(source))
    }

    fn expand_headings_for_range(
        mut self: Pin<&mut Self>,
        source: &QString,
        start: i32,
        end: i32,
    ) -> bool {
        self.as_mut()
            .rust_mut()
            .session
            .expand_headings_for_range(&String::from(source), start, end)
    }

    fn is_in_table(&self, source: &QString, start: i32, end: i32) -> bool {
        is_in_table_utf16(&String::from(source), start, end)
    }

    fn active_formats(&self, document: &QVariant, start: i32, end: i32) -> i32 {
        active_formats_bitmask_utf16(&String::from(&ffi::note_text(document)), start, end)
    }

    fn apply_format(
        &self,
        document: &QVariant,
        start: i32,
        end: i32,
        action: &QString,
    ) -> QVariant {
        let source = String::from(&ffi::note_text(document));
        let action = String::from(action);
        commit_utf16_edit(
            document,
            apply_format_action_utf16(&source, start, end, &action),
        )
    }

    fn toggle_bold(&self, document: &QVariant, start: i32, end: i32) -> QVariant {
        let source = String::from(&ffi::note_text(document));
        commit_utf16_edit(
            document,
            toggle_format_utf16(&source, start, end, InlineFormat::Bold),
        )
    }

    fn toggle_italic(&self, document: &QVariant, start: i32, end: i32) -> QVariant {
        let source = String::from(&ffi::note_text(document));
        commit_utf16_edit(
            document,
            toggle_format_utf16(&source, start, end, InlineFormat::Italic),
        )
    }

    fn toggle_bullet_list(&self, document: &QVariant, start: i32, end: i32) -> QVariant {
        let source = String::from(&ffi::note_text(document));
        commit_utf16_edit(
            document,
            toggle_list_utf16(&source, start, end, ListToggleKind::Bullet),
        )
    }

    fn toggle_numbered_list(&self, document: &QVariant, start: i32, end: i32) -> QVariant {
        let source = String::from(&ffi::note_text(document));
        commit_utf16_edit(
            document,
            toggle_list_utf16(&source, start, end, ListToggleKind::Ordered),
        )
    }

    fn toggle_checklist(&self, document: &QVariant, start: i32, end: i32) -> QVariant {
        let source = String::from(&ffi::note_text(document));
        commit_utf16_edit(
            document,
            toggle_list_utf16(&source, start, end, ListToggleKind::Task),
        )
    }

    fn toggle_task_completion(&self, document: &QVariant, start: i32, end: i32) -> QVariant {
        let source = String::from(&ffi::note_text(document));
        commit_utf16_edit(document, toggle_task_completion_utf16(&source, start, end))
    }

    fn toggle_checkbox_at(
        &self,
        document: &QVariant,
        line_start: i32,
        selection_start: i32,
        selection_end: i32,
    ) -> QVariant {
        let source = String::from(&ffi::note_text(document));
        commit_utf16_edit(
            document,
            toggle_checkbox_at_utf16(&source, line_start, selection_start, selection_end),
        )
    }

    fn list_enter(&self, document: &QVariant, start: i32, end: i32) -> QVariant {
        let source = String::from(&ffi::note_text(document));
        commit_utf16_edit(document, list_enter_utf16(&source, start, end))
    }

    fn list_shift_enter(&self, document: &QVariant, start: i32, end: i32) -> QVariant {
        let source = String::from(&ffi::note_text(document));
        commit_utf16_edit(document, list_shift_enter_utf16(&source, start, end))
    }

    fn list_backspace(&self, document: &QVariant, position: i32) -> QVariant {
        let source = String::from(&ffi::note_text(document));
        commit_utf16_edit(document, list_backspace_utf16(&source, position))
    }

    fn list_tab(&self, document: &QVariant, start: i32, end: i32, backwards: bool) -> QVariant {
        let source = String::from(&ffi::note_text(document));
        match list_tab_utf16(&source, start, end, backwards) {
            Utf16ListTabResult::NotInList => QVariant::default(),
            Utf16ListTabResult::ConsumedNoOp => {
                let mut map = VariantMap::default();
                let handled = true;
                map.insert(QString::from("handled"), QVariant::from(&handled));
                QVariant::from(&map)
            }
            Utf16ListTabResult::Edit(edit) => {
                if !ffi::replace_document_range(
                    document,
                    edit.start,
                    edit.end,
                    &QString::from(&edit.replacement),
                ) {
                    return QVariant::default();
                }
                let mut map = VariantMap::default();
                let handled = true;
                map.insert(QString::from("handled"), QVariant::from(&handled));
                map.insert(QString::from("start"), QVariant::from(&edit.selection_start));
                map.insert(QString::from("end"), QVariant::from(&edit.selection_end));
                QVariant::from(&map)
            }
        }
    }

    fn list_line_content_start(&self, source: &QString, position: i32) -> i32 {
        list_line_content_start_utf16(&String::from(source), position)
    }

    fn insert_line_below(&self, document: &QVariant, start: i32, end: i32) -> QVariant {
        let source = String::from(&ffi::note_text(document));
        commit_utf16_edit(
            document,
            insert_line_utf16(&source, start, end, LineInsertPosition::Below),
        )
    }

    fn insert_line_above(&self, document: &QVariant, start: i32, end: i32) -> QVariant {
        let source = String::from(&ffi::note_text(document));
        commit_utf16_edit(
            document,
            insert_line_utf16(&source, start, end, LineInsertPosition::Above),
        )
    }

    fn move_paragraph_up(&self, document: &QVariant, start: i32, end: i32) -> QVariant {
        let source = String::from(&ffi::note_text(document));
        commit_utf16_edit(
            document,
            move_paragraph_utf16(&source, start, end, ParagraphMoveDirection::Up),
        )
    }

    fn move_paragraph_down(&self, document: &QVariant, start: i32, end: i32) -> QVariant {
        let source = String::from(&ffi::note_text(document));
        commit_utf16_edit(
            document,
            move_paragraph_utf16(&source, start, end, ParagraphMoveDirection::Down),
        )
    }

    fn duplicate_paragraph_up(&self, document: &QVariant, start: i32, end: i32) -> QVariant {
        let source = String::from(&ffi::note_text(document));
        commit_utf16_edit(
            document,
            duplicate_paragraph_utf16(&source, start, end, ParagraphDuplicateDirection::Up),
        )
    }

    fn duplicate_paragraph_down(&self, document: &QVariant, start: i32, end: i32) -> QVariant {
        let source = String::from(&ffi::note_text(document));
        commit_utf16_edit(
            document,
            duplicate_paragraph_utf16(&source, start, end, ParagraphDuplicateDirection::Down),
        )
    }

    fn cut_paragraph(&self, document: &QVariant, position: i32) -> QVariant {
        let source = String::from(&ffi::note_text(document));
        let Some((edit, clipboard)) = cut_paragraph_utf16(&source, position) else {
            return QVariant::default();
        };
        if !ffi::replace_document_range(
            document,
            edit.start,
            edit.end,
            &QString::from(&edit.replacement),
        ) {
            return QVariant::default();
        }
        ffi::set_clipboard_text(&QString::from(&clipboard));
        selection_variant(edit.selection_start, edit.selection_end)
    }

    fn insert_table(
        &self,
        document: &QVariant,
        start: i32,
        end: i32,
        columns: i32,
        rows: i32,
    ) -> QVariant {
        let source = String::from(&ffi::note_text(document));
        commit_utf16_edit(
            document,
            insert_table_utf16(&source, start, end, columns, rows),
        )
    }

    fn set_table_cell(
        &self,
        document: &QVariant,
        table_start: i32,
        row: i32,
        col: i32,
        text: &QString,
    ) -> bool {
        let source = String::from(&ffi::note_text(document));
        let Some(edit) = set_table_cell_utf16(&source, table_start, row, col, &String::from(text))
        else {
            return false;
        };
        ffi::replace_document_range(
            document,
            edit.start,
            edit.end,
            &QString::from(&edit.replacement),
        )
    }

    fn table_append_column(&self, document: &QVariant, table_start: i32) -> QVariant {
        let source = String::from(&ffi::note_text(document));
        let Some((edit, col)) = table_append_column_utf16(&source, table_start) else {
            return QVariant::default();
        };
        if !ffi::replace_document_range(
            document,
            edit.start,
            edit.end,
            &QString::from(&edit.replacement),
        ) {
            return QVariant::default();
        }
        let mut map = VariantMap::default();
        map.insert(QString::from("col"), QVariant::from(&col));
        QVariant::from(&map)
    }

    fn table_append_row(&self, document: &QVariant, table_start: i32) -> QVariant {
        let source = String::from(&ffi::note_text(document));
        let Some((edit, row)) = table_append_row_utf16(&source, table_start) else {
            return QVariant::default();
        };
        if !ffi::replace_document_range(
            document,
            edit.start,
            edit.end,
            &QString::from(&edit.replacement),
        ) {
            return QVariant::default();
        }
        let mut map = VariantMap::default();
        map.insert(QString::from("row"), QVariant::from(&row));
        QVariant::from(&map)
    }

    fn table_move_column(
        &self,
        document: &QVariant,
        table_start: i32,
        from_col: i32,
        to_col: i32,
    ) -> bool {
        let source = String::from(&ffi::note_text(document));
        let Some(edit) = table_move_column_utf16(&source, table_start, from_col, to_col) else {
            return false;
        };
        ffi::replace_document_range(
            document,
            edit.start,
            edit.end,
            &QString::from(&edit.replacement),
        )
    }

    fn table_arrow_entry(
        &self,
        source: &QString,
        position: i32,
        direction: &QString,
    ) -> QVariant {
        let Some(entry) =
            self.session
                .table_arrow_entry(&String::from(source), position, &String::from(direction))
        else {
            return QVariant::default();
        };
        let mut map = VariantMap::default();
        map.insert(QString::from("tableIndex"), QVariant::from(&entry.table_index));
        map.insert(QString::from("row"), QVariant::from(&entry.row));
        map.insert(QString::from("col"), QVariant::from(&entry.col));
        map.insert(QString::from("atEnd"), QVariant::from(&entry.at_end));
        QVariant::from(&map)
    }

    fn cell_at_position(&self, source: &QString, position: i32) -> QVariant {
        let Some(cell) = self
            .session
            .cell_at_position(&String::from(source), position)
        else {
            return QVariant::default();
        };
        let mut map = VariantMap::default();
        map.insert(QString::from("tableIndex"), QVariant::from(&cell.table_index));
        map.insert(QString::from("row"), QVariant::from(&cell.row));
        map.insert(QString::from("col"), QVariant::from(&cell.col));
        QVariant::from(&map)
    }

    fn source_table_selection(
        &self,
        source: &QString,
        table_start: i32,
        row: i32,
        col: i32,
        start: i32,
        end: i32,
    ) -> QVariant {
        let Some((s, e)) =
            source_table_selection_utf16(&String::from(source), table_start, row, col, start, end)
        else {
            return QVariant::default();
        };
        selection_variant(s, e)
    }

    fn prepare_live_preview(
        mut self: Pin<&mut Self>,
        source: &QString,
        start: i32,
        end: i32,
    ) -> QVariant {
        let Some(sel) =
            self.as_mut()
                .rust_mut()
                .session
                .prepare_live_preview(&String::from(source), start, end)
        else {
            return QVariant::default();
        };
        let mut map = VariantMap::default();
        for (key, value) in [
            ("tableIndex", sel.table_index),
            ("row", sel.row),
            ("col", sel.col),
            ("start", sel.start),
            ("end", sel.end),
        ] {
            map.insert(QString::from(key), QVariant::from(&value));
        }
        QVariant::from(&map)
    }

    fn position_before_table(&self, source: &QString, table_start: i32) -> i32 {
        position_before_table_utf16(&String::from(source), table_start)
    }

    fn position_after_table(&self, source: &QString, table_end: i32) -> i32 {
        position_after_table_utf16(&String::from(source), table_end)
    }

    fn table_tab(&self, document: &QVariant, start: i32, end: i32, backwards: bool) -> QVariant {
        let source = String::from(&ffi::note_text(document));
        let Some(nav) = table_tab_utf16(&source, start, end, backwards) else {
            return QVariant::default();
        };
        match nav {
            Utf16TableTabResult::MoveSelection(s, e) => selection_variant(s, e),
            Utf16TableTabResult::Edit(edit) => commit_utf16_edit(document, Some(edit)),
        }
    }

    fn table_enter(&self, document: &QVariant, start: i32, end: i32) -> QVariant {
        let source = String::from(&ffi::note_text(document));
        commit_utf16_edit(document, table_enter_utf16(&source, start, end))
    }

    fn table_insert_line_break(&self, document: &QVariant, start: i32, end: i32) -> QVariant {
        let source = String::from(&ffi::note_text(document));
        commit_utf16_edit(document, table_insert_line_break_utf16(&source, start, end))
    }

    fn table_add_row_above(&self, document: &QVariant, start: i32, end: i32) -> QVariant {
        let source = String::from(&ffi::note_text(document));
        commit_utf16_edit(
            document,
            table_add_row_utf16(&source, start, end, LineInsertPosition::Above),
        )
    }

    fn table_add_row_below(&self, document: &QVariant, start: i32, end: i32) -> QVariant {
        let source = String::from(&ffi::note_text(document));
        commit_utf16_edit(
            document,
            table_add_row_utf16(&source, start, end, LineInsertPosition::Below),
        )
    }

    fn table_delete_row(&self, document: &QVariant, start: i32, end: i32) -> QVariant {
        let source = String::from(&ffi::note_text(document));
        commit_utf16_edit(document, table_delete_row_utf16(&source, start, end))
    }

    fn table_delete_table(&self, document: &QVariant, start: i32, end: i32) -> QVariant {
        let source = String::from(&ffi::note_text(document));
        commit_utf16_edit(document, table_delete_table_utf16(&source, start, end))
    }

    fn table_add_column_left(&self, document: &QVariant, start: i32, end: i32) -> QVariant {
        let source = String::from(&ffi::note_text(document));
        commit_utf16_edit(
            document,
            table_add_column_utf16(&source, start, end, ColumnSide::Left),
        )
    }

    fn table_add_column_right(&self, document: &QVariant, start: i32, end: i32) -> QVariant {
        let source = String::from(&ffi::note_text(document));
        commit_utf16_edit(
            document,
            table_add_column_utf16(&source, start, end, ColumnSide::Right),
        )
    }

    fn table_delete_column(&self, document: &QVariant, start: i32, end: i32) -> QVariant {
        let source = String::from(&ffi::note_text(document));
        commit_utf16_edit(document, table_delete_column_utf16(&source, start, end))
    }

    fn format_table(&self, document: &QVariant, start: i32, end: i32) -> QVariant {
        let source = String::from(&ffi::note_text(document));
        commit_utf16_edit(document, format_table_utf16(&source, start, end))
    }

    fn heading_tap_position(
        &self,
        source: &QString,
        position: i32,
        previous_start: i32,
        previous_end: i32,
    ) -> i32 {
        heading_tap_position(
            &String::from(source),
            position,
            previous_start..previous_end,
        )
    }

    fn install_context_menu_filter(&self, item: &QVariant) {
        ffi::install_context_menu_filter(item);
    }

    fn install_overscroll_filter(&self, item: &QVariant) {
        ffi::install_overscroll_filter(item);
    }

    #[allow(clippy::too_many_arguments)]
    fn context_menu_selection(
        &self,
        document: &QVariant,
        selection_start: i32,
        selection_end: i32,
        formatted_start: i32,
        formatted_end: i32,
        source_mode: bool,
        caret_position: i32,
        click_x: f64,
        click_y: f64,
        caret_x: f64,
        caret_y: f64,
        caret_height: f64,
    ) -> QVariant {
        let source = String::from(&ffi::note_text(document));
        let hit = ffi::hit_test_document(
            document,
            caret_position,
            click_x,
            click_y,
            caret_x,
            caret_y,
            caret_height,
        );
        let Some((start, end)) = context_menu_selection_utf16(
            &source,
            selection_start,
            selection_end,
            formatted_start,
            formatted_end,
            source_mode,
            hit.on_text,
            hit.position,
        ) else {
            return QVariant::default();
        };
        selection_variant(start, end)
    }

    fn code_languages(&self) -> QVariant {
        let mut list = QList::<QVariant>::default();
        for info in SUPPORTED_LANGUAGES {
            let mut map = VariantMap::default();
            map.insert(QString::from("id"), QVariant::from(&QString::from(info.id)));
            map.insert(
                QString::from("name"),
                QVariant::from(&QString::from(info.display_name)),
            );
            let aliases = info.aliases.join(" ");
            map.insert(
                QString::from("aliases"),
                QVariant::from(&QString::from(aliases.as_str())),
            );
            list.append(QVariant::from(&map));
        }
        QVariant::from(&list)
    }

    fn set_code_block_language(
        &self,
        document: &QVariant,
        block_start: i32,
        language: &QString,
        selection_start: i32,
        selection_end: i32,
    ) -> QVariant {
        let source = String::from(&ffi::note_text(document));
        let target_lang = String::from(language);
        commit_utf16_edit(
            document,
            set_code_block_language_utf16(
                &source,
                block_start,
                &target_lang,
                selection_start,
                selection_end,
            ),
        )
    }

    fn insert_code_block(&self, document: &QVariant, start: i32, end: i32) -> QVariant {
        let source = String::from(&ffi::note_text(document));
        commit_utf16_edit(document, insert_code_block_utf16(&source, start, end))
    }

    fn code_block_enter(&self, document: &QVariant, start: i32, end: i32) -> QVariant {
        let source = String::from(&ffi::note_text(document));
        commit_utf16_edit(document, code_block_enter_utf16(&source, start, end))
    }

    fn apply_slash_command(
        &self,
        document: &QVariant,
        start: i32,
        end: i32,
        command: &QString,
    ) -> QVariant {
        let source = String::from(&ffi::note_text(document));
        commit_utf16_edit(
            document,
            apply_slash_command_utf16(&source, start, end, &String::from(command)),
        )
    }

    fn insert_note_link(
        &self,
        document: &QVariant,
        start: i32,
        end: i32,
        note_directory: &QString,
        target_url: &QString,
        label: &QString,
    ) -> QVariant {
        let target_qurl = QUrl::from(target_url);
        let Ok(target_path) = local_path(&target_qurl) else {
            return QVariant::default();
        };
        let note_dir_str = String::from(note_directory);
        let note_dir_path = (!note_dir_str.is_empty()).then(|| Path::new(note_dir_str.as_str()));
        let Some(destination) = note_link_destination(note_dir_path, &target_path) else {
            return QVariant::default();
        };
        let source = String::from(&ffi::note_text(document));
        commit_utf16_edit(
            document,
            insert_note_link_utf16(&source, start, end, &String::from(label), &destination),
        )
    }

    fn code_block_tab(
        &self,
        document: &QVariant,
        start: i32,
        end: i32,
        backwards: bool,
    ) -> QVariant {
        let source = String::from(&ffi::note_text(document));
        commit_utf16_edit(
            document,
            code_block_tab_utf16(&source, start, end, backwards),
        )
    }

    fn copy_code_block_content(&self, document: &QVariant, block_start: i32) -> bool {
        let source = String::from(&ffi::note_text(document));
        let Some(text) = code_block_content_at_utf16(&source, block_start) else {
            return false;
        };
        ffi::set_clipboard_text(&QString::from(&text));
        true
    }

    fn layout_document(&self, document: &QVariant, page_height: f64) -> f64 {
        ffi::layout_document(document, page_height)
    }

    fn copy_reading_selection(&self, document: &QVariant, start: i32, end: i32) {
        ffi::copy_reading_selection(document, start, end);
    }

    #[allow(clippy::too_many_arguments)]
    fn link_at(
        mut self: Pin<&mut Self>,
        document: &QVariant,
        source: &QString,
        note_url: &QString,
        position: i32,
        x: f64,
        y: f64,
        caret_x: f64,
        caret_y: f64,
        caret_height: f64,
    ) -> QString {
        let hit = ffi::hit_test_document(document, position, x, y, caret_x, caret_y, caret_height);
        if !hit.on_text {
            return QString::default();
        }
        let source_str = String::from(source);
        self.as_mut()
            .rust_mut()
            .session
            .link_at_position(&source_str, hit.position)
            .map_or_else(QString::default, |url| {
                resolved_link_url(note_url, &QUrl::from(&url))
            })
    }

    #[allow(clippy::too_many_arguments)]
    fn media_link_at(
        mut self: Pin<&mut Self>,
        document: &QVariant,
        source: &QString,
        note_dir: &QString,
        workspace_dir: &QString,
        allow_remote_media: bool,
        position: i32,
        x: f64,
        y: f64,
        caret_x: f64,
        caret_y: f64,
        caret_height: f64,
    ) -> QVariant {
        let hit = ffi::hit_test_document(document, position, x, y, caret_x, caret_y, caret_height);
        if !hit.on_text {
            return QVariant::default();
        }
        let source_str = String::from(source);
        let note_dir_str = String::from(note_dir);
        let workspace_dir_str = String::from(workspace_dir);
        let note_dir_path = (!note_dir_str.is_empty()).then(|| Path::new(&note_dir_str));
        let workspace_dir_path =
            (!workspace_dir_str.is_empty()).then(|| Path::new(&workspace_dir_str));
        let Some(resolved) = self.as_mut().rust_mut().session.media_link_at_position(
            &source_str,
            hit.position,
            note_dir_path,
            workspace_dir_path,
            allow_remote_media,
        ) else {
            return QVariant::default();
        };
        resolved_media_link_variant(&resolved)
    }

    fn resolve_link(&self, url: &QString, note_url: &QString) -> QString {
        resolved_link_url(note_url, &QUrl::from(url))
    }

    fn math_line_ascent(&self, document: &QVariant, position: i32) -> f64 {
        ffi::math_line_ascent(document, position)
    }

    #[allow(clippy::too_many_arguments)]
    fn update_search(
        mut self: Pin<&mut Self>,
        document: &QVariant,
        source: &QString,
        query: &QString,
        case_sensitive: bool,
        whole_word: bool,
        use_regex: bool,
        reading_mode: bool,
        anchor_pos: i32,
        preserve_active: bool,
        auto_expand: bool,
        match_bg: &QColor,
        active_bg: &QColor,
        active_fg: &QColor,
    ) -> QVariant {
        let resp = self.as_mut().rust_mut().session.update_search(
            &String::from(source),
            &String::from(query),
            SearchOptions {
                case_sensitive,
                whole_word,
                use_regex,
            },
            reading_mode,
            anchor_pos,
            preserve_active,
            auto_expand,
            qcolor_css(match_bg),
            qcolor_css(active_bg),
            qcolor_css(active_fg),
        );
        ffi::set_search_highlights(
            document,
            &resp.match_utf16_ranges,
            &resp.active_utf16_ranges,
            match_bg,
            active_bg,
            active_fg,
        );
        search_response_variant(&resp)
    }

    fn navigate_search(
        mut self: Pin<&mut Self>,
        document: &QVariant,
        source: &QString,
        delta: i32,
        match_bg: &QColor,
        active_bg: &QColor,
        active_fg: &QColor,
    ) -> QVariant {
        let resp = self.as_mut().rust_mut().session.navigate_search(
            &String::from(source),
            delta,
            qcolor_css(match_bg),
            qcolor_css(active_bg),
            qcolor_css(active_fg),
        );
        if resp.count > 0 {
            ffi::set_search_highlights(
                document,
                &resp.match_utf16_ranges,
                &resp.active_utf16_ranges,
                match_bg,
                active_bg,
                active_fg,
            );
        }
        search_response_variant(&resp)
    }

    fn clear_search(mut self: Pin<&mut Self>, document: &QVariant) -> bool {
        let had_table = self.as_mut().rust_mut().session.clear_search();
        let transparent = QColor::from_rgba(0, 0, 0, 0);
        ffi::set_search_highlights(document, &[], &[], &transparent, &transparent, &transparent);
        had_table
    }

    fn replace_active_match(
        mut self: Pin<&mut Self>,
        document: &QVariant,
        replacement: &QString,
        match_bg: &QColor,
        active_bg: &QColor,
        active_fg: &QColor,
    ) -> QVariant {
        let source = String::from(&ffi::note_text(document));
        let Some((edit, next_anchor_byte)) = self
            .session
            .compute_replace_active_match(&source, &String::from(replacement))
        else {
            return QVariant::default();
        };
        if !ffi::replace_document_range(
            document,
            edit.start,
            edit.end,
            &QString::from(&edit.replacement),
        ) {
            return QVariant::default();
        }
        let new_source = String::from(&ffi::note_text(document));
        let resp = self.as_mut().rust_mut().session.finish_replace_active_match(
            &new_source,
            next_anchor_byte,
            qcolor_css(match_bg),
            qcolor_css(active_bg),
            qcolor_css(active_fg),
        );
        ffi::set_search_highlights(
            document,
            &resp.match_utf16_ranges,
            &resp.active_utf16_ranges,
            match_bg,
            active_bg,
            active_fg,
        );
        search_response_variant(&resp)
    }

    fn replace_all_matches(
        mut self: Pin<&mut Self>,
        document: &QVariant,
        replacement: &QString,
        match_bg: &QColor,
        active_bg: &QColor,
        active_fg: &QColor,
    ) -> QVariant {
        let source = String::from(&ffi::note_text(document));
        let Some((edit, replaced_count)) = self
            .session
            .compute_replace_all_matches(&source, &String::from(replacement))
        else {
            return QVariant::default();
        };
        if !ffi::replace_document_range(
            document,
            edit.start,
            edit.end,
            &QString::from(&edit.replacement),
        ) {
            return QVariant::default();
        }
        let new_source = String::from(&ffi::note_text(document));
        let resp = self.as_mut().rust_mut().session.finish_replace_all_matches(
            &new_source,
            replaced_count,
            qcolor_css(match_bg),
            qcolor_css(active_bg),
            qcolor_css(active_fg),
        );
        ffi::set_search_highlights(
            document,
            &resp.match_utf16_ranges,
            &resp.active_utf16_ranges,
            match_bg,
            active_bg,
            active_fg,
        );
        search_response_variant(&resp)
    }

    fn reading_selected_text(&self, source: &QString, start: i32, end: i32) -> QString {
        let text = reading_selected_text_utf16(&String::from(source), start, end);
        QString::from(text.as_str())
    }

    fn document_media(
        &self,
        source: &QString,
        start: i32,
        note_dir: &QString,
        workspace_dir: &QString,
    ) -> QVariant {
        let source = String::from(source);
        let note_dir = String::from(note_dir);
        let workspace_dir = String::from(workspace_dir);
        let (resolved_items, index) = collect_document_media_sequence(
            &source,
            start,
            (!note_dir.is_empty()).then(|| Path::new(&note_dir)),
            (!workspace_dir.is_empty()).then(|| Path::new(&workspace_dir)),
        );
        document_media_sequence_variant(&resolved_items, index)
    }

    fn document_attachments(
        &self,
        source: &QString,
        note_dir: &QString,
        workspace_dir: &QString,
    ) -> QVariant {
        let source = String::from(source);
        let note_dir = String::from(note_dir);
        let workspace_dir = String::from(workspace_dir);
        let grouped = collect_document_attachments(
            &source,
            (!note_dir.is_empty()).then(|| Path::new(&note_dir)),
            (!workspace_dir.is_empty()).then(|| Path::new(&workspace_dir)),
        );
        document_attachments_variant(&grouped)
    }

    fn document_outline(&self, source: &QString) -> QVariant {
        let entries = self.session.document_outline(&String::from(source));
        document_outline_variant(&entries)
    }

    fn update_paragraph_focus(
        mut self: Pin<&mut Self>,
        document: &QVariant,
        source: &QString,
        start: i32,
        end: i32,
        text_color: &QColor,
    ) -> QVariant {
        let text = String::from(source);
        if let Some((focus_start, focus_end)) =
            self.as_mut()
                .rust_mut()
                .session
                .paragraph_focus_range(&text, start, end)
        {
            ffi::set_paragraph_focus(document, focus_start, focus_end, text_color);
            return selection_variant(focus_start, focus_end);
        }
        ffi::set_paragraph_focus(document, -1, -1, text_color);
        QVariant::default()
    }

    fn invalidate_formatting_cache(mut self: Pin<&mut Self>) {
        self.as_mut()
            .rust_mut()
            .session
            .invalidate_formatting_cache();
    }

    #[allow(clippy::too_many_arguments)]
    fn update_markdown(
        mut self: Pin<&mut Self>,
        document: &QVariant,
        source: &QString,
        start: i32,
        end: i32,
        source_mode: bool,
        reading_mode: bool,
        marker_color: &QColor,
        link_color: &QColor,
        dark_mode: bool,
        table_heights: &QString,
        media_heights: &QString,
        note_dir: &QString,
        workspace_dir: &QString,
        math_size: f64,
        math_ink: &QColor,
        text_width: f64,
        device_pixel_ratio: f64,
    ) -> QVariant {
        let source_str = String::from(source);
        let note_dir_str = String::from(note_dir);
        let workspace_dir_str = String::from(workspace_dir);
        let note_dir_path = (!note_dir_str.is_empty()).then(|| Path::new(note_dir_str.as_str()));
        let workspace_dir_path =
            (!workspace_dir_str.is_empty()).then(|| Path::new(workspace_dir_str.as_str()));

        if source_mode {
            let mut rust = self.as_mut().rust_mut();
            let formatting = rust.session.update_source_formatting(
                &source_str,
                note_dir_path,
                workspace_dir_path,
            );
            apply_formatting_to_document(
                document,
                formatting,
                marker_color,
                link_color,
                dark_mode,
                false,
            );
            return QVariant::default();
        }

        let heights = parse_keyed_heights(&String::from(table_heights));
        let media_h = parse_keyed_heights(&String::from(media_heights));
        let link_hex = qcolor_rgb_hex(link_color);
        let math_ink_hex = qcolor_rgba_hex(math_ink);
        let presentation = self
            .as_mut()
            .rust_mut()
            .session
            .update_live_presentation(PresentationRequest {
                source: &source_str,
                selection_start: start,
                selection_end: end,
                reading_mode,
                table_heights: &heights,
                media_heights: &media_h,
                link_color_hex: &link_hex,
                note_dir: note_dir_path,
                workspace_dir: workspace_dir_path,
                math_size,
                math_ink_color: &math_ink_hex,
                text_width,
                device_pixel_ratio,
            });

        apply_formatting_to_document(
            document,
            &presentation.formatting,
            marker_color,
            link_color,
            dark_mode,
            reading_mode,
        );

        let mut response = VariantMap::default();
        response.insert(
            QString::from("math"),
            QVariant::from(&rendered_math_variant(&presentation.math)),
        );
        response.insert(
            QString::from("readingDecorations"),
            QVariant::from(&reading_decorations_variant(
                &presentation.formatting.reading_decorations,
            )),
        );
        // Flat [start, end, ...] UTF-16 ranges of markers rendered invisible, for caret stepping.
        let mut hidden_syntax = QList::<QVariant>::default();
        for position in &presentation.formatting.hidden {
            hidden_syntax.append(QVariant::from(position));
        }
        response.insert(
            QString::from("hiddenSyntax"),
            QVariant::from(&hidden_syntax),
        );
        response.insert(
            QString::from("tables"),
            rendered_tables_variant(&presentation.tables),
        );
        response.insert(
            QString::from("media"),
            rendered_media_variant(&presentation.media),
        );
        response.insert(
            QString::from("listMarkers"),
            rendered_list_markers_variant(&presentation.list_markers),
        );
        response.insert(
            QString::from("headings"),
            rendered_headings_variant(&presentation.headings),
        );
        response.insert(
            QString::from("codeBlocks"),
            rendered_code_blocks_variant(&presentation.code_blocks),
        );
        QVariant::from(&response)
    }

    fn active_spans(&self, source: &QString, start: i32, end: i32) -> QString {
        QString::from(active_spans_summary_utf16(&String::from(source), start, end).as_str())
    }
}

// -----------------------------------------------------------------------------
// Qt type conversion & document bridge helpers
// -----------------------------------------------------------------------------

fn note_path_from_url_qstring(url: &QString) -> Option<PathBuf> {
    let raw = String::from(url);
    if raw.trim().is_empty() {
        return None;
    }
    let qurl = QUrl::from(url);
    if let Ok(path) = local_path(&qurl) {
        Some(path)
    } else {
        Some(PathBuf::from(raw))
    }
}

fn resolved_link_url(note_url: &QString, url: &QUrl) -> QString {
    let url = QUrl::from(note_url).resolved(url);
    QString::from(url.to_encoded().to_string())
}

fn qcolor_rgb_hex(color: &QColor) -> String {
    format!(
        "#{:02x}{:02x}{:02x}",
        color.red().clamp(0, 255),
        color.green().clamp(0, 255),
        color.blue().clamp(0, 255)
    )
}

fn qcolor_rgba_hex(color: &QColor) -> String {
    format!(
        "#{:02x}{:02x}{:02x}{:02x}",
        color.red().clamp(0, 255),
        color.green().clamp(0, 255),
        color.blue().clamp(0, 255),
        color.alpha().clamp(0, 255)
    )
}

fn qcolor_css(color: &QColor) -> String {
    let r = color.red().clamp(0, 255);
    let g = color.green().clamp(0, 255);
    let b = color.blue().clamp(0, 255);
    let a = color.alpha().clamp(0, 255);
    if a == 255 {
        format!("rgb({r}, {g}, {b})")
    } else {
        format!("rgba({r}, {g}, {b}, {:.3})", f64::from(a) / 255.0)
    }
}

fn selection_variant(start: i32, end: i32) -> QVariant {
    let mut selection = VariantMap::default();
    selection.insert(QString::from("start"), QVariant::from(&start));
    selection.insert(QString::from("end"), QVariant::from(&end));
    QVariant::from(&selection)
}

fn commit_utf16_edit(document: &QVariant, edit: Option<Utf16TextEdit>) -> QVariant {
    let Some(edit) = edit else {
        return QVariant::default();
    };
    if !ffi::replace_document_range(
        document,
        edit.start,
        edit.end,
        &QString::from(&edit.replacement),
    ) {
        return QVariant::default();
    }
    selection_variant(edit.selection_start, edit.selection_end)
}

fn apply_formatting_to_document(
    document: &QVariant,
    formatting: &MarkdownFormatting,
    marker_color: &QColor,
    link_color: &QColor,
    dark_mode: bool,
    reading_mode: bool,
) {
    let headings: Vec<ffi::HeadingFormat> = formatting
        .headings
        .iter()
        .map(|h| ffi::HeadingFormat {
            start: h.start,
            end: h.end,
            level: h.level,
            top_margin: h.top_margin,
            bottom_margin: h.bottom_margin,
        })
        .collect();
    let list_blocks: Vec<ffi::ListBlockFormat> = formatting
        .list_blocks
        .iter()
        .map(|b| ffi::ListBlockFormat {
            start: b.start,
            end: b.end,
            left_margin: b.left_margin,
            separator_pos: b.separator_pos,
        })
        .collect();
    let tables: Vec<ffi::TableBlockFormat> = formatting
        .tables
        .iter()
        .map(|t| ffi::TableBlockFormat {
            start: t.start,
            end: t.end,
            header_start: t.header_start,
            header_end: t.header_end,
            delimiter_start: t.delimiter_start,
            delimiter_end: t.delimiter_end,
            active: t.active,
            rendered_height: t.rendered_height,
        })
        .collect();
    let media: Vec<ffi::MediaBlockFormat> = formatting
        .media
        .iter()
        .map(|m| ffi::MediaBlockFormat {
            start: m.start,
            end: m.end,
            active: m.active,
            reserved_height: m.reserved_height,
            top_margin: m.top_margin,
            bottom_margin: m.bottom_margin,
        })
        .collect();
    let code_blocks: Vec<ffi::CodeBlockFormat> = formatting
        .code_blocks
        .iter()
        .map(|c| ffi::CodeBlockFormat {
            has_card: c.has_card,
            start: c.start,
            end: c.end,
            opening_start: c.opening_start,
            opening_end: c.opening_end,
            opening_active: c.opening_active,
            closing_start: c.closing_start,
            closing_end: c.closing_end,
            closing_active: c.closing_active,
        })
        .collect();
    let syntax_tokens: Vec<ffi::SyntaxHighlightSpan> = formatting
        .syntax_tokens
        .iter()
        .map(|s| ffi::SyntaxHighlightSpan {
            start: s.start,
            end: s.end,
            kind: s.kind,
        })
        .collect();
    let inline_math: Vec<ffi::InlineMathFormat> = formatting
        .inline_math
        .iter()
        .map(|m| ffi::InlineMathFormat {
            start: m.start,
            end: m.end,
            width: m.width,
            ascent: m.ascent,
            descent: m.descent,
        })
        .collect();
    let math_tokens: Vec<ffi::SyntaxHighlightSpan> = formatting
        .math_tokens
        .iter()
        .map(|s| ffi::SyntaxHighlightSpan {
            start: s.start,
            end: s.end,
            kind: s.kind,
        })
        .collect();

    let quotes: Vec<i32> = formatting
        .reading_decorations
        .iter()
        .filter(|decoration| decoration.kind == "quote")
        .flat_map(|quote| [quote.start, quote.end])
        .collect();

    let ranges = ffi::FormattingRanges {
        headings: &headings,
        list_blocks: &list_blocks,
        tables: &tables,
        media: &media,
        code_blocks: &code_blocks,
        syntax_tokens: &syntax_tokens,
        inline_code: &formatting.inline_code,
        inline_math: &inline_math,
        math_source: &formatting.math_source,
        math_tokens: &math_tokens,
        table_pipes: &formatting.table_pipes,
        bold: &formatting.bold,
        italic: &formatting.italic,
        highlight: &formatting.highlight,
        strikethrough: &formatting.strikethrough,
        checked_tasks: &formatting.checked_tasks,
        links: &formatting.links,
        broken_links: &formatting.broken_links,
        revealed: &formatting.revealed,
        hidden: &formatting.hidden,
        collapsed_ranges: &formatting.collapsed_ranges,
        quotes: &quotes,
    };
    ffi::apply_markdown_formatting(
        document,
        &ranges,
        marker_color,
        link_color,
        dark_mode,
        reading_mode,
    );
}

fn rendered_math_variant(items: &[RenderedMathOverlay]) -> QList<QVariant> {
    let mut overlays = QList::<QVariant>::default();
    for item in items {
        let mut map = VariantMap::default();
        if let Some(preview_end) = item.preview_end {
            map.insert(QString::from("previewEnd"), QVariant::from(&preview_end));
        }
        if let Some(preview_offset) = item.preview_offset {
            map.insert(
                QString::from("previewOffset"),
                QVariant::from(&preview_offset),
            );
        }
        let url = QUrl::from(&QString::from(item.data_uri.as_str()));
        map.insert(QString::from("start"), QVariant::from(&item.start));
        map.insert(
            QString::from("editPosition"),
            QVariant::from(&item.edit_position),
        );
        map.insert(QString::from("display"), QVariant::from(&item.display));
        map.insert(QString::from("url"), QVariant::from(&url));
        map.insert(QString::from("width"), QVariant::from(&item.width));
        map.insert(QString::from("height"), QVariant::from(&item.height));
        map.insert(QString::from("ascent"), QVariant::from(&item.ascent));
        overlays.append(QVariant::from(&map));
    }
    overlays
}

fn reading_decorations_variant(items: &[ReadingDecoration]) -> QList<QVariant> {
    let mut list = QList::<QVariant>::default();
    for item in items {
        let mut map = VariantMap::default();
        map.insert(
            QString::from("kind"),
            QVariant::from(&QString::from(item.kind.as_str())),
        );
        map.insert(QString::from("start"), QVariant::from(&item.start));
        map.insert(QString::from("end"), QVariant::from(&item.end));
        map.insert(QString::from("depth"), QVariant::from(&item.depth));
        list.append(QVariant::from(&map));
    }
    list
}

fn search_response_variant(resp: &SearchResponse) -> QVariant {
    let mut map = VariantMap::default();
    map.insert(QString::from("count"), QVariant::from(&resp.count));
    map.insert(
        QString::from("activeIndex"),
        QVariant::from(&resp.active_index),
    );
    map.insert(
        QString::from("activeStart"),
        QVariant::from(&resp.active_start),
    );
    map.insert(QString::from("activeEnd"), QVariant::from(&resp.active_end));
    map.insert(
        QString::from("error"),
        QVariant::from(&QString::from(resp.error.as_str())),
    );
    map.insert(
        QString::from("tableIndex"),
        QVariant::from(&resp.table_index),
    );
    map.insert(QString::from("tableRow"), QVariant::from(&resp.table_row));
    map.insert(QString::from("tableCol"), QVariant::from(&resp.table_col));
    map.insert(
        QString::from("needsTableRefresh"),
        QVariant::from(&resp.needs_table_refresh),
    );
    map.insert(
        QString::from("expandedHeading"),
        QVariant::from(&resp.expanded_heading),
    );
    if let Some(replaced) = resp.replaced_count {
        let did_replace = replaced > 0;
        map.insert(QString::from("replaced"), QVariant::from(&did_replace));
        map.insert(QString::from("replacedCount"), QVariant::from(&replaced));
    }
    QVariant::from(&map)
}

fn resolved_media_link_variant(media: &ResolvedMediaLink) -> QVariant {
    let mut map = VariantMap::default();
    map.insert(QString::from("start"), QVariant::from(&media.start));
    map.insert(QString::from("end"), QVariant::from(&media.end));
    map.insert(
        QString::from("fileUrl"),
        QVariant::from(&QString::from(media.file_url.as_str())),
    );
    map.insert(
        QString::from("fileName"),
        QVariant::from(&QString::from(media.file_name.as_str())),
    );
    map.insert(
        QString::from("alt"),
        QVariant::from(&QString::from(media.alt.as_str())),
    );
    map.insert(
        QString::from("kind"),
        QVariant::from(&QString::from(media.kind.as_str())),
    );
    map.insert(QString::from("isVideo"), QVariant::from(&media.is_video));
    map.insert(QString::from("isRemote"), QVariant::from(&media.is_remote));
    map.insert(
        QString::from("isMissing"),
        QVariant::from(&media.is_missing),
    );
    map.insert(
        QString::from("canPreview"),
        QVariant::from(&media.can_preview),
    );
    QVariant::from(&map)
}

fn document_media_sequence_variant(resolved_items: &[ResolvedMediaLink], index: i32) -> QVariant {
    let mut items = QList::<QVariant>::default();
    for media in resolved_items {
        let mut item = VariantMap::default();
        item.insert(
            QString::from("fileUrl"),
            QVariant::from(&QString::from(media.file_url.as_str())),
        );
        item.insert(
            QString::from("alt"),
            QVariant::from(&QString::from(media.alt.as_str())),
        );
        item.insert(
            QString::from("fileName"),
            QVariant::from(&QString::from(media.file_name.as_str())),
        );
        item.insert(QString::from("isVideo"), QVariant::from(&media.is_video));
        // Lets the editor find the preview that the media zooms out of and back into.
        item.insert(QString::from("start"), QVariant::from(&media.start));
        items.append(QVariant::from(&item));
    }
    let mut sequence = VariantMap::default();
    sequence.insert(QString::from("items"), QVariant::from(&items));
    sequence.insert(QString::from("index"), QVariant::from(&index));
    QVariant::from(&sequence)
}

fn rendered_list_markers_variant(items: &[RenderedListMarker]) -> QVariant {
    let mut list = QList::<QVariant>::default();
    for item in items {
        let mut map = VariantMap::default();
        map.insert(QString::from("lineStart"), QVariant::from(&item.line_start));
        map.insert(
            QString::from("contentStart"),
            QVariant::from(&item.content_start),
        );
        map.insert(QString::from("depth"), QVariant::from(&item.depth));
        map.insert(QString::from("isOrdered"), QVariant::from(&item.is_ordered));
        map.insert(QString::from("isTask"), QVariant::from(&item.is_task));
        map.insert(QString::from("isChecked"), QVariant::from(&item.is_checked));
        map.insert(
            QString::from("label"),
            QVariant::from(&QString::from(item.label.as_str())),
        );
        map.insert(
            QString::from("gutterWidth"),
            QVariant::from(&item.gutter_width),
        );
        list.append(QVariant::from(&map));
    }
    QVariant::from(&list)
}

fn rendered_media_variant(items: &[RenderedMedia]) -> QVariant {
    let mut list = QList::<QVariant>::default();
    for item in items {
        let mut map = VariantMap::default();
        map.insert(
            QString::from("occurrenceId"),
            QVariant::from(&QString::from(item.occurrence_id.as_str())),
        );
        map.insert(QString::from("start"), QVariant::from(&item.start));
        map.insert(QString::from("end"), QVariant::from(&item.end));
        map.insert(
            QString::from("paragraphStart"),
            QVariant::from(&item.paragraph_start),
        );
        map.insert(
            QString::from("paragraphEnd"),
            QVariant::from(&item.paragraph_end),
        );
        map.insert(QString::from("active"), QVariant::from(&item.active));
        map.insert(QString::from("isWiki"), QVariant::from(&item.is_wiki));
        map.insert(QString::from("isVideo"), QVariant::from(&item.is_video));
        map.insert(
            QString::from("reference"),
            QVariant::from(&QString::from(item.reference.as_str())),
        );
        map.insert(
            QString::from("fileUrl"),
            QVariant::from(&QString::from(item.file_url.as_str())),
        );
        map.insert(
            QString::from("fileName"),
            QVariant::from(&QString::from(item.file_name.as_str())),
        );
        map.insert(
            QString::from("freshnessKey"),
            QVariant::from(&QString::from(item.freshness_key.as_str())),
        );
        map.insert(
            QString::from("alt"),
            QVariant::from(&QString::from(item.alt.as_str())),
        );
        map.insert(
            QString::from("uuid"),
            QVariant::from(&QString::from(item.uuid.as_str())),
        );
        map.insert(
            QString::from("requestedWidth"),
            QVariant::from(&item.requested_width),
        );
        map.insert(
            QString::from("reservedHeight"),
            QVariant::from(&item.reserved_height),
        );
        map.insert(
            QString::from("stackOffset"),
            QVariant::from(&item.stack_offset),
        );
        list.append(QVariant::from(&map));
    }
    QVariant::from(&list)
}

fn rendered_tables_variant(tables: &[RenderedTable]) -> QVariant {
    let mut list = QList::<QVariant>::default();
    for table in tables {
        let mut cells = QList::<QVariant>::default();
        for cell in &table.cells {
            let mut cell_map = VariantMap::default();
            cell_map.insert(QString::from("row"), QVariant::from(&cell.row));
            cell_map.insert(QString::from("col"), QVariant::from(&cell.col));
            cell_map.insert(QString::from("isHeader"), QVariant::from(&cell.is_header));
            cell_map.insert(
                QString::from("html"),
                QVariant::from(&QString::from(cell.html.as_str())),
            );
            cell_map.insert(
                QString::from("rawText"),
                QVariant::from(&QString::from(cell.raw_text.as_str())),
            );
            cell_map.insert(
                QString::from("plainText"),
                QVariant::from(&QString::from(cell.plain_text.as_str())),
            );
            cell_map.insert(
                QString::from("editPosition"),
                QVariant::from(&cell.edit_position),
            );
            cells.append(QVariant::from(&cell_map));
        }
        let mut table_map = VariantMap::default();
        table_map.insert(
            QString::from("key"),
            QVariant::from(&QString::from(table.key.as_str())),
        );
        table_map.insert(QString::from("start"), QVariant::from(&table.start));
        table_map.insert(QString::from("end"), QVariant::from(&table.end));
        table_map.insert(QString::from("columns"), QVariant::from(&table.columns));
        table_map.insert(QString::from("rowCount"), QVariant::from(&table.row_count));
        table_map.insert(QString::from("cells"), QVariant::from(&cells));
        list.append(QVariant::from(&table_map));
    }
    QVariant::from(&list)
}

fn rendered_code_blocks_variant(items: &[RenderedCodeBlock]) -> QVariant {
    let mut list = QList::<QVariant>::default();
    for item in items {
        let mut map = VariantMap::default();
        map.insert(
            QString::from("key"),
            QVariant::from(&QString::from(item.key.as_str())),
        );
        map.insert(QString::from("start"), QVariant::from(&item.start));
        map.insert(QString::from("end"), QVariant::from(&item.end));
        map.insert(
            QString::from("openingStart"),
            QVariant::from(&item.opening_start),
        );
        map.insert(
            QString::from("openingEnd"),
            QVariant::from(&item.opening_end),
        );
        map.insert(
            QString::from("openingActive"),
            QVariant::from(&item.opening_active),
        );
        map.insert(
            QString::from("hasClosingFence"),
            QVariant::from(&item.has_closing_fence),
        );
        map.insert(
            QString::from("closingStart"),
            QVariant::from(&item.closing_start),
        );
        map.insert(
            QString::from("closingEnd"),
            QVariant::from(&item.closing_end),
        );
        map.insert(
            QString::from("closingActive"),
            QVariant::from(&item.closing_active),
        );
        map.insert(
            QString::from("language"),
            QVariant::from(&QString::from(item.language.as_str())),
        );
        map.insert(
            QString::from("canonicalLanguage"),
            QVariant::from(&QString::from(item.canonical_language.as_str())),
        );
        map.insert(
            QString::from("displayLanguage"),
            QVariant::from(&QString::from(item.display_language.as_str())),
        );
        list.append(QVariant::from(&map));
    }
    QVariant::from(&list)
}

fn rendered_headings_variant(items: &[RenderedHeading]) -> QVariant {
    let mut list = QList::<QVariant>::default();
    for item in items {
        let mut map = VariantMap::default();
        map.insert(
            QString::from("key"),
            QVariant::from(&QString::from(item.key.as_str())),
        );
        map.insert(
            QString::from("headingIndex"),
            QVariant::from(&item.heading_index),
        );
        map.insert(QString::from("level"), QVariant::from(&item.level));
        map.insert(QString::from("start"), QVariant::from(&item.start));
        map.insert(QString::from("end"), QVariant::from(&item.end));
        map.insert(
            QString::from("contentStart"),
            QVariant::from(&item.content_start),
        );
        map.insert(
            QString::from("trailingEnd"),
            QVariant::from(&item.trailing_end),
        );
        map.insert(QString::from("bodyStart"), QVariant::from(&item.body_start));
        map.insert(QString::from("bodyEnd"), QVariant::from(&item.body_end));
        map.insert(QString::from("collapsed"), QVariant::from(&item.collapsed));
        map.insert(
            QString::from("title"),
            QVariant::from(&QString::from(item.title.as_str())),
        );
        list.append(QVariant::from(&map));
    }
    QVariant::from(&list)
}

fn document_outline_variant(items: &[OutlineEntryUtf16]) -> QVariant {
    let mut list = QList::<QVariant>::default();
    for item in items {
        let mut map = VariantMap::default();
        map.insert(
            QString::from("key"),
            QVariant::from(&QString::from(item.key.as_str())),
        );
        map.insert(
            QString::from("headingIndex"),
            QVariant::from(&item.heading_index),
        );
        map.insert(QString::from("level"), QVariant::from(&item.level));
        map.insert(QString::from("depth"), QVariant::from(&item.depth));
        map.insert(
            QString::from("parentIndex"),
            QVariant::from(&item.parent_index),
        );
        map.insert(
            QString::from("hasChildren"),
            QVariant::from(&item.has_children),
        );
        map.insert(
            QString::from("title"),
            QVariant::from(&QString::from(item.title.as_str())),
        );
        map.insert(
            QString::from("rawMarkdown"),
            QVariant::from(&QString::from(item.raw_markdown.as_str())),
        );
        map.insert(QString::from("start"), QVariant::from(&item.start));
        map.insert(QString::from("end"), QVariant::from(&item.end));
        map.insert(
            QString::from("contentStart"),
            QVariant::from(&item.content_start),
        );
        map.insert(
            QString::from("contentEnd"),
            QVariant::from(&item.content_end),
        );
        map.insert(
            QString::from("sectionStart"),
            QVariant::from(&item.section_start),
        );
        map.insert(
            QString::from("sectionEnd"),
            QVariant::from(&item.section_end),
        );
        map.insert(
            QString::from("lineNumber"),
            QVariant::from(&item.line_number),
        );
        map.insert(
            QString::from("collapsible"),
            QVariant::from(&item.collapsible),
        );
        map.insert(
            QString::from("sectionCollapsed"),
            QVariant::from(&item.section_collapsed),
        );
        list.append(QVariant::from(&map));
    }
    QVariant::from(&list)
}

pub(crate) fn document_attachments_variant(groups: &[GroupedAttachment]) -> QVariant {
    let mut list = QList::<QVariant>::default();
    for group in groups {
        let mut occurrences = QList::<QVariant>::default();
        for occ in &group.occurrences {
            let mut occ_map = VariantMap::default();
            occ_map.insert(QString::from("start"), QVariant::from(&occ.start));
            occ_map.insert(QString::from("end"), QVariant::from(&occ.end));
            occ_map.insert(QString::from("line"), QVariant::from(&occ.line));
            occ_map.insert(
                QString::from("rawMarkdown"),
                QVariant::from(&QString::from(occ.raw_markdown.as_str())),
            );
            occ_map.insert(
                QString::from("reference"),
                QVariant::from(&QString::from(occ.reference.as_str())),
            );
            occ_map.insert(
                QString::from("cardId"),
                QVariant::from(&QString::from(occ.card_id.as_str())),
            );
            occurrences.append(QVariant::from(&occ_map));
        }

        let mut map = VariantMap::default();
        map.insert(
            QString::from("id"),
            QVariant::from(&QString::from(group.id.as_str())),
        );
        map.insert(
            QString::from("fileName"),
            QVariant::from(&QString::from(group.file_name.as_str())),
        );
        map.insert(
            QString::from("displayPath"),
            QVariant::from(&QString::from(group.display_path.as_str())),
        );
        map.insert(
            QString::from("reference"),
            QVariant::from(&QString::from(group.reference.as_str())),
        );
        map.insert(
            QString::from("markdownSyntax"),
            QVariant::from(&QString::from(group.markdown_syntax.as_str())),
        );
        map.insert(
            QString::from("fileUrl"),
            QVariant::from(&QString::from(group.file_url.as_str())),
        );
        map.insert(
            QString::from("localPath"),
            QVariant::from(&QString::from(group.local_path.as_str())),
        );
        map.insert(
            QString::from("freshnessKey"),
            QVariant::from(&QString::from(group.freshness_key.as_str())),
        );
        map.insert(
            QString::from("format"),
            QVariant::from(&QString::from(group.format.as_str())),
        );
        map.insert(QString::from("sizeBytes"), QVariant::from(&group.size_bytes));
        map.insert(
            QString::from("sizeText"),
            QVariant::from(&QString::from(group.size_text.as_str())),
        );
        map.insert(
            QString::from("kind"),
            QVariant::from(&QString::from(group.kind.as_str())),
        );
        map.insert(
            QString::from("category"),
            QVariant::from(&QString::from(group.category.as_str())),
        );
        map.insert(QString::from("isImage"), QVariant::from(&group.is_image));
        map.insert(QString::from("isVideo"), QVariant::from(&group.is_video));
        map.insert(QString::from("isRemote"), QVariant::from(&group.is_remote));
        map.insert(
            QString::from("isMissing"),
            QVariant::from(&group.is_missing),
        );
        map.insert(
            QString::from("canPreview"),
            QVariant::from(&group.can_preview),
        );
        map.insert(
            QString::from("host"),
            QVariant::from(&QString::from(group.host.as_str())),
        );
        map.insert(
            QString::from("alt"),
            QVariant::from(&QString::from(group.alt.as_str())),
        );
        map.insert(
            QString::from("occurrenceCount"),
            QVariant::from(&(group.occurrences.len() as i32)),
        );
        map.insert(QString::from("occurrences"), QVariant::from(&occurrences));
        list.append(QVariant::from(&map));
    }
    QVariant::from(&list)
}

#[cfg(test)]
mod tests {
    use cxx_qt_lib::{QColor, QString, QUrl};
    use notes_core::{editor_session::collect_link_targets, format_markdown_link};

    use super::{qcolor_css, qcolor_rgb_hex, qcolor_rgba_hex, resolved_link_url};

    #[test]
    fn converts_qcolor_to_hex_and_css_strings() {
        let opaque = QColor::from_rgb(0x1a, 0x73, 0xe8);
        assert_eq!(qcolor_rgb_hex(&opaque), "#1a73e8");
        assert_eq!(qcolor_rgba_hex(&opaque), "#1a73e8ff");
        assert_eq!(qcolor_css(&opaque), "rgb(26, 115, 232)");

        let translucent = QColor::from_rgba(255, 0, 128, 128);
        assert_eq!(qcolor_rgba_hex(&translucent), "#ff008080");
        assert!(qcolor_css(&translucent).starts_with("rgba(255, 0, 128, 0.50"));
    }

    #[test]
    fn resolves_relative_markdown_link_urls_against_note_qurl() {
        let stamp = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let dir = std::env::temp_dir().join(format!("notes_desktop_qurl_link_{stamp}"));
        std::fs::create_dir_all(dir.join("Daily")).unwrap();
        std::fs::create_dir_all(dir.join("Projects/Q1 plans")).unwrap();
        let target = dir.join("Projects/Q1 plans/Road map.md");
        std::fs::write(&target, b"# Road map").unwrap();

        let target_url = QUrl::from_local_file(&QString::from(target.to_str().unwrap()));
        let note_url = QUrl::from_local_file(&QString::from(
            dir.join("Daily/Today.md").to_str().unwrap(),
        ));
        let link = format_markdown_link("Road map", "../Projects/Q1 plans/Road map.md");
        let parsed = collect_link_targets(&link);
        let (_, url) = parsed.links.first().expect("link span");
        let resolved = resolved_link_url(&note_url.to_qstring(), &QUrl::from(url));
        assert_eq!(
            String::from(&resolved),
            String::from(&target_url.to_encoded().to_string())
        );

        let _ = std::fs::remove_dir_all(&dir);
    }
}
