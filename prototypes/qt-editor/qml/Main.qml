import QtQuick
import QtQuick.Controls
import QtQuick.Dialogs as NativeDialogs
import QtQuick.Layouts
import Notes.Editor

ApplicationWindow {
    id: window
    width: 820
    height: 420
    visible: true
    title: (modified ? "*" : "") + (noteName || qsTr("Untitled"))
           + " — " + qsTr("Markdown Editor Prototype")

    property string noteName
    property string noteUrl
    property url workspaceFolder
    property var workspace: null
    property bool modified: false
    property bool allowClose: false

    SpanInspector { id: inspector }
    LocalNote { id: note }

    function updateModified() {
        modified = note.isModified(editor.textDocument)
    }

    function refreshFolder(url) {
        const result = note.listFolder(url)
        if (result.error) {
            showFileError(qsTr("Could not read folder"), result.error)
            return false
        }
        workspace = result
        return true
    }

    function openFolder(url) {
        if (!refreshFolder(url))
            return

        workspaceFolder = url
        openDialog.currentFolder = url
        saveDialog.currentFolder = url
        noteSidebar.focusNotes()
    }

    function requestOpenNote(url) {
        if (noteUrl === url) {
            editor.forceActiveFocus()
            return
        }
        confirmLeaving(function() { openNote(url) })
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
        noteUrl = note.fileUrl()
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
        noteUrl = note.fileUrl()
        updateModified()
        if (url !== undefined && workspace)
            refreshFolder(workspaceFolder)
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

    function canFormatEditor() {
        return !editor.readOnly && !editor.inputMethodComposing
               && !unsavedDialog.opened && !noteSidebar.activeFocus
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
                text: qsTr("Open &Folder…")
                shortcut: "Ctrl+Shift+O"
                onTriggered: folderDialog.open()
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
        Menu {
            title: qsTr("F&ormat")

            Action {
                text: qsTr("&Bold")
                shortcut: StandardKey.Bold
                enabled: window.canFormatEditor()
                onTriggered: editor.toggleBold()
            }
            Action {
                text: qsTr("&Italic")
                shortcut: StandardKey.Italic
                enabled: window.canFormatEditor()
                onTriggered: editor.toggleItalic()
            }
        }
    }

    NativeDialogs.FolderDialog {
        id: folderDialog
        title: qsTr("Open Notes Folder")
        onAccepted: window.openFolder(selectedFolder)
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

    NoteSidebar {
        id: noteSidebar
        anchors.left: parent.left
        anchors.top: parent.top
        anchors.bottom: parent.bottom
        width: visible ? Math.min(220, window.width * 0.36) : 0
        visible: window.workspace !== null
        folderName: window.workspace ? window.workspace.name : ""
        notes: window.workspace ? window.workspace.notes : []
        activeNote: window.noteUrl
        onNoteRequested: url => window.requestOpenNote(url)
    }

    Rectangle {
        id: sidebarDivider
        anchors.left: noteSidebar.right
        anchors.top: parent.top
        anchors.bottom: parent.bottom
        width: noteSidebar.visible ? 1 : 0
        color: window.palette.mid
    }

    ColumnLayout {
        anchors.left: sidebarDivider.right
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.bottom: parent.bottom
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
                property int formattedSelectionStart: -1
                property int formattedSelectionEnd: -1

                Accessible.name: qsTr("Markdown source")
                focus: true
                selectByMouse: true
                textFormat: TextEdit.PlainText
                wrapMode: TextEdit.Wrap
                text: "# Markdown headings\n\n## With *inline styles*\n\n📝 **Bold** and *italic* on the same line.\n\nTry ==highlight==, ~~strikethrough~~, or ==~~both~~==.\n\nTry a [link](https://example.com), <https://example.com>, or www.example.com."

                TapHandler {
                    id: editorTap
                    acceptedModifiers: Qt.NoModifier
                    onSingleTapped: Qt.callLater(editor.adjustHeadingTap, editor.formattedSelectionStart,
                                                editor.formattedSelectionEnd)
                    onPressedChanged: {
                        if (!pressed)
                            Qt.callLater(editor.refreshMarkdown)
                    }
                }

                function adjustHeadingTap(previousStart, previousEnd) {
                    if (activeFocus && !inputMethodComposing && selectionStart === selectionEnd) {
                        const position = inspector.headingTapPosition(text, cursorPosition, previousStart, previousEnd)
                        if (position !== cursorPosition)
                            cursorPosition = position
                    }
                }

                function applyTextEdit(run) {
                    if (readOnly || inputMethodComposing)
                        return

                    const cursorAtStart = selectionStart !== selectionEnd && cursorPosition === selectionStart
                    const result = run()
                    if (!result || result.start === undefined || result.end === undefined)
                        return

                    if (result.start === result.end) {
                        deselect()
                        cursorPosition = result.start
                    } else if (cursorAtStart) {
                        select(result.end, result.start)
                    } else {
                        select(result.start, result.end)
                    }
                    forceActiveFocus()
                    Qt.callLater(refreshMarkdown)
                }

                function toggleBold() {
                    applyTextEdit(() => inspector.toggleBold(textDocument, selectionStart, selectionEnd))
                }

                function toggleItalic() {
                    applyTextEdit(() => inspector.toggleItalic(textDocument, selectionStart, selectionEnd))
                }

                function insertLineBelow() {
                    applyTextEdit(() => inspector.insertLineBelow(textDocument, selectionStart, selectionEnd))
                }

                function insertLineAbove() {
                    applyTextEdit(() => inspector.insertLineAbove(textDocument, selectionStart, selectionEnd))
                }

                function cutParagraph() {
                    applyTextEdit(() => inspector.cutParagraph(textDocument, cursorPosition))
                }

                Keys.onPressed: function(event) {
                    if (readOnly || inputMethodComposing)
                        return

                    if (event.matches(StandardKey.Cut) && selectionStart === selectionEnd) {
                        event.accepted = true
                        cutParagraph()
                        return
                    }

                    // Qt maps the macOS Command key to ControlModifier.
                    const modifiers = event.modifiers & ~Qt.KeypadModifier
                    if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                        if (modifiers === Qt.ControlModifier) {
                            event.accepted = true
                            insertLineBelow()
                            return
                        }
                        if (modifiers === (Qt.ControlModifier | Qt.ShiftModifier)) {
                            event.accepted = true
                            insertLineAbove()
                            return
                        }
                    }

                    if (Qt.platform.os !== "osx" || event.key !== Qt.Key_Backspace
                            || event.modifiers !== Qt.ControlModifier)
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
                    // Keep the layout used for hit testing until the tap finishes.
                    if (editorTap.pressed || inputMethodComposing)
                        return

                    formattedSelectionStart = selectionStart
                    formattedSelectionEnd = selectionEnd
                    inspector.updateMarkdown(textDocument, text, formattedSelectionStart, formattedSelectionEnd,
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
