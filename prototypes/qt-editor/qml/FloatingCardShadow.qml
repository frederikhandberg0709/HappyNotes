import QtQuick
import QtQuick.Effects

// Drop shadow for a floating card. MultiEffect draws its source along with the
// shadow, so when hollow is set the card's own area is cut out again: a
// translucent card on top then shows what is behind the window, not a solid fill.
Item {
    id: root

    property real cornerRadius: 0
    // Fills the card's area when not hollow.
    property color fillColor: "#000000"
    property bool hollow: false
    property color shadowColor: "#000000"
    property real shadowBlur: 0.78
    property int blurMax: 24
    property real shadowVerticalOffset: 6

    // Room for the shadow around the card, so the hollow layer doesn't clip it.
    readonly property real shadowPadding: blurMax + Math.abs(shadowVerticalOffset) + 8

    Item {
        id: shadowLayer
        x: -root.shadowPadding
        y: -root.shadowPadding
        width: root.width + root.shadowPadding * 2
        height: root.height + root.shadowPadding * 2
        layer.enabled: root.hollow
        layer.effect: MultiEffect {
            maskEnabled: true
            maskInverted: true
            maskSource: cardCutout
        }

        Rectangle {
            id: emitter
            x: root.shadowPadding
            y: root.shadowPadding
            width: root.width
            height: root.height
            radius: root.cornerRadius
            color: root.fillColor
            antialiasing: true
            visible: false
        }

        MultiEffect {
            anchors.fill: emitter
            source: emitter
            autoPaddingEnabled: true
            shadowEnabled: true
            shadowColor: root.shadowColor
            shadowOpacity: 1.0
            shadowBlur: root.shadowBlur
            blurMax: root.blurMax
            shadowHorizontalOffset: 0
            shadowVerticalOffset: root.shadowVerticalOffset
            shadowScale: 1.0
        }
    }

    Item {
        id: cardCutout
        x: shadowLayer.x
        y: shadowLayer.y
        width: shadowLayer.width
        height: shadowLayer.height
        visible: false
        layer.enabled: root.hollow

        Rectangle {
            x: root.shadowPadding
            y: root.shadowPadding
            width: root.width
            height: root.height
            radius: root.cornerRadius
            antialiasing: true
            color: "#ffffff"
        }
    }
}
