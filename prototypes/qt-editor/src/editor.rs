use std::ops::Range;

use cxx_qt_lib::{QColor, QMap, QMapPair_QString_QVariant, QString, QVariant};
use notes_core::{
    cut_paragraph, document_spans, insert_new_line, toggle_inline_format, InlineFormat, InlineKind,
    LineInsertPosition, TextEdit,
};

type VariantMap = QMap<QMapPair_QString_QVariant>;

#[cxx_qt::bridge]
mod ffi {
    #[derive(Debug, PartialEq, Eq)]
    struct HeadingFormat {
        start: i32,
        end: i32,
        level: u8,
    }

    struct FormattingRanges<'a> {
        headings: &'a [HeadingFormat],
        bold: &'a [i32],
        italic: &'a [i32],
        highlight: &'a [i32],
        strikethrough: &'a [i32],
        links: &'a [i32],
        revealed: &'a [i32],
        hidden: &'a [i32],
    }

    unsafe extern "C++" {
        include!("cxx-qt-lib/qcolor.h");
        type QColor = cxx_qt_lib::QColor;
        include!("cxx-qt-lib/qstring.h");
        type QString = cxx_qt_lib::QString;
        include!("cxx-qt-lib/qvariant.h");
        type QVariant = cxx_qt_lib::QVariant;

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
        #[cxx_name = "visualLineStart"]
        fn visual_line_start(document: &QVariant, position: i32) -> i32;

        #[cxx_name = "applyMarkdownFormatting"]
        fn apply_markdown_formatting(
            document: &QVariant,
            ranges: &FormattingRanges,
            marker_color: &QColor,
            link_color: &QColor,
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
        #[cxx_name = "headingTapPosition"]
        fn heading_tap_position(
            self: &SpanInspector,
            source: &QString,
            position: i32,
            previous_start: i32,
            previous_end: i32,
        ) -> i32;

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
        #[cxx_name = "cutParagraph"]
        fn cut_paragraph(self: &SpanInspector, document: &QVariant, position: i32) -> QVariant;

        #[qinvokable]
        #[cxx_name = "updateMarkdown"]
        fn update_markdown(
            self: &SpanInspector,
            document: &QVariant,
            source: &QString,
            start: i32,
            end: i32,
            marker_color: &QColor,
            link_color: &QColor,
        );
    }
}

#[derive(Default)]
pub struct SpanInspectorRust;

impl ffi::SpanInspector {
    fn visual_line_start(&self, document: &QVariant, position: i32) -> i32 {
        ffi::visual_line_start(document, position)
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

    fn update_markdown(
        &self,
        document: &QVariant,
        source: &QString,
        start: i32,
        end: i32,
        marker_color: &QColor,
        link_color: &QColor,
    ) {
        let source = String::from(source);
        let ranges = markdown_formatting(&source, start, end);
        ffi::apply_markdown_formatting(
            document,
            &ffi::FormattingRanges {
                headings: &ranges.headings,
                bold: &ranges.bold,
                italic: &ranges.italic,
                highlight: &ranges.highlight,
                strikethrough: &ranges.strikethrough,
                links: &ranges.links,
                revealed: &ranges.revealed,
                hidden: &ranges.hidden,
            },
            marker_color,
            link_color,
        );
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
        let mut active: Vec<_> = headings.chain(inlines).collect();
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

#[derive(Default)]
struct MarkdownFormatting {
    headings: Vec<ffi::HeadingFormat>,
    bold: Vec<i32>,
    italic: Vec<i32>,
    highlight: Vec<i32>,
    strikethrough: Vec<i32>,
    links: Vec<i32>,
    revealed: Vec<i32>,
    hidden: Vec<i32>,
}

impl MarkdownFormatting {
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

/// Format Qt's original source buffer in place, so displayed and source
/// positions use the same UTF-16 coordinates even for hidden markers.
fn markdown_formatting(source: &str, start: i32, end: i32) -> MarkdownFormatting {
    let selection = byte_offset(source, start)
        .zip(byte_offset(source, end))
        .map(|(start, end)| start..end);
    let mut ranges = MarkdownFormatting::default();
    let position = |byte| source[..byte].encode_utf16().count() as i32;
    let qt_range = |range: Range<usize>| position(range.start)..position(range.end);
    let spans = document_spans(source);

    for heading in spans.headings {
        let visible = selection
            .as_ref()
            .is_none_or(|selection| heading.is_active(selection));
        let range = qt_range(heading.source);
        ranges.headings.push(ffi::HeadingFormat {
            start: range.start,
            end: range.end,
            level: heading.level,
        });
        ranges.add_markers(visible, heading.markers.into_iter().map(qt_range));
    }

    for span in spans.inlines {
        let style = match span.kind {
            InlineKind::Bold => &mut ranges.bold,
            InlineKind::Italic => &mut ranges.italic,
            InlineKind::Highlight => &mut ranges.highlight,
            InlineKind::Strikethrough => &mut ranges.strikethrough,
            InlineKind::Link => continue,
        };
        let Some([opening, closing]) = span.emphasis_markers() else {
            continue;
        };
        style.extend([position(opening.end), position(closing.start)]);
        let visible = selection
            .as_ref()
            .is_none_or(|selection| span.is_active(selection));
        ranges.add_markers(visible, [opening, closing].into_iter().map(qt_range));
    }

    for link in spans.links {
        let visible = selection
            .as_ref()
            .is_none_or(|selection| link.is_active(selection));
        let styled_range = if visible {
            ranges.add_markers(true, link.delimiters().map(qt_range));
            link.editable_url()
        } else {
            ranges.add_markers(false, link.markers().into_iter().map(qt_range));
            Some(link.label)
        };
        if let Some(styled_range) = styled_range.map(qt_range) {
            ranges.links.extend([styled_range.start, styled_range.end]);
        }
    }
    ranges
}

fn heading_tap_position(source: &str, position: i32, previous: Range<i32>) -> i32 {
    let Some(byte) = byte_offset(source, position) else {
        return position;
    };
    let previous_selection = byte_offset(source, previous.start)
        .zip(byte_offset(source, previous.end))
        .map(|(start, end)| start..end);
    for heading in document_spans(source).headings {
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
    use super::{
        byte_offset, cut_paragraph_utf16, heading_tap_position, insert_line_utf16,
        markdown_formatting, toggle_format_utf16, Utf16TextEdit,
    };
    use notes_core::{InlineFormat, LineInsertPosition};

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
                level: 2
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
        // "📝 " is 3 UTF-16 code units; "cafe\u{301}" is 5 UTF-16 code units (3..8).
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

        // Reversed selection normalizes cleanly and unwraps italic with emoji prefix.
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

        // Surrogate midpoint is rejected.
        assert_eq!(toggle_format_utf16(source, 1, 1, InlineFormat::Bold), None);
    }

    #[test]
    fn converts_insert_line_edits_to_utf16_positions() {
        // Line 1: "📝 cafe\u{301}" (8 UTF-16 code units: 2 + 1 + 5), '\n' at 8.
        // Line 2: "second" (9..15), '\n' at 15.
        // Line 3: "📝 end" (16..22).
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

        // Reversed multi-line selection normalizes and places caret on the inserted line.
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

        // Surrogate midpoint is rejected.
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
        // Line 1: "📝 cafe\u{301}" (0..8), '\n' at 8.
        // Line 2: "second" (9..15), '\n' at 15.
        // Line 3: "📝 end" (16..22).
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

        // Surrogate midpoint and empty document are rejected.
        assert_eq!(cut_paragraph_utf16(source, 1), None);
        assert_eq!(cut_paragraph_utf16(source, 17), None);
        assert_eq!(cut_paragraph_utf16("", 0), None);
    }
}
