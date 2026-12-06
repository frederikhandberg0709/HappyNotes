pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls
import QtQuick.Controls.impl as ControlsImpl
import QtQuick.Dialogs as NativeDialogs
import QtQuick.Effects
import QtQuick.Layouts
import QtQuick.Templates as T
import Notes.Editor

// Smoothly animated frosted-glass Space switcher dropdown (with inline emoji/image icon picker).
// Lives as a sibling of `windowBackdropTarget` in EditorWindow so it can sample and blur the live
// content behind the menu.
FocusScope {
    id: root

    property Item anchorItem: null
    property Item backdropSource: null
    property real devicePixelRatio: 1.0
    property var spaceRegistry: null
    property var spaces: []
    property string currentSpaceUrl: ""
    property string currentSpaceName: ""
    property string currentIconKind: ""
    property string currentIconValue: ""

    property bool openRequested: false
    readonly property bool isOpen: openRequested
    readonly property bool dialogOpen: imageFileDialog.visible

    // Animation & mode state.
    property real openProgress: 0.0
    property string mode: "spaces" // "spaces" | "iconPicker"
    property bool heightAnimEnabled: false
    property int highlightedIndex: -1
    property bool animateSelectionSlide: false
    property string iconErrorText: ""

    // Mapped anchor coordinates in overlay space.
    property real anchorLeftX: 10
    property real anchorTopY: 42
    // When the anchor sits near the bottom of the window (Space switcher in the sidebar footer),
    // the card opens upward with its bottom edge resting just above the anchor.
    property bool openUpward: false
    property real anchorBottomY: 0
    readonly property real availableCardSpace: openUpward ? anchorBottomY : height - anchorTopY

    readonly property bool darkMode: AppearanceSettings.darkTheme
    readonly property bool useGlassBlur:
        backdropSource !== null && GraphicsInfo.api !== GraphicsInfo.Software
    readonly property real cardRadius: 12
    readonly property real cardWidth: Math.min(276, Math.max(220, width - 20))
    readonly property int spaceRowHeight: 36
    readonly property int actionRowHeight: 31
    readonly property int listPadY: 5
    readonly property int listMaxHeight: Math.min(264, Math.max(72, availableCardSpace - 170))
    readonly property bool hasAssignedSpace: currentSpaceUrl.length > 0
    readonly property int footerActionCount: hasAssignedSpace ? 3 : 2

    readonly property var curatedEmojis: [
        "🪐", "📝", "🏠", "💼", "🚀", "🧠",
        "💡", "🎨", "📚", "🌿", "⚡", "🔥",
        "✨", "🧭", "🛠️", "📊", "🎵", "📷",
        "🧪", "❤️", "⭐", "🎯", "🗂️", "📁"
    ]

    readonly property real spacesListContentHeight:
        spaces && spaces.length > 0
            ? Math.min(listMaxHeight, spaces.length * spaceRowHeight + listPadY * 2)
            : 44
    readonly property real spacesViewHeight:
        spacesListContentHeight + 1 + footerActionCount * actionRowHeight + 10
    readonly property real iconPickerHeight: Math.max(120, iconPickerView.implicitHeight)
    readonly property real targetCardHeight:
        Math.min(
            Math.max(96, availableCardSpace - 16),
            mode === "iconPicker" ? iconPickerHeight : spacesViewHeight
        )
    property real animatedCardHeight: targetCardHeight

    readonly property real cardX: Math.max(10, Math.min(anchorLeftX, width - cardWidth - 10))
    readonly property real cardRestY: openUpward
        ? Math.max(10, anchorBottomY - animatedCardHeight)
        : Math.max(10, Math.min(anchorTopY, height - animatedCardHeight - 10))
    readonly property real cardY: cardRestY + (openUpward ? 7 : -7) * (1.0 - openProgress)

    signal spaceChosen(string url)
    signal openFolderRequested()
    signal showAllSpacesRequested()
    signal dismissed()

    visible: openProgress > 0.004
    enabled: openRequested

    SelectionColors {
        id: selectionColors
        accent: root.palette.highlight
    }

    function isCurrentSpace(url) {
        if (!hasAssignedSpace || !url)
            return false
        if (spaceRegistry)
            return spaceRegistry.sameFolder(url, currentSpaceUrl)
        return url === currentSpaceUrl
    }

    function syncAnchorPosition() {
        if (!anchorItem)
            return
        const pt = anchorItem.mapToItem(root, 0, anchorItem.height + 6)
        anchorLeftX = Math.round(pt.x)
        anchorTopY = Math.round(pt.y)
        anchorBottomY = Math.round(anchorItem.mapToItem(root, 0, -6).y)
    }

    function totalSelectableCount() {
        return (spaces ? spaces.length : 0) + footerActionCount
    }

    function open() {
        syncAnchorPosition()
        mode = "spaces"
        iconErrorText = ""
        emojiInput.text = currentIconKind === "emoji" ? currentIconValue : ""
        heightAnimEnabled = false
        animatedCardHeight = targetCardHeight
        animateSelectionSlide = false
        highlightedIndex = -1
        spaceListView.positionViewAtBeginning()
        openRequested = true
        closeAnim.stop()
        openAnim.from = openProgress
        openAnim.to = 1.0
        openAnim.start()
        keyboardTrap.forceActiveFocus()
        Qt.callLater(function() {
            if (root.openRequested)
                root.heightAnimEnabled = true
        })
    }

    function close(restoreFocus) {
        if (!openRequested && openProgress <= 0.004)
            return
        heightAnimEnabled = false
        openRequested = false
        openAnim.stop()
        closeAnim.from = openProgress
        closeAnim.to = 0.0
        closeAnim.start()
        if (restoreFocus !== false)
            dismissed()
    }

    function toggle() {
        if (openRequested)
            close(true)
        else
            open()
    }

    function enterIconPicker() {
        if (!hasAssignedSpace)
            return
        iconErrorText = ""
        emojiInput.text = currentIconKind === "emoji" ? currentIconValue : ""
        mode = "iconPicker"
        Qt.callLater(function() {
            if (root.openRequested && root.mode === "iconPicker")
                emojiInput.forceActiveFocus()
        })
    }

    function leaveIconPicker() {
        iconErrorText = ""
        mode = "spaces"
        keyboardTrap.forceActiveFocus()
    }

    function applyEmoji(rawEmoji) {
        if (!spaceRegistry || !hasAssignedSpace)
            return
        const err = spaceRegistry.setSpaceEmoji(currentSpaceUrl, rawEmoji)
        if (err && err.length > 0) {
            iconErrorText = err
            return
        }
        iconErrorText = ""
        emojiInput.text = rawEmoji.trim()
    }

    function applyImage(fileUrl) {
        if (!spaceRegistry || !hasAssignedSpace || !fileUrl)
            return
        const err = spaceRegistry.setSpaceImage(currentSpaceUrl, fileUrl)
        if (err && err.length > 0) {
            iconErrorText = err
            return
        }
        iconErrorText = ""
        emojiInput.text = ""
    }

    function clearIcon() {
        if (!spaceRegistry || !hasAssignedSpace)
            return
        const err = spaceRegistry.clearSpaceIcon(currentSpaceUrl)
        if (err && err.length > 0) {
            iconErrorText = err
            return
        }
        iconErrorText = ""
        emojiInput.text = ""
    }

    function moveHighlight(delta) {
        const total = totalSelectableCount()
        if (total <= 0)
            return
        const prev = highlightedIndex
        let next = prev < 0 ? (delta > 0 ? 0 : total - 1) : (prev + delta + total) % total
        const spaceCount = spaces ? spaces.length : 0
        // Skip missing Spaces during keyboard navigation if possible.
        for (let tries = 0; tries < total; ++tries) {
            if (next < spaceCount && spaces[next] && spaces[next].missing)
                next = (next + delta + total) % total
            else
                break
        }
        animateSelectionSlide = prev >= 0 && Math.abs(next - prev) === 1
        highlightedIndex = next
        if (next >= 0 && next < spaceCount)
            spaceListView.positionViewAtIndex(next, ListView.Contain)
    }

    function activateHighlighted() {
        const spaceCount = spaces ? spaces.length : 0
        if (highlightedIndex < 0 || highlightedIndex >= totalSelectableCount())
            return
        if (highlightedIndex < spaceCount) {
            const entry = spaces[highlightedIndex]
            if (!entry || entry.missing)
                return
            const url = entry.url
            const alreadyCurrent = isCurrentSpace(url)
            close(true)
            if (!alreadyCurrent)
                spaceChosen(url)
            return
        }
        const actionIdx = highlightedIndex - spaceCount
        if (hasAssignedSpace) {
            if (actionIdx === 0)
                enterIconPicker()
            else if (actionIdx === 1) {
                close(false)
                openFolderRequested()
            } else if (actionIdx === 2) {
                close(false)
                showAllSpacesRequested()
            }
        } else {
            if (actionIdx === 0) {
                close(false)
                openFolderRequested()
            } else if (actionIdx === 1) {
                close(false)
                showAllSpacesRequested()
            }
        }
    }

    onTargetCardHeightChanged: {
        if (!heightAnimEnabled) {
            heightAnim.stop()
            animatedCardHeight = targetCardHeight
        } else {
            heightAnim.stop()
            heightAnim.from = animatedCardHeight
            heightAnim.to = targetCardHeight
            heightAnim.start()
        }
    }

    onWidthChanged: if (openRequested) syncAnchorPosition()
    onAnchorItemChanged: if (openRequested) close(false)
    onHeightChanged: if (openRequested) syncAnchorPosition()

    NumberAnimation {
        id: openAnim
        target: root
        property: "openProgress"
        duration: 210
        easing.type: Easing.OutQuint
    }

    NumberAnimation {
        id: closeAnim
        target: root
        property: "openProgress"
        duration: 135
        easing.type: Easing.InCubic
    }

    NumberAnimation {
        id: heightAnim
        target: root
        property: "animatedCardHeight"
        duration: 190
        easing.type: Easing.OutCubic
    }

    NativeDialogs.FileDialog {
        id: imageFileDialog
        title: qsTr("Choose Space Logo Image")
        nameFilters: [
            qsTr("Images (*.png *.jpg *.jpeg *.webp *.gif *.svg *.heic *.avif *.bmp *.tif *.tiff)"),
            qsTr("All files (*)")
        ]
        onAccepted: root.applyImage(selectedFile)
    }

    // Invisible focus target for Up/Down/Return/Escape navigation while in Spaces mode.
    Item {
        id: keyboardTrap
        focus: root.openRequested && root.mode === "spaces"
        Keys.onPressed: function(event) {
            if (event.key === Qt.Key_Escape) {
                event.accepted = true
                root.close(true)
            } else if (event.key === Qt.Key_Up) {
                event.accepted = true
                root.moveHighlight(-1)
            } else if (event.key === Qt.Key_Down) {
                event.accepted = true
                root.moveHighlight(1)
            } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                event.accepted = true
                root.activateHighlighted()
            }
        }
    }

    // Full-window click-away catcher; swallows outside presses cleanly so clicking the Space pill
    // while open toggles the menu shut without re-opening it.
    MouseArea {
        anchors.fill: parent
        enabled: root.openRequested
        acceptedButtons: Qt.AllButtons
        onPressed: function(mouse) {
            mouse.accepted = true
            root.close(true)
        }
        onWheel: function(wheel) {
            wheel.accepted = true
        }
    }

    // Animated floating dropdown card.
    Item {
        id: cardContainer
        x: root.cardX
        y: root.cardY
        width: root.cardWidth
        height: root.animatedCardHeight
        opacity: Math.min(1.0, root.openProgress * 1.45)
        scale: 0.94 + 0.06 * root.openProgress
        transformOrigin: root.openUpward ? Item.BottomLeft : Item.TopLeft

        // Prevent clicks inside the card from dismissing the menu.
        MouseArea {
            anchors.fill: parent
            acceptedButtons: Qt.AllButtons
            onPressed: function(mouse) { mouse.accepted = true }
            onWheel: function(wheel) { wheel.accepted = true }
        }

        // Soft floating shadow emitter.
        Rectangle {
            id: shadowEmitter
            anchors.fill: parent
            radius: root.cardRadius
            color: root.darkMode ? "#121216" : "#ffffff"
            antialiasing: true
            visible: false
        }

        MultiEffect {
            anchors.fill: shadowEmitter
            source: shadowEmitter
            visible: root.visible
            autoPaddingEnabled: true
            shadowEnabled: true
            shadowColor: Qt.alpha("#000000", root.darkMode ? 0.52 : 0.20)
            shadowOpacity: 1.0
            shadowBlur: 0.85
            blurMax: 32
            shadowHorizontalOffset: 0
            shadowVerticalOffset: 10
            shadowScale: 1.0
        }

        // Real-time frosted-glass backdrop blur clipped to rounded card corners.
        Item {
            id: glassBackdrop
            anchors.fill: parent
            visible: root.useGlassBlur && root.visible

            ShaderEffectSource {
                id: backdropCapture
                anchors.fill: parent
                visible: false
                sourceItem: root.useGlassBlur ? root.backdropSource : null
                sourceRect: Qt.rect(
                    Math.max(0, cardContainer.x),
                    Math.max(0, cardContainer.y),
                    Math.max(1, cardContainer.width),
                    Math.max(1, cardContainer.height)
                )
                textureSize: Qt.size(
                    Math.max(1, Math.round(cardContainer.width * Math.max(1.0, root.devicePixelRatio) * 0.5)),
                    Math.max(1, Math.round(cardContainer.height * Math.max(1.0, root.devicePixelRatio) * 0.5))
                )
                live: root.visible && root.useGlassBlur
                hideSource: false
                smooth: true
                wrapMode: ShaderEffectSource.ClampToEdge
            }

            Rectangle {
                id: glassMaskShape
                anchors.fill: parent
                radius: root.cardRadius
                color: "#ffffff"
                antialiasing: true
                visible: false
            }

            ShaderEffectSource {
                id: glassMaskTexture
                sourceItem: root.useGlassBlur ? glassMaskShape : null
                hideSource: true
                visible: false
            }

            MultiEffect {
                anchors.fill: parent
                source: backdropCapture
                blurEnabled: true
                blur: 1.0
                blurMax: 44
                saturation: root.darkMode ? 0.14 : 0.08
                maskEnabled: true
                maskSource: glassMaskTexture
                autoPaddingEnabled: false
            }
        }

        // Translucent surface tint + crisp outer border + subtle top specular edge.
        Rectangle {
            id: cardSurface
            anchors.fill: parent
            radius: root.cardRadius
            antialiasing: true
            color: root.darkMode
                ? Qt.alpha(Qt.tint(root.palette.window, Qt.alpha("#ffffff", 0.06)), root.useGlassBlur ? 0.78 : 0.96)
                : Qt.alpha(root.palette.base, root.useGlassBlur ? 0.84 : 0.97)
            border.width: 1
            border.color: Qt.alpha(root.palette.windowText, root.darkMode ? 0.18 : 0.14)

            Rectangle {
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.top: parent.top
                anchors.leftMargin: root.cardRadius
                anchors.rightMargin: root.cardRadius
                anchors.topMargin: 1
                height: 1
                color: Qt.alpha("#ffffff", root.darkMode ? 0.11 : 0.55)
            }
        }

        // Clipped interior so animated height morphing stays cleanly inside the rounded card.
        Item {
            id: cardInterior
            anchors.fill: parent
            clip: true

            // ============================================================
            // VIEW 1: SPACES LIST + FOOTER ACTIONS
            // ============================================================
            ColumnLayout {
                id: spacesView
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.top: parent.top
                height: root.spacesViewHeight
                spacing: 0
                visible: opacity > 0.01
                opacity: root.mode === "spaces" ? 1.0 : 0.0

                transform: Translate {
                    x: root.mode === "spaces" ? 0 : -10
                    Behavior on x {
                        NumberAnimation { duration: 180; easing.type: Easing.OutCubic }
                    }
                }

                Behavior on opacity {
                    NumberAnimation { duration: 150; easing.type: Easing.OutCubic }
                }

                // Empty state when no Spaces are registered yet.
                Item {
                    visible: !root.spaces || root.spaces.length === 0
                    Layout.fillWidth: true
                    Layout.preferredHeight: 44

                    Text {
                        anchors.centerIn: parent
                        text: qsTr("No Spaces yet")
                        font.pixelSize: 13
                        color: Qt.alpha(root.palette.windowText, 0.5)
                    }
                }

                // Scrollable Spaces list with rubber-banding overscroll & sliding highlight.
                ListView {
                    id: spaceListView
                    visible: root.spaces && root.spaces.length > 0
                    Layout.fillWidth: true
                    Layout.preferredHeight: root.spacesListContentHeight
                    clip: true
                    topMargin: root.listPadY
                    bottomMargin: root.listPadY
                    boundsBehavior: Flickable.StopAtBounds
                    keyNavigationEnabled: false
                    model: root.spaces

                    SpanInspector { id: overscrollInspector }
                    Component.onCompleted: overscrollInspector.installOverscrollFilter(spaceListView)

                    ScrollBar.vertical: OverlayScrollBar {
                        policy: spaceListView.contentHeight + spaceListView.topMargin + spaceListView.bottomMargin > spaceListView.height + 0.5
                            ? ScrollBar.AsNeeded
                            : ScrollBar.AlwaysOff
                    }

                    // Smooth sliding highlight pill behind list rows.
                    Rectangle {
                        parent: spaceListView.contentItem
                        z: -1
                        visible: root.mode === "spaces"
                            && root.highlightedIndex >= 0
                            && root.highlightedIndex < (root.spaces ? root.spaces.length : 0)
                        x: 5
                        y: spaceListView.originY + Math.max(0, root.highlightedIndex) * root.spaceRowHeight
                        width: Math.max(0, spaceListView.width - 10)
                        height: root.spaceRowHeight
                        radius: 7
                        antialiasing: true
                        color: Qt.alpha(root.palette.windowText, root.darkMode ? 0.10 : 0.07)

                        Behavior on y {
                            enabled: root.animateSelectionSlide
                            NumberAnimation {
                                duration: 110
                                easing.type: Easing.OutCubic
                            }
                        }
                    }

                    delegate: Item {
                        id: spaceRow
                        required property int index
                        required property var modelData

                        readonly property var space: modelData
                        readonly property bool isCurrent: root.isCurrentSpace(space.url)
                        readonly property bool isMissing: !!space.missing

                        width: spaceListView.width
                        height: root.spaceRowHeight

                        Accessible.role: Accessible.MenuItem
                        Accessible.name: space.name
                        Accessible.checked: isCurrent

                        MouseArea {
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: spaceRow.isMissing ? Qt.ArrowCursor : Qt.PointingHandCursor
                            onEntered: {
                                if (!spaceRow.isMissing) {
                                    root.animateSelectionSlide = false
                                    root.highlightedIndex = spaceRow.index
                                }
                            }
                            onExited: {
                                if (root.highlightedIndex === spaceRow.index)
                                    root.highlightedIndex = -1
                            }
                            onClicked: {
                                if (spaceRow.isMissing)
                                    return
                                const url = spaceRow.space.url
                                const alreadyCurrent = spaceRow.isCurrent
                                root.close(true)
                                if (!alreadyCurrent)
                                    root.spaceChosen(url)
                            }
                        }

                        RowLayout {
                            anchors.fill: parent
                            anchors.leftMargin: 11
                            anchors.rightMargin: 12
                            spacing: 9

                            SpaceLogo {
                                Layout.alignment: Qt.AlignVCenter
                                size: 22
                                cornerRadius: 6
                                iconKind: spaceRow.space.iconKind || ""
                                iconValue: spaceRow.space.iconValue || ""
                                spaceName: spaceRow.space.name || ""
                                missing: spaceRow.isMissing
                                darkMode: root.darkMode
                                accentColor: root.palette.highlight
                                foregroundColor: root.palette.windowText
                            }

                            Text {
                                Layout.fillWidth: true
                                Layout.alignment: Qt.AlignVCenter
                                text: spaceRow.space.name || ""
                                textFormat: Text.PlainText
                                font.pixelSize: 13
                                font.weight: spaceRow.isCurrent ? Font.DemiBold : Font.Medium
                                color: Qt.alpha(root.palette.windowText, spaceRow.isMissing ? 0.42 : 0.95)
                                elide: Text.ElideRight
                            }

                            Text {
                                visible: spaceRow.isMissing
                                Layout.alignment: Qt.AlignVCenter
                                text: qsTr("Missing")
                                font.pixelSize: 11
                                color: "#d97706"
                            }

                            Text {
                                visible: !spaceRow.isMissing && !spaceRow.isCurrent && !!spaceRow.space.pinned
                                Layout.alignment: Qt.AlignVCenter
                                text: qsTr("Pinned")
                                font.pixelSize: 11
                                color: Qt.alpha(root.palette.windowText, 0.42)
                            }

                            // Crisp checkmark for the window's currently assigned Space.
                            Canvas {
                                visible: !spaceRow.isMissing && spaceRow.isCurrent
                                Layout.preferredWidth: 14
                                Layout.preferredHeight: 14
                                Layout.alignment: Qt.AlignVCenter
                                antialiasing: true
                                readonly property color strokeColor: selectionColors.accent
                                onStrokeColorChanged: requestPaint()
                                onVisibleChanged: if (visible) requestPaint()
                                Component.onCompleted: requestPaint()
                                onPaint: {
                                    const ctx = getContext("2d")
                                    ctx.clearRect(0, 0, width, height)
                                    ctx.strokeStyle = strokeColor
                                    ctx.lineWidth = 1.8
                                    ctx.lineCap = "round"
                                    ctx.lineJoin = "round"
                                    ctx.beginPath()
                                    ctx.moveTo(2.6, 7.4)
                                    ctx.lineTo(5.6, 10.4)
                                    ctx.lineTo(11.4, 3.8)
                                    ctx.stroke()
                                }
                            }
                        }
                    }
                }

                // Hairline separator.
                Rectangle {
                    Layout.fillWidth: true
                    Layout.preferredHeight: 1
                    color: Qt.alpha(root.palette.windowText, root.darkMode ? 0.10 : 0.09)
                }

                // Footer action rows.
                ColumnLayout {
                    Layout.fillWidth: true
                    Layout.topMargin: 5
                    Layout.bottomMargin: 5
                    spacing: 0

                    component MenuActionRow: Item {
                        id: actionRow
                        property string label: ""
                        property url iconSource: ""
                        property int actionOffset: 0
                        signal triggered()

                        readonly property int globalIndex: (root.spaces ? root.spaces.length : 0) + actionOffset
                        readonly property bool highlighted: root.mode === "spaces" && root.highlightedIndex === globalIndex

                        Layout.fillWidth: true
                        Layout.preferredHeight: root.actionRowHeight

                        Rectangle {
                            anchors.fill: parent
                            anchors.leftMargin: 5
                            anchors.rightMargin: 5
                            radius: 7
                            antialiasing: true
                            color: actionRow.highlighted
                                ? Qt.alpha(root.palette.windowText, root.darkMode ? 0.10 : 0.07)
                                : "transparent"

                            Behavior on color {
                                ColorAnimation { duration: 100; easing.type: Easing.OutCubic }
                            }
                        }

                        RowLayout {
                            anchors.fill: parent
                            anchors.leftMargin: 13
                            anchors.rightMargin: 13
                            spacing: 9

                            ControlsImpl.ColorImage {
                                Layout.preferredWidth: 14
                                Layout.preferredHeight: 14
                                Layout.alignment: Qt.AlignVCenter
                                source: actionRow.iconSource
                                sourceSize.width: Math.ceil(width * Screen.devicePixelRatio)
                                sourceSize.height: Math.ceil(height * Screen.devicePixelRatio)
                                color: root.palette.windowText
                                opacity: actionRow.highlighted ? 0.92 : 0.62
                            }

                            Text {
                                Layout.fillWidth: true
                                Layout.alignment: Qt.AlignVCenter
                                text: actionRow.label
                                textFormat: Text.PlainText
                                font.pixelSize: 13
                                color: Qt.alpha(root.palette.windowText, actionRow.highlighted ? 0.98 : 0.84)
                                elide: Text.ElideRight
                            }
                        }

                        MouseArea {
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onEntered: {
                                root.animateSelectionSlide = false
                                root.highlightedIndex = actionRow.globalIndex
                            }
                            onExited: {
                                if (root.highlightedIndex === actionRow.globalIndex)
                                    root.highlightedIndex = -1
                            }
                            onClicked: actionRow.triggered()
                        }
                    }

                    MenuActionRow {
                        visible: root.hasAssignedSpace
                        actionOffset: 0
                        iconSource: "qrc:/qt/qml/Notes/Editor/assets/lucide/image.svg"
                        label: qsTr("Customize Space Icon…")
                        onTriggered: root.enterIconPicker()
                    }

                    MenuActionRow {
                        actionOffset: root.hasAssignedSpace ? 1 : 0
                        iconSource: "qrc:/qt/qml/Notes/Editor/assets/lucide/folder.svg"
                        label: qsTr("Open Folder as Space…")
                        onTriggered: {
                            root.close(false)
                            root.openFolderRequested()
                        }
                    }

                    MenuActionRow {
                        actionOffset: root.hasAssignedSpace ? 2 : 1
                        iconSource: "qrc:/qt/qml/Notes/Editor/assets/lucide/layout-dashboard.svg"
                        label: qsTr("Show All Spaces…")
                        onTriggered: {
                            root.close(false)
                            root.showAllSpacesRequested()
                        }
                    }
                }
            }

            // ============================================================
            // VIEW 2: INLINE SPACE ICON PICKER (EMOJI OR DEDICATED IMAGE)
            // ============================================================
            ColumnLayout {
                id: iconPickerView
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.top: parent.top
                spacing: 0
                visible: opacity > 0.01
                opacity: root.mode === "iconPicker" ? 1.0 : 0.0

                transform: Translate {
                    x: root.mode === "iconPicker" ? 0 : 10
                    Behavior on x {
                        NumberAnimation { duration: 180; easing.type: Easing.OutCubic }
                    }
                }

                Behavior on opacity {
                    NumberAnimation { duration: 150; easing.type: Easing.OutCubic }
                }

                // Header bar with Back button + live logo preview.
                Item {
                    Layout.fillWidth: true
                    Layout.preferredHeight: 36

                    RowLayout {
                        anchors.fill: parent
                        anchors.leftMargin: 6
                        anchors.rightMargin: 10
                        spacing: 6

                        AbstractButton {
                            id: backToSpacesButton
                            Layout.alignment: Qt.AlignVCenter
                            implicitWidth: backRow.implicitWidth + 12
                            implicitHeight: 26
                            hoverEnabled: true
                            onClicked: root.leaveIconPicker()

                            HoverHandler { cursorShape: Qt.PointingHandCursor }

                            background: Rectangle {
                                radius: 6
                                color: backToSpacesButton.down
                                    ? Qt.alpha(root.palette.windowText, root.darkMode ? 0.14 : 0.10)
                                    : (backToSpacesButton.hovered
                                        ? Qt.alpha(root.palette.windowText, root.darkMode ? 0.09 : 0.06)
                                        : "transparent")
                            }

                            contentItem: Row {
                                id: backRow
                                anchors.centerIn: parent
                                spacing: 4

                                Text {
                                    text: "‹"
                                    font.pixelSize: 15
                                    font.weight: Font.Medium
                                    color: Qt.alpha(root.palette.windowText, 0.72)
                                    anchors.verticalCenter: parent.verticalCenter
                                }

                                Text {
                                    text: qsTr("Space Icon")
                                    font.pixelSize: 13
                                    font.weight: Font.DemiBold
                                    color: root.palette.windowText
                                    anchors.verticalCenter: parent.verticalCenter
                                }
                            }
                        }

                        Item { Layout.fillWidth: true }

                        SpaceLogo {
                            Layout.alignment: Qt.AlignVCenter
                            size: 20
                            cornerRadius: 5
                            iconKind: root.currentIconKind
                            iconValue: root.currentIconValue
                            spaceName: root.currentSpaceName
                            darkMode: root.darkMode
                            accentColor: root.palette.highlight
                            foregroundColor: root.palette.windowText
                        }
                    }
                }

                Rectangle {
                    Layout.fillWidth: true
                    Layout.preferredHeight: 1
                    color: Qt.alpha(root.palette.windowText, root.darkMode ? 0.10 : 0.09)
                }

                // Custom emoji input field.
                Item {
                    Layout.fillWidth: true
                    Layout.preferredHeight: 42

                    RowLayout {
                        anchors.fill: parent
                        anchors.leftMargin: 10
                        anchors.rightMargin: 10
                        anchors.topMargin: 7
                        anchors.bottomMargin: 7
                        spacing: 6

                        T.TextField {
                            id: emojiInput
                            Layout.fillWidth: true
                            Layout.fillHeight: true
                            placeholderText: qsTr("Type or paste emoji…")
                            font.pixelSize: 13
                            selectByMouse: true
                            leftPadding: 8
                            rightPadding: 8
                            verticalAlignment: TextInput.AlignVCenter
                            color: root.palette.windowText
                            selectionColor: root.palette.highlight
                            selectedTextColor: root.palette.highlightedText
                            placeholderTextColor: Qt.alpha(root.palette.windowText, 0.45)

                            Text {
                                visible: emojiInput.text.length === 0 && !emojiInput.preeditText
                                anchors.fill: parent
                                anchors.leftMargin: emojiInput.leftPadding
                                anchors.rightMargin: emojiInput.rightPadding
                                text: emojiInput.placeholderText
                                font: emojiInput.font
                                color: emojiInput.placeholderTextColor
                                verticalAlignment: Text.AlignVCenter
                                elide: Text.ElideRight
                            }

                            background: Rectangle {
                                radius: 6
                                color: Qt.alpha(root.palette.windowText, root.darkMode ? 0.07 : 0.05)
                                border.width: 1
                                border.color: emojiInput.activeFocus
                                    ? Qt.alpha(root.palette.highlight, 0.65)
                                    : Qt.alpha(root.palette.windowText, root.darkMode ? 0.12 : 0.10)
                            }

                            onAccepted: {
                                if (text.trim().length > 0)
                                    root.applyEmoji(text)
                            }
                            Keys.onEscapePressed: function(event) {
                                event.accepted = true
                                root.leaveIconPicker()
                            }
                        }

                        AbstractButton {
                            id: applyEmojiButton
                            Layout.fillHeight: true
                            implicitWidth: 46
                            enabled: emojiInput.text.trim().length > 0
                            hoverEnabled: true
                            onClicked: root.applyEmoji(emojiInput.text)

                            HoverHandler {
                                enabled: applyEmojiButton.enabled
                                cursorShape: Qt.PointingHandCursor
                            }

                            background: Rectangle {
                                radius: 6
                                color: !applyEmojiButton.enabled
                                    ? Qt.alpha(root.palette.windowText, root.darkMode ? 0.05 : 0.04)
                                    : (applyEmojiButton.down
                                        ? Qt.alpha(selectionColors.accent, 0.34)
                                        : (applyEmojiButton.hovered
                                            ? Qt.alpha(selectionColors.accent, 0.24)
                                            : Qt.alpha(selectionColors.accent, 0.16)))
                                border.width: 1
                                border.color: applyEmojiButton.enabled
                                    ? selectionColors.border
                                    : Qt.alpha(root.palette.windowText, 0.08)
                            }

                            contentItem: Text {
                                text: qsTr("Set")
                                font.pixelSize: 12
                                font.weight: Font.Medium
                                color: applyEmojiButton.enabled
                                    ? root.palette.windowText
                                    : Qt.alpha(root.palette.windowText, 0.35)
                                horizontalAlignment: Text.AlignHCenter
                                verticalAlignment: Text.AlignVCenter
                            }
                        }
                    }
                }

                // Curated emoji grid (6 × 4).
                GridLayout {
                    Layout.fillWidth: true
                    Layout.leftMargin: 10
                    Layout.rightMargin: 10
                    Layout.topMargin: 2
                    Layout.bottomMargin: 8
                    columns: 6
                    rowSpacing: 4
                    columnSpacing: 4

                    Repeater {
                        model: root.curatedEmojis

                        AbstractButton {
                            id: emojiTile
                            required property string modelData
                            readonly property bool selected:
                                root.currentIconKind === "emoji" && root.currentIconValue === modelData

                            Layout.fillWidth: true
                            Layout.preferredHeight: 30
                            hoverEnabled: true
                            onClicked: root.applyEmoji(modelData)

                            HoverHandler { cursorShape: Qt.PointingHandCursor }

                            background: Rectangle {
                                radius: 6
                                antialiasing: true
                                color: emojiTile.selected
                                    ? Qt.alpha(selectionColors.accent, root.darkMode ? 0.24 : 0.15)
                                    : (emojiTile.down
                                        ? Qt.alpha(root.palette.windowText, root.darkMode ? 0.14 : 0.10)
                                        : (emojiTile.hovered
                                            ? Qt.alpha(root.palette.windowText, root.darkMode ? 0.10 : 0.07)
                                            : "transparent"))
                                border.width: emojiTile.selected ? 1 : 0
                                border.color: selectionColors.border

                                Behavior on color {
                                    ColorAnimation { duration: 100; easing.type: Easing.OutCubic }
                                }
                            }

                            contentItem: Text {
                                text: emojiTile.modelData
                                textFormat: Text.PlainText
                                font.pixelSize: 16
                                horizontalAlignment: Text.AlignHCenter
                                verticalAlignment: Text.AlignVCenter
                                renderType: Text.NativeRendering
                            }
                        }
                    }
                }

                // Optional inline error message.
                Text {
                    visible: root.iconErrorText.length > 0
                    Layout.fillWidth: true
                    Layout.leftMargin: 12
                    Layout.rightMargin: 12
                    Layout.bottomMargin: 6
                    text: root.iconErrorText
                    textFormat: Text.PlainText
                    font.pixelSize: 12
                    color: "#ef4444"
                    elide: Text.ElideRight
                }

                Rectangle {
                    Layout.fillWidth: true
                    Layout.preferredHeight: 1
                    color: Qt.alpha(root.palette.windowText, root.darkMode ? 0.10 : 0.09)
                }

                // Image picker & Reset actions.
                ColumnLayout {
                    Layout.fillWidth: true
                    Layout.topMargin: 5
                    Layout.bottomMargin: 5
                    spacing: 0

                    AbstractButton {
                        id: chooseImageRow
                        Layout.fillWidth: true
                        Layout.preferredHeight: root.actionRowHeight
                        hoverEnabled: true
                        onClicked: imageFileDialog.open()

                        HoverHandler { cursorShape: Qt.PointingHandCursor }

                        background: Rectangle {
                            anchors.fill: parent
                            anchors.leftMargin: 5
                            anchors.rightMargin: 5
                            radius: 7
                            color: chooseImageRow.down
                                ? Qt.alpha(root.palette.windowText, root.darkMode ? 0.14 : 0.10)
                                : (chooseImageRow.hovered
                                    ? Qt.alpha(root.palette.windowText, root.darkMode ? 0.10 : 0.07)
                                    : "transparent")
                        }

                        contentItem: RowLayout {
                            anchors.fill: parent
                            anchors.leftMargin: 13
                            anchors.rightMargin: 13
                            spacing: 9

                            ControlsImpl.ColorImage {
                                Layout.preferredWidth: 14
                                Layout.preferredHeight: 14
                                Layout.alignment: Qt.AlignVCenter
                                source: "qrc:/qt/qml/Notes/Editor/assets/lucide/image.svg"
                                sourceSize.width: Math.ceil(width * Screen.devicePixelRatio)
                                sourceSize.height: Math.ceil(height * Screen.devicePixelRatio)
                                color: root.palette.windowText
                                opacity: chooseImageRow.hovered ? 0.92 : 0.65
                            }

                            Text {
                                Layout.fillWidth: true
                                Layout.alignment: Qt.AlignVCenter
                                text: qsTr("Choose Image…")
                                font.pixelSize: 13
                                color: Qt.alpha(root.palette.windowText, chooseImageRow.hovered ? 0.98 : 0.85)
                            }
                        }
                    }

                    AbstractButton {
                        id: clearIconRow
                        visible: root.currentIconKind.length > 0
                        Layout.fillWidth: true
                        Layout.preferredHeight: root.actionRowHeight
                        hoverEnabled: true
                        onClicked: root.clearIcon()

                        HoverHandler { cursorShape: Qt.PointingHandCursor }

                        background: Rectangle {
                            anchors.fill: parent
                            anchors.leftMargin: 5
                            anchors.rightMargin: 5
                            radius: 7
                            color: clearIconRow.down
                                ? Qt.alpha(root.palette.windowText, root.darkMode ? 0.14 : 0.10)
                                : (clearIconRow.hovered
                                    ? Qt.alpha(root.palette.windowText, root.darkMode ? 0.10 : 0.07)
                                    : "transparent")
                        }

                        contentItem: RowLayout {
                            anchors.fill: parent
                            anchors.leftMargin: 13
                            anchors.rightMargin: 13
                            spacing: 9

                            Item {
                                Layout.preferredWidth: 14
                                Layout.preferredHeight: 14
                                Layout.alignment: Qt.AlignVCenter

                                Canvas {
                                    anchors.centerIn: parent
                                    width: 10
                                    height: 10
                                    antialiasing: true
                                    readonly property color strokeColor: Qt.alpha(root.palette.windowText,
                                        clearIconRow.hovered ? 0.9 : 0.58)
                                    onStrokeColorChanged: requestPaint()
                                    Component.onCompleted: requestPaint()
                                    onPaint: {
                                        const ctx = getContext("2d")
                                        ctx.clearRect(0, 0, width, height)
                                        ctx.strokeStyle = strokeColor
                                        ctx.lineWidth = 1.4
                                        ctx.lineCap = "round"
                                        ctx.beginPath()
                                        ctx.moveTo(2, 2)
                                        ctx.lineTo(8, 8)
                                        ctx.moveTo(8, 2)
                                        ctx.lineTo(2, 8)
                                        ctx.stroke()
                                    }
                                }
                            }

                            Text {
                                Layout.fillWidth: true
                                Layout.alignment: Qt.AlignVCenter
                                text: qsTr("Reset to Default")
                                font.pixelSize: 13
                                color: Qt.alpha(root.palette.windowText, clearIconRow.hovered ? 0.98 : 0.78)
                            }
                        }
                    }
                }
            }
        }
    }
}
