import QtQuick
import QtQuick.Controls
import QtQuick.Controls.impl as ControlsImpl
import QtQuick.Layouts
import Notes.Editor

Item {
    id: root

    property bool darkMode: AppearanceSettings.darkTheme
    property string heading: ""
    property string message: ""
    property bool isError: true
    property string actionLabel: ""
    property string actionIconName: "download"
    property var confirmCallback: null
    property var dismissCallback: null
    property bool showing: false
    property bool pendingAction: false
    // Keeps the action-bar layout and bottom slot stable while fading out.
    property bool displayedHasAction: false
    // Distance from the window's bottom edge, above the controls of the active tab.
    property real bottomOffset: 22
    // Keeps the toast from expiring while something covers it.
    property bool held: false
    // Enables Return/Escape shortcuts while an action prompt is visible.
    property bool shortcutsEnabled: true
    // Live content blurred behind the card. It must not contain the toast itself.
    property Item backdropSource: null
    property real devicePixelRatio: 1.0

    readonly property bool hasAction: pendingAction && actionLabel.length > 0
    readonly property bool replacesBottomControls: showing && hasAction
    readonly property int autoHideMs: hasAction ? 10000 : (isError ? 5200 : 3200)
    // Concentric with the 8px-radius ActionButtons inside 8px padding.
    readonly property real cardRadius: displayedHasAction ? 16 : 14
    readonly property color errorColor: darkMode ? "#e5484d" : "#dc3e42"
    readonly property string iconName: displayedHasAction
        ? (actionIconName.length > 0 ? actionIconName : "download")
        : (isError ? "circle-alert" : "info")
    readonly property real baseBorderOpacity: GeneralSettings.sidebarBorderOpacity
        * (darkMode ? 1.0 : 0.72)
    readonly property real hoverBorderBoost: darkMode ? 0.10 : 0.08

    function clearPendingAction(invokeDismiss) {
        const cb = dismissCallback
        confirmCallback = null
        dismissCallback = null
        pendingAction = false
        if (invokeDismiss && typeof cb === "function")
            cb()
    }

    function show(nextHeading, nextMessage, error = true) {
        clearPendingAction(true)
        actionLabel = ""
        displayedHasAction = false
        heading = nextHeading || ""
        message = nextMessage || ""
        isError = !!error
        showing = true
        dismissTimer.restart()
    }

    function showAction(nextHeading, nextMessage, nextActionLabel, onConfirm, onDismiss, nextIconName) {
        clearPendingAction(true)
        heading = nextHeading || ""
        message = nextMessage || ""
        isError = false
        actionLabel = nextActionLabel || qsTr("Download")
        actionIconName = nextIconName || "download"
        confirmCallback = onConfirm || null
        dismissCallback = onDismiss || null
        pendingAction = true
        displayedHasAction = true
        showing = true
        dismissTimer.restart()
    }

    function triggerAction() {
        if (!hasAction)
            return
        const cb = confirmCallback
        confirmCallback = null
        dismissCallback = null
        pendingAction = false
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

    onVisibleChanged: {
        if (!visible && !showing && !pendingAction) {
            actionLabel = ""
            displayedHasAction = false
        }
    }

    Shortcut {
        sequences: ["Return", "Enter"]
        enabled: root.replacesBottomControls && root.shortcutsEnabled && !root.held
        onActivated: root.triggerAction()
    }

    Shortcut {
        sequence: "Escape"
        enabled: root.replacesBottomControls && root.shortcutsEnabled && !root.held
        onActivated: root.dismiss()
    }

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
        width: root.displayedHasAction
            ? Math.min(Math.max(300, contentRow.implicitWidth + 22),
                       Math.min(440, Math.max(260, root.width - 48)))
            : Math.min(Math.max(240, contentRow.implicitWidth + 26),
                       Math.min(460, Math.max(240, root.width - 48)))
        height: contentRow.implicitHeight + (root.displayedHasAction ? 16 : 20)
        opacity: root.showing ? 1.0 : 0.0
        y: root.showing ? 0 : 12
        scale: root.showing ? 1.0 : 0.96

        Behavior on opacity {
            NumberAnimation { duration: 180; easing.type: Easing.OutCubic }
        }
        Behavior on y {
            NumberAnimation { duration: 240; easing.type: Easing.OutBack; easing.overshoot: 1.25 }
        }
        Behavior on scale {
            NumberAnimation { duration: 240; easing.type: Easing.OutBack; easing.overshoot: 1.25 }
        }

        Accessible.role: Accessible.AlertMessage
        Accessible.name: root.heading.length > 0 && root.message.length > 0
            ? (root.heading + ": " + root.message)
            : (root.heading || root.message)

        HoverHandler {
            id: toastHover
            cursorShape: root.displayedHasAction ? Qt.ArrowCursor : Qt.PointingHandCursor
            onHoveredChanged: {
                if (!hovered && root.showing)
                    dismissTimer.restart()
            }
        }

        TapHandler {
            enabled: !root.displayedHasAction
            onTapped: root.dismiss()
        }

        // Hollow in translucent mode so the native desktop vibrancy shows through cleanly.
        FloatingCardShadow {
            anchors.fill: parent
            cornerRadius: root.cardRadius
            fillColor: root.darkMode ? "#121216" : "#ffffff"
            hollow: AppearanceSettings.translucent
            shadowColor: Qt.alpha("#000000", root.darkMode ? 0.44 : 0.16)
            shadowBlur: 0.82
            blurMax: 28
            shadowVerticalOffset: 8
        }

        // Translucent window styles show the desktop through the bar, so blur it natively.
        NativeBlurRegion {
            anchors.fill: parent
            active: AppearanceSettings.translucent && root.showing && card.opacity > 0.15
            cornerRadius: root.cardRadius
            blurRadius: GeneralSettings.sidebarBlurRadius
            dark: root.darkMode
        }

        SidebarBlurBackdrop {
            anchors.fill: parent
            active: root.visible
            sourceItem: root.backdropSource
            sourceX: card.backdropOrigin.x
            sourceY: card.backdropOrigin.y
            cornerRadius: root.cardRadius
            blurRadius: GeneralSettings.sidebarBlurRadius
            devicePixelRatio: root.devicePixelRatio
        }

        Rectangle {
            anchors.fill: parent
            radius: root.cardRadius
            antialiasing: true
            color: AppearanceSettings.translucent
                ? Qt.alpha(root.palette.window, Math.max(GeneralSettings.sidebarOpacity, root.darkMode ? 0.48 : 0.68))
                : (root.darkMode
                    ? Qt.alpha(Qt.tint(root.palette.window, Qt.alpha("#ffffff", 0.05)), root.backdropSource ? 0.78 : 0.96)
                    : Qt.alpha(root.palette.base, root.backdropSource ? 0.84 : 0.97))
            border.width: 1
            // Match the floating sidebar cards' border language and hover boost.
            border.color: root.isError
                ? Qt.alpha(root.errorColor, toastHover.hovered ? 0.55 : 0.36)
                : Qt.alpha(root.palette.windowText, Math.min(1.0,
                    root.baseBorderOpacity + (toastHover.hovered ? root.hoverBorderBoost : 0)))

            Behavior on border.color {
                ColorAnimation { duration: 140; easing.type: Easing.OutCubic }
            }

            Rectangle {
                anchors.fill: parent
                visible: !root.isError
                radius: root.cardRadius
                antialiasing: true
                color: Qt.alpha(root.palette.highlight, root.darkMode ? 0.035 : 0.025)
            }
        }

        RowLayout {
            id: contentRow
            anchors.fill: parent
            anchors.leftMargin: root.displayedHasAction ? 14 : 13
            anchors.rightMargin: root.displayedHasAction ? 8 : 13
            anchors.topMargin: root.displayedHasAction ? 8 : 10
            anchors.bottomMargin: root.displayedHasAction ? 8 : 10
            spacing: 10

            ControlsImpl.ColorImage {
                Layout.alignment: Qt.AlignVCenter
                Layout.preferredWidth: 16
                Layout.preferredHeight: 16
                sourceSize: Qt.size(32, 32)
                source: "qrc:/qt/qml/Notes/Editor/assets/lucide/" + root.iconName + ".svg"
                color: root.isError
                    ? root.errorColor
                    : Qt.alpha(root.palette.windowText, root.displayedHasAction ? 0.58 : 0.65)
            }

            ColumnLayout {
                Layout.fillWidth: true
                Layout.alignment: Qt.AlignVCenter
                spacing: 1

                Label {
                    Layout.fillWidth: true
                    visible: text.length > 0
                    text: root.heading
                    textFormat: Text.PlainText
                    font.pixelSize: 13
                    font.weight: Font.DemiBold
                    color: root.palette.windowText
                    wrapMode: root.displayedHasAction ? Text.NoWrap : Text.Wrap
                    maximumLineCount: root.displayedHasAction ? 1 : 2
                    elide: Text.ElideRight
                }

                // Action prompts show a compact media source on one line.
                Label {
                    Layout.fillWidth: true
                    visible: text.length > 0
                    text: root.message
                    textFormat: Text.PlainText
                    font.pixelSize: 12
                    color: Qt.alpha(root.palette.windowText, 0.56)
                    wrapMode: root.displayedHasAction ? Text.NoWrap : Text.Wrap
                    maximumLineCount: root.displayedHasAction ? 1 : 2
                    elide: root.displayedHasAction ? Text.ElideMiddle : Text.ElideRight
                }
            }

            RowLayout {
                visible: root.displayedHasAction
                Layout.alignment: Qt.AlignVCenter
                Layout.leftMargin: 6
                spacing: 6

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
