use std::{
    collections::{HashMap, HashSet},
    ops::Range,
    path::{Path, PathBuf},
    pin::Pin,
};

use cxx_qt::CxxQtType;
use cxx_qt_lib::{QColor, QList, QMap, QMapPair_QString_QVariant, QString, QUrl, QVariant};
use notes_core::{
    active_formats, apply_slash_command, code_block_enter, code_block_tab, collapsed_arrow_target, collapsed_body_ranges,
    context_menu_selection, cut_paragraph, delete_table, document_attachments, document_outline,
    document_spans, duplicate_paragraph, find_matches, find_reading_matches, format_table,
    heading_sections, highlight_code, highlight_math, insert_code_block, insert_new_line,
    insert_table, is_offset_hidden_by_collapse, is_range_hidden_by_collapse, list_backspace,
    list_enter, list_line_content_start, list_shift_enter, list_tab, move_paragraph,
    position_after_table, position_before_table, reading_selected_text, reading_spans,
    reconcile_collapsed_on_edit, render_cell_html_with_search, render_cell_plain_text,
    repair_collapsed_caret, replace_all_matches, replace_match, set_code_block_language,
    source_context_menu_selection, table_add_column, table_add_row, table_append_column,
    table_append_row, table_arrow_entry,
    table_delete_column, table_delete_row, table_enter, table_insert_line_break,
    table_move_column, table_set_cell, table_tab, toggle_checkbox_at_line, toggle_inline_format,
    insert_block, insert_note_link, set_block_type, toggle_link, toggle_list, toggle_task_completion, BlockType, unescape_cell_text, unescaped_cell_chars, ArrowDirection,
    AttachmentSyntax, CollapseArrowDirection, ColumnSide, CodeBlockSpan, ContextMenuTarget,
    DocumentSpans, HeadingId, HeadingSection, HeadingSpan, InlineFormat, InlineKind, InlineSpan,
    LineInsertPosition, ListKind, ListTabResult, ListToggleKind, MathSpan, MediaSpan, MediaSyntax,
    OutlineHeading, ParagraphDuplicateDirection, ParagraphMoveDirection, ReadingSpans, SearchMatch,
    SearchOptions, SyntaxToken, TableLocation, TableNavigation, TableSearchHighlight, TextEdit,
    NOTE_LINK_TRIGGER, SUPPORTED_LANGUAGES,
};

use crate::{
    heading_collapse_store::{
        default_heading_collapse_file_path, load_collapsed_headings, normalize_note_key,
        relocate_collapsed_headings, save_collapsed_headings,
    },
    local_note::{
        file_freshness_key, file_size_and_modified_ns, format_file_size, is_audio_extension,
        is_image_extension, is_video_extension, is_video_path, local_path, path_url,
        resolve_attachment_reference, resolve_local_media_path, AttachmentResolution,
    },
    web_media::relative_posix_path,
};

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

#[derive(Clone, Debug)]
struct TrackedMediaOccurrence {
    id: String,
    start: usize,
    end: usize,
    reference: String,
}

#[derive(Default)]
struct OccurrenceTracker {
    next_id: u64,
    previous_source: String,
    previous: Vec<TrackedMediaOccurrence>,
}

impl OccurrenceTracker {
    fn reset(&mut self) {
        self.previous_source.clear();
        self.previous.clear();
    }

    /// Assign stable occurrence IDs to `spans`, matching existing occurrences by
    /// edit-adjusted byte range and reference so identical adjacent embeds keep
    /// independent input state.
    fn assign_ids(&mut self, source: &str, spans: &[MediaSpan]) -> Vec<String> {
        let adjusted = adjust_previous_ranges(&self.previous_source, source, &self.previous);
        let mut used = vec![false; adjusted.len()];
        let mut ids = vec![String::new(); spans.len()];

        // Pass 1: exact adjusted range and identical reference.
        for (i, span) in spans.iter().enumerate() {
            if let Some(prev_idx) = adjusted.iter().enumerate().position(|(idx, prev)| {
                !used[idx]
                    && prev.start == span.source.start
                    && prev.end == span.source.end
                    && prev.reference == span.reference
            }) {
                used[prev_idx] = true;
                ids[i] = adjusted[prev_idx].id.clone();
            }
        }

        // Pass 2: same adjusted start and same reference (e.g. width or alt edit).
        for (i, span) in spans.iter().enumerate() {
            if !ids[i].is_empty() {
                continue;
            }
            if let Some(prev_idx) = adjusted.iter().enumerate().position(|(idx, prev)| {
                !used[idx] && prev.start == span.source.start && prev.reference == span.reference
            }) {
                used[prev_idx] = true;
                ids[i] = adjusted[prev_idx].id.clone();
            }
        }

        // Pass 3: overlapping adjusted range and same reference.
        for (i, span) in spans.iter().enumerate() {
            if !ids[i].is_empty() {
                continue;
            }
            if let Some(prev_idx) = adjusted.iter().enumerate().position(|(idx, prev)| {
                !used[idx]
                    && prev.reference == span.reference
                    && prev.start < span.source.end
                    && span.source.start < prev.end
            }) {
                used[prev_idx] = true;
                ids[i] = adjusted[prev_idx].id.clone();
            }
        }

        // Pass 4: overlapping adjusted range (user edited the destination/alt inside one embed).
        for (i, span) in spans.iter().enumerate() {
            if !ids[i].is_empty() {
                continue;
            }
            if let Some(prev_idx) = adjusted.iter().enumerate().position(|(idx, prev)| {
                !used[idx] && prev.start < span.source.end && span.source.start < prev.end
            }) {
                used[prev_idx] = true;
                ids[i] = adjusted[prev_idx].id.clone();
            }
        }

        // Assign fresh IDs to unmatched occurrences.
        for id in &mut ids {
            if id.is_empty() {
                self.next_id += 1;
                *id = format!("m{}", self.next_id);
            }
        }

        self.previous_source.clear();
        self.previous_source.push_str(source);
        self.previous = spans
            .iter()
            .zip(ids.iter())
            .map(|(span, id)| TrackedMediaOccurrence {
                id: id.clone(),
                start: span.source.start,
                end: span.source.end,
                reference: span.reference.clone(),
            })
            .collect();

        ids
    }
}

fn adjust_previous_ranges(
    old_source: &str,
    new_source: &str,
    previous: &[TrackedMediaOccurrence],
) -> Vec<TrackedMediaOccurrence> {
    if previous.is_empty() || old_source == new_source {
        return previous.to_vec();
    }
    let old_bytes = old_source.as_bytes();
    let new_bytes = new_source.as_bytes();
    let min_len = old_bytes.len().min(new_bytes.len());
    let mut prefix = 0usize;
    while prefix < min_len && old_bytes[prefix] == new_bytes[prefix] {
        prefix += 1;
    }
    let mut old_end = old_bytes.len();
    let mut new_end = new_bytes.len();
    while old_end > prefix && new_end > prefix && old_bytes[old_end - 1] == new_bytes[new_end - 1] {
        old_end -= 1;
        new_end -= 1;
    }
    let delta = new_end as isize - old_end as isize;
    previous
        .iter()
        .map(|occ| {
            let (start, end) = if occ.end <= prefix {
                (occ.start, occ.end)
            } else if occ.start >= old_end {
                (
                    (occ.start as isize + delta).max(0) as usize,
                    (occ.end as isize + delta).max(0) as usize,
                )
            } else {
                let adj_start = occ.start.min(prefix);
                let adj_end = if occ.end >= old_end {
                    (occ.end as isize + delta).max(adj_start as isize) as usize
                } else {
                    new_end.max(adj_start)
                };
                (adj_start, adj_end)
            };
            TrackedMediaOccurrence {
                id: occ.id.clone(),
                start,
                end,
                reference: occ.reference.clone(),
            }
        })
        .collect()
}

#[derive(Clone, Debug, PartialEq, Eq)]
struct ToggleHeadingOutcome {
    collapsed: bool,
    move_cursor_to: Option<usize>,
    body_start: usize,
    body_end: usize,
}

#[derive(Default)]
struct HeadingCollapseTracker {
    collapsed_ids: HashSet<HeadingId>,
    note_key: Option<String>,
    store_path: Option<PathBuf>,
    previous_source: String,
    previous_sections: Vec<HeadingSection>,
    has_previous: bool,
}

impl HeadingCollapseTracker {
    fn effective_store_path(&self) -> Option<PathBuf> {
        self.store_path
            .clone()
            .or_else(default_heading_collapse_file_path)
    }

    fn persist(&self) {
        let (Some(store_path), Some(note_key)) = (self.effective_store_path(), self.note_key.as_deref())
        else {
            return;
        };
        let _ = save_collapsed_headings(&store_path, note_key, &self.collapsed_ids);
    }

    fn set_note_key(&mut self, key: Option<String>) {
        self.previous_source.clear();
        self.previous_sections.clear();
        self.has_previous = false;
        self.note_key = key;
        self.collapsed_ids = match (self.effective_store_path(), self.note_key.as_deref()) {
            (Some(store_path), Some(note_key)) => load_collapsed_headings(&store_path, note_key),
            _ => HashSet::new(),
        };
    }

    fn bind_note_key(&mut self, key: Option<String>) {
        self.note_key = key;
        self.persist();
    }

    fn relocate_note_key(&mut self, old_key: Option<String>, new_key: Option<String>) {
        if let (Some(store_path), Some(new_k)) = (self.effective_store_path(), new_key.as_deref()) {
            let old_k = old_key
                .as_deref()
                .or(self.note_key.as_deref())
                .unwrap_or("");
            let _ = relocate_collapsed_headings(&store_path, old_k, new_k, &self.collapsed_ids);
        }
        self.note_key = new_key;
    }

    fn reconcile(&mut self, source: &str, new_sections: &[HeadingSection]) -> bool {
        let mut changed = false;
        if self.has_previous && self.previous_source != source {
            changed = reconcile_collapsed_on_edit(
                &self.previous_source,
                source,
                &self.previous_sections,
                new_sections,
                &mut self.collapsed_ids,
            );
            if changed {
                self.persist();
            }
        }
        self.previous_source.clear();
        self.previous_source.push_str(source);
        self.previous_sections.clear();
        self.previous_sections.extend_from_slice(new_sections);
        self.has_previous = true;
        changed
    }

    fn expand_for_selection(
        &mut self,
        source_len: usize,
        sections: &[HeadingSection],
        selection: &Range<usize>,
    ) {
        let previous_count = self.collapsed_ids.len();
        for section in sections {
            let contains_selection = if selection.is_empty() {
                is_offset_hidden_by_collapse(
                    selection.start, source_len, std::slice::from_ref(&section.body),
                )
            } else {
                selection.start < section.body.end && section.body.start < selection.end
            };
            if contains_selection {
                self.collapsed_ids.remove(&section.id);
            }
        }
        if self.collapsed_ids.len() != previous_count {
            self.persist();
        }
    }

    fn toggle(
        &mut self,
        source: &str,
        heading_index: usize,
        selection: Option<Range<usize>>,
    ) -> Option<ToggleHeadingOutcome> {
        let spans = document_spans(source);
        let sections = heading_sections(source, &spans.headings);
        self.reconcile(source, &sections);

        let section = sections
            .iter()
            .find(|s| s.heading_index == heading_index && s.is_collapsible())?;

        let now_collapsed = if self.collapsed_ids.contains(&section.id) {
            self.collapsed_ids.remove(&section.id);
            false
        } else {
            self.collapsed_ids.insert(section.id.clone());
            true
        };
        self.persist();

        let move_cursor_to = if now_collapsed {
            let selection_in_body = selection.is_some_and(|sel| {
                let single_range = [section.body.clone()];
                if sel.is_empty() {
                    is_offset_hidden_by_collapse(sel.start, source.len(), &single_range)
                } else {
                    sel.start < section.body.end && section.body.start < sel.end
                }
            });
            selection_in_body.then_some(section.heading.end)
        } else {
            None
        };

        Some(ToggleHeadingOutcome {
            collapsed: now_collapsed,
            move_cursor_to,
            body_start: section.body.start,
            body_end: section.body.end,
        })
    }
}

fn note_key_from_url_qstring(url: &QString) -> Option<String> {
    let raw = String::from(url);
    if raw.trim().is_empty() {
        return None;
    }
    let qurl = QUrl::from(url);
    if let Ok(path) = local_path(&qurl) {
        Some(normalize_note_key(&path))
    } else {
        Some(normalize_note_key(Path::new(&raw)))
    }
}

#[derive(Default)]
struct SearchState {
    active: bool,
    query: String,
    options: SearchOptions,
    reading_mode: bool,
    matches: Vec<SearchMatch>,
    active_index: Option<usize>,
    error: Option<String>,
    match_bg_css: String,
    active_bg_css: String,
    active_fg_css: String,
    had_table_matches: bool,
}

impl SearchState {
    fn reset(&mut self) {
        self.active = false;
        self.query.clear();
        self.matches.clear();
        self.active_index = None;
        self.error = None;
        self.had_table_matches = false;
    }

    fn all_visible_byte_ranges(&self) -> Vec<Range<usize>> {
        self.matches
            .iter()
            .flat_map(|m| m.visible_ranges.iter().cloned())
            .collect()
    }

    fn active_visible_byte_ranges(&self) -> Vec<Range<usize>> {
        self.active_index
            .and_then(|idx| self.matches.get(idx))
            .map(|m| m.visible_ranges.clone())
            .unwrap_or_default()
    }
}

#[derive(Default)]
pub struct SpanInspectorRust {
    source_formatting: Option<((QString, QString, QString), MarkdownFormatting)>,
    reading_spans: Option<(QString, ParsedReadingSpans)>,
    math_cache: MathRenderCache,
    media_tracker: OccurrenceTracker,
    heading_collapse: HeadingCollapseTracker,
    search_state: SearchState,
}

struct ParsedMediaLink {
    range: Range<i32>,
    syntax: AttachmentSyntax,
    reference: String,
    alt: String,
}

#[derive(Clone, Debug, PartialEq, Eq)]
struct ResolvedMediaLink {
    start: i32,
    end: i32,
    file_url: String,
    file_name: String,
    alt: String,
    kind: String,
    is_video: bool,
    is_remote: bool,
    is_missing: bool,
    can_preview: bool,
}

struct ParsedReadingSpans {
    spans: ReadingSpans,
    links: Vec<(Range<i32>, String)>,
    media_links: Vec<ParsedMediaLink>,
}

fn parsed_reading_spans<'a>(
    cache: &'a mut Option<(QString, ParsedReadingSpans)>,
    source: &QString,
) -> &'a ParsedReadingSpans {
    if cache.as_ref().is_some_and(|(cached, _)| cached != source) {
        *cache = None;
    }
    &cache.get_or_insert_with(|| (source.clone(), collect_link_targets(&String::from(source)))).1
}

fn collect_link_targets(source: &str) -> ParsedReadingSpans {
    let mut spans = reading_spans(source);
    let mut links = Vec::new();
    for link in document_spans(source).links {
        let url = if link.label == link.source {
            let label = &source[link.label.clone()];
            let url = if label.starts_with("www.") {
                format!("https://{label}")
            } else if label.contains('@') && !label.contains(':') {
                format!("mailto:{label}")
            } else {
                label.to_owned()
            };
            spans.links.push((link.source.clone(), url.clone()));
            url
        } else {
            let Some((_, url)) = spans.links.iter().find(|(range, _)| *range == link.source) else {
                continue;
            };
            url.clone()
        };
        let destination = link.editable_url().filter(|range| *range != link.label);
        for range in std::iter::once(link.label).chain(destination) {
            let start = source[..range.start].encode_utf16().count() as i32;
            let end = start + source[range].encode_utf16().count() as i32;
            links.push((start..end, url.clone()));
        }
    }

    let mut media_links = Vec::new();
    let mut cursor_byte = 0usize;
    let mut cursor_utf16 = 0i32;
    for occ in document_attachments(source) {
        if occ.source.start >= cursor_byte && occ.source.start <= source.len() {
            cursor_utf16 += source[cursor_byte..occ.source.start].encode_utf16().count() as i32;
            cursor_byte = occ.source.start;
        }
        let start = if occ.source.start == cursor_byte {
            cursor_utf16
        } else {
            source[..occ.source.start].encode_utf16().count() as i32
        };
        let end = start + source[occ.source.clone()].encode_utf16().count() as i32;
        media_links.push(ParsedMediaLink {
            range: start..end,
            syntax: occ.syntax,
            reference: occ.reference,
            alt: occ.label,
        });
    }

    ParsedReadingSpans {
        spans,
        links,
        media_links,
    }
}

fn resolve_media_link(
    link: &ParsedMediaLink,
    note_dir: Option<&Path>,
    workspace_dir: Option<&Path>,
    allow_remote_media: bool,
) -> Option<ResolvedMediaLink> {
    let is_wiki = link.syntax == AttachmentSyntax::WikiEmbed;
    let resolution =
        resolve_attachment_reference(&link.reference, is_wiki, note_dir, workspace_dir);

    let (file_name, file_url, is_remote, is_missing) = match resolution {
        AttachmentResolution::LocalExisting(path) => {
            let name = path
                .file_name()
                .map(|n| n.to_string_lossy().into_owned())
                .filter(|s| !s.is_empty())
                .unwrap_or_else(|| link.reference.clone());
            let url = path_url(&path).map(|u| String::from(&u)).unwrap_or_default();
            (name, url, false, false)
        }
        AttachmentResolution::Remote(url) => {
            if link.syntax == AttachmentSyntax::MarkdownLink || !allow_remote_media {
                return None;
            }
            let (host, url_file_name) = extract_remote_url_parts(&url);
            let name = if !url_file_name.is_empty() {
                url_file_name
            } else if !link.alt.is_empty() {
                link.alt.clone()
            } else if !host.is_empty() {
                host
            } else {
                url.clone()
            };
            (name, url, true, false)
        }
        AttachmentResolution::LocalMissing { candidate, .. } => {
            let stripped = link
                .reference
                .find(['?', '#'])
                .map_or(link.reference.as_str(), |idx| &link.reference[..idx]);
            let name = candidate
                .as_deref()
                .and_then(|p| p.file_name())
                .map(|n| n.to_string_lossy().into_owned())
                .filter(|s| !s.is_empty())
                .or_else(|| {
                    Path::new(stripped)
                        .file_name()
                        .map(|n| n.to_string_lossy().into_owned())
                        .filter(|s| !s.is_empty())
                })
                .unwrap_or_else(|| link.reference.clone());
            (name, String::new(), false, true)
        }
    };

    let (kind, _, is_image, is_video, _) = classify_attachment(&file_name, link.syntax);
    if !is_image && !is_video {
        return None;
    }

    let can_preview = !is_missing && !file_url.is_empty();
    Some(ResolvedMediaLink {
        start: link.range.start,
        end: link.range.end,
        file_url,
        file_name,
        alt: link.alt.clone(),
        kind: kind.to_string(),
        is_video,
        is_remote,
        is_missing,
        can_preview,
    })
}

#[cfg(test)]
fn find_media_link_at_position(
    source: &str,
    utf16_position: i32,
    note_dir: Option<&Path>,
    workspace_dir: Option<&Path>,
    allow_remote_media: bool,
) -> Option<ResolvedMediaLink> {
    let parsed = collect_link_targets(source);
    let link = parsed
        .media_links
        .iter()
        .find(|link| link.range.contains(&utf16_position))?;
    resolve_media_link(link, note_dir, workspace_dir, allow_remote_media)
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
        self.as_mut().rust_mut().media_tracker.reset();
    }

    fn set_note_file_url(mut self: Pin<&mut Self>, url: &QString) {
        let key = note_key_from_url_qstring(url);
        self.as_mut().rust_mut().heading_collapse.set_note_key(key);
    }

    fn bind_note_file_url(mut self: Pin<&mut Self>, url: &QString) {
        let key = note_key_from_url_qstring(url);
        self.as_mut().rust_mut().heading_collapse.bind_note_key(key);
    }

    fn relocate_note_file_url(mut self: Pin<&mut Self>, old_url: &QString, new_url: &QString) {
        let old_key = note_key_from_url_qstring(old_url);
        let new_key = note_key_from_url_qstring(new_url);
        self.as_mut()
            .rust_mut()
            .heading_collapse
            .relocate_note_key(old_key, new_key);
    }

    fn toggle_heading_collapse(
        mut self: Pin<&mut Self>,
        source: &QString,
        heading_index: i32,
        selection_start: i32,
        selection_end: i32,
    ) -> QVariant {
        let source = String::from(source);
        let Ok(heading_index) = usize::try_from(heading_index) else {
            return QVariant::default();
        };
        let (norm_start, norm_end) = if selection_start <= selection_end {
            (selection_start, selection_end)
        } else {
            (selection_end, selection_start)
        };
        let selection = byte_offset(&source, norm_start)
            .zip(byte_offset(&source, norm_end))
            .map(|(s, e)| s..e);
        let outcome = self
            .as_mut()
            .rust_mut()
            .heading_collapse
            .toggle(&source, heading_index, selection);
        let Some(outcome) = outcome else {
            return QVariant::default();
        };
        let utf16 = |byte: usize| source[..byte].encode_utf16().count() as i32;
        let move_cursor_to = outcome.move_cursor_to.map_or(-1, utf16);
        let body_start = utf16(outcome.body_start);
        let body_end = utf16(outcome.body_end);
        let toggled = true;
        let mut map = VariantMap::default();
        map.insert(QString::from("toggled"), QVariant::from(&toggled));
        map.insert(QString::from("collapsed"), QVariant::from(&outcome.collapsed));
        map.insert(
            QString::from("moveCursorTo"),
            QVariant::from(&move_cursor_to),
        );
        map.insert(QString::from("bodyStart"), QVariant::from(&body_start));
        map.insert(QString::from("bodyEnd"), QVariant::from(&body_end));
        QVariant::from(&map)
    }

    fn collapsed_arrow_target(
        &self,
        source: &QString,
        position: i32,
        direction: &QString,
    ) -> i32 {
        if self.heading_collapse.collapsed_ids.is_empty() {
            return -1;
        }
        let source = String::from(source);
        let dir = match String::from(direction).as_str() {
            "left" => CollapseArrowDirection::Left,
            "right" => CollapseArrowDirection::Right,
            "up" => CollapseArrowDirection::Up,
            "down" => CollapseArrowDirection::Down,
            _ => return -1,
        };
        let Some(byte_pos) = byte_offset(&source, position) else {
            return -1;
        };
        let spans = document_spans(&source);
        let sections = heading_sections(&source, &spans.headings);
        match collapsed_arrow_target(
            &source,
            &sections,
            &self.heading_collapse.collapsed_ids,
            byte_pos,
            dir,
        ) {
            Some(target) => source[..target].encode_utf16().count() as i32,
            None => -1,
        }
    }

    fn repair_collapsed_caret(
        &self,
        document: &QVariant,
        position: i32,
        previous_position: i32,
    ) -> i32 {
        if self.heading_collapse.collapsed_ids.is_empty() {
            return -1;
        }
        let source = String::from(&ffi::note_text(document));
        if !self.heading_collapse.has_previous || self.heading_collapse.previous_source != source {
            // A text edit is in flight and has not been reconciled yet (QQuickTextEdit
            // emits cursorPositionChanged before textChanged with a stale `text` property).
            // Never snap the caret against stale collapse state during an edit.
            return -1;
        }
        let Some(byte_pos) = byte_offset(&source, position) else {
            return -1;
        };
        let prev_byte = if previous_position >= 0 {
            byte_offset(&source, previous_position)
        } else {
            None
        };
        let spans = document_spans(&source);
        let sections = heading_sections(&source, &spans.headings);
        match repair_collapsed_caret(
            &source,
            &sections,
            &self.heading_collapse.collapsed_ids,
            byte_pos,
            prev_byte,
        ) {
            Some(target) => source[..target].encode_utf16().count() as i32,
            None => -1,
        }
    }

    fn reconcile_collapsed_state(mut self: Pin<&mut Self>, source: &QString) -> bool {
        if self.heading_collapse.collapsed_ids.is_empty() {
            return false;
        }
        let source = String::from(source);
        let spans = document_spans(&source);
        let sections = heading_sections(&source, &spans.headings);
        self.as_mut()
            .rust_mut()
            .heading_collapse
            .reconcile(&source, &sections)
    }

    fn expand_headings_for_range(
        mut self: Pin<&mut Self>,
        source: &QString,
        start: i32,
        end: i32,
    ) -> bool {
        if self.heading_collapse.collapsed_ids.is_empty() {
            return false;
        }
        let source = String::from(source);
        let (start, end) = if start <= end {
            (start, end)
        } else {
            (end, start)
        };
        let Some(byte_start) = byte_offset(&source, start) else {
            return false;
        };
        let byte_end = byte_offset(&source, end).unwrap_or(byte_start);
        let spans = document_spans(&source);
        let sections = heading_sections(&source, &spans.headings);
        let mut rust = self.as_mut().rust_mut();
        let before = rust.heading_collapse.collapsed_ids.len();
        rust.heading_collapse
            .expand_for_selection(source.len(), &sections, &(byte_start..byte_end));
        rust.heading_collapse.collapsed_ids.len() != before
    }

    fn is_in_table(&self, source: &QString, start: i32, end: i32) -> bool {
        let source = String::from(source);
        let (start, end) = if start <= end {
            (start, end)
        } else {
            (end, start)
        };
        let Some(selection) = byte_offset(&source, start)
            .zip(byte_offset(&source, end))
            .map(|(s, e)| s..e)
        else {
            return false;
        };
        document_spans(&source)
            .tables
            .iter()
            .any(|table| table.is_active(&selection))
    }

    fn active_formats(&self, document: &QVariant, start: i32, end: i32) -> i32 {
        let source = String::from(&ffi::note_text(document));
        let (start, end) = if start <= end {
            (start, end)
        } else {
            (end, start)
        };
        let Some(selection) = byte_offset(&source, start)
            .zip(byte_offset(&source, end))
            .map(|(s, e)| s..e)
        else {
            return 0;
        };
        let formats = active_formats(&source, selection);
        let block = match formats.block {
            BlockType::Paragraph => 0,
            BlockType::Heading(level) => i32::from(level),
            BlockType::Quote => 7,
            BlockType::BulletList => 8,
            BlockType::NumberedList => 9,
            BlockType::Checklist => 10,
            BlockType::Code => 11,
            BlockType::Mixed => 12,
        };
        [
            formats.bold,
            formats.italic,
            formats.bullet_list,
            formats.numbered_list,
            formats.checklist,
            formats.strikethrough,
            formats.highlight,
            formats.link,
        ]
        .into_iter()
        .enumerate()
        .fold(block << 8, |mask, (bit, active)| if active { mask | 1 << bit } else { mask })
    }

    fn apply_format(
        &self,
        document: &QVariant,
        start: i32,
        end: i32,
        action: &QString,
    ) -> QVariant {
        let action = String::from(action);
        apply_text_edit(document, start, end, |source, selection| {
            let block = match action.as_str() {
                "strikethrough" => {
                    return toggle_inline_format(source, selection, InlineFormat::Strikethrough)
                }
                "highlight" => {
                    return toggle_inline_format(source, selection, InlineFormat::Highlight)
                }
                "link" => return toggle_link(source, selection),
                // Type the picker trigger at the caret; QML opens the note picker after it.
                "note" => {
                    let caret = selection.start + NOTE_LINK_TRIGGER.len();
                    return Some(TextEdit {
                        range: selection,
                        replacement: NOTE_LINK_TRIGGER.to_string(),
                        selection: caret..caret,
                    });
                }
                "text" => BlockType::Paragraph,
                "h1" => BlockType::Heading(1),
                "h2" => BlockType::Heading(2),
                "h3" => BlockType::Heading(3),
                "quote" => BlockType::Quote,
                "bullet" => BlockType::BulletList,
                "numbered" => BlockType::NumberedList,
                "task" => BlockType::Checklist,
                command => return insert_block(source, selection, command),
            };
            set_block_type(source, selection, block)
        })
    }

    fn toggle_bold(&self, document: &QVariant, start: i32, end: i32) -> QVariant {
        apply_text_edit(document, start, end, |source, selection| {
            toggle_inline_format(source, selection, InlineFormat::Bold)
        })
    }

    fn toggle_italic(&self, document: &QVariant, start: i32, end: i32) -> QVariant {
        apply_text_edit(document, start, end, |source, selection| {
            toggle_inline_format(source, selection, InlineFormat::Italic)
        })
    }

    fn toggle_bullet_list(&self, document: &QVariant, start: i32, end: i32) -> QVariant {
        apply_text_edit(document, start, end, |source, selection| {
            toggle_list(source, selection, ListToggleKind::Bullet)
        })
    }

    fn toggle_numbered_list(&self, document: &QVariant, start: i32, end: i32) -> QVariant {
        apply_text_edit(document, start, end, |source, selection| {
            toggle_list(source, selection, ListToggleKind::Ordered)
        })
    }

    fn toggle_checklist(&self, document: &QVariant, start: i32, end: i32) -> QVariant {
        apply_text_edit(document, start, end, |source, selection| {
            toggle_list(source, selection, ListToggleKind::Task)
        })
    }

    fn toggle_task_completion(&self, document: &QVariant, start: i32, end: i32) -> QVariant {
        apply_text_edit(document, start, end, toggle_task_completion)
    }

    fn toggle_checkbox_at(
        &self,
        document: &QVariant,
        line_start: i32,
        selection_start: i32,
        selection_end: i32,
    ) -> QVariant {
        let source = String::from(&ffi::note_text(document));
        let Some(byte_line_start) = byte_offset(&source, line_start) else {
            return QVariant::default();
        };
        let (norm_start, norm_end) = if selection_start <= selection_end {
            (selection_start, selection_end)
        } else {
            (selection_end, selection_start)
        };
        let current_sel = byte_offset(&source, norm_start)
            .zip(byte_offset(&source, norm_end))
            .map(|(s, e)| s..e)
            .unwrap_or(byte_line_start..byte_line_start);
        let Some(edit) = toggle_checkbox_at_line(&source, byte_line_start, current_sel) else {
            return QVariant::default();
        };
        let utf16 = utf16_edit_from_core(&source, edit);
        if !ffi::replace_document_range(
            document,
            utf16.start,
            utf16.end,
            &QString::from(&utf16.replacement),
        ) {
            return QVariant::default();
        }
        selection_variant(utf16.selection_start, utf16.selection_end)
    }

    fn list_enter(&self, document: &QVariant, start: i32, end: i32) -> QVariant {
        apply_text_edit(document, start, end, list_enter)
    }

    fn list_shift_enter(&self, document: &QVariant, start: i32, end: i32) -> QVariant {
        apply_text_edit(document, start, end, list_shift_enter)
    }

    fn list_backspace(&self, document: &QVariant, position: i32) -> QVariant {
        apply_text_edit(document, position, position, |source, selection| {
            list_backspace(source, selection.start)
        })
    }

    fn list_tab(&self, document: &QVariant, start: i32, end: i32, backwards: bool) -> QVariant {
        let source = String::from(&ffi::note_text(document));
        let (norm_start, norm_end) = if start <= end {
            (start, end)
        } else {
            (end, start)
        };
        let (Some(byte_start), Some(byte_end)) = (
            byte_offset(&source, norm_start),
            byte_offset(&source, norm_end),
        ) else {
            return QVariant::default();
        };
        match list_tab(&source, byte_start..byte_end, backwards) {
            ListTabResult::NotInList => QVariant::default(),
            ListTabResult::ConsumedNoOp => {
                let mut map = VariantMap::default();
                let handled = true;
                map.insert(QString::from("handled"), QVariant::from(&handled));
                QVariant::from(&map)
            }
            ListTabResult::Edit(edit) => {
                let utf16 = utf16_edit_from_core(&source, edit);
                if !ffi::replace_document_range(
                    document,
                    utf16.start,
                    utf16.end,
                    &QString::from(&utf16.replacement),
                ) {
                    return QVariant::default();
                }
                let mut map = VariantMap::default();
                let handled = true;
                map.insert(QString::from("handled"), QVariant::from(&handled));
                map.insert(QString::from("start"), QVariant::from(&utf16.selection_start));
                map.insert(QString::from("end"), QVariant::from(&utf16.selection_end));
                QVariant::from(&map)
            }
        }
    }

    fn list_line_content_start(&self, source: &QString, position: i32) -> i32 {
        let source = String::from(source);
        let Some(byte_pos) = byte_offset(&source, position) else {
            return -1;
        };
        match list_line_content_start(&source, byte_pos) {
            Some(pos) => source[..pos].encode_utf16().count() as i32,
            None => -1,
        }
    }

    fn insert_line_below(&self, document: &QVariant, start: i32, end: i32) -> QVariant {
        apply_text_edit(document, start, end, |source, selection| {
            insert_new_line(source, selection, LineInsertPosition::Below)
        })
    }

    fn insert_line_above(&self, document: &QVariant, start: i32, end: i32) -> QVariant {
        apply_text_edit(document, start, end, |source, selection| {
            insert_new_line(source, selection, LineInsertPosition::Above)
        })
    }

    fn move_paragraph_up(&self, document: &QVariant, start: i32, end: i32) -> QVariant {
        apply_text_edit(document, start, end, |source, selection| {
            move_paragraph(source, selection, ParagraphMoveDirection::Up)
        })
    }

    fn move_paragraph_down(&self, document: &QVariant, start: i32, end: i32) -> QVariant {
        apply_text_edit(document, start, end, |source, selection| {
            move_paragraph(source, selection, ParagraphMoveDirection::Down)
        })
    }

    fn duplicate_paragraph_up(&self, document: &QVariant, start: i32, end: i32) -> QVariant {
        apply_text_edit(document, start, end, |source, selection| {
            duplicate_paragraph(source, selection, ParagraphDuplicateDirection::Up)
        })
    }

    fn duplicate_paragraph_down(&self, document: &QVariant, start: i32, end: i32) -> QVariant {
        apply_text_edit(document, start, end, |source, selection| {
            duplicate_paragraph(source, selection, ParagraphDuplicateDirection::Down)
        })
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
        let cols = usize::try_from(columns).unwrap_or(3).max(1);
        let body_rows = usize::try_from(rows).unwrap_or(2);
        apply_text_edit(document, start, end, |source, selection| {
            insert_table(source, selection, cols, body_rows)
        })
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
        let (Ok(row), Ok(col)) = (usize::try_from(row), usize::try_from(col)) else {
            return false;
        };
        let Some(byte_start) = byte_offset(&source, table_start) else {
            return false;
        };
        let editable = String::from(text);
        let Some(edit) = table_set_cell(&source, byte_start, row, col, &editable) else {
            return false;
        };
        let utf16 = utf16_edit_from_core(&source, edit);
        ffi::replace_document_range(
            document,
            utf16.start,
            utf16.end,
            &QString::from(&utf16.replacement),
        )
    }

    fn table_append_column(&self, document: &QVariant, table_start: i32) -> QVariant {
        let source = String::from(&ffi::note_text(document));
        let Some(byte_start) = byte_offset(&source, table_start) else {
            return QVariant::default();
        };
        let Some((edit, new_col)) = table_append_column(&source, byte_start) else {
            return QVariant::default();
        };
        let utf16 = utf16_edit_from_core(&source, edit);
        if !ffi::replace_document_range(
            document,
            utf16.start,
            utf16.end,
            &QString::from(&utf16.replacement),
        ) {
            return QVariant::default();
        }
        let mut map = VariantMap::default();
        let col = new_col as i32;
        map.insert(QString::from("col"), QVariant::from(&col));
        QVariant::from(&map)
    }

    fn table_append_row(&self, document: &QVariant, table_start: i32) -> QVariant {
        let source = String::from(&ffi::note_text(document));
        let Some(byte_start) = byte_offset(&source, table_start) else {
            return QVariant::default();
        };
        let Some((edit, new_row)) = table_append_row(&source, byte_start) else {
            return QVariant::default();
        };
        let utf16 = utf16_edit_from_core(&source, edit);
        if !ffi::replace_document_range(
            document,
            utf16.start,
            utf16.end,
            &QString::from(&utf16.replacement),
        ) {
            return QVariant::default();
        }
        let mut map = VariantMap::default();
        let row = new_row as i32;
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
        let (Ok(from), Ok(to)) = (usize::try_from(from_col), usize::try_from(to_col)) else {
            return false;
        };
        let Some(byte_start) = byte_offset(&source, table_start) else {
            return false;
        };
        let Some(edit) = table_move_column(&source, byte_start, from, to) else {
            return false;
        };
        let utf16 = utf16_edit_from_core(&source, edit);
        ffi::replace_document_range(
            document,
            utf16.start,
            utf16.end,
            &QString::from(&utf16.replacement),
        )
    }

    fn table_arrow_entry(
        &self,
        source: &QString,
        position: i32,
        direction: &QString,
    ) -> QVariant {
        let source = String::from(source);
        let dir = match String::from(direction).as_str() {
            "up" => ArrowDirection::Up,
            "down" => ArrowDirection::Down,
            "left" => ArrowDirection::Left,
            "right" => ArrowDirection::Right,
            _ => return QVariant::default(),
        };
        let Some(byte_pos) = byte_offset(&source, position) else {
            return QVariant::default();
        };
        let Some(entry) = table_arrow_entry(&source, byte_pos, dir) else {
            return QVariant::default();
        };
        let spans = document_spans(&source);
        let sections = heading_sections(&source, &spans.headings);
        let collapsed = collapsed_body_ranges(&sections, &self.heading_collapse.collapsed_ids);
        let Some(visible_table_index) =
            visible_table_index_for_raw(&spans.tables, &collapsed, entry.table_index)
        else {
            return QVariant::default();
        };
        let mut map = VariantMap::default();
        let table_index = visible_table_index as i32;
        let row = entry.row as i32;
        let col = entry.col as i32;
        map.insert(QString::from("tableIndex"), QVariant::from(&table_index));
        map.insert(QString::from("row"), QVariant::from(&row));
        map.insert(QString::from("col"), QVariant::from(&col));
        map.insert(QString::from("atEnd"), QVariant::from(&entry.at_end));
        QVariant::from(&map)
    }

    fn cell_at_position(&self, source: &QString, position: i32) -> QVariant {
        let source = String::from(source);
        let Some(byte_pos) = byte_offset(&source, position) else {
            return QVariant::default();
        };
        let spans = document_spans(&source);
        let sections = heading_sections(&source, &spans.headings);
        let collapsed = collapsed_body_ranges(&sections, &self.heading_collapse.collapsed_ids);
        let mut visible_idx = 0i32;
        for table in &spans.tables {
            if is_range_hidden_by_collapse(&table.source, &collapsed) {
                continue;
            }
            if let Some(loc) = table.location_at(&source, byte_pos) {
                let (row, col) = match loc {
                    TableLocation::Header(c) => (0i32, c as i32),
                    TableLocation::Delimiter(c) => (0i32, c as i32),
                    TableLocation::Body { row, col } => ((row + 1) as i32, col as i32),
                };
                let mut map = VariantMap::default();
                map.insert(QString::from("tableIndex"), QVariant::from(&visible_idx));
                map.insert(QString::from("row"), QVariant::from(&row));
                map.insert(QString::from("col"), QVariant::from(&col));
                return QVariant::from(&map);
            }
            visible_idx += 1;
        }
        QVariant::default()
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
        let source = String::from(source);
        let Some(table_start) = byte_offset(&source, table_start) else {
            return QVariant::default();
        };
        let spans = document_spans(&source);
        let Some(row) = spans
            .tables
            .iter()
            .find(|table| table.source.start == table_start)
            .and_then(|table| table.all_rows().nth(row as usize))
        else {
            return QVariant::default();
        };
        let Some(cell) = row.cells.get(col as usize) else {
            let caret = source[..row.cell_edit_offset(col as usize)]
                .encode_utf16()
                .count() as i32;
            return selection_variant(caret, caret);
        };
        let base = source[..cell.content.start].encode_utf16().count() as i32;
        let offsets = table_cell_offsets(&source[cell.content.clone()]);
        let to_source = |position| {
            offsets
                .iter()
                .rev()
                .find(|(_, editable)| *editable <= position)
                .map_or(base, |(raw, _)| base + raw)
        };
        selection_variant(to_source(start), to_source(end))
    }

    fn prepare_live_preview(
        mut self: Pin<&mut Self>,
        source: &QString,
        start: i32,
        end: i32,
    ) -> QVariant {
        let source = String::from(source);
        let Some((start, end)) = byte_offset(&source, start).zip(byte_offset(&source, end)) else {
            return QVariant::default();
        };
        let selection = start.min(end)..start.max(end);
        let spans = document_spans(&source);
        let sections = heading_sections(&source, &spans.headings);
        let mut rust = self.as_mut().rust_mut();
        let tracker = &mut rust.heading_collapse;
        tracker.reconcile(&source, &sections);
        tracker.expand_for_selection(source.len(), &sections, &selection);

        let collapsed = collapsed_body_ranges(&sections, &tracker.collapsed_ids);
        let tables = spans
            .tables
            .iter()
            .filter(|table| !is_range_hidden_by_collapse(&table.source, &collapsed));
        for (index, table) in tables.enumerate() {
            if selection.start < table.source.start || selection.end > table.source.end {
                continue;
            }
            for (row_index, row) in table.all_rows().enumerate() {
                for (col_index, cell) in row.cells.iter().enumerate() {
                    if selection.start < cell.content.start || selection.end > cell.content.end {
                        continue;
                    }
                    let offsets = table_cell_offsets(&source[cell.content.clone()]);
                    let to_cell = |byte| {
                        let raw = source[cell.content.start..byte].encode_utf16().count() as i32;
                        offsets
                            .iter()
                            .rev()
                            .find(|(offset, _)| *offset <= raw)
                            .map_or(0, |(_, editable)| *editable)
                    };
                    let mut map = VariantMap::default();
                    for (key, value) in [
                        ("tableIndex", index as i32),
                        ("row", row_index as i32),
                        ("col", col_index as i32),
                        ("start", to_cell(start)),
                        ("end", to_cell(end)),
                    ] {
                        map.insert(QString::from(key), QVariant::from(&value));
                    }
                    return QVariant::from(&map);
                }
            }
        }
        QVariant::default()
    }

    fn position_before_table(&self, source: &QString, table_start: i32) -> i32 {
        let source = String::from(source);
        let Some(byte_start) = byte_offset(&source, table_start) else {
            return -1;
        };
        match position_before_table(&source, byte_start) {
            Some(pos) => source[..pos].encode_utf16().count() as i32,
            None => -1,
        }
    }

    fn position_after_table(&self, source: &QString, table_end: i32) -> i32 {
        let source = String::from(source);
        let Some(byte_end) = byte_offset(&source, table_end) else {
            return -1;
        };
        match position_after_table(&source, byte_end) {
            Some(pos) => source[..pos].encode_utf16().count() as i32,
            None => -1,
        }
    }

    fn table_tab(&self, document: &QVariant, start: i32, end: i32, backwards: bool) -> QVariant {
        let source = String::from(&ffi::note_text(document));
        let (norm_start, norm_end) = if start <= end {
            (start, end)
        } else {
            (end, start)
        };
        let (Some(byte_start), Some(byte_end)) = (
            byte_offset(&source, norm_start),
            byte_offset(&source, norm_end),
        ) else {
            return QVariant::default();
        };
        let Some(nav) = table_tab(&source, byte_start..byte_end, backwards) else {
            return QVariant::default();
        };
        match nav {
            TableNavigation::MoveSelection(range) => {
                let s = source[..range.start].encode_utf16().count() as i32;
                let e = source[..range.end].encode_utf16().count() as i32;
                selection_variant(s, e)
            }
            TableNavigation::Edit(edit) => {
                let utf16 = utf16_edit_from_core(&source, edit);
                if !ffi::replace_document_range(
                    document,
                    utf16.start,
                    utf16.end,
                    &QString::from(&utf16.replacement),
                ) {
                    return QVariant::default();
                }
                selection_variant(utf16.selection_start, utf16.selection_end)
            }
        }
    }

    fn table_enter(&self, document: &QVariant, start: i32, end: i32) -> QVariant {
        apply_text_edit(document, start, end, table_enter)
    }

    fn table_insert_line_break(&self, document: &QVariant, start: i32, end: i32) -> QVariant {
        apply_text_edit(document, start, end, table_insert_line_break)
    }

    fn table_add_row_above(&self, document: &QVariant, start: i32, end: i32) -> QVariant {
        apply_text_edit(document, start, end, |source, selection| {
            table_add_row(source, selection, LineInsertPosition::Above)
        })
    }

    fn table_add_row_below(&self, document: &QVariant, start: i32, end: i32) -> QVariant {
        apply_text_edit(document, start, end, |source, selection| {
            table_add_row(source, selection, LineInsertPosition::Below)
        })
    }

    fn table_delete_row(&self, document: &QVariant, start: i32, end: i32) -> QVariant {
        apply_text_edit(document, start, end, table_delete_row)
    }

    fn table_delete_table(&self, document: &QVariant, start: i32, end: i32) -> QVariant {
        apply_text_edit(document, start, end, delete_table)
    }

    fn table_add_column_left(&self, document: &QVariant, start: i32, end: i32) -> QVariant {
        apply_text_edit(document, start, end, |source, selection| {
            table_add_column(source, selection, ColumnSide::Left)
        })
    }

    fn table_add_column_right(&self, document: &QVariant, start: i32, end: i32) -> QVariant {
        apply_text_edit(document, start, end, |source, selection| {
            table_add_column(source, selection, ColumnSide::Right)
        })
    }

    fn table_delete_column(&self, document: &QVariant, start: i32, end: i32) -> QVariant {
        apply_text_edit(document, start, end, table_delete_column)
    }

    fn format_table(&self, document: &QVariant, start: i32, end: i32) -> QVariant {
        apply_text_edit(document, start, end, format_table)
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
            map.insert(
                QString::from("id"),
                QVariant::from(&QString::from(info.id)),
            );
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
        let Some(byte_block_start) = byte_offset(&source, block_start) else {
            return QVariant::default();
        };
        let (norm_start, norm_end) = if selection_start <= selection_end {
            (selection_start, selection_end)
        } else {
            (selection_end, selection_start)
        };
        let current_sel = byte_offset(&source, norm_start)
            .zip(byte_offset(&source, norm_end))
            .map(|(s, e)| s..e)
            .unwrap_or(byte_block_start..byte_block_start);
        let target_lang = String::from(language);
        let Some(edit) =
            set_code_block_language(&source, byte_block_start, &target_lang, current_sel)
        else {
            return QVariant::default();
        };
        let utf16 = utf16_edit_from_core(&source, edit);
        if !ffi::replace_document_range(
            document,
            utf16.start,
            utf16.end,
            &QString::from(&utf16.replacement),
        ) {
            return QVariant::default();
        }
        selection_variant(utf16.selection_start, utf16.selection_end)
    }

    fn insert_code_block(&self, document: &QVariant, start: i32, end: i32) -> QVariant {
        apply_text_edit(document, start, end, |source, selection| {
            insert_code_block(source, selection, "")
        })
    }

    fn code_block_enter(&self, document: &QVariant, start: i32, end: i32) -> QVariant {
        apply_text_edit(document, start, end, code_block_enter)
    }

    fn apply_slash_command(
        &self,
        document: &QVariant,
        start: i32,
        end: i32,
        command: &QString,
    ) -> QVariant {
        let command = String::from(command);
        apply_text_edit(document, start, end, |source, range| {
            apply_slash_command(source, range, &command)
        })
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
        let target_url = QUrl::from(target_url);
        let Some(destination) = note_link_destination(&String::from(note_directory), &target_url)
        else {
            return QVariant::default();
        };
        let label = String::from(label);
        apply_text_edit(document, start, end, |source, range| {
            insert_note_link(source, range, &label, &destination)
        })
    }

    fn code_block_tab(
        &self,
        document: &QVariant,
        start: i32,
        end: i32,
        backwards: bool,
    ) -> QVariant {
        apply_text_edit(document, start, end, |source, selection| {
            code_block_tab(source, selection, backwards)
        })
    }

    fn copy_code_block_content(&self, document: &QVariant, block_start: i32) -> bool {
        let source = String::from(&ffi::note_text(document));
        let Some(byte_start) = byte_offset(&source, block_start) else {
            return false;
        };
        let spans = document_spans(&source);
        let Some(block) = spans
            .code_blocks
            .iter()
            .find(|cb| cb.source.start == byte_start)
            .or_else(|| {
                spans
                    .code_blocks
                    .iter()
                    .find(|cb| cb.source.start <= byte_start && byte_start <= cb.source.end)
            })
        else {
            return false;
        };
        ffi::set_clipboard_text(&QString::from(block.code_text(&source)));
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
        let mut rust = self.as_mut().rust_mut();
        let parsed = parsed_reading_spans(&mut rust.reading_spans, source);
        parsed.links.iter()
            .find(|(range, _)| range.contains(&hit.position))
            .map_or_else(QString::default, |(_, url)| resolved_link_url(note_url, &QUrl::from(url)))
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
        let note_dir_str = String::from(note_dir);
        let workspace_dir_str = String::from(workspace_dir);
        let note_dir_path = (!note_dir_str.is_empty()).then(|| Path::new(&note_dir_str));
        let workspace_dir_path =
            (!workspace_dir_str.is_empty()).then(|| Path::new(&workspace_dir_str));
        let mut rust = self.as_mut().rust_mut();
        let parsed = parsed_reading_spans(&mut rust.reading_spans, source);
        let Some(link) = parsed
            .media_links
            .iter()
            .find(|link| link.range.contains(&hit.position))
        else {
            return QVariant::default();
        };
        let Some(resolved) =
            resolve_media_link(link, note_dir_path, workspace_dir_path, allow_remote_media)
        else {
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
        let source_str = String::from(source);
        let query_str = String::from(query);
        let options = SearchOptions {
            case_sensitive,
            whole_word,
            use_regex,
        };
        let result = if reading_mode {
            find_reading_matches(&source_str, &query_str, options)
        } else {
            find_matches(&source_str, &query_str, options)
        };

        let mut rust = self.as_mut().rust_mut();
        let rust = &mut *rust;
        let prev_active_byte = rust
            .search_state
            .active_index
            .and_then(|idx| rust.search_state.matches.get(idx))
            .map(|m| m.range.start);
        let prev_had_table_matches = rust.search_state.had_table_matches;

        let target_byte = if preserve_active {
            prev_active_byte.or_else(|| byte_offset(&source_str, anchor_pos))
        } else {
            byte_offset(&source_str, anchor_pos)
        };
        let active_index = select_match_index(&result.matches, target_byte);

        rust.search_state.active = true;
        rust.search_state.query = query_str;
        rust.search_state.options = options;
        rust.search_state.reading_mode = reading_mode;
        rust.search_state.matches = result.matches;
        rust.search_state.active_index = active_index;
        rust.search_state.error = result.error;
        rust.search_state.match_bg_css = qcolor_css(match_bg);
        rust.search_state.active_bg_css = qcolor_css(active_bg);
        rust.search_state.active_fg_css = qcolor_css(active_fg);

        let expanded = if auto_expand {
            expand_collapsed_for_active_match(&source_str, &mut rust.heading_collapse, &rust.search_state)
        } else {
            false
        };
        apply_search_highlights_to_document(
            document,
            &source_str,
            &rust.search_state,
            match_bg,
            active_bg,
            active_fg,
        );
        build_search_response(
            &source_str,
            &mut rust.search_state,
            &rust.heading_collapse,
            prev_had_table_matches,
            expanded,
            None,
        )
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
        let source_str = String::from(source);
        let mut rust = self.as_mut().rust_mut();
        let rust = &mut *rust;
        let prev_had_table_matches = rust.search_state.had_table_matches;
        let count = rust.search_state.matches.len();
        if count == 0 {
            rust.search_state.active_index = None;
            return build_search_response(
                &source_str,
                &mut rust.search_state,
                &rust.heading_collapse,
                prev_had_table_matches,
                false,
                None,
            );
        }

        let current = rust.search_state.active_index.unwrap_or(0) as isize;
        let step = delta as isize;
        let next = (current + step).rem_euclid(count as isize) as usize;
        rust.search_state.active_index = Some(next);
        rust.search_state.match_bg_css = qcolor_css(match_bg);
        rust.search_state.active_bg_css = qcolor_css(active_bg);
        rust.search_state.active_fg_css = qcolor_css(active_fg);

        let expanded = expand_collapsed_for_active_match(
            &source_str,
            &mut rust.heading_collapse,
            &rust.search_state,
        );
        apply_search_highlights_to_document(
            document,
            &source_str,
            &rust.search_state,
            match_bg,
            active_bg,
            active_fg,
        );
        build_search_response(
            &source_str,
            &mut rust.search_state,
            &rust.heading_collapse,
            prev_had_table_matches,
            expanded,
            None,
        )
    }

    fn clear_search(mut self: Pin<&mut Self>, document: &QVariant) -> bool {
        let mut rust = self.as_mut().rust_mut();
        let had_table = rust.search_state.had_table_matches;
        rust.search_state.reset();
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
        let (query, options, active_idx) = {
            let state = &self.search_state;
            if !state.active || state.reading_mode || state.query.is_empty() {
                return QVariant::default();
            }
            let Some(idx) = state.active_index else {
                return QVariant::default();
            };
            (state.query.clone(), state.options, idx)
        };
        let source = String::from(&ffi::note_text(document));
        let replacement_str = String::from(replacement);
        let Some(edit) = replace_match(&source, &query, &replacement_str, options, active_idx)
        else {
            return QVariant::default();
        };
        let next_anchor_byte = edit.range.start + edit.replacement.len();
        let utf16 = utf16_edit_from_core(&source, edit);
        if !ffi::replace_document_range(
            document,
            utf16.start,
            utf16.end,
            &QString::from(&utf16.replacement),
        ) {
            return QVariant::default();
        }

        let new_source = String::from(&ffi::note_text(document));
        let result = find_matches(&new_source, &query, options);
        let next_index = select_match_index(&result.matches, Some(next_anchor_byte));

        let mut rust = self.as_mut().rust_mut();
        let rust = &mut *rust;
        let prev_had_table_matches = rust.search_state.had_table_matches;
        rust.search_state.matches = result.matches;
        rust.search_state.active_index = next_index;
        rust.search_state.error = result.error;
        rust.search_state.match_bg_css = qcolor_css(match_bg);
        rust.search_state.active_bg_css = qcolor_css(active_bg);
        rust.search_state.active_fg_css = qcolor_css(active_fg);

        let expanded = expand_collapsed_for_active_match(
            &new_source,
            &mut rust.heading_collapse,
            &rust.search_state,
        );
        apply_search_highlights_to_document(
            document,
            &new_source,
            &rust.search_state,
            match_bg,
            active_bg,
            active_fg,
        );
        build_search_response(
            &new_source,
            &mut rust.search_state,
            &rust.heading_collapse,
            prev_had_table_matches,
            expanded,
            Some(1),
        )
    }

    fn replace_all_matches(
        mut self: Pin<&mut Self>,
        document: &QVariant,
        replacement: &QString,
        match_bg: &QColor,
        active_bg: &QColor,
        active_fg: &QColor,
    ) -> QVariant {
        let (query, options) = {
            let state = &self.search_state;
            if !state.active || state.reading_mode || state.query.is_empty() {
                return QVariant::default();
            }
            (state.query.clone(), state.options)
        };
        let source = String::from(&ffi::note_text(document));
        let replacement_str = String::from(replacement);
        let Some((edit, replaced_count)) =
            replace_all_matches(&source, &query, &replacement_str, options)
        else {
            return QVariant::default();
        };
        let utf16 = utf16_edit_from_core(&source, edit);
        if !ffi::replace_document_range(
            document,
            utf16.start,
            utf16.end,
            &QString::from(&utf16.replacement),
        ) {
            return QVariant::default();
        }

        let new_source = String::from(&ffi::note_text(document));
        let result = find_matches(&new_source, &query, options);
        let next_index = (!result.matches.is_empty()).then_some(0);

        let mut rust = self.as_mut().rust_mut();
        let rust = &mut *rust;
        let prev_had_table_matches = rust.search_state.had_table_matches;
        rust.search_state.matches = result.matches;
        rust.search_state.active_index = next_index;
        rust.search_state.error = result.error;
        rust.search_state.match_bg_css = qcolor_css(match_bg);
        rust.search_state.active_bg_css = qcolor_css(active_bg);
        rust.search_state.active_fg_css = qcolor_css(active_fg);

        apply_search_highlights_to_document(
            document,
            &new_source,
            &rust.search_state,
            match_bg,
            active_bg,
            active_fg,
        );
        build_search_response(
            &new_source,
            &mut rust.search_state,
            &rust.heading_collapse,
            prev_had_table_matches,
            false,
            Some(replaced_count as i32),
        )
    }

    fn reading_selected_text(&self, source: &QString, start: i32, end: i32) -> QString {
        let source_str = String::from(source);
        let (norm_start, norm_end) = if start <= end {
            (start, end)
        } else {
            (end, start)
        };
        let Some((byte_start, byte_end)) =
            byte_offset(&source_str, norm_start).zip(byte_offset(&source_str, norm_end))
        else {
            return QString::default();
        };
        QString::from(reading_selected_text(&source_str, byte_start..byte_end).as_str())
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
        document_media_sequence(
            &source,
            start,
            (!note_dir.is_empty()).then(|| Path::new(&note_dir)),
            (!workspace_dir.is_empty()).then(|| Path::new(&workspace_dir)),
        )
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
        let source = String::from(source);
        let entries =
            collect_document_outline_utf16(&source, &self.heading_collapse.collapsed_ids);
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
        if start >= 0 && start <= end {
            let text = String::from(source);
            if let Some((start, end)) = byte_offset(&text, start).zip(byte_offset(&text, end)) {
                let mut rust = self.as_mut().rust_mut();
                let spans = &parsed_reading_spans(&mut rust.reading_spans, source).spans;
                let range = spans.focus_range(&text, start..end);
                let start = text[..range.start].encode_utf16().count() as i32;
                let end = start + text[range].encode_utf16().count() as i32;
                ffi::set_paragraph_focus(document, start, end, text_color);
                return selection_variant(start, end);
            }
        }
        ffi::set_paragraph_focus(document, -1, -1, text_color);
        QVariant::default()
    }

    fn invalidate_formatting_cache(mut self: Pin<&mut Self>) {
        self.as_mut().rust_mut().source_formatting = None;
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
        if source_mode {
            let mut rust = self.as_mut().rust_mut();
            // Cache syntax styles independently of focus and viewport geometry.
            if rust.source_formatting.as_ref().is_some_and(|((cached_src, cached_note, cached_ws), _)| {
                cached_src != source || cached_note != note_dir || cached_ws != workspace_dir
            }) {
                rust.source_formatting = None;
            }
            let (_, formatting) = rust.source_formatting.get_or_insert_with(|| {
                let note_dir_str = String::from(note_dir);
                let workspace_dir_str = String::from(workspace_dir);
                let note_dir_path =
                    (!note_dir_str.is_empty()).then(|| Path::new(note_dir_str.as_str()));
                let workspace_dir_path = (!workspace_dir_str.is_empty())
                    .then(|| Path::new(workspace_dir_str.as_str()));
                (
                    (source.clone(), note_dir.clone(), workspace_dir.clone()),
                    source_markdown_formatting(
                        &String::from(source),
                        note_dir_path,
                        workspace_dir_path,
                    ),
                )
            });
            ffi::apply_markdown_formatting(
                document,
                &formatting.as_ranges(),
                marker_color,
                link_color,
                dark_mode,
                false,
            );
            return QVariant::default();
        }

        self.as_mut().rust_mut().source_formatting = None;
        let source_key = source;
        let source = String::from(source);
        let heights = parse_keyed_heights(&String::from(table_heights));
        let media_h = parse_keyed_heights(&String::from(media_heights));
        let note_dir_str = String::from(note_dir);
        let workspace_dir_str = String::from(workspace_dir);
        let note_dir_path = (!note_dir_str.is_empty()).then(|| Path::new(note_dir_str.as_str()));
        let workspace_dir_path =
            (!workspace_dir_str.is_empty()).then(|| Path::new(workspace_dir_str.as_str()));
        let link_hex = format!(
            "#{:02x}{:02x}{:02x}",
            link_color.red().clamp(0, 255),
            link_color.green().clamp(0, 255),
            link_color.blue().clamp(0, 255)
        );
        let (
            mut ranges,
            rendered_tables,
            rendered_media,
            rendered_list_markers,
            rendered_headings,
            rendered_code_blocks,
        ) = {
            let mut rust = self.as_mut().rust_mut();
            let rust = &mut *rust;
            let spans = &parsed_reading_spans(&mut rust.reading_spans, source_key).spans;
            markdown_formatting_with_collapse(
                &source,
                start,
                end,
                &heights,
                &media_h,
                &link_hex,
                note_dir_path,
                workspace_dir_path,
                &mut rust.media_tracker,
                &mut rust.heading_collapse,
                reading_mode.then_some(spans),
                &spans.links,
                rust.search_state.active.then_some(&rust.search_state),
            )
        };
        let rendered_math = self.as_mut().rust_mut().math_cache.format(
            &source, &mut ranges, math_size, math_ink, text_width, device_pixel_ratio,
        );
        ffi::apply_markdown_formatting(
            document,
            &ranges.as_ranges(),
            marker_color,
            link_color,
            dark_mode,
            reading_mode,
        );
        let mut response = VariantMap::default();
        response.insert(QString::from("math"), QVariant::from(&rendered_math));
        response.insert(QString::from("readingDecorations"), QVariant::from(&ranges.reading_decorations));
        // Flat [start, end, ...] UTF-16 ranges of markers rendered invisible, for caret stepping.
        let mut hidden_syntax = QList::<QVariant>::default();
        for position in &ranges.hidden {
            hidden_syntax.append(QVariant::from(position));
        }
        response.insert(QString::from("hiddenSyntax"), QVariant::from(&hidden_syntax));
        response.insert(
            QString::from("tables"),
            rendered_tables_variant(&rendered_tables),
        );
        response.insert(
            QString::from("media"),
            rendered_media_variant(&rendered_media),
        );
        response.insert(
            QString::from("listMarkers"),
            rendered_list_markers_variant(&rendered_list_markers),
        );
        response.insert(
            QString::from("headings"),
            rendered_headings_variant(&rendered_headings),
        );
        response.insert(
            QString::from("codeBlocks"),
            rendered_code_blocks_variant(&rendered_code_blocks),
        );
        QVariant::from(&response)
    }

    fn active_spans(&self, source: &QString, start: i32, end: i32) -> QString {
        let source = String::from(source);
        let (Some(start), Some(end)) = (byte_offset(&source, start), byte_offset(&source, end))
        else {
            return QString::from("Selection is outside text boundaries");
        };
        let selection = start..end;
        let spans = document_spans(&source);
        let headings = spans.headings.into_iter().filter_map(|heading| {
            heading
                .is_active(&selection)
                .then(|| (heading.source, format!("Heading {}", heading.level)))
        });
        let lists = spans.list_items.into_iter().filter_map(|item| {
            item.is_active(&selection).then(|| {
                let label = if item.is_task() {
                    String::from("Checkbox")
                } else if item.is_ordered() {
                    String::from("Numbered List")
                } else {
                    String::from("Bullet List")
                };
                (item.line, label)
            })
        });
        let tables = spans.tables.into_iter().filter_map(|table| {
            table
                .is_active(&selection)
                .then(|| (table.source, String::from("Table")))
        });
        let media = spans.media.into_iter().filter_map(|media| {
            media
                .is_active(&selection)
                .then(|| (media.source, String::from("Media")))
        });
        let code_blocks = spans.code_blocks.into_iter().filter_map(|cb| {
            cb.is_active(&selection)
                .then(|| (cb.source, String::from("Code Block")))
        });
        let inlines = spans
            .inlines
            .into_iter()
            .filter(|span| span.is_active(&selection))
            .map(|span| {
                let kind = match span.kind {
                    InlineKind::Bold => "Bold",
                    InlineKind::Italic => "Italic",
                    InlineKind::Highlight => "Highlight",
                    InlineKind::Strikethrough => "Strikethrough",
                    InlineKind::Link => "Link",
                };
                (span.source, kind.into())
            });
        let mut active: Vec<_> = headings
            .chain(lists)
            .chain(tables)
            .chain(media)
            .chain(code_blocks)
            .chain(inlines)
            .collect();
        if active.is_empty() {
            QString::from("No active spans")
        } else {
            active.sort_by_key(|(range, _)| range.start);
            let labels: Vec<_> = active
                .into_iter()
                .map(|(range, kind)| format!("{kind} ({}–{})", range.start, range.end))
                .collect();
            QString::from(&labels.join(" · "))
        }
    }
}

/// Link to `target_url` relative to the note's folder, or by file URL when the note is unsaved.
fn note_link_destination(note_directory: &str, target_url: &QUrl) -> Option<String> {
    let target = local_path(target_url).ok()?;
    if !note_directory.is_empty() {
        let canonical = |path: &Path| std::fs::canonicalize(path).unwrap_or_else(|_| path.to_path_buf());
        if let Some(relative) =
            relative_posix_path(&canonical(Path::new(note_directory)), &canonical(&target))
        {
            return Some(relative);
        }
    }
    // Leave the URL unencoded; the Markdown formatter encodes the destination once.
    let path = target.to_str()?.replace(std::path::MAIN_SEPARATOR, "/");
    let separator = if path.starts_with('/') { "" } else { "/" };
    Some(format!("file://{separator}{path}"))
}

fn resolved_link_url(note_url: &QString, url: &QUrl) -> QString {
    let url = QUrl::from(note_url).resolved(url);
    QString::from(url.to_encoded().to_string())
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

fn select_match_index(matches: &[SearchMatch], anchor_byte: Option<usize>) -> Option<usize> {
    if matches.is_empty() {
        return None;
    }
    let Some(anchor) = anchor_byte else {
        return Some(0);
    };
    let idx = matches.partition_point(|m| m.range.start < anchor);
    Some(if idx < matches.len() { idx } else { 0 })
}

fn collect_utf16_ranges(source: &str, byte_ranges: impl Iterator<Item = Range<usize>>) -> Vec<i32> {
    let mut out = Vec::new();
    let mut prev_byte = 0usize;
    let mut prev_utf16 = 0i32;
    for range in byte_ranges {
        if range.start >= range.end || range.end > source.len() {
            continue;
        }
        let start = if range.start >= prev_byte {
            prev_utf16 + source[prev_byte..range.start].encode_utf16().count() as i32
        } else {
            source[..range.start].encode_utf16().count() as i32
        };
        let end = start + source[range.start..range.end].encode_utf16().count() as i32;
        prev_byte = range.end;
        prev_utf16 = end;
        out.push(start);
        out.push(end);
    }
    out
}

fn expand_collapsed_for_active_match(
    source: &str,
    collapse: &mut HeadingCollapseTracker,
    state: &SearchState,
) -> bool {
    if collapse.collapsed_ids.is_empty() {
        return false;
    }
    let Some(active) = state.active_index.and_then(|idx| state.matches.get(idx)) else {
        return false;
    };
    let spans = document_spans(source);
    let sections = heading_sections(source, &spans.headings);
    collapse.reconcile(source, &sections);
    let before = collapse.collapsed_ids.len();
    collapse.expand_for_selection(source.len(), &sections, &active.range);
    collapse.collapsed_ids.len() != before
}

fn apply_search_highlights_to_document(
    document: &QVariant,
    source: &str,
    state: &SearchState,
    match_bg: &QColor,
    active_bg: &QColor,
    active_fg: &QColor,
) {
    let all_utf16 = collect_utf16_ranges(
        source,
        state.matches.iter().flat_map(|m| m.visible_ranges.iter().cloned()),
    );
    let active_utf16 = match state.active_index.and_then(|idx| state.matches.get(idx)) {
        Some(active) => collect_utf16_ranges(source, active.visible_ranges.iter().cloned()),
        None => Vec::new(),
    };
    ffi::set_search_highlights(
        document,
        &all_utf16,
        &active_utf16,
        match_bg,
        active_bg,
        active_fg,
    );
}

fn build_search_response(
    source: &str,
    state: &mut SearchState,
    collapse: &HeadingCollapseTracker,
    prev_had_table_matches: bool,
    expanded_heading: bool,
    replaced_count: Option<i32>,
) -> QVariant {
    let spans = document_spans(source);
    let sections = heading_sections(source, &spans.headings);
    let collapsed_byte_ranges = collapsed_body_ranges(&sections, &collapse.collapsed_ids);

    let has_table_matches = !spans.tables.is_empty()
        && state.matches.iter().any(|m| {
            spans
                .tables
                .iter()
                .any(|t| t.source.start < m.range.end && m.range.start < t.source.end)
        });
    state.had_table_matches = has_table_matches;
    let needs_table_refresh = has_table_matches || prev_had_table_matches;

    let mut active_start = -1i32;
    let mut active_end = -1i32;
    let mut table_index = -1i32;
    let mut table_row = -1i32;
    let mut table_col = -1i32;

    if let Some(active) = state.active_index.and_then(|idx| state.matches.get(idx)) {
        active_start = source[..active.range.start].encode_utf16().count() as i32;
        active_end = active_start + source[active.range.clone()].encode_utf16().count() as i32;

        for (raw_idx, table) in spans.tables.iter().enumerate() {
            if active.range.start >= table.source.start && active.range.start <= table.source.end {
                if let Some(vis_idx) =
                    visible_table_index_for_raw(&spans.tables, &collapsed_byte_ranges, raw_idx)
                {
                    table_index = vis_idx as i32;
                    match table.location_at(source, active.range.start) {
                        Some(TableLocation::Header(col)) | Some(TableLocation::Delimiter(col)) => {
                            table_row = 0;
                            table_col = col as i32;
                        }
                        Some(TableLocation::Body { row, col }) => {
                            table_row = (row + 1) as i32;
                            table_col = col as i32;
                        }
                        None => {}
                    }
                }
                break;
            }
        }
    }

    let count = state.matches.len() as i32;
    let active_index = state.active_index.map_or(-1, |idx| idx as i32);
    let error = state.error.as_deref().unwrap_or("");

    let mut map = VariantMap::default();
    map.insert(QString::from("count"), QVariant::from(&count));
    map.insert(QString::from("activeIndex"), QVariant::from(&active_index));
    map.insert(QString::from("activeStart"), QVariant::from(&active_start));
    map.insert(QString::from("activeEnd"), QVariant::from(&active_end));
    map.insert(QString::from("error"), QVariant::from(&QString::from(error)));
    map.insert(QString::from("tableIndex"), QVariant::from(&table_index));
    map.insert(QString::from("tableRow"), QVariant::from(&table_row));
    map.insert(QString::from("tableCol"), QVariant::from(&table_col));
    map.insert(
        QString::from("needsTableRefresh"),
        QVariant::from(&needs_table_refresh),
    );
    map.insert(
        QString::from("expandedHeading"),
        QVariant::from(&expanded_heading),
    );
    if let Some(replaced) = replaced_count {
        let did_replace = replaced > 0;
        map.insert(QString::from("replaced"), QVariant::from(&did_replace));
        map.insert(QString::from("replacedCount"), QVariant::from(&replaced));
    }
    QVariant::from(&map)
}

struct RenderedFormula {
    svg: String,
    image: Option<((u32, u32), QUrl)>,
    width: f64,
    ascent: f64,
    descent: f64,
}

impl RenderedFormula {
    fn new(tex: &str, display: bool, size: f64, ink: &QColor) -> Option<Self> {
        let rgba = [
            ink.red() as u8,
            ink.green() as u8,
            ink.blue() as u8,
            ink.alpha() as u8,
        ];
        let picture = leaf_math::typeset(tex, display, size, rgba).ok()?;
        let width = picture.px_width(size);
        let height = picture.px_height(size);
        if !width.is_finite() || !height.is_finite() || width <= 0.0 || height <= 0.0 {
            return None;
        }
        Some(Self {
            svg: picture.svg,
            image: None,
            width,
            ascent: picture.height * size,
            descent: picture.depth * size,
        })
    }

    fn image_url(&mut self, width: f64, height: f64, device_pixel_ratio: f64) -> Option<&QUrl> {
        // Qt Quick's data-URL SVG loader uses the SVG's intrinsic dimensions.
        // Size those dimensions in device pixels and leave the vector viewBox intact.
        const MAX_IMAGE_DIMENSION: f64 = 4096.0;
        let scale = device_pixel_ratio.max(1.0).min(MAX_IMAGE_DIMENSION / width.max(height));
        let width = (width * scale).ceil().max(1.0) as u32;
        let height = (height * scale).ceil().max(1.0) as u32;
        let size = (width, height);
        if self.image.as_ref().is_none_or(|(cached_size, _)| *cached_size != size) {
            let (header, body) = self.svg.split_at(self.svg.find('>')?);
            let mut svg = header.to_owned();
            for (attribute, pixels) in [(" width=\"", width), (" height=\"", height)] {
                let start = svg.find(attribute)? + attribute.len();
                let end = start + svg[start..].find('"')?;
                svg.replace_range(start..end, &pixels.to_string());
            }
            svg.push_str(body);
            let url = QUrl::from(&QString::from(&format!(
                "data:image/svg+xml,{}",
                encode_svg_data(&svg),
            )));
            self.image = Some((size, url));
        }
        self.image.as_ref().map(|(_, url)| url)
    }
}

#[derive(Default)]
struct MathRenderCache {
    style: Option<(f64, QColor)>,
    formulas: HashMap<(String, bool), Option<RenderedFormula>>,
}

impl MathRenderCache {
    fn format(
        &mut self,
        source: &str,
        ranges: &mut MarkdownFormatting,
        size: f64,
        ink: &QColor,
        text_width: f64,
        device_pixel_ratio: f64,
    ) -> QList<QVariant> {
        let mut overlays = QList::default();
        let position = |byte: usize| source[..byte].encode_utf16().count() as i32;
        let math_spans = std::mem::take(&mut ranges.math);
        if size <= 0.0 || text_width <= 1.0 {
            for (math, _) in math_spans {
                ranges.add_math_highlighting(math.source, math.block.is_some(), source, &position);
            }
            return overlays;
        }
        let mut previous = std::mem::take(&mut self.formulas);
        if self.style.as_ref().is_none_or(|(last_size, last_ink)| {
            *last_size != size || last_ink != ink
        }) {
            previous.clear();
            self.style = Some((size, ink.clone()));
        }
        let mut active_previews = HashMap::<i32, usize>::new();
        for (MathSpan { source: source_range, block, tex }, active) in math_spans {
            let display = block.is_some();
            let formula = self.formulas.entry((tex, display)).or_insert_with_key(|key| {
                previous.remove(key)
                    .unwrap_or_else(|| RenderedFormula::new(&key.0, display, size, ink))
            });
            if active || formula.is_none() {
                ranges.add_math_highlighting(source_range.clone(), display, source, &position);
            }
            let Some(formula) = formula else { continue };

            let start = position(source_range.start);
            let indent = ranges.list_blocks.iter()
                .find(|line| (line.start..line.end).contains(&start))
                .map_or(0.0, |line| f64::from(line.left_margin));
            let scale = ((text_width - indent).max(1.0) / formula.width).min(1.0);
            let width = formula.width * scale;
            let ascent = formula.ascent * scale;
            let descent = formula.descent * scale;
            let height = ascent + descent;
            let Some(url) = formula.image_url(width, height, device_pixel_ratio) else { continue };
            let reserved_height = height.ceil() as i32;
            let mut item = VariantMap::default();
            let anchor = if active {
                let (preview_start, preview_end) = if let Some(block) = block {
                    (position(block.start), position(block.end))
                } else {
                    // Place the preview after the whole paragraph, including any wrapped lines.
                    let end = source_range.end + source[source_range.end..]
                        .find(['\r', '\n']).unwrap_or(source.len() - source_range.end);
                    (start, position(end))
                };
                let offset = if let Some(&index) = active_previews.get(&preview_end) {
                    let media = &mut ranges.media[index];
                    let offset = media.bottom_margin;
                    media.bottom_margin += reserved_height + MEDIA_BOTTOM_PADDING;
                    media.reserved_height = media.bottom_margin;
                    offset
                } else {
                    active_previews.insert(preview_end, ranges.media.len());
                    let bottom_margin = MEDIA_REVEALED_GAP + reserved_height + MEDIA_BOTTOM_PADDING;
                    ranges.media.push(ffi::MediaBlockFormat {
                        start: preview_start,
                        end: preview_end,
                        active: true,
                        reserved_height: bottom_margin,
                        top_margin: if display { MEDIA_TOP_PADDING } else { 0 },
                        bottom_margin,
                    });
                    MEDIA_REVEALED_GAP
                };
                item.insert(QString::from("previewEnd"), QVariant::from(&preview_end));
                item.insert(QString::from("previewOffset"), QVariant::from(&offset));
                preview_start
            } else if let Some(block) = block {
                let first_line_end = block.start + source[block.clone()]
                    .find(['\r', '\n']).unwrap_or(block.len());
                let block_start = position(block.start);
                ranges.media.push(ffi::MediaBlockFormat {
                    start: block_start,
                    end: position(first_line_end),
                    active: false,
                    reserved_height,
                    top_margin: MEDIA_TOP_PADDING,
                    bottom_margin: MEDIA_BOTTOM_PADDING,
                });
                if first_line_end < block.end {
                    let line_break_width = if source[first_line_end..].starts_with("\r\n") { 2 } else { 1 };
                    ranges.collapsed_ranges.extend([
                        position(first_line_end + line_break_width),
                        position(block.end),
                    ]);
                }
                block_start
            } else {
                ranges.inline_math.push(ffi::InlineMathFormat {
                    start,
                    end: position(source_range.end),
                    width,
                    ascent,
                    descent,
                });
                start
            };

            item.insert(QString::from("start"), QVariant::from(&anchor));
            let edit_position = start + if display { 2 } else { 1 };
            item.insert(QString::from("editPosition"), QVariant::from(&edit_position));
            item.insert(QString::from("display"), QVariant::from(&display));
            item.insert(QString::from("url"), QVariant::from(url));
            item.insert(QString::from("width"), QVariant::from(&width));
            item.insert(QString::from("height"), QVariant::from(&height));
            item.insert(QString::from("ascent"), QVariant::from(&ascent));
            overlays.append(QVariant::from(&item));
        }
        overlays
    }
}

fn encode_svg_data(svg: &str) -> String {
    use std::fmt::Write as _;
    let mut encoded = String::with_capacity(svg.len());
    for byte in svg.bytes() {
        if byte.is_ascii_alphanumeric() || matches!(byte, b'-' | b'.' | b'_' | b'~') {
            encoded.push(char::from(byte));
        } else {
            let _ = write!(encoded, "%{byte:02X}");
        }
    }
    encoded
}

fn apply_reading_formatting(
    source: &str,
    spans: &ReadingSpans,
    ranges: &mut MarkdownFormatting,
) {
    let position = |byte| source[..byte].encode_utf16().count() as i32;
    let qt_range = |range: Range<usize>| position(range.start)..position(range.end);
    for code in spans.inline_code.iter().cloned() {
        let markup = &source[code.clone()];
        let opening = markup.bytes().take_while(|&b| b == b'`').count();
        let closing = markup.bytes().rev().take_while(|&b| b == b'`').count();
        let body = qt_range(code.start + opening..code.end - closing);
        ranges.inline_code.extend([body.start, body.end]);
        ranges.add_markers(false, [
            qt_range(code.start..code.start + opening),
            qt_range(code.end - closing..code.end),
        ]);
    }

    for heading in &spans.headings {
        ranges.add_heading(heading, false, &qt_range);
    }
    ranges.add_markers(false, spans.hidden_markers.iter().cloned().map(qt_range));
    for hidden in &spans.hidden_blocks {
        let prefix = source[..hidden.start].rsplit(['\r', '\n']).next().unwrap();
        let range = qt_range(hidden.start - prefix.len()..hidden.end);
        ranges.collapsed_ranges.extend([range.start, range.end]);
    }

    for (kind, blocks) in [("quote", &spans.quotes), ("rule", &spans.rules)] {
        for block in blocks {
            let range = qt_range(block.clone());
            if ranges.collapsed_ranges.chunks_exact(2)
                .any(|hidden| (hidden[0]..hidden[1]).contains(&range.start)) {
                continue;
            }
            if kind == "rule" {
                ranges.media.push(ffi::MediaBlockFormat {
                    start: range.start,
                    end: range.end,
                    active: false,
                    reserved_height: 18,
                    top_margin: 4,
                    bottom_margin: 4,
                });
            }
            let mut item = VariantMap::default();
            item.insert(QString::from("kind"), QVariant::from(&QString::from(kind)));
            item.insert(QString::from("start"), QVariant::from(&range.start));
            let end = source[..block.end].trim_end_matches(['\r', '\n']).len();
            item.insert(QString::from("end"), QVariant::from(&position(end)));
            ranges.reading_decorations.append(QVariant::from(&item));
        }
    }
}

#[derive(Default)]
struct MarkdownFormatting {
    headings: Vec<ffi::HeadingFormat>,
    list_blocks: Vec<ffi::ListBlockFormat>,
    tables: Vec<ffi::TableBlockFormat>,
    media: Vec<ffi::MediaBlockFormat>,
    code_blocks: Vec<ffi::CodeBlockFormat>,
    syntax_tokens: Vec<ffi::SyntaxHighlightSpan>,
    inline_code: Vec<i32>,
    inline_math: Vec<ffi::InlineMathFormat>,
    math_source: Vec<i32>,
    math_tokens: Vec<ffi::SyntaxHighlightSpan>,
    math: Vec<(MathSpan, bool)>,
    table_pipes: Vec<i32>,
    bold: Vec<i32>,
    italic: Vec<i32>,
    highlight: Vec<i32>,
    strikethrough: Vec<i32>,
    checked_tasks: Vec<i32>,
    links: Vec<i32>,
    broken_links: Vec<i32>,
    revealed: Vec<i32>,
    hidden: Vec<i32>,
    collapsed_ranges: Vec<i32>,
    reading_decorations: QList<QVariant>,
}

impl MarkdownFormatting {
    fn as_ranges(&self) -> ffi::FormattingRanges<'_> {
        ffi::FormattingRanges {
            headings: &self.headings,
            list_blocks: &self.list_blocks,
            tables: &self.tables,
            media: &self.media,
            code_blocks: &self.code_blocks,
            syntax_tokens: &self.syntax_tokens,
            inline_code: &self.inline_code,
            inline_math: &self.inline_math,
            math_source: &self.math_source,
            math_tokens: &self.math_tokens,
            table_pipes: &self.table_pipes,
            bold: &self.bold,
            italic: &self.italic,
            highlight: &self.highlight,
            strikethrough: &self.strikethrough,
            checked_tasks: &self.checked_tasks,
            links: &self.links,
            broken_links: &self.broken_links,
            revealed: &self.revealed,
            hidden: &self.hidden,
            collapsed_ranges: &self.collapsed_ranges,
        }
    }

    fn add_heading(
        &mut self,
        heading: &HeadingSpan,
        show_markers: bool,
        qt_range: &impl Fn(Range<usize>) -> Range<i32>,
    ) {
        let range = qt_range(heading.source.clone());
        let (top_margin, bottom_margin) = heading_vertical_padding(heading.level);
        self.headings.push(ffi::HeadingFormat {
            start: range.start,
            end: range.end,
            level: heading.level,
            top_margin,
            bottom_margin,
        });
        self.add_markers(show_markers, heading.markers.iter().cloned().map(qt_range));
    }

    fn add_emphasis(
        &mut self,
        span: &InlineSpan,
        show_markers: bool,
        qt_range: &impl Fn(Range<usize>) -> Range<i32>,
    ) {
        let style = match span.kind {
            InlineKind::Bold => &mut self.bold,
            InlineKind::Italic => &mut self.italic,
            InlineKind::Highlight => &mut self.highlight,
            InlineKind::Strikethrough => &mut self.strikethrough,
            InlineKind::Link => return,
        };
        let Some([opening, closing]) = span.emphasis_markers() else {
            return;
        };
        let content = qt_range(opening.end..closing.start);
        style.extend([content.start, content.end]);
        self.add_markers(show_markers, [opening, closing].into_iter().map(qt_range));
    }

    fn add_code_highlighting(
        &mut self,
        block: &CodeBlockSpan,
        source: &str,
        content_start: i32,
    ) {
        let body = block.code_text(source);
        append_syntax_spans(
            &mut self.syntax_tokens,
            body,
            content_start,
            highlight_code(body, &block.language),
        );
    }

    fn add_math_highlighting(
        &mut self,
        range: Range<usize>,
        display: bool,
        source: &str,
        position: &impl Fn(usize) -> i32,
    ) {
        let delimiter_width = if display { 2 } else { 1 };
        let body = &source[range.start + delimiter_width..range.end - delimiter_width];
        let start = position(range.start);
        let end = position(range.end);
        let delimiter_width = delimiter_width as i32;
        self.math_source.extend([start, end]);
        self.add_markers(true, [start..start + delimiter_width, end - delimiter_width..end]);
        append_syntax_spans(
            &mut self.math_tokens,
            body,
            start + delimiter_width,
            highlight_math(body),
        );
    }

    fn add_markers(&mut self, visible: bool, markers: impl IntoIterator<Item = Range<i32>>) {
        let target = if visible {
            &mut self.revealed
        } else {
            &mut self.hidden
        };
        for marker in markers {
            if !marker.is_empty() {
                target.extend([marker.start, marker.end]);
            }
        }
    }
}

fn append_syntax_spans(
    target: &mut Vec<ffi::SyntaxHighlightSpan>,
    body: &str,
    content_start: i32,
    tokens: Vec<SyntaxToken>,
) {
    let mut previous_byte = 0;
    let mut end = content_start;
    for token in tokens {
        // The token ranges are sorted, so each byte is converted at most once.
        let start = end + body[previous_byte..token.range.start].encode_utf16().count() as i32;
        end = start + body[token.range.clone()].encode_utf16().count() as i32;
        previous_byte = token.range.end;
        if start < end {
            target.push(ffi::SyntaxHighlightSpan {
                start,
                end,
                kind: token.kind as u8,
            });
        }
    }
}

#[derive(Debug, PartialEq, Eq)]
struct RenderedCell {
    row: i32,
    col: i32,
    is_header: bool,
    html: String,
    raw_text: String,
    plain_text: String,
    edit_position: i32,
}

#[derive(Debug, PartialEq, Eq)]
struct RenderedTable {
    key: String,
    start: i32,
    end: i32,
    columns: i32,
    row_count: i32,
    cells: Vec<RenderedCell>,
}

#[derive(Debug, PartialEq, Eq)]
struct RenderedListMarker {
    line_start: i32,
    content_start: i32,
    depth: i32,
    is_ordered: bool,
    is_task: bool,
    is_checked: bool,
    label: String,
    gutter_width: i32,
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

#[derive(Debug, PartialEq)]
struct RenderedMedia {
    occurrence_id: String,
    start: i32,
    end: i32,
    paragraph_start: i32,
    paragraph_end: i32,
    active: bool,
    is_wiki: bool,
    is_video: bool,
    reference: String,
    file_url: String,
    file_name: String,
    freshness_key: String,
    alt: String,
    uuid: String,
    requested_width: f64,
    reserved_height: i32,
    stack_offset: i32,
}

fn parse_keyed_heights(encoded: &str) -> HashMap<String, i32> {
    let mut map = HashMap::new();
    for entry in encoded.split(';') {
        if let Some((key, val)) = entry.split_once('=') {
            if !key.is_empty() {
                if let Ok(height) = val.trim().parse::<i32>() {
                    if height > 0 {
                        map.insert(key.to_string(), height);
                    }
                }
            }
        }
    }
    map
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
        map.insert(QString::from("stackOffset"), QVariant::from(&item.stack_offset));
        list.append(QVariant::from(&map));
    }
    QVariant::from(&list)
}

fn local_media_info(path: &Path) -> Option<(String, String, bool)> {
    let url = path_url(path)?;
    let name = path.file_name()?.to_string_lossy().into_owned();
    Some((String::from(&url), name, is_video_path(path)))
}

fn remote_media_info(reference: &str) -> Option<(String, String, bool)> {
    let url = QUrl::from(reference);
    if !url
        .scheme()
        .is_some_and(|scheme| matches!(String::from(&scheme).as_str(), "http" | "https"))
    {
        return None;
    }
    let path = String::from(&url.path());
    let path = Path::new(&path);
    let name = path.file_name().unwrap_or_default().to_string_lossy().into_owned();
    Some((url.to_string(), name, is_video_path(path)))
}

fn collect_document_media_sequence(
    source: &str,
    start: i32,
    note_dir: Option<&Path>,
    workspace_dir: Option<&Path>,
) -> (Vec<ResolvedMediaLink>, i32) {
    let parsed = collect_link_targets(source);
    let mut index = -1;
    let mut items = Vec::new();
    for link in &parsed.media_links {
        let Some(resolved) = resolve_media_link(link, note_dir, workspace_dir, true) else {
            continue;
        };
        if !resolved.can_preview {
            continue;
        }
        if resolved.start == start {
            index = items.len() as i32;
        }
        items.push(resolved);
    }
    (items, index)
}

fn document_media_sequence(
    source: &str,
    start: i32,
    note_dir: Option<&Path>,
    workspace_dir: Option<&Path>,
) -> QVariant {
    let (resolved_items, index) =
        collect_document_media_sequence(source, start, note_dir, workspace_dir);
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

/// Where a document mentions an attachment. Notes use the text range and canvases the card.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub(crate) struct AttachmentOccurrenceEntry {
    pub(crate) start: i32,
    pub(crate) end: i32,
    pub(crate) line: i32,
    pub(crate) raw_markdown: String,
    pub(crate) reference: String,
    pub(crate) card_id: String,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct GroupedAttachment {
    id: String,
    pub(crate) file_name: String,
    display_path: String,
    reference: String,
    markdown_syntax: String,
    file_url: String,
    local_path: String,
    freshness_key: String,
    format: String,
    size_bytes: i64,
    size_text: String,
    kind: String,
    category: String,
    is_image: bool,
    is_video: bool,
    is_remote: bool,
    pub(crate) is_missing: bool,
    pub(crate) can_preview: bool,
    host: String,
    alt: String,
    pub(crate) occurrences: Vec<AttachmentOccurrenceEntry>,
}

/// Collects attachments in the order they are added, merging repeated mentions of a file.
pub(crate) struct AttachmentGroups<'a> {
    note_dir: Option<&'a Path>,
    workspace_dir: Option<&'a Path>,
    groups: Vec<GroupedAttachment>,
    index_by_id: HashMap<String, usize>,
}

fn is_document_extension(extension: &str) -> bool {
    matches!(
        extension.to_ascii_lowercase().as_str(),
        "pdf"
            | "md"
            | "markdown"
            | "txt"
            | "doc"
            | "docx"
            | "xls"
            | "xlsx"
            | "ppt"
            | "pptx"
            | "odt"
            | "ods"
            | "odp"
            | "rtf"
            | "csv"
            | "epub"
            | "pages"
            | "numbers"
            | "key"
            | "html"
            | "htm"
            | "json"
            | "xml"
            | "yaml"
            | "yml"
            | "toml"
    )
}

fn classify_attachment(
    file_name: &str,
    syntax: AttachmentSyntax,
) -> (&'static str, &'static str, bool, bool, String) {
    let lower_name = file_name.to_ascii_lowercase();
    if lower_name.ends_with(".canvas.json") {
        return ("document", "document", false, false, "CANVAS".to_string());
    }

    let ext = Path::new(file_name)
        .extension()
        .and_then(|e| e.to_str())
        .unwrap_or("");
    let format = if ext.is_empty() || ext.len() > 10 {
        String::new()
    } else {
        ext.to_ascii_uppercase()
    };

    if is_image_extension(ext) || ext.eq_ignore_ascii_case("svg") {
        ("image", "image", true, false, format)
    } else if is_video_extension(ext) {
        ("video", "document", false, true, format)
    } else if is_audio_extension(ext) {
        ("audio", "document", false, false, format)
    } else if is_document_extension(ext) {
        ("document", "document", false, false, format)
    } else if syntax == AttachmentSyntax::MarkdownImage {
        ("image", "image", true, false, format)
    } else {
        ("file", "document", false, false, format)
    }
}

fn extract_remote_url_parts(url: &str) -> (String, String) {
    let without_qf = url.find(['?', '#']).map_or(url, |idx| &url[..idx]);
    let after_scheme = without_qf
        .find("://")
        .map_or(without_qf, |idx| &without_qf[idx + 3..]);
    let (host_port, path_part) = match after_scheme.find('/') {
        Some(slash) => (&after_scheme[..slash], &after_scheme[slash + 1..]),
        None => (after_scheme, ""),
    };
    let host = host_port
        .rsplit('@')
        .next()
        .unwrap_or(host_port)
        .split(':')
        .next()
        .unwrap_or(host_port)
        .to_string();
    let file_name = path_part
        .rsplit('/')
        .next()
        .unwrap_or("")
        .to_string();
    (host, file_name)
}

fn relative_display_path(
    path: &Path,
    note_dir: Option<&Path>,
    workspace_dir: Option<&Path>,
    fallback: &str,
) -> String {
    let canonical = std::fs::canonicalize(path).ok();
    for base in [note_dir, workspace_dir].into_iter().flatten() {
        if let Ok(rel) = path.strip_prefix(base) {
            let s = rel.to_string_lossy();
            if !s.is_empty() {
                return s.into_owned();
            }
        }
        if let (Some(canon_path), Ok(canon_base)) = (&canonical, std::fs::canonicalize(base)) {
            if let Ok(rel) = canon_path.strip_prefix(&canon_base) {
                let s = rel.to_string_lossy();
                if !s.is_empty() {
                    return s.into_owned();
                }
            }
        }
    }
    fallback.to_string()
}

impl<'a> AttachmentGroups<'a> {
    pub(crate) fn new(note_dir: Option<&'a Path>, workspace_dir: Option<&'a Path>) -> Self {
        Self {
            note_dir,
            workspace_dir,
            groups: Vec::new(),
            index_by_id: HashMap::new(),
        }
    }

    pub(crate) fn into_groups(self) -> Vec<GroupedAttachment> {
        self.groups
    }

    /// Add every attachment in `source`. `card_id` names the canvas card that holds the text.
    pub(crate) fn add_markdown(&mut self, source: &str, card_id: &str) {
        // Advance UTF-16 offset and 1-based line counter monotonically across sorted occurrences.
        let mut cursor_byte = 0usize;
        let mut cursor_utf16 = 0i32;
        let mut cursor_line = 1i32;

        for occ in document_attachments(source) {
            if occ.source.start >= cursor_byte && occ.source.start <= source.len() {
                let slice = &source[cursor_byte..occ.source.start];
                cursor_utf16 += slice.encode_utf16().count() as i32;
                cursor_line += slice.bytes().filter(|&b| b == b'\n').count() as i32;
                cursor_byte = occ.source.start;
            }
            let utf16_start = if occ.source.start == cursor_byte {
                cursor_utf16
            } else {
                source[..occ.source.start].encode_utf16().count() as i32
            };
            let utf16_len = source[occ.source.clone()].encode_utf16().count() as i32;
            let utf16_end = utf16_start + utf16_len;
            let line = cursor_line;
            let resolution = resolve_attachment_reference(
                &occ.reference,
                occ.syntax == AttachmentSyntax::WikiEmbed,
                self.note_dir,
                self.workspace_dir,
            );
            self.add(
                resolution,
                occ.syntax,
                occ.label,
                AttachmentOccurrenceEntry {
                    start: utf16_start,
                    end: utf16_end,
                    line,
                    raw_markdown: source[occ.source].to_string(),
                    reference: occ.reference,
                    card_id: card_id.to_string(),
                },
            );
        }
    }

    pub(crate) fn add(
        &mut self,
        resolution: AttachmentResolution,
        syntax: AttachmentSyntax,
        label: String,
        occurrence: AttachmentOccurrenceEntry,
    ) {
        let group_id = match &resolution {
            AttachmentResolution::LocalExisting(path) => {
                let canonical =
                    std::fs::canonicalize(path).unwrap_or_else(|_| path.to_path_buf());
                format!("local:{}", canonical.to_string_lossy())
            }
            AttachmentResolution::Remote(url) => format!("remote:{url}"),
            AttachmentResolution::LocalMissing { normalized_key, .. } => {
                format!("missing:{normalized_key}")
            }
        };

        if let Some(&existing_idx) = self.index_by_id.get(&group_id) {
            let group = &mut self.groups[existing_idx];
            if group.alt.is_empty() && !label.is_empty() {
                group.alt = label;
            }
            group.occurrences.push(occurrence);
            return;
        }

        let (
            file_name,
            display_path,
            file_url,
            local_path,
            freshness_key,
            size_bytes,
            size_text,
            is_remote,
            is_missing,
            host,
        ) = match resolution {
            AttachmentResolution::LocalExisting(path) => {
                let name = path
                    .file_name()
                    .map(|n| n.to_string_lossy().into_owned())
                    .filter(|s| !s.is_empty())
                    .unwrap_or_else(|| occurrence.reference.clone());
                let disp = relative_display_path(
                    &path,
                    self.note_dir,
                    self.workspace_dir,
                    &occurrence.reference,
                );
                let url = path_url(&path).map(|u| String::from(&u)).unwrap_or_default();
                let abs = path.to_string_lossy().into_owned();
                let freshness = file_freshness_key(&path).unwrap_or_default();
                let (sz_bytes, sz_text) = match file_size_and_modified_ns(&path) {
                    Some((size, _)) => (size as i64, format_file_size(size)),
                    None => (-1, String::new()),
                };
                (
                    name, disp, url, abs, freshness, sz_bytes, sz_text, false, false,
                    String::new(),
                )
            }
            AttachmentResolution::Remote(url) => {
                let (host, url_file_name) = extract_remote_url_parts(&url);
                let name = if !url_file_name.is_empty() {
                    url_file_name
                } else if !label.is_empty() {
                    label.clone()
                } else if !host.is_empty() {
                    host.clone()
                } else {
                    url.clone()
                };
                let disp = if !host.is_empty() {
                    host.clone()
                } else {
                    url.clone()
                };
                (
                    name,
                    disp,
                    url,
                    String::new(),
                    String::new(),
                    -1,
                    String::new(),
                    true,
                    false,
                    host,
                )
            }
            AttachmentResolution::LocalMissing { candidate, .. } => {
                let stripped = occurrence
                    .reference
                    .find(['?', '#'])
                    .map_or(occurrence.reference.as_str(), |idx| &occurrence.reference[..idx]);
                let name = candidate
                    .as_deref()
                    .and_then(|p| p.file_name())
                    .map(|n| n.to_string_lossy().into_owned())
                    .filter(|s| !s.is_empty())
                    .or_else(|| {
                        Path::new(stripped)
                            .file_name()
                            .map(|n| n.to_string_lossy().into_owned())
                            .filter(|s| !s.is_empty())
                    })
                    .unwrap_or_else(|| occurrence.reference.clone());
                (
                    name,
                    occurrence.reference.clone(),
                    String::new(),
                    String::new(),
                    String::new(),
                    -1,
                    String::new(),
                    false,
                    true,
                    String::new(),
                )
            }
        };

        let (kind, category, is_image, is_video, format) =
            classify_attachment(&file_name, syntax);
        let can_preview = (is_image || is_video) && !is_missing && !file_url.is_empty();

        let idx = self.groups.len();
        self.index_by_id.insert(group_id.clone(), idx);
        self.groups.push(GroupedAttachment {
            id: group_id,
            file_name,
            display_path,
            reference: occurrence.reference.clone(),
            markdown_syntax: occurrence.raw_markdown.clone(),
            file_url,
            local_path,
            freshness_key,
            format,
            size_bytes,
            size_text,
            kind: kind.to_string(),
            category: category.to_string(),
            is_image,
            is_video,
            is_remote,
            is_missing,
            can_preview,
            host,
            alt: label,
            occurrences: vec![occurrence],
        });
    }
}

fn collect_document_attachments(
    source: &str,
    note_dir: Option<&Path>,
    workspace_dir: Option<&Path>,
) -> Vec<GroupedAttachment> {
    let mut attachments = AttachmentGroups::new(note_dir, workspace_dir);
    attachments.add_markdown(source, "");
    attachments.into_groups()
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
        map.insert(QString::from("id"), QVariant::from(&QString::from(group.id.as_str())));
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
        map.insert(QString::from("kind"), QVariant::from(&QString::from(group.kind.as_str())));
        map.insert(
            QString::from("category"),
            QVariant::from(&QString::from(group.category.as_str())),
        );
        map.insert(QString::from("isImage"), QVariant::from(&group.is_image));
        map.insert(QString::from("isVideo"), QVariant::from(&group.is_video));
        map.insert(QString::from("isRemote"), QVariant::from(&group.is_remote));
        map.insert(QString::from("isMissing"), QVariant::from(&group.is_missing));
        map.insert(QString::from("canPreview"), QVariant::from(&group.can_preview));
        map.insert(QString::from("host"), QVariant::from(&QString::from(group.host.as_str())));
        map.insert(QString::from("alt"), QVariant::from(&QString::from(group.alt.as_str())));
        map.insert(
            QString::from("occurrenceCount"),
            QVariant::from(&(group.occurrences.len() as i32)),
        );
        map.insert(QString::from("occurrences"), QVariant::from(&occurrences));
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

#[derive(Debug, PartialEq, Eq)]
struct RenderedHeading {
    key: String,
    heading_index: i32,
    level: i32,
    start: i32,
    end: i32,
    content_start: i32,
    trailing_end: i32,
    body_start: i32,
    body_end: i32,
    collapsed: bool,
    title: String,
}

#[derive(Debug, PartialEq, Eq)]
struct RenderedCodeBlock {
    key: String,
    start: i32,
    end: i32,
    opening_start: i32,
    opening_end: i32,
    opening_active: bool,
    has_closing_fence: bool,
    closing_start: i32,
    closing_end: i32,
    closing_active: bool,
    language: String,
    canonical_language: String,
    display_language: String,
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

#[derive(Debug, PartialEq, Eq)]
struct OutlineEntryUtf16 {
    key: String,
    heading_index: i32,
    level: i32,
    depth: i32,
    parent_index: i32,
    has_children: bool,
    title: String,
    raw_markdown: String,
    start: i32,
    end: i32,
    content_start: i32,
    content_end: i32,
    section_start: i32,
    section_end: i32,
    line_number: i32,
    collapsible: bool,
    section_collapsed: bool,
}

fn collect_document_outline_utf16(
    source: &str,
    collapsed_ids: &HashSet<HeadingId>,
) -> Vec<OutlineEntryUtf16> {
    let outline: Vec<OutlineHeading> = document_outline(source);
    if outline.is_empty() {
        return Vec::new();
    }

    let mut utf16_cursor_byte = 0usize;
    let mut utf16_cursor_pos = 0i32;
    let mut to_utf16 = |byte: usize| -> i32 {
        let clamped = byte.min(source.len());
        if clamped >= utf16_cursor_byte {
            utf16_cursor_pos += source[utf16_cursor_byte..clamped].encode_utf16().count() as i32;
            utf16_cursor_byte = clamped;
            utf16_cursor_pos
        } else {
            source[..clamped].encode_utf16().count() as i32
        }
    };

    outline
        .into_iter()
        .map(|entry| {
            let start = to_utf16(entry.heading.start);
            let content_start = to_utf16(entry.content.start);
            let content_end = to_utf16(entry.content.end);
            let end = to_utf16(entry.heading.end);
            let section_start = start;
            let section_end = source[..entry.section.end.min(source.len())]
                .encode_utf16()
                .count() as i32;
            let section_collapsed = entry
                .heading_id
                .as_ref()
                .is_some_and(|id| entry.collapsible && collapsed_ids.contains(id));

            OutlineEntryUtf16 {
                key: entry.key,
                heading_index: entry.heading_index.map_or(-1, |idx| idx as i32),
                level: i32::from(entry.level),
                depth: entry.depth as i32,
                parent_index: entry.parent_index.map_or(-1, |idx| idx as i32),
                has_children: entry.has_children,
                title: entry.title,
                raw_markdown: entry.raw_markdown,
                start,
                end,
                content_start,
                content_end,
                section_start,
                section_end,
                line_number: entry.line_number as i32,
                collapsible: entry.collapsible,
                section_collapsed,
            }
        })
        .collect()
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

fn visible_table_index_for_raw(
    tables: &[notes_core::TableSpan],
    collapsed_ranges: &[Range<usize>],
    raw_table_index: usize,
) -> Option<usize> {
    let mut visible_idx = 0usize;
    for (idx, table) in tables.iter().enumerate() {
        if is_range_hidden_by_collapse(&table.source, collapsed_ranges) {
            if idx == raw_table_index {
                return None;
            }
            continue;
        }
        if idx == raw_table_index {
            return Some(visible_idx);
        }
        visible_idx += 1;
    }
    None
}

#[cfg(test)]
#[allow(clippy::too_many_arguments)]
fn markdown_formatting_with_overlays(
    source: &str,
    start: i32,
    end: i32,
    table_heights: &HashMap<String, i32>,
    media_heights: &HashMap<String, i32>,
    link_color_hex: &str,
    note_dir: Option<&Path>,
    workspace_dir: Option<&Path>,
    tracker: &mut OccurrenceTracker,
) -> (
    MarkdownFormatting,
    Vec<RenderedTable>,
    Vec<RenderedMedia>,
    Vec<RenderedListMarker>,
) {
    let mut collapse = HeadingCollapseTracker::default();
    let (ranges, tables, media, list_markers, _, _) = markdown_formatting_with_collapse(
        source,
        start,
        end,
        table_heights,
        media_heights,
        link_color_hex,
        note_dir,
        workspace_dir,
        tracker,
        &mut collapse,
        None,
        &[],
        None,
    );
    (ranges, tables, media, list_markers)
}

#[cfg(test)]
fn markdown_formatting(source: &str, start: i32, end: i32) -> MarkdownFormatting {
    let mut tracker = OccurrenceTracker::default();
    markdown_formatting_with_overlays(
        source,
        start,
        end,
        &HashMap::new(),
        &HashMap::new(),
        "#1a73e8",
        None,
        None,
        &mut tracker,
    )
    .0
}

#[cfg(test)]
fn markdown_formatting_with_tables(
    source: &str,
    start: i32,
    end: i32,
    table_heights: &HashMap<String, i32>,
    link_color_hex: &str,
) -> (MarkdownFormatting, Vec<RenderedTable>) {
    let mut tracker = OccurrenceTracker::default();
    let (fmt, tables, _, _) = markdown_formatting_with_overlays(
        source,
        start,
        end,
        table_heights,
        &HashMap::new(),
        link_color_hex,
        None,
        None,
        &mut tracker,
    );
    (fmt, tables)
}

const MEDIA_TOP_PADDING: i32 = 12;
const MEDIA_BOTTOM_PADDING: i32 = 12;
const MEDIA_REVEALED_GAP: i32 = 8;
const HEADING_TOP_PADDING: [i32; 6] = [18, 14, 11, 8, 6, 4];
const HEADING_BOTTOM_PADDING: [i32; 6] = [8, 6, 5, 4, 3, 2];
const LIST_BASE_GUTTER: i32 = 24;
const LIST_EXTRA_DIGIT_WIDTH: i32 = 8;

fn heading_vertical_padding(level: u8) -> (i32, i32) {
    let idx = usize::from(level.clamp(1, 6) - 1);
    (HEADING_TOP_PADDING[idx], HEADING_BOTTOM_PADDING[idx])
}

fn is_missing_local_media(
    reference: &str,
    is_wiki: bool,
    note_dir: Option<&Path>,
    workspace_dir: Option<&Path>,
) -> bool {
    matches!(
        resolve_attachment_reference(reference, is_wiki, note_dir, workspace_dir),
        AttachmentResolution::LocalMissing { .. }
    )
}

fn source_markdown_formatting(
    source: &str,
    note_dir: Option<&Path>,
    workspace_dir: Option<&Path>,
) -> MarkdownFormatting {
    let spans = document_spans(source);
    let mut ranges = MarkdownFormatting::default();
    let position = |byte| source[..byte].encode_utf16().count() as i32;
    let qt_range = |range: Range<usize>| position(range.start)..position(range.end);

    for math in &spans.math {
        ranges.add_math_highlighting(math.source.clone(), math.block.is_some(), source, &position);
    }
    for heading in &spans.headings {
        ranges.add_heading(heading, true, &qt_range);
    }
    for span in &spans.inlines {
        ranges.add_emphasis(span, true, &qt_range);
    }
    for code in spans.inline_code {
        let range = qt_range(code.clone());
        ranges.inline_code.extend([range.start, range.end]);
        let width = source[code.clone()].bytes().take_while(|&ch| ch == b'`').count();
        ranges.add_markers(true, [
            qt_range(code.start..code.start + width),
            qt_range(code.end - width..code.end),
        ]);
    }

    for link in &spans.links {
        ranges.add_markers(true, link.delimiters().map(qt_range));
        let label = qt_range(link.label.clone());
        ranges.links.extend([label.start, label.end]);
        if let Some(url) = link.editable_url().filter(|url| url != &link.label) {
            let url = qt_range(url);
            ranges.links.extend([url.start, url.end]);
        }
    }
    for item in &spans.list_items {
        ranges.add_markers(true, [qt_range(item.prefix())]);
        if item.is_checked() {
            let content = qt_range(item.content.clone());
            ranges.checked_tasks.extend([content.start, content.end]);
            for line in &item.continuation_lines {
                let content = qt_range(line.indent.end..line.line.end);
                ranges.checked_tasks.extend([content.start, content.end]);
            }
        }
    }

    for table in &spans.tables {
        ranges.add_markers(true, [qt_range(table.delimiter.clone())]);
        for row in table.all_rows() {
            ranges.add_markers(true, row.pipes.iter().cloned().map(qt_range));
        }
    }
    for media in &spans.media {
        ranges.add_markers(true, media.delimiters().into_iter().map(qt_range));
        if let Some(target) = media.editable_target().map(qt_range) {
            let is_wiki = media.syntax == MediaSyntax::Wiki;
            if is_missing_local_media(&media.reference, is_wiki, note_dir, workspace_dir) {
                ranges.broken_links.extend([target.start, target.end]);
            } else {
                ranges.links.extend([target.start, target.end]);
            }
        }
    }

    for block in &spans.code_blocks {
        let range = qt_range(block.source.clone());
        let opening = qt_range(block.opening_fence_line.clone());
        let (closing_start, closing_end) = block.closing_fence_line.clone().map(qt_range)
            .map_or((-1, -1), |closing| (closing.start, closing.end));
        ranges.code_blocks.push(ffi::CodeBlockFormat {
            has_card: false,
            start: range.start,
            end: range.end,
            opening_start: opening.start,
            opening_end: opening.end,
            opening_active: true,
            closing_start,
            closing_end,
            closing_active: closing_start >= 0,
        });
        ranges.add_code_highlighting(block, source, position(block.content.start));
    }
    ranges
}

/// Format Qt's original source buffer in place, so displayed and source
/// positions use the same UTF-16 coordinates even for hidden markers.
/// Tables always remain rendered as interactive visual grids (Obsidian-style).
/// Standalone media paragraphs collapse to their preview when inactive and show
/// editable source above the same preview when active.
/// Collapsed heading sections hide their body blocks while retaining source text.
#[allow(clippy::too_many_arguments)]
fn markdown_formatting_with_collapse(
    source: &str,
    start: i32,
    end: i32,
    table_heights: &HashMap<String, i32>,
    media_heights: &HashMap<String, i32>,
    link_color_hex: &str,
    note_dir: Option<&Path>,
    workspace_dir: Option<&Path>,
    tracker: &mut OccurrenceTracker,
    collapse_tracker: &mut HeadingCollapseTracker,
    reading: Option<&ReadingSpans>,
    links: &[(Range<usize>, String)],
    search: Option<&SearchState>,
) -> (
    MarkdownFormatting,
    Vec<RenderedTable>,
    Vec<RenderedMedia>,
    Vec<RenderedListMarker>,
    Vec<RenderedHeading>,
    Vec<RenderedCodeBlock>,
) {
    let selection = if reading.is_some() {
        None
    } else {
        byte_offset(source, start)
            .zip(byte_offset(source, end))
            .map(|(start, end)| start..end)
    };
    let mut ranges = MarkdownFormatting::default();
    let mut rendered_tables = Vec::new();
    let mut rendered_media = Vec::new();
    let mut rendered_list_markers = Vec::new();
    let mut rendered_headings = Vec::new();
    let mut rendered_code_blocks = Vec::new();
    let position = |byte| source[..byte].encode_utf16().count() as i32;
    let qt_range = |range: Range<usize>| position(range.start)..position(range.end);
    let spans = document_spans(source);

    let sections = heading_sections(source, &spans.headings);
    collapse_tracker.reconcile(source, &sections);
    let collapsed_byte_ranges = collapsed_body_ranges(&sections, &collapse_tracker.collapsed_ids);
    for collapsed in &collapsed_byte_ranges {
        let qt = qt_range(collapsed.clone());
        ranges.collapsed_ranges.extend([qt.start, qt.end]);
    }

    for (idx, code_block) in spans.code_blocks.iter().enumerate() {
        if is_range_hidden_by_collapse(&code_block.source, &collapsed_byte_ranges) {
            continue;
        }
        let block_qt = qt_range(code_block.source.clone());
        let opening_qt = qt_range(code_block.opening_fence_line.clone());
        let opening_active = selection
            .as_ref()
            .is_some_and(|sel| code_block.is_opening_fence_active(sel));
        let (has_closing_fence, closing_start, closing_end, closing_active) =
            if let Some(closing) = &code_block.closing_fence_line {
                let closing_qt = qt_range(closing.clone());
                let active = selection
                    .as_ref()
                    .is_some_and(|sel| code_block.is_closing_fence_active(sel));
                (true, closing_qt.start, closing_qt.end, active)
            } else {
                (false, -1, -1, false)
            };

        ranges.code_blocks.push(ffi::CodeBlockFormat {
            has_card: true,
            start: block_qt.start,
            end: block_qt.end,
            opening_start: opening_qt.start,
            opening_end: opening_qt.end,
            opening_active,
            closing_start,
            closing_end,
            closing_active,
        });

        ranges.add_code_highlighting(code_block, source, position(code_block.content.start));

        rendered_code_blocks.push(RenderedCodeBlock {
            key: format!("c{idx}"),
            start: block_qt.start,
            end: block_qt.end,
            opening_start: opening_qt.start,
            opening_end: opening_qt.end,
            opening_active,
            has_closing_fence,
            closing_start,
            closing_end,
            closing_active,
            language: code_block.language.clone(),
            canonical_language: code_block.canonical_language(),
            display_language: code_block.display_language(),
        });
    }

    let search_match_ranges = search.map(SearchState::all_visible_byte_ranges);
    let search_active_ranges = search.map(SearchState::active_visible_byte_ranges);
    let table_search = search.and_then(|s| {
        if s.matches.is_empty() {
            return None;
        }
        Some(TableSearchHighlight {
            match_ranges: search_match_ranges.as_deref().unwrap_or(&[]),
            active_ranges: search_active_ranges.as_deref().unwrap_or(&[]),
            match_bg: &s.match_bg_css,
            active_bg: &s.active_bg_css,
            active_fg: &s.active_fg_css,
        })
    });

    for (idx, table) in spans.tables.iter().enumerate() {
        if is_range_hidden_by_collapse(&table.source, &collapsed_byte_ranges) {
            continue;
        }
        let key = format!("t{idx}");
        let rendered_height = table_heights.get(&key).copied().unwrap_or(0);
        let range = qt_range(table.source.clone());
        let header_range = qt_range(table.header.source.clone());
        let delim_range = qt_range(table.delimiter.clone());

        // Keep tables rendered as interactive visual grids rather than switching to raw syntax.
        ranges.tables.push(ffi::TableBlockFormat {
            start: range.start,
            end: range.end,
            header_start: header_range.start,
            header_end: header_range.end,
            delimiter_start: delim_range.start,
            delimiter_end: delim_range.end,
            active: false,
            rendered_height,
        });

        rendered_tables.push(build_rendered_table(
            source,
            table,
            &spans,
            key,
            range,
            link_color_hex,
            &position,
            links,
            table_search.as_ref(),
        ));
    }

    let mut media_spans = spans.media.clone();
    if let Some(reading) = reading {
        media_spans.extend(reading.inline_media.iter().filter(|media|
            !spans.tables.iter().any(|table| table.source.contains(&media.source.start))
        ).cloned());
        media_spans.sort_by_key(|media| media.source.start);
    }
    let occurrence_ids = tracker.assign_ids(source, &media_spans);
    let mut inline_reservations: HashMap<i32, usize> = HashMap::new();
    for (media, occurrence_id) in media_spans.iter().zip(occurrence_ids) {
        if is_range_hidden_by_collapse(&media.paragraph, &collapsed_byte_ranges) {
            continue;
        }
        let is_wiki = media.syntax == MediaSyntax::Wiki;
        let inline = reading.is_some()
            && source[media.paragraph.clone()].trim() != &source[media.source.clone()];
        let active = inline || selection
            .as_ref()
            .is_some_and(|selection| media.is_active(selection));
        let resolved_path =
            resolve_local_media_path(&media.reference, is_wiki, note_dir, workspace_dir);

        if reading.is_none() && (active || resolved_path.is_none()) {
            if let Some(target) = media.editable_target().map(&qt_range) {
                let is_missing = resolved_path.is_none()
                    && is_missing_local_media(&media.reference, is_wiki, note_dir, workspace_dir);
                if is_missing {
                    ranges.broken_links.extend([target.start, target.end]);
                } else {
                    ranges.links.extend([target.start, target.end]);
                }
            }
            ranges.add_markers(true, media.delimiters().into_iter().map(&qt_range));
        }

        let resolved = resolved_path
            .as_deref()
            .and_then(|path| Some((local_media_info(path)?, file_freshness_key(path)?)));
        let ((file_url, file_name, is_video), freshness_key) = match resolved {
            Some(info) => info,
            None if reading.is_some() => (
                remote_media_info(&media.reference).unwrap_or_default(),
                String::new(),
            ),
            None => continue,
        };

        let src_range = qt_range(media.source.clone());
        let para_range = qt_range(media.paragraph.clone());
        let preview_height = media_heights.get(&occurrence_id).copied()
            .unwrap_or(if reading.is_some() { 30 } else { 0 });
        if inline {
            ranges.add_markers(false, [src_range.clone()]);
        }

        let (reserved_height, top_margin, bottom_margin) = if preview_height > 0 {
            if active {
                let bottom = MEDIA_REVEALED_GAP + preview_height + MEDIA_BOTTOM_PADDING;
                (bottom, if inline { 0 } else { MEDIA_TOP_PADDING }, bottom)
            } else {
                (preview_height, MEDIA_TOP_PADDING, MEDIA_BOTTOM_PADDING)
            }
        } else {
            (0, 0, 0)
        };

        let mut stack_offset = 0;
        if reserved_height > 0 {
            if let Some(index) = inline_reservations.get(&para_range.start).copied().filter(|_| inline) {
                let block: &mut ffi::MediaBlockFormat = &mut ranges.media[index];
                stack_offset = block.bottom_margin - MEDIA_REVEALED_GAP;
                block.bottom_margin += preview_height + MEDIA_BOTTOM_PADDING;
                block.reserved_height = block.bottom_margin;
            } else {
                if inline {
                    inline_reservations.insert(para_range.start, ranges.media.len());
                }
                ranges.media.push(ffi::MediaBlockFormat {
                    start: para_range.start,
                    end: para_range.end,
                    active,
                    reserved_height,
                    top_margin,
                    bottom_margin,
                });
            }
        }

        rendered_media.push(RenderedMedia {
            occurrence_id,
            start: src_range.start,
            end: src_range.end,
            paragraph_start: para_range.start,
            paragraph_end: para_range.end,
            active,
            is_wiki,
            is_video,
            reference: media.reference.clone(),
            file_url,
            file_name,
            freshness_key,
            alt: media.alt.clone(),
            uuid: media.uuid.clone().unwrap_or_default(),
            reserved_height,
            stack_offset,
            requested_width: media.requested_width.unwrap_or(0.0),
        });
    }

    // Compute uniform gutter width per list container so multi-digit ordered items
    // (e.g. `1.`..`12.`) align their content column cleanly.
    let mut list_gutter_widths: HashMap<usize, i32> = HashMap::new();
    for item in &spans.list_items {
        let width = match item.kind {
            ListKind::Bullet { .. } | ListKind::Task { .. } => LIST_BASE_GUTTER,
            ListKind::Ordered { number, .. } => {
                let digits = number.to_string().len() as i32;
                LIST_BASE_GUTTER + (digits - 1).max(0) * LIST_EXTRA_DIGIT_WIDTH
            }
        };
        list_gutter_widths
            .entry(item.list_id)
            .and_modify(|existing| *existing = (*existing).max(width))
            .or_insert(width);
    }

    let mut item_left_margins: Vec<i32> = Vec::with_capacity(spans.list_items.len());
    for item in &spans.list_items {
        let parent_margin = item
            .parent_index
            .and_then(|p| item_left_margins.get(p).copied())
            .unwrap_or(0);
        let gutter = list_gutter_widths
            .get(&item.list_id)
            .copied()
            .unwrap_or(LIST_BASE_GUTTER);
        let left_margin = parent_margin + gutter;
        item_left_margins.push(left_margin);

        if is_range_hidden_by_collapse(&item.line, &collapsed_byte_ranges) {
            continue;
        }

        let raw_active = selection
            .as_ref()
            .is_some_and(|sel| item.is_raw_marker_active(sel));
        let prefix_qt = qt_range(item.prefix());
        let line_qt = qt_range(item.line.clone());

        if raw_active {
            ranges.add_markers(true, [prefix_qt]);
        } else {
            ranges.add_markers(false, [prefix_qt]);
            let content_start_qt = position(item.content.start);
            let separator_pos = if content_start_qt > line_qt.start {
                content_start_qt - 1
            } else {
                -1
            };
            ranges.list_blocks.push(ffi::ListBlockFormat {
                start: line_qt.start,
                end: line_qt.end,
                left_margin,
                separator_pos,
            });
            rendered_list_markers.push(RenderedListMarker {
                line_start: line_qt.start,
                content_start: content_start_qt,
                depth: i32::from(item.depth),
                is_ordered: item.is_ordered(),
                is_task: item.is_task(),
                is_checked: item.is_checked(),
                label: item.formatted_marker(),
                gutter_width: gutter,
            });
        }

        if item.is_checked() && !item.content.is_empty() {
            let content_qt = qt_range(item.content.clone());
            ranges
                .checked_tasks
                .extend([content_qt.start, content_qt.end]);
        }

        for cont in &item.continuation_lines {
            let cont_raw_active = selection
                .as_ref()
                .is_some_and(|sel| cont.is_raw_indent_active(sel));
            let cont_line_qt = qt_range(cont.line.clone());
            if cont_raw_active {
                ranges.add_markers(true, [qt_range(cont.indent.clone())]);
            } else if !raw_active {
                let indent_qt = qt_range(cont.indent.clone());
                let separator_pos = if indent_qt.end > indent_qt.start {
                    indent_qt.end - 1
                } else {
                    -1
                };
                ranges.add_markers(false, [indent_qt]);
                ranges.list_blocks.push(ffi::ListBlockFormat {
                    start: cont_line_qt.start,
                    end: cont_line_qt.end,
                    left_margin,
                    separator_pos,
                });
            }
            if item.is_checked() && cont.indent.end < cont.line.end {
                let cont_content_qt = qt_range(cont.indent.end..cont.line.end);
                ranges
                    .checked_tasks
                    .extend([cont_content_qt.start, cont_content_qt.end]);
            }
        }
    }

    for (heading, section) in spans.headings.iter().zip(sections.iter()) {
        if is_range_hidden_by_collapse(&heading.source, &collapsed_byte_ranges) {
            continue;
        }
        let visible = selection
            .as_ref()
            .is_some_and(|selection| heading.is_active(selection));
        let range = qt_range(heading.source.clone());
        ranges.add_heading(heading, visible, &qt_range);

        if section.is_collapsible() {
            rendered_headings.push(RenderedHeading {
                key: section.id.key(),
                heading_index: section.heading_index as i32,
                level: i32::from(section.level),
                start: range.start,
                end: range.end,
                content_start: position(section.content.start),
                trailing_end: position(section.trailing_end(source, visible)),
                body_start: position(section.body.start),
                body_end: position(section.body.end),
                collapsed: collapse_tracker.collapsed_ids.contains(&section.id),
                title: section.id.text.clone(),
            });
        }
    }

    for span in &spans.inlines {
        let visible = selection
            .as_ref()
            .is_some_and(|selection| span.is_active(selection));
        ranges.add_emphasis(span, visible, &qt_range);
    }

    for link in &spans.links {
        let visible = selection
            .as_ref()
            .is_some_and(|selection| link.is_active(selection));
        let styled_range = if visible {
            ranges.add_markers(true, link.delimiters().map(qt_range));
            link.editable_url()
        } else {
            ranges.add_markers(false, link.markers().into_iter().map(qt_range));
            Some(link.label.clone())
        };
        if let Some(styled_range) = styled_range.map(qt_range) {
            ranges.links.extend([styled_range.start, styled_range.end]);
        }
    }
    if let Some(reading) = reading {
        apply_reading_formatting(source, reading, &mut ranges);
    }
    ranges.math = spans.math.into_iter()
        .filter(|math| {
            let start = position(math.source.start);
            !spans.tables.iter().any(|table| table.source.contains(&math.source.start))
                && !media_spans.iter().any(|media| media.source.contains(&math.source.start))
                && !ranges.collapsed_ranges.chunks_exact(2)
                    .any(|range| (range[0]..range[1]).contains(&start))
        })
        .map(|math| {
            let active = selection.as_ref().is_some_and(|selection| math.is_active(selection));
            (math, active)
        })
        .collect();
    (
        ranges,
        rendered_tables,
        rendered_media,
        rendered_list_markers,
        rendered_headings,
        rendered_code_blocks,
    )
}

#[allow(clippy::too_many_arguments)]
fn build_rendered_table(
    source: &str,
    table: &notes_core::TableSpan,
    spans: &DocumentSpans,
    key: String,
    qt_range: Range<i32>,
    link_color_hex: &str,
    position: &impl Fn(usize) -> i32,
    links: &[(Range<usize>, String)],
    search: Option<&TableSearchHighlight<'_>>,
) -> RenderedTable {
    let cols = table.column_count();
    let row_count = 1 + table.rows.len();
    let mut cells = Vec::with_capacity(row_count * cols);
    for (row_idx, row) in table.all_rows().enumerate() {
        for col_idx in 0..cols {
            let (html, raw_text, plain_text) = match row.cells.get(col_idx) {
                Some(cell) => (
                    render_cell_html_with_search(source, cell, spans, link_color_hex, links, search),
                    unescape_cell_text(&source[cell.content.clone()]),
                    render_cell_plain_text(source, cell, spans),
                ),
                None => (String::new(), String::new(), String::new()),
            };
            let edit_position = position(row.cell_edit_offset(col_idx));
            cells.push(RenderedCell {
                row: row_idx as i32,
                col: col_idx as i32,
                is_header: row.is_header,
                html,
                raw_text,
                plain_text,
                edit_position,
            });
        }
    }
    RenderedTable {
        key,
        start: qt_range.start,
        end: qt_range.end,
        columns: cols as i32,
        row_count: row_count as i32,
        cells,
    }
}

fn heading_tap_position(source: &str, position: i32, previous: Range<i32>) -> i32 {
    let Some(byte) = byte_offset(source, position) else {
        return position;
    };
    let previous_selection = byte_offset(source, previous.start)
        .zip(byte_offset(source, previous.end))
        .map(|(start, end)| start..end);
    let spans = document_spans(source);
    for heading in spans.headings {
        let [opening, closing @ ..] = heading.markers.as_slice() else {
            continue;
        };
        let content_end = closing
            .first()
            .map_or(heading.source.end, |marker| marker.start);
        if opening.contains(&byte)
            && opening.end < content_end
            && !previous_selection
                .as_ref()
                .is_some_and(|selection| heading.is_active(selection))
        {
            return source[..opening.end].encode_utf16().count() as i32;
        }
    }
    for item in spans.list_items {
        if item.prefix().contains(&byte)
            && !previous_selection
                .as_ref()
                .is_some_and(|selection| item.is_raw_marker_active(selection))
        {
            return source[..item.content.start].encode_utf16().count() as i32;
        }
        for cont in item.continuation_lines {
            if cont.indent.contains(&byte)
                && !previous_selection
                    .as_ref()
                    .is_some_and(|selection| cont.is_raw_indent_active(selection))
            {
                return source[..cont.indent.end].encode_utf16().count() as i32;
            }
        }
    }
    position
}

#[derive(Debug, PartialEq, Eq)]
struct Utf16TextEdit {
    start: i32,
    end: i32,
    replacement: String,
    selection_start: i32,
    selection_end: i32,
}

/// UTF-16 boundaries shared by the table cell editor and the source document.
fn table_cell_offsets(raw: &str) -> Vec<(i32, i32)> {
    let mut previous_raw_end = 0;
    let mut raw_pos = 0;
    let mut cell_pos = 0;
    std::iter::once((0, 0))
        .chain(unescaped_cell_chars(raw).map(|(raw_end, ch)| {
            raw_pos += raw[previous_raw_end..raw_end].encode_utf16().count() as i32;
            previous_raw_end = raw_end;
            cell_pos += ch.len_utf16() as i32;
            (raw_pos, cell_pos)
        }))
        .collect()
}

fn selection_variant(start: i32, end: i32) -> QVariant {
    let mut selection = VariantMap::default();
    selection.insert(QString::from("start"), QVariant::from(&start));
    selection.insert(QString::from("end"), QVariant::from(&end));
    QVariant::from(&selection)
}

fn apply_text_edit(
    document: &QVariant,
    start: i32,
    end: i32,
    compute: impl FnOnce(&str, Range<usize>) -> Option<TextEdit>,
) -> QVariant {
    let source = String::from(&ffi::note_text(document));
    let Some(edit) = text_edit_utf16(&source, start, end, compute) else {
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

fn utf16_edit_from_core(source: &str, edit: TextEdit) -> Utf16TextEdit {
    let utf16_offset = |text: &str, byte: usize| text[..byte].encode_utf16().count() as i32;
    let updated = edit.apply(source);
    Utf16TextEdit {
        start: utf16_offset(source, edit.range.start),
        end: utf16_offset(source, edit.range.end),
        replacement: edit.replacement,
        selection_start: utf16_offset(&updated, edit.selection.start),
        selection_end: utf16_offset(&updated, edit.selection.end),
    }
}

fn text_edit_utf16(
    source: &str,
    start: i32,
    end: i32,
    compute: impl FnOnce(&str, Range<usize>) -> Option<TextEdit>,
) -> Option<Utf16TextEdit> {
    let (start, end) = if start <= end {
        (start, end)
    } else {
        (end, start)
    };
    let byte_start = byte_offset(source, start)?;
    let byte_end = byte_offset(source, end)?;
    let edit = compute(source, byte_start..byte_end)?;
    Some(utf16_edit_from_core(source, edit))
}

fn cut_paragraph_utf16(source: &str, position: i32) -> Option<(Utf16TextEdit, String)> {
    let byte_pos = byte_offset(source, position)?;
    let cut = cut_paragraph(source, byte_pos)?;
    Some((utf16_edit_from_core(source, cut.edit), cut.clipboard))
}

#[allow(clippy::too_many_arguments)]
fn context_menu_selection_utf16(
    source: &str,
    selection_start: i32,
    selection_end: i32,
    formatted_start: i32,
    formatted_end: i32,
    source_mode: bool,
    on_text: bool,
    hit_position: i32,
) -> Option<(i32, i32)> {
    let current_start = byte_offset(source, selection_start)?;
    let current_end = byte_offset(source, selection_end)?;
    let hit_byte = byte_offset(source, hit_position)?;
    let target = if on_text {
        ContextMenuTarget::Character(hit_byte)
    } else {
        ContextMenuTarget::EmptySpace(hit_byte)
    };
    let resolved = if source_mode {
        source_context_menu_selection(source, current_start..current_end, target)?
    } else {
        let formatted = byte_offset(source, formatted_start)
            .zip(byte_offset(source, formatted_end))
            .map(|(s, e)| s..e);
        context_menu_selection(source, current_start..current_end, formatted, target)?
    };
    let utf16_start = source[..resolved.start].encode_utf16().count() as i32;
    let utf16_end = source[..resolved.end].encode_utf16().count() as i32;
    Some((utf16_start, utf16_end))
}

#[cfg(test)]
fn toggle_format_utf16(
    source: &str,
    start: i32,
    end: i32,
    format: InlineFormat,
) -> Option<Utf16TextEdit> {
    text_edit_utf16(source, start, end, |s, selection| {
        toggle_inline_format(s, selection, format)
    })
}

#[cfg(test)]
fn insert_line_utf16(
    source: &str,
    start: i32,
    end: i32,
    position: LineInsertPosition,
) -> Option<Utf16TextEdit> {
    text_edit_utf16(source, start, end, |s, selection| {
        insert_new_line(s, selection, position)
    })
}

#[cfg(test)]
fn move_paragraph_utf16(
    source: &str,
    start: i32,
    end: i32,
    direction: ParagraphMoveDirection,
) -> Option<Utf16TextEdit> {
    text_edit_utf16(source, start, end, |s, selection| {
        move_paragraph(s, selection, direction)
    })
}

#[cfg(test)]
fn duplicate_paragraph_utf16(
    source: &str,
    start: i32,
    end: i32,
    direction: ParagraphDuplicateDirection,
) -> Option<Utf16TextEdit> {
    text_edit_utf16(source, start, end, |s, selection| {
        duplicate_paragraph(s, selection, direction)
    })
}

fn byte_offset(text: &str, utf16_offset: i32) -> Option<usize> {
    let mut remaining = usize::try_from(utf16_offset).ok()?;
    for (byte, character) in text.char_indices() {
        if remaining == 0 {
            return Some(byte);
        }
        remaining = remaining.checked_sub(character.len_utf16())?;
    }
    (remaining == 0).then_some(text.len())
}

#[cfg(test)]
mod tests {
    use std::collections::{HashMap, HashSet};

    use super::{
        byte_offset, collect_document_outline_utf16, collect_utf16_ranges,
        context_menu_selection_utf16, cut_paragraph_utf16, duplicate_paragraph_utf16,
        expand_collapsed_for_active_match, heading_tap_position, insert_line_utf16,
        markdown_formatting, markdown_formatting_with_collapse, markdown_formatting_with_overlays,
        markdown_formatting_with_tables, move_paragraph_utf16, parse_keyed_heights,
        select_match_index, source_markdown_formatting, table_cell_offsets, text_edit_utf16,
        toggle_format_utf16, visible_table_index_for_raw, HeadingCollapseTracker, MathRenderCache,
        OccurrenceTracker, SearchState, Utf16TextEdit,
    };
    use notes_core::{
        collapsed_body_ranges, document_spans, find_matches, format_table, heading_sections,
        insert_table, InlineFormat, LineInsertPosition, ParagraphDuplicateDirection,
        ParagraphMoveDirection, SearchOptions,
    };

    #[test]
    fn reading_mode_keeps_markup_hidden_during_selection_and_reserves_rendered_blocks() {
        let source = concat!(
            "# Reading 😀\n\n",
            "**Bold** and `code` with [a link][target].\n\n",
            "[target]: https://example.com\n\n",
            "$$\n\\frac{1}{2}\n$$\n\n",
            "before ![image](missing.png) after\n",
        );
        let spans = notes_core::reading_spans(source);
        let mut tracker = OccurrenceTracker::default();
        let mut collapse = HeadingCollapseTracker::default();
        let (mut formatting, _, media, _, _, _) = markdown_formatting_with_collapse(
            source,
            0,
            source.encode_utf16().count() as i32,
            &HashMap::new(),
            &HashMap::new(),
            "#000000",
            None,
            None,
            &mut tracker,
            &mut collapse,
            Some(&spans),
            &spans.links,
            None,
        );
        let hidden: Vec<&str> = formatting.hidden.chunks_exact(2)
            .map(|r| &source[byte_offset(source, r[0]).unwrap()..byte_offset(source, r[1]).unwrap()])
            .collect();
        assert!(formatting.revealed.is_empty());
        assert!(hidden.contains(&"# "));
        assert!(hidden.contains(&"**"));
        assert!(hidden.contains(&"`"));
        assert!(hidden.contains(&"][target]"));
        assert!(hidden.contains(&"![image](missing.png)"));
        assert_eq!(formatting.collapsed_ranges.len(), 2);
        let pictures = MathRenderCache::default().format(
            source, &mut formatting, 16.0, &cxx_qt_lib::QColor::from_rgb(0, 0, 0), 400.0, 1.0,
        );
        assert_eq!(pictures.len(), 1);
        assert_eq!(formatting.media.len(), 2);
        assert_eq!(media.len(), 1);
        assert_eq!(media[0].alt, "image");
        assert!(media[0].active);
    }

    #[test]
    fn live_math_keeps_previews_below_editable_source_and_skips_invalid_formulas() {
        let source = "😀 $x^2$ and $\\invalidcommand$\n\n$$\n\\frac{1}{2}\n$$\nnext";
        let mut cache = MathRenderCache::default();
        let ink = cxx_qt_lib::QColor::from_rgb(0, 0, 0);
        let mut inactive = markdown_formatting(source, -1, -1);
        assert_eq!(cache.format(source, &mut inactive, 16.0, &ink, 400.0, 1.0).len(), 2);
        assert_eq!(inactive.inline_math.len(), 1);
        assert_eq!(inactive.inline_math[0].start, 3);
        assert_eq!(inactive.inline_math[0].end, 8);
        assert_eq!(inactive.media.len(), 1);
        let collapsed = &inactive.collapsed_ranges;
        assert_eq!(
            &source[byte_offset(source, collapsed[0]).unwrap()..byte_offset(source, collapsed[1]).unwrap()],
            "\\frac{1}{2}\n$$",
        );

        let mut inline_active = markdown_formatting(source, 4, 4);
        assert_eq!(cache.format(source, &mut inline_active, 16.0, &ink, 400.0, 1.0).len(), 2);
        assert!(inline_active.inline_math.is_empty());
        assert!(inline_active.math_source.chunks_exact(2).any(|range| range == [3, 8]));
        assert!(inline_active.math_tokens.iter().any(|token| {
            (token.start, token.end, token.kind) == (6, 7, notes_core::SyntaxTokenKind::Number as u8)
        }));
        assert!(source_markdown_formatting(source, None, None).math_source.chunks_exact(2)
            .any(|range| range == [3, 8]));
        assert!(inline_active.media[0].active);
        assert_eq!(byte_offset(source, inline_active.media[0].end), source.find('\n'));
        assert!(inline_active.media[0].bottom_margin > super::MEDIA_REVEALED_GAP);

        let start = source[..source.find("\\frac").unwrap()].encode_utf16().count() as i32;
        let mut block_selected = markdown_formatting(source, start, start + 2);
        assert_eq!(cache.format(source, &mut block_selected, 16.0, &ink, 400.0, 1.0).len(), 2);
        assert_eq!(block_selected.media.len(), 1);
        assert!(block_selected.media[0].active);
        assert_eq!(&source[byte_offset(source, block_selected.media[0].end).unwrap()..], "\nnext");
        assert!(block_selected.collapsed_ranges.is_empty());
    }

    #[test]
    fn selected_inline_formulas_share_one_margin_for_their_previews() {
        let source = "$x$ and $y$\nnext";
        let ink = cxx_qt_lib::QColor::from_rgb(0, 0, 0);
        let mut cache = MathRenderCache::default();
        let mut one = markdown_formatting(source, 1, 1);
        cache.format(source, &mut one, 16.0, &ink, 400.0, 1.0);

        let mut both = markdown_formatting(source, 0, 11);
        assert_eq!(cache.format(source, &mut both, 16.0, &ink, 400.0, 1.0).len(), 2);
        assert!(both.inline_math.is_empty());
        assert_eq!(both.media.len(), 1);
        assert!(both.media[0].bottom_margin > one.media[0].bottom_margin);
    }

    #[test]
    fn source_mode_styles_markdown_without_hiding_syntax_or_reserving_overlay_space() {
        let source = concat!(
            "# Title\n\n",
            "😀 **bold** _italic_ ==mark== ~~strike~~ ``inline ` code`` [label](https://example.com)\n\n",
            "- [x] done\n\n",
            "![alt](image.png)\n\n![[video.mov]]\n\n",
            "| Table | Cell |\n| --- | --- |\n| one | two |\n\n",
            "```rust\nlet value = 2;\n```\n",
        );
        let formatting = source_markdown_formatting(source, None, None);
        let text_ranges = |ranges: &[i32]| -> Vec<&str> {
            ranges.chunks_exact(2).map(|range| {
                let start = byte_offset(source, range[0]).unwrap();
                let end = byte_offset(source, range[1]).unwrap();
                &source[start..end]
            }).collect()
        };

        assert_eq!(formatting.headings[0].level, 1);
        assert_eq!(text_ranges(&formatting.bold), ["bold"]);
        assert_eq!(text_ranges(&formatting.italic), ["italic"]);
        assert_eq!(text_ranges(&formatting.highlight), ["mark"]);
        assert_eq!(text_ranges(&formatting.strikethrough), ["strike"]);
        assert_eq!(text_ranges(&formatting.inline_code), ["``inline ` code``"]);
        assert_eq!(text_ranges(&formatting.checked_tasks), ["done"]);
        assert_eq!(text_ranges(&formatting.links), ["label", "https://example.com"]);
        assert_eq!(text_ranges(&formatting.broken_links), ["image.png", "video.mov"]);

        let markers = text_ranges(&formatting.revealed);
        for marker in ["# ", "**", "_", "==", "~~", "``", "](", "- [x] ", "|", "![["] {
            assert!(markers.contains(&marker), "missing marker {marker:?}");
        }
        let block = &formatting.code_blocks[0];
        assert!(block.opening_active && block.closing_active && !block.has_card);
        assert!(!formatting.syntax_tokens.is_empty());
        assert!(formatting.hidden.is_empty());
        assert!(formatting.collapsed_ranges.is_empty());
        assert!(formatting.list_blocks.is_empty());
        assert!(formatting.tables.is_empty());
        assert!(formatting.media.is_empty());
    }

    #[test]
    fn resolves_only_link_labels_and_destinations() {
        let source = "📝 [site](https://example.com) www.youtube.com. https://youtube.com `https://example.org`";
        let parsed = super::collect_link_targets(source);
        let targets: Vec<_> = parsed.links.iter().map(|(range, url)| {
            let start = byte_offset(source, range.start).unwrap();
            let end = byte_offset(source, range.end).unwrap();
            (&source[start..end], url.as_str())
        }).collect();
        assert_eq!(targets, [
            ("site", "https://example.com"),
            ("https://example.com", "https://example.com"),
            ("www.youtube.com", "https://www.youtube.com"),
            ("https://youtube.com", "https://youtube.com"),
        ]);
    }

    #[test]
    fn keeps_autolinks_styled_when_revealing_angle_brackets() {
        let source = "<https://example.com> www.example.com";
        let active = markdown_formatting(source, 4, 4);
        assert_eq!(active.links, [1, 20, 22, 37]);
        assert_eq!(active.revealed, [0, 1, 20, 21]);
        assert!(active.hidden.is_empty());

        let bare_active = markdown_formatting(source, 25, 25);
        assert_eq!(bare_active.links, active.links);
        assert_eq!(bare_active.hidden, active.revealed);
        assert!(bare_active.revealed.is_empty());
    }

    #[test]
    fn reveals_link_syntax_independently_of_inline_markers() {
        let source = "📝 [*one*](a(b)) [two](b)";
        let inactive = markdown_formatting(source, 0, 0);
        assert_eq!(inactive.links, [4, 9, 18, 21]);
        assert_eq!(inactive.hidden, [4, 5, 8, 9, 3, 4, 9, 16, 17, 18, 21, 25]);

        let destination_active = markdown_formatting(source, 13, 13);
        assert_eq!(destination_active.links, [11, 15, 18, 21]);
        assert_eq!(destination_active.revealed, [3, 4, 9, 11, 15, 16]);
        assert_eq!(destination_active.hidden, [4, 5, 8, 9, 17, 18, 21, 25]);

        let label_selected = markdown_formatting(source, 6, 7);
        assert_eq!(label_selected.revealed, [4, 5, 8, 9, 3, 4, 9, 11, 15, 16]);
        assert_eq!(label_selected.links, [11, 15, 18, 21]);
        assert_eq!(label_selected.italic, inactive.italic);
    }

    #[test]
    fn reveals_heading_and_inline_markers_independently() {
        let source = "📝\n## A *title* ##\nBody";
        let inactive = markdown_formatting(source, 0, 0);
        assert_eq!(
            inactive.headings,
            [super::ffi::HeadingFormat {
                start: 3,
                end: 18,
                level: 2,
                top_margin: 14,
                bottom_margin: 6,
            }]
        );
        assert_eq!(inactive.italic, [9, 14]);
        assert_eq!(inactive.hidden, [3, 6, 15, 18, 8, 9, 14, 15]);

        let heading_active = markdown_formatting(source, 7, 7);
        assert_eq!(heading_active.revealed, [3, 6, 15, 18]);
        assert_eq!(heading_active.hidden, [8, 9, 14, 15]);

        let inline_selected = markdown_formatting(source, 10, 11);
        assert_eq!(inline_selected.revealed, inactive.hidden);
        assert!(inline_selected.hidden.is_empty());
        assert_eq!(inline_selected.headings, inactive.headings);
        assert_eq!(inline_selected.italic, inactive.italic);
    }

    #[test]
    fn table_cell_selection_offsets_preserve_escaped_markup_and_unicode() {
        let raw = r"😀\|<br />`<br>`";
        assert_eq!(
            table_cell_offsets(raw),
            vec![(0, 0), (2, 2), (4, 3), (10, 4), (11, 5), (12, 6),
                 (13, 7), (14, 8), (15, 9), (16, 10)]
        );
    }

    #[test]
    fn keeps_tables_rendered_as_interactive_grids_with_utf16_offsets() {
        let source = "📝 Intro\n\n| Name | Role |\n| --- | --- |\n| **Ada** | Eng |\n\nAfter";
        let table_start_utf16 = source[..source.find('|').unwrap()].encode_utf16().count() as i32;
        let heights = parse_keyed_heights("t0=104");

        let (fmt, rendered) = markdown_formatting_with_tables(source, 0, 0, &heights, "#0066cc");
        assert_eq!(fmt.tables.len(), 1);
        assert!(!fmt.tables[0].active);
        assert_eq!(fmt.tables[0].start, table_start_utf16);
        assert_eq!(fmt.tables[0].rendered_height, 104);

        assert_eq!(rendered.len(), 1);
        assert_eq!(rendered[0].key, "t0");
        assert_eq!(rendered[0].columns, 2);
        assert_eq!(rendered[0].row_count, 2);
        assert_eq!(rendered[0].cells.len(), 4);
        assert_eq!(rendered[0].cells[0].html, "Name");
        assert_eq!(rendered[0].cells[0].raw_text, "Name");
        assert_eq!(rendered[0].cells[0].plain_text, "Name");
        assert!(rendered[0].cells[0].is_header);
        assert_eq!(rendered[0].cells[2].html, "<b>Ada</b>");
        assert_eq!(rendered[0].cells[2].raw_text, "**Ada**");
        assert_eq!(rendered[0].cells[2].plain_text, "Ada");
        assert!(!rendered[0].cells[2].is_header);

        // Even when selection is inside the table, it stays rendered (no switch to raw syntax mode).
        let ada_pos = rendered[0].cells[2].edit_position;
        let (inside_fmt, inside_rendered) =
            markdown_formatting_with_tables(source, ada_pos, ada_pos, &HashMap::new(), "#0066cc");
        assert!(!inside_fmt.tables[0].active);
        assert_eq!(inside_rendered.len(), 1);
    }

    #[test]
    fn converts_table_edits_to_utf16_positions() {
        let source = "📝\n| a | b |\n| - | - |\n| 1 | 2 |";
        let edit = text_edit_utf16(source, 5, 5, format_table).unwrap();
        assert_eq!(edit.start, 3);
        assert!(edit.replacement.contains("| --- | --- |"));

        let inserted = text_edit_utf16("📝", 2, 2, |s, sel| insert_table(s, sel, 2, 1)).unwrap();
        assert_eq!(inserted.start, 2);
        assert_eq!(inserted.end, 2);
        assert_eq!(inserted.selection_start, 6);
        assert_eq!(inserted.selection_end, 14);
    }

    #[test]
    fn taps_in_heading_prefix_land_at_the_start_of_the_title() {
        let source = "# First\n📝\n##\tSecond ##\n# ###\n##\n#tag";
        for (tap, expected) in [
            (0, 2),
            (1, 2),
            (2, 2),
            (5, 5),
            (11, 14),
            (13, 14),
            (20, 20),
            (24, 24),
            (30, 30),
            (33, 33),
        ] {
            assert_eq!(
                heading_tap_position(source, tap, 8..8),
                expected,
                "tap at {tap}"
            );
        }
    }

    #[test]
    fn taps_in_visible_heading_prefix_allow_editing_the_hashes() {
        let source = "# First\n📝\n## Second";
        assert_eq!(heading_tap_position(source, 0, 4..4), 0);
        assert_eq!(heading_tap_position(source, 11, 15..15), 11);
        assert_eq!(heading_tap_position(source, 12, 15..17), 12);
        assert_eq!(heading_tap_position(source, 12, 4..4), 14);
        assert_eq!(heading_tap_position(source, 0, 15..15), 2);
    }

    #[test]
    fn converts_utf16_positions_without_splitting_surrogates() {
        let text = "📝e\u{301}";
        assert_eq!(byte_offset(text, 0), Some(0));
        assert_eq!(byte_offset(text, 1), None);
        assert_eq!(byte_offset(text, 2), Some(4));
        assert_eq!(byte_offset(text, 3), Some(5));
        assert_eq!(byte_offset(text, 4), Some(7));
        assert_eq!(byte_offset(text, 5), None);
        assert_eq!(byte_offset(text, -1), None);
    }

    #[test]
    fn reveals_only_selected_bold_markers_and_keeps_the_content_bold() {
        let source = "📝 **one** and __two__";
        let inactive = markdown_formatting(source, 0, 0);
        assert_eq!(inactive.bold, [5, 8, 17, 20]);
        assert!(inactive.italic.is_empty());
        assert_eq!(inactive.hidden, [3, 5, 8, 10, 15, 17, 20, 22]);
        let active = markdown_formatting(source, 6, 6);
        assert_eq!(active.bold, inactive.bold);
        assert_eq!(active.revealed, [3, 5, 8, 10]);
        assert_eq!(active.hidden, [15, 17, 20, 22]);
        assert!(markdown_formatting(source, 6, 18).hidden.is_empty());
    }

    #[test]
    fn reveals_nested_emphasis_independently() {
        let source = "📝 ***one* two** and _three_";
        let inactive = markdown_formatting(source, 0, 0);
        assert_eq!(inactive.bold, [5, 14]);
        assert_eq!(inactive.italic, [6, 9, 22, 27]);
        assert!(inactive.revealed.is_empty());
        assert_eq!(inactive.hidden, [3, 5, 14, 16, 5, 6, 9, 10, 21, 22, 27, 28]);
        assert_eq!(
            markdown_formatting(source, 11, 11).hidden,
            [5, 6, 9, 10, 21, 22, 27, 28]
        );
        let nested_active = markdown_formatting(source, 7, 7);
        assert_eq!(nested_active.hidden, [21, 22, 27, 28]);
        assert_eq!(nested_active.revealed, [3, 5, 14, 16, 5, 6, 9, 10]);
        assert!(markdown_formatting(source, 7, 23).hidden.is_empty());
    }

    #[test]
    fn reveals_highlight_and_strikethrough_markers_without_removing_styles() {
        let source = "📝 ==one ~~two~~== and ~~three~~";
        let inactive = markdown_formatting(source, 0, 0);
        assert_eq!(inactive.highlight, [5, 16]);
        assert_eq!(inactive.strikethrough, [11, 14, 25, 30]);
        assert_eq!(
            inactive.hidden,
            [3, 5, 16, 18, 9, 11, 14, 16, 23, 25, 30, 32]
        );

        let outer_active = markdown_formatting(source, 6, 6);
        assert_eq!(outer_active.hidden, [9, 11, 14, 16, 23, 25, 30, 32]);
        assert_eq!(outer_active.revealed, [3, 5, 16, 18]);

        let nested_active = markdown_formatting(source, 12, 12);
        assert_eq!(nested_active.highlight, inactive.highlight);
        assert_eq!(nested_active.strikethrough, inactive.strikethrough);
        assert_eq!(nested_active.hidden, [23, 25, 30, 32]);
        assert_eq!(nested_active.revealed, [3, 5, 16, 18, 9, 11, 14, 16]);
        assert!(markdown_formatting(source, 12, 26).hidden.is_empty());
    }

    #[test]
    fn converts_bold_and_italic_edits_to_utf16_positions() {
        let source = "📝 cafe\u{301} world";
        let bold = toggle_format_utf16(source, 3, 8, InlineFormat::Bold).unwrap();
        assert_eq!(
            bold,
            Utf16TextEdit {
                start: 3,
                end: 8,
                replacement: "**cafe\u{301}**".into(),
                selection_start: 5,
                selection_end: 10,
            }
        );

        let italic_source = "📝 *cafe\u{301}* world";
        let unwrap = toggle_format_utf16(italic_source, 9, 4, InlineFormat::Italic).unwrap();
        assert_eq!(
            unwrap,
            Utf16TextEdit {
                start: 3,
                end: 10,
                replacement: "cafe\u{301}".into(),
                selection_start: 3,
                selection_end: 8,
            }
        );

        assert_eq!(toggle_format_utf16(source, 1, 1, InlineFormat::Bold), None);
    }

    #[test]
    fn converts_insert_line_edits_to_utf16_positions() {
        let source = "📝 cafe\u{301}\nsecond\n📝 end";

        assert_eq!(
            insert_line_utf16(source, 4, 4, LineInsertPosition::Below),
            Some(Utf16TextEdit {
                start: 8,
                end: 8,
                replacement: "\n".into(),
                selection_start: 9,
                selection_end: 9,
            })
        );
        assert_eq!(
            insert_line_utf16(source, 4, 4, LineInsertPosition::Above),
            Some(Utf16TextEdit {
                start: 0,
                end: 0,
                replacement: "\n".into(),
                selection_start: 0,
                selection_end: 0,
            })
        );

        assert_eq!(
            insert_line_utf16(source, 19, 10, LineInsertPosition::Below),
            Some(Utf16TextEdit {
                start: 22,
                end: 22,
                replacement: "\n".into(),
                selection_start: 23,
                selection_end: 23,
            })
        );
        assert_eq!(
            insert_line_utf16(source, 19, 10, LineInsertPosition::Above),
            Some(Utf16TextEdit {
                start: 9,
                end: 9,
                replacement: "\n".into(),
                selection_start: 9,
                selection_end: 9,
            })
        );

        assert_eq!(
            insert_line_utf16(source, 1, 1, LineInsertPosition::Below),
            None
        );
        assert_eq!(
            insert_line_utf16(source, 17, 17, LineInsertPosition::Above),
            None
        );
    }

    #[test]
    fn converts_cut_paragraph_edits_to_utf16_positions() {
        let source = "📝 cafe\u{301}\nsecond\n📝 end";

        assert_eq!(
            cut_paragraph_utf16(source, 4),
            Some((
                Utf16TextEdit {
                    start: 0,
                    end: 9,
                    replacement: String::new(),
                    selection_start: 0,
                    selection_end: 0,
                },
                "📝 cafe\u{301}\n".into(),
            ))
        );

        assert_eq!(
            cut_paragraph_utf16(source, 12),
            Some((
                Utf16TextEdit {
                    start: 9,
                    end: 16,
                    replacement: String::new(),
                    selection_start: 9,
                    selection_end: 9,
                },
                "second\n".into(),
            ))
        );

        assert_eq!(
            cut_paragraph_utf16(source, 19),
            Some((
                Utf16TextEdit {
                    start: 15,
                    end: 22,
                    replacement: String::new(),
                    selection_start: 15,
                    selection_end: 15,
                },
                "📝 end\n".into(),
            ))
        );

        assert_eq!(cut_paragraph_utf16(source, 1), None);
        assert_eq!(cut_paragraph_utf16(source, 17), None);
        assert_eq!(cut_paragraph_utf16("", 0), None);
    }

    #[test]
    fn converts_move_paragraph_edits_to_utf16_positions() {
        // Line 1: "first" (0..5), '\n' at 5.
        // Line 2: "📝 cafe\u{301}" (6..14), '\n' at 14.
        // Line 3: "last" (15..19).
        let source = "first\n📝 cafe\u{301}\nlast";

        // Move middle line with emoji + combining mark down, preserving selection on "café".
        let down = move_paragraph_utf16(source, 9, 14, ParagraphMoveDirection::Down).unwrap();
        assert_eq!(
            down,
            Utf16TextEdit {
                start: 6,
                end: 19,
                replacement: "last\n📝 cafe\u{301}".into(),
                selection_start: 14,
                selection_end: 19,
            }
        );

        // Reversed selection is normalized and moves up cleanly.
        let up = move_paragraph_utf16(source, 14, 9, ParagraphMoveDirection::Up).unwrap();
        assert_eq!(
            up,
            Utf16TextEdit {
                start: 0,
                end: 15,
                replacement: "📝 cafe\u{301}\nfirst\n".into(),
                selection_start: 3,
                selection_end: 8,
            }
        );

        // Moving last line up from end-of-document caret places caret at end of moved line.
        let last_up = move_paragraph_utf16(source, 19, 19, ParagraphMoveDirection::Up).unwrap();
        assert_eq!(
            last_up,
            Utf16TextEdit {
                start: 6,
                end: 19,
                replacement: "last\n📝 cafe\u{301}".into(),
                selection_start: 10,
                selection_end: 10,
            }
        );

        // Boundaries and surrogate midpoints return None.
        assert_eq!(
            move_paragraph_utf16(source, 0, 0, ParagraphMoveDirection::Up),
            None
        );
        assert_eq!(
            move_paragraph_utf16(source, 19, 19, ParagraphMoveDirection::Down),
            None
        );
        assert_eq!(
            move_paragraph_utf16(source, 7, 7, ParagraphMoveDirection::Up),
            None
        );
        assert_eq!(
            move_paragraph_utf16("", 0, 0, ParagraphMoveDirection::Up),
            None
        );
    }

    #[test]
    fn converts_duplicate_paragraph_edits_to_utf16_positions() {
        // Line 1: "first" (0..5), '\n' at 5.
        // Line 2: "📝 cafe\u{301}" (6..14), '\n' at 14.
        // Line 3: "last" (15..19).
        let source = "first\n📝 cafe\u{301}\nlast";

        // Duplicate middle line with emoji + combining mark down, moving selection to lower copy.
        assert_eq!(
            duplicate_paragraph_utf16(source, 9, 14, ParagraphDuplicateDirection::Down),
            Some(Utf16TextEdit {
                start: 14,
                end: 14,
                replacement: "\n📝 cafe\u{301}".into(),
                selection_start: 18,
                selection_end: 23,
            })
        );

        // Reversed selection is normalized and stays on the upper copy when duplicating up.
        assert_eq!(
            duplicate_paragraph_utf16(source, 14, 9, ParagraphDuplicateDirection::Up),
            Some(Utf16TextEdit {
                start: 6,
                end: 6,
                replacement: "📝 cafe\u{301}\n".into(),
                selection_start: 9,
                selection_end: 14,
            })
        );

        // Duplicating the final line down from the end-of-document caret moves caret to the new end.
        assert_eq!(
            duplicate_paragraph_utf16(source, 19, 19, ParagraphDuplicateDirection::Down),
            Some(Utf16TextEdit {
                start: 19,
                end: 19,
                replacement: "\nlast".into(),
                selection_start: 24,
                selection_end: 24,
            })
        );

        // Multi-line selection duplicates all spanned lines and shifts selection into the lower copy.
        assert_eq!(
            duplicate_paragraph_utf16(source, 9, 17, ParagraphDuplicateDirection::Down),
            Some(Utf16TextEdit {
                start: 19,
                end: 19,
                replacement: "\n📝 cafe\u{301}\nlast".into(),
                selection_start: 23,
                selection_end: 31,
            })
        );

        // Surrogate midpoints and out-of-bounds offsets return None.
        assert_eq!(
            duplicate_paragraph_utf16(source, 7, 7, ParagraphDuplicateDirection::Up),
            None
        );
        assert_eq!(
            duplicate_paragraph_utf16(source, 0, 99, ParagraphDuplicateDirection::Down),
            None
        );
    }

    #[test]
    fn converts_context_menu_selections_to_utf16_positions() {
        let source = "📝 **cafe\u{301}** and world";
        let len = source.encode_utf16().count() as i32;
        let cafe_start = source[..source.find("cafe").unwrap()].encode_utf16().count() as i32;
        let cafe_end = cafe_start + "cafe\u{301}".encode_utf16().count() as i32;
        let world_start = source[..source.find("world").unwrap()].encode_utf16().count() as i32;
        let world_end = world_start + 5;

        // Right-clicking a word selects it in UTF-16 coordinates (including combining marks).
        assert_eq!(
            context_menu_selection_utf16(source, 0, 0, len, len, false, true, cafe_start + 2),
            Some((cafe_start, cafe_end))
        );

        // Right-clicking hidden opening marker before **café** snaps into the word in live preview.
        assert_eq!(
            context_menu_selection_utf16(source, 0, 0, len, len, false, true, cafe_start - 2),
            Some((cafe_start, cafe_end))
        );

        // In source mode, right-clicking a word selects the word, while right-clicking visible `**`
        // places the caret on the marker without snapping into the word.
        assert_eq!(
            context_menu_selection_utf16(source, 0, 0, len, len, true, true, cafe_start + 2),
            Some((cafe_start, cafe_end))
        );
        assert_eq!(
            context_menu_selection_utf16(source, 0, 0, len, len, true, true, cafe_start - 2),
            Some((cafe_start - 2, cafe_start - 2))
        );

        // Right-clicking inside an existing selection keeps it.
        assert_eq!(
            context_menu_selection_utf16(
                source,
                cafe_start,
                world_end,
                cafe_start,
                world_end,
                false,
                true,
                world_start + 1
            ),
            Some((cafe_start, world_end))
        );

        // Right-clicking a word outside an existing selection selects that word.
        assert_eq!(
            context_menu_selection_utf16(
                source,
                cafe_start,
                cafe_end,
                cafe_start,
                cafe_end,
                false,
                true,
                world_start + 2
            ),
            Some((world_start, world_end))
        );

        // Right-clicking empty space outside the selection clears it and places caret.
        assert_eq!(
            context_menu_selection_utf16(
                source,
                cafe_start,
                cafe_end,
                cafe_start,
                cafe_end,
                false,
                false,
                len
            ),
            Some((len, len))
        );

        // Rejects surrogate-splitting UTF-16 offsets.
        assert_eq!(
            context_menu_selection_utf16(source, 0, 0, 0, 0, false, true, 1),
            None
        );
    }

    #[test]
    fn links_notes_relative_to_the_note_folder_or_by_file_url() {
        use cxx_qt_lib::{QString, QUrl};
        use std::{
            fs,
            time::{SystemTime, UNIX_EPOCH},
        };

        let stamp = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let dir = std::env::temp_dir().join(format!("notes_editor_note_link_{stamp}"));
        fs::create_dir_all(dir.join("Daily")).unwrap();
        fs::create_dir_all(dir.join("Projects/Q1 plans")).unwrap();
        let target = dir.join("Projects/Q1 plans/Road map.md");
        fs::write(&target, b"# Road map").unwrap();
        let target_url = QUrl::from_local_file(&QString::from(target.to_str().unwrap()));

        let daily = dir.join("Daily");
        assert_eq!(
            super::note_link_destination(daily.to_str().unwrap(), &target_url).as_deref(),
            Some("../Projects/Q1 plans/Road map.md")
        );
        assert_eq!(
            super::note_link_destination(dir.to_str().unwrap(), &target_url).as_deref(),
            Some("Projects/Q1 plans/Road map.md")
        );
        let unsaved = super::note_link_destination("", &target_url).unwrap();
        assert!(unsaved.starts_with("file:///"));
        assert!(unsaved.ends_with("/Projects/Q1 plans/Road map.md"));

        // The inserted destination must resolve back to the target from the linking note.
        let note_url = QUrl::from_local_file(&QString::from(daily.join("Today.md").to_str().unwrap()));
        let link = notes_core::format_markdown_link("Road map", "../Projects/Q1 plans/Road map.md");
        let parsed = super::collect_link_targets(&link);
        let (_, url) = parsed.links.first().expect("link span");
        let resolved = super::resolved_link_url(&note_url.to_qstring(), &QUrl::from(url));
        assert_eq!(String::from(&resolved), String::from(&target_url.to_encoded().to_string()));

        fs::remove_dir_all(&dir).ok();
    }

    #[test]
    fn tracks_stable_media_occurrence_ids_and_utf16_ranges_across_edits() {
        use std::{
            fs,
            time::{SystemTime, UNIX_EPOCH},
        };

        let stamp = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let dir = std::env::temp_dir().join(format!("notes_editor_media_{stamp}"));
        fs::create_dir_all(&dir).unwrap();
        let img = dir.join("photo.png");
        fs::write(&img, b"fake").unwrap();

        let mut tracker = OccurrenceTracker::default();
        let source1 = "📝 Intro\n\n![[photo.png]]\n\n![[photo.png]]\n\nAfter";
        let (_, _, media1, _) = markdown_formatting_with_overlays(
            source1,
            0,
            0,
            &HashMap::new(),
            &HashMap::new(),
            "#0066cc",
            Some(&dir),
            Some(&dir),
            &mut tracker,
        );
        assert_eq!(media1.len(), 2);
        assert_ne!(media1[0].occurrence_id, media1[1].occurrence_id);
        let first_id = media1[0].occurrence_id.clone();
        let second_id = media1[1].occurrence_id.clone();
        assert!(!media1[0].active);
        assert!(!media1[1].active);
        let expected_start = source1[..source1.find("![[").unwrap()]
            .encode_utf16()
            .count() as i32;
        assert_eq!(media1[0].start, expected_start);

        // Insert text before both identical embeds; each must keep its own occurrence ID.
        let source2 = "📝 Longer intro line\n\n![[photo.png]]\n\n![[photo.png]]\n\nAfter";
        let mut heights = HashMap::new();
        heights.insert(first_id.clone(), 200);
        heights.insert(second_id.clone(), 200);

        let first_embed_utf16 = source2[..source2.find("![[").unwrap()]
            .encode_utf16()
            .count() as i32;
        let (fmt2, _, media2, _) = markdown_formatting_with_overlays(
            source2,
            first_embed_utf16 + 3,
            first_embed_utf16 + 3,
            &HashMap::new(),
            &heights,
            "#0066cc",
            Some(&dir),
            Some(&dir),
            &mut tracker,
        );
        assert_eq!(media2.len(), 2);
        assert_eq!(media2[0].occurrence_id, first_id);
        assert_eq!(media2[1].occurrence_id, second_id);
        // First is active (revealed: 8 + 200 + 12 = 220 bottom margin, 12 top margin),
        // second is collapsed (200 spacer height, 12 top margin, 12 bottom margin).
        assert!(media2[0].active);
        assert!(!media2[1].active);
        assert_eq!(fmt2.media.len(), 2);
        assert!(fmt2.media[0].active);
        assert_eq!(fmt2.media[0].reserved_height, 220);
        assert_eq!(fmt2.media[0].top_margin, 12);
        assert_eq!(fmt2.media[0].bottom_margin, 220);
        assert!(!fmt2.media[1].active);
        assert_eq!(fmt2.media[1].reserved_height, 200);
        assert_eq!(fmt2.media[1].top_margin, 12);
        assert_eq!(fmt2.media[1].bottom_margin, 12);

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn classifies_supported_video_extensions_in_rendered_media() {
        use std::{
            fs,
            time::{SystemTime, UNIX_EPOCH},
        };

        let stamp = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let dir = std::env::temp_dir().join(format!("notes_editor_video_{stamp}"));
        fs::create_dir_all(&dir).unwrap();
        for name in [
            "clip.mp4",
            "demo.MOV",
            "old.avi",
            "movie.mkv",
            "apple.m4v",
            "web.webm",
            "still.png",
        ] {
            fs::write(dir.join(name), b"data").unwrap();
        }

        let source = "\
![Demo](clip.mp4)\n\n\
![[demo.MOV|320]]\n\n\
![[old.avi]]\n\n\
![[movie.mkv]]\n\n\
![[apple.m4v]]\n\n\
![[web.webm]]\n\n\
![Photo](still.png)";

        let mut tracker = OccurrenceTracker::default();
        let (_, _, media, _) = markdown_formatting_with_overlays(
            source,
            0,
            0,
            &HashMap::new(),
            &HashMap::new(),
            "#0066cc",
            Some(&dir),
            Some(&dir),
            &mut tracker,
        );
        assert_eq!(media.len(), 7);
        for item in &media[..6] {
            assert!(item.is_video, "expected video for {}", item.file_name);
        }
        assert!(!media[6].is_video);

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn hides_all_syntax_when_unfocused() {
        use std::{
            fs,
            time::{SystemTime, UNIX_EPOCH},
        };

        let stamp = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let dir = std::env::temp_dir().join(format!("notes_editor_unfocused_{stamp}"));
        fs::create_dir_all(&dir).unwrap();
        fs::write(dir.join("photo.png"), b"data").unwrap();

        let source = "# Heading\n\n- Bullet item\n1. Numbered item\n\n**Bold** *italic* ==mark== ~~strike~~ [link](https://example.com)\n\n![Photo](photo.png)";
        let mut tracker = OccurrenceTracker::default();
        let (fmt, _, media, list_markers) = markdown_formatting_with_overlays(
            source,
            -1,
            -1,
            &HashMap::new(),
            &HashMap::new(),
            "#0066cc",
            Some(&dir),
            Some(&dir),
            &mut tracker,
        );

        assert!(fmt.revealed.is_empty(), "expected no revealed markers when unfocused");
        assert!(!fmt.hidden.is_empty(), "expected syntax markers to be hidden when unfocused");
        assert_eq!(list_markers.len(), 2, "expected bullet and numbered markers rendered when unfocused");
        assert_eq!(media.len(), 1);
        assert!(!media[0].active, "expected media source to be collapsed when unfocused");

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn renders_list_markers_indentation_and_raw_marker_reveal_in_utf16() {
        let source = "- 📝 One\n  - Nested\n\n1. First\n10. Tenth";
        let mut tracker = OccurrenceTracker::default();
        // Caret inside content of "- 📝 One" keeps bullet rendered.
        let (fmt, _, _, markers) = markdown_formatting_with_overlays(
            source,
            2,
            2,
            &HashMap::new(),
            &HashMap::new(),
            "#0066cc",
            None,
            None,
            &mut tracker,
        );
        assert_eq!(markers.len(), 4);
        assert!(!markers[0].is_ordered);
        assert_eq!(markers[0].content_start, 2);
        assert_eq!(markers[0].depth, 0);
        assert_eq!(markers[1].depth, 1);
        assert_eq!(fmt.list_blocks[0].left_margin, 24);
        assert_eq!(fmt.list_blocks[0].separator_pos, 1);
        assert_eq!(fmt.list_blocks[1].left_margin, 48);
        assert_eq!(fmt.list_blocks[1].separator_pos, 12);
        // Ordered list with `10.` widens gutter uniformly to 32px for both `1.` and `10.`.
        assert!(markers[2].is_ordered);
        assert_eq!(markers[2].label, "1.");
        assert_eq!(markers[2].gutter_width, 32);
        assert_eq!(markers[3].label, "10.");
        assert_eq!(markers[3].gutter_width, 32);
        assert_eq!(fmt.list_blocks[2].left_margin, 32);
        assert_eq!(fmt.list_blocks[3].left_margin, 32);

        // Empty list item (`- `) preserves separator_pos at index 1 so caret & line keep normal height.
        let (empty_fmt, _, _, empty_markers) = markdown_formatting_with_overlays(
            "- ",
            2,
            2,
            &HashMap::new(),
            &HashMap::new(),
            "#0066cc",
            None,
            None,
            &mut tracker,
        );
        assert_eq!(empty_markers.len(), 1);
        assert_eq!(empty_markers[0].content_start, 2);
        assert_eq!(empty_fmt.list_blocks[0].separator_pos, 1);

        // Moving caret into raw marker (`0..0` on `- 📝 One`) reveals `- ` and removes overlay for item 0.
        let (raw_fmt, _, _, raw_markers) = markdown_formatting_with_overlays(
            source,
            0,
            0,
            &HashMap::new(),
            &HashMap::new(),
            "#0066cc",
            None,
            None,
            &mut tracker,
        );
        assert_eq!(raw_markers.len(), 3);
        assert_eq!(raw_fmt.revealed, [0, 2]);

        // Tapping collapsed list prefix snaps to content start; tapping revealed prefix stays put.
        assert_eq!(heading_tap_position(source, 0, 5..5), 2);
        assert_eq!(heading_tap_position(source, 0, 1..1), 0);
    }

    #[test]
    fn converts_list_edits_to_utf16_positions() {
        let source = "1. 📝 One\n2. Two";
        let end_first = source[..source.find('\n').unwrap()].encode_utf16().count() as i32;
        let enter_edit = text_edit_utf16(source, end_first, end_first, notes_core::list_enter).unwrap();
        let utf16_units: Vec<u16> = source.encode_utf16().collect();
        let mut applied_units = utf16_units[..enter_edit.start as usize].to_vec();
        applied_units.extend(enter_edit.replacement.encode_utf16());
        applied_units.extend_from_slice(&utf16_units[enter_edit.end as usize..]);
        assert_eq!(
            String::from_utf16(&applied_units).unwrap(),
            "1. 📝 One\n2. \n3. Two"
        );
        assert_eq!(enter_edit.selection_start, end_first + 4);
        assert_eq!(enter_edit.selection_end, end_first + 4);

        let toggled = text_edit_utf16("📝 Item", 2, 2, |s, sel| {
            notes_core::toggle_list(s, sel, notes_core::ListToggleKind::Bullet)
        })
        .unwrap();
        assert_eq!(toggled.start, 0);
        assert_eq!(toggled.end, 0);
        assert_eq!(toggled.replacement, "- ");
        assert_eq!(toggled.selection_start, 4);
        assert_eq!(toggled.selection_end, 4);
    }

    #[test]
    fn renders_and_toggles_checkboxes_with_checked_task_styling_in_utf16() {
        let source = "- [ ] 📝 Todo\n  - [x] Done";
        let mut tracker = OccurrenceTracker::default();
        let (fmt, _, _, markers) = markdown_formatting_with_overlays(
            source,
            6,
            6,
            &HashMap::new(),
            &HashMap::new(),
            "#0066cc",
            None,
            None,
            &mut tracker,
        );
        assert_eq!(markers.len(), 2);
        assert!(markers[0].is_task);
        assert!(!markers[0].is_checked);
        assert_eq!(markers[0].content_start, 6);
        assert_eq!(fmt.list_blocks[0].separator_pos, 5);
        assert!(markers[1].is_task);
        assert!(markers[1].is_checked);
        assert_eq!(markers[1].depth, 1);
        assert_eq!(fmt.list_blocks[1].left_margin, 48);
        let done_start = source[..source.find("Done").unwrap()].encode_utf16().count() as i32;
        assert_eq!(fmt.checked_tasks, [done_start, done_start + 4]);

        // Toggling checkbox at line 0 flips `' '` -> `'x'` in a 1-char edit preserving selection.
        let edit = text_edit_utf16(source, 8, 8, |s, sel| {
            notes_core::toggle_checkbox_at_line(s, 0, sel)
        })
        .unwrap();
        assert_eq!(edit.start, 3);
        assert_eq!(edit.end, 4);
        assert_eq!(edit.replacement, "x");
        assert_eq!(edit.selection_start, 8);
        assert_eq!(edit.selection_end, 8);
    }

    #[test]
    fn styles_markdown_media_link_path_as_link_and_delimiters_as_faded_markers() {
        use std::{
            fs,
            time::{SystemTime, UNIX_EPOCH},
        };

        let stamp = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let dir = std::env::temp_dir().join(format!("notes_editor_md_media_style_{stamp}"));
        fs::create_dir_all(&dir).unwrap();
        fs::write(dir.join("my clip.mp4"), b"data").unwrap();

        let source = "Intro\n![alt](my clip.mp4)\n![missing](gone.mp4)\n![remote](https://example.com/pic.png)";
        let clip_start = source.find("![alt](my clip.mp4)").unwrap() as i32;
        let missing_start = source.find("![missing](gone.mp4)").unwrap() as i32;
        let remote_start = source.find("![remote](https://example.com/pic.png)").unwrap() as i32;
        let mut tracker = OccurrenceTracker::default();

        // Caret on resolved Markdown media styles destination as link, missing local media as broken link,
        // remote media as normal link, and `![`, `](`, `)` as revealed markers.
        let (fmt_active, _, _, _) = markdown_formatting_with_overlays(
            source,
            clip_start + 3,
            clip_start + 3,
            &HashMap::new(),
            &HashMap::new(),
            "#0066cc",
            Some(&dir),
            Some(&dir),
            &mut tracker,
        );
        assert_eq!(
            fmt_active.links,
            [
                clip_start + 7,
                clip_start + 18,
                remote_start + 10,
                remote_start + 37,
            ]
        );
        assert_eq!(
            fmt_active.broken_links,
            [missing_start + 11, missing_start + 19]
        );
        assert_eq!(
            fmt_active.revealed,
            [
                clip_start,
                clip_start + 2,
                clip_start + 5,
                clip_start + 7,
                clip_start + 18,
                clip_start + 19,
                missing_start,
                missing_start + 2,
                missing_start + 9,
                missing_start + 11,
                missing_start + 19,
                missing_start + 20,
                remote_start,
                remote_start + 2,
                remote_start + 8,
                remote_start + 10,
                remote_start + 37,
                remote_start + 38,
            ]
        );

        let fmt_source = source_markdown_formatting(source, Some(&dir), Some(&dir));
        assert_eq!(
            fmt_source.links,
            [
                clip_start + 7,
                clip_start + 18,
                remote_start + 10,
                remote_start + 37,
            ]
        );
        assert_eq!(
            fmt_source.broken_links,
            [missing_start + 11, missing_start + 19]
        );

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn styles_wiki_media_embed_path_as_link_and_delimiters_as_faded_markers() {
        use std::{
            fs,
            time::{SystemTime, UNIX_EPOCH},
        };

        let stamp = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let dir = std::env::temp_dir().join(format!("notes_editor_wiki_style_{stamp}"));
        fs::create_dir_all(&dir).unwrap();
        fs::write(dir.join("clip.mp4"), b"data").unwrap();

        let source = "Intro\n![[clip.mp4|320]]\n![[missing.mp4]]";
        let clip_embed_start = source.find("![[clip.mp4").unwrap() as i32;
        let missing_embed_start = source.find("![[missing.mp4").unwrap() as i32;
        let mut tracker = OccurrenceTracker::default();

        // Caret on resolved wiki embed styles path as link and `![[` / `|320]]` as revealed markers.
        let (fmt_active, _, _, _) = markdown_formatting_with_overlays(
            source,
            clip_embed_start + 4,
            clip_embed_start + 4,
            &HashMap::new(),
            &HashMap::new(),
            "#0066cc",
            Some(&dir),
            Some(&dir),
            &mut tracker,
        );
        assert_eq!(
            fmt_active.links,
            [
                clip_embed_start + 3,
                clip_embed_start + 11,
            ]
        );
        assert_eq!(
            fmt_active.broken_links,
            [
                missing_embed_start + 3,
                missing_embed_start + 14,
            ]
        );
        assert_eq!(
            fmt_active.revealed,
            [
                clip_embed_start,
                clip_embed_start + 3,
                clip_embed_start + 11,
                clip_embed_start + 17,
                missing_embed_start,
                missing_embed_start + 3,
                missing_embed_start + 14,
                missing_embed_start + 16,
            ]
        );

        // Caret outside resolved wiki embed leaves only the unresolved wiki embed styled as broken.
        let (fmt_inactive, _, _, _) = markdown_formatting_with_overlays(
            source,
            0,
            0,
            &HashMap::new(),
            &HashMap::new(),
            "#0066cc",
            Some(&dir),
            Some(&dir),
            &mut tracker,
        );
        assert!(fmt_inactive.links.is_empty());
        assert_eq!(
            fmt_inactive.broken_links,
            [missing_embed_start + 3, missing_embed_start + 14]
        );
        assert_eq!(
            fmt_inactive.revealed,
            [
                missing_embed_start,
                missing_embed_start + 3,
                missing_embed_start + 14,
                missing_embed_start + 16,
            ]
        );

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn heading_collapse_filters_hidden_overlays_preserves_nested_state_and_remaps_tables() {
        use std::fs;
        use std::time::{SystemTime, UNIX_EPOCH};

        let stamp = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let dir = std::env::temp_dir().join(format!("notes_editor_heading_collapse_{stamp}"));
        fs::create_dir_all(&dir).unwrap();
        fs::write(dir.join("pic.png"), b"png").unwrap();

        let source = concat!(
            "# Parent 📝\n",
            "- item\n",
            "\n",
            "| A | B |\n",
            "| - | - |\n",
            "| 1 | 2 |\n",
            "\n",
            "![img](pic.png)\n",
            "## Child\n",
            "child body\n",
            "# Next\n",
            "| C | D |\n",
            "| - | - |\n",
            "| 3 | 4 |\n",
            "# Empty"
        );

        let mut media_tracker = OccurrenceTracker::default();
        let mut collapse = HeadingCollapseTracker {
            store_path: Some(dir.join("heading_collapse.json")),
            ..Default::default()
        };
        collapse.set_note_key(Some("/tmp/sample-note.md".into()));

        // Initial expanded state: 3 collapsible headings (# Empty excluded), 2 tables, 1 media, 1 list marker.
        let (fmt0, tables0, media0, lists0, headings0, _) = markdown_formatting_with_collapse(
            source,
            -1,
            -1,
            &HashMap::new(),
            &HashMap::new(),
            "#0066cc",
            Some(&dir),
            Some(&dir),
            &mut media_tracker,
            &mut collapse,
            None,
            &[],
            None,
        );
        assert!(fmt0.collapsed_ranges.is_empty());
        assert_eq!(tables0.len(), 2);
        assert_eq!(media0.len(), 1);
        assert_eq!(lists0.len(), 1);
        assert_eq!(headings0.len(), 3);
        assert_eq!(headings0[0].title, "Parent 📝");
        assert!(!headings0[0].collapsed);
        let original_media_occ_id = media0[0].occurrence_id.clone();

        // Collapse Child first, then collapse Parent while caret is inside Parent's body.
        let child_toggle = collapse
            .toggle(source, 1, None)
            .expect("child heading should toggle");
        assert!(child_toggle.collapsed);

        let inside_parent_body = source.find("- item").unwrap();
        let parent_toggle = collapse
            .toggle(source, 0, Some(inside_parent_body..inside_parent_body))
            .expect("parent heading should toggle");
        assert!(parent_toggle.collapsed);
        assert_eq!(
            parent_toggle.move_cursor_to,
            Some("# Parent 📝".len())
        );

        let (fmt1, tables1, media1, lists1, headings1, _) = markdown_formatting_with_collapse(
            source,
            -1,
            -1,
            &HashMap::new(),
            &HashMap::new(),
            "#0066cc",
            Some(&dir),
            Some(&dir),
            &mut media_tracker,
            &mut collapse,
            None,
            &[],
            None,
        );
        assert_eq!(fmt1.collapsed_ranges.len(), 2);
        assert_eq!(tables1.len(), 1);
        assert_eq!(media1.len(), 0);
        assert_eq!(lists1.len(), 0);
        // Only Parent (collapsed) and Next (expanded) are visible; Child is hidden under Parent.
        assert_eq!(headings1.len(), 2);
        assert_eq!(headings1[0].title, "Parent 📝");
        assert!(headings1[0].collapsed);
        assert_eq!(headings1[1].title, "Next");
        assert!(!headings1[1].collapsed);

        // Visible table index remaps raw table 1 -> visible table 0 and hides raw table 0.
        let spans = document_spans(source);
        let sections = heading_sections(source, &spans.headings);
        let collapsed_bytes = collapsed_body_ranges(&sections, &collapse.collapsed_ids);
        assert_eq!(visible_table_index_for_raw(&spans.tables, &collapsed_bytes, 0), None);
        assert_eq!(visible_table_index_for_raw(&spans.tables, &collapsed_bytes, 1), Some(0));

        // Reopening the note from disk restores both collapsed heading IDs.
        let mut reopened = HeadingCollapseTracker {
            store_path: Some(dir.join("heading_collapse.json")),
            ..Default::default()
        };
        reopened.set_note_key(Some("/tmp/sample-note.md".into()));
        assert_eq!(reopened.collapsed_ids.len(), 2);

        // Expanding Parent keeps Child collapsed and restores the same media occurrence ID!
        let expand_parent = reopened
            .toggle(source, 0, Some(0..0))
            .expect("expand parent");
        assert!(!expand_parent.collapsed);
        assert_eq!(expand_parent.move_cursor_to, None);

        let (_fmt2, tables2, media2, lists2, headings2, _) = markdown_formatting_with_collapse(
            source,
            -1,
            -1,
            &HashMap::new(),
            &HashMap::new(),
            "#0066cc",
            Some(&dir),
            Some(&dir),
            &mut media_tracker,
            &mut reopened,
            None,
            &[],
            None,
        );
        assert_eq!(tables2.len(), 2);
        assert_eq!(media2.len(), 1);
        assert_eq!(media2[0].occurrence_id, original_media_occ_id);
        assert_eq!(lists2.len(), 1);
        assert_eq!(headings2.len(), 3);
        assert!(!headings2[0].collapsed);
        assert!(headings2[1].collapsed);
        assert!(!headings2[2].collapsed);

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn assigns_dynamic_heading_padding_by_level_and_media_padding_for_images_and_videos() {
        use std::{
            fs,
            time::{SystemTime, UNIX_EPOCH},
        };

        let heading_source = "\
# H1
## H2
### H3
#### H4
##### H5
###### H6";
        let heading_fmt = markdown_formatting(heading_source, -1, -1);
        assert_eq!(heading_fmt.headings.len(), 6);
        let expected_margins = [(18, 8), (14, 6), (11, 5), (8, 4), (6, 3), (4, 2)];
        for (idx, (heading, &(expected_top, expected_bottom))) in heading_fmt
            .headings
            .iter()
            .zip(expected_margins.iter())
            .enumerate()
        {
            assert_eq!(heading.level, (idx + 1) as u8);
            assert_eq!(heading.top_margin, expected_top);
            assert_eq!(heading.bottom_margin, expected_bottom);
            assert!(heading.top_margin > heading.bottom_margin);
            assert!(heading.bottom_margin > 0);
            if idx > 0 {
                let prev = &heading_fmt.headings[idx - 1];
                assert!(prev.top_margin > heading.top_margin);
                assert!(prev.bottom_margin > heading.bottom_margin);
            }
        }

        let stamp = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let dir = std::env::temp_dir().join(format!("notes_editor_media_padding_{stamp}"));
        fs::create_dir_all(&dir).unwrap();
        fs::write(dir.join("photo.png"), b"img").unwrap();
        fs::write(dir.join("clip.mp4"), b"vid").unwrap();

        let media_source = "Intro\n\n![Photo](photo.png)\n\n![[clip.mp4]]\n\nOutro";
        let mut tracker = OccurrenceTracker::default();
        let (_, _, initial_media, _) = markdown_formatting_with_overlays(
            media_source,
            -1,
            -1,
            &HashMap::new(),
            &HashMap::new(),
            "#0066cc",
            Some(&dir),
            Some(&dir),
            &mut tracker,
        );
        assert_eq!(initial_media.len(), 2);
        assert!(!initial_media[0].is_video);
        assert!(initial_media[1].is_video);

        let mut heights = HashMap::new();
        heights.insert(initial_media[0].occurrence_id.clone(), 180);
        heights.insert(initial_media[1].occurrence_id.clone(), 240);

        let video_start = media_source[..media_source.find("![[").unwrap()]
            .encode_utf16()
            .count() as i32;
        let (fmt, _, rendered, _) = markdown_formatting_with_overlays(
            media_source,
            video_start + 2,
            video_start + 2,
            &HashMap::new(),
            &heights,
            "#0066cc",
            Some(&dir),
            Some(&dir),
            &mut tracker,
        );
        assert_eq!(rendered.len(), 2);
        assert_eq!(fmt.media.len(), 2);

        // Collapsed image: spacer reserves exact preview height, margins handle top & bottom padding.
        assert!(!fmt.media[0].active);
        assert_eq!(fmt.media[0].reserved_height, 180);
        assert_eq!(fmt.media[0].top_margin, super::MEDIA_TOP_PADDING);
        assert_eq!(fmt.media[0].bottom_margin, super::MEDIA_BOTTOM_PADDING);

        // Active (revealed) video: top margin above source, bottom margin reserves gap + preview + bottom padding.
        assert!(fmt.media[1].active);
        assert_eq!(fmt.media[1].top_margin, super::MEDIA_TOP_PADDING);
        assert_eq!(
            fmt.media[1].bottom_margin,
            super::MEDIA_REVEALED_GAP + 240 + super::MEDIA_BOTTOM_PADDING
        );
        assert_eq!(fmt.media[1].reserved_height, fmt.media[1].bottom_margin);

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn formats_fenced_code_blocks_with_utf16_syntax_tokens_and_respects_heading_collapse() {
        let source = "# Section\n\n🚀\n\n```rs\nfn hi() {\n    let s = \"👋\";\n    let n = 42;\n}\n```";
        let mut tracker = OccurrenceTracker::default();
        let mut collapse = HeadingCollapseTracker::default();

        // Caret outside code block: both opening and closing fences hidden, syntax tokens in UTF-16.
        let (fmt, _, _, _, _, code_blocks) = markdown_formatting_with_collapse(
            source,
            0,
            0,
            &HashMap::new(),
            &HashMap::new(),
            "#0066cc",
            None,
            None,
            &mut tracker,
            &mut collapse,
            None,
            &[],
            None,
        );
        assert_eq!(fmt.code_blocks.len(), 1);
        assert_eq!(code_blocks.len(), 1);
        assert!(!fmt.code_blocks[0].opening_active);
        assert!(!fmt.code_blocks[0].closing_active);
        assert_eq!(code_blocks[0].language, "rs");
        assert_eq!(code_blocks[0].canonical_language, "rust");
        assert_eq!(code_blocks[0].display_language, "Rust");
        assert!(code_blocks[0].has_closing_fence);

        // Verify UTF-16 token alignment after surrogate-pair emojis (`🚀` and `👋`).
        let utf16_units: Vec<u16> = source.encode_utf16().collect();
        let token_slices: Vec<(String, u8)> = fmt
            .syntax_tokens
            .iter()
            .map(|tok| {
                let s = String::from_utf16(&utf16_units[tok.start as usize..tok.end as usize])
                    .expect("valid UTF-16 slice");
                (s, tok.kind)
            })
            .collect();
        assert!(token_slices.contains(&(String::from("fn"), notes_core::SyntaxTokenKind::Keyword as u8)));
        assert!(token_slices.contains(&(String::from("hi"), notes_core::SyntaxTokenKind::Function as u8)));
        assert!(token_slices.contains(&(String::from("\"👋\""), notes_core::SyntaxTokenKind::String as u8)));
        assert!(token_slices.contains(&(String::from("42"), notes_core::SyntaxTokenKind::Number as u8)));

        // Caret on opening fence activates opening fence only.
        let open_pos = code_blocks[0].opening_start + 2;
        let (fmt_open, _, _, _, _, _) = markdown_formatting_with_collapse(
            source,
            open_pos,
            open_pos,
            &HashMap::new(),
            &HashMap::new(),
            "#0066cc",
            None,
            None,
            &mut tracker,
            &mut collapse,
            None,
            &[],
            None,
        );
        assert!(fmt_open.code_blocks[0].opening_active);
        assert!(!fmt_open.code_blocks[0].closing_active);

        // Collapsing the heading hides the code block and its syntax tokens.
        let spans = notes_core::document_spans(source);
        let sections = notes_core::heading_sections(source, &spans.headings);
        collapse.collapsed_ids.insert(sections[0].id.clone());
        let (fmt_collapsed, _, _, _, _, collapsed_cbs) = markdown_formatting_with_collapse(
            source,
            0,
            0,
            &HashMap::new(),
            &HashMap::new(),
            "#0066cc",
            None,
            None,
            &mut tracker,
            &mut collapse,
            None,
            &[],
            None,
        );
        assert!(fmt_collapsed.code_blocks.is_empty());
        assert!(fmt_collapsed.syntax_tokens.is_empty());
        assert!(collapsed_cbs.is_empty());
    }

    #[test]
    fn collects_groups_and_classifies_local_remote_and_missing_attachments() {
        let dir = std::env::temp_dir().join(format!(
            "notes_qt_editor_attachments_test_{}",
            std::process::id()
        ));
        let _ = std::fs::remove_dir_all(&dir);
        let assets = dir.join("assets");
        std::fs::create_dir_all(&assets).unwrap();

        let photo_path = assets.join("photo.png");
        std::fs::write(&photo_path, vec![0u8; 2048]).unwrap();
        let video_path = dir.join("clip.mp4");
        std::fs::write(&video_path, vec![0u8; 512]).unwrap();
        let pdf_path = dir.join("spec.pdf");
        std::fs::write(&pdf_path, vec![0u8; 1500]).unwrap();

        let source = "\
📝 Intro

![](assets/photo.png)

Again ![Hero](assets/photo.png) and ![[assets/photo.png|300]]

![[clip.mp4]]

See [Spec](./spec.pdf#page=2) and ![Remote](https://cdn.example.com/banner.webp?w=800)

Broken: ![Missing](assets/missing.jpg) and ![Missing2](./assets/missing.jpg)";

        let grouped = super::collect_document_attachments(source, Some(&dir), Some(&dir));
        assert_eq!(grouped.len(), 5);

        // 1. Grouped local image (3 occurrences across Markdown & wiki syntax)
        assert_eq!(grouped[0].file_name, "photo.png");
        assert_eq!(grouped[0].format, "PNG");
        assert_eq!(grouped[0].kind, "image");
        assert_eq!(grouped[0].category, "image");
        assert!(grouped[0].is_image);
        assert!(!grouped[0].is_video);
        assert!(!grouped[0].is_missing);
        assert!(!grouped[0].is_remote);
        assert!(grouped[0].can_preview);
        assert_eq!(grouped[0].size_bytes, 2048);
        assert_eq!(grouped[0].size_text, "2.0 KB");
        assert_eq!(grouped[0].alt, "Hero");
        assert_eq!(grouped[0].occurrences.len(), 3);
        assert_eq!(grouped[0].occurrences[0].line, 3);
        assert_eq!(grouped[0].occurrences[1].line, 5);
        assert_eq!(grouped[0].occurrences[2].line, 5);
        // UTF-16 offset accounts for surrogate pair emoji 📝 (2 UTF-16 code units).
        let expected_start = source[..source.find("![](assets/photo.png)").unwrap()]
            .encode_utf16()
            .count() as i32;
        assert_eq!(grouped[0].occurrences[0].start, expected_start);

        // 2. Local video
        assert_eq!(grouped[1].file_name, "clip.mp4");
        assert_eq!(grouped[1].format, "MP4");
        assert_eq!(grouped[1].kind, "video");
        assert_eq!(grouped[1].category, "document");
        assert!(grouped[1].is_video);
        assert!(grouped[1].can_preview);
        assert_eq!(grouped[1].size_text, "512 B");

        // 3. Local document link with fragment
        assert_eq!(grouped[2].file_name, "spec.pdf");
        assert_eq!(grouped[2].format, "PDF");
        assert_eq!(grouped[2].kind, "document");
        assert_eq!(grouped[2].category, "document");
        assert!(!grouped[2].is_missing);
        assert!(!grouped[2].can_preview);
        assert_eq!(grouped[2].size_bytes, 1500);

        // 4. Remote image
        assert_eq!(grouped[3].file_name, "banner.webp");
        assert_eq!(grouped[3].format, "WEBP");
        assert_eq!(grouped[3].kind, "image");
        assert_eq!(grouped[3].category, "image");
        assert!(grouped[3].is_remote);
        assert!(!grouped[3].is_missing);
        assert!(grouped[3].can_preview);
        assert_eq!(grouped[3].host, "cdn.example.com");
        assert_eq!(grouped[3].size_bytes, -1);

        // 5. Missing local image deduplicated across `assets/missing.jpg` and `./assets/missing.jpg`
        assert_eq!(grouped[4].file_name, "missing.jpg");
        assert_eq!(grouped[4].format, "JPG");
        assert_eq!(grouped[4].kind, "image");
        assert_eq!(grouped[4].category, "image");
        assert!(grouped[4].is_missing);
        assert!(!grouped[4].can_preview);
        assert_eq!(grouped[4].occurrences.len(), 2);

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn formats_file_sizes_cleanly() {
        use crate::local_note::format_file_size;
        assert_eq!(format_file_size(0), "0 B");
        assert_eq!(format_file_size(999), "999 B");
        assert_eq!(format_file_size(1024), "1.0 KB");
        assert_eq!(format_file_size(1536), "1.5 KB");
        assert_eq!(format_file_size(250 * 1024), "250 KB");
        assert_eq!(format_file_size(3 * 1024 * 1024 + 512 * 1024), "3.5 MB");
        assert_eq!(format_file_size(2 * 1024 * 1024 * 1024), "2.00 GB");
    }

    #[test]
    fn converts_search_matches_with_surrogate_pairs_to_utf16_and_renders_table_highlights() {
        let source = "📝 alpha\n\n| Col1 | Col2 |\n| --- | --- |\n| **alpha** | beta |\n\n# Section\nHidden alpha";
        let res = find_matches(source, "alpha", SearchOptions::default());
        assert_eq!(res.matches.len(), 3);

        // Verify streaming UTF-16 conversion matches exact UTF-16 offsets across emoji.
        let utf16 = collect_utf16_ranges(
            source,
            res.matches
                .iter()
                .flat_map(|m| m.visible_ranges.iter().cloned()),
        );
        let expected_first = source[..res.matches[0].range.start].encode_utf16().count() as i32;
        assert_eq!(utf16[0], expected_first);
        assert_eq!(utf16[1], expected_first + 5);
        assert_eq!(utf16.len(), 6);

        // Verify anchor selection picks the match at/after anchor and wraps around.
        assert_eq!(select_match_index(&res.matches, Some(0)), Some(0));
        assert_eq!(
            select_match_index(&res.matches, Some(res.matches[1].range.start)),
            Some(1)
        );
        assert_eq!(select_match_index(&res.matches, Some(source.len())), Some(0));

        // Verify active search match inside a collapsed heading auto-expands that heading.
        let mut collapse = HeadingCollapseTracker::default();
        collapse.toggle(source, 0, None);
        assert_eq!(collapse.collapsed_ids.len(), 1);
        let state = SearchState {
            active: true,
            query: "alpha".into(),
            options: SearchOptions::default(),
            reading_mode: false,
            matches: res.matches.clone(),
            active_index: Some(2),
            error: None,
            match_bg_css: "rgba(66, 117, 214, 0.250)".into(),
            active_bg_css: "rgba(66, 117, 214, 0.920)".into(),
            active_fg_css: "rgb(255, 255, 255)".into(),
            had_table_matches: true,
        };
        assert!(expand_collapsed_for_active_match(source, &mut collapse, &state));
        assert!(collapse.collapsed_ids.is_empty());

        // Verify rendered table HTML includes search highlight spans for table cell matches.
        let mut tracker = OccurrenceTracker::default();
        let (_, tables, _, _, _, _) = markdown_formatting_with_collapse(
            source,
            -1,
            -1,
            &HashMap::new(),
            &HashMap::new(),
            "#0054a8",
            None,
            None,
            &mut tracker,
            &mut collapse,
            None,
            &[],
            Some(&state),
        );
        assert_eq!(tables.len(), 1);
        let alpha_cell = tables[0]
            .cells
            .iter()
            .find(|c| c.row == 1 && c.col == 0)
            .unwrap();
        assert!(
            alpha_cell.html.contains("rgba(66, 117, 214, 0.250)"),
            "expected search highlight in table cell html, got: {}",
            alpha_cell.html
        );
    }

    #[test]
    fn collects_document_outline_with_utf16_offsets_and_collapse_state() {
        let source = "# 🚀 **Launch**\nbody line\n## Next\ntail\n";
        let spans = document_spans(source);
        let sections = heading_sections(source, &spans.headings);
        let collapsed = HashSet::from([sections[0].id.clone()]);

        let entries = collect_document_outline_utf16(source, &collapsed);
        assert_eq!(entries.len(), 2);

        assert_eq!(entries[0].title, "🚀 Launch");
        assert_eq!(entries[0].level, 1);
        assert_eq!(entries[0].depth, 0);
        assert_eq!(entries[0].parent_index, -1);
        assert!(entries[0].has_children);
        assert_eq!(entries[0].start, 0);
        assert_eq!(entries[0].content_start, 2);
        // "# " (2) + "🚀" (2 UTF-16 code units) + " **Launch**" (11) = 15
        assert_eq!(entries[0].end, 15);
        assert!(entries[0].collapsible);
        assert!(entries[0].section_collapsed);

        assert_eq!(entries[1].title, "Next");
        assert_eq!(entries[1].level, 2);
        assert_eq!(entries[1].depth, 1);
        assert_eq!(entries[1].parent_index, 0);
        assert!(!entries[1].has_children);
        assert!(!entries[1].section_collapsed);
        // UTF-16 offset of "## Next" = "# 🚀 **Launch**\nbody line\n" = 15 + 1 + 9 + 1 = 26
        assert_eq!(entries[1].start, 26);
        assert_eq!(entries[1].content_start, 29);
    }

    #[test]
    fn resolves_source_mode_media_links_for_hover_and_viewer_sequence() {
        use super::{collect_document_media_sequence, find_media_link_at_position};
        let stamp = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let dir = std::env::temp_dir().join(format!("notes_editor_source_media_{stamp}"));
        std::fs::create_dir_all(dir.join("images")).unwrap();
        std::fs::create_dir_all(dir.join("clips")).unwrap();
        std::fs::create_dir_all(dir.join("docs")).unwrap();
        std::fs::write(dir.join("images/hero.png"), b"png").unwrap();
        std::fs::write(dir.join("clips/demo.mp4"), b"mp4").unwrap();
        std::fs::write(dir.join("docs/report.pdf"), b"pdf").unwrap();
        std::fs::write(dir.join("other.md"), b"# note").unwrap();

        let source = "\
📝 Intro\n\
![Hero](images/hero.png)\n\
- Inline ![[clips/demo.mp4|320]] video\n\
See [Snapshot](images/hero.png) and [Report](docs/report.pdf) and ![[other.md]].\n\
![Banner](https://cdn.example.com/banner.webp)\n\
[Remote clip](https://cdn.example.com/demo.mp4)\n\
![Missing](images/missing.jpg)\n\
`![InCode](images/hero.png)`";

        let utf16_of = |needle: &str| {
            let byte = source.find(needle).unwrap();
            source[..byte].encode_utf16().count() as i32
        };

        // Plain prose returns None.
        assert!(find_media_link_at_position(source, 0, Some(&dir), Some(&dir), true).is_none());

        // Markdown image after emoji.
        let hero_pos = utf16_of("![Hero](images/hero.png)");
        let hero = find_media_link_at_position(source, hero_pos + 3, Some(&dir), Some(&dir), true)
            .expect("expected markdown image");
        assert_eq!(hero.start, hero_pos);
        assert_eq!(hero.kind, "image");
        assert!(!hero.is_video);
        assert!(!hero.is_remote);
        assert!(!hero.is_missing);
        assert!(hero.can_preview);
        assert_eq!(hero.file_name, "hero.png");
        assert_eq!(hero.alt, "Hero");
        assert!(hero.file_url.starts_with("file://"));

        // Wiki embed video inside a list item.
        let clip_pos = utf16_of("![[clips/demo.mp4|320]]");
        let clip = find_media_link_at_position(source, clip_pos + 6, Some(&dir), Some(&dir), true)
            .expect("expected wiki video");
        assert_eq!(clip.start, clip_pos);
        assert_eq!(clip.kind, "video");
        assert!(clip.is_video);
        assert!(clip.can_preview);
        assert_eq!(clip.file_name, "demo.mp4");

        // Local image Markdown link is previewable.
        let local_link_pos = utf16_of("[Snapshot](images/hero.png)");
        let local_link =
            find_media_link_at_position(source, local_link_pos + 2, Some(&dir), Some(&dir), true)
                .expect("expected local image link");
        assert_eq!(local_link.kind, "image");
        assert!(local_link.can_preview);
        assert_eq!(local_link.alt, "Snapshot");

        // Non-media document links and markdown note embeds are ignored.
        let pdf_pos = utf16_of("[Report](docs/report.pdf)");
        assert!(find_media_link_at_position(source, pdf_pos + 2, Some(&dir), Some(&dir), true).is_none());
        let note_embed_pos = utf16_of("![[other.md]]");
        assert!(find_media_link_at_position(source, note_embed_pos + 4, Some(&dir), Some(&dir), true).is_none());

        // Remote Markdown image respects allow_remote_media.
        let banner_pos = utf16_of("![Banner](https://cdn.example.com/banner.webp)");
        let banner =
            find_media_link_at_position(source, banner_pos + 5, Some(&dir), Some(&dir), true)
                .expect("expected remote image when allowed");
        assert_eq!(banner.kind, "image");
        assert!(banner.is_remote);
        assert!(banner.can_preview);
        assert_eq!(banner.file_url, "https://cdn.example.com/banner.webp");
        assert!(
            find_media_link_at_position(source, banner_pos + 5, Some(&dir), Some(&dir), false)
                .is_none()
        );

        // Remote Markdown hyperlink is left for normal browser link opening.
        let remote_link_pos = utf16_of("[Remote clip](https://cdn.example.com/demo.mp4)");
        assert!(
            find_media_link_at_position(source, remote_link_pos + 4, Some(&dir), Some(&dir), true)
                .is_none()
        );

        // Missing local image is reported for hover error state, but not viewer-openable.
        let missing_pos = utf16_of("![Missing](images/missing.jpg)");
        let missing =
            find_media_link_at_position(source, missing_pos + 4, Some(&dir), Some(&dir), true)
                .expect("expected missing media info");
        assert_eq!(missing.kind, "image");
        assert!(missing.is_missing);
        assert!(!missing.can_preview);
        assert!(missing.file_url.is_empty());

        // Inline code is ignored.
        let code_pos = utf16_of("![InCode](images/hero.png)");
        assert!(find_media_link_at_position(source, code_pos + 3, Some(&dir), Some(&dir), true).is_none());

        // Viewer sequence contains all 4 previewable media links in order and indexes the clicked item.
        let (items, idx) = collect_document_media_sequence(source, clip.start, Some(&dir), Some(&dir));
        assert_eq!(items.len(), 4);
        assert_eq!(idx, 1);
        assert_eq!(items[0].file_name, "hero.png");
        assert_eq!(items[1].file_name, "demo.mp4");
        assert_eq!(items[2].file_name, "hero.png");
        assert_eq!(items[3].file_name, "banner.webp");

        let _ = std::fs::remove_dir_all(&dir);
    }
}
