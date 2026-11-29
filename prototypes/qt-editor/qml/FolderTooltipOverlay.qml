import QtQuick
import QtQuick.Controls
import QtQuick.Effects

// Obsidian-style compact floating tooltip for hovered folders in the Files sidebar.
// Displays recursive file and subfolder counts with a side-pointing arrow aligned to the hovered row.
Item {
    id: root

    property string tooltipUrl: ""
    property string text: ""
    property string arrowSide: "left" // "left" | "right"
    property real arrowCenterY: height * 0.5
    property real tooltipWidth: 120
    property real tooltipHeight: 30
    property real tooltipX: 0
    property real tooltipY: 0
    property bool isOpen: false

    readonly property real cornerRadius: 8
    readonly property real horizontalPadding: 11
    readonly property real verticalPadding: 6
    readonly property real beakSize: 10
    readonly property real arrowProtrusion: 6
    readonly property real arrowHalfHeight: 5.5

    readonly property bool isDark: palette.window.hslLightness < 0.5
    readonly property color fillColor: isDark ? "#0e0e10" : "#1c1c1e"
    readonly property color borderColor: isDark ? "#2a2a2e" : "#323236"
    readonly property color textColor: "#f5f5f7"

    readonly property real bodyX: arrowSide === "left" ? arrowProtrusion : 0
    readonly property real bodyWidth: Math.max(24, width - arrowProtrusion)
    readonly property real clampedArrowY: {
        const minY = Math.min(height * 0.5, cornerRadius + arrowHalfHeight)
        const maxY = Math.max(minY, height - minY)
        return Math.max(minY, Math.min(maxY, arrowCenterY))
    }

    x: Math.round(tooltipX)
    y: Math.round(tooltipY)
    width: Math.max(1, Math.round(tooltipWidth))
    height: Math.max(1, Math.round(tooltipHeight))
    transformOrigin: arrowSide === "left" ? Item.Left : Item.Right
    opacity: 0.0
    scale: 0.96
    visible: opacity > 0.005

    TextMetrics {
        id: labelMetrics
        font: tooltipLabel.font
    }

    function measureSize(nextText) {
        labelMetrics.text = nextText || ""
        const textWidth = Math.max(
            Math.ceil(labelMetrics.advanceWidth),
            Math.ceil(labelMetrics.boundingRect.width)
        )
        const bodyW = textWidth + horizontalPadding * 2
        const bodyH = Math.max(28, Math.ceil(labelMetrics.height) + verticalPadding * 2)
        return {
            width: bodyW + arrowProtrusion,
            height: bodyH
        }
    }

    function showTooltip(url, nextText, nextWidth, nextHeight, nextX, nextY, nextArrowSide, nextArrowCenterY) {
        const alreadyVisible = isOpen || opacity > 0.35

        hideAnim.stop()
        tooltipUrl = url || ""
        text = nextText || ""
        tooltipWidth = nextWidth > 0 ? nextWidth : 120
        tooltipHeight = nextHeight > 0 ? nextHeight : 30
        tooltipX = nextX
        tooltipY = nextY
        arrowSide = nextArrowSide === "right" ? "right" : "left"
        arrowCenterY = nextArrowCenterY
        isOpen = true

        if (!alreadyVisible) {
            showAnim.stop()
            opacity = 0.0
            scale = 0.96
            showAnim.start()
        } else if (opacity < 1.0 || scale < 1.0) {
            showAnim.stop()
            showAnim.start()
        }
    }

    function updateLayout(nextWidth, nextHeight, nextX, nextY, nextArrowSide, nextArrowCenterY) {
        if (!isOpen)
            return
        if (nextWidth > 0)
            tooltipWidth = nextWidth
        if (nextHeight > 0)
            tooltipHeight = nextHeight
        tooltipX = nextX
        tooltipY = nextY
        arrowSide = nextArrowSide === "right" ? "right" : "left"
        arrowCenterY = nextArrowCenterY
    }

    function hideTooltip(immediate) {
        showAnim.stop()
        hideAnim.stop()
        isOpen = false

        if (immediate || opacity <= 0.005) {
            opacity = 0.0
            scale = 0.96
            tooltipUrl = ""
            text = ""
            return
        }

        hideAnim.start()
    }

    ParallelAnimation {
        id: showAnim
        NumberAnimation {
            target: root
            property: "opacity"
            to: 1.0
            duration: 130
            easing.type: Easing.OutCubic
        }
        NumberAnimation {
            target: root
            property: "scale"
            to: 1.0
            duration: 130
            easing.type: Easing.OutCubic
        }
    }

    ParallelAnimation {
        id: hideAnim
        NumberAnimation {
            target: root
            property: "opacity"
            to: 0.0
            duration: 100
            easing.type: Easing.InQuad
        }
        NumberAnimation {
            target: root
            property: "scale"
            to: 0.96
            duration: 100
            easing.type: Easing.InQuad
        }
    }

    // Unified rounded pill + 45-degree rotated beak with an exact 1px outer border,
    // rendered through MultiEffect so the drop shadow wraps both the pill and beak cleanly.
    Item {
        id: bubbleSource
        anchors.fill: parent
        visible: false

        // Outer border beak.
        Rectangle {
            width: root.beakSize
            height: root.beakSize
            radius: 1.5
            rotation: 45
            antialiasing: true
            color: root.borderColor
            x: (root.arrowSide === "left"
                ? (root.bodyX + 1.5)
                : (root.bodyX + root.bodyWidth - 1.5)) - width * 0.5
            y: root.clampedArrowY - height * 0.5
        }

        // Outer border pill.
        Rectangle {
            x: root.bodyX
            y: 0
            width: root.bodyWidth
            height: root.height
            radius: root.cornerRadius
            antialiasing: true
            color: root.borderColor
        }

        // Inner fill beak (shifted inward by sqrt(2) for an exact 1px diagonal border).
        Rectangle {
            width: root.beakSize
            height: root.beakSize
            radius: 1.5
            rotation: 45
            antialiasing: true
            color: root.fillColor
            x: (root.arrowSide === "left"
                ? (root.bodyX + 1.5 + 1.414)
                : (root.bodyX + root.bodyWidth - 1.5 - 1.414)) - width * 0.5
            y: root.clampedArrowY - height * 0.5
        }

        // Inner fill pill.
        Rectangle {
            x: root.bodyX + 1
            y: 1
            width: Math.max(0, root.bodyWidth - 2)
            height: Math.max(0, root.height - 2)
            radius: Math.max(0, root.cornerRadius - 1)
            antialiasing: true
            color: root.fillColor
        }
    }

    MultiEffect {
        anchors.fill: bubbleSource
        source: bubbleSource
        visible: root.visible
        autoPaddingEnabled: true
        shadowEnabled: true
        shadowColor: Qt.rgba(0, 0, 0, root.isDark ? 0.45 : 0.28)
        shadowOpacity: 1.0
        shadowBlur: 0.75
        blurMax: 28
        shadowHorizontalOffset: 0
        shadowVerticalOffset: 4
        shadowScale: 1.0
    }

    Label {
        id: tooltipLabel
        x: root.bodyX + root.horizontalPadding
        width: Math.max(0, root.bodyWidth - root.horizontalPadding * 2)
        height: root.height
        text: root.text
        textFormat: Text.PlainText
        verticalAlignment: Text.AlignVCenter
        horizontalAlignment: Text.AlignHCenter
        color: root.textColor
        font.pixelSize: 13
        font.weight: Font.Medium
    }
}
