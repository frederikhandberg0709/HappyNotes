import QtQuick
import QtQuick.Controls.Basic as Basic
import QtQuick.Controls.impl as ControlsImpl
import QtQuick.Effects
import QtQuick.Layouts
import QtMultimedia

// Floating playback bar shared by the video tab and the focused media viewer.
Item {
    id: root

    required property MediaPlayer player
    required property AudioOutput audio

    property bool shown: true
    property bool expandable: false
    // Leave Left and Right to the parent, e.g. to switch between media.
    property bool horizontalKeysEnabled: true
    // Video pixels to frost behind the bar, and the bar's position within them.
    property Item backdropSource: null
    property point backdropOrigin: Qt.point(0, 0)

    property real savedVolume: 1.0
    property bool resumeAfterScrub: false
    property real scrubMs: 0
    property bool seekPending: false
    // Advances between the player's coarse position reports.
    property real clockMs: 0

    readonly property alias scrubbing: timeline.dragging
    readonly property alias draggingVolume: volumeSlider.dragging
    readonly property alias hovered: barHover.hovered
    readonly property bool buttonHasFocus: playButton.activeFocus || muteButton.activeFocus
        || expandButton.activeFocus
    property bool revealingForFocus: false
    readonly property bool hasFocus: revealingForFocus || buttonHasFocus || timeline.activeFocus || volumeSlider.activeFocus
    readonly property bool playing: player.playbackState === MediaPlayer.PlayingState
    // Scrubbing pauses the player temporarily.
    readonly property bool playbackIntended: playing || resumeAfterScrub
    readonly property real durationMs: Math.max(0, player.duration)
    readonly property real positionMs: scrubbing ? scrubMs : player.position
    readonly property real effectiveVolume: audio.muted ? 0.0 : audio.volume
    readonly property bool blurAvailable: backdropSource !== null
        && GraphicsInfo.api !== GraphicsInfo.Software

    signal expandRequested()

    implicitWidth: 560
    implicitHeight: 44
    opacity: shown ? 1 : 0

    Behavior on opacity {
        NumberAnimation { duration: 250; easing.type: Easing.InOutQuad }
    }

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
        if (player.error !== MediaPlayer.NoError)
            return
        if (playing) {
            player.pause()
        } else {
            if (player.duration > 0 && player.position >= player.duration - 50)
                player.position = 0
            player.play()
        }
    }

    function toggleMute() {
        if (audio.muted || audio.volume <= 0.001) {
            audio.muted = false
            audio.volume = Math.max(0.05, savedVolume)
        } else {
            savedVolume = audio.volume
            audio.muted = true
        }
    }

    function setVolumeLevel(level) {
        const clamped = Math.max(0.0, Math.min(1.0, level))
        audio.volume = clamped
        audio.muted = clamped <= 0.001
        if (!audio.muted)
            savedVolume = clamped
    }

    function seekRelative(deltaMs) {
        if (durationMs > 0)
            player.position = Math.round(Math.max(0, Math.min(durationMs, player.position + deltaMs)))
    }

    function scrubTo(fraction) {
        scrubMs = fraction * durationMs
        // Give the decoder time to show a frame between seeks.
        seekPending = seekThrottle.running
        if (!seekPending) {
            player.position = Math.round(scrubMs)
            seekThrottle.start()
        }
    }

    function finishScrub() {
        seekThrottle.stop()
        player.position = Math.round(scrubMs)
        clockMs = scrubMs
        if (resumeAfterScrub)
            player.play()
        resumeAfterScrub = false
    }

    function cancelInteraction() {
        seekThrottle.stop()
        timeline.dragging = false
        volumeSlider.dragging = false
        resumeAfterScrub = false
        clockMs = player.position
    }

    onPlayingChanged: clockMs = player.position

    Connections {
        target: root.player
        function onPositionChanged() {
            root.clockMs = root.player.position
        }
        function onSourceChanged() {
            root.clockMs = root.player.position
            timeline.snap()
        }
    }

    Timer {
        id: seekThrottle
        interval: 60
        onTriggered: {
            if (!root.seekPending)
                return
            root.seekPending = false
            root.player.position = Math.round(root.scrubMs)
            restart()
        }
    }

    FrameAnimation {
        running: surface.visible && root.playing
        // Stay close to the last report in case playback stalls.
        onTriggered: root.clockMs = Math.min(
            root.clockMs + frameTime * 1000 * root.player.playbackRate,
            root.player.position + 400, root.durationMs)
    }

    component Glyph: ControlsImpl.ColorImage {
        property string icon
        property bool active: true
        property real inactiveScale: 1

        anchors.centerIn: parent
        width: 18
        height: 18
        sourceSize.width: Math.ceil(width * Screen.devicePixelRatio)
        sourceSize.height: Math.ceil(height * Screen.devicePixelRatio)
        source: "qrc:/qt/qml/Notes/Editor/assets/lucide/" + icon + ".svg"
        color: "white"
        opacity: active ? 1 : 0
        scale: active ? 1 : inactiveScale

        Behavior on opacity {
            NumberAnimation { duration: 140; easing.type: Easing.OutCubic }
        }
        Behavior on scale {
            NumberAnimation { duration: 200; easing.type: Easing.OutBack }
        }
    }

    component VolumeLayer: ControlsImpl.ColorImage {
        id: volumeLayer

        property string icon
        // 0 is hidden, 1 is fully shown.
        property real amount: 1
        property real hiddenScale: 1
        // Scaling origin in the 28 x 24 icon grid.
        property real originX: 12

        anchors.fill: parent
        sourceSize.width: Math.ceil(width * Screen.devicePixelRatio)
        sourceSize.height: Math.ceil(height * Screen.devicePixelRatio)
        source: "qrc:/qt/qml/Notes/Editor/assets/volume/" + icon + ".svg"
        color: "white"
        opacity: Math.max(0, Math.min(1, amount))
        transform: Scale {
            origin.x: volumeLayer.width * volumeLayer.originX / 28
            origin.y: volumeLayer.height / 2
            xScale: volumeLayer.hiddenScale + (1 - volumeLayer.hiddenScale) * volumeLayer.opacity
            yScale: xScale
        }
    }

    // The speaker stays still while the waves ripple out of it one by one.
    component VolumeGlyph: Item {
        id: volumeGlyph

        property int waves: 0
        property real level: waves

        anchors.centerIn: parent
        width: 21
        height: 18

        Behavior on level {
            NumberAnimation { duration: 240; easing.type: Easing.OutCubic }
        }

        VolumeLayer { icon: "speaker" }
        VolumeLayer { icon: "mute"; amount: 1 - volumeGlyph.level; hiddenScale: 0.5; originX: 19 }
        Repeater {
            model: 3
            VolumeLayer {
                required property int index
                icon: "wave-" + (index + 1)
                amount: volumeGlyph.level - index
                hiddenScale: 0.8
            }
        }
    }

    component IconButton: Basic.AbstractButton {
        id: button

        implicitWidth: 30
        implicitHeight: 30
        padding: 0
        focusPolicy: Qt.TabFocus
        hoverEnabled: true
        scale: down ? 0.88 : 1

        Behavior on scale {
            NumberAnimation { duration: 140; easing.type: Easing.OutCubic }
        }

        Keys.onPressed: function(event) {
            if (event.key !== Qt.Key_Space && event.key !== Qt.Key_Return && event.key !== Qt.Key_Enter)
                return
            event.accepted = true
            if (!event.isAutoRepeat)
                click()
        }

        HoverHandler { cursorShape: Qt.PointingHandCursor }

        background: Rectangle {
            radius: height / 2
            color: Qt.rgba(1, 1, 1, button.down ? 0.22 : button.hovered ? 0.14 : 0)
            border.width: button.visualFocus ? 1.5 : 0
            border.color: Qt.rgba(1, 1, 1, 0.85)

            Behavior on color {
                ColorAnimation { duration: 140; easing.type: Easing.OutCubic }
            }
        }
    }

    component TrackSlider: Item {
        id: slider

        property real value: 0
        property real displayedValue: 0
        property bool dragging: false
        property bool followsPointer: false
        readonly property real minimumValue: 0
        readonly property real maximumValue: 1
        readonly property bool hovered: sliderHover.hovered
        readonly property bool emphasized: hovered || dragging || activeFocus
        property real pointerX: 0
        readonly property real pointerValue: valueAt(pointerX)
        readonly property alias trackX: track.x
        readonly property alias trackWidth: track.width

        signal dragStarted()
        signal moved(real value)
        signal dragFinished()
        signal stepped(int direction)

        function valueAt(x) {
            return track.width > 0 ? Math.max(0, Math.min(1, (x - track.x) / track.width)) : 0
        }

        function snap() {
            displayedValue = value
        }

        onVisibleChanged: snap()

        implicitHeight: 30
        activeFocusOnTab: true
        Accessible.role: Accessible.Slider
        Accessible.focusable: true
        Accessible.onIncreaseAction: stepped(1)
        Accessible.onDecreaseAction: stepped(-1)

        Keys.onLeftPressed: function(event) {
            event.accepted = root.horizontalKeysEnabled
            if (event.accepted)
                stepped(-1)
        }
        Keys.onRightPressed: function(event) {
            event.accepted = root.horizontalKeysEnabled
            if (event.accepted)
                stepped(1)
        }

        onDraggingChanged: followsPointer = false

        // Ease toward the value every frame, so a moving target never restarts the motion.
        // Seeking can stall a frame, so cap the step to keep the glide visible.
        FrameAnimation {
            running: slider.visible && slider.displayedValue !== slider.value
            onTriggered: {
                // Glide after a click, and keep up with the pointer during a drag.
                const timeConstant = slider.followsPointer ? 0.035 : 0.075
                const next = slider.displayedValue + (slider.value - slider.displayedValue)
                    * (1 - Math.exp(-Math.min(frameTime, 0.034) / timeConstant))
                slider.displayedValue = Math.abs(slider.value - next) * track.width < 0.1
                    ? slider.value : next
            }
        }

        Rectangle {
            id: track
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.leftMargin: 6
            anchors.rightMargin: 6
            anchors.verticalCenter: parent.verticalCenter
            height: slider.emphasized ? 6 : 4
            radius: height / 2
            color: Qt.rgba(1, 1, 1, slider.emphasized ? 0.32 : 0.24)

            Behavior on height {
                NumberAnimation { duration: 160; easing.type: Easing.OutCubic }
            }
            Behavior on color {
                ColorAnimation { duration: 160; easing.type: Easing.OutCubic }
            }

            Rectangle {
                width: parent.width * slider.displayedValue
                height: parent.height
                radius: height / 2
                color: "white"
            }

            Rectangle {
                anchors.centerIn: knob
                width: 22
                height: 22
                radius: 11
                color: Qt.rgba(1, 1, 1, 0.24)
                scale: slider.dragging || slider.activeFocus ? 1 : 0.4
                opacity: slider.dragging || slider.activeFocus ? 1 : 0

                Behavior on scale {
                    NumberAnimation { duration: 180; easing.type: Easing.OutCubic }
                }
                Behavior on opacity {
                    NumberAnimation { duration: 180; easing.type: Easing.OutCubic }
                }
            }

            Rectangle {
                id: knob
                x: parent.width * slider.displayedValue - width / 2
                anchors.verticalCenter: parent.verticalCenter
                width: 12
                height: 12
                radius: 6
                color: "white"
                scale: slider.emphasized ? 1 : 0

                Behavior on scale {
                    NumberAnimation { duration: 180; easing.type: Easing.OutCubic }
                }
            }
        }

        HoverHandler {
            id: sliderHover
            cursorShape: Qt.PointingHandCursor
            onPointChanged: {
                if (hovered && !slider.dragging)
                    slider.pointerX = point.position.x
            }
        }

        MouseArea {
            anchors.fill: parent
            preventStealing: true

            onPressed: function(mouse) {
                slider.dragging = true
                slider.pointerX = mouse.x
                slider.dragStarted()
                slider.moved(slider.valueAt(mouse.x))
            }
            onPositionChanged: function(mouse) {
                if (!slider.dragging)
                    return
                slider.followsPointer = true
                slider.pointerX = mouse.x
                slider.moved(slider.valueAt(mouse.x))
            }
            onReleased: finish()
            onCanceled: finish()

            function finish() {
                if (!slider.dragging)
                    return
                slider.dragFinished()
                slider.dragging = false
            }
        }
    }

    component TimeLabel: Basic.Label {
        color: Qt.rgba(1, 1, 1, 0.9)
        font.pixelSize: 12
        font.weight: Font.Medium
        font.features: { "tnum": 1 }
        textFormat: Text.PlainText
    }

    // Tabbing to the hidden bar reveals it.
    Item {
        // Qt ignores the change to false while this item still has focus.
        activeFocusOnTab: !root.shown || root.revealingForFocus
        Accessible.ignored: true
        onActiveFocusChanged: {
            if (!activeFocus)
                return
            root.revealingForFocus = true
            playButton.forceActiveFocus(Qt.TabFocusReason)
            root.revealingForFocus = false
        }
    }

    Item {
        id: surface
        anchors.fill: parent
        visible: root.shown || root.opacity > 0.005
        enabled: root.shown

        readonly property real cornerRadius: height / 2
        readonly property real blurPadding: 16

        transform: Translate { y: 6 * (1 - root.opacity) }

        ShaderEffectSource {
            id: backdrop
            anchors.fill: mask
            visible: false
            sourceItem: root.blurAvailable && surface.visible ? root.backdropSource : null
            // Include pixels beyond the rounded mask so blur can sample across its edges.
            sourceRect: Qt.rect(root.backdropOrigin.x - surface.blurPadding,
                                root.backdropOrigin.y - surface.blurPadding,
                                surface.width + 2 * surface.blurPadding,
                                surface.height + 2 * surface.blurPadding)
        }

        Item {
            id: mask
            anchors.fill: parent
            anchors.margins: -surface.blurPadding
            visible: false
            layer.enabled: root.blurAvailable

            Rectangle {
                anchors.fill: parent
                anchors.margins: surface.blurPadding
                radius: surface.cornerRadius
            }
        }

        MultiEffect {
            anchors.fill: mask
            visible: root.blurAvailable
            source: backdrop
            autoPaddingEnabled: false
            blurEnabled: true
            blur: 1
            blurMax: 24
            maskEnabled: true
            maskSource: mask
        }

        Rectangle {
            anchors.fill: parent
            radius: surface.cornerRadius
            color: Qt.rgba(0.10, 0.10, 0.12, root.blurAvailable ? 0.62 : 0.85)
            border.color: Qt.rgba(1, 1, 1, 0.18)
        }

        HoverHandler { id: barHover }

        // Keep clicks on the bar from reaching the video.
        MouseArea { anchors.fill: parent }

        RowLayout {
            anchors.fill: parent
            anchors.leftMargin: 7
            anchors.rightMargin: root.expandable ? 7 : 12
            spacing: 6

            IconButton {
                id: playButton
                Accessible.name: root.playbackIntended ? qsTr("Pause video") : qsTr("Play video")
                onClicked: root.togglePlayPause()
                contentItem: Item {
                    Glyph { icon: "play"; active: !root.playbackIntended; inactiveScale: 0.5 }
                    Glyph { icon: "pause"; active: root.playbackIntended; inactiveScale: 0.5 }
                }
            }

            TimeLabel {
                // Keep the timeline still when the elapsed time gains a digit.
                Layout.preferredWidth: Math.max(implicitWidth, durationLabel.implicitWidth)
                visible: root.width >= 330
                horizontalAlignment: Text.AlignRight
                text: root.formatTime(root.positionMs)
            }

            TrackSlider {
                id: timeline
                Layout.fillWidth: true
                Layout.minimumWidth: 60
                enabled: root.durationMs > 0
                value: root.durationMs > 0
                    ? Math.max(0, Math.min(1, (dragging ? root.scrubMs : root.clockMs) / root.durationMs)) : 0
                Accessible.name: qsTr("Video timeline")

                onDragStarted: {
                    root.resumeAfterScrub = root.playing
                    root.player.pause()
                }
                onMoved: value => root.scrubTo(value)
                onDragFinished: root.finishScrub()
                onStepped: direction => root.seekRelative(direction * 5000)

                Rectangle {
                    readonly property bool active: (timeline.hovered || timeline.dragging) && root.durationMs > 0

                    x: Math.max(0, Math.min(timeline.width - width,
                        timeline.trackX + timeline.pointerValue * timeline.trackWidth - width / 2))
                    y: active ? -height - 12 : -height - 8
                    width: hoverTime.implicitWidth + 16
                    height: 24
                    radius: 12
                    color: Qt.rgba(0.10, 0.10, 0.12, 0.88)
                    border.color: Qt.rgba(1, 1, 1, 0.18)
                    opacity: active ? 1 : 0

                    Behavior on opacity {
                        NumberAnimation { duration: 140; easing.type: Easing.OutCubic }
                    }
                    Behavior on y {
                        NumberAnimation { duration: 140; easing.type: Easing.OutCubic }
                    }

                    TimeLabel {
                        id: hoverTime
                        anchors.centerIn: parent
                        text: root.formatTime(timeline.pointerValue * root.durationMs)
                    }
                }
            }

            TimeLabel {
                id: durationLabel
                visible: root.width >= 330
                color: Qt.rgba(1, 1, 1, 0.6)
                text: root.formatTime(root.durationMs)
            }

            IconButton {
                id: muteButton
                readonly property bool silent: root.effectiveVolume <= 0.001
                Accessible.name: silent ? qsTr("Unmute") : qsTr("Mute")
                onClicked: root.toggleMute()
                contentItem: Item {
                    VolumeGlyph {
                        waves: muteButton.silent ? 0 : Math.min(3, 1 + Math.floor(root.effectiveVolume * 3))
                    }
                }
            }

            TrackSlider {
                id: volumeSlider
                Layout.preferredWidth: 72
                visible: root.width >= 270
                value: root.effectiveVolume
                Accessible.name: qsTr("Volume")

                Keys.onUpPressed: stepped(1)
                Keys.onDownPressed: stepped(-1)
                onMoved: value => root.setVolumeLevel(value)
                onStepped: direction => root.setVolumeLevel(root.effectiveVolume + direction * 0.1)
            }

            IconButton {
                id: expandButton
                visible: root.expandable
                Accessible.name: qsTr("Open in focused viewer")
                onClicked: root.expandRequested()
                contentItem: Item {
                    Glyph { icon: "maximize-2"; width: 16; height: 16 }
                }
            }
        }
    }
}
