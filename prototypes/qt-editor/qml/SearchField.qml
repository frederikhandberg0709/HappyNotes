import QtQuick
import QtQuick.Controls.Basic as Basic
import QtQuick.Controls.impl as ControlsImpl
import QtQuick.Shapes
import QtQuick.Templates as T

T.TextField {
    id: field

    required property bool darkMode
    readonly property bool pointerInside: hovered || clearButton.hovered

    implicitHeight: 28
    hoverEnabled: true
    selectByMouse: true
    leftPadding: 27
    rightPadding: clearButton.visible ? 26 : 8
    topPadding: 3
    bottomPadding: 3
    verticalAlignment: TextInput.AlignVCenter
    font.pixelSize: 12
    color: palette.text
    selectionColor: palette.highlight
    selectedTextColor: palette.highlightedText
    placeholderTextColor: Qt.alpha(palette.text, 0.52)
    Accessible.name: placeholderText

    background: Rectangle {
        radius: 7
        color: Qt.alpha(field.palette.text, field.pointerInside || field.activeFocus
            ? (field.darkMode ? 0.12 : 0.085)
            : (field.darkMode ? 0.08 : 0.055))
        border.width: 1
        border.color: field.activeFocus
            ? Qt.alpha(field.palette.highlight, 0.72)
            : Qt.alpha(field.palette.text, field.pointerInside ? 0.23 : 0.10)

        Behavior on color {
            ColorAnimation { duration: 140; easing.type: Easing.OutCubic }
        }
        Behavior on border.color {
            ColorAnimation { duration: 140; easing.type: Easing.OutCubic }
        }
    }

    Text {
        visible: field.length === 0 && !field.preeditText
        anchors.fill: parent
        anchors.leftMargin: field.leftPadding
        anchors.rightMargin: field.rightPadding
        text: field.placeholderText
        font: field.font
        color: field.placeholderTextColor
        verticalAlignment: Text.AlignVCenter
        elide: Text.ElideRight
    }

    ControlsImpl.ColorImage {
        x: 8
        anchors.verticalCenter: parent.verticalCenter
        width: 14
        height: 14
        source: "qrc:/qt/qml/Notes/Editor/assets/lucide/search.svg"
        sourceSize.width: Math.ceil(width * Screen.devicePixelRatio)
        sourceSize.height: Math.ceil(height * Screen.devicePixelRatio)
        color: field.activeFocus ? "white"
            : Qt.alpha(field.palette.text, field.pointerInside ? 0.76 : 0.52)

        Behavior on color {
            ColorAnimation { duration: 140; easing.type: Easing.OutCubic }
        }
    }

    Basic.ToolButton {
        id: clearButton

        visible: field.length > 0
        anchors.right: parent.right
        anchors.rightMargin: 3
        anchors.verticalCenter: parent.verticalCenter
        width: 20
        height: 20
        hoverEnabled: true
        focusPolicy: Qt.TabFocus
        Accessible.name: qsTr("Clear search")
        onClicked: {
            field.clear()
            field.forceActiveFocus()
        }

        background: Rectangle {
            radius: 5
            color: Qt.alpha(field.palette.text, clearButton.down ? 0.22
                : clearButton.hovered ? 0.16 : 0.06)
            border.color: clearButton.visualFocus ? field.palette.highlight : "transparent"

            Behavior on color {
                ColorAnimation { duration: 140; easing.type: Easing.OutCubic }
            }
        }

        Shape {
            anchors.centerIn: parent
            width: 9
            height: 9

            ShapePath {
                fillColor: "transparent"
                strokeColor: Qt.alpha(field.palette.text, 0.76)
                strokeWidth: 1.3
                capStyle: ShapePath.RoundCap
                PathSvg { path: "M2 2 L7 7 M7 2 L2 7" }
            }
        }
    }
}
