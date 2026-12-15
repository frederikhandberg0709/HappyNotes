import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Notes.Editor

Item {
    id: root

    property string workspaceName: ""
    property bool hasWorkspace: false
    property var recentFiles: []
    property int openTabCount: 0
    property real topInset: 0
    property real leftInset: 0
    property real rightInset: 0
    property Item scrollBarOverlay: null
    // How far content has scrolled under the tab bar; the window fades the nav blur in from it.
    readonly property real topScrollOffset: Math.max(0, homeScrollView.contentItem.contentY)

    signal openRecentRequested(var entry)
    signal openFolderRequested()
    signal openFileRequested()
    signal newTabRequested()

    ScrollView {
        id: homeScrollView
        anchors.fill: parent
        contentWidth: availableWidth
        clip: true
        rightPadding: 0
        bottomPadding: 0

        ScrollBar.horizontal.policy: ScrollBar.AlwaysOff
        ScrollBar.vertical: homeScrollBar

        ColumnLayout {
            readonly property real availableSpan: Math.max(120, parent.width - root.leftInset - root.rightInset)
            width: Math.min(availableSpan - 64, 440)
            x: root.leftInset + Math.max(0, (availableSpan - width) / 2)
            spacing: 24

            Item { Layout.preferredHeight: root.topInset + 28 }

            ColumnLayout {
                Layout.fillWidth: true
                spacing: 6

                Label {
                    Layout.fillWidth: true
                    text: root.hasWorkspace && root.workspaceName.length > 0
                          ? root.workspaceName
                          : qsTr("Home")
                    textFormat: Text.PlainText
                    font.pixelSize: 24
                    font.bold: true
                    elide: Text.ElideRight
                }

                Label {
                    Layout.fillWidth: true
                    text: root.openTabCount > 0
                          ? (root.openTabCount === 1
                             ? qsTr("1 tab open in this window.")
                             : qsTr("%1 tabs open in this window.").arg(root.openTabCount))
                          : qsTr("Select a note from the sidebar, open a file, or create a new tab.")
                    color: Qt.alpha(root.palette.windowText, 0.65)
                    wrapMode: Text.WordWrap
                }
            }

            RowLayout {
                Layout.fillWidth: true
                spacing: 8

                Button {
                    text: qsTr("New Tab")
                    onClicked: root.newTabRequested()
                }

                Button {
                    text: qsTr("Open File…")
                    onClicked: root.openFileRequested()
                }

                Button {
                    text: root.hasWorkspace ? qsTr("Switch Space…") : qsTr("Open Folder…")
                    onClicked: root.openFolderRequested()
                }
            }

            ColumnLayout {
                Layout.fillWidth: true
                spacing: 10

                Label {
                    Layout.fillWidth: true
                    text: qsTr("Recently Opened")
                    font.pixelSize: 18
                    font.bold: true
                }

                ColumnLayout {
                    Layout.fillWidth: true
                    visible: !root.recentFiles || root.recentFiles.length === 0
                    spacing: 6

                    Item { Layout.preferredHeight: 12 }

                    Label {
                        Layout.fillWidth: true
                        horizontalAlignment: Text.AlignHCenter
                        text: qsTr("No recent files")
                        font.bold: true
                        color: Qt.alpha(root.palette.windowText, 0.6)
                    }

                    Label {
                        Layout.fillWidth: true
                        horizontalAlignment: Text.AlignHCenter
                        text: qsTr("Open a note to see it here")
                        color: Qt.alpha(root.palette.windowText, 0.5)
                    }

                    Item { Layout.preferredHeight: 12 }
                }

                ColumnLayout {
                    Layout.fillWidth: true
                    visible: root.recentFiles && root.recentFiles.length > 0
                    spacing: 2

                    Repeater {
                        model: root.recentFiles || []

                        ItemDelegate {
                            id: recentRow
                            required property var modelData

                            Layout.fillWidth: true
                            leftPadding: 10
                            rightPadding: 10
                            topPadding: 7
                            bottomPadding: 7

                            background: Rectangle {
                                radius: 6
                                color: Qt.alpha(recentRow.palette.windowText, recentRow.down
                                               ? AppearanceSettings.pressedBackgroundOpacity
                                               : (recentRow.hovered ? AppearanceSettings.hoverBackgroundOpacity : 0))
                            }

                            contentItem: RowLayout {
                                spacing: 8

                                Label {
                                    Layout.fillWidth: true
                                    text: recentRow.modelData.name || qsTr("Untitled")
                                    textFormat: Text.PlainText
                                    elide: Text.ElideRight
                                    color: recentRow.palette.windowText
                                }

                                Label {
                                    text: recentRow.modelData.kind === "image"
                                          ? qsTr("Image")
                                          : (recentRow.modelData.kind === "video" ? qsTr("Video")
                                          : recentRow.modelData.kind === "canvas" ? qsTr("Canvas") : qsTr("Note"))
                                    font.pixelSize: 11
                                    color: Qt.alpha(recentRow.palette.windowText, 0.5)
                                }
                            }

                            onClicked: root.openRecentRequested(modelData)
                        }
                    }
                }
            }

            Item { Layout.preferredHeight: 28 }
        }
    }

    Item {
        id: scrollBarHost
        parent: root.scrollBarOverlay ? root.scrollBarOverlay : root
        anchors.fill: parent
        visible: root.visible

        OverlayScrollBar {
            id: homeScrollBar
            orientation: Qt.Vertical
            anchors.top: parent.top
            anchors.bottom: parent.bottom
            anchors.right: parent.right
        }
    }
}
