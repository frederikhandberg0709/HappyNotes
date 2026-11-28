import QtQuick
import QtQuick.Templates as T

T.ScrollBar {
    id: control

    property int hideDelayMs: 750
    property bool revealed: false
    property bool ready: false
    property real lastSize: size
    property real lastPosition: position

    readonly property bool scrollable: policy !== T.ScrollBar.AlwaysOff && size < 1.0
    readonly property bool alwaysVisible: policy === T.ScrollBar.AlwaysOn
    readonly property bool shown: alwaysVisible || (scrollable && revealed)
    readonly property bool expanded: shown && (hovered || pressed)
    readonly property bool verticalOrientation: orientation === Qt.Vertical
    readonly property bool highContrast: {
        const a11y = Qt.styleHints ? Qt.styleHints["accessibility"] : null
        return Boolean(a11y && a11y.contrastPreference === Qt.HighContrast)
    }

    z: 10
    implicitWidth: verticalOrientation ? 14 : 0
    implicitHeight: verticalOrientation ? 0 : 14

    leftPadding: 3
    rightPadding: 3
    topPadding: 3
    bottomPadding: 3

    visible: alwaysVisible || scrollable
    interactive: shown
    hoverEnabled: shown
    minimumSize: verticalOrientation
        ? (availableHeight > 0 ? Math.min(1.0, 28 / availableHeight) : 0.1)
        : (availableWidth > 0 ? Math.min(1.0, 28 / availableWidth) : 0.1)

    function scheduleHideIfIdle() {
        if (!revealed || alwaysVisible)
            return
        if (!active && !hovered && !pressed)
            hideTimer.restart()
        else
            hideTimer.stop()
    }

    function showForScroll() {
        if (!scrollable || !visible)
            return
        revealed = true
        scheduleHideIfIdle()
    }

    Timer {
        id: hideTimer
        interval: control.hideDelayMs
        repeat: false
        onTriggered: {
            if (!control.active && !control.hovered && !control.pressed)
                control.revealed = false
        }
    }

    Component.onCompleted: {
        lastSize = size
        lastPosition = position
        Qt.callLater(function() {
            lastSize = size
            lastPosition = position
            ready = true
        })
    }

    onVisibleChanged: {
        lastSize = size
        lastPosition = position
        if (!visible) {
            hideTimer.stop()
            revealed = false
        }
    }

    onScrollableChanged: {
        if (!scrollable) {
            hideTimer.stop()
            revealed = false
        }
    }

    onActiveChanged: {
        if (active && scrollable) {
            hideTimer.stop()
            revealed = true
        } else {
            scheduleHideIfIdle()
        }
    }

    onHoveredChanged: scheduleHideIfIdle()
    onPressedChanged: scheduleHideIfIdle()

    onSizeChanged: {
        lastSize = size
        lastPosition = position
    }

    onPositionChanged: {
        const posDelta = Math.abs(position - lastPosition)
        const sizeStable = Math.abs(size - lastSize) < 0.0001
        lastPosition = position
        if (ready && visible && scrollable && sizeStable && posDelta > 0.0001)
            showForScroll()
    }

    background: Rectangle {
        id: track
        color: control.highContrast
            ? Qt.alpha(control.palette.windowText, 0.12)
            : Qt.alpha(control.palette.windowText, 0.05)
        opacity: control.expanded ? 1.0 : 0.0
        visible: opacity > 0.005

        Behavior on opacity {
            NumberAnimation {
                duration: control.expanded ? 120 : 200
                easing.type: control.expanded ? Easing.OutCubic : Easing.InOutQuad
            }
        }

        Rectangle {
            visible: control.verticalOrientation
            anchors.top: parent.top
            anchors.bottom: parent.bottom
            x: control.mirrored ? parent.width - 1 : 0
            width: 1
            color: Qt.alpha(control.palette.windowText, control.highContrast ? 0.25 : 0.08)
        }

        Rectangle {
            visible: !control.verticalOrientation
            anchors.left: parent.left
            anchors.right: parent.right
            y: 0
            height: 1
            color: Qt.alpha(control.palette.windowText, control.highContrast ? 0.25 : 0.08)
        }
    }

    contentItem: Item {
        Rectangle {
            id: thumb

            property real thickness: control.expanded ? 8 : 6
            readonly property real targetOpacity: {
                if (!control.shown)
                    return 0.0
                if (control.highContrast)
                    return control.pressed ? 0.92 : (control.hovered ? 0.84 : 0.72)
                return control.pressed ? 0.65 : (control.hovered ? 0.52 : 0.38)
            }

            x: control.verticalOrientation
                ? (control.mirrored ? 0 : parent.width - width)
                : 0
            y: control.verticalOrientation
                ? 0
                : parent.height - height
            width: control.verticalOrientation ? thickness : parent.width
            height: control.verticalOrientation ? parent.height : thickness
            radius: Math.min(width, height) / 2
            color: control.palette.windowText
            opacity: targetOpacity
            visible: opacity > 0.005

            Behavior on thickness {
                NumberAnimation {
                    duration: 120
                    easing.type: Easing.OutCubic
                }
            }

            Behavior on opacity {
                NumberAnimation {
                    duration: control.shown ? 100 : 250
                    easing.type: control.shown ? Easing.OutCubic : Easing.InOutQuad
                }
            }
        }
    }
}
