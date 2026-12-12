pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Controls.impl as ControlsImpl
import QtQuick.Layouts
import QtQuick.Templates as T
import Notes.Editor

T.Popup {
    id: popup

    property var entries: []
    property var selectedId: null
    property bool darkMode: false
    property bool showSearch: false
    property bool showIcons: false
    property int iconWidth: 14
    property string emptyText: ""
    property string searchPlaceholder: qsTr("Search…")
    property alias searchText: searchField.text

    signal entrySelected(var entry)

    parent: Overlay.overlay
    modal: false
    focus: showSearch
    dim: false
    padding: 0
    width: 216
    closePolicy: Popup.CloseOnPressOutside | (showSearch ? Popup.CloseOnEscape : 0)

    property int highlightedIndex: 0
    property int scrollBarQuietToken: 0
    property bool animateSelectionSlide: false

    readonly property int rowHeight: 28
    readonly property int slideDuration: 120
    property real listMaxHeight: 244
    readonly property real headerAreaHeight: showSearch ? 38 : 0
    readonly property real computedHeight:
        headerAreaHeight + (showSearch ? 1 : 0) + Math.min(listMaxHeight, Math.max(32, entries.length * rowHeight + 8))

    height: computedHeight

    function ensureHighlightedVisible(animated) {
        if (highlightedIndex < 0 || entries.length === 0)
            return

        if (!animated) {
            scrollToAnim.stop()
            listView.forceLayout()
        }

        const minY = listView.originY - listView.topMargin
        const maxY = Math.max(
            minY,
            listView.originY + listView.contentHeight + listView.bottomMargin - listView.height
        )
        const itemTop = listView.originY + highlightedIndex * rowHeight
        const itemBottom = itemTop + rowHeight
        const currentY = scrollToAnim.running ? scrollToAnim.to : listView.contentY

        // Keep the entire row inside the padded viewport, including at the list edges.
        const rowMinY = itemBottom - listView.height + listView.bottomMargin
        const rowMaxY = itemTop - listView.topMargin
        const targetY = Math.max(minY, Math.min(maxY, rowMaxY, Math.max(rowMinY, currentY)))
        if (Math.abs(targetY - currentY) <= 0.5)
            return

        listView.cancelFlick()
        scrollToAnim.stop()
        if (animated) {
            scrollToAnim.to = targetY
            scrollToAnim.start()
        } else {
            listView.contentY = targetY
        }
    }

    function moveHighlightBy(delta) {
        const count = entries.length
        if (count === 0)
            return
        const prevIdx = highlightedIndex
        const nextIdx = prevIdx < 0
            ? (delta > 0 ? 0 : count - 1)
            : (prevIdx + delta + count) % count
        const smooth = prevIdx >= 0 && Math.abs(nextIdx - prevIdx) === 1
        animateSelectionSlide = smooth
        highlightedIndex = nextIdx
        ensureHighlightedVisible(smooth)
    }

    function suspendScrollBarReveal() {
        ++scrollBarQuietToken
        listScrollBar.ready = false
    }

    function resumeScrollBarRevealLater() {
        const token = ++scrollBarQuietToken
        listScrollBar.ready = false
        Qt.callLater(function() {
            if (popup.scrollBarQuietToken !== token)
                return
            listScrollBar.lastSize = listScrollBar.size
            listScrollBar.lastPosition = listScrollBar.position
            listScrollBar.ready = true
        })
    }

    function handleNavigationKey(key) {
        if (entries.length === 0)
            return false
        switch (key) {
        case Qt.Key_Up:
        case Qt.Key_Down:
            moveHighlightBy(key === Qt.Key_Up ? -1 : 1)
            return true
        case Qt.Key_Return:
        case Qt.Key_Enter:
        case Qt.Key_Tab:
            if (highlightedIndex >= 0 && highlightedIndex < entries.length) {
                entrySelected(entries[highlightedIndex])
                return true
            }
        }
        return false
    }

    function resetHighlight(index = 0) {
        animateSelectionSlide = false
        highlightedIndex = entries.length > 0 ? index : -1
        suspendScrollBarReveal()
        scrollToAnim.stop()
        listView.positionViewAtBeginning()
        resumeScrollBarRevealLater()
    }

    onEntriesChanged: resetHighlight()

    onAboutToShow: {
        suspendScrollBarReveal()
        Qt.callLater(function() {
            if (!popup.visible)
                return
            if (popup.showSearch)
                searchField.forceActiveFocus()
            popup.ensureHighlightedVisible(false)
            popup.resumeScrollBarRevealLater()
        })
    }

    onAboutToHide: scrollToAnim.stop()

    enter: Transition {
        NumberAnimation { property: "opacity"; from: 0.0; to: 1.0; duration: 100; easing.type: Easing.OutQuad }
    }
    exit: Transition {
        NumberAnimation { property: "opacity"; from: 1.0; to: 0.0; duration: 80; easing.type: Easing.InQuad }
    }

    background: Rectangle {
        radius: 8
        color: popup.darkMode
            ? Qt.tint(popup.palette.window, Qt.alpha("#ffffff", 0.05))
            : popup.palette.base
        border.width: 1
        border.color: Qt.alpha(popup.palette.text, popup.darkMode ? 0.16 : 0.14)
        antialiasing: true
    }

    contentItem: ColumnLayout {
        spacing: 0

        Item {
            visible: popup.showSearch
            Layout.fillWidth: true
            Layout.preferredHeight: popup.headerAreaHeight

            T.TextField {
                id: searchField
                anchors.fill: parent
                anchors.leftMargin: 8
                anchors.rightMargin: 8
                anchors.topMargin: 6
                anchors.bottomMargin: 6
                placeholderText: popup.searchPlaceholder
                font.pixelSize: 12
                selectByMouse: true
                leftPadding: 8
                rightPadding: 8
                topPadding: 3
                bottomPadding: 3
                verticalAlignment: TextInput.AlignVCenter
                color: popup.palette.text
                selectionColor: popup.palette.highlight
                selectedTextColor: popup.palette.highlightedText
                placeholderTextColor: Qt.alpha(popup.palette.text, 0.45)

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
                    radius: 5
                    color: Qt.alpha(popup.palette.text, popup.darkMode ? 0.07 : 0.05)
                    border.width: searchField.activeFocus ? 1 : 0
                    border.color: Qt.alpha(popup.palette.highlight, 0.55)
                }

                Keys.onPressed: function(event) {
                    if (inputMethodComposing || (event.modifiers & ~Qt.KeypadModifier) !== Qt.NoModifier)
                        return
                    if (event.key === Qt.Key_Escape) {
                        event.accepted = true
                        popup.close()
                    } else if (event.key !== Qt.Key_Tab && popup.handleNavigationKey(event.key)) {
                        event.accepted = true
                    }
                }
            }
        }

        Rectangle {
            visible: popup.showSearch
            Layout.fillWidth: true
            Layout.preferredHeight: 1
            color: Qt.alpha(popup.palette.text, 0.08)
        }

        Text {
            visible: popup.entries.length === 0 && popup.emptyText.length > 0
            Layout.fillWidth: true
            Layout.fillHeight: true
            leftPadding: 12
            rightPadding: 12
            text: popup.emptyText
            color: popup.palette.placeholderText
            font.pixelSize: 13
            verticalAlignment: Text.AlignVCenter
            elide: Text.ElideRight
        }

        ListView {
            id: listView
            visible: popup.entries.length > 0
            Layout.fillWidth: true
            Layout.fillHeight: true
            clip: true
            topMargin: 4
            bottomMargin: 4
            boundsBehavior: Flickable.StopAtBounds
            keyNavigationEnabled: false
            model: popup.entries

            SpanInspector { id: overscrollInspector }

            Component.onCompleted: overscrollInspector.installOverscrollFilter(listView)
            onMovementStarted: scrollToAnim.stop()

            NumberAnimation {
                id: scrollToAnim
                target: listView
                property: "contentY"
                duration: popup.slideDuration
                easing.type: Easing.OutCubic
            }

            // Smooth sliding highlight pill behind list rows for Up/Down keyboard navigation.
            Rectangle {
                id: selectionPill
                parent: listView.contentItem
                z: -1
                visible: popup.highlightedIndex >= 0 && popup.highlightedIndex < popup.entries.length
                x: 4
                y: listView.originY + Math.max(0, popup.highlightedIndex) * popup.rowHeight
                width: Math.max(0, listView.width - 8)
                height: popup.rowHeight
                radius: 5
                antialiasing: true
                color: Qt.alpha(popup.palette.highlight, popup.darkMode ? 0.24 : 0.14)

                Behavior on y {
                    enabled: popup.animateSelectionSlide
                    NumberAnimation {
                        duration: popup.slideDuration
                        easing.type: Easing.OutCubic
                    }
                }
            }

            // Track the pointer in scene coordinates so a moving list cannot change the
            // selection beneath a stationary cursor.
            HoverHandler {
                parent: listView
                property point lastPosition: Qt.point(-1, -1)

                function updateHighlight() {
                    if (!hovered)
                        return
                    const position = point.scenePosition
                    if (position.x === lastPosition.x && position.y === lastPosition.y)
                        return
                    lastPosition = position
                    if (!popup.opened)
                        return

                    const contentPt = listView.contentItem.mapFromItem(null, position)
                    const idx = listView.indexAt(contentPt.x, contentPt.y)
                    if (idx >= 0 && idx < popup.entries.length) {
                        scrollToAnim.stop()
                        popup.animateSelectionSlide = false
                        popup.highlightedIndex = idx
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
                if (!listScrollBar.ready)
                    return
                const minY = originY - topMargin
                const maxY = Math.max(minY, originY + contentHeight + bottomMargin - height)
                if (contentY < minY - 0.5 || contentY > maxY + 0.5)
                    listScrollBar.showForScroll()
            }

            ScrollBar.vertical: OverlayScrollBar {
                id: listScrollBar
                onPressedChanged: {
                    if (pressed)
                        scrollToAnim.stop()
                }
                policy: listView.contentHeight + listView.topMargin + listView.bottomMargin > listView.height + 0.5
                    ? ScrollBar.AsNeeded
                    : ScrollBar.AlwaysOff
            }

            delegate: Item {
                id: rowItem
                required property int index
                required property var modelData

                readonly property bool isCurrent:
                    modelData.id === popup.selectedId
                readonly property bool isFile: !!modelData && modelData.visibleExtension !== undefined
                readonly property bool hasDetail: !!modelData && !!modelData.detail

                width: listView.width
                height: popup.rowHeight
                Accessible.role: Accessible.MenuItem
                Accessible.name: modelData.name
                Accessible.onPressAction: popup.entrySelected(modelData)

                Item {
                    anchors.fill: parent
                    anchors.leftMargin: 4
                    anchors.rightMargin: 4

                    RowLayout {
                        anchors.fill: parent
                        anchors.leftMargin: 8
                        anchors.rightMargin: 8
                        spacing: 6

                        Item {
                            visible: popup.showIcons
                            Layout.preferredWidth: popup.iconWidth
                            Layout.fillHeight: true

                            ControlsImpl.ColorImage {
                                readonly property string iconName: rowItem.isCurrent
                                    ? "check" : (rowItem.modelData.icon || "")
                                anchors.centerIn: parent
                                width: Math.min(16, popup.iconWidth)
                                height: width
                                sourceSize: Qt.size(32, 32)
                                source: iconName ? "qrc:/qt/qml/Notes/Editor/assets/lucide/" + iconName + ".svg" : ""
                                color: rowItem.isCurrent ? popup.palette.highlight : popup.palette.placeholderText
                            }
                        }

                        Text {
                            visible: !rowItem.isFile
                            Layout.fillWidth: true
                            text: rowItem.modelData ? (rowItem.modelData.name || "") : ""
                            textFormat: Text.PlainText
                            font.pixelSize: 13
                            font.weight: rowItem.isCurrent ? Font.Medium : Font.Normal
                            color: rowItem.modelData && rowItem.modelData.accent
                                ? popup.palette.highlight
                                : popup.palette.text
                            elide: Text.ElideRight
                            verticalAlignment: Text.AlignVCenter
                        }

                        // File entries fade their extension and show their folder after the name.
                        FileDisplayNameLabel {
                            visible: rowItem.isFile
                            Layout.alignment: Qt.AlignLeft | Qt.AlignVCenter
                            Layout.preferredWidth: implicitWidth
                            Layout.maximumWidth: implicitWidth
                            Layout.minimumWidth: Math.min(implicitWidth, 60)
                            Layout.fillHeight: true
                            baseName: rowItem.isFile ? rowItem.modelData.baseName : ""
                            visibleExtension: rowItem.isFile ? rowItem.modelData.visibleExtension : ""
                            elideMode: Text.ElideMiddle
                            font.pixelSize: 13
                            baseColor: popup.palette.text
                            extensionColor: Qt.alpha(popup.palette.text, 0.42)
                        }

                        // Always present for files, so it takes the spare width and the name stays left.
                        Text {
                            visible: rowItem.isFile
                            Layout.fillWidth: true
                            text: rowItem.hasDetail ? rowItem.modelData.detail : ""
                            textFormat: Text.PlainText
                            font.pixelSize: 12
                            color: popup.palette.placeholderText
                            elide: Text.ElideLeft
                            horizontalAlignment: Text.AlignRight
                            verticalAlignment: Text.AlignVCenter
                        }
                    }

                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: popup.entrySelected(rowItem.modelData)
                    }
                }
            }
        }
    }
}
