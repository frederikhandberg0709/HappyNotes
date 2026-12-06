pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls
import QtQuick.Controls.impl as ControlsImpl
import QtQuick.Layouts
import Notes.Editor

// Rounded-rectangle Space badge placed at the top-left of the tab bar (or, with the experimental
// "Space switcher in sidebar" setting, at the bottom of the left sidebar). Shows the assigned Space's
// logo (emoji or dedicated image) and name at all times; clicking opens the animated Space switcher.
AbstractButton {
    id: button

    property var tooltipHost: null
    property bool tooltipAllowed: true
    property bool menuOpen: false
    property bool compact: false
    property string spaceName: ""
    property string iconKind: ""
    property string iconValue: ""
    property real maxLabelWidth: 148
    // Fill the given width (name elides, chevron pinned to the trailing edge) instead of hugging content.
    property bool stretch: false
    property bool tooltipAbove: false

    readonly property bool assigned: spaceName.length > 0
    readonly property bool darkMode: AppearanceSettings.darkTheme
    property real visualScale: down ? 0.97 : 1.0

    signal toggleRequested()

    height: 29
    implicitHeight: 29
    implicitWidth: pillRow.implicitWidth + 14
    padding: 0
    focusPolicy: Qt.TabFocus
    hoverEnabled: true

    Accessible.role: Accessible.Button
    Accessible.name: assigned
        ? qsTr("Space: %1").arg(spaceName)
        : qsTr("No Space")

    onClicked: toggleRequested()

    SelectionColors {
        id: selectionColors
        accent: button.palette.highlight
    }

    ButtonTooltip {
        anchorItem: button
        aboveAnchor: button.tooltipAbove
        hoverHost: button.tooltipHost
        hoverSource: "tab"
        hoverKey: "button:space-switcher"
        hovered: button.tooltipAllowed && button.hovered && !button.down && !button.menuOpen
        text: button.assigned
            ? (button.compact || nameLabel.truncated
                ? qsTr("%1 — Switch Space").arg(button.spaceName)
                : qsTr("Switch Space"))
            : qsTr("Choose a Space")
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
        radius: 8
        antialiasing: true
        scale: button.visualScale
        color: {
            if (button.menuOpen)
                return Qt.alpha(selectionColors.accent, button.darkMode ? 0.20 : 0.12)
            if (button.down)
                return Qt.alpha(button.palette.windowText, button.darkMode ? 0.14 : 0.10)
            if (button.hovered)
                return Qt.alpha(button.palette.windowText, button.darkMode ? 0.11 : 0.08)
            return Qt.alpha(button.palette.windowText,
                button.assigned
                    ? (button.darkMode ? 0.065 : 0.048)
                    : (button.darkMode ? 0.04 : 0.03))
        }
        border.width: 1
        border.color: {
            if (button.visualFocus)
                return button.palette.highlight
            if (button.menuOpen)
                return selectionColors.border
            if (button.hovered)
                return Qt.alpha(button.palette.windowText, button.darkMode ? 0.20 : 0.16)
            return Qt.alpha(button.palette.windowText,
                button.assigned
                    ? (button.darkMode ? 0.13 : 0.10)
                    : (button.darkMode ? 0.09 : 0.07))
        }

        Behavior on color {
            ColorAnimation {
                duration: 130
                easing.type: Easing.OutCubic
            }
        }
        Behavior on border.color {
            ColorAnimation {
                duration: 130
                easing.type: Easing.OutCubic
            }
        }
    }

    contentItem: Item {
        scale: button.visualScale

        RowLayout {
            id: pillRow
            anchors.verticalCenter: parent.verticalCenter
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.leftMargin: 6
            anchors.rightMargin: 8
            spacing: 6

            SpaceLogo {
                Layout.alignment: Qt.AlignVCenter
                size: 18
                cornerRadius: 5
                iconKind: button.iconKind
                iconValue: button.iconValue
                spaceName: button.spaceName
                unassigned: !button.assigned
                darkMode: button.darkMode
                accentColor: button.palette.highlight
                foregroundColor: button.palette.windowText
            }

            Text {
                id: nameLabel
                visible: !button.compact
                Layout.alignment: Qt.AlignVCenter
                Layout.fillWidth: button.stretch
                Layout.maximumWidth: button.stretch ? -1 : button.maxLabelWidth
                text: button.assigned ? button.spaceName : qsTr("No Space")
                textFormat: Text.PlainText
                font.pixelSize: 13
                font.weight: button.assigned ? Font.DemiBold : Font.Medium
                color: button.assigned
                    ? button.palette.windowText
                    : Qt.alpha(button.palette.windowText, 0.58)
                elide: Text.ElideRight
            }

            ControlsImpl.ColorImage {
                Layout.preferredWidth: 11
                Layout.preferredHeight: 11
                Layout.alignment: Qt.AlignVCenter
                source: "qrc:/qt/qml/Notes/Editor/assets/lucide/chevrons-up-down.svg"
                sourceSize.width: Math.ceil(width * Screen.devicePixelRatio)
                sourceSize.height: Math.ceil(height * Screen.devicePixelRatio)
                color: button.menuOpen ? selectionColors.accent : button.palette.windowText
                opacity: button.menuOpen ? 0.95 : (button.hovered ? 0.85 : 0.48)

                Behavior on opacity {
                    NumberAnimation { duration: 120; easing.type: Easing.OutCubic }
                }
                Behavior on color {
                    ColorAnimation { duration: 130; easing.type: Easing.OutCubic }
                }
            }
        }
    }
}
