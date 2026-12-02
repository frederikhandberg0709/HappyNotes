import QtQuick
import QtQuick.Controls
import Notes.Editor

Item {
    id: root

    property string occurrenceId: ""
    property var imageStore: null
    property string cacheKey: ""
    property int cacheRevision: 0
    property string fileUrl: ""
    property string fileName: ""
    property string altText: ""
    property bool isReady: false
    property bool isVideo: false
    property bool remote: false
    property bool videoPlaceholder: false
    property real availableWidth: 0
    readonly property bool remoteReady: remote && remoteImage.status === Image.Ready
    readonly property bool remoteFailed: remote && remoteImage.status === Image.Error
    readonly property real remoteWidth: Math.min(availableWidth, remoteImage.sourceSize.width,
        360 * remoteImage.sourceSize.width / Math.max(1, remoteImage.sourceSize.height))
    readonly property real remoteHeight:
        remoteWidth * remoteImage.sourceSize.height / Math.max(1, remoteImage.sourceSize.width)
    property real mediaWidth: 0
    property real mediaHeight: 0
    property real captionHeight: 0
    property real captionFontSize: 13
    property real totalHeight: 0
    property font baseFont
    property color captionColor: palette.placeholderText
    property Item viewportItem: null
    property bool interactionAllowed: true
    property int geometryVersion: 0

    signal activateRequested(string occurrenceId, string fileUrl, string altText, string fileName, bool isVideo)

    // Keep outer input bounds and reserved height fixed while the inner visual group animates.
    width: Math.max(0, mediaWidth)
    height: Math.max(0, totalHeight)
    implicitWidth: width
    implicitHeight: height
    visible: isReady && mediaWidth > 0 && mediaHeight > 0

    Accessible.role: Accessible.Button
    Accessible.name: {
        const base = altText.length > 0 ? altText : fileName
        return isVideo ? qsTr("Play video: %1").arg(base) : base
    }
    Accessible.description: altText
    Accessible.onPressAction: root.activateViewer()

    property bool effectiveHovered: false
    property bool pressOwned: false
    property string pressOccurrenceId: ""
    property real pressStartX: 0
    property real pressStartY: 0
    property real lastPressX: 0
    property real lastPressY: 0

    // Exact AppKit spring parameters: 0.20s response, 0.60 damping ratio.
    readonly property real springResponse: 0.20
    readonly property real springDampingRatio: 0.60
    readonly property real springOmega0: (2.0 * Math.PI) / springResponse
    readonly property real springOmegaD: springOmega0 * Math.sqrt(1.0 - springDampingRatio * springDampingRatio)

    property real visualScale: 1.0
    property real targetScale: 1.0
    property real scaleVelocity: 0.0

    function startSpringTo(nextTarget) {
        targetScale = nextTarget
        if (Math.abs(visualScale - targetScale) < 0.0002 && Math.abs(scaleVelocity) < 0.001) {
            visualScale = targetScale
            scaleVelocity = 0.0
            springAnim.running = false
            return
        }
        springAnim.running = true
    }

    function cancelInteraction() {
        pressOwned = false
        pressOccurrenceId = ""
        effectiveHovered = false
        targetScale = 1.0
        visualScale = 1.0
        scaleVelocity = 0.0
        springAnim.running = false
    }

    function cancelPressOnly() {
        if (!pressOwned)
            return
        pressOwned = false
        pressOccurrenceId = ""
        startSpringTo(1.0)
    }

    function isLocalPointVisible(lx, ly) {
        if (!visible || !interactionAllowed)
            return false
        if (lx < 0 || ly < 0 || lx > width || ly > height)
            return false
        if (!viewportItem)
            return true
        const p = root.mapToItem(viewportItem, lx, ly)
        return p.x >= 0 && p.y >= 0 && p.x <= viewportItem.width && p.y <= viewportItem.height
    }

    function reevaluatePointerState() {
        if (!interactionAllowed || !visible) {
            cancelInteraction()
            return
        }
        if (pointerHover.hovered) {
            const pt = pointerHover.point.position
            effectiveHovered = isLocalPointVisible(pt.x, pt.y)
        } else {
            effectiveHovered = false
        }
        if (pressOwned) {
            if (pressOccurrenceId !== occurrenceId || !isLocalPointVisible(lastPressX, lastPressY)) {
                cancelInteraction()
            }
        }
    }

    function activateViewer() {
        if (!visible || !interactionAllowed || !fileUrl)
            return
        cancelInteraction()
        activateRequested(occurrenceId, fileUrl, altText, fileName, isVideo)
    }

    onInteractionAllowedChanged: {
        if (!interactionAllowed)
            cancelInteraction()
        else
            reevaluatePointerState()
    }

    onVisibleChanged: {
        if (!visible)
            cancelInteraction()
        else {
            reevaluatePointerState()
            if (isVideo)
                Qt.callLater(playGlyphCanvas.requestPaint)
        }
    }

    onIsVideoChanged: {
        if (visible && isVideo)
            Qt.callLater(playGlyphCanvas.requestPaint)
    }

    onOccurrenceIdChanged: {
        if (pressOwned && pressOccurrenceId !== occurrenceId)
            cancelInteraction()
    }

    onGeometryVersionChanged: reevaluatePointerState()
    onXChanged: reevaluatePointerState()
    onYChanged: reevaluatePointerState()
    onWidthChanged: reevaluatePointerState()
    onHeightChanged: reevaluatePointerState()

    Component.onDestruction: cancelInteraction()

    FrameAnimation {
        id: springAnim
        running: false
        onTriggered: {
            const dt = Math.min(Math.max(frameTime, 0.0001), 0.05)
            const u0 = root.visualScale - root.targetScale
            const v0 = root.scaleVelocity
            const zetaOmega = root.springDampingRatio * root.springOmega0
            const omegaD = root.springOmegaD
            const decay = Math.exp(-zetaOmega * dt)
            const cosTerm = Math.cos(omegaD * dt)
            const sinTerm = Math.sin(omegaD * dt)
            const a = u0
            const b = (v0 + zetaOmega * u0) / omegaD

            const uNext = decay * (a * cosTerm + b * sinTerm)
            const vNext = decay * ((omegaD * b - zetaOmega * a) * cosTerm
                                   - (omegaD * a + zetaOmega * b) * sinTerm)

            root.visualScale = root.targetScale + uNext
            root.scaleVelocity = vNext

            if (Math.abs(uNext) < 0.0002 && Math.abs(vNext) < 0.001) {
                root.visualScale = root.targetScale
                root.scaleVelocity = 0.0
                running = false
            }
        }
    }

    Item {
        id: visualGroup
        anchors.fill: parent
        transformOrigin: Item.Center
        scale: root.visualScale

        RoundedMediaImage {
            id: roundedImage
            visible: !root.remote && !root.videoPlaceholder
            x: 0
            y: 0
            width: root.mediaWidth
            height: root.mediaHeight
            store: root.imageStore
            cacheKey: root.cacheKey
            cornerRadius: 10
            revision: root.cacheRevision
        }

        Image {
            id: remoteImage
            visible: root.remote && !root.isVideo
            width: root.mediaWidth
            height: root.mediaHeight
            source: root.remote && !root.isVideo ? root.fileUrl : ""
            fillMode: Image.PreserveAspectFit
            asynchronous: true
        }

        Rectangle {
            visible: root.videoPlaceholder
            width: root.mediaWidth
            height: root.mediaHeight
            radius: 10
            color: palette.mid
        }

        Text {
            id: captionLabel
            visible: root.altText.length > 0 && root.captionHeight > 0
            x: 0
            y: root.mediaHeight
            width: root.mediaWidth
            height: root.captionHeight
            text: root.altText
            color: root.captionColor
            horizontalAlignment: Text.AlignHCenter
            verticalAlignment: Text.AlignVCenter
            maximumLineCount: 1
            elide: Text.ElideRight
            font.family: root.baseFont.family
            font.pixelSize: Math.max(1, root.captionFontSize)
            renderType: Text.NativeRendering
        }

        // Immediate AppKit black tint over the rounded preview and caption (15% hover, 30% press).
        Rectangle {
            id: tintOverlay
            anchors.fill: parent
            radius: 10
            antialiasing: true
            visible: root.pressOwned || root.effectiveHovered
            color: Qt.rgba(0, 0, 0, root.pressOwned ? 0.30 : (root.effectiveHovered ? 0.15 : 0.0))
        }

        // Video play glyph (AppKit `play.circle.fill` parity): centered white filled circle
        // over the media pixels, above the tint and clear of the caption, 30% of shorter edge capped at 72.
        Item {
            id: videoMarker
            visible: root.isVideo
            z: 2
            readonly property real badgeSize: Math.min(72, Math.min(root.mediaWidth, root.mediaHeight) * 0.30)
            width: badgeSize
            height: badgeSize
            x: (root.mediaWidth - width) / 2
            y: (root.mediaHeight - height) / 2

            // Subtle dark halo so the white circle stays legible on bright video frames.
            Rectangle {
                anchors.centerIn: parent
                width: parent.width + 2
                height: parent.height + 2
                radius: width / 2
                color: Qt.rgba(0, 0, 0, 0.22)
                antialiasing: true
            }

            Canvas {
                id: playGlyphCanvas
                anchors.fill: parent
                antialiasing: true
                onWidthChanged: if (width > 0 && height > 0) requestPaint()
                onHeightChanged: if (width > 0 && height > 0) requestPaint()
                onAvailableChanged: if (available && width > 0 && height > 0) requestPaint()
                onVisibleChanged: if (visible && width > 0 && height > 0) requestPaint()
                Component.onCompleted: if (width > 0 && height > 0) requestPaint()
                onPaint: {
                    const ctx = getContext("2d")
                    ctx.clearRect(0, 0, width, height)
                    const cx = width * 0.5
                    const cy = height * 0.5
                    const r = Math.min(width, height) * 0.48

                    // Filled white circle.
                    ctx.fillStyle = "rgba(255, 255, 255, 0.96)"
                    ctx.beginPath()
                    ctx.arc(cx, cy, r, 0, Math.PI * 2)
                    ctx.closePath()
                    ctx.fill()

                    // Knock out centered right-pointing play triangle (SF Symbol play.circle.fill look).
                    ctx.save()
                    ctx.globalCompositeOperation = "destination-out"
                    ctx.fillStyle = "#000000"
                    const triCenterX = cx + r * 0.08
                    const triR = r * 0.44
                    ctx.beginPath()
                    ctx.moveTo(triCenterX - triR * 0.72, cy - triR * 0.88)
                    ctx.lineTo(triCenterX + triR * 0.98, cy)
                    ctx.lineTo(triCenterX - triR * 0.72, cy + triR * 0.88)
                    ctx.closePath()
                    ctx.fill()
                    ctx.restore()
                }
            }
        }
    }

    HoverHandler {
        id: pointerHover
        enabled: root.visible && root.interactionAllowed
        cursorShape: root.effectiveHovered ? Qt.PointingHandCursor : Qt.ArrowCursor
        onHoveredChanged: root.reevaluatePointerState()
        onPointChanged: root.reevaluatePointerState()
    }

    MouseArea {
        id: pointerArea
        anchors.fill: parent
        enabled: root.visible && root.interactionAllowed
        hoverEnabled: false
        acceptedButtons: Qt.LeftButton
        preventStealing: false
        cursorShape: root.effectiveHovered ? Qt.PointingHandCursor : Qt.ArrowCursor

        onPressed: function(mouse) {
            if (!root.interactionAllowed || !root.isLocalPointVisible(mouse.x, mouse.y)) {
                mouse.accepted = false
                return
            }
            // Reserve modified-click routing for future app tab infrastructure.
            const mods = mouse.modifiers & (Qt.ControlModifier | Qt.MetaModifier | Qt.ShiftModifier | Qt.AltModifier)
            if (mods !== 0) {
                mouse.accepted = false
                return
            }
            root.pressStartX = mouse.x
            root.pressStartY = mouse.y
            root.lastPressX = mouse.x
            root.lastPressY = mouse.y
            root.pressOccurrenceId = root.occurrenceId
            root.pressOwned = true
            root.startSpringTo(0.97)
        }

        onPositionChanged: function(mouse) {
            if (!root.pressOwned)
                return
            root.lastPressX = mouse.x
            root.lastPressY = mouse.y
            const dx = mouse.x - root.pressStartX
            const dy = mouse.y - root.pressStartY
            const dragThreshold = Math.max(8, Qt.styleHints.startDragDistance)
            if ((dx * dx + dy * dy) > (dragThreshold * dragThreshold)
                    || !root.isLocalPointVisible(mouse.x, mouse.y)) {
                root.cancelPressOnly()
            }
        }

        onReleased: function(mouse) {
            const shouldActivate = root.pressOwned
                                   && root.pressOccurrenceId === root.occurrenceId
                                   && root.interactionAllowed
                                   && root.isLocalPointVisible(mouse.x, mouse.y)
            root.pressOwned = false
            root.pressOccurrenceId = ""
            root.startSpringTo(1.0)
            if (shouldActivate)
                root.activateViewer()
        }

        onCanceled: root.cancelInteraction()

        onWheel: function(wheel) {
            if (root.pressOwned)
                root.cancelInteraction()
            wheel.accepted = false
        }
    }
}
