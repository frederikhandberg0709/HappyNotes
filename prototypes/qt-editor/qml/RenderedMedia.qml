import QtQuick
import QtQuick.Controls
import QtQuick.Effects
import QtMultimedia
import Notes.Editor

// Takes keyboard focus while its video plays in place, so keys control the video instead of editing text.
FocusScope {
    id: root
    readonly property bool playGlyphReady: !playGlyph.visible || playGlyph.ready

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
    // The media viewer shows this preview, after zooming out of its place.
    property bool hiddenForViewer: false
    // Set while this video plays in place. The editor owns the one player that serves it.
    property bool inlineVideo: false
    property MediaPlayer videoPlayer: null
    property AudioOutput videoAudio: null
    readonly property bool inlineVideoPlaying: inlineVideo && !!videoPlayer
        && videoPlayer.playbackState === MediaPlayer.PlayingState
    readonly property bool canPlayInline: isVideo && !!fileUrl && !!videoPlayer
    readonly property bool inlineVideoFocused: inlineVideo && activeFocus
    property color focusRingColor: palette.highlight

    signal activateRequested(string occurrenceId, string fileUrl, string altText, string fileName, bool isVideo)
    signal playInlineRequested(string occurrenceId, string fileUrl)
    // Escape, or focus moving elsewhere in the window, removes the inline player.
    signal inlineVideoDismissed(string occurrenceId)
    // The preview still has focus after its video stopped playing in place.
    signal focusReturnRequested()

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
    // The press started on the play button, which plays the video in place.
    property bool pressedPlay: false
    // When the play button last started playback, so a double click on it opens nothing.
    property real playClickedAt: 0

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
        pressedPlay = false
        pressOwned = false
        pressOccurrenceId = ""
        effectiveHovered = false
        targetScale = 1.0
        visualScale = 1.0
        scaleVelocity = 0.0
        springAnim.running = false
    }

    function cancelPressOnly() {
        pressedPlay = false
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

    function isPlayButtonAt(lx, ly) {
        if (!canPlayInline || !playGlyph.visible)
            return false
        // Keep small glyphs easy to hit.
        const radius = Math.max(playGlyph.width / 2, 22)
        const dx = lx - (playGlyph.x + playGlyph.width / 2)
        const dy = ly - (playGlyph.y + playGlyph.height / 2)
        return dx * dx + dy * dy <= radius * radius
    }

    function playInline() {
        if (!visible || !interactionAllowed || !canPlayInline)
            return
        playClickedAt = Date.now()
        playInlineRequested(occurrenceId, fileUrl)
        if (inlineVideo)
            forceActiveFocus(Qt.MouseFocusReason)
    }

    function toggleInlinePlayback() {
        if (!inlineVideo || !videoPlayer)
            return
        if (controlsLoader.item) {
            controlsLoader.item.togglePlayPause()
        } else if (videoPlayer.playbackState === MediaPlayer.PlayingState) {
            videoPlayer.pause()
        } else if (videoPlayer.error === MediaPlayer.NoError) {
            if (videoPlayer.duration > 0 && videoPlayer.position >= videoPlayer.duration - 50)
                videoPlayer.position = 0
            videoPlayer.play()
        }
    }

    function seekInline(deltaMs) {
        if (!inlineVideo || !videoPlayer || videoPlayer.duration <= 0)
            return
        videoPlayer.position = Math.round(Math.max(0, Math.min(videoPlayer.duration, videoPlayer.position + deltaMs)))
    }

    function containsItem(item) {
        for (let current = item; current; current = current.parent) {
            if (current === root)
                return true
        }
        return false
    }

    // Tab moves between the playback controls and wraps around, so focus stays on the video.
    function moveFocusWithinPlayer(forward) {
        const current = root.Window.activeFocusItem ?? root
        const next = current.nextItemInFocusChain(forward)
        if (next && next !== current && containsItem(next))
            next.forceActiveFocus(forward ? Qt.TabFocusReason : Qt.BacktabFocusReason)
        else
            root.forceActiveFocus(forward ? Qt.TabFocusReason : Qt.BacktabFocusReason)
    }

    // Focus left for something else in the window, such as a click in the text.
    // Switching windows or tabs, or a modal, keeps the player.
    function dismissIfUnfocused() {
        if (inlineVideo && !activeFocus && interactionAllowed && root.Window.active)
            inlineVideoDismissed(occurrenceId)
    }

    onActiveFocusChanged: {
        if (!activeFocus && inlineVideo)
            Qt.callLater(dismissIfUnfocused)
    }

    onInlineVideoChanged: {
        if (!inlineVideo && activeFocus)
            focusReturnRequested()
    }

    // Keys never reach the text behind the preview while its video has focus.
    Keys.onPressed: function(event) {
        if (!inlineVideo) {
            event.accepted = false
            return
        }
        event.accepted = true
        const mods = event.modifiers & (Qt.ControlModifier | Qt.MetaModifier | Qt.AltModifier)
        switch (event.key) {
        case Qt.Key_Escape:
            inlineVideoDismissed(occurrenceId)
            break
        case Qt.Key_Space:
            if (!event.isAutoRepeat && mods === 0)
                toggleInlinePlayback()
            break
        case Qt.Key_Return:
        case Qt.Key_Enter:
            if (!event.isAutoRepeat && mods === 0)
                activateViewer()
            break
        case Qt.Key_Left:
            if (mods === 0)
                seekInline(-5000)
            break
        case Qt.Key_Right:
            if (mods === 0)
                seekInline(5000)
            break
        case Qt.Key_Tab:
            moveFocusWithinPlayer(!(event.modifiers & Qt.ShiftModifier))
            break
        case Qt.Key_Backtab:
            moveFocusWithinPlayer(false)
            break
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
        else
            reevaluatePointerState()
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
        visible: !root.hiddenForViewer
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

        // Frames of the video playing in place. The poster below shows until the first one.
        Loader {
            width: root.mediaWidth
            height: root.mediaHeight
            active: root.inlineVideo && !!root.videoPlayer

            sourceComponent: Item {
                VideoOutput {
                    id: inlineVideoOutput
                    anchors.fill: parent
                    fillMode: VideoOutput.PreserveAspectCrop
                    layer.enabled: GraphicsInfo.api !== GraphicsInfo.Software
                    layer.effect: MultiEffect {
                        autoPaddingEnabled: false
                        maskEnabled: true
                        maskSource: inlineVideoMask
                        maskThresholdMin: 0.5
                        maskSpreadAtMin: 1
                    }
                    Accessible.role: Accessible.Graphic
                    Accessible.name: root.altText.length > 0 ? root.altText : root.fileName
                }

                Item {
                    id: inlineVideoMask
                    anchors.fill: parent
                    visible: false
                    layer.enabled: inlineVideoOutput.layer.enabled

                    Rectangle {
                        anchors.fill: parent
                        radius: 10
                        antialiasing: true
                    }
                }

                Component.onCompleted: root.videoPlayer.videoOutput = inlineVideoOutput
                Component.onDestruction: {
                    if (root.videoPlayer && root.videoPlayer.videoOutput === inlineVideoOutput)
                        root.videoPlayer.videoOutput = null
                }
            }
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
            // A video playing in place keeps its frames clear while the pointer is over it.
            readonly property bool hoverTint: root.effectiveHovered && !root.inlineVideo
            visible: root.pressOwned || hoverTint
            color: Qt.rgba(0, 0, 0, root.pressOwned ? 0.30 : (hoverTint ? 0.15 : 0.0))
        }

        // Shows that the video, not the text, takes the keyboard.
        Rectangle {
            x: -4
            y: -4
            width: root.mediaWidth + 8
            height: root.mediaHeight + 8
            radius: 14
            color: "transparent"
            border.width: 2.5
            border.color: root.focusRingColor
            antialiasing: true
            visible: root.inlineVideoFocused
        }

        VideoPlayGlyph {
            id: playGlyph
            // Shown again when inline playback pauses or ends, to resume it.
            visible: root.isVideo && !root.inlineVideoPlaying
            z: 2
            width: Math.min(72, Math.min(root.mediaWidth, root.mediaHeight) * 0.30)
            height: width
            x: (root.mediaWidth - width) / 2
            y: (root.mediaHeight - height) / 2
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
            root.pressedPlay = root.isPlayButtonAt(mouse.x, mouse.y)
            // The play button plays in place, so only the rest of the preview presses in.
            if (!root.pressedPlay)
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
            const pressedPlay = root.pressedPlay
            root.pressedPlay = false
            root.pressOwned = false
            root.pressOccurrenceId = ""
            root.startSpringTo(1.0)
            if (!shouldActivate)
                return
            if (pressedPlay) {
                if (root.isPlayButtonAt(mouse.x, mouse.y))
                    root.playInline()
            } else if (!root.canPlayInline
                       || Date.now() - root.playClickedAt >= Qt.styleHints.mouseDoubleClickInterval) {
                root.activateViewer()
            }
        }

        onCanceled: root.cancelInteraction()

        onWheel: function(wheel) {
            if (root.pressOwned)
                root.cancelInteraction()
            wheel.accepted = false
        }
    }

    // Controls for the video playing in place. Small previews play without them.
    Loader {
        id: controlsLoader
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottom: parent.bottom
        anchors.bottomMargin: root.captionHeight + 10
        width: Math.max(0, Math.min(560, root.mediaWidth - 20))
        active: root.inlineVideo && !!root.videoPlayer && !!root.videoAudio
            && root.mediaWidth >= 200 && root.mediaHeight >= 100
        visible: !root.hiddenForViewer
        enabled: root.interactionAllowed

        sourceComponent: VideoControls {
            player: root.videoPlayer
            audio: root.videoAudio
            expandable: true
            shown: !playing || scrubbing || draggingVolume || hovered || hasFocus || pointerHover.hovered
            // Left and Right seek through the preview's own keys.
            horizontalKeysEnabled: false
            onExpandRequested: root.activateViewer()
        }
    }
}
