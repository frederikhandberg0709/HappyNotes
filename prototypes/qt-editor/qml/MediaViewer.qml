import QtQuick
import QtQuick.Controls
import QtQuick.Controls.Basic as Basic
import QtQuick.Effects
import QtMultimedia
import Notes.Editor

FocusScope {
    id: root

    property bool opened: false
    property bool activeTab: true
    property bool inputBlocked: false
    property real topInset: 0
    // Space covered by floating sidebars.
    property real leftInset: 0
    property real rightInset: 0
    property bool resumePlayback: false
    property real closeProgress: 0
    property string mediaUrl: ""
    property string altText: ""
    property string fileName: ""
    property bool isVideo: false
    property var mediaItems: []
    property int mediaIndex: -1
    readonly property bool hasMediaSequence: mediaItems.length > 1
    readonly property real thumbnailCornerRadius: 8
    property real zoomChromeProgress: visible && !isVideo && imageStage.displayedZoom > 1.0001 ? 1 : 0

    property real slideProgress: 0
    property int slideTargetIndex: -1
    property int queuedKeyDirection: 0
    property int slideArrivalSide: 0
    property int slideArrivalIndex: -1
    readonly property real slideOffset: slideProgress * viewerContent.width
    readonly property bool liveMediaReady: isVideo
        ? videoFrameOverlay.hasRenderedFrame || posterCacheKey !== "" || videoPlayer.error !== MediaPlayer.NoError
        : fullImage.status === Image.Ready || fullImage.status === Image.Error

    property string dismissGesture: ""
    property real dismissProgress: 0
    property bool dismissArmed: false
    property bool dismissing: false
    property point swipeTotal: Qt.point(0, 0)
    property int swipeAxis: 0
    property bool scrollActive: false
    property bool scrollPansImage: false
    property bool pinchingImage: false
    property real imagePinchOverflow: 0
    property real pinchStretch: 0
    property point pinchFocus: Qt.point(0, 0)
    readonly property real swipeDeadZone: 12
    readonly property real swipeThreshold: Math.max(96, Math.min(150, viewerContent.height * 0.22))
    readonly property real pinchThreshold: 0.22
    readonly property real maxInteractiveProgress: 1.7
    readonly property real dismissalEnd: 2.8
    readonly property real dismissAmount: Math.abs(dismissProgress)
    readonly property real gestureBackdropOpacity: Math.max(0, 1 - dismissAmount / dismissalEnd)
    readonly property real topBlurOpacity: 1 - opacity * gestureBackdropOpacity * (1 - zoomChromeProgress)
    readonly property bool gestureInputEnabled: visible && !inputBlocked && !closeAnimation.running
        && !slideAnimation.running && !dismissing && !isScrubbing && !isDraggingVolume
    readonly property bool canNavigateByPointer: hasMediaSequence && gestureInputEnabled
        && !pinchingImage && dismissGesture === "" && !imageStage.zoomed
        && !clickZoomAnimation.running && pinchStretch === 0

    // Video playback & control bar state (mirrors AppKit MediaFocusView).
    readonly property alias isScrubbing: videoControls.scrubbing
    readonly property alias isDraggingVolume: videoControls.draggingVolume
    property bool touchControlsVisible: false
    property string videoErrorMessage: ""
    property int posterGeneration: 0
    property string posterCacheKey: ""
    property real posterAspectRatio: 16.0 / 9.0
    property int posterRevision: 0

    readonly property bool isPlaying: videoPlayer.playbackState === MediaPlayer.PlayingState
    // Compare positions, since the media switchers can cover the video and take its hover.
    readonly property point videoPointer: Qt.point(
        viewerHover.point.position.x - slideOffset - videoStage.x - videoFrameOverlay.x,
        viewerHover.point.position.y - videoStage.y - videoFrameOverlay.y)
    readonly property bool videoHovered: isVideo && viewerHover.hovered
        && videoPointer.x >= 0 && videoPointer.x < videoFrameOverlay.width
        && videoPointer.y >= 0 && videoPointer.y < videoFrameOverlay.height
    readonly property bool controlsHovered: showVideoControls && viewerHover.hovered
        && videoPointer.x >= videoControls.x && videoPointer.x < videoControls.x + videoControls.width
        && videoPointer.y >= videoControls.y && videoPointer.y < videoControls.y + videoControls.height
    readonly property bool playerHovered: videoHovered || videoControls.hovered
    readonly property bool showVideoControls:
        root.isVideo && root.opened && videoPlayer.error === MediaPlayer.NoError
        && (playerHovered || isScrubbing || isDraggingVolume || videoControls.hasFocus
            || touchControlsVisible || !isPlaying)

    signal viewerClosed()

    visible: opened && activeTab
    clip: true
    opacity: 1 - closeProgress
    z: 1

    component ThumbnailImage: Item {
        id: photo
        property alias source: image.source
        readonly property alias status: image.status
        required property real cornerRadius
        readonly property bool useMask: visible && status === Image.Ready
            && GraphicsInfo.api !== GraphicsInfo.Software

        Image {
            id: image
            anchors.fill: parent
            sourceSize.width: Math.max(1, Math.ceil(width * Screen.devicePixelRatio))
            sourceSize.height: Math.max(1, Math.ceil(height * Screen.devicePixelRatio))
            fillMode: Image.PreserveAspectFit
            asynchronous: true
            autoTransform: true
            visible: !photo.useMask
        }

        Item {
            id: mask
            anchors.fill: parent
            visible: photo.useMask

            Rectangle {
                anchors.centerIn: parent
                width: image.paintedWidth
                height: image.paintedHeight
                radius: photo.cornerRadius
                antialiasing: true
            }
        }

        ShaderEffectSource {
            id: maskTexture
            sourceItem: photo.useMask ? mask : null
            hideSource: true
            visible: false
        }

        MultiEffect {
            anchors.fill: parent
            source: image
            maskSource: maskTexture
            maskEnabled: true
            autoPaddingEnabled: false
            visible: photo.useMask
        }
    }

    Behavior on zoomChromeProgress {
        enabled: root.visible
        NumberAnimation { duration: 160; easing.type: Easing.InOutQuad }
    }

    Keys.onEscapePressed: function(event) {
        event.accepted = visible
        if (visible)
            close()
    }
    Keys.onLeftPressed: event => navigateWithKey(event, -1)
    Keys.onRightPressed: event => navigateWithKey(event, 1)

    function resetDismissGesture() {
        settleAnimation.stop()
        dismissGesture = ""
        dismissProgress = 0
        dismissArmed = false
        dismissing = false
    }

    function beginDismissGesture(gesture) {
        if (!gestureInputEnabled || slideProgress !== 0 || pinchingImage || imageStage.zoomed
                || (dismissGesture !== "" && !settleAnimation.running))
            return
        resetDismissGesture()
        dismissGesture = gesture
    }

    function updateDismissProgress(progress, trackpad) {
        // A little hysteresis keeps the haptic from chattering at the boundary.
        const wasArmed = dismissArmed && Math.sign(progress) === Math.sign(dismissProgress)
        dismissArmed = Math.abs(progress) >= (wasArmed ? 0.9 : 1)
        dismissProgress = Math.max(-maxInteractiveProgress, Math.min(maxInteractiveProgress, progress))
        if (trackpad && dismissArmed && !wasArmed)
            trackpadScroll.thresholdHaptic()
    }

    function updateSwipe(distance, trackpad) {
        const progress = Math.max(0, Math.abs(distance) - swipeDeadZone) / (swipeThreshold - swipeDeadZone)
        updateDismissProgress(Math.sign(distance) * progress, trackpad)
    }

    function stretchForOverflow(overflow) {
        return 0.10 * overflow / (0.25 + overflow)
    }

    function resetPinchStretch() {
        pinchRebound.stop()
        pinchStretch = 0
        imagePinchOverflow = 0
    }

    function updatePinch(pinch) {
        if (!gestureInputEnabled || settleAnimation.running)
            return

        if (pinchingImage || (dismissGesture === "pinch" && imageStage.canZoom && pinch.scale > 1)) {
            const factor = pinchingImage ? pinch.scale / pinch.previousScale : pinch.scale
            if (!pinchingImage) {
                resetDismissGesture()
                pinchingImage = true
            }
            pinchFocus = viewerContent.mapToItem(imageStage, pinch.center)
            const requestedZoom = imageStage.zoom * (1 + imagePinchOverflow) * factor
            imageStage.zoomAt(requestedZoom, pinchFocus)
            imagePinchOverflow = Math.max(0, requestedZoom / imageStage.maxZoom - 1)
            pinchStretch = stretchForOverflow(imagePinchOverflow)
        } else if (dismissGesture === "pinch") {
            const progress = Math.max(0, 1 - pinch.scale) / pinchThreshold
            updateDismissProgress(progress, true)
            if (isVideo) {
                pinchFocus = viewerContent.mapToItem(videoStage, pinch.center)
                pinchStretch = stretchForOverflow(Math.max(0, pinch.scale - 1))
            }
            if (progress >= maxInteractiveProgress)
                finishDismissGesture("pinch", false)
        }
    }

    function finishDismissGesture(gesture, canceled) {
        if (!opened || dismissGesture !== gesture || settleAnimation.running || closeAnimation.running)
            return
        dismissing = dismissArmed && !canceled
        if (dismissProgress === 0) {
            resetDismissGesture()
            return
        }
        settleAnimation.to = dismissing ? Math.sign(dismissProgress) * dismissalEnd : 0
        settleAnimation.duration = dismissing ? 180 : 260
        settleAnimation.start()
    }

    function refreshPoster() {
        if (!root.isVideo || !root.mediaUrl || root.mediaUrl.length === 0 || !posterStore) {
            posterCacheKey = ""
            return
        }
        const res = posterStore.requestMedia(
            root.mediaUrl,
            root.mediaUrl,
            root.posterGeneration,
            1200,
            0,
            false,
            false,
            1.0,
            true
        )
        if (res && res.status === "ready") {
            posterCacheKey = res.cacheKey || ""
            if (res.naturalWidth > 0 && res.naturalHeight > 0)
                posterAspectRatio = res.naturalWidth / res.naturalHeight
            posterRevision += 1
        }
    }

    function releaseVideoPlayback() {
        posterGeneration += 1
        posterCacheKey = ""
        posterAspectRatio = 16.0 / 9.0
        if (posterStore)
            posterStore.setNoteGeneration(posterGeneration)
        videoPlayer.stop()
        videoPlayer.source = ""
        videoControls.cancelInteraction()
        touchControlsVisible = false
        videoErrorMessage = ""
        resumePlayback = false
    }

    function openMedia(url, alt, name, video) {
        openMediaSequence([{fileUrl: url, alt: alt, fileName: name, isVideo: video}], 0)
    }

    function openMediaSequence(items, index) {
        mediaItems = items
        showMedia(index)
    }

    function navigateWithKey(event, direction) {
        event.accepted = visible && !inputBlocked && hasMediaSequence
                         && (event.modifiers & ~Qt.KeypadModifier) === Qt.NoModifier
        if (!event.accepted || closeAnimation.running || dismissing)
            return
        if (slideAnimation.running)
            queuedKeyDirection = direction
        else
            slideWithKey(direction)
    }

    function slideWithKey(direction) {
        const index = mediaIndex + direction
        if (index < 0 || index >= mediaItems.length)
            return
        scrollActive = false
        resetDismissGesture()
        resetPinchStretch()
        pinchingImage = false
        imageStage.interruptClickZoom()
        slideTo(index, false)
    }

    function showMedia(index, fromSlide = false) {
        if (index < 0 || index >= mediaItems.length)
            return
        const item = mediaItems[index]
        if (!fromSlide)
            resetSlide()
        closeAnimation.stop()
        closeProgress = 0
        resetDismissGesture()
        resetPinchStretch()
        pinchingImage = false
        scrollActive = false
        imageStage.resetZoom()
        releaseVideoPlayback()
        mediaUrl = item.fileUrl || ""
        altText = item.alt || ""
        fileName = item.fileName || ""
        isVideo = !!item.isVideo
        mediaIndex = index
        opened = true
        if (isVideo) {
            refreshPoster()
            videoAudio.muted = true
            videoAudio.volume = videoControls.savedVolume
            videoPlayer.source = mediaUrl
            if (activeTab)
                videoPlayer.play()
            else
                resumePlayback = true
        }
        focusViewer(true)
    }

    function resetSlide() {
        slideAnimation.stop()
        slideProgress = 0
        slideTargetIndex = -1
        queuedKeyDirection = 0
        slideArrivalSide = 0
        slideArrivalIndex = -1
    }

    function updateSlide(distance) {
        slideArrivalSide = 0
        const direction = Math.sign(distance)
        const drag = Math.max(0, Math.abs(distance) - swipeDeadZone)
        const neighbor = mediaIndex - direction
        // Give the ends of the sequence a little resistance under the fingers.
        const travel = neighbor >= 0 && neighbor < mediaItems.length
            ? drag : 0.25 * drag / (1 + drag / 180)
        slideProgress = direction * Math.min(0.95, travel / Math.max(1, viewerContent.width))
    }

    function slideTo(index, trackpad) {
        slideArrivalSide = 0
        slideTargetIndex = index >= 0 && index < mediaItems.length && index !== mediaIndex ? index : -1
        slideAnimation.to = slideTargetIndex < 0 ? 0 : Math.sign(mediaIndex - slideTargetIndex)
        if (slideProgress === slideAnimation.to)
            return
        slideAnimation.duration = slideTargetIndex < 0 ? 210
            : trackpad ? Math.round(220 + 80 * Math.abs(slideAnimation.to - slideProgress)) : 330
        slideAnimation.easing.type = trackpad ? Easing.OutCubic : Easing.InOutCubic
        slideAnimation.start()
    }

    function finishSlide() {
        const index = slideTargetIndex
        if (index >= 0) {
            const side = Math.sign(index - mediaIndex)
            // Keep the arriving pixels in place while the main stage loads the new source.
            if (slidePreviews.itemAt(side < 0 ? 0 : 1)?.previewReady) {
                slideArrivalIndex = index
                slideArrivalSide = side
            }
            slideTargetIndex = -1
            showMedia(index, true)
            slideProgress = 0
            Qt.callLater(releaseSlideArrival)
        }
        const direction = queuedKeyDirection
        queuedKeyDirection = 0
        if (direction !== 0 && visible && !inputBlocked && !closeAnimation.running)
            slideWithKey(direction)
    }

    function releaseSlideArrival() {
        if (liveMediaReady)
            slideArrivalSide = 0
    }

    onLiveMediaReadyChanged: {
        if (slideArrivalSide !== 0)
            Qt.callLater(releaseSlideArrival)
    }

    function focusViewer(force = false) {
        if (!visible || inputBlocked || (!force && activeFocus))
            return
        viewerContent.forceActiveFocus()
    }

    // Keyboard focus keeps the controls up until the pointer leaves the player.
    onPlayerHoveredChanged: {
        if (!playerHovered && videoControls.hasFocus)
            focusViewer(true)
    }

    function close() {
        if (!opened || closeAnimation.running || dismissing)
            return
        settleAnimation.stop()
        slideAnimation.stop()
        closeAnimation.start()
    }

    function finishClose() {
        opened = false
        focus = false
        closeProgress = 0
        resetSlide()
        resetDismissGesture()
        resetPinchStretch()
        pinchingImage = false
        scrollActive = false
        imageStage.resetZoom()
        releaseVideoPlayback()
        mediaUrl = ""
        altText = ""
        fileName = ""
        isVideo = false
        mediaIndex = -1
        mediaItems = []
        viewerClosed()
    }

    onActiveTabChanged: {
        if (!opened)
            return
        if (activeTab) {
            if (resumePlayback)
                videoPlayer.play()
            resumePlayback = false
        } else {
            focus = false
            resumePlayback = videoControls.playbackIntended
            videoPlayer.pause()
            videoControls.cancelInteraction()
            pinchingImage = false
            scrollActive = false
            resetSlide()
            resetPinchStretch()
            if (!dismissing)
                resetDismissGesture()
        }
    }

    onVisibleChanged: {
        if (visible)
            focusViewer()
    }

    Component.onDestruction: releaseVideoPlayback()

    MediaImageStore {
        id: posterStore
        onMediaUpdated: function(generation, _freshnessKey) {
            if (generation === root.posterGeneration)
                root.refreshPoster()
        }
    }

    MediaImageStore { id: navigationThumbnails }

    AudioOutput {
        id: videoAudio
        volume: 1.0
        muted: true
    }

    MediaPlayer {
        id: videoPlayer
        audioOutput: videoAudio
        videoOutput: videoOutput
        onErrorOccurred: function(_error, errorString) {
            root.videoErrorMessage = errorString && errorString.length > 0
                ? errorString
                : qsTr("Unable to play video.")
        }
        onPlaybackStateChanged: {
            if (playbackState === MediaPlayer.PlayingState)
                root.videoErrorMessage = ""
        }
    }

    Rectangle {
        anchors.fill: parent
        color: "black"
        radius: 10
        opacity: 0.86 * root.gestureBackdropOpacity

        MouseArea {
            anchors.fill: parent
            anchors.topMargin: root.topInset
            acceptedButtons: Qt.AllButtons
            onClicked: function(mouse) {
                if (mouse.button === Qt.LeftButton && !slideAnimation.running && root.slideProgress === 0)
                    root.close()
            }
            onWheel: wheel => wheel.accepted = true
        }
    }

    NumberAnimation {
        id: closeAnimation
        target: root
        property: "closeProgress"
        to: 1
        duration: 180
        easing.type: Easing.OutCubic
        onFinished: root.finishClose()
    }

    NumberAnimation {
        id: settleAnimation
        target: root
        property: "dismissProgress"
        easing.type: Easing.OutCubic
        onFinished: {
            if (root.dismissing)
                root.finishClose()
            else
                root.resetDismissGesture()
        }
    }

    NumberAnimation {
        id: pinchRebound
        target: root
        property: "pinchStretch"
        to: 0
        duration: 230
        easing.type: Easing.OutBack
        easing.overshoot: 0.9
    }

    NumberAnimation {
        id: slideAnimation
        target: root
        property: "slideProgress"
        onFinished: root.finishSlide()
    }

    PinchArea {
        id: viewerContent
        anchors.fill: parent
        anchors.topMargin: root.topInset
        anchors.leftMargin: root.leftInset
        anchors.rightMargin: root.rightInset
        clip: root.isVideo || root.dismissGesture !== "" || root.slideProgress !== 0
        focus: true

        Keys.onPressed: function(event) {
            const toggles = event.key === Qt.Key_Space
                || (activeFocus && (event.key === Qt.Key_Return || event.key === Qt.Key_Enter))
            if (!root.isVideo || !toggles)
                return
            event.accepted = true
            if (!event.isAutoRepeat)
                videoControls.togglePlayPause()
        }

        onPinchStarted: function(pinch) {
            if (!root.gestureInputEnabled || root.slideProgress !== 0)
                return
            root.resetPinchStretch()
            imageStage.interruptClickZoom()
            if (imageStage.zoomed)
                root.pinchingImage = true
            else
                root.beginDismissGesture("pinch")
            root.updatePinch(pinch)
        }
        onPinchUpdated: pinch => root.updatePinch(pinch)
        onPinchFinished: function(pinch) {
            root.pinchingImage = false
            root.imagePinchOverflow = 0
            if (root.pinchStretch !== 0)
                pinchRebound.restart()
            // A canceled touch pinch reports its starting scale.
            root.finishDismissGesture("pinch", pinch.scale >= 1)
        }

        HoverHandler {
            id: viewerHover
            enabled: root.opened
        }

        MediaViewerScroll {
            id: trackpadScroll
            window: root.Window.window
            area: viewerContent
            enabled: root.gestureInputEnabled

            onScrollStarted: {
                root.scrollActive = true
                if (!root.pinchingImage)
                    imageStage.interruptClickZoom()
                root.scrollPansImage = imageStage.zoomed
                root.swipeTotal = Qt.point(0, 0)
                root.swipeAxis = 0
            }
            onScrollMoved: function(dx, dy) {
                if (!root.scrollActive || root.pinchingImage)
                    return
                if (root.scrollPansImage) {
                    imageStage.panBy(dx, dy)
                    return
                }
                const x = root.swipeTotal.x + dx
                const y = root.swipeTotal.y + dy
                root.swipeTotal = Qt.point(x, y)
                if (root.swipeAxis === 0 && Math.max(Math.abs(x), Math.abs(y)) > root.swipeDeadZone) {
                    if (Math.abs(y) >= 1.2 * Math.abs(x)) {
                        root.swipeAxis = Qt.Vertical
                        root.beginDismissGesture("scroll")
                    } else if (Math.abs(x) >= 1.2 * Math.abs(y)) {
                        root.swipeAxis = Qt.Horizontal
                    }
                }
                if (root.swipeAxis === Qt.Vertical && root.dismissGesture === "scroll")
                    root.updateSwipe(y, true)
                else if (root.swipeAxis === Qt.Horizontal && root.canNavigateByPointer)
                    root.updateSlide(x)
            }
            onScrollFinished: function(canceled) {
                if (!root.scrollActive)
                    return
                root.scrollActive = false
                const distance = root.swipeTotal.x
                if (root.swipeAxis === Qt.Horizontal && !root.scrollPansImage) {
                    if (!canceled && root.canNavigateByPointer && Math.abs(distance) >= root.swipeThreshold)
                        root.slideTo(root.mediaIndex - Math.sign(distance), true)
                    else if (root.slideProgress !== 0)
                        root.slideTo(-1, true)
                }
                root.finishDismissGesture("scroll", canceled)
            }
        }

        DragHandler {
            target: null
            acceptedDevices: PointerDevice.TouchScreen
            enabled: root.gestureInputEnabled && !imageStage.zoomed && !root.pinchingImage
            xAxis.enabled: false
            onActiveChanged: {
                if (active)
                    root.beginDismissGesture("touchSwipe")
            }
            onTranslationChanged: {
                if (active && root.dismissGesture === "touchSwipe")
                    root.updateSwipe(activeTranslation.y, false)
            }
            onGrabChanged: function(transition, point) {
                if (transition === PointerDevice.UngrabExclusive)
                    root.finishDismissGesture("touchSwipe", point.state !== EventPoint.Released)
            }
            onCanceled: root.finishDismissGesture("touchSwipe", true)
        }
    }

    Item {
        parent: viewerContent
        anchors.fill: parent
        // Resist small movements and follow more closely beyond the dismissal threshold.
        transform: Translate {
            x: root.slideOffset
            y: root.dismissGesture === "pinch" ? 0
               : root.dismissProgress * root.swipeThreshold * (0.36 + 0.24 * root.dismissAmount)
        }
        scale: root.dismissGesture === "pinch" ? 1 - root.pinchThreshold * root.dismissAmount
                                              : 1 - 0.035 * root.dismissAmount
        opacity: 1 - Math.max(0, root.dismissAmount - 1) / (root.dismissalEnd - 1)

        // Image mode
        Item {
            id: imageStage
            property real zoom: 1
            property point offset: Qt.point(0, 0)
            property real clickProgress: 1
            property real clickStartZoom: 1
            property point clickStartOffset: Qt.point(0, 0)
            readonly property real clickZoom: 2
            readonly property real maxZoom: 6
            readonly property real edgePadding: 24
            readonly property bool canZoom: !root.isVideo && fullImage.status === Image.Ready
            readonly property bool zoomed: zoom > 1
            // Interpolate the rendered geometry so the click can overshoot the bounded zoom.
            readonly property real displayedZoom: clickStartZoom + (zoom - clickStartZoom) * clickProgress
            readonly property point displayedOffset: Qt.point(
                clickStartOffset.x + (offset.x - clickStartOffset.x) * clickProgress,
                clickStartOffset.y + (offset.y - clickStartOffset.y) * clickProgress)
            readonly property real fitWidth: Math.max(0, width - root.leftInset - root.rightInset)
            readonly property real fitCenterX: root.leftInset + fitWidth / 2
            readonly property real fitHeight: Math.max(0, height - root.topInset
                - (captionFooter.hasCaption ? 32 : 0) - positionDots.reservedHeight)
            readonly property real fitCenterY: root.topInset + fitHeight / 2

            visible: !root.isVideo
            opacity: root.slideArrivalSide !== 0 ? 0 : 1
            anchors.fill: parent
            // The image can pan behind the tabs and floating sidebars while the gesture area stays clear of them.
            anchors.topMargin: -root.topInset
            anchors.leftMargin: -root.leftInset
            anchors.rightMargin: -root.rightInset
            clip: true

            function resetZoom() {
                clickZoomAnimation.stop()
                clickProgress = 1
                zoom = 1
                offset = Qt.point(0, 0)
            }

            function boundedOffset(x, y, scale) {
                // Allow enough offset to anchor a point even at the edge of the fitted image.
                const extra = (scale - 1) / 2
                const limitX = fullImage.paintedWidth * extra
                const limitY = fullImage.paintedHeight * extra
                return Qt.point(Math.max(-limitX, Math.min(limitX, x)),
                                Math.max(-limitY, Math.min(limitY, y)))
            }

            function zoomAt(requestedZoom, focusPoint) {
                const nextZoom = Math.max(1, Math.min(maxZoom, requestedZoom))
                if (nextZoom === 1) {
                    resetZoom()
                    return
                }
                if (!canZoom || nextZoom === zoom)
                    return

                const ratio = nextZoom / zoom
                const fromCenterX = focusPoint.x - fitCenterX
                const fromCenterY = focusPoint.y - fitCenterY
                offset = boundedOffset(fromCenterX + (offset.x - fromCenterX) * ratio,
                                       fromCenterY + (offset.y - fromCenterY) * ratio, nextZoom)
                zoom = nextZoom
            }

            function interruptClickZoom() {
                if (!clickZoomAnimation.running)
                    return
                const currentZoom = Math.max(1, displayedZoom)
                const currentOffset = boundedOffset(displayedOffset.x, displayedOffset.y, currentZoom)
                clickZoomAnimation.stop()
                zoom = currentZoom
                offset = currentOffset
                clickProgress = 1
            }

            function toggleZoom(focusPoint) {
                const nextZoom = zoomed ? 1 : clickZoom
                const startZoom = displayedZoom
                const startOffset = Qt.point(displayedOffset.x, displayedOffset.y)
                interruptClickZoom()
                zoomAt(nextZoom, focusPoint)
                clickStartZoom = startZoom
                clickStartOffset = startOffset
                clickProgress = 0
                clickZoomAnimation.start()
            }

            function panAxis(position, delta, paintedSize, viewportSize, center, leadingInset = 0) {
                const halfSize = paintedSize * zoom / 2
                const minOffset = Math.min(0, viewportSize - edgePadding - center - halfSize)
                const maxOffset = Math.max(0, leadingInset + edgePadding + halfSize - center)
                // Let panning bring an edge exposed by focal zoom back into bounds without a jump.
                return Math.max(Math.min(minOffset, position),
                                Math.min(Math.max(maxOffset, position), position + delta))
            }

            function panBy(dx, dy) {
                if (!zoomed)
                    return
                offset = Qt.point(panAxis(offset.x, dx, fullImage.paintedWidth, width - root.rightInset,
                                          fitCenterX, root.leftInset),
                                  panAxis(offset.y, dy, fullImage.paintedHeight, height, fitCenterY, root.topInset))
            }

            NumberAnimation {
                id: clickZoomAnimation
                target: imageStage
                property: "clickProgress"
                from: 0
                to: 1
                duration: 280
                easing.type: Easing.OutBack
                easing.overshoot: 0.9
            }

            Image {
                id: fullImage
                x: imageStage.fitCenterX - width / 2 + imageStage.displayedOffset.x
                   + (imageStage.displayedOffset.x + imageStage.fitCenterX - root.pinchFocus.x) * root.pinchStretch
                y: imageStage.fitCenterY - height / 2 + imageStage.displayedOffset.y
                   + (imageStage.displayedOffset.y + imageStage.fitCenterY - root.pinchFocus.y) * root.pinchStretch
                width: Math.max(0, imageStage.fitWidth - 2 * imageStage.edgePadding)
                height: Math.max(0, imageStage.fitHeight - 2 * imageStage.edgePadding)
                scale: imageStage.displayedZoom * (1 + root.pinchStretch)
                source: (root.opened && !root.isVideo) ? root.mediaUrl : ""
                autoTransform: true
                asynchronous: true
                cache: false
                fillMode: Image.PreserveAspectFit
                smooth: true
                mipmap: true
                Accessible.role: Accessible.Graphic
                Accessible.name: root.altText.length > 0 ? root.altText : root.fileName

                onPaintedGeometryChanged: {
                    if (imageStage.zoomed)
                        imageStage.offset = imageStage.boundedOffset(imageStage.offset.x, imageStage.offset.y,
                                                                    imageStage.zoom)
                }

                MouseArea {
                    id: imageMouse
                    property point pressPoint
                    property point lastPoint
                    property bool dragging: false

                    anchors.centerIn: parent
                    width: fullImage.paintedWidth
                    height: fullImage.paintedHeight
                    enabled: imageStage.canZoom
                    containmentMask: QtObject {
                        function contains(point: point): bool {
                            return point.x >= 0 && point.x < imageMouse.width
                                && point.y >= 0 && point.y < imageMouse.height
                                && imageMouse.mapToItem(viewerContent, point).y >= 0
                        }
                    }
                    cursorShape: pressed && dragging && imageStage.zoomed ? Qt.ClosedHandCursor
                               : imageStage.zoomed ? Qt.OpenHandCursor : Qt.PointingHandCursor

                    onPressed: function(mouse) {
                        pressPoint = mapToItem(imageStage, mouse.x, mouse.y)
                        lastPoint = pressPoint
                        dragging = false
                    }
                    onPositionChanged: function(mouse) {
                        if (!pressed || !root.gestureInputEnabled || root.pinchingImage)
                            return
                        const point = mapToItem(imageStage, mouse.x, mouse.y)
                        if (!dragging && Math.hypot(point.x - pressPoint.x, point.y - pressPoint.y)
                                < Qt.styleHints.startDragDistance)
                            return
                        imageStage.interruptClickZoom()
                        dragging = true
                        imageStage.panBy(point.x - lastPoint.x, point.y - lastPoint.y)
                        lastPoint = point
                    }
                    onClicked: function(mouse) {
                        if (dragging || !root.gestureInputEnabled || root.slideProgress !== 0 || root.pinchingImage
                                || root.dismissGesture !== "")
                            return
                        imageStage.toggleZoom(mapToItem(imageStage, mouse.x, mouse.y))
                    }
                }
            }

            BusyIndicator {
                x: imageStage.fitCenterX - width / 2
                y: imageStage.fitCenterY - height / 2
                running: root.opened && fullImage.status === Image.Loading
                visible: running
            }

            Label {
                x: imageStage.fitCenterX - width / 2
                y: imageStage.fitCenterY - height / 2
                visible: root.opened && fullImage.status === Image.Error
                text: qsTr("Unable to display image.")
                color: "#ffffff"
            }
        }

        // Video mode
        Item {
            id: videoStage
            visible: root.isVideo
            opacity: root.slideArrivalSide !== 0 ? 0 : 1
            anchors.fill: parent
            anchors.topMargin: 24
            anchors.bottomMargin: (captionFooter.hasCaption ? 56 : 24) + positionDots.reservedHeight
            anchors.leftMargin: 24
            anchors.rightMargin: 24

            transform: Scale {
                origin.x: root.pinchFocus.x
                origin.y: root.pinchFocus.y
                xScale: 1 + root.pinchStretch
                yScale: xScale
            }

            Item {
                id: videoPixels
                anchors.fill: parent

                VideoOutput {
                    id: videoOutput
                    anchors.fill: parent
                    fillMode: VideoOutput.PreserveAspectFit
                    Accessible.role: Accessible.Graphic
                    Accessible.name: root.altText.length > 0 ? root.altText : root.fileName
                }

                RoundedMediaImage {
                    id: posterPreview
                    visible: !videoFrameOverlay.hasRenderedFrame && root.posterCacheKey.length > 0
                    x: videoFrameOverlay.x
                    y: videoFrameOverlay.y
                    width: videoFrameOverlay.width
                    height: videoFrameOverlay.height
                    store: posterStore
                    cacheKey: root.posterCacheKey
                    cornerRadius: 0
                    revision: root.posterRevision
                }
            }

            // Bounds of the actual painted video pixels (falls back to poster aspect while loading/ended).
            Item {
                id: videoFrameOverlay
                readonly property bool hasRenderedFrame:
                    videoOutput.sourceRect.width > 1 && videoOutput.sourceRect.height > 1
                    && videoOutput.contentRect.width > 1 && videoOutput.contentRect.height > 1
                // contentRect can stay stale after the first frame, so fit the frame's own size.
                readonly property real aspect: hasRenderedFrame && videoOutput.implicitHeight > 0
                    ? videoOutput.implicitWidth / videoOutput.implicitHeight
                    : root.posterAspectRatio > 0 ? root.posterAspectRatio : 16.0 / 9.0

                anchors.centerIn: parent
                width: Math.min(videoStage.width, videoStage.height * aspect)
                height: width / aspect

                // Tapping the video frame toggles touch controls.
                MouseArea {
                    anchors.fill: parent
                    onClicked: function(mouse) {
                        mouse.accepted = true
                        if (mouse.source !== Qt.MouseEventNotSynthesized)
                            root.touchControlsVisible = !root.touchControlsVisible
                    }
                }

                VideoControls {
                    id: videoControls
                    anchors.horizontalCenter: parent.horizontalCenter
                    anchors.bottom: parent.bottom
                    anchors.bottomMargin: 12
                    width: Math.max(220, Math.min(parent.width - 24, implicitWidth))
                    player: videoPlayer
                    audio: videoAudio
                    shown: root.showVideoControls
                    backdropSource: videoPixels
                    backdropOrigin: Qt.point(videoFrameOverlay.x + x, videoFrameOverlay.y + y)
                    horizontalKeysEnabled: !root.hasMediaSequence
                }
            }

            BusyIndicator {
                anchors.centerIn: parent
                running: root.opened && root.isVideo
                         && (videoPlayer.mediaStatus === MediaPlayer.LoadingMedia
                             || videoPlayer.mediaStatus === MediaPlayer.BufferingMedia)
                         && videoPlayer.error === MediaPlayer.NoError
                visible: running
            }

            Label {
                anchors.centerIn: parent
                width: Math.min(parent.width - 48, 440)
                horizontalAlignment: Text.AlignHCenter
                wrapMode: Text.WordWrap
                visible: root.opened && root.isVideo && videoPlayer.error !== MediaPlayer.NoError
                text: root.videoErrorMessage.length > 0
                      ? qsTr("Unable to play video: %1").arg(root.videoErrorMessage)
                      : qsTr("Unable to play video.")
                color: "#ffffff"
            }
        }

        Label {
            id: captionFooter
            readonly property string labelText: root.altText.length > 0 ? root.altText : root.fileName
            readonly property bool hasCaption: labelText.length > 0
            visible: hasCaption
            opacity: 1 - root.zoomChromeProgress
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            anchors.margins: 18
            anchors.bottomMargin: 18 + positionDots.reservedHeight
            horizontalAlignment: Text.AlignHCenter
            elide: Text.ElideRight
            maximumLineCount: 1
            color: "#e6e6e6"
            text: labelText
        }
    }

    Item {
        id: positionDots
        parent: viewerContent
        readonly property int reservedHeight: root.hasMediaSequence ? 12 : 0
        readonly property int dotCount: root.hasMediaSequence ? root.mediaItems.length : 0
        readonly property int dotWidth: 16
        readonly property int expandedHeight: 42
        readonly property real availableWidth: Math.max(0, parent.width - 24)
        readonly property bool overflowing: (dotCount - 1) * dotWidth + expandedHeight > availableWidth
        readonly property real sidePadding: overflowing ? 24 : (height - dotWidth) / 2
        readonly property int hoveredIndex: {
            if (!railHover.containsMouse)
                return -1
            const x = railHover.mouseX - dotsView.x
            if (x < 0 || x >= dotsView.width)
                return -1
            const index = Math.floor((x + dotsView.contentX - dotsView.originX) / dotWidth)
            return index >= 0 && index < dotCount ? index : -1
        }
        property real reveal: railHover.containsMouse ? 1 : 0

        anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottom: parent.bottom
        anchors.bottomMargin: 4
        width: Math.min(availableWidth, dotCount * dotWidth + 2 * sidePadding)
        height: 27 + (expandedHeight - 27) * reveal
        z: 3
        visible: root.hasMediaSequence && opacity > 0 && root.dismissGesture === ""
        enabled: !root.inputBlocked && !closeAnimation.running && !imageStage.zoomed
        opacity: 1 - root.zoomChromeProgress

        Behavior on reveal {
            NumberAnimation { duration: 160; easing.type: Easing.OutCubic }
        }

        Rectangle {
            anchors.fill: parent
            radius: 12
            color: "#292929"
            border.color: "#505050"
            opacity: positionDots.reveal
        }

        MouseArea { anchors.fill: parent }

        ListView {
            id: dotsView
            anchors.fill: parent
            anchors.leftMargin: positionDots.sidePadding
            anchors.rightMargin: positionDots.sidePadding
            clip: true
            orientation: ListView.Horizontal
            boundsBehavior: Flickable.StopAtBounds
            interactive: positionDots.overflowing
            keyNavigationEnabled: false
            currentIndex: root.mediaIndex
            model: positionDots.dotCount

            delegate: Basic.Button {
                id: dot
                required property int index
                readonly property bool selected: index === root.mediaIndex
                readonly property var media: root.mediaItems[index]

                width: positionDots.dotWidth
                height: dotsView.height
                padding: 0
                focusPolicy: Qt.TabFocus
                background: null
                Accessible.name: qsTr("Media %1 of %2: %3").arg(index + 1)
                    .arg(positionDots.dotCount).arg(media?.alt || media?.fileName || "")
                Accessible.selected: selected
                onClicked: {
                    if (root.canNavigateByPointer && root.slideProgress === 0)
                        root.slideTo(index, false)
                }

                contentItem: Item {
                    Rectangle {
                        x: (parent.width - width) / 2
                        y: (parent.height - height) / 2
                        width: dot.index === positionDots.hoveredIndex || dot.visualFocus ? 8 : 5
                        height: width
                        radius: width / 2
                        color: dot.selected || dot.index === positionDots.hoveredIndex || dot.visualFocus
                            ? "#ffffff" : "#929292"
                        Behavior on width {
                            NumberAnimation { duration: 120; easing.type: Easing.OutCubic }
                        }
                    }
                }
            }
        }

        Repeater {
            model: positionDots.overflowing ? [-1, 1] : []

            Basic.Button {
                required property int modelData
                anchors.left: modelData < 0 ? parent.left : undefined
                anchors.right: modelData > 0 ? parent.right : undefined
                width: positionDots.sidePadding
                height: parent.height
                padding: 0
                background: null
                focusPolicy: Qt.TabFocus
                text: modelData < 0 ? "‹" : "›"
                Accessible.name: modelData < 0 ? qsTr("Show previous media dots") : qsTr("Show more media dots")
                enabled: modelData < 0 ? !dotsView.atXBeginning : !dotsView.atXEnd
                onClicked: {
                    const step = Math.max(positionDots.dotWidth,
                        Math.floor(dotsView.width / positionDots.dotWidth) * positionDots.dotWidth)
                    dotsView.contentX = Math.max(dotsView.originX, Math.min(
                        dotsView.originX + dotsView.contentWidth - dotsView.width,
                        dotsView.contentX + modelData * step))
                }
                contentItem: Basic.Label {
                    text: parent.text
                    color: parent.enabled ? "#ffffff" : "#767676"
                    horizontalAlignment: Text.AlignHCenter
                    verticalAlignment: Text.AlignVCenter
                }
            }
        }

        Item {
            id: dotPreview
            readonly property var media: root.mediaItems[positionDots.hoveredIndex]
            readonly property string videoUrl: visible && media?.isVideo ? media.fileUrl : ""
            property string posterKey: ""

            function refreshPoster() {
                posterKey = videoUrl
                    ? navigationThumbnails.requestThumbnail(videoUrl, Screen.devicePixelRatio, true).cacheKey || ""
                    : ""
            }

            onVideoUrlChanged: refreshPoster()
            Connections {
                target: navigationThumbnails
                function onThumbnailUpdated(url) {
                    if (url === dotPreview.videoUrl)
                        dotPreview.refreshPoster()
                }
            }

            anchors.bottom: parent.top
            anchors.bottomMargin: 8
            x: {
                const center = dotsView.x + (positionDots.hoveredIndex + 0.5) * positionDots.dotWidth
                    + dotsView.originX - dotsView.contentX
                return Math.max(8 - parent.x, Math.min(center - width / 2,
                    viewerContent.width - parent.x - width - 8))
            }
            width: Math.min(128, Math.max(0, viewerContent.width - 16))
            height: 84
            visible: !!media && positionDots.enabled && root.slideProgress === 0 && !slideAnimation.running
                && !dotsView.moving
            opacity: positionDots.reveal
            Accessible.ignored: true

            ThumbnailImage {
                id: dotPreviewImage
                anchors.fill: parent
                anchors.margins: 4
                source: dotPreview.visible && dotPreview.media && !dotPreview.media.isVideo
                    ? dotPreview.media.fileUrl : ""
                cornerRadius: root.thumbnailCornerRadius
            }
            RoundedMediaImage {
                anchors.fill: parent
                anchors.margins: 4
                store: navigationThumbnails
                cacheKey: dotPreview.posterKey
                preserveAspectFit: true
                cornerRadius: root.thumbnailCornerRadius
            }
            Basic.Label {
                anchors.centerIn: parent
                visible: dotPreview.media?.isVideo ? dotPreview.posterKey === ""
                                                    : dotPreviewImage.status === Image.Error
                text: dotPreview.media?.isVideo ? "▶" : qsTr("Preview unavailable")
                color: "#ffffff"
            }
        }

        MouseArea {
            id: railHover
            anchors.fill: parent
            acceptedButtons: Qt.NoButton
            hoverEnabled: true
            cursorShape: positionDots.hoveredIndex >= 0 ? Qt.PointingHandCursor : Qt.ArrowCursor
        }
    }

    Repeater {
        id: slidePreviews
        parent: viewerContent
        model: [-1, 1]

        Item {
            id: preview
            required property int modelData
            readonly property bool arriving: root.slideArrivalSide === modelData
            readonly property int targetIndex: root.slideTargetIndex >= 0
                && Math.sign(root.slideTargetIndex - root.mediaIndex) === modelData
                ? root.slideTargetIndex : root.mediaIndex + modelData
            readonly property var media: root.mediaItems[arriving ? root.slideArrivalIndex : targetIndex]
            readonly property string title: media?.alt || media?.fileName || ""
            readonly property bool previewReady: media?.isVideo ? posterKey !== "" : slideImage.status === Image.Ready
            readonly property string videoUrl: visible && media?.isVideo ? media.fileUrl : ""
            readonly property real imageFitHeight: Math.max(0, height - (title ? 32 : 0) - positionDots.reservedHeight)
            property string posterKey: ""

            function refreshPoster() {
                posterKey = videoUrl
                    ? navigationThumbnails.requestThumbnail(videoUrl, Screen.devicePixelRatio, true).cacheKey || ""
                    : ""
            }

            onVideoUrlChanged: refreshPoster()
            Connections {
                target: navigationThumbnails
                function onThumbnailUpdated(url) {
                    if (url === preview.videoUrl)
                        preview.refreshPoster()
                }
            }

            x: arriving ? 0 : root.slideOffset + modelData * width
            width: parent.width
            height: parent.height
            z: 1
            visible: !!media && (arriving || root.slideProgress * modelData < 0
                                 || root.slideTargetIndex === targetIndex)
            Accessible.ignored: true

            Image {
                id: slideImage
                x: imageStage.edgePadding
                y: (preview.imageFitHeight - height) / 2
                width: Math.max(0, parent.width - 2 * x)
                height: Math.max(0, preview.imageFitHeight - 2 * imageStage.edgePadding)
                // Preload neighboring local images at display size. Remote sources load as they enter.
                source: preview.media && !preview.media.isVideo
                        && (preview.visible || preview.media.fileUrl.startsWith("file:"))
                    ? preview.media.fileUrl : ""
                sourceSize.width: Math.max(1, Math.ceil(width * Screen.devicePixelRatio))
                sourceSize.height: Math.max(1, Math.ceil(height * Screen.devicePixelRatio))
                fillMode: Image.PreserveAspectFit
                autoTransform: true
                asynchronous: true
                mipmap: true
            }

            RoundedMediaImage {
                anchors.fill: parent
                anchors.margins: 24
                anchors.bottomMargin: (preview.title ? 56 : 24) + positionDots.reservedHeight
                visible: !!preview.media?.isVideo
                store: navigationThumbnails
                cacheKey: preview.posterKey
                preserveAspectFit: true
                cornerRadius: 0
            }

            BusyIndicator {
                anchors.centerIn: parent
                running: preview.visible && !preview.arriving
                    && (preview.media?.isVideo ? preview.posterKey === "" : slideImage.status === Image.Loading)
                visible: running
            }

            Label {
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                anchors.margins: 18
                anchors.bottomMargin: 18 + positionDots.reservedHeight
                visible: !preview.arriving && text.length > 0
                horizontalAlignment: Text.AlignHCenter
                elide: Text.ElideRight
                maximumLineCount: 1
                color: captionFooter.color
                text: preview.title
            }
        }
    }

    Repeater {
        parent: viewerContent
        model: [-1, 1]

        Item {
            id: edge
            required property int modelData
            readonly property int targetIndex: root.mediaIndex + modelData
            readonly property var media: root.mediaIndex >= 0
                && targetIndex >= 0 && targetIndex < root.mediaItems.length ? root.mediaItems[targetIndex] : null
            anchors.left: modelData < 0 ? parent.left : undefined
            anchors.right: modelData > 0 ? parent.right : undefined
            width: Math.min(132, parent.width / 2)
            height: parent.height
            visible: root.canNavigateByPointer && root.slideProgress === 0 && media !== null
            z: 2

            // A hover handler here would keep hover from the playback controls below.
            readonly property bool hovered: visible && viewerHover.hovered
                && !root.controlsHovered && !railHover.containsMouse
                && viewerHover.point.position.x >= x && viewerHover.point.position.x < x + width

            Basic.Button {
                id: thumbnail
                property real reveal: edge.hovered ? 1 : 0
                readonly property string videoUrl: visible && edge.media?.isVideo ? edge.media.fileUrl : ""
                property var poster: null

                function refreshVideoThumbnail() {
                    poster = videoUrl ? navigationThumbnails.requestThumbnail(videoUrl, Screen.devicePixelRatio, true) : null
                }

                onVideoUrlChanged: refreshVideoThumbnail()
                Connections {
                    target: navigationThumbnails
                    function onThumbnailUpdated(url) {
                        if (url === thumbnail.videoUrl)
                            thumbnail.refreshVideoThumbnail()
                    }
                }

                anchors.centerIn: parent
                width: Math.min(108, edge.width * 0.82)
                height: Math.min(88, edge.height * 0.75)
                visible: edge.hovered || reveal > 0
                enabled: edge.hovered
                hoverEnabled: true
                padding: 0
                opacity: reveal
                transform: Translate {
                    x: edge.modelData * (1 - thumbnail.reveal) * (edge.width + thumbnail.width) / 2
                }
                Behavior on reveal {
                    enabled: edge.visible
                    NumberAnimation { duration: 210; easing.type: Easing.OutCubic }
                }
                focusPolicy: Qt.NoFocus
                Accessible.name: edge.modelData < 0
                    ? qsTr("Previous media: %1").arg(edge.media?.alt || edge.media?.fileName || "")
                    : qsTr("Next media: %1").arg(edge.media?.alt || edge.media?.fileName || "")
                onClicked: {
                    if (root.canNavigateByPointer && root.slideProgress === 0)
                        root.slideTo(edge.targetIndex, false)
                }
                HoverHandler { cursorShape: Qt.PointingHandCursor }

                background: null
                contentItem: Item {
                    scale: thumbnail.down ? 0.95 : thumbnail.hovered ? 1.07 : 1
                    Behavior on scale {
                        NumberAnimation { duration: 110; easing.type: Easing.OutCubic }
                    }
                    ThumbnailImage {
                        id: thumbnailImage
                        anchors.fill: parent
                        source: thumbnail.visible && edge.media && !edge.media.isVideo ? edge.media.fileUrl : ""
                        cornerRadius: root.thumbnailCornerRadius
                    }
                    RoundedMediaImage {
                        anchors.fill: parent
                        store: navigationThumbnails
                        cacheKey: thumbnail.poster?.cacheKey || ""
                        preserveAspectFit: true
                        cornerRadius: root.thumbnailCornerRadius
                    }
                    Label {
                        anchors.centerIn: parent
                        visible: edge.media?.isVideo ? thumbnail.poster?.status === "failed" : thumbnailImage.status === Image.Error
                        text: edge.modelData < 0 ? "‹" : "›"
                        color: "#ffffff"
                        style: Text.Outline
                        styleColor: "#333333"
                        Accessible.ignored: true
                    }
                }
            }
        }
    }
}
