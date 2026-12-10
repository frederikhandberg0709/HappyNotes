import QtQuick
import QtQuick.Controls
import QtQuick.Controls.impl as ControlsImpl
import QtQuick.Effects
import QtQuick.Layouts
import Notes.Editor

Item {
    id: root

    property bool darkMode: AppearanceSettings.darkTheme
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
    // Live content blurred behind the card. It must not contain the toast itself.
    property Item backdropSource: null
    property real devicePixelRatio: 1.0

    readonly property bool hasAction: actionLabel.length > 0
    readonly property int autoHideMs: hasAction ? 10000 : (isError ? 5200 : 3200)
    readonly property real cardRadius: 14
    readonly property color errorColor: darkMode ? "#e5484d" : "#dc3e42"
    readonly property color toneColor: isError ? errorColor : palette.highlight
    readonly property string iconName: hasAction ? "download" : (isError ? "circle-alert" : "info")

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
    height: card.height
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

    Item {
        id: card

        // The card's top-left corner in backdropSource coordinates, for sampling the blur.
        readonly property point backdropOrigin: {
            void x; void y; void root.x; void root.y; void root.width; void root.height
            return root.backdropSource && root.visible
                ? card.mapToItem(root.backdropSource, 0, 0)
                : Qt.point(0, 0)
        }

        anchors.horizontalCenter: parent.horizontalCenter
        width: Math.min(Math.max(root.hasAction ? 360 : 260, contentRow.implicitWidth + 28),
                        Math.min(560, Math.max(260, root.width - 48)))
        height: contentRow.implicitHeight + 24
        opacity: root.showing ? 1.0 : 0.0
        y: root.showing ? 0 : 14
        scale: root.showing ? 1.0 : 0.96

        Behavior on opacity {
            NumberAnimation { duration: 180; easing.type: Easing.OutCubic }
        }
        Behavior on y {
            NumberAnimation { duration: 260; easing.type: Easing.OutBack; easing.overshoot: 1.4 }
        }
        Behavior on scale {
            NumberAnimation { duration: 260; easing.type: Easing.OutBack; easing.overshoot: 1.4 }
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

        Rectangle {
            id: shadowEmitter
            anchors.fill: parent
            radius: root.cardRadius
            color: root.darkMode ? "#121216" : "#ffffff"
            antialiasing: true
            visible: false
        }

        MultiEffect {
            anchors.fill: shadowEmitter
            source: shadowEmitter
            autoPaddingEnabled: true
            shadowEnabled: true
            shadowColor: Qt.alpha("#000000", root.darkMode ? 0.55 : 0.2)
            shadowOpacity: 1.0
            shadowBlur: 1.0
            blurMax: 40
            shadowVerticalOffset: 10
        }

        SidebarBlurBackdrop {
            anchors.fill: parent
            active: root.visible
            sourceItem: root.backdropSource
            sourceX: card.backdropOrigin.x
            sourceY: card.backdropOrigin.y
            cornerRadius: root.cardRadius
            blurRadius: 40
            devicePixelRatio: root.devicePixelRatio
        }

        Rectangle {
            anchors.fill: parent
            radius: root.cardRadius
            antialiasing: true
            color: root.darkMode
                ? Qt.alpha(Qt.tint(root.palette.window, Qt.alpha("#ffffff", 0.06)), root.backdropSource ? 0.78 : 0.95)
                : Qt.alpha(root.palette.base, root.backdropSource ? 0.84 : 0.97)
            border.width: 1
            // Brighten the outline on hover, matching the floating sidebar cards.
            border.color: root.isError
                ? Qt.alpha(root.errorColor, toastHover.hovered ? 0.55 : 0.36)
                : Qt.alpha(root.palette.windowText, toastHover.hovered
                    ? (root.darkMode ? 0.24 : 0.18)
                    : (root.darkMode ? 0.14 : 0.10))

            Behavior on border.color {
                ColorAnimation { duration: 140; easing.type: Easing.OutCubic }
            }

            // Specular rim along the top edge.
            Rectangle {
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.top: parent.top
                anchors.leftMargin: root.cardRadius
                anchors.rightMargin: root.cardRadius
                anchors.topMargin: 1
                height: 1
                color: Qt.alpha("#ffffff", root.darkMode ? 0.09 : 0.6)
            }
        }

        RowLayout {
            id: contentRow
            anchors.fill: parent
            anchors.leftMargin: 12
            anchors.rightMargin: 12
            anchors.topMargin: 12
            anchors.bottomMargin: 12
            spacing: 12

            Rectangle {
                Layout.alignment: Qt.AlignVCenter
                Layout.preferredWidth: 34
                Layout.preferredHeight: 34
                radius: 10
                antialiasing: true
                color: Qt.alpha(root.toneColor, root.darkMode ? 0.18 : 0.12)
                border.width: 1
                border.color: Qt.alpha(root.toneColor, root.darkMode ? 0.26 : 0.18)

                ControlsImpl.ColorImage {
                    anchors.centerIn: parent
                    width: 17
                    height: 17
                    sourceSize: Qt.size(34, 34)
                    source: "qrc:/qt/qml/Notes/Editor/assets/lucide/" + root.iconName + ".svg"
                    color: root.toneColor
                }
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
                    font.pixelSize: 13
                    font.weight: Font.DemiBold
                    color: root.palette.windowText
                    wrapMode: Text.Wrap
                    maximumLineCount: 2
                    elide: Text.ElideRight
                }

                // Action prompts usually show a URL, so keep it on one line and elide the middle.
                Label {
                    Layout.fillWidth: true
                    visible: text.length > 0
                    text: root.message
                    textFormat: Text.PlainText
                    font.pixelSize: 12
                    color: Qt.alpha(root.palette.windowText, 0.62)
                    wrapMode: root.hasAction ? Text.NoWrap : Text.Wrap
                    maximumLineCount: root.hasAction ? 1 : 2
                    elide: root.hasAction ? Text.ElideMiddle : Text.ElideRight
                }
            }

            RowLayout {
                visible: root.hasAction
                Layout.alignment: Qt.AlignVCenter
                Layout.leftMargin: 4
                spacing: 8

                ActionButton {
                    text: qsTr("Cancel")
                    darkMode: root.darkMode
                    Layout.minimumWidth: 0
                    onClicked: root.dismiss()
                }

                ActionButton {
                    text: root.actionLabel
                    primary: true
                    glow: true
                    darkMode: root.darkMode
                    Layout.minimumWidth: 0
                    onClicked: root.triggerAction()
                }
            }
        }
    }
}
