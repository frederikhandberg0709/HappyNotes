import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

Item {
    id: root

    property var tabs: []
    property bool isHomeSelected: true
    property int selectedTabId: 0
    property int contextMenuTabId: 0
    property bool modelInitialized: false

    ListModel {
        id: tabModel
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

    readonly property string revealMenuLabel: Qt.platform.os === "osx"
        ? qsTr("Reveal in Finder")
        : (Qt.platform.os === "windows" ? qsTr("Show in File Explorer") : qsTr("Show in File Manager"))

    signal homeSelected()
    signal tabSelected(int tabId)
    signal tabCloseRequested(int tabId)
    signal newTabRequested()
    signal closeOtherTabsRequested(int tabId)
    signal closeAllTabsRequested()
    signal openTabInNewWindowRequested(int tabId)
    signal revealTabInFileManagerRequested(int tabId)

    implicitHeight: 40

    function openTabContextMenu(anchorItem, tabId, fileUrl, position) {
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

    function revealSelectedTab() {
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
            tabFlickable.contentX = Math.max(0, targetX - 12)
        } else if (targetX + targetW > tabFlickable.contentX + viewportW) {
            tabFlickable.contentX = Math.min(maxScroll, targetX + targetW - viewportW + 12)
        }
    }

    onSelectedTabIdChanged: Qt.callLater(revealSelectedTab)
    onIsHomeSelectedChanged: Qt.callLater(revealSelectedTab)
    onTabsChanged: {
        syncTabModel()
        Qt.callLater(revealSelectedTab)
    }

    Flickable {
        id: tabFlickable
        anchors.fill: parent
        anchors.leftMargin: 10
        anchors.rightMargin: 10
        anchors.topMargin: 0
        anchors.bottomMargin: 0
        clip: true
        flickableDirection: Flickable.HorizontalFlick
        boundsBehavior: Flickable.StopAtBounds
        contentWidth: Math.max(width, tabRow.width)
        contentHeight: height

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

        Row {
            id: tabRow
            x: tabRow.width < tabFlickable.width
               ? Math.floor((tabFlickable.width - tabRow.width) / 2)
               : 0
            y: 5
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
                readonly property real bgAlpha: root.isHomeSelected
                    ? (pressed ? 0.20 : (hovered ? 0.16 : 0.12))
                    : (pressed ? 0.10 : (hovered ? 0.06 : 0.0))

                Accessible.role: Accessible.PageTab
                Accessible.name: qsTr("Home")
                Accessible.selected: root.isHomeSelected

                MouseArea {
                    id: homeMouse
                    x: 0
                    width: 34
                    height: parent.height
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: root.homeSelected()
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
                        color: Qt.alpha(root.palette.windowText, homeButton.bgAlpha)
                        border.width: root.isHomeSelected ? 1 : 0
                        border.color: Qt.alpha(root.palette.windowText, 0.14)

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

                ToolTip.visible: homeMouse.containsMouse
                ToolTip.delay: 450
                ToolTip.text: qsTr("Home")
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
                    readonly property bool contextMenuOpen:
                        !closing
                        && (fileTabContextMenu.visible || plainTabContextMenu.visible)
                        && root.contextMenuTabId === tabId
                    readonly property bool hovered: !closing && (tabMouse.containsMouse || closeMouse.containsMouse)
                    readonly property bool pressed: !closing && tabMouse.containsPress
                    readonly property bool showCloseButton: hovered || (selected && !tabModified)
                    readonly property real bgAlpha: selected
                        ? (pressed ? 0.20 : (hovered ? 0.16 : 0.12))
                        : (pressed ? 0.10 : (hovered ? 0.06 : 0.0))
                    readonly property real targetWidth: Math.min(220, Math.max(90, Math.ceil(titleMetrics.advanceWidth(tabDisplayTitle)) + 44))

                    property real slotProgress: animateEnter ? 0.0 : 1.0

                    width: (targetWidth + 4) * slotProgress
                    height: 29
                    z: closing ? -1 : (selected ? 2 : (hovered ? 1 : 0))
                    enabled: !closing
                    anchors.verticalCenter: parent.verticalCenter

                    Accessible.role: Accessible.PageTab
                    Accessible.name: tabTitle
                    Accessible.selected: selected

                    onSlotProgressChanged: {
                        if (enterAnimation.running && selected)
                            root.revealSelectedTab()
                    }

                    onClosingChanged: {
                        if (closing) {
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
                        if (!tabPill.closing)
                            root.openTabContextMenu(tabPill, tabPill.tabId, tabPill.tabFileUrl, position)
                    }

                    FontMetrics {
                        id: titleMetrics
                        font: tabTitleLabel.font
                    }

                    // Main click / middle-click area (right-click & Ctrl+click use ContextMenu.onRequested).
                    MouseArea {
                        id: tabMouse
                        x: Math.round((parent.width - tabPill.targetWidth) / 2)
                        width: tabPill.targetWidth
                        height: parent.height
                        enabled: !tabPill.closing
                        hoverEnabled: true
                        acceptedButtons: Qt.LeftButton | Qt.MiddleButton
                        cursorShape: Qt.PointingHandCursor
                        onClicked: function(mouse) {
                            if (mouse.button === Qt.MiddleButton) {
                                root.tabCloseRequested(tabPill.tabId)
                            } else {
                                root.tabSelected(tabPill.tabId)
                            }
                        }
                    }

                    Item {
                        id: tabMotion
                        x: Math.round((parent.width - tabPill.targetWidth) / 2)
                        y: tabPill.animateEnter ? -10 : 0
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
                            color: Qt.alpha(root.palette.windowText, tabPill.bgAlpha)
                            border.width: tabPill.contextMenuOpen ? 1.5 : (tabPill.selected ? 1 : 0)
                            border.color: tabPill.contextMenuOpen
                                          ? root.palette.highlight
                                          : Qt.alpha(root.palette.windowText, 0.14)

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
                            Item {
                                anchors.centerIn: parent
                                width: 12
                                height: 14
                                visible: !tabPill.showCloseButton && !tabPill.tabModified

                                Rectangle {
                                    anchors.fill: parent
                                    radius: 2
                                    color: "transparent"
                                    border.width: 1.2
                                    border.color: Qt.alpha(root.palette.windowText, 0.45)

                                    Rectangle {
                                        visible: tabPill.tabKind !== "image" && tabPill.tabKind !== "video"
                                        x: 2.5
                                        y: 4
                                        width: 7
                                        height: 1.2
                                        radius: 0.6
                                        color: Qt.alpha(root.palette.windowText, 0.45)
                                    }
                                    Rectangle {
                                        visible: tabPill.tabKind !== "image" && tabPill.tabKind !== "video"
                                        x: 2.5
                                        y: 7.5
                                        width: 5
                                        height: 1.2
                                        radius: 0.6
                                        color: Qt.alpha(root.palette.windowText, 0.45)
                                    }
                                    Canvas {
                                        visible: tabPill.tabKind === "video"
                                        anchors.centerIn: parent
                                        width: 7
                                        height: 8
                                        readonly property color iconColor: Qt.alpha(root.palette.windowText, 0.55)
                                        onIconColorChanged: requestPaint()
                                        onVisibleChanged: if (visible) requestPaint()
                                        onPaint: {
                                            const ctx = getContext("2d")
                                            ctx.clearRect(0, 0, width, height)
                                            ctx.fillStyle = iconColor
                                            ctx.beginPath()
                                            ctx.moveTo(1.5, 1)
                                            ctx.lineTo(6.2, 4)
                                            ctx.lineTo(1.5, 7)
                                            ctx.closePath()
                                            ctx.fill()
                                        }
                                    }
                                    Rectangle {
                                        visible: tabPill.tabKind === "image"
                                        x: 2.5
                                        y: 3
                                        width: 3
                                        height: 3
                                        radius: 1.5
                                        color: Qt.alpha(root.palette.windowText, 0.5)
                                    }
                                    Rectangle {
                                        visible: tabPill.tabKind === "image"
                                        x: 2.5
                                        y: 8.5
                                        width: 7
                                        height: 2.5
                                        radius: 1
                                        color: Qt.alpha(root.palette.windowText, 0.4)
                                    }
                                }
                            }

                            // Close button.
                            Rectangle {
                                anchors.fill: parent
                                radius: width / 2
                                visible: tabPill.showCloseButton
                                color: closeMouse.containsPress
                                       ? Qt.alpha(root.palette.windowText, 0.22)
                                       : (closeMouse.containsMouse
                                          ? Qt.alpha(root.palette.windowText, 0.14)
                                          : Qt.alpha(root.palette.windowText, 0.0))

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
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: function(mouse) {
                                        mouse.accepted = true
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
                            baseColor: tabPill.selected
                                       ? root.palette.windowText
                                       : Qt.alpha(root.palette.windowText, 0.7)
                            extensionColor: Qt.alpha(root.palette.windowText, 0.42)
                        }
                        }
                    }

                    ToolTip.visible: !tabPill.closing && tabMouse.containsMouse && !closeMouse.containsMouse
                    ToolTip.delay: 550
                    ToolTip.text: tabPill.tabKind === "empty"
                                  ? qsTr("New empty tab")
                                  : tabPill.tabTitle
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
                    cursorShape: Qt.PointingHandCursor
                    onClicked: root.newTabRequested()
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
                        color: addTabButton.pressed
                               ? Qt.alpha(root.palette.windowText, 0.14)
                               : (addTabButton.hovered
                                  ? Qt.alpha(root.palette.windowText, 0.08)
                                  : Qt.alpha(root.palette.windowText, 0.0))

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

                ToolTip.visible: addMouse.containsMouse
                ToolTip.delay: 450
                ToolTip.text: qsTr("New Tab")
            }
        }
    }
}
