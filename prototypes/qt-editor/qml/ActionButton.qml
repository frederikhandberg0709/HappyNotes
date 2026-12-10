import QtQuick
import QtQuick.Controls
import QtQuick.Effects
import QtQuick.Layouts
import QtQuick.Templates as T
import Notes.Editor

// Pill button shared by modals and alerts. A primary button is filled with accentColor;
// otherwise it is a quiet translucent button. Hover lightens the fill and brightens the
// outline, pressing scales it down, and glow adds a soft coloured halo to primary buttons.
T.Button {
    id: button

    property bool primary: false
    property bool glow: false
    property color accentColor: palette.highlight
    property bool darkMode: AppearanceSettings.darkTheme
    // HoverHandler tracks the pointer reliably inside modal popups.
    readonly property bool pointerHovered: enabled && (pointer.hovered || hovered)

    Layout.preferredHeight: implicitHeight
    Layout.minimumWidth: 84
    implicitWidth: contentItem.implicitWidth + leftPadding + rightPadding
    implicitHeight: 32
    leftPadding: 14
    rightPadding: 14
    focusPolicy: Qt.TabFocus
    hoverEnabled: true
    Accessible.role: Accessible.Button
    Accessible.name: text

    // Press in quickly, spring back on release.
    scale: down ? 0.95 : 1.0
    Behavior on scale {
        NumberAnimation {
            duration: button.down ? 70 : 200
            easing.type: button.down ? Easing.OutCubic : Easing.OutBack
            easing.overshoot: 2.0
        }
    }

    HoverHandler {
        id: pointer
        cursorShape: button.enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
    }

    Keys.onPressed: function(event) {
        if (event.key !== Qt.Key_Return && event.key !== Qt.Key_Enter)
            return
        event.accepted = true
        if (button.enabled)
            button.clicked()
    }

    contentItem: Label {
        text: button.text
        textFormat: Text.PlainText
        horizontalAlignment: Text.AlignHCenter
        verticalAlignment: Text.AlignVCenter
        elide: Text.ElideRight
        font.pixelSize: 13
        font.weight: button.primary ? Font.DemiBold : Font.Medium
        color: button.primary ? "#ffffff" : Qt.alpha(button.palette.windowText, 0.88)
        opacity: button.enabled ? 1.0 : 0.45
    }

    background: Item {
        // Soft coloured glow beneath the button, stronger on hover.
        Rectangle {
            id: glowEmitter
            anchors.fill: parent
            radius: 8
            color: button.accentColor
            antialiasing: true
            visible: false
        }

        MultiEffect {
            anchors.fill: glowEmitter
            source: glowEmitter
            visible: button.primary && button.glow && button.enabled
            autoPaddingEnabled: true
            shadowEnabled: true
            shadowColor: button.accentColor
            shadowBlur: 0.7
            blurMax: 20
            shadowVerticalOffset: 2
            shadowOpacity: button.down ? 0.25 : (button.pointerHovered ? 0.6 : 0.38)

            Behavior on shadowOpacity {
                NumberAnimation { duration: 140; easing.type: Easing.OutCubic }
            }
        }

        Rectangle {
            // Keyboard focus ring.
            anchors.fill: parent
            anchors.margins: -3
            radius: 11
            color: "transparent"
            border.width: 2
            border.color: Qt.alpha(button.accentColor, 0.55)
            visible: button.visualFocus
            antialiasing: true
        }

        Rectangle {
            anchors.fill: parent
            radius: 8
            antialiasing: true
            opacity: button.enabled ? 1.0 : 0.5
            color: {
                if (button.primary) {
                    const base = button.accentColor
                    if (button.down)
                        return Qt.darker(base, 1.14)
                    return button.pointerHovered ? Qt.lighter(base, 1.12) : base
                }
                const alpha = button.down ? 0.17 : (button.pointerHovered ? 0.12 : 0.065)
                return Qt.alpha(button.palette.windowText, button.darkMode ? alpha : alpha * 0.8)
            }
            // Brighten the outline on hover, matching the floating sidebar cards.
            border.width: 1
            border.color: button.primary
                ? Qt.alpha("#ffffff", button.pointerHovered
                    ? (button.darkMode ? 0.30 : 0.36)
                    : (button.darkMode ? 0.12 : 0.18))
                : Qt.alpha(button.palette.windowText, button.pointerHovered
                    ? (button.darkMode ? 0.24 : 0.18)
                    : (button.darkMode ? 0.08 : 0.07))

            Behavior on color {
                ColorAnimation { duration: 120; easing.type: Easing.OutCubic }
            }
            Behavior on border.color {
                ColorAnimation { duration: 140; easing.type: Easing.OutCubic }
            }

            // Soft top sheen on the filled button.
            Rectangle {
                visible: button.primary
                anchors.fill: parent
                anchors.margins: 1
                radius: 7
                gradient: Gradient {
                    GradientStop { position: 0.0; color: Qt.alpha("#ffffff", 0.12) }
                    GradientStop { position: 0.6; color: Qt.alpha("#ffffff", 0.0) }
                }
            }
        }
    }
}
