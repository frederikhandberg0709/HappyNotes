pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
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
    property var attachments: []
    property int missingCount: 0
    property string noteKey: ""
    property real devicePixelRatio: 1.0
    property bool allowRemoteMedia: true
    property real preferredFloatingWidth: 308

    property string searchQuery: ""
    property var selectedFilters: []
    property string selectedAttachmentId: ""
    property var occurrenceCursorById: ({})
    property var contextMenuAttachment: null
    property int thumbnailGeneration: 1
    property int thumbnailRevision: 0
    property var thumbnailMetrics: ({})

    readonly property bool darkMode: AppearanceSettings.darkTheme
    readonly property bool contextMenuOpen: itemContextMenu.visible || headerContextMenu.visible
    readonly property color warningColor: darkMode ? "#fbbf24" : "#d97706"
    readonly property color errorColor: darkMode ? "#f87171" : "#dc2626"
    readonly property string revealMenuLabel: Qt.platform.os === "osx"
        ? qsTr("Reveal in Finder")
        : (Qt.platform.os === "windows" ? qsTr("Show in File Explorer") : qsTr("Show in File Manager"))

    readonly property var attachmentCounts: {
        const counts = { image: 0, video: 0, audio: 0, document: 0 }
        for (const item of attachments) {
            if (item)
                counts[attachmentFilterKind(item)] += 1
        }
        return counts
    }

    readonly property var filteredAttachments: {
        const list = attachments || []
        const query = searchQuery.trim().toLowerCase()
        const filters = selectedFilters
        const out = []
        for (let i = 0; i < list.length; ++i) {
            const item = list[i]
            if (!item)
                continue
            if (filters.length > 0 && !filters.includes(attachmentFilterKind(item))
                    && !(item.isMissing && filters.includes("missing")))
                continue
            if (query.length > 0) {
                const hay = (
                    (item.fileName || "") + " "
                    + (item.displayPath || "") + " "
                    + (item.reference || "") + " "
                    + (item.alt || "") + " "
                    + (item.format || "")
                ).toLowerCase()
                if (hay.indexOf(query) < 0)
                    continue
            }
            out.push(item)
        }
        return out
    }

    function attachmentFilterKind(item): string {
        return item.kind === "file" ? "document" : item.kind
    }

    function toggleFilter(filter: string) {
        if (filter === "all")
            selectedFilters = []
        else if (selectedFilters.includes(filter))
            selectedFilters = selectedFilters.filter(selected => selected !== filter)
        else
            selectedFilters = selectedFilters.concat(filter)
    }

    signal jumpRequested(int start, int end)
    signal previewRequested(var attachment, var previewSequence)
    signal openFileRequested(var attachment)
    signal copyTextRequested(string text)
    signal revealRequested(string fileUrl)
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

    MediaImageStore {
        id: thumbnailStore
        onMediaUpdated: function(generation, freshnessKey) {
            if (generation !== panel.thumbnailGeneration)
                return
            panel.thumbnailRevision += 1
            panel.refreshThumbnails(freshnessKey)
        }
    }

    onNoteKeyChanged: {
        selectedAttachmentId = ""
        occurrenceCursorById = ({})
        searchQuery = ""
        selectedFilters = []
        filterScroller.contentX = 0
        thumbnailGeneration += 1
        thumbnailStore.setNoteGeneration(thumbnailGeneration)
        thumbnailMetrics = ({})
        Qt.callLater(refreshThumbnails)
    }

    onAttachmentsChanged: {
        // Keep selection valid if the selected attachment was removed.
        if (selectedAttachmentId.length > 0) {
            let found = false
            for (let i = 0; i < attachments.length; ++i) {
                if (attachments[i].id === selectedAttachmentId) {
                    found = true
                    break
                }
            }
            if (!found)
                selectedAttachmentId = ""
        }
        Qt.callLater(refreshThumbnails)
    }

    onVisibleChanged: {
        if (visible)
            Qt.callLater(refreshThumbnails)
    }

    onDevicePixelRatioChanged: Qt.callLater(refreshThumbnails)

    onSearchQueryChanged: {
        if (searchField.text !== searchQuery)
            searchField.text = searchQuery
    }

    function focusSearch() {
        searchField.forceActiveFocus()
        searchField.selectAll()
    }

    function refreshThumbnails(onlyFreshnessKey) {
        if (!visible)
            return
        const list = attachments || []
        const dpr = devicePixelRatio > 0 ? devicePixelRatio : 1.0
        const next = onlyFreshnessKey ? Object.assign({}, thumbnailMetrics) : ({})
        let changed = false
        for (let i = 0; i < list.length; ++i) {
            const item = list[i]
            if (!item || item.isMissing || item.isRemote || !item.freshnessKey)
                continue
            if (!item.isImage && !item.isVideo)
                continue
            if (item.format === "SVG")
                continue
            if (onlyFreshnessKey && item.freshnessKey !== onlyFreshnessKey)
                continue
            const res = thumbnailStore.requestMedia(
                item.fileUrl,
                item.freshnessKey,
                thumbnailGeneration,
                84,
                0,
                false,
                false,
                dpr,
                !!item.isVideo
            )
            next[item.freshnessKey] = res
            changed = true
        }
        if (changed || !onlyFreshnessKey)
            thumbnailMetrics = next
    }

    function previewableSequence() {
        const sourceList = filteredAttachments.length > 0 ? filteredAttachments : attachments
        const seq = []
        for (let i = 0; i < sourceList.length; ++i) {
            const item = sourceList[i]
            if (item && item.canPreview && item.fileUrl) {
                seq.push({
                    id: item.id,
                    fileUrl: item.fileUrl,
                    alt: item.alt || "",
                    fileName: item.fileName || "",
                    isVideo: !!item.isVideo
                })
            }
        }
        return seq
    }

    function jumpToAttachment(item, advance) {
        if (!item || !item.occurrences || item.occurrences.length === 0)
            return
        const count = item.occurrences.length
        const prev = occurrenceCursorById[item.id]
        let nextIdx = 0
        if (advance && selectedAttachmentId === item.id && prev !== undefined)
            nextIdx = (prev + 1) % count
        else if (!advance && prev !== undefined)
            nextIdx = Math.min(prev, count - 1)
        const updated = Object.assign({}, occurrenceCursorById)
        updated[item.id] = nextIdx
        occurrenceCursorById = updated
        selectedAttachmentId = item.id
        const occ = item.occurrences[nextIdx]
        if (occ)
            jumpRequested(occ.start, occ.end)
    }

    function activeOccurrenceFor(item) {
        if (!item || !item.occurrences || item.occurrences.length === 0)
            return null
        const idx = occurrenceCursorById[item.id]
        const clamped = (idx !== undefined && idx >= 0 && idx < item.occurrences.length) ? idx : 0
        return item.occurrences[clamped]
    }

    function triggerPreview(item) {
        if (!item)
            return
        if (item.canPreview && item.fileUrl) {
            selectedAttachmentId = item.id
            previewRequested(item, previewableSequence())
        } else if (!item.isMissing && item.fileUrl) {
            selectedAttachmentId = item.id
            openFileRequested(item)
        }
    }

    function openContextMenu(anchorItem, item, position) {
        if (!item)
            return
        contextMenuAttachment = item
        if (position)
            itemContextMenu.popup(anchorItem, position.x, position.y)
        else
            itemContextMenu.popup(anchorItem, 0, anchorItem.height)
    }

    function canOpenInAppTab(item) {
        if (!item || item.isMissing || item.isRemote || !item.fileUrl)
            return false
        if (item.isImage || item.isVideo)
            return true
        const fmt = (item.format || "").toUpperCase()
        return fmt === "MD" || fmt === "MARKDOWN" || fmt === "CANVAS"
    }

    function metadataSubline(item) {
        if (!item)
            return ""
        if (item.isMissing)
            return item.displayPath || item.reference || qsTr("File not found")
        const parts = []
        if (item.format && item.format.length > 0)
            parts.push(item.format)
        if (item.isRemote) {
            parts.push(item.host && item.host.length > 0 ? item.host : qsTr("Remote"))
        } else if (item.sizeText && item.sizeText.length > 0) {
            parts.push(item.sizeText)
        }
        return parts.join(" · ")
    }

    Menu {
        id: itemContextMenu
        popupType: Popup.Native

        readonly property var targetItem: panel.contextMenuAttachment
        readonly property int occCount: targetItem ? (targetItem.occurrenceCount || 0) : 0
        readonly property int nextOccNum: {
            if (!targetItem || occCount <= 1)
                return 1
            const prev = panel.occurrenceCursorById[targetItem.id]
            if (panel.selectedAttachmentId === targetItem.id && prev !== undefined)
                return ((prev + 1) % occCount) + 1
            return 1
        }

        MenuItem {
            text: itemContextMenu.occCount > 1
                ? qsTr("Jump to Reference (%1/%2)").arg(itemContextMenu.nextOccNum).arg(itemContextMenu.occCount)
                : qsTr("Jump to Reference")
            enabled: itemContextMenu.targetItem !== null && itemContextMenu.occCount > 0
            onTriggered: panel.jumpToAttachment(itemContextMenu.targetItem, true)
        }

        MenuItem {
            text: qsTr("Quick Preview")
            visible: itemContextMenu.targetItem !== null && !!itemContextMenu.targetItem.canPreview
            height: visible ? implicitHeight : 0
            onTriggered: panel.triggerPreview(itemContextMenu.targetItem)
        }

        MenuItem {
            text: (itemContextMenu.targetItem && panel.canOpenInAppTab(itemContextMenu.targetItem))
                ? qsTr("Open in Tab")
                : qsTr("Open Externally")
            visible: itemContextMenu.targetItem !== null
                && !itemContextMenu.targetItem.isMissing
                && !!(itemContextMenu.targetItem.fileUrl && itemContextMenu.targetItem.fileUrl.length > 0)
            height: visible ? implicitHeight : 0
            onTriggered: panel.openFileRequested(itemContextMenu.targetItem)
        }

        MenuSeparator {}

        MenuItem {
            text: qsTr("Copy Markdown Link")
            enabled: itemContextMenu.targetItem !== null
            onTriggered: {
                const occ = panel.activeOccurrenceFor(itemContextMenu.targetItem)
                const text = (occ && occ.rawMarkdown)
                    ? occ.rawMarkdown
                    : (itemContextMenu.targetItem.markdownSyntax || "")
                if (text.length > 0)
                    panel.copyTextRequested(text)
            }
        }

        MenuItem {
            text: (itemContextMenu.targetItem && itemContextMenu.targetItem.isRemote)
                ? qsTr("Copy URL")
                : qsTr("Copy Path")
            enabled: itemContextMenu.targetItem !== null
                && !!(itemContextMenu.targetItem.reference && itemContextMenu.targetItem.reference.length > 0)
            onTriggered: {
                if (itemContextMenu.targetItem && itemContextMenu.targetItem.reference)
                    panel.copyTextRequested(itemContextMenu.targetItem.reference)
            }
        }

        MenuItem {
            text: qsTr("Copy Full Path")
            visible: itemContextMenu.targetItem !== null
                && !itemContextMenu.targetItem.isRemote
                && !itemContextMenu.targetItem.isMissing
                && !!(itemContextMenu.targetItem.localPath && itemContextMenu.targetItem.localPath.length > 0)
            height: visible ? implicitHeight : 0
            onTriggered: {
                if (itemContextMenu.targetItem && itemContextMenu.targetItem.localPath)
                    panel.copyTextRequested(itemContextMenu.targetItem.localPath)
            }
        }

        MenuSeparator {
            visible: revealMenuItem.visible
            height: visible ? implicitHeight : 0
        }

        MenuItem {
            id: revealMenuItem
            text: panel.revealMenuLabel
            visible: itemContextMenu.targetItem !== null
                && !itemContextMenu.targetItem.isRemote
                && !itemContextMenu.targetItem.isMissing
                && !!(itemContextMenu.targetItem.fileUrl && itemContextMenu.targetItem.fileUrl.length > 0)
            height: visible ? implicitHeight : 0
            onTriggered: {
                if (itemContextMenu.targetItem && itemContextMenu.targetItem.fileUrl)
                    panel.revealRequested(itemContextMenu.targetItem.fileUrl)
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
            text: qsTr("Close Attachments")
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
                        text: qsTr("Attachments")
                        textFormat: Text.PlainText
                        font.pixelSize: 13
                        font.weight: Font.DemiBold
                        color: panel.palette.windowText
                        Layout.alignment: Qt.AlignVCenter
                    }

                    Item { Layout.fillWidth: true }

                    // Close button (shown only when floating; docked panels close via header context menu).
                    ToolButton {
                        id: closePanelButton
                        visible: !panel.docked
                        implicitWidth: 26
                        implicitHeight: 26
                        padding: 0
                        hoverEnabled: true
                        focusPolicy: Qt.TabFocus
                        Accessible.name: qsTr("Hide Attachments Panel")
                        onClicked: panel.closeRequested()

                        HoverHandler {
                            cursorShape: Qt.PointingHandCursor
                        }

                        ButtonTooltip {
                            anchorItem: closePanelButton
                            hoverHost: panel.editorHost
                            hoverSource: "tab"
                            hoverKey: "button:attachments-close"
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

                        contentItem: Canvas {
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

            // Compact Search & Filter Bar.
            ColumnLayout {
                Layout.fillWidth: true
                Layout.bottomMargin: 8
                spacing: 7

                // Search input.
                Item {
                    Layout.fillWidth: true
                    Layout.leftMargin: 10
                    Layout.rightMargin: 10
                    Layout.preferredHeight: 28

                    T.TextField {
                        id: searchField
                        anchors.fill: parent
                        onTextEdited: panel.searchQuery = text
                        placeholderText: qsTr("Filter attachments…")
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
                            border.width: searchField.activeFocus ? 1 : 1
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

                        Keys.onEscapePressed: function(event) {
                            event.accepted = true
                            if (panel.searchQuery.length > 0)
                                panel.searchQuery = ""
                            else
                                searchField.focus = false
                        }
                    }
                }

                Flickable {
                    id: filterScroller
                    Layout.fillWidth: true
                    Layout.preferredHeight: filterRow.implicitHeight
                    clip: true
                    flickableDirection: Flickable.HorizontalFlick
                    boundsBehavior: Flickable.StopAtBounds
                    contentWidth: Math.max(width, filterRow.implicitWidth)
                    contentHeight: height

                    WheelHandler {
                        acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
                        onWheel: function(event) {
                            const maxScroll = filterScroller.contentWidth - filterScroller.width
                            if (maxScroll <= 0)
                                return
                            const delta = event.pixelDelta.x !== 0
                                ? event.pixelDelta.x
                                : (event.pixelDelta.y !== 0
                                    ? event.pixelDelta.y
                                    : (event.angleDelta.x !== 0 ? event.angleDelta.x : event.angleDelta.y) * 0.4)
                            filterScroller.contentX = Math.max(0, Math.min(maxScroll, filterScroller.contentX - delta))
                            event.accepted = true
                        }
                    }

                    Row {
                        id: filterRow
                        spacing: 4
                        leftPadding: 10
                        rightPadding: 10

                        Repeater {
                            model: [
                                { id: "all", label: qsTr("All"), count: panel.attachments.length },
                                { id: "image", label: qsTr("Images"), count: panel.attachmentCounts.image },
                                { id: "video", label: qsTr("Videos"), count: panel.attachmentCounts.video },
                                { id: "audio", label: qsTr("Audio"), count: panel.attachmentCounts.audio },
                                { id: "document", label: qsTr("Documents"), count: panel.attachmentCounts.document },
                                { id: "missing", label: qsTr("Missing"), count: panel.missingCount }
                            ]

                            delegate: Rectangle {
                                id: filterChip
                                required property var modelData
                                readonly property bool active: modelData.id === "all"
                                    ? panel.selectedFilters.length === 0
                                    : panel.selectedFilters.includes(modelData.id)
                                readonly property bool isWarn: modelData.id === "missing" && modelData.count > 0

                                width: chipRow.implicitWidth + 14
                                height: 22
                                radius: 11
                                antialiasing: true
                                color: active
                                    ? Qt.alpha(isWarn ? panel.warningColor : selectionColors.accent,
                                               panel.darkMode ? 0.24 : 0.16)
                                    : Qt.alpha(panel.palette.windowText,
                                               chipMouse.containsPress
                                                   ? AppearanceSettings.pressedBackgroundOpacity
                                                   : (chipMouse.containsMouse
                                                       ? AppearanceSettings.hoverBackgroundOpacity
                                                       : (panel.darkMode ? 0.06 : 0.045)))
                                border.width: active ? 1 : 0
                                border.color: isWarn
                                    ? Qt.alpha(panel.warningColor, 0.55)
                                    : selectionColors.border

                                Behavior on color {
                                    ColorAnimation { duration: 120; easing.type: Easing.OutCubic }
                                }

                                Row {
                                    id: chipRow
                                    anchors.centerIn: parent
                                    spacing: 4

                                    Item {
                                        visible: filterChip.isWarn
                                        width: 5
                                        height: 5
                                        anchors.verticalCenter: parent.verticalCenter

                                        Rectangle {
                                            anchors.fill: parent
                                            visible: !filterChip.active
                                            radius: 2.5
                                            color: panel.warningColor
                                        }
                                    }

                                    Text {
                                        id: chipLabel
                                        width: Math.ceil(Math.max(mediumLabelMetrics.advanceWidth,
                                                                  boldLabelMetrics.advanceWidth))
                                        text: filterChip.modelData.label
                                        textFormat: Text.PlainText
                                        font.pixelSize: 11
                                        font.weight: filterChip.active ? Font.DemiBold : Font.Medium
                                        color: filterChip.active
                                            ? (filterChip.isWarn ? panel.warningColor : panel.palette.windowText)
                                            : (filterChip.isWarn
                                                ? panel.warningColor
                                                : Qt.alpha(panel.palette.windowText, 0.72))
                                        anchors.verticalCenter: parent.verticalCenter
                                    }

                                    TextMetrics {
                                        id: mediumLabelMetrics
                                        text: chipLabel.text
                                        font.family: chipLabel.font.family
                                        font.pixelSize: chipLabel.font.pixelSize
                                        font.weight: Font.Medium
                                    }

                                    TextMetrics {
                                        id: boldLabelMetrics
                                        text: chipLabel.text
                                        font.family: chipLabel.font.family
                                        font.pixelSize: chipLabel.font.pixelSize
                                        font.weight: Font.DemiBold
                                    }

                                    Text {
                                        visible: filterChip.modelData.count > 0 || filterChip.modelData.id === "all"
                                        text: String(filterChip.modelData.count)
                                        textFormat: Text.PlainText
                                        font.pixelSize: 10
                                        color: filterChip.isWarn
                                            ? Qt.alpha(panel.warningColor, 0.85)
                                            : Qt.alpha(panel.palette.windowText, filterChip.active ? 0.68 : 0.45)
                                        anchors.verticalCenter: parent.verticalCenter
                                    }
                                }

                                MouseArea {
                                    id: chipMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: panel.toggleFilter(filterChip.modelData.id)
                                }
                            }
                        }
                    }
                }
            }

            // Hairline separator below filter header.
            Rectangle {
                Layout.fillWidth: true
                Layout.preferredHeight: 1
                color: Qt.alpha(panel.palette.windowText, panel.darkMode ? 0.09 : 0.08)
            }

            // Main content area: empty states or scrollable attachments list.
            Item {
                Layout.fillWidth: true
                Layout.fillHeight: true

                // Empty state when note has no attachments at all.
                Column {
                    visible: panel.attachments.length === 0
                    anchors.centerIn: parent
                    width: Math.min(parent.width - 32, 220)
                    spacing: 6

                    Text {
                        width: parent.width
                        horizontalAlignment: Text.AlignHCenter
                        text: qsTr("No attachments")
                        textFormat: Text.PlainText
                        font.pixelSize: 13
                        font.weight: Font.Medium
                        color: Qt.alpha(panel.palette.windowText, 0.65)
                    }

                    Text {
                        width: parent.width
                        horizontalAlignment: Text.AlignHCenter
                        wrapMode: Text.WordWrap
                        text: qsTr("Images, videos, and linked files in this note will appear here.")
                        textFormat: Text.PlainText
                        font.pixelSize: 12
                        color: Qt.alpha(panel.palette.windowText, 0.45)
                    }
                }

                // Empty state when filters hide all attachments.
                Column {
                    visible: panel.attachments.length > 0 && panel.filteredAttachments.length === 0
                    anchors.centerIn: parent
                    width: Math.min(parent.width - 32, 220)
                    spacing: 8

                    Text {
                        width: parent.width
                        horizontalAlignment: Text.AlignHCenter
                        text: panel.selectedFilters.length === 1 && panel.selectedFilters[0] === "missing"
                              && panel.searchQuery.trim().length === 0
                            ? qsTr("No missing attachments")
                            : qsTr("No matching attachments")
                        textFormat: Text.PlainText
                        font.pixelSize: 13
                        font.weight: Font.Medium
                        color: Qt.alpha(panel.palette.windowText, 0.65)
                    }

                    Rectangle {
                        anchors.horizontalCenter: parent.horizontalCenter
                        width: clearFiltersText.implicitWidth + 16
                        height: 24
                        radius: 12
                        color: Qt.alpha(panel.palette.windowText,
                                        clearFiltersMouse.containsMouse ? 0.12 : 0.07)

                        Text {
                            id: clearFiltersText
                            anchors.centerIn: parent
                            text: qsTr("Clear filters")
                            textFormat: Text.PlainText
                            font.pixelSize: 12
                            font.weight: Font.Medium
                            color: panel.palette.windowText
                        }

                        MouseArea {
                            id: clearFiltersMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                panel.searchQuery = ""
                                panel.selectedFilters = []
                                filterScroller.contentX = 0
                            }
                        }
                    }
                }

                ListView {
                    id: attachmentsList
                    visible: panel.filteredAttachments.length > 0
                    anchors.fill: parent
                    clip: true
                    topMargin: 6
                    bottomMargin: 10
                    spacing: 2
                    boundsBehavior: Flickable.StopAtBounds
                    model: panel.filteredAttachments

                    SpanInspector { id: listOverscrollInspector }
                    Component.onCompleted: listOverscrollInspector.installOverscrollFilter(attachmentsList)

                    ScrollBar.vertical: OverlayScrollBar {
                        policy: attachmentsList.contentHeight + attachmentsList.topMargin + attachmentsList.bottomMargin > attachmentsList.height + 0.5
                            ? ScrollBar.AsNeeded
                            : ScrollBar.AlwaysOff
                    }

                    delegate: Item {
                        id: attachmentRow
                        required property int index
                        required property var modelData

                        readonly property var item: modelData
                        readonly property bool isSelected: panel.selectedAttachmentId === item.id
                        readonly property bool isContextOpen: panel.contextMenuOpen
                            && panel.contextMenuAttachment
                            && panel.contextMenuAttachment.id === item.id
                        readonly property bool hovered: rowHover.hovered || previewBtnHover.hovered || moreBtnHover.hovered
                        readonly property bool showActionButtons: hovered || isContextOpen
                        readonly property var thumbMetric: item.freshnessKey
                            ? panel.thumbnailMetrics[item.freshnessKey]
                            : null
                        readonly property string thumbCacheKey: (thumbMetric && thumbMetric.status === "ready" && thumbMetric.cacheKey)
                            ? thumbMetric.cacheKey
                            : ""
                        readonly property bool useDirectImage: !item.isMissing && item.isImage && item.fileUrl.length > 0
                            && (item.isRemote ? panel.allowRemoteMedia : item.format === "SVG")
                        readonly property int activeOccIndex: {
                            const idx = panel.occurrenceCursorById[item.id]
                            if (idx !== undefined && idx >= 0 && idx < (item.occurrenceCount || 1))
                                return idx
                            return 0
                        }

                        width: attachmentsList.width
                        height: 58

                        Accessible.role: Accessible.ListItem
                        Accessible.name: item.isMissing
                            ? qsTr("%1 (Missing)").arg(item.fileName || item.reference)
                            : (item.fileName || item.reference)
                        Accessible.onPressAction: panel.jumpToAttachment(item, true)

                        HoverHandler {
                            id: rowHover
                        }

                        ContextMenu.onRequested: function(position) {
                            panel.openContextMenu(attachmentRow, item, position)
                        }

                        // Main row hit area (single click: jump / cycle; double click: quick preview).
                        MouseArea {
                            id: rowMouse
                            anchors.fill: parent
                            anchors.leftMargin: 6
                            anchors.rightMargin: 6
                            acceptedButtons: Qt.LeftButton
                            cursorShape: Qt.PointingHandCursor
                            onClicked: function(mouse) {
                                if (Qt.platform.os === "osx" && (mouse.modifiers & Qt.MetaModifier)) {
                                    panel.openContextMenu(attachmentRow, attachmentRow.item, Qt.point(mouse.x + 6, mouse.y))
                                    return
                                }
                                panel.jumpToAttachment(attachmentRow.item, true)
                            }
                            onDoubleClicked: function(mouse) {
                                panel.triggerPreview(attachmentRow.item)
                            }
                        }

                        Rectangle {
                            anchors.fill: parent
                            anchors.leftMargin: 6
                            anchors.rightMargin: 6
                            radius: 8
                            antialiasing: true
                            color: {
                                if (attachmentRow.isSelected) {
                                    return Qt.alpha(attachmentRow.item.isMissing ? panel.warningColor : selectionColors.accent,
                                                    AppearanceSettings.selectedBackgroundOpacity)
                                }
                                if (rowMouse.containsPress) {
                                    return Qt.alpha(panel.palette.windowText, AppearanceSettings.pressedBackgroundOpacity)
                                }
                                if (attachmentRow.hovered || attachmentRow.isContextOpen) {
                                    return Qt.alpha(panel.palette.windowText, AppearanceSettings.hoverBackgroundOpacity)
                                }
                                if (attachmentRow.item.isMissing) {
                                    return Qt.alpha(panel.warningColor, panel.darkMode ? 0.055 : 0.045)
                                }
                                return "transparent"
                            }
                            border.width: attachmentRow.isContextOpen
                                ? 1.5
                                : (attachmentRow.isSelected || attachmentRow.item.isMissing ? 1 : 0)
                            border.color: attachmentRow.isContextOpen
                                ? panel.palette.highlight
                                : (attachmentRow.item.isMissing
                                    ? Qt.alpha(panel.warningColor, attachmentRow.isSelected ? 0.65 : 0.30)
                                    : selectionColors.border)

                            Behavior on color {
                                ColorAnimation { duration: 120; easing.type: Easing.OutCubic }
                            }

                            RowLayout {
                                anchors.fill: parent
                                anchors.leftMargin: 8
                                anchors.rightMargin: 8
                                spacing: 10

                                // 40x40 Thumbnail / Type Icon tile.
                                Rectangle {
                                    id: thumbBox
                                    Layout.preferredWidth: 40
                                    Layout.preferredHeight: 40
                                    Layout.alignment: Qt.AlignVCenter
                                    radius: 7
                                    clip: true
                                    antialiasing: true
                                    color: attachmentRow.item.isMissing
                                        ? Qt.alpha(panel.warningColor, panel.darkMode ? 0.16 : 0.13)
                                        : Qt.alpha(panel.palette.windowText, panel.darkMode ? 0.09 : 0.06)
                                    border.width: 1
                                    border.color: attachmentRow.item.isMissing
                                        ? Qt.alpha(panel.warningColor, 0.45)
                                        : Qt.alpha(panel.palette.windowText, panel.darkMode ? 0.10 : 0.08)

                                    // 1. Local image or local video poster decoded off-thread via MediaImageStore.
                                    RoundedMediaImage {
                                        anchors.fill: thumbBox
                                        anchors.margins: 1
                                        visible: !attachmentRow.item.isMissing
                                            && !attachmentRow.useDirectImage
                                            && attachmentRow.thumbCacheKey.length > 0
                                        store: thumbnailStore
                                        cacheKey: attachmentRow.thumbCacheKey
                                        cornerRadius: 6
                                        revision: panel.thumbnailRevision
                                        preserveAspectFit: true
                                    }

                                    // 2. Remote image or local SVG rendered directly with QML Image.
                                    Image {
                                        id: directThumbImage
                                        anchors.fill: parent
                                        anchors.margins: 1
                                        visible: attachmentRow.useDirectImage && status === Image.Ready
                                        source: attachmentRow.useDirectImage ? attachmentRow.item.fileUrl : ""
                                        fillMode: Image.PreserveAspectFit
                                        asynchronous: true
                                        autoTransform: true
                                        cache: true
                                        sourceSize.width: Math.ceil(40 * Math.max(1, panel.devicePixelRatio))
                                        sourceSize.height: Math.ceil(40 * Math.max(1, panel.devicePixelRatio))
                                    }

                                    // 3. Missing attachment warning triangle icon.
                                    Canvas {
                                        visible: attachmentRow.item.isMissing
                                        anchors.centerIn: parent
                                        width: 18
                                        height: 18
                                        antialiasing: true
                                        readonly property color strokeColor: panel.warningColor
                                        onStrokeColorChanged: requestPaint()
                                        onAvailableChanged: if (available) requestPaint()
                                        onVisibleChanged: if (visible) requestPaint()
                                        Component.onCompleted: requestPaint()
                                        onPaint: {
                                            const ctx = getContext("2d")
                                            ctx.clearRect(0, 0, width, height)
                                            ctx.strokeStyle = strokeColor
                                            ctx.fillStyle = strokeColor
                                            ctx.lineWidth = 1.5
                                            ctx.lineJoin = "round"
                                            ctx.lineCap = "round"
                                            ctx.beginPath()
                                            ctx.moveTo(9, 2.2)
                                            ctx.lineTo(16.2, 14.8)
                                            ctx.lineTo(1.8, 14.8)
                                            ctx.closePath()
                                            ctx.stroke()
                                            // Exclamation mark
                                            ctx.beginPath()
                                            ctx.moveTo(9, 6.8)
                                            ctx.lineTo(9, 10.6)
                                            ctx.stroke()
                                            ctx.beginPath()
                                            ctx.arc(9, 12.7, 0.9, 0, Math.PI * 2)
                                            ctx.fill()
                                        }
                                    }

                                    // 4. Fallback icon for documents, audio, files, or loading media.
                                    Item {
                                        anchors.fill: parent
                                        visible: !attachmentRow.item.isMissing
                                            && attachmentRow.thumbCacheKey.length === 0
                                            && !(attachmentRow.useDirectImage && directThumbImage.status === Image.Ready)

                                        FileKindIcon {
                                            anchors.centerIn: parent
                                            scale: 1.25
                                            kind: attachmentRow.item.isImage
                                                ? "image"
                                                : (attachmentRow.item.isVideo
                                                    ? "video"
                                                    : (attachmentRow.item.format === "CANVAS" ? "canvas" : "file"))
                                            foreground: panel.palette.windowText
                                        }
                                    }

                                    // 5. Crisp play indicator badge over video thumbnails.
                                    Rectangle {
                                        visible: !attachmentRow.item.isMissing && attachmentRow.item.isVideo
                                        anchors.centerIn: parent
                                        width: 18
                                        height: 18
                                        radius: 9
                                        color: Qt.alpha("#000000", 0.58)
                                        border.width: 1
                                        border.color: Qt.alpha("#ffffff", 0.32)

                                        Canvas {
                                            anchors.centerIn: parent
                                            width: 8
                                            height: 8
                                            antialiasing: true
                                            onAvailableChanged: if (available) requestPaint()
                                            onVisibleChanged: if (visible) requestPaint()
                                            Component.onCompleted: requestPaint()
                                            onPaint: {
                                                const ctx = getContext("2d")
                                                ctx.clearRect(0, 0, width, height)
                                                ctx.fillStyle = "#ffffff"
                                                ctx.beginPath()
                                                ctx.moveTo(2.4, 1.3)
                                                ctx.lineTo(6.9, 4.0)
                                                ctx.lineTo(2.4, 6.7)
                                                ctx.closePath()
                                                ctx.fill()
                                            }
                                        }
                                    }
                                }

                                // Filename + metadata column.
                                ColumnLayout {
                                    Layout.fillWidth: true
                                    Layout.minimumWidth: 0
                                    Layout.alignment: Qt.AlignVCenter
                                    spacing: 3

                                    RowLayout {
                                        Layout.fillWidth: true
                                        spacing: 5

                                        Text {
                                            Layout.fillWidth: true
                                            Layout.minimumWidth: 0
                                            text: attachmentRow.item.fileName || attachmentRow.item.reference || qsTr("Untitled")
                                            textFormat: Text.PlainText
                                            elide: Text.ElideMiddle
                                            font.pixelSize: 13
                                            font.weight: Font.Medium
                                            color: attachmentRow.item.isMissing
                                                ? panel.warningColor
                                                : panel.palette.windowText
                                        }

                                        // Occurrence count pill (shows current/total when actively cycling; clicking cycles without triggering double-click preview).
                                        Rectangle {
                                            visible: (attachmentRow.item.occurrenceCount || 0) > 1
                                            Layout.alignment: Qt.AlignVCenter
                                            implicitWidth: occCountText.implicitWidth + 8
                                            implicitHeight: 16
                                            radius: 8
                                            color: attachmentRow.isSelected
                                                ? Qt.alpha(selectionColors.accent, panel.darkMode ? 0.28 : 0.18)
                                                : Qt.alpha(panel.palette.windowText,
                                                           occPillMouse.containsMouse
                                                               ? (panel.darkMode ? 0.18 : 0.14)
                                                               : (panel.darkMode ? 0.12 : 0.08))

                                            Text {
                                                id: occCountText
                                                anchors.centerIn: parent
                                                text: attachmentRow.isSelected
                                                    ? qsTr("%1/%2").arg(attachmentRow.activeOccIndex + 1).arg(attachmentRow.item.occurrenceCount)
                                                    : qsTr("×%1").arg(attachmentRow.item.occurrenceCount)
                                                textFormat: Text.PlainText
                                                font.pixelSize: 10
                                                font.weight: Font.DemiBold
                                                color: attachmentRow.isSelected
                                                    ? panel.palette.windowText
                                                    : Qt.alpha(panel.palette.windowText, 0.68)
                                            }

                                            MouseArea {
                                                id: occPillMouse
                                                anchors.fill: parent
                                                hoverEnabled: true
                                                cursorShape: Qt.PointingHandCursor
                                                onClicked: function(mouse) {
                                                    mouse.accepted = true
                                                    panel.jumpToAttachment(attachmentRow.item, true)
                                                }
                                                onDoubleClicked: function(mouse) {
                                                    mouse.accepted = true
                                                    panel.jumpToAttachment(attachmentRow.item, true)
                                                }
                                            }
                                        }
                                    }

                                    RowLayout {
                                        Layout.fillWidth: true
                                        spacing: 5

                                        // Explicit "Missing" tag for broken paths.
                                        Rectangle {
                                            visible: attachmentRow.item.isMissing
                                            Layout.alignment: Qt.AlignVCenter
                                            implicitWidth: missingTagLabel.implicitWidth + 8
                                            implicitHeight: 15
                                            radius: 4
                                            color: Qt.alpha(panel.warningColor, panel.darkMode ? 0.22 : 0.16)

                                            Text {
                                                id: missingTagLabel
                                                anchors.centerIn: parent
                                                text: qsTr("Missing")
                                                textFormat: Text.PlainText
                                                font.pixelSize: 10
                                                font.weight: Font.DemiBold
                                                color: panel.warningColor
                                            }
                                        }

                                        Text {
                                            Layout.fillWidth: true
                                            Layout.minimumWidth: 0
                                            text: panel.metadataSubline(attachmentRow.item)
                                            textFormat: Text.PlainText
                                            elide: Text.ElideMiddle
                                            font.pixelSize: 11
                                            color: attachmentRow.item.isMissing
                                                ? Qt.alpha(panel.palette.windowText, 0.56)
                                                : Qt.alpha(panel.palette.windowText, 0.52)
                                        }
                                    }
                                }

                                // Compact hover action buttons (Quick Preview + More menu).
                                Row {
                                    Layout.alignment: Qt.AlignVCenter
                                    spacing: 2
                                    visible: attachmentRow.showActionButtons

                                    // Quick Preview button for previewable images & videos.
                                    Item {
                                        id: previewButton
                                        visible: !!attachmentRow.item.canPreview
                                        width: 24
                                        height: 24

                                        HoverHandler {
                                            id: previewBtnHover
                                            cursorShape: Qt.PointingHandCursor
                                        }

                                        ButtonTooltip {
                                            anchorItem: previewButton
                                            hoverHost: panel.editorHost
                                            hoverSource: "tab"
                                            hoverKey: "button:attachment-preview-" + attachmentRow.index
                                            hovered: previewButton.visible && previewBtnHover.hovered && !previewBtnMouse.pressed
                                            text: qsTr("Quick Preview")
                                        }

                                        Rectangle {
                                            anchors.fill: parent
                                            radius: 6
                                            color: Qt.alpha(panel.palette.windowText,
                                                            previewBtnMouse.pressed
                                                                ? AppearanceSettings.pressedBackgroundOpacity
                                                                : (previewBtnHover.hovered ? AppearanceSettings.hoverBackgroundOpacity : 0))
                                        }

                                        Canvas {
                                            anchors.centerIn: parent
                                            width: 14
                                            height: 14
                                            antialiasing: true
                                            readonly property color iconColor: Qt.alpha(panel.palette.windowText,
                                                previewBtnHover.hovered ? 0.92 : 0.65)
                                            onIconColorChanged: requestPaint()
                                            onAvailableChanged: if (available) requestPaint()
                                            onVisibleChanged: if (visible) requestPaint()
                                            Component.onCompleted: requestPaint()
                                            onPaint: {
                                                const ctx = getContext("2d")
                                                ctx.clearRect(0, 0, width, height)
                                                ctx.strokeStyle = iconColor
                                                ctx.lineWidth = 1.3
                                                ctx.lineCap = "round"
                                                ctx.lineJoin = "round"
                                                // Eye icon
                                                ctx.beginPath()
                                                ctx.moveTo(1.4, 7)
                                                ctx.quadraticCurveTo(7, 2.2, 12.6, 7)
                                                ctx.quadraticCurveTo(7, 11.8, 1.4, 7)
                                                ctx.stroke()
                                                ctx.beginPath()
                                                ctx.arc(7, 7, 1.9, 0, Math.PI * 2)
                                                ctx.stroke()
                                            }
                                        }

                                        MouseArea {
                                            id: previewBtnMouse
                                            anchors.fill: parent
                                            cursorShape: Qt.PointingHandCursor
                                            onClicked: function(mouse) {
                                                mouse.accepted = true
                                                panel.triggerPreview(attachmentRow.item)
                                            }
                                        }
                                    }

                                    // Context menu ("⋯") button.
                                    Item {
                                        id: moreButton
                                        width: 24
                                        height: 24

                                        HoverHandler {
                                            id: moreBtnHover
                                            cursorShape: Qt.PointingHandCursor
                                        }

                                        ButtonTooltip {
                                            anchorItem: moreButton
                                            hoverHost: panel.editorHost
                                            hoverSource: "tab"
                                            hoverKey: "button:attachment-more-" + attachmentRow.index
                                            hovered: moreButton.visible && moreBtnHover.hovered && !moreBtnMouse.pressed && !panel.contextMenuOpen
                                            text: qsTr("More Actions")
                                        }

                                        Rectangle {
                                            anchors.fill: parent
                                            radius: 6
                                            color: Qt.alpha(panel.palette.windowText,
                                                            moreBtnMouse.pressed
                                                                ? AppearanceSettings.pressedBackgroundOpacity
                                                                : (moreBtnHover.hovered ? AppearanceSettings.hoverBackgroundOpacity : 0))
                                        }

                                        Row {
                                            anchors.centerIn: parent
                                            spacing: 2.5
                                            Repeater {
                                                model: 3
                                                Rectangle {
                                                    width: 2.5
                                                    height: 2.5
                                                    radius: 1.25
                                                    color: Qt.alpha(panel.palette.windowText,
                                                                    moreBtnHover.hovered ? 0.92 : 0.65)
                                                }
                                            }
                                        }

                                        MouseArea {
                                            id: moreBtnMouse
                                            anchors.fill: parent
                                            cursorShape: Qt.PointingHandCursor
                                            onClicked: function(mouse) {
                                                mouse.accepted = true
                                                panel.openContextMenu(moreButton, attachmentRow.item, null)
                                            }
                                        }
                                    }
                                }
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
