import QtQuick
import QtQuick.Controls
import QtQuick.Effects
import QtQuick.Layouts
import Notes.Editor

// Floating hover preview card matching AppKit's PreviewOverlay + ImagePreviewOverlay styling.
// Designed as a reusable container shell so additional file types (markdown, video, etc.)
// can plug into content renderers alongside image previews.
Item {
    id: root

    property var imageStore: null
    property string previewUrl: ""
    property string previewKind: ""
    property string status: "idle" // "idle" | "loading" | "ready" | "failed"
    property string cacheKey: ""
    property int cacheRevision: 0
    property string errorMessage: qsTr("Failed to load image")

    property real cardWidth: 200
    property real cardHeight: 250
    property real cardX: 0
    property real cardY: 0
    property bool isOpen: false

    readonly property real cornerRadius: 12
    readonly property real borderWidth: 1

    x: Math.round(cardX)
    y: Math.round(cardY)
    width: Math.max(1, Math.round(cardWidth))
    height: Math.max(1, Math.round(cardHeight))
    transformOrigin: Item.Center
    opacity: 0.0
    scale: 0.95
    visible: opacity > 0.005

    function showOverlay(url, kind, nextStatus, nextCacheKey, nextWidth, nextHeight, nextX, nextY) {
        const sameTargetAlreadyVisible = isOpen && previewUrl === url && url.length > 0

        hideAnim.stop()
        previewUrl = url || ""
        previewKind = kind || ""
        status = nextStatus || "loading"
        cacheKey = nextCacheKey || ""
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

    // Card background (AppKit: NSColor.windowBackgroundColor with cornerRadius 12),
    // rendered together with its drop shadow via MultiEffect (black 30%, radius 20, y 10).
    Rectangle {
        id: cardBackground
        anchors.fill: parent
        radius: root.cornerRadius
        color: root.palette.window
        antialiasing: true
        visible: false
    }

    MultiEffect {
        anchors.fill: cardBackground
        source: cardBackground
        visible: root.visible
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

    // Image content (clipped cleanly to rounded corners with aspect-fit preservation).
    RoundedMediaImage {
        id: imageContent
        anchors.fill: parent
        visible: root.previewKind === "image" && root.status === "ready" && root.cacheKey.length > 0
        store: root.imageStore
        cacheKey: root.cacheKey
        cornerRadius: root.cornerRadius
        revision: root.cacheRevision
        preserveAspectFit: true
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
            text: root.errorMessage
            font.pixelSize: 11
            color: Qt.alpha(root.palette.windowText, 0.6)
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.WordWrap
        }
    }

    // Subtle 1px border drawn on top of content (mirrors AppKit PreviewOverlay .overlay stroke).
    Rectangle {
        anchors.fill: parent
        radius: root.cornerRadius
        color: "transparent"
        border.width: root.borderWidth
        border.color: Qt.alpha(root.palette.windowText, 0.10)
        antialiasing: true
    }
}
