import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Notes.Editor

ApplicationWindow {
    width: 640
    height: 420
    visible: true
    title: qsTr("Markdown Editor Prototype")

    SpanInspector { id: inspector }

    ColumnLayout {
        anchors.fill: parent
        anchors.margins: 20
        spacing: 12

        Label {
            text: qsTr("Markdown source")
            font.bold: true
        }

        ScrollView {
            Layout.fillWidth: true
            Layout.fillHeight: true

            TextArea {
                id: editor
                Accessible.name: qsTr("Markdown source")
                focus: true
                selectByMouse: true
                textFormat: TextEdit.PlainText
                wrapMode: TextEdit.Wrap
                text: "📝 **Bold** and *italic* on the same line.\n\nTry ***collapse* headings** or a [link](https://example.com)."

                function refreshEmphasis() {
                    if (!inputMethodComposing)
                        inspector.updateEmphasis(textDocument, text, selectionStart, selectionEnd)
                }

                Component.onCompleted: Qt.callLater(refreshEmphasis)
                onTextChanged: Qt.callLater(refreshEmphasis)
                onCursorPositionChanged: Qt.callLater(refreshEmphasis)
                onSelectionStartChanged: Qt.callLater(refreshEmphasis)
                onSelectionEndChanged: Qt.callLater(refreshEmphasis)
                onInputMethodComposingChanged: Qt.callLater(refreshEmphasis)
            }
        }

        Label {
            Layout.fillWidth: true
            wrapMode: Text.WordWrap
            text: editor.inputMethodComposing ? qsTr("Composing text…")
                : qsTr("Active source ranges (UTF-8 bytes): %1").arg(
                    inspector.activeSpans(editor.text, editor.selectionStart, editor.selectionEnd))
        }
    }
}
