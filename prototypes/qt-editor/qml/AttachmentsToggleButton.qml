import QtQuick
import QtQuick.Controls
import Notes.Editor

ToolButton {
    id: attachmentsToggle

    required property var tooltipHost
    required property string tooltipSource
    property bool tooltipAllowed: true
    property int attachmentCount: 0
    property int missingCount: 0

    readonly property color glyphColor: checked
        ? palette.highlight
        : Qt.alpha(palette.windowText, hovered ? 0.92 : 0.65)
    property real visualScale: down ? 0.94 : 1.0

    implicitWidth: 34
    implicitHeight: 29
    padding: 0
    focusPolicy: Qt.TabFocus
    hoverEnabled: true

    Accessible.name: checked ? qsTr("Hide Attachments Panel") : qsTr("Show Attachments Panel")

    ButtonTooltip {
        anchorItem: attachmentsToggle
        hoverHost: attachmentsToggle.tooltipHost
        hoverSource: attachmentsToggle.tooltipSource
        hoverKey: "button:attachments-toggle"
        hovered: attachmentsToggle.tooltipAllowed && attachmentsToggle.visible && attachmentsToggle.enabled
                 && attachmentsToggle.hovered && !attachmentsToggle.down
        text: attachmentsToggle.Accessible.name
        shortcut: attachmentsToggle.action ? attachmentsToggle.action.shortcut : null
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
        scale: attachmentsToggle.visualScale
        color: attachmentsToggle.checked
            ? Qt.alpha(attachmentsToggle.palette.highlight,
                       attachmentsToggle.down
                           ? Math.min(0.32, AppearanceSettings.selectedBackgroundOpacity + 0.08)
                           : (attachmentsToggle.hovered
                               ? Math.min(0.26, AppearanceSettings.selectedBackgroundOpacity + 0.04)
                               : AppearanceSettings.selectedBackgroundOpacity))
            : Qt.alpha(attachmentsToggle.palette.windowText, attachmentsToggle.down
                           ? AppearanceSettings.pressedBackgroundOpacity
                           : (attachmentsToggle.hovered ? AppearanceSettings.hoverBackgroundOpacity : 0))
        border.width: attachmentsToggle.visualFocus ? 1 : 0
        border.color: attachmentsToggle.palette.highlight

        Behavior on color {
            ColorAnimation {
                duration: 150
                easing.type: Easing.OutCubic
            }
        }
    }

    contentItem: Item {
        scale: attachmentsToggle.visualScale

        Canvas {
            id: paperclipCanvas
            anchors.centerIn: parent
            width: 15
            height: 15
            antialiasing: true
            readonly property color strokeColor: attachmentsToggle.glyphColor
            onStrokeColorChanged: requestPaint()
            onAvailableChanged: if (available) requestPaint()
            onVisibleChanged: if (visible) requestPaint()
            Component.onCompleted: requestPaint()

            onPaint: {
                const ctx = getContext("2d")
                ctx.clearRect(0, 0, width, height)
                ctx.strokeStyle = strokeColor
                ctx.lineWidth = 1.35
                ctx.lineCap = "round"
                ctx.lineJoin = "round"
                ctx.beginPath()
                // Crisp, tangentially continuous 45-degree paperclip glyph centered in 15x15.
                ctx.moveTo(9.6, 6.7)
                ctx.lineTo(5.79, 10.51)
                ctx.arc(4.8, 9.52, 1.4, Math.PI * 0.25, Math.PI * 1.25, false)
                ctx.lineTo(9.11, 3.23)
                ctx.arc(10.67, 4.79, 2.2, Math.PI * 1.25, Math.PI * 0.25, false)
                ctx.lineTo(7.0, 11.58)
                ctx.arc(5.0, 9.58, 2.83, Math.PI * 0.25, Math.PI * 1.25, false)
                ctx.lineTo(6.5, 4.08)
                ctx.stroke()
            }
        }

        // Subtle warning dot when the active note contains broken/missing attachments.
        Rectangle {
            visible: attachmentsToggle.missingCount > 0
            width: 6
            height: 6
            radius: 3
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.rightMargin: 5
            anchors.topMargin: 4
            color: "#f59e0b"
            border.width: 1
            border.color: attachmentsToggle.palette.window
        }
    }
}
