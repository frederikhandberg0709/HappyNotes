import QtQuick

MouseArea {
    id: root

    required property bool modifierHeld
    required property var linkAt
    property int layoutVersion: 0
    signal activated(string url)

    visible: enabled
    hoverEnabled: true
    acceptedButtons: Qt.LeftButton
    cursorShape: modifierHeld && containsMouse && layoutVersion >= 0 && linkAt(mouseX, mouseY)
                 ? Qt.PointingHandCursor : Qt.IBeamCursor

    property string pressedLink: ""
    property point pressPosition

    onPressed: mouse => {
        pressedLink = mouse.modifiers === Qt.ControlModifier ? linkAt(mouse.x, mouse.y) : ""
        pressPosition = Qt.point(mouse.x, mouse.y)
        mouse.accepted = pressedLink !== ""
    }
    onPositionChanged: mouse => {
        if (pressed && Math.hypot(mouse.x - pressPosition.x, mouse.y - pressPosition.y) > drag.threshold)
            pressedLink = ""
    }
    onClicked: mouse => {
        if (pressedLink && mouse.modifiers === Qt.ControlModifier && linkAt(mouse.x, mouse.y) === pressedLink)
            activated(pressedLink)
    }
}
