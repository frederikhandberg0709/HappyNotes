pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls

Menu {
    id: windowMenu
    title: qsTr("&Window")

    property var targetWindow: null
    property bool modalBlocked: false
    property var windowList: []
    property var dynamicWindowItems: []

    readonly property bool windowActive: targetWindow !== null && targetWindow.active && !modalBlocked
    readonly property bool isFullScreen: targetWindow !== null && targetWindow.visibility === Window.FullScreen
    readonly property bool isMinimized: targetWindow !== null && targetWindow.visibility === Window.Minimized
    readonly property bool canManageGeometry: windowActive && !isFullScreen && !isMinimized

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

    function fillWindow() {
        if (!targetWindow || isFullScreen || isMinimized)
            return
        const s = targetWindow.screen
        if (!s || s.desktopAvailableWidth <= 0 || s.desktopAvailableHeight <= 0)
            return
        if (targetWindow.visibility === Window.Maximized)
            targetWindow.showNormal()
        targetWindow.x = s.virtualX
        targetWindow.y = s.virtualY
        targetWindow.width = s.desktopAvailableWidth
        targetWindow.height = s.desktopAvailableHeight
    }

    function centerWindow() {
        if (!targetWindow || isFullScreen || isMinimized)
            return
        const s = targetWindow.screen
        if (!s || s.desktopAvailableWidth <= 0 || s.desktopAvailableHeight <= 0)
            return
        if (targetWindow.visibility === Window.Maximized)
            targetWindow.showNormal()
        targetWindow.x = s.virtualX + Math.round((s.desktopAvailableWidth - targetWindow.width) / 2)
        targetWindow.y = s.virtualY + Math.round((s.desktopAvailableHeight - targetWindow.height) / 2)
    }

    function escapeMenuText(text) {
        return (text || "").replace(/&/g, "&&")
    }

    function rebuildWindowList() {
        for (let i = 0; i < dynamicWindowItems.length; ++i) {
            const oldItem = dynamicWindowItems[i]
            if (oldItem) {
                windowMenu.removeItem(oldItem)
                oldItem.destroy()
            }
        }
        const created = []
        const list = windowList || []
        for (let i = 0; i < list.length; ++i) {
            const entry = list[i]
            const item = windowEntryItemComponent.createObject(windowMenu, {
                entryWindowId: entry.windowId,
                entryIsLaunch: !!entry.isLaunch,
                entryActive: !!entry.active,
                text: escapeMenuText(entry.title || qsTr("Notes"))
            })
            if (item) {
                windowMenu.addItem(item)
                created.push(item)
            }
        }
        dynamicWindowItems = created
    }

    onWindowListChanged: rebuildWindowList()
    Component.onCompleted: rebuildWindowList()

    Component {
        id: windowEntryItemComponent
        MenuItem {
            id: entryItem
            property int entryWindowId: 0
            property bool entryIsLaunch: false
            property bool entryActive: false
            checkable: true
            checked: entryActive
            onTriggered: {
                checked = entryActive
                windowMenu.activateWindowRequested(entryWindowId, entryIsLaunch)
            }
        }
    }

    Action {
        text: qsTr("&Minimize")
        shortcut: "Ctrl+M"
        enabled: windowMenu.canManageGeometry
        onTriggered: if (windowMenu.targetWindow) windowMenu.targetWindow.showMinimized()
    }
    Action {
        text: qsTr("&Zoom")
        enabled: windowMenu.canManageGeometry
        onTriggered: windowMenu.toggleZoom()
    }
    Action {
        text: qsTr("&Fill")
        enabled: windowMenu.canManageGeometry
        onTriggered: windowMenu.fillWindow()
    }
    Action {
        text: qsTr("&Center")
        enabled: windowMenu.canManageGeometry
        onTriggered: windowMenu.centerWindow()
    }

    MenuSeparator {}

    Action {
        text: qsTr("&Bring All to Front")
        enabled: windowMenu.windowActive && windowMenu.windowList.length > 0
        onTriggered: windowMenu.bringAllToFrontRequested()
    }

    MenuSeparator {}
}
