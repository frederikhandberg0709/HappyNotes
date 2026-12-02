import QtQuick
import QtQuick.Controls
import Notes.Editor

ToolButton {
    id: sidebarToggle
    implicitWidth: 34
    implicitHeight: 29
    padding: 0
    focusPolicy: Qt.TabFocus

    Accessible.name: checked ? qsTr("Hide Files Sidebar") : qsTr("Show Files Sidebar")
    ToolTip.visible: hovered && enabled
    ToolTip.delay: 450
    ToolTip.text: Accessible.name

    background: Rectangle {
        radius: height / 2
        color: Qt.alpha(sidebarToggle.palette.windowText, sidebarToggle.down
                        ? AppearanceSettings.pressedBackgroundOpacity
                        : sidebarToggle.hovered ? AppearanceSettings.hoverBackgroundOpacity : 0)
        border.width: sidebarToggle.visualFocus ? 1 : 0
        border.color: sidebarToggle.palette.highlight
    }

    contentItem: Item {
        Rectangle {
            anchors.centerIn: parent
            width: 17
            height: 13
            radius: 3
            color: "transparent"
            border.color: sidebarToggle.palette.windowText

            Rectangle {
                x: 5
                y: 1
                width: 1
                height: parent.height - 2
                color: parent.border.color
            }
        }
    }
}
