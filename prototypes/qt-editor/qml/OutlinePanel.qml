pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Controls.impl as ControlsImpl
import QtQuick.Effects
import QtQuick.Layouts
import QtQuick.Templates as T
import Notes.Editor

Pane {
    id: panel

    property var editorHost: null
    property Item dragCoordinateSpace: null
    property bool docked: false
    property bool showHeader: true
    property real contentOpacity: 1
    property var headings: []
    property string activeHeadingKey: ""
    property string noteKey: ""
    property bool sourceMode: false
    property real preferredFloatingWidth: 276

    property string searchQuery: ""
    property var collapsedKeys: ({})
    property int keyboardIndex: -1
    property var contextMenuHeading: null

    readonly property bool darkMode: AppearanceSettings.darkTheme
    readonly property bool contextMenuOpen: itemContextMenu.visible || headerContextMenu.visible

    readonly property bool hasNestedHeadings: {
        const list = headings || []
        for (let i = 0; i < list.length; ++i) {
            if (list[i] && list[i].hasChildren)
                return true
        }
        return false
    }

    readonly property bool allBranchesCollapsed: {
        const list = headings || []
        let foundBranch = false
        for (let i = 0; i < list.length; ++i) {
            const item = list[i]
            if (item && item.hasChildren) {
                foundBranch = true
                if (!collapsedKeys[item.key])
                    return false
            }
        }
        return foundBranch
    }

    function isHeadingHiddenByCollapse(outlineIndex, collapsedMap) {
        if (searchQuery.trim().length > 0)
            return false
        const list = headings || []
        const collapsed = collapsedMap || ({})
        if (outlineIndex === undefined || outlineIndex < 0 || outlineIndex >= list.length)
            return false
        let p = list[outlineIndex].parentIndex
        while (p !== undefined && p >= 0 && p < list.length) {
            if (list[p] && collapsed[list[p].key])
                return true
            p = list[p] ? list[p].parentIndex : -1
        }
        return false
    }

    readonly property var visibleHeadings: {
        const list = headings || []
        if (list.length === 0)
            return []

        const query = searchQuery.trim().toLowerCase()
        const out = []

        if (query.length > 0) {
            const directMatch = new Array(list.length)
            const include = new Array(list.length)
            for (let i = 0; i < list.length; ++i) {
                const item = list[i]
                if (!item)
                    continue
                const title = (item.title || "").toLowerCase()
                const levelTag = "h" + item.level
                if (title.indexOf(query) >= 0 || levelTag === query) {
                    directMatch[i] = true
                    include[i] = true
                    let p = item.parentIndex
                    while (p !== undefined && p >= 0 && p < list.length && !include[p]) {
                        include[p] = true
                        p = list[p] ? list[p].parentIndex : -1
                    }
                }
            }
            for (let i = 0; i < list.length; ++i) {
                if (include[i]) {
                    out.push(Object.assign({}, list[i], {
                        outlineIndex: i,
                        isContextMatch: !directMatch[i]
                    }))
                }
            }
            return out
        }

        for (let i = 0; i < list.length; ++i) {
            const item = list[i]
            if (!item)
                continue
            out.push(Object.assign({}, item, {
                outlineIndex: i,
                isContextMatch: false
            }))
        }
        return out
    }

    readonly property string effectiveActiveKey: {
        if (!activeHeadingKey || visibleHeadings.length === 0)
            return ""
        const collapsed = collapsedKeys || ({})
        // Direct hit in visible (non-collapsed) rows.
        for (let i = 0; i < visibleHeadings.length; ++i) {
            const row = visibleHeadings[i]
            if (!isHeadingHiddenByCollapse(row.outlineIndex, collapsed) && row.key === activeHeadingKey)
                return activeHeadingKey
        }
        // If active heading is inside a collapsed outline branch, highlight its nearest visible ancestor.
        const list = headings || []
        let activeIdx = -1
        for (let i = 0; i < list.length; ++i) {
            if (list[i] && list[i].key === activeHeadingKey) {
                activeIdx = i
                break
            }
        }
        if (activeIdx < 0)
            return ""
        let p = list[activeIdx].parentIndex
        while (p !== undefined && p >= 0 && p < list.length) {
            const pKey = list[p].key
            for (let i = 0; i < visibleHeadings.length; ++i) {
                const row = visibleHeadings[i]
                if (!isHeadingHiddenByCollapse(row.outlineIndex, collapsed) && row.key === pKey)
                    return pKey
            }
            p = list[p].parentIndex
        }
        return ""
    }

    signal jumpRequested(var heading)
    signal toggleSectionCollapseRequested(int headingIndex)
    signal copyTextRequested(string text)
    signal closeRequested()
    signal raised()
    signal dragStarted(bool fromDocked, real targetX, real targetY)
    signal dragMoved(real targetX, real targetY, real sceneX, real sceneY)
    signal dragFinished(bool canceled)
    signal dockRequested()
    signal undockRequested()
    signal floatingResized(real nextWidth, real nextHeight)

    padding: 0
    Keys.onEscapePressed: function(event) {
        event.accepted = true
        if (panel.searchQuery.length > 0)
            panel.searchQuery = ""
        else
            panel.closeRequested()
    }

    SelectionColors {
        id: selectionColors
        accent: panel.palette.highlight
    }

    onNoteKeyChanged: {
        collapsedKeys = ({})
        searchQuery = ""
        keyboardIndex = -1
        outlineList.contentY = 0
    }

    onHeadingsChanged: {
        // Prune stale collapsed keys that no longer exist in the document.
        const prev = collapsedKeys || ({})
        const prevKeys = Object.keys(prev)
        if (prevKeys.length > 0) {
            const valid = ({})
            const list = headings || []
            for (let i = 0; i < list.length; ++i) {
                if (list[i] && list[i].hasChildren && prev[list[i].key])
                    valid[list[i].key] = true
            }
            if (Object.keys(valid).length !== prevKeys.length)
                collapsedKeys = valid
        }
        if (keyboardIndex >= visibleHeadings.length)
            keyboardIndex = visibleHeadings.length - 1
    }

    onSearchQueryChanged: {
        if (searchField.text !== searchQuery)
            searchField.text = searchQuery
        keyboardIndex = searchQuery.trim().length > 0 && visibleHeadings.length > 0 ? 0 : -1
    }

    onEffectiveActiveKeyChanged: {
        if (visible && effectiveActiveKey.length > 0 && !listHoverHandler.hovered && !outlineList.moving)
            Qt.callLater(ensureActiveHeadingVisible)
    }

    function focusSearch() {
        searchField.forceActiveFocus()
        searchField.selectAll()
    }

    function ensureActiveHeadingVisible() {
        if (!visible || !effectiveActiveKey || outlineList.count === 0)
            return
        for (let i = 0; i < visibleHeadings.length; ++i) {
            if (visibleHeadings[i].key === effectiveActiveKey) {
                outlineList.positionViewAtIndex(i, ListView.Contain)
                return
            }
        }
    }

    function toggleBranchCollapse(key) {
        if (!key)
            return
        const next = Object.assign({}, collapsedKeys)
        if (next[key])
            delete next[key]
        else
            next[key] = true
        collapsedKeys = next
    }

    function toggleAllBranches() {
        if (allBranchesCollapsed) {
            collapsedKeys = ({})
            return
        }
        const next = ({})
        const list = headings || []
        for (let i = 0; i < list.length; ++i) {
            const item = list[i]
            if (item && item.hasChildren)
                next[item.key] = true
        }
        collapsedKeys = next
    }

    function moveKeyboardSelection(delta) {
        const count = visibleHeadings.length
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
            if (!isHeadingHiddenByCollapse(visibleHeadings[idx].outlineIndex, collapsedKeys)) {
                keyboardIndex = idx
                outlineList.positionViewAtIndex(idx, ListView.Contain)
                return
            }
        }
    }

    function activateKeyboardSelection() {
        if (visibleHeadings.length === 0)
            return
        const idx = keyboardIndex >= 0 && keyboardIndex < visibleHeadings.length ? keyboardIndex : 0
        const item = visibleHeadings[idx]
        if (item)
            jumpRequested(item)
    }

    function openContextMenu(anchorItem, item, position) {
        if (!item)
            return
        contextMenuHeading = item
        if (position)
            itemContextMenu.popup(anchorItem, position.x, position.y)
        else
            itemContextMenu.popup(anchorItem, 0, anchorItem.height)
    }

    Menu {
        id: itemContextMenu
        popupType: Popup.Native

        readonly property var targetItem: panel.contextMenuHeading
        readonly property bool canToggleEditorSection: !panel.sourceMode
            && targetItem !== null
            && !!targetItem.collapsible
            && targetItem.headingIndex >= 0
        readonly property bool canToggleOutlineBranch: panel.searchQuery.trim().length === 0
            && targetItem !== null
            && !!targetItem.hasChildren

        MenuItem {
            text: qsTr("Jump to Heading")
            enabled: itemContextMenu.targetItem !== null
            onTriggered: if (itemContextMenu.targetItem) panel.jumpRequested(itemContextMenu.targetItem)
        }

        MenuItem {
            text: (itemContextMenu.targetItem && itemContextMenu.targetItem.sectionCollapsed)
                ? qsTr("Expand Section in Editor")
                : qsTr("Collapse Section in Editor")
            visible: itemContextMenu.canToggleEditorSection
            height: visible ? implicitHeight : 0
            onTriggered: {
                if (itemContextMenu.targetItem && itemContextMenu.targetItem.headingIndex >= 0)
                    panel.toggleSectionCollapseRequested(itemContextMenu.targetItem.headingIndex)
            }
        }

        MenuItem {
            text: (itemContextMenu.targetItem && !!panel.collapsedKeys[itemContextMenu.targetItem.key])
                ? qsTr("Expand Subheadings")
                : qsTr("Collapse Subheadings")
            visible: itemContextMenu.canToggleOutlineBranch
            height: visible ? implicitHeight : 0
            onTriggered: {
                if (itemContextMenu.targetItem)
                    panel.toggleBranchCollapse(itemContextMenu.targetItem.key)
            }
        }

        MenuSeparator {}

        MenuItem {
            text: qsTr("Copy Heading Text")
            enabled: itemContextMenu.targetItem !== null && !!(itemContextMenu.targetItem.title && itemContextMenu.targetItem.title.length > 0)
            onTriggered: {
                if (itemContextMenu.targetItem && itemContextMenu.targetItem.title)
                    panel.copyTextRequested(itemContextMenu.targetItem.title)
            }
        }

        MenuItem {
            text: qsTr("Copy Markdown Heading")
            enabled: itemContextMenu.targetItem !== null && !!(itemContextMenu.targetItem.rawMarkdown && itemContextMenu.targetItem.rawMarkdown.length > 0)
            onTriggered: {
                if (itemContextMenu.targetItem && itemContextMenu.targetItem.rawMarkdown)
                    panel.copyTextRequested(itemContextMenu.targetItem.rawMarkdown)
            }
        }
    }

    Menu {
        id: headerContextMenu
        popupType: Popup.Native

        MenuItem {
            text: panel.docked ? qsTr("Float Panel") : qsTr("Dock to Right Sidebar")
            onTriggered: {
                if (panel.docked)
                    panel.undockRequested()
                else
                    panel.dockRequested()
            }
        }
        MenuSeparator {}
        MenuItem {
            text: qsTr("Close Outline")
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
                    property bool startedDocked: false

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
                        startedDocked = panel.docked
                        dragActive = false
                        if (startedDocked) {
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
                            if (startedDocked) {
                                if (pressScene.x - cur.x < 20)
                                    return
                            } else {
                                if (Math.hypot(cur.x - pressScene.x, cur.y - pressScene.y) < 5)
                                    return
                            }
                            dragActive = true
                            panel.dragStarted(startedDocked, cur.x - grabOffsetX, cur.y - grabOffsetY)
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
                    anchors.leftMargin: 12
                    anchors.rightMargin: 8
                    spacing: 6

                    Label {
                        text: qsTr("Outline")
                        textFormat: Text.PlainText
                        font.pixelSize: 13
                        font.weight: Font.DemiBold
                        color: panel.palette.windowText
                        Layout.alignment: Qt.AlignVCenter
                    }

                    Text {
                        visible: panel.headings.length > 0
                        text: String(panel.headings.length)
                        textFormat: Text.PlainText
                        font.pixelSize: 11
                        color: Qt.alpha(panel.palette.windowText, 0.45)
                        Layout.alignment: Qt.AlignVCenter
                    }

                    Item { Layout.fillWidth: true }

                    // Collapse / Expand all nested outline branches button.
                    ToolButton {
                        id: foldAllButton
                        visible: panel.hasNestedHeadings && panel.searchQuery.trim().length === 0
                        implicitWidth: 26
                        implicitHeight: 26
                        padding: 0
                        hoverEnabled: true
                        focusPolicy: Qt.TabFocus
                        Accessible.name: panel.allBranchesCollapsed
                            ? qsTr("Expand All Subheadings")
                            : qsTr("Collapse All Subheadings")
                        onClicked: panel.toggleAllBranches()

                        HoverHandler {
                            cursorShape: Qt.PointingHandCursor
                        }

                        ButtonTooltip {
                            anchorItem: foldAllButton
                            hoverHost: panel.editorHost
                            hoverSource: "tab"
                            hoverKey: "button:outline-fold-all"
                            hovered: foldAllButton.visible && foldAllButton.hovered && !foldAllButton.down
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
                                source: panel.allBranchesCollapsed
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
                        Accessible.name: qsTr("Hide Outline Panel")
                        onClicked: panel.closeRequested()

                        HoverHandler {
                            cursorShape: Qt.PointingHandCursor
                        }

                        ButtonTooltip {
                            anchorItem: closePanelButton
                            hoverHost: panel.editorHost
                            hoverSource: "tab"
                            hoverKey: "button:outline-close"
                            hovered: closePanelButton.visible && closePanelButton.hovered && !closePanelButton.down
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

            // Compact Filter Bar (shown when document has headings).
            Item {
                visible: panel.headings.length > 0
                Layout.fillWidth: true
                Layout.preferredHeight: 36

                T.TextField {
                    id: searchField
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.top: parent.top
                    anchors.leftMargin: 10
                    anchors.rightMargin: 10
                    height: 28
                    onTextEdited: panel.searchQuery = text
                    placeholderText: qsTr("Filter headings…")
                    font.pixelSize: 12
                    selectByMouse: true
                    leftPadding: 26
                    rightPadding: clearSearchButton.visible ? 24 : 8
                    topPadding: 3
                    bottomPadding: 3
                    verticalAlignment: TextInput.AlignVCenter
                    color: panel.palette.text
                    selectionColor: panel.palette.highlight
                    selectedTextColor: panel.palette.highlightedText
                    placeholderTextColor: Qt.alpha(panel.palette.text, 0.45)

                    Text {
                        visible: searchField.text.length === 0 && !searchField.preeditText
                        anchors.fill: parent
                        anchors.leftMargin: searchField.leftPadding
                        anchors.rightMargin: searchField.rightPadding
                        text: searchField.placeholderText
                        font: searchField.font
                        color: searchField.placeholderTextColor
                        verticalAlignment: Text.AlignVCenter
                        elide: Text.ElideRight
                    }

                    background: Rectangle {
                        radius: 7
                        color: Qt.alpha(panel.palette.text, panel.darkMode ? 0.08 : 0.055)
                        border.width: 1
                        border.color: searchField.activeFocus
                            ? Qt.alpha(panel.palette.highlight, 0.65)
                            : Qt.alpha(panel.palette.text, panel.darkMode ? 0.08 : 0.07)
                    }

                    // Magnifying glass glyph.
                    Canvas {
                        x: 8
                        anchors.verticalCenter: parent.verticalCenter
                        width: 12
                        height: 12
                        antialiasing: true
                        readonly property color iconColor: Qt.alpha(panel.palette.text, 0.45)
                        onIconColorChanged: requestPaint()
                        onAvailableChanged: if (available) requestPaint()
                        Component.onCompleted: requestPaint()
                        onPaint: {
                            const ctx = getContext("2d")
                            ctx.clearRect(0, 0, width, height)
                            ctx.strokeStyle = iconColor
                            ctx.lineWidth = 1.3
                            ctx.lineCap = "round"
                            ctx.beginPath()
                            ctx.arc(5.1, 5.1, 3.4, 0, Math.PI * 2)
                            ctx.moveTo(7.7, 7.7)
                            ctx.lineTo(10.6, 10.6)
                            ctx.stroke()
                        }
                    }

                    // Clear search button.
                    Rectangle {
                        id: clearSearchButton
                        visible: searchField.text.length > 0
                        anchors.right: parent.right
                        anchors.rightMargin: 5
                        anchors.verticalCenter: parent.verticalCenter
                        width: 16
                        height: 16
                        radius: 8
                        color: clearSearchMouse.containsMouse
                            ? Qt.alpha(panel.palette.text, 0.16)
                            : Qt.alpha(panel.palette.text, 0.08)

                        Canvas {
                            anchors.centerIn: parent
                            width: 7
                            height: 7
                            antialiasing: true
                            readonly property color xColor: Qt.alpha(panel.palette.text, 0.72)
                            onXColorChanged: requestPaint()
                            onAvailableChanged: if (available) requestPaint()
                            Component.onCompleted: requestPaint()
                            onPaint: {
                                const ctx = getContext("2d")
                                ctx.clearRect(0, 0, width, height)
                                ctx.strokeStyle = xColor
                                ctx.lineWidth = 1.25
                                ctx.lineCap = "round"
                                ctx.beginPath()
                                ctx.moveTo(1.3, 1.3)
                                ctx.lineTo(5.7, 5.7)
                                ctx.moveTo(5.7, 1.3)
                                ctx.lineTo(1.3, 5.7)
                                ctx.stroke()
                            }
                        }

                        MouseArea {
                            id: clearSearchMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                panel.searchQuery = ""
                                searchField.forceActiveFocus()
                            }
                        }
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
                        panel.activateKeyboardSelection()
                    }
                    Keys.onEnterPressed: function(event) {
                        event.accepted = true
                        panel.activateKeyboardSelection()
                    }
                    Keys.onEscapePressed: function(event) {
                        event.accepted = true
                        if (panel.searchQuery.length > 0)
                            panel.searchQuery = ""
                        else
                            searchField.focus = false
                    }
                }
            }

            // Hairline separator below header / filter bar.
            Rectangle {
                Layout.fillWidth: true
                Layout.preferredHeight: 1
                color: Qt.alpha(panel.palette.windowText, panel.darkMode ? 0.09 : 0.08)
            }

            // Main content area: empty states or scrollable heading tree.
            Item {
                Layout.fillWidth: true
                Layout.fillHeight: true

                HoverHandler {
                    id: listHoverHandler
                }

                // Empty state when note has no headings at all.
                Column {
                    visible: panel.headings.length === 0
                    anchors.centerIn: parent
                    width: Math.min(parent.width - 32, 220)
                    spacing: 6

                    Text {
                        width: parent.width
                        horizontalAlignment: Text.AlignHCenter
                        text: qsTr("No headings")
                        textFormat: Text.PlainText
                        font.pixelSize: 13
                        font.weight: Font.Medium
                        color: Qt.alpha(panel.palette.windowText, 0.65)
                    }

                    Text {
                        width: parent.width
                        horizontalAlignment: Text.AlignHCenter
                        wrapMode: Text.WordWrap
                        text: qsTr("Add # headings to this note to see an outline here.")
                        textFormat: Text.PlainText
                        font.pixelSize: 12
                        color: Qt.alpha(panel.palette.windowText, 0.45)
                    }
                }

                // Empty state when search filter hides all headings.
                Column {
                    visible: panel.headings.length > 0 && panel.visibleHeadings.length === 0
                    anchors.centerIn: parent
                    width: Math.min(parent.width - 32, 220)
                    spacing: 8

                    Text {
                        width: parent.width
                        horizontalAlignment: Text.AlignHCenter
                        text: qsTr("No matching headings")
                        textFormat: Text.PlainText
                        font.pixelSize: 13
                        font.weight: Font.Medium
                        color: Qt.alpha(panel.palette.windowText, 0.65)
                    }

                    Rectangle {
                        anchors.horizontalCenter: parent.horizontalCenter
                        width: clearFilterLabel.implicitWidth + 20
                        height: 24
                        radius: 12
                        color: clearFilterMouse.containsMouse
                            ? Qt.alpha(panel.palette.windowText, AppearanceSettings.hoverBackgroundOpacity)
                            : Qt.alpha(panel.palette.windowText, panel.darkMode ? 0.08 : 0.06)

                        Text {
                            id: clearFilterLabel
                            anchors.centerIn: parent
                            text: qsTr("Clear filter")
                            textFormat: Text.PlainText
                            font.pixelSize: 11
                            font.weight: Font.Medium
                            color: Qt.alpha(panel.palette.windowText, 0.85)
                        }

                        MouseArea {
                            id: clearFilterMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: panel.searchQuery = ""
                        }
                    }
                }

                ListView {
                    id: outlineList
                    visible: panel.visibleHeadings.length > 0
                    anchors.fill: parent
                    clip: true
                    topMargin: 6
                    bottomMargin: 10
                    spacing: 0
                    boundsBehavior: Flickable.StopAtBounds
                    model: panel.visibleHeadings

                    SpanInspector { id: listOverscrollInspector }
                    Component.onCompleted: listOverscrollInspector.installOverscrollFilter(outlineList)

                    ScrollBar.vertical: OverlayScrollBar {
                        policy: outlineList.contentHeight + outlineList.topMargin + outlineList.bottomMargin > outlineList.height + 0.5
                            ? ScrollBar.AsNeeded
                            : ScrollBar.AlwaysOff
                    }

                    delegate: Item {
                        id: headingRow
                        required property int index
                        required property var modelData

                        readonly property var item: modelData
                        readonly property bool isBranchCollapsed: panel.searchQuery.trim().length === 0
                            && !!item.hasChildren
                            && !!panel.collapsedKeys[item.key]
                        readonly property bool isHiddenByCollapse: panel.isHeadingHiddenByCollapse(item.outlineIndex, panel.collapsedKeys)
                        readonly property int naturalHeight: (item.level === 1 ? 30 : 28) + 1
                        readonly property bool isActive: !isHiddenByCollapse && panel.effectiveActiveKey === item.key
                        readonly property bool isKeyboardFocused: !isHiddenByCollapse && panel.keyboardIndex === index
                        readonly property bool isContextOpen: panel.contextMenuOpen
                            && panel.contextMenuHeading
                            && panel.contextMenuHeading.key === item.key
                        readonly property int visualDepth: Math.min(item.depth || 0, 5)
                        readonly property int indentStep: 13
                        readonly property bool showChevron: !!item.hasChildren && panel.searchQuery.trim().length === 0
                        readonly property bool isUntitled: !item.title || item.title.length === 0
                        readonly property string displayTitle: isUntitled ? qsTr("Untitled heading") : item.title

                        width: outlineList.width
                        height: isHiddenByCollapse ? 0 : naturalHeight
                        opacity: isHiddenByCollapse ? 0 : 1
                        clip: true
                        enabled: !isHiddenByCollapse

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
                        Accessible.name: qsTr("Heading %1: %2").arg(item.level).arg(displayTitle)
                        Accessible.onPressAction: panel.jumpRequested(item)

                        HoverHandler {
                            id: rowHover
                        }

                        ContextMenu.onRequested: function(position) {
                            panel.openContextMenu(headingRow, item, position)
                        }

                        // Subtle vertical tree guide lines for nested headings.
                        Repeater {
                            model: headingRow.visualDepth

                            delegate: Rectangle {
                                required property int index
                                x: (panel.hasNestedHeadings && panel.searchQuery.trim().length === 0 ? 20 : 12)
                                    + index * headingRow.indentStep
                                y: 0
                                width: 1
                                height: headingRow.height + outlineList.spacing
                                color: Qt.alpha(panel.palette.windowText, panel.darkMode ? 0.08 : 0.085)
                            }
                        }

                        // Row highlight backdrop (bottom-anchored at natural height so rows slide smoothly up/down without squashing).
                        Rectangle {
                            id: rowCard
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.bottom: parent.bottom
                            anchors.leftMargin: 6
                            anchors.rightMargin: 6
                            anchors.bottomMargin: 1
                            height: headingRow.naturalHeight - 1
                            radius: 7
                            antialiasing: true
                            color: {
                                if (headingRow.isActive) {
                                    return Qt.alpha(selectionColors.accent, AppearanceSettings.selectedBackgroundOpacity)
                                }
                                if (rowMouse.containsPress) {
                                    return Qt.alpha(panel.palette.windowText, AppearanceSettings.pressedBackgroundOpacity)
                                }
                                if (rowHover.hovered || headingRow.isKeyboardFocused || headingRow.isContextOpen) {
                                    return Qt.alpha(panel.palette.windowText, AppearanceSettings.hoverBackgroundOpacity)
                                }
                                return "transparent"
                            }
                            border.width: headingRow.isContextOpen
                                ? 1.5
                                : (headingRow.isActive || headingRow.isKeyboardFocused ? 1 : 0)
                            border.color: headingRow.isContextOpen
                                ? panel.palette.highlight
                                : selectionColors.border

                            Behavior on color {
                                ColorAnimation { duration: 110; easing.type: Easing.OutCubic }
                            }
                        }

                        // Main row click handler.
                        MouseArea {
                            id: rowMouse
                            anchors.fill: rowCard
                            acceptedButtons: Qt.LeftButton
                            cursorShape: Qt.PointingHandCursor
                            onClicked: function(mouse) {
                                if (Qt.platform.os === "osx" && (mouse.modifiers & Qt.MetaModifier)) {
                                    panel.openContextMenu(headingRow, headingRow.item,
                                                          Qt.point(mouse.x + 6, mouse.y))
                                    return
                                }
                                panel.keyboardIndex = headingRow.index
                                panel.jumpRequested(headingRow.item)
                            }
                        }

                        RowLayout {
                            anchors.fill: rowCard
                            anchors.leftMargin: 6 + headingRow.visualDepth * headingRow.indentStep
                            anchors.rightMargin: 7
                            spacing: 4

                            // Disclosure chevron slot (aligns sibling titles cleanly when parent has children).
                            Item {
                                visible: panel.hasNestedHeadings && panel.searchQuery.trim().length === 0
                                Layout.preferredWidth: 16
                                Layout.preferredHeight: 18
                                Layout.alignment: Qt.AlignVCenter

                                Item {
                                    visible: headingRow.showChevron
                                    anchors.fill: parent

                                    Rectangle {
                                        anchors.centerIn: parent
                                        width: 18
                                        height: 18
                                        radius: width / 2
                                        antialiasing: true
                                        color: chevronMouse.containsPress
                                            ? Qt.alpha(panel.palette.windowText, AppearanceSettings.pressedBackgroundOpacity)
                                            : (chevronMouse.containsMouse
                                                ? Qt.alpha(panel.palette.windowText, AppearanceSettings.hoverBackgroundOpacity)
                                                : "transparent")
                                    }

                                    ControlsImpl.ColorImage {
                                        anchors.centerIn: parent
                                        width: 12
                                        height: 12
                                        transformOrigin: Item.Center
                                        rotation: headingRow.isBranchCollapsed ? 0 : 90
                                        Behavior on rotation {
                                            NumberAnimation { duration: 200; easing.type: Easing.InOutCubic }
                                        }
                                        color: panel.palette.windowText
                                        opacity: chevronMouse.containsMouse || headingRow.isActive ? 0.88 : 0.48
                                        source: "qrc:/qt/qml/Notes/Editor/assets/lucide/chevron-right.svg"
                                    }

                                    MouseArea {
                                        id: chevronMouse
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: function(mouse) {
                                            mouse.accepted = true
                                            panel.toggleBranchCollapse(headingRow.item.key)
                                        }
                                    }
                                }
                            }

                            // Heading title.
                            Text {
                                Layout.fillWidth: true
                                Layout.minimumWidth: 0
                                Layout.alignment: Qt.AlignVCenter
                                text: headingRow.displayTitle
                                textFormat: Text.PlainText
                                elide: Text.ElideRight
                                font.pixelSize: headingRow.item.level === 1 ? 13 : (headingRow.item.level === 2 ? 12 : 11)
                                font.weight: headingRow.isActive
                                    ? Font.DemiBold
                                    : (headingRow.item.level === 1
                                        ? Font.DemiBold
                                        : (headingRow.item.level === 2 ? Font.Medium : Font.Normal))
                                font.italic: headingRow.isUntitled
                                color: {
                                    if (headingRow.isUntitled)
                                        return Qt.alpha(panel.palette.windowText, headingRow.isActive ? 0.65 : 0.4)
                                    if (headingRow.item.isContextMatch)
                                        return Qt.alpha(panel.palette.windowText, 0.48)
                                    if (headingRow.isActive)
                                        return panel.palette.windowText
                                    if (headingRow.item.level === 1)
                                        return Qt.alpha(panel.palette.windowText, 0.92)
                                    if (headingRow.item.level === 2)
                                        return Qt.alpha(panel.palette.windowText, 0.84)
                                    return Qt.alpha(panel.palette.windowText, 0.74)
                                }
                            }

                            // Indicator pill when this heading's section is currently folded in the editor.
                            Rectangle {
                                visible: !panel.sourceMode && !!headingRow.item.sectionCollapsed
                                Layout.alignment: Qt.AlignVCenter
                                implicitWidth: foldedDots.implicitWidth + 8
                                implicitHeight: 15
                                radius: 4
                                color: Qt.alpha(panel.palette.windowText, panel.darkMode ? 0.11 : 0.08)

                                Text {
                                    id: foldedDots
                                    anchors.centerIn: parent
                                    text: "···"
                                    textFormat: Text.PlainText
                                    font.pixelSize: 10
                                    font.weight: Font.Bold
                                    color: Qt.alpha(panel.palette.windowText, 0.58)
                                }
                            }

                            // Subtle H1..H6 level badge on hover or active row.
                            Text {
                                visible: rowHover.hovered || headingRow.isActive || headingRow.isKeyboardFocused
                                Layout.alignment: Qt.AlignVCenter
                                text: "H" + headingRow.item.level
                                textFormat: Text.PlainText
                                font.pixelSize: 10
                                font.weight: Font.Medium
                                color: Qt.alpha(panel.palette.windowText, headingRow.isActive ? 0.62 : 0.42)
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
