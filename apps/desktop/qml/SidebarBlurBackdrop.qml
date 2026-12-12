import QtQuick
import QtQuick.Effects
import Notes.Editor

// Live frosted blur of the content behind a floating sidebar card.
// sourceX and sourceY give this item's top-left corner in sourceItem coordinates.
Item {
    id: root

    property Item sourceItem: null
    property real sourceX: 0
    property real sourceY: 0
    property real cornerRadius: 0
    property int blurRadius: 48
    property real devicePixelRatio: 1.0
    property bool active: true

    // Sample beyond the card so the blur doesn't fade in at its edges.
    readonly property real samplePadding: blurRadius
    readonly property bool blurring: active && visible && sourceItem !== null
        && GraphicsInfo.api !== GraphicsInfo.Software && width > 0 && height > 0
    readonly property real paddedWidth: width + samplePadding * 2
    readonly property real paddedHeight: height + samplePadding * 2

    visible: active && sourceItem !== null && GraphicsInfo.api !== GraphicsInfo.Software

    ShaderEffectSource {
        id: capture
        x: -root.samplePadding
        y: -root.samplePadding
        width: root.paddedWidth
        height: root.paddedHeight
        visible: false
        sourceItem: root.blurring ? root.sourceItem : null
        sourceRect: Qt.rect(root.sourceX - root.samplePadding, root.sourceY - root.samplePadding,
            root.paddedWidth, root.paddedHeight)
        // The blur discards detail, so half resolution is enough.
        textureSize: Qt.size(
            Math.max(1, Math.round(root.paddedWidth * Math.max(1.0, root.devicePixelRatio) * 0.5)),
            Math.max(1, Math.round(root.paddedHeight * Math.max(1.0, root.devicePixelRatio) * 0.5)))
        live: root.blurring
        hideSource: false
        smooth: true
        wrapMode: ShaderEffectSource.ClampToEdge
    }

    Item {
        id: maskShape
        width: root.paddedWidth
        height: root.paddedHeight
        visible: false

        Rectangle {
            x: root.samplePadding
            y: root.samplePadding
            width: root.width
            height: root.height
            radius: root.cornerRadius
            antialiasing: true
            color: "#ffffff"
        }
    }

    ShaderEffectSource {
        id: maskTexture
        sourceItem: root.blurring ? maskShape : null
        hideSource: true
        visible: false
    }

    MultiEffect {
        x: -root.samplePadding
        y: -root.samplePadding
        width: root.paddedWidth
        height: root.paddedHeight
        visible: root.blurring
        source: capture
        autoPaddingEnabled: false
        blurEnabled: true
        blur: 1.0
        blurMax: root.blurRadius
        saturation: AppearanceSettings.darkTheme ? 0.14 : 0.08
        maskEnabled: true
        maskSource: maskTexture
    }
}
