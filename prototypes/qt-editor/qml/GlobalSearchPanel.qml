pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Controls.impl as ControlsImpl
import QtQuick.Effects
import QtQuick.Layouts
import QtQuick.Shapes
import QtQuick.Templates as T
import Notes.Editor

Pane {
    id: panel

    property var editorHost: null
    property Item dragCoordinateSpace: null
    property string dockSide: "none" // "none" | "left" | "right"
    readonly property bool docked: dockSide !== "none"
    // Room the docked titlebar leaves for the host sidebar's toggle button.
    property real titleBarLeadingInset: 0
    property real titleBarTrailingInset: 0
    property bool showHeader: true
    property real contentOpacity: 1
    property real preferredFloatingWidth: 340
    property url workspaceFolder
    property string workspaceName: ""
    property bool hasWorkspace: false
    property string activeFileUrl: ""
    property bool tooltipsEnabled: true

    property string searchQuery: ""
    property bool caseSensitive: false
    property bool wholeWord: false
    property bool useRegex: false

    property string regexError: ""
    property int totalMatches: 0
    property int totalFiles: 0
    property int scannedFiles: 0
    property bool truncated: false
    property var groups: []
    property var flatRows: []
    property var collapsedFiles: ({})
    property int keyboardIndex: -1
    property string activeMatchKey: ""
    property var contextMenuRow: null

    readonly property bool darkMode: AppearanceSettings.darkTheme
    readonly property bool contextMenuOpen: itemContextMenu.visible || headerContextMenu.visible
    readonly property bool hasQuery: searchQuery.length > 0
    readonly property bool hasRegexError: regexError.length > 0
    readonly property bool hasResults: groups.length > 0 && !hasRegexError
    readonly property bool searchFieldFocused: searchInput.activeFocus

    readonly property bool allGroupsCollapsed: {
        const list = groups || []
        if (list.length === 0)
            return false
        for (let i = 0; i < list.length; ++i) {
            if (list[i] && !collapsedFiles[list[i].key])
                return false
        }
        return true
    }

    signal matchActivated(var entry)
    signal fileOpenRequested(var entry)
    signal openInNewWindowRequested(var entry)
    signal revealInFileManagerRequested(string url)
    signal copyTextRequested(string text)
    signal copyPathRequested(string url)
    signal closeRequested()
    signal raised()
    signal dragStarted(string fromDockSide, real targetX, real targetY)
    signal dragMoved(real targetX, real targetY, real sceneX, real sceneY)
    signal dragFinished(bool canceled)
    signal dockLeftRequested()
    signal dockRightRequested()
    signal undockRequested()
    signal floatingResized(real nextWidth, real nextHeight)

    padding: 0
    Keys.onEscapePressed: function(event) {
        event.accepted = true
        if (panel.searchQuery.length > 0) {
            panel.clearSearch()
        } else if (!panel.docked) {
            panel.closeRequested()
        }
    }

    SelectionColors {
        id: selectionColors
        accent: panel.palette.highlight
    }

    GlobalSearchController {
        id: controller
    }

    Timer {
        id: searchDebounceTimer
        interval: 55
        repeat: false
        onTriggered: panel.runSearchNow()
    }

    onWorkspaceFolderChanged: {
        controller.clearCache()
        collapsedFiles = ({})
        activeMatchKey = ""
        if (visible && searchQuery.length > 0)
            runSearchNow()
        else if (searchQuery.length === 0)
            clearResultsOnly()
    }

    onVisibleChanged: {
        if (visible && searchQuery.length > 0)
            scheduleSearch(false)
    }

    function clearResultsOnly() {
        regexError = ""
        totalMatches = 0
        totalFiles = 0
        scannedFiles = 0
        truncated = false
        groups = []
        flatRows = []
        keyboardIndex = -1
    }

    function clearSearch() {
        searchDebounceTimer.stop()
        searchQuery = ""
        if (searchInput.text !== "")
            searchInput.text = ""
        activeMatchKey = ""
        collapsedFiles = ({})
        clearResultsOnly()
    }

    function focusSearchInput() {
        Qt.callLater(function() {
            if (!panel.visible)
                return
            searchInput.forceActiveFocus()
            searchInput.selectAll()
        })
    }

    function openWithPrefill(prefillText) {
        if (prefillText && prefillText.length > 0 && prefillText !== searchQuery) {
            searchQuery = prefillText
            if (searchInput.text !== prefillText)
                searchInput.text = prefillText
            runSearchNow()
        } else if (searchQuery.length > 0) {
            runSearchNow()
        }
        focusSearchInput()
    }

    function scheduleSearch(debounced) {
        searchDebounceTimer.stop()
        if (searchQuery.length === 0) {
            clearResultsOnly()
            return
        }
        if (debounced)
            searchDebounceTimer.restart()
        else
            runSearchNow()
    }

    function refreshResults() {
        if (!visible || searchQuery.length === 0)
            return
        scheduleSearch(true)
    }

    function runSearchNow() {
        searchDebounceTimer.stop()
        if (searchQuery.length === 0) {
            clearResultsOnly()
            return
        }
        const openTabsJson = (editorHost && typeof editorHost.globalSearchOpenTabsJson === "function")
            ? editorHost.globalSearchOpenTabsJson()
            : "[]"
        const res = controller.search(
            workspaceFolder,
            openTabsJson,
            activeFileUrl || "",
            searchQuery,
            caseSensitive,
            wholeWord,
            useRegex
        )
        if (!res) {
            clearResultsOnly()
            return
        }

        regexError = res.error || ""
        totalMatches = res.totalMatches || 0
        totalFiles = res.totalFiles || 0
        scannedFiles = res.scannedFiles || 0
        truncated = !!res.truncated

        const nextGroups = res.groups || []
        groups = nextGroups

        // Prune stale collapsed keys that are no longer in the result set.
        const prevCollapsed = collapsedFiles || ({})
        const validCollapsed = ({})
        let collapsedChanged = false
        const prevKeys = Object.keys(prevCollapsed)
        if (prevKeys.length > 0) {
            for (let i = 0; i < nextGroups.length; ++i) {
                const gk = nextGroups[i].key
                if (prevCollapsed[gk])
                    validCollapsed[gk] = true
            }
            if (Object.keys(validCollapsed).length !== prevKeys.length) {
                collapsedFiles = validCollapsed
                collapsedChanged = true
            }
        }
        const activeCollapsed = collapsedChanged ? validCollapsed : prevCollapsed

        const rows = []
        let firstVisibleMatch = -1
        for (let g = 0; g < nextGroups.length; ++g) {
            const grp = nextGroups[g]
            rows.push({
                rowType: "file",
                rowKey: "file:" + grp.key,
                fileKey: grp.key,
                url: grp.url || "",
                tabId: grp.tabId || 0,
                name: grp.name || "",
                baseName: grp.baseName || "",
                visibleExtension: grp.visibleExtension || "",
                relativeDir: grp.relativeDir || "",
                kind: grp.kind || "file",
                isOpenTab: !!grp.isOpenTab,
                isActiveTab: !!grp.isActiveTab,
                matchCount: grp.matchCount || 0,
                truncated: !!grp.truncated
            })
            const matches = grp.matches || []
            for (let m = 0; m < matches.length; ++m) {
                const hit = matches[m]
                const matchKey = grp.key + ":" + hit.cardId + ":" + hit.utf16Start + ":" + hit.utf16End + ":" + m
                const rowIdx = rows.length
                if (firstVisibleMatch < 0 && !activeCollapsed[grp.key])
                    firstVisibleMatch = rowIdx
                rows.push({
                    rowType: "match",
                    rowKey: matchKey,
                    fileKey: grp.key,
                    url: grp.url || "",
                    tabId: grp.tabId || 0,
                    name: grp.name || "",
                    baseName: grp.baseName || "",
                    visibleExtension: grp.visibleExtension || "",
                    relativeDir: grp.relativeDir || "",
                    kind: grp.kind || "file",
                    lineNumber: hit.lineNumber || 1,
                    utf16Start: hit.utf16Start || 0,
                    utf16End: hit.utf16End || 0,
                    snippet: hit.snippet || "",
                    highlightStart: hit.highlightStart || 0,
                    highlightEnd: hit.highlightEnd || 0,
                    cardId: hit.cardId || ""
                })
            }
        }
        flatRows = rows
        if (keyboardIndex >= rows.length || (keyboardIndex >= 0 && rows[keyboardIndex].rowType !== "match"))
            keyboardIndex = -1
    }

    function isRowHiddenByCollapse(row) {
        if (!row || row.rowType !== "match")
            return false
        return !!collapsedFiles[row.fileKey]
    }

    function toggleFileCollapse(fileKey) {
        if (!fileKey)
            return
        const next = Object.assign({}, collapsedFiles)
        if (next[fileKey])
            delete next[fileKey]
        else
            next[fileKey] = true
        collapsedFiles = next
    }

    function toggleAllGroups() {
        if (allGroupsCollapsed) {
            collapsedFiles = ({})
            return
        }
        const next = ({})
        const list = groups || []
        for (let i = 0; i < list.length; ++i) {
            if (list[i] && list[i].key)
                next[list[i].key] = true
        }
        collapsedFiles = next
    }

    function moveKeyboardSelection(delta) {
        const rows = flatRows || []
        const count = rows.length
        if (count === 0) {
            keyboardIndex = -1
            return
        }
        const step = delta >= 0 ? 1 : -1
        let idx = keyboardIndex < 0 ? (step > 0 ? -1 : count) : keyboardIndex
        for (let tries = 0; tries < count; ++tries) {
            idx += step
            if (idx < 0 || idx >= count)
                break
            const row = rows[idx]
            if (row && row.rowType === "match" && !isRowHiddenByCollapse(row)) {
                keyboardIndex = idx
                resultsList.positionViewAtIndex(idx, ListView.Contain)
                return
            }
        }
    }

    function activateKeyboardSelection() {
        const rows = flatRows || []
        if (rows.length === 0)
            return
        let target = null
        if (keyboardIndex >= 0 && keyboardIndex < rows.length && rows[keyboardIndex].rowType === "match"
                && !isRowHiddenByCollapse(rows[keyboardIndex])) {
            target = rows[keyboardIndex]
        } else {
            for (let i = 0; i < rows.length; ++i) {
                if (rows[i].rowType === "match" && !isRowHiddenByCollapse(rows[i])) {
                    keyboardIndex = i
                    target = rows[i]
                    break
                }
            }
        }
        if (target) {
            activeMatchKey = target.rowKey
            matchActivated(target)
        }
    }

    function escapeHtml(text) {
        return text
            .replace(/&/g, "&amp;")
            .replace(/</g, "&lt;")
            .replace(/>/g, "&gt;")
    }

    function formatMatchSnippet(snippet, hStart, hEnd, active) {
        if (!snippet || snippet.length === 0)
            return ""
        const start = Math.max(0, Math.min(snippet.length, hStart || 0))
        const end = Math.max(start, Math.min(snippet.length, hEnd || 0))
        if (end <= start)
            return escapeHtml(snippet)
        const matchColor = panel.darkMode
            ? Qt.lighter(panel.palette.highlight, active ? 1.42 : 1.32).toString()
            : Qt.darker(panel.palette.highlight, active ? 1.24 : 1.15).toString()
        let out = ""
        if (start > 0)
            out += escapeHtml(snippet.slice(0, start))
        out += "<b><font color=\"" + matchColor + "\">"
            + escapeHtml(snippet.slice(start, end))
            + "</font></b>"
        if (end < snippet.length)
            out += escapeHtml(snippet.slice(end))
        return out
    }

    function formatFileLabel(baseName, visibleExt) {
        const extColor = Qt.alpha(panel.palette.windowText, 0.44).toString()
        let html = escapeHtml(baseName || "")
        if (visibleExt && visibleExt.length > 0)
            html += "<font color=\"" + extColor + "\">" + escapeHtml(visibleExt) + "</font>"
        return html
    }

    function iconSourceForKind(kind) {
        const base = "qrc:/qt/qml/Notes/Editor/assets/lucide/"
        switch (kind) {
        case "markdown":
            return base + "file-text.svg"
        case "canvas":
            return base + "layout-dashboard.svg"
        default:
            return base + "file.svg"
        }
    }

    function statusSummaryText() {
        if (!hasQuery)
            return ""
        if (hasRegexError)
            return regexError
        if (totalMatches === 0)
            return qsTr("No results")
        const matchWord = totalMatches === 1 ? qsTr("match") : qsTr("matches")
        const fileWord = totalFiles === 1 ? qsTr("file") : qsTr("files")
        const countLabel = truncated ? (totalMatches + "+") : String(totalMatches)
        return qsTr("%1 %2 in %3 %4").arg(countLabel).arg(matchWord).arg(totalFiles).arg(fileWord)
    }

    function openRowContextMenu(anchorItem, row, position) {
        if (!row)
            return
        contextMenuRow = row
        if (position)
            itemContextMenu.popup(anchorItem, position.x, position.y)
        else
            itemContextMenu.popup(anchorItem, 0, anchorItem.height)
    }

    component SearchOptionPill: T.AbstractButton {
        id: optBtn
        property string label: ""
        property bool mono: false
        property bool active: false
        property string tooltipId: ""

        implicitWidth: 22
        implicitHeight: 20
        hoverEnabled: true
        focusPolicy: Qt.TabFocus

        HoverHandler {
            cursorShape: Qt.PointingHandCursor
        }

        background: Rectangle {
            radius: 5
            antialiasing: true
            color: {
                if (optBtn.active) {
                    return Qt.alpha(selectionColors.accent,
                        optBtn.down ? 0.34 : (optBtn.hovered ? 0.28 : AppearanceSettings.selectedBackgroundOpacity))
                }
                if (optBtn.down)
                    return Qt.alpha(panel.palette.windowText, AppearanceSettings.pressedBackgroundOpacity)
                if (optBtn.hovered)
                    return Qt.alpha(panel.palette.windowText, AppearanceSettings.hoverBackgroundOpacity)
                return "transparent"
            }
            border.width: optBtn.active ? 1 : 0
            border.color: selectionColors.border

            Behavior on color {
                ColorAnimation { duration: 120; easing.type: Easing.OutCubic }
            }
        }

        contentItem: Text {
            text: optBtn.label
            textFormat: Text.PlainText
            horizontalAlignment: Text.AlignHCenter
            verticalAlignment: Text.AlignVCenter
            font.pixelSize: optBtn.mono ? 10 : 11
            font.family: optBtn.mono ? (Qt.platform.os === "osx" ? "SF Mono" : "monospace") : panel.font.family
            font.weight: optBtn.active ? Font.DemiBold : Font.Medium
            color: optBtn.active
                ? panel.palette.windowText
                : Qt.alpha(panel.palette.windowText, optBtn.hovered ? 0.88 : 0.56)
        }

        ButtonTooltip {
            anchorItem: optBtn
            hoverHost: panel.editorHost
            hoverSource: "tab"
            hoverKey: "button:global-search-" + optBtn.tooltipId
            hovered: panel.tooltipsEnabled && optBtn.visible && optBtn.hovered && !optBtn.down
            text: optBtn.Accessible.name
        }
    }

    Menu {
        id: itemContextMenu
        popupType: Popup.Native

        readonly property var targetRow: panel.contextMenuRow
        readonly property bool isFileRow: targetRow !== null && targetRow.rowType === "file"
        readonly property bool isMatchRow: targetRow !== null && targetRow.rowType === "match"
        readonly property bool hasUrl: !!(targetRow && targetRow.url && targetRow.url.length > 0)

        MenuItem {
            text: itemContextMenu.isMatchRow ? qsTr("Jump to Match") : qsTr("Open File")
            enabled: itemContextMenu.targetRow !== null
            onTriggered: {
                if (!itemContextMenu.targetRow)
                    return
                if (itemContextMenu.isMatchRow) {
                    panel.activeMatchKey = itemContextMenu.targetRow.rowKey
                    panel.matchActivated(itemContextMenu.targetRow)
                } else {
                    panel.fileOpenRequested(itemContextMenu.targetRow)
                }
            }
        }

        MenuItem {
            text: (itemContextMenu.targetRow && !!panel.collapsedFiles[itemContextMenu.targetRow.fileKey])
                ? qsTr("Expand Matches")
                : qsTr("Collapse Matches")
            visible: itemContextMenu.isFileRow
            height: visible ? implicitHeight : 0
            onTriggered: {
                if (itemContextMenu.targetRow)
                    panel.toggleFileCollapse(itemContextMenu.targetRow.fileKey)
            }
        }

        MenuItem {
            text: qsTr("Open in New Window")
            visible: itemContextMenu.hasUrl
            height: visible ? implicitHeight : 0
            onTriggered: {
                if (itemContextMenu.targetRow)
                    panel.openInNewWindowRequested(itemContextMenu.targetRow)
            }
        }

        MenuSeparator {}

        MenuItem {
            text: qsTr("Copy Snippet")
            visible: itemContextMenu.isMatchRow
            height: visible ? implicitHeight : 0
            onTriggered: {
                if (itemContextMenu.targetRow && itemContextMenu.targetRow.snippet)
                    panel.copyTextRequested(itemContextMenu.targetRow.snippet)
            }
        }

        MenuItem {
            text: qsTr("Copy File Path")
            visible: itemContextMenu.hasUrl
            height: visible ? implicitHeight : 0
            onTriggered: {
                if (itemContextMenu.targetRow && itemContextMenu.targetRow.url)
                    panel.copyPathRequested(itemContextMenu.targetRow.url)
            }
        }

        MenuItem {
            text: Qt.platform.os === "osx" ? qsTr("Reveal in Finder") : qsTr("Show in File Manager")
            visible: itemContextMenu.hasUrl
            height: visible ? implicitHeight : 0
            onTriggered: {
                if (itemContextMenu.targetRow && itemContextMenu.targetRow.url)
                    panel.revealInFileManagerRequested(itemContextMenu.targetRow.url)
            }
        }
    }

    Menu {
        id: headerContextMenu
        popupType: Popup.Native

        MenuItem {
            text: qsTr("Float Panel")
            visible: panel.docked
            height: visible ? implicitHeight : 0
            onTriggered: panel.undockRequested()
        }
        MenuItem {
            text: qsTr("Dock to Left Sidebar")
            visible: panel.dockSide !== "left"
            height: visible ? implicitHeight : 0
            onTriggered: panel.dockLeftRequested()
        }
        MenuItem {
            text: qsTr("Dock to Right Sidebar")
            visible: panel.dockSide !== "right"
            height: visible ? implicitHeight : 0
            onTriggered: panel.dockRightRequested()
        }
        MenuSeparator {}
        MenuItem {
            text: qsTr("Close Global Search")
            onTriggered: panel.closeRequested()
        }
    }

    background: Item {
        Rectangle {
            id: floatingCardBackdrop
            anchors.fill: parent
            visible: !panel.docked
            radius: 10
            color: panel.darkMode
                ? Qt.tint(panel.palette.window, Qt.alpha("#ffffff", 0.06))
                : panel.palette.base
            border.width: 1
            border.color: Qt.alpha(panel.palette.windowText, panel.darkMode ? 0.16 : 0.14)
            antialiasing: true
        }

        MultiEffect {
            anchors.fill: floatingCardBackdrop
            source: floatingCardBackdrop
            visible: !panel.docked && panel.visible
            autoPaddingEnabled: true
            shadowEnabled: true
            shadowColor: Qt.alpha("#000000", panel.darkMode ? 0.44 : 0.18)
            shadowOpacity: 1.0
            shadowBlur: 0.72
            blurMax: 26
            shadowHorizontalOffset: 0
            shadowVerticalOffset: 6
            shadowScale: 1.0
        }
    }

    contentItem: Item {
        opacity: panel.contentOpacity

        // Consume pointer events when floating so clicks/scrolls don't pass through to the editor.
        MouseArea {
            anchors.fill: parent
            visible: !panel.docked
            acceptedButtons: Qt.AllButtons
            onPressed: function(mouse) {
                panel.raised()
                mouse.accepted = true
            }
            onWheel: function(wheel) { wheel.accepted = true }
        }

        ColumnLayout {
            anchors.fill: parent
            spacing: 0

            // Top header (draggable to move when floating, drag left to undock when docked).
            Item {
                visible: panel.showHeader
                Layout.fillWidth: true
                Layout.preferredHeight: panel.docked ? 40 : 36

                MouseArea {
                    id: headerDragArea
                    anchors.fill: parent
                    acceptedButtons: Qt.LeftButton | Qt.RightButton
                    hoverEnabled: true
                    preventStealing: true
                    cursorShape: dragActive ? Qt.ClosedHandCursor : Qt.OpenHandCursor

                    property point pressScene: Qt.point(0, 0)
                    property real grabOffsetX: 0
                    property real grabOffsetY: 0
                    property bool dragActive: false
                    property string startedDockSide: "none"

                    function scenePoint(mouse) {
                        return panel.dragCoordinateSpace
                            ? headerDragArea.mapToItem(panel.dragCoordinateSpace, mouse.x, mouse.y)
                            : Qt.point(mouse.x, mouse.y)
                    }

                    onPressed: function(mouse) {
                        if (mouse.button === Qt.RightButton
                                || (Qt.platform.os === "osx" && mouse.button === Qt.LeftButton && (mouse.modifiers & Qt.MetaModifier))) {
                            headerContextMenu.popup(headerDragArea, mouse.x, mouse.y)
                            mouse.accepted = true
                            return
                        }
                        if (!panel.docked)
                            panel.raised()
                        pressScene = scenePoint(mouse)
                        startedDockSide = panel.dockSide
                        dragActive = false
                        if (startedDockSide !== "none") {
                            grabOffsetX = Math.min(panel.preferredFloatingWidth - 48, Math.max(24, mouse.x))
                            grabOffsetY = 18
                        } else {
                            grabOffsetX = pressScene.x - panel.x
                            grabOffsetY = pressScene.y - panel.y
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
                            panel.dragStarted(startedDockSide, cur.x - grabOffsetX, cur.y - grabOffsetY)
                        }
                        panel.dragMoved(cur.x - grabOffsetX, cur.y - grabOffsetY, cur.x, cur.y)
                    }

                    onReleased: function(mouse) {
                        if (mouse.button !== Qt.LeftButton)
                            return
                        if (dragActive) {
                            dragActive = false
                            panel.dragFinished(false)
                        }
                    }

                    onCanceled: {
                        if (dragActive) {
                            dragActive = false
                            panel.dragFinished(true)
                        }
                    }
                }

                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: 12 + panel.titleBarLeadingInset
                    anchors.rightMargin: 8 + panel.titleBarTrailingInset
                    spacing: 6

                    Label {
                        text: qsTr("Global Search")
                        textFormat: Text.PlainText
                        font.pixelSize: 13
                        font.weight: Font.DemiBold
                        color: panel.palette.windowText
                        Layout.alignment: Qt.AlignVCenter
                    }

                    Text {
                        visible: panel.hasResults
                        text: panel.truncated ? (panel.totalMatches + "+") : String(panel.totalMatches)
                        textFormat: Text.PlainText
                        font.pixelSize: 11
                        color: Qt.alpha(panel.palette.windowText, 0.45)
                        Layout.alignment: Qt.AlignVCenter
                    }

                    Item { Layout.fillWidth: true }

                    // Collapse / Expand all file result groups.
                    ToolButton {
                        id: foldAllButton
                        visible: panel.hasResults
                        implicitWidth: 26
                        implicitHeight: 26
                        padding: 0
                        hoverEnabled: true
                        focusPolicy: Qt.TabFocus
                        Accessible.name: panel.allGroupsCollapsed
                            ? qsTr("Expand All Files")
                            : qsTr("Collapse All Files")
                        onClicked: panel.toggleAllGroups()

                        HoverHandler {
                            cursorShape: Qt.PointingHandCursor
                        }

                        ButtonTooltip {
                            anchorItem: foldAllButton
                            hoverHost: panel.editorHost
                            hoverSource: "tab"
                            hoverKey: "button:global-search-fold-all"
                            hovered: panel.tooltipsEnabled && foldAllButton.visible && foldAllButton.hovered && !foldAllButton.down
                            text: foldAllButton.Accessible.name
                        }

                        background: Rectangle {
                            radius: height / 2
                            color: Qt.alpha(panel.palette.windowText,
                                            foldAllButton.down
                                                ? AppearanceSettings.pressedBackgroundOpacity
                                                : (foldAllButton.hovered ? AppearanceSettings.hoverBackgroundOpacity : 0))
                            Behavior on color {
                                ColorAnimation { duration: 130; easing.type: Easing.OutCubic }
                            }
                        }

                        contentItem: Item {
                            ControlsImpl.ColorImage {
                                anchors.centerIn: parent
                                width: 13
                                height: 13
                                color: panel.palette.windowText
                                opacity: foldAllButton.hovered ? 0.9 : 0.62
                                source: panel.allGroupsCollapsed
                                    ? "qrc:/qt/qml/Notes/Editor/assets/lucide/chevrons-up-down.svg"
                                    : "qrc:/qt/qml/Notes/Editor/assets/lucide/chevrons-down-up.svg"
                            }
                        }
                    }

                    // Close button (shown only when floating; docked panels close via header context menu).
                    ToolButton {
                        id: closePanelButton
                        visible: !panel.docked
                        implicitWidth: 26
                        implicitHeight: 26
                        padding: 0
                        hoverEnabled: true
                        focusPolicy: Qt.TabFocus
                        Accessible.name: qsTr("Hide Global Search")
                        onClicked: panel.closeRequested()

                        HoverHandler {
                            cursorShape: Qt.PointingHandCursor
                        }

                        ButtonTooltip {
                            anchorItem: closePanelButton
                            hoverHost: panel.editorHost
                            hoverSource: "tab"
                            hoverKey: "button:global-search-close"
                            hovered: panel.tooltipsEnabled && closePanelButton.visible && closePanelButton.hovered && !closePanelButton.down
                            text: closePanelButton.Accessible.name
                        }

                        background: Rectangle {
                            radius: height / 2
                            color: Qt.alpha(panel.palette.windowText,
                                            closePanelButton.down
                                                ? AppearanceSettings.pressedBackgroundOpacity
                                                : (closePanelButton.hovered ? AppearanceSettings.hoverBackgroundOpacity : 0))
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
                                readonly property color strokeColor: Qt.alpha(panel.palette.windowText,
                                    closePanelButton.hovered ? 0.9 : 0.58)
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

            // Search input + Aa / \b / .* option pills + compact status line.
            ColumnLayout {
                Layout.fillWidth: true
                Layout.leftMargin: 10
                Layout.rightMargin: 10
                Layout.bottomMargin: 8
                spacing: 6

                Item {
                    Layout.fillWidth: true
                    Layout.preferredHeight: 30

                    HoverHandler {
                        id: searchBoxHover
                    }

                    SearchFieldBackground {
                        anchors.fill: parent
                        inkColor: panel.palette.text
                        accentColor: panel.hasRegexError ? "#ef4444" : panel.palette.highlight
                        darkMode: panel.darkMode
                        hovered: searchBoxHover.hovered || searchInput.hovered
                        focused: searchInput.activeFocus || panel.hasRegexError
                    }

                    RowLayout {
                        anchors.fill: parent
                        anchors.leftMargin: 8
                        anchors.rightMargin: 4
                        spacing: 3

                        ControlsImpl.ColorImage {
                            Layout.preferredWidth: 14
                            Layout.preferredHeight: 14
                            Layout.alignment: Qt.AlignVCenter
                            source: "qrc:/qt/qml/Notes/Editor/assets/lucide/search.svg"
                            sourceSize.width: Math.ceil(width * Screen.devicePixelRatio)
                            sourceSize.height: Math.ceil(height * Screen.devicePixelRatio)
                            color: searchInput.activeFocus
                                ? (panel.darkMode ? "white" : panel.palette.windowText)
                                : Qt.alpha(panel.palette.text, searchBoxHover.hovered ? 0.76 : 0.52)

                            Behavior on color {
                                ColorAnimation { duration: 140; easing.type: Easing.OutCubic }
                            }
                        }

                        T.TextField {
                            id: searchInput
                            Layout.fillWidth: true
                            Layout.fillHeight: true
                            placeholderText: panel.hasWorkspace
                                ? qsTr("Search in workspace…")
                                : qsTr("Search open notes…")
                            font.pixelSize: 12
                            selectByMouse: true
                            leftPadding: 2
                            rightPadding: 2
                            topPadding: 0
                            bottomPadding: 0
                            verticalAlignment: TextInput.AlignVCenter
                            color: panel.palette.text
                            selectionColor: panel.palette.highlight
                            selectedTextColor: panel.palette.highlightedText
                            placeholderTextColor: Qt.alpha(panel.palette.text, 0.48)
                            Accessible.name: placeholderText

                            onTextEdited: {
                                panel.searchQuery = text
                                panel.scheduleSearch(true)
                            }
                            onActiveFocusChanged: if (activeFocus && !panel.docked) panel.raised()

                            Text {
                                visible: searchInput.text.length === 0 && !searchInput.preeditText
                                anchors.fill: parent
                                anchors.leftMargin: searchInput.leftPadding
                                anchors.rightMargin: searchInput.rightPadding
                                text: searchInput.placeholderText
                                font: searchInput.font
                                color: searchInput.placeholderTextColor
                                verticalAlignment: Text.AlignVCenter
                                elide: Text.ElideRight
                            }

                            Keys.onUpPressed: function(event) {
                                event.accepted = true
                                panel.moveKeyboardSelection(-1)
                            }
                            Keys.onDownPressed: function(event) {
                                event.accepted = true
                                panel.moveKeyboardSelection(1)
                            }
                            Keys.onReturnPressed: function(event) {
                                event.accepted = true
                                if (searchDebounceTimer.running)
                                    panel.runSearchNow()
                                panel.activateKeyboardSelection()
                            }
                            Keys.onEnterPressed: function(event) {
                                event.accepted = true
                                if (searchDebounceTimer.running)
                                    panel.runSearchNow()
                                panel.activateKeyboardSelection()
                            }
                            Keys.onEscapePressed: function(event) {
                                event.accepted = true
                                if (panel.searchQuery.length > 0) {
                                    panel.clearSearch()
                                } else if (!panel.docked) {
                                    panel.closeRequested()
                                } else {
                                    searchInput.focus = false
                                }
                            }
                        }

                        // Clear search button.
                        T.AbstractButton {
                            id: clearBtn
                            visible: panel.searchQuery.length > 0
                            Layout.preferredWidth: 18
                            Layout.preferredHeight: 18
                            Layout.alignment: Qt.AlignVCenter
                            hoverEnabled: true
                            focusPolicy: Qt.NoFocus
                            Accessible.name: qsTr("Clear Search")
                            onClicked: {
                                panel.clearSearch()
                                searchInput.forceActiveFocus()
                            }

                            HoverHandler {
                                cursorShape: Qt.PointingHandCursor
                            }

                            background: Rectangle {
                                radius: 4
                                color: Qt.alpha(panel.palette.text, clearBtn.down ? 0.22
                                    : (clearBtn.hovered ? 0.14 : 0.0))
                                Behavior on color {
                                    ColorAnimation { duration: 120; easing.type: Easing.OutCubic }
                                }
                            }

                            contentItem: Item {
                                Shape {
                                    anchors.centerIn: parent
                                    width: 8
                                    height: 8
                                    ShapePath {
                                        fillColor: "transparent"
                                        strokeColor: Qt.alpha(panel.palette.text, clearBtn.hovered ? 0.9 : 0.56)
                                        strokeWidth: 1.3
                                        capStyle: ShapePath.RoundCap
                                        PathSvg { path: "M1.5 1.5 L6.5 6.5 M6.5 1.5 L1.5 6.5" }
                                    }
                                }
                            }
                        }

                        SearchOptionPill {
                            label: "Aa"
                            active: panel.caseSensitive
                            tooltipId: "caseSensitive"
                            Accessible.name: qsTr("Case Sensitive")
                            onClicked: {
                                panel.caseSensitive = !panel.caseSensitive
                                panel.scheduleSearch(false)
                            }
                        }

                        SearchOptionPill {
                            label: "\\b"
                            mono: true
                            active: panel.wholeWord
                            tooltipId: "wholeWord"
                            Accessible.name: qsTr("Whole Word")
                            onClicked: {
                                panel.wholeWord = !panel.wholeWord
                                panel.scheduleSearch(false)
                            }
                        }

                        SearchOptionPill {
                            label: ".*"
                            mono: true
                            active: panel.useRegex
                            tooltipId: "useRegex"
                            Accessible.name: qsTr("Regular Expression")
                            onClicked: {
                                panel.useRegex = !panel.useRegex
                                panel.scheduleSearch(false)
                            }
                        }
                    }
                }

                // Subtle status summary row (match counts or regex error).
                Text {
                    visible: panel.hasQuery
                    Layout.fillWidth: true
                    Layout.leftMargin: 2
                    Layout.rightMargin: 2
                    text: panel.statusSummaryText()
                    textFormat: Text.PlainText
                    elide: Text.ElideRight
                    font.pixelSize: 11
                    font.weight: panel.hasRegexError ? Font.Medium : Font.Normal
                    color: panel.hasRegexError
                        ? "#ef4444"
                        : Qt.alpha(panel.palette.windowText, panel.totalMatches > 0 ? 0.56 : 0.44)
                }
            }

            // Hairline separator below search bar; shown only once the content is scrolled.
            ScrollEdgeHairline {
                Layout.fillWidth: true
                Layout.preferredHeight: 1
                flickable: resultsList
                darkMode: panel.darkMode
                baseColor: panel.palette.windowText
            }

            // Main content area: empty states or grouped search results.
            Item {
                Layout.fillWidth: true
                Layout.fillHeight: true

                // Initial empty state (no query typed yet).
                Column {
                    visible: !panel.hasQuery
                    anchors.centerIn: parent
                    width: Math.min(parent.width - 36, 230)
                    spacing: 6

                    ControlsImpl.ColorImage {
                        anchors.horizontalCenter: parent.horizontalCenter
                        width: 22
                        height: 22
                        source: "qrc:/qt/qml/Notes/Editor/assets/lucide/search.svg"
                        sourceSize.width: Math.ceil(width * Screen.devicePixelRatio)
                        sourceSize.height: Math.ceil(height * Screen.devicePixelRatio)
                        color: Qt.alpha(panel.palette.windowText, 0.30)
                    }

                    Item { width: 1; height: 2 }

                    Text {
                        width: parent.width
                        horizontalAlignment: Text.AlignHCenter
                        text: panel.hasWorkspace && panel.workspaceName.length > 0
                            ? qsTr("Search %1").arg(panel.workspaceName)
                            : (panel.hasWorkspace ? qsTr("Search workspace") : qsTr("Search open notes"))
                        textFormat: Text.PlainText
                        elide: Text.ElideRight
                        font.pixelSize: 13
                        font.weight: Font.Medium
                        color: Qt.alpha(panel.palette.windowText, 0.65)
                    }

                    Text {
                        width: parent.width
                        horizontalAlignment: Text.AlignHCenter
                        wrapMode: Text.WordWrap
                        text: panel.hasWorkspace
                            ? qsTr("Find text across notes and canvases in this workspace.")
                            : qsTr("Open a folder to search all files, or type to search open notes.")
                        textFormat: Text.PlainText
                        font.pixelSize: 12
                        color: Qt.alpha(panel.palette.windowText, 0.45)
                    }
                }

                // Regex error state.
                Column {
                    visible: panel.hasQuery && panel.hasRegexError
                    anchors.centerIn: parent
                    width: Math.min(parent.width - 36, 240)
                    spacing: 6

                    Text {
                        width: parent.width
                        horizontalAlignment: Text.AlignHCenter
                        text: qsTr("Invalid regular expression")
                        textFormat: Text.PlainText
                        font.pixelSize: 13
                        font.weight: Font.Medium
                        color: "#ef4444"
                    }

                    Text {
                        width: parent.width
                        horizontalAlignment: Text.AlignHCenter
                        wrapMode: Text.WordWrap
                        text: panel.regexError
                        textFormat: Text.PlainText
                        font.pixelSize: 12
                        color: Qt.alpha(panel.palette.windowText, 0.56)
                    }
                }

                // Zero results state.
                Column {
                    visible: panel.hasQuery && !panel.hasRegexError && !panel.hasResults
                    anchors.centerIn: parent
                    width: Math.min(parent.width - 36, 230)
                    spacing: 8

                    Text {
                        width: parent.width
                        horizontalAlignment: Text.AlignHCenter
                        text: qsTr("No matches found")
                        textFormat: Text.PlainText
                        font.pixelSize: 13
                        font.weight: Font.Medium
                        color: Qt.alpha(panel.palette.windowText, 0.65)
                    }

                    Text {
                        width: parent.width
                        horizontalAlignment: Text.AlignHCenter
                        wrapMode: Text.WordWrap
                        text: qsTr("Try a different term or adjust case, whole-word, or regex options.")
                        textFormat: Text.PlainText
                        font.pixelSize: 12
                        color: Qt.alpha(panel.palette.windowText, 0.45)
                    }

                    Rectangle {
                        anchors.horizontalCenter: parent.horizontalCenter
                        width: clearSearchPillLabel.implicitWidth + 20
                        height: 24
                        radius: 12
                        color: clearSearchPillMouse.containsMouse
                            ? Qt.alpha(panel.palette.windowText, AppearanceSettings.hoverBackgroundOpacity)
                            : Qt.alpha(panel.palette.windowText, panel.darkMode ? 0.08 : 0.06)

                        Behavior on color {
                            ColorAnimation { duration: 120; easing.type: Easing.OutCubic }
                        }

                        Text {
                            id: clearSearchPillLabel
                            anchors.centerIn: parent
                            text: qsTr("Clear search")
                            textFormat: Text.PlainText
                            font.pixelSize: 11
                            font.weight: Font.Medium
                            color: Qt.alpha(panel.palette.windowText, 0.85)
                        }

                        MouseArea {
                            id: clearSearchPillMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                panel.clearSearch()
                                searchInput.forceActiveFocus()
                            }
                        }
                    }
                }

                // Grouped results ListView.
                ListView {
                    id: resultsList
                    visible: panel.hasResults
                    anchors.fill: parent
                    clip: true
                    topMargin: 6
                    bottomMargin: 10
                    spacing: 0
                    boundsBehavior: Flickable.StopAtBounds
                    model: panel.flatRows

                    SpanInspector { id: listOverscrollInspector }
                    Component.onCompleted: listOverscrollInspector.installOverscrollFilter(resultsList)

                    ScrollBar.vertical: OverlayScrollBar {
                        policy: resultsList.contentHeight + resultsList.topMargin + resultsList.bottomMargin > resultsList.height + 0.5
                            ? ScrollBar.AsNeeded
                            : ScrollBar.AlwaysOff
                    }

                    delegate: Item {
                        id: resultRow
                        required property int index
                        required property var modelData

                        readonly property var row: modelData
                        readonly property bool isFileRow: row.rowType === "file"
                        readonly property bool isMatchRow: row.rowType === "match"
                        readonly property bool isFileCollapsed: !!panel.collapsedFiles[row.fileKey]
                        readonly property bool isHidden: isMatchRow && isFileCollapsed
                        readonly property int naturalHeight: isFileRow
                            ? (index === 0 ? 30 : 34)
                            : 27
                        readonly property bool isActiveMatch: isMatchRow && panel.activeMatchKey === row.rowKey
                        readonly property bool isKeyboardFocused: isMatchRow && !isHidden && panel.keyboardIndex === index
                        readonly property bool isContextOpen: panel.contextMenuOpen
                            && panel.contextMenuRow
                            && panel.contextMenuRow.rowKey === row.rowKey

                        width: resultsList.width
                        height: isHidden ? 0 : naturalHeight
                        opacity: isHidden ? 0 : 1
                        clip: true
                        enabled: !isHidden

                        Behavior on height {
                            NumberAnimation {
                                duration: 200
                                easing.type: Easing.InOutCubic
                            }
                        }

                        Behavior on opacity {
                            NumberAnimation {
                                duration: 160
                                easing.type: Easing.InOutCubic
                            }
                        }

                        Accessible.role: Accessible.ListItem
                        Accessible.name: isFileRow
                            ? qsTr("%1 (%2 matches)").arg(row.name).arg(row.matchCount)
                            : qsTr("Line %1: %2").arg(row.lineNumber).arg(row.snippet)

                        HoverHandler {
                            id: rowHover
                        }

                        ContextMenu.onRequested: function(position) {
                            panel.openRowContextMenu(resultRow, resultRow.row, position)
                        }

                        // Subtle vertical guide line on match rows linking them to their file group.
                        Rectangle {
                            visible: resultRow.isMatchRow
                            x: 18
                            y: 0
                            width: 1
                            height: resultRow.height
                            color: Qt.alpha(panel.palette.windowText, panel.darkMode ? 0.08 : 0.085)
                        }

                        // Row highlight backdrop (bottom-anchored so rows glide smoothly on collapse/expand).
                        Rectangle {
                            id: rowCard
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.bottom: parent.bottom
                            anchors.leftMargin: resultRow.isFileRow ? 6 : 24
                            anchors.rightMargin: 6
                            anchors.bottomMargin: 1
                            height: resultRow.isFileRow ? 29 : 26
                            radius: 7
                            antialiasing: true
                            color: {
                                if (resultRow.isActiveMatch)
                                    return Qt.alpha(selectionColors.accent, AppearanceSettings.selectedBackgroundOpacity)
                                if (rowMouse.containsPress)
                                    return Qt.alpha(panel.palette.windowText, AppearanceSettings.pressedBackgroundOpacity)
                                if (rowHover.hovered || resultRow.isKeyboardFocused || resultRow.isContextOpen)
                                    return Qt.alpha(panel.palette.windowText, AppearanceSettings.hoverBackgroundOpacity)
                                return "transparent"
                            }
                            border.width: resultRow.isContextOpen
                                ? 1.5
                                : (resultRow.isActiveMatch || resultRow.isKeyboardFocused ? 1 : 0)
                            border.color: resultRow.isContextOpen
                                ? panel.palette.highlight
                                : selectionColors.border

                            Behavior on color {
                                ColorAnimation { duration: 110; easing.type: Easing.OutCubic }
                            }
                        }

                        MouseArea {
                            id: rowMouse
                            anchors.fill: rowCard
                            acceptedButtons: Qt.LeftButton
                            cursorShape: Qt.PointingHandCursor
                            onClicked: function(mouse) {
                                if (Qt.platform.os === "osx" && (mouse.modifiers & Qt.MetaModifier)) {
                                    panel.openRowContextMenu(resultRow, resultRow.row,
                                        Qt.point(mouse.x + rowCard.x, mouse.y + rowCard.y))
                                    return
                                }
                                if (resultRow.isFileRow) {
                                    panel.toggleFileCollapse(resultRow.row.fileKey)
                                } else {
                                    panel.keyboardIndex = resultRow.index
                                    panel.activeMatchKey = resultRow.row.rowKey
                                    panel.matchActivated(resultRow.row)
                                }
                            }
                            onDoubleClicked: function(mouse) {
                                if (mouse.button !== Qt.LeftButton)
                                    return
                                if (resultRow.isFileRow) {
                                    panel.toggleFileCollapse(resultRow.row.fileKey)
                                    panel.fileOpenRequested(resultRow.row)
                                }
                            }
                        }

                        // FILE GROUP HEADER CONTENT
                        RowLayout {
                            visible: resultRow.isFileRow
                            anchors.fill: rowCard
                            anchors.leftMargin: 5
                            anchors.rightMargin: 7
                            spacing: 5

                            ControlsImpl.ColorImage {
                                Layout.preferredWidth: 12
                                Layout.preferredHeight: 12
                                Layout.alignment: Qt.AlignVCenter
                                transformOrigin: Item.Center
                                rotation: resultRow.isFileCollapsed ? 0 : 90
                                Behavior on rotation {
                                    NumberAnimation { duration: 200; easing.type: Easing.InOutCubic }
                                }
                                color: panel.palette.windowText
                                opacity: rowHover.hovered ? 0.85 : 0.48
                                source: "qrc:/qt/qml/Notes/Editor/assets/lucide/chevron-right.svg"
                            }

                            ControlsImpl.ColorImage {
                                Layout.preferredWidth: 13
                                Layout.preferredHeight: 13
                                Layout.alignment: Qt.AlignVCenter
                                source: panel.iconSourceForKind(resultRow.row.kind)
                                sourceSize.width: Math.ceil(width * Screen.devicePixelRatio)
                                sourceSize.height: Math.ceil(height * Screen.devicePixelRatio)
                                color: resultRow.row.isActiveTab
                                    ? panel.palette.highlight
                                    : Qt.alpha(panel.palette.windowText, 0.62)
                            }

                            Text {
                                Layout.alignment: Qt.AlignVCenter
                                Layout.maximumWidth: resultRow.row.relativeDir.length > 0
                                    ? Math.max(80, rowCard.width * 0.56)
                                    : Math.max(80, rowCard.width - 76)
                                text: panel.formatFileLabel(resultRow.row.baseName, resultRow.row.visibleExtension)
                                textFormat: Text.StyledText
                                elide: Text.ElideRight
                                font.pixelSize: 12
                                font.weight: Font.DemiBold
                                color: panel.palette.windowText
                            }

                            Text {
                                visible: resultRow.row.relativeDir.length > 0
                                Layout.fillWidth: true
                                Layout.minimumWidth: 0
                                Layout.alignment: Qt.AlignVCenter
                                text: resultRow.row.relativeDir
                                textFormat: Text.PlainText
                                elide: Text.ElideMiddle
                                font.pixelSize: 11
                                color: Qt.alpha(panel.palette.windowText, 0.42)
                            }

                            Item {
                                visible: resultRow.row.relativeDir.length === 0
                                Layout.fillWidth: true
                            }

                            Rectangle {
                                Layout.alignment: Qt.AlignVCenter
                                implicitWidth: Math.max(18, countBadgeText.implicitWidth + 10)
                                implicitHeight: 16
                                radius: height / 2
                                color: Qt.alpha(panel.palette.windowText, panel.darkMode ? 0.10 : 0.075)

                                Text {
                                    id: countBadgeText
                                    anchors.centerIn: parent
                                    text: String(resultRow.row.matchCount)
                                    textFormat: Text.PlainText
                                    font.pixelSize: 10
                                    font.weight: Font.Medium
                                    color: Qt.alpha(panel.palette.windowText, 0.65)
                                }
                            }
                        }

                        // MATCH SNIPPET CONTENT
                        RowLayout {
                            visible: resultRow.isMatchRow
                            anchors.fill: rowCard
                            anchors.leftMargin: 6
                            anchors.rightMargin: 8
                            spacing: 6

                            Text {
                                Layout.preferredWidth: 26
                                Layout.alignment: Qt.AlignVCenter
                                horizontalAlignment: Text.AlignRight
                                text: String(resultRow.row.lineNumber)
                                textFormat: Text.PlainText
                                font.pixelSize: 10
                                font.family: Qt.platform.os === "osx" ? "SF Mono" : "monospace"
                                color: Qt.alpha(panel.palette.windowText,
                                    resultRow.isActiveMatch ? 0.68 : 0.38)
                            }

                            Text {
                                Layout.fillWidth: true
                                Layout.minimumWidth: 0
                                Layout.alignment: Qt.AlignVCenter
                                text: panel.formatMatchSnippet(
                                    resultRow.row.snippet,
                                    resultRow.row.highlightStart,
                                    resultRow.row.highlightEnd,
                                    resultRow.isActiveMatch
                                )
                                textFormat: Text.StyledText
                                elide: Text.ElideRight
                                font.pixelSize: 12
                                color: resultRow.isActiveMatch
                                    ? panel.palette.windowText
                                    : Qt.alpha(panel.palette.windowText, 0.80)
                            }
                        }
                    }
                }
            }
        }

        // Subtle bottom-right resize handle when floating.
        Item {
            visible: !panel.docked
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            width: 16
            height: 16
            z: 5

            Canvas {
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                anchors.rightMargin: 4
                anchors.bottomMargin: 4
                width: 8
                height: 8
                antialiasing: true
                readonly property color gripColor: Qt.alpha(panel.palette.windowText,
                    resizeHandleMouse.containsMouse || resizeHandleMouse.pressed ? 0.55 : 0.24)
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
                id: resizeHandleMouse
                anchors.fill: parent
                hoverEnabled: true
                preventStealing: true
                cursorShape: Qt.SizeFDiagCursor
                property point pressScene: Qt.point(0, 0)
                property real pressW: 0
                property real pressH: 0

                function scenePoint(mouse) {
                    return panel.dragCoordinateSpace
                        ? resizeHandleMouse.mapToItem(panel.dragCoordinateSpace, mouse.x, mouse.y)
                        : Qt.point(mouse.x, mouse.y)
                }

                onPressed: function(mouse) {
                    panel.raised()
                    pressScene = scenePoint(mouse)
                    pressW = panel.width
                    pressH = panel.height
                    mouse.accepted = true
                }
                onPositionChanged: function(mouse) {
                    if (!pressed)
                        return
                    const cur = scenePoint(mouse)
                    panel.floatingResized(pressW + (cur.x - pressScene.x), pressH + (cur.y - pressScene.y))
                }
            }
        }
    }
}
