pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtQuick.Templates as T
import Notes.Editor

T.Popup {
    id: popup

    property var languages: []
    property int codeBlockStart: -1
    property string currentLanguageId: ""
    property string currentRawLanguage: ""
    property bool darkMode: false

    signal languageSelected(int blockStart, string languageId)

    parent: Overlay.overlay
    modal: false
    focus: true
    dim: false
    padding: 0
    width: 216
    closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside

    readonly property var filteredLanguages: {
        const q = searchField.text.trim().toLowerCase()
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
            const sanitized = searchField.text.trim().replace(/[\s`]+/g, "")
            if (sanitized.length > 0) {
                result.push({
                    id: sanitized,
                    name: qsTr("Use \"%1\"").arg(sanitized),
                    aliases: "",
                    isCustom: true
                })
            }
        }
        return result
    }

    property int highlightedIndex: 0
    property int scrollBarQuietToken: 0

    readonly property real listMaxHeight: 244
    readonly property real headerAreaHeight: 38
    readonly property real computedHeight:
        headerAreaHeight + 1 + Math.min(listMaxHeight, Math.max(32, filteredLanguages.length * 28 + 8))

    height: computedHeight

    function suspendScrollBarReveal() {
        ++scrollBarQuietToken
        languageScrollBar.ready = false
    }

    function resumeScrollBarRevealLater() {
        const token = ++scrollBarQuietToken
        languageScrollBar.ready = false
        Qt.callLater(function() {
            if (popup.scrollBarQuietToken !== token)
                return
            languageScrollBar.lastSize = languageScrollBar.size
            languageScrollBar.lastPosition = languageScrollBar.position
            languageScrollBar.ready = true
        })
    }

    function openFor(anchorItem, blockStart, canonicalLangId, rawLang) {
        if (!anchorItem || !Overlay.overlay)
            return

        suspendScrollBarReveal()
        codeBlockStart = blockStart
        currentLanguageId = canonicalLangId || ""
        currentRawLanguage = rawLang || ""
        searchField.text = ""
        suspendScrollBarReveal()

        const overlay = Overlay.overlay
        const belowPt = anchorItem.mapToItem(overlay, 0, anchorItem.height + 4)
        const abovePt = anchorItem.mapToItem(overlay, 0, -4)
        const margin = 8
        const targetH = Math.min(284, computedHeight)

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
        const items = filteredLanguages
        for (let i = 0; i < items.length; ++i) {
            if (!items[i].isCustom && (items[i].id || "") === currentLanguageId) {
                initialIdx = i
                break
            }
        }
        highlightedIndex = initialIdx

        open()
        Qt.callLater(function() {
            searchField.forceActiveFocus()
            languageList.positionViewAtIndex(highlightedIndex, ListView.Contain)
            popup.resumeScrollBarRevealLater()
        })
    }

    function commitSelection(entry) {
        if (!entry || codeBlockStart < 0)
            return
        const targetBlockStart = codeBlockStart
        const targetId = entry.id !== undefined ? entry.id : ""
        close()
        languageSelected(targetBlockStart, targetId)
    }

    onFilteredLanguagesChanged: {
        if (filteredLanguages.length === 0)
            highlightedIndex = -1
        else if (highlightedIndex < 0 || highlightedIndex >= filteredLanguages.length)
            highlightedIndex = 0
    }

    enter: Transition {
        NumberAnimation { property: "opacity"; from: 0.0; to: 1.0; duration: 100; easing.type: Easing.OutQuad }
    }
    exit: Transition {
        NumberAnimation { property: "opacity"; from: 1.0; to: 0.0; duration: 80; easing.type: Easing.InQuad }
    }

    background: Rectangle {
        radius: 8
        color: popup.darkMode
            ? Qt.tint(popup.palette.window, Qt.alpha("#ffffff", 0.05))
            : popup.palette.base
        border.width: 1
        border.color: Qt.alpha(popup.palette.text, popup.darkMode ? 0.16 : 0.14)
        antialiasing: true
    }

    contentItem: ColumnLayout {
        spacing: 0

        Item {
            Layout.fillWidth: true
            Layout.preferredHeight: popup.headerAreaHeight

            T.TextField {
                id: searchField
                anchors.fill: parent
                anchors.leftMargin: 8
                anchors.rightMargin: 8
                anchors.topMargin: 6
                anchors.bottomMargin: 6
                placeholderText: qsTr("Search language…")
                font.pixelSize: 12
                selectByMouse: true
                leftPadding: 8
                rightPadding: 8
                topPadding: 3
                bottomPadding: 3
                verticalAlignment: TextInput.AlignVCenter
                color: popup.palette.text
                selectionColor: popup.palette.highlight
                selectedTextColor: popup.palette.highlightedText
                placeholderTextColor: Qt.alpha(popup.palette.text, 0.45)

                Text {
                    visible: searchField.text.length === 0 && !searchField.preeditText
                    anchors.fill: parent
                    anchors.leftMargin: searchField.leftPadding
                    anchors.rightMargin: searchField.rightPadding
                    text: searchField.placeholderText
                    font: searchField.font
                    color: searchField.placeholderTextColor
                    verticalAlignment: Text.AlignVCenter
                    elide: Text.ElideRight
                }

                background: Rectangle {
                    radius: 5
                    color: Qt.alpha(popup.palette.text, popup.darkMode ? 0.07 : 0.05)
                    border.width: searchField.activeFocus ? 1 : 0
                    border.color: Qt.alpha(popup.palette.highlight, 0.55)
                }

                onTextChanged: {
                    popup.highlightedIndex = popup.filteredLanguages.length > 0 ? 0 : -1
                    popup.suspendScrollBarReveal()
                    languageList.positionViewAtBeginning()
                    popup.resumeScrollBarRevealLater()
                }

                Keys.onDownPressed: function(event) {
                    event.accepted = true
                    if (popup.filteredLanguages.length === 0)
                        return
                    popup.highlightedIndex = (popup.highlightedIndex + 1) % popup.filteredLanguages.length
                    languageList.positionViewAtIndex(popup.highlightedIndex, ListView.Contain)
                }

                Keys.onUpPressed: function(event) {
                    event.accepted = true
                    if (popup.filteredLanguages.length === 0)
                        return
                    popup.highlightedIndex =
                        (popup.highlightedIndex - 1 + popup.filteredLanguages.length) % popup.filteredLanguages.length
                    languageList.positionViewAtIndex(popup.highlightedIndex, ListView.Contain)
                }

                Keys.onReturnPressed: function(event) {
                    event.accepted = true
                    if (popup.highlightedIndex >= 0 && popup.highlightedIndex < popup.filteredLanguages.length)
                        popup.commitSelection(popup.filteredLanguages[popup.highlightedIndex])
                }

                Keys.onEnterPressed: function(event) {
                    event.accepted = true
                    if (popup.highlightedIndex >= 0 && popup.highlightedIndex < popup.filteredLanguages.length)
                        popup.commitSelection(popup.filteredLanguages[popup.highlightedIndex])
                }

                Keys.onEscapePressed: function(event) {
                    event.accepted = true
                    popup.close()
                }
            }
        }

        Rectangle {
            Layout.fillWidth: true
            Layout.preferredHeight: 1
            color: Qt.alpha(popup.palette.text, 0.08)
        }

        ListView {
            id: languageList
            Layout.fillWidth: true
            Layout.fillHeight: true
            clip: true
            topMargin: 4
            bottomMargin: 4
            boundsBehavior: Flickable.StopAtBounds
            model: popup.filteredLanguages

            SpanInspector { id: overscrollInspector }

            Component.onCompleted: overscrollInspector.installOverscrollFilter(languageList)

            onContentYChanged: {
                if (!languageScrollBar.ready)
                    return
                const minY = originY - topMargin
                const maxY = Math.max(minY, originY + contentHeight + bottomMargin - height)
                if (contentY < minY - 0.5 || contentY > maxY + 0.5)
                    languageScrollBar.showForScroll()
            }

            ScrollBar.vertical: OverlayScrollBar {
                id: languageScrollBar
                policy: languageList.contentHeight + languageList.topMargin + languageList.bottomMargin > languageList.height + 0.5
                    ? ScrollBar.AsNeeded
                    : ScrollBar.AlwaysOff
            }

            delegate: Item {
                id: rowItem
                required property int index
                required property var modelData

                readonly property bool isCurrent:
                    !modelData.isCustom && (modelData.id || "") === popup.currentLanguageId
                readonly property bool isHighlighted: popup.highlightedIndex === index

                width: languageList.width
                height: 28

                Rectangle {
                    anchors.fill: parent
                    anchors.leftMargin: 4
                    anchors.rightMargin: 4
                    radius: 5
                    color: rowItem.isHighlighted
                        ? Qt.alpha(popup.palette.highlight, popup.darkMode ? 0.24 : 0.14)
                        : "transparent"

                    RowLayout {
                        anchors.fill: parent
                        anchors.leftMargin: 8
                        anchors.rightMargin: 8
                        spacing: 6

                        Text {
                            Layout.preferredWidth: 14
                            text: rowItem.isCurrent ? "✓" : ""
                            font.pixelSize: 12
                            font.weight: Font.DemiBold
                            color: popup.palette.highlight
                            horizontalAlignment: Text.AlignHCenter
                            verticalAlignment: Text.AlignVCenter
                        }

                        Text {
                            Layout.fillWidth: true
                            text: rowItem.modelData ? (rowItem.modelData.name || "") : ""
                            textFormat: Text.PlainText
                            font.pixelSize: 13
                            font.weight: rowItem.isCurrent ? Font.Medium : Font.Normal
                            color: rowItem.modelData && rowItem.modelData.isCustom
                                ? popup.palette.highlight
                                : popup.palette.text
                            elide: Text.ElideRight
                            verticalAlignment: Text.AlignVCenter
                        }
                    }

                    MouseArea {
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onEntered: popup.highlightedIndex = rowItem.index
                        onClicked: popup.commitSelection(rowItem.modelData)
                    }
                }
            }
        }
    }
}
