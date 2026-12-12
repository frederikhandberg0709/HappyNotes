import QtQuick
import QtQuick.Controls
import QtQuick.Effects
import QtQuick.Layouts
import Notes.Editor

Item {
    id: root

    property var tabs: []
    property bool isHomeSelected: true
    property int selectedTabId: 0
    property int contextMenuTabId: 0
    property bool modelInitialized: false
    property int activePreviewTabId: 0
    property Action sidebarAction
    property Action rightSidebarAction
    property bool showLeftSidebarToggle: true
    property bool showRightSidebarToggle: false
    property Action backAction
    property Action forwardAction
    property var backHistory: []
    property var forwardHistory: []
    signal historyEntryRequested(bool forward, int index)
    property Action newTabAction
    property string spaceName: ""
    property string spaceIconKind: ""
    property string spaceIconValue: ""
    property bool spaceSwitcherOpen: false
    // False while the Space switcher lives elsewhere (experimental sidebar footer placement).
    property bool showSpaceSwitcher: true
    readonly property Item spaceSwitcherAnchor: spaceSwitcherButton
    readonly property bool hasNavigationHistory:
        (backHistory && backHistory.length > 0) || (forwardHistory && forwardHistory.length > 0)
    signal spaceSwitcherToggleRequested()
    readonly property bool anyContextMenuOpen:
        fileTabContextMenu.visible || plainTabContextMenu.visible || backButton.historyOpen
        || forwardButton.historyOpen || spaceSwitcherOpen

    property var editorHost
    // Space kept clear at the leading edge, such as for the macOS traffic lights.
    property real leadingInset: 0
    // Set when the bar sits in the window's title bar area, so its empty space drags the window.
    property WindowTitleBar titleBar: null
    property int incomingTabIndex: -1

    property int dragPressedTabId: 0
    property bool dragActive: false
    property bool dragOutsideBar: false
    property bool dragAnimationsEnabled: false
    property int dragTabId: 0
    property int dragStartIndex: -1
    property int dragTargetIndex: -1
    property real dragPressViewportX: 0
    property real dragPressViewportY: 0
    property real dragPointerViewportX: 0
    property real dragGrabOffsetX: 0
    property real dragVisualX: 0
    property real dragVisualY: 0
    property real dragSlotWidth: 0
    property var dragOrderIds: []

    readonly property real dragThreshold: 6
    readonly property real tearOffDistance: 28
    readonly property real snapDistance: 12
    readonly property real autoScrollEdgeZone: 36
    readonly property real autoScrollSpeed: {
        if (!dragActive || dragOutsideBar)
            return 0
        const maxScroll = Math.max(0, tabFlickable.contentWidth - tabFlickable.width)
        if (maxScroll <= 0)
            return 0
        if (dragPointerViewportX < autoScrollEdgeZone && tabFlickable.contentX > 0) {
            const ratio = Math.min(1.0, Math.max(0.15, (autoScrollEdgeZone - dragPointerViewportX) / autoScrollEdgeZone))
            return -ratio * 8
        }
        if (dragPointerViewportX > tabFlickable.width - autoScrollEdgeZone && tabFlickable.contentX < maxScroll) {
            const ratio = Math.min(1.0, Math.max(0.15, (dragPointerViewportX - (tabFlickable.width - autoScrollEdgeZone)) / autoScrollEdgeZone))
            return ratio * 8
        }
        return 0
    }

    ListModel {
        id: tabModel
    }

    SelectionColors {
        id: selectionColors
        accent: root.palette.highlight
    }

    function tabBackgroundAlpha(selected: bool, hovered: bool, pressed: bool): real {
        const baseAlpha = selected ? AppearanceSettings.selectedBackgroundOpacity : 0.0
        const interactionAlpha = pressed ? AppearanceSettings.pressedBackgroundOpacity
            : hovered ? AppearanceSettings.hoverBackgroundOpacity : 0.0
        return baseAlpha + (1.0 - baseAlpha) * interactionAlpha
    }

    function nonClosingTabItems() {
        const items = []
        for (let i = 0; i < tabRepeater.count; ++i) {
            const item = tabRepeater.itemAt(i)
            if (item && !item.closing)
                items.push(item)
        }
        return items
    }

    function modelIndexOfTab(tabId) {
        for (let i = 0; i < tabModel.count; ++i) {
            const entry = tabModel.get(i)
            if (!entry.closing && entry.tabId === tabId)
                return i
        }
        return -1
    }

    function modelIndexForLogicalIndex(logicalIdx) {
        let seen = 0
        for (let i = 0; i < tabModel.count; ++i) {
            const entry = tabModel.get(i)
            if (entry.closing)
                continue
            if (seen === logicalIdx)
                return i
            seen += 1
        }
        return -1
    }

    function reorderShiftForTab(tabId) {
        if (!dragActive || dragOutsideBar || tabId === dragTabId || dragStartIndex < 0 || dragTargetIndex < 0)
            return 0
        const idx = dragOrderIds.indexOf(tabId)
        if (idx < 0)
            return 0
        if (dragStartIndex < dragTargetIndex && idx > dragStartIndex && idx <= dragTargetIndex)
            return -dragSlotWidth
        if (dragStartIndex > dragTargetIndex && idx >= dragTargetIndex && idx < dragStartIndex)
            return dragSlotWidth
        return 0
    }

    function beginTabPress(tabItem, mouse) {
        if (!tabItem || tabItem.closing)
            return
        hoverPreviewDismissRequested(true, false)
        if (dragActive)
            cancelDrag(false)

        const pt = tabItem.mapToItem(tabFlickable, mouse.x + tabItem.mouseAreaX, mouse.y)
        const rowPointerX = pt.x + tabFlickable.contentX - tabRow.x
        dragPressedTabId = tabItem.tabId
        dragPressViewportX = pt.x
        dragPressViewportY = pt.y
        dragPointerViewportX = pt.x
        dragGrabOffsetX = rowPointerX - (tabItem.x + tabItem.visualOffsetX)

        if (!tabItem.selected)
            root.tabSelected(tabItem.tabId)
    }

    function startTabDrag(tabItem) {
        if (!tabItem || tabItem.closing || tabItem.slotProgress < 0.99)
            return false

        const items = nonClosingTabItems()
        const ids = []
        let startIdx = -1
        for (let i = 0; i < items.length; ++i) {
            items[i].clearSettle()
            ids.push(items[i].tabId)
            if (items[i].tabId === tabItem.tabId)
                startIdx = i
        }
        if (startIdx < 0)
            return false

        dragOrderIds = ids
        dragStartIndex = startIdx
        dragTargetIndex = startIdx
        dragTabId = tabItem.tabId
        dragSlotWidth = tabItem.width
        dragVisualX = tabItem.x
        dragActive = true
        dragAnimationsEnabled = true
        hoverPreviewDismissRequested(true, false)
        updateTabDragPosition()
        return true
    }

    function updateTabDragPosition() {
        if (!dragActive || dragTabId <= 0)
            return

        const items = nonClosingTabItems()
        if (items.length === 0)
            return

        let totalWidth = 0
        let draggedWidth = dragSlotWidth
        for (let i = 0; i < items.length; ++i) {
            totalWidth += items[i].width
            if (items[i].tabId === dragTabId)
                draggedWidth = items[i].width
        }

        const firstX = items[0].x
        const minX = firstX
        const maxX = Math.max(minX, firstX + totalWidth - draggedWidth)
        const rowPointerX = dragPointerViewportX + tabFlickable.contentX - tabRow.x
        const clampedX = Math.max(minX, Math.min(maxX, rowPointerX - dragGrabOffsetX))
        dragVisualX = clampedX

        let cursor = firstX
        let target = 0
        for (let i = 0; i < items.length; ++i) {
            const item = items[i]
            if (item.tabId === dragTabId)
                continue
            const w = item.width
            if (clampedX > cursor + w * 0.5)
                target += 1
            cursor += w
        }
        dragTargetIndex = target
    }

    function handleTabPressMove(tabItem, mouse) {
        if (!tabItem || tabItem.closing || dragPressedTabId !== tabItem.tabId)
            return

        const pt = tabItem.mapToItem(tabFlickable, mouse.x + tabItem.mouseAreaX, mouse.y)
        dragPointerViewportX = pt.x

        if (!dragActive) {
            if (Math.max(Math.abs(pt.x - dragPressViewportX), Math.abs(pt.y - dragPressViewportY)) < dragThreshold)
                return
            if (!startTabDrag(tabItem))
                return
        }

        const global = tabFlickable.mapToGlobal(pt.x, pt.y)
        const barPoint = mapFromGlobal(global.x, global.y)
        const distance = distanceFromBar(barPoint)
        if (!dragOutsideBar && distance >= tearOffDistance) {
            dragOutsideBar = true
            editorHost.tabRegistry.tabDragHaptic(false)
        } else if (dragOutsideBar && distance <= snapDistance) {
            dragOutsideBar = false
            editorHost.tabViewFactory.clearTabDrop(editorHost)
            editorHost.tabRegistry.tabDragHaptic(true)
        }

        if (dragOutsideBar) {
            editorHost.tabViewFactory.updateTabDrop(editorHost, dragTabId, global,
                Math.max(0, Math.min(tabItem.targetWidth, dragGrabOffsetX - tabItem.mouseAreaX)),
                tabItem.targetWidth)
            return
        }
        // The tab tracks horizontally while vertical overshoot is damped at the bar edge.
        dragVisualY = (barPoint.y - Math.max(0, Math.min(height, barPoint.y))) * 0.25
        updateTabDragPosition()
    }

    function distanceFromBar(point) {
        return Math.max(0, -point.x, point.x - width, -point.y, point.y - height)
    }

    function dropIndexAt(global) {
        const point = tabRow.mapFromGlobal(global.x, global.y)
        const items = nonClosingTabItems()
        for (let i = 0; i < items.length; ++i) {
            if (point.x < items[i].x + items[i].width / 2)
                return i
        }
        return items.length
    }

    function dropMarkerX(index) {
        const items = nonClosingTabItems()
        const rowX = index < items.length ? items[index].x : addTabButton.x
        const viewportX = tabRow.x + rowX - tabFlickable.contentX
        return tabFlickable.x + Math.max(0, Math.min(tabFlickable.width, viewportX))
    }

    function snapPoint(index, pillWidth) {
        const marker = dropMarkerX(index)
        const gap = 4
        const left = marker + gap + pillWidth <= width ? marker + gap
            : Math.max(0, marker - gap - pillWidth)
        return mapToGlobal(left, tabRow.y)
    }

    function resetDragState() {
        if (dragOutsideBar)
            editorHost.tabViewFactory.clearTabDrop(editorHost)
        dragOutsideBar = false
        dragAnimationsEnabled = false
        dragActive = false
        dragPressedTabId = 0
        dragTabId = 0
        dragStartIndex = -1
        dragTargetIndex = -1
        dragSlotWidth = 0
        dragVisualX = 0
        dragVisualY = 0
        dragOrderIds = []
    }

    function applySettleFromSnapshot(prevVisualXById) {
        tabRow.forceLayout()
        const items = nonClosingTabItems()
        for (let i = 0; i < items.length; ++i) {
            const item = items[i]
            const prevX = prevVisualXById[item.tabId]
            if (prevX === undefined)
                continue
            const delta = prevX - item.x
            if (Math.abs(delta) > 0.5)
                item.startSettle(delta)
        }
    }

    function finishTabPress() {
        if (dragPressedTabId === 0 && !dragActive)
            return

        if (!dragActive) {
            dragPressedTabId = 0
            Qt.callLater(revealSelectedTab)
            return
        }

        if (dragOutsideBar) {
            const drop = editorHost.tabViewFactory.pendingTabDrop(editorHost)
            const tabId = dragTabId
            const host = editorHost
            resetDragState()
            Qt.callLater(host.tabViewFactory.commitTabDrop, host, tabId, drop)
            return
        }

        const fromIndex = dragStartIndex
        const toIndex = dragTargetIndex
        const movedTabId = dragTabId

        const prevVisualXById = {}
        const items = nonClosingTabItems()
        for (let i = 0; i < items.length; ++i)
            prevVisualXById[items[i].tabId] = items[i].x + items[i].visualOffsetX

        resetDragState()

        let moved = false
        if (fromIndex >= 0 && toIndex >= 0 && fromIndex !== toIndex) {
            const fromModelIdx = modelIndexOfTab(movedTabId)
            const toModelIdx = modelIndexForLogicalIndex(toIndex)
            if (fromModelIdx >= 0 && toModelIdx >= 0 && fromModelIdx !== toModelIdx) {
                tabModel.move(fromModelIdx, toModelIdx, 1)
                moved = true
            }
        }

        applySettleFromSnapshot(prevVisualXById)

        if (moved)
            root.tabMoveRequested(fromIndex, toIndex)

        Qt.callLater(revealSelectedTab)
    }

    function cancelDrag(animateSettle) {
        if (dragPressedTabId === 0 && !dragActive)
            return

        if (!dragActive) {
            dragPressedTabId = 0
            return
        }

        const prevVisualXById = {}
        if (animateSettle) {
            const items = nonClosingTabItems()
            for (let i = 0; i < items.length; ++i)
                prevVisualXById[items[i].tabId] = items[i].x + items[i].visualOffsetX
        }

        resetDragState()

        if (animateSettle)
            applySettleFromSnapshot(prevVisualXById)
    }

    Timer {
        id: autoScrollTimer
        interval: 16
        repeat: true
        running: root.dragActive && root.autoScrollSpeed !== 0
        onTriggered: {
            const maxScroll = Math.max(0, tabFlickable.contentWidth - tabFlickable.width)
            if (maxScroll <= 0)
                return
            const nextX = Math.max(0, Math.min(maxScroll, tabFlickable.contentX + root.autoScrollSpeed))
            if (nextX !== tabFlickable.contentX) {
                tabFlickable.contentX = nextX
                root.updateTabDragPosition()
            }
        }
    }

    Shortcut {
        sequence: "Escape"
        enabled: root.dragActive
        onActivated: root.cancelDrag(true)
    }

    Rectangle {
        visible: root.incomingTabIndex >= 0
        x: visible ? root.dropMarkerX(root.incomingTabIndex) - width / 2 : 0
        y: tabRow.y
        width: 3
        height: tabRow.height
        radius: width / 2
        color: root.palette.highlight
        z: 2
    }

    function finishRemovingTab(tabId) {
        for (let i = 0; i < tabModel.count; ++i) {
            const item = tabModel.get(i)
            if (item.tabId === tabId && item.closing) {
                tabModel.remove(i)
                return
            }
        }
    }

    function syncTabModel() {
        const incoming = root.tabs || []
        const incomingById = {}
        for (let i = 0; i < incoming.length; ++i) {
            incomingById[incoming[i].id] = incoming[i]
        }

        if (root.dragActive || root.dragPressedTabId > 0) {
            const activeId = root.dragActive ? root.dragTabId : root.dragPressedTabId
            let orderChanged = !incomingById[activeId]
            if (!orderChanged && root.dragActive) {
                if (incoming.length !== root.dragOrderIds.length) {
                    orderChanged = true
                } else {
                    for (let i = 0; i < incoming.length; ++i) {
                        if (incoming[i].id !== root.dragOrderIds[i]) {
                            orderChanged = true
                            break
                        }
                    }
                }
            }
            if (orderChanged)
                root.cancelDrag(false)
        }

        const presentIds = {}
        for (let i = 0; i < tabModel.count; ++i) {
            const entry = tabModel.get(i)
            const next = incomingById[entry.tabId]
            if (!next) {
                if (!entry.closing)
                    tabModel.setProperty(i, "closing", true)
                continue
            }

            presentIds[entry.tabId] = true
            const nextKind = next.kind || "note"
            const nextTitle = next.title || qsTr("Untitled")
            const nextBaseName = next.baseName !== undefined ? next.baseName : nextTitle
            const nextVisibleExt = next.visibleExtension || ""
            const nextDisplayTitle = nextBaseName + nextVisibleExt
            const nextFileUrl = next.fileUrl || ""
            const nextModified = !!next.modified

            if (entry.closing)
                tabModel.setProperty(i, "closing", false)
            if (entry.kind !== nextKind)
                tabModel.setProperty(i, "kind", nextKind)
            if (entry.title !== nextTitle)
                tabModel.setProperty(i, "title", nextTitle)
            if (entry.baseName !== nextBaseName)
                tabModel.setProperty(i, "baseName", nextBaseName)
            if (entry.visibleExtension !== nextVisibleExt)
                tabModel.setProperty(i, "visibleExtension", nextVisibleExt)
            if (entry.displayTitle !== nextDisplayTitle)
                tabModel.setProperty(i, "displayTitle", nextDisplayTitle)
            if (entry.fileUrl !== nextFileUrl)
                tabModel.setProperty(i, "fileUrl", nextFileUrl)
            if (entry.modified !== nextModified)
                tabModel.setProperty(i, "modified", nextModified)
        }

        let modelCursor = 0
        for (let i = 0; i < incoming.length; ++i) {
            const tab = incoming[i]
            if (presentIds[tab.id]) {
                while (modelCursor < tabModel.count) {
                    const entry = tabModel.get(modelCursor)
                    if (!entry.closing && entry.tabId === tab.id) {
                        modelCursor += 1
                        break
                    }
                    if (!entry.closing && entry.tabId !== tab.id) {
                        let foundIdx = -1
                        for (let j = modelCursor + 1; j < tabModel.count; ++j) {
                            const cand = tabModel.get(j)
                            if (!cand.closing && cand.tabId === tab.id) {
                                foundIdx = j
                                break
                            }
                        }
                        if (foundIdx !== -1) {
                            tabModel.move(foundIdx, modelCursor, 1)
                            modelCursor += 1
                            break
                        }
                    }
                    modelCursor += 1
                }
            } else {
                const title = tab.title || qsTr("Untitled")
                const baseName = tab.baseName !== undefined ? tab.baseName : title
                const visibleExtension = tab.visibleExtension || ""
                tabModel.insert(modelCursor, {
                    tabId: tab.id,
                    kind: tab.kind || "note",
                    title: title,
                    baseName: baseName,
                    visibleExtension: visibleExtension,
                    displayTitle: baseName + visibleExtension,
                    fileUrl: tab.fileUrl || "",
                    modified: !!tab.modified,
                    closing: false,
                    animateEnter: root.modelInitialized
                })
                modelCursor += 1
            }
        }
    }

    Component.onCompleted: {
        syncTabModel()
        modelInitialized = true
    }

    Component.onDestruction: cancelDrag(false)

    readonly property string revealMenuLabel: Qt.platform.os === "osx"
        ? qsTr("Reveal in Finder")
        : (Qt.platform.os === "windows" ? qsTr("Show in File Explorer") : qsTr("Show in File Manager"))

    signal homeSelected()
    signal tabSelected(int tabId)
    signal tabCloseRequested(int tabId)
    signal tabMoveRequested(int fromIndex, int toIndex)
    signal newTabRequested()
    signal closeOtherTabsRequested(int tabId)
    signal closeAllTabsRequested()
    signal openTabInNewWindowRequested(int tabId)
    signal revealTabInFileManagerRequested(int tabId)
    signal tabHoverEntered(var tabInfo, var tabItem)
    signal tabHoverExited(int tabId)
    signal hoverPreviewDismissRequested(bool immediate, bool recordAcceleration)

    implicitHeight: 40

    function tabVisibleInBar(tabItem) {
        if (!tabItem || !tabFlickable.visible || tabFlickable.width <= 0)
            return false
        const topLeft = tabItem.mapToItem(tabFlickable, tabItem.mouseAreaX, 0)
        return topLeft.x + tabItem.targetWidth > 0 && topLeft.x < tabFlickable.width
    }

    function openTabContextMenu(anchorItem, tabId, fileUrl, position) {
        hoverPreviewDismissRequested(true, false)
        contextMenuTabId = tabId
        const menu = (fileUrl && fileUrl.length > 0) ? fileTabContextMenu : plainTabContextMenu
        if (position)
            menu.popup(anchorItem, position.x, position.y)
        else
            menu.popup(anchorItem, 0, anchorItem.height)
    }

    Menu {
        id: fileTabContextMenu
        popupType: Popup.Native

        MenuItem {
            text: qsTr("Open in New Window")
            onTriggered: root.openTabInNewWindowRequested(root.contextMenuTabId)
        }
        MenuItem {
            text: root.revealMenuLabel
            onTriggered: root.revealTabInFileManagerRequested(root.contextMenuTabId)
        }
        MenuSeparator {}
        MenuItem {
            text: qsTr("Close Tab")
            onTriggered: root.tabCloseRequested(root.contextMenuTabId)
        }
        MenuSeparator {}
        MenuItem {
            text: qsTr("Close Other Tabs")
            enabled: root.tabs.length > 1
            onTriggered: root.closeOtherTabsRequested(root.contextMenuTabId)
        }
        MenuItem {
            text: qsTr("Close All Tabs")
            enabled: root.tabs.length > 0
            onTriggered: root.closeAllTabsRequested()
        }
    }

    Menu {
        id: plainTabContextMenu
        popupType: Popup.Native

        MenuItem {
            text: qsTr("Close Tab")
            onTriggered: root.tabCloseRequested(root.contextMenuTabId)
        }
        MenuSeparator {}
        MenuItem {
            text: qsTr("Close Other Tabs")
            enabled: root.tabs.length > 1
            onTriggered: root.closeOtherTabsRequested(root.contextMenuTabId)
        }
        MenuItem {
            text: qsTr("Close All Tabs")
            enabled: root.tabs.length > 0
            onTriggered: root.closeAllTabsRequested()
        }
    }

    function revealSelectedTab(padding = 12) {
        if (root.dragActive || root.dragPressedTabId > 0)
            return
        const viewportW = tabFlickable.width
        const contentW = tabRow.width
        if (viewportW <= 0 || contentW <= viewportW) {
            tabFlickable.contentX = 0
            return
        }

        let targetX = 0
        let targetW = homeButton.width
        if (!isHomeSelected && selectedTabId > 0) {
            for (let i = 0; i < tabRepeater.count; ++i) {
                const item = tabRepeater.itemAt(i)
                if (item && !item.closing && item.tabId === selectedTabId) {
                    targetX = item.x
                    targetW = item.width
                    break
                }
            }
        }

        const maxScroll = Math.max(0, contentW - viewportW)
        if (targetX < tabFlickable.contentX) {
            tabFlickable.contentX = Math.max(0, targetX - padding)
        } else if (targetX + targetW > tabFlickable.contentX + viewportW) {
            tabFlickable.contentX = Math.min(maxScroll, targetX + targetW - viewportW + padding)
        }
    }

    onSelectedTabIdChanged: {
        if (!isHomeSelected && activePreviewTabId > 0 && selectedTabId === activePreviewTabId)
            hoverPreviewDismissRequested(true, false)
        Qt.callLater(revealSelectedTab)
    }
    onIsHomeSelectedChanged: {
        hoverPreviewDismissRequested(true, false)
        Qt.callLater(revealSelectedTab)
    }
    onTabsChanged: {
        syncTabModel()
        Qt.callLater(revealSelectedTab)
    }

    // Empty bar space behaves like the title bar it replaces.
    WindowDragArea {
        anchors.fill: parent
        z: -1
        enabled: root.titleBar !== null
        titleBar: root.titleBar
    }

    Row {
        id: navigationControls
        anchors.left: parent.left
        anchors.leftMargin: Math.max(10, root.leadingInset)
        y: tabRow.y
        z: 1

        // Collapses (width + fade) while the left sidebar is open and hosts its own toggle;
        // timed to match the sidebar's open/close animation so the two crossfade.
        Item {
            id: leftSidebarToggleContainer
            property bool animateReveal: false
            property real revealProgress: root.showLeftSidebarToggle ? 1.0 : 0.0
            readonly property real fullWidth: leftSidebarToggle.implicitWidth + 6

            width: Math.round(fullWidth * revealProgress)
            height: leftSidebarToggle.implicitHeight
            visible: revealProgress > 0.005
            clip: revealProgress < 0.995

            Component.onCompleted: Qt.callLater(function() { animateReveal = true })

            Behavior on revealProgress {
                enabled: leftSidebarToggleContainer.animateReveal
                NumberAnimation {
                    duration: 260
                    easing.type: Easing.OutCubic
                }
            }

            SidebarToggleButton {
                id: leftSidebarToggle
                x: Math.round(-(1.0 - leftSidebarToggleContainer.revealProgress) * 10)
                opacity: Math.max(0.0, Math.min(1.0, (leftSidebarToggleContainer.revealProgress - 0.12) / 0.88))
                scale: 0.92 + 0.08 * leftSidebarToggleContainer.revealProgress
                transformOrigin: Item.Left
                action: root.sidebarAction
                tooltipHost: root.editorHost
                tooltipSource: "tab"
                tooltipAllowed: !root.dragActive && !root.anyContextMenuOpen
                    && root.showLeftSidebarToggle && leftSidebarToggleContainer.revealProgress > 0.95
            }
        }

        // Collapses (width + fade) when the Space switcher moves into the left sidebar footer,
        // timed to match the sidebar's open/close animation.
        Item {
            id: spaceSwitcherContainer
            property bool animateReveal: false
            property real revealProgress: root.showSpaceSwitcher ? 1.0 : 0.0

            width: Math.round(spaceSwitcherButton.implicitWidth * revealProgress)
            height: spaceSwitcherButton.implicitHeight
            visible: revealProgress > 0.005
            clip: revealProgress < 0.995

            Component.onCompleted: Qt.callLater(function() { animateReveal = true })

            Behavior on revealProgress {
                enabled: spaceSwitcherContainer.animateReveal
                NumberAnimation {
                    duration: 260
                    easing.type: Easing.OutCubic
                }
            }

            SpaceSwitcherButton {
                id: spaceSwitcherButton
                x: Math.round(-(1.0 - spaceSwitcherContainer.revealProgress) * 10)
                width: implicitWidth
                opacity: Math.max(0.0, Math.min(1.0, (spaceSwitcherContainer.revealProgress - 0.12) / 0.88))
                tooltipHost: root.editorHost
                tooltipAllowed: !root.dragActive && !root.anyContextMenuOpen
                    && root.showSpaceSwitcher && spaceSwitcherContainer.revealProgress > 0.95
                menuOpen: root.spaceSwitcherOpen
                compact: root.width < 460
                maxLabelWidth: Math.max(72, Math.min(148, root.width * 0.22))
                spaceName: root.spaceName
                iconKind: root.spaceIconKind
                iconValue: root.spaceIconValue
                onToggleRequested: {
                    root.hoverPreviewDismissRequested(true, false)
                    root.spaceSwitcherToggleRequested()
                }
            }
        }

        Item {
            id: navigationHistoryContainer
            property bool animateReveal: false
            property real revealProgress: root.hasNavigationHistory ? 1.0 : 0.0
            readonly property real fullWidth: 6 + navigationHistoryRow.implicitWidth

            width: Math.round(fullWidth * revealProgress)
            height: tabRow.height
            visible: revealProgress > 0.005
            clip: revealProgress < 0.995

            Component.onCompleted: Qt.callLater(function() { animateReveal = true })

            Behavior on revealProgress {
                enabled: navigationHistoryContainer.animateReveal
                NumberAnimation {
                    duration: 220
                    easing.type: Easing.OutCubic
                }
            }

            Row {
                id: navigationHistoryRow
                x: Math.round(6 - (1.0 - navigationHistoryContainer.revealProgress) * 10)
                anchors.verticalCenter: parent.verticalCenter
                enabled: root.hasNavigationHistory
                opacity: Math.max(0.0, Math.min(1.0, (navigationHistoryContainer.revealProgress - 0.12) / 0.88))
                scale: 0.92 + 0.08 * navigationHistoryContainer.revealProgress
                transformOrigin: Item.Left

                NavigationButton {
                    id: backButton
                    action: root.backAction
                    entries: root.backHistory
                    tooltipHost: root.editorHost
                    tooltipAllowed: !root.dragActive && !root.anyContextMenuOpen
                        && root.hasNavigationHistory && navigationHistoryContainer.revealProgress > 0.95
                    onHistoryEntryRequested: index => root.historyEntryRequested(false, index)
                    onHistoryOpenChanged: if (historyOpen) root.hoverPreviewDismissRequested(true, false)
                }

                NavigationButton {
                    id: forwardButton
                    forward: true
                    action: root.forwardAction
                    entries: root.forwardHistory
                    tooltipHost: root.editorHost
                    tooltipAllowed: !root.dragActive && !root.anyContextMenuOpen
                        && root.hasNavigationHistory && navigationHistoryContainer.revealProgress > 0.95
                    onHistoryEntryRequested: index => root.historyEntryRequested(true, index)
                    onHistoryOpenChanged: if (historyOpen) root.hoverPreviewDismissRequested(true, false)
                }
            }
        }
    }

    // Mirrors leftSidebarToggleContainer for the right sidebar; its width includes the
    // gap to the tabs so the tab strip eases over as it collapses.
    Item {
        id: trailingControls
        property bool animateReveal: false
        property real revealProgress: root.showRightSidebarToggle ? 1.0 : 0.0
        readonly property real fullWidth: rightSidebarToggle.implicitWidth + 4

        anchors.right: parent.right
        anchors.rightMargin: 10
        y: tabRow.y
        z: 1
        width: Math.round(fullWidth * revealProgress)
        height: rightSidebarToggle.implicitHeight
        visible: revealProgress > 0.005
        clip: revealProgress < 0.995

        Component.onCompleted: Qt.callLater(function() { animateReveal = true })

        Behavior on revealProgress {
            enabled: trailingControls.animateReveal
            NumberAnimation {
                duration: 260
                easing.type: Easing.OutCubic
            }
        }

        SidebarToggleButton {
            id: rightSidebarToggle
            rightSide: true
            x: trailingControls.width - width + Math.round((1.0 - trailingControls.revealProgress) * 10)
            opacity: Math.max(0.0, Math.min(1.0, (trailingControls.revealProgress - 0.12) / 0.88))
            scale: 0.92 + 0.08 * trailingControls.revealProgress
            transformOrigin: Item.Right
            action: root.rightSidebarAction
            tooltipHost: root.editorHost
            tooltipSource: "tab"
            tooltipAllowed: !root.dragActive && !root.anyContextMenuOpen
                && root.showRightSidebarToggle && trailingControls.revealProgress > 0.95
        }
    }

    Item {
        id: tabEdgeFadeMask
        anchors.fill: tabFlickable
        visible: false
        layer.enabled: tabFlickable.layer.enabled

        Rectangle {
            id: tabEdgeFadeGradient
            readonly property real fadeFraction: width > 0
                ? Math.min(0.5, tabFlickable.edgeFadeWidth / width) : 0
            anchors.fill: parent
            gradient: Gradient {
                orientation: Gradient.Horizontal
                GradientStop { position: 0; color: Qt.rgba(0, 0, 0, 1 - tabFlickable.leadingFade) }
                GradientStop { position: tabEdgeFadeGradient.fadeFraction; color: "black" }
                GradientStop { position: 1 - tabEdgeFadeGradient.fadeFraction; color: "black" }
                GradientStop { position: 1; color: Qt.rgba(0, 0, 0, 1 - tabFlickable.trailingFade) }
            }
        }
    }

    Flickable {
        id: tabFlickable
        property real lastContentX: 0
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.bottom: parent.bottom
        anchors.leftMargin: navigationControls.anchors.leftMargin + 6 + navigationControls.width
        anchors.rightMargin: 10 + trailingControls.width
        anchors.topMargin: 0
        anchors.bottomMargin: 0
        clip: true
        interactive: !root.dragActive && root.dragPressedTabId === 0
        flickableDirection: Flickable.HorizontalFlick
        // Soft-fade the edges where tabs scroll out of view instead of a hard clip.
        // Each side ramps in with scroll distance, so a strip at rest at its edge stays crisp.
        readonly property real edgeFadeWidth: 28
        readonly property real maxContentX: Math.max(0, contentWidth - width)
        readonly property real leadingFade: Math.max(0, Math.min(1, contentX / edgeFadeWidth))
        readonly property real trailingFade: Math.max(0, Math.min(1, (maxContentX - contentX) / edgeFadeWidth))
        layer.enabled: maxContentX > 0 && GraphicsInfo.api !== GraphicsInfo.Software
        layer.effect: MultiEffect {
            autoPaddingEnabled: false
            maskEnabled: true
            maskSource: tabEdgeFadeMask
            maskThresholdMin: 0.5
            maskSpreadAtMin: 1
        }
        boundsBehavior: Flickable.StopAtBounds
        contentWidth: Math.max(width, tabRow.width)
        contentHeight: height

        onContentXChanged: {
            if (Math.abs(contentX - lastContentX) > 0.5) {
                lastContentX = contentX
                root.hoverPreviewDismissRequested(false, true)
            }
        }
        // Track the selected tab at the viewport edge as its width animates.
        onWidthChanged: Qt.callLater(root.revealSelectedTab, 0)

        WheelHandler {
            acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
            onWheel: function(event) {
                const maxScroll = Math.max(0, tabFlickable.contentWidth - tabFlickable.width)
                if (maxScroll <= 0)
                    return
                const delta = event.pixelDelta.x !== 0
                    ? event.pixelDelta.x
                    : (event.pixelDelta.y !== 0
                        ? event.pixelDelta.y
                        : (event.angleDelta.x !== 0 ? event.angleDelta.x : event.angleDelta.y) * 0.4)
                tabFlickable.contentX = Math.max(0, Math.min(maxScroll, tabFlickable.contentX - delta))
                event.accepted = true
            }
        }

        // The Flickable takes presses in the strip, so it needs its own drag area behind the tabs.
        WindowDragArea {
            width: tabFlickable.contentWidth
            height: tabFlickable.height
            z: -1
            enabled: root.titleBar !== null
            titleBar: root.titleBar
        }

        Row {
            id: tabRow
            x: Math.max(0, (tabFlickable.width - tabRow.width) / 2)
            // Centered in the bar: 40 points tall normally, 52 beside a tall title bar.
            y: Math.floor((root.height - height) / 2)
            height: 29
            spacing: 0

            // Permanent Home tab button (matches AppKit's house.fill Home button).
            Item {
                id: homeButton
                width: 36
                height: 29
                anchors.verticalCenter: parent.verticalCenter

                readonly property bool hovered: homeMouse.containsMouse
                readonly property bool pressed: homeMouse.containsPress
                readonly property real bgAlpha: root.tabBackgroundAlpha(root.isHomeSelected, hovered, pressed)

                Accessible.role: Accessible.PageTab
                Accessible.name: qsTr("Home")
                Accessible.selected: root.isHomeSelected

                MouseArea {
                    id: homeMouse
                    x: 0
                    width: 34
                    height: parent.height
                    hoverEnabled: true
                    cursorShape: root.dragActive ? Qt.ClosedHandCursor : Qt.PointingHandCursor
                    onClicked: {
                        root.hoverPreviewDismissRequested(true, false)
                        root.homeSelected()
                    }
                }

                Item {
                    id: homeContent
                    x: 0
                    width: 34
                    height: parent.height
                    scale: homeButton.pressed ? 0.94 : 1.0

                    Behavior on scale {
                        NumberAnimation {
                            duration: 120
                            easing.type: Easing.OutCubic
                        }
                    }

                    Rectangle {
                        anchors.fill: parent
                        radius: height / 2
                        color: Qt.alpha(root.isHomeSelected ? selectionColors.accent : root.palette.windowText,
                                        homeButton.bgAlpha)
                        border.width: root.isHomeSelected ? 1 : 0
                        border.color: selectionColors.border

                        Behavior on color {
                            ColorAnimation {
                                duration: 150
                                easing.type: Easing.OutCubic
                            }
                        }
                    }

                    Canvas {
                        id: homeGlyph
                        anchors.centerIn: parent
                        width: 14
                        height: 14
                        readonly property color glyphColor: root.isHomeSelected
                            ? root.palette.windowText
                            : Qt.alpha(root.palette.windowText, 0.65)
                        onGlyphColorChanged: requestPaint()
                        onPaint: {
                            const ctx = getContext("2d")
                            ctx.clearRect(0, 0, width, height)
                            ctx.fillStyle = glyphColor
                            ctx.strokeStyle = glyphColor
                            ctx.lineJoin = "round"
                            ctx.lineCap = "round"

                            // House silhouette (roof + body with door cutout).
                            ctx.beginPath()
                            ctx.moveTo(7, 1.8)
                            ctx.lineTo(12.6, 6.8)
                            ctx.lineTo(11.1, 6.8)
                            ctx.lineTo(11.1, 12.2)
                            ctx.lineTo(8.3, 12.2)
                            ctx.lineTo(8.3, 8.8)
                            ctx.lineTo(5.7, 8.8)
                            ctx.lineTo(5.7, 12.2)
                            ctx.lineTo(2.9, 12.2)
                            ctx.lineTo(2.9, 6.8)
                            ctx.lineTo(1.4, 6.8)
                            ctx.closePath()
                            ctx.fill()
                        }
                    }
                }

                ButtonTooltip {
                    anchorItem: homeMouse
                    hoverHost: root.editorHost
                    hoverSource: "tab"
                    hoverKey: "button:home"
                    hovered: homeMouse.visible && homeMouse.containsMouse && !homeMouse.pressed
                             && !root.dragActive && !root.anyContextMenuOpen && !tabFlickable.moving
                    text: qsTr("Home")
                }
            }

            Repeater {
                id: tabRepeater
                model: tabModel

                Item {
                    id: tabPill
                    required property int index
                    required property int tabId
                    required property string kind
                    required property string title
                    required property string baseName
                    required property string visibleExtension
                    required property string displayTitle
                    required property string fileUrl
                    required property bool modified
                    required property bool closing
                    required property bool animateEnter

                    readonly property string tabKind: kind
                    readonly property string tabTitle: title
                    readonly property string tabBaseName: baseName
                    readonly property string tabVisibleExtension: visibleExtension
                    readonly property string tabDisplayTitle: displayTitle
                    readonly property string tabFileUrl: fileUrl
                    readonly property bool tabModified: modified
                    readonly property bool selected: !closing && !root.isHomeSelected && root.selectedTabId === tabId
                    readonly property bool isDragged: !closing && root.dragActive && root.dragTabId === tabId
                    readonly property bool contextMenuOpen:
                        !closing
                        && (fileTabContextMenu.visible || plainTabContextMenu.visible)
                        && root.contextMenuTabId === tabId
                    readonly property bool hovered: !closing && (isDragged || (!root.dragActive && (tabMouse.containsMouse || closeMouse.containsMouse)))
                    readonly property bool pressed: !closing && !isDragged && tabMouse.containsPress
                    readonly property bool showCloseButton: hovered || (selected && !tabModified)
                    readonly property real bgAlpha: isDragged
                        ? (selected ? Math.min(1.0, AppearanceSettings.selectedBackgroundOpacity + 0.06) : 0.12)
                        : root.tabBackgroundAlpha(selected, hovered, pressed)
                    readonly property real targetWidth: Math.min(220, Math.max(90, Math.ceil(titleMetrics.advanceWidth(tabDisplayTitle)) + 44))
                    readonly property real mouseAreaX: Math.round((width - targetWidth) / 2)

                    property real slotProgress: animateEnter ? 0.0 : 1.0
                    property real animatedShiftX: root.reorderShiftForTab(tabId)
                    property real settleOffsetX: 0
                    readonly property real visualOffsetX: isDragged
                        ? (root.dragVisualX - x)
                        : (animatedShiftX + settleOffsetX)

                    function startSettle(offset) {
                        settleAnim.stop()
                        settleOffsetX = offset
                        settleAnim.start()
                    }

                    function clearSettle() {
                        settleAnim.stop()
                        settleOffsetX = 0
                    }

                    Behavior on animatedShiftX {
                        enabled: root.dragAnimationsEnabled && !tabPill.isDragged
                        NumberAnimation {
                            duration: 160
                            easing.type: Easing.OutCubic
                        }
                    }

                    NumberAnimation {
                        id: settleAnim
                        target: tabPill
                        property: "settleOffsetX"
                        to: 0
                        duration: 150
                        easing.type: Easing.OutCubic
                    }

                    width: (targetWidth + 4) * slotProgress
                    height: 29
                    z: closing
                       ? -1
                       : (isDragged
                          ? 100
                          : (settleAnim.running
                             ? 50
                             : (selected ? 2 : (hovered ? 1 : 0))))
                    enabled: !closing
                    anchors.verticalCenter: parent.verticalCenter

                    Accessible.role: Accessible.PageTab
                    Accessible.name: tabTitle
                    Accessible.selected: selected

                    onSlotProgressChanged: {
                        if (enterAnimation.running && selected)
                            root.revealSelectedTab()
                    }

                    property bool hoverReported: false

                    function syncHoverPreview() {
                        const eligible = hovered && !closing && !selected
                            && !root.dragActive && !root.anyContextMenuOpen
                        if (eligible) {
                            hoverReported = true
                            root.tabHoverEntered({
                                tabId: tabId,
                                url: tabFileUrl,
                                kind: tabKind
                            }, tabPill)
                        } else if (hoverReported) {
                            hoverReported = false
                            root.tabHoverExited(tabId)
                        }
                    }

                    onHoveredChanged: syncHoverPreview()
                    onSelectedChanged: syncHoverPreview()
                    onTabFileUrlChanged: if (hoverReported) syncHoverPreview()
                    onTabKindChanged: if (hoverReported) syncHoverPreview()
                    Component.onDestruction: if (hoverReported) root.tabHoverExited(tabId)

                    onClosingChanged: {
                        syncHoverPreview()
                        if (closing) {
                            if (root.dragTabId === tabId || root.dragPressedTabId === tabId)
                                root.cancelDrag(false)
                            clearSettle()
                            enterAnimation.stop()
                            exitAnimation.start()
                        } else if (exitAnimation.running || slotProgress < 1.0) {
                            exitAnimation.stop()
                            enterAnimation.start()
                        }
                    }

                    Component.onCompleted: {
                        if (closing) {
                            slotProgress = 0.0
                            tabMotion.y = -10
                            tabMotion.scale = 0.86
                            tabMotion.opacity = 0.0
                            root.finishRemovingTab(tabId)
                        } else if (animateEnter) {
                            enterAnimation.start()
                        }
                    }

                    ParallelAnimation {
                        id: enterAnimation
                        NumberAnimation {
                            target: tabPill
                            property: "slotProgress"
                            to: 1.0
                            duration: 210
                            easing.type: Easing.OutCubic
                        }
                        NumberAnimation {
                            target: tabMotion
                            property: "y"
                            to: 0
                            duration: 210
                            easing.type: Easing.OutCubic
                        }
                        NumberAnimation {
                            target: tabMotion
                            property: "scale"
                            to: 1.0
                            duration: 210
                            easing.type: Easing.OutCubic
                        }
                        NumberAnimation {
                            target: tabMotion
                            property: "opacity"
                            to: 1.0
                            duration: 180
                            easing.type: Easing.OutCubic
                        }
                        onFinished: {
                            if (tabPill.selected)
                                root.revealSelectedTab()
                        }
                    }

                    ParallelAnimation {
                        id: exitAnimation
                        NumberAnimation {
                            target: tabPill
                            property: "slotProgress"
                            to: 0.0
                            duration: 190
                            easing.type: Easing.OutCubic
                        }
                        NumberAnimation {
                            target: tabMotion
                            property: "y"
                            to: -10
                            duration: 180
                            easing.type: Easing.OutCubic
                        }
                        NumberAnimation {
                            target: tabMotion
                            property: "scale"
                            to: 0.86
                            duration: 180
                            easing.type: Easing.OutCubic
                        }
                        NumberAnimation {
                            target: tabMotion
                            property: "opacity"
                            to: 0.0
                            duration: 150
                            easing.type: Easing.OutCubic
                        }
                        onFinished: root.finishRemovingTab(tabPill.tabId)
                    }

                    ContextMenu.onRequested: function(position) {
                        if (!tabPill.closing && !root.dragActive)
                            root.openTabContextMenu(tabPill, tabPill.tabId, tabPill.tabFileUrl, position)
                    }

                    FontMetrics {
                        id: titleMetrics
                        font: tabTitleLabel.font
                    }

                    // Main click / drag-to-reorder / middle-click / context-menu area. Right-click and
                    // macOS Ctrl+click open the menu here directly: tab content (e.g. the canvas or
                    // editor) extends under the translucent tab bar and would otherwise accept the
                    // press, which stops Qt from synthesizing the ContextMenu event above.
                    MouseArea {
                        id: tabMouse
                        x: tabPill.mouseAreaX
                        width: tabPill.targetWidth
                        height: parent.height
                        enabled: !tabPill.closing
                        hoverEnabled: true
                        preventStealing: true
                        acceptedButtons: Qt.LeftButton | Qt.MiddleButton | Qt.RightButton
                        cursorShape: root.dragActive ? Qt.ClosedHandCursor : Qt.PointingHandCursor
                        onPressed: function(mouse) {
                            if (mouse.button === Qt.RightButton
                                    || (Qt.platform.os === "osx" && mouse.button === Qt.LeftButton
                                        && (mouse.modifiers & Qt.MetaModifier))) {
                                mouse.accepted = true
                                if (!root.dragActive)
                                    root.openTabContextMenu(tabPill, tabPill.tabId, tabPill.tabFileUrl,
                                                            Qt.point(tabMouse.x + mouse.x, tabMouse.y + mouse.y))
                                return
                            }
                            if (mouse.button === Qt.LeftButton)
                                root.beginTabPress(tabPill, mouse)
                        }
                        onPositionChanged: function(mouse) {
                            if (pressed && (mouse.buttons & Qt.LeftButton))
                                root.handleTabPressMove(tabPill, mouse)
                        }
                        onReleased: function(mouse) {
                            if (mouse.button === Qt.LeftButton) {
                                if (root.dragActive)
                                    root.handleTabPressMove(tabPill, mouse)
                                root.finishTabPress()
                            }
                        }
                        onCanceled: {
                            if (root.dragTabId === tabPill.tabId || root.dragPressedTabId === tabPill.tabId)
                                root.cancelDrag(true)
                        }
                        onClicked: function(mouse) {
                            if (mouse.button === Qt.MiddleButton) {
                                root.hoverPreviewDismissRequested(true, false)
                                root.tabCloseRequested(tabPill.tabId)
                            }
                        }
                    }

                    Item {
                        id: tabMotion
                        x: tabPill.mouseAreaX + tabPill.visualOffsetX
                        y: tabPill.animateEnter ? -10 : 0
                        visible: !tabPill.isDragged || !root.dragOutsideBar
                        transform: Translate { y: tabPill.isDragged ? root.dragVisualY : 0 }
                        width: tabPill.targetWidth
                        height: parent.height
                        scale: tabPill.animateEnter ? 0.86 : 1.0
                        opacity: tabPill.animateEnter ? 0.0 : 1.0
                        transformOrigin: Item.Center

                        Item {
                            id: tabContent
                            anchors.fill: parent
                            scale: tabPill.pressed ? 0.97 : 1.0

                        Behavior on scale {
                            NumberAnimation {
                                duration: 120
                                easing.type: Easing.OutCubic
                            }
                        }

                        Rectangle {
                            anchors.fill: parent
                            radius: height / 2
                            color: Qt.alpha(tabPill.selected ? selectionColors.accent : root.palette.windowText,
                                            tabPill.bgAlpha)
                            border.width: tabPill.contextMenuOpen ? 1.5 : ((tabPill.selected || tabPill.isDragged) ? 1 : 0)
                            border.color: tabPill.contextMenuOpen
                                          ? root.palette.highlight
                                          : (tabPill.isDragged ? Qt.alpha(root.palette.windowText, 0.22)
                                                              : selectionColors.border)

                            Behavior on color {
                                ColorAnimation {
                                    duration: 150
                                    easing.type: Easing.OutCubic
                                }
                            }
                        }

                        // Left slot: close button / unsaved indicator / document icon.
                        Item {
                            id: leadingSlot
                            x: 7
                            width: 18
                            height: 18
                            anchors.verticalCenter: parent.verticalCenter

                            // Unsaved changes dot (shown when modified and close button is hidden).
                            Rectangle {
                                anchors.centerIn: parent
                                width: 6
                                height: 6
                                radius: 3
                                visible: tabPill.tabModified && !tabPill.showCloseButton
                                color: "#f59e0b"
                            }

                            // Subtle tab type icon (shown when unselected, clean, and not hovered).
                            FileKindIcon {
                                anchors.centerIn: parent
                                kind: tabPill.tabKind
                                foreground: root.palette.windowText
                                visible: !tabPill.showCloseButton && !tabPill.tabModified
                            }

                            // Close button.
                            Rectangle {
                                anchors.fill: parent
                                radius: width / 2
                                visible: tabPill.showCloseButton
                                color: Qt.alpha(root.palette.windowText,
                                                root.tabBackgroundAlpha(false, closeMouse.containsMouse, closeMouse.containsPress))

                                Behavior on color {
                                    ColorAnimation {
                                        duration: 140
                                        easing.type: Easing.OutCubic
                                    }
                                }

                                Canvas {
                                    anchors.centerIn: parent
                                    width: 8
                                    height: 8
                                    readonly property color xColor: closeMouse.containsMouse
                                        ? root.palette.windowText
                                        : Qt.alpha(root.palette.windowText, 0.65)
                                    onXColorChanged: requestPaint()
                                    onVisibleChanged: if (visible) requestPaint()
                                    onPaint: {
                                        const ctx = getContext("2d")
                                        ctx.clearRect(0, 0, width, height)
                                        ctx.strokeStyle = xColor
                                        ctx.lineWidth = 1.4
                                        ctx.lineCap = "round"
                                        ctx.beginPath()
                                        ctx.moveTo(1.2, 1.2)
                                        ctx.lineTo(6.8, 6.8)
                                        ctx.moveTo(6.8, 1.2)
                                        ctx.lineTo(1.2, 6.8)
                                        ctx.stroke()
                                    }
                                }

                                MouseArea {
                                    id: closeMouse
                                    anchors.fill: parent
                                    enabled: !tabPill.closing && !root.dragActive
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: function(mouse) {
                                        mouse.accepted = true
                                        root.hoverPreviewDismissRequested(true, false)
                                        root.tabCloseRequested(tabPill.tabId)
                                    }
                                }
                            }
                        }

                        FileDisplayNameLabel {
                            id: tabTitleLabel
                            anchors.left: leadingSlot.right
                            anchors.leftMargin: 4
                            anchors.right: parent.right
                            anchors.rightMargin: 10
                            anchors.verticalCenter: parent.verticalCenter
                            baseName: tabPill.tabBaseName
                            visibleExtension: tabPill.tabVisibleExtension
                            elideMode: Text.ElideMiddle
                            font.pixelSize: 12
                            slideActive: !tabPill.closing && !root.dragActive
                                         && !tabPill.pressed && !root.anyContextMenuOpen
                                         && !tabFlickable.moving
                                         && tabMouse.containsMouse && !closeMouse.containsMouse
                            baseColor: tabPill.selected
                                       ? root.palette.windowText
                                       : Qt.alpha(root.palette.windowText, 0.7)
                            extensionColor: Qt.alpha(root.palette.windowText, 0.42)
                        }
                        }
                    }
                }
            }

            // Add Tab (+) button.
            Item {
                id: addTabButton
                width: 32
                height: 29
                anchors.verticalCenter: parent.verticalCenter

                readonly property bool hovered: addMouse.containsMouse
                readonly property bool pressed: addMouse.containsPress

                Accessible.role: Accessible.Button
                Accessible.name: qsTr("New Tab")

                MouseArea {
                    id: addMouse
                    x: 2
                    width: 30
                    height: parent.height
                    hoverEnabled: true
                    cursorShape: root.dragActive ? Qt.ClosedHandCursor : Qt.PointingHandCursor
                    onClicked: {
                        root.hoverPreviewDismissRequested(true, false)
                        root.newTabRequested()
                    }
                }

                Item {
                    id: addContent
                    x: 2
                    width: 30
                    height: parent.height
                    scale: addTabButton.pressed ? 0.94 : 1.0

                    Behavior on scale {
                        NumberAnimation {
                            duration: 120
                            easing.type: Easing.OutCubic
                        }
                    }

                    Rectangle {
                        anchors.fill: parent
                        radius: height / 2
                        color: Qt.alpha(root.palette.windowText,
                                        root.tabBackgroundAlpha(false, addTabButton.hovered, addTabButton.pressed))

                        Behavior on color {
                            ColorAnimation {
                                duration: 150
                                easing.type: Easing.OutCubic
                            }
                        }
                    }

                    Rectangle {
                        anchors.centerIn: parent
                        width: 11
                        height: 1.5
                        radius: 0.75
                        color: Qt.alpha(root.palette.windowText, addTabButton.hovered ? 0.9 : 0.65)
                    }

                    Rectangle {
                        anchors.centerIn: parent
                        width: 1.5
                        height: 11
                        radius: 0.75
                        color: Qt.alpha(root.palette.windowText, addTabButton.hovered ? 0.9 : 0.65)
                    }
                }

                ButtonTooltip {
                    anchorItem: addMouse
                    hoverHost: root.editorHost
                    hoverSource: "tab"
                    hoverKey: "button:new-tab"
                    hovered: addMouse.visible && addMouse.containsMouse && !addMouse.pressed
                             && !root.dragActive && !root.anyContextMenuOpen && !tabFlickable.moving
                    text: addTabButton.Accessible.name
                    shortcut: root.newTabAction ? root.newTabAction.shortcut : null
                }
            }
        }
    }
}
