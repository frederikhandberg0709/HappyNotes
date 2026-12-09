import QtQuick
import QtQuick.Controls

Item {
    id: root

    readonly property bool isNoteTab: false
    property int tabId: 0
    property real topInset: 0
    // Space covered by floating sidebars.
    property real leftInset: 0
    property real rightInset: 0
    property string fileUrl: ""
    property string fileName: ""
    property bool isCurrentTab: false
    property bool modalBlocked: false

    onFileUrlChanged: imageStage.resetZoom()

    PinchArea {
        id: gestureArea
        anchors.fill: parent
        anchors.topMargin: root.topInset
        anchors.leftMargin: root.leftInset
        anchors.rightMargin: root.rightInset
        enabled: imageStage.canZoom

        onPinchStarted: imageStage.beginPinch()
        onPinchUpdated: pinch => imageStage.updatePinch(pinch.scale / pinch.previousScale,
                                                        gestureArea.mapToItem(imageStage, pinch.center))
        onPinchFinished: imageStage.endPinch()

        // Scrolling pans a zoomed image, also from the space around it.
        MouseArea {
            anchors.fill: parent
            acceptedButtons: Qt.NoButton
            onWheel: function(wheel) {
                wheel.accepted = imageStage.zoomed
                if (!wheel.accepted)
                    return
                imageStage.interruptClickZoom()
                const precise = wheel.pixelDelta.x !== 0 || wheel.pixelDelta.y !== 0
                const delta = precise ? wheel.pixelDelta : wheel.angleDelta
                const step = precise ? 1 : 0.5
                imageStage.panBy(delta.x * step, delta.y * step)
            }
        }

        Item {
            id: imageStage
            property real zoom: 1
            property point offset: Qt.point(0, 0)
            property real clickProgress: 1
            property real clickStartZoom: 1
            property point clickStartOffset: Qt.point(0, 0)
            // The zoom the fingers ask for, which can go below the fitted size.
            property real pinchZoom: 1
            // How far a pinch below 100% shrinks the image; it springs back on release.
            property real elasticShrink: 0
            property point elasticFocus: Qt.point(0, 0)
            readonly property real maxElasticShrink: 0.12
            readonly property real elasticResistance: 0.55
            readonly property real clickZoom: 2
            readonly property real maxZoom: 6
            readonly property real edgePadding: 20
            readonly property bool canZoom: previewImage.status === Image.Ready && !root.modalBlocked
            readonly property bool zoomed: zoom > 1
            // Interpolate the rendered geometry so the click can overshoot the bounded zoom.
            readonly property real displayedZoom: clickStartZoom + (zoom - clickStartZoom) * clickProgress
            readonly property point displayedOffset: Qt.point(
                clickStartOffset.x + (offset.x - clickStartOffset.x) * clickProgress,
                clickStartOffset.y + (offset.y - clickStartOffset.y) * clickProgress)
            readonly property real fitWidth: Math.max(0, width - root.leftInset - root.rightInset)
            readonly property real fitCenterX: root.leftInset + fitWidth / 2
            readonly property real fitTop: root.topInset + 28
            readonly property real fitHeight: Math.max(0, height - fitTop - edgePadding
                - (nameLabel.visible ? nameLabel.height + 12 : 0))
            readonly property real fitCenterY: fitTop + fitHeight / 2

            anchors.fill: parent
            // The image can pan behind the tabs and floating sidebars while the gesture area stays clear of them.
            anchors.topMargin: -root.topInset
            anchors.leftMargin: -root.leftInset
            anchors.rightMargin: -root.rightInset
            clip: true

            function resetZoom() {
                clickZoomAnimation.stop()
                elasticRebound.stop()
                elasticShrink = 0
                clickProgress = 1
                zoom = 1
                offset = Qt.point(0, 0)
            }

            function boundedOffset(x, y, scale) {
                // Allow enough offset to anchor a point even at the edge of the fitted image.
                const extra = (scale - 1) / 2
                const limitX = previewImage.paintedWidth * extra
                const limitY = previewImage.paintedHeight * extra
                return Qt.point(Math.max(-limitX, Math.min(limitX, x)),
                                Math.max(-limitY, Math.min(limitY, y)))
            }

            function zoomAt(requestedZoom, focusPoint) {
                const nextZoom = Math.max(1, Math.min(maxZoom, requestedZoom))
                if (nextZoom === 1) {
                    resetZoom()
                    return
                }
                if (!canZoom || nextZoom === zoom)
                    return

                const ratio = nextZoom / zoom
                const fromCenterX = focusPoint.x - fitCenterX
                const fromCenterY = focusPoint.y - fitCenterY
                offset = boundedOffset(fromCenterX + (offset.x - fromCenterX) * ratio,
                                       fromCenterY + (offset.y - fromCenterY) * ratio, nextZoom)
                zoom = nextZoom
            }

            function interruptClickZoom() {
                if (!clickZoomAnimation.running)
                    return
                const currentZoom = Math.max(1, displayedZoom)
                const currentOffset = boundedOffset(displayedOffset.x, displayedOffset.y, currentZoom)
                clickZoomAnimation.stop()
                zoom = currentZoom
                offset = currentOffset
                clickProgress = 1
            }

            // Rubber band: resists from the start and never shrinks past maxElasticShrink.
            function elasticShrinkFor(underflow) {
                const limit = maxElasticShrink
                return limit * (1 - 1 / (underflow * elasticResistance / limit + 1))
            }

            function underflowFor(shrink) {
                const limit = maxElasticShrink
                return limit / elasticResistance * (1 / (1 - Math.min(shrink, limit * 0.999) / limit) - 1)
            }

            function beginPinch() {
                interruptClickZoom()
                elasticRebound.stop()
                // Catch an image that is still springing back.
                pinchZoom = elasticShrink > 0 ? 1 - underflowFor(elasticShrink) : zoom
            }

            function updatePinch(factor, focusPoint) {
                pinchZoom = Math.min(maxZoom, pinchZoom * factor)
                if (pinchZoom >= 1) {
                    elasticShrink = 0
                    zoomAt(pinchZoom, focusPoint)
                    return
                }
                if (zoom !== 1)
                    zoomAt(1, focusPoint)
                elasticFocus = focusPoint
                elasticShrink = elasticShrinkFor(1 - pinchZoom)
            }

            function endPinch() {
                if (elasticShrink > 0)
                    elasticRebound.restart()
            }

            function toggleZoom(focusPoint) {
                const nextZoom = zoomed ? 1 : clickZoom
                const startZoom = displayedZoom
                const startOffset = Qt.point(displayedOffset.x, displayedOffset.y)
                interruptClickZoom()
                zoomAt(nextZoom, focusPoint)
                clickStartZoom = startZoom
                clickStartOffset = startOffset
                clickProgress = 0
                clickZoomAnimation.start()
            }

            function panAxis(position, delta, paintedSize, viewportSize, center, leadingInset = 0) {
                const halfSize = paintedSize * zoom / 2
                const minOffset = Math.min(0, viewportSize - edgePadding - center - halfSize)
                const maxOffset = Math.max(0, leadingInset + edgePadding + halfSize - center)
                // Let panning bring an edge exposed by focal zoom back into bounds without a jump.
                return Math.max(Math.min(minOffset, position),
                                Math.min(Math.max(maxOffset, position), position + delta))
            }

            function panBy(dx, dy) {
                if (!zoomed)
                    return
                offset = Qt.point(panAxis(offset.x, dx, previewImage.paintedWidth, width - root.rightInset,
                                          fitCenterX, root.leftInset),
                                  panAxis(offset.y, dy, previewImage.paintedHeight, height, fitCenterY, root.topInset))
            }

            NumberAnimation {
                id: clickZoomAnimation
                target: imageStage
                property: "clickProgress"
                from: 0
                to: 1
                duration: 280
                easing.type: Easing.OutBack
                easing.overshoot: 0.9
            }

            NumberAnimation {
                id: elasticRebound
                target: imageStage
                property: "elasticShrink"
                to: 0
                duration: 320
                easing.type: Easing.OutCubic
            }

            Image {
                id: previewImage
                readonly property real centerX: imageStage.fitCenterX + imageStage.displayedOffset.x
                readonly property real centerY: imageStage.fitCenterY + imageStage.displayedOffset.y
                // Shrink toward the pinch so the image stays under the fingers.
                x: centerX - width / 2 + (imageStage.elasticFocus.x - centerX) * imageStage.elasticShrink
                y: centerY - height / 2 + (imageStage.elasticFocus.y - centerY) * imageStage.elasticShrink
                width: Math.max(0, imageStage.fitWidth - 2 * imageStage.edgePadding)
                height: imageStage.fitHeight
                scale: imageStage.displayedZoom * (1 - imageStage.elasticShrink)
                source: root.fileUrl
                autoTransform: true
                asynchronous: true
                cache: false
                fillMode: Image.PreserveAspectFit
                smooth: true
                mipmap: true
                Accessible.role: Accessible.Graphic
                Accessible.name: root.fileName

                onPaintedGeometryChanged: {
                    if (imageStage.zoomed)
                        imageStage.offset = imageStage.boundedOffset(imageStage.offset.x, imageStage.offset.y,
                                                                    imageStage.zoom)
                }

                MouseArea {
                    id: imageMouse
                    property point pressPoint
                    property point lastPoint
                    property bool dragging: false

                    anchors.centerIn: parent
                    width: previewImage.paintedWidth
                    height: previewImage.paintedHeight
                    enabled: imageStage.canZoom
                    containmentMask: QtObject {
                        function contains(point: point): bool {
                            if (point.x < 0 || point.x >= imageMouse.width
                                    || point.y < 0 || point.y >= imageMouse.height)
                                return false
                            const mapped = imageMouse.mapToItem(gestureArea, point)
                            return mapped.x >= 0 && mapped.x < gestureArea.width && mapped.y >= 0
                        }
                    }
                    cursorShape: pressed && dragging && imageStage.zoomed ? Qt.ClosedHandCursor
                               : imageStage.zoomed ? Qt.OpenHandCursor : Qt.PointingHandCursor

                    onPressed: function(mouse) {
                        pressPoint = mapToItem(imageStage, mouse.x, mouse.y)
                        lastPoint = pressPoint
                        dragging = false
                    }
                    onPositionChanged: function(mouse) {
                        if (!pressed)
                            return
                        const point = mapToItem(imageStage, mouse.x, mouse.y)
                        if (!dragging && Math.hypot(point.x - pressPoint.x, point.y - pressPoint.y)
                                < Qt.styleHints.startDragDistance)
                            return
                        imageStage.interruptClickZoom()
                        dragging = true
                        imageStage.panBy(point.x - lastPoint.x, point.y - lastPoint.y)
                        lastPoint = point
                    }
                    onClicked: function(mouse) {
                        if (!dragging)
                            imageStage.toggleZoom(mapToItem(imageStage, mouse.x, mouse.y))
                    }
                }
            }

            BusyIndicator {
                x: imageStage.fitCenterX - width / 2
                y: imageStage.fitCenterY - height / 2
                running: previewImage.status === Image.Loading
                visible: running
            }

            Label {
                x: imageStage.fitCenterX - width / 2
                y: imageStage.fitCenterY - height / 2
                visible: previewImage.status === Image.Error
                text: qsTr("Unable to display image.")
                color: Qt.alpha(root.palette.windowText, 0.65)
            }
        }
    }

    Label {
        id: nameLabel
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        anchors.leftMargin: root.leftInset + 20
        anchors.rightMargin: root.rightInset + 20
        anchors.bottomMargin: 20
        visible: root.fileName.length > 0
        // A zoomed image extends behind the name.
        opacity: imageStage.zoomed ? 0 : 1
        horizontalAlignment: Text.AlignHCenter
        elide: Text.ElideRight
        text: root.fileName
        textFormat: Text.PlainText
        color: Qt.alpha(root.palette.windowText, 0.7)

        Behavior on opacity {
            NumberAnimation { duration: 160; easing.type: Easing.InOutQuad }
        }
    }
}
