import SafariServices
import UIKit

@MainActor
protocol NoteEditorDelegate: AnyObject {
    func noteEditor(_ controller: NoteEditorViewController, didRequestOpenLinkedNoteAt path: String)
    func noteEditor(_ controller: NoteEditorViewController, didSaveAsNewPath path: String)
    func noteEditor(_ controller: NoteEditorViewController, didRenameTo path: String)
    /// The note's file went to the Trash; the host should close the editor.
    func noteEditorDidMoveToTrash(_ controller: NoteEditorViewController)
}

/// Pure-UIKit live Markdown editor backed by TextKit 1 (`MarkdownTextStorage` +
/// `NSLayoutManager` with `.null` hidden syntax glyphs) and Rust's `NoteSession`.
///
/// Ownership contract (`docs/responsibilities.md`):
/// - Rust (`NoteSession`) owns the Markdown source, presentation ranges, list,
///   table, code block & formatting commands, heading collapse, in-note search,
///   disk conflict checks, and byte-preserving saves.
/// - Swift owns the caret, selection, scroll position, IME composition safety,
///   rendered block overlays (tables, media, math, code headers), the inline
///   pickers, and `UndoManager` grouping.
final class NoteEditorViewController: UIViewController {
    weak var delegate: NoteEditorDelegate?

    let notePath: String
    let spaceRootPath: String?

    private let store: NotesStore
    private var session: NoteSession?

    // TextKit 1 stack (explicitly constructed so NSLayoutManagerDelegate runs
    // for zero-width `.null` hidden Markdown syntax glyphs).
    let textStorage = MarkdownTextStorage()
    let layoutManager = MarkdownLayoutManager()
    let layoutManagerDelegate = MarkdownLayoutManagerDelegate()
    let textContainer = NSTextContainer(size: CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
    private(set) var textView: MarkdownTextView!

    private let presentationApplier = MarkdownPresentationApplier()
    private let accessoryView = EditorFormattingAccessoryView()
    /// Lets the text view run down behind the floating formatting toolbar (which is
    /// part of the keyboard frame) instead of stopping at its top edge.
    private var textViewBelowToolbarConstraint: NSLayoutConstraint?
    private let markerOverlayContainer = PassthroughOverlayView()
    /// Only receives touches on a link or revealed media source; see `tapTarget(at:)`.
    private let linkTap = UITapGestureRecognizer()
    private var markerViews: [UIView] = []
    private var currentListMarkers: [RenderedListMarkerDto] = []
    private var currentFormatting: MarkdownFormattingDto?

    private var wasComposing = false
    private var needsPresentationAfterComposition = false
    private var isApplyingProgrammaticEdit = false
    private var isSaving = false
    private var conflictPromptSuppressed = false
    /// Set once the note is in the Trash, so leaving the editor doesn't save it back.
    private var isTrashed = false
    private var autosaveWorkItem: DispatchWorkItem?
    private var externalChangeObserver: NSObjectProtocol?
    private var settingsObserver: NSObjectProtocol?
    private var lastLayoutWidth: CGFloat = 0
    private var pendingHighlightRange: NSRange?
    /// Pasted media links being downloaded, and the progress of the latest one
    /// (`nil` while its size is unknown), shown in the status button.
    private var mediaDownloadTasks: [UUID: Task<Void, Never>] = [:]
    private var mediaDownloadFraction: Double?

    private let statusBarButton = UIBarButtonItem()
    private let moreBarButton = UIBarButtonItem()

    enum DisplayMode: Equatable {
        case livePreview
        case source
        case reading
    }

    // Milestone 4: rich blocks.
    let overlayLayer = NoteBlockOverlayLayer()
    private(set) var lastPresentation: EditorPresentationDto?
    private(set) var displayMode: DisplayMode = .livePreview
    var isReadingMode: Bool { displayMode == .reading }
    var isSourceMode: Bool { displayMode == .source }
    private var textScale: CGFloat = 1.0
    private var searchHighlights = MarkdownPresentationApplier.SearchHighlights()
    private var findInteraction: UIFindInteraction?
    private var findSession: NoteFindSession?
    private var spaceAccessToken: ScopedAccessToken?
    private var previousCaret: Int = -1

    /// The table cell being edited in place, if any.
    private struct ActiveTableCell {
        var tableKey: String
        var row: Int
        var column: Int
    }
    private var activeTableCell: ActiveTableCell?
    /// Snapshot of a table's source while its cells are edited, so the whole cell
    /// editing session undoes as one step from the note.
    private struct TableEditSession {
        var tableKey: String
        var start: Int
        var originalText: String
        var changed = false
    }
    private var tableEditSession: TableEditSession?

    // Inline pickers.
    enum SuggestionKind {
        case slash
        case noteLink
    }
    private let suggestionPopup = EditorSuggestionPopup()
    private(set) var suggestionKind: SuggestionKind?
    private var suggestionTrigger = -1
    private var pendingSlashTrigger: Int?
    private var noteLinkHits: [QuickOpenHitDto] = []

    init(store: NotesStore, notePath: String, spaceRootPath: String?) {
        self.store = store
        self.notePath = notePath
        self.spaceRootPath = spaceRootPath
        let editorSettings = store.settings().markdownEditor
        self.displayMode = editorSettings.defaultSourceMode ? .source : .livePreview
        self.textScale = CGFloat(editorSettings.textScale)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    deinit {
        autosaveWorkItem?.cancel()
        mediaDownloadTasks.values.forEach { $0.cancel() }
        spaceAccessToken?.invalidate()
        if let externalChangeObserver {
            store.notificationCenter.removeObserver(externalChangeObserver)
        }
        if let settingsObserver {
            store.notificationCenter.removeObserver(settingsObserver)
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

        // Hold Space access while the note is open: Rust resolves and the overlays
        // read media files next to the note.
        spaceAccessToken = store.bookmarkManager.beginScopedAccess(forPath: notePath)

        configureTextKitStack()
        configureAccessoryView()
        configureNavigationBar()
        configureObservers()
        configureRichBlocks()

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
        updateKeyboardOverlapInset()
        if abs(textView.bounds.width - lastLayoutWidth) > 1.0 {
            lastLayoutWidth = textView.bounds.width
            refreshPresentation()
        } else {
            layoutListMarkerOverlays()
            layoutBlockOverlays()
        }
        repositionSuggestionPopup()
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
        endTableEditing(commitUndo: false)
        dismissSuggestions()
        overlayLayer.reset()
        searchHighlights = .init()

        let source = (try? session.source()) ?? ""
        textStorage.setPlainMarkdown(
            source,
            baseAttributes: presentationApplier.baseAttributes(traitCollection: traitCollection, textScale: textScale)
        )
        textView.undoManager?.removeAllActions()
        textView.selectedRange = NSRange(location: 0, length: 0)
        textView.isEditable = !isReadingMode
        contentUnavailableConfiguration = nil
        updateMoreMenu()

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

        guard !isSaving, !isTrashed, let session else { return }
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
        // Holds the editor until the save finishes: callers often release it right
        // after (closing it, or opening another note), and a weak capture would skip
        // the save. The session closes in `deinit`, after the save.
        Task { @MainActor in
            await self.saveIfNeeded(forcePromptOnConflict: false)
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

    /// Brings the text storage in line with Rust after Rust changed the source
    /// itself (Find & Replace), registering one undo step for the difference.
    func syncStorageWithSessionSource(actionName: String, selection: NSRange? = nil) {
        guard let session, let source = try? session.source() else { return }
        let current = textStorage.string as NSString
        let updated = source as NSString
        guard current != updated else { return }
        let diff = Self.changedRange(from: current, to: updated)
        let previousText = current.substring(with: diff.old)
        let replacement = updated.substring(with: diff.new)
        let nextSelection = selection ?? NSRange(location: NSMaxRange(diff.new), length: 0)
        performAtomicUndoableEdit(
            range: diff.old,
            replacement: replacement,
            nextSelection: nextSelection,
            previousText: previousText,
            previousSelection: textView.selectedRange,
            actionName: actionName,
            session: session,
            sendToSession: false
        )
    }

    /// Smallest range that differs between two strings (common prefix/suffix trimmed).
    static func changedRange(from old: NSString, to new: NSString) -> (old: NSRange, new: NSRange) {
        var prefix = 0
        let minLength = min(old.length, new.length)
        while prefix < minLength, old.character(at: prefix) == new.character(at: prefix) {
            prefix += 1
        }
        var suffix = 0
        while suffix < minLength - prefix,
              old.character(at: old.length - 1 - suffix) == new.character(at: new.length - 1 - suffix)
        {
            suffix += 1
        }
        return (
            NSRange(location: prefix, length: old.length - prefix - suffix),
            NSRange(location: prefix, length: new.length - prefix - suffix)
        )
    }

    /// Applies a Rust edit to Rust and the text storage without an undo entry or
    /// moving the caret (live table cell edits; the cell session owns undo).
    private func applyEditWithoutUndo(_ edit: Utf16TextEditDto) {
        guard let session else { return }
        let length = textStorage.length
        let start = max(0, min(Int(edit.start), length))
        let end = max(start, min(Int(edit.end), length))
        isApplyingProgrammaticEdit = true
        defer { isApplyingProgrammaticEdit = false }
        let normalized = Utf16TextEditDto(
            start: Int32(start),
            end: Int32(end),
            replacement: edit.replacement,
            selectionStart: edit.selectionStart,
            selectionEnd: edit.selectionEnd
        )
        let applied = (try? session.applyUtf16Edit(edit: normalized)) ?? false
        textStorage.applyProgrammaticReplacement(in: NSRange(location: start, length: end - start), with: edit.replacement)
        if !applied {
            _ = try? session.setSource(source: textStorage.string)
        }
        conflictPromptSuppressed = false
        scheduleAutosave()
        updateStatusIndicator()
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
        // Scrolling never dismisses the keyboard; the toolbar's dismiss button does.
        textView.keyboardDismissMode = .none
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

        linkTap.addTarget(self, action: #selector(handleTextViewTap(_:)))
        linkTap.cancelsTouchesInView = false
        linkTap.delegate = self
        textView.addGestureRecognizer(linkTap)

        textStorage.onCharactersReplaced = { [weak self] range, replacement in
            self?.handleUserCharactersReplaced(in: range, with: replacement)
        }

        NSLayoutConstraint.activate([
            // Under the navigation bar; `adjustedContentInset` keeps the first line clear of it.
            textView.topAnchor.constraint(equalTo: view.topAnchor),
            textView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            textView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])

        // The bottom edge is min(keyboard top + toolbar height, safe-area bottom):
        // with the keyboard up, text scrolls behind the transparent glass toolbar
        // down to the keyboard itself; with it down, the editor ends at the safe
        // area as before. Both inputs come from layout guides, so the edge animates
        // together with the keyboard, including interactive dismissal.
        let belowToolbar = textView.bottomAnchor.constraint(
            lessThanOrEqualTo: view.keyboardLayoutGuide.topAnchor,
            constant: EditorFormattingAccessoryView.floatingHeight
        )
        let fillToBottom = textView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        fillToBottom.priority = .defaultLow
        NSLayoutConstraint.activate([
            belowToolbar,
            textView.bottomAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.bottomAnchor),
            fillToBottom,
        ])
        textViewBelowToolbarConstraint = belowToolbar
    }

    /// Keeps the last line and the scroll indicator clear of whatever part of the
    /// keyboard frame (the floating toolbar) the text view extends behind.
    private func updateKeyboardOverlapInset() {
        let keyboardTop = view.keyboardLayoutGuide.layoutFrame.minY
        let overlap = max(0, textView.frame.maxY - keyboardTop)
        if textView.contentInset.bottom != overlap {
            textView.contentInset.bottom = overlap
        }
        if textView.verticalScrollIndicatorInsets.bottom != overlap {
            textView.verticalScrollIndicatorInsets.bottom = overlap
        }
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
        moreBarButton.image = UIImage(systemName: "ellipsis.circle")
        moreBarButton.accessibilityLabel = "Note Options"
        // Mobile notes only auto-save, so there is no Save button.
        navigationItem.rightBarButtonItems = [moreBarButton]

        // The note scrolls under the header, which matches the page background at
        // the top and blurs the text once it scrolls beneath.
        setContentScrollView(textView, for: .top)
        if #available(iOS 26.0, *) {
            // Liquid Glass bars are clear; the scroll edge effect blurs content under them.
            textView.topEdgeEffect.style = .soft
        } else {
            let clear = UINavigationBarAppearance()
            clear.configureWithTransparentBackground()
            let blurred = UINavigationBarAppearance()
            blurred.configureWithTransparentBackground()
            blurred.backgroundEffect = UIBlurEffect(style: .systemUltraThinMaterial)
            navigationItem.scrollEdgeAppearance = clear
            navigationItem.standardAppearance = blurred
            navigationItem.compactAppearance = blurred
        }
        updateMoreMenu()
        updateStatusIndicator()
    }

    private func updateMoreMenu() {
        let displayModeMenu = UIMenu(title: "", options: [.displayInline, .singleSelection], children: [
            UIAction(
                title: "Live Preview",
                image: UIImage(systemName: "pencil.line"),
                state: displayMode == .livePreview ? .on : .off
            ) { [weak self] _ in
                self?.setDisplayMode(.livePreview)
            },
            UIAction(
                title: "Source Mode",
                image: UIImage(systemName: "chevron.left.forwardslash.chevron.right"),
                state: displayMode == .source ? .on : .off
            ) { [weak self] _ in
                self?.setDisplayMode(.source)
            },
            UIAction(
                title: "Reading",
                image: UIImage(systemName: "book"),
                state: displayMode == .reading ? .on : .off
            ) { [weak self] _ in
                self?.setDisplayMode(.reading)
            },
        ])
        let file = UIMenu(title: "", options: .displayInline, children: [
            UIAction(title: "Rename", image: UIImage(systemName: "pencil")) { [weak self] _ in
                self?.promptRename()
            },
            FilesAppRevealer.makeAction { [weak self] in
                guard let self else { return nil }
                return (try? self.session?.path()) ?? self.notePath
            },
            // Deferred so the title reflects bookmarks changed elsewhere since the last open.
            UIDeferredMenuElement.uncached { [weak self] completion in
                completion(self?.makeBookmarkMenuElements() ?? [])
            },
        ])
        let panels = UIMenu(title: "", options: .displayInline, children: [
            UIAction(title: "Find…", image: UIImage(systemName: "magnifyingglass")) { [weak self] _ in
                self?.presentFind(showingReplace: false)
            },
            UIAction(title: "Outline", image: UIImage(systemName: "list.bullet.indent")) { [weak self] _ in
                self?.presentOutline()
            },
            UIAction(title: "Attachments", image: UIImage(systemName: "paperclip")) { [weak self] _ in
                self?.presentAttachments()
            },
        ])
        let trash = UIMenu(title: "", options: .displayInline, children: [
            UIAction(
                title: "Move to Trash",
                image: UIImage(systemName: "trash"),
                attributes: .destructive
            ) { [weak self] _ in
                self?.promptMoveToTrash()
            },
        ])
        moreBarButton.menu = UIMenu(children: [displayModeMenu, panels, file, trash])
    }

    private func configureRichBlocks() {
        overlayLayer.host = self
        overlayLayer.tableDelegate = self
        let editorSettings = store.settings().markdownEditor
        overlayLayer.mediaAlignment = editorSettings.mediaAlignment
        overlayLayer.textScale = CGFloat(editorSettings.textScale)

        let find = UIFindInteraction(sessionDelegate: self)
        textView.addInteraction(find)
        findInteraction = find

        suggestionPopup.isHidden = true
        suggestionPopup.onSelect = { [weak self] entry in
            self?.chooseSuggestion(id: entry.id)
        }
        view.addSubview(suggestionPopup)

        textView.suggestionKeyHandler = { [weak self] key in
            self?.handleSuggestionKey(key) ?? false
        }
        textView.isSuggestionActive = { [weak self] in
            self?.suggestionKind != nil
        }
        textView.readingCopyHandler = { [weak self] in
            self?.copyReadingSelection() ?? false
        }
        textView.mediaPasteHandler = { [weak self] in
            self?.offerPastedMediaDownload() ?? false
        }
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
        settingsObserver = store.notificationCenter.addObserver(
            forName: NotesStore.settingsDidChangeNotification,
            object: store,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.applyLiveSettings()
            }
        }
    }

    private func applyLiveSettings() {
        let settings = store.settings()
        textScale = CGFloat(settings.markdownEditor.textScale)
        overlayLayer.textScale = textScale
        overlayLayer.mediaAlignment = settings.markdownEditor.mediaAlignment
        refreshPresentation()
    }

    private func openNoteFromDisk() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let opened = try await self.store.openNoteSession(path: self.notePath)
                // A session attached meanwhile (tests, Save As) wins over this one.
                guard self.session == nil else {
                    self.store.closeNoteSession(opened)
                    return
                }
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
        session: NoteSession,
        sendToSession: Bool = true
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
        let applied = sendToSession ? ((try? session.applyUtf16Edit(edit: edit)) ?? false) : true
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

        let settings = store.settings()
        let accentColor = AppAppearance.accentColor(for: settings.appearance.primaryColor)
        let bodyFont = MarkdownPresentationApplier.bodyFont(for: traitCollection, textScale: textScale)

        if isSourceMode {
            guard let formatting = try? session.sourceFormatting() else {
                return
            }
            lastPresentation = nil
            currentFormatting = formatting
            currentListMarkers = []
            overlayLayer.reset()

            let savedSelection = textView.selectedRange
            presentationApplier.apply(
                MarkdownPresentationApplier.Input(
                    formatting: formatting,
                    readingMode: false,
                    search: searchHighlights,
                    linkColor: accentColor,
                    textScale: textScale
                ),
                to: textStorage,
                layoutManager: layoutManager,
                traitCollection: traitCollection
            )
            if textView.selectedRange != savedSelection {
                textView.selectedRange = clampedSelection(
                    start: savedSelection.location,
                    end: savedSelection.location + savedSelection.length,
                    maxLength: textStorage.length
                )
            }
            textView.typingAttributes = presentationApplier.baseAttributes(
                traitCollection: traitCollection,
                textScale: textScale
            )
            layoutListMarkerOverlays()
            refreshFormattingAccessoryState()
            return
        }

        // Markdown syntax around the selection is revealed only while the editor has
        // focus (desktop's `activeFocus` rule): dismissing the keyboard hides it again.
        // While a table cell is edited in place, nothing in the main text is active.
        let selection = textView.selectedRange
        let revealsSyntax = textView.isFirstResponder && activeTableCell == nil
        let selectionStart = revealsSyntax ? Int32(selection.location) : -1
        let selectionEnd = revealsSyntax ? Int32(selection.location + selection.length) : -1
        let textWidth = max(240, Double(textView.bounds.width - textView.textContainerInset.left - textView.textContainerInset.right))
        let displayScale = Double(view.window?.screen.scale ?? UIScreen.main.scale)
        let bodySize = Double(bodyFont.pointSize)

        let request = PresentationRequestDto(
            selectionStart: selectionStart,
            selectionEnd: selectionEnd,
            readingMode: isReadingMode,
            tableHeights: overlayLayer.tableHeights,
            mediaHeights: overlayLayer.mediaHeights,
            linkColorHex: MarkdownPresentationApplier.hexString(for: accentColor, traitCollection: traitCollection),
            mathSize: bodySize,
            mathInkColor: MarkdownPresentationApplier.hexString(for: .label, traitCollection: traitCollection),
            textWidth: textWidth,
            devicePixelRatio: displayScale
        )

        guard let presentation = try? session.livePresentation(request: request) else {
            return
        }

        lastPresentation = presentation
        currentFormatting = presentation.formatting
        currentListMarkers = presentation.listMarkers

        let savedSelection = textView.selectedRange
        presentationApplier.apply(
            MarkdownPresentationApplier.Input(
                formatting: presentation.formatting,
                readingMode: isReadingMode,
                search: searchHighlights,
                linkColor: accentColor,
                textScale: textScale
            ),
            to: textStorage,
            layoutManager: layoutManager,
            traitCollection: traitCollection
        )
        if textView.selectedRange != savedSelection {
            textView.selectedRange = clampedSelection(
                start: savedSelection.location,
                end: savedSelection.location + savedSelection.length,
                maxLength: textStorage.length
            )
        }

        // Keep typingAttributes clean so newly typed text never inherits hidden syntax attributes.
        textView.typingAttributes = presentationApplier.baseAttributes(
            traitCollection: traitCollection,
            textScale: textScale
        )

        overlayLayer.update(with: presentation, readingMode: isReadingMode)
        layoutListMarkerOverlays()
        layoutBlockOverlays()
        refreshFormattingAccessoryState()
    }

    /// Positions table, media, math, code header, and heading collapse overlays.
    func layoutBlockOverlays() {
        guard session != nil else { return }
        layoutManager.ensureLayout(for: textContainer)
        markerOverlayContainer.frame = CGRect(
            origin: .zero,
            size: CGSize(
                width: max(textView.bounds.width, textView.contentSize.width),
                height: max(textView.bounds.height, textView.contentSize.height)
            )
        )
        overlayLayer.layout(
            in: markerOverlayContainer,
            textView: textView,
            layoutManager: layoutManager,
            textContainer: textContainer,
            storageLength: textStorage.length
        )
        if let cell = activeTableCell, let tableView = overlayLayer.tableViews[cell.tableKey], !tableView.isEditingCell {
            tableView.beginEditing(row: cell.row, column: cell.column, selection: nil)
        }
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

        layoutManager.ensureLayout(for: textContainer)
        // The container also hosts block overlays, so it always spans the content.
        markerOverlayContainer.frame = CGRect(
            origin: .zero,
            size: CGSize(
                width: max(textView.bounds.width, textView.contentSize.width),
                height: max(textView.bounds.height, textView.contentSize.height)
            )
        )
        guard !currentListMarkers.isEmpty, textStorage.length > 0 else {
            return
        }

        let inset = textView.textContainerInset
        let bodyFont = MarkdownPresentationApplier.bodyFont(for: traitCollection, textScale: textScale)
        let accentColor = AppAppearance.accentColor(for: store.settings().appearance.primaryColor)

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
                button.tintColor = marker.isChecked ? accentColor : .secondaryLabel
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
        case .insert(let id):
            insertBlock(id)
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
        if isReadingMode {
            if case .find = command { presentFind(showingReplace: false) }
            return
        }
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
        case .find:
            presentFind(showingReplace: false)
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
            if let edit = (try? session.codeBlockTab(start: start, end: end, backwards: true)) ?? nil {
                applyProgrammaticEdit(edit, actionName: "Outdent")
            } else if let result = try? session.listTab(start: start, end: end, backwards: true),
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

    /// What a tap in the note's text acts on instead of placing the caret.
    enum TextTapTarget: Equatable {
        /// Revealed media source (`![alt](photo.png)`) starting at `start`.
        case media(start: Int32)
        /// A link, and the caret position under the finger for editing it.
        case link(destination: String, caret: Int)
    }

    @objc private func handleTextViewTap(_ gesture: UITapGestureRecognizer) {
        guard gesture.state == .ended else { return }
        switch tapTarget(at: gesture.location(in: textView)) {
        case let .media(start):
            openDocumentMedia(startingAt: start)
        case let .link(destination, caret):
            handleLinkTap(destination) { [weak self] in
                self?.editLink(atCaret: caret)
            }
        case nil:
            break
        }
    }

    /// The link or media source under `pointInView` (in text view coordinates), or
    /// nil when a tap there should place the caret.
    func tapTarget(at pointInView: CGPoint) -> TextTapTarget? {
        guard let session, textStorage.length > 0 else { return nil }

        // Ignore taps inside interactive list marker / checkbox gutter buttons.
        for markerView in markerViews where markerView.isUserInteractionEnabled {
            if markerView.frame.insetBy(dx: -6, dy: -6).contains(pointInView) {
                return nil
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
            return nil
        }

        // Verify the tap actually hit the glyph bounding rect (not trailing empty space).
        let glyphIndex = layoutManager.glyphIndexForCharacter(at: charIndex)
        guard glyphIndex < layoutManager.numberOfGlyphs else { return nil }
        let glyphRect = layoutManager.boundingRect(
            forGlyphRange: NSRange(location: glyphIndex, length: 1),
            in: textContainer
        )
        guard glyphRect.insetBy(dx: -6, dy: -4).contains(point) else { return nil }

        // Revealed media source (`![alt](photo.png)`) opens the media viewer.
        if let media = (try? session.mediaLinkAtPosition(utf16Position: Int32(charIndex), allowRemoteMedia: false)) ?? nil,
           !media.isMissing, media.canPreview, !NSLocationInRange(textView.selectedRange.location, NSRange(location: Int(media.start), length: Int(media.end - media.start) + 1))
        {
            return .media(start: media.start)
        }

        guard let destination = (try? session.linkAtPosition(utf16Position: Int32(charIndex))) ?? nil,
              !destination.isEmpty
        else {
            return nil
        }
        // A link that already has the caret is revealed for editing: taps move the caret in it.
        if textView.isFirstResponder, caretIsInLink(to: destination, near: charIndex) {
            return nil
        }
        let character = (textStorage.string as NSString).rangeOfComposedCharacterSequence(at: charIndex)
        return .link(destination: destination, caret: fraction > 0.5 ? NSMaxRange(character) : character.location)
    }

    /// Whether the caret is in, or right after, the link to `destination` around `charIndex`.
    private func caretIsInLink(to destination: String, near charIndex: Int) -> Bool {
        let caret = textView.selectedRange.location
        let text = textStorage.string as NSString
        let paragraph = text.paragraphRange(for: NSRange(location: charIndex, length: 0))
        guard caret >= paragraph.location, caret <= NSMaxRange(paragraph) else { return false }
        return [caret, caret - 1].contains { position in
            position >= paragraph.location
                && ((try? session?.linkAtPosition(utf16Position: Int32(position))) ?? nil) == destination
        }
    }

    /// Asks whether to open or edit a tapped link. Notes that can't be edited
    /// (Reading mode) open it right away.
    private func handleLinkTap(_ destination: String, edit: @escaping () -> Void) {
        guard textView.isEditable else {
            openLinkDestination(destination)
            return
        }
        guard presentedViewController == nil else { return }
        present(
            Self.makeLinkAlert(
                destination: destination,
                open: { [weak self] in self?.openLinkDestination(destination) },
                edit: edit
            ),
            animated: true
        )
    }

    static func makeLinkAlert(
        destination: String,
        open: @escaping () -> Void,
        edit: @escaping () -> Void
    ) -> UIAlertController {
        // Web addresses are shown exactly as written; note paths without their escapes.
        let shown = destination.contains("://") ? destination : destination.removingPercentEncoding ?? destination
        let maxLength = 120
        let alert = UIAlertController(
            title: "Link",
            message: shown.count > maxLength ? shown.prefix(maxLength) + "…" : shown,
            preferredStyle: .alert
        )
        let openAction = UIAlertAction(title: "Open", style: .default) { _ in open() }
        alert.addAction(openAction)
        alert.addAction(UIAlertAction(title: "Edit", style: .default) { _ in edit() })
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.preferredAction = openAction
        return alert
    }

    /// Puts the caret in the link, which reveals its Markdown for editing.
    func editLink(atCaret caret: Int) {
        guard textView.isEditable else { return }
        if activeTableCell != nil {
            endTableEditing(commitUndo: true)
        }
        // Select first so gaining focus reveals the link, not the old caret's line.
        textView.selectedRange = NSRange(location: min(caret, textStorage.length), length: 0)
        if !textView.isFirstResponder {
            textView.becomeFirstResponder()
        }
        textView.scrollRangeToVisible(textView.selectedRange)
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
        guard !isTrashed, let session else { return }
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

        if !mediaDownloadTasks.isEmpty {
            statusBarButton.tintColor = nil
            statusBarButton.title = mediaDownloadFraction.map { "Downloading \(Int(($0 * 100).rounded()))%" }
                ?? "Downloading…"
            statusBarButton.isEnabled = false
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
        guard textView.markedTextRange == nil, let session, !isReadingMode else {
            return !isReadingMode
        }

        // Source Mode edits raw Markdown directly without live-preview keystroke rules.
        guard !isSourceMode else {
            return true
        }

        let sel = textView.selectedRange
        let start = Int32(sel.location)
        let end = Int32(sel.location + sel.length)

        // Return / Tab choose the highlighted inline picker entry.
        if suggestionKind != nil, text == "\n" || text == "\t" {
            if let entry = suggestionPopup.highlightedEntry {
                chooseSuggestion(id: entry.id)
                return false
            }
            dismissSuggestions()
        }

        // Typing `/` at a line start or after a space opens the slash command picker.
        if text == "/", sel.length == 0, suggestionKind == nil,
           EditorSuggestionRules.startsSlashCommand(in: textStorage.string as NSString, insertionLocation: range.location)
        {
            pendingSlashTrigger = range.location
        }

        if text == "\n" {
            // Code blocks keep indentation and complete fresh fences.
            if let edit = (try? session.codeBlockEnter(start: start, end: end)) ?? nil {
                applyProgrammaticEdit(edit, actionName: "New Line")
                return false
            }
            // Return inside a list -> continue / exit list via Rust rules.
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

        // Tab inside a code block or list -> indent via Rust rules.
        if text == "\t" {
            if let edit = (try? session.codeBlockTab(start: start, end: end, backwards: false)) ?? nil {
                applyProgrammaticEdit(edit, actionName: "Indent")
                return false
            }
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

        findSession?.refreshAfterEdit()
        refreshSearchHighlightsFromSession()
        refreshPresentation()
        updateSuggestionsAfterTyping()
    }

    func textViewDidBeginEditing(_ textView: UITextView) {
        refreshPresentation()
    }

    func textViewDidEndEditing(_ textView: UITextView) {
        refreshPresentation()
    }

    func textViewDidChangeSelection(_ textView: UITextView) {
        guard !isApplyingProgrammaticEdit else { return }
        if textView.markedTextRange != nil {
            needsPresentationAfterComposition = true
            return
        }
        let selection = textView.selectedRange

        // A caret that lands in a collapsed section snaps to visible text.
        if selection.length == 0, let session, !isReadingMode, !isSourceMode {
            let target = (try? session.repairCollapsedCaret(
                position: Int32(selection.location),
                previousPosition: Int32(previousCaret)
            )) ?? -1
            if target >= 0, Int(target) != selection.location, Int(target) <= textStorage.length {
                previousCaret = Int(target)
                textView.selectedRange = NSRange(location: Int(target), length: 0)
                return
            }
        }
        previousCaret = selection.location

        // A caret inside a rendered table's hidden source edits that cell in place.
        if activeTableCell == nil, !isReadingMode, !isSourceMode, enterTableIfSelectionInside() {
            return
        }

        refreshPresentation()
        updateSuggestionQuery()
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

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard gestureRecognizer === linkTap else { return true }
        // Tables, media and other overlays handle their own taps.
        if let view = touch.view, view.isDescendant(of: markerOverlayContainer) { return false }
        return tapTarget(at: touch.location(in: textView)) != nil
    }

    /// Tapping a link must not also place the caret and raise the keyboard, so the
    /// text view's own taps wait for `linkTap`, which only gets touches on links.
    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        gestureRecognizer === linkTap
            && otherGestureRecognizer.view === textView
            && !(otherGestureRecognizer is UIPanGestureRecognizer)
            && !(otherGestureRecognizer is UILongPressGestureRecognizer)
    }
}

// MARK: - MarkdownTextView (Hardware Keyboard Commands)

final class MarkdownTextView: UITextView {
    enum Command {
        case bold
        case italic
        case link
        case save
        case find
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

    enum SuggestionKey {
        case up
        case down
        case escape
    }

    var keyCommandHandler: ((Command) -> Void)?
    /// Arrow/Escape handling while an inline picker is open; returns true when consumed.
    var suggestionKeyHandler: ((SuggestionKey) -> Bool)?
    var isSuggestionActive: (() -> Bool)?
    /// Copies Reading-mode selections as rendered text; returns true when handled.
    var readingCopyHandler: (() -> Bool)?
    /// Offers to download pasted image/video links; returns true when handled.
    var mediaPasteHandler: (() -> Bool)?

    override var keyCommands: [UIKeyCommand]? {
        var commands = super.keyCommands ?? []
        if isSuggestionActive?() == true {
            let picker: [(String, Selector)] = [
                (UIKeyCommand.inputUpArrow, #selector(pickerUp)),
                (UIKeyCommand.inputDownArrow, #selector(pickerDown)),
                (UIKeyCommand.inputEscape, #selector(pickerEscape)),
            ]
            for (input, action) in picker {
                let command = UIKeyCommand(input: input, modifierFlags: [], action: action)
                command.wantsPriorityOverSystemBehavior = true
                commands.append(command)
            }
        }
        let custom: [(String, UIKeyModifierFlags, Selector)] = [
            ("b", .command, #selector(cmdBold)),
            ("i", .command, #selector(cmdItalic)),
            ("k", .command, #selector(cmdLink)),
            ("s", .command, #selector(cmdSave)),
            ("f", .command, #selector(cmdFind)),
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

    override func copy(_ sender: Any?) {
        if readingCopyHandler?() == true {
            return
        }
        super.copy(sender)
    }

    override func paste(_ sender: Any?) {
        if mediaPasteHandler?() == true {
            return
        }
        super.paste(sender)
    }

    /// Pastes the clipboard as text, skipping the media download offer.
    func pasteAsText() {
        super.paste(nil)
    }

    override func find(_ sender: Any?) {
        keyCommandHandler?(.find)
    }

    @objc private func pickerUp() { _ = suggestionKeyHandler?(.up) }
    @objc private func pickerDown() { _ = suggestionKeyHandler?(.down) }
    @objc private func pickerEscape() { _ = suggestionKeyHandler?(.escape) }
    @objc private func cmdBold() { keyCommandHandler?(.bold) }
    @objc private func cmdItalic() { keyCommandHandler?(.italic) }
    @objc private func cmdLink() { keyCommandHandler?(.link) }
    @objc private func cmdSave() { keyCommandHandler?(.save) }
    @objc private func cmdFind() { keyCommandHandler?(.find) }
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

// MARK: - Milestone 4: Display mode, panels & navigation

extension NoteEditorViewController {
    /// Switches between Live Preview, Source Mode, and Reading (desktop's display modes).
    func setDisplayMode(_ mode: DisplayMode) {
        guard mode != displayMode else { return }
        endTableEditing(commitUndo: true)
        dismissSuggestions()
        displayMode = mode
        let reading = mode == .reading
        textView.isEditable = !reading && session != nil
        if reading, textView.isFirstResponder {
            textView.resignFirstResponder()
        }
        textView.inputAccessoryView = reading ? nil : accessoryView
        textViewBelowToolbarConstraint?.constant = reading ? 0 : EditorFormattingAccessoryView.floatingHeight
        presentationApplier.resetCache()
        layoutManager.invalidateGlyphs(
            forCharacterRange: NSRange(location: 0, length: textStorage.length),
            changeInLength: 0,
            actualCharacterRange: nil
        )
        updateMoreMenu()
        refreshPresentation()
        UIAccessibility.post(notification: .layoutChanged, argument: textView)
    }

    /// Switches between Live Preview and Reading (kept for existing tests/callers).
    func setReadingMode(_ reading: Bool) {
        setDisplayMode(reading ? .reading : .livePreview)
    }

    /// "Bookmark" / "Remove Bookmark" for the open note, in whichever Space holds it.
    fileprivate func makeBookmarkMenuElements() -> [UIMenuElement] {
        let currentPath = ((try? session?.path()) ?? nil) ?? notePath
        return BookmarkMenuAction.make(store: store, path: currentPath, presenter: self).map { [$0] } ?? []
    }

    /// Copies Reading-mode selections as rendered text rather than Markdown source.
    /// Renames the note's file (desktop's "Rename File"), saving pending edits first.
    func promptRename() {
        let currentPath = ((try? session?.path()) ?? nil) ?? notePath
        let url = URL(fileURLWithPath: currentPath)
        let name = url.lastPathComponent
        let ext = url.pathExtension.isEmpty ? "" : "." + url.pathExtension
        let entry = FileEntryDto(
            name: name,
            baseName: String(name.dropLast(ext.count)),
            visibleExtension: ext,
            path: currentPath,
            fileUrl: url.absoluteString,
            isDir: false,
            kind: .markdown
        )
        let alert = UIAlertController(title: "Rename File", message: nil, preferredStyle: .alert)
        alert.addTextField { field in
            field.text = entry.baseName
            field.clearButtonMode = .whileEditing
            field.autocapitalizationType = .sentences
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Rename", style: .default) { [weak self] _ in
            guard let self else { return }
            let newName = FileDisplayFormatting.renamedFileName(for: entry, userInput: alert.textFields?.first?.text ?? "")
            guard !newName.isEmpty, newName != entry.name else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.saveIfNeeded(forcePromptOnConflict: true)
                do {
                    let result = try await self.store.renameItem(entry: entry, newName: newName)
                    self.delegate?.noteEditor(self, didRenameTo: result.newPath)
                } catch {
                    let failure = UIAlertController(title: "Unable to Rename", message: error.localizedDescription, preferredStyle: .alert)
                    failure.addAction(UIAlertAction(title: "OK", style: .default))
                    self.present(failure, animated: true)
                }
            }
        })
        present(alert, animated: true)
    }

    /// Moves the note's file to the Trash after confirming (desktop's "Move to Trash").
    /// Pending edits are saved first so the trashed file holds them.
    func promptMoveToTrash() {
        let currentPath = ((try? session?.path()) ?? nil) ?? notePath
        MoveToTrashConfirmation.present(
            fileName: URL(fileURLWithPath: currentPath).lastPathComponent,
            from: self
        ) { [weak self] in
            self?.moveToTrash(path: currentPath)
        }
    }

    private func moveToTrash(path: String) {
        Task { @MainActor [weak self] in
            guard let self, !self.isTrashed else { return }
            // Skip the save when the file changed on disk: its conflict prompt
            // would outlive the editor.
            if let session = self.session,
               (try? self.store.noteSessionDiskChanged(session, path: path)) != true
            {
                await self.saveIfNeeded(forcePromptOnConflict: false)
            }
            self.isTrashed = true
            self.autosaveWorkItem?.cancel()
            self.autosaveWorkItem = nil
            do {
                try await self.store.trashItem(path: path)
                self.delegate?.noteEditorDidMoveToTrash(self)
            } catch {
                self.isTrashed = false
                let alert = UIAlertController(
                    title: "Unable to Move to Trash",
                    message: error.localizedDescription,
                    preferredStyle: .alert
                )
                alert.addAction(UIAlertAction(title: "OK", style: .default))
                self.present(alert, animated: true)
            }
        }
    }

    fileprivate func copyReadingSelection() -> Bool {
        guard isReadingMode, let session else { return false }
        let sel = textView.selectedRange
        guard sel.length > 0,
              let text = try? session.readingSelectedText(start: Int32(sel.location), end: Int32(NSMaxRange(sel)))
        else {
            return false
        }
        UIPasteboard.general.string = text
        return true
    }

    // MARK: - Pasted Media Links

    /// Like desktop, pasting only image/video links (e.g. an X post's video)
    /// offers to download them into the media folder and embed them where the
    /// text would have gone. Returns false to paste the text normally.
    fileprivate func offerPastedMediaDownload() -> Bool {
        guard !isReadingMode, session != nil, textView.markedTextRange == nil,
              UIPasteboard.general.hasStrings,
              let text = UIPasteboard.general.string
        else {
            return false
        }
        let links = pastedMediaLinks(text: text)
        guard let first = links.first else { return false }

        let title = links.count > 1
            ? "Download \(links.count) media items?"
            : (first.isVideo ? "Download video?" : "Download image?")
        let message = links.count > 1
            ? links.prefix(3).map(\.label).joined(separator: ", ")
            : first.source
        let selection = textView.selectedRange
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Paste Link", style: .default) { [weak self] _ in
            self?.textView.pasteAsText()
        })
        let download = UIAlertAction(title: "Download", style: .default) { [weak self] _ in
            self?.startPastedMediaDownloads(links, replacing: selection)
        }
        alert.addAction(download)
        alert.preferredAction = download
        present(alert, animated: true)
        return true
    }

    private func startPastedMediaDownloads(_ links: [PastedMediaLinkDto], replacing selection: NSRange) {
        if selection.length > 0, NSMaxRange(selection) <= textStorage.length {
            applyProgrammaticEdit(
                Utf16TextEditDto(
                    start: Int32(selection.location),
                    end: Int32(NSMaxRange(selection)),
                    replacement: "",
                    selectionStart: Int32(selection.location),
                    selectionEnd: Int32(selection.location)
                ),
                actionName: "Paste"
            )
        }
        let start = selection.location

        let id = UUID()
        let store = self.store
        let notePath = self.notePath
        mediaDownloadFraction = nil
        mediaDownloadTasks[id] = Task { @MainActor [weak self] in
            var position = start
            defer {
                self?.mediaDownloadTasks[id] = nil
                self?.updateStatusIndicator()
            }
            for link in links {
                do {
                    let imported = try await store.downloadPastedMedia(link, targetDocumentPath: notePath) { fraction in
                        self?.mediaDownloadFraction = fraction
                        self?.updateStatusIndicator()
                    }
                    guard let self, !Task.isCancelled else { return }
                    position = self.insertMediaEmbed(imported.markdownEmbed, at: position)
                } catch {
                    guard let self, !Task.isCancelled else { return }
                    let alert = UIAlertController(
                        title: "Could not import media",
                        message: error.localizedDescription,
                        preferredStyle: .alert
                    )
                    alert.addAction(UIAlertAction(title: "OK", style: .default))
                    self.present(alert, animated: true)
                    return
                }
            }
        }
        updateStatusIndicator()
    }

    /// Inserts a media embed at `position`, on its own line outside Source mode
    /// (as desktop does), and returns the position after it.
    private func insertMediaEmbed(_ embed: String, at position: Int) -> Int {
        let source = textStorage.string as NSString
        let location = max(0, min(source.length, position))
        var insertion = embed
        if !isSourceMode {
            let needsLeadingBreak = location > 0 && source.character(at: location - 1) != 0x0A
            let needsTrailingBreak = location < source.length && source.character(at: location) != 0x0A
            insertion = (needsLeadingBreak ? "\n" : "") + embed + (needsTrailingBreak ? "\n" : "")
        }
        let end = location + (insertion as NSString).length
        applyProgrammaticEdit(
            Utf16TextEditDto(
                start: Int32(location),
                end: Int32(location),
                replacement: insertion,
                selectionStart: Int32(end),
                selectionEnd: Int32(end)
            ),
            actionName: "Insert Media"
        )
        return end
    }

    func presentFind(showingReplace: Bool) {
        guard session != nil else { return }
        if !textView.isFirstResponder, !isReadingMode {
            textView.becomeFirstResponder()
        }
        findInteraction?.presentFindNavigator(showingReplace: showingReplace && !isReadingMode)
    }

    func presentOutline() {
        guard let session else { return }
        let outline = NoteOutlineViewController(entries: (try? session.documentOutline()) ?? [])
        outline.delegate = self
        presentPanel(outline)
    }

    func presentAttachments() {
        guard let session else { return }
        let attachments = NoteAttachmentsViewController(attachments: (try? session.documentAttachments()) ?? [])
        attachments.delegate = self
        presentPanel(attachments)
    }

    private func presentPanel(_ controller: UIViewController) {
        let navigation = UINavigationController(rootViewController: controller)
        navigation.modalPresentationStyle = .pageSheet
        if let sheet = navigation.sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
            sheet.prefersScrollingExpandsWhenScrolledToEdge = false
            sheet.largestUndimmedDetentIdentifier = .medium
        }
        if traitCollection.horizontalSizeClass == .regular {
            navigation.modalPresentationStyle = .popover
            navigation.popoverPresentationController?.barButtonItem = moreBarButton
            navigation.preferredContentSize = CGSize(width: 360, height: 520)
        }
        present(navigation, animated: true)
    }

    /// Moves the caret to `position` (expanding collapsed headings around it) and
    /// scrolls it into view.
    func jump(toCharacter position: Int, select range: NSRange? = nil) {
        guard let session else { return }
        endTableEditing(commitUndo: true)
        let target = range ?? NSRange(location: position, length: 0)
        if (try? session.expandHeadingsForRange(start: Int32(target.location), end: Int32(NSMaxRange(target)))) == true {
            refreshPresentation()
        }
        textView.selectedRange = clampedSelection(
            start: target.location,
            end: NSMaxRange(target),
            maxLength: textStorage.length
        )
        refreshPresentation()
        scrollCharacterIntoView(target.location, animated: true)
    }

    func scrollCharacterIntoView(_ position: Int, animated: Bool) {
        guard textStorage.length > 0 else { return }
        layoutManager.ensureLayout(for: textContainer)
        let index = max(0, min(position, textStorage.length - 1))
        let glyph = layoutManager.glyphIndexForCharacter(at: index)
        guard glyph < layoutManager.numberOfGlyphs else { return }
        let rect = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let targetMidY = rect.midY + textView.textContainerInset.top
        let visibleHeight = textView.bounds.height - textView.adjustedContentInset.top - textView.adjustedContentInset.bottom
        guard visibleHeight > 0 else { return }
        let minOffsetY = -textView.adjustedContentInset.top
        let maxOffsetY = max(minOffsetY, textView.contentSize.height - textView.bounds.height + textView.adjustedContentInset.bottom)
        let visibleTop = textView.contentOffset.y + textView.adjustedContentInset.top
        if targetMidY > visibleTop + 40, targetMidY < visibleTop + visibleHeight - 40 {
            return
        }
        let desiredY = max(minOffsetY, min(maxOffsetY, targetMidY - visibleHeight * 0.35))
        textView.setContentOffset(CGPoint(x: textView.contentOffset.x, y: desiredY), animated: animated)
    }

    fileprivate func openDocumentMedia(startingAt position: Int32) {
        guard let session, let sequence = try? session.documentMedia(start: position) else { return }
        let pager = DocumentMediaPagerViewController(store: store, items: sequence.items, startIndex: Int(sequence.index))
        guard pager.hasItems else { return }
        let navigation = UINavigationController(rootViewController: pager)
        navigation.modalPresentationStyle = .fullScreen
        present(navigation, animated: true)
    }
}

// MARK: - Rendered block overlays

extension NoteEditorViewController: NoteBlockOverlayHost {
    func overlayLayerNeedsPresentationRefresh(_ layer: NoteBlockOverlayLayer) {
        refreshPresentation()
    }

    func overlayLayer(_ layer: NoteBlockOverlayLayer, didRequestLanguageFor block: RenderedCodeBlockDto, from sourceView: UIView) {
        guard !isReadingMode else { return }
        let picker = CodeLanguagePickerViewController(
            languages: store.supportedCodeLanguages(),
            currentLanguage: block.canonicalLanguage.isEmpty ? block.language : block.canonicalLanguage
        )
        picker.onSelect = { [weak self] language in
            guard let self, let session = self.session else { return }
            let sel = self.textView.selectedRange
            if let edit = (try? session.setCodeBlockLanguage(
                blockStart: block.start,
                language: language,
                selectionStart: Int32(sel.location),
                selectionEnd: Int32(NSMaxRange(sel))
            )) ?? nil {
                self.applyProgrammaticEdit(edit, actionName: "Code Language")
            }
        }
        let navigation = UINavigationController(rootViewController: picker)
        if traitCollection.horizontalSizeClass == .regular {
            navigation.modalPresentationStyle = .popover
            navigation.popoverPresentationController?.sourceView = sourceView
            navigation.popoverPresentationController?.sourceRect = sourceView.bounds
            navigation.preferredContentSize = CGSize(width: 320, height: 440)
        } else if let sheet = navigation.sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
        }
        present(navigation, animated: true)
    }

    func overlayLayer(_ layer: NoteBlockOverlayLayer, didRequestCopy block: RenderedCodeBlockDto) {
        guard let session, let code = (try? session.codeBlockContentAt(blockStart: block.start)) ?? nil else { return }
        UIPasteboard.general.string = code
    }

    func overlayLayer(_ layer: NoteBlockOverlayLayer, didOpenMedia media: RenderedMediaDto, from view: UIView) {
        openDocumentMedia(startingAt: media.start)
    }

    func overlayLayer(_ layer: NoteBlockOverlayLayer, didToggleHeading heading: RenderedHeadingDto) {
        guard let session else { return }
        let sel = textView.selectedRange
        guard let result = (try? session.toggleHeadingCollapse(
            headingIndex: heading.headingIndex,
            selectionStart: Int32(sel.location),
            selectionEnd: Int32(NSMaxRange(sel))
        )) ?? nil else {
            return
        }
        if result.moveCursorTo >= 0 {
            isApplyingProgrammaticEdit = true
            textView.selectedRange = NSRange(location: min(Int(result.moveCursorTo), textStorage.length), length: 0)
            isApplyingProgrammaticEdit = false
        }
        UISelectionFeedbackGenerator().selectionChanged()
        refreshPresentation()
        UIAccessibility.post(
            notification: .announcement,
            argument: result.collapsed ? "Section collapsed" : "Section expanded"
        )
    }

    func overlayLayer(_ layer: NoteBlockOverlayLayer, didTapMathAt editPosition: Int32) {
        guard !isReadingMode else { return }
        if !textView.isFirstResponder {
            textView.becomeFirstResponder()
        }
        textView.selectedRange = NSRange(location: min(Int(editPosition), textStorage.length), length: 0)
    }
}

// MARK: - Tables

extension NoteEditorViewController: RenderedTableViewDelegate {
    /// Enters the table cell under a caret that landed in a table's hidden source.
    fileprivate func enterTableIfSelectionInside() -> Bool {
        guard let session, textStorage.length > 0 else { return false }
        let sel = textView.selectedRange
        let start = Int32(sel.location)
        let end = Int32(NSMaxRange(sel))
        guard (try? session.isInTable(start: start, end: end)) == true else { return false }
        refreshPresentationIfTablesMissing()
        if let live = (try? session.prepareLivePreview(start: start, end: end)) ?? nil {
            enterTableCell(
                tableIndex: Int(live.tableIndex),
                row: Int(live.row),
                column: Int(live.col),
                selection: NSRange(location: Int(live.start), length: max(0, Int(live.end - live.start)))
            )
            return true
        }
        if let cell = (try? session.cellAtPosition(position: start)) ?? nil {
            enterTableCell(tableIndex: Int(cell.tableIndex), row: Int(cell.row), column: Int(cell.col), selection: nil)
            return true
        }
        return false
    }

    private func refreshPresentationIfTablesMissing() {
        if overlayLayer.tables.isEmpty {
            refreshPresentation()
        }
    }

    func enterTableCell(tableIndex: Int, row: Int, column: Int, selection: NSRange?) {
        guard !isReadingMode, tableIndex >= 0, tableIndex < overlayLayer.tables.count else { return }
        let table = overlayLayer.tables[tableIndex]
        let clampedRow = max(0, min(row, Int(table.rowCount) - 1))
        let clampedColumn = max(0, min(column, Int(table.columns) - 1))
        if let session = tableEditSession, session.tableKey != table.key {
            endTableEditing(commitUndo: true)
        }
        dismissSuggestions()
        if tableEditSession == nil {
            let text = textStorage.string as NSString
            let range = NSRange(location: Int(table.start), length: max(0, Int(table.end - table.start)))
            guard NSMaxRange(range) <= text.length else { return }
            tableEditSession = TableEditSession(tableKey: table.key, start: range.location, originalText: text.substring(with: range))
        }
        let wasEditing = activeTableCell != nil
        activeTableCell = ActiveTableCell(tableKey: table.key, row: clampedRow, column: clampedColumn)
        if !wasEditing {
            refreshPresentation()
        }
        guard let tableView = overlayLayer.tableViews[table.key] else { return }
        tableView.beginEditing(row: clampedRow, column: clampedColumn, selection: selection)
        if let frame = tableView.editorFrameInTable {
            textView.scrollRectToVisible(tableView.convert(frame, to: textView).insetBy(dx: 0, dy: -24), animated: true)
        }
    }

    /// Leaves in-place cell editing, registering one undo step for every change
    /// made to the table during the session.
    func endTableEditing(commitUndo: Bool) {
        if let cell = activeTableCell {
            activeTableCell = nil
            overlayLayer.tableViews[cell.tableKey]?.endEditing()
        }
        guard let editSession = tableEditSession else { return }
        tableEditSession = nil
        guard commitUndo, editSession.changed else { return }
        let text = textStorage.string as NSString
        guard let table = overlayLayer.tables.first(where: { $0.key == editSession.tableKey }) ?? overlayLayer.tables.first(where: { Int($0.start) == editSession.start }) else {
            return
        }
        let range = NSRange(location: Int(table.start), length: max(0, min(Int(table.end), text.length) - Int(table.start)))
        let currentText = text.substring(with: range)
        guard currentText != editSession.originalText else { return }
        let originalText = editSession.originalText
        let selection = textView.selectedRange
        let undoManager = textView.undoManager
        undoManager?.beginUndoGrouping()
        undoManager?.setActionName("Edit Table")
        undoManager?.registerUndo(withTarget: self) { target in
            guard let currentSession = target.session else { return }
            let current = target.textStorage.string as NSString
            let safe = NSRange(location: min(range.location, current.length), length: min(range.location + (currentText as NSString).length, current.length) - min(range.location, current.length))
            target.performAtomicUndoableEdit(
                range: safe,
                replacement: originalText,
                nextSelection: NSRange(location: range.location, length: 0),
                previousText: current.substring(with: safe),
                previousSelection: selection,
                actionName: "Edit Table",
                session: currentSession
            )
        }
        undoManager?.endUndoGrouping()
    }

    private func exitTable(to position: Int) {
        endTableEditing(commitUndo: true)
        let clamped = max(0, min(position, textStorage.length))
        if !textView.isFirstResponder {
            textView.becomeFirstResponder()
        }
        isApplyingProgrammaticEdit = true
        textView.selectedRange = NSRange(location: clamped, length: 0)
        isApplyingProgrammaticEdit = false
        previousCaret = clamped
        refreshPresentation()
        scrollCharacterIntoView(clamped, animated: true)
    }

    private func table(for view: RenderedTableView) -> (index: Int, table: RenderedTableDto)? {
        guard let index = overlayLayer.tableIndex(of: view) else { return nil }
        return (index, overlayLayer.tables[index])
    }

    func renderedTable(_ view: RenderedTableView, didTapCellAtRow row: Int, column: Int) {
        guard let (index, _) = table(for: view) else { return }
        if isReadingMode { return }
        enterTableCell(tableIndex: index, row: row, column: column, selection: nil)
    }

    func renderedTable(_ view: RenderedTableView, didEditCellAtRow row: Int, column: Int, text: String) {
        guard let session, let (_, table) = table(for: view) else { return }
        guard let edit = (try? session.setTableCell(tableStart: table.start, row: Int32(row), col: Int32(column), text: text)) ?? nil else {
            return
        }
        applyEditWithoutUndo(edit)
        tableEditSession?.changed = true
        findSession?.refreshAfterEdit()
        refreshSearchHighlightsFromSession()
        refreshPresentation()
    }

    func renderedTable(_ view: RenderedTableView, navigate: TableNavigation, fromRow row: Int, column: Int) {
        guard let session, let (index, table) = table(for: view) else { return }
        let rows = Int(table.rowCount)
        let columns = Int(table.columns)
        switch navigate {
        case .nextCell:
            if column + 1 < columns {
                enterTableCell(tableIndex: index, row: row, column: column + 1, selection: nil)
            } else if row + 1 < rows {
                enterTableCell(tableIndex: index, row: row + 1, column: 0, selection: nil)
            } else {
                renderedTableDidRequestAppendRow(view)
            }
        case .previousCell:
            if column > 0 {
                enterTableCell(tableIndex: index, row: row, column: column - 1, selection: nil)
            } else if row > 0 {
                enterTableCell(tableIndex: index, row: row - 1, column: columns - 1, selection: nil)
            }
        case .rowBelow:
            if row + 1 < rows {
                enterTableCell(tableIndex: index, row: row + 1, column: column, selection: nil)
            } else {
                renderedTableDidRequestAppendRow(view)
            }
        case .rowAbove:
            if row > 0 {
                enterTableCell(tableIndex: index, row: row - 1, column: column, selection: nil)
            } else {
                renderedTable(view, navigate: .exitAbove, fromRow: row, column: column)
            }
        case .exitBelow:
            let position = (try? session.positionAfterTable(tableEnd: table.end)) ?? -1
            if position >= 0 {
                exitTable(to: Int(position))
            } else {
                // The table ends the note: add a line so the caret can leave it.
                endTableEditing(commitUndo: true)
                let end = textStorage.length
                applyProgrammaticEdit(
                    Utf16TextEditDto(start: Int32(end), end: Int32(end), replacement: "\n", selectionStart: Int32(end + 1), selectionEnd: Int32(end + 1)),
                    actionName: "New Line"
                )
                exitTable(to: end + 1)
            }
        case .exitAbove:
            let position = (try? session.positionBeforeTable(tableStart: table.start)) ?? -1
            if position >= 0 {
                exitTable(to: Int(position))
            }
        }
    }

    func renderedTable(_ view: RenderedTableView, perform action: TableAction, row: Int, column: Int) {
        guard let session, let (_, table) = table(for: view) else { return }
        let wasEditing = activeTableCell != nil
        let caretInCell = view.isEditingCell ? view.editorSelection.location : 0
        let position = (try? session.sourceTableSelection(
            tableStart: table.start,
            row: Int32(row),
            col: Int32(column),
            start: Int32(caretInCell),
            end: Int32(caretInCell)
        ))?.start ?? table.cells.first(where: { Int($0.row) == row && Int($0.col) == column })?.editPosition ?? table.start
        endTableEditing(commitUndo: true)

        let edit: Utf16TextEditDto?
        switch action {
        case .addRowAbove: edit = (try? session.tableAddRow(start: position, end: position, position: .above)) ?? nil
        case .addRowBelow: edit = (try? session.tableAddRow(start: position, end: position, position: .below)) ?? nil
        case .deleteRow: edit = (try? session.tableDeleteRow(start: position, end: position)) ?? nil
        case .addColumnLeft: edit = (try? session.tableAddColumn(start: position, end: position, side: .left)) ?? nil
        case .addColumnRight: edit = (try? session.tableAddColumn(start: position, end: position, side: .right)) ?? nil
        case .deleteColumn: edit = (try? session.tableDeleteColumn(start: position, end: position)) ?? nil
        case .formatTable: edit = (try? session.formatTable(start: position, end: position)) ?? nil
        case .deleteTable: edit = (try? session.tableDeleteTable(start: position, end: position)) ?? nil
        }
        guard let edit else { return }
        isApplyingProgrammaticEdit = true
        applyProgrammaticEdit(edit, actionName: action.title)
        isApplyingProgrammaticEdit = false
        if wasEditing, action != .deleteTable,
           let cell = (try? session.cellAtPosition(position: edit.selectionStart)) ?? nil
        {
            enterTableCell(tableIndex: Int(cell.tableIndex), row: Int(cell.row), column: Int(cell.col), selection: nil)
        } else if action == .deleteTable {
            exitTable(to: Int(edit.selectionStart))
        }
    }

    func renderedTableDidRequestAppendRow(_ view: RenderedTableView) {
        guard let session, let (index, table) = table(for: view),
              let result = (try? session.tableAppendRow(tableStart: table.start)) ?? nil
        else {
            return
        }
        let column = activeTableCell?.column ?? 0
        endTableEditing(commitUndo: true)
        isApplyingProgrammaticEdit = true
        applyProgrammaticEdit(result.edit, actionName: "Add Row Below")
        isApplyingProgrammaticEdit = false
        enterTableCell(tableIndex: index, row: Int(result.index), column: column, selection: nil)
    }

    func renderedTableDidRequestAppendColumn(_ view: RenderedTableView) {
        guard let session, let (index, table) = table(for: view),
              let result = (try? session.tableAppendColumn(tableStart: table.start)) ?? nil
        else {
            return
        }
        endTableEditing(commitUndo: true)
        isApplyingProgrammaticEdit = true
        applyProgrammaticEdit(result.edit, actionName: "Add Column Right")
        isApplyingProgrammaticEdit = false
        enterTableCell(tableIndex: index, row: 0, column: Int(result.index), selection: nil)
    }

    func renderedTable(_ view: RenderedTableView, moveColumn from: Int, to: Int) {
        guard let session, let (index, table) = table(for: view),
              let edit = (try? session.tableMoveColumn(tableStart: table.start, fromCol: Int32(from), toCol: Int32(to))) ?? nil
        else {
            return
        }
        let active = activeTableCell
        endTableEditing(commitUndo: true)
        isApplyingProgrammaticEdit = true
        applyProgrammaticEdit(edit, actionName: "Move Column")
        isApplyingProgrammaticEdit = false
        if let active {
            var column = active.column
            if column == from {
                column = to
            } else if from < column && column <= to {
                column -= 1
            } else if to <= column && column < from {
                column += 1
            }
            enterTableCell(tableIndex: index, row: active.row, column: column, selection: nil)
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    func renderedTable(_ view: RenderedTableView, didTapLink destination: String, row: Int, column: Int) {
        handleLinkTap(destination) { [weak self, weak view] in
            guard let self, let view else { return }
            renderedTable(view, didTapCellAtRow: row, column: column)
        }
    }

    func renderedTableDidEndEditing(_ view: RenderedTableView) {
        guard activeTableCell?.tableKey == view.table.key else { return }
        endTableEditing(commitUndo: true)
        refreshPresentation()
    }
}

// MARK: - Inline pickers (slash commands, note links)

extension NoteEditorViewController {
    fileprivate func updateSuggestionsAfterTyping() {
        let text = textStorage.string as NSString
        let selection = textView.selectedRange
        if let trigger = pendingSlashTrigger {
            pendingSlashTrigger = nil
            if trigger < text.length, text.character(at: trigger) == 0x2F, selection.location == trigger + 1 {
                startSuggestions(.slash, trigger: trigger)
                return
            }
        }
        if suggestionKind == nil, selection.length == 0,
           let trigger = EditorSuggestionRules.noteLinkTrigger(in: text, caret: selection.location)
        {
            startSuggestions(.noteLink, trigger: trigger)
            return
        }
        updateSuggestionQuery()
    }

    fileprivate func startSuggestions(_ kind: SuggestionKind, trigger: Int) {
        suggestionKind = kind
        suggestionTrigger = trigger
        suggestionPopup.emptyText = kind == .slash ? "No matching commands" : "No matching notes"
        if kind == .noteLink {
            noteLinkHits = []
            let notePath = (try? session?.path()) ?? notePath
            Task { @MainActor [weak self] in
                await self?.store.refreshQuickOpenIndex(activeFile: notePath)
                self?.updateSuggestionQuery()
            }
        }
        updateSuggestionQuery()
    }

    fileprivate func updateSuggestionQuery() {
        guard let kind = suggestionKind else { return }
        let text = textStorage.string as NSString
        let selection = textView.selectedRange
        switch kind {
        case .slash:
            guard let query = EditorSuggestionRules.slashQuery(in: text, trigger: suggestionTrigger, selection: selection) else {
                dismissSuggestions()
                return
            }
            let commands = SlashCommand.filtered(by: query)
            if commands.isEmpty, query.hasSuffix(" ") {
                dismissSuggestions()
                return
            }
            suggestionPopup.setEntries(commands.map { command in
                EditorSuggestionPopup.Entry(
                    id: command.id,
                    title: NSAttributedString(string: command.name, attributes: [.font: UIFont.preferredFont(forTextStyle: .body)]),
                    detail: command.syntax,
                    symbol: command.symbol,
                    accessibilityLabel: command.name
                )
            })
        case .noteLink:
            guard let query = EditorSuggestionRules.noteLinkQuery(in: text, trigger: suggestionTrigger, selection: selection) else {
                dismissSuggestions()
                return
            }
            let currentPath = (try? session?.path()) ?? notePath
            noteLinkHits = store.searchNotes(query: query, excludingPath: currentPath, limit: 50)
            let font = UIFont.preferredFont(forTextStyle: .body)
            suggestionPopup.setEntries(noteLinkHits.enumerated().map { index, hit in
                EditorSuggestionPopup.Entry(
                    id: "\(index)",
                    title: FileDisplayFormatting.attributedFileName(
                        baseName: hit.baseName,
                        visibleExtension: hit.visibleExtension,
                        font: font,
                        textColor: .label,
                        extensionColor: .tertiaryLabel
                    ),
                    detail: hit.relativeDir,
                    symbol: "doc.text",
                    accessibilityLabel: hit.baseName
                )
            })
        }
        repositionSuggestionPopup()
    }

    func dismissSuggestions() {
        suggestionKind = nil
        suggestionTrigger = -1
        pendingSlashTrigger = nil
        suggestionPopup.isHidden = true
    }

    fileprivate func repositionSuggestionPopup() {
        guard suggestionKind != nil, let caretPosition = textView.selectedTextRange?.end else {
            suggestionPopup.isHidden = true
            return
        }
        let caret = textView.convert(textView.caretRect(for: caretPosition), to: view)
        let margin: CGFloat = 8
        let width = min(suggestionKind == .slash ? 260 : 340, view.bounds.width - margin * 2)
        let keyboardTop = view.keyboardLayoutGuide.layoutFrame.minY
        let bottomLimit = min(view.bounds.height - view.safeAreaInsets.bottom, keyboardTop) - margin
        let topLimit = view.safeAreaInsets.top + margin
        let roomBelow = bottomLimit - caret.maxY - 4
        let roomAbove = caret.minY - 4 - topLimit
        let preferred = suggestionPopup.preferredHeight
        let opensAbove = preferred > roomBelow && roomAbove > roomBelow
        let height = max(44, min(preferred, opensAbove ? roomAbove : roomBelow))
        let x = max(margin, min(caret.minX, view.bounds.width - width - margin))
        let y = opensAbove ? caret.minY - height - 4 : caret.maxY + 4
        suggestionPopup.frame = CGRect(x: x, y: y, width: width, height: height)
        suggestionPopup.isHidden = false
        view.bringSubviewToFront(suggestionPopup)
    }

    fileprivate func chooseSuggestion(id: String) {
        guard let kind = suggestionKind, let session else { return }
        let text = textStorage.string as NSString
        let selection = textView.selectedRange
        let trigger = suggestionTrigger
        dismissSuggestions()
        switch kind {
        case .slash:
            guard EditorSuggestionRules.slashQuery(in: text, trigger: trigger, selection: selection) != nil,
                  let edit = (try? session.applySlashCommand(
                      start: Int32(trigger),
                      end: Int32(selection.location),
                      command: id
                  )) ?? nil
            else {
                return
            }
            applyProgrammaticEdit(edit, actionName: SlashCommand.all.first(where: { $0.id == id })?.name ?? "Insert")
            if id == "note" {
                startNoteLinkBeforeCaret()
            }
        case .noteLink:
            guard EditorSuggestionRules.noteLinkQuery(in: text, trigger: trigger, selection: selection) != nil,
                  let index = Int(id), noteLinkHits.indices.contains(index),
                  let path = noteLinkHits[index].path,
                  let edit = (try? session.insertNoteLink(
                      start: Int32(trigger),
                      end: Int32(selection.location),
                      targetPath: path,
                      label: noteLinkHits[index].baseName
                  )) ?? nil
            else {
                return
            }
            applyProgrammaticEdit(edit, actionName: "Link to Note")
        }
    }

    /// Opens the note picker for a `[[` that ends at the caret.
    fileprivate func startNoteLinkBeforeCaret() {
        let text = textStorage.string as NSString
        let caret = textView.selectedRange.location
        guard caret >= 2, text.substring(with: NSRange(location: caret - 2, length: 2)) == "[[" else { return }
        startSuggestions(.noteLink, trigger: caret - 2)
    }

    /// Hardware keyboard navigation for the picker. Returns true when handled.
    fileprivate func handleSuggestionKey(_ key: MarkdownTextView.SuggestionKey) -> Bool {
        guard suggestionKind != nil else { return false }
        switch key {
        case .up:
            suggestionPopup.moveHighlight(by: -1)
        case .down:
            suggestionPopup.moveHighlight(by: 1)
        case .escape:
            dismissSuggestions()
        }
        return true
    }

    /// Inserts a block from the keyboard accessory's Insert menu (desktop's
    /// formatting toolbar "Insert" commands).
    fileprivate func insertBlock(_ id: String) {
        guard let session, !isReadingMode else { return }
        let sel = textView.selectedRange
        guard let edit = (try? session.applyFormatAction(
            start: Int32(sel.location),
            end: Int32(NSMaxRange(sel)),
            action: id
        )) ?? nil else {
            return
        }
        applyProgrammaticEdit(edit, actionName: SlashCommand.all.first(where: { $0.id == id })?.name ?? "Insert")
        if id == "note" {
            startNoteLinkBeforeCaret()
        }
    }
}

// MARK: - Document Search (UIFindInteraction)

extension NoteEditorViewController: UIFindInteractionDelegate, NoteFindSessionHost {
    func findInteraction(_ interaction: UIFindInteraction, sessionFor view: UIView) -> UIFindSession? {
        let session = findSession ?? NoteFindSession(host: self)
        findSession = session
        return session
    }

    func findInteraction(_ interaction: UIFindInteraction, didEnd session: UIFindSession) {
        _ = try? self.session?.clearSearch()
        searchHighlights = .init()
        findSession = nil
        refreshPresentation()
    }

    var findNoteSession: NoteSession? { session }
    var findReadingMode: Bool { isReadingMode }
    var findAnchorPosition: Int32 { Int32(textView.selectedRange.location) }

    func findSession(_ session: NoteFindSession, didUpdate response: EditorSearchResponseDto, sourceChanged: Bool) {
        if sourceChanged {
            syncStorageWithSessionSource(
                actionName: "Replace",
                selection: response.activeStart >= 0
                    ? NSRange(location: Int(response.activeStart), length: max(0, Int(response.activeEnd - response.activeStart)))
                    : nil
            )
        }
        applySearchResponse(response)
        findInteraction?.updateResultCount()
    }

    func findSessionDidClear(_ session: NoteFindSession) {
        searchHighlights = .init()
        refreshPresentation()
    }

    fileprivate func refreshSearchHighlightsFromSession() {
        guard let response = findSession?.currentResponse else { return }
        searchHighlights = Self.highlights(from: response)
    }

    private static func highlights(from response: EditorSearchResponseDto) -> MarkdownPresentationApplier.SearchHighlights {
        func ranges(_ pairs: [Int32]) -> [NSRange] {
            stride(from: 0, to: pairs.count - 1, by: 2).compactMap { index in
                let start = Int(pairs[index])
                let end = Int(pairs[index + 1])
                return end > start ? NSRange(location: start, length: end - start) : nil
            }
        }
        return .init(matches: ranges(response.matchUtf16Ranges), active: ranges(response.activeUtf16Ranges))
    }

    private func applySearchResponse(_ response: EditorSearchResponseDto) {
        searchHighlights = Self.highlights(from: response)
        refreshPresentation()
        guard response.count > 0, response.activeStart >= 0 else { return }
        if response.tableIndex >= 0, let tableView = overlayLayer.tableView(at: Int(response.tableIndex)) {
            textView.scrollRectToVisible(tableView.frame.insetBy(dx: 0, dy: -40), animated: true)
        } else {
            scrollCharacterIntoView(Int(response.activeStart), animated: true)
        }
    }
}

// MARK: - Outline & attachments

extension NoteEditorViewController: NoteOutlineDelegate, NoteAttachmentsDelegate {
    func noteOutline(_ controller: NoteOutlineViewController, jumpTo entry: OutlineEntryDto) {
        controller.dismiss(animated: true)
        jump(toCharacter: Int(entry.contentStart))
    }

    func noteOutline(_ controller: NoteOutlineViewController, toggleCollapse entry: OutlineEntryDto) {
        guard let session else { return }
        let sel = textView.selectedRange
        if let result = (try? session.toggleHeadingCollapse(
            headingIndex: entry.headingIndex,
            selectionStart: Int32(sel.location),
            selectionEnd: Int32(NSMaxRange(sel))
        )) ?? nil, result.moveCursorTo >= 0 {
            isApplyingProgrammaticEdit = true
            textView.selectedRange = NSRange(location: min(Int(result.moveCursorTo), textStorage.length), length: 0)
            isApplyingProgrammaticEdit = false
        }
        refreshPresentation()
        controller.update(entries: (try? session.documentOutline()) ?? [])
    }

    func noteAttachments(_ controller: NoteAttachmentsViewController, jumpTo occurrence: AttachmentOccurrenceDto) {
        controller.dismiss(animated: true)
        jump(toCharacter: Int(occurrence.start), select: NSRange(location: Int(occurrence.start), length: max(0, Int(occurrence.end - occurrence.start))))
    }

    func noteAttachments(_ controller: NoteAttachmentsViewController, preview attachment: GroupedAttachmentDto) {
        guard let first = attachment.occurrences.first else { return }
        controller.dismiss(animated: true) { [weak self] in
            self?.openDocumentMedia(startingAt: first.start)
        }
    }
}
