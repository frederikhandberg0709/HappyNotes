import QtQuick
import QtQuick.Controls
import QtQuick.Effects
import Notes.Editor

// Elevated floating label shown when hovering a canvas object whose inline name
// label is covered by another object (or hidden by settings / zoom level).
Item {
    id: root

    property Item card: null
    property bool active: false
    property real viewportWidth: 0
    property real viewportHeight: 0

    readonly property int horizontalPadding: 10
    readonly property int verticalPadding: 5
    readonly property real edgeMargin: 8
    readonly property real anchorGap: 8
    readonly property real maxWidth: Math.min(Math.max(120, viewportWidth - 2 * edgeMargin), 240)

    readonly property bool darkMode: colors.window.hslLightness < 0.5
    readonly property bool effectsAvailable: GraphicsInfo.api !== GraphicsInfo.Software
    readonly property color fillColor: darkMode
        ? Qt.rgba(0.11, 0.115, 0.13, 0.94)
        : Qt.rgba(0.99, 0.99, 1.0, 0.96)
    readonly property color borderColor: darkMode
        ? Qt.rgba(1, 1, 1, 0.16)
        : Qt.rgba(0, 0, 0, 0.12)

    property string displayedBaseName: ""
    property string displayedExtension: ""
    property string displayedDetails: ""

    readonly property var liveContent: {
        if (!active || !card)
            return null
        return {
            baseName: card.hoverLabelBaseName,
            extension: card.hoverLabelExtension,
            details: card.hoverLabelDetails
        }
    }
    onLiveContentChanged: {
        if (!liveContent)
            return
        displayedBaseName = liveContent.baseName
        displayedExtension = liveContent.extension
        displayedDetails = liveContent.details
    }

    readonly property var liveAnchor: {
        if (!active || !card)
            return null
        const centerX = card.x + card.width / 2
        const desiredX = centerX - width / 2
        const maxX = Math.max(edgeMargin, viewportWidth - width - edgeMargin)
        const clampedX = Math.round(Math.max(edgeMargin, Math.min(maxX, desiredX)))

        let anchorTop
        let anchorBottom
        if (card.folderCard) {
            const unit = card.width / 196
            anchorTop = card.y + card.height / 2 + (4 * unit - card.height / 2) * card.presentationScale
            anchorBottom = card.y + card.height / 2 + (145.5 * unit - card.height / 2) * card.presentationScale
        } else {
            const halfExtentY = (Math.abs(Math.sin(card.hoverRotationAngle)) * card.hoverAreaSize.width
                + Math.abs(Math.cos(card.hoverRotationAngle)) * card.hoverAreaSize.height)
                * card.presentationScale / 2
            anchorTop = card.y + card.height / 2 - halfExtentY
            anchorBottom = card.y + card.height / 2 + halfExtentY
        }

        const belowY = anchorBottom + anchorGap
        const aboveY = anchorTop - height - anchorGap
        const flipAbove = belowY + height + edgeMargin > viewportHeight && aboveY >= edgeMargin
        const maxY = Math.max(edgeMargin, viewportHeight - height - edgeMargin)
        const clampedY = Math.round(Math.max(edgeMargin, Math.min(maxY, flipAbove ? aboveY : belowY)))

        return { x: clampedX, y: clampedY, above: flipAbove }
    }

    property real placedX: 0
    property real placedY: 0
    property bool placedAbove: false
    onLiveAnchorChanged: {
        if (!liveAnchor)
            return
        placedX = liveAnchor.x
        placedY = liveAnchor.y
        placedAbove = liveAnchor.above
    }

    property real showAmount: active && displayedBaseName.length > 0 ? 1 : 0
    Behavior on showAmount {
        NumberAnimation {
            duration: root.active ? 130 : 95
            easing.type: root.active ? Easing.OutCubic : Easing.InQuad
        }
    }

    enabled: false
    x: placedX
    y: placedY + (placedAbove ? 3 : -3) * (1 - showAmount)
    width: Math.min(maxWidth,
        Math.max(nameLabel.implicitWidth, detailsLabel.visible ? detailsLabel.implicitWidth : 0)
        + 2 * horizontalPadding)
    height: contentColumn.implicitHeight + 2 * verticalPadding
    opacity: showAmount
    scale: 0.96 + 0.04 * showAmount
    transformOrigin: placedAbove ? Item.Bottom : Item.Top
    visible: showAmount > 0.005

    SystemPalette { id: colors }

    Rectangle {
        id: pillSurface
        anchors.fill: parent
        radius: 8
        antialiasing: true
        color: root.fillColor
        border.width: 1
        border.color: root.borderColor
        visible: !root.effectsAvailable
    }

    MultiEffect {
        anchors.fill: pillSurface
        source: pillSurface
        visible: root.effectsAvailable && root.visible
        autoPaddingEnabled: true
        shadowEnabled: true
        shadowColor: Qt.rgba(0, 0, 0, root.darkMode ? 0.48 : 0.22)
        shadowOpacity: 1.0
        shadowBlur: 0.65
        blurMax: 24
        shadowHorizontalOffset: 0
        shadowVerticalOffset: 4
    }

    Column {
        id: contentColumn
        anchors.centerIn: parent
        width: Math.max(0, root.width - 2 * root.horizontalPadding)
        spacing: 1

        FileDisplayNameLabel {
            id: nameLabel
            anchors.horizontalCenter: parent.horizontalCenter
            width: Math.min(parent.width, implicitWidth)
            baseName: root.displayedBaseName
            visibleExtension: root.displayedExtension
            baseColor: colors.windowText
            extensionColor: Qt.alpha(colors.windowText, 0.52)
            font.pixelSize: 12
            font.weight: Font.Medium
            elideMode: Text.ElideMiddle
            horizontalAlignment: Text.AlignHCenter
            slideActive: root.active
        }

        Label {
            id: detailsLabel
            width: parent.width
            visible: text.length > 0
            text: root.displayedDetails
            textFormat: Text.PlainText
            color: Qt.alpha(colors.windowText, 0.56)
            font.pixelSize: 10
            elide: Text.ElideMiddle
            horizontalAlignment: Text.AlignHCenter
        }
    }
}
