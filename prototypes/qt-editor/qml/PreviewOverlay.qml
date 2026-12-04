import QtQuick
import QtQuick.Controls
import QtQuick.Effects
import QtQuick.Layouts
import Notes.Editor
import "markdownPreview.js" as MarkdownPreview

// Floating hover preview card for workspace files.
Item {
    id: root

    property var imageStore: null
    property url workspaceFolder
    property string workspaceDirectory: ""
    property real canvasTextBaseFontSize: 13
    property string previewUrl: ""
    property string previewKind: ""
    property string status: "idle" // "idle" | "loading" | "ready" | "empty" | "failed"
    property string cacheKey: ""
    property int cacheRevision: 0
    property string markdownHtml: ""
    property var markdownPreview: null
    property var markdownTags: []
    property int markdownGeneration: 0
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

    x: Math.round(cardX)
    y: Math.round(cardY)
    width: Math.max(1, Math.round(cardWidth))
    height: Math.max(1, Math.round(cardHeight))
    transformOrigin: Item.Center
    opacity: 0.0
    scale: 0.95
    visible: opacity > 0.005

    MediaImageStore {
        id: markdownMediaStore
        onMediaUpdated: (generation, key) => {
            if (generation === root.markdownGeneration && root.isOpen)
                root.updateMarkdownAttachments(key)
        }
    }

    function updateMarkdownAttachments(key) {
        if (!markdownPreview)
            return

        const dpr = root.Window.window?.screen?.devicePixelRatio || 1
        const html = MarkdownPreview.render(markdownPreview, markdownTags, markdownMediaStore,
            markdownGeneration, cardWidth - 2 * contentInset, dpr, key)
        if (html !== null)
            markdownHtml = html
    }

    function showOverlay(url, kind, nextStatus, nextCacheKey, nextWidth, nextHeight, nextX, nextY, fileUrl, nextMarkdownPreview) {
        const sameTargetAlreadyVisible = isOpen && previewUrl === url && url.length > 0

        hideAnim.stop()
        previewUrl = url || ""
        previewKind = kind || ""
        status = nextStatus || "loading"
        cacheKey = nextCacheKey || ""
        markdownPreview = nextMarkdownPreview || null
        markdownTags = []
        markdownHtml = ""
        cacheRevision += 1
        cardWidth = nextWidth > 0 ? nextWidth : 200
        cardHeight = nextHeight > 0 ? nextHeight : 250
        cardX = nextX
        cardY = nextY
        isOpen = true
        if (previewKind === "canvas") {
            canvasContent.fileUrl = fileUrl
            if (canvasContent.active)
                canvasContent.loadPreview()
            else
                canvasContent.active = true
        } else {
            canvasContent.active = false
        }
        if (markdownPreview && status === "ready") {
            markdownMediaStore.setNoteGeneration(++markdownGeneration)
            updateMarkdownAttachments("")
        }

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
        if (markdownPreview) {
            markdownMediaStore.setNoteGeneration(++markdownGeneration)
            markdownPreview = null
            markdownTags = []
        }

        if (immediate || opacity <= 0.005) {
            opacity = 0.0
            scale = 0.95
            previewUrl = ""
            previewKind = ""
            status = "idle"
            cacheKey = ""
            markdownHtml = ""
            canvasContent.active = false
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
        onFinished: canvasContent.active = false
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
        visible: root.previewKind === "markdown" || root.previewKind === "canvas"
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

    Text {
        anchors.fill: parent
        anchors.topMargin: root.contentInset
        anchors.leftMargin: root.contentInset
        anchors.rightMargin: root.contentInset
        enabled: false
        visible: root.previewKind === "markdown" && root.status === "ready"
        text: root.markdownHtml
        textFormat: Text.RichText
        wrapMode: Text.Wrap
        color: root.palette.windowText
        clip: true
    }

    Loader {
        id: canvasContent
        property url fileUrl
        anchors.fill: parent
        anchors.margins: root.contentInset
        active: false
        asynchronous: true
        visible: active && root.status === "ready"
        enabled: false

        function loadPreview() {
            if (root.isOpen && item) {
                const loaded = item.loadFile(fileUrl, true)
                root.status = loaded ? (item.cards.length > 0 ? "ready" : "empty") : "failed"
            }
        }

        onLoaded: loadPreview()
        onStatusChanged: if (status === Loader.Error && root.isOpen) root.status = "failed"

        sourceComponent: CanvasTabView {
            hoverPreview: true
            workspaceFolder: root.workspaceFolder
            workspaceDirectory: root.workspaceDirectory
            textBaseFontSize: root.canvasTextBaseFontSize
        }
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
