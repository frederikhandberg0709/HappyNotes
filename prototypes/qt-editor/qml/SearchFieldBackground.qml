import QtQuick

Rectangle {
    required property color inkColor
    required property color accentColor
    required property bool darkMode
    required property bool hovered
    required property bool focused
    property bool invalid: false

    radius: 7
    antialiasing: true
    color: Qt.alpha(inkColor, hovered || focused
        ? (darkMode ? 0.12 : 0.085)
        : (darkMode ? 0.08 : 0.055))
    border.width: 1
    border.color: invalid ? "#ef4444"
        : focused ? Qt.alpha(accentColor, 0.72)
        : Qt.alpha(inkColor, hovered ? 0.23 : 0.10)

    Behavior on color {
        ColorAnimation { duration: 140; easing.type: Easing.OutCubic }
    }
    Behavior on border.color {
        ColorAnimation { duration: 140; easing.type: Easing.OutCubic }
    }
}
