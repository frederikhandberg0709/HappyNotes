import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtQuick.Templates as T
import Notes.Editor

ToolButton {
    id: button

    required property var tooltipHost
    required property var entries
    property bool forward: false
    property bool tooltipAllowed: true
    readonly property bool historyOpen: historyMenu.visible
    property real visualScale: down ? 0.94 : 1.0

    implicitWidth: 34
    implicitHeight: 29
    padding: 0
    focusPolicy: Qt.TabFocus
    hoverEnabled: true

    Accessible.name: action ? action.text : ""
    onPressAndHold: historyMenu.open()
    onEnabledChanged: if (!enabled) historyMenu.close()

    ButtonTooltip {
        anchorItem: button
        hoverHost: button.tooltipHost
        hoverSource: "tab"
        hoverKey: button.forward ? "button:navigate-forward" : "button:navigate-back"
        hovered: button.tooltipAllowed && button.enabled && button.hovered && !button.down
        text: button.Accessible.name
        shortcut: button.action ? button.action.shortcut : null
    }

    HoverHandler {
        enabled: button.enabled
        cursorShape: Qt.PointingHandCursor
    }

    Behavior on visualScale {
        NumberAnimation {
            duration: 120
            easing.type: Easing.OutCubic
        }
    }

    background: Rectangle {
        radius: height / 2
        scale: button.visualScale
        color: Qt.alpha(button.palette.windowText, button.down || button.historyOpen
                        ? AppearanceSettings.pressedBackgroundOpacity
                        : button.enabled && button.hovered ? AppearanceSettings.hoverBackgroundOpacity : 0)
        border.width: button.visualFocus ? 1 : 0
        border.color: button.palette.highlight
    }

    contentItem: Text {
        text: button.forward ? "→" : "←"
        color: Qt.alpha(button.palette.windowText, !button.enabled ? 0.26 : button.hovered ? 0.9 : 0.65)
        font.pixelSize: 19
        horizontalAlignment: Text.AlignHCenter
        verticalAlignment: Text.AlignVCenter
        scale: button.visualScale
    }

    signal historyEntryRequested(int index)

    T.Popup {
        id: historyMenu

        readonly property int rowHeight: 28
        readonly property bool darkMode: palette.window.hslLightness < 0.5
        property bool animateHighlight: false

        parent: button
        x: 0
        y: button.height + 4
        width: Math.min(280, Math.max(0, button.Window.width - 16))
        height: Math.min(button.entries.length * rowHeight + verticalPadding * 2,
                         320, Math.max(0, button.Window.height - 16))
        margins: 8
        padding: 0
        verticalPadding: 4
        focus: true
        modal: true
        dim: false
        closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside

        function choose(index) {
            if (index < 0 || index >= historyList.count)
                return
            close()
            button.historyEntryRequested(index)
        }

        function moveHighlight(delta) {
            const count = historyList.count
            if (count === 0)
                return
            const current = historyList.currentIndex
            const next = (current + delta + count) % count
            animateHighlight = Math.abs(next - current) === 1
            historyList.currentIndex = next

            const rowTop = historyList.originY + next * rowHeight
            const currentY = scrollToHighlight.running ? scrollToHighlight.to : historyList.contentY
            const targetY = Math.max(rowTop + rowHeight - historyList.height, Math.min(rowTop, currentY))
            if (Math.abs(targetY - currentY) <= 0.5)
                return

            historyList.cancelFlick()
            scrollToHighlight.stop()
            if (animateHighlight) {
                scrollToHighlight.to = targetY
                scrollToHighlight.start()
            } else {
                historyList.positionViewAtIndex(next, ListView.Contain)
            }
        }

        onAboutToShow: {
            animateHighlight = false
            historyList.currentIndex = 0
            historyList.positionViewAtBeginning()
        }
        onOpened: historyList.forceActiveFocus()
        onAboutToHide: scrollToHighlight.stop()

        enter: Transition {
            NumberAnimation { property: "opacity"; from: 0.0; to: 1.0; duration: 100; easing.type: Easing.OutQuad }
        }
        exit: Transition {
            NumberAnimation { property: "opacity"; from: 1.0; to: 0.0; duration: 80; easing.type: Easing.InQuad }
        }

        background: Rectangle {
            radius: 8
            color: historyMenu.darkMode
                ? Qt.tint(historyMenu.palette.window, Qt.alpha("#ffffff", 0.05))
                : historyMenu.palette.base
            border.width: 1
            border.color: Qt.alpha(historyMenu.palette.text, historyMenu.darkMode ? 0.16 : 0.14)
            antialiasing: true
        }

        contentItem: ListView {
            id: historyList

            model: button.entries
            clip: true
            focus: true
            boundsBehavior: Flickable.StopAtBounds
            keyNavigationEnabled: false
            highlightMoveVelocity: -1
            highlightMoveDuration: historyMenu.animateHighlight ? 120 : 0
            highlightResizeDuration: 0
            onMovementStarted: scrollToHighlight.stop()

            Accessible.role: Accessible.PopupMenu
            Accessible.name: button.forward ? qsTr("Forward History") : qsTr("Back History")

            Keys.onUpPressed: historyMenu.moveHighlight(-1)
            Keys.onDownPressed: historyMenu.moveHighlight(1)
            Keys.onReturnPressed: historyMenu.choose(currentIndex)
            Keys.onEnterPressed: historyMenu.choose(currentIndex)
            Keys.onSpacePressed: historyMenu.choose(currentIndex)

            ScrollBar.vertical: OverlayScrollBar {}

            NumberAnimation {
                id: scrollToHighlight
                target: historyList
                property: "contentY"
                duration: 120
                easing.type: Easing.OutCubic
            }

            highlight: Item {
                Rectangle {
                    anchors.fill: parent
                    anchors.leftMargin: 4
                    anchors.rightMargin: 4
                    radius: 5
                    color: Qt.alpha(historyMenu.palette.highlight, historyMenu.darkMode ? 0.24 : 0.14)
                    antialiasing: true
                }
            }

            HoverHandler {
                property point lastPosition: Qt.point(-1, -1)

                function updateHighlight() {
                    if (!hovered)
                        return
                    const position = point.scenePosition
                    if (position.x === lastPosition.x && position.y === lastPosition.y)
                        return
                    lastPosition = position
                    if (!historyMenu.opened)
                        return

                    const contentPoint = historyList.contentItem.mapFromItem(null, position)
                    const index = historyList.indexAt(contentPoint.x, contentPoint.y)
                    if (index >= 0) {
                        scrollToHighlight.stop()
                        historyMenu.animateHighlight = false
                        historyList.currentIndex = index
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

            delegate: Item {
                id: historyItem

                required property int index
                required property var modelData
                readonly property bool isHome: modelData.kind === "home"
                readonly property string title: isHome ? qsTr("Home") : modelData.title

                width: historyList.width
                height: historyMenu.rowHeight

                Accessible.role: Accessible.MenuItem
                Accessible.name: title
                Accessible.selected: ListView.isCurrentItem
                Accessible.onPressAction: historyMenu.choose(index)

                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: 12
                    anchors.rightMargin: 14
                    spacing: 8

                    Text {
                        visible: historyItem.isHome
                        Layout.preferredWidth: 12
                        text: "⌂"
                        horizontalAlignment: Text.AlignHCenter
                        color: historyMenu.palette.text
                    }

                    FileKindIcon {
                        visible: !historyItem.isHome
                        kind: historyItem.modelData.kind
                        foreground: historyMenu.palette.text
                    }

                    Text {
                        Layout.fillWidth: true
                        text: historyItem.title
                        textFormat: Text.PlainText
                        font.pixelSize: 13
                        color: historyMenu.palette.text
                        elide: Text.ElideMiddle
                    }
                }

                MouseArea {
                    anchors.fill: parent
                    cursorShape: Qt.PointingHandCursor
                    onClicked: historyMenu.choose(historyItem.index)
                }
            }
        }
    }
}
