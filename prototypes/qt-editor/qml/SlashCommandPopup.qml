pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Templates as T

T.Popup {
    id: popup

    required property T.TextArea textEditor
    required property Flickable viewport
    required property bool available
    property int triggerPosition: -1
    property string query: ""
    signal commandSelected(string command, int start, int end)

    readonly property var commands: [
        { id: "h1", title: qsTr("Heading 1"), syntax: "#", aliases: "h1" },
        { id: "h2", title: qsTr("Heading 2"), syntax: "##", aliases: "h2" },
        { id: "h3", title: qsTr("Heading 3"), syntax: "###", aliases: "h3" },
        { id: "bullet", title: qsTr("Bullet List"), syntax: "-", aliases: "bulleted unordered" },
        { id: "numbered", title: qsTr("Numbered List"), syntax: "1.", aliases: "ordered ol" },
        { id: "task", title: qsTr("Checklist"), syntax: "- [ ]", aliases: "task todo check box" },
        { id: "quote", title: qsTr("Blockquote"), syntax: ">", aliases: "quote" },
        { id: "code", title: qsTr("Code Block"), syntax: "```", aliases: "fence" },
        { id: "divider", title: qsTr("Divider"), syntax: "---", aliases: "horizontal rule hr" },
        { id: "callout", title: qsTr("Callout"), syntax: "> [!NOTE]", aliases: "note alert admonition" },
        { id: "table", title: qsTr("Table"), syntax: "| |", aliases: "grid" },
        { id: "image", title: qsTr("Image"), syntax: "![]()", aliases: "img picture photo" },
        { id: "link", title: qsTr("Link"), syntax: "[]()", aliases: "url hyperlink" }
    ]
    readonly property var matches: filteredCommands(query)
    readonly property int rowHeight: 30
    readonly property int edgeMargin: 8
    readonly property rect caret: parent && visible
        ? viewport.mapToItem(parent, Qt.rect(
            textEditor.x + textEditor.cursorRectangle.x - viewport.contentX,
            textEditor.y + textEditor.cursorRectangle.y - viewport.contentY,
            textEditor.cursorRectangle.width, textEditor.cursorRectangle.height))
        : Qt.rect(0, 0, 0, 0)
    readonly property real roomBelow: parent ? parent.height - caret.y - caret.height - edgeMargin - 4 : 0
    readonly property real roomAbove: caret.y - edgeMargin - 4
    readonly property real desiredHeight: Math.min(8, Math.max(1, matches.length)) * rowHeight + topPadding + bottomPadding
    readonly property bool opensAbove: desiredHeight > roomBelow && roomAbove > roomBelow

    parent: Overlay.overlay
    focus: false
    modal: false
    closePolicy: Popup.CloseOnPressOutside
    padding: 5
    width: parent ? Math.max(1, Math.min(248, parent.width - 2 * edgeMargin)) : 248
    height: Math.max(0, Math.min(desiredHeight, opensAbove ? roomAbove : roomBelow))
    x: parent ? Math.max(edgeMargin, Math.min(caret.x, parent.width - width - edgeMargin)) : 0
    y: opensAbove ? caret.y - height - 4 : caret.y + caret.height + 4

    onAboutToHide: triggerPosition = -1
    onAvailableChanged: if (!available) dismiss()
    onMatchesChanged: {
        results.currentIndex = matches.length > 0 ? 0 : -1
        results.positionViewAtBeginning()
    }

    function filteredCommands(value) {
        const search = value.trim().toLowerCase()
        return commands.filter(command => command.title.toLowerCase().includes(search)
            || command.aliases.includes(search) || command.syntax.includes(search))
    }

    function startAfterTyping(position) {
        if (!available)
            return
        triggerPosition = position
        updateQuery()
    }

    function dismiss() {
        triggerPosition = -1
        close()
    }

    function updateQuery() {
        if (triggerPosition < 0)
            return
        const end = textEditor.cursorPosition
        const source = textEditor.text
        if (!available || end <= triggerPosition || textEditor.selectionStart !== textEditor.selectionEnd
                || source.charAt(triggerPosition) !== "/"
                || (triggerPosition > 0 && !/[ \n]/.test(source.charAt(triggerPosition - 1)))) {
            dismiss()
            return
        }
        const nextQuery = source.slice(triggerPosition + 1, end)
        if (/[/]|[^\S ]/.test(nextQuery)) {
            dismiss()
            return
        }
        query = nextQuery
        if (!visible)
            open()
    }

    function choose(commandId) {
        updateQuery()
        if (!visible || !matches.some(command => command.id === commandId))
            return
        const start = triggerPosition
        const end = textEditor.cursorPosition
        dismiss()
        commandSelected(commandId, start, end)
    }

    function handleKey(event, modifiers) {
        if (triggerPosition < 0)
            return false
        updateQuery()
        if (!visible)
            return false
        if (modifiers === Qt.NoModifier) {
            switch (event.key) {
            case Qt.Key_Escape:
                dismiss()
                return true
            case Qt.Key_Up:
            case Qt.Key_Down:
                if (matches.length > 0) {
                    const step = event.key === Qt.Key_Up ? -1 : 1
                    results.currentIndex = (results.currentIndex + step + matches.length) % matches.length
                    results.positionViewAtIndex(results.currentIndex, ListView.Contain)
                    return true
                }
                dismiss()
                return false
            case Qt.Key_Return:
            case Qt.Key_Enter:
            case Qt.Key_Tab:
                if (results.currentIndex >= 0 && results.currentIndex < matches.length) {
                    choose(matches[results.currentIndex].id)
                    return true
                }
                dismiss()
                return false
            case Qt.Key_Space:
                if (!matches.length)
                    dismiss()
                return false
            }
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

    background: Rectangle {
        radius: 8
        color: popup.palette.base
        border.color: Qt.alpha(popup.palette.text, 0.16)
    }

    contentItem: Item {
        Label {
            anchors.fill: parent
            leftPadding: 8
            visible: popup.matches.length === 0
            verticalAlignment: Text.AlignVCenter
            text: qsTr("No matching commands")
            color: popup.palette.placeholderText
            font.pixelSize: 13
            elide: Text.ElideRight
        }

        ListView {
            id: results
            anchors.fill: parent
            clip: true
            boundsBehavior: Flickable.StopAtBounds
            keyNavigationEnabled: false
            model: popup.matches
            ScrollBar.vertical: ScrollBar {}

            delegate: T.ItemDelegate {
                id: row
                required property int index
                required property var modelData
                width: results.width
                height: popup.rowHeight
                leftPadding: 8
                rightPadding: 10
                focusPolicy: Qt.NoFocus
                hoverEnabled: true
                text: modelData.title
                highlighted: results.currentIndex === index
                onHoveredChanged: if (hovered) results.currentIndex = index
                onClicked: popup.choose(modelData.id)

                background: Rectangle {
                    radius: 5
                    color: row.highlighted ? Qt.alpha(popup.palette.highlight, 0.20) : "transparent"
                }

                contentItem: Item {
                    Text {
                        anchors.left: parent.left
                        anchors.right: syntaxLabel.left
                        anchors.rightMargin: 8
                        anchors.verticalCenter: parent.verticalCenter
                        text: row.text
                        color: popup.palette.text
                        font.pixelSize: 13
                        elide: Text.ElideRight
                    }
                    Text {
                        id: syntaxLabel
                        anchors.right: parent.right
                        anchors.verticalCenter: parent.verticalCenter
                        text: row.modelData.syntax
                        color: popup.palette.placeholderText
                        font.pixelSize: 12
                        font.family: "monospace"
                    }
                }
            }
        }
    }
}
