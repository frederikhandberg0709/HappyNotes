import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

Item {
    id: root

    property bool darkMode: palette.window.hslLightness < 0.5
    property string heading: ""
    property string message: ""
    property bool isError: true
    property string actionLabel: ""
    property var confirmCallback: null
    property var dismissCallback: null
    property bool showing: false
    // Distance from the window's bottom edge, above the controls of the active tab.
    property real bottomOffset: 22
    // Keeps the toast from expiring while something covers it.
    property bool held: false

    readonly property bool hasAction: actionLabel.length > 0
    readonly property int autoHideMs: hasAction ? 10000 : (isError ? 5200 : 3200)

    function clearPendingAction(invokeDismiss) {
        const cb = dismissCallback
        confirmCallback = null
        dismissCallback = null
        actionLabel = ""
        if (invokeDismiss && typeof cb === "function")
            cb()
    }

    function show(nextHeading, nextMessage, error = true) {
        clearPendingAction(true)
        heading = nextHeading || ""
        message = nextMessage || ""
        isError = !!error
        showing = true
        dismissTimer.restart()
    }

    function showAction(nextHeading, nextMessage, nextActionLabel, onConfirm, onDismiss) {
        clearPendingAction(true)
        heading = nextHeading || ""
        message = nextMessage || ""
        isError = false
        actionLabel = nextActionLabel || qsTr("Download")
        confirmCallback = onConfirm || null
        dismissCallback = onDismiss || null
        showing = true
        dismissTimer.restart()
    }

    function triggerAction() {
        const cb = confirmCallback
        confirmCallback = null
        dismissCallback = null
        actionLabel = ""
        dismissTimer.stop()
        showing = false
        if (typeof cb === "function")
            cb()
    }

    function dismiss() {
        dismissTimer.stop()
        showing = false
        clearPendingAction(true)
    }

    anchors.left: parent ? parent.left : undefined
    anchors.right: parent ? parent.right : undefined
    anchors.bottom: parent ? parent.bottom : undefined
    anchors.bottomMargin: bottomOffset
    height: card.implicitHeight
    visible: card.opacity > 0.001

    Timer {
        id: dismissTimer
        interval: root.autoHideMs
        repeat: false
        onTriggered: {
            if (root.held)
                restart()
            else if (!toastHover.hovered)
                root.dismiss()
        }
    }

    Rectangle {
        id: card
        anchors.horizontalCenter: parent.horizontalCenter
        width: Math.min(Math.max(root.hasAction ? 320 : 240, contentRow.implicitWidth + 28),
                        Math.max(240, root.width - 48))
        implicitHeight: contentRow.implicitHeight + 20
        height: implicitHeight
        radius: 12
        antialiasing: true
        opacity: root.showing ? 1.0 : 0.0
        y: root.showing ? 0 : 10

        color: root.darkMode
            ? Qt.rgba(0.14, 0.145, 0.16, 0.92)
            : Qt.rgba(0.985, 0.985, 0.99, 0.95)
        border.width: 1
        border.color: root.isError
            ? Qt.alpha(root.darkMode ? "#ff6b6b" : "#d93838", toastHover.hovered ? 0.52 : 0.36)
            : Qt.alpha(palette.windowText, toastHover.hovered ? 0.24 : 0.14)

        Behavior on opacity {
            NumberAnimation { duration: 180; easing.type: Easing.OutCubic }
        }
        Behavior on y {
            NumberAnimation { duration: 200; easing.type: Easing.OutCubic }
        }

        Accessible.role: Accessible.AlertMessage
        Accessible.name: root.heading.length > 0 && root.message.length > 0
            ? (root.heading + ": " + root.message)
            : (root.heading || root.message)

        HoverHandler {
            id: toastHover
            cursorShape: root.hasAction ? Qt.ArrowCursor : Qt.PointingHandCursor
            onHoveredChanged: {
                if (!hovered && root.showing)
                    dismissTimer.restart()
            }
        }

        TapHandler {
            enabled: !root.hasAction
            onTapped: root.dismiss()
        }

        RowLayout {
            id: contentRow
            anchors.fill: parent
            anchors.leftMargin: 14
            anchors.rightMargin: 14
            anchors.topMargin: 10
            anchors.bottomMargin: 10
            spacing: 10

            Rectangle {
                Layout.alignment: Qt.AlignVCenter
                Layout.preferredWidth: 8
                Layout.preferredHeight: 8
                radius: 4
                color: root.isError
                    ? (root.darkMode ? "#ff6b6b" : "#d93838")
                    : palette.highlight
            }

            ColumnLayout {
                Layout.fillWidth: true
                Layout.alignment: Qt.AlignVCenter
                spacing: 2

                Label {
                    Layout.fillWidth: true
                    visible: text.length > 0
                    text: root.heading
                    textFormat: Text.PlainText
                    font.pixelSize: 12
                    font.weight: Font.DemiBold
                    color: palette.windowText
                    wrapMode: Text.Wrap
                    maximumLineCount: 2
                    elide: Text.ElideRight
                }

                Label {
                    Layout.fillWidth: true
                    visible: text.length > 0
                    text: root.message
                    textFormat: Text.PlainText
                    font.pixelSize: 12
                    color: Qt.alpha(palette.windowText, 0.78)
                    wrapMode: Text.Wrap
                    maximumLineCount: 2
                    elide: Text.ElideMiddle
                }
            }

            RowLayout {
                visible: root.hasAction
                Layout.alignment: Qt.AlignVCenter
                spacing: 6

                Rectangle {
                    id: actionBtn
                    Layout.preferredWidth: actionBtnLabel.implicitWidth + 20
                    Layout.preferredHeight: 28
                    radius: 8
                    antialiasing: true
                    color: actionMouse.pressed
                        ? Qt.darker(palette.highlight, 1.12)
                        : actionMouse.containsMouse
                            ? Qt.lighter(palette.highlight, 1.08)
                            : palette.highlight

                    Label {
                        id: actionBtnLabel
                        anchors.centerIn: parent
                        text: root.actionLabel
                        textFormat: Text.PlainText
                        font.pixelSize: 12
                        font.weight: Font.DemiBold
                        color: palette.highlightedText
                    }

                    MouseArea {
                        id: actionMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: root.triggerAction()
                    }
                }

                Rectangle {
                    id: cancelBtn
                    Layout.preferredWidth: cancelBtnLabel.implicitWidth + 16
                    Layout.preferredHeight: 28
                    radius: 8
                    antialiasing: true
                    color: cancelMouse.pressed
                        ? Qt.alpha(palette.windowText, 0.16)
                        : cancelMouse.containsMouse
                            ? Qt.alpha(palette.windowText, 0.10)
                            : Qt.alpha(palette.windowText, 0.05)

                    Label {
                        id: cancelBtnLabel
                        anchors.centerIn: parent
                        text: qsTr("Cancel")
                        textFormat: Text.PlainText
                        font.pixelSize: 12
                        color: Qt.alpha(palette.windowText, 0.82)
                    }

                    MouseArea {
                        id: cancelMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: root.dismiss()
                    }
                }
            }
        }
    }
}
