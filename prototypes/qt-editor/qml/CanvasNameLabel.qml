import QtQuick

// The name below an object on the canvas, with a line of details. Scale it along with the object.
Item {
    id: root

    required property string name
    required property string details
    property bool highlighted: false
    // Leaves room for an editor over the name that is this wide, or shows the name when negative.
    property real editorWidth: -1
    readonly property bool editing: editorWidth >= 0
    readonly property alias nameFont: nameText.font

    width: 196
    height: 42

    SystemPalette { id: colors }

    Rectangle {
        anchors.centerIn: nameText
        width: (root.editing ? Math.max(60, Math.min(nameText.width, root.editorWidth)) : nameText.paintedWidth) + 14
        height: 20
        radius: 5
        visible: root.highlighted || root.editing
        color: root.editing ? colors.base : colors.highlight
        border.width: root.editing ? 1 : 0
        border.color: colors.highlight
    }

    Text {
        id: nameText
        x: 4
        y: 5
        width: root.width - 8
        height: 18
        visible: !root.editing
        text: root.name
        textFormat: Text.PlainText
        elide: Text.ElideMiddle
        horizontalAlignment: Text.AlignHCenter
        verticalAlignment: Text.AlignVCenter
        color: root.highlighted ? colors.highlightedText : colors.windowText
        font.pixelSize: 13
        font.weight: Font.Medium
    }

    Text {
        y: 25
        width: root.width
        text: root.details
        textFormat: Text.PlainText
        elide: Text.ElideMiddle
        horizontalAlignment: Text.AlignHCenter
        color: Qt.alpha(colors.windowText, 0.5)
        font.pixelSize: 11
    }
}
