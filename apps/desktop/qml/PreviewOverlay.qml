import QtQuick
import QtQuick.Controls
import QtQuick.Effects
import QtQuick.Layouts
import Notes.Editor

// Floating hover preview card for workspace files.
Item {
    id: root

    property var imageStore: null
    property var fileSnapshot: null
    property string remoteImageUrl: ""
    property string previewUrl: ""
    property string previewKind: ""
    property string status: "idle" // "idle" | "loading" | "ready" | "empty" | "failed" | "tooltip"
    property string cacheKey: ""
    property int cacheRevision: 0
    property string errorMessage: ""
    readonly property string resolvedErrorMessage: errorMessage.length > 0
        ? errorMessage
        : previewKind === "markdown" ? qsTr("Failed to load Markdown")
        : previewKind === "canvas" ? qsTr("Failed to load canvas")
        : previewKind === "video" ? qsTr("Failed to load video") : qsTr("Failed to load image")

    property real cardWidth: 200
    property real cardHeight: 250
    property real cardX: 0
    property real cardY: 0
    property bool isOpen: false

    readonly property real cornerRadius: 12
    readonly property real borderWidth: 1
    readonly property real contentInset: 14
    readonly property bool isDark: palette.window.hslLightness < 0.5
    readonly property bool showsMarkdownPage: previewKind === "markdown" && status === "ready"
    readonly property bool showsTooltip: status === "tooltip"

    TextMetrics {
        id: tooltipLabelMetrics
        font: tooltipMessageLabel.font
    }

    function measureTooltipSize(nextText) {
        tooltipLabelMetrics.text = nextText || ""
        const textWidth = Math.max(
            Math.ceil(tooltipLabelMetrics.advanceWidth),
            Math.ceil(tooltipLabelMetrics.boundingRect.width)
        )
        return {
            width: Math.max(96, textWidth + 14 + 6 + 22),
            height: Math.max(28, Math.ceil(tooltipLabelMetrics.height) + 12)
        }
    }

    x: Math.round(cardX)
    y: Math.round(cardY)
    width: Math.max(1, Math.round(cardWidth))
    height: Math.max(1, Math.round(cardHeight))
    transformOrigin: Item.Center
    opacity: 0.0
    scale: 0.95
    visible: opacity > 0.005

    function showOverlay(url, kind, nextStatus, nextCacheKey, nextWidth, nextHeight, nextX, nextY, content, nextErrorMessage) {
        const sameTargetAlreadyVisible = isOpen && previewUrl === url && url.length > 0

        hideAnim.stop()
        previewUrl = url || ""
        previewKind = kind || ""
        status = nextStatus || "loading"
        cacheKey = nextCacheKey || ""
        errorMessage = nextErrorMessage || ""
        fileSnapshot = previewKind === "markdown" || previewKind === "canvas" ? content : null
        remoteImageUrl = (previewKind === "image" && content && content.remoteImageUrl) ? content.remoteImageUrl : ""
        cacheRevision += 1
        cardWidth = nextWidth > 0 ? nextWidth : 200
        cardHeight = nextHeight > 0 ? nextHeight : 250
        cardX = nextX
        cardY = nextY
        isOpen = true
        if (!sameTargetAlreadyVisible) {
            showAnim.stop()
            opacity = 0.0
            scale = 0.95
            showAnim.start()
        }

        if (previewKind === "video" && status === "ready")
            Qt.callLater(playGlyphCanvas.requestPaint)
    }

    function updatePosition(nextX, nextY) {
        if (!isOpen)
            return
        cardX = nextX
        cardY = nextY
    }

    function hideOverlay(immediate) {
        showAnim.stop()
        hideAnim.stop()
        isOpen = false
        if (immediate || opacity <= 0.005) {
            opacity = 0.0
            scale = 0.95
            previewUrl = ""
            previewKind = ""
            status = "idle"
            cacheKey = ""
            errorMessage = ""
            fileSnapshot = null
            remoteImageUrl = ""
            return
        }

        // Preserve displayed content while fading out (mirrors AppKit hideImagePreview(immediate: false)).
        hideAnim.start()
    }

    ParallelAnimation {
        id: showAnim
        NumberAnimation {
            target: root
            property: "opacity"
            to: 1.0
            duration: 200
            easing.type: Easing.InOutQuad
        }
        NumberAnimation {
            target: root
            property: "scale"
            to: 1.0
            duration: 200
            easing.type: Easing.InOutQuad
        }
    }

    ParallelAnimation {
        id: hideAnim
        onFinished: {
            root.fileSnapshot = null
            root.remoteImageUrl = ""
            root.errorMessage = ""
        }
        NumberAnimation {
            target: root
            property: "opacity"
            to: 0.0
            duration: 150
            easing.type: Easing.InOutQuad
        }
        NumberAnimation {
            target: root
            property: "scale"
            to: 0.95
            duration: 150
            easing.type: Easing.InOutQuad
        }
    }

    // Card background with cornerRadius 12, rendered together with its drop shadow via
    // MultiEffect (black 30%, radius 20, y 10). File previews always sit on solid black or
    // white, matching the markdown page snapshots, whatever the window style.
    Rectangle {
        id: cardBackground
        anchors.fill: parent
        radius: root.showsTooltip ? root.height / 2 : root.cornerRadius
        color: root.showsTooltip ? (root.isDark ? "#0e0e10" : "#1c1c1e")
            : root.isDark ? "black" : "white"
        antialiasing: true
        visible: root.previewKind === "canvas" || (root.previewKind === "markdown" && !root.showsMarkdownPage)
    }

    MultiEffect {
        anchors.fill: cardBackground
        source: cardBackground
        visible: root.visible && !root.showsMarkdownPage
        autoPaddingEnabled: true
        shadowEnabled: true
        shadowColor: Qt.rgba(0, 0, 0, 0.30)
        shadowOpacity: 1.0
        shadowBlur: 1.0
        blurMax: 40
        shadowHorizontalOffset: 0
        shadowVerticalOffset: 10
        shadowScale: 1.0
    }

    // Image or video poster frame content (clipped cleanly to rounded corners with aspect-fit preservation).
    RoundedMediaImage {
        id: imageContent
        anchors.fill: parent
        visible: (root.previewKind === "image" || root.previewKind === "video")
                 && root.status === "ready" && root.cacheKey.length > 0
        store: root.imageStore
        cacheKey: root.cacheKey
        cornerRadius: root.cornerRadius
        revision: root.cacheRevision
        preserveAspectFit: true
    }

    Item {
        id: remoteImageContent
        anchors.fill: parent
        visible: root.previewKind === "image"
                 && root.status === "ready"
                 && root.cacheKey.length === 0
                 && root.remoteImageUrl.length > 0
        readonly property bool useMask: visible
            && remoteImage.status === Image.Ready
            && GraphicsInfo.api !== GraphicsInfo.Software

        Image {
            id: remoteImage
            anchors.fill: parent
            source: root.remoteImageUrl
            fillMode: Image.PreserveAspectFit
            asynchronous: true
            autoTransform: true
            cache: true
            visible: !remoteImageContent.useMask
            onStatusChanged: if (status === Image.Error && root.isOpen) root.status = "failed"
        }

        Item {
            id: remoteImageMask
            anchors.fill: parent
            visible: remoteImageContent.useMask

            Rectangle {
                anchors.centerIn: parent
                width: remoteImage.paintedWidth
                height: remoteImage.paintedHeight
                radius: root.cornerRadius
                antialiasing: true
            }
        }

        ShaderEffectSource {
            id: remoteImageMaskTexture
            sourceItem: remoteImageContent.useMask ? remoteImageMask : null
            hideSource: true
            visible: false
        }

        MultiEffect {
            anchors.fill: parent
            source: remoteImage
            maskSource: remoteImageMaskTexture
            maskEnabled: true
            autoPaddingEnabled: false
            visible: remoteImageContent.useMask
        }
    }

    Image {
        anchors.fill: parent
        anchors.margins: root.previewKind === "canvas" ? root.contentInset : 0
        source: root.fileSnapshot?.url || ""
        visible: !!root.fileSnapshot && root.status === "ready"
        fillMode: Image.PreserveAspectFit
        // Snapshots live in the Space, so reading one can wait on its cloud provider.
        asynchronous: true
        cache: false
        onStatusChanged: if (status === Image.Error && root.isOpen) root.status = "failed"
    }

    Label {
        anchors.centerIn: parent
        visible: root.status === "empty"
        text: root.previewKind === "canvas" ? qsTr("Empty canvas") : qsTr("No text to preview")
        font.pixelSize: 11
        color: Qt.alpha(root.palette.windowText, 0.6)
    }

    // Centered video play glyph (matches RenderedMedia.qml / AppKit `play.circle.fill` styling).
    Item {
        id: videoMarker
        anchors.centerIn: parent
        visible: root.previewKind === "video" && root.status === "ready" && root.cacheKey.length > 0
        readonly property real badgeSize: Math.min(56, Math.min(root.width, root.height) * 0.30)
        width: badgeSize
        height: badgeSize

        // Subtle dark halo so the white circle stays legible on bright video frames.
        Rectangle {
            anchors.centerIn: parent
            width: parent.width + 2
            height: parent.height + 2
            radius: width / 2
            color: Qt.rgba(0, 0, 0, 0.22)
            antialiasing: true
        }

        Canvas {
            id: playGlyphCanvas
            anchors.fill: parent
            antialiasing: true
            onWidthChanged: if (width > 0 && height > 0) requestPaint()
            onHeightChanged: if (width > 0 && height > 0) requestPaint()
            onAvailableChanged: if (available && width > 0 && height > 0) requestPaint()
            onVisibleChanged: if (visible && width > 0 && height > 0) requestPaint()
            Component.onCompleted: if (width > 0 && height > 0) requestPaint()
            onPaint: {
                const ctx = getContext("2d")
                ctx.clearRect(0, 0, width, height)
                const cx = width * 0.5
                const cy = height * 0.5
                const r = Math.min(width, height) * 0.48

                // Filled white circle.
                ctx.fillStyle = "rgba(255, 255, 255, 0.96)"
                ctx.beginPath()
                ctx.arc(cx, cy, r, 0, Math.PI * 2)
                ctx.closePath()
                ctx.fill()

                // Knock out centered right-pointing play triangle (SF Symbol play.circle.fill look).
                ctx.save()
                ctx.globalCompositeOperation = "destination-out"
                ctx.fillStyle = "#000000"
                const triCenterX = cx + r * 0.08
                const triR = r * 0.44
                ctx.beginPath()
                ctx.moveTo(triCenterX - triR * 0.72, cy - triR * 0.88)
                ctx.lineTo(triCenterX + triR * 0.98, cy)
                ctx.lineTo(triCenterX - triR * 0.72, cy + triR * 0.88)
                ctx.closePath()
                ctx.fill()
                ctx.restore()
            }
        }
    }

    // Loading placeholder (mirrors AppKit PreviewLoadingView).
    ColumnLayout {
        anchors.centerIn: parent
        spacing: 8
        visible: root.status === "loading"

        BusyIndicator {
            Layout.alignment: Qt.AlignHCenter
            implicitWidth: 22
            implicitHeight: 22
            running: root.visible && root.status === "loading"
        }

        Label {
            Layout.alignment: Qt.AlignHCenter
            text: qsTr("Loading preview...")
            font.pixelSize: 11
            color: Qt.alpha(root.palette.windowText, 0.6)
        }
    }

    // Error placeholder (mirrors AppKit PreviewErrorView).
    ColumnLayout {
        anchors.centerIn: parent
        width: Math.max(40, root.width - 32)
        spacing: 8
        visible: root.status === "failed"

        Canvas {
            id: warningGlyph
            Layout.alignment: Qt.AlignHCenter
            Layout.preferredWidth: 22
            Layout.preferredHeight: 20
            antialiasing: true
            readonly property color strokeColor: Qt.alpha(root.palette.windowText, 0.6)
            onStrokeColorChanged: requestPaint()
            onVisibleChanged: if (visible) requestPaint()
            Component.onCompleted: requestPaint()
            onPaint: {
                const ctx = getContext("2d")
                ctx.clearRect(0, 0, width, height)
                ctx.strokeStyle = strokeColor
                ctx.fillStyle = strokeColor
                ctx.lineWidth = 1.6
                ctx.lineJoin = "round"
                ctx.lineCap = "round"

                ctx.beginPath()
                ctx.moveTo(11, 2.2)
                ctx.lineTo(19.8, 17.6)
                ctx.lineTo(2.2, 17.6)
                ctx.closePath()
                ctx.stroke()

                ctx.beginPath()
                ctx.moveTo(11, 7.6)
                ctx.lineTo(11, 12.2)
                ctx.stroke()

                ctx.beginPath()
                ctx.arc(11, 14.8, 1.0, 0, Math.PI * 2)
                ctx.fill()
            }
        }

        Label {
            Layout.fillWidth: true
            text: root.resolvedErrorMessage
            font.pixelSize: 11
            color: Qt.alpha(root.palette.windowText, 0.6)
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.WordWrap
        }
    }

    // Compact pill tooltip for broken media links.
    Row {
        id: tooltipRow
        anchors.centerIn: parent
        spacing: 6
        visible: root.showsTooltip

        Canvas {
            id: tooltipWarningGlyph
            anchors.verticalCenter: parent.verticalCenter
            width: 14
            height: 13
            antialiasing: true
            onVisibleChanged: if (visible) requestPaint()
            Component.onCompleted: requestPaint()
            onPaint: {
                const ctx = getContext("2d")
                ctx.clearRect(0, 0, width, height)
                ctx.strokeStyle = "#fbbf24"
                ctx.fillStyle = "#fbbf24"
                ctx.lineWidth = 1.4
                ctx.lineJoin = "round"
                ctx.lineCap = "round"

                ctx.beginPath()
                ctx.moveTo(7, 1.4)
                ctx.lineTo(12.8, 11.4)
                ctx.lineTo(1.2, 11.4)
                ctx.closePath()
                ctx.stroke()

                ctx.beginPath()
                ctx.moveTo(7, 4.9)
                ctx.lineTo(7, 7.8)
                ctx.stroke()

                ctx.beginPath()
                ctx.arc(7, 9.6, 0.75, 0, Math.PI * 2)
                ctx.fill()
            }
        }

        Text {
            id: tooltipMessageLabel
            anchors.verticalCenter: parent.verticalCenter
            text: root.resolvedErrorMessage
            textFormat: Text.PlainText
            color: "#f5f5f7"
            font.pixelSize: 12
            font.weight: Font.Medium
        }
    }

    // Subtle 1px border drawn on top of content (mirrors AppKit PreviewOverlay .overlay stroke).
    Rectangle {
        anchors.fill: parent
        visible: !root.showsMarkdownPage
        radius: root.showsTooltip ? root.height / 2 : root.cornerRadius
        color: "transparent"
        border.width: root.borderWidth
        border.color: root.showsTooltip ? Qt.alpha("white", 0.12) : Qt.alpha(root.palette.windowText, 0.10)
        antialiasing: true
    }
}
