pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Controls.impl as ControlsImpl
import QtQuick.Effects
import QtQuick.Layouts
import QtQuick.Templates as T
import Notes.Editor

// Shared app modal: a floating frosted-glass card with an optional icon badge, a title,
// a message, optional custom content and up to three buttons.
//
//   ModalDialog {
//       title: qsTr("Move to Trash")
//       message: qsTr("Are you sure you want to move “%1” to the Trash?").arg(name)
//       iconName: "trash-2"
//       destructive: true
//       acceptText: qsTr("Move to Trash")
//       backdropSource: windowBackdropTarget
//       onAccepted: ...
//   }
//
// Return triggers the focused button, or the accept button when none has focus. Escape
// and the cancel button reject. Children declared inside the dialog appear between the
// message and the buttons, for inputs such as a TextField.
T.Dialog {
    id: dialog

    property string message: ""
    // Lucide icon name from assets/lucide, shown in a tinted badge beside the title.
    property string iconName: ""
    // Paints the accept button and icon badge red for irreversible or data-losing actions.
    property bool destructive: false
    property string acceptText: qsTr("OK")
    property string rejectText: qsTr("Cancel")
    // Optional third button on the leading edge, such as “Don't Save”. It emits discarded().
    property string discardText: ""
    property bool acceptEnabled: true
    property real preferredWidth: 400
    // Item whose live pixels blur behind the card. Defaults to the window's content item;
    // pass windowBackdropTarget in editor windows so the opaque window fill is included.
    property Item backdropSource: null
    property bool darkMode: AppearanceSettings.darkTheme

    default property alias content: customContent.data

    readonly property real cardRadius: 14
    readonly property Item effectiveBackdropSource: backdropSource
        ?? backgroundRoot.T.ApplicationWindow.contentItem
    readonly property bool useGlassBlur: effectiveBackdropSource !== null
        && backgroundRoot.GraphicsInfo.api !== GraphicsInfo.Software
    readonly property color accentColor: destructive
        ? (darkMode ? "#e5484d" : "#dc3e42")
        : palette.highlight

    parent: T.Overlay.overlay
    anchors.centerIn: T.Overlay.overlay
    width: Math.min(preferredWidth, Math.max(280, (parent ? parent.width : preferredWidth) - 48))
    // Templates carry no implicit size, so derive it from the content.
    implicitHeight: Math.max(implicitBackgroundHeight + topInset + bottomInset,
        contentHeight + topPadding + bottomPadding)
    padding: 20
    topPadding: 20
    bottomPadding: 16
    modal: true
    focus: true
    dim: true
    closePolicy: T.Popup.CloseOnEscape

    onOpened: card.forceActiveFocus()

    T.Overlay.modal: Rectangle {
        color: Qt.alpha("#000000", dialog.darkMode ? 0.36 : 0.16)
        Behavior on opacity {
            NumberAnimation { duration: 160; easing.type: Easing.OutCubic }
        }
    }

    enter: Transition {
        ParallelAnimation {
            NumberAnimation { property: "opacity"; from: 0.0; to: 1.0; duration: 150; easing.type: Easing.OutCubic }
            NumberAnimation { property: "scale"; from: 0.95; to: 1.0; duration: 220; easing.type: Easing.OutBack; easing.overshoot: 1.2 }
        }
    }
    exit: Transition {
        ParallelAnimation {
            NumberAnimation { property: "opacity"; from: 1.0; to: 0.0; duration: 110; easing.type: Easing.InCubic }
            NumberAnimation { property: "scale"; from: 1.0; to: 0.97; duration: 110; easing.type: Easing.InCubic }
        }
    }

    background: Item {
        id: backgroundRoot

        Rectangle {
            id: shadowEmitter
            anchors.fill: parent
            radius: dialog.cardRadius
            color: dialog.darkMode ? "#121216" : "#ffffff"
            antialiasing: true
            visible: false
        }

        MultiEffect {
            anchors.fill: shadowEmitter
            source: shadowEmitter
            autoPaddingEnabled: true
            shadowEnabled: true
            shadowColor: Qt.alpha("#000000", dialog.darkMode ? 0.6 : 0.24)
            shadowOpacity: 1.0
            shadowBlur: 1.0
            blurMax: 48
            shadowVerticalOffset: 16
        }

        // Live frosted glass sampled from the window content behind the card.
        Item {
            anchors.fill: parent
            visible: dialog.useGlassBlur

            ShaderEffectSource {
                id: backdropCapture
                anchors.fill: parent
                visible: false
                sourceItem: dialog.useGlassBlur && dialog.visible ? dialog.effectiveBackdropSource : null
                // The overlay sits at the window origin, so offset by the source's scene position.
                sourceRect: {
                    const source = dialog.effectiveBackdropSource
                    const origin = source && dialog.visible ? source.mapToItem(null, 0, 0) : Qt.point(0, 0)
                    return Qt.rect(dialog.x - origin.x, dialog.y - origin.y,
                        Math.max(1, dialog.width), Math.max(1, dialog.height))
                }
                textureSize: Qt.size(
                    Math.max(1, Math.round(dialog.width * Math.max(1.0, backgroundRoot.Screen.devicePixelRatio) * 0.5)),
                    Math.max(1, Math.round(dialog.height * Math.max(1.0, backgroundRoot.Screen.devicePixelRatio) * 0.5)))
                live: dialog.visible
                hideSource: false
                smooth: true
                wrapMode: ShaderEffectSource.ClampToEdge
            }

            Rectangle {
                id: glassMaskShape
                anchors.fill: parent
                radius: dialog.cardRadius
                color: "#ffffff"
                antialiasing: true
                visible: false
            }

            ShaderEffectSource {
                id: glassMaskTexture
                sourceItem: dialog.useGlassBlur ? glassMaskShape : null
                hideSource: true
                visible: false
            }

            MultiEffect {
                anchors.fill: parent
                source: backdropCapture
                autoPaddingEnabled: false
                blurEnabled: true
                blur: 1.0
                blurMax: 48
                saturation: dialog.darkMode ? 0.14 : 0.08
                maskEnabled: true
                maskSource: glassMaskTexture
            }
        }

        Rectangle {
            anchors.fill: parent
            radius: dialog.cardRadius
            antialiasing: true
            color: dialog.darkMode
                ? Qt.alpha(Qt.tint(dialog.palette.window, Qt.alpha("#ffffff", 0.06)), dialog.useGlassBlur ? 0.78 : 0.97)
                : Qt.alpha(dialog.palette.base, dialog.useGlassBlur ? 0.84 : 0.98)
            border.width: 1
            border.color: Qt.alpha(dialog.palette.windowText, dialog.darkMode ? 0.16 : 0.12)

            // Specular rim along the top edge.
            Rectangle {
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.top: parent.top
                anchors.leftMargin: dialog.cardRadius
                anchors.rightMargin: dialog.cardRadius
                anchors.topMargin: 1
                height: 1
                color: Qt.alpha("#ffffff", dialog.darkMode ? 0.09 : 0.6)
            }
        }
    }

    contentItem: FocusScope {
        id: card
        implicitWidth: layout.implicitWidth
        implicitHeight: layout.implicitHeight

        Accessible.role: Accessible.Dialog
        Accessible.name: dialog.title
        Accessible.description: dialog.message

        // A focused button handles Return itself; anywhere else Return accepts.
        Keys.onPressed: function(event) {
            if (event.key !== Qt.Key_Return && event.key !== Qt.Key_Enter)
                return
            event.accepted = true
            if (dialog.acceptEnabled)
                dialog.accept()
        }

        ColumnLayout {
            id: layout
            anchors.fill: parent
            spacing: 0

            RowLayout {
                Layout.fillWidth: true
                spacing: 14

                Rectangle {
                    visible: dialog.iconName.length > 0
                    Layout.alignment: Qt.AlignTop
                    Layout.preferredWidth: 36
                    Layout.preferredHeight: 36
                    radius: 10
                    antialiasing: true
                    color: Qt.alpha(dialog.accentColor, dialog.darkMode ? 0.18 : 0.12)
                    border.width: 1
                    border.color: Qt.alpha(dialog.accentColor, dialog.darkMode ? 0.26 : 0.18)

                    ControlsImpl.ColorImage {
                        anchors.centerIn: parent
                        width: 18
                        height: 18
                        sourceSize: Qt.size(36, 36)
                        source: dialog.iconName.length > 0
                            ? "qrc:/qt/qml/Notes/Editor/assets/lucide/" + dialog.iconName + ".svg"
                            : ""
                        color: dialog.accentColor
                    }
                }

                ColumnLayout {
                    Layout.fillWidth: true
                    Layout.alignment: Qt.AlignTop
                    spacing: 6

                    Label {
                        Layout.fillWidth: true
                        // Centre a single-line title on the icon badge.
                        Layout.topMargin: dialog.iconName.length > 0 && dialog.message.length === 0 ? 8 : 0
                        visible: text.length > 0
                        text: dialog.title
                        textFormat: Text.PlainText
                        wrapMode: Text.Wrap
                        font.pixelSize: 15
                        font.weight: Font.DemiBold
                        color: dialog.palette.windowText
                    }

                    Label {
                        Layout.fillWidth: true
                        visible: text.length > 0
                        text: dialog.message
                        textFormat: Text.PlainText
                        wrapMode: Text.Wrap
                        lineHeight: 1.12
                        font.pixelSize: 13
                        color: Qt.alpha(dialog.palette.windowText, 0.7)
                    }
                }
            }

            ColumnLayout {
                id: customContent
                Layout.fillWidth: true
                visible: children.length > 0
                Layout.topMargin: visible ? 14 : 0
                spacing: 8
            }

            RowLayout {
                Layout.fillWidth: true
                Layout.topMargin: 20
                spacing: 8

                ModalButton {
                    visible: dialog.discardText.length > 0
                    text: dialog.discardText
                    onClicked: {
                        dialog.discarded()
                        dialog.close()
                    }
                }

                Item { Layout.fillWidth: true }

                ModalButton {
                    visible: dialog.rejectText.length > 0
                    text: dialog.rejectText
                    onClicked: dialog.reject()
                }

                ModalButton {
                    text: dialog.acceptText
                    primary: true
                    enabled: dialog.acceptEnabled
                    onClicked: dialog.accept()
                }
            }
        }
    }

    component ModalButton: T.Button {
        id: button

        property bool primary: false
        // HoverHandler tracks the pointer reliably inside modal popups.
        readonly property bool pointerHovered: enabled && (pointer.hovered || hovered)

        Layout.preferredHeight: 32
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
            color: button.primary ? "#ffffff" : Qt.alpha(dialog.palette.windowText, 0.88)
            opacity: button.enabled ? 1.0 : 0.45
        }

        background: Item {
            // Soft coloured glow beneath destructive buttons, stronger on hover.
            Rectangle {
                id: glowEmitter
                anchors.fill: parent
                radius: 8
                color: dialog.accentColor
                antialiasing: true
                visible: false
            }

            MultiEffect {
                readonly property bool shown: button.primary && dialog.destructive && button.enabled
                anchors.fill: glowEmitter
                source: glowEmitter
                visible: shown
                autoPaddingEnabled: true
                shadowEnabled: true
                shadowColor: dialog.accentColor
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
                border.color: Qt.alpha(dialog.accentColor, 0.55)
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
                        const base = dialog.accentColor
                        if (button.down)
                            return Qt.darker(base, 1.14)
                        return button.pointerHovered ? Qt.lighter(base, 1.12) : base
                    }
                    const alpha = button.down ? 0.17 : (button.pointerHovered ? 0.12 : 0.065)
                    return Qt.alpha(dialog.palette.windowText, dialog.darkMode ? alpha : alpha * 0.8)
                }
                // Brighten the outline on hover, matching the floating sidebar cards.
                border.width: 1
                border.color: button.primary
                    ? Qt.alpha("#ffffff", button.pointerHovered
                        ? (dialog.darkMode ? 0.30 : 0.36)
                        : (dialog.darkMode ? 0.12 : 0.18))
                    : Qt.alpha(dialog.palette.windowText, button.pointerHovered
                        ? (dialog.darkMode ? 0.24 : 0.18)
                        : (dialog.darkMode ? 0.08 : 0.07))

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
}
