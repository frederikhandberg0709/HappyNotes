pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls
import QtQuick.Controls.impl as ControlsImpl
import QtQuick.Effects
import QtQuick.Layouts
import QtQuick.Shapes
import QtQuick.Templates as T
import Notes.Editor

FocusScope {
    id: root

    property var editorHost: null
    property Item backdropSource: null
    property var fileSnapshots: null
    property var thumbnailStore: null
    property real devicePixelRatio: 1.0
    property string workspaceName: ""
    property url workspaceFolder
    property var openTabs: []
    property var recentFiles: []
    property int activeTabId: 0
    property string activeFileUrl: ""

    property bool openRequested: false
    property bool gridMode: false
    readonly property bool isOpen: openRequested

    signal openFileRequested(var entry)
    signal selectTabRequested(int tabId)
    signal openInNewWindowRequested(var entry)
    signal revealInFileManagerRequested(string url)
    signal revealInSidebarRequested(string url)
    signal copyFileRequested(var entry)
    signal copyPathRequested(string url)
    signal renameItemRequested(var entry)
    signal duplicateItemRequested(var entry)
    signal trashItemRequested(var entry)
    signal dismissed()
    signal cellSnapshotUpdated(string fileUrl, var snapshot)
    signal cellMediaUpdated(string fileUrl, var mediaThumb)

    // Animation, thumbnail, & layout state.
    property real overlayProgress: 0.0
    property int highlightedIndex: -1
    property int totalMatches: 0
    property bool animateSelectionSlide: false
    property bool initialCascade: false
    property bool sizeAnimEnabled: false
    property int scrollBarQuietToken: 0
    property string activeQuery: ""
    property var contextMenuEntry: null

    readonly property bool darkMode: AppearanceSettings.darkTheme
    readonly property bool isMac: Qt.platform.os === "osx"
    readonly property bool hasQuery: activeQuery.trim().length > 0
    readonly property bool hasResults: resultsModel.count > 0
    readonly property bool showEmptyState: !hasResults && (hasQuery || controller.indexedCount === 0)
    readonly property bool showDrawer: hasResults || showEmptyState
    readonly property bool useGlassBlur:
        backdropSource !== null && GraphicsInfo.api !== GraphicsInfo.Software
    readonly property string revealMenuLabel: Qt.platform.os === "osx"
        ? qsTr("Reveal in Finder")
        : (Qt.platform.os === "windows" ? qsTr("Show in File Explorer") : qsTr("Show in File Manager"))

    readonly property real cardRadius: 14
    readonly property real headerHeight: 54
    readonly property real sectionHeaderHeight: hasResults ? 24 : 0
    readonly property real rowHeight: 46
    readonly property real rowSpacing: 2
    readonly property real rowStride: rowHeight + rowSpacing
    readonly property real listPadY: 6
    readonly property real footerHeight: showDrawer ? 32 : 0
    readonly property real emptyStateHeight: 94

    // Grid layout geometry.
    readonly property real gridPadX: 10
    readonly property real gridPadY: 8
    readonly property real gridCellHeight: 180
    readonly property real targetCardWidth: gridMode
        ? Math.min(760, Math.max(340, width - 48))
        : Math.min(580, Math.max(300, width - 48))
    property real animatedCardWidth: targetCardWidth
    readonly property real cardX: Math.round((width - animatedCardWidth) / 2)
    readonly property real cardTopY: Math.round(Math.max(36, Math.min(120, height * (gridMode ? 0.09 : 0.14))))

    readonly property real gridAvailableWidth: Math.max(160, animatedCardWidth - gridPadX * 2)
    readonly property int gridColumns: Math.max(2, Math.min(4, Math.floor(gridAvailableWidth / 168)))
    readonly property real gridCellWidth: Math.floor(gridAvailableWidth / gridColumns)
    readonly property int gridRowCount: hasResults ? Math.ceil(resultsModel.count / gridColumns) : 0

    readonly property real maxListHeight:
        Math.max(rowHeight + listPadY * 2, Math.min(368, height - cardTopY - headerHeight - sectionHeaderHeight - footerHeight - 48))
    readonly property real maxGridHeight:
        Math.max(gridCellHeight + gridPadY * 2, Math.min(436, height - cardTopY - headerHeight - sectionHeaderHeight - footerHeight - 44))

    readonly property real rawListHeight: hasResults
        ? (resultsModel.count * rowStride - rowSpacing + listPadY * 2)
        : 0
    readonly property real rawGridHeight: hasResults
        ? (gridRowCount * gridCellHeight + gridPadY * 2)
        : 0
    readonly property real clampedContentHeight: gridMode
        ? Math.min(maxGridHeight, rawGridHeight)
        : Math.min(maxListHeight, rawListHeight)
    readonly property real targetDrawerHeight: {
        if (!showDrawer)
            return 0
        if (hasResults)
            return 1 + sectionHeaderHeight + clampedContentHeight + footerHeight
        return 1 + emptyStateHeight + footerHeight
    }

    property real animatedDrawerHeight: 0
    readonly property real cardHeight: headerHeight + animatedDrawerHeight

    readonly property string sectionTitle: {
        if (hasQuery) {
            return totalMatches === 1
                ? qsTr("1 result")
                : qsTr("%1 results").arg(totalMatches)
        }
        if (recentFiles && recentFiles.length > 0)
            return qsTr("Recent & Open")
        if (openTabs && openTabs.length > 0)
            return qsTr("Open Tabs & Files")
        return workspaceName.length > 0 ? workspaceName : qsTr("Files")
    }

    readonly property string searchPlaceholder: workspaceName.length > 0
        ? qsTr("Open quickly in %1…").arg(workspaceName)
        : qsTr("Open quickly…")

    readonly property var highlightedEntry:
        (highlightedIndex >= 0 && highlightedIndex < resultsModel.count)
            ? resultsModel.get(highlightedIndex)
            : null
    readonly property bool highlightedHasFileUrl:
        !!(highlightedEntry && highlightedEntry.url && highlightedEntry.url.length > 0)

    visible: overlayProgress > 0.005
    enabled: openRequested

    SelectionColors {
        id: selectionColors
        accent: root.palette.highlight
    }

    QuickOpenController {
        id: controller
    }

    ListModel {
        id: resultsModel
    }

    // Imperative-only preview cache; never read from QML bindings to prevent binding loops.
    QtObject {
        id: previewState
        property var snapshots: ({})
        property var media: ({})
        property var mediaKinds: ({})
        property var pendingScan: []
        property var pendingCaptures: []
    }

    Timer {
        id: previewFetchTimer
        interval: 180
        repeat: false
        onTriggered: root.fetchVisibleGridPreviews()
    }

    Timer {
        id: previewChunkTimer
        interval: 16
        repeat: true
        onTriggered: root.processPreviewScanChunk()
    }

    Connections {
        target: root.fileSnapshots
        function onSnapshotReady(fileUrl, kind, snapshot) {
            if (!fileUrl)
                return
            previewState.snapshots[fileUrl] = snapshot
            if (root.gridMode && root.visible)
                root.cellSnapshotUpdated(fileUrl, snapshot)
        }
    }

    Connections {
        target: root.thumbnailStore
        function onThumbnailUpdated(fileUrl) {
            if (!fileUrl || !root.visible || !root.gridMode)
                return
            if (previewState.mediaKinds[fileUrl] === undefined)
                return
            const isVideo = !!previewState.mediaKinds[fileUrl]
            const res = root.thumbnailStore.requestThumbnail(
                fileUrl, Math.max(1.0, root.devicePixelRatio), isVideo
            )
            previewState.media[fileUrl] = res
            root.cellMediaUpdated(fileUrl, res)
        }
    }

    // Smooth drawer height & card width morphing when filtering or toggling List/Grid mode.
    Behavior on animatedDrawerHeight {
        enabled: root.sizeAnimEnabled
        NumberAnimation {
            duration: 195
            easing.type: Easing.BezierSpline
            easing.bezierCurve: [0.22, 1.0, 0.36, 1.0, 1.0, 1.0]
        }
    }

    Behavior on animatedCardWidth {
        enabled: root.sizeAnimEnabled
        NumberAnimation {
            duration: 195
            easing.type: Easing.BezierSpline
            easing.bezierCurve: [0.22, 1.0, 0.36, 1.0, 1.0, 1.0]
        }
    }

    NumberAnimation {
        id: openAnimation
        target: root
        property: "overlayProgress"
        to: 1.0
        duration: 210
        easing.type: Easing.BezierSpline
        easing.bezierCurve: [0.16, 1.0, 0.3, 1.0, 1.0, 1.0]
    }

    NumberAnimation {
        id: closeAnimation
        target: root
        property: "overlayProgress"
        to: 0.0
        duration: 135
        easing.type: Easing.InCubic
        onFinished: {
            if (!root.openRequested) {
                root.sizeAnimEnabled = false
                root.animatedDrawerHeight = 0
                resultsModel.clear()
                controller.clearIndex()
            }
        }
    }

    function open() {
        closeAnimation.stop()
        openAnimation.stop()
        stopPreviewWork(true)
        previewState.snapshots = ({})
        previewState.media = ({})
        previewState.mediaKinds = ({})

        sizeAnimEnabled = false
        animatedCardWidth = targetCardWidth
        animatedDrawerHeight = 0
        initialCascade = true
        activeQuery = ""
        searchInput.text = ""
        highlightedIndex = -1
        totalMatches = 0
        contextMenuEntry = null
        resultsModel.clear()

        controller.refreshIndex(
            workspaceFolder,
            JSON.stringify(openTabs || []),
            JSON.stringify(recentFiles || []),
            activeTabId,
            activeFileUrl || ""
        )

        openRequested = true
        openAnimation.start()

        Qt.callLater(function() {
            if (!root.openRequested)
                return
            searchInput.forceActiveFocus()
            root.sizeAnimEnabled = true
            root.runSearch("", true)
        })
    }

    function close(restoreEditorFocus) {
        if (!openRequested && overlayProgress <= 0.005)
            return
        const shouldRestore = restoreEditorFocus !== false
        if (resultContextMenu.visible)
            resultContextMenu.close()
        openRequested = false
        stopPreviewWork(true)
        openAnimation.stop()
        listScrollAnim.stop()
        gridScrollAnim.stop()
        closeAnimation.start()
        if (shouldRestore)
            dismissed()
    }

    function toggle() {
        if (openRequested)
            close(true)
        else
            open()
    }

    function setGridMode(enabled) {
        const next = !!enabled
        if (gridMode === next)
            return
        animateSelectionSlide = false
        listScrollAnim.stop()
        gridScrollAnim.stop()
        stopPreviewWork(true)
        gridMode = next
        animatedCardWidth = targetCardWidth
        animatedDrawerHeight = targetDrawerHeight
        Qt.callLater(function() {
            if (!root.openRequested)
                return
            root.ensureHighlightedVisible(false)
            if (root.gridMode)
                root.schedulePreviewFetch(50)
            searchInput.forceActiveFocus()
        })
    }

    function toggleGridMode() {
        setGridMode(!gridMode)
    }

    function runSearch(queryText, cascade) {
        activeQuery = queryText
        initialCascade = !!cascade
        const response = controller.search(queryText, 50)
        const items = (response && response.items) ? response.items : []
        totalMatches = (response && response.totalMatches !== undefined) ? response.totalMatches : items.length
        syncResultsModel(items)
        animatedDrawerHeight = targetDrawerHeight
        if (resultsModel.count > 0) {
            animateSelectionSlide = false
            highlightedIndex = 0
            suspendScrollBarReveal()
            listScrollAnim.stop()
            gridScrollAnim.stop()
            if (gridMode)
                resultsGrid.positionViewAtBeginning()
            else
                resultsList.positionViewAtBeginning()
            resumeScrollBarRevealLater()
            if (gridMode)
                schedulePreviewFetch(cascade ? 50 : 180)
        } else {
            highlightedIndex = -1
            stopPreviewWork(true)
        }
    }

    function syncResultsModel(items) {
        const wantedKeys = ({})
        for (let i = 0; i < items.length; ++i)
            wantedKeys[items[i].key] = true

        // 1. Remove non-matching rows (triggers smooth fade-out remove transition).
        for (let i = resultsModel.count - 1; i >= 0; --i) {
            if (!wantedKeys[resultsModel.get(i).key])
                resultsModel.remove(i)
        }

        // 2. Reorder existing rows and insert new rows at their ranked slots.
        for (let targetIdx = 0; targetIdx < items.length; ++targetIdx) {
            const item = items[targetIdx]
            const baseJson = JSON.stringify(item.baseMatches || [])
            const extJson = JSON.stringify(item.extMatches || [])
            const dirJson = JSON.stringify(item.dirMatches || [])

            let existingIdx = -1
            for (let j = targetIdx; j < resultsModel.count; ++j) {
                if (resultsModel.get(j).key === item.key) {
                    existingIdx = j
                    break
                }
            }

            if (existingIdx >= 0) {
                if (existingIdx !== targetIdx)
                    resultsModel.move(existingIdx, targetIdx, 1)
                const row = resultsModel.get(targetIdx)
                if (row.baseMatchesJson !== baseJson)
                    resultsModel.setProperty(targetIdx, "baseMatchesJson", baseJson)
                if (row.extMatchesJson !== extJson)
                    resultsModel.setProperty(targetIdx, "extMatchesJson", extJson)
                if (row.dirMatchesJson !== dirJson)
                    resultsModel.setProperty(targetIdx, "dirMatchesJson", dirJson)
                if (row.isOpenTab !== !!item.isOpenTab)
                    resultsModel.setProperty(targetIdx, "isOpenTab", !!item.isOpenTab)
                if (row.isActiveTab !== !!item.isActiveTab)
                    resultsModel.setProperty(targetIdx, "isActiveTab", !!item.isActiveTab)
            } else {
                resultsModel.insert(targetIdx, {
                    key: item.key || "",
                    url: item.url || "",
                    tabId: item.tabId || 0,
                    name: item.name || "",
                    baseName: item.baseName || "",
                    visibleExtension: item.visibleExtension || "",
                    relativeDir: item.relativeDir || "",
                    kind: item.kind || "file",
                    isOpenTab: !!item.isOpenTab,
                    isActiveTab: !!item.isActiveTab,
                    isRecent: !!item.isRecent,
                    inWorkspace: !!item.inWorkspace,
                    baseMatchesJson: baseJson,
                    extMatchesJson: extJson,
                    dirMatchesJson: dirJson
                })
            }
        }
    }

    function cachedSnapshotFor(url) {
        if (!url)
            return null
        return previewState.snapshots[url] || null
    }

    function cachedMediaThumbnailFor(url) {
        if (!url)
            return null
        return previewState.media[url] || null
    }

    function stopPreviewWork(clearQueue) {
        previewFetchTimer.stop()
        previewChunkTimer.stop()
        previewState.pendingScan = []
        previewState.pendingCaptures = []
        if (fileSnapshots) {
            if (clearQueue)
                fileSnapshots.clearSourceQueue("quick-open")
            fileSnapshots.paused = false
        }
    }

    function schedulePreviewFetch(delayMs) {
        if (!openRequested || !gridMode)
            return
        previewChunkTimer.stop()
        previewState.pendingScan = []
        previewState.pendingCaptures = []
        if (fileSnapshots)
            fileSnapshots.paused = true
        previewFetchTimer.interval = delayMs !== undefined ? delayMs : 180
        previewFetchTimer.restart()
    }

    function fetchVisibleGridPreviews() {
        if (!openRequested || !gridMode || resultsModel.count === 0) {
            stopPreviewWork(true)
            return
        }
        if (resultsGrid.moving) {
            previewFetchTimer.interval = 120
            previewFetchTimer.restart()
            return
        }

        if (fileSnapshots) {
            fileSnapshots.clearSourceQueue("quick-open")
            fileSnapshots.paused = false
        }

        const cols = Math.max(1, gridColumns)
        const cellH = Math.max(1, gridCellHeight)
        const viewTop = resultsGrid.contentY - resultsGrid.originY
        const effectiveHeight = resultsGrid.height > cellH ? resultsGrid.height : maxGridHeight
        const viewBottom = viewTop + Math.max(cellH, effectiveHeight)
        const firstRow = Math.max(0, Math.floor(viewTop / cellH))
        const lastRow = Math.max(firstRow, Math.ceil(viewBottom / cellH) - 1)
        const startIdx = Math.min(resultsModel.count, firstRow * cols)
        const endIdx = Math.min(resultsModel.count, (lastRow + 1) * cols)

        const scan = []
        for (let i = startIdx; i < endIdx; ++i) {
            const row = resultsModel.get(i)
            if (!row || !row.url)
                continue
            const url = row.url
            const kind = row.kind
            if ((kind === "markdown" || kind === "canvas") && fileSnapshots) {
                if (previewState.snapshots[url] === undefined)
                    scan.push({ url: url, kind: kind })
            } else if ((kind === "image" || kind === "video") && thumbnailStore) {
                if (previewState.media[url] === undefined)
                    scan.push({ url: url, kind: kind })
            }
        }

        previewState.pendingScan = scan
        previewState.pendingCaptures = []
        if (scan.length > 0) {
            processPreviewScanChunk()
            if (previewState.pendingScan.length > 0)
                previewChunkTimer.start()
        }
    }

    function processPreviewScanChunk() {
        if (!openRequested || !gridMode || resultsGrid.moving) {
            previewChunkTimer.stop()
            return
        }

        const dpr = Math.max(1.0, devicePixelRatio)
        const budget = 2
        let processed = 0

        while (processed < budget && previewState.pendingScan.length > 0) {
            const item = previewState.pendingScan.shift()
            ++processed
            const url = item.url
            const kind = item.kind
            if (kind === "markdown" || kind === "canvas") {
                if (!fileSnapshots || previewState.snapshots[url] !== undefined)
                    continue
                const diskSnap = fileSnapshots.cached(url, kind)
                if (diskSnap) {
                    previewState.snapshots[url] = diskSnap
                    cellSnapshotUpdated(url, diskSnap)
                } else {
                    previewState.snapshots[url] = { status: "loading" }
                    previewState.pendingCaptures.push(item)
                }
            } else if (kind === "image" || kind === "video") {
                if (!thumbnailStore || previewState.media[url] !== undefined)
                    continue
                const isVideo = kind === "video"
                previewState.mediaKinds[url] = isVideo
                const res = thumbnailStore.requestThumbnail(url, dpr, isVideo)
                previewState.media[url] = res
                if (res && res.status === "ready")
                    cellMediaUpdated(url, res)
            }
        }

        if (previewState.pendingScan.length === 0) {
            previewChunkTimer.stop()
            const toCapture = previewState.pendingCaptures
            previewState.pendingCaptures = []
            if (fileSnapshots && toCapture.length > 0) {
                // Queue in reverse order with priority=true so top-left visible items render first.
                for (let i = toCapture.length - 1; i >= 0; --i) {
                    fileSnapshots.queueCapture(
                        toCapture[i].url, toCapture[i].kind, true, "quick-open"
                    )
                }
            }
        }
    }

    function escapeHtml(text) {
        return text
            .replace(/&/g, "&amp;")
            .replace(/</g, "&lt;")
            .replace(/>/g, "&gt;")
    }

    function formatHighlightedText(text, matchesJson, matchColor) {
        if (!text || text.length === 0)
            return ""
        let ranges = null
        if (matchesJson && matchesJson.length > 2) {
            try {
                ranges = JSON.parse(matchesJson)
            } catch (e) {
                ranges = null
            }
        }
        if (!ranges || ranges.length < 2)
            return escapeHtml(text)

        let out = ""
        let cursor = 0
        for (let i = 0; i + 1 < ranges.length; i += 2) {
            const start = Math.max(cursor, Math.min(text.length, ranges[i]))
            const end = Math.max(start, Math.min(text.length, ranges[i + 1]))
            if (start > cursor)
                out += escapeHtml(text.slice(cursor, start))
            if (end > start) {
                out += "<font color=\"" + matchColor + "\">"
                    + escapeHtml(text.slice(start, end))
                    + "</font>"
            }
            cursor = end
        }
        if (cursor < text.length)
            out += escapeHtml(text.slice(cursor))
        return out
    }

    function formatFileTitle(baseName, visibleExt, baseMatchesJson, extMatchesJson, highlighted) {
        const matchColor = root.darkMode
            ? Qt.lighter(root.palette.highlight, 1.32).toString()
            : Qt.darker(root.palette.highlight, 1.15).toString()
        const extColor = Qt.alpha(root.palette.windowText, highlighted ? 0.56 : 0.42).toString()
        let html = formatHighlightedText(baseName, baseMatchesJson, matchColor)
        if (visibleExt && visibleExt.length > 0) {
            html += "<font color=\"" + extColor + "\">"
                + formatHighlightedText(visibleExt, extMatchesJson, matchColor)
                + "</font>"
        }
        return html
    }

    function formatRelativeDir(relativeDir, dirMatchesJson) {
        if (!relativeDir || relativeDir.length === 0)
            return ""
        const matchColor = root.darkMode
            ? Qt.lighter(root.palette.highlight, 1.28).toString()
            : Qt.darker(root.palette.highlight, 1.12).toString()
        return formatHighlightedText(relativeDir, dirMatchesJson, matchColor)
    }

    function iconSourceForKind(kind) {
        const base = "qrc:/qt/qml/Notes/Editor/assets/lucide/"
        switch (kind) {
        case "markdown":
            return base + "file-text.svg"
        case "canvas":
            return base + "layout-dashboard.svg"
        case "image":
            return base + "image.svg"
        case "video":
            return base + "video.svg"
        default:
            return base + "file.svg"
        }
    }

    function ensureHighlightedVisible(animated) {
        if (highlightedIndex < 0 || resultsModel.count === 0)
            return

        if (gridMode) {
            if (!animated) {
                gridScrollAnim.stop()
                resultsGrid.forceLayout()
            }
            const minY = resultsGrid.originY - resultsGrid.topMargin
            const maxY = Math.max(
                minY,
                resultsGrid.originY + resultsGrid.contentHeight + resultsGrid.bottomMargin - resultsGrid.height
            )
            const row = Math.floor(highlightedIndex / Math.max(1, gridColumns))
            const itemTop = resultsGrid.originY + row * gridCellHeight
            const itemBottom = itemTop + gridCellHeight
            const currentY = gridScrollAnim.running ? gridScrollAnim.to : resultsGrid.contentY
            const rowMinY = itemBottom - resultsGrid.height + resultsGrid.bottomMargin
            const rowMaxY = itemTop - resultsGrid.topMargin
            const targetY = Math.max(minY, Math.min(maxY, rowMaxY, Math.max(rowMinY, currentY)))
            if (Math.abs(targetY - currentY) <= 0.5)
                return

            resultsGrid.cancelFlick()
            gridScrollAnim.stop()
            if (animated) {
                gridScrollAnim.to = targetY
                gridScrollAnim.start()
            } else {
                resultsGrid.contentY = targetY
            }
            return
        }

        if (!animated) {
            listScrollAnim.stop()
            resultsList.forceLayout()
        }
        const minY = resultsList.originY - resultsList.topMargin
        const maxY = Math.max(
            minY,
            resultsList.originY + resultsList.contentHeight + resultsList.bottomMargin - resultsList.height
        )
        const itemTop = resultsList.originY + highlightedIndex * rowStride
        const itemBottom = itemTop + rowHeight
        const currentY = listScrollAnim.running ? listScrollAnim.to : resultsList.contentY

        const rowMinY = itemBottom - resultsList.height + resultsList.bottomMargin
        const rowMaxY = itemTop - resultsList.topMargin
        const targetY = Math.max(minY, Math.min(maxY, rowMaxY, Math.max(rowMinY, currentY)))
        if (Math.abs(targetY - currentY) <= 0.5)
            return

        resultsList.cancelFlick()
        listScrollAnim.stop()
        if (animated) {
            listScrollAnim.to = targetY
            listScrollAnim.start()
        } else {
            resultsList.contentY = targetY
        }
    }

    function moveHighlightBy(delta) {
        const count = resultsModel.count
        if (count === 0)
            return
        const prevIdx = highlightedIndex
        let nextIdx
        if (Math.abs(delta) === 1) {
            nextIdx = prevIdx < 0
                ? (delta > 0 ? 0 : count - 1)
                : (prevIdx + delta + count) % count
        } else {
            nextIdx = Math.max(0, Math.min(count - 1, (prevIdx < 0 ? 0 : prevIdx) + delta))
        }
        const smooth = prevIdx >= 0 && (Math.abs(nextIdx - prevIdx) === 1
            || (gridMode && Math.abs(nextIdx - prevIdx) === gridColumns))
        animateSelectionSlide = smooth
        highlightedIndex = nextIdx
        ensureHighlightedVisible(smooth)
    }

    function suspendScrollBarReveal() {
        ++scrollBarQuietToken
        resultsScrollBar.ready = false
        gridScrollBar.ready = false
    }

    function resumeScrollBarRevealLater() {
        const token = ++scrollBarQuietToken
        resultsScrollBar.ready = false
        gridScrollBar.ready = false
        Qt.callLater(function() {
            if (root.scrollBarQuietToken !== token)
                return
            resultsScrollBar.lastSize = resultsScrollBar.size
            resultsScrollBar.lastPosition = resultsScrollBar.position
            resultsScrollBar.ready = true
            gridScrollBar.lastSize = gridScrollBar.size
            gridScrollBar.lastPosition = gridScrollBar.position
            gridScrollBar.ready = true
        })
    }

    function entrySnapshotFromIndex(index) {
        if (index < 0 || index >= resultsModel.count)
            return null
        const row = resultsModel.get(index)
        if (!row)
            return null
        return {
            url: row.url || "",
            name: row.name || "",
            kind: row.kind || "file",
            tabId: row.tabId || 0,
            isDir: false,
            inWorkspace: !!row.inWorkspace
        }
    }

    function openContextMenuForIndex(index, anchorItem, pos) {
        const entry = entrySnapshotFromIndex(index)
        if (!entry)
            return
        animateSelectionSlide = false
        highlightedIndex = index
        contextMenuEntry = entry
        if (pos)
            resultContextMenu.popup(anchorItem, pos.x, pos.y)
        else
            resultContextMenu.popup(anchorItem, 0, anchorItem.height)
    }

    function executeAction(entry, actionMode) {
        if (!entry)
            return

        if (actionMode === "reveal") {
            if (!entry.url)
                return
            close(false)
            revealInFileManagerRequested(entry.url)
            return
        }

        if (actionMode === "revealSidebar") {
            if (!entry.url || !entry.inWorkspace)
                return
            close(false)
            revealInSidebarRequested(entry.url)
            return
        }

        if (actionMode === "newWindow") {
            if (!entry.url)
                return
            close(false)
            openInNewWindowRequested(entry)
            return
        }

        if (actionMode === "copyFile") {
            if (!entry.url)
                return
            close(true)
            copyFileRequested(entry)
            return
        }

        if (actionMode === "copyPath") {
            if (!entry.url)
                return
            close(true)
            copyPathRequested(entry.url)
            return
        }

        if (actionMode === "rename") {
            if (!entry.url)
                return
            close(false)
            renameItemRequested(entry)
            return
        }

        if (actionMode === "duplicate") {
            if (!entry.url)
                return
            close(false)
            duplicateItemRequested(entry)
            return
        }

        if (actionMode === "trash") {
            if (!entry.url)
                return
            close(false)
            trashItemRequested(entry)
            return
        }

        close(false)
        if (entry.tabId > 0 && !entry.url)
            selectTabRequested(entry.tabId)
        else if (entry.url)
            openFileRequested(entry)
    }

    function activateIndex(index, actionMode) {
        executeAction(entrySnapshotFromIndex(index), actionMode)
    }

    function handleInputKey(event) {
        if (searchInput.inputMethodComposing)
            return
        const mods = event.modifiers & ~Qt.KeypadModifier
        if (event.key === Qt.Key_Escape && mods === Qt.NoModifier) {
            event.accepted = true
            close(true)
            return
        }
        if ((event.key === Qt.Key_K || event.key === Qt.Key_P) && mods === Qt.ControlModifier) {
            event.accepted = true
            close(true)
            return
        }
        if (event.key === Qt.Key_G && mods === Qt.ControlModifier) {
            event.accepted = true
            toggleGridMode()
            return
        }
        if (event.key === Qt.Key_Down && mods === Qt.NoModifier) {
            event.accepted = true
            moveHighlightBy(gridMode ? gridColumns : 1)
            return
        }
        if (event.key === Qt.Key_Up && mods === Qt.NoModifier) {
            event.accepted = true
            moveHighlightBy(gridMode ? -gridColumns : -1)
            return
        }
        if (gridMode && mods === Qt.NoModifier && searchInput.text.length === 0) {
            if (event.key === Qt.Key_Right) {
                event.accepted = true
                moveHighlightBy(1)
                return
            }
            if (event.key === Qt.Key_Left) {
                event.accepted = true
                moveHighlightBy(-1)
                return
            }
        }
        if (event.key === Qt.Key_Tab && mods === Qt.NoModifier) {
            event.accepted = true
            moveHighlightBy(1)
            return
        }
        if (event.key === Qt.Key_Backtab || (event.key === Qt.Key_Tab && mods === Qt.ShiftModifier)) {
            event.accepted = true
            moveHighlightBy(-1)
            return
        }
        if (root.isMac && mods === Qt.MetaModifier && event.key === Qt.Key_N) {
            event.accepted = true
            moveHighlightBy(1)
            return
        }
        if (root.isMac && mods === Qt.MetaModifier && event.key === Qt.Key_P) {
            event.accepted = true
            moveHighlightBy(-1)
            return
        }
        if (event.key === Qt.Key_PageDown && mods === Qt.NoModifier) {
            event.accepted = true
            moveHighlightBy(gridMode ? gridColumns * 2 : 5)
            return
        }
        if (event.key === Qt.Key_PageUp && mods === Qt.NoModifier) {
            event.accepted = true
            moveHighlightBy(gridMode ? -gridColumns * 2 : -5)
            return
        }
        if (resultsModel.count > 0) {
            const targetIdx = highlightedIndex >= 0 ? highlightedIndex : 0
            if (event.key === Qt.Key_R && mods === (Qt.ControlModifier | Qt.ShiftModifier)) {
                event.accepted = true
                activateIndex(targetIdx, "revealSidebar")
                return
            }
            if (event.key === Qt.Key_C && mods === (Qt.ControlModifier | Qt.ShiftModifier)) {
                event.accepted = true
                activateIndex(targetIdx, "copyFile")
                return
            }
            if (event.key === Qt.Key_C && mods === (Qt.ControlModifier | Qt.AltModifier)) {
                event.accepted = true
                activateIndex(targetIdx, "copyPath")
                return
            }
            if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                event.accepted = true
                if (mods === Qt.ShiftModifier)
                    activateIndex(targetIdx, "newWindow")
                else if (mods === Qt.AltModifier)
                    activateIndex(targetIdx, "reveal")
                else if (mods === Qt.NoModifier)
                    activateIndex(targetIdx, "open")
            }
        }
    }

    onTargetDrawerHeightChanged: {
        if (openRequested && sizeAnimEnabled)
            animatedDrawerHeight = targetDrawerHeight
    }

    onTargetCardWidthChanged: {
        if (openRequested && sizeAnimEnabled)
            animatedCardWidth = targetCardWidth
        else
            animatedCardWidth = targetCardWidth
    }

    // Native right-click context menu for results with keyboard shortcuts displayed.
    Menu {
        id: resultContextMenu
        popupType: Popup.Native

        readonly property var targetEntry: root.contextMenuEntry
        readonly property bool hasUrl: !!(targetEntry && targetEntry.url && targetEntry.url.length > 0)
        readonly property bool canRevealSidebar: hasUrl && !!targetEntry.inWorkspace && root.workspaceName.length > 0

        MenuItem {
            action: Action {
                text: qsTr("Open")
                shortcut: "Return"
                enabled: resultContextMenu.visible && resultContextMenu.targetEntry !== null
                onTriggered: root.executeAction(resultContextMenu.targetEntry, "open")
            }
        }
        MenuItem {
            visible: resultContextMenu.hasUrl
            action: Action {
                text: qsTr("Open in New Window")
                shortcut: "Shift+Return"
                enabled: resultContextMenu.visible && resultContextMenu.hasUrl
                onTriggered: root.executeAction(resultContextMenu.targetEntry, "newWindow")
            }
        }

        MenuSeparator { visible: resultContextMenu.hasUrl }

        MenuItem {
            visible: resultContextMenu.hasUrl
            action: Action {
                text: root.revealMenuLabel
                shortcut: "Alt+Return"
                enabled: resultContextMenu.visible && resultContextMenu.hasUrl
                onTriggered: root.executeAction(resultContextMenu.targetEntry, "reveal")
            }
        }
        MenuItem {
            visible: resultContextMenu.canRevealSidebar
            action: Action {
                text: qsTr("Reveal in Sidebar")
                shortcut: "Ctrl+Shift+R"
                enabled: resultContextMenu.visible && resultContextMenu.canRevealSidebar
                onTriggered: root.executeAction(resultContextMenu.targetEntry, "revealSidebar")
            }
        }

        MenuSeparator { visible: resultContextMenu.hasUrl }

        MenuItem {
            visible: resultContextMenu.hasUrl
            action: Action {
                text: qsTr("Copy File")
                shortcut: "Ctrl+Shift+C"
                enabled: resultContextMenu.visible && resultContextMenu.hasUrl
                onTriggered: root.executeAction(resultContextMenu.targetEntry, "copyFile")
            }
        }
        MenuItem {
            visible: resultContextMenu.hasUrl
            action: Action {
                text: qsTr("Copy Path")
                shortcut: "Ctrl+Alt+C"
                enabled: resultContextMenu.visible && resultContextMenu.hasUrl
                onTriggered: root.executeAction(resultContextMenu.targetEntry, "copyPath")
            }
        }

        MenuSeparator { visible: resultContextMenu.hasUrl }

        MenuItem {
            visible: resultContextMenu.hasUrl
            text: qsTr("Rename…")
            enabled: resultContextMenu.hasUrl
            onTriggered: root.executeAction(resultContextMenu.targetEntry, "rename")
        }
        MenuItem {
            visible: resultContextMenu.hasUrl
            text: qsTr("Duplicate")
            enabled: resultContextMenu.hasUrl
            onTriggered: root.executeAction(resultContextMenu.targetEntry, "duplicate")
        }

        MenuSeparator { visible: resultContextMenu.hasUrl }

        MenuItem {
            visible: resultContextMenu.hasUrl
            text: qsTr("Move to Trash")
            enabled: resultContextMenu.hasUrl
            onTriggered: root.executeAction(resultContextMenu.targetEntry, "trash")
        }
    }

    // Subtle translucent backdrop scrim; clicking anywhere outside the floating bar dismisses it.
    Rectangle {
        id: scrim
        anchors.fill: parent
        color: Qt.alpha("#000000", root.darkMode ? 0.24 : 0.11)
        opacity: root.overlayProgress

        MouseArea {
            anchors.fill: parent
            acceptedButtons: Qt.AllButtons
            onPressed: function(mouse) {
                mouse.accepted = true
                root.close(true)
            }
            onWheel: function(wheel) { wheel.accepted = true }
        }
    }

    // Floating Spotlight / Raycast search container.
    Item {
        id: cardContainer

        readonly property real entranceOffsetY: (1.0 - root.overlayProgress) * -12
        readonly property real entranceScale: 0.96 + 0.04 * root.overlayProgress

        x: root.cardX
        y: Math.round(root.cardTopY + entranceOffsetY)
        width: Math.round(root.animatedCardWidth)
        height: Math.round(root.cardHeight)
        opacity: Math.min(1.0, root.overlayProgress * 1.15)
        scale: entranceScale
        transformOrigin: Item.Top

        // Absorb pointer and wheel events over the floating card so they never reach the editor.
        MouseArea {
            anchors.fill: parent
            acceptedButtons: Qt.AllButtons
            onPressed: function(mouse) {
                mouse.accepted = true
                searchInput.forceActiveFocus()
            }
            onWheel: function(wheel) { wheel.accepted = true }
        }

        // Shadow emitter shape (invisible directly, rendered with soft shadow via MultiEffect).
        Rectangle {
            id: shadowEmitter
            anchors.fill: parent
            radius: root.cardRadius
            color: root.darkMode ? "#121216" : "#ffffff"
            antialiasing: true
            visible: false
        }

        MultiEffect {
            anchors.fill: shadowEmitter
            source: shadowEmitter
            visible: root.visible
            autoPaddingEnabled: true
            shadowEnabled: true
            shadowColor: Qt.alpha("#000000", root.darkMode ? 0.56 : 0.22)
            shadowOpacity: 1.0
            shadowBlur: 0.9
            blurMax: 36
            shadowHorizontalOffset: 0
            shadowVerticalOffset: 12
            shadowScale: 1.0
        }

        // Real-time frosted glass backdrop blur clipped cleanly to the rounded card corners.
        Item {
            id: glassBackdrop
            anchors.fill: parent
            visible: root.useGlassBlur && root.visible

            ShaderEffectSource {
                id: backdropCapture
                anchors.fill: parent
                visible: false
                sourceItem: root.useGlassBlur ? root.backdropSource : null
                sourceRect: Qt.rect(
                    Math.max(0, cardContainer.x),
                    Math.max(0, cardContainer.y),
                    Math.max(1, cardContainer.width),
                    Math.max(1, cardContainer.height)
                )
                textureSize: Qt.size(
                    Math.max(1, Math.round(cardContainer.width * Math.max(1.0, root.devicePixelRatio) * 0.5)),
                    Math.max(1, Math.round(cardContainer.height * Math.max(1.0, root.devicePixelRatio) * 0.5))
                )
                live: root.visible && root.useGlassBlur
                hideSource: false
                smooth: true
                wrapMode: ShaderEffectSource.ClampToEdge
            }

            Rectangle {
                id: glassMaskShape
                anchors.fill: parent
                radius: root.cardRadius
                color: "#ffffff"
                antialiasing: true
                visible: false
            }

            ShaderEffectSource {
                id: glassMaskTexture
                sourceItem: root.useGlassBlur ? glassMaskShape : null
                hideSource: true
                visible: false
            }

            MultiEffect {
                anchors.fill: parent
                source: backdropCapture
                blurEnabled: true
                blur: 1.0
                blurMax: 48
                saturation: root.darkMode ? 0.14 : 0.08
                maskEnabled: true
                maskSource: glassMaskTexture
                autoPaddingEnabled: false
            }
        }

        // Translucent frosted glass surface tint + crisp outer hairline border.
        Rectangle {
            id: cardSurface
            anchors.fill: parent
            radius: root.cardRadius
            antialiasing: true
            color: root.darkMode
                ? Qt.alpha(Qt.tint(root.palette.window, Qt.alpha("#ffffff", 0.05)), root.useGlassBlur ? 0.74 : 0.95)
                : Qt.alpha(root.palette.base, root.useGlassBlur ? 0.80 : 0.96)
            border.width: 1
            border.color: Qt.alpha(root.palette.windowText, root.darkMode ? 0.18 : 0.14)

            // Subtle inner specular highlight rim at the top edge.
            Rectangle {
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.top: parent.top
                anchors.leftMargin: root.cardRadius
                anchors.rightMargin: root.cardRadius
                anchors.topMargin: 1
                height: 1
                color: Qt.alpha("#ffffff", root.darkMode ? 0.10 : 0.55)
            }
        }

        // Clipped card interior so expanding/collapsing results stay neatly inside the card.
        Item {
            id: cardContent
            anchors.fill: parent
            clip: true

            // Top Spotlight-style search bar row.
            Item {
                id: searchHeader
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.top: parent.top
                height: root.headerHeight

                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: 16
                    anchors.rightMargin: 14
                    spacing: 10

                    ControlsImpl.ColorImage {
                        Layout.preferredWidth: 18
                        Layout.preferredHeight: 18
                        Layout.alignment: Qt.AlignVCenter
                        source: "qrc:/qt/qml/Notes/Editor/assets/lucide/search.svg"
                        sourceSize.width: Math.ceil(width * Math.max(1.0, root.devicePixelRatio))
                        sourceSize.height: Math.ceil(height * Math.max(1.0, root.devicePixelRatio))
                        color: root.hasQuery
                            ? (root.darkMode ? Qt.lighter(root.palette.highlight, 1.25) : root.palette.highlight)
                            : Qt.alpha(root.palette.windowText, searchInput.activeFocus ? 0.78 : 0.52)

                        Behavior on color {
                            ColorAnimation { duration: 150; easing.type: Easing.OutCubic }
                        }
                    }

                    T.TextField {
                        id: searchInput
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        placeholderText: root.searchPlaceholder
                        font.pixelSize: 17
                        font.weight: Font.Normal
                        selectByMouse: true
                        leftPadding: 0
                        rightPadding: 0
                        topPadding: 0
                        bottomPadding: 0
                        verticalAlignment: TextInput.AlignVCenter
                        color: root.palette.windowText
                        selectionColor: root.palette.highlight
                        selectedTextColor: root.palette.highlightedText
                        placeholderTextColor: Qt.alpha(root.palette.windowText, 0.40)
                        Accessible.name: qsTr("Open Quickly")

                        onTextEdited: root.runSearch(text, false)
                        Keys.onPressed: function(event) { root.handleInputKey(event) }

                        Text {
                            visible: searchInput.text.length === 0 && !searchInput.preeditText
                            anchors.fill: parent
                            text: searchInput.placeholderText
                            font: searchInput.font
                            color: searchInput.placeholderTextColor
                            verticalAlignment: Text.AlignVCenter
                            elide: Text.ElideRight
                        }
                    }

                    // Animated circular clear button when a query is present.
                    Item {
                        Layout.preferredWidth: searchInput.text.length > 0 ? 22 : 0
                        Layout.preferredHeight: 22
                        Layout.alignment: Qt.AlignVCenter
                        visible: Layout.preferredWidth > 0

                        BasicClearButton {
                            anchors.fill: parent
                            darkMode: root.darkMode
                            inkColor: root.palette.windowText
                            accentColor: root.palette.highlight
                            opacity: searchInput.text.length > 0 ? 1.0 : 0.0
                            scale: searchInput.text.length > 0 ? 1.0 : 0.75
                            onClicked: {
                                searchInput.clear()
                                root.runSearch("", false)
                                searchInput.forceActiveFocus()
                            }

                            Behavior on opacity {
                                NumberAnimation { duration: 130; easing.type: Easing.OutCubic }
                            }
                            Behavior on scale {
                                NumberAnimation { duration: 150; easing.type: Easing.OutCubic }
                            }
                        }
                    }

                    // Minimalistic List / Grid view mode toggle pill.
                    Rectangle {
                        id: viewTogglePill
                        Layout.alignment: Qt.AlignVCenter
                        implicitWidth: 52
                        implicitHeight: 24
                        radius: 6
                        antialiasing: true
                        color: Qt.alpha(root.palette.windowText, root.darkMode ? 0.07 : 0.05)
                        border.width: 1
                        border.color: Qt.alpha(root.palette.windowText, root.darkMode ? 0.11 : 0.09)

                        // Sliding active pill indicator.
                        Rectangle {
                            x: root.gridMode ? 26 : 2
                            y: 2
                            width: 24
                            height: 20
                            radius: 4.5
                            antialiasing: true
                            color: Qt.alpha(root.palette.highlight, root.darkMode ? 0.28 : 0.16)
                            border.width: 1
                            border.color: selectionColors.border

                            Behavior on x {
                                NumberAnimation { duration: 140; easing.type: Easing.OutCubic }
                            }
                        }

                        Row {
                            anchors.fill: parent
                            anchors.margins: 2
                            spacing: 0

                            ViewModeIconButton {
                                id: listModeBtn
                                width: 24
                                height: 20
                                active: !root.gridMode
                                darkMode: root.darkMode
                                inkColor: root.palette.windowText
                                accentColor: root.palette.highlight
                                hoverHost: root.editorHost
                                hoverKey: "button:quick-open-list-view"
                                tooltipText: qsTr("List View")
                                tooltipShortcut: "Ctrl+G"
                                Accessible.name: qsTr("List View")
                                onClicked: root.setGridMode(false)

                                Shape {
                                    anchors.centerIn: parent
                                    width: 12
                                    height: 10
                                    ShapePath {
                                        fillColor: "transparent"
                                        strokeColor: listModeBtn.glyphColor
                                        strokeWidth: 1.4
                                        capStyle: ShapePath.RoundCap
                                        PathSvg { path: "M 1 2 L 11 2 M 1 5 L 11 5 M 1 8 L 11 8" }
                                    }
                                }
                            }

                            ViewModeIconButton {
                                id: gridModeBtn
                                width: 24
                                height: 20
                                active: root.gridMode
                                darkMode: root.darkMode
                                inkColor: root.palette.windowText
                                accentColor: root.palette.highlight
                                hoverHost: root.editorHost
                                hoverKey: "button:quick-open-grid-view"
                                tooltipText: qsTr("Grid View")
                                tooltipShortcut: "Ctrl+G"
                                Accessible.name: qsTr("Grid View")
                                onClicked: root.setGridMode(true)

                                Grid {
                                    anchors.centerIn: parent
                                    columns: 2
                                    spacing: 2
                                    Repeater {
                                        model: 4
                                        Rectangle {
                                            width: 4
                                            height: 4
                                            radius: 1
                                            color: gridModeBtn.glyphColor
                                        }
                                    }
                                }
                            }
                        }
                    }

                    // Subtle ESC keycap badge.
                    KeycapPill {
                        Layout.alignment: Qt.AlignVCenter
                        text: qsTr("ESC")
                        darkMode: root.darkMode
                        inkColor: root.palette.windowText
                        clickable: true
                        onClicked: root.close(true)
                    }
                }
            }

            // Hairline divider between search input and animated results drawer.
            Rectangle {
                id: headerDivider
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.top: searchHeader.bottom
                height: 1
                opacity: root.animatedDrawerHeight > 4 ? 1.0 : 0.0
                color: Qt.alpha(root.palette.windowText, root.darkMode ? 0.11 : 0.09)

                Behavior on opacity {
                    NumberAnimation { duration: 140; easing.type: Easing.OutCubic }
                }
            }

            // Animated results drawer area.
            Item {
                id: drawerContainer
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.top: headerDivider.bottom
                anchors.bottom: parent.bottom
                visible: root.animatedDrawerHeight > 1

                // Slim Raycast-style section header.
                Item {
                    id: sectionHeader
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.top: parent.top
                    height: root.sectionHeaderHeight
                    visible: root.hasResults

                    RowLayout {
                        anchors.fill: parent
                        anchors.leftMargin: 16
                        anchors.rightMargin: 16
                        anchors.topMargin: 4
                        spacing: 8

                        Text {
                            text: root.sectionTitle
                            textFormat: Text.PlainText
                            font.pixelSize: 11
                            font.weight: Font.DemiBold
                            color: Qt.alpha(root.palette.windowText, 0.48)
                            elide: Text.ElideRight
                            Layout.fillWidth: true
                        }

                        Text {
                            visible: !root.hasQuery && controller.indexedCount > 0
                            text: controller.indexedCount === 1
                                ? qsTr("1 file")
                                : qsTr("%1 files").arg(controller.indexedCount)
                            textFormat: Text.PlainText
                            font.pixelSize: 11
                            color: Qt.alpha(root.palette.windowText, 0.36)
                        }
                    }
                }

                // =====================================================================
                // LIST VIEW MODE
                // =====================================================================
                ListView {
                    id: resultsList
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.top: sectionHeader.bottom
                    anchors.bottom: footerBar.top
                    visible: root.hasResults && !root.gridMode
                    clip: true
                    topMargin: root.listPadY
                    bottomMargin: root.listPadY
                    spacing: root.rowSpacing
                    boundsBehavior: Flickable.StopAtBounds
                    keyNavigationEnabled: false
                    model: (!root.gridMode && root.visible) ? resultsModel : null

                    SpanInspector { id: listOverscrollInspector }
                    Component.onCompleted: listOverscrollInspector.installOverscrollFilter(resultsList)
                    onMovementStarted: listScrollAnim.stop()

                    NumberAnimation {
                        id: listScrollAnim
                        target: resultsList
                        property: "contentY"
                        duration: 130
                        easing.type: Easing.OutCubic
                    }

                    add: Transition {
                        id: rowAddTransition
                        SequentialAnimation {
                            PropertyAction {
                                property: "opacity"
                                value: 0.0
                            }
                            PropertyAction {
                                property: "y"
                                value: rowAddTransition.ViewTransition.destination.y
                                    + (root.initialCascade ? 10 : 6)
                            }
                            PauseAnimation {
                                duration: root.initialCascade
                                    ? Math.min(rowAddTransition.ViewTransition.index, 7) * 18
                                    : 0
                            }
                            ParallelAnimation {
                                NumberAnimation {
                                    property: "opacity"
                                    from: 0.0
                                    to: 1.0
                                    duration: root.initialCascade ? 175 : 145
                                    easing.type: Easing.OutCubic
                                }
                                NumberAnimation {
                                    property: "y"
                                    to: rowAddTransition.ViewTransition.destination.y
                                    duration: root.initialCascade ? 190 : 155
                                    easing.type: Easing.OutCubic
                                }
                            }
                        }
                    }

                    remove: Transition {
                        NumberAnimation {
                            property: "opacity"
                            to: 0.0
                            duration: 115
                            easing.type: Easing.InQuad
                        }
                    }

                    move: Transition {
                        ParallelAnimation {
                            NumberAnimation {
                                properties: "y"
                                duration: 165
                                easing.type: Easing.OutCubic
                            }
                            NumberAnimation {
                                property: "opacity"
                                to: 1.0
                                duration: 120
                                easing.type: Easing.OutCubic
                            }
                        }
                    }

                    displaced: Transition {
                        ParallelAnimation {
                            NumberAnimation {
                                properties: "y"
                                duration: 165
                                easing.type: Easing.OutCubic
                            }
                            NumberAnimation {
                                property: "opacity"
                                to: 1.0
                                duration: 120
                                easing.type: Easing.OutCubic
                            }
                        }
                    }

                    // Smoothly sliding accent highlight pill behind the active result row.
                    Rectangle {
                        id: selectionPill
                        parent: resultsList.contentItem
                        z: -1
                        readonly property bool active:
                            root.highlightedIndex >= 0 && root.highlightedIndex < resultsModel.count
                        opacity: active ? 1.0 : 0.0
                        visible: opacity > 0.005
                        x: 8
                        y: resultsList.originY + Math.max(0, root.highlightedIndex) * root.rowStride
                        width: Math.max(0, resultsList.width - 16)
                        height: root.rowHeight
                        radius: 9
                        antialiasing: true
                        color: Qt.alpha(root.palette.highlight, root.darkMode ? 0.22 : 0.13)
                        border.width: 1
                        border.color: selectionColors.border

                        Behavior on opacity {
                            NumberAnimation {
                                duration: 120
                                easing.type: Easing.OutCubic
                            }
                        }

                        Behavior on y {
                            enabled: root.animateSelectionSlide
                            NumberAnimation {
                                duration: 130
                                easing.type: Easing.OutCubic
                            }
                        }
                    }

                    // Track pointer in scene coordinates so list animation never steals keyboard selection.
                    HoverHandler {
                        parent: resultsList
                        enabled: resultsList.visible && !resultContextMenu.visible
                        property point lastPosition: Qt.point(-1, -1)

                        function updateHighlight() {
                            if (!hovered || !root.openRequested || resultContextMenu.visible)
                                return
                            const position = point.scenePosition
                            if (position.x === lastPosition.x && position.y === lastPosition.y)
                                return
                            lastPosition = position

                            const contentPt = resultsList.contentItem.mapFromItem(null, position)
                            const idx = resultsList.indexAt(contentPt.x, contentPt.y)
                            if (idx >= 0 && idx < resultsModel.count && idx !== root.highlightedIndex) {
                                listScrollAnim.stop()
                                root.animateSelectionSlide = false
                                root.highlightedIndex = idx
                            }
                        }

                        onHoveredChanged: {
                            if (hovered)
                                updateHighlight()
                            else
                                lastPosition = Qt.point(-1, -1)
                        }
                        onPointChanged: updateHighlight()
                    }

                    onContentYChanged: {
                        if (!resultsScrollBar.ready)
                            return
                        const minY = originY - topMargin
                        const maxY = Math.max(minY, originY + contentHeight + bottomMargin - height)
                        if (contentY < minY - 0.5 || contentY > maxY + 0.5)
                            resultsScrollBar.showForScroll()
                    }

                    ScrollBar.vertical: OverlayScrollBar {
                        id: resultsScrollBar
                        onPressedChanged: if (pressed) listScrollAnim.stop()
                        policy: resultsList.contentHeight + resultsList.topMargin + resultsList.bottomMargin > resultsList.height + 0.5
                            ? ScrollBar.AsNeeded
                            : ScrollBar.AlwaysOff
                    }

                    delegate: Item {
                        id: resultRow

                        required property int index
                        required property string key
                        required property string url
                        required property int tabId
                        required property string name
                        required property string baseName
                        required property string visibleExtension
                        required property string relativeDir
                        required property string kind
                        required property bool isOpenTab
                        required property bool isActiveTab
                        required property bool isRecent
                        required property bool inWorkspace
                        required property string baseMatchesJson
                        required property string extMatchesJson
                        required property string dirMatchesJson

                        readonly property bool highlighted: index >= 0 && index === root.highlightedIndex
                        readonly property bool hasSubtitle: relativeDir.length > 0

                        width: resultsList.width
                        height: root.rowHeight
                        Accessible.role: Accessible.ListItem
                        Accessible.name: baseName + visibleExtension
                        Accessible.selected: highlighted
                        Accessible.onPressAction: root.activateIndex(index, "open")

                        Item {
                            anchors.fill: parent
                            anchors.leftMargin: 8
                            anchors.rightMargin: 8

                            RowLayout {
                                anchors.fill: parent
                                anchors.leftMargin: 10
                                anchors.rightMargin: 12
                                spacing: 11

                                // Leading icon chip.
                                Rectangle {
                                    Layout.preferredWidth: 28
                                    Layout.preferredHeight: 28
                                    Layout.alignment: Qt.AlignVCenter
                                    radius: 7
                                    antialiasing: true
                                    color: resultRow.highlighted
                                        ? Qt.alpha(root.palette.highlight, root.darkMode ? 0.28 : 0.16)
                                        : Qt.alpha(root.palette.windowText, root.darkMode ? 0.08 : 0.06)

                                    Behavior on color {
                                        ColorAnimation { duration: 130; easing.type: Easing.OutCubic }
                                    }

                                    ControlsImpl.ColorImage {
                                        anchors.centerIn: parent
                                        width: 15
                                        height: 15
                                        source: root.iconSourceForKind(resultRow.kind)
                                        sourceSize.width: Math.ceil(width * Math.max(1.0, root.devicePixelRatio))
                                        sourceSize.height: Math.ceil(height * Math.max(1.0, root.devicePixelRatio))
                                        color: resultRow.highlighted
                                            ? (root.darkMode ? Qt.lighter(root.palette.highlight, 1.35) : root.palette.highlight)
                                            : Qt.alpha(root.palette.windowText, 0.72)

                                        Behavior on color {
                                            ColorAnimation { duration: 130; easing.type: Easing.OutCubic }
                                        }
                                    }
                                }

                                // File name + optional relative folder path with fuzzy match highlights.
                                ColumnLayout {
                                    Layout.fillWidth: true
                                    Layout.minimumWidth: 0
                                    Layout.alignment: Qt.AlignVCenter
                                    spacing: 1

                                    Text {
                                        Layout.fillWidth: true
                                        text: root.formatFileTitle(
                                            resultRow.baseName,
                                            resultRow.visibleExtension,
                                            resultRow.baseMatchesJson,
                                            resultRow.extMatchesJson,
                                            resultRow.highlighted
                                        )
                                        textFormat: Text.StyledText
                                        font.pixelSize: 13
                                        font.weight: Font.Normal
                                        color: resultRow.highlighted
                                            ? root.palette.windowText
                                            : Qt.alpha(root.palette.windowText, 0.90)
                                        elide: Text.ElideRight
                                        maximumLineCount: 1
                                    }

                                    Text {
                                        visible: resultRow.hasSubtitle
                                        Layout.fillWidth: true
                                        text: root.formatRelativeDir(
                                            resultRow.relativeDir,
                                            resultRow.dirMatchesJson
                                        )
                                        textFormat: Text.StyledText
                                        font.pixelSize: 11
                                        color: Qt.alpha(root.palette.windowText, resultRow.highlighted ? 0.62 : 0.45)
                                        elide: Text.ElideMiddle
                                        maximumLineCount: 1
                                    }
                                }

                                // Status badge (Active / Open / Recent).
                                Rectangle {
                                    visible: resultRow.isActiveTab || resultRow.isOpenTab || (root.hasQuery && resultRow.isRecent)
                                    Layout.alignment: Qt.AlignVCenter
                                    implicitWidth: badgeText.implicitWidth + 12
                                    implicitHeight: 19
                                    radius: 5
                                    color: resultRow.isActiveTab || resultRow.isOpenTab
                                        ? Qt.alpha(root.palette.highlight, root.darkMode ? 0.22 : 0.13)
                                        : Qt.alpha(root.palette.windowText, root.darkMode ? 0.08 : 0.06)

                                    Text {
                                        id: badgeText
                                        anchors.centerIn: parent
                                        text: resultRow.isActiveTab
                                            ? qsTr("Active")
                                            : (resultRow.isOpenTab ? qsTr("Open") : qsTr("Recent"))
                                        textFormat: Text.PlainText
                                        font.pixelSize: 10
                                        font.weight: Font.Medium
                                        color: resultRow.isActiveTab || resultRow.isOpenTab
                                            ? (root.darkMode ? Qt.lighter(root.palette.highlight, 1.32) : Qt.darker(root.palette.highlight, 1.1))
                                            : Qt.alpha(root.palette.windowText, 0.56)
                                    }
                                }
                            }

                            MouseArea {
                                id: rowMouse
                                anchors.fill: parent
                                acceptedButtons: Qt.LeftButton | Qt.RightButton
                                cursorShape: Qt.PointingHandCursor
                                onPressed: function(mouse) {
                                    if (mouse.button === Qt.RightButton
                                            || (root.isMac && mouse.button === Qt.LeftButton && (mouse.modifiers & Qt.MetaModifier))) {
                                        mouse.accepted = true
                                        root.openContextMenuForIndex(resultRow.index, rowMouse, Qt.point(mouse.x, mouse.y))
                                    }
                                }
                                onClicked: function(mouse) {
                                    if (mouse.button === Qt.RightButton
                                            || (root.isMac && (mouse.modifiers & Qt.MetaModifier)))
                                        return
                                    const mods = mouse.modifiers
                                    if (mods & Qt.ShiftModifier)
                                        root.activateIndex(resultRow.index, "newWindow")
                                    else if (mods & Qt.AltModifier)
                                        root.activateIndex(resultRow.index, "reveal")
                                    else
                                        root.activateIndex(resultRow.index, "open")
                                }
                            }
                        }
                    }
                }

                // =====================================================================
                // GRID VIEW MODE (Large Thumbnail Previews)
                // =====================================================================
                GridView {
                    id: resultsGrid
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.top: sectionHeader.bottom
                    anchors.bottom: footerBar.top
                    anchors.leftMargin: root.gridPadX
                    anchors.rightMargin: root.gridPadX
                    visible: root.hasResults && root.gridMode
                    clip: true
                    topMargin: root.gridPadY
                    bottomMargin: root.gridPadY
                    cellWidth: root.gridCellWidth
                    cellHeight: root.gridCellHeight
                    cacheBuffer: root.gridCellHeight
                    boundsBehavior: Flickable.StopAtBounds
                    keyNavigationEnabled: false
                    model: (root.gridMode && root.visible) ? resultsModel : null

                    SpanInspector { id: gridOverscrollInspector }
                    Component.onCompleted: gridOverscrollInspector.installOverscrollFilter(resultsGrid)
                    onMovementStarted: {
                        gridScrollAnim.stop()
                        if (root.gridMode && root.openRequested)
                            root.schedulePreviewFetch(180)
                    }
                    onMovementEnded: {
                        if (root.gridMode && root.openRequested)
                            root.schedulePreviewFetch(120)
                    }

                    NumberAnimation {
                        id: gridScrollAnim
                        target: resultsGrid
                        property: "contentY"
                        duration: 130
                        easing.type: Easing.OutCubic
                    }

                    add: Transition {
                        id: gridAddTransition
                        SequentialAnimation {
                            PropertyAction { property: "opacity"; value: 0.0 }
                            PropertyAction { property: "scale"; value: 0.94 }
                            PauseAnimation {
                                duration: root.initialCascade
                                    ? Math.min(gridAddTransition.ViewTransition.index, 7) * 18
                                    : 0
                            }
                            ParallelAnimation {
                                NumberAnimation {
                                    property: "opacity"
                                    from: 0.0
                                    to: 1.0
                                    duration: 160
                                    easing.type: Easing.OutCubic
                                }
                                NumberAnimation {
                                    property: "scale"
                                    from: 0.94
                                    to: 1.0
                                    duration: 175
                                    easing.type: Easing.OutCubic
                                }
                            }
                        }
                    }

                    remove: Transition {
                        ParallelAnimation {
                            NumberAnimation {
                                property: "opacity"
                                to: 0.0
                                duration: 115
                                easing.type: Easing.InQuad
                            }
                            NumberAnimation {
                                property: "scale"
                                to: 0.94
                                duration: 115
                                easing.type: Easing.InQuad
                            }
                        }
                    }

                    move: Transition {
                        ParallelAnimation {
                            NumberAnimation {
                                properties: "x,y"
                                duration: 175
                                easing.type: Easing.OutCubic
                            }
                            NumberAnimation {
                                property: "opacity"
                                to: 1.0
                                duration: 120
                                easing.type: Easing.OutCubic
                            }
                            NumberAnimation {
                                property: "scale"
                                to: 1.0
                                duration: 120
                                easing.type: Easing.OutCubic
                            }
                        }
                    }

                    displaced: Transition {
                        ParallelAnimation {
                            NumberAnimation {
                                properties: "x,y"
                                duration: 175
                                easing.type: Easing.OutCubic
                            }
                            NumberAnimation {
                                property: "opacity"
                                to: 1.0
                                duration: 120
                                easing.type: Easing.OutCubic
                            }
                            NumberAnimation {
                                property: "scale"
                                to: 1.0
                                duration: 120
                                easing.type: Easing.OutCubic
                            }
                        }
                    }

                    // Smoothly gliding accent highlight card behind the active grid cell.
                    Rectangle {
                        id: gridSelectionPill
                        parent: resultsGrid.contentItem
                        z: -1
                        readonly property bool active:
                            root.highlightedIndex >= 0 && root.highlightedIndex < resultsModel.count
                        readonly property int col: active ? (root.highlightedIndex % Math.max(1, root.gridColumns)) : 0
                        readonly property int row: active ? Math.floor(root.highlightedIndex / Math.max(1, root.gridColumns)) : 0

                        opacity: active ? 1.0 : 0.0
                        visible: opacity > 0.005
                        x: resultsGrid.originX + col * resultsGrid.cellWidth + 4
                        y: resultsGrid.originY + row * resultsGrid.cellHeight + 4
                        width: Math.max(0, resultsGrid.cellWidth - 8)
                        height: Math.max(0, resultsGrid.cellHeight - 8)
                        radius: 10
                        antialiasing: true
                        color: Qt.alpha(root.palette.highlight, root.darkMode ? 0.22 : 0.13)
                        border.width: 1
                        border.color: selectionColors.border

                        Behavior on opacity {
                            NumberAnimation { duration: 120; easing.type: Easing.OutCubic }
                        }
                        Behavior on x {
                            enabled: root.animateSelectionSlide
                            NumberAnimation { duration: 135; easing.type: Easing.OutCubic }
                        }
                        Behavior on y {
                            enabled: root.animateSelectionSlide
                            NumberAnimation { duration: 135; easing.type: Easing.OutCubic }
                        }
                    }

                    // Pointer-movement-gated hover tracking for grid cells.
                    HoverHandler {
                        parent: resultsGrid
                        enabled: resultsGrid.visible && !resultContextMenu.visible
                        property point lastPosition: Qt.point(-1, -1)

                        function updateHighlight() {
                            if (!hovered || !root.openRequested || resultContextMenu.visible)
                                return
                            const position = point.scenePosition
                            if (position.x === lastPosition.x && position.y === lastPosition.y)
                                return
                            lastPosition = position

                            const contentPt = resultsGrid.contentItem.mapFromItem(null, position)
                            const idx = resultsGrid.indexAt(contentPt.x, contentPt.y)
                            if (idx >= 0 && idx < resultsModel.count && idx !== root.highlightedIndex) {
                                gridScrollAnim.stop()
                                root.animateSelectionSlide = false
                                root.highlightedIndex = idx
                            }
                        }

                        onHoveredChanged: {
                            if (hovered)
                                updateHighlight()
                            else
                                lastPosition = Qt.point(-1, -1)
                        }
                        onPointChanged: updateHighlight()
                    }

                    onContentYChanged: {
                        if (root.gridMode && root.openRequested)
                            root.schedulePreviewFetch(180)
                        if (!gridScrollBar.ready)
                            return
                        const minY = originY - topMargin
                        const maxY = Math.max(minY, originY + contentHeight + bottomMargin - height)
                        if (contentY < minY - 0.5 || contentY > maxY + 0.5)
                            gridScrollBar.showForScroll()
                    }

                    ScrollBar.vertical: OverlayScrollBar {
                        id: gridScrollBar
                        onPressedChanged: if (pressed) gridScrollAnim.stop()
                        policy: resultsGrid.contentHeight + resultsGrid.topMargin + resultsGrid.bottomMargin > resultsGrid.height + 0.5
                            ? ScrollBar.AsNeeded
                            : ScrollBar.AlwaysOff
                    }

                    delegate: Item {
                        id: gridCell

                        required property int index
                        required property string key
                        required property string url
                        required property int tabId
                        required property string name
                        required property string baseName
                        required property string visibleExtension
                        required property string relativeDir
                        required property string kind
                        required property bool isOpenTab
                        required property bool isActiveTab
                        required property bool isRecent
                        required property bool inWorkspace
                        required property string baseMatchesJson
                        required property string extMatchesJson
                        required property string dirMatchesJson

                        readonly property bool highlighted: index >= 0 && index === root.highlightedIndex
                        readonly property bool isSnapshotKind: kind === "markdown" || kind === "canvas"
                        readonly property bool isMediaKind: kind === "image" || kind === "video"
                        property var snapshot: null
                        property var mediaThumb: null
                        property int mediaThumbRevision: 0
                        readonly property bool hasSnapshotImage:
                            !!(snapshot && snapshot.status === "ready" && snapshot.url && snapshot.url.length > 0)
                        readonly property bool hasMediaImage:
                            !!(mediaThumb && mediaThumb.status === "ready" && mediaThumb.cacheKey && mediaThumb.cacheKey.length > 0)
                        readonly property bool hasPreviewImage: hasSnapshotImage || hasMediaImage

                        function syncPreviewFromCache() {
                            if (!root.gridMode || !root.openRequested || !url) {
                                snapshot = null
                                mediaThumb = null
                                return
                            }
                            if (isSnapshotKind) {
                                mediaThumb = null
                                const cached = root.cachedSnapshotFor(url)
                                snapshot = cached
                                if (!cached)
                                    root.schedulePreviewFetch(180)
                            } else if (isMediaKind) {
                                snapshot = null
                                const cached = root.cachedMediaThumbnailFor(url)
                                mediaThumb = cached
                                if (cached && cached.status === "ready")
                                    mediaThumbRevision += 1
                                else
                                    root.schedulePreviewFetch(180)
                            } else {
                                snapshot = null
                                mediaThumb = null
                            }
                        }

                        Component.onCompleted: syncPreviewFromCache()
                        onUrlChanged: syncPreviewFromCache()
                        onKindChanged: syncPreviewFromCache()

                        Connections {
                            target: root
                            enabled: gridCell.isSnapshotKind
                            function onCellSnapshotUpdated(fileUrl, snap) {
                                if (fileUrl === gridCell.url)
                                    gridCell.snapshot = snap
                            }
                        }

                        Connections {
                            target: root
                            enabled: gridCell.isMediaKind
                            function onCellMediaUpdated(fileUrl, thumb) {
                                if (fileUrl === gridCell.url) {
                                    gridCell.mediaThumb = thumb
                                    gridCell.mediaThumbRevision += 1
                                }
                            }
                        }

                        width: resultsGrid.cellWidth
                        height: resultsGrid.cellHeight
                        Accessible.role: Accessible.ListItem
                        Accessible.name: baseName + visibleExtension
                        Accessible.selected: highlighted
                        Accessible.onPressAction: root.activateIndex(index, "open")

                        Item {
                            anchors.fill: parent
                            anchors.margins: 4

                            ColumnLayout {
                                anchors.fill: parent
                                anchors.margins: 6
                                spacing: 6

                                // Large thumbnail preview surface.
                                Rectangle {
                                    id: thumbSurface
                                    Layout.fillWidth: true
                                    Layout.fillHeight: true
                                    radius: 8
                                    clip: true
                                    antialiasing: true
                                    color: root.darkMode
                                        ? Qt.alpha(root.palette.window, 0.55)
                                        : Qt.alpha(root.palette.window, 0.72)
                                    border.width: 1
                                    border.color: gridCell.highlighted
                                        ? Qt.alpha(root.palette.highlight, root.darkMode ? 0.42 : 0.32)
                                        : Qt.alpha(root.palette.windowText, root.darkMode ? 0.11 : 0.09)

                                    // Markdown / Canvas rendered snapshot preview.
                                    Image {
                                        id: snapshotImage
                                        anchors.fill: parent
                                        anchors.margins: gridCell.kind === "canvas" ? 6 : 4
                                        visible: gridCell.hasSnapshotImage
                                        source: gridCell.hasSnapshotImage ? gridCell.snapshot.url : ""
                                        fillMode: Image.PreserveAspectFit
                                        asynchronous: true
                                        cache: true
                                        smooth: true
                                        opacity: status === Image.Ready ? 1.0 : 0.0

                                        Behavior on opacity {
                                            NumberAnimation { duration: 150; easing.type: Easing.OutCubic }
                                        }
                                    }

                                    // Image / Video decoded thumbnail preview.
                                    RoundedMediaImage {
                                        anchors.fill: parent
                                        anchors.margins: 4
                                        visible: gridCell.hasMediaImage
                                        store: root.thumbnailStore
                                        cacheKey: gridCell.hasMediaImage ? gridCell.mediaThumb.cacheKey : ""
                                        cornerRadius: 6
                                        revision: gridCell.mediaThumbRevision
                                        preserveAspectFit: true
                                    }

                                    // Video play badge over video thumbnails.
                                    VideoPlayGlyph {
                                        anchors.centerIn: parent
                                        width: 28
                                        height: 28
                                        visible: gridCell.kind === "video" && gridCell.hasMediaImage
                                    }

                                    // Clean icon fallback while loading, empty, or for non-previewable files.
                                    ColumnLayout {
                                        anchors.centerIn: parent
                                        spacing: 5
                                        visible: !gridCell.hasPreviewImage
                                            || (gridCell.hasSnapshotImage && snapshotImage.status !== Image.Ready)

                                        ControlsImpl.ColorImage {
                                            Layout.alignment: Qt.AlignHCenter
                                            Layout.preferredWidth: 26
                                            Layout.preferredHeight: 26
                                            source: root.iconSourceForKind(gridCell.kind)
                                            sourceSize.width: Math.ceil(width * Math.max(1.0, root.devicePixelRatio))
                                            sourceSize.height: Math.ceil(height * Math.max(1.0, root.devicePixelRatio))
                                            color: gridCell.highlighted
                                                ? (root.darkMode ? Qt.lighter(root.palette.highlight, 1.32) : root.palette.highlight)
                                                : Qt.alpha(root.palette.windowText, 0.44)
                                        }

                                        Text {
                                            visible: !!(gridCell.snapshot && gridCell.snapshot.status === "empty")
                                            Layout.alignment: Qt.AlignHCenter
                                            text: gridCell.kind === "canvas" ? qsTr("Empty canvas") : qsTr("Empty note")
                                            textFormat: Text.PlainText
                                            font.pixelSize: 10
                                            color: Qt.alpha(root.palette.windowText, 0.42)
                                        }
                                    }

                                    // Subtle status badge in top-right corner of the thumbnail.
                                    Rectangle {
                                        visible: gridCell.isActiveTab || gridCell.isOpenTab
                                        anchors.top: parent.top
                                        anchors.right: parent.right
                                        anchors.margins: 5
                                        implicitWidth: gridBadgeText.implicitWidth + 10
                                        implicitHeight: 17
                                        radius: 4.5
                                        color: root.darkMode
                                            ? Qt.alpha("#141418", 0.78)
                                            : Qt.alpha("#ffffff", 0.86)
                                        border.width: 1
                                        border.color: Qt.alpha(root.palette.highlight, root.darkMode ? 0.45 : 0.35)

                                        Text {
                                            id: gridBadgeText
                                            anchors.centerIn: parent
                                            text: gridCell.isActiveTab ? qsTr("Active") : qsTr("Open")
                                            textFormat: Text.PlainText
                                            font.pixelSize: 9
                                            font.weight: Font.Medium
                                            color: root.darkMode
                                                ? Qt.lighter(root.palette.highlight, 1.32)
                                                : Qt.darker(root.palette.highlight, 1.1)
                                        }
                                    }
                                }

                                // File name + optional relative folder below thumbnail.
                                ColumnLayout {
                                    Layout.fillWidth: true
                                    spacing: 1

                                    Text {
                                        Layout.fillWidth: true
                                        text: root.formatFileTitle(
                                            gridCell.baseName,
                                            gridCell.visibleExtension,
                                            gridCell.baseMatchesJson,
                                            gridCell.extMatchesJson,
                                            gridCell.highlighted
                                        )
                                        textFormat: Text.StyledText
                                        font.pixelSize: 12
                                        font.weight: Font.Normal
                                        color: gridCell.highlighted
                                            ? root.palette.windowText
                                            : Qt.alpha(root.palette.windowText, 0.90)
                                        elide: Text.ElideMiddle
                                        maximumLineCount: 1
                                    }

                                    Text {
                                        visible: gridCell.relativeDir.length > 0
                                        Layout.fillWidth: true
                                        text: root.formatRelativeDir(
                                            gridCell.relativeDir,
                                            gridCell.dirMatchesJson
                                        )
                                        textFormat: Text.StyledText
                                        font.pixelSize: 10
                                        color: Qt.alpha(root.palette.windowText, gridCell.highlighted ? 0.60 : 0.44)
                                        elide: Text.ElideMiddle
                                        maximumLineCount: 1
                                    }
                                }
                            }

                            MouseArea {
                                id: gridCellMouse
                                anchors.fill: parent
                                acceptedButtons: Qt.LeftButton | Qt.RightButton
                                cursorShape: Qt.PointingHandCursor
                                onPressed: function(mouse) {
                                    if (mouse.button === Qt.RightButton
                                            || (root.isMac && mouse.button === Qt.LeftButton && (mouse.modifiers & Qt.MetaModifier))) {
                                        mouse.accepted = true
                                        root.openContextMenuForIndex(gridCell.index, gridCellMouse, Qt.point(mouse.x, mouse.y))
                                    }
                                }
                                onClicked: function(mouse) {
                                    if (mouse.button === Qt.RightButton
                                            || (root.isMac && (mouse.modifiers & Qt.MetaModifier)))
                                        return
                                    const mods = mouse.modifiers
                                    if (mods & Qt.ShiftModifier)
                                        root.activateIndex(gridCell.index, "newWindow")
                                    else if (mods & Qt.AltModifier)
                                        root.activateIndex(gridCell.index, "reveal")
                                    else
                                        root.activateIndex(gridCell.index, "open")
                                }
                            }
                        }
                    }
                }

                // Animated empty state when no results match or no files exist yet.
                Item {
                    id: emptyState
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.top: parent.top
                    anchors.bottom: footerBar.top
                    opacity: root.showEmptyState ? 1.0 : 0.0
                    visible: opacity > 0.01

                    Behavior on opacity {
                        NumberAnimation { duration: 150; easing.type: Easing.OutCubic }
                    }

                    ColumnLayout {
                        anchors.centerIn: parent
                        width: Math.max(120, parent.width - 48)
                        spacing: 5

                        Text {
                            Layout.fillWidth: true
                            horizontalAlignment: Text.AlignHCenter
                            text: root.hasQuery
                                ? qsTr("No files matching “%1”").arg(root.activeQuery.trim())
                                : qsTr("No files to search yet")
                            textFormat: Text.PlainText
                            font.pixelSize: 13
                            font.weight: Font.Medium
                            color: Qt.alpha(root.palette.windowText, 0.68)
                            elide: Text.ElideMiddle
                        }

                        Text {
                            Layout.fillWidth: true
                            horizontalAlignment: Text.AlignHCenter
                            text: root.hasQuery
                                ? qsTr("Try a different file name or folder path")
                                : qsTr("Open a folder or file to jump to it quickly")
                            textFormat: Text.PlainText
                            font.pixelSize: 12
                            color: Qt.alpha(root.palette.windowText, 0.44)
                            elide: Text.ElideRight
                        }
                    }
                }

                // Subtle Raycast-inspired keyboard hint footer.
                Item {
                    id: footerBar
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.bottom: parent.bottom
                    height: root.footerHeight
                    visible: root.footerHeight > 0

                    Rectangle {
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.top: parent.top
                        height: 1
                        color: Qt.alpha(root.palette.windowText, root.darkMode ? 0.09 : 0.08)
                    }

                    RowLayout {
                        anchors.fill: parent
                        anchors.leftMargin: 14
                        anchors.rightMargin: 14
                        spacing: 12

                        Row {
                            spacing: 5
                            Layout.alignment: Qt.AlignVCenter
                            visible: root.hasResults

                            KeycapPill {
                                text: root.gridMode ? "↑↓←→" : "↑↓"
                                darkMode: root.darkMode
                                inkColor: root.palette.windowText
                                compact: true
                            }
                            Text {
                                anchors.verticalCenter: parent.verticalCenter
                                text: qsTr("Navigate")
                                textFormat: Text.PlainText
                                font.pixelSize: 11
                                color: Qt.alpha(root.palette.windowText, 0.48)
                            }
                        }

                        Item { Layout.fillWidth: true }

                        Row {
                            spacing: 10
                            Layout.alignment: Qt.AlignVCenter
                            visible: root.hasResults

                            Row {
                                spacing: 5
                                visible: root.highlightedHasFileUrl

                                KeycapPill {
                                    text: root.isMac ? "⌥↵" : "Alt+↵"
                                    darkMode: root.darkMode
                                    inkColor: root.palette.windowText
                                    compact: true
                                }
                                Text {
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: qsTr("Reveal")
                                    textFormat: Text.PlainText
                                    font.pixelSize: 11
                                    color: Qt.alpha(root.palette.windowText, 0.48)
                                }
                            }

                            Row {
                                spacing: 5
                                visible: root.highlightedHasFileUrl

                                KeycapPill {
                                    text: root.isMac ? "⇧↵" : "Shift+↵"
                                    darkMode: root.darkMode
                                    inkColor: root.palette.windowText
                                    compact: true
                                }
                                Text {
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: qsTr("New Window")
                                    textFormat: Text.PlainText
                                    font.pixelSize: 11
                                    color: Qt.alpha(root.palette.windowText, 0.48)
                                }
                            }

                            Row {
                                spacing: 5

                                KeycapPill {
                                    text: "↵"
                                    darkMode: root.darkMode
                                    inkColor: root.palette.windowText
                                    compact: true
                                }
                                Text {
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: qsTr("Open")
                                    textFormat: Text.PlainText
                                    font.pixelSize: 11
                                    font.weight: Font.Medium
                                    color: Qt.alpha(root.palette.windowText, 0.66)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    component ViewModeIconButton: T.ToolButton {
        id: modeBtn
        required property bool active
        required property bool darkMode
        required property color inkColor
        required property color accentColor
        required property var hoverHost
        required property string hoverKey
        required property string tooltipText
        property string tooltipShortcut: ""

        readonly property color glyphColor: active
            ? (darkMode ? Qt.lighter(accentColor, 1.32) : accentColor)
            : Qt.alpha(inkColor, hovered ? 0.85 : 0.50)

        padding: 0
        hoverEnabled: true
        focusPolicy: Qt.NoFocus

        HoverHandler {
            cursorShape: Qt.PointingHandCursor
        }

        ButtonTooltip {
            anchorItem: modeBtn
            hoverHost: modeBtn.hoverHost
            hoverSource: "tab"
            hoverKey: modeBtn.hoverKey
            hovered: modeBtn.visible && modeBtn.hovered && !modeBtn.down
            text: modeBtn.tooltipText
            shortcut: modeBtn.tooltipShortcut
        }

        background: Rectangle {
            radius: 4.5
            color: !modeBtn.active && modeBtn.hovered
                ? Qt.alpha(modeBtn.inkColor, modeBtn.down ? 0.14 : 0.08)
                : "transparent"

            Behavior on color {
                ColorAnimation { duration: 120; easing.type: Easing.OutCubic }
            }
        }
    }

    component KeycapPill: Item {
        id: keycap
        required property string text
        required property bool darkMode
        required property color inkColor
        property bool compact: false
        property bool clickable: false

        signal clicked()

        implicitWidth: label.implicitWidth + (compact ? 10 : 12)
        implicitHeight: compact ? 18 : 22

        Rectangle {
            anchors.fill: parent
            radius: keycap.compact ? 4 : 5
            antialiasing: true
            color: Qt.alpha(
                keycap.inkColor,
                keycap.clickable && keycapMouse.containsPress
                    ? (keycap.darkMode ? 0.18 : 0.14)
                    : (keycap.clickable && keycapMouse.containsMouse
                        ? (keycap.darkMode ? 0.13 : 0.10)
                        : (keycap.darkMode ? 0.08 : 0.06))
            )
            border.width: 1
            border.color: Qt.alpha(keycap.inkColor, keycap.darkMode ? 0.12 : 0.10)

            Behavior on color {
                ColorAnimation { duration: 120; easing.type: Easing.OutCubic }
            }
        }

        Text {
            id: label
            anchors.centerIn: parent
            text: keycap.text
            textFormat: Text.PlainText
            font.pixelSize: keycap.compact ? 10 : 11
            font.weight: Font.Medium
            color: Qt.alpha(keycap.inkColor, keycap.clickable && keycapMouse.containsMouse ? 0.78 : 0.52)
        }

        MouseArea {
            id: keycapMouse
            anchors.fill: parent
            enabled: keycap.clickable
            hoverEnabled: keycap.clickable
            cursorShape: keycap.clickable ? Qt.PointingHandCursor : Qt.ArrowCursor
            onClicked: keycap.clicked()
        }
    }

    component BasicClearButton: T.ToolButton {
        id: clearBtn
        required property bool darkMode
        required property color inkColor
        required property color accentColor

        hoverEnabled: true
        focusPolicy: Qt.NoFocus
        Accessible.name: qsTr("Clear search")

        background: Rectangle {
            radius: width / 2
            color: Qt.alpha(
                clearBtn.inkColor,
                clearBtn.down ? 0.24 : (clearBtn.hovered ? 0.16 : 0.10)
            )
            border.width: clearBtn.visualFocus ? 1 : 0
            border.color: clearBtn.accentColor

            Behavior on color {
                ColorAnimation { duration: 130; easing.type: Easing.OutCubic }
            }
        }

        Shape {
            anchors.centerIn: parent
            width: 8
            height: 8

            ShapePath {
                fillColor: "transparent"
                strokeColor: Qt.alpha(clearBtn.inkColor, clearBtn.hovered ? 0.88 : 0.66)
                strokeWidth: 1.4
                capStyle: ShapePath.RoundCap
                PathSvg { path: "M 1.5 1.5 L 6.5 6.5 M 6.5 1.5 L 1.5 6.5" }
            }
        }
    }
}
