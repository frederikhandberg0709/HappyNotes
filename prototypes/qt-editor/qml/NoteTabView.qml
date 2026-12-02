import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtQuick.Templates as T
import Notes.Editor

Item {
    id: root

    readonly property bool isNoteTab: true
    property int tabId: 0
    property real topInset: 0
    property Item scrollBarOverlay: null
    property bool isCurrentTab: false
    property string editorLayoutMode: "page"
    readonly property bool showsPage: editorLayoutMode !== "continuous"
    readonly property bool isPaginated: editorLayoutMode === "page"
    property real baseFontSize: 13
    property bool sourceMode: false
    property real modeSwitchScrollY: -1
    readonly property bool canSwitchDisplayMode: !editor.inputMethodComposing
        && !editorTap.pressed && !editor.activeTableIsComposing()
    readonly property bool switchingDisplayMode: modeSwitchScrollY >= 0
    property bool windowActive: false
    property bool modalBlocked: false
    property real devicePixelRatio: 1.0
    property string workspaceDirectory: ""
    property string noteName: ""
    property string noteUrl: ""
    property bool modified: false
    property int noteGeneration: 1

    readonly property bool inTable: editor.inTable
    readonly property bool canFormat: !editor.readOnly && !editor.inputMethodComposing

    signal metadataChanged(int tabId, string title, string fileUrl, bool modified)
    signal fileError(string heading, string message)
    signal mediaViewerRequested(string fileUrl, string altText, string fileName, bool isVideo)
    signal fileSavedAs(string fileUrl)

    SpanInspector { id: inspector }
    LocalNote { id: note }
    MediaImageStore {
        id: mediaStore
        onMediaUpdated: function(generation, freshnessKey) {
            if (generation !== root.noteGeneration)
                return
            editor.mediaCacheRevision += 1
            Qt.callLater(editor.refreshMarkdown)
        }
    }

    function notifyMetadata() {
        if (tabId > 0)
            metadataChanged(tabId, noteName || qsTr("Untitled"), noteUrl, modified)
    }

    function updateModified() {
        const nextModified = note.isModified(editor.textDocument)
        if (modified !== nextModified) {
            modified = nextModified
            notifyMetadata()
        }
    }

    function loadFile(url, silent) {
        const result = note.openFile(url)
        if (result.error) {
            if (!silent)
                fileError(qsTr("Could not open file"), result.error)
            return false
        }

        noteGeneration += 1
        modeSwitchScrollY = -1
        editor.suppressCaretReveal = false
        sourceMode = MarkdownEditorSettings.defaultSourceMode
        mediaStore.setNoteGeneration(noteGeneration)
        inspector.resetMediaState()

        // Assigning identical text is a no-op and would keep the previous note's undo history.
        editor.clearActiveTableCell()
        editor.tableHeights = ({})
        editor.renderedTables = []
        editor.renderedListMarkers = []
        editor.renderedHeadings = []
        editor.renderedCodeBlocks = []
        if (codeLanguagePopup.opened)
            codeLanguagePopup.close()
        editor.mediaHeights = ({})
        editor.mediaMetrics = ({})
        editor.renderedMedia = []
        if (editor.text === result.source)
            editor.text = result.source.length ? "" : "\n"
        editor.text = result.source
        editor.lastSyncedText = editor.text
        inspector.resetDocumentUndo(editor.textDocument)
        editor.syncUndoState()
        note.rememberSource(editor.textDocument)
        noteName = note.fileName()
        noteUrl = note.fileUrl()
        inspector.setNoteFileUrl(noteUrl)
        editor.cursorPosition = 0
        editor.previousCursorPosition = 0
        editor.deselect()
        modified = note.isModified(editor.textDocument)
        notifyMetadata()
        Qt.callLater(editor.refreshMarkdown)
        return true
    }

    function saveNote(url) {
        const error = url === undefined ? note.saveFile(editor.textDocument)
                                        : note.saveFileAs(url, editor.textDocument)
        if (error) {
            fileError(qsTr("Could not save note"), error)
            return false
        }
        noteName = note.fileName()
        noteUrl = note.fileUrl()
        modified = note.isModified(editor.textDocument)
        notifyMetadata()
        if (url !== undefined) {
            inspector.bindNoteFileUrl(noteUrl)
            fileSavedAs(noteUrl)
        }
        Qt.callLater(editor.refreshMarkdown)
        return true
    }

    function relocateFile(newUrl) {
        const oldUrl = note.fileUrl()
        if (!note.rebindFilePath(newUrl))
            return false
        noteName = note.fileName()
        noteUrl = note.fileUrl()
        inspector.relocateNoteFileUrl(oldUrl, noteUrl)
        notifyMetadata()
        Qt.callLater(editor.refreshMarkdown)
        return true
    }

    function focusEditor() {
        editor.forceActiveFocus()
    }

    function restoreSelectionAfterViewer() {
        editor.restoreSelectionAfterViewer()
    }

    function refreshMarkdown() {
        editor.refreshMarkdown()
    }

    function toggleSourceMode() {
        if (!canSwitchDisplayMode)
            return

        editorScrollView.cancelFlick()
        if (!switchingDisplayMode)
            modeSwitchScrollY = Math.max(0, editorScrollView.contentY)
        editor.suppressCaretReveal = true

        const table = editor.activeTableData()
        const tableView = table && tableRepeater.itemAt(editor.activeTableIndex)
        const cellSelection = tableView ? tableView.currentCellSelection() : null
        const backwards = editor.selectionStart !== editor.selectionEnd &&
            editor.cursorPosition === editor.selectionStart
        let start = backwards ? editor.selectionEnd : editor.selectionStart
        let end = editor.cursorPosition
        if (cellSelection) {
            const mapped = inspector.sourceTableSelection(
                editor.text, table.start, editor.activeTableRow, editor.activeTableCol,
                cellSelection.start, cellSelection.end)
            start = mapped && mapped.start !== undefined ? mapped.start : editor.activeCellDocumentPos()
            end = mapped && mapped.end !== undefined ? mapped.end : start
        }

        if (codeLanguagePopup.opened)
            codeLanguagePopup.close()
        editor.clearActiveTableCell()
        sourceMode = !sourceMode
        const previewCell = sourceMode ? null : inspector.prepareLivePreview(editor.text, start, end)

        editor.forceActiveFocus()
        if (start === end) {
            editor.cursorPosition = end
            editor.deselect()
        } else {
            editor.select(start, end)
        }
        editor.previousCursorPosition = end
        editor.refreshMarkdown()

        if (previewCell && previewCell.tableIndex !== undefined) {
            editor.enterTableCell(previewCell.tableIndex, previewCell.row, previewCell.col,
                                  "selection", 0, 0, previewCell)
        }
        // Table delegates can report new heights after being rebuilt.
        Qt.callLater(finishDisplayModeSwitch)
    }

    function finishDisplayModeSwitch() {
        if (!switchingDisplayMode)
            return

        editor.refreshMarkdown()
        const maxY = Math.max(0, editorScrollView.contentHeight - editorScrollView.height)
        editorScrollView.contentY = Math.min(modeSwitchScrollY, maxY)
        modeSwitchScrollY = -1
    }

    function toggleBold() { editor.toggleBold() }
    function toggleItalic() { editor.toggleItalic() }
    function toggleBulletList() { editor.toggleBulletList() }
    function toggleNumberedList() { editor.toggleNumberedList() }
    function toggleChecklist() { editor.toggleChecklist() }
    function toggleTaskCompletion() { editor.toggleTaskCompletion() }
    function insertCodeBlock() { editor.insertCodeBlock() }
    function insertTable() { editor.insertTable() }
    function tableAddRowAbove() { editor.tableAddRowAbove() }
    function tableAddRowBelow() { editor.tableAddRowBelow() }
    function tableDeleteRow() { editor.tableDeleteRow() }
    function tableAddColumnLeft() { editor.tableAddColumnLeft() }
    function tableAddColumnRight() { editor.tableAddColumnRight() }
    function tableDeleteColumn() { editor.tableDeleteColumn() }
    function formatTable() { editor.formatTable() }
    function tableDeleteTable() { editor.tableDeleteTable() }

    onIsCurrentTabChanged: {
        if (isCurrentTab) {
            editor.tableHeights = ({})
            Qt.callLater(editor.refreshMarkdown)
        } else if (codeLanguagePopup.opened) {
            codeLanguagePopup.close()
        }
    }

    onWorkspaceDirectoryChanged: {
        Qt.callLater(editor.refreshMarkdown)
    }

    onEditorLayoutModeChanged: {
        Qt.callLater(function() {
            editor.refreshMarkdown()
            const maxY = Math.max(0, editorScrollView.contentHeight - editorScrollView.height)
            if (editorScrollView.contentY > maxY)
                editorScrollView.contentY = maxY
            else if (editorScrollView.contentY < 0)
                editorScrollView.contentY = 0
        })
    }

    readonly property real pageHorizontalMargin: 15
    readonly property real pageMaxWidth: 850
    readonly property real pageTopMargin: root.topInset + 30
    readonly property real pageBottomMargin: 30
    readonly property real pageHeight: 1100
    readonly property real pageGap: 16
    readonly property real pageWidth:
        Math.min(Math.max(1, editorScrollView.width - pageHorizontalMargin * 2), pageMaxWidth)
    readonly property real pageX:
        Math.max(0, (editorScrollView.width - pageWidth) / 2)

    Component.onCompleted: {
        sourceMode = MarkdownEditorSettings.defaultSourceMode
        mediaStore.setNoteGeneration(noteGeneration)
        note.rememberSource(editor.textDocument)
    }

    Rectangle {
        anchors.fill: parent
        visible: !AppearanceSettings.translucent
        color: root.showsPage ? root.palette.window : editor.palette.base
    }

    Flickable {
        id: editorScrollView
        anchors.fill: parent
        clip: true
        flickableDirection: Flickable.VerticalFlick
        boundsBehavior: Flickable.StopAtBounds
        acceptedButtons: Qt.NoButton
        contentWidth: width
        contentHeight: root.showsPage
            ? Math.max(height, root.pageTopMargin + editor.height + root.pageBottomMargin)
            : Math.max(height, editor.implicitHeight)

        Component.onCompleted: inspector.installOverscrollFilter(editorScrollView)

        onContentYChanged: {
            editor.mediaScrollVersion += 1
            if (codeLanguagePopup.opened)
                codeLanguagePopup.close()
        }
        onContentXChanged: editor.mediaScrollVersion += 1

        ScrollBar.vertical: editorScrollBar

        Repeater {
            model: root.showsPage ? (root.isPaginated ? editor.pageCount : 1) : 0

            Rectangle {
                required property int index
                x: root.pageX
                y: root.pageTopMargin + index * root.pageHeight
                width: root.pageWidth
                height: root.isPaginated ? root.pageHeight - root.pageGap : editor.height
                radius: 20
                color: editor.palette.base
                border.color: Qt.alpha(editor.palette.text, 0.08)
            }
        }

        function ensureVisible(r) {
            if (editor.suppressCaretReveal || !editor.activeFocus
                    || editor.text.length !== editor.length || r.height <= 0)
                return
            const docY = editor.y + r.y
            const maxContentY = Math.max(0, contentHeight - height)
            const topThreshold = docY <= root.topInset + (root.showsPage ? 64 : 32)
                ? 0
                : Math.max(0, docY - root.topInset - 12)
            const bottomPad = root.showsPage ? 38 : 8
            if (contentY > topThreshold)
                contentY = topThreshold
            else if (contentY + height < docY + r.height + bottomPad)
                contentY = Math.min(maxContentY, docY + r.height + bottomPad - height)
        }

        T.TextArea {
            id: editor
            implicitWidth: contentWidth + leftPadding + rightPadding
            implicitHeight: (inputMethodComposing ? contentHeight : documentHeight) + topPadding + bottomPadding
            x: root.showsPage ? root.pageX : 0
            y: root.showsPage ? root.pageTopMargin : 0
            width: root.showsPage ? root.pageWidth : editorScrollView.width
            height: root.isPaginated
                ? pageCount * root.pageHeight - root.pageGap
                : Math.max(minimumEditorHeight, implicitHeight)

            readonly property real textLeft: leftPadding + textMargin
            readonly property real textWidth: width - textLeft - rightPadding - textMargin
            readonly property real minimumEditorHeight: root.showsPage
                ? Math.max(120, editorScrollView.height - root.pageTopMargin - root.pageBottomMargin)
                : editorScrollView.height
            readonly property int pageCount: Math.max(1, Math.ceil(documentHeight / root.pageHeight))
            property real documentHeight: 0

            color: palette.text
            font.pointSize: Math.max(1, root.baseFontSize * MarkdownEditorSettings.textScale)
            selectionColor: palette.highlight
            selectedTextColor: palette.highlightedText
            placeholderTextColor: palette.placeholderText
            verticalAlignment: TextEdit.AlignTop
            leftPadding: root.showsPage ? 0 : 28
            rightPadding: root.showsPage ? 0 : 28
            topPadding: root.showsPage ? 0 : (root.topInset + 28)
            bottomPadding: root.showsPage ? 0 : 20
            textMargin: root.showsPage ? 40 : 0
            background: Rectangle {
                color: !root.showsPage && !AppearanceSettings.translucent
                    ? editor.palette.base : "transparent"
            }

            onCursorRectangleChanged: editorScrollView.ensureVisible(cursorRectangle)

                // TODO: Use the user's Markdown delimiter color when editor settings are available.
                // Fall back to the theme's muted text color when no preference is set.
                property color markdownMarkerColor: placeholderTextColor
                readonly property color markdownLinkColor: palette.link
                readonly property bool isDarkMode: palette.base.hslLightness < 0.5
                property int formattedSelectionStart: -1
                property int formattedSelectionEnd: -1
                property var renderedTables: []
                property var tableHeights: ({})
                property int tableLayoutVersion: 0
                property var renderedListMarkers: []
                property int listLayoutVersion: 0
                property var renderedHeadings: []
                property int headingLayoutVersion: 0
                property var renderedCodeBlocks: []
                property int codeBlockLayoutVersion: 0
                property var availableCodeLanguages: []
                property int previousCursorPosition: 0
                property bool suppressCaretReveal: false
                property bool repairingCollapsedCursor: false
                property var renderedMedia: []
                property var mediaHeights: ({})
                property var mediaMetrics: ({})
                property int mediaCacheRevision: 0
                property int mediaLayoutVersion: 0
                property int mediaScrollVersion: 0
                property int savedViewerSelectionStart: 0
                property int savedViewerSelectionEnd: 0
                property int savedViewerCursorPosition: 0
                property string lastSyncedText: ""
                property bool customCanUndo: false
                property bool customCanRedo: false
                property int activeTableIndex: -1
                property int activeTableRow: -1
                property int activeTableCol: -1
                property int tableSyncToken: 0
                property bool syncingFromTableCell: false
                readonly property bool inTable: activeTableIndex >= 0
                readonly property bool mediaInteractionAllowed:
                    root.windowActive && root.isCurrentTab && !root.modalBlocked

                Accessible.name: qsTr("Markdown source")
                selectByMouse: true
                persistentSelection: true
                textFormat: TextEdit.PlainText
                wrapMode: TextEdit.Wrap
                text: ""

                function syncUndoState() {
                    customCanUndo = inspector.canUndoDocument(textDocument)
                    customCanRedo = inspector.canRedoDocument(textDocument)
                }

                function performUndo() {
                    if (readOnly || inputMethodComposing)
                        return
                    const nextPos = inspector.undoDocument(textDocument)
                    if (nextPos < 0)
                        return
                    lastSyncedText = text
                    syncUndoState()
                    deselect()
                    cursorPosition = Math.max(0, Math.min(nextPos, length))
                    tableSyncToken += 1
                    Qt.callLater(refreshMarkdown)
                    Qt.callLater(root.updateModified)
                }

                function performRedo() {
                    if (readOnly || inputMethodComposing)
                        return
                    const nextPos = inspector.redoDocument(textDocument)
                    if (nextPos < 0)
                        return
                    lastSyncedText = text
                    syncUndoState()
                    deselect()
                    cursorPosition = Math.max(0, Math.min(nextPos, length))
                    tableSyncToken += 1
                    Qt.callLater(refreshMarkdown)
                    Qt.callLater(root.updateModified)
                }

                function openMediaViewer(fileUrl, altText, fileName, isVideo) {
                    savedViewerSelectionStart = selectionStart
                    savedViewerSelectionEnd = selectionEnd
                    savedViewerCursorPosition = cursorPosition
                    root.mediaViewerRequested(fileUrl, altText, fileName, !!isVideo)
                }

                function restoreSelectionAfterViewer() {
                    forceActiveFocus()
                    const clampedStart = Math.max(0, Math.min(savedViewerSelectionStart, length))
                    const clampedEnd = Math.max(0, Math.min(savedViewerSelectionEnd, length))
                    const clampedCursor = Math.max(0, Math.min(savedViewerCursorPosition, length))
                    if (clampedStart !== clampedEnd) {
                        if (clampedCursor === clampedStart)
                            select(clampedEnd, clampedStart)
                        else
                            select(clampedStart, clampedEnd)
                    } else {
                        deselect()
                        cursorPosition = clampedCursor
                    }
                    Qt.callLater(refreshMarkdown)
                }

                function activateCurrentMedia() {
                    for (let i = 0; i < renderedMedia.length; ++i) {
                        const item = renderedMedia[i]
                        if (item && item.active) {
                            const metrics = mediaMetrics[item.occurrenceId]
                            if (metrics && metrics.status === "ready") {
                                openMediaViewer(item.fileUrl, item.alt, item.fileName, item.isVideo)
                                return true
                            }
                        }
                    }
                    return false
                }

                function clearActiveTableCell() {
                    activeTableIndex = -1
                    activeTableRow = -1
                    activeTableCol = -1
                }

                function activeTableData() {
                    if (activeTableIndex < 0 || activeTableIndex >= renderedTables.length)
                        return null
                    return renderedTables[activeTableIndex]
                }

                function activeTableIsComposing() {
                    const table = tableRepeater.itemAt(activeTableIndex)
                    return table ? table.activeCellIsComposing() : false
                }

                function activeCellDocumentPos() {
                    const tbl = activeTableData()
                    if (!tbl || !tbl.cells)
                        return cursorPosition
                    const idx = activeTableRow * tbl.columns + activeTableCol
                    if (idx >= 0 && idx < tbl.cells.length)
                        return tbl.cells[idx].editPosition
                    return tbl.start
                }

                function enterTableCell(tableIdx, row, col, mode, clickX, clickY, selection) {
                    if (root.sourceMode || tableIdx < 0 || tableIdx >= renderedTables.length)
                        return
                    if (selectionStart !== selectionEnd)
                        deselect()
                    const tbl = renderedTables[tableIdx]
                    const clampedRow = Math.max(0, Math.min(row, tbl.rowCount - 1))
                    const clampedCol = Math.max(0, Math.min(col, tbl.columns - 1))
                    activeTableIndex = tableIdx
                    activeTableRow = clampedRow
                    activeTableCol = clampedCol
                    Qt.callLater(function() {
                        const item = tableRepeater.itemAt(tableIdx)
                        if (!root.sourceMode && item && activeTableIndex === tableIdx
                                && activeTableRow === clampedRow && activeTableCol === clampedCol) {
                            item.focusCell(clampedRow, clampedCol, mode || "end",
                                           clickX || 0, clickY || 0, selection)
                        }
                    })
                }

                function exitTableToPosition(pos) {
                    clearActiveTableCell()
                    forceActiveFocus()
                    deselect()
                    cursorPosition = Math.max(0, Math.min(pos, length))
                    Qt.callLater(refreshMarkdown)
                }

                function exitTableAbove(tableIdx) {
                    if (tableIdx < 0 || tableIdx >= renderedTables.length)
                        return
                    const tbl = renderedTables[tableIdx]
                    const pos = inspector.positionBeforeTable(text, tbl.start)
                    if (pos >= 0)
                        exitTableToPosition(pos)
                }

                function exitTableBelow(tableIdx) {
                    if (tableIdx < 0 || tableIdx >= renderedTables.length)
                        return
                    const tbl = renderedTables[tableIdx]
                    const pos = inspector.positionAfterTable(text, tbl.end)
                    if (pos >= 0) {
                        exitTableToPosition(pos)
                        return
                    }
                    // Table is at the very end of the document: append a trailing line so the user can arrow past it.
                    const endPos = length
                    insert(endPos, "\n")
                    exitTableToPosition(endPos + 1)
                }

                // Painted behind TextArea text (z=0) and above TextArea background (z=-1).
                Item {
                    id: codeBlockBackgroundLayer
                    anchors.fill: parent
                    z: -0.5

                    Repeater {
                        id: codeBlockBgRepeater
                        model: editor.renderedCodeBlocks.length

                        Item {
                            id: codeBgItem
                            readonly property var cb: editor.renderedCodeBlocks[index] || null
                            readonly property int lastPos: cb
                                ? ((!cb.hasClosingFence || cb.closingActive) ? cb.end : cb.closingStart)
                                : 0
                            readonly property rect firstRect:
                                (editor.codeBlockLayoutVersion >= 0 && editor.contentHeight >= 0
                                 && editor.width >= 0 && cb && cb.openingStart <= editor.length)
                                ? editor.positionToRectangle(cb.openingStart)
                                : Qt.rect(0, 0, 0, 0)
                            readonly property rect lastRect:
                                (editor.codeBlockLayoutVersion >= 0 && editor.contentHeight >= 0
                                 && editor.width >= 0 && cb && lastPos >= 0 && lastPos <= editor.length)
                                ? editor.positionToRectangle(lastPos)
                                : firstRect
                            readonly property real cardTop: firstRect.y - 34
                            readonly property real bottomPad:
                                (cb && (!cb.hasClosingFence || cb.closingActive)) ? 8 : 0
                            readonly property real cardHeight:
                                Math.max(44, (lastRect.y + lastRect.height + bottomPad) - cardTop)

                            visible: cb !== null && firstRect.height > 0
                            x: editor.textLeft
                            y: cardTop
                            width: Math.max(120, editor.textWidth)
                            height: cardHeight

                            Rectangle {
                                anchors.fill: parent
                                radius: 8
                                color: editor.isDarkMode
                                    ? Qt.tint(editor.palette.base, Qt.alpha("#ffffff", 0.045))
                                    : Qt.tint(editor.palette.base, Qt.alpha(editor.palette.text, 0.035))
                                border.width: 1
                                border.color: Qt.alpha(editor.palette.text, editor.isDarkMode ? 0.12 : 0.10)
                                antialiasing: true
                                clip: true

                                // Subtle header strip background behind language badge & copy button.
                                Rectangle {
                                    anchors.top: parent.top
                                    anchors.left: parent.left
                                    anchors.right: parent.right
                                    anchors.margins: 1
                                    height: 29
                                    topLeftRadius: 7
                                    topRightRadius: 7
                                    color: Qt.alpha(editor.palette.text, editor.isDarkMode ? 0.03 : 0.025)
                                }

                                // Hairline divider below header bar.
                                Rectangle {
                                    x: 1
                                    y: 30
                                    width: Math.max(0, parent.width - 2)
                                    height: 1
                                    color: Qt.alpha(editor.palette.text, editor.isDarkMode ? 0.09 : 0.07)
                                }
                            }
                        }
                    }
                }

                // Interactive header controls (language dropdown button + copy button) above text.
                // Strictly bounded to each code block's 30px header bar so body text remains natively editable.
                Item {
                    id: codeBlockHeaderLayer
                    anchors.fill: parent
                    z: 3

                    Repeater {
                        id: codeBlockHeaderRepeater
                        model: editor.renderedCodeBlocks.length

                        Item {
                            id: codeHeaderItem
                            readonly property var cb: editor.renderedCodeBlocks[index] || null
                            readonly property rect firstRect:
                                (editor.codeBlockLayoutVersion >= 0 && editor.contentHeight >= 0
                                 && editor.width >= 0 && cb && cb.openingStart <= editor.length)
                                ? editor.positionToRectangle(cb.openingStart)
                                : Qt.rect(0, 0, 0, 0)
                            readonly property bool isDropdownOpenForThis:
                                codeLanguagePopup.opened && cb !== null && codeLanguagePopup.codeBlockStart === cb.start
                            property bool recentlyCopied: false

                            visible: cb !== null && firstRect.height > 0
                            x: editor.textLeft
                            y: firstRect.y - 34
                            width: Math.max(120, editor.textWidth)
                            height: 30

                            Timer {
                                id: copiedResetTimer
                                interval: 1400
                                repeat: false
                                onTriggered: codeHeaderItem.recentlyCopied = false
                            }

                            // Clickable programming language label with dropdown chevron.
                            Rectangle {
                                id: languageButton
                                anchors.left: parent.left
                                anchors.leftMargin: 8
                                anchors.verticalCenter: parent.verticalCenter
                                width: langRow.implicitWidth + 14
                                height: 22
                                radius: 5
                                antialiasing: true
                                color: codeHeaderItem.isDropdownOpenForThis
                                    ? Qt.alpha(editor.palette.text, editor.isDarkMode ? 0.14 : 0.10)
                                    : (langMouse.pressed
                                       ? Qt.alpha(editor.palette.text, editor.isDarkMode ? 0.12 : 0.09)
                                       : (langMouse.containsMouse
                                          ? Qt.alpha(editor.palette.text, editor.isDarkMode ? 0.08 : 0.06)
                                          : "transparent"))

                                Row {
                                    id: langRow
                                    anchors.centerIn: parent
                                    spacing: 5

                                    Text {
                                        text: codeHeaderItem.cb ? (codeHeaderItem.cb.displayLanguage || qsTr("Plain Text")) : ""
                                        textFormat: Text.PlainText
                                        font.pixelSize: 12
                                        font.weight: Font.Medium
                                        color: (langMouse.containsMouse || codeHeaderItem.isDropdownOpenForThis)
                                            ? editor.palette.text
                                            : Qt.alpha(editor.palette.text, 0.68)
                                        anchors.verticalCenter: parent.verticalCenter
                                    }

                                    Canvas {
                                        id: langChevron
                                        width: 8
                                        height: 6
                                        anchors.verticalCenter: parent.verticalCenter
                                        antialiasing: true
                                        readonly property color strokeColor:
                                            (langMouse.containsMouse || codeHeaderItem.isDropdownOpenForThis)
                                            ? editor.palette.text
                                            : Qt.alpha(editor.palette.text, 0.55)
                                        onStrokeColorChanged: requestPaint()
                                        onAvailableChanged: if (available) requestPaint()
                                        onVisibleChanged: if (visible) requestPaint()
                                        Component.onCompleted: requestPaint()

                                        onPaint: {
                                            const ctx = getContext("2d")
                                            ctx.clearRect(0, 0, width, height)
                                            ctx.strokeStyle = strokeColor
                                            ctx.lineWidth = 1.4
                                            ctx.lineCap = "round"
                                            ctx.lineJoin = "round"
                                            ctx.beginPath()
                                            ctx.moveTo(1.2, 1.5)
                                            ctx.lineTo(4.0, 4.5)
                                            ctx.lineTo(6.8, 1.5)
                                            ctx.stroke()
                                        }
                                    }
                                }

                                MouseArea {
                                    id: langMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    enabled: !editor.readOnly && !editor.inputMethodComposing && codeHeaderItem.cb !== null
                                    cursorShape: Qt.PointingHandCursor
                                    preventStealing: true
                                    onPressed: function(mouse) {
                                        mouse.accepted = true
                                    }
                                    onClicked: function(mouse) {
                                        mouse.accepted = true
                                        if (!codeHeaderItem.cb)
                                            return
                                        if (codeHeaderItem.isDropdownOpenForThis) {
                                            codeLanguagePopup.close()
                                        } else {
                                            codeLanguagePopup.openFor(
                                                languageButton,
                                                codeHeaderItem.cb.start,
                                                codeHeaderItem.cb.canonicalLanguage,
                                                codeHeaderItem.cb.language
                                            )
                                        }
                                    }
                                }

                                ToolTip.visible: langMouse.containsMouse && !codeHeaderItem.isDropdownOpenForThis
                                ToolTip.delay: 600
                                ToolTip.text: qsTr("Change language")
                            }

                            // Subtle Copy button on the right edge of the code block header.
                            Rectangle {
                                id: copyButton
                                anchors.right: parent.right
                                anchors.rightMargin: 8
                                anchors.verticalCenter: parent.verticalCenter
                                width: copyLabel.implicitWidth + 14
                                height: 22
                                radius: 5
                                antialiasing: true
                                color: copyMouse.pressed
                                    ? Qt.alpha(editor.palette.text, editor.isDarkMode ? 0.12 : 0.09)
                                    : (copyMouse.containsMouse
                                       ? Qt.alpha(editor.palette.text, editor.isDarkMode ? 0.08 : 0.06)
                                       : "transparent")

                                Text {
                                    id: copyLabel
                                    anchors.centerIn: parent
                                    text: codeHeaderItem.recentlyCopied ? qsTr("Copied") : qsTr("Copy")
                                    textFormat: Text.PlainText
                                    font.pixelSize: 11
                                    font.weight: Font.Medium
                                    color: codeHeaderItem.recentlyCopied
                                        ? editor.palette.highlight
                                        : (copyMouse.containsMouse
                                           ? editor.palette.text
                                           : Qt.alpha(editor.palette.text, 0.56))
                                }

                                MouseArea {
                                    id: copyMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    enabled: codeHeaderItem.cb !== null
                                    cursorShape: Qt.PointingHandCursor
                                    preventStealing: true
                                    onPressed: function(mouse) {
                                        mouse.accepted = true
                                    }
                                    onClicked: function(mouse) {
                                        mouse.accepted = true
                                        if (!codeHeaderItem.cb)
                                            return
                                        if (inspector.copyCodeBlockContent(editor.textDocument, codeHeaderItem.cb.start)) {
                                            codeHeaderItem.recentlyCopied = true
                                            copiedResetTimer.restart()
                                        }
                                    }
                                }

                                ToolTip.visible: copyMouse.containsMouse
                                ToolTip.delay: 600
                                ToolTip.text: qsTr("Copy code")
                            }
                        }
                    }
                }

                Item {
                    id: listMarkerOverlayLayer
                    anchors.fill: parent
                    z: 2

                    Repeater {
                        id: listMarkerRepeater
                        model: editor.renderedListMarkers.length

                        Item {
                            id: markerItem
                            readonly property var currentMarker: editor.renderedListMarkers[index] || null
                            readonly property rect contentRect:
                                (editor.listLayoutVersion >= 0 && editor.contentHeight >= 0
                                 && currentMarker && currentMarker.contentStart <= editor.length)
                                ? editor.positionToRectangle(currentMarker.contentStart)
                                : Qt.rect(0, 0, 0, 0)
                            readonly property int markerDepth: currentMarker ? currentMarker.depth : 0
                            readonly property int gutterWidth: currentMarker ? currentMarker.gutterWidth : 24
                            readonly property bool isOrdered: currentMarker ? !!currentMarker.isOrdered : false
                            readonly property bool isTask: currentMarker ? !!currentMarker.isTask : false
                            readonly property bool isChecked: currentMarker ? !!currentMarker.isChecked : false

                            visible: currentMarker !== null && contentRect.height > 0
                            x: Math.max(0, contentRect.x - gutterWidth)
                            y: contentRect.y
                            width: gutterWidth
                            height: contentRect.height

                            Rectangle {
                                visible: !markerItem.isOrdered && !markerItem.isTask
                                readonly property int shapeStyle: markerItem.markerDepth % 3
                                width: shapeStyle === 2 ? 5 : 6
                                height: width
                                radius: shapeStyle === 2 ? 1.2 : width / 2
                                anchors.verticalCenter: parent.verticalCenter
                                anchors.right: parent.right
                                anchors.rightMargin: 9
                                color: shapeStyle === 1 ? "transparent" : Qt.alpha(editor.color, 0.72)
                                border.width: shapeStyle === 1 ? 1.25 : 0
                                border.color: Qt.alpha(editor.color, 0.72)
                                antialiasing: true
                            }

                            Item {
                                visible: markerItem.isTask
                                width: 20
                                height: Math.max(20, parent.height)
                                anchors.verticalCenter: parent.verticalCenter
                                anchors.right: parent.right
                                anchors.rightMargin: 3

                                Rectangle {
                                    id: checkboxBox
                                    width: 14
                                    height: 14
                                    radius: 3.5
                                    anchors.centerIn: parent
                                    antialiasing: true
                                    color: markerItem.isChecked
                                        ? editor.palette.highlight
                                        : (checkboxMouse.containsMouse ? Qt.alpha(editor.color, 0.08) : "transparent")
                                    border.width: markerItem.isChecked ? 0 : 1.4
                                    border.color: checkboxMouse.containsMouse
                                        ? Qt.alpha(editor.color, 0.72)
                                        : Qt.alpha(editor.color, 0.45)

                                    Rectangle {
                                        visible: markerItem.isChecked
                                        x: 2.3
                                        y: 7.75
                                        width: 4.2
                                        height: 1.7
                                        radius: 0.85
                                        rotation: 45
                                        color: editor.palette.highlightedText
                                        antialiasing: true
                                    }

                                    Rectangle {
                                        visible: markerItem.isChecked
                                        x: 4.2
                                        y: 6.25
                                        width: 8.2
                                        height: 1.7
                                        radius: 0.85
                                        rotation: -45
                                        color: editor.palette.highlightedText
                                        antialiasing: true
                                    }
                                }

                                MouseArea {
                                    id: checkboxMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    enabled: !editor.readOnly && !editor.inputMethodComposing
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: function(mouse) {
                                        mouse.accepted = true
                                        if (markerItem.currentMarker)
                                            editor.toggleCheckboxAt(markerItem.currentMarker.lineStart)
                                    }
                                }
                            }

                            Text {
                                visible: markerItem.isOrdered
                                anchors.fill: parent
                                anchors.rightMargin: 6
                                text: markerItem.currentMarker ? (markerItem.currentMarker.label || "") : ""
                                textFormat: Text.PlainText
                                font: editor.font
                                color: Qt.alpha(editor.color, 0.62)
                                horizontalAlignment: Text.AlignRight
                                verticalAlignment: Text.AlignVCenter
                                elide: Text.ElideNone
                            }
                        }
                    }
                }

                Item {
                    id: tableOverlayLayer
                    anchors.fill: parent
                    z: 2

                    Repeater {
                        id: tableRepeater
                        model: editor.renderedTables.length

                        RenderedTable {
                            readonly property var currentTable: editor.renderedTables[index] || null
                            readonly property real availableWidth: Math.max(120, editor.textWidth)

                            visible: currentTable !== null
                            tableData: currentTable
                            spanInspector: inspector
                            baseFont: editor.font
                            markerColor: editor.markdownMarkerColor
                            linkColor: editor.markdownLinkColor
                            maxWidth: availableWidth
                            activeRow: editor.activeTableIndex === index ? editor.activeTableRow : -1
                            activeCol: editor.activeTableIndex === index ? editor.activeTableCol : -1
                            syncToken: editor.tableSyncToken
                            canUndo: editor.customCanUndo
                            canRedo: editor.customCanRedo
                            x: editor.textLeft
                            y: (editor.tableLayoutVersion >= 0 && editor.contentHeight >= 0
                                && currentTable && currentTable.start <= editor.length)
                               ? editor.positionToRectangle(currentTable.start).y
                               : 0

                            onCellActivated: function(row, col, mode, clickX, clickY) {
                                editor.enterTableCell(index, row, col, mode, clickX, clickY)
                            }

                            onCellTextEdited: function(row, col, newText) {
                                if (!currentTable)
                                    return
                                editor.syncingFromTableCell = true
                                inspector.setTableCell(editor.textDocument, currentTable.start, row, col, newText)
                                editor.refreshMarkdown()
                                editor.syncingFromTableCell = false
                            }

                            onAppendColumnRequested: {
                                if (!currentTable)
                                    return
                                const res = inspector.tableAppendColumn(editor.textDocument, currentTable.start)
                                if (res && res.col !== undefined) {
                                    editor.refreshMarkdown()
                                    editor.enterTableCell(index, 0, res.col, "start", 0, 0)
                                }
                            }

                            onAppendRowRequested: {
                                if (!currentTable)
                                    return
                                const res = inspector.tableAppendRow(editor.textDocument, currentTable.start)
                                if (res && res.row !== undefined) {
                                    editor.refreshMarkdown()
                                    editor.enterTableCell(index, res.row, 0, "start", 0, 0)
                                }
                            }

                            onMoveColumnRequested: function(fromCol, toCol) {
                                if (!currentTable)
                                    return
                                const wasActive = (editor.activeTableIndex === index)
                                let nextCol = editor.activeTableCol
                                if (wasActive) {
                                    if (nextCol === fromCol)
                                        nextCol = toCol
                                    else if (fromCol < nextCol && nextCol <= toCol)
                                        nextCol -= 1
                                    else if (toCol <= nextCol && nextCol < fromCol)
                                        nextCol += 1
                                }
                                if (inspector.tableMoveColumn(editor.textDocument, currentTable.start, fromCol, toCol)) {
                                    editor.tableSyncToken += 1
                                    editor.refreshMarkdown()
                                    if (wasActive)
                                        editor.enterTableCell(index, editor.activeTableRow, nextCol, "end", 0, 0)
                                }
                            }

                            onNavigateCellRequested: function(row, col, mode) {
                                editor.enterTableCell(index, row, col, mode, 0, 0)
                            }

                            onExitAboveRequested: editor.exitTableAbove(index)
                            onExitBelowRequested: editor.exitTableBelow(index)

                            onUndoRequested: editor.performUndo()

                            onRedoRequested: editor.performRedo()

                            onTableActionRequested: function(action) {
                                if (action === "addRowAbove")
                                    editor.tableAddRowAbove()
                                else if (action === "addRowBelow")
                                    editor.tableAddRowBelow()
                                else if (action === "deleteRow")
                                    editor.tableDeleteRow()
                                else if (action === "addColumnLeft")
                                    editor.tableAddColumnLeft()
                                else if (action === "addColumnRight")
                                    editor.tableAddColumnRight()
                                else if (action === "deleteColumn")
                                    editor.tableDeleteColumn()
                                else if (action === "formatTable")
                                    editor.formatTable()
                                else if (action === "deleteTable")
                                    editor.tableDeleteTable()
                            }

                            onMeasuredHeightChanged: function(tableKey, measuredHeight) {
                                const previous = editor.tableHeights[tableKey]
                                if (previous === undefined || Math.abs(previous - measuredHeight) > 1) {
                                    editor.tableHeights[tableKey] = measuredHeight
                                    Qt.callLater(editor.refreshMarkdown)
                                }
                            }
                        }
                    }
                }

                Item {
                    id: mediaOverlayLayer
                    anchors.fill: parent
                    z: 2

                    Repeater {
                        id: mediaRepeater
                        model: editor.renderedMedia.length

                        RenderedMedia {
                            readonly property var currentMedia: editor.renderedMedia[index] || null
                            readonly property var currentMetrics:
                                currentMedia ? (editor.mediaMetrics[currentMedia.occurrenceId] || null) : null

                            occurrenceId: currentMedia ? currentMedia.occurrenceId : ""
                            imageStore: mediaStore
                            cacheKey: currentMetrics ? (currentMetrics.cacheKey || "") : ""
                            cacheRevision: editor.mediaCacheRevision
                            fileUrl: currentMedia ? currentMedia.fileUrl : ""
                            fileName: currentMedia ? currentMedia.fileName : ""
                            altText: currentMedia ? currentMedia.alt : ""
                            isReady: currentMetrics !== null && currentMetrics.status === "ready"
                            isVideo: currentMedia ? !!currentMedia.isVideo : false
                            mediaWidth: currentMetrics ? (currentMetrics.mediaWidth || 0) : 0
                            mediaHeight: currentMetrics ? (currentMetrics.mediaHeight || 0) : 0
                            captionHeight: currentMetrics ? (currentMetrics.captionHeight || 0) : 0
                            captionFontSize: currentMetrics ? (currentMetrics.captionFontSize || 13) : 13
                            totalHeight: currentMetrics ? (currentMetrics.totalHeight || 0) : 0
                            baseFont: editor.font
                            captionColor: editor.markdownMarkerColor
                            viewportItem: editorScrollView
                            interactionAllowed: editor.mediaInteractionAllowed
                            geometryVersion: editor.mediaLayoutVersion + editor.mediaScrollVersion
                            x: editor.textLeft
                            y: {
                                if (editor.mediaLayoutVersion < 0 || editor.contentHeight < 0
                                        || !currentMedia || currentMedia.paragraphStart > editor.length)
                                    return 0
                                const topY = editor.positionToRectangle(currentMedia.paragraphStart).y
                                if (!currentMedia.active)
                                    return topY
                                const srcHeight = inspector.mediaSourceHeight(
                                    editor.textDocument, currentMedia.paragraphStart)
                                return topY + srcHeight + 8
                            }

                            onActivateRequested: function(_occId, url, alt, name, isVideo) {
                                editor.openMediaViewer(url, alt, name, isVideo)
                            }
                        }
                    }
                }

                HoverHandler {
                    id: editorHoverHandler
                    acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
                }

                HeadingCollapseOverlay {
                    id: headingCollapseOverlay
                    anchors.fill: parent
                    z: 3
                    editor: editor
                    renderedHeadings: editor.renderedHeadings
                    layoutVersion: editor.headingLayoutVersion
                    interactionEnabled: !editor.inputMethodComposing
                    pointerHovered: editorHoverHandler.hovered
                    pointerX: editorHoverHandler.point.position.x
                    pointerY: editorHoverHandler.point.position.y
                    onToggleRequested: function(headingIndex) {
                        editor.toggleHeadingCollapse(headingIndex)
                    }
                }

                TapHandler {
                    id: editorTap
                    acceptedModifiers: Qt.NoModifier
                    onSingleTapped: Qt.callLater(editor.adjustHeadingTap, editor.formattedSelectionStart,
                                                editor.formattedSelectionEnd)
                    onPressedChanged: {
                        if (!pressed)
                            Qt.callLater(editor.refreshMarkdown)
                    }
                }

                ContextMenu.menu: null

                EditorContextMenu {
                    id: editorContextMenu
                    target: editor
                    canUndo: editor.customCanUndo
                    canRedo: editor.customCanRedo
                    allowListActions: true
                    onUndoTriggered: editor.performUndo()
                    onRedoTriggered: editor.performRedo()
                    onBoldTriggered: editor.toggleBold()
                    onItalicTriggered: editor.toggleItalic()
                    onBulletListTriggered: editor.toggleBulletList()
                    onNumberedListTriggered: editor.toggleNumberedList()
                    onChecklistTriggered: editor.toggleChecklist()
                    onToggleCheckboxTriggered: editor.toggleTaskCompletion()
                    onCodeBlockTriggered: editor.insertCodeBlock()
                }

                CodeLanguagePopup {
                    id: codeLanguagePopup
                    languages: editor.availableCodeLanguages
                    darkMode: editor.isDarkMode
                    onLanguageSelected: function(blockStart, languageId) {
                        editor.setCodeBlockLanguage(blockStart, languageId)
                    }
                }

                function handleContextMenu(localX, localY, sceneX, sceneY, fromPointer) {
                    if (inputMethodComposing)
                        return
                    if (fromPointer) {
                        const caretPos = positionAt(localX, localY)
                        const caretRect = positionToRectangle(caretPos)
                        const sel = root.sourceMode
                            ? (caretPos < selectionStart || caretPos >= selectionEnd
                                ? { start: caretPos, end: caretPos } : null)
                            : inspector.contextMenuSelection(
                                textDocument,
                                selectionStart, selectionEnd,
                                formattedSelectionStart, formattedSelectionEnd,
                                caretPos,
                                localX, localY,
                                caretRect.x, caretRect.y, caretRect.height
                            )
                        if (sel && sel.start !== undefined && sel.end !== undefined) {
                            if (sel.start === sel.end) {
                                if (selectionStart !== selectionEnd || cursorPosition !== sel.start) {
                                    deselect()
                                    cursorPosition = sel.start
                                }
                            } else if (sel.start !== selectionStart || sel.end !== selectionEnd) {
                                select(sel.start, sel.end)
                            }
                        }
                        if (!activeFocus)
                            forceActiveFocus()
                        refreshMarkdown()
                        const popupPos = mapFromItem(null, sceneX, sceneY)
                        editorContextMenu.popup(editor, popupPos.x, popupPos.y)
                    } else {
                        const rect = positionToRectangle(cursorPosition)
                        editorContextMenu.popup(editor, rect.x, rect.y + rect.height)
                    }
                }

                function toggleHeadingCollapse(headingIndex) {
                    if (inputMethodComposing)
                        return
                    const selStart = activeTableIndex >= 0 ? activeCellDocumentPos() : selectionStart
                    const selEnd = activeTableIndex >= 0 ? selStart : selectionEnd
                    const res = inspector.toggleHeadingCollapse(text, headingIndex, selStart, selEnd)
                    if (!res || !res.toggled)
                        return
                    if (res.collapsed && activeTableIndex >= 0) {
                        const tbl = activeTableData()
                        if (tbl && tbl.start >= res.bodyStart && tbl.start < res.bodyEnd)
                            clearActiveTableCell()
                    }
                    if (res.moveCursorTo !== undefined && res.moveCursorTo >= 0) {
                        deselect()
                        cursorPosition = Math.max(0, Math.min(res.moveCursorTo, length))
                        previousCursorPosition = cursorPosition
                    }
                    refreshMarkdown()
                    Qt.callLater(function() {
                        const maxY = Math.max(0, editorScrollView.contentHeight - editorScrollView.height)
                        if (editorScrollView.contentY > maxY)
                            editorScrollView.contentY = maxY
                        else if (editorScrollView.contentY < 0)
                            editorScrollView.contentY = 0
                    })
                }

                function adjustHeadingTap(previousStart, previousEnd) {
                    if (!root.sourceMode && activeFocus && !inputMethodComposing && selectionStart === selectionEnd) {
                        const position = inspector.headingTapPosition(text, cursorPosition, previousStart, previousEnd)
                        if (position !== cursorPosition)
                            cursorPosition = position
                    }
                }

                function applyEditResult(result, cursorAtStart) {
                    if (!result || result.start === undefined || result.end === undefined)
                        return false

                    if (result.start === result.end) {
                        deselect()
                        cursorPosition = result.start
                    } else if (cursorAtStart) {
                        select(result.end, result.start)
                    } else {
                        select(result.start, result.end)
                    }
                    forceActiveFocus()
                    Qt.callLater(refreshMarkdown)
                    return true
                }

                function applyTextEdit(run) {
                    if (readOnly || inputMethodComposing)
                        return false

                    const cursorAtStart = selectionStart !== selectionEnd && cursorPosition === selectionStart
                    return applyEditResult(run(), cursorAtStart)
                }

                function toggleBold() {
                    if (activeTableIndex >= 0) {
                        const item = tableRepeater.itemAt(activeTableIndex)
                        if (item)
                            item.toggleBoldInActiveCell()
                        return
                    }
                    applyTextEdit(() => inspector.toggleBold(textDocument, selectionStart, selectionEnd))
                }

                function toggleItalic() {
                    if (activeTableIndex >= 0) {
                        const item = tableRepeater.itemAt(activeTableIndex)
                        if (item)
                            item.toggleItalicInActiveCell()
                        return
                    }
                    applyTextEdit(() => inspector.toggleItalic(textDocument, selectionStart, selectionEnd))
                }

                function toggleBulletList() {
                    if (activeTableIndex >= 0)
                        return
                    applyTextEdit(() => inspector.toggleBulletList(textDocument, selectionStart, selectionEnd))
                }

                function toggleNumberedList() {
                    if (activeTableIndex >= 0)
                        return
                    applyTextEdit(() => inspector.toggleNumberedList(textDocument, selectionStart, selectionEnd))
                }

                function toggleChecklist() {
                    if (activeTableIndex >= 0)
                        return
                    applyTextEdit(() => inspector.toggleChecklist(textDocument, selectionStart, selectionEnd))
                }

                function toggleTaskCompletion() {
                    if (activeTableIndex >= 0)
                        return
                    applyTextEdit(() => inspector.toggleTaskCompletion(textDocument, selectionStart, selectionEnd))
                }

                function toggleCheckboxAt(lineStart) {
                    if (readOnly || inputMethodComposing)
                        return
                    const hadFocus = activeFocus
                    const prevStart = selectionStart
                    const prevEnd = selectionEnd
                    const prevCursor = cursorPosition
                    const result = inspector.toggleCheckboxAt(textDocument, lineStart, prevStart, prevEnd)
                    if (!result || result.start === undefined)
                        return
                    if (hadFocus) {
                        if (prevStart === prevEnd) {
                            deselect()
                            cursorPosition = Math.max(0, Math.min(prevCursor, length))
                        } else if (prevCursor === prevStart) {
                            select(Math.min(prevEnd, length), Math.min(prevStart, length))
                        } else {
                            select(Math.min(prevStart, length), Math.min(prevEnd, length))
                        }
                    }
                    Qt.callLater(refreshMarkdown)
                }

                function insertLineBelow() {
                    applyTextEdit(() => inspector.insertLineBelow(textDocument, selectionStart, selectionEnd))
                }

                function insertLineAbove() {
                    applyTextEdit(() => inspector.insertLineAbove(textDocument, selectionStart, selectionEnd))
                }

                function moveParagraphUp() {
                    applyTextEdit(() => inspector.moveParagraphUp(textDocument, selectionStart, selectionEnd))
                }

                function moveParagraphDown() {
                    applyTextEdit(() => inspector.moveParagraphDown(textDocument, selectionStart, selectionEnd))
                }

                function cutParagraph() {
                    applyTextEdit(() => inspector.cutParagraph(textDocument, cursorPosition))
                }

                function duplicateParagraphUp() {
                    applyTextEdit(() => inspector.duplicateParagraphUp(textDocument, selectionStart, selectionEnd))
                }

                function duplicateParagraphDown() {
                    applyTextEdit(() => inspector.duplicateParagraphDown(textDocument, selectionStart, selectionEnd))
                }

                function insertCodeBlock() {
                    if (activeTableIndex >= 0)
                        return
                    applyTextEdit(() => inspector.insertCodeBlock(textDocument, selectionStart, selectionEnd))
                }

                function setCodeBlockLanguage(blockStart, languageId) {
                    if (readOnly || inputMethodComposing)
                        return
                    const prevStart = selectionStart
                    const prevEnd = selectionEnd
                    const cursorAtStart = prevStart !== prevEnd && cursorPosition === prevStart
                    const result = inspector.setCodeBlockLanguage(
                        textDocument, blockStart, languageId, prevStart, prevEnd)
                    if (!result || result.start === undefined || result.end === undefined) {
                        forceActiveFocus()
                        return
                    }
                    applyEditResult(result, cursorAtStart)
                }

                function insertTable() {
                    const pos = activeTableIndex >= 0 ? activeCellDocumentPos() : selectionStart
                    const endPos = activeTableIndex >= 0 ? pos : selectionEnd
                    const result = inspector.insertTable(textDocument, pos, endPos, 3, 2)
                    if (!result || result.start === undefined)
                        return
                    if (root.sourceMode) {
                        applyEditResult(result, false)
                        return
                    }
                    refreshMarkdown()
                    const cell = inspector.cellAtPosition(text, result.start)
                    if (cell && cell.tableIndex !== undefined)
                        enterTableCell(cell.tableIndex, cell.row, cell.col, "all", 0, 0)
                }

                function applyTableMenuEdit(run) {
                    const pos = activeCellDocumentPos()
                    const result = run(pos)
                    if (!result || result.start === undefined)
                        return
                    tableSyncToken += 1
                    refreshMarkdown()
                    const cell = inspector.cellAtPosition(text, result.start)
                    if (cell && cell.tableIndex !== undefined) {
                        enterTableCell(cell.tableIndex, cell.row, cell.col, "end", 0, 0)
                    } else {
                        exitTableToPosition(result.start)
                    }
                }

                function tableAddRowAbove() {
                    applyTableMenuEdit(pos => inspector.tableAddRowAbove(textDocument, pos, pos))
                }

                function tableAddRowBelow() {
                    applyTableMenuEdit(pos => inspector.tableAddRowBelow(textDocument, pos, pos))
                }

                function tableDeleteRow() {
                    applyTableMenuEdit(pos => inspector.tableDeleteRow(textDocument, pos, pos))
                }

                function tableDeleteTable() {
                    applyTableMenuEdit(pos => inspector.tableDeleteTable(textDocument, pos, pos))
                }

                function tableAddColumnLeft() {
                    applyTableMenuEdit(pos => inspector.tableAddColumnLeft(textDocument, pos, pos))
                }

                function tableAddColumnRight() {
                    applyTableMenuEdit(pos => inspector.tableAddColumnRight(textDocument, pos, pos))
                }

                function tableDeleteColumn() {
                    applyTableMenuEdit(pos => inspector.tableDeleteColumn(textDocument, pos, pos))
                }

                function formatTable() {
                    applyTableMenuEdit(pos => inspector.formatTable(textDocument, pos, pos))
                }

                Keys.onPressed: function(event) {
                    if (inputMethodComposing)
                        return

                    // Qt maps the macOS Command key to ControlModifier.
                    const modifiers = event.modifiers & ~Qt.KeypadModifier

                    if (event.key === Qt.Key_Escape && modifiers === Qt.NoModifier) {
                        if (activeFocus) {
                            event.accepted = true
                            focus = false
                            deselect()
                        }
                        return
                    }

                    if (readOnly)
                        return

                    if (event.matches(StandardKey.Cut) && selectionStart === selectionEnd) {
                        event.accepted = true
                        cutParagraph()
                        return
                    }

                    const hasSelection = selectionStart !== selectionEnd

                    // Allow arrow keys to skip collapsed heading sections and enter tables seamlessly.
                    if (!root.sourceMode && modifiers === Qt.NoModifier && !hasSelection) {
                        let dir = ""
                        if (event.key === Qt.Key_Down && inspector.isOnLastVisualLine(textDocument, cursorPosition))
                            dir = "down"
                        else if (event.key === Qt.Key_Up && inspector.isOnFirstVisualLine(textDocument, cursorPosition))
                            dir = "up"
                        else if (event.key === Qt.Key_Right)
                            dir = "right"
                        else if (event.key === Qt.Key_Left)
                            dir = "left"

                        if (dir !== "") {
                            const collapseTarget = inspector.collapsedArrowTarget(text, cursorPosition, dir)
                            if (collapseTarget >= 0) {
                                event.accepted = true
                                if (collapseTarget !== cursorPosition) {
                                    previousCursorPosition = cursorPosition
                                    cursorPosition = Math.max(0, Math.min(collapseTarget, length))
                                }
                                return
                            }
                            const entry = inspector.tableArrowEntry(text, cursorPosition, dir)
                            if (entry && entry.tableIndex !== undefined) {
                                event.accepted = true
                                enterTableCell(entry.tableIndex, entry.row, entry.col,
                                               entry.atEnd ? "end" : "start", 0, 0)
                                return
                            }
                        }
                    }

                    if (modifiers === Qt.AltModifier
                            && (event.key === Qt.Key_Up || event.key === Qt.Key_Down)) {
                        event.accepted = true
                        if (event.key === Qt.Key_Up)
                            moveParagraphUp()
                        else
                            moveParagraphDown()
                        return
                    }

                    if (modifiers === (Qt.ControlModifier | Qt.AltModifier)
                            && (event.key === Qt.Key_Up || event.key === Qt.Key_Down)) {
                        event.accepted = true
                        if (event.key === Qt.Key_Up)
                            duplicateParagraphUp()
                        else
                            duplicateParagraphDown()
                        return
                    }

                    if (!root.sourceMode && event.key === Qt.Key_Space && modifiers === Qt.AltModifier) {
                        if (activateCurrentMedia()) {
                            event.accepted = true
                            return
                        }
                    }

                    if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                        if (modifiers === Qt.ControlModifier) {
                            event.accepted = true
                            insertLineBelow()
                            return
                        }
                        if (modifiers === (Qt.ControlModifier | Qt.ShiftModifier)) {
                            event.accepted = true
                            insertLineAbove()
                            return
                        }
                        if (!root.sourceMode && modifiers === Qt.NoModifier) {
                            if (applyTextEdit(() => inspector.listEnter(textDocument, selectionStart, selectionEnd))) {
                                event.accepted = true
                                return
                            }
                            if (applyTextEdit(() => inspector.codeBlockEnter(textDocument, selectionStart, selectionEnd))) {
                                event.accepted = true
                                return
                            }
                        }
                        if (!root.sourceMode && modifiers === Qt.ShiftModifier) {
                            if (applyTextEdit(() => inspector.listShiftEnter(textDocument, selectionStart, selectionEnd))) {
                                event.accepted = true
                                return
                            }
                        }
                    }

                    if (!root.sourceMode && event.key === Qt.Key_Tab && modifiers === Qt.NoModifier) {
                        const cursorAtStart = selectionStart !== selectionEnd && cursorPosition === selectionStart
                        const tabRes = inspector.listTab(textDocument, selectionStart, selectionEnd, false)
                        if (tabRes && tabRes.handled) {
                            event.accepted = true
                            if (tabRes.start !== undefined && tabRes.end !== undefined)
                                applyEditResult(tabRes, cursorAtStart)
                            return
                        }
                        if (applyTextEdit(() => inspector.codeBlockTab(textDocument, selectionStart, selectionEnd, false))) {
                            event.accepted = true
                            return
                        }
                    }

                    if (!root.sourceMode && ((event.key === Qt.Key_Backtab
                            && (modifiers === Qt.NoModifier || modifiers === Qt.ShiftModifier))
                            || (event.key === Qt.Key_Tab && modifiers === Qt.ShiftModifier))) {
                        const cursorAtStart = selectionStart !== selectionEnd && cursorPosition === selectionStart
                        const tabRes = inspector.listTab(textDocument, selectionStart, selectionEnd, true)
                        if (tabRes && tabRes.handled) {
                            event.accepted = true
                            if (tabRes.start !== undefined && tabRes.end !== undefined)
                                applyEditResult(tabRes, cursorAtStart)
                            return
                        }
                        if (applyTextEdit(() => inspector.codeBlockTab(textDocument, selectionStart, selectionEnd, true))) {
                            event.accepted = true
                            return
                        }
                    }

                    if (!root.sourceMode && event.key === Qt.Key_Backspace && modifiers === Qt.NoModifier && !hasSelection) {
                        if (applyTextEdit(() => inspector.listBackspace(textDocument, cursorPosition))) {
                            event.accepted = true
                            return
                        }
                    }

                    if (Qt.platform.os !== "osx" || event.key !== Qt.Key_Backspace
                            || event.modifiers !== Qt.ControlModifier)
                        return

                    event.accepted = true
                    if (selectionStart !== selectionEnd) {
                        remove(selectionStart, selectionEnd)
                        return
                    }

                    const start = inspector.visualLineStart(textDocument, cursorPosition)
                    const listContentStart = root.sourceMode ? -1 : inspector.listLineContentStart(text, cursorPosition)
                    const deleteStart = (listContentStart >= 0 && listContentStart > start)
                        ? listContentStart
                        : start
                    if (deleteStart < cursorPosition)
                        remove(deleteStart, cursorPosition)
                }

                function serializedKeyedHeights(heightMap) {
                    const pairs = []
                    for (const key in heightMap) {
                        const value = heightMap[key]
                        if (value > 0)
                            pairs.push(key + "=" + Math.ceil(value))
                    }
                    return pairs.join(";")
                }

                function refreshMarkdown() {
                    // Keep the layout used for hit testing until the tap finishes.
                    if (editorTap.pressed || inputMethodComposing)
                        return

                    formattedSelectionStart = activeFocus ? selectionStart : -1
                    formattedSelectionEnd = activeFocus ? selectionEnd : -1
                    const overlayResult = inspector.updateMarkdown(
                        textDocument, text, formattedSelectionStart, formattedSelectionEnd,
                        root.sourceMode, markdownMarkerColor, markdownLinkColor, isDarkMode,
                        serializedKeyedHeights(tableHeights),
                        serializedKeyedHeights(mediaHeights),
                        note.noteDirectory(),
                        root.workspaceDirectory)
                    documentHeight = inspector.layoutDocument(textDocument, root.isPaginated ? root.pageHeight : -1)
                    renderedTables = (overlayResult && overlayResult.tables) ? overlayResult.tables : []
                    renderedListMarkers = (overlayResult && overlayResult.listMarkers) ? overlayResult.listMarkers : []
                    renderedHeadings = (overlayResult && overlayResult.headings) ? overlayResult.headings : []
                    renderedCodeBlocks = (overlayResult && overlayResult.codeBlocks) ? overlayResult.codeBlocks : []
                    if (root.sourceMode) {
                        renderedMedia = []
                        mediaMetrics = ({})
                        return
                    }
                    const mediaList = (overlayResult && overlayResult.media) ? overlayResult.media : []

                    const availableMediaWidth = Math.max(50, editor.textWidth)
                    const dpr = root.devicePixelRatio > 0 ? root.devicePixelRatio : 1.0
                    const nextMetrics = ({})
                    const activeOccIds = ({})
                    let heightsChanged = false

                    for (let i = 0; i < mediaList.length; ++i) {
                        const item = mediaList[i]
                        activeOccIds[item.occurrenceId] = true
                        const res = mediaStore.requestMedia(
                            item.fileUrl,
                            item.freshnessKey,
                            root.noteGeneration,
                            availableMediaWidth,
                            item.requestedWidth,
                            item.isWiki,
                            item.alt.length > 0,
                            dpr,
                            !!item.isVideo)
                        nextMetrics[item.occurrenceId] = res
                        const nextH = (res && res.status === "ready" && res.totalHeight > 0)
                                      ? Math.ceil(res.totalHeight)
                                      : 0
                        const prevH = mediaHeights[item.occurrenceId] || 0
                        if (Math.abs(nextH - prevH) > 0) {
                            if (nextH > 0)
                                mediaHeights[item.occurrenceId] = nextH
                            else
                                delete mediaHeights[item.occurrenceId]
                            heightsChanged = true
                        }
                    }

                    for (const oldKey in mediaHeights) {
                        if (!activeOccIds[oldKey]) {
                            delete mediaHeights[oldKey]
                            heightsChanged = true
                        }
                    }

                    mediaMetrics = nextMetrics
                    renderedMedia = mediaList

                    if (activeTableIndex >= renderedTables.length) {
                        clearActiveTableCell()
                    } else if (activeTableIndex >= 0) {
                        const tbl = renderedTables[activeTableIndex]
                        if (activeTableRow >= tbl.rowCount)
                            activeTableRow = Math.max(0, tbl.rowCount - 1)
                        if (activeTableCol >= tbl.columns)
                            activeTableCol = Math.max(0, tbl.columns - 1)
                    }
                    Qt.callLater(function() {
                        editor.tableLayoutVersion += 1
                        editor.mediaLayoutVersion += 1
                        editor.listLayoutVersion += 1
                        editor.headingLayoutVersion += 1
                        editor.codeBlockLayoutVersion += 1
                    })
                    if (heightsChanged)
                        Qt.callLater(refreshMarkdown)
                }

                onActiveFocusChanged: {
                    if (activeFocus) {
                        clearActiveTableCell()
                        // If the caret somehow landed inside a rendered table (e.g. PageUp/Down), enter that cell.
                        if (!root.sourceMode && !root.switchingDisplayMode && selectionStart === selectionEnd) {
                            const cell = inspector.cellAtPosition(text, cursorPosition)
                            if (cell && cell.tableIndex !== undefined)
                                enterTableCell(cell.tableIndex, cell.row, cell.col, "end", 0, 0)
                        }
                    }
                    Qt.callLater(refreshMarkdown)
                }

                Component.onCompleted: {
                    lastSyncedText = text
                    availableCodeLanguages = inspector.codeLanguages() || []
                    inspector.initDocumentUndo(textDocument)
                    syncUndoState()
                    inspector.installContextMenuFilter(editor)
                    Qt.callLater(refreshMarkdown)
                }
                onWidthChanged: {
                    tableHeights = ({})
                    Qt.callLater(refreshMarkdown)
                }
                onTextChanged: {
                    // Ignore format-only QTextDocument notifications (e.g. block bottomMargin updates).
                    if (text === lastSyncedText)
                        return
                    lastSyncedText = text
                    suppressCaretReveal = false
                    syncUndoState()
                    const collapseChanged = !root.sourceMode && inspector.reconcileCollapsedState(text)
                    if (!syncingFromTableCell) {
                        tableSyncToken += 1
                        if (collapseChanged)
                            refreshMarkdown()
                        else
                            Qt.callLater(refreshMarkdown)
                    }
                    Qt.callLater(root.updateModified)
                }
                onCursorPositionChanged: {
                    if (!root.switchingDisplayMode && suppressCaretReveal) {
                        suppressCaretReveal = false
                        Qt.callLater(editorScrollView.ensureVisible, cursorRectangle)
                    }
                    if (!root.sourceMode && !root.switchingDisplayMode && !repairingCollapsedCursor
                            && !syncingFromTableCell && activeFocus && selectionStart === selectionEnd
                            && text === lastSyncedText && text.length === length) {
                        const repaired = inspector.repairCollapsedCaret(
                            textDocument, cursorPosition, previousCursorPosition)
                        if (repaired >= 0 && repaired !== cursorPosition) {
                            repairingCollapsedCursor = true
                            cursorPosition = Math.max(0, Math.min(repaired, length))
                            previousCursorPosition = cursorPosition
                            repairingCollapsedCursor = false
                            Qt.callLater(refreshMarkdown)
                            return
                        }
                        const cell = inspector.cellAtPosition(text, cursorPosition)
                        if (cell && cell.tableIndex !== undefined) {
                            enterTableCell(cell.tableIndex, cell.row, cell.col, "end", 0, 0)
                            return
                        }
                    }
                    previousCursorPosition = cursorPosition
                    Qt.callLater(refreshMarkdown)
                }
                onSelectionStartChanged: Qt.callLater(refreshMarkdown)
                onSelectionEndChanged: Qt.callLater(refreshMarkdown)
                onMarkdownMarkerColorChanged: Qt.callLater(refreshMarkdown)
                onMarkdownLinkColorChanged: Qt.callLater(refreshMarkdown)
                onIsDarkModeChanged: Qt.callLater(refreshMarkdown)
                onFontChanged: {
                    tableHeights = ({})
                    Qt.callLater(refreshMarkdown)
                }
                onInputMethodComposingChanged: Qt.callLater(refreshMarkdown)
        }
    }

    Item {
        id: scrollBarHost
        parent: root.scrollBarOverlay ? root.scrollBarOverlay : root
        anchors.fill: parent
        visible: root.visible

        OverlayScrollBar {
            id: editorScrollBar
            orientation: Qt.Vertical
            anchors.top: parent.top
            anchors.bottom: parent.bottom
            anchors.right: parent.right
        }
    }
}
