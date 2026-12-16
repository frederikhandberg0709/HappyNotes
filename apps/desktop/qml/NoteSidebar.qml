import QtQuick
import QtQuick.Controls
import QtQuick.Controls.impl as ControlsImpl
import QtQuick.Effects
import QtQuick.Layouts
import Notes.Editor

Pane {
    id: sidebar

    property var localNote: null
    // BookmarkStore used to label the file context menu's Bookmark / Remove Bookmark item.
    property var bookmarkStore: null
    property var editorHost
    property Item dragOverlay: sidebarRoot
    property Item dragCoordinateSpace: null
    property string dockSide: "left" // "left" | "right" | "none"
    readonly property bool docked: dockSide !== "none"
    // Room the docked titlebar leaves for the host sidebar's toggle button.
    property real titleBarLeadingInset: 0
    property real titleBarTrailingInset: 0
    readonly property bool listFollowsHeader: !selectionBar.visible && !emptyFolderLabel.visible
    readonly property bool darkMode: AppearanceSettings.darkTheme
    property real preferredFloatingWidth: 260
    property real contentOpacity: 1
    property string folderName: ""
    property string folderUrl: ""
    property var rootEntries: []
    property string activeFile: ""

    property var expandedFolders: ({})
    property var folderChildren: ({})
    property var visibleItems: []
    property var contextMenuItem: null
    property string activePreviewUrl: ""
    readonly property int folderAnimDuration: 200
    // CoreAnimation CAMediaTimingFunction(.easeInEaseOut): cubic-bezier(0.42, 0, 0.58, 1)
    readonly property var folderAnimBezier: [0.42, 0.0, 0.58, 1.0, 1.0, 1.0]
    readonly property bool isMobilePlatform:
        Qt.platform.os === "ios" || Qt.platform.os === "android"
    readonly property bool contextMenuOpen:
        fileContextMenu.visible || folderContextMenu.visible || rootContextMenu.visible || headerContextMenu.visible

    // Multi-selection state (files and/or folders).
    property var selectedUrls: ({})
    property int selectedCount: 0
    property string selectionAnchorUrl: ""
    property bool mobileSelectionMode: false

    // Drag-and-drop state (desktop: immediate click-drag; mobile/touch: long-press-drag).
    property bool dragPending: false
    property bool dragActive: false
    property bool dragUseLongPress: false
    property bool dragWasMultiSelection: false
    property string pressedItemUrl: ""
    property int pressedItemIndex: -1
    property real pressListX: 0
    property real pressListY: 0
    property int pressModifiers: Qt.NoModifier
    property real pointerListX: 0
    property real pointerListY: 0
    property real pointerSidebarX: 0
    property real pointerSidebarY: 0
    property var dragItems: []
    property var dragUrlSet: ({})
    property string dropTargetUrl: ""
    property string dropTargetName: ""
    property bool dropTargetIsRoot: false
    property bool dropTargetValid: false
    property bool dropTargetForbidden: false
    property var documentDropTarget: null
    property string springExpandCandidateUrl: ""

    readonly property real desktopDragThreshold: 6
    readonly property real touchMoveCancelThreshold: 10
    readonly property int mobileLongPressMs: 380
    readonly property int springExpandDelayMs: 600
    readonly property real dragAutoScrollEdgeZone: 36
    readonly property real dragAutoScrollSpeed: {
        if (!dragActive || fileList.height <= 0)
            return 0
        const minY = fileList.originY - fileList.topMargin
        const maxY = minY + Math.max(0, fileList.contentHeight + fileList.topMargin + fileList.bottomMargin - fileList.height)
        if (maxY <= minY)
            return 0
        if (pointerSidebarX < -16 || pointerSidebarX >= width - leftPadding)
            return 0
        if (pointerListY >= -8 && pointerListY < dragAutoScrollEdgeZone && fileList.contentY > minY) {
            const clampedY = Math.max(0, pointerListY)
            const ratio = Math.min(1.0, Math.max(0.18, (dragAutoScrollEdgeZone - clampedY) / dragAutoScrollEdgeZone))
            return -ratio * 7
        }
        if (pointerListY > fileList.height - dragAutoScrollEdgeZone
                && pointerListY <= fileList.height + 16
                && fileList.contentY < maxY) {
            const clampedY = Math.min(fileList.height, pointerListY)
            const ratio = Math.min(
                1.0,
                Math.max(0.18, (clampedY - (fileList.height - dragAutoScrollEdgeZone)) / dragAutoScrollEdgeZone)
            )
            return ratio * 7
        }
        return 0
    }

    ListModel {
        id: visibleItemsModel
    }

    Shortcut {
        sequence: "Escape"
        context: Qt.WindowShortcut
        enabled: sidebar.visible && sidebar.dragActive
        onActivated: sidebar.cancelDrag()
    }

    Timer {
        id: longPressDragTimer
        interval: sidebar.mobileLongPressMs
        repeat: false
        onTriggered: {
            if (sidebar.dragPending && sidebar.dragUseLongPress && !sidebar.dragActive)
                sidebar.startDragFromPressed()
        }
    }

    Timer {
        id: springExpandTimer
        interval: sidebar.springExpandDelayMs
        repeat: false
        onTriggered: {
            if (!sidebar.dragActive || !sidebar.springExpandCandidateUrl)
                return
            const candidate = sidebar.springExpandCandidateUrl
            sidebar.springExpandCandidateUrl = ""
            if (!sidebar.expandedFolders[candidate] && sidebar.canDropOn(candidate).valid) {
                sidebar.expandFolder(candidate, true, true)
                Qt.callLater(sidebar.updateDropTarget)
            }
        }
    }

    Timer {
        id: dragAutoScrollTimer
        interval: 16
        repeat: true
        running: sidebar.dragActive && sidebar.dragAutoScrollSpeed !== 0
        onTriggered: {
            const minY = fileList.originY - fileList.topMargin
            const maxY = minY + Math.max(0, fileList.contentHeight + fileList.topMargin + fileList.bottomMargin - fileList.height)
            if (maxY <= minY)
                return
            const nextY = Math.max(minY, Math.min(maxY, fileList.contentY + sidebar.dragAutoScrollSpeed))
            if (Math.abs(nextY - fileList.contentY) > 0.01) {
                fileList.contentY = nextY
                sidebar.updateDropTarget()
            }
        }
    }

    Timer {
        id: collapseBoundsTimer
        interval: sidebar.folderAnimDuration + 20
        repeat: false
        onTriggered: {
            const minY = fileList.originY - fileList.topMargin
            const maxY = minY + Math.max(0, fileList.contentHeight + fileList.topMargin + fileList.bottomMargin - fileList.height)
            const clampedY = Math.max(minY, Math.min(fileList.contentY, maxY))
            if (Math.abs(fileList.contentY - clampedY) > 0.5) {
                scrollBoundsAnim.stop()
                scrollBoundsAnim.from = fileList.contentY
                scrollBoundsAnim.to = clampedY
                scrollBoundsAnim.start()
            }
        }
    }

    NumberAnimation {
        id: scrollBoundsAnim
        target: fileList
        property: "contentY"
        duration: 150
        easing.type: Easing.OutCubic
    }

    readonly property string revealMenuLabel: Qt.platform.os === "osx"
        ? qsTr("Reveal in Finder")
        : (Qt.platform.os === "windows" ? qsTr("Show in File Explorer") : qsTr("Show in File Manager"))
    readonly property string revealFolderMenuLabel: Qt.platform.os === "osx"
        ? qsTr("Reveal Folder in Finder")
        : (Qt.platform.os === "windows" ? qsTr("Show Folder in File Explorer") : qsTr("Show Folder in File Manager"))

    signal fileRequested(var entry)
    signal folderError(string heading, string message)
    signal watchedFoldersChanged(var urls)
    signal openFileInNewWindowRequested(var entry)
    signal renameItemRequested(var entry)
    signal copyFileRequested(var entry)
    signal duplicateItemRequested(var entry)
    signal revealItemRequested(string url)
    signal trashItemsRequested(var entries)
    signal bookmarkRequested(var entry)
    signal removeBookmarkRequested(var entry)
    signal createMarkdownFileRequested(string folderUrl)
    signal createCanvasFileRequested(string folderUrl)
    signal createFolderRequested(string parentUrl)
    signal copyTextRequested(string text)
    signal copyPathRequested(string url)
    signal rowHoverEntered(var entry, var rowItem)
    signal rowHoverExited(string url)
    signal hoverPreviewDismissRequested(bool immediate, bool recordAcceleration)
    signal moveItemsRequested(var sourceUrls, string destinationFolderUrl, bool wasMultiSelection)
    signal closeRequested()
    signal raised()
    signal dragStarted(string fromDockSide, real targetX, real targetY)
    signal dragMoved(real targetX, real targetY, real sceneX, real sceneY)
    signal dragFinished(bool canceled)
    signal dockLeftRequested()
    signal dockRightRequested()
    signal undockRequested()
    signal floatingResized(real nextWidth, real nextHeight)

    // The titlebar spans the full width and sits flush with the top edge.
    topPadding: 0
    // Docked, the file list runs flush to the sidebar's bottom edge (or the panel toolbar
    // border below it); the list's own bottom margin keeps space after the last row.
    bottomPadding: docked ? 0 : padding

    Component.onDestruction: cancelDrag()

    function isUrlSelected(url) {
        return !!(url && selectedUrls[url])
    }

    function setSelectedMap(nextMap) {
        const clean = ({})
        const keys = Object.keys(nextMap || ({}))
        let count = 0
        for (let i = 0; i < keys.length; ++i) {
            const key = keys[i]
            if (nextMap[key]) {
                clean[key] = true
                count += 1
            }
        }
        selectedUrls = clean
        selectedCount = count
    }

    function setSelectedUrls(urls) {
        const next = ({})
        if (urls && urls.length) {
            for (let i = 0; i < urls.length; ++i) {
                if (urls[i])
                    next[urls[i]] = true
            }
        }
        setSelectedMap(next)
        if (urls && urls.length)
            selectionAnchorUrl = urls[urls.length - 1]
    }

    function clearSelection() {
        if (selectedCount > 0)
            setSelectedMap({})
    }

    function exitMobileSelectionMode() {
        mobileSelectionMode = false
        clearSelection()
    }

    function toggleUrlSelection(url) {
        if (!url)
            return
        const next = Object.assign({}, selectedUrls)
        if (next[url])
            delete next[url]
        else
            next[url] = true
        setSelectedMap(next)
        selectionAnchorUrl = url
    }

    function selectRangeToIndex(targetIdx, additive) {
        if (targetIdx < 0 || targetIdx >= visibleItems.length)
            return
        let anchorIdx = -1
        if (selectionAnchorUrl.length > 0)
            anchorIdx = visibleItems.findIndex(item => item.url === selectionAnchorUrl)
        if (anchorIdx < 0 && activeFile.length > 0)
            anchorIdx = visibleItems.findIndex(item => item.url === activeFile)
        if (anchorIdx < 0 && fileList.currentIndex >= 0 && fileList.currentIndex < visibleItems.length)
            anchorIdx = fileList.currentIndex
        if (anchorIdx < 0)
            anchorIdx = targetIdx

        const startIdx = Math.min(anchorIdx, targetIdx)
        const endIdx = Math.max(anchorIdx, targetIdx)
        const next = additive ? Object.assign({}, selectedUrls) : ({})
        for (let i = startIdx; i <= endIdx; ++i)
            next[visibleItems[i].url] = true
        setSelectedMap(next)
        if (selectionAnchorUrl.length === 0)
            selectionAnchorUrl = visibleItems[anchorIdx].url
    }

    function selectAllVisible() {
        if (!visibleItems.length)
            return
        const next = ({})
        for (let i = 0; i < visibleItems.length; ++i)
            next[visibleItems[i].url] = true
        setSelectedMap(next)
        if (selectionAnchorUrl.length === 0)
            selectionAnchorUrl = visibleItems[0].url
    }

    function selectedEntriesInOrder() {
        const out = []
        for (let i = 0; i < visibleItems.length; ++i) {
            if (selectedUrls[visibleItems[i].url])
                out.push(visibleItems[i])
        }
        return out
    }

    function pruneHiddenSelections() {
        if (selectedCount === 0)
            return
        const visibleSet = ({})
        for (let i = 0; i < visibleItems.length; ++i)
            visibleSet[visibleItems[i].url] = true
        const next = ({})
        const keys = Object.keys(selectedUrls)
        let changed = false
        for (let i = 0; i < keys.length; ++i) {
            const key = keys[i]
            if (selectedUrls[key] && visibleSet[key])
                next[key] = true
            else if (selectedUrls[key])
                changed = true
        }
        if (changed)
            setSelectedMap(next)
    }

    function isSameOrDescendant(ancestorUrl, candidateUrl) {
        if (!ancestorUrl || !candidateUrl)
            return false
        if (ancestorUrl === candidateUrl)
            return true
        const prefix = ancestorUrl.endsWith("/") ? ancestorUrl : ancestorUrl + "/"
        return candidateUrl.startsWith(prefix)
    }

    function effectiveDragItemsFrom(entries) {
        if (!entries || !entries.length)
            return []
        const dirUrls = []
        for (let i = 0; i < entries.length; ++i) {
            if (entries[i] && entries[i].isDir && entries[i].url)
                dirUrls.push(entries[i].url)
        }
        const out = []
        const seen = ({})
        for (let i = 0; i < entries.length; ++i) {
            const entry = entries[i]
            if (!entry || !entry.url || seen[entry.url])
                continue
            let coveredByAncestor = false
            for (let j = 0; j < dirUrls.length; ++j) {
                if (dirUrls[j] !== entry.url && isSameOrDescendant(dirUrls[j], entry.url)) {
                    coveredByAncestor = true
                    break
                }
            }
            if (!coveredByAncestor) {
                seen[entry.url] = true
                out.push(entry)
            }
        }
        return out
    }

    function canDropOn(targetUrl) {
        if (!targetUrl || !dragItems.length)
            return { valid: false, forbidden: false }
        let anyWouldMove = false
        for (let i = 0; i < dragItems.length; ++i) {
            const item = dragItems[i]
            if (item.isDir && isSameOrDescendant(item.url, targetUrl))
                return { valid: false, forbidden: true }
            if (item.parentUrl !== targetUrl)
                anyWouldMove = true
        }
        return { valid: anyWouldMove, forbidden: false }
    }

    function folderNameForUrl(url) {
        if (!url)
            return ""
        if (url === folderUrl)
            return folderName
        for (let i = 0; i < visibleItems.length; ++i) {
            if (visibleItems[i].isDir && visibleItems[i].url === url)
                return visibleItems[i].name
        }
        const trimmed = url.endsWith("/") ? url.slice(0, -1) : url
        const slash = trimmed.lastIndexOf("/")
        if (slash >= 0) {
            try {
                return decodeURIComponent(trimmed.slice(slash + 1))
            } catch (e) {
                return trimmed.slice(slash + 1)
            }
        }
        return ""
    }

    function rowIndexAtPoint(listX, listY) {
        if (listX < 0 || listX > fileList.width || listY < 0 || listY > fileList.height)
            return -1
        if (!visibleItems.length)
            return -1
        const contentYPos = listY + fileList.contentY
        const contentTop = fileList.originY
        const contentBottom = contentTop + fileList.contentHeight
        if (contentYPos < contentTop || contentYPos > contentBottom)
            return -1

        let idx = fileList.indexAt(listX, contentYPos)
        if (idx < 0) {
            // Avoid flickering across the 2px row spacing between adjacent items.
            idx = fileList.indexAt(listX, contentYPos - fileList.spacing)
            if (idx < 0)
                idx = fileList.indexAt(listX, contentYPos + fileList.spacing)
        }
        if (idx < 0 || idx >= visibleItems.length)
            return -1
        const item = fileList.itemAtIndex(idx)
        if (item && item.collapsing)
            return -1
        return idx
    }

    function clearDropTarget() {
        dropTargetUrl = ""
        dropTargetName = ""
        dropTargetIsRoot = false
        dropTargetValid = false
        dropTargetForbidden = false
        documentDropTarget = null
        springExpandCandidateUrl = ""
        springExpandTimer.stop()
    }

    function updateDropTarget() {
        if (!dragActive || !folderUrl) {
            clearDropTarget()
            return
        }

        const outsidePanel = pointerSidebarX < 0 || pointerSidebarX >= width - leftPadding
            || pointerSidebarY < 0 || pointerSidebarY >= sidebarRoot.height
        if (outsidePanel) {
            if (dropTargetUrl)
                clearDropTarget()
            documentDropTarget = editorHost?.sidebarFileDropTarget?.(
                sidebarRoot, pointerSidebarX, pointerSidebarY, dragItems) || null
            dropTargetForbidden = !documentDropTarget
            return
        }

        const withinHoriz = pointerSidebarX >= -16
        const withinVert = pointerSidebarY >= -16 && pointerSidebarY <= sidebarRoot.height + 16
        if (!withinHoriz || !withinVert) {
            clearDropTarget()
            return
        }
        documentDropTarget = null

        let candidateUrl = ""
        let candidateName = ""
        let candidateIsRoot = false
        let hoveredCollapsedFolder = ""

        if (pointerListY < 0) {
            // Dragging over the folder title / header drops into the workspace root.
            candidateUrl = folderUrl
            candidateName = folderName
            candidateIsRoot = true
        } else {
            const clampedX = Math.max(0, Math.min(Math.max(0, fileList.width - 1), pointerListX))
            const idx = rowIndexAtPoint(clampedX, pointerListY)
            if (idx >= 0 && idx < visibleItems.length) {
                const row = visibleItems[idx]
                if (row.isDir) {
                    candidateUrl = row.url
                    candidateName = row.name
                    candidateIsRoot = false
                    if (!row.expanded)
                        hoveredCollapsedFolder = row.url
                } else if (row.parentUrl && row.parentUrl !== folderUrl) {
                    candidateUrl = row.parentUrl
                    candidateName = folderNameForUrl(row.parentUrl)
                    candidateIsRoot = false
                } else {
                    candidateUrl = folderUrl
                    candidateName = folderName
                    candidateIsRoot = true
                }
            } else {
                candidateUrl = folderUrl
                candidateName = folderName
                candidateIsRoot = true
            }
        }

        const check = canDropOn(candidateUrl)
        dropTargetUrl = candidateUrl
        dropTargetName = candidateName
        dropTargetIsRoot = candidateIsRoot
        dropTargetValid = check.valid
        dropTargetForbidden = check.forbidden

        if (hoveredCollapsedFolder.length > 0 && check.valid) {
            if (springExpandCandidateUrl !== hoveredCollapsedFolder) {
                springExpandCandidateUrl = hoveredCollapsedFolder
                springExpandTimer.restart()
            }
        } else {
            springExpandCandidateUrl = ""
            springExpandTimer.stop()
        }
    }

    function updatePointerCoordinates(listX, listY) {
        pointerListX = listX
        pointerListY = listY
        const pt = fileList.mapToItem(sidebarRoot, listX, listY)
        pointerSidebarX = pt.x
        pointerSidebarY = pt.y
    }

    function beginPointerPress(mouse) {
        if (!mouse || mouse.button !== Qt.LeftButton)
            return
        if (Qt.platform.os === "osx" && (mouse.modifiers & Qt.MetaModifier)) {
            mouse.accepted = false
            return
        }

        hoverPreviewDismissRequested(true, false)
        fileList.keyboardNavigationActive = false
        if (dragActive)
            cancelDrag()

        longPressDragTimer.stop()
        updatePointerCoordinates(mouse.x, mouse.y)
        pressListX = mouse.x
        pressListY = mouse.y
        pressModifiers = mouse.modifiers

        const idx = rowIndexAtPoint(mouse.x, mouse.y)
        if (idx < 0 || idx >= visibleItems.length) {
            dragPending = false
            pressedItemIndex = -1
            pressedItemUrl = ""
            return
        }

        const entry = visibleItems[idx]
        pressedItemIndex = idx
        pressedItemUrl = entry.url
        dragUseLongPress = isMobilePlatform || mouse.source !== Qt.MouseEventNotSynthesized
        dragPending = true

        if (dragUseLongPress)
            longPressDragTimer.restart()
    }

    function startDragFromPressed() {
        if (!dragPending || pressedItemIndex < 0 || pressedItemIndex >= visibleItems.length)
            return false

        const pressedEntry = visibleItems[pressedItemIndex]
        if (!pressedEntry || !pressedEntry.url)
            return false

        let rawEntries = []
        let usedMulti = false
        if (selectedCount > 0 && isUrlSelected(pressedEntry.url)) {
            rawEntries = selectedEntriesInOrder()
            usedMulti = rawEntries.length > 1 || mobileSelectionMode
        } else {
            if (!mobileSelectionMode && selectedCount > 0)
                clearSelection()
            rawEntries = [pressedEntry]
            usedMulti = false
        }

        const effective = effectiveDragItemsFrom(rawEntries)
        if (!effective.length)
            return false

        const urlSet = ({})
        for (let i = 0; i < rawEntries.length; ++i)
            urlSet[rawEntries[i].url] = true
        for (let i = 0; i < effective.length; ++i)
            urlSet[effective[i].url] = true

        longPressDragTimer.stop()
        hoverPreviewDismissRequested(true, false)
        scrollBoundsAnim.stop()
        dragPending = false
        dragWasMultiSelection = usedMulti
        dragItems = effective
        dragUrlSet = urlSet
        dragActive = true
        updateDropTarget()
        return true
    }

    function handlePointerMove(mouse) {
        updatePointerCoordinates(mouse.x, mouse.y)

        if (dragActive) {
            updateDropTarget()
            return
        }

        if (!dragPending)
            return

        const dx = mouse.x - pressListX
        const dy = mouse.y - pressListY
        const dist = Math.hypot(dx, dy)

        if (dragUseLongPress) {
            // Moving before long-press fires cancels drag so mobile swipe scrolls freely.
            if (dist >= touchMoveCancelThreshold) {
                longPressDragTimer.stop()
                dragPending = false
                pressedItemUrl = ""
                pressedItemIndex = -1
            }
            return
        }

        // Desktop: do not initiate drag during modifier-selection gestures.
        if (pressModifiers & (Qt.ControlModifier | Qt.ShiftModifier))
            return

        if (dist >= desktopDragThreshold)
            startDragFromPressed()
    }

    function finishPointerRelease(mouse) {
        longPressDragTimer.stop()
        if (mouse)
            updatePointerCoordinates(mouse.x, mouse.y)

        if (dragActive) {
            updateDropTarget()
            const documentTarget = documentDropTarget
            const shouldMove = dropTargetValid && dropTargetUrl.length > 0 && dragItems.length > 0
            const destUrl = dropTargetUrl
            const wasMulti = dragWasMultiSelection
            const sourceUrls = []
            if (shouldMove) {
                for (let i = 0; i < dragItems.length; ++i)
                    sourceUrls.push(dragItems[i].url)
            }
            cancelDrag()
            if (documentTarget)
                documentTarget.view.dropSidebarFiles(documentTarget.urls, documentTarget.point)
            else if (shouldMove && sourceUrls.length > 0)
                moveItemsRequested(sourceUrls, destUrl, wasMulti)
            return
        }

        const idx = pressedItemIndex
        const releasedUrl = pressedItemUrl
        const mods = mouse ? mouse.modifiers : pressModifiers
        const clickX = mouse ? mouse.x : pressListX
        dragPending = false
        pressedItemIndex = -1
        pressedItemUrl = ""

        if (idx < 0 || idx >= visibleItems.length || visibleItems[idx].url !== releasedUrl) {
            if (!mobileSelectionMode && selectedCount > 0)
                clearSelection()
            return
        }

        const entry = visibleItems[idx]
        fileList.currentIndex = idx

        if (mobileSelectionMode) {
            // In mobile selection mode, tapping the trailing chevron expands/collapses
            // folders while tapping the rest of the row selects or deselects it.
            const chevronLeftEdge = fileList.width - 8 - 14 - 14
            if (entry.isDir && clickX >= chevronLeftEdge)
                toggleFolder(entry.url)
            else
                toggleUrlSelection(entry.url)
            return
        }

        if (!isMobilePlatform && (mods & Qt.ShiftModifier)) {
            fileList.forceActiveFocus()
            selectRangeToIndex(idx, !!(mods & Qt.ControlModifier))
            return
        }

        if (!isMobilePlatform && (mods & Qt.ControlModifier)) {
            fileList.forceActiveFocus()
            toggleUrlSelection(entry.url)
            return
        }

        clearSelection()
        selectionAnchorUrl = entry.url
        if (entry.isDir)
            toggleFolder(entry.url)
        else
            fileRequested(entry)
    }

    function cancelDrag() {
        longPressDragTimer.stop()
        springExpandTimer.stop()
        dragPending = false
        dragActive = false
        dragUseLongPress = false
        dragWasMultiSelection = false
        pressedItemUrl = ""
        pressedItemIndex = -1
        dragItems = []
        dragUrlSet = ({})
        clearDropTarget()
    }

    function rowVisibleInList(rowItem) {
        if (!rowItem || !fileList.visible || fileList.height <= 0)
            return false
        const topLeft = rowItem.mapToItem(fileList, 0, 0)
        return topLeft.y + rowItem.height > 0 && topLeft.y < fileList.height
    }

    function selectionTargets() {
        // Items inside a selected folder go with the folder.
        return effectiveDragItemsFrom(selectedEntriesInOrder())
    }

    // A row that is part of the multi-selection acts for the whole selection.
    function requestTrash(entry) {
        if (!entry || !entry.url)
            return
        trashItemsRequested(isUrlSelected(entry.url) ? selectionTargets() : [entry])
    }

    // Keyboard trash: the selection if there is one, else the focused row.
    function requestTrashFromKeyboard() {
        if (dragActive)
            return false
        const idx = fileList.currentIndex
        const targets = selectedCount > 0 ? selectionTargets()
            : idx >= 0 && idx < visibleItems.length ? [visibleItems[idx]] : []
        if (!targets.length)
            return false
        trashItemsRequested(targets)
        return true
    }

    function openItemContextMenu(anchorItem, entry, position) {
        if (!entry)
            return
        hoverPreviewDismissRequested(true, false)
        contextMenuItem = entry
        const menu = entry.isDir ? folderContextMenu : fileContextMenu
        if (position)
            menu.popup(anchorItem, position.x, position.y)
        else
            menu.popup(anchorItem, 0, anchorItem.height)
    }

    function openRootContextMenu(anchorItem, position) {
        if (!folderUrl)
            return
        hoverPreviewDismissRequested(true, false)
        contextMenuItem = null
        if (position)
            rootContextMenu.popup(anchorItem, position.x, position.y)
        else
            rootContextMenu.popup(anchorItem, 0, anchorItem.height)
    }

    function selectUrl(url) {
        if (!url || !visibleItems.length)
            return
        const idx = visibleItems.findIndex(item => item.url === url)
        if (idx >= 0)
            fileList.currentIndex = idx
    }

    function relocateExpandedFolder(oldUrl, newUrl) {
        if (!oldUrl || !newUrl || oldUrl === newUrl)
            return
        const prefix = oldUrl.endsWith("/") ? oldUrl : oldUrl + "/"
        const nextExpanded = ({})
        const keys = Object.keys(expandedFolders)
        let changed = false
        for (let i = 0; i < keys.length; ++i) {
            const key = keys[i]
            if (!expandedFolders[key])
                continue
            if (key === oldUrl) {
                nextExpanded[newUrl] = true
                changed = true
            } else if (key.startsWith(prefix)) {
                const suffix = key.slice(oldUrl.length)
                nextExpanded[newUrl + suffix] = true
                changed = true
            } else {
                nextExpanded[key] = true
            }
        }
        if (changed)
            expandedFolders = nextExpanded
    }

    Menu {
        id: fileContextMenu
        popupType: Popup.Native

        MenuItem {
            text: qsTr("Open in New Window")
            onTriggered: if (sidebar.contextMenuItem) sidebar.openFileInNewWindowRequested(sidebar.contextMenuItem)
        }

        MenuSeparator {}

        MenuItem {
            text: qsTr("Rename")
            onTriggered: if (sidebar.contextMenuItem) sidebar.renameItemRequested(sidebar.contextMenuItem)
        }
        MenuItem {
            text: qsTr("Copy")
            onTriggered: if (sidebar.contextMenuItem) sidebar.copyFileRequested(sidebar.contextMenuItem)
        }
        MenuItem {
            text: qsTr("Duplicate")
            onTriggered: if (sidebar.contextMenuItem) sidebar.duplicateItemRequested(sidebar.contextMenuItem)
        }
        MenuItem {
            text: sidebar.revealMenuLabel
            onTriggered: if (sidebar.contextMenuItem) sidebar.revealItemRequested(sidebar.contextMenuItem.url)
        }

        MenuSeparator {}

        MenuItem {
            id: bookmarkMenuItem
            readonly property bool targetBookmarked: {
                const store = sidebar.bookmarkStore
                const entry = sidebar.contextMenuItem
                if (!store || !entry)
                    return false
                store.revision
                return store.isBookmarked(entry.url)
            }
            visible: sidebar.bookmarkStore !== null
            height: visible ? implicitHeight : 0
            text: bookmarkMenuItem.targetBookmarked ? qsTr("Remove Bookmark") : qsTr("Bookmark")
            onTriggered: {
                const entry = sidebar.contextMenuItem
                if (!entry)
                    return
                if (bookmarkMenuItem.targetBookmarked)
                    sidebar.removeBookmarkRequested(entry)
                else
                    sidebar.bookmarkRequested(entry)
            }
        }

        MenuSeparator {}

        MenuItem {
            text: qsTr("Move to Trash")
            onTriggered: sidebar.requestTrash(sidebar.contextMenuItem)
        }
    }

    Menu {
        id: folderContextMenu
        popupType: Popup.Native

        Menu {
            title: qsTr("New")

            MenuItem {
                text: qsTr("Markdown file")
                onTriggered: if (sidebar.contextMenuItem) sidebar.createMarkdownFileRequested(sidebar.contextMenuItem.url)
            }
            MenuItem {
                text: qsTr("Canvas file")
                onTriggered: if (sidebar.contextMenuItem) sidebar.createCanvasFileRequested(sidebar.contextMenuItem.url)
            }
            MenuItem {
                text: qsTr("Folder")
                onTriggered: if (sidebar.contextMenuItem) sidebar.createFolderRequested(sidebar.contextMenuItem.url)
            }
        }

        MenuSeparator {}

        MenuItem {
            text: qsTr("Duplicate")
            onTriggered: if (sidebar.contextMenuItem) sidebar.duplicateItemRequested(sidebar.contextMenuItem)
        }
        MenuItem {
            text: qsTr("Rename")
            onTriggered: if (sidebar.contextMenuItem) sidebar.renameItemRequested(sidebar.contextMenuItem)
        }
        MenuItem {
            text: sidebar.revealMenuLabel
            onTriggered: if (sidebar.contextMenuItem) sidebar.revealItemRequested(sidebar.contextMenuItem.url)
        }

        MenuSeparator {}

        Menu {
            title: qsTr("Copy")

            MenuItem {
                text: qsTr("Copy Name")
                onTriggered: if (sidebar.contextMenuItem) sidebar.copyTextRequested(sidebar.contextMenuItem.name)
            }
            MenuItem {
                text: qsTr("Copy Path")
                onTriggered: if (sidebar.contextMenuItem) sidebar.copyPathRequested(sidebar.contextMenuItem.url)
            }
        }

        MenuSeparator {}

        MenuItem {
            text: qsTr("Move to Trash")
            onTriggered: sidebar.requestTrash(sidebar.contextMenuItem)
        }
    }

    Menu {
        id: rootContextMenu
        popupType: Popup.Native

        Menu {
            title: qsTr("New")

            MenuItem {
                text: qsTr("Markdown file")
                onTriggered: if (sidebar.folderUrl) sidebar.createMarkdownFileRequested(sidebar.folderUrl)
            }
            MenuItem {
                text: qsTr("Canvas file")
                onTriggered: if (sidebar.folderUrl) sidebar.createCanvasFileRequested(sidebar.folderUrl)
            }
            MenuItem {
                text: qsTr("Folder")
                onTriggered: if (sidebar.folderUrl) sidebar.createFolderRequested(sidebar.folderUrl)
            }
        }

        MenuSeparator {}

        MenuItem {
            text: sidebar.revealFolderMenuLabel
            onTriggered: if (sidebar.folderUrl) sidebar.revealItemRequested(sidebar.folderUrl)
        }
    }

    function watchedFolderUrls() {
        if (!folderUrl)
            return []
        const urls = [folderUrl]
        for (let i = 0; i < visibleItems.length; ++i) {
            const item = visibleItems[i]
            if (item.isDir && item.expanded)
                urls.push(item.url)
        }
        return urls
    }

    function syncWatchedFolders() {
        watchedFoldersChanged(watchedFolderUrls())
    }

    function entryEqual(a, b) {
        return a.url === b.url
            && a.name === b.name
            && a.baseName === b.baseName
            && a.visibleExtension === b.visibleExtension
            && a.parentUrl === b.parentUrl
            && a.isDir === b.isDir
            && a.kind === b.kind
            && a.depth === b.depth
            && a.expanded === b.expanded
    }

    function itemsEqual(first, second) {
        if (!first || !second || first.length !== second.length)
            return false
        for (let i = 0; i < first.length; ++i) {
            if (!entryEqual(first[i], second[i]))
                return false
        }
        return true
    }

    function makeModelEntry(entry, animateInsert, expandStartY) {
        return {
            name: String(entry.name || ""),
            baseName: String(entry.baseName !== undefined ? entry.baseName : (entry.name || "")),
            visibleExtension: String(entry.visibleExtension || ""),
            url: String(entry.url || ""),
            parentUrl: String(entry.parentUrl || ""),
            isDir: !!entry.isDir,
            kind: String(entry.kind || (entry.isDir ? "folder" : "file")),
            depth: Number(entry.depth || 0),
            expanded: !!entry.expanded,
            animateInsert: !!animateInsert,
            expandStartY: Number(expandStartY || 0)
        }
    }

    function updateModelItem(idx, entry) {
        const existing = visibleItemsModel.get(idx)
        if (!existing)
            return
        if (existing.name !== entry.name)
            visibleItemsModel.setProperty(idx, "name", entry.name)
        if (existing.baseName !== entry.baseName)
            visibleItemsModel.setProperty(idx, "baseName", entry.baseName)
        if (existing.visibleExtension !== entry.visibleExtension)
            visibleItemsModel.setProperty(idx, "visibleExtension", entry.visibleExtension)
        if (existing.parentUrl !== entry.parentUrl)
            visibleItemsModel.setProperty(idx, "parentUrl", entry.parentUrl)
        if (existing.isDir !== entry.isDir)
            visibleItemsModel.setProperty(idx, "isDir", entry.isDir)
        if (existing.kind !== entry.kind)
            visibleItemsModel.setProperty(idx, "kind", entry.kind)
        if (existing.depth !== entry.depth)
            visibleItemsModel.setProperty(idx, "depth", entry.depth)
        if (existing.expanded !== entry.expanded)
            visibleItemsModel.setProperty(idx, "expanded", entry.expanded)
        if (existing.animateInsert !== false)
            visibleItemsModel.setProperty(idx, "animateInsert", false)
    }

    function flushListLayout() {
        if (fileList.visible && fileList.width > 0 && fileList.height > 0)
            fileList.forceLayout()
    }

    function clearModel() {
        collapseBoundsTimer.stop()
        scrollBoundsAnim.stop()
        fileList.animateFolderTransition = false
        fileList.animatingFolderUrl = ""
        for (let i = 0; i < visibleItemsModel.count; ++i) {
            const delegateItem = fileList.itemAtIndex(i)
            if (delegateItem)
                delegateItem.collapsing = false
        }
        visibleItemsModel.clear()
        flushListLayout()
    }

    function tryAnimatedFolderTransition(previous, next, toggledFolderUrl) {
        if (!toggledFolderUrl || !previous.length || visibleItemsModel.count !== previous.length)
            return false

        const folderIdx = previous.findIndex(item => item.url === toggledFolderUrl)
        if (folderIdx < 0 || folderIdx >= next.length)
            return false

        const prevFolder = previous[folderIdx]
        const nextFolder = next[folderIdx]
        if (!prevFolder.isDir || !nextFolder.isDir || nextFolder.url !== toggledFolderUrl)
            return false
        if (prevFolder.expanded === nextFolder.expanded)
            return false

        for (let i = 0; i < folderIdx; ++i) {
            if (!entryEqual(previous[i], next[i]))
                return false
        }

        if (!prevFolder.expanded && nextFolder.expanded) {
            let insertedCount = 0
            while (folderIdx + 1 + insertedCount < next.length
                   && next[folderIdx + 1 + insertedCount].depth > nextFolder.depth) {
                insertedCount += 1
            }
            if (previous.length + insertedCount !== next.length)
                return false
            for (let i = folderIdx + 1; i < previous.length; ++i) {
                if (!entryEqual(previous[i], next[i + insertedCount]))
                    return false
            }

            updateModelItem(folderIdx, nextFolder)
            if (insertedCount > 0) {
                const folderItem = fileList.itemAtIndex(folderIdx)
                const startY = folderItem
                    ? (folderItem.y + folderItem.height)
                    : fileList.contentY
                fileList.animatingFolderUrl = toggledFolderUrl
                fileList.animateFolderTransition = true
                for (let k = 0; k < insertedCount; ++k) {
                    visibleItemsModel.insert(
                        folderIdx + 1 + k,
                        makeModelEntry(next[folderIdx + 1 + k], true, startY)
                    )
                }
                flushListLayout()
            }
            return true
        }

        if (prevFolder.expanded && !nextFolder.expanded) {
            let removedCount = 0
            while (folderIdx + 1 + removedCount < previous.length
                   && previous[folderIdx + 1 + removedCount].depth > prevFolder.depth) {
                removedCount += 1
            }
            if (previous.length - removedCount !== next.length)
                return false
            for (let i = folderIdx + 1 + removedCount; i < previous.length; ++i) {
                if (!entryEqual(previous[i], next[i - removedCount]))
                    return false
            }

            updateModelItem(folderIdx, nextFolder)
            if (removedCount > 0) {
                const folderItem = fileList.itemAtIndex(folderIdx)
                const endY = folderItem
                    ? (folderItem.y + folderItem.height - 8)
                    : (fileList.contentY - 8)
                fileList.animatingFolderUrl = toggledFolderUrl
                fileList.animateFolderTransition = true
                for (let k = 0; k < removedCount; ++k) {
                    const childItem = fileList.itemAtIndex(folderIdx + 1 + k)
                    if (childItem) {
                        childItem.collapseTargetY = endY
                        childItem.collapsing = true
                    }
                }
                visibleItemsModel.remove(folderIdx + 1, removedCount)
                flushListLayout()
                collapseBoundsTimer.restart()
            }
            return true
        }

        return false
    }

    function syncVisibleItemsModel(previous, next, animated, toggledFolderUrl, resetModel) {
        if (animated && !resetModel && tryAnimatedFolderTransition(previous, next, toggledFolderUrl)) {
            scrollBoundsAnim.stop()
            return true
        }

        collapseBoundsTimer.stop()
        scrollBoundsAnim.stop()
        fileList.animateFolderTransition = false
        fileList.animatingFolderUrl = ""

        if (!next.length) {
            clearModel()
            return false
        }

        if (resetModel || visibleItemsModel.count === 0) {
            clearModel()
            for (let i = 0; i < next.length; ++i)
                visibleItemsModel.append(makeModelEntry(next[i], false, 0))
            flushListLayout()
            return false
        }

        const nextUrls = ({})
        for (let i = 0; i < next.length; ++i)
            nextUrls[next[i].url] = true

        for (let i = visibleItemsModel.count - 1; i >= 0; --i) {
            const url = visibleItemsModel.get(i).url
            if (!nextUrls[url]) {
                const childItem = fileList.itemAtIndex(i)
                if (childItem)
                    childItem.collapsing = false
                visibleItemsModel.remove(i, 1)
            }
        }

        for (let i = 0; i < next.length; ++i) {
            const target = next[i]
            if (i < visibleItemsModel.count && visibleItemsModel.get(i).url === target.url) {
                updateModelItem(i, target)
            } else {
                let existingIdx = -1
                for (let j = i + 1; j < visibleItemsModel.count; ++j) {
                    if (visibleItemsModel.get(j).url === target.url) {
                        existingIdx = j
                        break
                    }
                }
                if (existingIdx >= 0) {
                    visibleItemsModel.move(existingIdx, i, 1)
                    updateModelItem(i, target)
                } else {
                    visibleItemsModel.insert(i, makeModelEntry(target, false, 0))
                }
            }
        }
        flushListLayout()
        return false
    }

    function focusFiles() {
        if (visibleItems.length)
            fileList.forceActiveFocus()
    }

    function syncCurrentIndex() {
        if (!visibleItems.length) {
            fileList.currentIndex = -1
            return
        }
        if (activeFile) {
            const index = visibleItems.findIndex(item => item.url === activeFile)
            if (index >= 0) {
                fileList.currentIndex = index
                return
            }
        }
        if (fileList.currentIndex < 0 || fileList.currentIndex >= visibleItems.length)
            fileList.currentIndex = 0
    }

    function rebuildVisibleItems(preferredUrl, animated, toggledFolderUrl, resetModel) {
        const previousIndex = fileList.currentIndex
        const selectedUrl = preferredUrl !== undefined
            ? preferredUrl
            : (previousIndex >= 0 && previousIndex < visibleItems.length
                ? visibleItems[previousIndex].url
                : activeFile)

        const flattened = []
        function appendEntries(entries, depth, parentUrl, ancestors) {
            if (!entries)
                return
            for (let i = 0; i < entries.length; ++i) {
                const entry = entries[i]
                const isDir = !!entry.isDir
                const expanded = isDir && !!expandedFolders[entry.url]
                flattened.push({
                    name: entry.name,
                    baseName: isDir ? entry.name : (entry.baseName !== undefined ? entry.baseName : entry.name),
                    visibleExtension: isDir ? "" : (entry.visibleExtension || ""),
                    url: entry.url,
                    parentUrl: parentUrl,
                    isDir: isDir,
                    kind: entry.kind || (isDir ? "folder" : "file"),
                    depth: depth,
                    expanded: expanded
                })
                if (expanded && !ancestors[entry.url]) {
                    const nextAncestors = Object.assign({}, ancestors)
                    nextAncestors[entry.url] = true
                    appendEntries(folderChildren[entry.url] || [], depth + 1, entry.url, nextAncestors)
                }
            }
        }

        const rootAncestors = ({})
        if (folderUrl)
            rootAncestors[folderUrl] = true
        appendEntries(rootEntries, 0, folderUrl, rootAncestors)

        if (!itemsEqual(visibleItems, flattened)) {
            const savedY = fileList.contentY
            const previousItems = visibleItems
            const didAnimate = syncVisibleItemsModel(
                previousItems, flattened, !!animated, toggledFolderUrl || "", !!resetModel)
            visibleItems = flattened

            if (!visibleItems.length) {
                fileList.currentIndex = -1
            } else {
                const idx = selectedUrl ? visibleItems.findIndex(item => item.url === selectedUrl) : -1
                if (idx >= 0) {
                    fileList.currentIndex = idx
                } else if (activeFile) {
                    const activeIdx = visibleItems.findIndex(item => item.url === activeFile)
                    fileList.currentIndex = activeIdx >= 0
                        ? activeIdx
                        : Math.max(0, Math.min(previousIndex >= 0 ? previousIndex : 0, visibleItems.length - 1))
                } else {
                    fileList.currentIndex = Math.max(
                        0, Math.min(previousIndex >= 0 ? previousIndex : 0, visibleItems.length - 1))
                }
            }

            if (!didAnimate) {
                Qt.callLater(function() {
                    const minY = fileList.originY - fileList.topMargin
                    const maxY = minY + Math.max(0, fileList.contentHeight + fileList.topMargin + fileList.bottomMargin - fileList.height)
                    fileList.contentY = Math.max(minY, Math.min(savedY, maxY))
                })
            }

            if (activePreviewUrl.length > 0
                    && visibleItems.findIndex(item => item.url === activePreviewUrl) < 0) {
                hoverPreviewDismissRequested(true, false)
            }

            pruneHiddenSelections()
            if (dragActive) {
                // Cancel drag if any dragged item vanished externally while dragging.
                let missing = false
                for (let i = 0; i < dragItems.length; ++i) {
                    if (visibleItems.findIndex(item => item.url === dragItems[i].url) < 0) {
                        missing = true
                        break
                    }
                }
                if (missing)
                    cancelDrag()
                else
                    Qt.callLater(updateDropTarget)
            }
        } else if (preferredUrl !== undefined && visibleItems.length) {
            const idx = visibleItems.findIndex(item => item.url === preferredUrl)
            if (idx >= 0)
                fileList.currentIndex = idx
        }

        syncWatchedFolders()
    }

    function refreshSubtree(url, visited, nextChildren, nextExpanded, reportError) {
        if (!localNote || !url || visited[url])
            return false
        visited[url] = true

        const result = localNote.listDirectory(url)
        if (!result || result.error) {
            if (reportError && result && result.error)
                folderError(qsTr("Could not read folder"), result.error)
            return false
        }

        const entries = result.entries || []
        nextChildren[url] = entries
        nextExpanded[url] = true

        for (let i = 0; i < entries.length; ++i) {
            const child = entries[i]
            if (child.isDir && expandedFolders[child.url]) {
                if (!refreshSubtree(child.url, visited, nextChildren, nextExpanded, false))
                    delete nextExpanded[child.url]
            }
        }
        return true
    }

    function setWorkspace(workspaceData, resetState) {
        if (!workspaceData) {
            cancelDrag()
            exitMobileSelectionMode()
            selectionAnchorUrl = ""
            hoverPreviewDismissRequested(true, false)
            folderName = ""
            folderUrl = ""
            rootEntries = []
            expandedFolders = ({})
            folderChildren = ({})
            clearModel()
            visibleItems = []
            syncWatchedFolders()
            return
        }

        const nextUrl = workspaceData.url || ""
        const sameWorkspace = !resetState && folderUrl === nextUrl
        if (!sameWorkspace) {
            cancelDrag()
            exitMobileSelectionMode()
            selectionAnchorUrl = ""
            hoverPreviewDismissRequested(true, false)
        }
        folderName = workspaceData.name || ""
        folderUrl = nextUrl
        rootEntries = workspaceData.entries || []

        if (!sameWorkspace) {
            expandedFolders = ({})
            folderChildren = ({})
            if (activeFile)
                revealFile(activeFile, false)
        } else {
            refreshExpandedFolders(false)
        }

        rebuildVisibleItems(sameWorkspace ? undefined : activeFile, false, "", !sameWorkspace)
    }

    function refreshExpandedFolders(shouldRebuild) {
        if (!localNote)
            return
        const nextExpanded = ({})
        const nextChildren = ({})
        const urls = Object.keys(expandedFolders)
        for (let i = 0; i < urls.length; ++i) {
            const url = urls[i]
            if (!expandedFolders[url])
                continue
            const result = localNote.listDirectory(url)
            if (result && !result.error) {
                nextExpanded[url] = true
                nextChildren[url] = result.entries || []
            }
        }
        expandedFolders = nextExpanded
        folderChildren = nextChildren
        if (shouldRebuild !== false)
            rebuildVisibleItems(undefined, false, "", false)
    }

    function expandFolder(url, shouldRebuild, animated) {
        if (!localNote || !url)
            return false
        const nextChildren = Object.assign({}, folderChildren)
        const nextExpanded = Object.assign({}, expandedFolders)
        const visited = ({})
        if (!refreshSubtree(url, visited, nextChildren, nextExpanded, true))
            return false

        folderChildren = nextChildren
        expandedFolders = nextExpanded

        if (shouldRebuild !== false)
            rebuildVisibleItems(url, animated !== false, url, false)
        return true
    }

    function collapseFolder(url, shouldRebuild, animated) {
        if (!expandedFolders[url])
            return
        const nextExpanded = Object.assign({}, expandedFolders)
        delete nextExpanded[url]
        expandedFolders = nextExpanded
        if (shouldRebuild !== false)
            rebuildVisibleItems(url, animated !== false, url, false)
    }

    function toggleFolder(url) {
        if (expandedFolders[url])
            collapseFolder(url, true, true)
        else
            expandFolder(url, true, true)
    }

    function revealFile(fileUrl, shouldRebuild) {
        if (!localNote || !folderUrl || !fileUrl)
            return
        const ancestors = localNote.ancestorFolders(fileUrl)
        if (!ancestors || !ancestors.length)
            return
        let changed = false
        for (let i = 0; i < ancestors.length; ++i) {
            const dirUrl = ancestors[i]
            if (!expandedFolders[dirUrl]) {
                if (expandFolder(dirUrl, false, false))
                    changed = true
                else
                    break
            }
        }
        if (changed && shouldRebuild !== false)
            rebuildVisibleItems(fileUrl, false, "", false)
    }

    onActiveFileChanged: {
        if (activeFile && folderUrl)
            revealFile(activeFile, true)
        // Queued after the rebuild's scroll restore, so the reveal scroll wins.
        Qt.callLater(revealActiveFileRow)
    }

    readonly property real revealEdgeGap: 16

    // Selects the active file's row and smoothly scrolls just enough to bring it into view.
    function revealActiveFileRow() {
        const from = fileList.contentY
        syncCurrentIndex()
        const idx = activeFile ? visibleItems.findIndex(item => item.url === activeFile) : -1
        if (idx < 0 || !fileList.visible || fileList.height <= 0)
            return
        scrollBoundsAnim.stop()
        // Contain positions the row (and instantiates its delegate); then leave some breathing
        // room so the highlighted row never sits flush against the top or bottom edge.
        fileList.positionViewAtIndex(idx, ListView.Contain)
        let to = fileList.contentY
        const row = fileList.itemAtIndex(idx)
        if (row) {
            const edgeGap = Math.min(revealEdgeGap, Math.max(0, (fileList.height - row.height) / 2))
            if (row.y - edgeGap < to)
                to = row.y - edgeGap
            else if (row.y + row.height + edgeGap > to + fileList.height)
                to = row.y + row.height + edgeGap - fileList.height
            const minY = fileList.originY - fileList.topMargin
            const maxY = minY + Math.max(0, fileList.contentHeight + fileList.topMargin + fileList.bottomMargin - fileList.height)
            to = Math.max(minY, Math.min(to, maxY))
        }
        if (Math.abs(to - from) < 0.5)
            return
        fileList.contentY = from
        scrollBoundsAnim.from = from
        scrollBoundsAnim.to = to
        scrollBoundsAnim.start()
    }

    Menu {
        id: headerContextMenu
        popupType: Popup.Native

        MenuItem {
            text: qsTr("Float Panel")
            visible: sidebar.docked
            height: visible ? implicitHeight : 0
            onTriggered: sidebar.undockRequested()
        }
        MenuItem {
            text: qsTr("Dock to Left Sidebar")
            visible: sidebar.dockSide !== "left"
            height: visible ? implicitHeight : 0
            onTriggered: sidebar.dockLeftRequested()
        }
        MenuItem {
            text: qsTr("Dock to Right Sidebar")
            visible: sidebar.dockSide !== "right"
            height: visible ? implicitHeight : 0
            onTriggered: sidebar.dockRightRequested()
        }
        MenuSeparator {}
        MenuItem {
            text: qsTr("New Markdown Note")
            enabled: sidebar.folderUrl.length > 0
            onTriggered: sidebar.createMarkdownFileRequested(sidebar.folderUrl)
        }
        MenuItem {
            text: qsTr("New Canvas")
            enabled: sidebar.folderUrl.length > 0
            onTriggered: sidebar.createCanvasFileRequested(sidebar.folderUrl)
        }
        MenuItem {
            text: qsTr("New Folder")
            enabled: sidebar.folderUrl.length > 0
            onTriggered: sidebar.createFolderRequested(sidebar.folderUrl)
        }
        MenuSeparator {}
        MenuItem {
            text: qsTr("Close Files")
            onTriggered: sidebar.closeRequested()
        }
    }

    background: Item {
        SidebarBackground {
            id: filesSidebarBackground
            anchors.fill: parent
            visible: false
            baseColor: sidebar.palette.window
            accentColor: sidebar.palette.highlight
        }

        Rectangle {
            id: floatingCardBackdrop
            anchors.fill: parent
            visible: !sidebar.docked
            radius: 10
            color: sidebar.darkMode
                ? Qt.tint(sidebar.palette.window, Qt.alpha("#ffffff", 0.06))
                : sidebar.palette.base
            border.width: 1
            border.color: Qt.alpha(sidebar.palette.windowText, sidebar.darkMode ? 0.16 : 0.14)
            antialiasing: true
        }

        MultiEffect {
            anchors.fill: floatingCardBackdrop
            source: floatingCardBackdrop
            visible: !sidebar.docked && sidebar.visible
            autoPaddingEnabled: true
            shadowEnabled: true
            shadowColor: Qt.alpha("#000000", sidebar.darkMode ? 0.44 : 0.18)
            shadowOpacity: 1.0
            shadowBlur: 0.72
            blurMax: 26
            shadowHorizontalOffset: 0
            shadowVerticalOffset: 6
            shadowScale: 1.0
        }
    }

    contentItem: Item {
        id: sidebarRoot
        opacity: sidebar.contentOpacity
        implicitWidth: sidebarLayout.implicitWidth
        implicitHeight: sidebarLayout.implicitHeight

        // Consume pointer events when floating so clicks/scrolls don't pass through to content behind.
        MouseArea {
            anchors.fill: parent
            visible: !sidebar.docked
            acceptedButtons: Qt.AllButtons
            onPressed: function(mouse) {
                sidebar.raised()
                mouse.accepted = true
            }
            onWheel: function(wheel) { wheel.accepted = true }
        }

        // Hairline at the top edge of the file list (where content clips), spanning the
        // full panel width. Kept out of the layout so it never shifts rows; shown only
        // once the list is scrolled.
        ScrollEdgeHairline {
            z: 1
            x: -sidebar.leftPadding
            y: sidebarLayout.y + fileList.y - 1
            width: sidebarRoot.width + sidebar.leftPadding + sidebar.rightPadding
            visible: fileList.visible
            flickable: fileList
            darkMode: sidebar.darkMode
            baseColor: sidebar.palette.windowText
        }

        ColumnLayout {
            id: sidebarLayout
            anchors.fill: parent
            spacing: 8

            // Top titlebar (draggable to move when floating, drag away from the edge to undock when docked).
            ColumnLayout {
                id: titleBarBox
                Layout.fillWidth: true
                // Nested layouts fill height by default; keep the titlebar at its own height.
                Layout.fillHeight: false
                Layout.leftMargin: -sidebar.leftPadding
                Layout.rightMargin: -sidebar.rightPadding
                // The file list starts flush under the header so its scroll hairline marks the
                // header's bottom edge, keeping the title and traffic lights vertically centered
                // in the band above it; the list's top margin keeps the usual gap instead.
                Layout.bottomMargin: sidebar.listFollowsHeader ? -sidebarLayout.spacing : 0
                spacing: 0

                Item {
                    id: titleBar
                    Layout.fillWidth: true
                    Layout.preferredHeight: sidebar.docked ? 40 : 36

                    MouseArea {
                        id: headerDragArea
                        anchors.fill: parent
                        enabled: !sidebar.dragActive
                        acceptedButtons: Qt.LeftButton | Qt.RightButton
                        hoverEnabled: true
                        preventStealing: true
                        cursorShape: dragActive ? Qt.ClosedHandCursor : Qt.OpenHandCursor

                        property point pressScene: Qt.point(0, 0)
                        property real grabOffsetX: 0
                        property real grabOffsetY: 0
                        property bool dragActive: false
                        property string startedDockSide: "left"

                        function scenePoint(mouse) {
                            return sidebar.dragCoordinateSpace
                                ? headerDragArea.mapToItem(sidebar.dragCoordinateSpace, mouse.x, mouse.y)
                                : Qt.point(mouse.x, mouse.y)
                        }

                        onPressed: function(mouse) {
                            if (mouse.button === Qt.RightButton
                                    || (Qt.platform.os === "osx" && mouse.button === Qt.LeftButton && (mouse.modifiers & Qt.MetaModifier))) {
                                headerContextMenu.popup(headerDragArea, mouse.x, mouse.y)
                                mouse.accepted = true
                                return
                            }
                            if (!sidebar.docked)
                                sidebar.raised()
                            pressScene = scenePoint(mouse)
                            startedDockSide = sidebar.dockSide
                            dragActive = false
                            if (startedDockSide !== "none") {
                                grabOffsetX = Math.min(sidebar.preferredFloatingWidth - 48, Math.max(24, mouse.x))
                                grabOffsetY = 18
                            } else {
                                grabOffsetX = pressScene.x - sidebar.x
                                grabOffsetY = pressScene.y - sidebar.y
                            }
                            mouse.accepted = true
                        }

                        onPositionChanged: function(mouse) {
                            if (!(mouse.buttons & Qt.LeftButton))
                                return
                            const cur = scenePoint(mouse)
                            if (!dragActive) {
                                if (startedDockSide === "left") {
                                    if (cur.x - pressScene.x < 20)
                                        return
                                } else if (startedDockSide === "right") {
                                    if (pressScene.x - cur.x < 20)
                                        return
                                } else {
                                    if (Math.hypot(cur.x - pressScene.x, cur.y - pressScene.y) < 5)
                                        return
                                }
                                dragActive = true
                                sidebar.dragStarted(startedDockSide, cur.x - grabOffsetX, cur.y - grabOffsetY)
                            }
                            sidebar.dragMoved(cur.x - grabOffsetX, cur.y - grabOffsetY, cur.x, cur.y)
                        }

                        onReleased: function(mouse) {
                            if (mouse.button !== Qt.LeftButton)
                                return
                            if (dragActive) {
                                dragActive = false
                                sidebar.dragFinished(false)
                            }
                        }

                        onCanceled: {
                            if (dragActive) {
                                dragActive = false
                                sidebar.dragFinished(true)
                            }
                        }
                    }

                    RowLayout {
                        anchors.fill: parent
                        anchors.leftMargin: 12 + sidebar.titleBarLeadingInset
                        anchors.rightMargin: 8 + sidebar.titleBarTrailingInset
                        spacing: 6

                        Label {
                            text: qsTr("Files")
                            textFormat: Text.PlainText
                            font.pixelSize: 13
                            font.weight: Font.DemiBold
                            color: sidebar.palette.windowText
                            Layout.alignment: Qt.AlignVCenter
                        }

                        Item { Layout.fillWidth: true }

                        Rectangle {
                            id: mobileSelectToggle
                            visible: sidebar.isMobilePlatform && sidebar.visibleItems.length > 0
                            Layout.alignment: Qt.AlignVCenter
                            implicitWidth: mobileSelectLabel.implicitWidth + 14
                            implicitHeight: mobileSelectLabel.implicitHeight + 6
                            radius: height / 2
                            color: sidebar.mobileSelectionMode
                                ? Qt.alpha(sidebar.palette.highlight, 0.22)
                                : Qt.alpha(sidebar.palette.windowText, mobileSelectMouse.containsPress ? 0.14 : 0.08)

                            Label {
                                id: mobileSelectLabel
                                anchors.centerIn: parent
                                text: sidebar.mobileSelectionMode ? qsTr("Done") : qsTr("Select")
                                font.pixelSize: 11
                                font.weight: Font.Medium
                                color: sidebar.mobileSelectionMode
                                    ? sidebar.palette.highlight
                                    : sidebar.palette.windowText
                            }

                            MouseArea {
                                id: mobileSelectMouse
                                anchors.fill: parent
                                onClicked: {
                                    if (sidebar.mobileSelectionMode)
                                        sidebar.exitMobileSelectionMode()
                                    else
                                        sidebar.mobileSelectionMode = true
                                }
                            }
                        }

                        // Close button (shown only when floating; docked panels close via header context menu).
                        ToolButton {
                            id: closeExplorerButton
                            visible: !sidebar.docked
                            implicitWidth: 24
                            implicitHeight: 24
                            padding: 0
                            hoverEnabled: true
                            focusPolicy: Qt.TabFocus
                            Accessible.name: qsTr("Hide Files")
                            onClicked: sidebar.closeRequested()

                            HoverHandler {
                                cursorShape: Qt.PointingHandCursor
                            }

                            ButtonTooltip {
                                anchorItem: closeExplorerButton
                                hoverHost: sidebar.editorHost
                                hoverSource: "tab"
                                hoverKey: "button:explorer-close"
                                hovered: closeExplorerButton.visible && closeExplorerButton.hovered && !closeExplorerButton.down
                                text: closeExplorerButton.Accessible.name
                            }

                            background: Rectangle {
                                radius: height / 2
                                color: Qt.alpha(sidebar.palette.windowText,
                                                closeExplorerButton.down
                                                    ? AppearanceSettings.pressedBackgroundOpacity
                                                    : (closeExplorerButton.hovered ? AppearanceSettings.hoverBackgroundOpacity : 0))
                                Behavior on color {
                                    ColorAnimation { duration: 130; easing.type: Easing.OutCubic }
                                }
                            }

                            contentItem: Item {
                                Canvas {
                                    anchors.centerIn: parent
                                    width: 9
                                    height: 9
                                    antialiasing: true
                                    readonly property color strokeColor: Qt.alpha(sidebar.palette.windowText,
                                        closeExplorerButton.hovered ? 0.9 : 0.58)
                                    onStrokeColorChanged: requestPaint()
                                    onAvailableChanged: if (available) requestPaint()
                                    onVisibleChanged: if (visible) requestPaint()
                                    Component.onCompleted: requestPaint()
                                    onPaint: {
                                        const ctx = getContext("2d")
                                        ctx.clearRect(0, 0, width, height)
                                        ctx.strokeStyle = strokeColor
                                        ctx.lineWidth = 1.4
                                        ctx.lineCap = "round"
                                        ctx.beginPath()
                                        ctx.moveTo(1.5, 1.5)
                                        ctx.lineTo(7.5, 7.5)
                                        ctx.moveTo(7.5, 1.5)
                                        ctx.lineTo(1.5, 7.5)
                                        ctx.stroke()
                                    }
                                }
                            }
                        }
                    }
                }
            }

            Rectangle {
                id: selectionBar
                visible: sidebar.selectedCount > 0 || sidebar.mobileSelectionMode
                Layout.fillWidth: true
                implicitHeight: selectionBarRow.implicitHeight + 8
                radius: 6
                color: Qt.alpha(sidebar.palette.highlight, 0.12)
                border.width: 1
                border.color: Qt.alpha(sidebar.palette.highlight, 0.28)

                RowLayout {
                    id: selectionBarRow
                    anchors.fill: parent
                    anchors.leftMargin: 8
                    anchors.rightMargin: 8
                    anchors.topMargin: 4
                    anchors.bottomMargin: 4
                    spacing: 6

                    Label {
                        Layout.fillWidth: true
                        Layout.minimumWidth: 0
                        elide: Text.ElideRight
                        font.pixelSize: 11
                        color: sidebar.palette.windowText
                        text: sidebar.selectedCount > 0
                            ? qsTr("%1 selected").arg(sidebar.selectedCount)
                            : qsTr("Tap to select · Hold to drag")
                    }

                    Label {
                        id: clearSelectionButton
                        visible: sidebar.selectedCount > 0
                        text: qsTr("Clear")
                        font.pixelSize: 11
                        font.weight: Font.Medium
                        color: clearSelectionMouse.containsMouse
                            ? sidebar.palette.highlight
                            : Qt.alpha(sidebar.palette.windowText, 0.72)

                        MouseArea {
                            id: clearSelectionMouse
                            anchors.fill: parent
                            anchors.margins: -4
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: sidebar.clearSelection()
                        }
                    }
                }
            }

            Label {
                id: emptyFolderLabel
                Layout.fillWidth: true
                visible: !sidebar.visibleItems.length
                text: qsTr("This folder is empty.")
                wrapMode: Text.WordWrap

                ContextMenu.onRequested: function(position) {
                    sidebar.openRootContextMenu(emptyFolderLabel, position)
                }
            }

            ListView {
                id: fileList
                property real lastScrollY: 0
                property bool animateFolderTransition: false
                property string animatingFolderUrl: ""
                property bool keyboardNavigationActive: false
                Layout.fillWidth: true
                Layout.fillHeight: true
                activeFocusOnTab: sidebar.visibleItems.length > 0
                keyNavigationEnabled: true
                // Desktop disables click-and-drag flicking so dragging files never scrolls like a swipe;
                // mobile keeps native touch swipe scrolling unless a long-press drag is active.
                interactive: sidebar.isMobilePlatform && !sidebar.dragActive
                boundsBehavior: Flickable.StopAtBounds
                Accessible.name: qsTr("Files")
                clip: true
                spacing: 2
                topMargin: sidebar.listFollowsHeader ? sidebarLayout.spacing : 0
                bottomMargin: sidebar.docked ? 8 : 0
                // Flickable keeps contentY when the margin changes; stay pinned to the top.
                onTopMarginChanged: {
                    if (contentY <= originY + 0.5)
                        contentY = originY - topMargin
                }
                // The view follows the current row (keyboard navigation) through its implicit
                // highlight; move it instantly instead of at the default 400px/s crawl.
                highlightMoveVelocity: -1
                highlightMoveDuration: 0
                model: visibleItemsModel

                SpanInspector { id: listOverscrollInspector }
                Component.onCompleted: listOverscrollInspector.installOverscrollFilter(fileList)

                onActiveFocusChanged: {
                    if (!activeFocus)
                        keyboardNavigationActive = false
                }

                // Cancel collapse-rebound animation if the user starts scrolling mid-animation,
                // without consuming the wheel event so EditorOverscrollFilter handles it.
                WheelHandler {
                    enabled: !sidebar.isMobilePlatform && scrollBoundsAnim.running
                    acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
                    onWheel: function(event) {
                        scrollBoundsAnim.stop()
                        event.accepted = false
                    }
                }

                // Subtle root drop-zone outline when dragging items onto the workspace root.
                Rectangle {
                    anchors.fill: parent
                    z: 4
                    radius: 6
                    visible: sidebar.dragActive && sidebar.dropTargetValid && sidebar.dropTargetIsRoot
                    color: Qt.alpha(sidebar.palette.highlight, 0.06)
                    border.width: 1.5
                    border.color: Qt.alpha(sidebar.palette.highlight, 0.65)
                }

                // Container-level pointer area keeps drag grab alive even if the origin row
                // scrolls out of the ListView viewport during auto-scroll.
                MouseArea {
                    id: listPointerArea
                    anchors.fill: parent
                    z: 5
                    acceptedButtons: Qt.LeftButton
                    hoverEnabled: false
                    preventStealing: !sidebar.isMobilePlatform || sidebar.dragActive
                    cursorShape: sidebar.dragActive && !sidebar.isMobilePlatform
                        ? (sidebar.dropTargetForbidden ? Qt.ForbiddenCursor : Qt.ClosedHandCursor)
                        : undefined

                    onPressed: function(mouse) {
                        sidebar.beginPointerPress(mouse)
                    }
                    onPositionChanged: function(mouse) {
                        if (pressed && (mouse.buttons & Qt.LeftButton))
                            sidebar.handlePointerMove(mouse)
                    }
                    onReleased: function(mouse) {
                        if (mouse.button === Qt.LeftButton)
                            sidebar.finishPointerRelease(mouse)
                    }
                    onCanceled: {
                        sidebar.cancelDrag()
                    }

                    ContextMenu.onRequested: function(position) {
                        if (sidebar.dragActive)
                            return
                        const idx = sidebar.rowIndexAtPoint(position.x, position.y)
                        if (idx >= 0 && idx < sidebar.visibleItems.length) {
                            const rowItem = fileList.itemAtIndex(idx)
                            fileList.currentIndex = idx
                            const localPos = rowItem
                                ? listPointerArea.mapToItem(rowItem, position.x, position.y)
                                : position
                            sidebar.openItemContextMenu(rowItem || fileList, sidebar.visibleItems[idx], localPos)
                        } else {
                            sidebar.openRootContextMenu(fileList, position)
                        }
                    }
                }

                add: Transition {
                    id: addTransition
                    enabled: fileList.animateFolderTransition
                    SequentialAnimation {
                        PropertyAction {
                            property: "expandingIn"
                            value: addTransition.ViewTransition.item
                                   && addTransition.ViewTransition.item.animateInsert
                        }
                        ParallelAnimation {
                            NumberAnimation {
                                property: "y"
                                from: addTransition.ViewTransition.item
                                      && addTransition.ViewTransition.item.animateInsert
                                      ? addTransition.ViewTransition.item.expandStartY
                                      : addTransition.ViewTransition.destination.y
                                to: addTransition.ViewTransition.destination.y
                                duration: addTransition.ViewTransition.item
                                          && addTransition.ViewTransition.item.animateInsert
                                          ? sidebar.folderAnimDuration : 0
                                easing.type: Easing.BezierSpline
                                easing.bezierCurve: sidebar.folderAnimBezier
                            }
                            NumberAnimation {
                                property: "opacity"
                                from: addTransition.ViewTransition.item
                                      && addTransition.ViewTransition.item.animateInsert
                                      ? 0.0 : 1.0
                                to: 1.0
                                duration: addTransition.ViewTransition.item
                                          && addTransition.ViewTransition.item.animateInsert
                                          ? sidebar.folderAnimDuration : 0
                                easing.type: Easing.BezierSpline
                                easing.bezierCurve: sidebar.folderAnimBezier
                            }
                        }
                        PropertyAction {
                            property: "expandingIn"
                            value: false
                        }
                    }
                }

                addDisplaced: Transition {
                    enabled: fileList.animateFolderTransition
                    NumberAnimation {
                        properties: "y"
                        duration: fileList.animateFolderTransition ? sidebar.folderAnimDuration : 0
                        easing.type: Easing.BezierSpline
                        easing.bezierCurve: sidebar.folderAnimBezier
                    }
                }

                remove: Transition {
                    id: removeTransition
                    enabled: fileList.animateFolderTransition
                    ParallelAnimation {
                        NumberAnimation {
                            property: "y"
                            to: removeTransition.ViewTransition.item
                                ? removeTransition.ViewTransition.item.collapseTargetY
                                : removeTransition.ViewTransition.destination.y
                            duration: removeTransition.ViewTransition.item
                                      && removeTransition.ViewTransition.item.collapsing
                                      ? sidebar.folderAnimDuration : 0
                            easing.type: Easing.BezierSpline
                            easing.bezierCurve: sidebar.folderAnimBezier
                        }
                        NumberAnimation {
                            property: "opacity"
                            to: 0.0
                            duration: removeTransition.ViewTransition.item
                                      && removeTransition.ViewTransition.item.collapsing
                                      ? sidebar.folderAnimDuration : 0
                            easing.type: Easing.BezierSpline
                            easing.bezierCurve: sidebar.folderAnimBezier
                        }
                    }
                }

                removeDisplaced: Transition {
                    enabled: fileList.animateFolderTransition
                    NumberAnimation {
                        properties: "y"
                        duration: fileList.animateFolderTransition ? sidebar.folderAnimDuration : 0
                        easing.type: Easing.BezierSpline
                        easing.bezierCurve: sidebar.folderAnimBezier
                    }
                }

                onDraggingChanged: if (dragging) scrollBoundsAnim.stop()
                onFlickStarted: scrollBoundsAnim.stop()

                onContentYChanged: {
                    if (Math.abs(contentY - lastScrollY) > 0.5) {
                        lastScrollY = contentY
                        sidebar.hoverPreviewDismissRequested(false, true)
                    }
                    if (sidebar.dragActive)
                        sidebar.updateDropTarget()
                }

                ScrollBar.vertical: OverlayScrollBar {
                    policy: fileList.contentHeight + fileList.topMargin + fileList.bottomMargin > fileList.height + 0.5
                        ? ScrollBar.AsNeeded
                        : ScrollBar.AlwaysOff
                }

                ContextMenu.onRequested: function(position) {
                    sidebar.openRootContextMenu(fileList, position)
                }

                function activateCurrentItem() {
                    if (currentIndex < 0 || currentIndex >= sidebar.visibleItems.length)
                        return
                    const item = sidebar.visibleItems[currentIndex]
                    if (item.isDir)
                        sidebar.toggleFolder(item.url)
                    else
                        sidebar.fileRequested(item)
                }

                Keys.onPressed: function(event) {
                    if (event.matches(StandardKey.SelectAll)) {
                        sidebar.selectAllVisible()
                        event.accepted = true
                        return
                    }
                    // Cmd+Backspace moves to Trash, as in Finder.
                    if (event.key === Qt.Key_Backspace && (event.modifiers & Qt.ControlModifier)) {
                        event.accepted = sidebar.requestTrashFromKeyboard()
                        return
                    }
                    if (event.key === Qt.Key_Up || event.key === Qt.Key_Down
                            || event.key === Qt.Key_Home || event.key === Qt.Key_End
                            || event.key === Qt.Key_PageUp || event.key === Qt.Key_PageDown) {
                        keyboardNavigationActive = true
                    }
                }
                Keys.onDeletePressed: function(event) {
                    event.accepted = sidebar.requestTrashFromKeyboard()
                }
                Keys.onEscapePressed: function(event) {
                    if (sidebar.dragActive) {
                        sidebar.cancelDrag()
                        event.accepted = true
                    } else if (sidebar.selectedCount > 0 || sidebar.mobileSelectionMode) {
                        sidebar.exitMobileSelectionMode()
                        event.accepted = true
                    }
                }
                Keys.onReturnPressed: activateCurrentItem()
                Keys.onEnterPressed: activateCurrentItem()
                Keys.onSpacePressed: activateCurrentItem()
                Keys.onMenuPressed: function(event) {
                    if (currentIndex >= 0 && currentIndex < sidebar.visibleItems.length && currentItem) {
                        sidebar.openItemContextMenu(currentItem, sidebar.visibleItems[currentIndex], null)
                        event.accepted = true
                    }
                }

                Keys.onRightPressed: function(event) {
                    keyboardNavigationActive = true
                    if (currentIndex < 0 || currentIndex >= sidebar.visibleItems.length)
                        return
                    const item = sidebar.visibleItems[currentIndex]
                    if (!item.isDir)
                        return
                    if (!item.expanded) {
                        sidebar.expandFolder(item.url, true, true)
                    } else if (currentIndex + 1 < sidebar.visibleItems.length
                               && sidebar.visibleItems[currentIndex + 1].depth > item.depth) {
                        currentIndex = currentIndex + 1
                    }
                    event.accepted = true
                }

                Keys.onLeftPressed: function(event) {
                    keyboardNavigationActive = true
                    if (currentIndex < 0 || currentIndex >= sidebar.visibleItems.length)
                        return
                    const item = sidebar.visibleItems[currentIndex]
                    if (item.isDir && item.expanded) {
                        sidebar.collapseFolder(item.url, true, true)
                        event.accepted = true
                    } else if (item.depth > 0 && item.parentUrl) {
                        const parentIdx = sidebar.visibleItems.findIndex(entry => entry.url === item.parentUrl)
                        if (parentIdx >= 0) {
                            currentIndex = parentIdx
                            event.accepted = true
                        }
                    }
                }

                delegate: ItemDelegate {
                    id: delegateItem
                    required property int index
                    required property string url
                    required property string name
                    required property string baseName
                    required property string visibleExtension
                    required property string parentUrl
                    required property bool isDir
                    required property string kind
                    required property int depth
                    required property bool expanded
                    required property bool animateInsert
                    required property real expandStartY

                    property bool expandingIn: false
                    property bool collapsing: false
                    property real collapseTargetY: 0
                    property bool chevronAnimReady: false

                    readonly property bool opened: !isDir && url === sidebar.activeFile
                    readonly property bool isMultiSelected: !collapsing && !!sidebar.selectedUrls[url]
                    readonly property bool isBeingDragged: sidebar.dragActive && !!sidebar.dragUrlSet[url]
                    readonly property bool isDropTarget:
                        !collapsing && isDir && sidebar.dragActive
                        && sidebar.dropTargetValid && !sidebar.dropTargetIsRoot
                        && sidebar.dropTargetUrl === url
                    readonly property bool isPressed:
                        !collapsing && !sidebar.dragActive && sidebar.pressedItemUrl === url
                    readonly property bool effectiveHovered:
                        hovered && !collapsing && !sidebar.dragActive
                    readonly property bool contextMenuOpen:
                        (fileContextMenu.visible || folderContextMenu.visible)
                        && sidebar.contextMenuItem !== null
                        && sidebar.contextMenuItem.url === url
                    readonly property real selectionAlpha: {
                        const opacity = AppearanceSettings.selectedBackgroundOpacity
                        // Strengthen multi-selection while preserving both slider endpoints.
                        return isMultiSelected ? opacity + 0.75 * opacity * (1.0 - opacity)
                            : (highlighted ? opacity : 0.0)
                    }
                    readonly property real interactionAlpha: isPressed
                        ? AppearanceSettings.pressedBackgroundOpacity
                        : (effectiveHovered ? AppearanceSettings.hoverBackgroundOpacity : 0.0)
                    readonly property real bgAlpha: selectionAlpha + (1.0 - selectionAlpha) * interactionAlpha

                    function toEntry() {
                        return {
                            name: name,
                            baseName: baseName,
                            visibleExtension: visibleExtension,
                            url: url,
                            parentUrl: parentUrl,
                            isDir: isDir,
                            kind: kind,
                            depth: depth,
                            expanded: expanded
                        }
                    }

                    width: fileList.width
                    z: (collapsing || expandingIn)
                       ? 0
                       : (isDir && url === fileList.animatingFolderUrl ? 3 : 1)
                    padding: 0
                    enabled: !collapsing
                    hoverEnabled: !collapsing && !sidebar.dragActive
                    highlighted: !collapsing && (opened || (fileList.activeFocus && fileList.keyboardNavigationActive && ListView.isCurrentItem))
                    Accessible.name: isDir
                        ? qsTr("%1, folder, %2").arg(name).arg(
                            expanded ? qsTr("expanded") : qsTr("collapsed"))
                        : name
                    Accessible.selected: opened || isMultiSelected
                    activeFocusOnTab: false

                    property string lastHoveredUrl: ""

                    Component.onCompleted: chevronAnimReady = true

                    onEffectiveHoveredChanged: {
                        if (effectiveHovered && url.length > 0 && !sidebar.contextMenuOpen) {
                            lastHoveredUrl = url
                            sidebar.rowHoverEntered(toEntry(), delegateItem)
                        } else if (!effectiveHovered && lastHoveredUrl.length > 0) {
                            const exitedUrl = lastHoveredUrl
                            lastHoveredUrl = ""
                            sidebar.rowHoverExited(exitedUrl)
                        }
                    }

                    onUrlChanged: {
                        if (lastHoveredUrl.length > 0 && url !== lastHoveredUrl) {
                            const exitedUrl = lastHoveredUrl
                            lastHoveredUrl = ""
                            sidebar.rowHoverExited(exitedUrl)
                            if (effectiveHovered && url.length > 0 && !sidebar.contextMenuOpen) {
                                lastHoveredUrl = url
                                sidebar.rowHoverEntered(toEntry(), delegateItem)
                            }
                        }
                    }

                    Component.onDestruction: {
                        if (lastHoveredUrl.length > 0)
                            sidebar.rowHoverExited(lastHoveredUrl)
                    }

                    HoverHandler {
                        enabled: !delegateItem.collapsing && !sidebar.dragActive
                        cursorShape: Qt.PointingHandCursor
                    }

                    background: Item {}

                    contentItem: Item {
                        id: rowContent
                        implicitWidth: rowLayout.implicitWidth + 16 + delegateItem.depth * 14
                        implicitHeight: rowLayout.implicitHeight + 10
                        scale: delegateItem.isPressed ? 0.97 : 1.0
                        opacity: delegateItem.isBeingDragged ? 0.38 : 1.0
                        transformOrigin: Item.Center

                        Behavior on scale {
                            NumberAnimation {
                                duration: 120
                                easing.type: Easing.OutCubic
                            }
                        }

                        Behavior on opacity {
                            NumberAnimation {
                                duration: 120
                                easing.type: Easing.OutCubic
                            }
                        }

                        Rectangle {
                            anchors.fill: parent
                            radius: 6
                            color: delegateItem.isDropTarget
                                ? Qt.alpha(delegateItem.palette.highlight, 0.26)
                                : Qt.alpha(
                                    delegateItem.isMultiSelected || delegateItem.highlighted
                                        ? filesSidebarBackground.accentColor : delegateItem.palette.windowText,
                                    delegateItem.bgAlpha)
                            border.width: delegateItem.isDropTarget || delegateItem.contextMenuOpen
                                ? 1.5
                                : ((delegateItem.isMultiSelected || delegateItem.highlighted) ? 1 : 0)
                            border.color: delegateItem.isDropTarget || delegateItem.contextMenuOpen
                                ? delegateItem.palette.highlight
                                : (delegateItem.isMultiSelected
                                   ? Qt.alpha(delegateItem.palette.highlight, 0.55)
                                   : filesSidebarBackground.selectionBorderColor)

                            Behavior on color {
                                ColorAnimation {
                                    duration: 150
                                    easing.type: Easing.OutCubic
                                }
                            }
                        }

                        RowLayout {
                            id: rowLayout
                            readonly property color iconColor: delegateItem.isDropTarget
                                ? delegateItem.palette.highlight
                                : Qt.alpha(delegateItem.palette.windowText,
                                    delegateItem.highlighted || delegateItem.isMultiSelected || delegateItem.effectiveHovered
                                        ? 0.85 : 0.65)

                            anchors.fill: parent
                            anchors.leftMargin: 8 + delegateItem.depth * 14
                            anchors.rightMargin: 8
                            anchors.topMargin: 5
                            anchors.bottomMargin: 5
                            spacing: 5

                            // Mobile selection checkbox indicator when in multi-select mode.
                            Rectangle {
                                visible: sidebar.mobileSelectionMode
                                Layout.preferredWidth: 16
                                Layout.preferredHeight: 16
                                Layout.alignment: Qt.AlignVCenter
                                radius: 8
                                color: delegateItem.isMultiSelected
                                    ? delegateItem.palette.highlight
                                    : "transparent"
                                border.width: 1.5
                                border.color: delegateItem.isMultiSelected
                                    ? delegateItem.palette.highlight
                                    : Qt.alpha(delegateItem.palette.windowText, 0.4)

                                Label {
                                    anchors.centerIn: parent
                                    visible: delegateItem.isMultiSelected
                                    text: "\u2713"
                                    font.pixelSize: 10
                                    font.bold: true
                                    color: delegateItem.palette.highlightedText
                                }
                            }

                            Item {
                                visible: delegateItem.isDir
                                Layout.preferredWidth: 14
                                Layout.preferredHeight: 12
                                Layout.alignment: Qt.AlignVCenter
                                Rectangle {
                                    x: 1
                                    y: 1
                                    width: 6
                                    height: 3
                                    radius: 1
                                    color: "transparent"
                                    border.color: rowLayout.iconColor
                                    border.width: 1
                                }

                                Rectangle {
                                    x: 1
                                    y: 3
                                    width: 12
                                    height: 8
                                    radius: 1.5
                                    color: delegateItem.isDropTarget
                                        ? Qt.alpha(delegateItem.palette.highlight, 0.24)
                                        : (delegateItem.highlighted || delegateItem.isMultiSelected
                                           ? Qt.alpha(delegateItem.palette.windowText, 0.14)
                                           : Qt.alpha(delegateItem.palette.windowText, 0.08))
                                    border.color: rowLayout.iconColor
                                    border.width: 1
                                }
                            }

                            ControlsImpl.ColorImage {
                                visible: !delegateItem.isDir
                                Layout.preferredWidth: 14
                                Layout.preferredHeight: 14
                                Layout.alignment: Qt.AlignVCenter
                                color: rowLayout.iconColor
                                source: {
                                    const iconPath = "qrc:/qt/qml/Notes/Editor/assets/lucide/"
                                    switch (delegateItem.kind) {
                                    case "folder":
                                        return ""
                                    case "markdown":
                                        return iconPath + "file-text.svg"
                                    case "canvas":
                                        return iconPath + "layout-dashboard.svg"
                                    case "image":
                                        return iconPath + "image.svg"
                                    case "video":
                                        return iconPath + "video.svg"
                                    default:
                                        return iconPath + "file.svg"
                                    }
                                }
                            }

                            FileDisplayNameLabel {
                                id: nameLabel
                                Layout.fillWidth: true
                                Layout.minimumWidth: 0
                                baseName: delegateItem.baseName
                                visibleExtension: delegateItem.visibleExtension
                                elideMode: Text.ElideMiddle
                                slideActive: delegateItem.effectiveHovered
                                             && !delegateItem.isPressed
                                             && !sidebar.contextMenuOpen
                                             && !fileList.moving
                                baseColor: delegateItem.highlighted || delegateItem.isMultiSelected || delegateItem.isDropTarget || delegateItem.effectiveHovered
                                           ? delegateItem.palette.windowText
                                           : Qt.alpha(delegateItem.palette.windowText, 0.85)
                                extensionColor: Qt.alpha(
                                    delegateItem.palette.windowText,
                                    delegateItem.highlighted || delegateItem.isMultiSelected ? 0.5 : 0.4)
                            }

                            // Trailing disclosure chevron (Lucide chevron-right, 2.5 stroke).
                            // Points right when collapsed and rotates to point down when expanded.
                            ControlsImpl.ColorImage {
                                id: chevronIcon
                                visible: delegateItem.isDir
                                Layout.preferredWidth: 14
                                Layout.preferredHeight: 14
                                Layout.alignment: Qt.AlignVCenter
                                source: "qrc:/qt/qml/Notes/Editor/assets/lucide/chevron-right-thick.svg"
                                sourceSize: Qt.size(28, 28)
                                smooth: true
                                rotation: delegateItem.isDir && delegateItem.expanded ? 90 : 0
                                transformOrigin: Item.Center
                                color: delegateItem.isDropTarget
                                       ? delegateItem.palette.highlight
                                       : (delegateItem.highlighted || delegateItem.isMultiSelected || delegateItem.effectiveHovered
                                          ? Qt.alpha(delegateItem.palette.windowText, 0.85)
                                          : Qt.alpha(delegateItem.palette.windowText, 0.6))

                                Behavior on rotation {
                                    enabled: delegateItem.chevronAnimReady
                                    NumberAnimation {
                                        duration: sidebar.folderAnimDuration
                                        easing.type: Easing.BezierSpline
                                        easing.bezierCurve: sidebar.folderAnimBezier
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        // Floating drag preview card following the pointer (lifted above fingertip on touch).
        Item {
            id: dragGhost
            parent: sidebar.dragOverlay
            enabled: false
            visible: sidebar.dragActive && sidebar.dragItems.length > 0
            z: 500
            readonly property var primaryItem: sidebar.dragItems.length > 0 ? sidebar.dragItems[0] : null
            readonly property int itemCount: sidebar.dragItems.length
            readonly property bool showFolderDestination: sidebar.dropTargetValid && sidebar.dropTargetName.length > 0
            readonly property bool showDestination: showFolderDestination || !!sidebar.documentDropTarget
            readonly property bool showForbidden: sidebar.dropTargetForbidden
            readonly property point pointer: sidebarRoot.mapToItem(parent, sidebar.pointerSidebarX, sidebar.pointerSidebarY)

            width: Math.min(Math.max(120, sidebarRoot.width - 12), Math.max(120, ghostContent.implicitWidth + 20))
            height: ghostContent.implicitHeight + 14
            x: Math.max(4, Math.min(parent.width - width - 4, pointer.x - 20))
            y: Math.max(2, Math.min(parent.height - height - 2, pointer.y
                - (sidebar.dragUseLongPress ? height + 22 : height * 0.5)))

            // Soft layered elevation shadow.
            Rectangle {
                anchors.fill: parent
                anchors.margins: -3
                anchors.topMargin: 2
                radius: 10
                color: Qt.rgba(0, 0, 0, 0.14)
            }
            Rectangle {
                anchors.fill: parent
                anchors.margins: -1
                anchors.topMargin: 1
                radius: 9
                color: Qt.rgba(0, 0, 0, 0.10)
            }

            Rectangle {
                anchors.fill: parent
                radius: 8
                color: sidebar.palette.base
                border.width: dragGhost.showDestination ? 1.5 : 1
                border.color: dragGhost.showDestination
                    ? sidebar.palette.highlight
                    : (dragGhost.showForbidden
                       ? Qt.alpha("#ef4444", 0.65)
                       : Qt.alpha(sidebar.palette.windowText, 0.22))

                ColumnLayout {
                    id: ghostContent
                    anchors.fill: parent
                    anchors.leftMargin: 10
                    anchors.rightMargin: 10
                    anchors.topMargin: 7
                    anchors.bottomMargin: 7
                    spacing: 3

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: 6

                        Item {
                            visible: !!(dragGhost.primaryItem && dragGhost.primaryItem.isDir)
                            Layout.preferredWidth: 14
                            Layout.preferredHeight: 12
                            Layout.alignment: Qt.AlignVCenter

                            Rectangle {
                                x: 1
                                y: 1
                                width: 6
                                height: 3
                                radius: 1
                                color: "transparent"
                                border.color: Qt.alpha(sidebar.palette.windowText, 0.8)
                                border.width: 1
                            }
                            Rectangle {
                                x: 1
                                y: 3
                                width: 12
                                height: 8
                                radius: 1.5
                                color: Qt.alpha(sidebar.palette.windowText, 0.12)
                                border.color: Qt.alpha(sidebar.palette.windowText, 0.8)
                                border.width: 1
                            }
                        }

                        Label {
                            Layout.fillWidth: true
                            Layout.minimumWidth: 0
                            elide: Text.ElideMiddle
                            font.pixelSize: 12
                            font.weight: Font.Medium
                            color: sidebar.palette.windowText
                            text: dragGhost.primaryItem ? (dragGhost.primaryItem.name || "") : ""
                            textFormat: Text.PlainText
                        }

                        Rectangle {
                            visible: dragGhost.itemCount > 1
                            Layout.alignment: Qt.AlignVCenter
                            implicitWidth: Math.max(18, countBadgeLabel.implicitWidth + 10)
                            implicitHeight: 18
                            radius: 9
                            color: sidebar.palette.highlight

                            Label {
                                id: countBadgeLabel
                                anchors.centerIn: parent
                                text: String(dragGhost.itemCount)
                                font.pixelSize: 11
                                font.bold: true
                                color: sidebar.palette.highlightedText
                            }
                        }
                    }

                    Label {
                        visible: dragGhost.showFolderDestination || (dragGhost.showForbidden && sidebar.dropTargetUrl.length > 0)
                        Layout.fillWidth: true
                        Layout.minimumWidth: 0
                        elide: Text.ElideMiddle
                        font.pixelSize: 11
                        textFormat: Text.PlainText
                        color: dragGhost.showDestination ? sidebar.palette.highlight : "#ef4444"
                        text: dragGhost.showDestination
                            ? qsTr("Move to %1").arg(sidebar.dropTargetName)
                            : qsTr("Cannot move folder into itself")
                    }
                }
            }
        }

        // Subtle bottom-right resize handle when floating.
        Item {
            visible: !sidebar.docked
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            width: 16
            height: 16
            z: 5

            Canvas {
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                anchors.rightMargin: 2
                anchors.bottomMargin: 2
                width: 8
                height: 8
                antialiasing: true
                readonly property color gripColor: Qt.alpha(sidebar.palette.windowText,
                    explorerResizeHandleMouse.containsMouse || explorerResizeHandleMouse.pressed ? 0.55 : 0.24)
                onGripColorChanged: requestPaint()
                onAvailableChanged: if (available) requestPaint()
                onVisibleChanged: if (visible) requestPaint()
                Component.onCompleted: requestPaint()
                onPaint: {
                    const ctx = getContext("2d")
                    ctx.clearRect(0, 0, width, height)
                    ctx.strokeStyle = gripColor
                    ctx.lineWidth = 1.2
                    ctx.lineCap = "round"
                    ctx.beginPath()
                    ctx.moveTo(7.2, 2.2)
                    ctx.lineTo(2.2, 7.2)
                    ctx.moveTo(7.2, 5.2)
                    ctx.lineTo(5.2, 7.2)
                    ctx.stroke()
                }
            }

            MouseArea {
                id: explorerResizeHandleMouse
                anchors.fill: parent
                hoverEnabled: true
                preventStealing: true
                cursorShape: Qt.SizeFDiagCursor
                property point pressScene: Qt.point(0, 0)
                property real pressW: 0
                property real pressH: 0

                function scenePoint(mouse) {
                    return sidebar.dragCoordinateSpace
                        ? explorerResizeHandleMouse.mapToItem(sidebar.dragCoordinateSpace, mouse.x, mouse.y)
                        : Qt.point(mouse.x, mouse.y)
                }

                onPressed: function(mouse) {
                    sidebar.raised()
                    pressScene = scenePoint(mouse)
                    pressW = sidebar.width
                    pressH = sidebar.height
                    mouse.accepted = true
                }
                onPositionChanged: function(mouse) {
                    if (!pressed)
                        return
                    const cur = scenePoint(mouse)
                    sidebar.floatingResized(pressW + (cur.x - pressScene.x), pressH + (cur.y - pressScene.y))
                }
            }
        }
    }
}
