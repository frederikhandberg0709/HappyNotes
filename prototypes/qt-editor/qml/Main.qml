import QtQuick
import Notes.Editor

QtObject {
    id: app

    readonly property WindowManager windowManager: WindowManager {}
    readonly property Component editorWindowComponent: Component { EditorWindow {} }
    readonly property Component launchWindowComponent: Component { LaunchWindow {} }

    property var editorWindows: ({})
    property var launchWindow: null
    property string editorLayoutMode: "continuous"
    property var windowMenuEntries: []

    function syncWindowMenu() {
        const entries = windowManager.windowMenuEntries() || []
        windowMenuEntries = entries
        const ids = Object.keys(editorWindows)
        for (let i = 0; i < ids.length; ++i) {
            const win = editorWindows[ids[i]]
            if (win)
                win.windowMenuEntries = entries
        }
        if (launchWindow !== null)
            launchWindow.windowMenuEntries = entries
        windowManager.syncNativeWindowMenu()
    }

    function restoreAndActivateWindow(win) {
        if (!win)
            return
        if (win.visibility === Window.Minimized)
            win.showNormal()
        else
            win.show()
        win.raise()
        win.requestActivate()
    }

    function activateWindow(targetWindowId, isLaunch) {
        if (isLaunch) {
            restoreAndActivateWindow(launchWindow)
            return
        }
        const target = editorWindows[targetWindowId]
        if (target)
            restoreAndActivateWindow(target)
    }

    function bringAllWindowsToFront(activeWindowId, activeIsLaunch) {
        let frontWindow = null
        const ids = Object.keys(editorWindows)
        for (let i = 0; i < ids.length; ++i) {
            const win = editorWindows[ids[i]]
            if (!win)
                continue
            if (!activeIsLaunch && win.windowId === activeWindowId) {
                frontWindow = win
                continue
            }
            if (win.visibility !== Window.Minimized)
                win.raise()
        }
        if (launchWindow !== null) {
            if (activeIsLaunch) {
                frontWindow = launchWindow
            } else if (launchWindow.visibility !== Window.Minimized) {
                launchWindow.raise()
            }
        }
        if (frontWindow) {
            frontWindow.raise()
            frontWindow.requestActivate()
        }
    }

    function setEditorLayoutMode(mode) {
        const normalized = mode === "page" ? "page" : "continuous"
        if (editorLayoutMode === normalized)
            return
        editorLayoutMode = normalized
        const ids = Object.keys(editorWindows)
        for (let i = 0; i < ids.length; ++i) {
            const win = editorWindows[ids[i]]
            if (win)
                win.editorLayoutMode = normalized
        }
    }

    function activeEditorWindow() {
        const activeId = windowManager.activeWindowId()
        if (activeId > 0 && editorWindows[activeId])
            return editorWindows[activeId]
        const ids = Object.keys(editorWindows)
        return ids.length > 0 ? editorWindows[ids[ids.length - 1]] : null
    }

    function positionEditorWindow(win, sourceWindow, cascadeStep) {
        const refScreen = (sourceWindow && sourceWindow.screen) ? sourceWindow.screen : win.screen
        const virtualX = refScreen ? refScreen.virtualX : 0
        const virtualY = refScreen ? refScreen.virtualY : 0
        const availW = refScreen ? refScreen.desktopAvailableWidth : 0
        const availH = refScreen ? refScreen.desktopAvailableHeight : 0

        const stepPx = 28
        if (sourceWindow) {
            let nextX = sourceWindow.x + stepPx
            let nextY = sourceWindow.y + stepPx
            if (availW > 0 && nextX + win.width > virtualX + availW)
                nextX = virtualX + 40
            if (availH > 0 && nextY + win.height > virtualY + availH)
                nextY = virtualY + 40
            win.x = nextX
            win.y = nextY
        } else if (availW > 0 && availH > 0) {
            const offset = (cascadeStep % 6) * stepPx
            let nextX = virtualX + Math.round((availW - win.width) / 2) + offset
            let nextY = virtualY + Math.round((availH - win.height) / 2) + offset
            if (nextX + win.width > virtualX + availW)
                nextX = virtualX + 40
            if (nextY + win.height > virtualY + availH)
                nextY = virtualY + 40
            win.x = nextX
            win.y = nextY
        }
    }

    function openEditorWindow(folderUrl, options) {
        const opts = options || ({})
        const info = windowManager.registerWindow(folderUrl || "")
        const windowId = info.windowId
        const registeredFolder = info.folderUrl || ""

        const win = editorWindowComponent.createObject(app, {
            windowId: windowId,
            useSampleText: !!opts.useSampleText,
            editorLayoutMode: app.editorLayoutMode,
            windowMenuEntries: app.windowMenuEntries
        })
        if (!win) {
            windowManager.unregisterWindow(windowId)
            return null
        }

        editorWindows[windowId] = win

        win.newWindowRequested.connect(function(sourceId) {
            app.openNewWindowForSource(sourceId)
        })
        win.launchWindowRequested.connect(function() {
            app.openLaunchWindow()
        })
        win.openFileInNewWindowRequested.connect(function(sourceId, entry) {
            app.openFileInNewWindow(sourceId, entry)
        })
        win.itemRenamedGlobally.connect(function(sourceId, oldUrl, newUrl, newName, isDir) {
            const ids = Object.keys(editorWindows)
            for (let i = 0; i < ids.length; ++i) {
                const other = editorWindows[ids[i]]
                if (other && other.windowId !== sourceId)
                    other.applyItemRenamed(oldUrl, newUrl, newName, isDir)
            }
        })
        win.itemsMovedGlobally.connect(function(sourceId, movedItems) {
            const ids = Object.keys(editorWindows)
            for (let i = 0; i < ids.length; ++i) {
                const other = editorWindows[ids[i]]
                if (other && other.windowId !== sourceId)
                    other.applyItemsMoved(movedItems)
            }
        })
        win.itemTrashedGlobally.connect(function(sourceId, targetUrl, isDir) {
            const ids = Object.keys(editorWindows)
            for (let i = 0; i < ids.length; ++i) {
                const other = editorWindows[ids[i]]
                if (other && other.windowId !== sourceId)
                    other.applyItemTrashed(targetUrl, isDir)
            }
        })
        win.windowActivated.connect(function(id) {
            windowManager.setActiveWindow(id)
        })
        win.folderChanged.connect(function(id, url) {
            windowManager.setWindowFolder(id, url)
        })
        win.editorLayoutModeRequested.connect(function(mode) {
            app.setEditorLayoutMode(mode)
        })
        win.windowTitleChanged.connect(function() {
            windowManager.setWindowTitle(windowId, win.title)
        })
        win.bringAllToFrontRequested.connect(function() {
            app.bringAllWindowsToFront(windowId, false)
        })
        win.activateWindowRequested.connect(function(targetId, isLaunch) {
            app.activateWindow(targetId, isLaunch)
        })
        win.windowClosed.connect(function(id) {
            delete editorWindows[id]
            windowManager.unregisterWindow(id)
            Qt.callLater(function() { win.destroy() })
        })

        windowManager.setWindowTitle(windowId, win.title)
        syncWindowMenu()

        positionEditorWindow(win, opts.sourceWindow || null, info.cascadeStep)

        if (registeredFolder.length > 0) {
            if (!win.openFolder(registeredFolder))
                windowManager.setWindowFolder(windowId, "")
        }

        if (opts.initialFile && opts.initialFile.url)
            win.requestOpenFile(opts.initialFile)

        win.show()
        win.raise()
        win.requestActivate()
        windowManager.syncNativeWindowMenu()
        return win
    }

    function openNewWindowForSource(sourceWindowId) {
        const sourceWindow = (sourceWindowId > 0 && editorWindows[sourceWindowId])
            ? editorWindows[sourceWindowId]
            : activeEditorWindow()
        const folderUrl = sourceWindowId > 0
            ? windowManager.folderForWindow(sourceWindowId)
            : windowManager.activeWindowFolder()
        openEditorWindow(folderUrl, {
            useSampleText: false,
            sourceWindow: sourceWindow
        })
    }

    function openFileInNewWindow(sourceWindowId, entry) {
        if (!entry || !entry.url)
            return
        const sourceWindow = (sourceWindowId > 0 && editorWindows[sourceWindowId])
            ? editorWindows[sourceWindowId]
            : activeEditorWindow()
        const folderUrl = sourceWindowId > 0
            ? windowManager.folderForWindow(sourceWindowId)
            : windowManager.activeWindowFolder()
        openEditorWindow(folderUrl, {
            useSampleText: false,
            sourceWindow: sourceWindow,
            initialFile: entry
        })
    }

    function openLaunchWindow() {
        if (launchWindow !== null) {
            launchWindow.raiseAndActivate()
            return
        }

        const win = launchWindowComponent.createObject(app, {
            windowMenuEntries: app.windowMenuEntries
        })
        if (!win)
            return

        launchWindow = win
        windowManager.setLaunchWindowTitle(win.title)
        windowManager.setLaunchWindowOpen(true)
        windowManager.setLaunchWindowActive(true)

        win.windowTitleChanged.connect(function() {
            windowManager.setLaunchWindowTitle(win.title)
        })
        win.activeChanged.connect(function() {
            if (win.active)
                windowManager.setLaunchWindowActive(true)
        })
        win.bringAllToFrontRequested.connect(function() {
            app.bringAllWindowsToFront(0, true)
        })
        win.activateWindowRequested.connect(function(targetId, isLaunch) {
            app.activateWindow(targetId, isLaunch)
        })

        win.folderSelected.connect(function(folderUrl) {
            const validation = windowManager.validateFolder(folderUrl)
            if (!validation.ok) {
                win.showError(
                    qsTr("Could not open folder"),
                    validation.error || qsTr("Could not read folder.")
                )
                return
            }

            // Show the new editor window before closing the launch window so
            // Qt's quitOnLastWindowClosed never exits during the handoff.
            const created = app.openEditorWindow(validation.url, {
                useSampleText: false,
                sourceWindow: app.activeEditorWindow()
            })
            if (created)
                win.close()
        })

        win.windowClosed.connect(function() {
            if (launchWindow === win)
                launchWindow = null
            windowManager.setLaunchWindowOpen(false)
            Qt.callLater(function() { win.destroy() })
        })

        syncWindowMenu()
        win.centerOnScreen()
        win.raiseAndActivate()
        windowManager.syncNativeWindowMenu()
    }

    Component.onCompleted: {
        windowManager.revisionChanged.connect(app.syncWindowMenu)
        openEditorWindow("", { useSampleText: true })
    }
}
