import QtQuick

Rectangle {
    id: tooltip

    required property Item anchorItem
    required property var hoverHost
    property string hoverSource
    required property string hoverKey
    required property string text
    property var shortcut
    property bool aboveAnchor: false
    property bool hovered: false
    property bool shown: false
    property string displayedText

    // Track the anchor through the window's moving, scaled, and clipped layout items.
    readonly property rect anchorRect: {
        if (!anchorItem || !parent)
            return Qt.rect(0, 0, 0, 0);
        for (let item = anchorItem; item && item !== parent; item = item.parent) {
            void item.x;
            void item.y;
            void item.scale;
        }
        const topLeft = anchorItem.mapToItem(parent, 0, 0);
        const bottomRight = anchorItem.mapToItem(parent, anchorItem.width, anchorItem.height);
        return Qt.rect(
            Math.min(topLeft.x, bottomRight.x),
            Math.min(topLeft.y, bottomRight.y),
            Math.abs(bottomRight.x - topLeft.x),
            Math.abs(bottomRight.y - topLeft.y)
        );
    }

    onHoveredChanged: {
        if (hoverHost)
            hoverHost.updateButtonTooltipHover(tooltip);
    }

    onShownChanged: {
        if (shown)
            displayedText = text;
    }

    Component.onDestruction: {
        if (hoverHost && (hovered || shown)) {
            hovered = false;
            shown = false;
        }
    }

    parent: anchorItem.Window.window ? anchorItem.Window.window.contentItem : null
    z: 1001
    x: parent ? Math.round(Math.max(8, Math.min(anchorRect.x + (anchorRect.width - width) / 2,
                                                 parent.width - width - 8))) : 0
    y: Math.round(aboveAnchor ? anchorRect.y - height - 5 : anchorRect.y + anchorRect.height + 5)
    width: tooltipRow.implicitWidth + 20
    height: Math.max(28, tooltipRow.implicitHeight + 8)
    radius: height / 2
    color: palette.window.hslLightness < 0.5 ? "#0e0e10" : "#1c1c1e"
    border.color: Qt.alpha("white", 0.12)
    enabled: false
    visible: shown || opacity > 0
    transformOrigin: aboveAnchor ? Item.Bottom : Item.Top
    opacity: shown ? 1 : 0
    scale: shown ? 1 : 0.96

    Behavior on opacity {
        NumberAnimation {
            duration: tooltip.shown ? 130 : 100
            easing.type: tooltip.shown ? Easing.OutCubic : Easing.InQuad
        }
    }

    Behavior on scale {
        NumberAnimation {
            duration: tooltip.shown ? 130 : 100
            easing.type: tooltip.shown ? Easing.OutCubic : Easing.InQuad
        }
    }

    Shortcut {
        id: shortcutDisplay
        sequences: tooltip.shortcut ? [tooltip.shortcut] : []
        enabled: false
    }

    Row {
        id: tooltipRow
        anchors.centerIn: parent
        spacing: 7

        Text {
            anchors.verticalCenter: parent.verticalCenter
            text: tooltip.displayedText
            textFormat: Text.PlainText
            color: "#f5f5f7"
            font.pixelSize: 12
            font.weight: Font.Medium
        }

        Rectangle {
            anchors.verticalCenter: parent.verticalCenter
            visible: shortcutLabel.text.length > 0
            width: shortcutLabel.implicitWidth + 12
            height: shortcutLabel.implicitHeight + 4
            radius: height / 2
            color: Qt.alpha("white", 0.14)

            Text {
                id: shortcutLabel
                anchors.centerIn: parent
                text: shortcutDisplay.nativeText
                textFormat: Text.PlainText
                color: "#f5f5f7"
                font.pixelSize: 11
            }
        }
    }
}
