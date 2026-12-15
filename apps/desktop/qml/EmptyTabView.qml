import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Notes.Editor

Item {
    id: root

    property var recentFiles: []
    property real topInset: 0
    property real leftInset: 0
    property real rightInset: 0
    property Item scrollBarOverlay: null
    // How far content has scrolled under the tab bar; the window fades the nav blur in from it.
    readonly property real topScrollOffset: Math.max(0, emptyScrollView.contentItem.contentY)

    signal openRecentRequested(var entry)
    signal openFileRequested()
    signal startBlankNoteRequested()

    ScrollView {
        id: emptyScrollView
        anchors.fill: parent
        contentWidth: availableWidth
        clip: true
        rightPadding: 0
        bottomPadding: 0

        ScrollBar.horizontal.policy: ScrollBar.AlwaysOff
        ScrollBar.vertical: emptyScrollBar

        ColumnLayout {
            readonly property real availableSpan: Math.max(120, parent.width - root.leftInset - root.rightInset)
            width: Math.min(availableSpan - 64, 400)
            x: root.leftInset + Math.max(0, (availableSpan - width) / 2)
            spacing: 20

            Item { Layout.preferredHeight: root.topInset + 32 }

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

                    Item { Layout.preferredHeight: 16 }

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

                    Item { Layout.preferredHeight: 16 }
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
                                          : (recentRow.modelData.kind === "video" ? qsTr("Video") : qsTr("Note"))
                                    font.pixelSize: 11
                                    color: Qt.alpha(recentRow.palette.windowText, 0.5)
                                }
                            }

                            onClicked: root.openRecentRequested(modelData)
                        }
                    }
                }
            }

            RowLayout {
                Layout.alignment: Qt.AlignHCenter
                spacing: 8

                Button {
                    text: qsTr("New Blank Note")
                    onClicked: root.startBlankNoteRequested()
                }

                Button {
                    text: qsTr("Open File…")
                    onClicked: root.openFileRequested()
                }
            }

            Item { Layout.preferredHeight: 32 }
        }
    }

    Item {
        id: scrollBarHost
        parent: root.scrollBarOverlay ? root.scrollBarOverlay : root
        anchors.fill: parent
        visible: root.visible

        OverlayScrollBar {
            id: emptyScrollBar
            orientation: Qt.Vertical
            anchors.top: parent.top
            anchors.bottom: parent.bottom
            anchors.right: parent.right
        }
    }
}
