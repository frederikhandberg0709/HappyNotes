import QtQuick

MouseArea {
    id: root

    required property bool modifierHeld
    required property var linkAt
    property int layoutVersion: 0
    property var tooltipHost: null
    property string tooltipKey: "button:editor-link"
    property bool tooltipsEnabled: true
    property string tooltipText: qsTr("Open link")
    // Whether hovering a "media:" target shows the tooltip (callers with a thumbnail preview opt out).
    property bool mediaTooltips: false
    signal activated(string url)

    readonly property string hoveredLink: (enabled && modifierHeld && containsMouse && layoutVersion >= 0)
                                          ? (linkAt(mouseX, mouseY) || "")
                                          : ""

    visible: enabled
    hoverEnabled: true
    acceptedButtons: Qt.LeftButton
    cursorShape: hoveredLink ? Qt.PointingHandCursor : Qt.IBeamCursor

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

    Item {
        id: linkTooltipAnchor
        x: root.mouseX
        y: root.mouseY
        width: 1
        height: 20
        visible: false
    }

    ButtonTooltip {
        id: linkTooltip
        anchorItem: linkTooltipAnchor
        hoverHost: root.tooltipHost
        hoverSource: "editor"
        hoverKey: root.tooltipKey
        hovered: root.tooltipsEnabled && !!root.tooltipHost
                 && root.hoveredLink !== ""
                 && (root.mediaTooltips || !root.hoveredLink.startsWith("media:"))
                 && !root.pressed
        text: root.tooltipText
    }
}
