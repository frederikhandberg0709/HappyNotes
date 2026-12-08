import QtQuick

// Tells whether the pointer moved recently, to hide controls over media while it rests.
HoverHandler {
    id: root

    readonly property bool moving: hovered && moved
    property bool moved: false
    property point lastPosition: Qt.point(-1, -1)
    readonly property Timer restTimer: Timer {
        interval: 1200
        onTriggered: root.moved = false
    }

    // The pointer can rest anywhere when the media appears. Wait until it moves from there.
    function reset() {
        restTimer.stop()
        moved = false
        lastPosition = Qt.point(-1, -1)
    }

    onPointChanged: {
        // Content that moves under a resting pointer also sends hover events.
        const position = point.scenePosition
        if (!hovered || (position.x === lastPosition.x && position.y === lastPosition.y))
            return
        moved = lastPosition.x >= 0
        lastPosition = position
        restTimer.restart()
    }
}
