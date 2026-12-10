pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Templates as T
import Notes.Editor

// Suggests Markdown notes after `[[` and reports the chosen note so the editor can link it.
DropdownMenu {
    id: popup

    required property T.TextArea textEditor
    required property Flickable viewport
    required property bool available
    // Folder to index: the workspace, or the note's own folder outside a workspace.
    property string searchDirectory: ""
    // The note being edited, left out of the suggestions.
    property string noteUrl: ""
    property int triggerPosition: -1
    property string query: ""
    signal noteSelected(string url, string label, int start, int end)

    readonly property int resultLimit: 50
    readonly property int edgeMargin: 8
    readonly property rect caret: parent && (visible || triggerPosition >= 0)
        ? viewport.mapToItem(parent, Qt.rect(
            textEditor.x + textEditor.cursorRectangle.x - viewport.contentX,
            textEditor.y + textEditor.cursorRectangle.y - viewport.contentY,
            textEditor.cursorRectangle.width, textEditor.cursorRectangle.height))
        : Qt.rect(0, 0, 0, 0)
    readonly property real roomBelow: parent ? parent.height - caret.y - caret.height - edgeMargin - 4 : 0
    readonly property real roomAbove: caret.y - edgeMargin - 4
    readonly property bool opensAbove: computedHeight > roomBelow && roomAbove > roomBelow

    showIcons: true
    iconWidth: 20
    emptyText: qsTr("No matching notes")
    width: parent ? Math.max(1, Math.min(320, parent.width - 2 * edgeMargin)) : 320
    height: Math.max(0, Math.min(computedHeight, opensAbove ? roomAbove : roomBelow))
    x: parent ? Math.max(edgeMargin, Math.min(caret.x, parent.width - width - edgeMargin)) : 0
    y: opensAbove ? caret.y - height - 4 : caret.y + caret.height + 4

    onAboutToHide: triggerPosition = -1
    onAvailableChanged: if (!available) dismiss()
    onEntrySelected: function(entry) { choose(entry) }
    onQueryChanged: if (triggerPosition >= 0) refreshEntries()

    QuickOpenController { id: noteIndex }

    function refreshEntries() {
        const response = noteIndex.searchKind(query, "markdown", noteUrl, resultLimit)
        const items = response && response.items ? response.items : []
        entries = items.map(item => ({
            id: item.url,
            icon: "file-text",
            name: item.baseName + item.visibleExtension,
            baseName: item.baseName,
            visibleExtension: item.visibleExtension,
            detail: item.relativeDir
        }))
    }

    // `position` is the first `[` of the trigger, which the editor has already inserted.
    function startAfterTyping(position) {
        if (!available)
            return
        triggerPosition = position
        if (!updateQuery())
            return
        noteIndex.refreshDirectoryIndex(searchDirectory)
        refreshEntries()
        resetHighlight()
        open()
    }

    function dismiss() {
        triggerPosition = -1
        close()
    }

    function updateQuery() {
        if (triggerPosition < 0)
            return false
        const end = textEditor.cursorPosition
        const source = textEditor.text
        if (!available || end < triggerPosition + 2 || textEditor.selectionStart !== textEditor.selectionEnd
                || source.slice(triggerPosition, triggerPosition + 2) !== "[[") {
            dismiss()
            return false
        }
        const nextQuery = source.slice(triggerPosition + 2, end)
        if (/[\]\n\r\t]/.test(nextQuery)) {
            dismiss()
            return false
        }
        query = nextQuery
        return true
    }

    function choose(entry) {
        if (!entry || !updateQuery())
            return
        const start = triggerPosition
        const end = textEditor.cursorPosition
        dismiss()
        noteSelected(entry.id, entry.baseName, start, end)
    }

    function handleKey(event, modifiers) {
        if (!updateQuery())
            return false
        if (modifiers === Qt.NoModifier) {
            if (event.key === Qt.Key_Escape) {
                dismiss()
                return true
            }
            if (handleNavigationKey(event.key))
                return true
            if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter || event.key === Qt.Key_Tab)
                dismiss()
        }
        if (event.key === Qt.Key_Left || event.key === Qt.Key_Right || event.key === Qt.Key_Up
                || event.key === Qt.Key_Down || event.key === Qt.Key_Home || event.key === Qt.Key_End
                || event.key === Qt.Key_PageUp || event.key === Qt.Key_PageDown)
            dismiss()
        return false
    }

    Connections {
        target: popup.textEditor
        enabled: popup.triggerPosition >= 0
        function onTextChanged() { Qt.callLater(popup.updateQuery) }
        function onCursorPositionChanged() { Qt.callLater(popup.updateQuery) }
        function onSelectionStartChanged() { Qt.callLater(popup.updateQuery) }
        function onSelectionEndChanged() { Qt.callLater(popup.updateQuery) }
    }
}
