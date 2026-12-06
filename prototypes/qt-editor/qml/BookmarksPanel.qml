pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Controls.impl as ControlsImpl
import QtQuick.Effects
import QtQuick.Layouts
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
    property real preferredFloatingWidth: 280
    property bool hasWorkspace: false
    property var bookmarks: []
    property string activeFileUrl: ""

    property string searchQuery: ""
    property int keyboardIndex: -1
    property var contextMenuEntry: null

    readonly property bool darkMode: AppearanceSettings.darkTheme
    readonly property bool contextMenuOpen: itemContextMenu.visible || headerContextMenu.visible
    readonly property string revealMenuLabel: Qt.platform.os === "osx"
        ? qsTr("Reveal in Finder")
        : (Qt.platform.os === "windows" ? qsTr("Show in File Explorer") : qsTr("Show in File Manager"))

    readonly property var visibleBookmarks: {
        const list = bookmarks || []
        const query = searchQuery.trim().toLowerCase()
        if (query.length === 0)
            return list
        return list.filter(entry => (entry.path || "").toLowerCase().indexOf(query) >= 0)
    }

    signal openRequested(var entry)
    signal openInNewWindowRequested(var entry)
    signal removeRequested(var entry)
    signal revealRequested(string url)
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
        if (panel.searchQuery.length > 0)
            panel.searchQuery = ""
        else
            panel.closeRequested()
    }

    SelectionColors {
        id: selectionColors
        accent: panel.palette.highlight
    }

    onSearchQueryChanged: {
        if (searchField.text !== searchQuery)
            searchField.text = searchQuery
        keyboardIndex = searchQuery.trim().length > 0 && visibleBookmarks.length > 0 ? 0 : -1
    }

    onVisibleBookmarksChanged: {
        if (keyboardIndex >= visibleBookmarks.length)
            keyboardIndex = visibleBookmarks.length - 1
    }

    function focusSearch() {
        searchField.forceActiveFocus()
        searchField.selectAll()
    }

    // Short, glanceable date: time for today, "Dec 5" this year, "Dec 5, 2025" otherwise.
    function formatShortDate(iso) {
        const date = iso ? new Date(iso) : null
        if (!date || isNaN(date.getTime()))
            return ""
        const now = new Date()
        if (date.toDateString() === now.toDateString())
            return Qt.formatTime(date, Qt.locale().timeFormat(Locale.ShortFormat))
        if (date.getFullYear() === now.getFullYear())
            return Qt.formatDate(date, "MMM d")
        return Qt.formatDate(date, "MMM d, yyyy")
    }

    function formatLongDate(iso) {
        const date = iso ? new Date(iso) : null
        if (!date || isNaN(date.getTime()))
            return ""
        return date.toLocaleString(Qt.locale(), Locale.LongFormat)
    }

    function activate(entry) {
        if (entry && entry.exists)
            openRequested(entry)
    }

    function moveKeyboardSelection(delta) {
        const count = visibleBookmarks.length
        if (count === 0) {
            keyboardIndex = -1
            return
        }
        const next = keyboardIndex < 0
            ? (delta > 0 ? 0 : count - 1)
            : Math.max(0, Math.min(count - 1, keyboardIndex + delta))
        keyboardIndex = next
        bookmarkList.positionViewAtIndex(next, ListView.Contain)
    }

    function activateKeyboardSelection() {
        if (visibleBookmarks.length === 0)
            return
        const idx = keyboardIndex >= 0 && keyboardIndex < visibleBookmarks.length ? keyboardIndex : 0
        activate(visibleBookmarks[idx])
    }

    function openContextMenu(anchorItem, entry, position) {
        if (!entry)
            return
        contextMenuEntry = entry
        if (position)
            itemContextMenu.popup(anchorItem, position.x, position.y)
        else
            itemContextMenu.popup(anchorItem, 0, anchorItem.height)
    }

    Menu {
        id: itemContextMenu
        popupType: Popup.Native

        readonly property var target: panel.contextMenuEntry
        readonly property bool targetExists: target !== null && !!target.exists

        MenuItem {
            text: qsTr("Open")
            enabled: itemContextMenu.targetExists
            onTriggered: panel.activate(itemContextMenu.target)
        }
        MenuItem {
            text: qsTr("Open in New Window")
            enabled: itemContextMenu.targetExists
            onTriggered: if (itemContextMenu.target) panel.openInNewWindowRequested(itemContextMenu.target)
        }

        MenuSeparator {}

        MenuItem {
            text: panel.revealMenuLabel
            enabled: itemContextMenu.targetExists
            onTriggered: if (itemContextMenu.target) panel.revealRequested(itemContextMenu.target.url)
        }
        MenuItem {
            text: qsTr("Copy Path")
            enabled: itemContextMenu.target !== null
            onTriggered: if (itemContextMenu.target) panel.copyPathRequested(itemContextMenu.target.url)
        }

        MenuSeparator {}

        MenuItem {
            text: qsTr("Remove Bookmark")
            enabled: itemContextMenu.target !== null
            onTriggered: if (itemContextMenu.target) panel.removeRequested(itemContextMenu.target)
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
            text: qsTr("Close Bookmarks")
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

            // Top header (draggable to move when floating, drag away from the edge to undock when docked).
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
                        text: qsTr("Bookmarks")
                        textFormat: Text.PlainText
                        font.pixelSize: 13
                        font.weight: Font.DemiBold
                        color: panel.palette.windowText
                        Layout.alignment: Qt.AlignVCenter
                    }

                    Text {
                        visible: panel.bookmarks.length > 0
                        text: String(panel.bookmarks.length)
                        textFormat: Text.PlainText
                        font.pixelSize: 11
                        color: Qt.alpha(panel.palette.windowText, 0.45)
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
                        Accessible.name: qsTr("Hide Bookmarks Panel")
                        onClicked: panel.closeRequested()

                        HoverHandler {
                            cursorShape: Qt.PointingHandCursor
                        }

                        ButtonTooltip {
                            anchorItem: closePanelButton
                            hoverHost: panel.editorHost
                            hoverSource: "tab"
                            hoverKey: "button:bookmarks-close"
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

            // Compact filter bar (shown when there are bookmarks).
            Item {
                visible: panel.bookmarks.length > 0
                Layout.fillWidth: true
                Layout.preferredHeight: 36

                SearchField {
                    id: searchField
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.top: parent.top
                    anchors.leftMargin: 10
                    anchors.rightMargin: 10
                    height: 28
                    placeholderText: qsTr("Filter bookmarks…")
                    palette: panel.palette
                    darkMode: panel.darkMode
                    onTextChanged: panel.searchQuery = text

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

            // Hairline separator below header / filter bar; shown only once the content is scrolled.
            ScrollEdgeHairline {
                Layout.fillWidth: true
                Layout.preferredHeight: 1
                flickable: bookmarkList
                darkMode: panel.darkMode
                baseColor: panel.palette.windowText
            }

            // Main content area: empty states or the bookmark list.
            Item {
                Layout.fillWidth: true
                Layout.fillHeight: true

                // Empty state: no bookmarks yet (or no folder open).
                Column {
                    visible: panel.bookmarks.length === 0
                    anchors.centerIn: parent
                    width: Math.min(parent.width - 32, 220)
                    spacing: 6

                    ControlsImpl.ColorImage {
                        anchors.horizontalCenter: parent.horizontalCenter
                        width: 20
                        height: 20
                        color: panel.palette.windowText
                        opacity: 0.3
                        source: "qrc:/qt/qml/Notes/Editor/assets/lucide/bookmark.svg"
                    }

                    Text {
                        width: parent.width
                        horizontalAlignment: Text.AlignHCenter
                        text: panel.hasWorkspace ? qsTr("No bookmarks") : qsTr("No folder open")
                        textFormat: Text.PlainText
                        font.pixelSize: 13
                        font.weight: Font.Medium
                        color: Qt.alpha(panel.palette.windowText, 0.65)
                    }

                    Text {
                        width: parent.width
                        horizontalAlignment: Text.AlignHCenter
                        wrapMode: Text.WordWrap
                        text: panel.hasWorkspace
                            ? qsTr("Right-click a file in the Explorer and choose Bookmark.")
                            : qsTr("Open a folder to bookmark its files.")
                        textFormat: Text.PlainText
                        font.pixelSize: 12
                        color: Qt.alpha(panel.palette.windowText, 0.45)
                    }
                }

                // Empty state when the filter hides every bookmark.
                Column {
                    visible: panel.bookmarks.length > 0 && panel.visibleBookmarks.length === 0
                    anchors.centerIn: parent
                    width: Math.min(parent.width - 32, 220)
                    spacing: 8

                    Text {
                        width: parent.width
                        horizontalAlignment: Text.AlignHCenter
                        text: qsTr("No matching bookmarks")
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
                    id: bookmarkList
                    visible: panel.visibleBookmarks.length > 0
                    anchors.fill: parent
                    clip: true
                    topMargin: 6
                    bottomMargin: 10
                    spacing: 0
                    boundsBehavior: Flickable.StopAtBounds
                    model: panel.visibleBookmarks

                    SpanInspector { id: listOverscrollInspector }
                    Component.onCompleted: listOverscrollInspector.installOverscrollFilter(bookmarkList)

                    ScrollBar.vertical: OverlayScrollBar {
                        policy: bookmarkList.contentHeight + bookmarkList.topMargin + bookmarkList.bottomMargin > bookmarkList.height + 0.5
                            ? ScrollBar.AsNeeded
                            : ScrollBar.AlwaysOff
                    }

                    delegate: Item {
                        id: bookmarkRow
                        required property int index
                        required property var modelData

                        readonly property var entry: modelData
                        readonly property bool missing: !entry.exists
                        readonly property bool hasDir: (entry.relativeDir || "").length > 0
                        readonly property bool isActive: !missing && entry.url === panel.activeFileUrl
                        readonly property bool isKeyboardFocused: panel.keyboardIndex === index
                        readonly property bool isContextOpen: panel.contextMenuOpen
                            && panel.contextMenuEntry
                            && panel.contextMenuEntry.url === entry.url
                        readonly property string shortDate: panel.formatShortDate(entry.bookmarkedAt)

                        width: bookmarkList.width
                        height: hasDir ? 44 : 30

                        Accessible.role: Accessible.ListItem
                        Accessible.name: missing
                            ? qsTr("%1, missing").arg(entry.name)
                            : qsTr("%1, bookmarked %2").arg(entry.name).arg(panel.formatLongDate(entry.bookmarkedAt))
                        Accessible.onPressAction: panel.activate(entry)

                        HoverHandler {
                            id: rowHover
                        }

                        ContextMenu.onRequested: function(position) {
                            panel.openContextMenu(bookmarkRow, bookmarkRow.entry, position)
                        }

                        Rectangle {
                            id: rowCard
                            anchors.fill: parent
                            anchors.leftMargin: 6
                            anchors.rightMargin: 6
                            anchors.bottomMargin: 1
                            radius: 7
                            antialiasing: true
                            color: {
                                if (bookmarkRow.isActive)
                                    return Qt.alpha(selectionColors.accent, AppearanceSettings.selectedBackgroundOpacity)
                                if (rowMouse.containsPress && !bookmarkRow.missing)
                                    return Qt.alpha(panel.palette.windowText, AppearanceSettings.pressedBackgroundOpacity)
                                if (rowHover.hovered || bookmarkRow.isKeyboardFocused || bookmarkRow.isContextOpen)
                                    return Qt.alpha(panel.palette.windowText, AppearanceSettings.hoverBackgroundOpacity)
                                return "transparent"
                            }
                            border.width: bookmarkRow.isContextOpen
                                ? 1.5
                                : (bookmarkRow.isActive || bookmarkRow.isKeyboardFocused ? 1 : 0)
                            border.color: bookmarkRow.isContextOpen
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
                            cursorShape: bookmarkRow.missing ? Qt.ArrowCursor : Qt.PointingHandCursor
                            onClicked: function(mouse) {
                                if (Qt.platform.os === "osx" && (mouse.modifiers & Qt.MetaModifier)) {
                                    panel.openContextMenu(bookmarkRow, bookmarkRow.entry,
                                                          Qt.point(mouse.x + 6, mouse.y))
                                    return
                                }
                                panel.keyboardIndex = bookmarkRow.index
                                panel.activate(bookmarkRow.entry)
                            }
                        }

                        RowLayout {
                            anchors.fill: rowCard
                            anchors.leftMargin: 8
                            anchors.rightMargin: 8
                            spacing: 7
                            opacity: bookmarkRow.missing ? 0.5 : 1

                            ControlsImpl.ColorImage {
                                Layout.preferredWidth: 14
                                Layout.preferredHeight: 14
                                Layout.alignment: bookmarkRow.hasDir ? Qt.AlignTop : Qt.AlignVCenter
                                Layout.topMargin: bookmarkRow.hasDir ? 7 : 0
                                color: Qt.alpha(panel.palette.windowText, bookmarkRow.isActive || rowHover.hovered ? 0.85 : 0.6)
                                source: {
                                    const iconPath = "qrc:/qt/qml/Notes/Editor/assets/lucide/"
                                    switch (bookmarkRow.entry.kind) {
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

                            ColumnLayout {
                                Layout.fillWidth: true
                                Layout.minimumWidth: 0
                                Layout.alignment: Qt.AlignVCenter
                                spacing: 1

                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: 8

                                    FileDisplayNameLabel {
                                        Layout.fillWidth: true
                                        Layout.minimumWidth: 0
                                        Layout.preferredHeight: 18
                                        baseName: bookmarkRow.entry.baseName || bookmarkRow.entry.name
                                        visibleExtension: bookmarkRow.entry.visibleExtension || ""
                                        elideMode: Text.ElideMiddle
                                        slideActive: rowHover.hovered && !panel.contextMenuOpen && !bookmarkList.moving
                                        baseColor: bookmarkRow.isActive || rowHover.hovered
                                            ? panel.palette.windowText
                                            : Qt.alpha(panel.palette.windowText, 0.85)
                                        extensionColor: Qt.alpha(panel.palette.windowText, 0.4)
                                    }

                                    Text {
                                        Layout.alignment: Qt.AlignVCenter
                                        visible: text.length > 0
                                        text: bookmarkRow.missing ? qsTr("Missing") : bookmarkRow.shortDate
                                        textFormat: Text.PlainText
                                        font.pixelSize: 11
                                        color: bookmarkRow.missing
                                            ? "#d97706"
                                            : Qt.alpha(panel.palette.windowText, rowHover.hovered || bookmarkRow.isActive ? 0.55 : 0.4)
                                    }
                                }

                                Text {
                                    visible: bookmarkRow.hasDir
                                    Layout.fillWidth: true
                                    Layout.minimumWidth: 0
                                    text: bookmarkRow.entry.relativeDir || ""
                                    textFormat: Text.PlainText
                                    elide: Text.ElideMiddle
                                    font.pixelSize: 11
                                    color: Qt.alpha(panel.palette.windowText, 0.45)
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
