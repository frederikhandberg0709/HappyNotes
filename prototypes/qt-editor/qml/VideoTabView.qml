import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtMultimedia
import Notes.Editor

Item {
    id: root

    readonly property bool isNoteTab: false
    property int tabId: 0
    property real topInset: 0
    property real leftInset: 0
    property real rightInset: 0
    property string fileUrl: ""
    property string fileName: ""
    property bool isCurrentTab: false
    property bool windowModalBlocked: false
    readonly property bool modalBlocked: windowModalBlocked || viewer.opened
    readonly property alias mediaViewer: viewer

    property bool isScrubbing: false
    property bool wasPlayingBeforeScrub: false
    property real scrubPositionMs: 0
    property bool isDraggingVolume: false
    property real savedVolume: 1.0
    property bool touchControlsVisible: false
    property string videoErrorMessage: ""
    property int posterGeneration: 0
    property string posterCacheKey: ""
    property real posterAspectRatio: 16.0 / 9.0
    property int posterRevision: 0

    readonly property bool isPlaying: videoPlayer.playbackState === MediaPlayer.PlayingState
    readonly property real effectivePositionMs: isScrubbing ? scrubPositionMs : videoPlayer.position
    readonly property real effectiveDurationMs: Math.max(0, videoPlayer.duration)
    readonly property real effectiveVolume: videoAudio.muted ? 0.0 : videoAudio.volume
    readonly property bool controlsHaveFocus:
        playPauseBtn.activeFocus || scrubberFocus.activeFocus
        || muteBtn.activeFocus || volumeSliderFocus.activeFocus
        || focusViewerBtn.activeFocus
    readonly property bool showVideoControls:
        videoPlayer.error === MediaPlayer.NoError
        && (videoFrameHover.hovered || controlsBarHover.hovered
            || isScrubbing || isDraggingVolume || controlsHaveFocus
            || touchControlsVisible || !isPlaying)

    function formatTime(ms) {
        const totalSeconds = Math.max(0, Math.floor(ms / 1000))
        const hours = Math.floor(totalSeconds / 3600)
        const minutes = Math.floor((totalSeconds % 3600) / 60)
        const seconds = totalSeconds % 60
        const pad = n => (n < 10 ? "0" + n : "" + n)
        if (hours > 0)
            return hours + ":" + pad(minutes) + ":" + pad(seconds)
        return minutes + ":" + pad(seconds)
    }

    function togglePlayPause() {
        if (videoPlayer.error !== MediaPlayer.NoError)
            return
        if (isPlaying) {
            videoPlayer.pause()
        } else {
            if (videoPlayer.duration > 0 && videoPlayer.position >= videoPlayer.duration - 50)
                videoPlayer.position = 0
            videoPlayer.play()
        }
    }

    function toggleMute() {
        if (videoAudio.muted || videoAudio.volume <= 0.001) {
            videoAudio.muted = false
            videoAudio.volume = Math.max(0.05, savedVolume > 0 ? savedVolume : 1.0)
        } else {
            savedVolume = videoAudio.volume
            videoAudio.muted = true
        }
    }

    function setVolumeLevel(level) {
        const clamped = Math.max(0.0, Math.min(1.0, level))
        videoAudio.volume = clamped
        if (clamped <= 0.001) {
            videoAudio.muted = true
        } else {
            videoAudio.muted = false
            savedVolume = clamped
        }
    }

    function seekRelative(deltaMs) {
        if (videoPlayer.duration <= 0)
            return
        const next = Math.max(0, Math.min(videoPlayer.duration, videoPlayer.position + deltaMs))
        videoPlayer.position = Math.round(next)
    }

    function refreshPoster() {
        if (!root.fileUrl || root.fileUrl.length === 0 || !posterStore) {
            posterCacheKey = ""
            return
        }
        const res = posterStore.requestMedia(
            root.fileUrl,
            root.fileUrl,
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

    onFileUrlChanged: {
        posterGeneration += 1
        posterCacheKey = ""
        posterAspectRatio = 16.0 / 9.0
        if (posterStore)
            posterStore.setNoteGeneration(posterGeneration)
        refreshPoster()
    }

    onIsCurrentTabChanged: {
        if (!isCurrentTab)
            videoPlayer.pause()
        else
            Qt.callLater(centerPlayCanvas.requestPaint)
    }

    onModalBlockedChanged: {
        if (modalBlocked)
            videoPlayer.pause()
    }

    Component.onCompleted: {
        if (root.fileUrl && root.fileUrl.length > 0 && posterCacheKey.length === 0) {
            if (posterGeneration === 0)
                posterGeneration = 1
            posterStore.setNoteGeneration(posterGeneration)
            refreshPoster()
        }
    }

    Component.onDestruction: {
        posterStore.setNoteGeneration(posterGeneration + 1)
        videoPlayer.stop()
        videoPlayer.source = ""
    }

    Shortcut {
        sequence: "Space"
        context: Qt.WindowShortcut
        enabled: root.isCurrentTab && !root.modalBlocked
                 && !playPauseBtn.activeFocus && !muteBtn.activeFocus
        onActivated: root.togglePlayPause()
    }

    MediaImageStore {
        id: posterStore
        onMediaUpdated: function(generation, _freshnessKey) {
            if (generation === root.posterGeneration)
                root.refreshPoster()
        }
    }

    AudioOutput {
        id: videoAudio
        volume: 1.0
        muted: true
    }

    MediaPlayer {
        id: videoPlayer
        source: root.fileUrl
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

    ColumnLayout {
        anchors.fill: parent
        enabled: !viewer.opened
        anchors.leftMargin: 20
        anchors.rightMargin: 20
        anchors.topMargin: root.topInset + 28
        anchors.bottomMargin: 20
        spacing: 12

        Item {
            id: videoStage
            Layout.fillWidth: true
            Layout.fillHeight: true

            VideoOutput {
                id: videoOutput
                anchors.fill: parent
                fillMode: VideoOutput.PreserveAspectFit
                Accessible.role: Accessible.Graphic
                Accessible.name: root.fileName
            }

            // Show the extracted first video frame while VideoOutput has no active frame
            // (both before initial Play and after EndOfMedia clears the sink).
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

            Item {
                id: videoFrameOverlay
                // Qt's VideoOutput reports full item bounds in contentRect even when no frame
                // is painted yet; sourceRect is only non-empty while a real video frame is active.
                readonly property bool hasRenderedFrame:
                    videoOutput.sourceRect.width > 1 && videoOutput.sourceRect.height > 1
                    && videoOutput.contentRect.width > 1 && videoOutput.contentRect.height > 1
                readonly property real aspect:
                    root.posterAspectRatio > 0 ? root.posterAspectRatio : (16.0 / 9.0)
                readonly property real fallbackW: Math.min(videoStage.width, videoStage.height * aspect)
                readonly property real fallbackH: fallbackW / aspect

                x: hasRenderedFrame ? videoOutput.contentRect.x : (videoStage.width - fallbackW) / 2
                y: hasRenderedFrame ? videoOutput.contentRect.y : (videoStage.height - fallbackH) / 2
                width: hasRenderedFrame ? videoOutput.contentRect.width : fallbackW
                height: hasRenderedFrame ? videoOutput.contentRect.height : fallbackH

                MouseArea {
                    anchors.fill: parent
                    onClicked: function(mouse) {
                        if (mouse.source !== Qt.MouseEventNotSynthesized)
                            root.touchControlsVisible = !root.touchControlsVisible
                        else
                            root.togglePlayPause()
                    }
                }

                HoverHandler {
                    id: videoFrameHover
                    enabled: root.isCurrentTab && !root.modalBlocked
                }

                // Centered play badge when paused and not scrubbing (matches editor video style).
                Item {
                    visible: !root.isPlaying && !root.isScrubbing
                             && videoPlayer.error === MediaPlayer.NoError
                             && videoPlayer.mediaStatus !== MediaPlayer.LoadingMedia
                    readonly property real badgeSize: Math.min(72, Math.min(parent.width, parent.height) * 0.28)
                    width: badgeSize
                    height: badgeSize
                    anchors.centerIn: parent

                    Rectangle {
                        anchors.centerIn: parent
                        width: parent.width + 2
                        height: parent.height + 2
                        radius: width / 2
                        color: Qt.rgba(0, 0, 0, 0.22)
                        antialiasing: true
                    }

                    Canvas {
                        id: centerPlayCanvas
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
                            ctx.fillStyle = "rgba(255, 255, 255, 0.94)"
                            ctx.beginPath()
                            ctx.arc(cx, cy, r, 0, Math.PI * 2)
                            ctx.closePath()
                            ctx.fill()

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

                // Floating frosted-dark control pill with 250 ms ease-in-out hover fade.
                Rectangle {
                    id: controlsBar
                    anchors.horizontalCenter: parent.horizontalCenter
                    anchors.bottom: parent.bottom
                    anchors.bottomMargin: 12
                    width: Math.max(220, Math.min(parent.width - 24, 560))
                    height: 44
                    radius: 12
                    color: Qt.rgba(0.09, 0.09, 0.11, 0.80)
                    border.color: Qt.rgba(1, 1, 1, 0.16)
                    border.width: 1
                    opacity: root.showVideoControls ? 1.0 : 0.0
                    visible: opacity > 0.005
                    enabled: root.showVideoControls

                    Behavior on opacity {
                        NumberAnimation {
                            duration: 250
                            easing.type: Easing.InOutQuad
                        }
                    }

                    HoverHandler {
                        id: controlsBarHover
                        enabled: root.isCurrentTab && !root.modalBlocked
                    }

                    MouseArea {
                        anchors.fill: parent
                        onPressed: function(mouse) { mouse.accepted = true }
                    }

                    RowLayout {
                        anchors.fill: parent
                        anchors.leftMargin: 12
                        anchors.rightMargin: 12
                        spacing: 12

                        Item {
                            id: playPauseBtn
                            Layout.preferredWidth: 26
                            Layout.preferredHeight: 26
                            activeFocusOnTab: true
                            Accessible.role: Accessible.Button
                            Accessible.name: root.isPlaying ? qsTr("Pause video") : qsTr("Play video")
                            Accessible.onPressAction: root.togglePlayPause()

                            property bool pressed: false

                            Keys.onSpacePressed: function(event) {
                                root.togglePlayPause()
                                event.accepted = true
                            }
                            Keys.onReturnPressed: function(event) {
                                root.togglePlayPause()
                                event.accepted = true
                            }

                            Rectangle {
                                anchors.fill: parent
                                radius: 6
                                color: "transparent"
                                border.color: playPauseBtn.activeFocus ? Qt.rgba(1, 1, 1, 0.85) : "transparent"
                                border.width: 1.5
                            }

                            Canvas {
                                anchors.centerIn: parent
                                width: 16
                                height: 16
                                antialiasing: true
                                scale: playPauseBtn.pressed ? 0.85 : 1.0
                                Behavior on scale {
                                    NumberAnimation { duration: 120; easing.type: Easing.OutQuad }
                                }
                                property bool playing: root.isPlaying
                                onPlayingChanged: requestPaint()
                                Component.onCompleted: requestPaint()
                                onPaint: {
                                    const ctx = getContext("2d")
                                    ctx.clearRect(0, 0, width, height)
                                    ctx.fillStyle = "#ffffff"
                                    if (playing) {
                                        ctx.fillRect(3, 2, 3.6, 12)
                                        ctx.fillRect(9.4, 2, 3.6, 12)
                                    } else {
                                        ctx.beginPath()
                                        ctx.moveTo(4, 2)
                                        ctx.lineTo(14, 8)
                                        ctx.lineTo(4, 14)
                                        ctx.closePath()
                                        ctx.fill()
                                    }
                                }
                            }

                            MouseArea {
                                anchors.fill: parent
                                cursorShape: Qt.PointingHandCursor
                                onPressed: playPauseBtn.pressed = true
                                onReleased: {
                                    const inside = containsMouse
                                    playPauseBtn.pressed = false
                                    if (inside)
                                        root.togglePlayPause()
                                }
                                onCanceled: playPauseBtn.pressed = false
                            }
                        }

                        Label {
                            Layout.alignment: Qt.AlignVCenter
                            text: root.formatTime(root.effectivePositionMs)
                                  + " / " + root.formatTime(root.effectiveDurationMs)
                            color: Qt.rgba(1, 1, 1, 0.86)
                            font.pixelSize: 12
                            font.family: "monospace"
                            visible: controlsBar.width >= 330
                        }

                        Item {
                            id: scrubberFocus
                            Layout.fillWidth: true
                            Layout.minimumWidth: 60
                            Layout.preferredWidth: 220
                            Layout.preferredHeight: 24
                            activeFocusOnTab: true
                            Accessible.role: Accessible.Slider
                            Accessible.name: qsTr("Video timeline")

                            Keys.onLeftPressed: function(event) {
                                root.seekRelative(-5000)
                                event.accepted = true
                            }
                            Keys.onRightPressed: function(event) {
                                root.seekRelative(5000)
                                event.accepted = true
                            }

                            Rectangle {
                                anchors.fill: parent
                                radius: 6
                                color: "transparent"
                                border.color: scrubberFocus.activeFocus ? Qt.rgba(1, 1, 1, 0.75) : "transparent"
                                border.width: 1.5
                            }

                            readonly property real barHeight: root.isScrubbing ? 6 : 4
                            readonly property real progressFraction:
                                root.effectiveDurationMs > 0
                                ? Math.max(0.0, Math.min(1.0, root.effectivePositionMs / root.effectiveDurationMs))
                                : 0.0

                            Rectangle {
                                id: scrubTrack
                                anchors.left: parent.left
                                anchors.right: parent.right
                                anchors.leftMargin: 4
                                anchors.rightMargin: 4
                                anchors.verticalCenter: parent.verticalCenter
                                height: scrubberFocus.barHeight
                                radius: height / 2
                                color: Qt.rgba(1, 1, 1, 0.30)

                                Behavior on height {
                                    NumberAnimation { duration: 120; easing.type: Easing.OutQuad }
                                }

                                Rectangle {
                                    anchors.left: parent.left
                                    anchors.top: parent.top
                                    anchors.bottom: parent.bottom
                                    width: Math.max(0, parent.width * scrubberFocus.progressFraction)
                                    radius: height / 2
                                    color: "#ffffff"
                                }
                            }

                            MouseArea {
                                anchors.fill: parent
                                cursorShape: Qt.PointingHandCursor
                                preventStealing: true

                                function seekToMouseX(mx) {
                                    if (root.effectiveDurationMs <= 0 || scrubTrack.width <= 0)
                                        return
                                    const frac = Math.max(0.0, Math.min(1.0, (mx - scrubTrack.x) / scrubTrack.width))
                                    root.scrubPositionMs = frac * root.effectiveDurationMs
                                    videoPlayer.position = Math.round(root.scrubPositionMs)
                                }

                                onPressed: function(mouse) {
                                    root.wasPlayingBeforeScrub = root.isPlaying
                                    videoPlayer.pause()
                                    root.isScrubbing = true
                                    seekToMouseX(mouse.x)
                                }
                                onPositionChanged: function(mouse) {
                                    if (root.isScrubbing)
                                        seekToMouseX(mouse.x)
                                }
                                onReleased: {
                                    const shouldResume = root.wasPlayingBeforeScrub
                                    root.isScrubbing = false
                                    root.wasPlayingBeforeScrub = false
                                    if (shouldResume)
                                        videoPlayer.play()
                                }
                                onCanceled: {
                                    root.isScrubbing = false
                                    root.wasPlayingBeforeScrub = false
                                }
                            }
                        }

                        RowLayout {
                            Layout.fillWidth: false
                            Layout.minimumWidth: 96
                            Layout.preferredWidth: 96
                            Layout.maximumWidth: 96
                            Layout.preferredHeight: 26
                            spacing: 6

                            Item {
                                id: muteBtn
                                Layout.preferredWidth: 24
                                Layout.preferredHeight: 24
                                activeFocusOnTab: true
                                Accessible.role: Accessible.Button
                                Accessible.name: (videoAudio.muted || root.effectiveVolume <= 0.001)
                                                 ? qsTr("Unmute")
                                                 : qsTr("Mute")
                                Accessible.onPressAction: root.toggleMute()

                                property bool pressed: false

                                Keys.onSpacePressed: function(event) {
                                    root.toggleMute()
                                    event.accepted = true
                                }

                                Rectangle {
                                    anchors.fill: parent
                                    radius: 6
                                    color: "transparent"
                                    border.color: muteBtn.activeFocus ? Qt.rgba(1, 1, 1, 0.85) : "transparent"
                                    border.width: 1.5
                                }

                                Canvas {
                                    anchors.centerIn: parent
                                    width: 16
                                    height: 16
                                    antialiasing: true
                                    scale: muteBtn.pressed ? 0.85 : 1.0
                                    Behavior on scale {
                                        NumberAnimation { duration: 120; easing.type: Easing.OutQuad }
                                    }
                                    property real vol: root.effectiveVolume
                                    onVolChanged: requestPaint()
                                    Component.onCompleted: requestPaint()
                                    onPaint: {
                                        const ctx = getContext("2d")
                                        ctx.clearRect(0, 0, width, height)
                                        ctx.fillStyle = "#ffffff"
                                        ctx.strokeStyle = "#ffffff"
                                        ctx.lineWidth = 1.5
                                        ctx.lineCap = "round"

                                        ctx.beginPath()
                                        ctx.moveTo(2, 6)
                                        ctx.lineTo(5, 6)
                                        ctx.lineTo(8.5, 3)
                                        ctx.lineTo(8.5, 13)
                                        ctx.lineTo(5, 10)
                                        ctx.lineTo(2, 10)
                                        ctx.closePath()
                                        ctx.fill()

                                        if (vol <= 0.001) {
                                            ctx.beginPath()
                                            ctx.moveTo(10.5, 5.5)
                                            ctx.lineTo(14.5, 10.5)
                                            ctx.moveTo(14.5, 5.5)
                                            ctx.lineTo(10.5, 10.5)
                                            ctx.stroke()
                                        } else {
                                            if (vol > 0.01) {
                                                ctx.beginPath()
                                                ctx.arc(8.8, 8, 2.8, -0.7, 0.7)
                                                ctx.stroke()
                                            }
                                            if (vol >= 0.5) {
                                                ctx.beginPath()
                                                ctx.arc(8.8, 8, 5.2, -0.75, 0.75)
                                                ctx.stroke()
                                            }
                                        }
                                    }
                                }

                                MouseArea {
                                    anchors.fill: parent
                                    cursorShape: Qt.PointingHandCursor
                                    onPressed: muteBtn.pressed = true
                                    onReleased: {
                                        const inside = containsMouse
                                        muteBtn.pressed = false
                                        if (inside)
                                            root.toggleMute()
                                    }
                                    onCanceled: muteBtn.pressed = false
                                }
                            }

                            Item {
                                id: volumeSliderFocus
                                Layout.fillWidth: true
                                Layout.preferredHeight: 24
                                activeFocusOnTab: true
                                Accessible.role: Accessible.Slider
                                Accessible.name: qsTr("Volume")

                                Keys.onLeftPressed: function(event) {
                                    root.setVolumeLevel(root.effectiveVolume - 0.1)
                                    event.accepted = true
                                }
                                Keys.onRightPressed: function(event) {
                                    root.setVolumeLevel(root.effectiveVolume + 0.1)
                                    event.accepted = true
                                }

                                Rectangle {
                                    anchors.fill: parent
                                    radius: 6
                                    color: "transparent"
                                    border.color: volumeSliderFocus.activeFocus ? Qt.rgba(1, 1, 1, 0.75) : "transparent"
                                    border.width: 1.5
                                }

                                Rectangle {
                                    id: volumeTrack
                                    anchors.left: parent.left
                                    anchors.right: parent.right
                                    anchors.leftMargin: 5
                                    anchors.rightMargin: 5
                                    anchors.verticalCenter: parent.verticalCenter
                                    height: 4
                                    radius: 2
                                    color: Qt.rgba(1, 1, 1, 0.30)

                                    Rectangle {
                                        anchors.left: parent.left
                                        anchors.top: parent.top
                                        anchors.bottom: parent.bottom
                                        width: Math.max(0, parent.width * root.effectiveVolume)
                                        radius: 2
                                        color: "#ffffff"
                                    }

                                    Rectangle {
                                        width: 10
                                        height: 10
                                        radius: 5
                                        color: "#ffffff"
                                        anchors.verticalCenter: parent.verticalCenter
                                        x: Math.max(0, Math.min(parent.width - width,
                                                                parent.width * root.effectiveVolume - width / 2))
                                    }
                                }

                                MouseArea {
                                    anchors.fill: parent
                                    cursorShape: Qt.PointingHandCursor
                                    preventStealing: true

                                    function applyVolumeAt(mx) {
                                        if (volumeTrack.width <= 0)
                                            return
                                        const frac = Math.max(0.0, Math.min(1.0, (mx - volumeTrack.x) / volumeTrack.width))
                                        root.setVolumeLevel(frac)
                                    }

                                    onPressed: function(mouse) {
                                        root.isDraggingVolume = true
                                        applyVolumeAt(mouse.x)
                                    }
                                    onPositionChanged: function(mouse) {
                                        if (root.isDraggingVolume)
                                            applyVolumeAt(mouse.x)
                                    }
                                    onReleased: root.isDraggingVolume = false
                                    onCanceled: root.isDraggingVolume = false
                                }
                            }
                        }

                        // Expand into focused MediaViewer overlay
                        Item {
                            id: focusViewerBtn
                            Layout.preferredWidth: 24
                            Layout.preferredHeight: 24
                            activeFocusOnTab: true
                            Accessible.role: Accessible.Button
                            Accessible.name: qsTr("Open in focused viewer")
                            Accessible.onPressAction: {
                                videoPlayer.pause()
                                viewer.openMedia(root.fileUrl, "", root.fileName, true)
                            }

                            property bool pressed: false

                            Rectangle {
                                anchors.fill: parent
                                radius: 6
                                color: "transparent"
                                border.color: focusViewerBtn.activeFocus ? Qt.rgba(1, 1, 1, 0.85) : "transparent"
                                border.width: 1.5
                            }

                            Canvas {
                                anchors.centerIn: parent
                                width: 14
                                height: 14
                                antialiasing: true
                                scale: focusViewerBtn.pressed ? 0.85 : 1.0
                                Behavior on scale {
                                    NumberAnimation { duration: 120; easing.type: Easing.OutQuad }
                                }
                                Component.onCompleted: requestPaint()
                                onPaint: {
                                    const ctx = getContext("2d")
                                    ctx.clearRect(0, 0, width, height)
                                    ctx.strokeStyle = "#ffffff"
                                    ctx.lineWidth = 1.6
                                    ctx.lineCap = "round"
                                    ctx.lineJoin = "round"
                                    // Expand diagonal arrows
                                    ctx.beginPath()
                                    ctx.moveTo(2, 6)
                                    ctx.lineTo(2, 2)
                                    ctx.lineTo(6, 2)
                                    ctx.moveTo(2, 2)
                                    ctx.lineTo(5.8, 5.8)

                                    ctx.moveTo(12, 8)
                                    ctx.lineTo(12, 12)
                                    ctx.lineTo(8, 12)
                                    ctx.moveTo(12, 12)
                                    ctx.lineTo(8.2, 8.2)
                                    ctx.stroke()
                                }
                            }

                            MouseArea {
                                anchors.fill: parent
                                cursorShape: Qt.PointingHandCursor
                                onPressed: focusViewerBtn.pressed = true
                                onReleased: {
                                    const inside = containsMouse
                                    focusViewerBtn.pressed = false
                                    if (inside) {
                                        videoPlayer.pause()
                                        viewer.openMedia(root.fileUrl, "", root.fileName, true)
                                    }
                                }
                                onCanceled: focusViewerBtn.pressed = false
                            }
                        }
                    }
                }
            }

            BusyIndicator {
                anchors.centerIn: parent
                running: (videoPlayer.mediaStatus === MediaPlayer.LoadingMedia
                          || videoPlayer.mediaStatus === MediaPlayer.BufferingMedia)
                         && videoPlayer.error === MediaPlayer.NoError
                visible: running
            }

            Label {
                anchors.centerIn: parent
                width: Math.min(parent.width - 48, 440)
                horizontalAlignment: Text.AlignHCenter
                wrapMode: Text.WordWrap
                visible: videoPlayer.error !== MediaPlayer.NoError
                text: root.videoErrorMessage.length > 0
                      ? qsTr("Unable to play video: %1").arg(root.videoErrorMessage)
                      : qsTr("Unable to play video.")
                color: Qt.alpha(root.palette.windowText, 0.7)
            }
        }

        Label {
            Layout.fillWidth: true
            visible: root.fileName.length > 0
            horizontalAlignment: Text.AlignHCenter
            elide: Text.ElideRight
            text: root.fileName
            textFormat: Text.PlainText
            color: Qt.alpha(root.palette.windowText, 0.7)
        }
    }

    Item {
        id: viewer
        z: 1
        anchors.fill: parent
        readonly property bool opened: viewerLoader.item?.opened ?? false
        readonly property real topBlurOpacity: viewerLoader.item?.topBlurOpacity ?? 1
        visible: viewerLoader.item?.visible ?? false

        function ensureLoaded() {
            if (!viewerLoader.active)
                viewerLoader.active = true
            return viewerLoader.item
        }
        function openMedia(url, alt, name, isVideo) {
            ensureLoaded()?.openMedia(url, alt, name, isVideo)
        }
        function openMediaSequence(items, index) {
            ensureLoaded()?.openMediaSequence(items, index)
        }
        function close() {
            viewerLoader.item?.close()
        }
        function focusViewer() {
            viewerLoader.item?.focusViewer()
        }

        Loader {
            id: viewerLoader
            anchors.fill: parent
            active: false
            sourceComponent: MediaViewer {
                anchors.fill: parent
                topInset: root.topInset
                leftInset: root.leftInset
                rightInset: root.rightInset
                activeTab: root.isCurrentTab
                inputBlocked: root.windowModalBlocked
            }
        }
    }
}
