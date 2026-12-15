import QtQuick
import Notes.Editor

// An overview of the whole canvas. Every object shows the way it looks on the canvas, and a
// frame marks the part in view. Clicking somewhere moves the view there; dragging pans it.
Item {
    id: root

    // The canvas cards, as `cardData` and `departing` roles.
    required property var model
    required property var folderMembers
    required property var selectedIds
    // Where the cards are, in canvas coordinates.
    required property rect contentBounds
    // The part of the canvas in view, in canvas coordinates.
    required property rect viewRect
    // How far the selected cards have been dragged, in canvas coordinates.
    property point selectionOffset: Qt.point(0, 0)
    required property MediaImageStore mediaStore
    required property LinkThumbnailStore linkThumbnails
    required property var mediaFreshnessKey
    required property var noteExcerpt
    required property var webPreviewSource
    property alias backdropSource: glass.backdropSource
    property alias backdropRect: glass.backdropRect
    property alias nativeBlurActive: glass.nativeBlurActive
    readonly property real blurPadding: glass.blurPadding

    // Asks for the view to center on a canvas point.
    signal centerRequested(point canvasPoint, bool animated)
    signal wheelReceived(var event)

    readonly property real padding: 10
    readonly property real cornerRadius: 12

    // Holds the layout still while the pointer drags in it, so the frame stays under the pointer.
    property bool frozen: false
    property rect frozenBounds
    // The content and the frame both fit, with a little room around them.
    readonly property rect liveBounds: {
        const content = contentBounds
        const view = viewRect
        const left = Math.min(content.x, view.x)
        const top = Math.min(content.y, view.y)
        const right = Math.max(content.x + content.width, view.x + view.width)
        const bottom = Math.max(content.y + content.height, view.y + view.height)
        const margin = Math.max(right - left, bottom - top) * 0.04
        return Qt.rect(left - margin, top - margin, right - left + 2 * margin, bottom - top + 2 * margin)
    }
    readonly property rect bounds: frozen ? frozenBounds : liveBounds
    readonly property real mapScale: Math.min(map.width / Math.max(1, bounds.width),
        map.height / Math.max(1, bounds.height))
    readonly property real originX: (map.width - bounds.width * mapScale) / 2 - bounds.x * mapScale
    readonly property real originY: (map.height - bounds.height * mapScale) / 2 - bounds.y * mapScale

    function toCanvas(point) {
        return Qt.point((point.x - originX) / mapScale, (point.y - originY) / mapScale)
    }

    SystemPalette { id: colors }

    HoverHandler {
        id: hover
    }

    CanvasGlassSurface {
        id: glass
        anchors.fill: parent
        cornerRadius: root.cornerRadius
        borderColor: Qt.rgba(1, 1, 1, hover.hovered ? 0.36 : 0.23)
        Behavior on borderColor {
            ColorAnimation { duration: 150; easing.type: Easing.OutCubic }
        }
    }

    // Keeps clicks on the edge from reaching the canvas behind.
    MouseArea {
        anchors.fill: parent
        hoverEnabled: true
        acceptedButtons: Qt.AllButtons
    }

    Item {
        id: map
        anchors.fill: parent
        anchors.margins: root.padding
        clip: true

        // Drawn once into a texture, so panning only moves the frame on top.
        Item {
            id: scene
            width: map.width
            height: map.height
            layer.enabled: true
            layer.smooth: true

            Item {
                x: root.originX
                y: root.originY
                scale: root.mapScale
                transformOrigin: Item.TopLeft

                Repeater {
                    model: root.model

                    delegate: Item {
                        id: object

                        required property var cardData
                        required property bool departing
                        readonly property var card: cardData
                        readonly property bool selected: root.selectedIds.has(card.id)
                        readonly property string kind: card.kind
                        readonly property bool media: kind === "image" || kind === "video"

                        visible: !departing
                        x: card.position.x + (selected ? root.selectionOffset.x : 0)
                        y: card.position.y + (selected ? root.selectionOffset.y : 0)
                        width: Math.max(1, card.size.width)
                        height: Math.max(1, card.size.height)
                        rotation: card.rotation || 0

                        Loader {
                            id: content
                            // Media keeps its own shape inside the card, like on the canvas.
                            readonly property real aspect: object.media ? (item?.mediaAspect ?? 0) : 0
                            anchors.centerIn: parent
                            width: aspect > 0 ? Math.min(object.width, object.height * aspect) : object.width
                            height: aspect > 0 ? Math.min(object.height, object.width / aspect) : object.height
                            asynchronous: true
                            sourceComponent: object.kind === "folder" ? folderComponent
                                : object.kind === "web" ? webComponent : thumbnailComponent

                            readonly property var card: object.card
                        }

                        Rectangle {
                            anchors.fill: content
                            visible: object.selected
                            color: "transparent"
                            radius: AppearanceSettings.canvasCornerRadius / 100 * Math.min(width, height)
                            border.width: 2 / Math.max(0.0001, root.mapScale)
                            border.color: colors.highlight
                        }
                    }
                }
            }
        }

        // The part of the canvas in view.
        Rectangle {
            readonly property real viewX: root.originX + root.viewRect.x * root.mapScale
            readonly property real viewY: root.originY + root.viewRect.y * root.mapScale
            readonly property real minimumSize: 6
            x: viewX - Math.max(0, minimumSize - root.viewRect.width * root.mapScale) / 2
            y: viewY - Math.max(0, minimumSize - root.viewRect.height * root.mapScale) / 2
            width: Math.max(minimumSize, root.viewRect.width * root.mapScale)
            height: Math.max(minimumSize, root.viewRect.height * root.mapScale)
            radius: 3
            color: Qt.rgba(1, 1, 1, pointer.containsPress ? 0.16 : 0.10)
            border.width: 1.5
            border.color: Qt.rgba(1, 1, 1, 0.9)
            antialiasing: true
        }

        MouseArea {
            id: pointer
            anchors.fill: parent
            hoverEnabled: true
            acceptedButtons: Qt.LeftButton
            cursorShape: pressed ? Qt.ClosedHandCursor : overView ? Qt.OpenHandCursor : Qt.PointingHandCursor

            // Where in the frame it was grabbed, from its center in canvas coordinates.
            property point grab: Qt.point(0, 0)
            property point pressPosition
            property bool panning: false
            readonly property bool overView: {
                const point = root.toCanvas(Qt.point(mouseX, mouseY))
                const view = root.viewRect
                return containsMouse && point.x >= view.x && point.x <= view.x + view.width
                    && point.y >= view.y && point.y <= view.y + view.height
            }

            function centerAt(position, animated) {
                const point = root.toCanvas(position)
                root.centerRequested(Qt.point(point.x - grab.x, point.y - grab.y), animated)
            }

            onPressed: mouse => {
                root.frozenBounds = root.liveBounds
                root.frozen = true
                pressPosition = Qt.point(mouse.x, mouse.y)
                const point = root.toCanvas(pressPosition)
                const view = root.viewRect
                // Dragging the frame moves it from where it was grabbed. Elsewhere the view jumps there.
                panning = overView
                grab = panning
                    ? Qt.point(point.x - (view.x + view.width / 2), point.y - (view.y + view.height / 2))
                    : Qt.point(0, 0)
                if (!panning)
                    centerAt(pressPosition, true)
            }
            onPositionChanged: mouse => {
                if (!pressed)
                    return
                if (!panning && Math.hypot(mouse.x - pressPosition.x, mouse.y - pressPosition.y) < 3)
                    return
                panning = true
                centerAt(Qt.point(mouse.x, mouse.y), false)
            }
            onReleased: root.frozen = false
            onCanceled: root.frozen = false
        }
    }

    WheelHandler {
        target: null
        orientation: Qt.Horizontal | Qt.Vertical
        acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
        onWheel: event => {
            root.wheelReceived(event)
            event.accepted = true
        }
    }

    Component {
        id: thumbnailComponent

        CanvasFolderThumbnail {
            card: parent?.card ?? null
            mediaStore: root.mediaStore
            linkThumbnails: root.linkThumbnails
            mediaFreshnessKey: root.mediaFreshnessKey
            noteExcerpt: root.noteExcerpt
            // Small enough for the smallest decoded size.
            mediaSize: Qt.size(64, 64)
            shadowStrength: 0
        }
    }

    Component {
        id: webComponent

        Item {
            readonly property var card: parent?.card ?? null

            CanvasFolderThumbnail {
                anchors.fill: parent
                visible: preview.status !== Image.Ready
                card: parent.card
                mediaStore: root.mediaStore
                linkThumbnails: root.linkThumbnails
                mediaFreshnessKey: root.mediaFreshnessKey
                noteExcerpt: root.noteExcerpt
                shadowStrength: 0
            }

            // The screenshot taken while the page was last shown.
            Image {
                id: preview
                anchors.fill: parent
                source: parent.card ? root.webPreviewSource(parent.card) : ""
                sourceSize.width: 256
                asynchronous: true
                fillMode: Image.PreserveAspectCrop
                horizontalAlignment: Image.AlignLeft
                verticalAlignment: Image.AlignTop
                clip: true
                visible: status === Image.Ready
            }
        }
    }

    Component {
        id: folderComponent

        // A closed folder with its first cards peeking out, on the folder's 196 x 196 grid.
        Item {
            id: folder

            readonly property var card: parent?.card ?? null
            readonly property real unit: width / 196
            readonly property var members: card ? (root.folderMembers[card.id] ?? []) : []
            readonly property int shownCount: Math.min(5, members.length)
            readonly property bool dark: colors.window.hslLightness < 0.5
            readonly property color backColor: dark ? "#5b5b60" : "#c4c4c6"

            Rectangle {
                x: 7 * folder.unit
                y: 4 * folder.unit
                width: 71 * folder.unit
                height: 60 * folder.unit
                radius: 9 * folder.unit
                color: folder.backColor
            }

            Rectangle {
                x: 7 * folder.unit
                y: 16 * folder.unit
                width: 182 * folder.unit
                height: 128 * folder.unit
                radius: 14 * folder.unit
                color: folder.backColor
            }

            Repeater {
                model: folder.shownCount

                CanvasFolderThumbnail {
                    required property int index
                    readonly property real slot: index - (folder.shownCount - 1) / 2
                    x: folder.unit * (98 + 15 * slot) - width / 2
                    y: folder.unit * (78 + 4 * Math.abs(slot)) - height / 2
                    width: 89 * folder.unit
                    height: 120 * folder.unit
                    rotation: 3 * slot
                    scale: 0.93
                    card: folder.members[index] ?? null
                    mediaStore: root.mediaStore
                    linkThumbnails: root.linkThumbnails
                    mediaFreshnessKey: root.mediaFreshnessKey
                    noteExcerpt: root.noteExcerpt
                    mediaSize: Qt.size(64, 64)
                    shadowStrength: 0
                }
            }

            Rectangle {
                x: 3.25 * folder.unit
                y: 41.5 * folder.unit
                width: 189.5 * folder.unit
                height: 104 * folder.unit
                radius: 13 * folder.unit
                color: folder.dark ? Qt.rgba(0.42, 0.42, 0.45, 0.94) : Qt.rgba(0.97, 0.97, 0.97, 0.94)
                border.width: folder.unit
                border.color: folder.dark ? Qt.rgba(1, 1, 1, 0.16) : Qt.rgba(0, 0, 0, 0.09)
            }
        }
    }
}
