import QtQuick
import QtQuick.Templates as T
import Notes.Editor

// Text input for ModalDialog content, styled like the app's search fields. An optional
// suffix, such as a file extension, sits faded inside the field's trailing edge, and
// invalid outlines the field in red while an error is shown.
T.TextField {
    id: field

    property string suffix: ""
    property bool invalid: false
    property bool darkMode: AppearanceSettings.darkTheme

    implicitWidth: 200
    implicitHeight: 32
    hoverEnabled: true
    selectByMouse: true
    leftPadding: 10
    rightPadding: suffixLabel.visible ? suffixLabel.implicitWidth + 14 : 10
    topPadding: 4
    bottomPadding: 4
    verticalAlignment: TextInput.AlignVCenter
    font.pixelSize: 13
    color: palette.text
    selectionColor: palette.highlight
    selectedTextColor: palette.highlightedText
    placeholderTextColor: Qt.alpha(palette.text, 0.45)
    Accessible.name: placeholderText

    background: SearchFieldBackground {
        inkColor: field.palette.text
        accentColor: field.palette.highlight
        darkMode: field.darkMode
        hovered: field.hovered
        focused: field.activeFocus
        invalid: field.invalid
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

    Text {
        id: suffixLabel
        visible: field.suffix.length > 0
        anchors.right: parent.right
        anchors.rightMargin: 10
        anchors.verticalCenter: parent.verticalCenter
        text: field.suffix
        textFormat: Text.PlainText
        font: field.font
        color: Qt.alpha(field.palette.text, 0.42)
    }
}
