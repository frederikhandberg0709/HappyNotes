import QtQuick
import QtQuick.Controls

DropdownMenu {
    id: popup

    property var languages: []
    property int codeBlockStart: -1
    property int dismissedBlockStart: -1
    property int dismissToken: 0

    signal languageSelected(int blockStart, string languageId)

    function wasOpenFor(blockStart) {
        return blockStart >= 0
            && ((opened && codeBlockStart === blockStart)
                || dismissedBlockStart === blockStart)
    }

    onAboutToHide: {
        dismissedBlockStart = codeBlockStart
        const token = ++dismissToken
        Qt.callLater(function() {
            if (popup.dismissToken === token)
                popup.dismissedBlockStart = -1
        })
    }

    showSearch: true
    showIcons: true
    searchPlaceholder: qsTr("Search language…")

    entries: {
        const q = searchText.trim().toLowerCase()
        const src = languages || []
        const prefixMatches = []
        const substringMatches = []
        let exactMatch = false

        for (let i = 0; i < src.length; ++i) {
            const entry = src[i]
            if (!entry)
                continue
            const id = (entry.id || "").toLowerCase()
            const name = (entry.name || "").toLowerCase()
            const aliases = (entry.aliases || "").toLowerCase()

            if (q.length === 0) {
                prefixMatches.push(entry)
                continue
            }
            if (id === q || name === q)
                exactMatch = true

            if (name.startsWith(q) || id.startsWith(q)) {
                prefixMatches.push(entry)
            } else {
                const aliasTokens = aliases.length > 0 ? aliases.split(" ") : []
                let aliasPrefix = false
                for (let a = 0; a < aliasTokens.length; ++a) {
                    if (aliasTokens[a].startsWith(q)) {
                        aliasPrefix = true
                        break
                    }
                }
                if (aliasPrefix) {
                    prefixMatches.push(entry)
                } else if (name.indexOf(q) >= 0 || id.indexOf(q) >= 0 || aliases.indexOf(q) >= 0) {
                    substringMatches.push(entry)
                }
            }
        }

        const result = prefixMatches.concat(substringMatches)
        if (q.length > 0 && !exactMatch) {
            const sanitized = searchText.trim().replace(/[\s`]+/g, "")
            if (sanitized.length > 0) {
                result.push({
                    id: sanitized,
                    name: qsTr("Use \"%1\"").arg(sanitized),
                    aliases: "",
                    accent: true
                })
            }
        }
        return result
    }

    function openFor(anchorItem, blockStart, canonicalLangId) {
        if (!anchorItem || !Overlay.overlay)
            return

        ++dismissToken
        dismissedBlockStart = -1
        codeBlockStart = blockStart
        selectedId = canonicalLangId || ""
        searchText = ""

        const overlay = Overlay.overlay
        const belowPt = anchorItem.mapToItem(overlay, 0, anchorItem.height + 4)
        const abovePt = anchorItem.mapToItem(overlay, 0, -4)
        const margin = 8
        const targetH = computedHeight

        let targetX = belowPt.x
        if (targetX + width > overlay.width - margin)
            targetX = overlay.width - width - margin
        if (targetX < margin)
            targetX = margin

        let targetY = belowPt.y
        if (targetY + targetH > overlay.height - margin && abovePt.y - targetH >= margin)
            targetY = abovePt.y - targetH
        else if (targetY + targetH > overlay.height - margin)
            targetY = Math.max(margin, overlay.height - targetH - margin)

        x = Math.round(targetX)
        y = Math.round(targetY)

        // Highlight the currently active language in the list.
        let initialIdx = 0
        const items = entries
        for (let i = 0; i < items.length; ++i) {
            if (items[i].id === selectedId) {
                initialIdx = i
                break
            }
        }
        resetHighlight(initialIdx)
        open()
    }

    onEntrySelected: function(entry) {
        if (codeBlockStart < 0)
            return
        const targetBlockStart = codeBlockStart
        close()
        languageSelected(targetBlockStart, entry.id)
    }
}
