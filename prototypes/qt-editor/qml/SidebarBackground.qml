import QtQuick
import Notes.Editor

Rectangle {
    id: background

    required property color baseColor
    required property color accentColor
    property real cornerRadius: 0
    property bool floatingStyle: false
    // Lets a SidebarBlurBackdrop underneath show through the floating card.
    property bool blurBehind: false
    // Floating cards brighten their outline while the pointer is over them.
    property bool hovered: false
    readonly property color selectionBorderColor: selectionColors.border

    SelectionColors {
        id: selectionColors
        accent: background.accentColor
    }

    radius: cornerRadius
    antialiasing: cornerRadius > 0
    // Sidebars use the Sidebar opacity setting whenever something shows through them.
    // In the solid style, floating cards without blur stay near-opaque to keep text
    // legible and docked sidebars keep a light tint over the window color.
    color: Qt.alpha(baseColor, AppearanceSettings.translucent || (floatingStyle && blurBehind)
        ? GeneralSettings.sidebarOpacity
        : (floatingStyle ? 0.98 : 0.64))
    border.width: floatingStyle ? 1 : 0
    border.color: Qt.alpha(palette.windowText, floatingStyle && hovered
        ? (AppearanceSettings.darkTheme ? 0.24 : 0.18)
        : (AppearanceSettings.darkTheme ? 0.14 : 0.10))

    Behavior on border.color {
        ColorAnimation {
            duration: 140
            easing.type: Easing.OutCubic
        }
    }

    Rectangle {
        anchors.fill: parent
        radius: background.cornerRadius
        antialiasing: background.cornerRadius > 0
        color: Qt.alpha(background.accentColor, AppearanceSettings.darkTheme ? 0.035 : 0.025)
    }
}
