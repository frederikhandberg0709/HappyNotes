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

    readonly property string fullText: baseName + visibleExtension
    readonly property bool hasExtension: visibleExtension.length > 0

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

    FontMetrics {
        id: fontMetrics
        font: baseLabel.font
    }

    Label {
        id: baseLabel
        anchors.left: parent.left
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
