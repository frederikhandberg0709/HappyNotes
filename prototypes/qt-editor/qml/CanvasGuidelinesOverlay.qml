pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Shapes

// Renders Figma-style alignment lines, intersection markers, equal-spacing badges,
// and Option/Alt-hover distance measurements in viewport coordinates.
Item {
    id: overlay

    property real offsetX: 0
    property real offsetY: 0
    property real zoom: 1
    property var alignmentGuides: []
    property var spacingGuides: []
    property var targetRect: null
    property color guideColor: "#F24822"

    readonly property bool hasGuides: alignmentGuides.length > 0 || spacingGuides.length > 0 || targetRect !== null

    enabled: false
    visible: hasGuides
    clip: true

    function toScreenX(worldX) {
        return offsetX + worldX * zoom
    }

    function toScreenY(worldY) {
        return offsetY + worldY * zoom
    }

    // Highlight outline around the hovered target object during Alt/Option distance inspection.
    Rectangle {
        visible: overlay.targetRect !== null
        x: overlay.targetRect ? Math.round(overlay.toScreenX(overlay.targetRect.x)) : 0
        y: overlay.targetRect ? Math.round(overlay.toScreenY(overlay.targetRect.y)) : 0
        width: overlay.targetRect ? Math.max(1, Math.round(overlay.targetRect.width * overlay.zoom)) : 0
        height: overlay.targetRect ? Math.max(1, Math.round(overlay.targetRect.height * overlay.zoom)) : 0
        color: "transparent"
        border.width: 1
        border.color: overlay.guideColor
    }

    // Alignment guidelines with Figma-style 'x' intersection markers.
    Repeater {
        model: overlay.alignmentGuides

        Item {
            id: alignItem
            required property var modelData
            readonly property bool isVertical: modelData.orientation === "vertical"
            readonly property real posScreen: Math.round(isVertical
                ? overlay.toScreenX(modelData.position)
                : overlay.toScreenY(modelData.position))
            readonly property real startScreen: Math.round(isVertical
                ? overlay.toScreenY(modelData.start)
                : overlay.toScreenX(modelData.start))
            readonly property real endScreen: Math.round(isVertical
                ? overlay.toScreenY(modelData.end)
                : overlay.toScreenX(modelData.end))

            Rectangle {
                color: overlay.guideColor
                x: alignItem.isVertical ? alignItem.posScreen : Math.min(alignItem.startScreen, alignItem.endScreen)
                y: alignItem.isVertical ? Math.min(alignItem.startScreen, alignItem.endScreen) : alignItem.posScreen
                width: alignItem.isVertical ? 1 : Math.max(1, Math.abs(alignItem.endScreen - alignItem.startScreen))
                height: alignItem.isVertical ? Math.max(1, Math.abs(alignItem.endScreen - alignItem.startScreen)) : 1
            }

            Repeater {
                model: alignItem.modelData.markers || []

                Item {
                    id: marker
                    required property real modelData
                    readonly property real alongScreen: Math.round(alignItem.isVertical
                        ? overlay.toScreenY(modelData)
                        : overlay.toScreenX(modelData))
                    x: (alignItem.isVertical ? alignItem.posScreen : alongScreen) + 0.5
                    y: (alignItem.isVertical ? alongScreen : alignItem.posScreen) + 0.5

                    Rectangle {
                        x: -3.25
                        y: -0.5
                        width: 6.5
                        height: 1
                        rotation: 45
                        antialiasing: true
                        color: overlay.guideColor
                    }

                    Rectangle {
                        x: -3.25
                        y: -0.5
                        width: 6.5
                        height: 1
                        rotation: -45
                        antialiasing: true
                        color: overlay.guideColor
                    }
                }
            }
        }
    }

    // Equal-spacing and distance-measurement guidelines with end-cap ticks and pill badges.
    Repeater {
        model: overlay.spacingGuides

        Item {
            id: spaceItem
            required property var modelData
            readonly property bool isHorizontal: modelData.orientation === "horizontal"
            readonly property real startScreen: Math.round(isHorizontal
                ? overlay.toScreenX(modelData.start)
                : overlay.toScreenY(modelData.start))
            readonly property real endScreen: Math.round(isHorizontal
                ? overlay.toScreenX(modelData.end)
                : overlay.toScreenY(modelData.end))
            readonly property real crossScreen: Math.round(isHorizontal
                ? overlay.toScreenY(modelData.crossPosition)
                : overlay.toScreenX(modelData.crossPosition))
            readonly property real spanLength: Math.abs(endScreen - startScreen)
            readonly property real minScreen: Math.min(startScreen, endScreen)
            readonly property real maxScreen: Math.max(startScreen, endScreen)
            readonly property real midScreen: (minScreen + maxScreen) / 2
            readonly property var ext: modelData.extension || null

            // Optional dashed extension line when measuring diagonally offset objects.
            Shape {
                id: extShape
                visible: spaceItem.ext !== null
                readonly property bool extVertical: spaceItem.ext?.orientation === "vertical"
                readonly property real extPos: spaceItem.ext
                    ? Math.round(extVertical ? overlay.toScreenX(spaceItem.ext.position) : overlay.toScreenY(spaceItem.ext.position)) + 0.5
                    : 0
                readonly property real extStart: spaceItem.ext
                    ? Math.round(extVertical ? overlay.toScreenY(spaceItem.ext.start) : overlay.toScreenX(spaceItem.ext.start)) + 0.5
                    : 0
                readonly property real extEnd: spaceItem.ext
                    ? Math.round(extVertical ? overlay.toScreenY(spaceItem.ext.end) : overlay.toScreenX(spaceItem.ext.end)) + 0.5
                    : 0

                ShapePath {
                    fillColor: "transparent"
                    strokeColor: Qt.alpha(overlay.guideColor, 0.72)
                    strokeWidth: 1
                    strokeStyle: ShapePath.DashLine
                    dashPattern: [3, 3]
                    startX: extShape.extVertical ? extShape.extPos : extShape.extStart
                    startY: extShape.extVertical ? extShape.extStart : extShape.extPos
                    PathLine {
                        x: extShape.extVertical ? extShape.extPos : extShape.extEnd
                        y: extShape.extVertical ? extShape.extEnd : extShape.extPos
                    }
                }
            }

            // Gap line.
            Rectangle {
                color: overlay.guideColor
                x: spaceItem.isHorizontal ? spaceItem.minScreen : spaceItem.crossScreen
                y: spaceItem.isHorizontal ? spaceItem.crossScreen : spaceItem.minScreen
                width: spaceItem.isHorizontal ? Math.max(1, spaceItem.spanLength) : 1
                height: spaceItem.isHorizontal ? 1 : Math.max(1, spaceItem.spanLength)
            }

            // Start end-cap tick.
            Rectangle {
                color: overlay.guideColor
                x: spaceItem.isHorizontal ? spaceItem.minScreen : spaceItem.crossScreen - 3
                y: spaceItem.isHorizontal ? spaceItem.crossScreen - 3 : spaceItem.minScreen
                width: spaceItem.isHorizontal ? 1 : 7
                height: spaceItem.isHorizontal ? 7 : 1
            }

            // End end-cap tick.
            Rectangle {
                color: overlay.guideColor
                x: spaceItem.isHorizontal ? spaceItem.maxScreen : spaceItem.crossScreen - 3
                y: spaceItem.isHorizontal ? spaceItem.crossScreen - 3 : spaceItem.maxScreen
                width: spaceItem.isHorizontal ? 1 : 7
                height: spaceItem.isHorizontal ? 7 : 1
            }

            // Distance value pill badge.
            Rectangle {
                id: pill
                readonly property string distanceText: String(Math.round(spaceItem.modelData.distance))
                readonly property bool fitsInside: spaceItem.isHorizontal
                    ? spaceItem.spanLength >= width + 10
                    : spaceItem.spanLength >= height + 10

                width: Math.max(18, distanceLabel.implicitWidth + 8)
                height: 16
                radius: 3
                color: overlay.guideColor
                x: spaceItem.isHorizontal
                    ? Math.round(spaceItem.midScreen - width / 2)
                    : (fitsInside ? Math.round(spaceItem.crossScreen - width / 2 + 0.5)
                        : Math.round(spaceItem.crossScreen + 6))
                y: spaceItem.isHorizontal
                    ? (fitsInside ? Math.round(spaceItem.crossScreen - height / 2 + 0.5)
                        : Math.round(spaceItem.crossScreen + 6))
                    : Math.round(spaceItem.midScreen - height / 2)

                Text {
                    id: distanceLabel
                    anchors.centerIn: parent
                    text: pill.distanceText
                    textFormat: Text.PlainText
                    color: "white"
                    font.pixelSize: 10
                    font.weight: Font.DemiBold
                    font.features: { "tnum": 1 }
                }
            }
        }
    }
}
