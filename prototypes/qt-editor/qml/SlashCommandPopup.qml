pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Templates as T

DropdownMenu {
    id: popup

    required property T.TextArea textEditor
    required property Flickable viewport
    required property bool available
    property int triggerPosition: -1
    property string query: ""
    signal commandSelected(string command, int start, int end)

    readonly property var commands: [
        { id: "h1", icon: "heading-1", name: qsTr("Heading 1"), syntax: "#", aliases: "h1" },
        { id: "h2", icon: "heading-2", name: qsTr("Heading 2"), syntax: "##", aliases: "h2" },
        { id: "h3", icon: "heading-3", name: qsTr("Heading 3"), syntax: "###", aliases: "h3" },
        { id: "bullet", icon: "list", name: qsTr("Bullet List"), syntax: "-", aliases: "bulleted unordered" },
        { id: "numbered", icon: "list-ordered", name: qsTr("Numbered List"), syntax: "1.", aliases: "ordered ol" },
        { id: "task", icon: "list-todo", name: qsTr("Checklist"), syntax: "- [ ]", aliases: "task todo check box" },
        { id: "quote", icon: "text-quote", name: qsTr("Blockquote"), syntax: ">", aliases: "quote" },
        { id: "code", icon: "code-xml", name: qsTr("Code Block"), syntax: "```", aliases: "fence" },
        { id: "divider", icon: "minus", name: qsTr("Divider"), syntax: "---", aliases: "horizontal rule hr" },
        { id: "callout", icon: "info", name: qsTr("Callout"), syntax: "> [!NOTE]", aliases: "note alert admonition" },
        { id: "table", icon: "table", name: qsTr("Table"), syntax: "| |", aliases: "grid" },
        { id: "image", icon: "image-play", name: qsTr("Image / Video"), syntax: "![]()", aliases: "img picture photo media movie clip" },
        { id: "link", icon: "link", name: qsTr("Link"), syntax: "[]()", aliases: "url hyperlink" },
        { id: "note", icon: "file-text", name: qsTr("Link to Note"), syntax: "[[", aliases: "note page file wiki internal" }
    ]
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
    iconWidth: 24
    emptyText: qsTr("No matching commands")
    entries: filteredCommands(query)
    width: parent ? Math.max(1, Math.min(216, parent.width - 2 * edgeMargin)) : 216
    height: Math.max(0, Math.min(computedHeight, opensAbove ? roomAbove : roomBelow))
    x: parent ? Math.max(edgeMargin, Math.min(caret.x, parent.width - width - edgeMargin)) : 0
    y: opensAbove ? caret.y - height - 4 : caret.y + caret.height + 4

    onAboutToHide: triggerPosition = -1
    onAvailableChanged: if (!available) dismiss()
    onEntrySelected: function(entry) { choose(entry.id) }

    function filteredCommands(value) {
        const search = value.trim().toLowerCase()
        return commands.filter(command => command.name.toLowerCase().includes(search)
            || command.aliases.includes(search) || command.syntax.includes(search))
    }

    function startAfterTyping(position) {
        if (!available)
            return
        triggerPosition = position
        if (updateQuery()) {
            resetHighlight()
            open()
        }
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
        if (!available || end <= triggerPosition || textEditor.selectionStart !== textEditor.selectionEnd
                || source.charAt(triggerPosition) !== "/"
                || (triggerPosition > 0 && !/[ \n]/.test(source.charAt(triggerPosition - 1)))) {
            dismiss()
            return false
        }
        const nextQuery = source.slice(triggerPosition + 1, end)
        if (/[/]|[^\S ]/.test(nextQuery)) {
            dismiss()
            return false
        }
        query = nextQuery
        return true
    }

    function choose(commandId) {
        if (!updateQuery() || !entries.some(command => command.id === commandId))
            return
        const start = triggerPosition
        const end = textEditor.cursorPosition
        dismiss()
        commandSelected(commandId, start, end)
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
            if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter || event.key === Qt.Key_Tab
                    || (event.key === Qt.Key_Space && entries.length === 0))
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
