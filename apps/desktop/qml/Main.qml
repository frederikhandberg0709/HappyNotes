import QtQuick
import QtQuick.Dialogs as NativeDialogs
import Notes.Editor

QtObject {
    id: app

    readonly property WindowManager windowManager: WindowManager {}
    readonly property SpaceRegistry spaceRegistry: SpaceRegistry {}
    readonly property AppLifecycle appLifecycle: AppLifecycle {
        onQuitRequested: app.handleOsQuitRequested()
        onQuitAborted: app.handleOsQuitAborted()
        onReopenRequested: app.handleReopenRequested()
        onNewWindowRequested: app.handleAppNewWindowRequested()
        onShowAllSpacesRequested: app.handleAppShowAllSpacesRequested()
        onOpenFileRequested: app.handleAppOpenFileRequested()
        onOpenFolderRequested: app.handleAppOpenFolderRequested()
    }
    readonly property NativeDialogs.FileDialog appOpenFileDialog: NativeDialogs.FileDialog {
        title: qsTr("Open File")
        nameFilters: [qsTr("Notes and canvases (*.md *.markdown *.canvas.json)"), qsTr("All files (*)")]
        onAccepted: {
            const error = app.openFileFromLaunch(selectedFile)
            if (error.length > 0)
                app.showAppError(qsTr("Could not open file"), error)
        }
    }
    readonly property NativeDialogs.FolderDialog appOpenFolderDialog: NativeDialogs.FolderDialog {
        title: qsTr("Open Folder as Space")
        onAccepted: {
            const error = app.openSpace(selectedFolder.toString(), {})
            if (error.length > 0)
                app.showAppError(qsTr("Could not open Space"), error)
        }
    }
    readonly property NativeDialogs.MessageDialog appErrorDialog: NativeDialogs.MessageDialog {
        buttons: NativeDialogs.MessageDialog.Ok
    }
    readonly property Timer geometryPersistTimer: Timer {
        interval: 250
        repeat: false
        onTriggered: windowManager.persistSessionNow()
    }
    readonly property Component editorWindowComponent: Component { EditorWindow {} }
    readonly property Component launchWindowComponent: Component { LaunchWindow {} }

    readonly property SettingsWindow settingsWindow: SettingsWindow {
        editorLayoutMode: app.editorLayoutMode
        activeWorkspaceFolder: app.activeWorkspaceFolder
        onEditorLayoutModeRequested: mode => app.setEditorLayoutMode(mode)
    }
    readonly property Connections settingsRequests: Connections {
        target: AppearanceSettings
        function onOpenRequested() { app.openSettings() }
        function onOpenAboutRequested() { app.openSettings(SettingsWindow.About) }
    }

    // Keep the creation context and QObject parent alive when a view moves between windows.
    readonly property Item tabViewStorage: Item {}
    readonly property Component noteTabComponent: Component {
        NoteTabView {
            required property var tabHost
            anchors.fill: parent
            topInset: tabHost.tabBarHeight
            pageTopGap: tabHost.editorPageTopGap
            leftInset: tabHost.editorLeftInset
            rightInset: tabHost.editorRightInset
            scrollBarOverlay: tabHost.tabScrollBarOverlay
            windowActive: tabHost.active
            linkModifierHeld: app.appLifecycle.linkModifierHeld
            modalBlocked: tabHost.modalBlocked
            bottomControlsSuppressed: tabHost.actionPromptActive
            tooltipHost: tabHost
            searchDocked: tabHost.searchDocked
            devicePixelRatio: tabHost.screen ? tabHost.screen.devicePixelRatio : 1.0
            workspaceDirectory: tabHost.workspaceDirectory
            editorLayoutMode: tabHost.editorLayoutMode
            paragraphFocusEnabled: tabHost.paragraphFocusEnabled
            baseFontSize: tabHost.font.pointSize
            onMetadataChanged: (id, title, url, modified) =>
                tabHost.tabRegistry.updateTab(id, title, url || "", modified)
            onFileError: (heading, message) => tabHost.showFileError(heading, message)
            onToastRequested: (heading, message, isError) => tabHost.showToast(heading, message, isError)
            onActionToastRequested: (heading, message, actionLabel, onConfirm, onDismiss, iconName) =>
                tabHost.showActionToast(heading, message, actionLabel, onConfirm, onDismiss, iconName)
            onActionPromptConfirmRequested: tabHost.confirmActionToast()
            onActionPromptDismissRequested: tabHost.dismissActionToast()
            onFileSavedAs: url => tabHost.revealSavedTabFile(url)
            onSnapshotRequested: url => tabHost.queueMarkdownSnapshot(url)
            onNoteLinkRequested: url => tabHost.openFileInTab(url, "", "note")
        }
    }
    readonly property Component canvasTabComponent: Component {
        CanvasTabView {
            required property var tabHost
            anchors.fill: parent
            topInset: tabHost.tabBarHeight
            leftInset: tabHost.editorLeftInset
            rightInset: tabHost.editorRightInset
            workspaceFolder: tabHost.workspaceFolder
            workspaceDirectory: tabHost.workspaceDirectory
            textBaseFontSize: tabHost.font.pointSize
            linkModifierHeld: app.appLifecycle.linkModifierHeld
            modalBlocked: tabHost.modalBlocked
            bottomControlsSuppressed: tabHost.actionPromptActive
            tooltipHost: tabHost
            onMetadataChanged: (id, title, url, modified) =>
                tabHost.tabRegistry.updateTab(id, title, url, modified)
            onFileError: (heading, message) => tabHost.showFileError(heading, message)
            onMissingFileError: (heading, message, fileName, fileExtension) =>
                tabHost.showFileError(heading, message, fileName, fileExtension)
            onToastRequested: (heading, message, isError) => tabHost.showToast(heading, message, isError)
            onActionToastRequested: (heading, message, actionLabel, onConfirm, onDismiss, iconName) =>
                tabHost.showActionToast(heading, message, actionLabel, onConfirm, onDismiss, iconName)
            onActionPromptConfirmRequested: tabHost.confirmActionToast()
            onActionPromptDismissRequested: tabHost.dismissActionToast()
            onFileSavedAs: url => tabHost.revealSavedTabFile(url)
            onFileRequested: url => tabHost.openFileInTab(url, "", "")
            onRevealRequested: url => tabHost.revealUrlInFileManager(url)
            onMarkdownSaved: url => tabHost.refreshNoteFromCanvas(url)
            onSnapshotRequested: url => tabHost.queueCanvasSnapshot(url)
            onItemRenamed: (oldUrl, newUrl, newName, isDir) =>
                tabHost.handleCanvasItemRenamed(oldUrl, newUrl, newName, isDir)
            onWorkspaceRefreshRequested: {
                if (tabHost.workspaceFolder.toString().length > 0)
                    tabHost.refreshFolder(tabHost.workspaceFolder, false, true)
            }
        }
    }
    readonly property Component imageTabComponent: Component {
        ImageTabView {
            required property var tabHost
            anchors.fill: parent
            topInset: tabHost.tabBarHeight
            leftInset: tabHost.editorLeftInset
            rightInset: tabHost.editorRightInset
            modalBlocked: tabHost.modalBlocked
        }
    }
    readonly property Component videoTabComponent: Component {
        VideoTabView {
            required property var tabHost
            anchors.fill: parent
            topInset: tabHost.tabBarHeight
            leftInset: tabHost.editorLeftInset
            rightInset: tabHost.editorRightInset
            windowModalBlocked: tabHost.modalBlocked
        }
    }

    property var editorWindows: ({})
    property var editorWindowOrder: []
    property var launchWindow: null
    property string editorLayoutMode: "page"
    property string activeWorkspaceFolder: ""
    property var windowMenuEntries: []
    property bool quitPromptActive: false
    property var tabDropSource: null
    property var tabDropTarget: null
    property point tabDropPoint
    property real tabDropGrabOffset: 0

    readonly property Window tabDragPreview: Window {
        flags: Qt.ToolTip | Qt.FramelessWindowHint | Qt.WindowTransparentForInput
               | Qt.WindowDoesNotAcceptFocus | Qt.NoDropShadowWindowHint
        color: "transparent"
        height: 29

        Rectangle {
            anchors.fill: parent
            radius: height / 2
            color: Qt.lighter(palette.window, 1.12)
            border.color: Qt.alpha(palette.windowText, 0.25)
            border.width: 1

            FileDisplayNameLabel {
                id: floatingTabLabel
                anchors.fill: parent
                anchors.leftMargin: 13
                anchors.rightMargin: 13
                verticalAlignment: Text.AlignVCenter
                elideMode: Text.ElideMiddle
                font.pixelSize: 12
                baseColor: palette.windowText
                extensionColor: Qt.alpha(palette.windowText, 0.55)
            }
        }
    }

    function tabDropWindow(source, point) {
        for (let i = editorWindowOrder.length - 1; i >= 0; --i) {
            const candidate = editorWindows[editorWindowOrder[i]]
            if (!candidate || !candidate.visible || candidate.visibility === Window.Minimized
                    || candidate.closedNotified)
                continue
            const bar = candidate.tabNavigation
            const local = bar.mapFromGlobal(point.x, point.y)
            const snapRange = bar.snapDistance + (candidate === tabDropTarget ? 6 : 0)
            if (candidate !== source && !candidate.modalBlocked && bar.visible
                    && bar.distanceFromBar(local) <= snapRange)
                return candidate

            // A window in front owns the point even if its tab bar is farther away.
            if (point.x >= candidate.x && point.x < candidate.x + candidate.width
                    && point.y >= candidate.y && point.y < candidate.y + candidate.height)
                break
        }
        return null
    }

    function updateTabDrop(source, tabId, point, grabOffset, pillWidth) {
        const info = source.tabRegistry.tabById(tabId)
        if (!info)
            return

        const target = tabDropWindow(source, point)
        const canAttach = target && (!info.fileUrl || !target.tabRegistry.findTabIdByUrl(info.fileUrl))
        const wasSnapped = tabDropTarget && tabDropTarget.tabNavigation.incomingTabIndex >= 0
        if (tabDropTarget && tabDropTarget !== target)
            tabDropTarget.tabNavigation.incomingTabIndex = -1
        if (target)
            target.tabNavigation.incomingTabIndex = canAttach ? target.tabNavigation.dropIndexAt(point) : -1
        if (canAttach && (!wasSnapped || target !== tabDropTarget))
            source.tabRegistry.tabDragHaptic(true)

        tabDropSource = source
        tabDropTarget = target
        tabDropPoint = point
        tabDropGrabOffset = grabOffset

        const previewPoint = canAttach
            ? target.tabNavigation.snapPoint(target.tabNavigation.incomingTabIndex, pillWidth)
            : Qt.point(point.x - grabOffset, point.y - tabDragPreview.height / 2)
        floatingTabLabel.baseName = info.baseName || info.title
        floatingTabLabel.visibleExtension = info.visibleExtension || ""
        tabDragPreview.width = pillWidth
        tabDragPreview.x = Math.round(previewPoint.x)
        tabDragPreview.y = Math.round(previewPoint.y)
        tabDragPreview.visible = true
    }

    function pendingTabDrop(source) {
        if (source !== tabDropSource)
            return null
        return {
            target: tabDropTarget,
            index: tabDropTarget ? tabDropTarget.tabNavigation.incomingTabIndex : -1,
            point: tabDropPoint,
            grabOffset: tabDropGrabOffset
        }
    }

    function clearTabDrop(source) {
        if (source !== tabDropSource)
            return
        if (tabDropTarget)
            tabDropTarget.tabNavigation.incomingTabIndex = -1
        tabDragPreview.hide()
        tabDropSource = null
        tabDropTarget = null
    }

    function positionTornOffWindow(win, drop) {
        const point = drop.point
        const screens = Qt.application.screens
        const screen = screens.find(s => point.x >= s.virtualX && point.x < s.virtualX + s.width
            && point.y >= s.virtualY && point.y < s.virtualY + s.height)
        if (!screen)
            return
        const x = point.x - drop.grabOffset - 24
        const y = point.y - 20
        const availableWidth = Math.min(screen.width, screen.desktopAvailableWidth)
        const availableHeight = Math.min(screen.height, screen.desktopAvailableHeight)
        win.x = Math.round(Math.max(screen.virtualX,
            Math.min(x, screen.virtualX + availableWidth - win.width)))
        win.y = Math.round(Math.max(screen.virtualY + 28,
            Math.min(y, screen.virtualY + availableHeight - win.height)))
    }

    function commitTabDrop(source, tabId, drop) {
        if (!drop || !source || source.closedNotified || source.modalBlocked
                || quitPromptActive || windowManager.isQuitting() || !source.tabRegistry.tabById(tabId))
            return
        if (drop.target && (drop.index < 0 || drop.target.closedNotified || drop.target.modalBlocked))
            return

        // Persist the completed move as one session update.
        windowManager.setRestoringSession(true)
        try {
            if (drop.target) {
                if (!source.moveTabTo(drop.target, tabId, drop.index))
                    return
                restoreAndActivateWindow(drop.target)
                if (drop.target.activeNoteView)
                    Qt.callLater(drop.target.activeNoteView.focusEditor)
                if (source.tornOffWindow && source.tabRegistry.tabCount === 0)
                    source.close()
            } else if (source.tornOffWindow && source.tabRegistry.tabCount === 1
                       && source.visibility === Window.Windowed) {
                positionTornOffWindow(source, drop)
            } else {
                const win = openEditorWindow(source.workspaceFolder, {
                    sourceWindow: source,
                    tabDrop: drop,
                    transferTabId: tabId
                })
                if (win && win.activeNoteView)
                    Qt.callLater(win.activeNoteView.focusEditor)
            }
        } finally {
            windowManager.setRestoringSession(false)
        }
    }

    function createTabView(kind, host, tabId, fileUrl, fileName) {
        const component = kind === "note" ? noteTabComponent
            : kind === "canvas" ? canvasTabComponent
            : kind === "image" ? imageTabComponent : videoTabComponent
        const properties = { tabHost: host, tabId: tabId, visible: false, isCurrentTab: false }
        if (kind === "image" || kind === "video") {
            properties.fileUrl = fileUrl || ""
            properties.fileName = fileName || ""
        }
        const view = component.createObject(tabViewStorage, properties)
        if (view)
            view.parent = host.tabViewContainer
        return view
    }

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

    function allOpenCanvasFileUrls() {
        const urls = []
        const ids = Object.keys(editorWindows)
        for (let i = 0; i < ids.length; ++i) {
            const win = editorWindows[ids[i]]
            if (win && win.openCanvasFileUrls)
                urls.push(...win.openCanvasFileUrls())
        }
        return urls
    }

    function syncActiveWorkspaceFolder() {
        const win = activeEditorWindow()
        const folder = win ? (win.workspaceFolder || "") : ""
        activeWorkspaceFolder = folder.toString()
    }

    function openSettings(page) {
        if (quitPromptActive)
            return
        syncActiveWorkspaceFolder()
        if (page !== undefined)
            settingsWindow.showPage(page)
        restoreAndActivateWindow(settingsWindow)
    }

    function showAppError(heading, message) {
        appErrorDialog.title = heading
        appErrorDialog.text = message
        appErrorDialog.open()
    }

    function hasAnyOpenWindow() {
        return sortedEditorWindowIds().length > 0
            || launchWindow !== null
            || settingsWindow.visible
    }

    function handleReopenRequested() {
        if (quitPromptActive || windowManager.isQuitting())
            return
        if (hasAnyOpenWindow())
            return
        openLaunchWindow()
    }

    function handleAppNewWindowRequested() {
        if (quitPromptActive || windowManager.isQuitting())
            return
        if (sortedEditorWindowIds().length > 0)
            openNewWindowForSource(0)
        else
            openLaunchWindow()
    }

    function handleAppShowAllSpacesRequested() {
        if (quitPromptActive || windowManager.isQuitting())
            return
        openLaunchWindow()
    }

    function handleAppOpenFileRequested() {
        if (quitPromptActive || windowManager.isQuitting())
            return
        appOpenFileDialog.open()
    }

    function handleAppOpenFolderRequested() {
        if (quitPromptActive || windowManager.isQuitting())
            return
        appOpenFolderDialog.open()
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
        if (editorLayoutMode === mode)
            return
        editorLayoutMode = mode
        windowManager.setEditorLayoutMode(mode)
    }

    function sortedEditorWindowIds() {
        return Object.keys(editorWindows)
            .map(function(key) { return Number(key) })
            .filter(function(id) { return id > 0 && !!editorWindows[id] })
            .sort(function(a, b) { return a - b })
    }

    function syncAllWindowsSessionState() {
        const ids = sortedEditorWindowIds()
        for (let i = 0; i < ids.length; ++i) {
            const win = editorWindows[ids[i]]
            if (!win)
                continue
            windowManager.setWindowTabs(win.windowId, win.currentTabsSessionJson())
            windowManager.setWindowPanels(win.windowId, win.currentPanelsSessionJson(), false)
            const geom = win.currentNormalGeometry()
            if (geom) {
                windowManager.setWindowGeometry(
                    win.windowId,
                    true,
                    geom.x,
                    geom.y,
                    geom.width,
                    geom.height,
                    false
                )
            }
        }
    }

    function dirtyEditorWindowIds() {
        const ids = sortedEditorWindowIds()
        const activeId = windowManager.activeWindowId()
        const ordered = []
        if (activeId > 0 && editorWindows[activeId])
            ordered.push(activeId)
        for (let i = 0; i < ids.length; ++i) {
            if (ids[i] !== activeId)
                ordered.push(ids[i])
        }

        const dirty = []
        for (let i = 0; i < ordered.length; ++i) {
            const win = editorWindows[ordered[i]]
            if (win && win.hasModifiedTabs())
                dirty.push(win.windowId)
        }
        return dirty
    }

    function handleOsQuitRequested() {
        if (quitPromptActive) {
            appLifecycle.quitAllowed = false
            return
        }

        syncAllWindowsSessionState()
        const dirty = dirtyEditorWindowIds()
        if (dirty.length === 0) {
            geometryPersistTimer.stop()
            windowManager.beginQuit()
            const ids = sortedEditorWindowIds()
            for (let i = 0; i < ids.length; ++i) {
                const win = editorWindows[ids[i]]
                if (win)
                    win.allowClose = true
            }
            appLifecycle.quitAllowed = true
            return
        }

        quitPromptActive = true
        appLifecycle.quitAllowed = false
        Qt.callLater(app.promptDirtyWindowsForQuit, dirty, 0)
    }

    function handleOsQuitAborted() {
        windowManager.cancelQuit()
        const ids = sortedEditorWindowIds()
        for (let i = 0; i < ids.length; ++i) {
            const win = editorWindows[ids[i]]
            if (win)
                win.allowClose = false
        }
    }

    function requestApplicationQuit() {
        if (quitPromptActive)
            return

        syncAllWindowsSessionState()
        const dirty = dirtyEditorWindowIds()
        if (dirty.length === 0) {
            finishApplicationQuit()
            return
        }

        quitPromptActive = true
        promptDirtyWindowsForQuit(dirty, 0)
    }

    function promptDirtyWindowsForQuit(windowIds, index) {
        if (!windowIds || index >= windowIds.length) {
            quitPromptActive = false
            finishApplicationQuit()
            return
        }
        const win = editorWindows[windowIds[index]]
        if (!win) {
            promptDirtyWindowsForQuit(windowIds, index + 1)
            return
        }
        restoreAndActivateWindow(win)
        win.promptUnsavedTabsForQuit(
            function() { app.promptDirtyWindowsForQuit(windowIds, index + 1) },
            function() { app.quitPromptActive = false }
        )
    }

    function finishApplicationQuit() {
        geometryPersistTimer.stop()
        syncAllWindowsSessionState()
        windowManager.beginQuit()

        const ids = sortedEditorWindowIds()
        for (let i = 0; i < ids.length; ++i) {
            const win = editorWindows[ids[i]]
            if (win) {
                win.allowClose = true
                win.close()
            }
        }
        if (launchWindow !== null)
            launchWindow.close()

        settingsWindow.close()
        appLifecycle.completeQuit()
    }

    function applySavedGeometry(win, geom) {
        if (!win || !geom || !geom.hasGeometry || geom.width < 320 || geom.height < 240)
            return false

        const screens = Qt.application.screens || []
        let targetScreen = null
        for (let i = 0; i < screens.length; ++i) {
            const s = screens[i]
            if (!s || s.desktopAvailableWidth <= 0 || s.desktopAvailableHeight <= 0)
                continue
            const sx1 = s.virtualX
            const sy1 = s.virtualY
            const sx2 = sx1 + s.desktopAvailableWidth
            const sy2 = sy1 + s.desktopAvailableHeight
            const overlapW = Math.min(geom.x + geom.width, sx2) - Math.max(geom.x, sx1)
            const overlapH = Math.min(geom.y + geom.height, sy2) - Math.max(geom.y, sy1)
            if (overlapW >= 80 && overlapH >= 40) {
                targetScreen = s
                break
            }
        }

        if (!targetScreen) {
            const fallback = win.screen
            if (fallback && fallback.desktopAvailableWidth > 0 && fallback.desktopAvailableHeight > 0) {
                win.width = Math.max(320, Math.min(geom.width, fallback.desktopAvailableWidth))
                win.height = Math.max(240, Math.min(geom.height, fallback.desktopAvailableHeight))
            } else {
                win.width = geom.width
                win.height = geom.height
            }
            return false
        }

        const clampedW = Math.max(320, Math.min(geom.width, targetScreen.desktopAvailableWidth))
        const clampedH = Math.max(240, Math.min(geom.height, targetScreen.desktopAvailableHeight))
        const clampedY = Math.max(targetScreen.virtualY, geom.y)
        win.width = clampedW
        win.height = clampedH
        win.x = geom.x
        win.y = clampedY
        win.lastNormalGeometry = {
            x: Math.round(win.x),
            y: Math.round(win.y),
            width: Math.round(win.width),
            height: Math.round(win.height)
        }
        return true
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
            sidebarShown: opts.sidebarShown ?? AppearanceSettings.sidebarShown,
            tabViewFactory: app,
            spaceRegistry: app.spaceRegistry,
            editorLayoutMode: Qt.binding(() => app.editorLayoutMode),
            windowMenuEntries: app.windowMenuEntries
        })
        if (!win) {
            windowManager.unregisterWindow(windowId)
            return null
        }

        editorWindows[windowId] = win
        editorWindowOrder.push(windowId)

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
            const sourceWin = editorWindows[sourceId]
            if (sourceWin) {
                sourceWin.rewriteClosedCanvasesForRelocations(
                    [{ oldUrl: oldUrl, newUrl: newUrl, isDir: !!isDir }],
                    app.allOpenCanvasFileUrls())
            }
        })
        win.itemsMovedGlobally.connect(function(sourceId, movedItems) {
            const ids = Object.keys(editorWindows)
            for (let i = 0; i < ids.length; ++i) {
                const other = editorWindows[ids[i]]
                if (other && other.windowId !== sourceId)
                    other.applyItemsMoved(movedItems)
            }
            const sourceWin = editorWindows[sourceId]
            if (sourceWin && movedItems && movedItems.length) {
                const relocations = []
                for (let i = 0; i < movedItems.length; ++i) {
                    const item = movedItems[i]
                    if (item && item.oldUrl && item.url)
                        relocations.push({ oldUrl: item.oldUrl, newUrl: item.url, isDir: !!item.isDir })
                }
                sourceWin.rewriteClosedCanvasesForRelocations(relocations, app.allOpenCanvasFileUrls())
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
        win.bookmarksChangedGlobally.connect(function(sourceId) {
            const ids = Object.keys(editorWindows)
            for (let i = 0; i < ids.length; ++i) {
                const other = editorWindows[ids[i]]
                if (other && other.windowId !== sourceId)
                    other.reloadBookmarks()
            }
        })
        win.windowActivated.connect(function(id) {
            editorWindowOrder = editorWindowOrder.filter(function(otherId) { return otherId !== id })
            editorWindowOrder.push(id)
            windowManager.setActiveWindow(id)
            app.syncActiveWorkspaceFolder()
        })
        win.folderChanged.connect(function(id, url) {
            windowManager.setWindowFolder(id, url)
            if (url.toString().length > 0)
                app.spaceRegistry.noteOpened(url)
            app.syncActiveWorkspaceFolder()
        })
        win.spaceLeaving.connect(function(id, spaceUrl, tabsJson) {
            app.spaceRegistry.rememberTabs(spaceUrl, tabsJson)
        })
        win.spaceSwitchRequested.connect(function(id, spaceUrl, newWindow) {
            const error = app.openSpace(spaceUrl, {
                sourceWindow: win,
                inPlace: !newWindow
            })
            if (error.length > 0)
                win.showFileError(qsTr("Could not open Space"), error)
        })
        win.tabsSessionChanged.connect(function(id, tabsJson) {
            windowManager.setWindowTabs(id, tabsJson)
        })
        win.panelsSessionChanged.connect(function(id, panelsJson, persistNow) {
            const changed = windowManager.setWindowPanels(id, panelsJson, persistNow)
            if (changed && !persistNow)
                geometryPersistTimer.restart()
        })
        win.sidebarShownChanged.connect(function() {
            windowManager.setWindowSidebarShown(windowId, win.sidebarShown)
        })
        windowManager.setWindowSidebarShown(windowId, win.sidebarShown)
        win.geometrySessionChanged.connect(function(id, hasGeometry, x, y, width, height) {
            if (windowManager.setWindowGeometry(id, hasGeometry, x, y, width, height, false))
                geometryPersistTimer.restart()
        })
        win.quitRequested.connect(function() {
            app.requestApplicationQuit()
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
        win.Component.destruction.connect(function() {
            windowManager.syncNativeWindowMenu()
        })
        win.windowClosed.connect(function(id) {
            app.clearTabDrop(win)
            if (tabDropTarget === win) {
                win.tabNavigation.incomingTabIndex = -1
                tabDropTarget = null
            }
            delete editorWindows[id]
            editorWindowOrder = editorWindowOrder.filter(function(otherId) { return otherId !== id })
            windowManager.unregisterWindow(id)
            app.syncActiveWorkspaceFolder()
            Qt.callLater(function() {
                win.destroy()
                windowManager.syncNativeWindowMenu()
            })
        })

        windowManager.setWindowTitle(windowId, win.title)
        syncWindowMenu()

        if (!opts.geometry || !applySavedGeometry(win, opts.geometry))
            positionEditorWindow(win, opts.sourceWindow || null, info.cascadeStep)
        if (opts.tabDrop)
            positionTornOffWindow(win, opts.tabDrop)

        if (registeredFolder.length > 0) {
            if (!win.openFolder(registeredFolder))
                windowManager.setWindowFolder(windowId, "")
        }
        syncActiveWorkspaceFolder()

        if (opts.transferTabId) {
            if (!opts.sourceWindow.moveTabTo(win, opts.transferTabId, 0)) {
                win.close()
                return null
            }
            win.tornOffWindow = true
        } else if (opts.savedTabs && opts.savedTabs.length > 0) {
            const selectedIdx = opts.selectedTabIndex !== undefined ? opts.selectedTabIndex : -1
            win.restoreSessionTabs(opts.savedTabs, selectedIdx)
        } else {
            if (opts.restoreSpaceTabs && registeredFolder.length > 0) {
                const saved = app.spaceRegistry.savedTabs(registeredFolder)
                if (saved && saved.tabs && saved.tabs.length > 0)
                    win.restoreSessionTabs(saved.tabs, saved.selectedTabIndex)
            }
            if (opts.initialFile && opts.initialFile.url)
                win.requestOpenFile(opts.initialFile)
        }

        if (opts.panels)
            win.restoreSessionPanels(opts.panels)

        win.show()
        if (opts.activate !== false) {
            win.raise()
            win.requestActivate()
        }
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
            sourceWindow: sourceWindow,
            initialFile: entry
        })
    }

    // The editor window currently showing a Space, or null.
    function windowForSpace(spaceUrl) {
        const ids = Object.keys(editorWindows)
        for (let i = 0; i < ids.length; ++i) {
            const win = editorWindows[ids[i]]
            const folder = win ? windowManager.folderForWindow(win.windowId) : ""
            if (folder.length > 0 && spaceRegistry.sameFolder(folder, spaceUrl))
                return win
        }
        return null
    }

    // Opens a Space. A window already showing it is brought to the front; otherwise the Space
    // replaces the source window's Space (`inPlace`) or opens in a new window.
    // Returns an error message, or "" on success.
    function openSpace(spaceUrl, options) {
        const opts = options || ({})
        const validation = spaceRegistry.validateFolder(spaceUrl)
        if (!validation.ok)
            return validation.error || qsTr("Could not read folder.")

        const existing = windowForSpace(validation.url)
        if (existing) {
            restoreAndActivateWindow(existing)
            if (opts.initialFile && opts.initialFile.url)
                existing.requestOpenFile(opts.initialFile)
            return ""
        }

        if (opts.inPlace && opts.sourceWindow) {
            opts.sourceWindow.switchSpace(validation.url)
            return ""
        }

        const created = openEditorWindow(validation.url, {
            sourceWindow: opts.sourceWindow || activeEditorWindow(),
            restoreSpaceTabs: true,
            initialFile: opts.initialFile || null
        })
        return created ? "" : qsTr("Could not open a new window.")
    }

    // Opens a file in the Space that contains it, or in a window without a Space.
    function openFileFromLaunch(fileUrl) {
        const entry = { url: fileUrl.toString(), name: "", kind: "" }
        const spaceUrl = spaceRegistry.spaceForFile(fileUrl)
        if (spaceUrl.length > 0)
            return openSpace(spaceUrl, { initialFile: entry })
        const created = openEditorWindow("", {
            sourceWindow: activeEditorWindow(),
            initialFile: entry
        })
        return created ? "" : qsTr("Could not open a new window.")
    }

    function openLaunchWindow() {
        if (launchWindow !== null) {
            launchWindow.raiseAndActivate()
            return
        }

        const win = launchWindowComponent.createObject(app, {
            windowMenuEntries: app.windowMenuEntries,
            spaceRegistry: app.spaceRegistry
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
        win.quitRequested.connect(function() {
            app.requestApplicationQuit()
        })

        // Show the new editor window before closing the launch window so
        // Qt's quitOnLastWindowClosed never exits during the handoff.
        win.spaceRequested.connect(function(spaceUrl) {
            const error = app.openSpace(spaceUrl, {})
            if (error.length > 0)
                win.showError(qsTr("Could not open Space"), error)
            else
                win.close()
        })
        win.fileRequested.connect(function(fileUrl) {
            const error = app.openFileFromLaunch(fileUrl)
            if (error.length > 0)
                win.showError(qsTr("Could not open file"), error)
            else
                win.close()
        })

        win.Component.destruction.connect(function() {
            windowManager.syncNativeWindowMenu()
        })
        win.windowClosed.connect(function() {
            if (launchWindow === win)
                launchWindow = null
            windowManager.setLaunchWindowOpen(false)
            Qt.callLater(function() {
                win.destroy()
                windowManager.syncNativeWindowMenu()
            })
        })

        syncWindowMenu()
        win.centerOnScreen()
        win.raiseAndActivate()
        windowManager.syncNativeWindowMenu()
    }

    function restoreSessionOrLaunch() {
        const session = windowManager.loadRestorableSession()
        const savedLayout = session?.editorLayoutMode ?? "page"
        const savedWindows = (session && session.windows) ? session.windows : []

        windowManager.setRestoringSession(true)
        editorLayoutMode = savedLayout
        windowManager.setEditorLayoutMode(savedLayout)

        if (savedWindows.length === 0) {
            windowManager.setRestoringSession(false)
            openLaunchWindow()
            return
        }

        const restored = []
        for (let i = 0; i < savedWindows.length; ++i) {
            const entry = savedWindows[i]
            const win = openEditorWindow(entry.folderUrl || "", {
                sidebarShown: entry.sidebarShown,
                savedTabs: entry.tabs || [],
                selectedTabIndex: entry.selectedTabIndex !== undefined ? entry.selectedTabIndex : -1,
                geometry: entry.hasGeometry ? entry : null,
                panels: entry.panels || null,
                activate: false
            })
            if (win)
                restored.push(win)
        }

        if (restored.length === 0) {
            windowManager.setRestoringSession(false)
            openLaunchWindow()
            return
        }

        const activeIndex = (session && session.activeWindowIndex >= 0
                             && session.activeWindowIndex < restored.length)
            ? session.activeWindowIndex
            : (restored.length - 1)
        const activeWin = restored[activeIndex]
        if (activeWin) {
            windowManager.setActiveWindow(activeWin.windowId)
            restoreAndActivateWindow(activeWin)
        }

        syncAllWindowsSessionState()
        windowManager.setRestoringSession(false)
        windowManager.syncNativeWindowMenu()
    }

    Component.onCompleted: {
        windowManager.revisionChanged.connect(app.syncWindowMenu)
        restoreSessionOrLaunch()
    }
}
