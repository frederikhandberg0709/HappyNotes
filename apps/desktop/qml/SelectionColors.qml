import QtQuick
import Notes.Editor

QtObject {
    required property color accent
    readonly property color border: Qt.alpha(
        AppearanceSettings.darkTheme ? Qt.lighter(accent, 1.08) : Qt.darker(accent, 1.08), 0.24)
}
