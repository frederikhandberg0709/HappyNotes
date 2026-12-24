import UIKit

/// Structural table commands, named like desktop's `RenderedTable.qml` menu.
enum TableAction: CaseIterable {
    case addRowAbove
    case addRowBelow
    case deleteRow
    case addColumnLeft
    case addColumnRight
    case deleteColumn
    case formatTable
    case deleteTable

    var title: String {
        switch self {
        case .addRowAbove: return "Add Row Above"
        case .addRowBelow: return "Add Row Below"
        case .deleteRow: return "Delete Row"
        case .addColumnLeft: return "Add Column Left"
        case .addColumnRight: return "Add Column Right"
        case .deleteColumn: return "Delete Column"
        case .formatTable: return "Format Table"
        case .deleteTable: return "Delete Table"
        }
    }

    var symbolName: String {
        switch self {
        case .addRowAbove: return "arrow.up.to.line"
        case .addRowBelow: return "arrow.down.to.line"
        case .deleteRow: return "minus.square"
        case .addColumnLeft: return "arrow.left.to.line"
        case .addColumnRight: return "arrow.right.to.line"
        case .deleteColumn: return "minus.rectangle"
        case .formatTable: return "text.alignleft"
        case .deleteTable: return "trash"
        }
    }

    var isDestructive: Bool {
        self == .deleteRow || self == .deleteColumn || self == .deleteTable
    }
}

/// Where keyboard navigation inside a table cell wants to go next.
enum TableNavigation {
    case nextCell
    case previousCell
    case rowBelow
    case rowAbove
    case exitBelow
    case exitAbove
}

@MainActor
protocol RenderedTableViewDelegate: AnyObject {
    func renderedTable(_ view: RenderedTableView, didTapCellAtRow row: Int, column: Int)
    func renderedTable(_ view: RenderedTableView, didEditCellAtRow row: Int, column: Int, text: String)
    func renderedTable(_ view: RenderedTableView, navigate: TableNavigation, fromRow row: Int, column: Int)
    func renderedTable(_ view: RenderedTableView, perform action: TableAction, row: Int, column: Int)
    func renderedTableDidRequestAppendRow(_ view: RenderedTableView)
    func renderedTableDidRequestAppendColumn(_ view: RenderedTableView)
    func renderedTable(_ view: RenderedTableView, moveColumn from: Int, to: Int)
    func renderedTable(_ view: RenderedTableView, didTapLink destination: String, row: Int, column: Int)
    func renderedTableDidEndEditing(_ view: RenderedTableView)
}

/// Interactive grid for one Markdown table (`RenderedTableDto`), drawn over the
/// table's hidden source lines.
///
/// The grid is display-only state: every edit goes back to Rust as
/// `setTableCell` / structural table commands, and the grid re-renders from the
/// next presentation snapshot.
final class RenderedTableView: UIView {
    weak var delegate: RenderedTableViewDelegate?

    private(set) var table: RenderedTableDto
    var tableIndex: Int = 0

    private let scrollView = UIScrollView()
    private let gridView = UIView()
    private var cellViews: [CellView] = []
    private var columnWidths: [CGFloat] = []
    private var rowHeights: [CGFloat] = []
    private var lastLayoutKey: String?
    private var currentTextScale: CGFloat = 1.0
    private(set) var measuredHeight: CGFloat = 0

    private let cellEditor = TableCellTextView()
    private(set) var editingCell: (row: Int, column: Int)?
    private var isSyncingEditor = false
    private var isInsertingLineBreak = false

    private var dragColumn: Int?
    private let dropIndicator = UIView()
    private var columnGrips: [UIView] = []

    static let horizontalPadding: CGFloat = 10
    static let verticalPadding: CGFloat = 7
    static let minColumnWidth: CGFloat = 72
    static let maxColumnWidth: CGFloat = 280
    static let minRowHeight: CGFloat = 34

    init(table: RenderedTableDto) {
        self.table = table
        super.init(frame: .zero)
        configure()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func configure() {
        clipsToBounds = false
        scrollView.showsHorizontalScrollIndicator = true
        scrollView.showsVerticalScrollIndicator = false
        scrollView.alwaysBounceVertical = false
        scrollView.clipsToBounds = true
        addSubview(scrollView)

        gridView.layer.cornerRadius = 8
        gridView.layer.cornerCurve = .continuous
        gridView.layer.borderWidth = 1.0 / UIScreen.main.scale
        gridView.clipsToBounds = true
        scrollView.addSubview(gridView)

        cellEditor.isHidden = true
        cellEditor.delegate = self
        cellEditor.isScrollEnabled = false
        cellEditor.backgroundColor = .systemBackground
        cellEditor.textContainerInset = UIEdgeInsets(
            top: Self.verticalPadding,
            left: Self.horizontalPadding - 2,
            bottom: Self.verticalPadding,
            right: Self.horizontalPadding - 2
        )
        cellEditor.textContainer.lineFragmentPadding = 2
        cellEditor.layer.borderWidth = 2
        cellEditor.layer.cornerRadius = 3
        cellEditor.autocorrectionType = .default
        cellEditor.smartQuotesType = .no
        cellEditor.smartDashesType = .no
        cellEditor.keyCommandHandler = { [weak self] command in
            self?.handleEditorKeyCommand(command)
        }
        cellEditor.inputAccessoryView = makeCellAccessory()
        gridView.addSubview(cellEditor)

        dropIndicator.backgroundColor = .tintColor
        dropIndicator.isHidden = true
        gridView.addSubview(dropIndicator)

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        gridView.addGestureRecognizer(tap)
        gridView.addInteraction(UIContextMenuInteraction(delegate: self))

        isAccessibilityElement = false
        accessibilityContainerType = .dataTable
        updateColors()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in
            self.updateColors()
        }
    }

    override func tintColorDidChange() {
        super.tintColorDidChange()
        updateColors()
    }

    private func updateColors() {
        gridView.layer.borderColor = UIColor.separator.resolvedColor(with: traitCollection).cgColor
        cellEditor.layer.borderColor = tintColor.resolvedColor(with: traitCollection).cgColor
        dropIndicator.backgroundColor = tintColor
    }

    // MARK: - Content

    /// Updates the grid for a new snapshot and returns the grid's height.
    @discardableResult
    func update(
        table: RenderedTableDto,
        tableIndex: Int,
        availableWidth: CGFloat,
        traitCollection: UITraitCollection,
        textScale: CGFloat = 1.0
    ) -> CGFloat {
        self.table = table
        self.tableIndex = tableIndex
        self.currentTextScale = textScale
        let font = MarkdownPresentationApplier.bodyFont(for: traitCollection, textScale: textScale)
        let codeFont = MarkdownPresentationApplier.codeFont(for: traitCollection, textScale: textScale)
        let key = "\(table.cells.map { "\($0.row),\($0.col):\($0.html)" }.joined(separator: "|"))#\(availableWidth)#\(font.pointSize)#\(traitCollection.userInterfaceStyle.rawValue)"
        if key != lastLayoutKey {
            lastLayoutKey = key
            rebuildCells(font: font, codeFont: codeFont, availableWidth: availableWidth)
        }
        frame.size.width = availableWidth
        layoutGrid(availableWidth: availableWidth)
        syncEditorAfterUpdate(font: font)
        return measuredHeight
    }

    private func rebuildCells(font: UIFont, codeFont: UIFont, availableWidth: CGFloat) {
        let columns = max(1, Int(table.columns))
        let rows = max(1, Int(table.rowCount))

        while cellViews.count < table.cells.count {
            let view = CellView()
            gridView.insertSubview(view, belowSubview: cellEditor)
            cellViews.append(view)
        }
        while cellViews.count > table.cells.count {
            cellViews.removeLast().removeFromSuperview()
        }

        var widths = [CGFloat](repeating: Self.minColumnWidth, count: columns)
        var texts: [NSAttributedString] = []
        texts.reserveCapacity(table.cells.count)
        for cell in table.cells {
            let text = TableCellHTMLRenderer.attributedString(
                html: cell.html,
                font: font,
                codeFont: codeFont,
                isHeader: cell.isHeader
            )
            texts.append(text)
            let col = Int(cell.col)
            guard col < columns else { continue }
            let natural = ceil(text.boundingRect(
                with: CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                context: nil
            ).width) + Self.horizontalPadding * 2 + 4
            widths[col] = max(widths[col], min(Self.maxColumnWidth, natural))
        }
        // Stretch narrow tables to the text column so they read as a block.
        let total = widths.reduce(0, +)
        if total < availableWidth, total > 0 {
            let extra = (availableWidth - total) / CGFloat(columns)
            widths = widths.map { $0 + extra }
        }
        columnWidths = widths

        var heights = [CGFloat](repeating: Self.minRowHeight, count: rows)
        for (index, cell) in table.cells.enumerated() {
            let row = Int(cell.row)
            let col = Int(cell.col)
            guard row < rows, col < columns else { continue }
            let textWidth = widths[col] - Self.horizontalPadding * 2
            let height = ceil(texts[index].boundingRect(
                with: CGSize(width: textWidth, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                context: nil
            ).height) + Self.verticalPadding * 2
            heights[row] = max(heights[row], max(height, font.lineHeight + Self.verticalPadding * 2))
        }
        rowHeights = heights

        for (index, cell) in table.cells.enumerated() {
            let view = cellViews[index]
            view.row = Int(cell.row)
            view.column = Int(cell.col)
            view.isHeader = cell.isHeader
            view.label.attributedText = texts[index]
            view.accessibilityLabel = cell.plainText.isEmpty ? "Empty cell" : cell.plainText
            view.accessibilityHint = "Double-tap to edit"
        }
    }

    private func layoutGrid(availableWidth: CGFloat) {
        let gridWidth = columnWidths.reduce(0, +)
        let gridHeight = rowHeights.reduce(0, +)
        var columnOffsets: [CGFloat] = []
        var x: CGFloat = 0
        for width in columnWidths {
            columnOffsets.append(x)
            x += width
        }
        var rowOffsets: [CGFloat] = []
        var y: CGFloat = 0
        for height in rowHeights {
            rowOffsets.append(y)
            y += height
        }
        let separator = UIColor.separator.resolvedColor(with: traitCollection)
        for view in cellViews {
            guard view.row < rowOffsets.count, view.column < columnOffsets.count else {
                view.isHidden = true
                continue
            }
            view.isHidden = false
            view.frame = CGRect(
                x: columnOffsets[view.column],
                y: rowOffsets[view.row],
                width: columnWidths[view.column],
                height: rowHeights[view.row]
            )
            view.backgroundColor = view.isHeader ? .tertiarySystemFill : .clear
            view.separatorColor = separator
            view.showsTrailingSeparator = view.column < columnWidths.count - 1
            view.showsBottomSeparator = view.row < rowHeights.count - 1
            view.setNeedsLayout()
        }

        gridView.frame = CGRect(x: 0, y: 0, width: gridWidth, height: gridHeight)
        scrollView.frame = CGRect(x: 0, y: 0, width: availableWidth, height: gridHeight)
        scrollView.contentSize = CGSize(width: gridWidth, height: gridHeight)
        measuredHeight = ceil(gridHeight) + 2
        frame.size.height = measuredHeight
        layoutColumnGrips(columnOffsets: columnOffsets)
    }

    func cellFrame(row: Int, column: Int) -> CGRect? {
        cellViews.first(where: { $0.row == row && $0.column == column })?.frame
    }

    // MARK: - Cell editing

    /// Shows the in-place editor over `row`/`column` with the cell's Markdown text.
    func beginEditing(row: Int, column: Int, selection: NSRange?) {
        guard let cell = table.cells.first(where: { Int($0.row) == row && Int($0.col) == column }),
              let frame = cellFrame(row: row, column: column)
        else {
            return
        }
        let switchingCell = editingCell.map { $0.row != row || $0.column != column } ?? true
        editingCell = (row, column)
        isSyncingEditor = true
        if switchingCell || cellEditor.isHidden {
            cellEditor.font = MarkdownPresentationApplier.bodyFont(for: traitCollection, textScale: currentTextScale)
            cellEditor.textColor = .label
            cellEditor.text = cell.rawText
        }
        isSyncingEditor = false
        cellEditor.frame = frame.insetBy(dx: -1, dy: -1)
        cellEditor.isHidden = false
        gridView.bringSubviewToFront(cellEditor)
        updateColumnGripVisibility()
        if !cellEditor.isFirstResponder {
            cellEditor.becomeFirstResponder()
        }
        let length = (cellEditor.text as NSString).length
        if let selection {
            let start = max(0, min(selection.location, length))
            let end = max(start, min(NSMaxRange(selection), length))
            cellEditor.selectedRange = NSRange(location: start, length: end - start)
        } else if switchingCell {
            cellEditor.selectedRange = NSRange(location: length, length: 0)
        }
        scrollView.scrollRectToVisible(frame.insetBy(dx: -12, dy: 0), animated: true)
    }

    /// Hides the cell editor without committing anything (edits were already sent live).
    func endEditing() {
        guard editingCell != nil else { return }
        editingCell = nil
        if cellEditor.isFirstResponder {
            cellEditor.resignFirstResponder()
        }
        cellEditor.isHidden = true
        updateColumnGripVisibility()
    }

    var isEditingCell: Bool { editingCell != nil }

    var editorSelection: NSRange { cellEditor.selectedRange }

    var editorIsComposing: Bool { cellEditor.markedTextRange != nil }

    /// Frame of the active cell editor in this view's coordinates.
    var editorFrameInTable: CGRect? {
        guard editingCell != nil else { return nil }
        return cellEditor.convert(cellEditor.bounds, to: self)
    }

    private func syncEditorAfterUpdate(font: UIFont) {
        guard let editingCell,
              let frame = cellFrame(row: editingCell.row, column: editingCell.column)
        else {
            if editingCell != nil { endEditing() }
            return
        }
        cellEditor.frame = frame.insetBy(dx: -1, dy: -1)
        cellEditor.font = font
        gridView.bringSubviewToFront(cellEditor)
        // Rust's text is authoritative unless the user is mid-composition.
        if cellEditor.markedTextRange == nil,
           let cell = table.cells.first(where: { Int($0.row) == editingCell.row && Int($0.col) == editingCell.column }),
           cell.rawText != cellEditor.text
        {
            let selection = cellEditor.selectedRange
            isSyncingEditor = true
            cellEditor.text = cell.rawText
            isSyncingEditor = false
            let length = (cell.rawText as NSString).length
            cellEditor.selectedRange = NSRange(location: min(selection.location, length), length: 0)
        }
    }

    private func handleEditorKeyCommand(_ command: TableCellTextView.Command) {
        guard let editingCell else { return }
        switch command {
        case .previousCell:
            delegate?.renderedTable(self, navigate: .previousCell, fromRow: editingCell.row, column: editingCell.column)
        case .rowAbove:
            delegate?.renderedTable(self, navigate: .rowAbove, fromRow: editingCell.row, column: editingCell.column)
        case .rowBelow:
            delegate?.renderedTable(self, navigate: .rowBelow, fromRow: editingCell.row, column: editingCell.column)
        case .lineBreak:
            isInsertingLineBreak = true
            cellEditor.insertText("\n")
            isInsertingLineBreak = false
        case .escape:
            delegate?.renderedTable(self, navigate: .exitBelow, fromRow: editingCell.row, column: editingCell.column)
        }
    }

    // MARK: - Accessory

    private func makeCellAccessory() -> UIView {
        let toolbar = UIToolbar(frame: CGRect(x: 0, y: 0, width: 320, height: 44))
        func item(_ symbol: String, _ label: String, _ handler: @escaping () -> Void) -> UIBarButtonItem {
            let button = UIBarButtonItem(
                image: UIImage(systemName: symbol),
                primaryAction: UIAction { _ in handler() }
            )
            button.accessibilityLabel = label
            return button
        }
        let previous = item("chevron.left", "Previous Cell") { [weak self] in
            guard let self, let cell = self.editingCell else { return }
            self.delegate?.renderedTable(self, navigate: .previousCell, fromRow: cell.row, column: cell.column)
        }
        let next = item("chevron.right", "Next Cell") { [weak self] in
            guard let self, let cell = self.editingCell else { return }
            self.delegate?.renderedTable(self, navigate: .nextCell, fromRow: cell.row, column: cell.column)
        }
        let addRow = item("plus.rectangle.portrait", "Add row below") { [weak self] in
            guard let self, let cell = self.editingCell else { return }
            self.delegate?.renderedTable(self, perform: .addRowBelow, row: cell.row, column: cell.column)
        }
        addRow.image = UIImage(systemName: "rectangle.bottomhalf.inset.filled")
        let addColumn = item("rectangle.righthalf.inset.filled", "Add column to the right") { [weak self] in
            guard let self, let cell = self.editingCell else { return }
            self.delegate?.renderedTable(self, perform: .addColumnRight, row: cell.row, column: cell.column)
        }
        let menu = UIBarButtonItem(image: UIImage(systemName: "tablecells"), menu: tableMenu(forCurrentCell: true))
        menu.accessibilityLabel = "Table"
        let done = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in
            guard let self, let cell = self.editingCell else { return }
            self.delegate?.renderedTable(self, navigate: .exitBelow, fromRow: cell.row, column: cell.column)
        })
        toolbar.items = [previous, next, .flexibleSpace(), addRow, addColumn, menu, .flexibleSpace(), done]
        return toolbar
    }

    private func tableMenu(forCurrentCell: Bool, row: Int = 0, column: Int = 0) -> UIMenu {
        let provider: () -> (Int, Int)? = { [weak self] in
            if forCurrentCell { return self?.editingCell.map { ($0.row, $0.column) } }
            return (row, column)
        }
        func action(_ kind: TableAction) -> UIAction {
            UIAction(
                title: kind.title,
                image: UIImage(systemName: kind.symbolName),
                attributes: kind.isDestructive ? .destructive : []
            ) { [weak self] _ in
                guard let self, let (r, c) = provider() else { return }
                self.delegate?.renderedTable(self, perform: kind, row: r, column: c)
            }
        }
        return UIMenu(title: "Table", children: [
            UIMenu(options: .displayInline, children: [action(.addRowAbove), action(.addRowBelow), action(.deleteRow)]),
            UIMenu(options: .displayInline, children: [action(.addColumnLeft), action(.addColumnRight), action(.deleteColumn)]),
            UIMenu(options: .displayInline, children: [action(.formatTable), action(.deleteTable)]),
        ])
    }

    // MARK: - Touch

    @objc private func handleTap(_ gesture: UITapGestureRecognizer) {
        let point = gesture.location(in: gridView)
        guard let view = cellViews.first(where: { !$0.isHidden && $0.frame.contains(point) }) else { return }
        if editingCell.map({ $0.row == view.row && $0.column == view.column }) != true,
           let link = view.link(at: gesture.location(in: view))
        {
            delegate?.renderedTable(self, didTapLink: link, row: view.row, column: view.column)
            return
        }
        delegate?.renderedTable(self, didTapCellAtRow: view.row, column: view.column)
    }

    // MARK: - Column drag

    private func layoutColumnGrips(columnOffsets: [CGFloat]) {
        while columnGrips.count < columnOffsets.count {
            let grip = UIImageView(image: UIImage(
                systemName: "line.3.horizontal",
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
            ))
            grip.tintColor = .tertiaryLabel
            grip.contentMode = .center
            grip.isUserInteractionEnabled = true
            grip.accessibilityLabel = "Drag to reorder column"
            let pan = UIPanGestureRecognizer(target: self, action: #selector(handleColumnPan(_:)))
            grip.addGestureRecognizer(pan)
            gridView.addSubview(grip)
            columnGrips.append(grip)
        }
        while columnGrips.count > columnOffsets.count {
            columnGrips.removeLast().removeFromSuperview()
        }
        let headerHeight = rowHeights.first ?? Self.minRowHeight
        for (index, grip) in columnGrips.enumerated() {
            grip.tag = index
            grip.frame = CGRect(x: columnOffsets[index] + columnWidths[index] - 26, y: (headerHeight - 26) / 2, width: 26, height: 26)
            gridView.bringSubviewToFront(grip)
        }
        updateColumnGripVisibility()
    }

    private func updateColumnGripVisibility() {
        let show = editingCell != nil && columnWidths.count > 1
        for grip in columnGrips {
            grip.isHidden = !show
            gridView.bringSubviewToFront(grip)
        }
    }

    private func column(atGridX x: CGFloat) -> Int {
        var offset: CGFloat = 0
        for (index, width) in columnWidths.enumerated() {
            if x < offset + width / 2 { return index }
            offset += width
        }
        return max(0, columnWidths.count - 1)
    }

    @objc private func handleColumnPan(_ gesture: UIPanGestureRecognizer) {
        guard let grip = gesture.view else { return }
        let x = gesture.location(in: gridView).x
        switch gesture.state {
        case .began:
            dragColumn = grip.tag
            dropIndicator.isHidden = false
            UISelectionFeedbackGenerator().selectionChanged()
            fallthrough
        case .changed:
            let target = column(atGridX: x)
            var indicatorX: CGFloat = 0
            for index in 0..<min(target, columnWidths.count) {
                indicatorX += columnWidths[index]
            }
            if let from = dragColumn, target > from {
                indicatorX += columnWidths[target]
            }
            dropIndicator.frame = CGRect(x: indicatorX - 1, y: 0, width: 2, height: gridView.bounds.height)
            gridView.bringSubviewToFront(dropIndicator)
        case .ended:
            dropIndicator.isHidden = true
            if let from = dragColumn {
                let to = column(atGridX: x)
                if to != from {
                    delegate?.renderedTable(self, moveColumn: from, to: to)
                }
            }
            dragColumn = nil
        default:
            dropIndicator.isHidden = true
            dragColumn = nil
        }
    }

    // MARK: - Accessibility

    override var accessibilityElements: [Any]? {
        get { cellViews.filter { !$0.isHidden } }
        set {}
    }
}

// MARK: - UITextViewDelegate (cell editor)

extension RenderedTableView: UITextViewDelegate {
    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
        guard textView.markedTextRange == nil, !isInsertingLineBreak, let editingCell else { return true }
        if text == "\t" {
            delegate?.renderedTable(self, navigate: .nextCell, fromRow: editingCell.row, column: editingCell.column)
            return false
        }
        if text == "\n" {
            delegate?.renderedTable(self, navigate: .rowBelow, fromRow: editingCell.row, column: editingCell.column)
            return false
        }
        return true
    }

    func textViewDidChange(_ textView: UITextView) {
        guard !isSyncingEditor, textView.markedTextRange == nil, let editingCell else { return }
        delegate?.renderedTable(self, didEditCellAtRow: editingCell.row, column: editingCell.column, text: textView.text)
    }

    func textViewDidEndEditing(_ textView: UITextView) {
        guard editingCell != nil else { return }
        // Keep the editor while focus moves to another cell of this table.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.editingCell != nil, !self.cellEditor.isFirstResponder else { return }
            self.delegate?.renderedTableDidEndEditing(self)
        }
    }
}

// MARK: - UIContextMenuInteractionDelegate

extension RenderedTableView: UIContextMenuInteractionDelegate {
    func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction,
        configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard let view = cellViews.first(where: { !$0.isHidden && $0.frame.contains(location) }) else { return nil }
        let row = view.row
        let column = view.column
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            self?.tableMenu(forCurrentCell: false, row: row, column: column)
        }
    }
}

// MARK: - Cell view

private final class CellView: UIView {
    let label = UILabel()
    var row = 0
    var column = 0
    var isHeader = false
    var separatorColor: UIColor = .separator
    var showsTrailingSeparator = true
    var showsBottomSeparator = true

    private let trailingLine = UIView()
    private let bottomLine = UIView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        label.numberOfLines = 0
        addSubview(label)
        addSubview(trailingLine)
        addSubview(bottomLine)
        isAccessibilityElement = true
        accessibilityTraits = .staticText
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        label.frame = bounds.inset(by: UIEdgeInsets(
            top: RenderedTableView.verticalPadding,
            left: RenderedTableView.horizontalPadding,
            bottom: RenderedTableView.verticalPadding,
            right: RenderedTableView.horizontalPadding
        ))
        let hairline = 1.0 / max(1, UIScreen.main.scale)
        trailingLine.backgroundColor = separatorColor
        bottomLine.backgroundColor = separatorColor
        trailingLine.isHidden = !showsTrailingSeparator
        bottomLine.isHidden = !showsBottomSeparator
        trailingLine.frame = CGRect(x: bounds.width - hairline, y: 0, width: hairline, height: bounds.height)
        bottomLine.frame = CGRect(x: 0, y: bounds.height - hairline, width: bounds.width, height: hairline)
    }

    /// Link destination under `point` (in this view's coordinates), if any.
    func link(at point: CGPoint) -> String? {
        guard let text = label.attributedText, text.length > 0 else { return nil }
        var hasLink = false
        text.enumerateAttribute(TableCellHTMLRenderer.linkKey, in: NSRange(location: 0, length: text.length)) { value, _, stop in
            if value != nil {
                hasLink = true
                stop.pointee = true
            }
        }
        guard hasLink else { return nil }
        let storage = NSTextStorage(attributedString: text)
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: label.bounds.size)
        container.lineFragmentPadding = 0
        container.maximumNumberOfLines = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        let local = CGPoint(x: point.x - label.frame.minX, y: point.y - label.frame.minY)
        let glyph = layout.glyphIndex(for: local, in: container)
        guard layout.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
            .insetBy(dx: -4, dy: -4).contains(local)
        else {
            return nil
        }
        let index = layout.characterIndexForGlyph(at: glyph)
        guard index < storage.length else { return nil }
        return storage.attribute(TableCellHTMLRenderer.linkKey, at: index, effectiveRange: nil) as? String
    }
}

// MARK: - Cell editor text view

final class TableCellTextView: UITextView {
    enum Command {
        case previousCell
        case rowAbove
        case rowBelow
        case lineBreak
        case escape
    }

    var keyCommandHandler: ((Command) -> Void)?

    override var keyCommands: [UIKeyCommand]? {
        var commands = super.keyCommands ?? []
        let custom: [(String, UIKeyModifierFlags, Selector)] = [
            ("\t", .shift, #selector(cmdPrevious)),
            ("\r", .shift, #selector(cmdLineBreak)),
            (UIKeyCommand.inputUpArrow, [], #selector(cmdUp)),
            (UIKeyCommand.inputDownArrow, [], #selector(cmdDown)),
            (UIKeyCommand.inputEscape, [], #selector(cmdEscape)),
        ]
        for (input, flags, action) in custom {
            let command = UIKeyCommand(input: input, modifierFlags: flags, action: action)
            command.wantsPriorityOverSystemBehavior = true
            commands.append(command)
        }
        return commands
    }

    @objc private func cmdPrevious() { keyCommandHandler?(.previousCell) }
    @objc private func cmdLineBreak() { keyCommandHandler?(.lineBreak) }
    @objc private func cmdUp() { keyCommandHandler?(.rowAbove) }
    @objc private func cmdDown() { keyCommandHandler?(.rowBelow) }
    @objc private func cmdEscape() { keyCommandHandler?(.escape) }
}
