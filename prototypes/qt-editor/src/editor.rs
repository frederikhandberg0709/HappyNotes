use cxx_qt_lib::{QColor, QString, QVariant};
use notes_core::{inline_spans, InlineKind};

#[cxx_qt::bridge]
mod ffi {
    unsafe extern "C++" {
        include!("cxx-qt-lib/qcolor.h");
        type QColor = cxx_qt_lib::QColor;
        include!("cxx-qt-lib/qstring.h");
        type QString = cxx_qt_lib::QString;
        include!("cxx-qt-lib/qvariant.h");
        type QVariant = cxx_qt_lib::QVariant;

        include!("editor_document.h");
        #[cxx_name = "visualLineStart"]
        fn visual_line_start(document: &QVariant, position: i32) -> i32;

        #[cxx_name = "applyEmphasisFormatting"]
        #[allow(clippy::too_many_arguments)]
        fn apply_emphasis_formatting(
            document: &QVariant,
            bold: &[i32],
            italic: &[i32],
            highlight: &[i32],
            strikethrough: &[i32],
            revealed: &[i32],
            hidden: &[i32],
            marker_color: &QColor,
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
        #[cxx_name = "updateEmphasis"]
        fn update_emphasis(
            self: &SpanInspector,
            document: &QVariant,
            source: &QString,
            start: i32,
            end: i32,
            marker_color: &QColor,
        );
    }
}

#[derive(Default)]
pub struct SpanInspectorRust;

impl ffi::SpanInspector {
    fn visual_line_start(&self, document: &QVariant, position: i32) -> i32 {
        ffi::visual_line_start(document, position)
    }

    fn update_emphasis(
        &self,
        document: &QVariant,
        source: &QString,
        start: i32,
        end: i32,
        marker_color: &QColor,
    ) {
        let source = String::from(source);
        let ranges = emphasis_formatting(&source, start, end);
        ffi::apply_emphasis_formatting(
            document,
            &ranges.bold,
            &ranges.italic,
            &ranges.highlight,
            &ranges.strikethrough,
            &ranges.revealed,
            &ranges.hidden,
            marker_color,
        );
    }

    fn active_spans(&self, source: &QString, start: i32, end: i32) -> QString {
        let source = String::from(source);
        let (Some(start), Some(end)) = (byte_offset(&source, start), byte_offset(&source, end))
        else {
            return QString::from("Selection is outside text boundaries");
        };
        let selection = start..end;
        let active: Vec<_> = inline_spans(&source)
            .filter(|span| span.is_active(&selection))
            .map(|span| {
                let kind = match span.kind {
                    InlineKind::Bold => "Bold",
                    InlineKind::Italic => "Italic",
                    InlineKind::Highlight => "Highlight",
                    InlineKind::Strikethrough => "Strikethrough",
                    InlineKind::Link => "Link",
                };
                format!("{kind} ({}–{})", span.source.start, span.source.end)
            })
            .collect();
        if active.is_empty() {
            QString::from("No active spans")
        } else {
            QString::from(&active.join(" · "))
        }
    }
}

#[derive(Default)]
struct EmphasisFormatting {
    bold: Vec<i32>,
    italic: Vec<i32>,
    highlight: Vec<i32>,
    strikethrough: Vec<i32>,
    revealed: Vec<i32>,
    hidden: Vec<i32>,
}

/// Format Qt's original source buffer in place, so displayed and source
/// positions use the same UTF-16 coordinates even for hidden markers.
fn emphasis_formatting(source: &str, start: i32, end: i32) -> EmphasisFormatting {
    let selection = byte_offset(source, start).zip(byte_offset(source, end));
    let mut ranges = EmphasisFormatting::default();
    let position = |byte| source[..byte].encode_utf16().count() as i32;

    for span in inline_spans(source) {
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
        let markers = if selection.is_some_and(|(start, end)| !span.is_active(&(start..end))) {
            &mut ranges.hidden
        } else {
            &mut ranges.revealed
        };
        markers.extend([
            position(opening.start),
            position(opening.end),
            position(closing.start),
            position(closing.end),
        ]);
    }
    ranges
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
    use super::{byte_offset, emphasis_formatting};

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
        let inactive = emphasis_formatting(source, 0, 0);
        assert_eq!(inactive.bold, [5, 8, 17, 20]);
        assert!(inactive.italic.is_empty());
        assert_eq!(inactive.hidden, [3, 5, 8, 10, 15, 17, 20, 22]);
        let active = emphasis_formatting(source, 6, 6);
        assert_eq!(active.bold, inactive.bold);
        assert_eq!(active.revealed, [3, 5, 8, 10]);
        assert_eq!(active.hidden, [15, 17, 20, 22]);
        assert!(emphasis_formatting(source, 6, 18).hidden.is_empty());
    }

    #[test]
    fn reveals_nested_emphasis_independently() {
        let source = "📝 ***one* two** and _three_";
        let inactive = emphasis_formatting(source, 0, 0);
        assert_eq!(inactive.bold, [5, 14]);
        assert_eq!(inactive.italic, [6, 9, 22, 27]);
        assert!(inactive.revealed.is_empty());
        assert_eq!(inactive.hidden, [3, 5, 14, 16, 5, 6, 9, 10, 21, 22, 27, 28]);
        assert_eq!(
            emphasis_formatting(source, 11, 11).hidden,
            [5, 6, 9, 10, 21, 22, 27, 28]
        );
        let nested_active = emphasis_formatting(source, 7, 7);
        assert_eq!(nested_active.hidden, [21, 22, 27, 28]);
        assert_eq!(nested_active.revealed, [3, 5, 14, 16, 5, 6, 9, 10]);
        assert!(emphasis_formatting(source, 7, 23).hidden.is_empty());
    }

    #[test]
    fn reveals_highlight_and_strikethrough_markers_without_removing_styles() {
        let source = "📝 ==one ~~two~~== and ~~three~~";
        let inactive = emphasis_formatting(source, 0, 0);
        assert_eq!(inactive.highlight, [5, 16]);
        assert_eq!(inactive.strikethrough, [11, 14, 25, 30]);
        assert_eq!(
            inactive.hidden,
            [3, 5, 16, 18, 9, 11, 14, 16, 23, 25, 30, 32]
        );

        let outer_active = emphasis_formatting(source, 6, 6);
        assert_eq!(outer_active.hidden, [9, 11, 14, 16, 23, 25, 30, 32]);
        assert_eq!(outer_active.revealed, [3, 5, 16, 18]);

        let nested_active = emphasis_formatting(source, 12, 12);
        assert_eq!(nested_active.highlight, inactive.highlight);
        assert_eq!(nested_active.strikethrough, inactive.strikethrough);
        assert_eq!(nested_active.hidden, [23, 25, 30, 32]);
        assert_eq!(nested_active.revealed, [3, 5, 16, 18, 9, 11, 14, 16]);
        assert!(emphasis_formatting(source, 12, 26).hidden.is_empty());
    }
}
