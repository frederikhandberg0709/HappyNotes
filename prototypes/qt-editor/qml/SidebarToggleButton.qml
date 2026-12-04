import QtQuick
import QtQuick.Controls
import Notes.Editor

ToolButton {
    id: sidebarToggle

    readonly property color glyphColor: Qt.alpha(palette.windowText, hovered ? 0.9 : 0.65)
    property real visualScale: down ? 0.94 : 1.0
    property bool rightSide: false
    required property var tooltipHost
    required property string tooltipSource
    property bool tooltipAllowed: true

    implicitWidth: 34
    implicitHeight: 29
    padding: 0
    focusPolicy: Qt.TabFocus
    hoverEnabled: true

    Accessible.name: rightSide
        ? (checked ? qsTr("Hide Right Sidebar") : qsTr("Show Right Sidebar"))
        : (checked ? qsTr("Hide Files Sidebar") : qsTr("Show Files Sidebar"))

    ButtonTooltip {
        anchorItem: sidebarToggle
        hoverHost: sidebarToggle.tooltipHost
        hoverSource: sidebarToggle.tooltipSource
        hoverKey: sidebarToggle.rightSide ? "button:right-sidebar-toggle" : "button:sidebar-toggle"
        hovered: sidebarToggle.tooltipAllowed && sidebarToggle.visible && sidebarToggle.enabled
                 && sidebarToggle.hovered && !sidebarToggle.down
        text: sidebarToggle.Accessible.name
        shortcut: sidebarToggle.action ? sidebarToggle.action.shortcut : null
    }

    HoverHandler {
        cursorShape: Qt.PointingHandCursor
    }

    Behavior on visualScale {
        NumberAnimation {
            duration: 120
            easing.type: Easing.OutCubic
        }
    }

    background: Rectangle {
        radius: height / 2
        scale: sidebarToggle.visualScale
        color: Qt.alpha(sidebarToggle.palette.windowText, sidebarToggle.down
                        ? AppearanceSettings.pressedBackgroundOpacity
                        : sidebarToggle.hovered ? AppearanceSettings.hoverBackgroundOpacity : 0)
        border.width: sidebarToggle.visualFocus ? 1 : 0
        border.color: sidebarToggle.palette.highlight

        Behavior on color {
            ColorAnimation {
                duration: 150
                easing.type: Easing.OutCubic
            }
        }
    }

    contentItem: Item {
        scale: sidebarToggle.visualScale

        Rectangle {
            id: sidebarGlyph
            anchors.centerIn: parent
            width: 14
            height: 13
            radius: 2.5
            color: "transparent"
            border.color: sidebarToggle.glyphColor

            Rectangle {
                x: sidebarToggle.rightSide ? sidebarGlyph.width - 5 : 4
                y: 1
                width: 1
                height: sidebarGlyph.height - 2
                color: sidebarToggle.glyphColor
            }
        }
    }
}
