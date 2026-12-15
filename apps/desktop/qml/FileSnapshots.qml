import QtQuick
import Notes.Editor

Item {
    id: root

    required property url workspaceFolder
    required property string workspaceDirectory
    required property real textBaseFontSize
    required property string editorLayoutMode

    readonly property real pixelRatio: 2
    readonly property real maxPreviewSize: 250
    readonly property real a4HeightToWidth: 297 / 210
    readonly property real markdownPreviewWidth: 208
    readonly property real markdownPreviewHeight: markdownPreviewWidth * a4HeightToWidth
    readonly property bool markdown: job?.kind === "markdown"
    readonly property real noteViewportWidth: 410
    readonly property rect bounds: markdown ? Qt.rect(0, 0, noteViewportWidth, noteViewportWidth * a4HeightToWidth)
        : renderer.item?.snapshotBounds ?? Qt.rect(0, 0, 1, 1)
    readonly property real previewScale: markdown ? markdownPreviewWidth / noteViewportWidth
        : Math.min(1, maxPreviewSize / Math.max(1, bounds.width, bounds.height))
    readonly property int pixelWidth: Math.max(2, Math.round(bounds.width * previewScale * pixelRatio))
    readonly property int pixelHeight: Math.max(2, Math.round(bounds.height * previewScale * pixelRatio))
    readonly property real fitScale: Math.min(previewScale,
        width / Math.max(1, bounds.width), height / Math.max(1, bounds.height))
    // Oversample up to 2x the output snapshot resolution before downsampling into the preview card.
    readonly property real captureRatio: Math.max(pixelRatio,
        Math.min(pixelRatio / fitScale, pixelRatio * 2))
    readonly property var styleValues: [
        palette.window.toString(), palette.base.toString(), palette.text.toString(),
        textBaseFontSize, MarkdownEditorSettings.textScale, maxPreviewSize, pixelRatio
    ]
    readonly property string canvasStyle: JSON.stringify(styleValues)
    readonly property string markdownStyle: JSON.stringify(styleValues.concat([
        editorLayoutMode, noteViewportWidth, markdownPreviewWidth, AppearanceSettings.translucent,
        AppearanceSettings.panelBackgroundOpacity, palette.placeholderText.toString(),
        MarkdownEditorSettings.mediaAlignment, "solid-page-v2"
    ]))
    property var queue: []
    property var job: null
    property double deadline: 0
    property bool paused: false

    signal snapshotReady(string fileUrl, string kind, var snapshot)

    onPausedChanged: {
        if (paused)
            nextJobTimer.stop()
        else
            scheduleNext(0)
    }

    Timer {
        id: nextJobTimer
        interval: 60
        repeat: false
        onTriggered: root.startNext()
    }

    // Keep the render surface in the scene for grabToImage, outside the visible window.
    x: -width - 1
    width: pixelWidth / pixelRatio
    height: pixelHeight / pixelRatio

    CanvasFile { id: canvasCache }
    LocalNote { id: markdownCache }
    MediaImageStore { id: snapshotMediaStore }

    function styleFor(kind) {
        return kind === "markdown" ? markdownStyle : canvasStyle
    }

    // Snapshots that wait for files to download from the cloud, by the downloading file's URL.
    property var downloadWaiters: ({})

    function waitForDownload(file, fileUrl, kind) {
        const waiters = downloadWaiters[file] || []
        if (!waiters.some(waiter => waiter.fileUrl === fileUrl && waiter.kind === kind))
            waiters.push({ fileUrl, kind })
        downloadWaiters[file] = waiters
    }

    Connections {
        target: CloudFiles
        function onFileDownloaded(file, ok) {
            const waiters = root.downloadWaiters[file]
            if (!waiters)
                return
            delete root.downloadWaiters[file]
            for (const { fileUrl, kind } of waiters) {
                if (!ok) {
                    root.snapshotReady(fileUrl, kind, { status: "failed" })
                    continue
                }
                const snapshot = root.cached(fileUrl, kind)
                if (!snapshot)
                    root.queueCapture(fileUrl, kind, true)
                else if (snapshot.status !== "loading")
                    root.snapshotReady(fileUrl, kind, snapshot)
            }
        }
    }

    // Returns the stored snapshot, null when the file needs a new one, or a loading status
    // while files it needs download from the cloud; `snapshotReady` follows once they have.
    function cached(fileUrl, kind, retried = false) {
        const cache = kind === "markdown" ? markdownCache : canvasCache
        const result = cache.cachedSnapshot(fileUrl, workspaceFolder, styleFor(kind))
        if (!result)
            return null
        if (result === "empty")
            return { status: "empty" }
        const snapshot = JSON.parse(result)
        if (snapshot.status !== "download")
            return snapshot
        let downloading = false
        for (const file of snapshot.files) {
            if (!CloudFiles.ensureLocal(file)) {
                waitForDownload(file, fileUrl, kind)
                downloading = true
            }
        }
        if (downloading)
            return { status: "loading" }
        // The files finished downloading in the meantime.
        return retried ? null : cached(fileUrl, kind, true)
    }

    function preview(fileUrl, kind) {
        const snapshot = cached(fileUrl, kind)
        if (snapshot)
            return snapshot
        queueCapture(fileUrl, kind, true)
        return { status: "loading" }
    }

    function delayFor(request, afterJob = false) {
        if (!request || request.priority)
            return 0
        if (request.source === "quick-open")
            return afterJob ? 60 : 40
        return afterJob ? 150 : 1500
    }

    function scheduleNext(delayMs) {
        if (paused || job || !queue.length)
            return
        if (delayMs > 0) {
            if (!nextJobTimer.running || delayMs < nextJobTimer.interval) {
                nextJobTimer.interval = delayMs
                nextJobTimer.restart()
            }
        } else {
            nextJobTimer.stop()
            Qt.callLater(startNext)
        }
    }

    function clearSourceQueue(source) {
        if (!source || !queue.length)
            return
        queue = queue.filter(request => request.source !== source)
    }

    function queueCapture(fileUrl, kind, priority = false, source = "") {
        if (!fileUrl || (priority && job?.fileUrl === fileUrl && job?.kind === kind))
            return
        const index = queue.findIndex(request => request.fileUrl === fileUrl && request.kind === kind)
        if (index >= 0)
            queue.splice(index, 1)
        const request = { fileUrl, kind, priority: !!priority, source: source || "" }
        if (priority)
            queue.unshift(request)
        else
            queue.push(request)
        scheduleNext(delayFor(queue[0], false))
    }

    function startNext() {
        if (paused || job || !queue.length)
            return
        const { fileUrl, kind, source } = queue.shift()
        const snapshot = cached(fileUrl, kind)
        // Opening a file that is still in the cloud would freeze the app until it downloads,
        // so it renders once it has; other files render meanwhile.
        const downloading = !snapshot && !CloudFiles.ensureLocal(fileUrl)
        if (snapshot || downloading) {
            if (downloading)
                waitForDownload(fileUrl, fileUrl, kind)
            else if (snapshot.status !== "loading")
                snapshotReady(fileUrl, kind, snapshot)
            if (queue.length)
                scheduleNext(delayFor(queue[0], true))
            return
        }
        job = {
            fileUrl,
            kind,
            source: source || "",
            style: styleFor(kind),
            workspace: workspaceFolder.toString(),
            revision: ""
        }
        renderer.active = true
    }

    function finish(snapshot) {
        const { fileUrl, kind } = job
        renderer.active = false
        job = null
        if (snapshot)
            snapshotReady(fileUrl, kind, snapshot)
        if (queue.length)
            scheduleNext(delayFor(queue[0], true))
    }

    function capture() {
        const view = renderer.item
        const size = Qt.size(pixelWidth, pixelHeight)
        const captureSize = Qt.size(Math.round(width * captureRatio), Math.round(height * captureRatio))
        const started = grabToImage(grab => {
            const { fileUrl, kind, revision, style, workspace } = job
            if (!revision) {
                finish({ status: "failed" })
                return
            }
            const matches = markdown ? view.snapshotMatches(revision) : view.snapshotRevision() === revision
            if (!matches || styleFor(kind) !== style || workspaceFolder.toString() !== workspace) {
                finish()
                queueCapture(fileUrl, kind, true)
                return
            }
            const url = markdown
                ? view.saveSnapshot(grab.image, revision, style, size.width, size.height, fitScale * pixelRatio)
                : view.saveSnapshot(grab.image, revision, style, size.width, size.height)
            const empty = markdown ? view.snapshotEmpty : !view.cards.length
            if (empty) {
                finish({ status: "empty" })
            } else if (markdown && !url) {
                finish({ status: "failed" })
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
        id: waitForRender
        interval: 35
        repeat: true
        onTriggered: {
            if (renderer.item.snapshotReady()) {
                stop()
                if (!root.markdown)
                    renderer.item.updateSnapshotBounds()
                root.capture()
            } else {
                const extraTime = root.markdown ? 4000 * renderer.item.snapshotVideoCount : 0
                // Media that downloads from the cloud can take a while longer.
                const downloadTime = CloudFiles.pendingCount > 0 ? 30000 : 0
                if (Date.now() >= root.deadline + extraTime + downloadTime) {
                    stop()
                    root.finish({ status: "failed" })
                }
            }
        }
    }

    Loader {
        id: renderer
        // Lay out the editor at full size and scale the rendered scene into the preview.
        width: Math.max(root.bounds.width, root.width / root.fitScale)
        height: Math.max(root.bounds.height, root.height / root.fitScale)
        scale: root.fitScale
        transformOrigin: Item.TopLeft
        x: (root.width - width * scale) / 2
        y: (root.height - height * scale) / 2
        asynchronous: true
        active: false
        sourceComponent: root.markdown ? noteRenderer : canvasRenderer
        onLoaded: {
            if (!item.loadFile(root.job.fileUrl, true)) {
                root.finish({ status: "failed" })
                return
            }
            root.job.revision = root.markdown ? item.snapshotRevision() : item.snapshotSourceRevision
            // Video posters share a decoder and may each need a few seconds to settle.
            const videos = root.markdown ? 0 : item.cards.filter(card => card.kind === "video").length
            root.deadline = Date.now() + 6000 + 4000 * videos
            waitForRender.start()
        }
        onStatusChanged: if (status === Loader.Error) root.finish({ status: "failed" })
    }

    Component {
        id: canvasRenderer

        CanvasTabView {
            snapshotMode: true
            snapshotPixelScale: root.fitScale * root.captureRatio
            externalMediaStore: snapshotMediaStore
            workspaceFolder: root.workspaceFolder
            workspaceDirectory: root.workspaceDirectory
            textBaseFontSize: root.textBaseFontSize
        }
    }

    Component {
        id: noteRenderer

        NoteTabView {
            snapshotMode: true
            snapshotWorkspace: root.workspaceFolder
            workspaceDirectory: root.workspaceDirectory
            editorLayoutMode: root.editorLayoutMode
            baseFontSize: root.textBaseFontSize
            devicePixelRatio: root.fitScale * root.captureRatio
            allowRemoteMedia: false
        }
    }
}
