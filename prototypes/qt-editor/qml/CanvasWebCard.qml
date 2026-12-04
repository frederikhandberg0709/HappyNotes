import QtQuick
import QtQuick.Effects
import QtWebEngine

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
    property color cardBackgroundColor: "white"
    property color accentColor: "#3b82f6"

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

    function zoomBy(factor) {
        if (factor > 0)
            applyZoomFactor(targetZoomFactor * factor)
    }

    function zoomWithWheel(event) {
        const delta = event.pixelDelta.x || event.pixelDelta.y ? event.pixelDelta.y : event.angleDelta.y
        if (delta)
            zoomBy(Math.pow(1.0018, delta))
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
        if (liveTitle && liveTitle !== storedTitle)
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
        if (!interactive)
            webView.focus = false
    }

    WebEngineView {
        id: webView
        anchors.fill: parent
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
            }
        }

        onNavigationRequested: request => {
            if (!request.isMainFrame)
                return
            const scheme = request.url.toString().split(":")[0].toLowerCase()
            if (scheme !== "http" && scheme !== "https" && scheme !== "about") {
                request.action = WebEngineView.IgnoreRequest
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
            anchors.fill: parent
            radius: root.canvasZoom > 0 ? root.cornerRadius / root.canvasZoom : 0
            antialiasing: true
        }
    }

    Item {
        id: gestureOverlay
        anchors.fill: parent
        z: 2
        enabled: root.interactive && root.inputEnabled

        WheelHandler {
            target: null
            acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
            acceptedModifiers: Qt.ControlModifier
            enabled: gestureOverlay.enabled
            onWheel: event => {
                root.zoomWithWheel(event)
                event.accepted = true
            }
        }

        WheelHandler {
            target: null
            acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
            acceptedModifiers: Qt.MetaModifier
            enabled: gestureOverlay.enabled
            onWheel: event => {
                root.zoomWithWheel(event)
                event.accepted = true
            }
        }

        PinchHandler {
            target: null
            acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
            enabled: gestureOverlay.enabled
            onScaleChanged: factor => {
                if (active && factor > 0)
                    root.zoomBy(factor)
            }
        }

        PinchHandler {
            target: null
            acceptedDevices: PointerDevice.TouchScreen
            enabled: gestureOverlay.enabled
            property real previousScale: 1
            onActiveChanged: if (active) previousScale = 1
            onUpdated: {
                if (!active || activeScale <= 0)
                    return
                root.zoomBy(activeScale / previousScale)
                previousScale = activeScale
            }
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
