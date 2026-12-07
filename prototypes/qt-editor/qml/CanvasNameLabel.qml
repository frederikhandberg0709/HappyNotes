import QtQuick
import Notes.Editor

// The name below an object on the canvas, with a line of details. Scale it along with the object.
Item {
    id: root

    required property string name
    // Shown faded after the name of a file.
    property string extension: ""
    required property string details
    property bool highlighted: false
    // Leaves room for an editor over the name that is this wide, or shows the name when negative.
    property real editorWidth: -1
    // The extension and the details share one fade.
    readonly property real fadedOpacity: 0.5
    readonly property bool editing: editorWidth >= 0
    readonly property alias nameFont: nameText.font

    width: 196
    height: 42

    SystemPalette { id: colors }

    Rectangle {
        anchors.centerIn: nameText
        width: (root.editing ? Math.max(60, Math.min(nameText.width, root.editorWidth)) : Math.min(nameText.width, nameText.implicitWidth)) + 14
        height: 20
        radius: 5
        visible: root.highlighted || root.editing
        color: root.editing ? colors.base : colors.highlight
        border.width: root.editing ? 1 : 0
        border.color: colors.highlight
    }

    FileDisplayNameLabel {
        id: nameText
        x: 4
        y: 5
        width: root.width - 8
        height: 18
        visible: !root.editing
        baseName: root.name
        visibleExtension: root.extension
        horizontalAlignment: Text.AlignHCenter
        baseColor: root.highlighted ? colors.highlightedText : colors.windowText
        extensionColor: Qt.alpha(baseColor, root.highlighted ? 0.6 : root.fadedOpacity)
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
        color: Qt.alpha(colors.windowText, root.fadedOpacity)
        font.pixelSize: 11
    }
}
