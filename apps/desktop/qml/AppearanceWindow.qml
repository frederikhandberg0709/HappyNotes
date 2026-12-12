import QtQuick
import QtQuick.Controls
import Notes.Editor

ApplicationWindow {
    id: window

    property bool hideNativeTitle: false

    // The scene graph premultiplies the tint item for compositing over native
    // materials. Keep the render target's clear color fully transparent.
    color: "transparent"
    background: Rectangle {
        color: Qt.alpha(window.palette.window, AppearanceSettings.backgroundOpacity)
    }

    Component.onCompleted: AppearanceSettings.watchWindow(window, hideNativeTitle)
}
