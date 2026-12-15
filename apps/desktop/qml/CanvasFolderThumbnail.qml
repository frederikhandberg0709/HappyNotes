import QtQuick
import Notes.Editor

// A small picture of a card inside a canvas folder. Media fills the item and is cropped
// to its shape, so resizing the item to the media's own shape reveals all of it.
Item {
    id: root

    required property var card
    required property MediaImageStore mediaStore
    required property LinkThumbnailStore linkThumbnails
    required property var mediaFreshnessKey
    required property var noteExcerpt
    // The largest size this thumbnail settles at. Avoids decoding every size in between.
    property size mediaSize: Qt.size(width, height)
    property real devicePixelRatio: Screen.devicePixelRatio
    property real shadowStrength: 1
    // 1 shows media like the media viewer does, without round corners, shadow or play button.
    property real stageBlend: 0

    readonly property string kind: card?.kind ?? ""
    readonly property string referenceUrl: card?.referenceUrl || ""
    readonly property string name: card?.reference ? card.reference.split("/").pop()
        : ((card?.title && card.title !== card?.url) ? card.title : "")
            || linkThumbnail?.title || card?.url || (kind === "text" ? qsTr("Text") : kind)
    readonly property bool isVideo: kind === "video"
    readonly property bool isMedia: kind === "image" || isVideo
    readonly property bool showsMedia: mediaImage.cacheKey.length > 0
    // A preview the card already shows elsewhere, drawn until this size has decoded.
    readonly property string fallbackCacheKey: card?.previewCacheKey ?? ""
    readonly property real mediaAspect: mediaPreview?.naturalHeight > 0
        ? mediaPreview.naturalWidth / mediaPreview.naturalHeight : card?.previewAspect ?? 0
    readonly property real mediaNaturalWidth: mediaPreview?.naturalWidth ?? 0
    readonly property bool ready: mediaPreview?.status !== "loading" && linkImage.status !== Image.Loading
    readonly property real cornerRadius: AppearanceSettings.canvasCornerRadius / 100 * Math.min(width, height)
        * (1 - stageBlend)

    property int mediaRevision: 0
    readonly property string freshnessKey: isMedia && referenceUrl ? mediaFreshnessKey(card) : ""
    readonly property var mediaPreview: {
        if (!freshnessKey)
            return null
        // Retry when this file finishes decoding.
        mediaRevision
        // Leave room for the part that the crop cuts off.
        const wanted = Math.max(mediaSize.width, mediaSize.height) * 1.5
        const limit = Math.ceil(4096 / Math.max(1, devicePixelRatio))
        const requestWidth = isVideo ? 1200
            : Math.min(limit, Math.pow(2, Math.ceil(Math.log2(Math.max(128, wanted)))))
        return mediaStore.requestMedia(referenceUrl, freshnessKey, 0,
            requestWidth, requestWidth, true, false, devicePixelRatio, isVideo, false)
    }

    property int linkRevision: 0
    readonly property var linkThumbnail: {
        if (kind !== "link" || !card.webUrl)
            return null
        linkRevision
        linkThumbnails.folder
        return linkThumbnails.thumbnail(card.webUrl)
    }

    function reloadExcerpt() {
        // The properties that follow the card can still describe the previous one here.
        const kind = card?.kind
        if (kind === "text") {
            page.excerpt = card.plainText || card.text || ""
            return
        }
        const isNote = (kind === "markdown" || kind === "note") && !!card.referenceUrl
        // A note that is still in the cloud shows its excerpt once it has downloaded.
        const note = isNote && CloudFiles.ensureLocal(card.referenceUrl) ? noteExcerpt(card.reference).trim() : ""
        // Notes often start with their own name, which is already the heading.
        const name = card?.referenceBaseName ?? ""
        page.excerpt = name && note.split("\n", 1)[0].trim() === name ? note.slice(note.indexOf(name) + name.length).trim() : note
    }

    onCardChanged: reloadExcerpt()
    Component.onCompleted: reloadExcerpt()

    SystemPalette { id: colors }

    Connections {
        target: CloudFiles
        function onFileDownloaded(file, ok) {
            if (ok && file === root.referenceUrl)
                root.reloadExcerpt()
        }
    }

    Connections {
        target: root.isMedia ? root.mediaStore : null
        function onMediaUpdated(generation, freshnessKey) {
            if (freshnessKey === root.freshnessKey)
                root.mediaRevision += 1
        }
    }

    Connections {
        target: root.kind === "link" ? root.linkThumbnails : null
        function onThumbnailChanged(pageUrl) {
            if (pageUrl === root.card.webUrl)
                root.linkRevision += 1
        }
    }

    ShaderEffect {
        readonly property size itemSize: Qt.size(width, height)
        readonly property real cornerRadius: root.cornerRadius
        readonly property real spread: Math.min(root.width, root.height) * 0.13
        readonly property color color: Qt.rgba(0, 0, 0, 0.3 * root.shadowStrength * (1 - root.stageBlend))
        x: -spread
        y: -spread * 0.6
        width: root.width + 2 * spread
        height: root.height + 2 * spread
        visible: root.shadowStrength > 0 && GraphicsInfo.api !== GraphicsInfo.Software
        fragmentShader: "qrc:/qt/qml/Notes/Editor/shaders/soft_shadow.frag.qsb"
    }

    RoundedMediaImage {
        id: mediaImage
        anchors.fill: parent
        visible: cacheKey.length > 0
        store: root.mediaStore
        cacheKey: root.mediaPreview?.status === "ready" ? root.mediaPreview.cacheKey : root.fallbackCacheKey
        revision: root.mediaRevision
        cornerRadius: root.cornerRadius
        preserveAspectCrop: true
    }

    Loader {
        // Scale the glyph, since it repaints whenever its size changes.
        anchors.centerIn: parent
        width: 48
        height: 48
        scale: Math.min(1.5, Math.min(root.width, root.height) * 0.3 / width)
        opacity: 1 - root.stageBlend
        active: root.isVideo && root.showsMedia
        sourceComponent: VideoPlayGlyph {}
    }

    Rectangle {
        id: page
        property string excerpt
        // Pages keep one layout and scale with the thumbnail.
        readonly property real layoutWidth: 180
        readonly property real layoutScale: width / layoutWidth
        readonly property color foreground: root.kind !== "text" || !root.card.backgroundColor ? colors.text
            : color.hslLightness > 0.55 ? "black" : "white"

        anchors.fill: parent
        visible: !root.showsMedia
        radius: root.cornerRadius
        color: root.kind === "text" && root.card.backgroundColor ? root.card.backgroundColor : colors.base
        border.width: 1
        border.color: root.kind === "text" && root.card.borderColor ? root.card.borderColor
            : Qt.tint(color, Qt.alpha(colors.windowText, 0.14))

        Item {
            x: 14 * page.layoutScale
            y: 14 * page.layoutScale
            width: page.layoutWidth - 28
            height: Math.max(0, page.height / Math.max(0.01, page.layoutScale) - 28)
            scale: page.layoutScale
            transformOrigin: Item.TopLeft
            visible: page.visible

            Image {
                id: linkImage
                width: parent.width
                height: parent.height * 0.56
                visible: status === Image.Ready
                source: root.linkThumbnail?.source ?? ""
                asynchronous: true
                fillMode: Image.PreserveAspectCrop
                clip: true
            }

            FileKindIcon {
                width: 34
                height: 34
                visible: !linkImage.visible && !page.excerpt.length
                kind: root.kind
                foreground: page.foreground
            }

            Text {
                id: heading
                y: page.excerpt.length ? 0 : linkImage.visible ? linkImage.height + 10 : 46
                width: parent.width
                height: page.excerpt.length ? undefined : Math.max(0, parent.height - y)
                visible: root.kind !== "text"
                text: root.card?.referenceBaseName || root.name
                textFormat: Text.PlainText
                wrapMode: Text.Wrap
                maximumLineCount: page.excerpt.length ? 2 : 4
                elide: Text.ElideRight
                color: page.foreground
                font.pixelSize: 17
                font.weight: Font.DemiBold
            }

            Text {
                y: heading.visible ? heading.height + 8 : 0
                width: parent.width
                height: Math.max(0, parent.height - y)
                visible: page.excerpt.length > 0
                text: page.excerpt
                textFormat: Text.PlainText
                wrapMode: Text.Wrap
                elide: Text.ElideRight
                clip: true
                color: page.foreground
                opacity: heading.visible ? 0.7 : 1
                font.pixelSize: 13
            }
        }
    }
}
