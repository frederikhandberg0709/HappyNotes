import QtQuick
import Notes.Editor

// Carries a card between its place on the canvas and the opening of a folder.
Item {
    id: root

    required property var card
    required property bool entering
    // Both ends in canvas coordinates: `door` is above the folder's front and `home` is the card's place.
    required property var door
    required property point home
    required property MediaImageStore mediaStore
    required property LinkThumbnailStore linkThumbnails
    required property var mediaFreshnessKey
    required property var noteExcerpt
    // The card's own item. Cards that look different in a folder blend into it on the canvas.
    property Item cardItem: null
    property int delay: 0
    // Stay hidden during the delay, while the folder still shows the card.
    property bool waits: false
    property point offset
    property real zoom: 1

    // 0 at the folder, 1 on the canvas.
    property real progress: entering ? 1 : 0
    property bool launched: !waits
    readonly property size homeSize: {
        const w = card.size.width
        const h = card.size.height
        const aspect = thumbnail.mediaAspect
        return aspect > 0 ? Qt.size(Math.min(w, h * aspect), Math.min(h, w / aspect)) : Qt.size(w, h)
    }

    signal launch()
    signal finished()

    function mix(from, to) {
        return from + (to - from) * progress
    }

    visible: launched
    width: mix(door.width, homeSize.width) * zoom
    height: mix(door.height, homeSize.height) * zoom
    x: offset.x + mix(door.x, home.x) * zoom - width / 2
    // Rise a little on the way, like a tossed card.
    y: offset.y + (mix(door.y, home.y) - Math.sin(Math.PI * progress)
        * Math.min(60, 0.14 * Math.hypot(home.x - door.x, home.y - door.y))) * zoom - height / 2
    rotation: mix(door.rotation, card.rotation)

    SequentialAnimation {
        running: true
        PauseAnimation { duration: root.delay }
        ScriptAction {
            script: {
                root.launched = true
                root.launch()
            }
        }
        NumberAnimation {
            target: root
            property: "progress"
            to: root.entering ? 0 : 1
            duration: 440
            easing.type: Easing.BezierSpline
            easing.bezierCurve: root.entering ? [0.32, 0.12, 0.25, 1, 1, 1] : [0.3, 0.1, 0.15, 1, 1, 1]
        }
        ScriptAction { script: root.finished() }
    }

    CanvasFolderThumbnail {
        id: thumbnail
        anchors.fill: parent
        card: root.card
        mediaStore: root.mediaStore
        linkThumbnails: root.linkThumbnails
        mediaFreshnessKey: root.mediaFreshnessKey
        noteExcerpt: root.noteExcerpt
        mediaSize: Qt.size(root.card.size.width * root.zoom, root.card.size.height * root.zoom)
        // Cards have no shadow on the canvas.
        shadowStrength: 0.55 * (1 - root.progress) + 0.45 * Math.sin(Math.PI * root.progress)
    }

    ShaderEffectSource {
        anchors.fill: parent
        visible: opacity > 0
        opacity: Math.max(0, Math.min(1, (root.progress - 0.4) / 0.5))
        sourceItem: GraphicsInfo.api !== GraphicsInfo.Software ? root.cardItem : null
        hideSource: true
    }
}
