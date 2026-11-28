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

                function refreshBold() {
                    if (!inputMethodComposing)
                        inspector.updateBold(textDocument, text, selectionStart, selectionEnd)
                }

                Component.onCompleted: Qt.callLater(refreshBold)
                onTextChanged: Qt.callLater(refreshBold)
                onCursorPositionChanged: Qt.callLater(refreshBold)
                onSelectionStartChanged: Qt.callLater(refreshBold)
                onSelectionEndChanged: Qt.callLater(refreshBold)
                onInputMethodComposingChanged: Qt.callLater(refreshBold)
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
