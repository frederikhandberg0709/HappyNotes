pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls

Menu {
    id: windowMenu
    title: qsTr("&Window")

    property var targetWindow: null
    property bool modalBlocked: false
    property bool canMoveTabToNewWindow: false
    property var windowList: []
    property int preFullScreenVisibility: Window.Windowed

    readonly property bool windowActive: targetWindow !== null && targetWindow.active && !modalBlocked
    readonly property bool isFullScreen: targetWindow !== null && targetWindow.visibility === Window.FullScreen
    readonly property bool isMinimized: targetWindow !== null && targetWindow.visibility === Window.Minimized

    signal moveTabToNewWindowRequested()
    signal cycleWindowRequested()
    signal bringAllToFrontRequested()
    signal activateWindowRequested(int windowId, bool isLaunch)

    function toggleZoom() {
        if (!targetWindow || isFullScreen || isMinimized)
            return
        if (targetWindow.visibility === Window.Maximized)
            targetWindow.showNormal()
        else
            targetWindow.showMaximized()
    }

    function toggleFullScreen() {
        if (!targetWindow)
            return
        if (targetWindow.visibility === Window.FullScreen) {
            if (preFullScreenVisibility === Window.Maximized)
                targetWindow.showMaximized()
            else
                targetWindow.showNormal()
        } else {
            preFullScreenVisibility = targetWindow.visibility === Window.Maximized
                ? Window.Maximized
                : Window.Windowed
            targetWindow.showFullScreen()
        }
    }

    function escapeMenuText(text) {
        return (text || "").replace(/&/g, "&&")
    }

    function windowListInsertIndex(offset) {
        for (let i = 0; i < windowMenu.count; ++i) {
            if (windowMenu.itemAt(i) === windowListSeparator)
                return Math.min(i + 1 + offset, windowMenu.count)
        }
        return windowMenu.count
    }

    Action {
        text: qsTr("&Minimize")
        shortcut: "Ctrl+M"
        enabled: windowMenu.windowActive && !windowMenu.isFullScreen && !windowMenu.isMinimized
        onTriggered: if (windowMenu.targetWindow) windowMenu.targetWindow.showMinimized()
    }
    Action {
        text: qsTr("&Zoom")
        enabled: windowMenu.windowActive && !windowMenu.isFullScreen && !windowMenu.isMinimized
        onTriggered: windowMenu.toggleZoom()
    }
    Action {
        text: windowMenu.isFullScreen ? qsTr("Exit &Full Screen") : qsTr("Enter &Full Screen")
        shortcut: StandardKey.FullScreen
        enabled: windowMenu.windowActive
        onTriggered: windowMenu.toggleFullScreen()
    }

    MenuSeparator {}

    Action {
        text: qsTr("Move Tab to &New Window")
        enabled: windowMenu.windowActive && windowMenu.canMoveTabToNewWindow
        onTriggered: windowMenu.moveTabToNewWindowRequested()
    }
    Action {
        text: qsTr("Cycle Through &Windows")
        shortcut: Qt.platform.os === "osx" ? "" : "Ctrl+`"
        enabled: windowMenu.windowActive && windowMenu.windowList.length > 1
        onTriggered: windowMenu.cycleWindowRequested()
    }
    Action {
        text: qsTr("&Bring All to Front")
        enabled: windowMenu.windowActive && windowMenu.windowList.length > 0
        onTriggered: windowMenu.bringAllToFrontRequested()
    }

    MenuSeparator {
        id: windowListSeparator
    }

    Instantiator {
        model: windowMenu.windowList
        delegate: MenuItem {
            required property var modelData
            text: windowMenu.escapeMenuText(modelData.title)
            checkable: true
            checked: !!modelData.active
            onTriggered: {
                checked = Qt.binding(function() { return !!modelData.active })
                windowMenu.activateWindowRequested(modelData.windowId, !!modelData.isLaunch)
            }
        }
        onObjectAdded: function(index, object) {
            windowMenu.insertItem(windowMenu.windowListInsertIndex(index), object)
        }
        onObjectRemoved: function(index, object) {
            if (object)
                windowMenu.removeItem(object)
        }
    }
}
