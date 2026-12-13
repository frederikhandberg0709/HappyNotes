import QtQuick
import QtQuick.Effects
import QtWebEngine
import Notes.Editor

Item {
    id: root
    clip: true

    required property string storedUrl
    required property string storedTitle
    required property real storedMagnification
    required property real storedScrollX
    required property real storedScrollY
    required property bool interactive
    required property bool inputEnabled
    property real canvasZoom: 1
    property real cornerRadius: 8
    // How far inside the card's edge, in screen pixels, the page is clipped, so it stays under the border.
    property real contentInset: 0
    property color cardBackgroundColor: "white"
    property color accentColor: "#3b82f6"
    // Whether the page is on screen, so a screenshot shows what was rendered.
    property bool previewEnabled: false

    // A screenshot for canvas snapshots, taken once the page settles after loading or browsing.
    signal previewCaptured(var image, int pixelWidth, int pixelHeight)

    readonly property alias webView: webView
    readonly property url currentUrl: webView.url
    readonly property string displayUrl: normalizedHttpUrl(webView.url) || storedUrl
    readonly property string pageTitle: webView.title
    readonly property bool loading: webView.loading
    readonly property int loadProgress: webView.loadProgress
    readonly property bool canGoBack: webView.canGoBack
    readonly property bool canGoForward: webView.canGoForward
    readonly property real minZoomFactor: 0.25
    readonly property real maxZoomFactor: 5.0
    readonly property var zoomStops: [0.25, 0.33, 0.5, 0.67, 0.75, 0.8, 0.9, 1.0, 1.1, 1.25, 1.5, 1.75, 2.0, 2.5, 3.0, 4.0, 5.0]

    property real targetZoomFactor: clampZoom(storedMagnification)
    property bool componentReady: false
    property bool pageLoaded: false
    property bool needsScrollRestore: storedScrollX > 0 || storedScrollY > 0
    property real pendingScrollX: storedScrollX
    property real pendingScrollY: storedScrollY

    Component.onCompleted: componentReady = true

    readonly property int previewMaxPixels: 1024
    property bool previewStale: false

    onPreviewEnabledChanged: if (previewEnabled && previewStale) schedulePreview(400)

    Timer {
        id: previewTimer
        repeat: false
        onTriggered: root.capturePreview()
    }

    function schedulePreview(delayMs) {
        previewStale = true
        previewTimer.interval = delayMs
        previewTimer.restart()
    }

    function capturePreview() {
        if (!previewStale || !previewEnabled || interactive || !pageLoaded || webView.loading
                || webView.width < 1 || webView.height < 1)
            return
        const scale = Math.min(2, previewMaxPixels / Math.max(webView.width, webView.height))
        const size = Qt.size(Math.max(1, Math.round(webView.width * scale)),
            Math.max(1, Math.round(webView.height * scale)))
        // The grab renders at the screen's pixel ratio, so ask for logical pixels.
        const dpr = Math.max(1, Screen.devicePixelRatio)
        const started = webView.grabToImage(grab => {
            root.previewStale = false
            root.previewCaptured(grab.image, size.width, size.height)
        }, Qt.size(Math.max(1, Math.round(size.width / dpr)), Math.max(1, Math.round(size.height / dpr))))
        if (!started)
            schedulePreview(1000)
    }

    function capturePreviewNow(onDone) {
        previewTimer.stop()
        if (!pageLoaded || webView.loading || webView.width < 1 || webView.height < 1) {
            if (onDone)
                onDone()
            return
        }
        const scale = Math.min(2, previewMaxPixels / Math.max(webView.width, webView.height))
        const size = Qt.size(Math.max(1, Math.round(webView.width * scale)),
            Math.max(1, Math.round(webView.height * scale)))
        const dpr = Math.max(1, Screen.devicePixelRatio)
        const started = webView.grabToImage(grab => {
            root.previewStale = false
            root.previewCaptured(grab.image, size.width, size.height)
            if (onDone)
                onDone()
        }, Qt.size(Math.max(1, Math.round(size.width / dpr)), Math.max(1, Math.round(size.height / dpr))))
        if (!started && onDone)
            onDone()
    }

    readonly property bool hasPendingChanges: {
        webView.url
        webView.title
        targetZoomFactor
        webView.scrollPosition
        pageLoaded
        needsScrollRestore
        storedUrl
        storedTitle
        storedMagnification
        storedScrollX
        storedScrollY
        return pendingChanges() !== null
    }

    function normalizedHttpUrl(urlValue) {
        const str = (urlValue || "").toString()
        return (str.startsWith("http://") || str.startsWith("https://")) ? str : ""
    }

    function sameUrl(a, b) {
        if (a === b)
            return true
        const stripOriginSlash = value => {
            const schemeEnd = value.indexOf("://")
            if (schemeEnd < 0)
                return value
            const slash = value.indexOf("/", schemeEnd + 3)
            return slash === value.length - 1 ? value.slice(0, -1) : value
        }
        return stripOriginSlash(a) === stripOriginSlash(b)
    }

    function clampZoom(value) {
        const num = Number(value)
        if (!Number.isFinite(num) || num <= 0)
            return 1.0
        return Math.max(minZoomFactor, Math.min(maxZoomFactor, num))
    }

    function applyZoomFactor(value) {
        const clamped = clampZoom(value)
        targetZoomFactor = clamped
        if (Math.abs(webView.zoomFactor - clamped) > 0.0001)
            webView.zoomFactor = clamped
    }

    function zoomIn() {
        for (const stop of zoomStops) {
            if (stop > targetZoomFactor + 0.01) {
                applyZoomFactor(stop)
                return
            }
        }
        applyZoomFactor(maxZoomFactor)
    }

    function zoomOut() {
        for (let i = zoomStops.length - 1; i >= 0; --i) {
            if (zoomStops[i] < targetZoomFactor - 0.01) {
                applyZoomFactor(zoomStops[i])
                return
            }
        }
        applyZoomFactor(minZoomFactor)
    }

    function resetZoom() {
        applyZoomFactor(1.0)
    }

    function focusWebView() {
        webView.forceActiveFocus()
    }

    function navigateTo(urlString) {
        const target = normalizedHttpUrl(urlString)
        if (!target)
            return false
        needsScrollRestore = false
        webView.url = target
        return true
    }

    function goBack() {
        if (webView.canGoBack) {
            needsScrollRestore = false
            webView.goBack()
        }
    }

    function goForward() {
        if (webView.canGoForward) {
            needsScrollRestore = false
            webView.goForward()
        }
    }

    function reloadOrStop() {
        if (webView.loading)
            webView.stop()
        else
            webView.reload()
    }

    function restoreScrollPosition(sx, sy) {
        const x = Math.max(0, Number(sx) || 0)
        const y = Math.max(0, Number(sy) || 0)
        webView.runJavaScript("window.scrollTo(" + x + ", " + y + ");")
    }

    function syncStoredScroll() {
        if (interactive)
            return
        pendingScrollX = storedScrollX
        pendingScrollY = storedScrollY
        if (componentReady && pageLoaded && !webView.loading) {
            needsScrollRestore = false
            restoreScrollPosition(storedScrollX, storedScrollY)
            schedulePreview(800)
        } else {
            needsScrollRestore = storedScrollX > 0 || storedScrollY > 0
        }
    }

    function pendingChanges() {
        const changes = {}
        const liveUrl = normalizedHttpUrl(webView.url)
        if (liveUrl && !sameUrl(liveUrl, storedUrl))
            changes.url = liveUrl
        const roundedZoom = Math.round(targetZoomFactor * 1000) / 1000
        if (Math.abs(roundedZoom - storedMagnification) >= 0.001)
            changes.magnification = roundedZoom
        if (pageLoaded && !needsScrollRestore) {
            const zoom = webView.zoomFactor > 0 ? webView.zoomFactor : 1.0
            const sx = Math.max(0, Math.round((webView.scrollPosition.x / zoom) * 100) / 100)
            const sy = Math.max(0, Math.round((webView.scrollPosition.y / zoom) * 100) / 100)
            if (Math.abs(sx - storedScrollX) >= 0.5 || Math.abs(sy - storedScrollY) >= 0.5)
                changes.scrollOffset = { x: sx, y: sy }
        }
        if (Object.keys(changes).length === 0)
            return null
        const liveTitle = (webView.title || "").trim()
        if (liveTitle && liveTitle !== storedTitle && (!storedTitle || changes.url !== undefined))
            changes.title = liveTitle
        return changes
    }

    onStoredUrlChanged: {
        if (!interactive && storedUrl && !sameUrl(storedUrl, normalizedHttpUrl(webView.url))) {
            needsScrollRestore = storedScrollX > 0 || storedScrollY > 0
            pendingScrollX = storedScrollX
            pendingScrollY = storedScrollY
            webView.url = storedUrl
        }
    }

    onStoredMagnificationChanged: {
        if (!interactive)
            applyZoomFactor(storedMagnification)
    }

    onStoredScrollXChanged: syncStoredScroll()
    onStoredScrollYChanged: syncStoredScroll()

    onInteractiveChanged: {
        if (!interactive) {
            webView.focus = false
            if (pageLoaded)
                schedulePreview(500)
        }
    }

    WebEngineView {
        id: webView
        anchors.fill: parent
        profile: CanvasWebProfile
        url: root.storedUrl
        zoomFactor: root.targetZoomFactor
        backgroundColor: root.cardBackgroundColor
        enabled: root.interactive && root.inputEnabled
        activeFocusOnPress: root.interactive && root.inputEnabled
        focus: root.interactive && root.inputEnabled
        layer.enabled: GraphicsInfo.api !== GraphicsInfo.Software
        layer.effect: MultiEffect {
            autoPaddingEnabled: false
            maskEnabled: true
            maskSource: webMask
            maskThresholdMin: 0.5
            maskSpreadAtMin: 1
        }

        onZoomFactorChanged: {
            if (Math.abs(zoomFactor - root.targetZoomFactor) > 0.001)
                zoomFactor = root.targetZoomFactor
        }

        onLoadingChanged: loadRequest => {
            if (loadRequest.status === WebEngineView.LoadStartedStatus) {
                root.pageLoaded = false
                if (Math.abs(zoomFactor - root.targetZoomFactor) > 0.001)
                    zoomFactor = root.targetZoomFactor
            } else if (loadRequest.status === WebEngineView.LoadSucceededStatus) {
                root.pageLoaded = true
                if (Math.abs(zoomFactor - root.targetZoomFactor) > 0.001)
                    zoomFactor = root.targetZoomFactor
                if (root.needsScrollRestore) {
                    root.needsScrollRestore = false
                    if (root.pendingScrollX > 0 || root.pendingScrollY > 0)
                        root.restoreScrollPosition(root.pendingScrollX, root.pendingScrollY)
                }
                // Give the page time to paint and finish late layout before the screenshot.
                root.schedulePreview(1500)
            }
        }

        onNavigationRequested: request => {
            if (!request.isMainFrame)
                return
            const scheme = request.url.toString().split(":")[0].toLowerCase()
            if (scheme !== "http" && scheme !== "https" && scheme !== "about") {
                request.reject()
                return
            }
            if (root.interactive && request.navigationType !== WebEngineView.OtherNavigation)
                root.needsScrollRestore = false
        }

        onNewWindowRequested: request => {
            const target = root.normalizedHttpUrl(request.requestedUrl)
            if (target) {
                root.needsScrollRestore = false
                webView.url = target
            }
        }

        onFullScreenRequested: request => request.reject()
    }

    Item {
        id: webMask
        anchors.fill: webView
        visible: false
        layer.enabled: webView.layer.enabled

        Rectangle {
            readonly property real inset: root.canvasZoom > 0 ? root.contentInset / root.canvasZoom : 0
            anchors.fill: parent
            anchors.margins: inset
            radius: root.canvasZoom > 0 ? Math.max(0, root.cornerRadius / root.canvasZoom - inset) : 0
            antialiasing: true
        }
    }

    Rectangle {
        z: 3
        anchors.top: parent.top
        anchors.left: parent.left
        width: parent.width * Math.max(0.05, Math.min(1, webView.loadProgress / 100))
        height: Math.max(1, 2 / Math.max(0.25, root.canvasZoom))
        color: root.accentColor
        visible: webView.loading && webView.loadProgress < 100
        opacity: 0.9
    }
}
