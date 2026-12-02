import QtQuick
import Notes.Editor

Rectangle {
    id: background

    required property color baseColor
    required property color accentColor
    readonly property color selectionBorderColor: selectionColors.border

    SelectionColors {
        id: selectionColors
        accent: background.accentColor
    }

    color: Qt.alpha(baseColor, 0.64)

    Rectangle {
        anchors.fill: parent
        color: Qt.alpha(background.accentColor, AppearanceSettings.darkTheme ? 0.035 : 0.025)
    }
}
