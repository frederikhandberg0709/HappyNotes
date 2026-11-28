import QtQuick
import QtQuick.Controls
import QtQuick.Dialogs as NativeDialogs
import QtQuick.Layouts
import Notes.Editor

ApplicationWindow {
    id: window
    width: 640
    height: 420
    visible: true
    title: (modified ? "*" : "") + (noteName || qsTr("Untitled"))
           + " — " + qsTr("Markdown Editor Prototype")

    property string noteName
    property bool modified: false
    property bool allowClose: false

    SpanInspector { id: inspector }
    LocalNote { id: note }

    function updateModified() {
        modified = note.isModified(editor.textDocument)
    }

    function openNote(url) {
        const result = note.openFile(url)
        if (result.error) {
            showFileError(qsTr("Could not open note"), result.error)
            return false
        }

        // Assigning identical text is a no-op and would keep the previous note's undo history.
        if (editor.text === result.source)
            editor.text = result.source.length ? "" : "\n"
        editor.text = result.source
        note.rememberSource(editor.textDocument)
        noteName = note.fileName()
        editor.cursorPosition = 0
        editor.deselect()
        editor.forceActiveFocus()
        updateModified()
        return true
    }

    function saveNote(url) {
        const error = url === undefined ? note.saveFile(editor.textDocument)
                                        : note.saveFileAs(url, editor.textDocument)
        if (error) {
            showFileError(qsTr("Could not save note"), error)
            return false
        }
        noteName = note.fileName()
        updateModified()
        return true
    }

    function requestSave(afterSave) {
        if (!noteName) {
            saveDialog.afterSave = afterSave
            saveDialog.open()
        } else if (saveNote() && afterSave) {
            afterSave()
        }
    }

    function confirmLeaving(proceed) {
        updateModified()
        if (modified) {
            unsavedDialog.proceed = proceed
            unsavedDialog.open()
        } else {
            proceed()
        }
    }

    function showFileError(heading, message) {
        errorDialog.title = heading
        errorDialog.text = message
        errorDialog.open()
    }

    Component.onCompleted: note.rememberSource(editor.textDocument)

    onClosing: function(event) {
        updateModified()
        if (!allowClose && modified) {
            event.accepted = false
            confirmLeaving(function() {
                allowClose = true
                Qt.callLater(function() { window.close() })
            })
        }
    }

    menuBar: MenuBar {
        Menu {
            title: qsTr("&File")

            Action {
                text: qsTr("&Open…")
                shortcut: StandardKey.Open
                onTriggered: window.confirmLeaving(function() { openDialog.open() })
            }
            Action {
                text: qsTr("&Save")
                shortcut: StandardKey.Save
                onTriggered: window.requestSave()
            }
            Action {
                text: qsTr("Save &As…")
                shortcut: StandardKey.SaveAs
                onTriggered: {
                    saveDialog.afterSave = null
                    saveDialog.open()
                }
            }
        }
    }

    NativeDialogs.FileDialog {
        id: openDialog
        title: qsTr("Open Markdown File")
        nameFilters: [qsTr("Markdown files (*.md *.markdown)"), qsTr("All files (*)")]
        onAccepted: {
            if (window.openNote(selectedFile))
                saveDialog.currentFolder = currentFolder
        }
    }

    NativeDialogs.FileDialog {
        id: saveDialog
        property var afterSave

        title: qsTr("Save Markdown File")
        fileMode: NativeDialogs.FileDialog.SaveFile
        nameFilters: [qsTr("Markdown files (*.md *.markdown)"), qsTr("All files (*)")]
        defaultSuffix: "md"
        onRejected: afterSave = null
        onAccepted: {
            const proceed = afterSave
            afterSave = null
            if (window.saveNote(selectedFile)) {
                openDialog.currentFolder = currentFolder
                if (proceed)
                    proceed()
            }
        }
    }

    Dialog {
        id: unsavedDialog
        property var proceed

        anchors.centerIn: Overlay.overlay
        title: qsTr("Save changes?")
        modal: true
        standardButtons: Dialog.Save | Dialog.Discard | Dialog.Cancel
        closePolicy: Popup.CloseOnEscape

        Label { text: qsTr("This note has unsaved changes.") }

        onAccepted: Qt.callLater(window.requestSave, proceed)
        onDiscarded: {
            close()
            Qt.callLater(proceed)
        }
    }

    NativeDialogs.MessageDialog {
        id: errorDialog
        buttons: NativeDialogs.MessageDialog.Ok
    }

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
                onTextChanged: {
                    Qt.callLater(refreshMarkdown)
                    Qt.callLater(window.updateModified)
                }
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
