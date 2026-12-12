import QtQuick
import Notes.Editor

// Empty title bar space in a window whose content is drawn under the title bar:
// dragging it moves the window and double-clicking it zooms or minimizes, like
// the native title bar. Place it beneath the buttons and tabs it sits behind.
MouseArea {
    id: area

    // The window's WindowTitleBar, which performs the double-click action.
    property WindowTitleBar titleBar: null
    property point pressPosition
    property bool moving: false

    acceptedButtons: Qt.LeftButton
    // Keep an enclosing Flickable from taking the drag.
    preventStealing: true

    onPressed: mouse => {
        pressPosition = Qt.point(mouse.x, mouse.y);
        moving = false;
    }
    onPositionChanged: mouse => {
        if (!pressed || moving)
            return;
        if (Math.abs(mouse.x - pressPosition.x) + Math.abs(mouse.y - pressPosition.y) < 3)
            return;
        // AppKit tracks the rest of the drag itself.
        moving = true;
        Window.window?.startSystemMove();
    }
    onReleased: moving = false
    onCanceled: moving = false
    onDoubleClicked: titleBar?.performDoubleClickAction()
}
