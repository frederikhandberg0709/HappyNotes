import QtQuick
import QtQuick.Controls.impl as ControlsImpl
import QtQuick.Effects
import Notes.Editor

// A folder on the canvas. Its cards peek out of the closed folder and fan out above it
// when it opens. The layout uses a 196 x 196 grid that scales with the card.
Item {
    id: root

    required property string title
    required property var members
    required property MediaImageStore mediaStore
    required property LinkThumbnailStore linkThumbnails
    required property var mediaFreshnessKey
    required property var noteExcerpt
    property bool open: false
    property bool selected: false
    property bool dropTarget: false
    property bool inputEnabled: false
    property bool renaming: false
    property bool snapshotMode: false
    property real snapshotPixelScale: 1
    property real canvasZoom: 1
    // Set while a folder is created for cards that fly into it.
    property bool arriving: false
    // Cards between the canvas and a folder, by ID: "entering", "waiting" to leave, or "leaving".
    property var flights: ({})
    property bool hovered: false
    property bool labelCovered: false
    readonly property int launchDuration: 200
    readonly property bool peeking: hovered && !renaming && members.length > 0
    readonly property bool exchanging: members.some(card => !!flights[card.id])
    readonly property bool launching: members.some(card => flights[card.id] === "waiting")
    // This card is shown elsewhere, so leave its place in the fan empty.
    property string hiddenMemberId: ""
    property color canvasColor: colors.window
    // Fills the canvas. This folder's position in it is `canvasX`, `canvasY`.
    required property Item inputLayer
    property real canvasX: 0
    property real canvasY: 0

    readonly property real unit: width / 196
    // Covers the cards around it until every card is back inside.
    readonly property bool expanded: open || openness > 0.001 || dragIndex >= 0 || exchanging
    property real openness: open ? 1 : 0
    Behavior on openness {
        enabled: !root.snapshotMode
        NumberAnimation { duration: 600 }
    }
    // A card on its way back to the fan is no longer held.
    readonly property bool dragging: dragIndex >= 0 && !dragReturn.running
    readonly property bool highlighted: dropTarget || (selected && !open)
    // 0 to 1 as the highlighted border fades in.
    property real highlightAmount: highlighted ? 1 : 0
    Behavior on highlightAmount {
        enabled: !root.snapshotMode
        NumberAnimation { duration: 140; easing.type: Easing.OutCubic }
    }
    readonly property bool dark: colors.window.hslLightness < 0.5
    readonly property bool effectsAvailable: GraphicsInfo.api !== GraphicsInfo.Software
    readonly property real labelTop: 154 * unit
    // Keep the name readable while it is being typed.
    readonly property real labelScale: renaming ? Math.max(0.9, unit) : unit
    // Fades out as zooming out shrinks the label, instead of popping away.
    readonly property real labelOpacity: Math.max(0, Math.min(1, (labelScale * snapshotPixelScale - 0.3) / 0.15))
    property real labelCoverOpacity: labelCovered && !renaming ? 0 : 1
    Behavior on labelCoverOpacity {
        enabled: !root.snapshotMode
        NumberAnimation { duration: 140; easing.type: Easing.OutCubic }
    }
    readonly property alias labelVisualWidth: labels.visualWidth
    readonly property alias labelVisualTop: labels.visualTop
    readonly property alias labelVisualBottom: labels.visualBottom
    readonly property alias labelDetails: labels.details

    // The open fan shows five cards at a time.
    readonly property int fanReach: 2
    readonly property bool overflowing: members.length > 2 * fanReach + 1
    readonly property real maximumCenter: members.length - 1 - fanReach
    property real scrolledCenter: fanReach
    readonly property real center: overflowing
        ? Math.max(fanReach, Math.min(maximumCenter, scrolledCenter)) : (members.length - 1) / 2
    property real shownCenter: center
    Behavior on shownCenter {
        enabled: !root.snapshotMode
        NumberAnimation { duration: 260; easing.type: Easing.OutCubic }
    }

    property int hoveredIndex: -1
    property int keyIndex: -1
    property int pressedIndex: -1
    // Keep the gap in the fan open for a card that is shown elsewhere.
    readonly property int hiddenIndex: hiddenMemberId ? members.findIndex(card => card.id === hiddenMemberId) : -1
    readonly property int raisedIndex: !open || dragging ? -1 : hiddenIndex >= 0 ? hiddenIndex : hoveredIndex >= 0 ? hoveredIndex : keyIndex

    property int dragIndex: -1
    property real dragX: 0
    property real dragY: 0
    // Whether letting go now would take the dragged card out of the folder.
    property bool dragOutside: false

    property real fold: open ? 1 : dropTarget || exchanging ? 0.45 : peeking ? 0.3 : 0
    Behavior on fold {
        enabled: !root.snapshotMode
        NumberAnimation { duration: 460; easing.type: Easing.OutCubic }
    }

    signal memberActivated(int index)
    signal memberMenuRequested(int index)
    signal memberTakenOut(string id, point center)
    signal renameFinished(string title)
    signal focusReleased()

    onOpenChanged: {
        keyIndex = -1
        hoveredIndex = -1
        cancelDrag()
    }
    onMembersChanged: {
        if (keyIndex >= members.length)
            keyIndex = -1
    }

    function mix(from, to, amount) {
        return from + (to - from) * amount
    }

    // The resting place of a card in the open fan, in grid units around its center.
    function fanPlace(slot, push, lift) {
        const angle = 13.2 * slot + push
        const radians = angle * Math.PI / 180
        return {
            x: 98 + (300 + lift) * Math.sin(radians),
            y: 199 - (300 + lift) * Math.cos(radians),
            angle: angle
        }
    }

    // How visible a card is when it scrolls past the end of the fan.
    function slotOpacity(slot) {
        return Math.max(0, Math.min(1, fanReach + 1 - Math.abs(slot)))
    }

    function scrollTo(position) {
        scrolledCenter = Math.max(fanReach, Math.min(maximumCenter, position))
    }

    function showMember(index) {
        if (overflowing && Math.abs(index - center) > fanReach)
            scrollTo(index < center ? index + fanReach : index - fanReach)
    }

    function moveKeyIndex(step) {
        const start = keyIndex >= 0 ? keyIndex : step > 0 ? Math.ceil(center - fanReach) - 1 : Math.floor(center + fanReach) + 1
        keyIndex = Math.max(0, Math.min(members.length - 1, start + step))
        showMember(keyIndex)
    }

    // Where a card is drawn right now, as a center, size and rotation in this item.
    function memberGeometry(index) {
        const item = thumbnails.itemAt(index)
        return item ? { x: item.centerX, y: item.centerY, width: item.width * item.scale,
                height: item.height * item.scale, rotation: item.rotation }
            : { x: width / 2, y: height / 2, width: 89 * unit, height: 120 * unit, rotation: 0 }
    }

    // Cards at this height just clear the folder's front.
    function doorY(slot) {
        return -22 + 4 * Math.abs(slot)
    }

    // Where a card enters or leaves the folder: above the front, or at its place in the open fan.
    function doorGeometry(index) {
        const slot = Math.max(-fanReach, Math.min(fanReach, index - center))
        const place = open ? fanPlace(slot, 0, 0) : { x: 98 + 15 * slot, y: doorY(slot), angle: 3 * slot }
        const scale = (open ? 1 : 0.93) * unit
        return { x: place.x * unit, y: place.y * unit, width: 89 * scale, height: 120 * scale, rotation: place.angle }
    }

    function contentReady() {
        for (let i = 0; i < thumbnails.count; ++i) {
            if (thumbnails.itemAt(i)?.ready === false)
                return false
        }
        return true
    }

    function leaveRename(name) {
        titleInput.finish(name)
        focusReleased()
    }

    function finishRename() {
        titleInput.finish(titleInput.text)
    }

    function cancelDrag() {
        if (!dragging || dragReturn.running)
            return
        dragOutside = false
        dragReturn.start()
    }

    function finishDrag() {
        if (!dragOutside) {
            cancelDrag()
            return
        }
        const member = members[dragIndex]
        const item = thumbnails.itemAt(dragIndex)
        const center = Qt.point(item.centerX, item.centerY)
        dragIndex = -1
        dragOutside = false
        dragX = 0
        dragY = 0
        memberTakenOut(member.id, center)
    }

    SystemPalette { id: colors }

    ParallelAnimation {
        id: dragReturn
        NumberAnimation { target: root; property: "dragX"; to: 0; duration: 260; easing.type: Easing.OutCubic }
        NumberAnimation { target: root; property: "dragY"; to: 0; duration: 260; easing.type: Easing.OutCubic }
        onFinished: root.dragIndex = -1
    }

    Component.onCompleted: {
        if (arriving)
            appear.start()
    }
    NumberAnimation {
        id: appear
        target: root
        property: "scale"
        from: 0.82
        to: 1
        duration: 320
        easing.type: Easing.OutBack
    }

    // Everything the frosted front blurs.
    Item {
        id: behind
        anchors.fill: parent

        readonly property color backColor: root.dark ? "#5b5b60" : "#c4c4c6"

        Rectangle {
            id: tab
            x: 7 * root.unit
            y: (4 - 5 * root.fold) * root.unit
            width: 71 * root.unit
            height: 60 * root.unit
            radius: 9 * root.unit
            color: behind.backColor
            antialiasing: true
        }

        Rectangle {
            x: tab.x
            y: tab.y + 12 * root.unit
            width: 182 * root.unit
            height: 128 * root.unit
            radius: 14 * root.unit
            color: behind.backColor
            antialiasing: true
        }

        Repeater {
            id: thumbnails
            // Delegates follow the number of cards, so editing one card keeps the others in place.
            model: root.members.length

            Item {
                id: member
                required property int index
                readonly property var card: root.members[index] ?? null
                // Cards beyond the fan wait at its ends in the closed folder.
                readonly property real fanSlot: index - root.shownCenter
                readonly property real slot: root.open ? fanSlot
                    : Math.max(-root.fanReach, Math.min(root.fanReach, fanSlot))
                readonly property bool dragged: root.dragIndex === index
                readonly property bool pulled: dragged && root.dragOutside
                readonly property bool ready: thumbnail.item?.ready ?? true

                // Cards leave the folder from the middle outwards.
                property real rise: root.open ? 1 : root.dropTarget ? 0.06 : root.peeking && !root.exchanging ? 0.1 : 0
                Behavior on rise {
                    enabled: !root.snapshotMode
                    SequentialAnimation {
                        PauseAnimation { duration: 28 * Math.min(3, Math.abs(member.slot)) }
                        NumberAnimation {
                            duration: 520
                            easing.type: Easing.BezierSpline
                            easing.bezierCurve: [0.3, 0.2, 0.1, 1, 1, 1]
                        }
                    }
                }
                readonly property real spread: Math.pow(Math.max(0, rise), 1.45)

                // The pointer can raise a card while another one returns to its gap.
                property real raised: root.raisedIndex === index
                    || (root.raisedIndex >= 0 && root.hoveredIndex === index) ? 1 : 0
                Behavior on raised { NumberAnimation { duration: 220; easing.type: Easing.OutCubic } }
                property real press: root.pressedIndex === index && !root.dragging ? 1 : 0
                Behavior on press { NumberAnimation { duration: 110; easing.type: Easing.OutCubic } }
                // Neighbors make room for the raised card, and clear the way for one that leaves the fan.
                property real push: root.raisedIndex < 0 ? 0 : Math.sign(index - root.raisedIndex)
                    * (root.hiddenIndex >= 0 || root.pressedIndex === root.raisedIndex ? 7.5 : 3.2)
                Behavior on push { NumberAnimation { duration: 220; easing.type: Easing.OutCubic } }

                property real pull: pulled ? 1 : 0
                Behavior on pull {
                    enabled: member.dragged
                    NumberAnimation { duration: 200; easing.type: Easing.OutCubic }
                }
                // The size this card will have on the canvas.
                readonly property size canvasSize: {
                    const scale = root.canvasZoom
                    const w = (card?.size.width ?? 0) * scale
                    const h = (card?.size.height ?? 0) * scale
                    const aspect = thumbnail.item?.mediaAspect ?? 0
                    return aspect > 0 ? Qt.size(Math.min(w, h * aspect), Math.min(h, w / aspect)) : Qt.size(w, h)
                }

                // 1 while the card hovers above the front, on its way into or out of the folder.
                property real lift: 0
                readonly property string flight: root.flights[card?.id] ?? ""
                readonly property bool away: flight === "entering" || flight === "leaving"
                onFlightChanged: {
                    if (flight === "waiting") {
                        liftAnimation.to = 1
                        liftAnimation.restart()
                    } else if (flight) {
                        liftAnimation.stop()
                        lift = 1
                    } else if (lift > 0) {
                        liftAnimation.to = 0
                        liftAnimation.restart()
                    }
                }
                NumberAnimation {
                    id: liftAnimation
                    target: member
                    property: "lift"
                    duration: member.flight === "waiting" ? root.launchDuration : 300
                    easing.type: member.flight === "waiting" ? Easing.OutCubic : Easing.InOutQuad
                }

                readonly property var place: root.fanPlace(slot, push, 10 * raised)
                readonly property real centerX: root.unit * root.mix(98 + 15 * slot, place.x, spread)
                    + (dragged ? root.dragX : 0)
                readonly property real centerY: root.unit
                    * root.mix(root.mix(78 + 4 * Math.abs(slot), place.y, rise), root.open ? place.y : root.doorY(slot), lift)
                    + (dragged ? root.dragY : 0)

                x: centerX - width / 2
                y: centerY - height / 2
                z: pull > 0 ? 1 : 0
                width: root.mix(89 * root.unit, canvasSize.width, pull)
                height: root.mix(120 * root.unit, canvasSize.height, pull)
                rotation: root.mix(root.mix(3 * slot, place.angle, spread), card?.rotation ?? 0, pull)
                scale: root.mix(root.mix(0.93, 1, rise) * (1 + 0.08 * raised) * (1 - 0.06 * press), 1, pull)
                opacity: away || root.hiddenIndex === index ? 0
                    : Math.max(root.slotOpacity(fanSlot), Math.min(1, 3 * lift))
                visible: opacity > 0

                Loader {
                    id: thumbnail
                    anchors.fill: parent
                    active: !!member.card && (Math.abs(member.fanSlot) < root.fanReach + 2 || member.lift > 0)
                    sourceComponent: CanvasFolderThumbnail {
                        card: member.card
                        mediaStore: root.mediaStore
                        linkThumbnails: root.linkThumbnails
                        mediaFreshnessKey: root.mediaFreshnessKey
                        noteExcerpt: root.noteExcerpt
                        devicePixelRatio: root.snapshotMode ? root.snapshotPixelScale : Screen.devicePixelRatio
                        mediaSize: Qt.size(89 * root.unit, 120 * root.unit)
                        shadowStrength: 0.55 + 0.45 * member.rise
                    }
                }
            }
        }
    }

    // Blur at a fixed resolution, so the frosting looks the same at every zoom level.
    ShaderEffectSource {
        id: frontBackdrop
        width: 190
        height: 104
        visible: false
        sourceItem: root.effectsAvailable ? behind : null
        sourceRect: Qt.rect(front.x, front.y, front.width, front.height)
        textureSize: Qt.size(190, 104)
    }

    MultiEffect {
        id: frosting
        width: frontBackdrop.width
        height: frontBackdrop.height
        visible: false
        source: frontBackdrop
        autoPaddingEnabled: false
        blurEnabled: true
        blur: 1
        blurMax: 48
        layer.enabled: root.effectsAvailable
        layer.textureSize: Qt.size(190, 104)
    }

    Item {
        id: front
        x: 3.25 * root.unit
        y: 41.5 * root.unit
        width: 189.5 * root.unit
        height: 104 * root.unit

        // Tilt the top edge toward the viewer around the bottom edge.
        transform: Matrix4x4 {
            readonly property real angle: 32 * root.fold * Math.PI / 180
            readonly property real perspective: Math.sin(angle) / (550 * Math.max(0.001, root.unit))
            readonly property real centerX: front.width / 2
            readonly property real bottom: front.height
            matrix: Qt.matrix4x4(
                1, centerX * perspective, 0, -centerX * perspective * bottom,
                0, Math.cos(angle) + bottom * perspective, 0, bottom * (1 - Math.cos(angle) - bottom * perspective),
                0, 0, 1, 0,
                0, perspective, 0, 1 - bottom * perspective)
        }

        ShaderEffect {
            readonly property size itemSize: Qt.size(width, height)
            readonly property real cornerRadius: 13 * root.unit
            readonly property real spread: 16 * root.unit
            readonly property color color: Qt.rgba(0, 0, 0, root.dark ? 0.4 : 0.2)
            x: -spread
            y: -spread + 7 * root.unit
            width: parent.width + 2 * spread
            height: parent.height + 2 * spread
            visible: root.effectsAvailable
            fragmentShader: "qrc:/qt/qml/Notes/Editor/shaders/soft_shadow.frag.qsb"
        }

        ShaderEffect {
            anchors.fill: parent
            visible: root.effectsAvailable
            readonly property var source: frosting
            readonly property size rectSize: Qt.size(width, height)
            readonly property real cornerRadius: 13 * root.unit
            readonly property color backdropColor: root.canvasColor
            readonly property color topTint: root.dark ? Qt.rgba(0.47, 0.47, 0.5, 0.62) : Qt.rgba(1, 1, 1, 0.74)
            readonly property color bottomTint: root.dark ? Qt.rgba(0.36, 0.36, 0.39, 0.72) : Qt.rgba(0.97, 0.97, 0.97, 0.74)
            readonly property color borderColor: Qt.tint(root.dark ? Qt.rgba(1, 1, 1, 0.16) : Qt.rgba(0, 0, 0, 0.09),
                Qt.alpha(colors.highlight, root.highlightAmount))
            readonly property real borderWidth: 1 + root.highlightAmount
            fragmentShader: "qrc:/qt/qml/Notes/Editor/shaders/folder_glass.frag.qsb"
        }

        Rectangle {
            anchors.fill: parent
            visible: !root.effectsAvailable
            radius: 13 * root.unit
            color: root.dark ? "#6b6b70" : "#f0f0f0"
            border.width: 1 + root.highlightAmount
            border.color: Qt.tint(Qt.alpha(colors.windowText, 0.12), Qt.alpha(colors.highlight, root.highlightAmount))
        }
    }

    CanvasNameLabel {
        id: labels
        x: (root.width - width * scale) / 2
        y: root.labelTop
        scale: root.labelScale
        transformOrigin: Item.TopLeft
        opacity: root.labelOpacity * root.labelCoverOpacity
        visible: opacity > 0.005
        name: root.title
        details: {
            const count = root.members.length
            if (!count)
                return qsTr("Empty")
            return root.members.every(card => card.reference)
                ? (count === 1 ? qsTr("1 file") : qsTr("%1 files").arg(count))
                : (count === 1 ? qsTr("1 item") : qsTr("%1 items").arg(count))
        }
        highlighted: root.selected && !root.open
        editorWidth: root.renaming ? titleInput.contentWidth + 2 : -1
    }

    TextInput {
        id: titleInput
        property bool finished: false
        x: labels.x + 4 * scale
        y: labels.y + 5 * scale
        z: 2
        width: 188
        height: 18
        scale: root.labelScale
        transformOrigin: Item.TopLeft
        visible: root.renaming
        enabled: visible
        clip: true
        horizontalAlignment: TextInput.AlignHCenter
        verticalAlignment: TextInput.AlignVCenter
        selectByMouse: true
        color: colors.text
        selectionColor: colors.highlight
        selectedTextColor: colors.highlightedText
        font: labels.nameFont
        Accessible.name: qsTr("Folder name")

        function finish(name) {
            if (finished)
                return
            finished = true
            root.renameFinished(name)
        }

        onVisibleChanged: {
            if (!visible)
                return
            finished = false
            text = root.title
            selectAll()
            forceActiveFocus()
        }
        onActiveFocusChanged: if (!activeFocus && visible) finish(text)
        // TextInput lets Return go on to the canvas after accepting, which would open the folder.
        Keys.onReturnPressed: root.leaveRename(text)
        Keys.onEnterPressed: root.leaveRename(text)
        Keys.onEscapePressed: root.leaveRename("")
    }

    component FanButton: Item {
        id: fanButton
        required property int direction
        readonly property var place: root.fanPlace(direction * (root.fanReach + 1), 0, 0)
        readonly property bool canScroll: direction < 0 ? root.center > root.fanReach : root.center < root.maximumCenter

        width: 26
        height: 26
        scale: Math.max(0.6, Math.min(1.4, root.unit)) * (fanButtonArea.pressed ? 0.92 : 1)
        x: place.x * root.unit - width / 2 - fan.leftEdge
        y: place.y * root.unit - height / 2 - fan.topEdge
        opacity: root.open && root.overflowing && canScroll && !root.dragging ? 1 : 0
        visible: opacity > 0
        Behavior on opacity { NumberAnimation { duration: 200 } }

        Rectangle {
            anchors.fill: parent
            radius: width / 2
            color: Qt.tint(colors.base, Qt.alpha(colors.windowText, fanButtonArea.containsMouse ? 0.12 : 0.03))
            border.width: 1
            border.color: Qt.alpha(colors.windowText, 0.14)
        }

        ControlsImpl.ColorImage {
            anchors.centerIn: parent
            width: 14
            height: 14
            sourceSize: Qt.size(28, 28)
            rotation: fanButton.direction < 0 ? 180 : 0
            source: "qrc:/qt/qml/Notes/Editor/assets/lucide/chevron-right.svg"
            color: colors.windowText
        }

        MouseArea {
            id: fanButtonArea
            anchors.fill: parent
            enabled: root.inputEnabled && fanButton.canScroll && root.open
            hoverEnabled: true
            Accessible.role: Accessible.Button
            Accessible.name: fanButton.direction < 0 ? qsTr("Previous cards") : qsTr("More cards")
            onClicked: root.scrollTo(Math.round(root.center) + fanButton.direction * 3)
        }
    }

    // Input for the open fan. Qt can skip children outside of their parent when it delivers
    // events, so this lives in a layer that fills the canvas and surrounds the whole fan.
    Item {
        id: fan
        readonly property real leftEdge: -120 * root.unit
        readonly property real topEdge: -185 * root.unit
        parent: root.inputLayer
        x: root.canvasX + leftEdge
        y: root.canvasY + topEdge
        width: 436 * root.unit
        height: 200 * root.unit
        visible: root.expanded

        WheelHandler {
            target: null
            orientation: Qt.Horizontal | Qt.Vertical
            acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
            acceptedModifiers: Qt.NoModifier
            enabled: root.inputEnabled && root.open && root.overflowing
            onWheel: event => {
                const pixels = event.pixelDelta.x || event.pixelDelta.y
                const step = pixels
                    ? (Math.abs(event.pixelDelta.x) > Math.abs(event.pixelDelta.y) ? event.pixelDelta.x : event.pixelDelta.y)
                        / Math.max(24, 68 * root.unit)
                    : (event.angleDelta.x || event.angleDelta.y) / 120
                root.scrollTo(root.center - step)
                settleTimer.restart()
                event.accepted = true
            }
        }

        Timer {
            id: settleTimer
            interval: 180
            onTriggered: root.scrollTo(Math.round(root.center))
        }

        // The input areas stay put while the cards above them move on hover.
        Repeater {
            model: root.expanded ? root.members.length : 0

            MouseArea {
                id: memberArea
                required property int index
                readonly property real slot: index - root.shownCenter
                readonly property var place: root.fanPlace(slot, 0, 0)
                property point pressPoint

                width: 89 * root.unit
                height: 120 * root.unit
                x: place.x * root.unit - width / 2 - fan.leftEdge
                y: place.y * root.unit - height / 2 - fan.topEdge
                rotation: place.angle
                enabled: root.inputEnabled && root.open && root.slotOpacity(slot) > 0.5 && !dragReturn.running
                    && (!root.dragging || root.dragIndex === index)
                visible: enabled || pressed
                hoverEnabled: true
                preventStealing: true
                acceptedButtons: Qt.LeftButton | Qt.RightButton
                cursorShape: root.dragging ? Qt.ClosedHandCursor : Qt.PointingHandCursor
                Accessible.role: Accessible.Button
                Accessible.name: root.members[index]?.reference?.split("/").pop() || root.members[index]?.title
                    || root.members[index]?.plainText || ""
                Accessible.onPressAction: root.memberActivated(index)

                onContainsMouseChanged: {
                    if (containsMouse) {
                        root.hoveredIndex = index
                        root.keyIndex = -1
                    } else if (root.hoveredIndex === index) {
                        root.hoveredIndex = -1
                    }
                }
                onPressedChanged: {
                    if (pressed && pressedButtons & Qt.LeftButton)
                        root.pressedIndex = index
                    else if (root.pressedIndex === index)
                        root.pressedIndex = -1
                }
                onPressed: mouse => pressPoint = mapToItem(root, mouse.x, mouse.y)
                onPositionChanged: mouse => {
                    if (!(pressedButtons & Qt.LeftButton))
                        return
                    const point = mapToItem(root, mouse.x, mouse.y)
                    const dx = point.x - pressPoint.x
                    const dy = point.y - pressPoint.y
                    if (!root.dragging && Math.hypot(dx, dy) < Qt.styleHints.startDragDistance)
                        return
                    root.dragX = dx
                    root.dragY = dy
                    root.dragIndex = index
                    root.dragOutside = point.x < -120 * root.unit || point.x > 316 * root.unit
                        || point.y < -185 * root.unit || point.y > root.height
                }
                onReleased: mouse => {
                    if (root.dragging)
                        root.finishDrag()
                    else if (contains(Qt.point(mouse.x, mouse.y)))
                        mouse.button === Qt.RightButton ? root.memberMenuRequested(index) : root.memberActivated(index)
                }
                onCanceled: root.cancelDrag()
            }
        }

        FanButton { direction: -1 }
        FanButton { direction: 1 }
    }
}
