pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import Notes.Editor

Item {
    id: toolbar

    property var editorHost: null
    property var panelOrder: []
    property string activePanel: ""
    property int missingAttachmentCount: 0
    property bool tooltipsEnabled: true

    readonly property bool darkMode: AppearanceSettings.darkTheme
    readonly property int buttonWidth: 34
    readonly property int buttonHeight: 28
    readonly property int buttonSpacing: 6
    readonly property int slotStep: buttonWidth + buttonSpacing

    property string draggingPanelId: ""
    property int dragStartIndex: -1
    property int dragTargetIndex: -1
    property real dragVisualX: 0
    property bool dragActive: false
    property string contextMenuPanelId: ""

    signal panelSelected(string panelId)
    signal panelReorderRequested(var newOrder)
    signal panelFloatRequested(string panelId)
    signal panelCloseRequested(string panelId)

    implicitHeight: 40
    height: 40

    SelectionColors {
        id: selectionColors
        accent: toolbar.palette.highlight
    }

    function panelTitle(panelId) {
        if (panelId === "search")
            return qsTr("Document Search")
        if (panelId === "attachments")
            return qsTr("Attachments")
        return panelId
    }

    function panelShortcut(panelId) {
        if (panelId === "search")
            return StandardKey.Find
        if (panelId === "attachments")
            return "Ctrl+Shift+A"
        return null
    }

    function panelCloseLabel(panelId) {
        if (panelId === "search")
            return qsTr("Close Search")
        if (panelId === "attachments")
            return qsTr("Close Attachments")
        return qsTr("Close")
    }

    function reorderOffsetFor(index) {
        if (!dragActive || dragStartIndex < 0 || dragTargetIndex < 0 || index === dragStartIndex)
            return 0
        if (dragStartIndex < dragTargetIndex && index > dragStartIndex && index <= dragTargetIndex)
            return -slotStep
        if (dragStartIndex > dragTargetIndex && index >= dragTargetIndex && index < dragStartIndex)
            return slotStep
        return 0
    }

    function finishDrag(canceled) {
        const fromIdx = dragStartIndex
        const toIdx = dragTargetIndex
        const hadDrag = dragActive
        dragActive = false
        draggingPanelId = ""
        dragStartIndex = -1
        dragTargetIndex = -1
        dragVisualX = 0
        if (!hadDrag || canceled || fromIdx < 0 || toIdx < 0 || fromIdx === toIdx)
            return
        if (fromIdx >= panelOrder.length || toIdx >= panelOrder.length)
            return
        const next = panelOrder.slice()
        const moved = next.splice(fromIdx, 1)[0]
        next.splice(toIdx, 0, moved)
        panelReorderRequested(next)
    }

    Menu {
        id: iconContextMenu
        popupType: Popup.Native

        MenuItem {
            text: qsTr("Float Panel")
            onTriggered: if (toolbar.contextMenuPanelId.length > 0) toolbar.panelFloatRequested(toolbar.contextMenuPanelId)
        }
        MenuSeparator {}
        MenuItem {
            text: toolbar.panelCloseLabel(toolbar.contextMenuPanelId)
            onTriggered: if (toolbar.contextMenuPanelId.length > 0) toolbar.panelCloseRequested(toolbar.contextMenuPanelId)
        }
    }

    // Hairline divider at the top of the bottom toolbar.
    Rectangle {
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        height: 1
        color: Qt.alpha(toolbar.palette.windowText, toolbar.darkMode ? 0.09 : 0.08)
    }

    // Centered button strip with smooth horizontal drag-to-reorder.
    Item {
        id: buttonStrip
        anchors.centerIn: parent
        width: toolbar.panelOrder.length > 0
            ? toolbar.panelOrder.length * toolbar.buttonWidth + (toolbar.panelOrder.length - 1) * toolbar.buttonSpacing
            : 0
        height: toolbar.buttonHeight

        Repeater {
            model: toolbar.panelOrder

            delegate: Item {
                id: panelBtn
                required property int index
                required property string modelData

                readonly property string panelId: modelData
                readonly property bool isActive: toolbar.activePanel === panelId
                readonly property bool isDragged: toolbar.dragActive && toolbar.draggingPanelId === panelId
                readonly property real baseSlotX: index * toolbar.slotStep
                property real animatedShiftX: toolbar.reorderOffsetFor(index)

                x: isDragged ? toolbar.dragVisualX : (baseSlotX + animatedShiftX)
                y: 0
                width: toolbar.buttonWidth
                height: toolbar.buttonHeight
                z: isDragged ? 10 : (isActive ? 2 : 1)

                Behavior on animatedShiftX {
                    enabled: toolbar.dragActive && !panelBtn.isDragged
                    NumberAnimation {
                        duration: 150
                        easing.type: Easing.OutCubic
                    }
                }

                Accessible.role: Accessible.Button
                Accessible.name: toolbar.panelTitle(panelBtn.panelId)
                Accessible.onPressAction: toolbar.panelSelected(panelBtn.panelId)

                Rectangle {
                    id: btnBg
                    anchors.fill: parent
                    radius: 7
                    antialiasing: true
                    scale: btnMouse.pressed && !panelBtn.isDragged ? 0.94 : 1.0
                    color: {
                        if (panelBtn.isDragged)
                            return Qt.alpha(panelBtn.isActive ? selectionColors.accent : toolbar.palette.windowText,
                                            toolbar.darkMode ? 0.24 : 0.16)
                        if (panelBtn.isActive)
                            return Qt.alpha(selectionColors.accent, AppearanceSettings.selectedBackgroundOpacity)
                        if (btnMouse.pressed)
                            return Qt.alpha(toolbar.palette.windowText, AppearanceSettings.pressedBackgroundOpacity)
                        if (btnMouse.containsMouse)
                            return Qt.alpha(toolbar.palette.windowText, AppearanceSettings.hoverBackgroundOpacity)
                        return "transparent"
                    }
                    border.width: panelBtn.isActive || panelBtn.isDragged ? 1 : 0
                    border.color: panelBtn.isDragged
                        ? Qt.alpha(toolbar.palette.windowText, 0.24)
                        : selectionColors.border

                    Behavior on color {
                        ColorAnimation { duration: 140; easing.type: Easing.OutCubic }
                    }
                    Behavior on scale {
                        NumberAnimation { duration: 110; easing.type: Easing.OutCubic }
                    }

                    // Search magnifying-glass icon.
                    Canvas {
                        visible: panelBtn.panelId === "search"
                        anchors.centerIn: parent
                        width: 15
                        height: 15
                        antialiasing: true
                        readonly property color strokeColor: panelBtn.isActive
                            ? toolbar.palette.windowText
                            : Qt.alpha(toolbar.palette.windowText, btnMouse.containsMouse ? 0.9 : 0.64)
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
                            ctx.arc(6.4, 6.4, 4.1, 0, Math.PI * 2)
                            ctx.moveTo(9.5, 9.5)
                            ctx.lineTo(13.1, 13.1)
                            ctx.stroke()
                        }
                    }

                    // Attachments paperclip icon.
                    Canvas {
                        visible: panelBtn.panelId === "attachments"
                        anchors.centerIn: parent
                        width: 15
                        height: 15
                        antialiasing: true
                        readonly property color strokeColor: panelBtn.isActive
                            ? toolbar.palette.windowText
                            : Qt.alpha(toolbar.palette.windowText, btnMouse.containsMouse ? 0.9 : 0.64)
                        onStrokeColorChanged: requestPaint()
                        onAvailableChanged: if (available) requestPaint()
                        onVisibleChanged: if (visible) requestPaint()
                        Component.onCompleted: requestPaint()
                        onPaint: {
                            const ctx = getContext("2d")
                            ctx.clearRect(0, 0, width, height)
                            ctx.strokeStyle = strokeColor
                            ctx.lineWidth = 1.35
                            ctx.lineCap = "round"
                            ctx.lineJoin = "round"
                            ctx.beginPath()
                            ctx.moveTo(9.6, 6.7)
                            ctx.lineTo(5.79, 10.51)
                            ctx.arc(4.8, 9.52, 1.4, Math.PI * 0.25, Math.PI * 1.25, false)
                            ctx.lineTo(9.11, 3.23)
                            ctx.arc(10.67, 4.79, 2.2, Math.PI * 1.25, Math.PI * 0.25, false)
                            ctx.lineTo(7.0, 11.58)
                            ctx.arc(5.0, 9.58, 2.83, Math.PI * 0.25, Math.PI * 1.25, false)
                            ctx.lineTo(6.5, 4.08)
                            ctx.stroke()
                        }
                    }

                    // Subtle warning dot on Attachments icon when missing files exist.
                    Rectangle {
                        visible: panelBtn.panelId === "attachments" && toolbar.missingAttachmentCount > 0
                        width: 6
                        height: 6
                        radius: 3
                        anchors.right: parent.right
                        anchors.top: parent.top
                        anchors.rightMargin: 4
                        anchors.topMargin: 4
                        color: "#f59e0b"
                        border.width: 1
                        border.color: toolbar.palette.window
                    }
                }

                MouseArea {
                    id: btnMouse
                    anchors.fill: parent
                    acceptedButtons: Qt.LeftButton | Qt.RightButton
                    hoverEnabled: true
                    preventStealing: true
                    cursorShape: toolbar.dragActive ? Qt.ClosedHandCursor : Qt.PointingHandCursor

                    property real pressStripX: 0
                    property real grabOffsetX: 0
                    property bool movedBeyondThreshold: false

                    onPressed: function(mouse) {
                        if (mouse.button === Qt.RightButton
                                || (Qt.platform.os === "osx" && mouse.button === Qt.LeftButton && (mouse.modifiers & Qt.MetaModifier))) {
                            toolbar.contextMenuPanelId = panelBtn.panelId
                            iconContextMenu.popup(panelBtn, mouse.x, mouse.y)
                            mouse.accepted = true
                            return
                        }
                        const pt = btnMouse.mapToItem(buttonStrip, mouse.x, mouse.y)
                        pressStripX = pt.x
                        grabOffsetX = pt.x - panelBtn.baseSlotX
                        movedBeyondThreshold = false
                        mouse.accepted = true
                    }

                    onPositionChanged: function(mouse) {
                        if (!(mouse.buttons & Qt.LeftButton) || toolbar.panelOrder.length <= 1)
                            return
                        const pt = btnMouse.mapToItem(buttonStrip, mouse.x, mouse.y)
                        if (!movedBeyondThreshold) {
                            if (Math.abs(pt.x - pressStripX) < 5)
                                return
                            movedBeyondThreshold = true
                            toolbar.draggingPanelId = panelBtn.panelId
                            toolbar.dragStartIndex = panelBtn.index
                            toolbar.dragTargetIndex = panelBtn.index
                            toolbar.dragActive = true
                        }
                        const maxX = Math.max(0, buttonStrip.width - toolbar.buttonWidth)
                        const clampedX = Math.max(0, Math.min(maxX, pt.x - grabOffsetX))
                        toolbar.dragVisualX = clampedX
                        const target = Math.max(
                            0,
                            Math.min(toolbar.panelOrder.length - 1, Math.round(clampedX / toolbar.slotStep))
                        )
                        toolbar.dragTargetIndex = target
                    }

                    onReleased: function(mouse) {
                        if (mouse.button !== Qt.LeftButton)
                            return
                        if (Qt.platform.os === "osx" && (mouse.modifiers & Qt.MetaModifier))
                            return
                        if (movedBeyondThreshold) {
                            movedBeyondThreshold = false
                            toolbar.finishDrag(false)
                        } else {
                            toolbar.panelSelected(panelBtn.panelId)
                        }
                    }

                    onCanceled: {
                        if (movedBeyondThreshold) {
                            movedBeyondThreshold = false
                            toolbar.finishDrag(true)
                        }
                    }
                }

                ButtonTooltip {
                    anchorItem: panelBtn
                    hoverHost: toolbar.editorHost
                    hoverSource: "tab"
                    hoverKey: "button:right-sidebar-panel-" + panelBtn.panelId
                    aboveAnchor: true
                    hovered: toolbar.tooltipsEnabled && !toolbar.dragActive && !iconContextMenu.visible
                             && panelBtn.visible && btnMouse.containsMouse && !btnMouse.pressed
                    text: toolbar.panelTitle(panelBtn.panelId)
                    shortcut: toolbar.panelShortcut(panelBtn.panelId)
                }
            }
        }
    }
}
