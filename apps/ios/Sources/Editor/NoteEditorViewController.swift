import SafariServices
import UIKit

@MainActor
protocol NoteEditorDelegate: AnyObject {
    func noteEditor(_ controller: NoteEditorViewController, didRequestOpenLinkedNoteAt path: String)
    func noteEditor(_ controller: NoteEditorViewController, didSaveAsNewPath path: String)
}

/// Pure-UIKit live Markdown editor backed by TextKit 1 (`MarkdownTextStorage` +
/// `NSLayoutManager` with `.null` hidden syntax glyphs) and Rust's `NoteSession`.
///
/// Ownership contract (`docs/responsibilities.md`):
/// - Rust (`NoteSession`) owns the Markdown source, presentation ranges, list &
///   formatting commands, disk conflict checks, and byte-preserving saves.
/// - Swift owns the caret, selection, scroll position, IME composition safety,
///   list marker/checkbox overlays, and `UndoManager` grouping.
final class NoteEditorViewController: UIViewController {
    weak var delegate: NoteEditorDelegate?

    let notePath: String
    let spaceRootPath: String?

    private let store: NotesStore
    private var session: NoteSession?

    // TextKit 1 stack (explicitly constructed so NSLayoutManagerDelegate runs
    // for zero-width `.null` hidden Markdown syntax glyphs).
    let textStorage = MarkdownTextStorage()
    let layoutManager = NSLayoutManager()
    let layoutManagerDelegate = MarkdownLayoutManagerDelegate()
    let textContainer = NSTextContainer(size: CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
    private(set) var textView: MarkdownTextView!

    private let presentationApplier = MarkdownPresentationApplier()
    private let accessoryView = EditorFormattingAccessoryView()
    private let markerOverlayContainer = PassthroughOverlayView()
    private var markerViews: [UIView] = []
    private var currentListMarkers: [RenderedListMarkerDto] = []
    private var currentFormatting: MarkdownFormattingDto?

    private var wasComposing = false
    private var needsPresentationAfterComposition = false
    private var isApplyingProgrammaticEdit = false
    private var isSaving = false
    private var conflictPromptSuppressed = false
    private var autosaveWorkItem: DispatchWorkItem?
    private var externalChangeObserver: NSObjectProtocol?
    private var lastLayoutWidth: CGFloat = 0
    private var pendingHighlightRange: NSRange?

    private let statusBarButton = UIBarButtonItem()

    init(store: NotesStore, notePath: String, spaceRootPath: String?) {
        self.store = store
        self.notePath = notePath
        self.spaceRootPath = spaceRootPath
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    deinit {
        autosaveWorkItem?.cancel()
        if let externalChangeObserver {
            store.notificationCenter.removeObserver(externalChangeObserver)
        }
        if let session {
            let store = self.store
            Task { @MainActor in
                store.closeNoteSession(session)
            }
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        navigationItem.largeTitleDisplayMode = .never
        updateNavigationTitle(forPath: notePath)

        configureTextKitStack()
        configureAccessoryView()
        configureNavigationBar()
        configureObservers()

        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitPreferredContentSizeCategory.self]) { (self: Self, _) in
            self.refreshPresentation()
        }
        registerForTraitChanges([UITraitHorizontalSizeClass.self]) { (self: Self, _) in
            self.updateRootTabBarVisibility(documentVisible: self.view.window != nil, animated: false)
        }

        openNoteFromDisk()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        updateRootTabBarVisibility(documentVisible: true, animated: animated)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updateReadableTextInsets()
        if abs(textView.bounds.width - lastLayoutWidth) > 1.0 {
            lastLayoutWidth = textView.bounds.width
            refreshPresentation()
        } else {
            layoutListMarkerOverlays()
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        updateRootTabBarVisibility(documentVisible: false, animated: animated)
        triggerAutosaveImmediately()
    }

    // MARK: - Public Lifecycle & Testing Hooks

    /// Attaches an already-opened `NoteSession` (used both internally after async
    /// open and directly in unit tests).
    func attachSession(_ session: NoteSession) {
        if let existing = self.session, existing.id() != session.id() {
            store.closeNoteSession(existing)
        }
        self.session = session
        conflictPromptSuppressed = false
        presentationApplier.resetCache()

        let source = (try? session.source()) ?? ""
        textStorage.setPlainMarkdown(
            source,
            baseAttributes: presentationApplier.baseAttributes(traitCollection: traitCollection)
        )
        textView.undoManager?.removeAllActions()
        textView.selectedRange = NSRange(location: 0, length: 0)
        textView.isEditable = true
        contentUnavailableConfiguration = nil

        refreshPresentation()
        updateStatusIndicator()

        if let pending = pendingHighlightRange {
            pendingHighlightRange = nil
            applySearchMatchHighlight(utf16Range: pending)
        }
    }

    /// Selects and scrolls to a UTF-16 match range returned by global search.
    /// If the note is still loading from disk, queues the jump until the session attaches.
    func revealSearchMatch(utf16Range: NSRange) {
        guard isViewLoaded, session != nil else {
            pendingHighlightRange = utf16Range
            return
        }
        applySearchMatchHighlight(utf16Range: utf16Range)
    }

    private func applySearchMatchHighlight(utf16Range: NSRange) {
        let clamped = clampedSelection(
            start: utf16Range.location,
            end: utf16Range.location + utf16Range.length,
            maxLength: textStorage.length
        )
        textView.selectedRange = clamped
        refreshPresentation()

        // Scroll after the current layout pass so newly pushed editors have final bounds.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isViewLoaded else { return }
            self.textView.layoutIfNeeded()
            self.layoutManager.ensureLayout(for: self.textContainer)
            let glyphRange = self.layoutManager.glyphRange(
                forCharacterRange: clamped,
                actualCharacterRange: nil
            )
            let rect = self.layoutManager.boundingRect(forGlyphRange: glyphRange, in: self.textContainer)
            let inset = self.textView.textContainerInset
            let targetMidY = rect.midY + inset.top
            let visibleHeight = self.textView.bounds.height - self.textView.adjustedContentInset.top - self.textView.adjustedContentInset.bottom
            if visibleHeight > 0 {
                let minOffsetY = -self.textView.adjustedContentInset.top
                let maxOffsetY = max(minOffsetY, self.textView.contentSize.height - self.textView.bounds.height + self.textView.adjustedContentInset.bottom)
                let desiredY = max(minOffsetY, min(maxOffsetY, targetMidY - visibleHeight * 0.4))
                self.textView.setContentOffset(CGPoint(x: self.textView.contentOffset.x, y: desiredY), animated: true)
            } else {
                self.textView.scrollRangeToVisible(clamped)
            }
        }
    }

    /// Saves the active note if it has unsaved modifications, checking
    /// `diskChanged` first to protect against overwriting external edits.
    func saveIfNeeded(forcePromptOnConflict: Bool = false) async {
        autosaveWorkItem?.cancel()
        autosaveWorkItem = nil

        guard !isSaving, let session else { return }
        guard textView.markedTextRange == nil else { return }

        let modified = (try? session.isModified()) ?? false
        guard modified else {
            updateStatusIndicator()
            return
        }

        let currentPath = (try? session.path()) ?? notePath
        let diskChanged = (try? store.noteSessionDiskChanged(session, path: currentPath)) ?? false

        if diskChanged {
            updateStatusIndicator(conflictDetected: true)
            if forcePromptOnConflict || !conflictPromptSuppressed {
                presentSaveConflictAlert(session: session, currentPath: currentPath)
            }
            return
        }

        isSaving = true
        defer { isSaving = false }

        do {
            _ = try await store.saveNoteSession(session, path: currentPath)
            conflictPromptSuppressed = false
            updateStatusIndicator()
        } catch {
            if forcePromptOnConflict {
                presentError(error)
            }
        }
    }

    func triggerAutosaveImmediately() {
        Task { @MainActor [weak self] in
            await self?.saveIfNeeded(forcePromptOnConflict: false)
        }
    }

    /// Applies a `Utf16TextEditDto` returned by Rust, synchronizes `NoteSession`,
    /// updates `UITextView.selectedRange`, and registers a single undo group.
    func applyProgrammaticEdit(_ edit: Utf16TextEditDto, actionName: String? = nil) {
        guard let session else { return }
        let nsText = textStorage.string as NSString
        let totalLength = nsText.length
        let start = max(0, min(Int(edit.start), totalLength))
        let end = max(start, min(Int(edit.end), totalLength))
        let replaceRange = NSRange(location: start, length: end - start)
        let previousText = nsText.substring(with: replaceRange)
        let previousSelection = textView.selectedRange

        let normalizedEdit = Utf16TextEditDto(
            start: Int32(start),
            end: Int32(end),
            replacement: edit.replacement,
            selectionStart: edit.selectionStart,
            selectionEnd: edit.selectionEnd
        )

        performAtomicUndoableEdit(
            range: replaceRange,
            replacement: normalizedEdit.replacement,
            nextSelection: clampedSelection(
                start: Int(normalizedEdit.selectionStart),
                end: Int(normalizedEdit.selectionEnd),
                maxLength: totalLength - replaceRange.length + (normalizedEdit.replacement as NSString).length
            ),
            previousText: previousText,
            previousSelection: previousSelection,
            actionName: actionName,
            session: session
        )
    }

    // MARK: - Setup

    private func configureTextKitStack() {
        layoutManager.delegate = layoutManagerDelegate
        textContainer.widthTracksTextView = true
        textContainer.lineFragmentPadding = 0
        layoutManager.addTextContainer(textContainer)
        textStorage.addLayoutManager(layoutManager)

        textView = MarkdownTextView(frame: .zero, textContainer: textContainer)
        textView.translatesAutoresizingMaskIntoConstraints = false
        textView.backgroundColor = .systemBackground
        textView.alwaysBounceVertical = true
        textView.keyboardDismissMode = .interactive
        textView.autocorrectionType = .default
        textView.autocapitalizationType = .sentences
        textView.smartQuotesType = .no
        textView.smartDashesType = .no
        textView.isEditable = false
        textView.adjustsFontForContentSizeCategory = true
        textView.delegate = self
        textView.keyCommandHandler = { [weak self] command in
            self?.handleEditorCommand(command)
        }
        view.addSubview(textView)

        markerOverlayContainer.backgroundColor = .clear
        markerOverlayContainer.isUserInteractionEnabled = true
        textView.addSubview(markerOverlayContainer)

        let linkTap = UITapGestureRecognizer(target: self, action: #selector(handleTextViewTap(_:)))
        linkTap.cancelsTouchesInView = false
        linkTap.delegate = self
        textView.addGestureRecognizer(linkTap)

        textStorage.onCharactersReplaced = { [weak self] range, replacement in
            self?.handleUserCharactersReplaced(in: range, with: replacement)
        }

        NSLayoutConstraint.activate([
            textView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            textView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            textView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            textView.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
        ])
    }

    private func configureAccessoryView() {
        accessoryView.onAction = { [weak self] action in
            self?.handleAccessoryAction(action)
        }
        textView.inputAccessoryView = accessoryView
    }

    private func configureNavigationBar() {
        let saveAction = UIAction(title: "Save") { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.saveIfNeeded(forcePromptOnConflict: true)
            }
        }
        statusBarButton.primaryAction = saveAction
        navigationItem.rightBarButtonItem = statusBarButton
        updateStatusIndicator()
    }

    private func configureObservers() {
        externalChangeObserver = store.notificationCenter.addObserver(
            forName: NotesStore.externalDirectoryChangeNotification,
            object: store,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.handleExternalDiskNotification()
            }
        }
    }

    private func openNoteFromDisk() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let opened = try await self.store.openNoteSession(path: self.notePath)
                self.attachSession(opened)
            } catch {
                var config = UIContentUnavailableConfiguration.empty()
                config.image = UIImage(systemName: "doc.badge.ellipsis")
                config.text = "Couldn’t Open Note"
                config.secondaryText = error.localizedDescription
                self.contentUnavailableConfiguration = config
            }
        }
    }

    private func updateReadableTextInsets() {
        let width = textView.bounds.width
        let maxReadableWidth: CGFloat = 720
        let horizontalInset = width > maxReadableWidth + 48
            ? floor((width - maxReadableWidth) * 0.5)
            : 20
        let target = UIEdgeInsets(top: 20, left: horizontalInset, bottom: 48, right: horizontalInset)
        if textView.textContainerInset != target {
            textView.textContainerInset = target
        }
    }

    private func updateNavigationTitle(forPath path: String) {
        let filename = URL(fileURLWithPath: path).lastPathComponent
        let display = filename.hasSuffix(".md") ? String(filename.dropLast(3)) : filename
        title = display
    }

    // MARK: - Edit Loop & Composition Safety

    private func handleUserCharactersReplaced(in range: NSRange, with replacement: String) {
        guard !isApplyingProgrammaticEdit, let session else { return }

        if textView.markedTextRange != nil {
            wasComposing = true
            needsPresentationAfterComposition = true
            return
        }

        if wasComposing {
            wasComposing = false
            _ = try? session.setSource(source: textStorage.string)
        } else {
            let edit = Utf16TextEditDto(
                start: Int32(range.location),
                end: Int32(range.location + range.length),
                replacement: replacement,
                selectionStart: Int32(range.location + (replacement as NSString).length),
                selectionEnd: Int32(range.location + (replacement as NSString).length)
            )
            let applied = (try? session.applyUtf16Edit(edit: edit)) ?? false
            if !applied {
                _ = try? session.setSource(source: textStorage.string)
            }
        }

        conflictPromptSuppressed = false
        scheduleAutosave()
        updateStatusIndicator()
    }

    private func performAtomicUndoableEdit(
        range: NSRange,
        replacement: String,
        nextSelection: NSRange,
        previousText: String,
        previousSelection: NSRange,
        actionName: String?,
        session: NoteSession
    ) {
        let undoManager = textView.undoManager
        undoManager?.beginUndoGrouping()
        if let actionName {
            undoManager?.setActionName(actionName)
        }

        let replacementLength = (replacement as NSString).length
        let inverseRange = NSRange(location: range.location, length: replacementLength)

        undoManager?.registerUndo(withTarget: self) { target in
            guard let currentSession = target.session else { return }
            let currentNS = target.textStorage.string as NSString
            let safeInverseRange = NSRange(
                location: max(0, min(inverseRange.location, currentNS.length)),
                length: max(0, min(inverseRange.length, currentNS.length - max(0, min(inverseRange.location, currentNS.length))))
            )
            let currentSlice = currentNS.substring(with: safeInverseRange)
            target.performAtomicUndoableEdit(
                range: safeInverseRange,
                replacement: previousText,
                nextSelection: previousSelection,
                previousText: currentSlice,
                previousSelection: nextSelection,
                actionName: actionName,
                session: currentSession
            )
        }
        undoManager?.endUndoGrouping()

        isApplyingProgrammaticEdit = true
        defer { isApplyingProgrammaticEdit = false }

        let edit = Utf16TextEditDto(
            start: Int32(range.location),
            end: Int32(range.location + range.length),
            replacement: replacement,
            selectionStart: Int32(nextSelection.location),
            selectionEnd: Int32(nextSelection.location + nextSelection.length)
        )
        let applied = (try? session.applyUtf16Edit(edit: edit)) ?? false
        textStorage.applyProgrammaticReplacement(in: range, with: replacement)
        if !applied {
            _ = try? session.setSource(source: textStorage.string)
        }

        let clamped = clampedSelection(
            start: nextSelection.location,
            end: nextSelection.location + nextSelection.length,
            maxLength: textStorage.length
        )
        textView.selectedRange = clamped
        conflictPromptSuppressed = false

        refreshPresentation()
        scheduleAutosave()
        updateStatusIndicator()
    }

    // MARK: - Live Presentation & List Marker Overlays

    func refreshPresentation() {
        guard let session else { return }

        // Composition safety: never mutate attributes or text while IME markedTextRange is active.
        if textView.markedTextRange != nil {
            needsPresentationAfterComposition = true
            return
        }
        needsPresentationAfterComposition = false

        let selection = textView.selectedRange
        let selectionStart = Int32(selection.location)
        let selectionEnd = Int32(selection.location + selection.length)
        let textWidth = max(240, Double(textView.bounds.width - textView.textContainerInset.left - textView.textContainerInset.right))
        let displayScale = Double(view.window?.screen.scale ?? UIScreen.main.scale)
        let bodySize = Double(UIFont.preferredFont(forTextStyle: .body, compatibleWith: traitCollection).pointSize)

        let request = PresentationRequestDto(
            selectionStart: selectionStart,
            selectionEnd: selectionEnd,
            readingMode: false,
            tableHeights: [:],
            mediaHeights: [:],
            linkColorHex: MarkdownPresentationApplier.hexString(for: .tintColor, traitCollection: traitCollection),
            mathSize: bodySize,
            mathInkColor: MarkdownPresentationApplier.hexString(for: .label, traitCollection: traitCollection),
            textWidth: textWidth,
            devicePixelRatio: displayScale
        )

        guard let presentation = try? session.livePresentation(request: request) else {
            return
        }

        currentFormatting = presentation.formatting
        currentListMarkers = presentation.listMarkers

        let savedSelection = textView.selectedRange
        presentationApplier.apply(
            formatting: presentation.formatting,
            to: textStorage,
            layoutManager: layoutManager,
            traitCollection: traitCollection,
            linkColor: .tintColor
        )
        if textView.selectedRange != savedSelection {
            textView.selectedRange = clampedSelection(
                start: savedSelection.location,
                end: savedSelection.location + savedSelection.length,
                maxLength: textStorage.length
            )
        }

        // Keep typingAttributes clean so newly typed text never inherits hidden syntax attributes.
        textView.typingAttributes = presentationApplier.baseAttributes(traitCollection: traitCollection)

        layoutListMarkerOverlays()
        refreshFormattingAccessoryState()
    }

    private func refreshFormattingAccessoryState() {
        let canUndo = textView.undoManager?.canUndo ?? false
        let canRedo = textView.undoManager?.canRedo ?? false
        guard let session else {
            accessoryView.update(activeFormats: nil, canUndo: canUndo, canRedo: canRedo)
            return
        }
        let sel = textView.selectedRange
        let active = (try? session.activeFormats(
            start: Int32(sel.location),
            end: Int32(sel.location + sel.length)
        )) ?? nil
        accessoryView.update(activeFormats: active, canUndo: canUndo, canRedo: canRedo)
    }

    private func layoutListMarkerOverlays() {
        for view in markerViews {
            view.removeFromSuperview()
        }
        markerViews.removeAll()

        guard !currentListMarkers.isEmpty, textStorage.length > 0 else {
            markerOverlayContainer.frame = .zero
            return
        }

        layoutManager.ensureLayout(for: textContainer)
        markerOverlayContainer.frame = CGRect(
            origin: .zero,
            size: CGSize(
                width: max(textView.bounds.width, textView.contentSize.width),
                height: max(textView.bounds.height, textView.contentSize.height)
            )
        )

        let inset = textView.textContainerInset
        let bodyFont = UIFont.preferredFont(forTextStyle: .body, compatibleWith: traitCollection)

        for marker in currentListMarkers {
            let charIndex = max(0, min(Int(marker.contentStart), textStorage.length - 1))
            let glyphIndex = layoutManager.glyphIndexForCharacter(at: charIndex)
            guard glyphIndex < layoutManager.numberOfGlyphs else { continue }

            let lineRect = layoutManager.lineFragmentRect(forGlyphAt: glyphIndex, effectiveRange: nil)
            let leftMargin = CGFloat(marker.depth) * 20
            let markerWidth: CGFloat = 22
            let lineHeight = ceil(bodyFont.lineHeight)
            let originX = inset.left + leftMargin
            let originY = inset.top + lineRect.minY
            let frame = CGRect(x: originX, y: originY, width: markerWidth, height: lineHeight)

            if marker.isTask {
                let button = UIButton(type: .system)
                button.frame = frame
                let symbol = marker.isChecked ? "checkmark.square.fill" : "square"
                let config = UIImage.SymbolConfiguration(pointSize: bodyFont.pointSize * 0.95, weight: .medium)
                button.setImage(UIImage(systemName: symbol, withConfiguration: config), for: .normal)
                button.tintColor = marker.isChecked ? .tintColor : .secondaryLabel
                button.accessibilityLabel = marker.isChecked ? "Completed task" : "Incomplete task"
                button.accessibilityHint = "Double-tap to toggle checkbox"
                let lineStart = marker.lineStart
                button.addAction(UIAction { [weak self] _ in
                    self?.toggleCheckbox(atLineStart: lineStart)
                }, for: .touchUpInside)
                markerOverlayContainer.addSubview(button)
                markerViews.append(button)
            } else {
                let label = UILabel(frame: frame)
                label.text = marker.isOrdered ? marker.label : "•"
                label.font = marker.isOrdered
                    ? .monospacedDigitSystemFont(ofSize: bodyFont.pointSize * 0.92, weight: .regular)
                    : .systemFont(ofSize: bodyFont.pointSize, weight: .semibold)
                label.textColor = .secondaryLabel
                label.textAlignment = .center
                label.isUserInteractionEnabled = false
                markerOverlayContainer.addSubview(label)
                markerViews.append(label)
            }
        }
    }

    // MARK: - Formatting, Checkboxes & Key Commands

    private func toggleCheckbox(atLineStart lineStart: Int32) {
        guard let session else { return }
        let sel = textView.selectedRange
        if let edit = (try? session.toggleCheckboxAt(
            lineStart: lineStart,
            selectionStart: Int32(sel.location),
            selectionEnd: Int32(sel.location + sel.length)
        )) ?? nil {
            applyProgrammaticEdit(edit, actionName: "Toggle Checkbox")
        }
    }

    private func handleAccessoryAction(_ action: EditorFormattingAccessoryView.Action) {
        guard let session else {
            if case .dismissKeyboard = action {
                textView.resignFirstResponder()
            }
            return
        }

        let sel = textView.selectedRange
        let start = Int32(sel.location)
        let end = Int32(sel.location + sel.length)

        switch action {
        case .bold:
            if let edit = (try? session.toggleInlineFormat(start: start, end: end, format: .bold)) ?? nil {
                applyProgrammaticEdit(edit, actionName: "Bold")
            }
        case .italic:
            if let edit = (try? session.toggleInlineFormat(start: start, end: end, format: .italic)) ?? nil {
                applyProgrammaticEdit(edit, actionName: "Italic")
            }
        case .heading(let level):
            let actionName = level == 0 ? "text" : "h\(level)"
            if let edit = (try? session.applyFormatAction(start: start, end: end, action: actionName)) ?? nil {
                applyProgrammaticEdit(edit, actionName: "Heading")
            }
        case .bulletList:
            if let edit = (try? session.toggleList(start: start, end: end, kind: .bullet)) ?? nil {
                applyProgrammaticEdit(edit, actionName: "Bulleted List")
            }
        case .numberedList:
            if let edit = (try? session.toggleList(start: start, end: end, kind: .ordered)) ?? nil {
                applyProgrammaticEdit(edit, actionName: "Numbered List")
            }
        case .checklist:
            if let edit = (try? session.toggleList(start: start, end: end, kind: .task)) ?? nil {
                applyProgrammaticEdit(edit, actionName: "Checklist")
            }
        case .link:
            if let edit = (try? session.applyFormatAction(start: start, end: end, action: "link")) ?? nil {
                applyProgrammaticEdit(edit, actionName: "Link")
            }
        case .undo:
            textView.undoManager?.undo()
            refreshPresentation()
        case .redo:
            textView.undoManager?.redo()
            refreshPresentation()
        case .dismissKeyboard:
            textView.resignFirstResponder()
        }
    }

    private func handleEditorCommand(_ command: MarkdownTextView.Command) {
        guard let session else { return }
        let sel = textView.selectedRange
        let start = Int32(sel.location)
        let end = Int32(sel.location + sel.length)

        switch command {
        case .bold:
            handleAccessoryAction(.bold)
        case .italic:
            handleAccessoryAction(.italic)
        case .link:
            handleAccessoryAction(.link)
        case .save:
            Task { @MainActor [weak self] in
                await self?.saveIfNeeded(forcePromptOnConflict: true)
            }
        case .shiftReturn:
            if let edit = (try? session.listShiftEnter(start: start, end: end)) ?? nil {
                applyProgrammaticEdit(edit, actionName: "Insert Line Break")
            } else {
                let fallback = Utf16TextEditDto(
                    start: start,
                    end: end,
                    replacement: "\n",
                    selectionStart: start + 1,
                    selectionEnd: start + 1
                )
                applyProgrammaticEdit(fallback, actionName: "New Line")
            }
        case .shiftTab:
            if let result = try? session.listTab(start: start, end: end, backwards: true),
               case .edit(let edit) = result
            {
                applyProgrammaticEdit(edit, actionName: "Outdent")
            }
        case .insertLineBelow:
            if let edit = (try? session.insertLine(start: start, end: end, position: .below)) ?? nil {
                applyProgrammaticEdit(edit, actionName: "Insert Line Below")
            }
        case .insertLineAbove:
            if let edit = (try? session.insertLine(start: start, end: end, position: .above)) ?? nil {
                applyProgrammaticEdit(edit, actionName: "Insert Line Above")
            }
        case .moveParagraphUp:
            if let edit = (try? session.moveParagraph(start: start, end: end, direction: .up)) ?? nil {
                applyProgrammaticEdit(edit, actionName: "Move Paragraph Up")
            }
        case .moveParagraphDown:
            if let edit = (try? session.moveParagraph(start: start, end: end, direction: .down)) ?? nil {
                applyProgrammaticEdit(edit, actionName: "Move Paragraph Down")
            }
        case .duplicateParagraphAbove:
            if let edit = (try? session.duplicateParagraph(start: start, end: end, direction: .up)) ?? nil {
                applyProgrammaticEdit(edit, actionName: "Duplicate Paragraph")
            }
        case .duplicateParagraphDown:
            if let edit = (try? session.duplicateParagraph(start: start, end: end, direction: .down)) ?? nil {
                applyProgrammaticEdit(edit, actionName: "Duplicate Paragraph")
            }
        case .cutEmptySelectionParagraph:
            if sel.length == 0, let result = (try? session.cutParagraph(position: start)) ?? nil {
                UIPasteboard.general.string = result.clipboard
                applyProgrammaticEdit(result.edit, actionName: "Cut Paragraph")
            }
        }
    }

    // MARK: - Link Hit-Testing & Navigation

    @objc private func handleTextViewTap(_ gesture: UITapGestureRecognizer) {
        guard gesture.state == .ended, let session, textStorage.length > 0 else { return }

        let pointInView = gesture.location(in: textView)
        // Ignore taps inside interactive list marker / checkbox gutter buttons.
        for markerView in markerViews where markerView.isUserInteractionEnabled {
            if markerView.frame.insetBy(dx: -6, dy: -6).contains(pointInView) {
                return
            }
        }

        var point = pointInView
        point.x -= textView.textContainerInset.left
        point.y -= textView.textContainerInset.top

        var fraction: CGFloat = 0
        let charIndex = layoutManager.characterIndex(
            for: point,
            in: textContainer,
            fractionOfDistanceBetweenInsertionPoints: &fraction
        )
        guard charIndex < textStorage.length, fraction > 0.0, fraction < 1.0 else {
            return
        }

        // Verify the tap actually hit the glyph bounding rect (not trailing empty space).
        let glyphIndex = layoutManager.glyphIndexForCharacter(at: charIndex)
        guard glyphIndex < layoutManager.numberOfGlyphs else { return }
        let glyphRect = layoutManager.boundingRect(
            forGlyphRange: NSRange(location: glyphIndex, length: 1),
            in: textContainer
        )
        guard glyphRect.insetBy(dx: -6, dy: -4).contains(point) else { return }

        // If the caret is already inside this link (so it is revealed for editing), let the user edit it.
        if textView.isFirstResponder, let formatting = currentFormatting {
            let linkRanges = MarkdownPresentationApplier.clampedRanges(
                pairs: formatting.links + formatting.brokenLinks,
                maxLength: textStorage.length
            )
            let sel = textView.selectedRange
            if let tappedRange = linkRanges.first(where: { NSLocationInRange(charIndex, $0) }),
               sel.location >= tappedRange.location && sel.location <= tappedRange.location + tappedRange.length
            {
                return
            }
        }

        guard let destination = (try? session.linkAtPosition(utf16Position: Int32(charIndex))) ?? nil,
              !destination.isEmpty
        else {
            return
        }

        openLinkDestination(destination)
    }

    private func openLinkDestination(_ destination: String) {
        let trimmed = destination.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        if let url = URL(string: trimmed), let scheme = url.scheme?.lowercased() {
            if scheme == "http" || scheme == "https" {
                let safari = SFSafariViewController(url: url)
                present(safari, animated: true)
                return
            }
            if scheme == "mailto" {
                UIApplication.shared.open(url)
                return
            }
            if scheme == "file" {
                openRelativeOrLocalNote(path: url.path)
                return
            }
        }

        // Relative note link (e.g. "../Projects/Roadmap.md" or "Roadmap.md").
        let decoded = trimmed.removingPercentEncoding ?? trimmed
        let cleanPath = decoded.split(separator: "#", maxSplits: 1).first.map(String.init) ?? decoded
        let currentDir = URL(fileURLWithPath: (try? session?.path()) ?? notePath).deletingLastPathComponent()
        let resolvedURL = URL(fileURLWithPath: cleanPath, relativeTo: currentDir).standardizedFileURL
        openRelativeOrLocalNote(path: resolvedURL.path)
    }

    private func openRelativeOrLocalNote(path: String) {
        let normalizedTarget = BookmarkManager.normalizePath(path)
        let exists = (try? store.bookmarkManager.withAccess(toPath: normalizedTarget) {
            var isDir: ObjCBool = false
            return FileManager.default.fileExists(atPath: normalizedTarget, isDirectory: &isDir) && !isDir.boolValue
        }) ?? false

        guard exists else {
            let name = URL(fileURLWithPath: normalizedTarget).lastPathComponent
            let alert = UIAlertController(
                title: "Linked Note Not Found",
                message: "Could not find “\(name)” in this Space.",
                preferredStyle: .alert
            )
            alert.addAction(UIAlertAction(title: "OK", style: .default))
            present(alert, animated: true)
            return
        }

        delegate?.noteEditor(self, didRequestOpenLinkedNoteAt: normalizedTarget)
    }

    // MARK: - Autosave, External Changes & Conflict Flow

    private func scheduleAutosave() {
        autosaveWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                await self?.saveIfNeeded(forcePromptOnConflict: false)
            }
        }
        autosaveWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: workItem)
    }

    private func handleExternalDiskNotification() async {
        guard let session else { return }
        let currentPath = (try? session.path()) ?? notePath
        let diskChanged = (try? store.noteSessionDiskChanged(session, path: currentPath)) ?? false
        guard diskChanged else { return }

        let modified = (try? session.isModified()) ?? false
        if !modified {
            // Silently reload external edits when the local buffer has no unsaved changes.
            if let reopened = try? await store.openNoteSession(path: currentPath) {
                attachSession(reopened)
            }
        } else {
            updateStatusIndicator(conflictDetected: true)
        }
    }

    private func presentSaveConflictAlert(session: NoteSession, currentPath: String) {
        guard presentedViewController == nil else { return }

        let filename = URL(fileURLWithPath: currentPath).lastPathComponent
        let alert = UIAlertController(
            title: "File Changed on Disk",
            message: "“\(filename)” was modified outside HappyNotes. Choose how to resolve the conflict without losing work.",
            preferredStyle: .alert
        )

        alert.addAction(UIAlertAction(title: "Keep Mine (Save As)", style: .default) { [weak self] _ in
            self?.promptSaveAsCopy(session: session, currentPath: currentPath)
        })

        alert.addAction(UIAlertAction(title: "Reload from Disk", style: .destructive) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    let reopened = try await self.store.openNoteSession(path: currentPath)
                    self.attachSession(reopened)
                } catch {
                    self.presentError(error)
                }
            }
        })

        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { [weak self] _ in
            self?.conflictPromptSuppressed = true
        })

        present(alert, animated: true)
    }

    private func promptSaveAsCopy(session: NoteSession, currentPath: String) {
        let currentURL = URL(fileURLWithPath: currentPath)
        let ext = currentURL.pathExtension
        let stem = currentURL.deletingPathExtension().lastPathComponent
        let suggested = ext.isEmpty ? "\(stem) (Conflict)" : "\(stem) (Conflict).\(ext)"

        let alert = UIAlertController(
            title: "Save Copy As",
            message: "Save your edits to a new file in the same folder.",
            preferredStyle: .alert
        )
        alert.addTextField { textField in
            textField.text = suggested
            textField.clearButtonMode = .whileEditing
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Save", style: .default) { [weak self] _ in
            guard let self else { return }
            let rawName = alert.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !rawName.isEmpty else { return }
            let finalName = (!ext.isEmpty && !rawName.lowercased().hasSuffix(".\(ext.lowercased())"))
                ? "\(rawName).\(ext)"
                : rawName
            let destinationURL = currentURL.deletingLastPathComponent().appendingPathComponent(finalName)

            Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    _ = try await self.store.saveNoteSessionAs(session, to: destinationURL.path)
                    self.conflictPromptSuppressed = false
                    self.updateNavigationTitle(forPath: destinationURL.path)
                    self.updateStatusIndicator()
                    self.delegate?.noteEditor(self, didSaveAsNewPath: destinationURL.path)
                } catch {
                    self.presentError(error)
                }
            }
        })
        present(alert, animated: true)
    }

    private func updateStatusIndicator(conflictDetected: Bool = false) {
        if conflictDetected {
            statusBarButton.title = "Conflict"
            statusBarButton.tintColor = .systemOrange
            statusBarButton.isEnabled = true
            return
        }

        let modified = (try? session?.isModified()) ?? false
        statusBarButton.tintColor = nil
        statusBarButton.title = modified ? "Save" : "Saved"
        statusBarButton.isEnabled = modified
    }

    private func presentError(_ error: Error) {
        let alert = UIAlertController(
            title: "Unable to Save Note",
            message: error.localizedDescription,
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }

    private func clampedSelection(start: Int, end: Int, maxLength: Int) -> NSRange {
        let s = max(0, min(start, maxLength))
        let e = max(s, min(end, maxLength))
        return NSRange(location: s, length: e - s)
    }
}

// MARK: - UITextViewDelegate

extension NoteEditorViewController: UITextViewDelegate {
    func textView(
        _ textView: UITextView,
        shouldChangeTextIn range: NSRange,
        replacementText text: String
    ) -> Bool {
        // Composition safety: never intercept keystrokes while IME marked text is active.
        guard textView.markedTextRange == nil, let session else {
            return true
        }

        let sel = textView.selectedRange
        let start = Int32(sel.location)
        let end = Int32(sel.location + sel.length)

        // Return inside a list -> continue / exit list via Rust rules.
        if text == "\n" {
            if let edit = (try? session.listEnter(start: start, end: end)) ?? nil {
                applyProgrammaticEdit(edit, actionName: "List Enter")
                return false
            }
            return true
        }

        // Backspace at start of a list item -> outdent / remove marker via Rust rules.
        if text.isEmpty && range.length == 1 && sel.length == 0 && range.location + 1 == sel.location {
            if let edit = (try? session.listBackspace(position: start)) ?? nil {
                applyProgrammaticEdit(edit, actionName: "List Outdent")
                return false
            }
            return true
        }

        // Tab inside a list -> indent via Rust rules.
        if text == "\t" {
            if let result = try? session.listTab(start: start, end: end, backwards: false) {
                switch result {
                case .notInList:
                    return true
                case .consumedNoOp:
                    return false
                case .edit(let edit):
                    applyProgrammaticEdit(edit, actionName: "Indent")
                    return false
                }
            }
            return true
        }

        return true
    }

    func textViewDidChange(_ textView: UITextView) {
        guard !isApplyingProgrammaticEdit else { return }

        if textView.markedTextRange != nil {
            wasComposing = true
            needsPresentationAfterComposition = true
            return
        }

        if wasComposing, let session {
            wasComposing = false
            _ = try? session.setSource(source: textStorage.string)
            conflictPromptSuppressed = false
            scheduleAutosave()
            updateStatusIndicator()
        }

        refreshPresentation()
    }

    func textViewDidChangeSelection(_ textView: UITextView) {
        guard !isApplyingProgrammaticEdit else { return }
        if textView.markedTextRange != nil {
            needsPresentationAfterComposition = true
            return
        }
        refreshPresentation()
    }
}

// MARK: - UIGestureRecognizerDelegate

extension NoteEditorViewController: UIGestureRecognizerDelegate {
    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        true
    }
}

// MARK: - MarkdownTextView (Hardware Keyboard Commands)

final class MarkdownTextView: UITextView {
    enum Command {
        case bold
        case italic
        case link
        case save
        case shiftReturn
        case shiftTab
        case insertLineBelow
        case insertLineAbove
        case moveParagraphUp
        case moveParagraphDown
        case duplicateParagraphAbove
        case duplicateParagraphDown
        case cutEmptySelectionParagraph
    }

    var keyCommandHandler: ((Command) -> Void)?

    override var keyCommands: [UIKeyCommand]? {
        var commands = super.keyCommands ?? []
        let custom: [(String, UIKeyModifierFlags, Selector)] = [
            ("b", .command, #selector(cmdBold)),
            ("i", .command, #selector(cmdItalic)),
            ("k", .command, #selector(cmdLink)),
            ("s", .command, #selector(cmdSave)),
            ("\r", .shift, #selector(cmdShiftReturn)),
            ("\t", .shift, #selector(cmdShiftTab)),
            ("\r", .command, #selector(cmdInsertLineBelow)),
            ("\r", [.command, .shift], #selector(cmdInsertLineAbove)),
            (UIKeyCommand.inputUpArrow, .alternate, #selector(cmdMoveParagraphUp)),
            (UIKeyCommand.inputDownArrow, .alternate, #selector(cmdMoveParagraphDown)),
            (UIKeyCommand.inputUpArrow, [.command, .alternate], #selector(cmdDuplicateParagraphAbove)),
            (UIKeyCommand.inputDownArrow, [.command, .alternate], #selector(cmdDuplicateParagraphDown)),
        ]
        for (input, flags, action) in custom {
            let cmd = UIKeyCommand(input: input, modifierFlags: flags, action: action)
            cmd.wantsPriorityOverSystemBehavior = true
            commands.append(cmd)
        }
        return commands
    }

    override func cut(_ sender: Any?) {
        if selectedRange.length == 0 {
            keyCommandHandler?(.cutEmptySelectionParagraph)
        } else {
            super.cut(sender)
        }
    }

    @objc private func cmdBold() { keyCommandHandler?(.bold) }
    @objc private func cmdItalic() { keyCommandHandler?(.italic) }
    @objc private func cmdLink() { keyCommandHandler?(.link) }
    @objc private func cmdSave() { keyCommandHandler?(.save) }
    @objc private func cmdShiftReturn() { keyCommandHandler?(.shiftReturn) }
    @objc private func cmdShiftTab() { keyCommandHandler?(.shiftTab) }
    @objc private func cmdInsertLineBelow() { keyCommandHandler?(.insertLineBelow) }
    @objc private func cmdInsertLineAbove() { keyCommandHandler?(.insertLineAbove) }
    @objc private func cmdMoveParagraphUp() { keyCommandHandler?(.moveParagraphUp) }
    @objc private func cmdMoveParagraphDown() { keyCommandHandler?(.moveParagraphDown) }
    @objc private func cmdDuplicateParagraphAbove() { keyCommandHandler?(.duplicateParagraphAbove) }
    @objc private func cmdDuplicateParagraphDown() { keyCommandHandler?(.duplicateParagraphDown) }
}

private final class PassthroughOverlayView: UIView {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit === self ? nil : hit
    }
}
