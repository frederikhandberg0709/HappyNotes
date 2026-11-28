import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

Popup {
    id: root

    property string mediaUrl: ""
    property string altText: ""
    property string fileName: ""

    signal viewerClosed()

    parent: Overlay.overlay
    x: 0
    y: 0
    width: parent ? parent.width : 820
    height: parent ? parent.height : 480
    padding: 0
    modal: true
    focus: true
    dim: false
    closePolicy: Popup.CloseOnEscape

    function openMedia(url, alt, name) {
        mediaUrl = url || ""
        altText = alt || ""
        fileName = name || ""
        open()
        closeButton.forceActiveFocus()
    }

    onClosed: {
        mediaUrl = ""
        altText = ""
        fileName = ""
        viewerClosed()
    }

    background: Rectangle {
        color: Qt.rgba(0, 0, 0, 0.86)

        MouseArea {
            anchors.fill: parent
            onClicked: root.close()
        }
    }

    contentItem: Item {
        anchors.fill: parent
        focus: true

        Keys.onEscapePressed: root.close()

        Image {
            id: fullImage
            anchors.fill: parent
            anchors.topMargin: 52
            anchors.bottomMargin: captionFooter.visible ? 56 : 24
            anchors.leftMargin: 24
            anchors.rightMargin: 24
            source: root.opened ? root.mediaUrl : ""
            autoTransform: true
            asynchronous: true
            cache: false
            fillMode: Image.PreserveAspectFit
            smooth: true
            mipmap: true
            Accessible.role: Accessible.Graphic
            Accessible.name: root.altText.length > 0 ? root.altText : root.fileName

            MouseArea {
                anchors.centerIn: parent
                width: fullImage.paintedWidth
                height: fullImage.paintedHeight
                // Consume clicks directly on the image so only backdrop clicks dismiss.
                onClicked: function(mouse) { mouse.accepted = true }
            }
        }

        BusyIndicator {
            anchors.centerIn: fullImage
            running: root.opened && fullImage.status === Image.Loading
            visible: running
        }

        Label {
            anchors.centerIn: fullImage
            visible: root.opened && fullImage.status === Image.Error
            text: qsTr("Unable to display image.")
            color: "#ffffff"
        }

        Button {
            id: closeButton
            anchors.top: parent.top
            anchors.right: parent.right
            anchors.margins: 16
            text: qsTr("Close")
            activeFocusOnTab: true
            Accessible.name: qsTr("Close image viewer")
            onClicked: root.close()
        }

        Label {
            id: captionFooter
            readonly property string labelText: root.altText.length > 0 ? root.altText : root.fileName
            visible: labelText.length > 0
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            anchors.margins: 18
            horizontalAlignment: Text.AlignHCenter
            elide: Text.ElideRight
            maximumLineCount: 1
            color: "#e6e6e6"
            text: labelText
        }
    }
}
