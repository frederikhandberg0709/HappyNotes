import QtQuick
import QtQuick.Controls.impl as ControlsImpl
import QtQuick.Effects
import Notes.Editor

// Lifts one card out of an open canvas folder and shows it in front of the blurred canvas.
FocusScope {
    id: root

    required property Item sourceItem
    required property MediaImageStore mediaStore
    required property LinkThumbnailStore linkThumbnails
    required property var mediaFreshnessKey
    required property var noteExcerpt
    // Returns the center, size and rotation of a card in the folder, in this item.
    required property var memberGeometry
    property var members: []
    property real topInset: 0
    property real leftInset: 0
    property real rightInset: 0
    property bool opened: false
    property int currentIndex: -1
    readonly property var currentMember: members[currentIndex] ?? null
    // The card that is away from its place in the folder.
    readonly property string shownMemberId: visible ? currentMember?.id ?? "" : ""

    property real fade: opened ? 1 : 0
    Behavior on fade { FlightAnimation {} }

    // The card and the canvas behind it arrive together, so the folder can take the card back.
    component FlightAnimation: NumberAnimation {
        duration: 460
        easing.type: Easing.BezierSpline
        easing.bezierCurve: [0.25, 0.4, 0.1, 1, 1, 1]
    }

    signal activated(var member)
    signal closed()

    visible: opened || fade > 0
    enabled: opened

    function show(index) {
        currentIndex = index
        opened = true
        forceActiveFocus()
    }

    function close() {
        if (!opened)
            return
        opened = false
        closed()
    }

    function step(direction) {
        currentIndex = Math.max(0, Math.min(members.length - 1, currentIndex + direction))
    }

    onMembersChanged: if (currentIndex >= members.length) close()

    Keys.onPressed: event => {
        event.accepted = true
        if (event.key === Qt.Key_Escape || event.key === Qt.Key_Space)
            close()
        else if (event.key === Qt.Key_Left || event.key === Qt.Key_Right)
            step(event.key === Qt.Key_Left ? -1 : 1)
        else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter)
            activated(currentMember)
        else
            event.accepted = false
    }

    SystemPalette { id: colors }

    ShaderEffectSource {
        id: backdrop
        anchors.fill: parent
        visible: false
        sourceItem: root.visible && GraphicsInfo.api !== GraphicsInfo.Software ? root.sourceItem : null
        // The canvas continues under the tab bar above its viewport.
        sourceRect: Qt.rect(0, -root.topInset, root.width, root.height)
        textureSize: Qt.size(Math.max(1, Math.ceil(root.width / 2)), Math.max(1, Math.ceil(root.height / 2)))
    }

    MultiEffect {
        anchors.fill: parent
        visible: backdrop.sourceItem !== null
        opacity: Math.min(1, root.fade * 3)
        source: backdrop
        autoPaddingEnabled: false
        blurEnabled: true
        blur: root.fade
        blurMax: 48
    }

    Rectangle {
        anchors.fill: parent
        color: colors.window
        opacity: 0.86 * root.fade
    }

    MouseArea {
        anchors.fill: parent
        hoverEnabled: true
        acceptedButtons: Qt.AllButtons
        onClicked: root.close()
        onWheel: event => event.accepted = true
    }

    Repeater {
        model: root.visible ? root.members.length : 0

        Item {
            id: member
            required property int index
            readonly property var card: root.members[index] ?? null
            readonly property bool current: root.opened && root.currentIndex === index
            property real progress: 0

            function fly() {
                flight.to = current ? 1 : 0
                flight.restart()
            }
            onCurrentChanged: fly()
            Component.onCompleted: if (current) fly()
            FlightAnimation {
                id: flight
                target: member
                property: "progress"
            }

            anchors.fill: parent
            visible: current || progress > 0
            z: current ? 1 : 0

            Loader {
                id: thumbnail
                active: member.visible && !!member.card
                readonly property var origin: {
                    // Follow the folder while the card is on its way.
                    member.progress
                    return root.memberGeometry(member.index)
                }
                readonly property real availableWidth: Math.max(80, root.width - root.leftInset - root.rightInset - 140)
                readonly property real availableHeight: Math.max(80, root.height - root.topInset - 150)
                readonly property real aspect: item?.showsMedia && item.mediaAspect > 0 ? item.mediaAspect : 89 / 120
                // Small images grow to a readable size, and large ones leave the canvas visible.
                readonly property real targetWidth: Math.min(availableWidth * 0.8, availableHeight * 0.86 * aspect,
                    item?.showsMedia ? Math.max(360, item.mediaNaturalWidth) : 360)
                readonly property real centerX: root.leftInset + (root.width - root.leftInset - root.rightInset) / 2
                readonly property real centerY: root.topInset + (root.height - root.topInset) / 2 - 12

                function mix(from, to) {
                    return from + (to - from) * member.progress
                }

                width: mix(origin.width, targetWidth)
                height: mix(origin.height, targetWidth / aspect)
                x: mix(origin.x, centerX) - width / 2
                y: mix(origin.y, centerY) - height / 2
                rotation: mix(origin.rotation, 0)

                sourceComponent: CanvasFolderThumbnail {
                    card: member.card
                    mediaStore: root.mediaStore
                    linkThumbnails: root.linkThumbnails
                    mediaFreshnessKey: root.mediaFreshnessKey
                    noteExcerpt: root.noteExcerpt
                    mediaSize: Qt.size(Math.min(thumbnail.availableWidth, 1200), Math.min(thumbnail.availableHeight, 1200))
                }

                MouseArea {
                    anchors.fill: parent
                    enabled: member.current
                    cursorShape: member.card?.reference || member.card?.webUrl ? Qt.PointingHandCursor : Qt.ArrowCursor
                    Accessible.role: Accessible.Button
                    Accessible.name: qsTr("Open %1").arg(thumbnail.item?.name ?? "")
                    onClicked: root.activated(member.card)
                }
            }

            FileDisplayNameLabel {
                anchors.horizontalCenter: thumbnail.horizontalCenter
                y: thumbnail.centerY + thumbnail.targetWidth / thumbnail.aspect / 2 + 18
                width: thumbnail.availableWidth
                horizontalAlignment: Text.AlignHCenter
                visible: member.card?.kind !== "text"
                opacity: Math.max(0, member.progress * 2 - 1)
                baseName: member.card?.reference ? member.card.referenceBaseName : thumbnail.item?.name ?? ""
                visibleExtension: member.card?.reference ? member.card.referenceExtension : ""
                font.pixelSize: 13
                font.weight: Font.Medium
            }
        }
    }

    Rectangle {
        id: closeButton
        anchors.right: parent.right
        anchors.rightMargin: root.rightInset + 20
        y: root.topInset + 20
        width: 34
        height: 34
        radius: width / 2
        opacity: root.fade
        scale: closeArea.pressed ? 0.92 : 1
        color: Qt.tint(colors.base, Qt.alpha(colors.windowText, closeArea.containsMouse ? 0.1 : 0.02))
        border.width: 1
        border.color: Qt.alpha(colors.windowText, 0.12)
        Behavior on scale { NumberAnimation { duration: 120; easing.type: Easing.OutCubic } }
        Behavior on color { ColorAnimation { duration: 120 } }

        ControlsImpl.ColorImage {
            anchors.centerIn: parent
            width: 16
            height: 16
            sourceSize: Qt.size(32, 32)
            source: "qrc:/qt/qml/Notes/Editor/assets/lucide/x.svg"
            color: colors.windowText
        }

        MouseArea {
            id: closeArea
            anchors.fill: parent
            hoverEnabled: true
            Accessible.role: Accessible.Button
            Accessible.name: qsTr("Close")
            onClicked: root.close()
        }
    }
}
