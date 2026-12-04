import QtQuick
import Notes.Editor

Item {
    id: root

    required property url workspaceFolder
    required property string workspaceDirectory
    required property real textBaseFontSize
    readonly property real pixelRatio: 2
    readonly property real maxPreviewSize: 250
    readonly property rect bounds: renderer.item?.snapshotBounds ?? Qt.rect(0, 0, 1, 1)
    readonly property real previewScale: Math.min(1, maxPreviewSize / Math.max(1, bounds.width, bounds.height))
    readonly property int pixelWidth: Math.max(2, Math.round(bounds.width * previewScale * pixelRatio))
    readonly property int pixelHeight: Math.max(2, Math.round(bounds.height * previewScale * pixelRatio))
    readonly property real fitScale: Math.min(previewScale,
        width / Math.max(1, bounds.width), height / Math.max(1, bounds.height))
    // Sample thin strokes at the live canvas scale before reducing the finished image.
    readonly property real captureRatio: Math.max(pixelRatio,
        Math.min(pixelRatio / fitScale, 4096 / Math.max(width, height)))
    readonly property string style: JSON.stringify([
        palette.window.toString(), palette.base.toString(), palette.text.toString(),
        textBaseFontSize, MarkdownEditorSettings.textScale, maxPreviewSize, pixelRatio
    ])
    property var queue: []
    property var job: null
    property double deadline: 0

    signal snapshotReady(string fileUrl, var snapshot)

    // Keep the render surface in the scene for grabToImage, outside the visible window.
    x: -width - 1
    width: pixelWidth / pixelRatio
    height: pixelHeight / pixelRatio

    CanvasFile { id: cache }

    function cached(fileUrl) {
        const cached = cache.cachedSnapshot(fileUrl, workspaceFolder, style)
        if (!cached)
            return null
        return cached === "empty" ? { status: "empty" } : JSON.parse(cached)
    }

    function preview(fileUrl) {
        const snapshot = cached(fileUrl)
        if (snapshot)
            return snapshot
        queueCapture(fileUrl, true)
        return { status: "loading" }
    }

    function queueCapture(fileUrl, priority = false) {
        if (!fileUrl || (priority && job?.fileUrl === fileUrl))
            return
        const index = queue.indexOf(fileUrl)
        if (index >= 0)
            queue.splice(index, 1)
        if (priority)
            queue.unshift(fileUrl)
        else
            queue.push(fileUrl)
        Qt.callLater(startNext)
    }

    function startNext() {
        if (job || !queue.length)
            return
        const fileUrl = queue.shift()
        const snapshot = cached(fileUrl)
        if (snapshot) {
            snapshotReady(fileUrl, snapshot)
            Qt.callLater(startNext)
            return
        }
        job = { fileUrl, style, revision: "" }
        renderer.active = true
    }

    function finish(snapshot) {
        const fileUrl = job.fileUrl
        job = null
        renderer.active = false
        if (snapshot)
            snapshotReady(fileUrl, snapshot)
        Qt.callLater(startNext)
    }

    function capture() {
        const view = renderer.item
        const size = Qt.size(pixelWidth, pixelHeight)
        const captureSize = Qt.size(Math.round(width * captureRatio), Math.round(height * captureRatio))
        const started = grabToImage(grab => {
            if (!job.revision) {
                finish({ status: "failed" })
                return
            }
            if (view.snapshotRevision() !== job.revision || style !== job.style) {
                const fileUrl = job.fileUrl
                finish()
                queueCapture(fileUrl, true)
                return
            }
            const url = view.saveSnapshot(grab.image, job.revision, job.style, size.width, size.height)
            if (!view.cards.length) {
                finish({ status: "empty" })
            } else {
                // The grab keeps its temporary URL alive if the workspace is read-only.
                const snapshot = { status: "ready", url: url || grab.url,
                    pixelWidth: size.width, pixelHeight: size.height }
                if (!url)
                    snapshot.grab = grab
                finish(snapshot)
            }
        }, captureSize)
        if (!started)
            finish({ status: "failed" })
    }

    Timer {
        id: waitForCards
        interval: 35
        repeat: true
        onTriggered: {
            const ready = renderer.item.snapshotReady()
            if (ready) {
                stop()
                renderer.item.updateSnapshotBounds()
                root.capture()
            } else if (Date.now() >= root.deadline) {
                stop()
                root.finish({ status: "failed" })
            }
        }
    }

    Loader {
        id: renderer
        // Render the live card geometry at 100% and scale the entire scene into the preview.
        width: Math.max(root.bounds.width, root.width / root.fitScale)
        height: Math.max(root.bounds.height, root.height / root.fitScale)
        scale: root.fitScale
        transformOrigin: Item.TopLeft
        x: (root.width - width * scale) / 2
        y: (root.height - height * scale) / 2
        asynchronous: true
        active: false
        sourceComponent: CanvasTabView {
            snapshotMode: true
            snapshotPixelScale: root.fitScale * root.captureRatio
            workspaceFolder: root.workspaceFolder
            workspaceDirectory: root.workspaceDirectory
            textBaseFontSize: root.textBaseFontSize
        }
        onLoaded: {
            if (!item.loadFile(root.job.fileUrl, true)) {
                root.finish({ status: "failed" })
                return
            }
            root.job.revision = item.snapshotSourceRevision
            // Video posters share a decoder and may each need a few seconds to settle.
            const videos = item.cards.filter(card => card.kind === "video").length
            root.deadline = Date.now() + 6000 + 4000 * videos
            waitForCards.start()
        }
        onStatusChanged: if (status === Loader.Error) root.finish({ status: "failed" })
    }
}
