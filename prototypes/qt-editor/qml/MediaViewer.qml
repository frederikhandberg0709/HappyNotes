import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtMultimedia
import Notes.Editor

Popup {
    id: root

    property string mediaUrl: ""
    property string altText: ""
    property string fileName: ""
    property bool isVideo: false

    // Video playback & control bar state (mirrors AppKit MediaFocusView + CustomVideoControlsView).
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
    readonly property bool showVideoControls:
        root.isVideo && root.opened && videoPlayer.error === MediaPlayer.NoError
        && (videoFrameHover.hovered || controlsBarHover.hovered
            || isScrubbing || isDraggingVolume || controlsHaveFocus || touchControlsVisible)

    signal viewerClosed()

    parent: Overlay.overlay
    x: 0
    y: 0
    width: parent ? parent.width : 820
    height: parent ? parent.height : 480
    padding: 0
    modal: true
    focus: true
    dim: false
    closePolicy: Popup.CloseOnEscape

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
        if (!root.isVideo || !root.opened || videoPlayer.error !== MediaPlayer.NoError)
            return
        if (root.isPlaying) {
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
        if (!root.isVideo || videoPlayer.duration <= 0)
            return
        const next = Math.max(0, Math.min(videoPlayer.duration, videoPlayer.position + deltaMs))
        videoPlayer.position = Math.round(next)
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
        isScrubbing = false
        wasPlayingBeforeScrub = false
        scrubPositionMs = 0
        isDraggingVolume = false
        touchControlsVisible = false
        videoErrorMessage = ""
    }

    function openMedia(url, alt, name, video) {
        releaseVideoPlayback()
        mediaUrl = url || ""
        altText = alt || ""
        fileName = name || ""
        isVideo = !!video
        open()
        if (isVideo) {
            refreshPoster()
            videoAudio.muted = false
            videoAudio.volume = savedVolume > 0 ? savedVolume : 1.0
            videoPlayer.source = mediaUrl
            videoPlayer.play()
            playPauseBtn.forceActiveFocus()
        } else {
            closeButton.forceActiveFocus()
        }
    }

    onClosed: {
        releaseVideoPlayback()
        mediaUrl = ""
        altText = ""
        fileName = ""
        isVideo = false
        viewerClosed()
    }

    Component.onDestruction: releaseVideoPlayback()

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
        muted: false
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

    background: Rectangle {
        color: Qt.rgba(0, 0, 0, 0.86)

        MouseArea {
            anchors.fill: parent
            onClicked: root.close()
        }
    }

    contentItem: Item {
        id: viewerContent
        anchors.fill: parent
        focus: true

        Keys.onEscapePressed: root.close()
        Keys.onSpacePressed: function(event) {
            if (root.isVideo) {
                root.togglePlayPause()
                event.accepted = true
            }
        }

        // Image mode
        Image {
            id: fullImage
            visible: !root.isVideo
            anchors.fill: parent
            anchors.topMargin: 52
            anchors.bottomMargin: captionFooter.visible ? 56 : 24
            anchors.leftMargin: 24
            anchors.rightMargin: 24
            source: (root.opened && !root.isVideo) ? root.mediaUrl : ""
            autoTransform: true
            asynchronous: true
            cache: false
            fillMode: Image.PreserveAspectFit
            smooth: true
            mipmap: true
            Accessible.role: Accessible.Graphic
            Accessible.name: root.altText.length > 0 ? root.altText : root.fileName

            MouseArea {
                anchors.centerIn: parent
                width: fullImage.paintedWidth
                height: fullImage.paintedHeight
                // Consume clicks directly on the image so only backdrop clicks dismiss.
                onClicked: function(mouse) { mouse.accepted = true }
            }
        }

        BusyIndicator {
            anchors.centerIn: fullImage
            running: root.opened && !root.isVideo && fullImage.status === Image.Loading
            visible: running
        }

        Label {
            anchors.centerIn: fullImage
            visible: root.opened && !root.isVideo && fullImage.status === Image.Error
            text: qsTr("Unable to display image.")
            color: "#ffffff"
        }

        // Video mode
        Item {
            id: videoStage
            visible: root.isVideo
            anchors.fill: parent
            anchors.topMargin: 52
            anchors.bottomMargin: captionFooter.visible ? 56 : 24
            anchors.leftMargin: 24
            anchors.rightMargin: 24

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

            // Bounds of the actual painted video pixels (falls back to poster aspect while loading/ended).
            Item {
                id: videoFrameOverlay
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

                // Consume clicks on the video frame (preventing backdrop dismiss) and toggle touch controls.
                MouseArea {
                    anchors.fill: parent
                    onClicked: function(mouse) {
                        mouse.accepted = true
                        if (mouse.source !== Qt.MouseEventNotSynthesized)
                            root.touchControlsVisible = !root.touchControlsVisible
                    }
                }

                HoverHandler {
                    id: videoFrameHover
                    enabled: root.isVideo && root.opened
                }

                // Floating frosted-dark control pill matching AppKit CustomVideoControlsView
                // with 250 ms ease-in-out hover fade.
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
                        enabled: root.isVideo && root.opened
                    }

                    // Consume clicks on the bar itself so they never fall through.
                    MouseArea {
                        anchors.fill: parent
                        onPressed: function(mouse) { mouse.accepted = true }
                    }

                    RowLayout {
                        anchors.fill: parent
                        anchors.leftMargin: 12
                        anchors.rightMargin: 12
                        spacing: 12

                        // Play / Pause toggle button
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
                            Keys.onEnterPressed: function(event) {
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
                                id: playPauseGlyph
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
                                onReleased: function(mouse) {
                                    const inside = containsMouse
                                    playPauseBtn.pressed = false
                                    if (inside)
                                        root.togglePlayPause()
                                }
                                onCanceled: playPauseBtn.pressed = false
                            }
                        }

                        // Compact current / duration time readout
                        Label {
                            Layout.alignment: Qt.AlignVCenter
                            text: root.formatTime(root.effectivePositionMs)
                                  + " / " + root.formatTime(root.effectiveDurationMs)
                            color: Qt.rgba(1, 1, 1, 0.86)
                            font.pixelSize: 12
                            font.family: "monospace"
                            visible: controlsBar.width >= 310
                        }

                        // Capsule video scrubber (AppKit VideoScrubber parity)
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

                        // Volume mute toggle + capsule slider (AppKit VideoVolumeControl parity)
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
                                Keys.onReturnPressed: function(event) {
                                    root.toggleMute()
                                    event.accepted = true
                                }
                                Keys.onEnterPressed: function(event) {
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

                                        // Speaker body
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
                                            // Slash / cross for muted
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
                                Keys.onDownPressed: function(event) {
                                    root.setVolumeLevel(root.effectiveVolume - 0.1)
                                    event.accepted = true
                                }
                                Keys.onRightPressed: function(event) {
                                    root.setVolumeLevel(root.effectiveVolume + 0.1)
                                    event.accepted = true
                                }
                                Keys.onUpPressed: function(event) {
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
                    }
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

        Button {
            id: closeButton
            anchors.top: parent.top
            anchors.right: parent.right
            anchors.margins: 16
            text: qsTr("Close")
            activeFocusOnTab: true
            Accessible.name: root.isVideo ? qsTr("Close video viewer") : qsTr("Close image viewer")
            onClicked: root.close()
        }

        Label {
            id: captionFooter
            readonly property string labelText: root.altText.length > 0 ? root.altText : root.fileName
            visible: labelText.length > 0
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            anchors.margins: 18
            horizontalAlignment: Text.AlignHCenter
            elide: Text.ElideRight
            maximumLineCount: 1
            color: "#e6e6e6"
            text: labelText
        }
    }
}
