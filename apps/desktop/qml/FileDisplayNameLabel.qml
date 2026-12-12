import QtQuick
import QtQuick.Controls

Item {
    id: root

    property string baseName: ""
    property string visibleExtension: ""
    property int elideMode: Text.ElideMiddle
    property alias font: baseLabel.font
    property color baseColor: baseLabel.palette.windowText
    property color extensionColor: Qt.alpha(baseLabel.palette.windowText, 0.42)
    property int horizontalAlignment: Text.AlignLeft
    property int verticalAlignment: Text.AlignVCenter
    property bool slideActive: false
    property int slideDelay: 550
    property real slideSpeed: 38
    property int slideEdgePause: 900

    readonly property string fullText: baseName + visibleExtension
    readonly property bool hasExtension: visibleExtension.length > 0
    readonly property real fullContentWidth: fullBaseLabel.implicitWidth
        + (hasExtension ? fullExtLabel.implicitWidth : 0)
    readonly property real overflowWidth: width > 0 ? Math.max(0, fullContentWidth - width) : 0
    readonly property bool canSlide: width > 0 && fullText.length > 0 && overflowWidth > 0.5
    readonly property real slideDistance: canSlide ? Math.ceil(overflowWidth) + 2 : 0
    readonly property int slideTravelDuration: Math.max(
        450, Math.round((slideDistance / Math.max(1, slideSpeed)) * 1000))
    readonly property int slideReturnDuration: Math.max(
        400, Math.round((slideDistance / Math.max(1, slideSpeed * 1.25)) * 1000))
    readonly property bool windowActive: !Window.window || Window.window.active
    readonly property bool wantsSlide: slideActive && canSlide && visible && windowActive

    property bool isSliding: false
    property real slideOffset: 0

    readonly property string elidedPlainText: {
        if (!hasExtension || width <= 0 || fullText.length === 0)
            return fullText
        const naturalWidth = fontMetrics.advanceWidth(baseName)
            + fontMetrics.advanceWidth(visibleExtension)
        if (naturalWidth <= width)
            return fullText
        return fontMetrics.elidedText(fullText, elideMode, Math.max(0, width - 1))
    }

    readonly property var elidedParts: hasExtension
        ? splitElidedParts(elidedPlainText)
        : ({ base: fullText, ext: "" })

    readonly property bool truncated: hasExtension
        ? (width > 0 && elidedPlainText !== fullText)
        : baseLabel.truncated

    implicitWidth: Math.ceil(fontMetrics.advanceWidth(fullText))
    implicitHeight: Math.max(baseLabel.implicitHeight, Math.ceil(fontMetrics.height))
    clip: true

    function splitElidedParts(elided) {
        const baseLen = baseName.length
        const totalLen = fullText.length
        if (elided.length === 0)
            return { base: "", ext: "" }
        if (elided === fullText)
            return { base: baseName, ext: visibleExtension }

        if (elideMode === Text.ElideMiddle) {
            let splitPos = -1
            let bestDist = 1e9
            const mid = (elided.length - 1) / 2
            for (let i = 0; i < elided.length; ++i) {
                if (elided.charCodeAt(i) !== 0x2026)
                    continue
                const leftLen = i
                const rightLen = elided.length - i - 1
                if (leftLen + rightLen >= totalLen)
                    continue
                if (fullText.slice(0, leftLen) === elided.slice(0, i)
                        && fullText.slice(totalLen - rightLen) === elided.slice(i + 1)) {
                    const dist = Math.abs(i - mid)
                    if (dist < bestDist) {
                        bestDist = dist
                        splitPos = i
                    }
                }
            }
            if (splitPos >= 0) {
                const left = elided.slice(0, splitPos)
                const right = elided.slice(splitPos + 1)
                const rightStart = totalLen - right.length
                if (left.length < baseLen) {
                    const rightBase = rightStart < baseLen
                        ? right.slice(0, baseLen - rightStart)
                        : ""
                    const rightExt = rightStart < baseLen
                        ? right.slice(baseLen - rightStart)
                        : right
                    return { base: left + "\u2026" + rightBase, ext: rightExt }
                }
                return {
                    base: left.slice(0, baseLen),
                    ext: left.slice(baseLen) + "\u2026" + right
                }
            }
            return { base: elided, ext: "" }
        }

        // Tail elide (Text.ElideRight) or fallback.
        const hasTrailingEllipsis = elided.charCodeAt(elided.length - 1) === 0x2026
        const keptLen = hasTrailingEllipsis ? elided.length - 1 : elided.length
        if (keptLen < baseLen)
            return { base: elided, ext: "" }
        return {
            base: elided.slice(0, baseLen),
            ext: elided.slice(baseLen)
        }
    }

    function stopSliding() {
        slideDelayTimer.stop()
        slideAnimation.stop()
        isSliding = false
        slideOffset = 0
    }

    function syncSliding() {
        if (!wantsSlide) {
            stopSliding()
            return
        }
        if (!isSliding && !slideDelayTimer.running)
            slideDelayTimer.restart()
    }

    onWantsSlideChanged: syncSliding()

    onFullTextChanged: {
        stopSliding()
        if (wantsSlide)
            slideDelayTimer.restart()
    }

    onSlideDistanceChanged: {
        if (!isSliding)
            return
        if (!wantsSlide) {
            stopSliding()
            return
        }
        slideAnimation.stop()
        slideOffset = 0
        slideAnimation.start()
    }

    Component.onDestruction: stopSliding()

    FontMetrics {
        id: fontMetrics
        font: baseLabel.font
    }

    Timer {
        id: slideDelayTimer
        interval: root.slideDelay
        repeat: false
        onTriggered: {
            if (!root.wantsSlide)
                return
            root.slideOffset = 0
            root.isSliding = true
            slideAnimation.restart()
        }
    }

    SequentialAnimation {
        id: slideAnimation
        loops: Animation.Infinite

        NumberAnimation {
            target: root
            property: "slideOffset"
            from: 0
            to: root.slideDistance
            duration: root.slideTravelDuration
            easing.type: Easing.InOutSine
        }

        PauseAnimation {
            duration: root.slideEdgePause
        }

        NumberAnimation {
            target: root
            property: "slideOffset"
            from: root.slideDistance
            to: 0
            duration: root.slideReturnDuration
            easing.type: Easing.InOutSine
        }

        PauseAnimation {
            duration: root.slideEdgePause
        }
    }

    Item {
        id: elidedContainer
        anchors.fill: parent
        visible: !root.isSliding

        Label {
            id: baseLabel
            anchors.left: parent.left
            anchors.leftMargin: root.hasExtension && root.horizontalAlignment === Text.AlignHCenter
                ? Math.max(0, (parent.width - implicitWidth - (extLabel.visible ? extLabel.implicitWidth : 0)) / 2)
                : 0
            anchors.top: parent.top
            anchors.bottom: parent.bottom
            width: root.hasExtension ? implicitWidth : parent.width
            text: root.hasExtension ? root.elidedParts.base : root.fullText
            textFormat: Text.PlainText
            elide: root.hasExtension ? Text.ElideNone : root.elideMode
            wrapMode: Text.NoWrap
            maximumLineCount: 1
            color: root.baseColor
            horizontalAlignment: root.horizontalAlignment
            verticalAlignment: root.verticalAlignment
        }

        Label {
            id: extLabel
            visible: root.hasExtension && root.elidedParts.ext.length > 0
            anchors.left: baseLabel.right
            anchors.top: parent.top
            anchors.bottom: parent.bottom
            font: baseLabel.font
            text: root.hasExtension ? root.elidedParts.ext : ""
            textFormat: Text.PlainText
            elide: Text.ElideNone
            wrapMode: Text.NoWrap
            maximumLineCount: 1
            color: root.extensionColor
            verticalAlignment: root.verticalAlignment
        }
    }

    Item {
        id: slidingTrack
        x: -root.slideOffset
        y: 0
        width: root.fullContentWidth
        height: parent.height
        visible: root.isSliding

        Label {
            id: fullBaseLabel
            anchors.left: parent.left
            anchors.top: parent.top
            anchors.bottom: parent.bottom
            font: baseLabel.font
            text: root.baseName
            textFormat: Text.PlainText
            elide: Text.ElideNone
            wrapMode: Text.NoWrap
            maximumLineCount: 1
            color: root.baseColor
            verticalAlignment: root.verticalAlignment
        }

        Label {
            id: fullExtLabel
            visible: root.hasExtension
            anchors.left: fullBaseLabel.right
            anchors.top: parent.top
            anchors.bottom: parent.bottom
            font: baseLabel.font
            text: root.hasExtension ? root.visibleExtension : ""
            textFormat: Text.PlainText
            elide: Text.ElideNone
            wrapMode: Text.NoWrap
            maximumLineCount: 1
            color: root.extensionColor
            verticalAlignment: root.verticalAlignment
        }
    }
}
