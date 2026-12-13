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
    property string dockSide: "none" // "none" | "left" | "right"
    readonly property bool docked: dockSide !== "none"
    // Room the docked titlebar leaves for the host sidebar's toggle button.
    property real titleBarLeadingInset: 0
    property real titleBarTrailingInset: 0
    property bool showHeader: true
    property real contentOpacity: 1
    property var attachments: []
    property int missingCount: 0
    property string noteKey: ""
    property bool canvasDocument: false
    property real devicePixelRatio: 1.0
    property bool allowRemoteMedia: true
    property real preferredFloatingWidth: 308
    property MediaImageStore videoThumbnailStore: null
    property int videoThumbnailGeneration: 0
    // Shared FileSnapshots renderer (the hover preview's page snapshots), keyed by file URL.
    property var fileSnapshots: null
    property var documentSnapshots: ({})

    property string searchQuery: ""
    property bool gridMode: false
    property bool showFileName: true
    property bool showFileType: true
    property bool showFileSize: true
    property var selectedFilters: []
    property string selectedAttachmentId: ""
    property string activePreviewKey: ""
    property var occurrenceCursorById: ({})
    property var contextMenuAttachment: null
    property int thumbnailGeneration: 1
    property int thumbnailRevision: 0
    property var thumbnailMetrics: ({})

    readonly property bool darkMode: AppearanceSettings.darkTheme
    readonly property int gridThumbnailDecodeWidth: 320
    readonly property bool contextMenuOpen: itemContextMenu.visible || headerContextMenu.visible || settingsPopup.visible
    readonly property Item horizontalScrollExcludedItem:
        (visible && filterScroller.contentWidth > filterScroller.width + 1) ? filterScroller : null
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

    signal jumpRequested(var occurrence)
    signal previewRequested(var attachment, var previewSequence)
    signal openFileRequested(var attachment)
    signal locateMissingCardRequested(string cardId)
    signal copyTextRequested(string text)
    signal revealRequested(string fileUrl)
    signal itemHoverEntered(var attachment, var rowItem)
    signal itemHoverExited(string attachmentKey, var rowItem)
    signal hoverPreviewDismissRequested(bool immediate, bool recordAcceleration)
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

    Connections {
        target: panel.fileSnapshots
        function onSnapshotReady(fileUrl, kind, snapshot) {
            if (kind !== "markdown" || !fileUrl || !snapshot)
                return
            if (!(panel.attachments || []).some(item => panel.isMarkdownDocument(item) && item.fileUrl === fileUrl))
                return
            const next = Object.assign({}, panel.documentSnapshots)
            next[fileUrl] = snapshot
            panel.documentSnapshots = next
        }
    }

    Connections {
        target: panel.videoThumbnailStore
        function onMediaUpdated(generation, freshnessKey) {
            if (generation !== panel.videoThumbnailGeneration)
                return
            panel.thumbnailRevision += 1
            panel.refreshThumbnails(freshnessKey)
        }
    }

    onNoteKeyChanged: {
        hoverPreviewDismissRequested(true, false)
        selectedAttachmentId = ""
        occurrenceCursorById = ({})
        searchQuery = ""
        selectedFilters = []
        filterScroller.contentX = 0
        thumbnailGeneration += 1
        thumbnailStore.setNoteGeneration(thumbnailGeneration)
        thumbnailMetrics = ({})
        documentSnapshots = ({})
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

    onFilteredAttachmentsChanged: {
        if (activePreviewKey.length > 0) {
            const stillVisible = filteredAttachments.some(item =>
                item && ((item.id || item.fileUrl || "") === activePreviewKey)
                && !item.isMissing
                && !!(item.fileUrl && item.fileUrl.length > 0)
                && (!item.isRemote || panel.allowRemoteMedia)
                && (item.isImage || item.isVideo)
            )
            if (!stillVisible)
                hoverPreviewDismissRequested(true, false)
        }
    }

    onAllowRemoteMediaChanged: {
        if (!allowRemoteMedia && activePreviewKey.length > 0)
            hoverPreviewDismissRequested(true, false)
    }

    onVisibleChanged: {
        if (visible)
            Qt.callLater(refreshThumbnails)
        else
            hoverPreviewDismissRequested(true, false)
    }

    onDevicePixelRatioChanged: Qt.callLater(refreshThumbnails)
    onGridModeChanged: {
        hoverPreviewDismissRequested(true, false)
        Qt.callLater(refreshThumbnails)
    }
    onVideoThumbnailStoreChanged: Qt.callLater(refreshThumbnails)
    onVideoThumbnailGenerationChanged: Qt.callLater(refreshThumbnails)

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
            const useEditorVideoStore = item.isVideo && videoThumbnailStore
            const store = useEditorVideoStore ? videoThumbnailStore : thumbnailStore
            const res = store.requestMedia(
                item.fileUrl,
                item.freshnessKey,
                useEditorVideoStore ? videoThumbnailGeneration : thumbnailGeneration,
                gridMode ? gridThumbnailDecodeWidth : 84,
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
        if (!onlyFreshnessKey)
            refreshDocumentSnapshots()
    }

    function isMarkdownDocument(item): bool {
        if (!item || item.isMissing || item.isRemote || !item.fileUrl || item.isImage || item.isVideo)
            return false
        const fmt = (item.format || "").toUpperCase()
        return fmt === "MD" || fmt === "MARKDOWN"
    }

    // Markdown attachments show the same page snapshot as their hover preview.
    function refreshDocumentSnapshots() {
        if (!fileSnapshots)
            return
        const next = ({})
        const toCapture = []
        for (const item of attachments || []) {
            if (!isMarkdownDocument(item) || next[item.fileUrl] !== undefined)
                continue
            const cached = fileSnapshots.cached(item.fileUrl, "markdown")
            if (cached) {
                next[item.fileUrl] = cached
            } else {
                // Keep showing the previous snapshot until the re-render lands.
                const previous = documentSnapshots[item.fileUrl]
                next[item.fileUrl] = previous && previous.status === "ready" ? previous : { status: "loading" }
                toCapture.push(item.fileUrl)
            }
        }
        documentSnapshots = next
        // Queue in reverse with priority so the first rows render first.
        for (let i = toCapture.length - 1; i >= 0; --i)
            fileSnapshots.queueCapture(toCapture[i], "markdown", true, "attachments")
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
            jumpRequested(occ)
    }

    // Canvas only: the row stays selected while its card (or the folder holding it) is selected on the canvas.
    function syncSelectionWithCanvas(isCardSelected) {
        if (!canvasDocument || selectedAttachmentId.length === 0)
            return
        const item = attachments.find(attachment => attachment.id === selectedAttachmentId)
        const occurrence = activeOccurrenceFor(item)
        if (!occurrence || !isCardSelected(occurrence.cardId))
            selectedAttachmentId = ""
    }

    // The name and its extension, so the row can fade the extension.
    function fileNameParts(item) {
        const name = item?.fileName || item?.reference || qsTr("Untitled")
        const dot = item?.fileName ? name.lastIndexOf(".") : -1
        return dot > 0 ? [name.slice(0, dot), name.slice(dot)] : [name, ""]
    }

    function activeOccurrenceFor(item) {
        if (!item || !item.occurrences || item.occurrences.length === 0)
            return null
        const idx = occurrenceCursorById[item.id]
        const clamped = (idx !== undefined && idx >= 0 && idx < item.occurrences.length) ? idx : 0
        return item.occurrences[clamped]
    }

    function itemVisibleInView(rowItem) {
        const view = gridMode ? attachmentsGrid : attachmentsList
        if (!rowItem || !view || !view.visible || view.height <= 0 || view.width <= 0)
            return false
        if (rowItem.parent !== view.contentItem)
            return false
        const topLeft = rowItem.mapToItem(view, 0, 0)
        return topLeft.y + rowItem.height > 0 && topLeft.y < view.height
    }

    function triggerPreview(item) {
        if (!item)
            return
        hoverPreviewDismissRequested(true, false)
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
        hoverPreviewDismissRequested(true, false)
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
        if (showFileType && item.format && item.format.length > 0)
            parts.push(item.format)
        if (item.isRemote) {
            if (showFileSize)
                parts.push(item.host && item.host.length > 0 ? item.host : qsTr("Remote"))
        } else if (showFileSize && item.sizeText && item.sizeText.length > 0) {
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
            readonly property string relinkCardId: {
                if (!panel.canvasDocument || !itemContextMenu.targetItem || !itemContextMenu.targetItem.isMissing)
                    return ""
                const occ = panel.activeOccurrenceFor(itemContextMenu.targetItem)
                return (occ && occ.cardId && !(occ.rawMarkdown && occ.rawMarkdown.length > 0)) ? occ.cardId : ""
            }
            text: qsTr("Locate File…")
            visible: relinkCardId.length > 0
            height: visible ? implicitHeight : 0
            onTriggered: panel.locateMissingCardRequested(relinkCardId)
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
            // Canvas file cards have no Markdown source.
            readonly property string markdown: panel.activeOccurrenceFor(itemContextMenu.targetItem)?.rawMarkdown
                || itemContextMenu.targetItem?.markdownSyntax || ""
            text: qsTr("Copy Markdown Link")
            visible: markdown.length > 0
            height: visible ? implicitHeight : 0
            onTriggered: panel.copyTextRequested(markdown)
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
                    property string startedDockSide: "none"

                    function scenePoint(mouse) {
                        return panel.dragCoordinateSpace
                            ? headerDragArea.mapToItem(panel.dragCoordinateSpace, mouse.x, mouse.y)
                            : Qt.point(mouse.x, mouse.y)
                    }

                    onPressed: function(mouse) {
                        if (mouse.button === Qt.RightButton
                                || (Qt.platform.os === "osx" && mouse.button === Qt.LeftButton && (mouse.modifiers & Qt.MetaModifier))) {
                            panel.hoverPreviewDismissRequested(true, false)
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
                        text: qsTr("Attachments")
                        textFormat: Text.PlainText
                        font.pixelSize: 13
                        font.weight: Font.DemiBold
                        color: panel.palette.windowText
                        Layout.alignment: Qt.AlignVCenter
                    }

                    Item { Layout.fillWidth: true }

                    // Settings button opening view mode and label visibility popup.
                    ToolButton {
                        id: settingsButton
                        implicitWidth: 26
                        implicitHeight: 26
                        padding: 0
                        hoverEnabled: true
                        focusPolicy: Qt.TabFocus
                        Accessible.name: qsTr("Attachment Display Settings")
                        onClicked: {
                            if (settingsPopup.opened)
                                settingsPopup.close()
                            else
                                settingsPopup.open()
                        }

                        HoverHandler {
                            cursorShape: Qt.PointingHandCursor
                        }

                        ButtonTooltip {
                            anchorItem: settingsButton
                            hoverHost: panel.editorHost
                            hoverSource: "tab"
                            hoverKey: "button:attachments-settings"
                            hovered: settingsButton.visible && settingsButton.hovered && !settingsButton.down && !settingsPopup.visible
                            text: settingsButton.Accessible.name
                        }

                        background: Rectangle {
                            radius: height / 2
                            color: settingsPopup.visible
                                ? Qt.alpha(selectionColors.accent, AppearanceSettings.selectedBackgroundOpacity)
                                : Qt.alpha(panel.palette.windowText,
                                           settingsButton.down
                                               ? AppearanceSettings.pressedBackgroundOpacity
                                               : (settingsButton.hovered ? AppearanceSettings.hoverBackgroundOpacity : 0))
                            Behavior on color {
                                ColorAnimation { duration: 130; easing.type: Easing.OutCubic }
                            }
                        }

                        contentItem: Item {
                            ControlsImpl.ColorImage {
                                anchors.centerIn: parent
                                width: 14
                                height: 14
                                color: panel.palette.windowText
                                opacity: settingsButton.hovered || settingsPopup.visible ? 0.9 : 0.62
                                source: "qrc:/qt/qml/Notes/Editor/assets/lucide/settings.svg"
                            }
                        }

                        Popup {
                            id: settingsPopup
                            x: Math.round(settingsButton.width - width)
                            y: settingsButton.height + 6
                            width: 196
                            padding: 10
                            closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutsideParent
                            onOpened: panel.hoverPreviewDismissRequested(true, false)

                            background: Item {
                                Rectangle {
                                    id: settingsPopupCard
                                    anchors.fill: parent
                                    radius: 9
                                    antialiasing: true
                                    color: panel.darkMode
                                        ? Qt.tint(panel.palette.window, Qt.alpha("#ffffff", 0.08))
                                        : panel.palette.base
                                    border.width: 1
                                    border.color: Qt.alpha(panel.palette.windowText, panel.darkMode ? 0.16 : 0.14)
                                }

                                MultiEffect {
                                    anchors.fill: settingsPopupCard
                                    source: settingsPopupCard
                                    visible: settingsPopup.visible
                                    autoPaddingEnabled: true
                                    shadowEnabled: true
                                    shadowColor: Qt.alpha("#000000", panel.darkMode ? 0.44 : 0.16)
                                    shadowOpacity: 1.0
                                    shadowBlur: 0.6
                                    blurMax: 20
                                    shadowHorizontalOffset: 0
                                    shadowVerticalOffset: 4
                                }
                            }

                            contentItem: ColumnLayout {
                                spacing: 8

                                Text {
                                    text: qsTr("View")
                                    textFormat: Text.PlainText
                                    font.pixelSize: 11
                                    font.weight: Font.DemiBold
                                    color: Qt.alpha(panel.palette.windowText, 0.55)
                                }

                                ButtonGroup { id: viewModeGroup }

                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: 4

                                    Repeater {
                                        model: [qsTr("List"), qsTr("Grid")]

                                        T.Button {
                                            id: viewModeButton
                                            required property int index
                                            required property string modelData

                                            Layout.fillWidth: true
                                            text: modelData
                                            font.pixelSize: 11
                                            implicitHeight: 26
                                            hoverEnabled: true
                                            checkable: true
                                            checked: panel.gridMode === (index === 1)
                                            ButtonGroup.group: viewModeGroup
                                            Accessible.description: qsTr("Attachments view mode")
                                            onClicked: panel.gridMode = index === 1

                                            HoverHandler {
                                                cursorShape: Qt.PointingHandCursor
                                            }

                                            contentItem: Text {
                                                text: viewModeButton.text
                                                font.pixelSize: viewModeButton.font.pixelSize
                                                font.weight: viewModeButton.checked ? Font.DemiBold : Font.Medium
                                                color: Qt.alpha(panel.palette.windowText, viewModeButton.checked ? 1 : 0.72)
                                                horizontalAlignment: Text.AlignHCenter
                                                verticalAlignment: Text.AlignVCenter
                                            }

                                            background: Rectangle {
                                                radius: 6
                                                color: viewModeButton.checked
                                                    ? Qt.alpha(selectionColors.accent, panel.darkMode ? 0.24 : 0.16)
                                                    : Qt.alpha(panel.palette.windowText,
                                                               viewModeButton.down ? AppearanceSettings.pressedBackgroundOpacity
                                                                   : (viewModeButton.hovered ? AppearanceSettings.hoverBackgroundOpacity : (panel.darkMode ? 0.06 : 0.045)))
                                                border.width: viewModeButton.checked ? 1 : 0
                                                border.color: selectionColors.border
                                            }
                                        }
                                    }
                                }

                                Rectangle {
                                    Layout.fillWidth: true
                                    Layout.preferredHeight: 1
                                    color: Qt.alpha(panel.palette.windowText, panel.darkMode ? 0.09 : 0.08)
                                }

                                Text {
                                    text: qsTr("Labels")
                                    textFormat: Text.PlainText
                                    font.pixelSize: 11
                                    font.weight: Font.DemiBold
                                    color: Qt.alpha(panel.palette.windowText, 0.55)
                                }

                                ColumnLayout {
                                    Layout.fillWidth: true
                                    spacing: 2

                                    Repeater {
                                        model: [
                                            { id: "fileName", label: qsTr("Filename") },
                                            { id: "fileType", label: qsTr("File type") },
                                            { id: "fileSize", label: qsTr("File size") }
                                        ]

                                        delegate: Rectangle {
                                            id: toggleRow
                                            required property var modelData
                                            readonly property bool isChecked: modelData.id === "fileName"
                                                ? panel.showFileName
                                                : (modelData.id === "fileType" ? panel.showFileType : panel.showFileSize)

                                            Layout.fillWidth: true
                                            Layout.preferredHeight: 26
                                            radius: 6
                                            color: toggleRowMouse.containsPress
                                                ? Qt.alpha(panel.palette.windowText, AppearanceSettings.pressedBackgroundOpacity)
                                                : (toggleRowMouse.containsMouse
                                                    ? Qt.alpha(panel.palette.windowText, AppearanceSettings.hoverBackgroundOpacity)
                                                    : "transparent")

                                            RowLayout {
                                                anchors.fill: parent
                                                anchors.leftMargin: 6
                                                anchors.rightMargin: 6
                                                spacing: 8

                                                Rectangle {
                                                    width: 14
                                                    height: 14
                                                    radius: 4
                                                    antialiasing: true
                                                    color: toggleRow.isChecked
                                                        ? selectionColors.accent
                                                        : "transparent"
                                                    border.width: 1
                                                    border.color: toggleRow.isChecked
                                                        ? selectionColors.accent
                                                        : Qt.alpha(panel.palette.windowText, 0.32)

                                                    Canvas {
                                                        visible: toggleRow.isChecked
                                                        anchors.centerIn: parent
                                                        width: 9
                                                        height: 9
                                                        antialiasing: true
                                                        onVisibleChanged: if (visible) requestPaint()
                                                        Component.onCompleted: requestPaint()
                                                        onPaint: {
                                                            const ctx = getContext("2d")
                                                            ctx.clearRect(0, 0, width, height)
                                                            ctx.strokeStyle = "#ffffff"
                                                            ctx.lineWidth = 1.6
                                                            ctx.lineCap = "round"
                                                            ctx.lineJoin = "round"
                                                            ctx.beginPath()
                                                            ctx.moveTo(1.6, 4.7)
                                                            ctx.lineTo(3.7, 6.9)
                                                            ctx.lineTo(7.5, 2.3)
                                                            ctx.stroke()
                                                        }
                                                    }
                                                }

                                                Text {
                                                    Layout.fillWidth: true
                                                    text: toggleRow.modelData.label
                                                    textFormat: Text.PlainText
                                                    font.pixelSize: 12
                                                    color: panel.palette.windowText
                                                }
                                            }

                                            MouseArea {
                                                id: toggleRowMouse
                                                anchors.fill: parent
                                                hoverEnabled: true
                                                cursorShape: Qt.PointingHandCursor
                                                onClicked: {
                                                    if (toggleRow.modelData.id === "fileName")
                                                        panel.showFileName = !panel.showFileName
                                                    else if (toggleRow.modelData.id === "fileType")
                                                        panel.showFileType = !panel.showFileType
                                                    else if (toggleRow.modelData.id === "fileSize")
                                                        panel.showFileSize = !panel.showFileSize
                                                }
                                            }
                                        }
                                    }
                                }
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

            // Compact Search & Filter Bar.
            ColumnLayout {
                Layout.fillWidth: true
                Layout.fillHeight: false
                Layout.bottomMargin: 8
                spacing: 7

                RowLayout {
                    Layout.fillWidth: true
                    Layout.leftMargin: 10
                    Layout.rightMargin: 10
                    Layout.preferredHeight: 28
                    spacing: 6

                    SearchField {
                        id: searchField
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        Layout.minimumWidth: 0
                        placeholderText: qsTr("Filter attachments…")
                        palette: panel.palette
                        darkMode: panel.darkMode
                        onTextChanged: panel.searchQuery = text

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

                            delegate: Item {
                                id: filterChip
                                required property var modelData
                                readonly property bool active: modelData.id === "all"
                                    ? panel.selectedFilters.length === 0
                                    : panel.selectedFilters.includes(modelData.id)
                                readonly property bool isWarn: modelData.id === "missing" && modelData.count > 0

                                width: chipRow.implicitWidth + 14
                                height: 22

                                Rectangle {
                                    anchors.fill: parent
                                    scale: chipMouse.containsPress ? 0.94 : 1.0
                                    radius: 11
                                    antialiasing: true
                                    color: filterChip.active
                                        ? Qt.alpha(filterChip.isWarn ? panel.warningColor : selectionColors.accent,
                                                   panel.darkMode ? 0.24 : 0.16)
                                        : Qt.alpha(panel.palette.windowText,
                                                   chipMouse.containsPress
                                                       ? AppearanceSettings.pressedBackgroundOpacity
                                                       : (chipMouse.containsMouse
                                                           ? AppearanceSettings.hoverBackgroundOpacity
                                                           : (panel.darkMode ? 0.06 : 0.045)))
                                    border.width: filterChip.active ? 1 : 0
                                    border.color: filterChip.isWarn
                                        ? Qt.alpha(panel.warningColor, 0.55)
                                        : selectionColors.border

                                    Behavior on scale {
                                        NumberAnimation { duration: 110; easing.type: Easing.OutCubic }
                                    }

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

            // Hairline separator below filter header; shown only once the content is scrolled.
            ScrollEdgeHairline {
                Layout.fillWidth: true
                Layout.preferredHeight: 1
                flickable: panel.gridMode ? attachmentsGrid : attachmentsList
                darkMode: panel.darkMode
                baseColor: panel.palette.windowText
            }

            // Main content area: empty states or scrollable attachments.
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
                        text: panel.canvasDocument
                            ? qsTr("Images, videos, and files on this canvas will appear here.")
                            : qsTr("Images, videos, and linked files in this note will appear here.")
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
                    property real lastScrollY: 0
                    visible: !panel.gridMode && count > 0
                    anchors.fill: parent
                    clip: true
                    topMargin: 6
                    bottomMargin: 10
                    spacing: 2
                    boundsBehavior: Flickable.StopAtBounds
                    model: panel.gridMode ? null : panel.filteredAttachments

                    onContentYChanged: {
                        if (Math.abs(contentY - lastScrollY) > 0.5) {
                            lastScrollY = contentY
                            panel.hoverPreviewDismissRequested(false, true)
                        }
                    }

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
                        readonly property string hoverKey: item ? (item.id || item.fileUrl || "") : ""
                        readonly property bool hovered: rowHover.hovered && !panel.contextMenuOpen
                        readonly property bool gridTile: GridView.view === attachmentsGrid
                        readonly property int sideInset: gridTile ? 4 : 6
                        readonly property bool isSelected: panel.selectedAttachmentId === item.id
                        readonly property bool isContextOpen: panel.contextMenuOpen
                            && panel.contextMenuAttachment
                            && panel.contextMenuAttachment.id === item.id
                        readonly property var thumbMetric: item.freshnessKey
                            ? panel.thumbnailMetrics[item.freshnessKey]
                            : null
                        readonly property string thumbCacheKey: (thumbMetric && thumbMetric.status === "ready"
                                                                 && !thumbMetric.isPlaceholder && thumbMetric.cacheKey)
                            ? thumbMetric.cacheKey
                            : ""
                        readonly property var documentSnapshot: panel.isMarkdownDocument(item)
                            ? panel.documentSnapshots[item.fileUrl] : null
                        readonly property string documentSnapshotUrl: documentSnapshot && documentSnapshot.status === "ready"
                            ? (documentSnapshot.url || "") : ""
                        readonly property bool useDirectImage: !item.isMissing && item.isImage && item.fileUrl.length > 0
                            && (item.isRemote ? panel.allowRemoteMedia : item.format === "SVG")
                        readonly property int activeOccIndex: {
                            const idx = panel.occurrenceCursorById[item.id]
                            if (idx !== undefined && idx >= 0 && idx < (item.occurrenceCount || 1))
                                return idx
                            return 0
                        }
                        property string lastHoveredKey: ""

                        width: gridTile ? attachmentsGrid.cellWidth : attachmentsList.width
                        height: gridTile ? attachmentsGrid.cellHeight - 8 : 58

                        Accessible.role: Accessible.ListItem
                        Accessible.name: item.isMissing
                            ? qsTr("%1 (Missing)").arg(item.fileName || item.reference)
                            : (item.fileName || item.reference)
                        Accessible.onPressAction: panel.jumpToAttachment(item, true)

                        onHoveredChanged: {
                            if (hovered && hoverKey.length > 0) {
                                lastHoveredKey = hoverKey
                                panel.itemHoverEntered(item, attachmentRow)
                            } else if (!hovered && lastHoveredKey.length > 0) {
                                const exitedKey = lastHoveredKey
                                lastHoveredKey = ""
                                panel.itemHoverExited(exitedKey, attachmentRow)
                            }
                        }

                        onHoverKeyChanged: {
                            if (lastHoveredKey.length > 0 && hoverKey !== lastHoveredKey) {
                                const exitedKey = lastHoveredKey
                                lastHoveredKey = ""
                                panel.itemHoverExited(exitedKey, attachmentRow)
                                if (hovered && hoverKey.length > 0) {
                                    lastHoveredKey = hoverKey
                                    panel.itemHoverEntered(item, attachmentRow)
                                }
                            }
                        }

                        Component.onDestruction: {
                            if (lastHoveredKey.length > 0)
                                panel.itemHoverExited(lastHoveredKey, attachmentRow)
                        }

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
                            anchors.leftMargin: attachmentRow.sideInset
                            anchors.rightMargin: attachmentRow.sideInset
                            acceptedButtons: Qt.LeftButton
                            cursorShape: Qt.PointingHandCursor
                            onPressed: panel.hoverPreviewDismissRequested(true, false)
                            onClicked: function(mouse) {
                                if (Qt.platform.os === "osx" && (mouse.modifiers & Qt.MetaModifier)) {
                                    panel.openContextMenu(attachmentRow, attachmentRow.item,
                                                          Qt.point(mouse.x + attachmentRow.sideInset, mouse.y))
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
                            anchors.leftMargin: attachmentRow.sideInset
                            anchors.rightMargin: attachmentRow.sideInset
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
                                if (rowHover.hovered || attachmentRow.isContextOpen) {
                                    return Qt.alpha(panel.palette.windowText, AppearanceSettings.hoverBackgroundOpacity)
                                }
                                if (attachmentRow.item.isMissing) {
                                    return Qt.alpha(panel.warningColor, panel.darkMode ? 0.055 : 0.045)
                                }
                                return attachmentRow.gridTile
                                    ? Qt.alpha(panel.palette.windowText, panel.darkMode ? 0.045 : 0.035)
                                    : "transparent"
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

                            GridLayout {
                                anchors.fill: parent
                                anchors.leftMargin: attachmentRow.gridTile ? 6 : 8
                                anchors.rightMargin: anchors.leftMargin
                                anchors.topMargin: attachmentRow.gridTile ? 6 : 0
                                anchors.bottomMargin: anchors.topMargin
                                columns: attachmentRow.gridTile ? 1 : 2
                                columnSpacing: 10
                                rowSpacing: 6

                                Rectangle {
                                    id: thumbBox
                                    readonly property bool hasThumbnail: cachedThumbImage.visible
                                        || directThumbImage.visible || documentThumbImage.visible
                                    Layout.fillWidth: attachmentRow.gridTile
                                    Layout.preferredWidth: 40
                                    Layout.preferredHeight: attachmentRow.gridTile ? attachmentsGrid.thumbnailHeight : 40
                                    Layout.minimumHeight: Layout.preferredHeight
                                    Layout.maximumHeight: Layout.preferredHeight
                                    Layout.alignment: Qt.AlignVCenter
                                    radius: 7
                                    clip: true
                                    antialiasing: true
                                    color: hasThumbnail ? "transparent" : attachmentRow.item.isMissing
                                        ? Qt.alpha(panel.warningColor, panel.darkMode ? 0.16 : 0.13)
                                        : Qt.alpha(panel.palette.windowText, panel.darkMode ? 0.09 : 0.06)
                                    // Document pages keep the hairline so a page matching the panel color still reads as a tile.
                                    border.width: hasThumbnail && !documentThumbImage.visible ? 0 : 1
                                    border.color: attachmentRow.item.isMissing
                                        ? Qt.alpha(panel.warningColor, 0.45)
                                        : Qt.alpha(panel.palette.windowText, panel.darkMode ? 0.10 : 0.08)

                                    // 1. Local image or local video poster decoded off-thread via MediaImageStore.
                                    RoundedMediaImage {
                                        id: cachedThumbImage
                                        anchors.fill: thumbBox
                                        anchors.margins: 1
                                        visible: !attachmentRow.item.isMissing
                                            && !attachmentRow.useDirectImage
                                            && attachmentRow.thumbCacheKey.length > 0
                                        store: attachmentRow.item.isVideo && panel.videoThumbnailStore
                                            ? panel.videoThumbnailStore : thumbnailStore
                                        cacheKey: attachmentRow.thumbCacheKey
                                        cornerRadius: 6
                                        revision: panel.thumbnailRevision
                                        preserveAspectFit: true
                                    }

                                    // 2. Remote image or local SVG rendered directly with QML Image.
                                    Image {
                                        id: directThumbImage
                                        readonly property int decodeSize: Math.ceil(
                                            (attachmentRow.gridTile ? panel.gridThumbnailDecodeWidth : 40)
                                            * Math.max(1, panel.devicePixelRatio))
                                        anchors.fill: parent
                                        anchors.margins: 1
                                        visible: attachmentRow.useDirectImage && status === Image.Ready
                                        source: attachmentRow.useDirectImage ? attachmentRow.item.fileUrl : ""
                                        fillMode: Image.PreserveAspectFit
                                        asynchronous: true
                                        autoTransform: true
                                        cache: true
                                        sourceSize: Qt.size(decodeSize, decodeSize)
                                    }

                                    // 3. Markdown page snapshot, cropped to the top of the document.
                                    Image {
                                        id: documentThumbImage
                                        anchors.fill: parent
                                        anchors.margins: 1
                                        visible: attachmentRow.documentSnapshotUrl.length > 0 && status === Image.Ready
                                        source: attachmentRow.documentSnapshotUrl
                                        fillMode: Image.PreserveAspectCrop
                                        horizontalAlignment: Image.AlignHCenter
                                        verticalAlignment: Image.AlignTop
                                        asynchronous: true
                                        cache: true
                                        smooth: true
                                        mipmap: true
                                        layer.enabled: visible && GraphicsInfo.api !== GraphicsInfo.Software
                                        layer.effect: MultiEffect {
                                            autoPaddingEnabled: false
                                            maskEnabled: true
                                            maskSource: documentThumbMask
                                            maskThresholdMin: 0.5
                                            maskSpreadAtMin: 1
                                        }
                                    }

                                    Rectangle {
                                        id: documentThumbMask
                                        anchors.fill: documentThumbImage
                                        radius: thumbBox.radius - 1
                                        antialiasing: true
                                        visible: false
                                        layer.enabled: documentThumbImage.layer.enabled
                                    }

                                    // 4. Missing attachment warning triangle icon.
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

                                    // 5. Fallback icon for documents, audio, files, or loading media.
                                    Item {
                                        anchors.fill: parent
                                        visible: !attachmentRow.item.isMissing && !thumbBox.hasThumbnail

                                        FileKindIcon {
                                            anchors.centerIn: parent
                                            scale: attachmentRow.gridTile ? 2 : 1.25
                                            kind: attachmentRow.item.isImage
                                                ? "image"
                                                : (attachmentRow.item.isVideo
                                                    ? "video"
                                                    : (attachmentRow.item.format === "CANVAS" ? "canvas" : "file"))
                                            foreground: panel.palette.windowText
                                        }
                                    }

                                    // 6. Crisp play indicator badge over video thumbnails.
                                    Rectangle {
                                        visible: !attachmentRow.item.isMissing && attachmentRow.item.isVideo
                                        anchors.centerIn: parent
                                        width: attachmentRow.gridTile ? 26 : 18
                                        height: width
                                        radius: width / 2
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
                                        visible: panel.showFileName || (attachmentRow.item.occurrenceCount || 0) > 1
                                        Layout.fillWidth: true
                                        spacing: 5

                                        FileDisplayNameLabel {
                                            readonly property var nameParts: panel.fileNameParts(attachmentRow.item)
                                            visible: panel.showFileName
                                            Layout.fillWidth: true
                                            Layout.minimumWidth: 0
                                            baseName: nameParts[0]
                                            visibleExtension: nameParts[1]
                                            elideMode: Text.ElideMiddle
                                            font.pixelSize: 13
                                            font.weight: Font.Medium
                                            baseColor: attachmentRow.item.isMissing
                                                ? panel.warningColor
                                                : panel.palette.windowText
                                            extensionColor: Qt.alpha(baseColor, 0.45)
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
                                                onPressed: panel.hoverPreviewDismissRequested(true, false)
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
                                        readonly property string sublineText: panel.metadataSubline(attachmentRow.item)
                                        visible: attachmentRow.item.isMissing || sublineText.length > 0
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
                                            visible: parent.sublineText.length > 0
                                            Layout.fillWidth: true
                                            Layout.minimumWidth: 0
                                            text: parent.sublineText
                                            textFormat: Text.PlainText
                                            elide: Text.ElideMiddle
                                            font.pixelSize: 11
                                            color: attachmentRow.item.isMissing
                                                ? Qt.alpha(panel.palette.windowText, 0.56)
                                                : Qt.alpha(panel.palette.windowText, 0.52)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }

                GridView {
                    id: attachmentsGrid
                    property real lastScrollY: 0
                    readonly property int columns: parent.width >= 300 ? 2 : 1
                    readonly property int thumbnailHeight: Math.round(Math.max(80, (cellWidth - 20) * 0.68))

                    visible: panel.gridMode && count > 0
                    anchors.fill: parent
                    anchors.leftMargin: 4
                    anchors.rightMargin: 4
                    clip: true
                    topMargin: 8
                    bottomMargin: 2
                    cellWidth: Math.max(1, Math.floor(width / columns))
                    cellHeight: thumbnailHeight + (panel.showFileName || panel.showFileType || panel.showFileSize ? 62 : 24)
                    boundsBehavior: Flickable.StopAtBounds
                    model: panel.gridMode ? panel.filteredAttachments : null
                    delegate: attachmentsList.delegate

                    onContentYChanged: {
                        if (Math.abs(contentY - lastScrollY) > 0.5) {
                            lastScrollY = contentY
                            panel.hoverPreviewDismissRequested(false, true)
                        }
                    }

                    Component.onCompleted: listOverscrollInspector.installOverscrollFilter(attachmentsGrid)

                    ScrollBar.vertical: OverlayScrollBar {
                        policy: attachmentsGrid.contentHeight + attachmentsGrid.topMargin + attachmentsGrid.bottomMargin > attachmentsGrid.height + 0.5
                            ? ScrollBar.AsNeeded
                            : ScrollBar.AlwaysOff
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
                    panel.hoverPreviewDismissRequested(true, false)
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
