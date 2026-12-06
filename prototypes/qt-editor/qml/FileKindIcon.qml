import QtQuick
import QtQuick.Controls.impl as ControlsImpl

Item {
    id: root

    required property string kind
    required property color foreground
    implicitWidth: 14
    implicitHeight: 14

    ControlsImpl.ColorImage {
        anchors.fill: parent
        fillMode: Image.PreserveAspectFit
        color: Qt.alpha(root.foreground, 0.55)
        source: {
            const iconPath = "qrc:/qt/qml/Notes/Editor/assets/lucide/"
            switch (root.kind) {
            case "markdown":
            case "note":
                return iconPath + "file-text.svg"
            case "canvas":
                return iconPath + "layout-dashboard.svg"
            case "image":
                return iconPath + "image.svg"
            case "video":
                return iconPath + "video.svg"
            case "folder":
                return iconPath + "folder.svg"
            default:
                return iconPath + "file.svg"
            }
        }
    }
}
