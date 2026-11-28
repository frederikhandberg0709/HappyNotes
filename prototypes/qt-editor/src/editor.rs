use cxx_qt_lib::{QString, QVariant};
use notes_core::{inline_spans, InlineKind};

#[cxx_qt::bridge]
mod ffi {
    unsafe extern "C++" {
        include!("cxx-qt-lib/qstring.h");
        type QString = cxx_qt_lib::QString;
        include!("cxx-qt-lib/qvariant.h");
        type QVariant = cxx_qt_lib::QVariant;

        include!("bold_highlighter.h");
        #[cxx_name = "applyBoldFormatting"]
        fn apply_bold_formatting(document: &QVariant, bold: &[i32], hidden: &[i32]);
    }

    extern "RustQt" {
        #[qobject]
        #[qml_element]
        type SpanInspector = super::SpanInspectorRust;

        #[qinvokable]
        #[cxx_name = "activeSpans"]
        fn active_spans(self: &SpanInspector, source: &QString, start: i32, end: i32) -> QString;

        #[qinvokable]
        #[cxx_name = "updateBold"]
        fn update_bold(
            self: &SpanInspector,
            document: &QVariant,
            source: &QString,
            start: i32,
            end: i32,
        );
    }
}

#[derive(Default)]
pub struct SpanInspectorRust;

impl ffi::SpanInspector {
    fn update_bold(&self, document: &QVariant, source: &QString, start: i32, end: i32) {
        let source = String::from(source);
        let (bold, hidden) = bold_formatting(&source, start, end);
        ffi::apply_bold_formatting(document, &bold, &hidden);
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

/// Format Qt's original source buffer in place, so displayed and source
/// positions use the same UTF-16 coordinates even for hidden markers.
fn bold_formatting(source: &str, start: i32, end: i32) -> (Vec<i32>, Vec<i32>) {
    let selection = byte_offset(source, start).zip(byte_offset(source, end));
    let mut bold = Vec::new();
    let mut hidden = Vec::new();
    let position = |byte| source[..byte].encode_utf16().count() as i32;

    for span in inline_spans(source) {
        let Some([opening, closing]) = span.bold_markers() else {
            continue;
        };
        bold.extend([position(opening.end), position(closing.start)]);
        if selection.is_some_and(|(start, end)| !span.is_active(&(start..end))) {
            hidden.extend([
                position(opening.start),
                position(opening.end),
                position(closing.start),
                position(closing.end),
            ]);
        }
    }
    (bold, hidden)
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
    use super::{bold_formatting, byte_offset};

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
        let bold = vec![5, 8, 17, 20];
        assert_eq!(
            bold_formatting(source, 0, 0),
            (bold.clone(), vec![3, 5, 8, 10, 15, 17, 20, 22])
        );
        assert_eq!(
            bold_formatting(source, 6, 6),
            (bold.clone(), vec![15, 17, 20, 22])
        );
        assert_eq!(bold_formatting(source, 6, 18), (bold, vec![]));
    }
}
