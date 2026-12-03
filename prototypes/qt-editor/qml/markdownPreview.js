.pragma library

function render(preview, tags, store, generation, width, dpr, changedKey) {
    const attachments = preview.attachments || []
    if (changedKey && !attachments.some(attachment => attachment.key === changedKey))
        return null

    for (let i = 0; i < attachments.length; ++i) {
        const attachment = attachments[i]
        if (changedKey && attachment.key !== changedKey)
            continue
        const caption = attachment.alt.replace(/&/g, "&amp;").replace(/</g, "&lt;")
            .replace(/>/g, "&gt;").replace(/"/g, "&quot;")
        let src = attachment.imageUrl
        let imageWidth = attachment.width
        let imageHeight = attachment.height
        if (!src) {
            const media = store.requestMedia(attachment.url, attachment.key, generation, width,
                attachment.requestedWidth, attachment.isWiki, false, dpr, attachment.isVideo)
            imageWidth = Math.max(1, Math.round(media.mediaWidth || width))
            imageHeight = Math.max(1, Math.round(media.mediaHeight || imageWidth * 9 / 16))
            src = store.previewImageUrl(media.cacheKey, Qt.size(imageWidth, imageHeight), dpr, attachment.isVideo)
        }
        tags[i] = src
            ? '<img src="' + src + '" width="' + imageWidth + '" height="' + imageHeight + '" alt="' + caption + '" />'
            : caption
    }

    // The backend emits these placeholder tags only for resolved attachments.
    return preview.html.replace(/<img\b[^>]*\bsrc="happynotes-preview:(\d+)"[^>]*>/g,
        (tag, id) => tags[Number(id)] || "")
}
