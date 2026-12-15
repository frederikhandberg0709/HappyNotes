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

    readonly property alias isScrubbing: videoControls.scrubbing
    readonly property alias isDraggingVolume: videoControls.draggingVolume
    property bool touchControlsVisible: false
    property string videoErrorMessage: ""
    property int posterGeneration: 0
    property string posterCacheKey: ""
    property real posterAspectRatio: 16.0 / 9.0
    property int posterRevision: 0

    readonly property bool isPlaying: videoPlayer.playbackState === MediaPlayer.PlayingState
    readonly property bool playerHovered: videoFrameHover.hovered || videoControls.hovered
    readonly property bool showVideoControls:
        videoPlayer.error === MediaPlayer.NoError
        && (videoFrameHover.moving || videoControls.hovered || isScrubbing || isDraggingVolume || videoControls.hasFocus
            || touchControlsVisible || !isPlaying)

    // Keyboard focus keeps the controls up until the pointer leaves the player.
    onPlayerHoveredChanged: {
        if (!playerHovered && isCurrentTab && !modalBlocked && videoControls.hasFocus)
            forceActiveFocus()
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
        if (!isCurrentTab) {
            videoPlayer.pause()
            videoControls.cancelInteraction()
        } else {
            Qt.callLater(centerPlayCanvas.requestPaint)
        }
    }

    onModalBlockedChanged: {
        if (modalBlocked) {
            videoPlayer.pause()
            videoControls.cancelInteraction()
        }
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
                 && !videoControls.buttonHasFocus
        onActivated: videoControls.togglePlayPause()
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
        anchors.leftMargin: root.leftInset + 20
        anchors.rightMargin: root.rightInset + 20
        anchors.topMargin: root.topInset + 28
        anchors.bottomMargin: 20
        spacing: 12

        Item {
            id: videoStage
            Layout.fillWidth: true
            Layout.fillHeight: true

            Item {
                id: videoPixels
                anchors.fill: parent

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
            }

            Item {
                id: videoFrameOverlay
                // Qt's VideoOutput reports full item bounds in contentRect even when no frame
                // is painted yet; sourceRect is only non-empty while a real video frame is active.
                readonly property bool hasRenderedFrame:
                    videoOutput.sourceRect.width > 1 && videoOutput.sourceRect.height > 1
                    && videoOutput.contentRect.width > 1 && videoOutput.contentRect.height > 1
                // contentRect can stay stale after the first frame, so fit the frame's own size.
                readonly property real aspect: hasRenderedFrame && videoOutput.implicitHeight > 0
                    ? videoOutput.implicitWidth / videoOutput.implicitHeight
                    : root.posterAspectRatio > 0 ? root.posterAspectRatio : 16.0 / 9.0

                anchors.centerIn: parent
                width: Math.max(0, Math.min(videoStage.width, videoStage.height * aspect))
                height: width / aspect

                MouseArea {
                    anchors.fill: parent
                    onClicked: function(mouse) {
                        if (mouse.source !== Qt.MouseEventNotSynthesized)
                            root.touchControlsVisible = !root.touchControlsVisible
                        else
                            videoControls.togglePlayPause()
                    }
                }

                PointerActivity {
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
                    expandable: true
                    onExpandRequested: {
                        videoPlayer.pause()
                        viewer.openMedia(root.fileUrl, "", root.fileName, true)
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
        visible: opened && root.isCurrentTab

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
                backdropHost: root
                topInset: root.topInset
                leftInset: root.leftInset
                rightInset: root.rightInset
                activeTab: root.isCurrentTab
                inputBlocked: root.windowModalBlocked
            }
        }
    }
}
