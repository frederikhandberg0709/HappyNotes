import QtQuick
import QtQuick.Controls
import QtQuick.Dialogs as NativeDialogs
import QtQuick.Layouts
import Notes.Editor

ApplicationWindow {
    id: window
    width: 820
    height: 420
    visible: false
    title: (modified ? "*" : "") + (noteName || qsTr("Untitled"))
           + (workspace && workspace.name ? " — " + workspace.name : "")
           + " — " + qsTr("Markdown Editor Prototype")

    property int windowId: 0
    property bool useSampleText: false
    property string noteName
    property string noteUrl
    property url workspaceFolder
    property var workspace: null
    property bool modified: false
    property bool allowClose: false
    property bool closedNotified: false
    property bool viewerOpenedFromSidebar: false
    property int noteGeneration: 1

    signal newWindowRequested(int sourceWindowId)
    signal launchWindowRequested()
    signal windowActivated(int windowId)
    signal folderChanged(int windowId, url folderUrl)
    signal windowClosed(int windowId)

    SpanInspector { id: inspector }
    LocalNote { id: note }
    WorkspaceWatcher {
        id: workspaceWatcher
        onChanged: {
            if (window.workspace !== null && window.workspaceFolder.toString().length > 0)
                window.refreshFolder(window.workspaceFolder, false, true)
        }
    }
    MediaImageStore {
        id: mediaStore
        onMediaUpdated: function(generation, freshnessKey) {
            if (generation !== window.noteGeneration)
                return
            editor.mediaCacheRevision += 1
            Qt.callLater(editor.refreshMarkdown)
        }
    }

    onActiveChanged: {
        if (active) {
            if (windowId > 0)
                windowActivated(windowId)
            if (workspace !== null && workspaceFolder.toString().length > 0)
                refreshFolder(workspaceFolder, false, true)
        }
    }

    function updateModified() {
        modified = note.isModified(editor.textDocument)
    }

    function refreshFolder(url, resetExpansion, silent) {
        const result = note.listFolder(url)
        if (result.error) {
            if (!silent)
                showFileError(qsTr("Could not read folder"), result.error)
            return false
        }
        workspace = result
        noteSidebar.setWorkspace(result, !!resetExpansion)
        return true
    }

    function openFolder(url) {
        if (!refreshFolder(url, true, false))
            return false

        workspaceFolder = url
        openDialog.currentFolder = url
        saveDialog.currentFolder = url
        if (windowId > 0)
            folderChanged(windowId, url)
        noteSidebar.focusFiles()
        Qt.callLater(editor.refreshMarkdown)
        return true
    }

    function requestOpenFile(entry) {
        if (!entry || !entry.url)
            return
        if (entry.kind === "image") {
            viewerOpenedFromSidebar = true
            mediaViewer.openMedia(entry.url, "", entry.name || "")
            return
        }
        requestOpenNote(entry.url)
    }

    function requestOpenNote(url) {
        if (noteUrl === url) {
            editor.forceActiveFocus()
            return
        }
        confirmLeaving(function() { openNote(url) })
    }

    function openNote(url) {
        const result = note.openFile(url)
        if (result.error) {
            showFileError(qsTr("Could not open file"), result.error)
            return false
        }

        if (mediaViewer.opened)
            mediaViewer.close()

        noteGeneration += 1
        mediaStore.setNoteGeneration(noteGeneration)
        inspector.resetMediaState()

        // Assigning identical text is a no-op and would keep the previous note's undo history.
        editor.clearActiveTableCell()
        editor.tableHeights = ({})
        editor.renderedTables = []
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
        editor.cursorPosition = 0
        editor.deselect()
        editor.forceActiveFocus()
        updateModified()
        Qt.callLater(editor.refreshMarkdown)
        return true
    }

    function saveNote(url) {
        const error = url === undefined ? note.saveFile(editor.textDocument)
                                        : note.saveFileAs(url, editor.textDocument)
        if (error) {
            showFileError(qsTr("Could not save note"), error)
            return false
        }
        noteName = note.fileName()
        noteUrl = note.fileUrl()
        updateModified()
        if (url !== undefined && workspace) {
            refreshFolder(workspaceFolder, false)
            noteSidebar.revealFile(noteUrl, true)
        }
        Qt.callLater(editor.refreshMarkdown)
        return true
    }

    function requestSave(afterSave) {
        if (!noteName) {
            saveDialog.afterSave = afterSave
            saveDialog.open()
        } else if (saveNote() && afterSave) {
            afterSave()
        }
    }

    function confirmLeaving(proceed) {
        updateModified()
        if (modified) {
            unsavedDialog.proceed = proceed
            unsavedDialog.open()
        } else {
            proceed()
        }
    }

    function showFileError(heading, message) {
        errorDialog.title = heading
        errorDialog.text = message
        errorDialog.open()
    }

    function canFormatEditor() {
        return window.active && !editor.readOnly && !editor.inputMethodComposing
               && !unsavedDialog.opened && !mediaViewer.opened && !noteSidebar.activeFocus
    }

    Component.onCompleted: {
        mediaStore.setNoteGeneration(noteGeneration)
        note.rememberSource(editor.textDocument)
    }

    onClosing: function(event) {
        updateModified()
        if (!allowClose && modified) {
            event.accepted = false
            confirmLeaving(function() {
                allowClose = true
                Qt.callLater(function() { window.close() })
            })
            return
        }
        if (!closedNotified) {
            closedNotified = true
            workspaceWatcher.clear()
            windowClosed(windowId)
        }
    }

    menuBar: MenuBar {
        Menu {
            title: qsTr("&File")

            Action {
                text: qsTr("New &Window")
                shortcut: StandardKey.New
                enabled: window.active
                onTriggered: window.newWindowRequested(window.windowId)
            }
            Action {
                text: qsTr("Open &Launch Window…")
                shortcut: "Ctrl+Shift+N"
                enabled: window.active
                onTriggered: window.launchWindowRequested()
            }
            MenuSeparator {}
            Action {
                text: qsTr("&Open…")
                shortcut: StandardKey.Open
                enabled: window.active
                onTriggered: window.confirmLeaving(function() { openDialog.open() })
            }
            Action {
                text: qsTr("Open &Folder…")
                shortcut: "Ctrl+Shift+O"
                enabled: window.active
                onTriggered: folderDialog.open()
            }
            Action {
                text: qsTr("&Save")
                shortcut: StandardKey.Save
                enabled: window.active
                onTriggered: window.requestSave()
            }
            Action {
                text: qsTr("Save &As…")
                shortcut: StandardKey.SaveAs
                enabled: window.active
                onTriggered: {
                    saveDialog.afterSave = null
                    saveDialog.open()
                }
            }
            MenuSeparator {}
            Action {
                text: qsTr("&Close Window")
                shortcut: "Ctrl+W"
                enabled: window.active
                onTriggered: window.close()
            }
        }
        Menu {
            title: qsTr("F&ormat")

            Action {
                text: qsTr("&Bold")
                shortcut: StandardKey.Bold
                enabled: window.canFormatEditor()
                onTriggered: editor.toggleBold()
            }
            Action {
                text: qsTr("&Italic")
                shortcut: StandardKey.Italic
                enabled: window.canFormatEditor()
                onTriggered: editor.toggleItalic()
            }
        }
        Menu {
            title: qsTr("&Table")

            Action {
                text: qsTr("&Insert Table")
                shortcut: "Ctrl+Alt+T"
                enabled: window.canFormatEditor()
                onTriggered: editor.insertTable()
            }
            MenuSeparator {}
            Action {
                text: qsTr("Add Row &Above")
                enabled: window.canFormatEditor() && editor.inTable
                onTriggered: editor.tableAddRowAbove()
            }
            Action {
                text: qsTr("Add Row &Below")
                enabled: window.canFormatEditor() && editor.inTable
                onTriggered: editor.tableAddRowBelow()
            }
            Action {
                text: qsTr("&Delete Row")
                enabled: window.canFormatEditor() && editor.inTable
                onTriggered: editor.tableDeleteRow()
            }
            MenuSeparator {}
            Action {
                text: qsTr("Add Column &Left")
                enabled: window.canFormatEditor() && editor.inTable
                onTriggered: editor.tableAddColumnLeft()
            }
            Action {
                text: qsTr("Add Column &Right")
                enabled: window.canFormatEditor() && editor.inTable
                onTriggered: editor.tableAddColumnRight()
            }
            Action {
                text: qsTr("Delete &Column")
                enabled: window.canFormatEditor() && editor.inTable
                onTriggered: editor.tableDeleteColumn()
            }
            MenuSeparator {}
            Action {
                text: qsTr("&Format Table")
                enabled: window.canFormatEditor() && editor.inTable
                onTriggered: editor.formatTable()
            }
            Action {
                text: qsTr("Delete Table")
                enabled: window.canFormatEditor() && editor.inTable
                onTriggered: editor.tableDeleteTable()
            }
        }
    }

    NativeDialogs.FolderDialog {
        id: folderDialog
        title: qsTr("Open Notes Folder")
        onAccepted: window.openFolder(selectedFolder)
    }

    NativeDialogs.FileDialog {
        id: openDialog
        title: qsTr("Open Markdown File")
        nameFilters: [qsTr("Markdown files (*.md *.markdown)"), qsTr("All files (*)")]
        onAccepted: {
            if (window.openNote(selectedFile))
                saveDialog.currentFolder = currentFolder
        }
    }

    NativeDialogs.FileDialog {
        id: saveDialog
        property var afterSave

        title: qsTr("Save Markdown File")
        fileMode: NativeDialogs.FileDialog.SaveFile
        nameFilters: [qsTr("Markdown files (*.md *.markdown)"), qsTr("All files (*)")]
        defaultSuffix: "md"
        onRejected: afterSave = null
        onAccepted: {
            const proceed = afterSave
            afterSave = null
            if (window.saveNote(selectedFile)) {
                openDialog.currentFolder = currentFolder
                if (proceed)
                    proceed()
            }
        }
    }

    Dialog {
        id: unsavedDialog
        property var proceed

        anchors.centerIn: Overlay.overlay
        title: qsTr("Save changes?")
        modal: true
        standardButtons: Dialog.Save | Dialog.Discard | Dialog.Cancel
        closePolicy: Popup.CloseOnEscape

        Label { text: qsTr("This note has unsaved changes.") }

        onAccepted: Qt.callLater(window.requestSave, proceed)
        onDiscarded: {
            close()
            Qt.callLater(proceed)
        }
    }

    NativeDialogs.MessageDialog {
        id: errorDialog
        buttons: NativeDialogs.MessageDialog.Ok
    }

    MediaViewer {
        id: mediaViewer
        onViewerClosed: {
            if (window.viewerOpenedFromSidebar) {
                window.viewerOpenedFromSidebar = false
                noteSidebar.focusFiles()
            } else {
                editor.restoreSelectionAfterViewer()
            }
        }
    }

    NoteSidebar {
        id: noteSidebar
        anchors.left: parent.left
        anchors.top: parent.top
        anchors.bottom: parent.bottom
        width: visible ? Math.min(240, window.width * 0.36) : 0
        visible: window.workspace !== null
        localNote: note
        activeFile: window.noteUrl
        onFileRequested: entry => window.requestOpenFile(entry)
        onFolderError: (heading, message) => window.showFileError(heading, message)
        onRefreshRequested: {
            if (window.workspaceFolder)
                window.refreshFolder(window.workspaceFolder, false, false)
        }
        onWatchedFoldersChanged: urls => workspaceWatcher.setWatchedUrls(urls)
    }

    Rectangle {
        id: sidebarDivider
        anchors.left: noteSidebar.right
        anchors.top: parent.top
        anchors.bottom: parent.bottom
        width: noteSidebar.visible ? 1 : 0
        color: window.palette.mid
    }

    ColumnLayout {
        anchors.left: sidebarDivider.right
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.bottom: parent.bottom
        anchors.margins: 20
        spacing: 12

        Label {
            text: qsTr("Markdown source")
            font.bold: true
        }

        ScrollView {
            id: editorScrollView
            Layout.fillWidth: true
            Layout.fillHeight: true

            Connections {
                target: editorScrollView.contentItem
                ignoreUnknownSignals: true
                function onContentYChanged() { editor.mediaScrollVersion += 1 }
                function onContentXChanged() { editor.mediaScrollVersion += 1 }
            }

            TextArea {
                id: editor

                // TODO: Use the user's Markdown delimiter color when editor settings are available.
                // Fall back to the theme's muted text color when no preference is set.
                property color markdownMarkerColor: placeholderTextColor
                readonly property color markdownLinkColor: palette.link
                property int formattedSelectionStart: -1
                property int formattedSelectionEnd: -1
                property var renderedTables: []
                property var tableHeights: ({})
                property int tableLayoutVersion: 0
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
                    window.active && !mediaViewer.opened && !unsavedDialog.opened && !errorDialog.visible

                Accessible.name: qsTr("Markdown source")
                focus: true
                selectByMouse: true
                persistentSelection: true
                textFormat: TextEdit.PlainText
                wrapMode: TextEdit.Wrap
                text: window.useSampleText
                      ? "# Markdown headings\n\n## With *inline styles*\n\n📝 **Bold** and *italic* on the same line.\n\nTry ==highlight==, ~~strikethrough~~, or ==~~both~~==.\n\nTry a [link](https://example.com), <https://example.com>, or www.example.com.\n\n| Feature | Status | Notes |\n| --- | --- | --- |\n| **Tables** | Ready | Click any cell to edit |\n| *Inline* | ==Live== | [GFM](https://github.github.com/gfm/#tables-extension-) |\n\nPress Up or Down to navigate into the table."
                      : ""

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
                    Qt.callLater(window.updateModified)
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
                    Qt.callLater(window.updateModified)
                }

                function openMediaViewer(fileUrl, altText, fileName) {
                    window.viewerOpenedFromSidebar = false
                    savedViewerSelectionStart = selectionStart
                    savedViewerSelectionEnd = selectionEnd
                    savedViewerCursorPosition = cursorPosition
                    mediaViewer.openMedia(fileUrl, altText, fileName)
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
                                openMediaViewer(item.fileUrl, item.alt, item.fileName)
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

                function activeCellDocumentPos() {
                    const tbl = activeTableData()
                    if (!tbl || !tbl.cells)
                        return cursorPosition
                    const idx = activeTableRow * tbl.columns + activeTableCol
                    if (idx >= 0 && idx < tbl.cells.length)
                        return tbl.cells[idx].editPosition
                    return tbl.start
                }

                function enterTableCell(tableIdx, row, col, mode, clickX, clickY) {
                    if (tableIdx < 0 || tableIdx >= renderedTables.length)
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
                        if (item)
                            item.focusCell(clampedRow, clampedCol, mode || "end", clickX || 0, clickY || 0)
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

                Item {
                    id: tableOverlayLayer
                    anchors.fill: parent
                    z: 2

                    Repeater {
                        id: tableRepeater
                        model: editor.renderedTables.length

                        RenderedTable {
                            readonly property var currentTable: editor.renderedTables[index] || null
                            readonly property real availableWidth: Math.max(120, editor.width - editor.leftPadding - editor.rightPadding)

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
                            x: editor.leftPadding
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
                            isVideo: false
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
                            x: editor.leftPadding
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

                            onActivateRequested: function(_occId, url, alt, name) {
                                editor.openMediaViewer(url, alt, name)
                            }
                        }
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
                    onUndoTriggered: editor.performUndo()
                    onRedoTriggered: editor.performRedo()
                    onBoldTriggered: editor.toggleBold()
                    onItalicTriggered: editor.toggleItalic()
                }

                function handleContextMenu(localX, localY, sceneX, sceneY, fromPointer) {
                    if (inputMethodComposing)
                        return
                    if (fromPointer) {
                        const caretPos = positionAt(localX, localY)
                        const caretRect = positionToRectangle(caretPos)
                        const sel = inspector.contextMenuSelection(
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

                function adjustHeadingTap(previousStart, previousEnd) {
                    if (activeFocus && !inputMethodComposing && selectionStart === selectionEnd) {
                        const position = inspector.headingTapPosition(text, cursorPosition, previousStart, previousEnd)
                        if (position !== cursorPosition)
                            cursorPosition = position
                    }
                }

                function applyTextEdit(run) {
                    if (readOnly || inputMethodComposing)
                        return

                    const cursorAtStart = selectionStart !== selectionEnd && cursorPosition === selectionStart
                    const result = run()
                    if (!result || result.start === undefined || result.end === undefined)
                        return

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

                function insertLineBelow() {
                    applyTextEdit(() => inspector.insertLineBelow(textDocument, selectionStart, selectionEnd))
                }

                function insertLineAbove() {
                    applyTextEdit(() => inspector.insertLineAbove(textDocument, selectionStart, selectionEnd))
                }

                function cutParagraph() {
                    applyTextEdit(() => inspector.cutParagraph(textDocument, cursorPosition))
                }

                function insertTable() {
                    const pos = activeTableIndex >= 0 ? activeCellDocumentPos() : selectionStart
                    const endPos = activeTableIndex >= 0 ? pos : selectionEnd
                    const result = inspector.insertTable(textDocument, pos, endPos, 3, 2)
                    if (!result || result.start === undefined)
                        return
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
                    if (readOnly || inputMethodComposing)
                        return

                    if (event.matches(StandardKey.Cut) && selectionStart === selectionEnd) {
                        event.accepted = true
                        cutParagraph()
                        return
                    }

                    // Qt maps the macOS Command key to ControlModifier.
                    const modifiers = event.modifiers & ~Qt.KeypadModifier
                    const hasSelection = selectionStart !== selectionEnd

                    // Allow arrow keys to seamlessly enter tables from above or below.
                    if (modifiers === Qt.NoModifier && !hasSelection) {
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
                            const entry = inspector.tableArrowEntry(text, cursorPosition, dir)
                            if (entry && entry.tableIndex !== undefined) {
                                event.accepted = true
                                enterTableCell(entry.tableIndex, entry.row, entry.col,
                                               entry.atEnd ? "end" : "start", 0, 0)
                                return
                            }
                        }
                    }

                    if (event.key === Qt.Key_Space && modifiers === Qt.AltModifier) {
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
                    if (start < cursorPosition)
                        remove(start, cursorPosition)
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

                    formattedSelectionStart = selectionStart
                    formattedSelectionEnd = selectionEnd
                    const overlayResult = inspector.updateMarkdown(
                        textDocument, text, formattedSelectionStart, formattedSelectionEnd,
                        markdownMarkerColor, markdownLinkColor,
                        serializedKeyedHeights(tableHeights),
                        serializedKeyedHeights(mediaHeights),
                        note.noteDirectory(),
                        note.workspaceDirectory())
                    renderedTables = (overlayResult && overlayResult.tables) ? overlayResult.tables : []
                    const mediaList = (overlayResult && overlayResult.media) ? overlayResult.media : []

                    const availableMediaWidth = Math.max(50, editor.width - editor.leftPadding - editor.rightPadding)
                    const dpr = window.screen ? window.screen.devicePixelRatio : 1.0
                    const nextMetrics = ({})
                    const activeOccIds = ({})
                    let heightsChanged = false

                    for (let i = 0; i < mediaList.length; ++i) {
                        const item = mediaList[i]
                        activeOccIds[item.occurrenceId] = true
                        const res = mediaStore.requestMedia(
                            item.fileUrl,
                            item.freshnessKey,
                            window.noteGeneration,
                            availableMediaWidth,
                            item.requestedWidth,
                            item.isWiki,
                            item.alt.length > 0,
                            dpr)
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
                    })
                    if (heightsChanged)
                        Qt.callLater(refreshMarkdown)
                }

                onActiveFocusChanged: {
                    if (activeFocus) {
                        clearActiveTableCell()
                        // If the caret somehow landed inside a rendered table (e.g. PageUp/Down), enter that cell.
                        if (selectionStart === selectionEnd) {
                            const cell = inspector.cellAtPosition(text, cursorPosition)
                            if (cell && cell.tableIndex !== undefined)
                                enterTableCell(cell.tableIndex, cell.row, cell.col, "end", 0, 0)
                        }
                    }
                }

                Component.onCompleted: {
                    lastSyncedText = text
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
                    syncUndoState()
                    if (!syncingFromTableCell) {
                        tableSyncToken += 1
                        Qt.callLater(refreshMarkdown)
                    }
                    Qt.callLater(window.updateModified)
                }
                onCursorPositionChanged: {
                    if (!syncingFromTableCell && activeFocus && selectionStart === selectionEnd) {
                        const cell = inspector.cellAtPosition(text, cursorPosition)
                        if (cell && cell.tableIndex !== undefined) {
                            enterTableCell(cell.tableIndex, cell.row, cell.col, "end", 0, 0)
                            return
                        }
                    }
                    Qt.callLater(refreshMarkdown)
                }
                onSelectionStartChanged: Qt.callLater(refreshMarkdown)
                onSelectionEndChanged: Qt.callLater(refreshMarkdown)
                onMarkdownMarkerColorChanged: Qt.callLater(refreshMarkdown)
                onMarkdownLinkColorChanged: Qt.callLater(refreshMarkdown)
                onFontChanged: {
                    tableHeights = ({})
                    Qt.callLater(refreshMarkdown)
                }
                onInputMethodComposingChanged: Qt.callLater(refreshMarkdown)
            }
        }

        Label {
            Layout.fillWidth: true
            wrapMode: Text.WordWrap
            text: editor.inputMethodComposing ? qsTr("Composing text…")
                : qsTr("Active source ranges (UTF-8 bytes): %1").arg(
                    inspector.activeSpans(
                        editor.text,
                        editor.inTable ? editor.activeCellDocumentPos() : editor.selectionStart,
                        editor.inTable ? editor.activeCellDocumentPos() : editor.selectionEnd))
        }
    }
}
