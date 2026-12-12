import QtQuick

// Hairline separator between a panel's fixed header and its scrollable content.
// Hidden while the content rests at the top (including top overscroll), and
// fades in once the content has scrolled underneath the header.
Rectangle {
    id: hairline

    // The scroll view whose content passes under this hairline; may be null.
    property Flickable flickable: null
    property bool darkMode: false
    property color baseColor: "#000000"

    readonly property bool scrolled: flickable !== null
        && flickable.visible
        && flickable.contentY > flickable.originY - flickable.topMargin + 0.5

    implicitHeight: 1
    color: Qt.alpha(baseColor, darkMode ? 0.09 : 0.08)
    opacity: scrolled ? 1 : 0

    Behavior on opacity {
        NumberAnimation {
            duration: 120
            easing.type: Easing.OutCubic
        }
    }
}
