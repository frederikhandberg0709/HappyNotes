pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls.impl as ControlsImpl
import QtQuick.Effects
import Notes.Editor

// Renders a Space's logo — either a dedicated image, an emoji, or a subtle default Space badge.
Item {
    id: root

    property string iconKind: ""
    property string iconValue: ""
    property string spaceName: ""
    property real size: 18
    property real cornerRadius: Math.max(4, Math.round(size * 0.28))
    property bool missing: false
    property bool unassigned: false
    property bool darkMode: AppearanceSettings.darkTheme
    property color accentColor: palette.highlight
    property color foregroundColor: palette.windowText

    readonly property bool hasImage: !unassigned && !missing && iconKind === "image"
        && iconValue.length > 0 && logoImage.status !== Image.Error
    readonly property bool hasEmoji: !unassigned && !missing && iconKind === "emoji"
        && iconValue.length > 0
    readonly property bool showDefaultBadge: !hasImage && !hasEmoji

    implicitWidth: size
    implicitHeight: size
    width: size
    height: size

    // Dedicated Space image clipped cleanly to rounded corners.
    Item {
        anchors.fill: parent
        visible: root.hasImage

        Image {
            id: logoImage
            anchors.fill: parent
            source: (!root.unassigned && !root.missing && root.iconKind === "image") ? root.iconValue : ""
            fillMode: Image.PreserveAspectCrop
            smooth: true
            mipmap: true
            asynchronous: true
            cache: false
            sourceSize.width: Math.max(1, Math.ceil(root.size * Screen.devicePixelRatio * 2))
            sourceSize.height: Math.max(1, Math.ceil(root.size * Screen.devicePixelRatio * 2))
            visible: false
        }

        Rectangle {
            id: imageMask
            anchors.fill: parent
            radius: root.cornerRadius
            color: "#ffffff"
            antialiasing: true
            visible: false
        }

        ShaderEffectSource {
            id: imageMaskSource
            sourceItem: root.hasImage ? imageMask : null
            hideSource: true
            visible: false
        }

        MultiEffect {
            anchors.fill: parent
            source: logoImage
            visible: root.hasImage && logoImage.status === Image.Ready
            maskEnabled: true
            maskSource: imageMaskSource
            autoPaddingEnabled: false
        }

        // Crisp subtle hairline so images with dark or bright edges stay well-defined.
        Rectangle {
            anchors.fill: parent
            visible: logoImage.status === Image.Ready
            radius: root.cornerRadius
            color: "transparent"
            border.width: 1
            border.color: Qt.alpha(root.foregroundColor, root.darkMode ? 0.16 : 0.12)
            antialiasing: true
        }
    }

    // Emoji Space logo.
    Text {
        anchors.centerIn: parent
        visible: root.hasEmoji
        text: root.hasEmoji ? root.iconValue : ""
        textFormat: Text.PlainText
        font.pixelSize: Math.max(11, Math.round(root.size * 0.8))
        horizontalAlignment: Text.AlignHCenter
        verticalAlignment: Text.AlignVCenter
        renderType: Text.NativeRendering
    }

    // Default rounded badge (or quiet folder icon when unassigned / missing).
    Rectangle {
        anchors.fill: parent
        visible: root.showDefaultBadge
        radius: root.cornerRadius
        antialiasing: true
        color: root.unassigned || root.missing
            ? Qt.alpha(root.foregroundColor, root.darkMode ? 0.08 : 0.06)
            : Qt.alpha(root.accentColor, root.darkMode ? 0.22 : 0.13)
        border.width: 1
        border.color: root.unassigned || root.missing
            ? Qt.alpha(root.foregroundColor, root.darkMode ? 0.12 : 0.09)
            : Qt.alpha(root.accentColor, root.darkMode ? 0.34 : 0.22)

        ControlsImpl.ColorImage {
            anchors.centerIn: parent
            width: Math.max(10, Math.round(root.size * 0.6))
            height: width
            source: "qrc:/qt/qml/Notes/Editor/assets/lucide/folder.svg"
            sourceSize.width: Math.ceil(width * Screen.devicePixelRatio)
            sourceSize.height: Math.ceil(height * Screen.devicePixelRatio)
            color: root.unassigned || root.missing ? root.foregroundColor : root.accentColor
            opacity: root.unassigned || root.missing ? 0.45 : 0.95
        }
    }
}
