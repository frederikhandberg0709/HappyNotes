import QtQuick

Item {
    id: root

    required property string kind
    required property color foreground
    implicitWidth: 12
    implicitHeight: 14

    Rectangle {
        anchors.fill: parent
        radius: 2
        color: "transparent"
        border.width: 1.2
        border.color: Qt.alpha(root.foreground, 0.45)

        Rectangle {
            visible: root.kind !== "image" && root.kind !== "video" && root.kind !== "canvas"
            x: 2.5
            y: 4
            width: 7
            height: 1.2
            radius: 0.6
            color: Qt.alpha(root.foreground, 0.45)
        }
        Rectangle {
            visible: root.kind !== "image" && root.kind !== "video" && root.kind !== "canvas"
            x: 2.5
            y: 7.5
            width: 5
            height: 1.2
            radius: 0.6
            color: Qt.alpha(root.foreground, 0.45)
        }
        Grid {
            visible: root.kind === "canvas"
            anchors.centerIn: parent
            columns: 2
            spacing: 1.5

            Repeater {
                model: 4
                Rectangle {
                    width: 2.5
                    height: 2.5
                    radius: 0.6
                    color: Qt.alpha(root.foreground, 0.5)
                }
            }
        }
        Canvas {
            visible: root.kind === "video"
            anchors.centerIn: parent
            width: 7
            height: 8
            readonly property color iconColor: Qt.alpha(root.foreground, 0.55)
            onIconColorChanged: requestPaint()
            onVisibleChanged: if (visible) requestPaint()
            onPaint: {
                const ctx = getContext("2d")
                ctx.clearRect(0, 0, width, height)
                ctx.fillStyle = iconColor
                ctx.beginPath()
                ctx.moveTo(1.5, 1)
                ctx.lineTo(6.2, 4)
                ctx.lineTo(1.5, 7)
                ctx.closePath()
                ctx.fill()
            }
        }
        Rectangle {
            visible: root.kind === "image"
            x: 2.5
            y: 3
            width: 3
            height: 3
            radius: 1.5
            color: Qt.alpha(root.foreground, 0.5)
        }
        Rectangle {
            visible: root.kind === "image"
            x: 2.5
            y: 8.5
            width: 7
            height: 2.5
            radius: 1
            color: Qt.alpha(root.foreground, 0.4)
        }
    }
}
