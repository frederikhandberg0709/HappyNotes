pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls

Menu {
    id: helpMenu
    title: qsTr("&Help")

    property var targetWindow: null
    property bool modalBlocked: false

    readonly property bool windowActive: targetWindow !== null && targetWindow.active && !modalBlocked

    signal keyboardShortcutsRequested()
    signal markdownReferenceRequested()
    signal aboutRequested()

    Action {
        text: qsTr("&Keyboard Shortcuts…")
        shortcut: "Ctrl+/"
        enabled: helpMenu.windowActive
        onTriggered: helpMenu.keyboardShortcutsRequested()
    }
    Action {
        text: qsTr("&Markdown Reference…")
        enabled: helpMenu.windowActive
        onTriggered: helpMenu.markdownReferenceRequested()
    }

    MenuSeparator {}

    Action {
        text: qsTr("&About HappyNotes")
        enabled: helpMenu.windowActive
        onTriggered: helpMenu.aboutRequested()
    }
}
