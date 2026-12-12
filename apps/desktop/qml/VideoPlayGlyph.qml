import QtQuick

Item {
    readonly property bool ready: playCircle.status === Image.Ready

    // Subtle dark halo so the white circle stays legible on bright video frames.
    Rectangle {
        anchors.centerIn: parent
        width: parent.width + 2
        height: parent.height + 2
        radius: width / 2
        color: Qt.rgba(0, 0, 0, 0.22)
        antialiasing: true
    }

    // Loads at once, so a new glyph can take the place of another without a blank frame.
    Image {
        id: playCircle
        anchors.fill: parent
        source: "qrc:/qt/qml/Notes/Editor/assets/play-circle.svg"
        sourceSize.width: Math.max(1, Math.ceil(width * Screen.devicePixelRatio))
        sourceSize.height: Math.max(1, Math.ceil(height * Screen.devicePixelRatio))
    }
}
