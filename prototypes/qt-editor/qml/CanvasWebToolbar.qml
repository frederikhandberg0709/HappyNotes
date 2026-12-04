import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

FocusScope {
    id: toolbar

    property Item card
    required property real availableWidth
    required property var tooltipHost
    required property string tooltipKey
    required property var normalizeUrl
    readonly property Item webItem: card?.webCardItem ?? null
    readonly property alias urlFieldFocused: urlField.activeFocus

    signal doneRequested()
    signal openExternalRequested(string url)
    signal urlInvalid(string message)

    width: Math.min(availableWidth, Math.max(260, controls.implicitWidth + 10))
    height: controls.implicitHeight + 10

    SystemPalette { id: colors }

    function syncUrlField() {
        if (!urlField.activeFocus)
            urlField.text = webItem?.displayUrl ?? ""
    }

    onWebItemChanged: syncUrlField()
    onVisibleChanged: {
        if (visible)
            syncUrlField()
    }

    Connections {
        target: toolbar.webItem
        function onDisplayUrlChanged() {
            toolbar.syncUrlField()
        }
    }

    Rectangle {
        anchors.fill: parent
        radius: 9
        color: colors.window
        border.color: Qt.tint(color, Qt.alpha(colors.windowText, 0.22))
    }

    // Consume presses in the toolbar's padding and between controls.
    MouseArea {
        anchors.fill: parent
        z: -1
        acceptedButtons: Qt.AllButtons
    }

    RowLayout {
        id: controls
        x: 5
        y: 5
        width: Math.max(0, parent.width - 10)
        spacing: 3

        ToolbarButton {
            text: "←"
            Accessible.name: qsTr("Back")
            tooltipId: "back"
            implicitWidth: 28
            enabled: toolbar.webItem?.canGoBack === true
            onClicked: {
                toolbar.webItem?.goBack()
                toolbar.webItem?.focusWebView()
            }
        }

        ToolbarButton {
            text: "→"
            Accessible.name: qsTr("Forward")
            tooltipId: "forward"
            implicitWidth: 28
            enabled: toolbar.webItem?.canGoForward === true
            onClicked: {
                toolbar.webItem?.goForward()
                toolbar.webItem?.focusWebView()
            }
        }

        ToolbarButton {
            text: toolbar.webItem?.loading ? "✕" : "↻"
            Accessible.name: toolbar.webItem?.loading ? qsTr("Stop loading") : qsTr("Reload")
            tooltipId: "reload"
            implicitWidth: 28
            enabled: !!toolbar.webItem
            onClicked: {
                toolbar.webItem?.reloadOrStop()
                toolbar.webItem?.focusWebView()
            }
        }

        TextField {
            id: urlField
            Layout.fillWidth: true
            Layout.minimumWidth: 80
            Layout.preferredWidth: 220
            implicitHeight: 28
            leftPadding: 8
            rightPadding: 8
            topPadding: 3
            bottomPadding: 3
            font.pixelSize: 12
            selectByMouse: true
            placeholderText: "https://"
            inputMethodHints: Qt.ImhUrlCharactersOnly
            Accessible.name: qsTr("Website URL")

            onActiveFocusChanged: {
                if (activeFocus)
                    selectAll()
                else
                    toolbar.syncUrlField()
            }
            onAccepted: {
                const normalized = toolbar.normalizeUrl(text)
                if (!normalized) {
                    toolbar.urlInvalid(qsTr("Enter an HTTP or HTTPS URL."))
                    return
                }
                toolbar.webItem?.navigateTo(normalized)
                toolbar.webItem?.focusWebView()
            }
            Keys.onEscapePressed: event => {
                toolbar.syncUrlField()
                toolbar.webItem?.focusWebView()
                event.accepted = true
            }
        }

        ToolbarButton {
            text: "−"
            Accessible.name: qsTr("Zoom website out")
            tooltipId: "zoom-out"
            tooltipShortcut: "Ctrl+-"
            implicitWidth: 26
            enabled: !!toolbar.webItem && toolbar.webItem.targetZoomFactor > toolbar.webItem.minZoomFactor + 0.001
            onClicked: {
                toolbar.webItem?.zoomOut()
                toolbar.webItem?.focusWebView()
            }
        }

        ToolbarButton {
            text: qsTr("%1%").arg(Math.round((toolbar.webItem?.targetZoomFactor ?? 1) * 100))
            Accessible.name: qsTr("Reset website zoom")
            tooltipId: "zoom-reset"
            tooltipShortcut: "Ctrl+0"
            implicitWidth: 46
            enabled: !!toolbar.webItem
            onClicked: {
                toolbar.webItem?.resetZoom()
                toolbar.webItem?.focusWebView()
            }
        }

        ToolbarButton {
            text: "+"
            Accessible.name: qsTr("Zoom website in")
            tooltipId: "zoom-in"
            tooltipShortcut: "Ctrl++"
            implicitWidth: 26
            enabled: !!toolbar.webItem && toolbar.webItem.targetZoomFactor < toolbar.webItem.maxZoomFactor - 0.001
            onClicked: {
                toolbar.webItem?.zoomIn()
                toolbar.webItem?.focusWebView()
            }
        }

        ToolbarButton {
            text: "↗"
            Accessible.name: qsTr("Open in browser")
            tooltipId: "open-external"
            implicitWidth: 28
            enabled: !!(toolbar.webItem?.displayUrl)
            onClicked: toolbar.openExternalRequested(toolbar.webItem.displayUrl)
        }

        ToolbarButton {
            text: qsTr("Done")
            Accessible.name: qsTr("Finish interacting")
            tooltipId: "done"
            tooltipShortcut: "Escape"
            onClicked: toolbar.doneRequested()
        }
    }

    component ToolbarButton: ToolButton {
        id: button
        required property string tooltipId
        property string tooltipShortcut
        implicitHeight: 28
        padding: 5
        focusPolicy: Qt.TabFocus
        hoverEnabled: true

        background: Rectangle {
            radius: 5
            color: button.highlighted || button.down ? Qt.alpha(colors.highlight, 0.22)
                : button.hovered || button.visualFocus ? Qt.alpha(colors.windowText, 0.10) : "transparent"
            border.width: button.visualFocus ? 1 : 0
            border.color: colors.highlight
        }

        ButtonTooltip {
            anchorItem: button
            hoverHost: toolbar.tooltipHost
            hoverSource: "tab"
            hoverKey: toolbar.tooltipKey + ":" + button.tooltipId
            hovered: !!toolbar.tooltipHost?.active && button.visible && button.enabled && button.hovered && !button.down
            text: button.Accessible.name
            shortcut: button.tooltipShortcut || ""
        }
    }
}
