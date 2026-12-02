import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

Item {
    id: root

    readonly property bool isNoteTab: false
    property int tabId: 0
    property real topInset: 0
    property string fileUrl: ""
    property string fileName: ""
    property bool isCurrentTab: false
    property bool modalBlocked: false
    readonly property alias mediaViewer: viewer

    ColumnLayout {
        anchors.fill: parent
        enabled: !viewer.opened
        anchors.leftMargin: 20
        anchors.rightMargin: 20
        anchors.topMargin: root.topInset + 28
        anchors.bottomMargin: 20
        spacing: 12

        Item {
            Layout.fillWidth: true
            Layout.fillHeight: true

            Image {
                id: previewImage
                anchors.fill: parent
                source: root.fileUrl
                autoTransform: true
                asynchronous: true
                cache: false
                fillMode: Image.PreserveAspectFit
                smooth: true
                mipmap: true
                Accessible.role: Accessible.Graphic
                Accessible.name: root.fileName

                MouseArea {
                    anchors.centerIn: parent
                    width: previewImage.paintedWidth
                    height: previewImage.paintedHeight
                    cursorShape: Qt.PointingHandCursor
                    enabled: previewImage.status === Image.Ready
                    onClicked: viewer.openMedia(root.fileUrl, "", root.fileName, false)
                }
            }

            BusyIndicator {
                anchors.centerIn: parent
                running: previewImage.status === Image.Loading
                visible: running
            }

            Label {
                anchors.centerIn: parent
                visible: previewImage.status === Image.Error
                text: qsTr("Unable to display image.")
                color: Qt.alpha(root.palette.windowText, 0.65)
            }
        }

        Label {
            Layout.fillWidth: true
            visible: root.fileName.length > 0
            horizontalAlignment: Text.AlignHCenter
            elide: Text.ElideRight
            text: root.fileName
            textFormat: Text.PlainText
            color: Qt.alpha(root.palette.windowText, 0.7)
        }
    }

    MediaViewer {
        id: viewer
        anchors.fill: parent
        topInset: root.topInset
        activeTab: root.isCurrentTab
        inputBlocked: root.modalBlocked
    }
}
