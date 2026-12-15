import QtQuick
import QtQuick.Effects
import Notes.Editor

// Frosted glass for controls that float above the canvas: the canvas behind it, blurred
// and tinted, with a light outline.
Item {
    id: root

    // Captured and blurred behind the surface. Must not contain this item.
    property Item backdropSource: null
    // The area of `backdropSource` behind this surface, grown by `blurPadding` on each side.
    property rect backdropRect: Qt.rect(0, 0, 1, 1)
    property real cornerRadius: 10
    // Pixels beyond the rounded mask, so the blur can sample across its edges.
    readonly property real blurPadding: 24
    // Translucent window styles show the desktop through the surface.
    property bool nativeBlurActive: false
    property color tint: Qt.rgba(0.10, 0.10, 0.12, blurAvailable ? 0.56 : 0.85)
    property color borderColor: Qt.rgba(1, 1, 1, 0.23)
    readonly property bool blurAvailable: GraphicsInfo.api !== GraphicsInfo.Software

    SystemPalette { id: colors }

    ShaderEffectSource {
        id: backdrop
        anchors.fill: mask
        visible: false
        sourceItem: root.blurAvailable && root.visible ? root.backdropSource : null
        sourceRect: root.backdropRect
        // Capture at 1x logical size: cheaper, and the blur radius is in texture pixels,
        // so a Retina-resolution capture would halve how strong the frosting looks.
        textureSize: Qt.size(Math.max(1, Math.round(mask.width)), Math.max(1, Math.round(mask.height)))
        smooth: true
        wrapMode: ShaderEffectSource.ClampToEdge
    }

    Item {
        id: mask
        anchors.fill: parent
        anchors.margins: -root.blurPadding
        visible: false
        layer.enabled: root.blurAvailable

        Rectangle {
            anchors.fill: parent
            anchors.margins: root.blurPadding
            radius: root.cornerRadius
        }
    }

    // Translucent window styles show the desktop through the surface, so blur it natively.
    NativeBlurRegion {
        anchors.fill: parent
        active: root.nativeBlurActive
        cornerRadius: root.cornerRadius
        blurRadius: GeneralSettings.sidebarBlurRadius
        dark: AppearanceSettings.darkTheme
    }

    // The canvas background is drawn by the window, outside the captured viewport, so the
    // capture is transparent between cards. Without an opaque base, blurred text becomes a
    // faint smear and the sharp text underneath shows straight through. Translucent window
    // styles skip it so the surface shows what is behind the window, like the sidebar.
    Rectangle {
        anchors.fill: parent
        radius: root.cornerRadius
        visible: root.blurAvailable && !AppearanceSettings.translucent
        color: colors.window
    }

    MultiEffect {
        anchors.fill: mask
        visible: root.blurAvailable
        source: backdrop
        autoPaddingEnabled: false
        blurEnabled: true
        blur: 1
        // The capture is at 1x while sidebars blur a half-resolution capture,
        // so two thirds of the setting keeps the default at the original 32.
        blurMax: Math.max(4, Math.round(GeneralSettings.sidebarBlurRadius * 2 / 3))
        maskEnabled: true
        maskSource: mask
    }

    Rectangle {
        anchors.fill: parent
        radius: root.cornerRadius
        color: root.tint
        border.color: root.borderColor
        Behavior on color {
            ColorAnimation { duration: 150; easing.type: Easing.OutCubic }
        }
    }
}
