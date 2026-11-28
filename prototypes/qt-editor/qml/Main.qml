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

                // TODO: Use the user's Markdown delimiter color when editor settings are available.
                // Fall back to the theme's muted text color when no preference is set.
                property color markdownMarkerColor: placeholderTextColor
                readonly property color markdownLinkColor: palette.link

                Accessible.name: qsTr("Markdown source")
                focus: true
                selectByMouse: true
                textFormat: TextEdit.PlainText
                wrapMode: TextEdit.Wrap
                text: "# Markdown headings\n\n## With *inline styles*\n\n📝 **Bold** and *italic* on the same line.\n\nTry ==highlight==, ~~strikethrough~~, or ==~~both~~==.\n\nTry a [link](https://example.com), <https://example.com>, or www.example.com."

                Keys.onPressed: function(event) {
                    // Qt maps the macOS Command key to ControlModifier.
                    if (Qt.platform.os !== "osx" || event.key !== Qt.Key_Backspace
                            || event.modifiers !== Qt.ControlModifier || readOnly || inputMethodComposing)
                        return

                    event.accepted = true
                    if (selectionStart !== selectionEnd) {
                        remove(selectionStart, selectionEnd)
                        return
                    }

                    const start = inspector.visualLineStart(textDocument, cursorPosition)
                    if (start < cursorPosition)
                        remove(start, cursorPosition)
                }

                function refreshMarkdown() {
                    if (!inputMethodComposing)
                        inspector.updateMarkdown(textDocument, text, selectionStart, selectionEnd,
                                                 markdownMarkerColor, markdownLinkColor)
                }

                Component.onCompleted: Qt.callLater(refreshMarkdown)
                onTextChanged: Qt.callLater(refreshMarkdown)
                onCursorPositionChanged: Qt.callLater(refreshMarkdown)
                onSelectionStartChanged: Qt.callLater(refreshMarkdown)
                onSelectionEndChanged: Qt.callLater(refreshMarkdown)
                onMarkdownMarkerColorChanged: Qt.callLater(refreshMarkdown)
                onMarkdownLinkColorChanged: Qt.callLater(refreshMarkdown)
                onFontChanged: Qt.callLater(refreshMarkdown)
                onInputMethodComposingChanged: Qt.callLater(refreshMarkdown)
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
