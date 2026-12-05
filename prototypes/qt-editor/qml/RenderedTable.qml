import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Notes.Editor

Item {
    id: root

    // Keep cell presentation scans separate from the note's collapse and media state.
    SpanInspector { id: cellInspector }

    property var tableData: null
    property var spanInspector: null
    property bool useActivePalette: false
    property color markerColor: useActivePalette ? palette.active.placeholderText : palette.placeholderText
    property color linkColor: palette.link
    property font baseFont
    property real maxWidth: 400
    property int activeRow: -1
    property int activeCol: -1
    property int syncToken: 0
    property bool readingMode: false
    property bool canUndo: false
    property bool canRedo: false
    property bool searchOpened: false

    property bool linkModifierHeld: false
    property bool linkInteractionEnabled: false
    property var tooltipHost: null
    property string tooltipKeyPrefix: "button:table-link"
    property bool tooltipsEnabled: true
    property string noteUrl: ""
    required property var canOpenLink
    signal linkActivated(string link)
    signal dismissSearchRequested()

    function openableLink(link) {
        if (!link)
            return ""
        const url = spanInspector.resolveLink(link, noteUrl)
        return canOpenLink(url) ? url : ""
    }
    signal cellActivated(int row, int col, string mode, real clickX, real clickY)
    signal cellTextEdited(int row, int col, string text)
    signal appendColumnRequested()
    signal appendRowRequested()
    signal moveColumnRequested(int fromCol, int toCol)
    signal navigateCellRequested(int row, int col, string mode)
    signal exitAboveRequested()
    signal exitBelowRequested()
    signal undoRequested()
    signal redoRequested()
    signal tableActionRequested(string action)
    signal measuredHeightChanged(string tableKey, int height)

    readonly property int topAreaHeight: readingMode ? 0 : 16
    readonly property int rightButtonWidth: readingMode ? 0 : 24
    readonly property int bottomButtonHeight: readingMode ? 0 : 22
    readonly property int columnCount: tableData ? Math.max(1, tableData.columns) : 1
    readonly property int rowCount: tableData ? Math.max(1, tableData.rowCount) : 1

    readonly property color borderColor: Qt.alpha(useActivePalette ? palette.active.text : palette.text, 0.22)
    readonly property color cellBackground: useActivePalette ? palette.active.base : palette.base
    readonly property color buttonHoverBackground: Qt.tint(palette.base, Qt.alpha(palette.text, 0.08))
    readonly property color dragColumnTint: Qt.tint(palette.base, Qt.alpha(palette.highlight, 0.12))
    readonly property color handleColor: Qt.alpha(palette.text, 0.45)

    property string liveActiveCellText: ""
    property var columnWidths: []
    property int dragFromCol: -1
    property int dragTargetCol: -1
    readonly property bool isDraggingColumn: dragFromCol >= 0

    readonly property bool nearRightEdge:
        tableHover.hovered
        && tableHover.point.position.x >= Math.max(0, tableGrid.width - 36)
        && tableHover.point.position.x <= tableGrid.width + rightButtonWidth + 4
        && tableHover.point.position.y >= topAreaHeight - 2
        && tableHover.point.position.y <= topAreaHeight + tableGrid.height + 2
    readonly property bool nearBottomEdge:
        tableHover.hovered
        && tableHover.point.position.y >= Math.max(topAreaHeight, topAreaHeight + tableGrid.height - 22)
        && tableHover.point.position.y <= topAreaHeight + tableGrid.height + bottomButtonHeight + 4
        && tableHover.point.position.x >= 0
        && tableHover.point.position.x <= tableGrid.width + 4

    readonly property bool showRightAdd: !readingMode && (nearRightEdge || rightBtnMouse.containsMouse) && !isDraggingColumn
    readonly property bool showBottomAdd: !readingMode && (nearBottomEdge || bottomBtnMouse.containsMouse) && !isDraggingColumn
    readonly property int hoveredCol: {
        if (!tableHover.hovered)
            return -1
        const px = tableHover.point.position.x
        const py = tableHover.point.position.y
        if (px < 0 || px >= tableGrid.width || py < 0 || py > topAreaHeight + tableGrid.height)
            return -1
        for (let c = 0; c < columnCount; ++c) {
            const left = colOffset(c) - 1
            const right = colOffset(c) + colWidth(c)
            if (px >= left && px <= right)
                return c
        }
        return -1
    }

    width: tableGrid.width + rightButtonWidth
    implicitWidth: width
    implicitHeight: topAreaHeight + tableGrid.height + bottomButtonHeight
    height: implicitHeight

    function resolvedFont(bold) {
        if (baseFont.pixelSize > 0)
            return Qt.font({ family: baseFont.family, pixelSize: baseFont.pixelSize, bold: bold })
        return Qt.font({
            family: baseFont.family,
            pointSize: baseFont.pointSize > 0 ? baseFont.pointSize : 13,
            bold: bold
        })
    }

    FontMetrics {
        id: normalMetrics
        font: root.resolvedFont(false)
    }

    FontMetrics {
        id: boldMetrics
        font: root.resolvedFont(true)
    }

    function recomputeColumnWidths() {
        if (!tableData || !tableData.cells) {
            columnWidths = [80]
            return
        }
        const cols = Math.max(1, tableData.columns)
        const widths = []
        for (let c = 0; c < cols; ++c)
            widths.push(72)

        for (let i = 0; i < tableData.cells.length; ++i) {
            const cell = tableData.cells[i]
            if (!cell || cell.col < 0 || cell.col >= cols)
                continue
            const isActive = (cell.row === activeRow && cell.col === activeCol)
            const textToMeasure = isActive ? liveActiveCellText : (cell.plainText || "")
            const fm = cell.isHeader ? boldMetrics : normalMetrics
            const lines = textToMeasure.split("\n")
            let widest = 0
            for (let l = 0; l < lines.length; ++l) {
                const w = fm.advanceWidth(lines[l])
                if (w > widest)
                    widest = w
            }
            const cellW = Math.ceil(widest) + 24
            if (cellW > widths[cell.col])
                widths[cell.col] = cellW
        }

        const borderOverhead = cols + 1
        const maxAvailable = Math.max(cols * 56, maxWidth - rightButtonWidth - borderOverhead)
        let total = 0
        for (let c = 0; c < cols; ++c)
            total += widths[c]

        if (total > maxAvailable && total > 0) {
            const scale = maxAvailable / total
            for (let c = 0; c < cols; ++c)
                widths[c] = Math.max(56, Math.floor(widths[c] * scale))
        }
        columnWidths = widths
    }

    function colWidth(col) {
        if (col >= 0 && col < columnWidths.length)
            return columnWidths[col]
        return 72
    }

    function colOffset(col) {
        let offset = 1
        for (let c = 0; c < col && c < columnWidths.length; ++c)
            offset += columnWidths[c] + 1
        return offset
    }

    function totalGridWidth() {
        let sum = 1
        for (let c = 0; c < columnWidths.length; ++c)
            sum += columnWidths[c] + 1
        return Math.max(74, sum)
    }

    function dropIndicatorX() {
        if (!isDraggingColumn || dragTargetCol < 0 || dragTargetCol === dragFromCol)
            return -10
        if (dragTargetCol < dragFromCol)
            return colOffset(dragTargetCol) - 1
        return colOffset(dragTargetCol) + colWidth(dragTargetCol)
    }

    function columnForGridX(gridX) {
        for (let c = 0; c < columnCount; ++c) {
            const left = colOffset(c)
            const mid = left + colWidth(c) / 2
            if (gridX < mid)
                return c
        }
        return columnCount - 1
    }

    function reportHeight() {
        if (tableData && tableData.key && implicitHeight > 0)
            measuredHeightChanged(tableData.key, Math.ceil(implicitHeight))
    }

    function cellItemAt(row, col) {
        if (!tableData || row < 0 || col < 0)
            return null
        const idx = row * columnCount + col
        if (idx < 0 || idx >= cellRepeater.count)
            return null
        return cellRepeater.itemAt(idx)
    }

    function activeCellIsComposing() {
        const item = cellItemAt(activeRow, activeCol)
        return item ? item.inputMethodComposing : false
    }

    function currentCellSelection() {
        const item = cellItemAt(activeRow, activeCol)
        return item ? item.editableSelection() : null
    }

    function selectedCellText() {
        const item = cellItemAt(activeRow, activeCol)
        return item ? item.selectedEditableText() : ""
    }

    function cellRectInTable(row, col) {
        const item = cellItemAt(row, col)
        if (!item)
            return null
        const pos = item.mapToItem(root, 0, 0)
        return { x: pos.x, y: pos.y, width: item.width, height: item.height }
    }

    function focusCell(row, col, mode, clickX, clickY, selection) {
        const item = cellItemAt(row, col)
        if (item) {
            item.activateEditor(mode || "end", clickX || 0, clickY || 0, selection)
        } else {
            Qt.callLater(function() {
                const retry = cellItemAt(row, col)
                if (retry)
                    retry.activateEditor(mode || "end", clickX || 0, clickY || 0, selection)
            })
        }
    }

    function toggleBoldInActiveCell() {
        const item = cellItemAt(activeRow, activeCol)
        if (item)
            item.toggleBold()
    }

    function toggleItalicInActiveCell() {
        const item = cellItemAt(activeRow, activeCol)
        if (item)
            item.toggleItalic()
    }

    onTableDataChanged: {
        recomputeColumnWidths()
        Qt.callLater(reportHeight)
    }
    onMaxWidthChanged: {
        recomputeColumnWidths()
        Qt.callLater(reportHeight)
    }
    onBaseFontChanged: {
        recomputeColumnWidths()
        Qt.callLater(reportHeight)
    }
    onImplicitHeightChanged: reportHeight()
    Component.onCompleted: {
        recomputeColumnWidths()
        Qt.callLater(reportHeight)
    }

    HoverHandler {
        id: tableHover
    }

    // Column reorder drag handles above each column.
    Item {
        id: columnHandleBar
        x: 0
        y: 0
        width: tableGrid.width
        height: root.topAreaHeight
        visible: root.columnCount > 1

        Repeater {
            model: root.columnCount

            Rectangle {
                id: handlePill
                required property int index

                readonly property bool isDragged: root.dragFromCol === index
                readonly property bool activeHover: handleMouse.containsMouse || isDragged
                readonly property bool showHandle: root.isDraggingColumn
                                                   ? isDragged
                                                   : (root.hoveredCol === index || handleMouse.containsMouse)

                x: root.colOffset(index) + (root.colWidth(index) - width) / 2
                y: 1
                width: 26
                height: 13
                radius: 3
                opacity: showHandle ? 1.0 : 0.0
                visible: !root.readingMode && opacity > 0
                color: isDragged
                       ? Qt.alpha(palette.highlight, 0.25)
                       : (activeHover ? root.buttonHoverBackground : "transparent")
                border.width: activeHover ? 1 : 0
                border.color: root.borderColor

                Behavior on opacity { NumberAnimation { duration: 100 } }

                // Crisp 2x3 grip dots.
                Grid {
                    anchors.centerIn: parent
                    columns: 3
                    rows: 2
                    spacing: 2

                    Repeater {
                        model: 6
                        Rectangle {
                            width: 2
                            height: 2
                            radius: 1
                            color: handlePill.isDragged ? palette.highlight : root.handleColor
                        }
                    }
                }

                MouseArea {
                    id: handleMouse
                    anchors.fill: parent
                    anchors.margins: -3
                    hoverEnabled: true
                    cursorShape: handlePill.isDragged ? Qt.ClosedHandCursor : Qt.OpenHandCursor
                    preventStealing: true

                    ToolTip.visible: containsMouse && !root.isDraggingColumn
                    ToolTip.delay: 400
                    ToolTip.text: qsTr("Drag to reorder column")

                    onPressed: {
                        root.dragFromCol = handlePill.index
                        root.dragTargetCol = handlePill.index
                    }
                    onPositionChanged: function(mouse) {
                        if (!root.isDraggingColumn)
                            return
                        const pt = mapToItem(tableGrid, mouse.x, 0)
                        root.dragTargetCol = root.columnForGridX(pt.x)
                    }
                    onReleased: {
                        const from = root.dragFromCol
                        const to = root.dragTargetCol
                        root.dragFromCol = -1
                        root.dragTargetCol = -1
                        if (from >= 0 && to >= 0 && from !== to)
                            root.moveColumnRequested(from, to)
                    }
                    onCanceled: {
                        root.dragFromCol = -1
                        root.dragTargetCol = -1
                    }
                }
            }
        }
    }

    // Main Obsidian-style table grid (compact, left-aligned, crisp 1px borders).
    Rectangle {
        id: tableGrid
        x: 0
        y: root.topAreaHeight
        width: root.totalGridWidth()
        height: grid.implicitHeight + 2
        color: root.borderColor

        GridLayout {
            id: grid
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.margins: 1
            columns: root.columnCount
            columnSpacing: 1
            rowSpacing: 1

            Repeater {
                id: cellRepeater
                model: root.tableData && root.tableData.cells ? root.tableData.cells.length : 0

                Rectangle {
                    id: cellBox
                    required property int index

                    readonly property var cellData:
                        (root.tableData && root.tableData.cells && index < root.tableData.cells.length)
                        ? root.tableData.cells[index]
                        : null
                    readonly property int cellRow: cellData ? cellData.row : 0
                    readonly property int cellCol: cellData ? cellData.col : 0
                    readonly property bool isHeader: cellData ? cellData.isHeader : false
                    readonly property bool isActive:
                        !root.readingMode && cellData !== null
                        && root.activeRow === cellRow
                        && root.activeCol === cellCol
                    readonly property bool isDraggedCol: root.dragFromCol === cellCol
                    readonly property real colW: root.colWidth(cellCol)

                    Layout.preferredWidth: colW
                    Layout.minimumWidth: colW
                    Layout.maximumWidth: colW
                    Layout.fillHeight: true
                    implicitHeight: Math.max(
                        (isActive ? cellEditor.implicitHeight : cellText.implicitHeight) + 12,
                        30
                    )

                    color: isDraggedCol ? root.dragColumnTint : root.cellBackground

                    ContextMenu.onRequested: function(position) {
                        if (root.readingMode || !cellBox.cellData)
                            return
                        if (cellBox.isActive) {
                            const pt = cellBox.mapToItem(cellEditor, position.x, position.y)
                            const scenePt = cellBox.mapToItem(null, position.x, position.y)
                            cellEditor.handleContextMenu(pt.x, pt.y, scenePt.x, scenePt.y, true)
                        } else {
                            root.cellActivated(cellBox.cellRow, cellBox.cellCol, "contextMenu", position.x, position.y)
                        }
                    }

                    readonly property bool inputMethodComposing: cellEditor.inputMethodComposing

                    function editableSelection() {
                        const cursor = cellEditor.cursorPosition
                        return {
                            start: cursor === cellEditor.selectionStart
                                ? cellEditor.selectionEnd : cellEditor.selectionStart,
                            end: cursor
                        }
                    }

                    function selectedEditableText() {
                        return cellEditor.selectedText || ""
                    }

                    function activateEditor(mode, clickX, clickY, selection) {
                        if (!cellData)
                            return
                        if (root.spanInspector)
                            root.spanInspector.installContextMenuFilter(cellEditor)
                        cellEditor.loadingCell = true
                        cellEditor.text = cellData.rawText || ""
                        root.liveActiveCellText = cellEditor.text
                        cellEditor.loadingCell = false
                        cellEditor.forceActiveFocus()
                        if (mode === "contextMenu") {
                            cellEditor.deselect()
                            cellEditor.formattedSelectionStart = -1
                            cellEditor.formattedSelectionEnd = -1
                            root.recomputeColumnWidths()
                            const pt = cellBox.mapToItem(cellEditor, clickX, clickY)
                            const scenePt = cellBox.mapToItem(null, clickX, clickY)
                            cellEditor.handleContextMenu(pt.x, pt.y, scenePt.x, scenePt.y, true)
                            return
                        }
                        if (mode === "selection") {
                            if (selection.start === selection.end) {
                                cellEditor.cursorPosition = selection.end
                                cellEditor.deselect()
                            } else {
                                cellEditor.select(selection.start, selection.end)
                            }
                        } else if (mode === "start") {
                            cellEditor.deselect()
                            cellEditor.cursorPosition = 0
                        } else if (mode === "all") {
                            if (cellEditor.length > 0)
                                cellEditor.selectAll()
                            else
                                cellEditor.cursorPosition = 0
                        } else if (mode === "point") {
                            cellEditor.deselect()
                            const localX = Math.max(0, clickX - 10)
                            const localY = Math.max(0, clickY - 6)
                            cellEditor.cursorPosition = cellEditor.positionAt(localX, localY)
                        } else {
                            cellEditor.deselect()
                            cellEditor.cursorPosition = cellEditor.length
                        }
                        Qt.callLater(cellEditor.refreshCellMarkdown)
                        root.recomputeColumnWidths()
                    }

                    function toggleBold() {
                        cellEditor.applyCellFormat(true)
                    }

                    function toggleItalic() {
                        cellEditor.applyCellFormat(false)
                    }

                    // Rendered cell display when not actively editing this cell.
                    Text {
                        id: cellText
                        visible: !root.readingMode && !cellBox.isActive
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.verticalCenter: parent.verticalCenter
                        anchors.leftMargin: 10
                        anchors.rightMargin: 10
                        text: cellBox.cellData ? cellBox.cellData.html : ""
                        textFormat: Text.RichText
                        font: root.resolvedFont(cellBox.isHeader)
                        color: root.useActivePalette ? palette.active.text : palette.text
                        wrapMode: Text.Wrap
                        horizontalAlignment: Text.AlignLeft
                    }

                    Loader {
                        active: root.readingMode
                        anchors.left: cellText.left
                        anchors.right: cellText.right
                        anchors.verticalCenter: cellText.verticalCenter
                        sourceComponent: TextEdit {
                            text: cellText.text
                            textFormat: TextEdit.RichText
                            font: cellText.font
                            color: cellText.color
                            wrapMode: TextEdit.Wrap
                            readOnly: true
                            selectByMouse: true
                            onLinkActivated: link => root.linkActivated(root.openableLink(link))
                        }
                    }

                    MouseArea {
                        anchors.fill: parent
                        visible: !root.readingMode && !cellBox.isActive
                        cursorShape: Qt.IBeamCursor
                        onClicked: function(mouse) {
                            if (!cellBox.cellData)
                                return
                            root.cellActivated(cellBox.cellRow, cellBox.cellCol, "point", mouse.x, mouse.y)
                        }
                    }

                    LinkMouseArea {
                        anchors.fill: cellText
                        enabled: root.linkInteractionEnabled && cellText.visible
                        modifierHeld: root.linkModifierHeld
                        tooltipHost: root.tooltipHost
                        tooltipKey: root.tooltipKeyPrefix + ":display:" + cellBox.cellRow + ":" + cellBox.cellCol
                        tooltipsEnabled: root.tooltipsEnabled
                        linkAt: (x, y) => root.openableLink(cellText.linkAt(x, y))
                        onActivated: url => root.linkActivated(url)
                    }

                    // Live in-cell Markdown editor when this cell is active.
                    TextEdit {
                        id: cellEditor
                        property bool loadingCell: false
                        property int formattedSelectionStart: -1
                        property int formattedSelectionEnd: -1

                        visible: cellBox.isActive
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.verticalCenter: parent.verticalCenter
                        anchors.leftMargin: 10
                        anchors.rightMargin: 10
                        font: root.resolvedFont(cellBox.isHeader)
                        color: palette.text
                        selectionColor: palette.highlight
                        selectedTextColor: palette.highlightedText
                        selectByMouse: true
                        persistentSelection: true
                        textFormat: TextEdit.PlainText
                        wrapMode: TextEdit.Wrap
                        horizontalAlignment: TextEdit.AlignLeft

                        Component.onCompleted: {
                            if (root.spanInspector)
                                root.spanInspector.installContextMenuFilter(cellEditor)
                        }

                        ContextMenu.menu: null

                        EditorContextMenu {
                            id: cellContextMenu
                            target: cellEditor
                            canUndo: root.canUndo
                            canRedo: root.canRedo
                            onUndoTriggered: root.undoRequested()
                            onRedoTriggered: root.redoRequested()
                            onBoldTriggered: cellEditor.applyCellFormat(true)
                            onItalicTriggered: cellEditor.applyCellFormat(false)

                            MenuSeparator {}

                            Menu {
                                title: qsTr("&Table")
                                enabled: !cellEditor.readOnly && !cellEditor.inputMethodComposing

                                MenuItem {
                                    text: qsTr("Add Row &Above")
                                    onTriggered: root.tableActionRequested("addRowAbove")
                                }
                                MenuItem {
                                    text: qsTr("Add Row &Below")
                                    onTriggered: root.tableActionRequested("addRowBelow")
                                }
                                MenuItem {
                                    text: qsTr("&Delete Row")
                                    onTriggered: root.tableActionRequested("deleteRow")
                                }

                                MenuSeparator {}

                                MenuItem {
                                    text: qsTr("Add Column &Left")
                                    onTriggered: root.tableActionRequested("addColumnLeft")
                                }
                                MenuItem {
                                    text: qsTr("Add Column &Right")
                                    onTriggered: root.tableActionRequested("addColumnRight")
                                }
                                MenuItem {
                                    text: qsTr("Delete &Column")
                                    onTriggered: root.tableActionRequested("deleteColumn")
                                }

                                MenuSeparator {}

                                MenuItem {
                                    text: qsTr("&Format Table")
                                    onTriggered: root.tableActionRequested("formatTable")
                                }
                                MenuItem {
                                    text: qsTr("Delete Table")
                                    onTriggered: root.tableActionRequested("deleteTable")
                                }
                            }
                        }

                        function handleContextMenu(localX, localY, sceneX, sceneY, fromPointer) {
                            if (!cellBox.isActive || inputMethodComposing)
                                return
                            if (fromPointer) {
                                const caretPos = positionAt(localX, localY)
                                const caretRect = positionToRectangle(caretPos)
                                const sel = root.spanInspector.contextMenuSelection(
                                    textDocument,
                                    selectionStart, selectionEnd,
                                    formattedSelectionStart, formattedSelectionEnd,
                                    false,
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
                                refreshCellMarkdown()
                                const popupPos = mapFromItem(null, sceneX, sceneY)
                                cellContextMenu.popup(cellEditor, popupPos.x, popupPos.y)
                            } else {
                                const rect = positionToRectangle(cursorPosition)
                                cellContextMenu.popup(cellEditor, rect.x, rect.y + rect.height)
                            }
                        }

                        function refreshCellMarkdown() {
                            if (!cellBox.isActive || !root.spanInspector || inputMethodComposing)
                                return
                            formattedSelectionStart = selectionStart
                            formattedSelectionEnd = selectionEnd
                            cellInspector.updateMarkdown(
                                textDocument, text, formattedSelectionStart, formattedSelectionEnd, false, false,
                                root.markerColor, root.linkColor, palette.base.hslLightness < 0.5,
                                "", "", "", "", 0, color, 0, 1)
                        }

                        LinkMouseArea {
                            anchors.fill: parent
                            enabled: root.linkInteractionEnabled && cellEditor.visible && !cellEditor.inputMethodComposing
                            modifierHeld: root.linkModifierHeld
                            tooltipHost: root.tooltipHost
                            tooltipKey: root.tooltipKeyPrefix + ":edit:" + cellBox.cellRow + ":" + cellBox.cellCol
                            tooltipsEnabled: root.tooltipsEnabled
                            linkAt: (x, y) => {
                                const position = cellEditor.positionAt(x, y)
                                const rect = cellEditor.positionToRectangle(position)
                                const url = cellInspector.linkAt(cellEditor.textDocument, cellEditor.text,
                                    root.noteUrl, position, x, y, rect.x, rect.y, rect.height)
                                return root.canOpenLink(url) ? url : ""
                            }
                            onActivated: url => root.linkActivated(url)
                        }

                        function applyCellFormat(bold) {
                            if (root.readingMode || !root.spanInspector || inputMethodComposing)
                                return
                            const result = bold
                                ? root.spanInspector.toggleBold(textDocument, selectionStart, selectionEnd)
                                : root.spanInspector.toggleItalic(textDocument, selectionStart, selectionEnd)
                            if (!result || result.start === undefined || result.end === undefined)
                                return
                            if (result.start === result.end) {
                                deselect()
                                cursorPosition = result.start
                            } else {
                                select(result.start, result.end)
                            }
                            forceActiveFocus()
                            Qt.callLater(refreshCellMarkdown)
                        }

                        onTextChanged: {
                            // QTextDocument also signals textChanged for formatting-only updates.
                            if (!cellBox.isActive || loadingCell || !cellBox.cellData
                                    || text === root.liveActiveCellText)
                                return
                            root.liveActiveCellText = text
                            root.recomputeColumnWidths()
                            root.cellTextEdited(cellBox.cellRow, cellBox.cellCol, text)
                            Qt.callLater(refreshCellMarkdown)
                        }

                        onCursorPositionChanged: Qt.callLater(refreshCellMarkdown)
                        onSelectionStartChanged: Qt.callLater(refreshCellMarkdown)
                        onSelectionEndChanged: Qt.callLater(refreshCellMarkdown)

                        Connections {
                            target: root
                            function onSyncTokenChanged() {
                                if (!cellBox.isActive || !cellBox.cellData)
                                    return
                                const expected = cellBox.cellData.rawText || ""
                                if (cellEditor.text !== expected) {
                                    cellEditor.loadingCell = true
                                    const pos = Math.min(cellEditor.cursorPosition, expected.length)
                                    cellEditor.text = expected
                                    cellEditor.cursorPosition = pos
                                    root.liveActiveCellText = expected
                                    cellEditor.loadingCell = false
                                    Qt.callLater(cellEditor.refreshCellMarkdown)
                                }
                            }
                        }

                        Keys.onPressed: function(event) {
                            if (inputMethodComposing)
                                return

                            if (event.matches(StandardKey.Undo)) {
                                event.accepted = true
                                root.undoRequested()
                                return
                            }
                            if (event.matches(StandardKey.Redo)) {
                                event.accepted = true
                                root.redoRequested()
                                return
                            }
                            if (event.matches(StandardKey.Bold)) {
                                event.accepted = true
                                applyCellFormat(true)
                                return
                            }
                            if (event.matches(StandardKey.Italic)) {
                                event.accepted = true
                                applyCellFormat(false)
                                return
                            }

                            const modifiers = event.modifiers & ~Qt.KeypadModifier
                            const hasSelection = selectionStart !== selectionEnd

                            if (event.key === Qt.Key_Escape) {
                                event.accepted = true
                                if (root.searchOpened)
                                    root.dismissSearchRequested()
                                else
                                    root.exitBelowRequested()
                                return
                            }

                            // Tab / Shift+Tab navigation between cells.
                            if (event.key === Qt.Key_Tab && modifiers === Qt.NoModifier) {
                                event.accepted = true
                                if (cellBox.cellCol + 1 < root.columnCount) {
                                    root.navigateCellRequested(cellBox.cellRow, cellBox.cellCol + 1, "all")
                                } else if (cellBox.cellRow + 1 < root.rowCount) {
                                    root.navigateCellRequested(cellBox.cellRow + 1, 0, "all")
                                } else {
                                    root.appendRowRequested()
                                }
                                return
                            }
                            if (event.key === Qt.Key_Backtab
                                    || (event.key === Qt.Key_Tab && modifiers === Qt.ShiftModifier)) {
                                event.accepted = true
                                if (cellBox.cellCol > 0) {
                                    root.navigateCellRequested(cellBox.cellRow, cellBox.cellCol - 1, "all")
                                } else if (cellBox.cellRow > 0) {
                                    root.navigateCellRequested(cellBox.cellRow - 1, root.columnCount - 1, "all")
                                }
                                return
                            }

                            // Enter moves to next row (or adds row below); Shift+Enter inserts newline (<br>).
                            if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                                if (modifiers === Qt.ShiftModifier) {
                                    event.accepted = true
                                    insert(cursorPosition, "\n")
                                    return
                                }
                                if (modifiers === Qt.NoModifier) {
                                    event.accepted = true
                                    if (cellBox.cellRow + 1 < root.rowCount) {
                                        root.navigateCellRequested(cellBox.cellRow + 1, cellBox.cellCol, "end")
                                    } else {
                                        root.appendRowRequested()
                                    }
                                    return
                                }
                            }

                            // Arrow key navigation within and out of the table.
                            if (modifiers === Qt.NoModifier && !hasSelection) {
                                if (event.key === Qt.Key_Up) {
                                    if (!root.spanInspector || root.spanInspector.isOnFirstVisualLine(textDocument, cursorPosition)) {
                                        event.accepted = true
                                        if (cellBox.cellRow > 0)
                                            root.navigateCellRequested(cellBox.cellRow - 1, cellBox.cellCol, "end")
                                        else
                                            root.exitAboveRequested()
                                        return
                                    }
                                }
                                if (event.key === Qt.Key_Down) {
                                    if (!root.spanInspector || root.spanInspector.isOnLastVisualLine(textDocument, cursorPosition)) {
                                        event.accepted = true
                                        if (cellBox.cellRow + 1 < root.rowCount)
                                            root.navigateCellRequested(cellBox.cellRow + 1, cellBox.cellCol, "start")
                                        else
                                            root.exitBelowRequested()
                                        return
                                    }
                                }
                                if (event.key === Qt.Key_Left && cursorPosition === 0) {
                                    event.accepted = true
                                    if (cellBox.cellCol > 0)
                                        root.navigateCellRequested(cellBox.cellRow, cellBox.cellCol - 1, "end")
                                    else if (cellBox.cellRow > 0)
                                        root.navigateCellRequested(cellBox.cellRow - 1, root.columnCount - 1, "end")
                                    else
                                        root.exitAboveRequested()
                                    return
                                }
                                if (event.key === Qt.Key_Right && cursorPosition === length) {
                                    event.accepted = true
                                    if (cellBox.cellCol + 1 < root.columnCount)
                                        root.navigateCellRequested(cellBox.cellRow, cellBox.cellCol + 1, "start")
                                    else if (cellBox.cellRow + 1 < root.rowCount)
                                        root.navigateCellRequested(cellBox.cellRow + 1, 0, "start")
                                    else
                                        root.exitBelowRequested()
                                    return
                                }
                            }
                        }
                    }
                }
            }
        }

        // Crisp vertical drop indicator shown while dragging a column.
        Rectangle {
            visible: root.isDraggingColumn && root.dragTargetCol >= 0 && root.dragTargetCol !== root.dragFromCol
            x: root.dropIndicatorX()
            y: 0
            width: 2
            height: parent.height
            color: palette.highlight
            z: 5
        }
    }

    // Hover button on the right side of the table: Add column to the right.
    Rectangle {
        id: rightAddButton
        x: tableGrid.width - 1
        y: root.topAreaHeight
        width: root.rightButtonWidth
        height: tableGrid.height
        opacity: root.showRightAdd ? 1.0 : 0.0
        visible: !root.readingMode && opacity > 0
        color: rightBtnMouse.containsMouse ? root.buttonHoverBackground : root.cellBackground
        border.width: 1
        border.color: root.borderColor

        Behavior on opacity { NumberAnimation { duration: 100 } }

        Text {
            anchors.centerIn: parent
            text: "+"
            color: rightBtnMouse.containsMouse ? palette.text : Qt.alpha(palette.text, 0.55)
            font.pixelSize: 15
        }

        MouseArea {
            id: rightBtnMouse
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: root.appendColumnRequested()

            ToolTip.visible: containsMouse
            ToolTip.delay: 250
            ToolTip.text: qsTr("Add column to the right")
        }
    }

    // Hover button on the bottom of the table: Add row below.
    Rectangle {
        id: bottomAddButton
        x: 0
        y: root.topAreaHeight + tableGrid.height - 1
        width: tableGrid.width
        height: root.bottomButtonHeight
        opacity: root.showBottomAdd ? 1.0 : 0.0
        visible: !root.readingMode && opacity > 0
        color: bottomBtnMouse.containsMouse ? root.buttonHoverBackground : root.cellBackground
        border.width: 1
        border.color: root.borderColor

        Behavior on opacity { NumberAnimation { duration: 100 } }

        Text {
            anchors.centerIn: parent
            text: "+"
            color: bottomBtnMouse.containsMouse ? palette.text : Qt.alpha(palette.text, 0.55)
            font.pixelSize: 15
        }

        MouseArea {
            id: bottomBtnMouse
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: root.appendRowRequested()

            ToolTip.visible: containsMouse
            ToolTip.delay: 250
            ToolTip.text: qsTr("Add row below")
        }
    }
}
