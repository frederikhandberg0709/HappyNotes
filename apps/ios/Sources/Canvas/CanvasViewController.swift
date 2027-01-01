import ImageIO
import PhotosUI
import UIKit
import UniformTypeIdentifiers

@MainActor
protocol CanvasViewControllerDelegate: AnyObject {
    func canvasViewController(_ controller: CanvasViewController, didRequestOpenFileAt path: String, kind: EntryKindDto)
    func canvasViewController(_ controller: CanvasViewController, didRequestOpenFileInNewTabAt path: String, kind: EntryKindDto)
    func canvasViewController(_ controller: CanvasViewController, didSaveAsNewPath path: String)
    /// The canvas file went to the Trash; the host should close the canvas.
    func canvasViewControllerDidMoveToTrash(_ controller: CanvasViewController)
}

/// Holds the card views in world coordinates. It is 1×1 and transformed, so UIKit's default
/// hit-testing would drop every touch outside that single point; this one tests the cards
/// themselves, so their buttons, text editing, web views and resize handles get touches.
/// Touches on empty canvas fall through (`nil`) to the viewport and its gestures.
final class CanvasWorldView: UIView {
    /// The box around several selected objects, whose handles sit above every card.
    weak var groupSelectionView: CanvasGroupSelectionView?

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard isUserInteractionEnabled, !isHidden, alpha > 0.01 else { return nil }
        if let group = groupSelectionView,
           let handle = group.resizeHandle(at: group.convert(point, from: self))
        {
            return handle
        }
        let cards = subviews.reversed().compactMap { $0 as? CanvasCardView }
        // A selected card's resize handles sit on top, even where another card overlaps them.
        for card in cards {
            if let handle = card.resizeHandle(at: card.convert(point, from: self)) {
                return handle
            }
        }
        for card in cards where card.isUserInteractionEnabled && !card.isHidden {
            if let hit = card.hitTest(card.convert(point, from: self), with: event) {
                return hit
            }
        }
        return nil
    }
}

/// Subtle adaptive dot-grid backdrop for the infinite canvas viewport.
final class CanvasGridBackgroundView: UIView {
    var panOffset: CGPoint = .zero {
        didSet { setNeedsDisplay() }
    }

    var zoomScale: CGFloat = 1.0 {
        didSet { setNeedsDisplay() }
    }

    /// "Show Grid Dots" in Settings ▸ Canvas and the canvas menu.
    var showsDots = true {
        didSet {
            if showsDots != oldValue { setNeedsDisplay() }
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .systemBackground
        contentMode = .redraw
        isUserInteractionEnabled = false
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in
            self.setNeedsDisplay()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        UIColor.systemBackground.setFill()
        ctx.fill(rect)
        guard showsDots else { return }

        var step = 28.0 * zoomScale
        while step < 16 { step *= 2 }
        while step > 64 { step /= 2 }

        let dotRadius: CGFloat = max(0.75, min(1.5, 1.1 * sqrt(zoomScale)))
        let dotColor = UIColor.label.withAlphaComponent(traitCollection.userInterfaceStyle == .dark ? 0.14 : 0.12)
        ctx.setFillColor(dotColor.cgColor)

        let offsetX = panOffset.x.truncatingRemainder(dividingBy: step)
        let offsetY = panOffset.y.truncatingRemainder(dividingBy: step)
        var x = offsetX < 0 ? offsetX + step : offsetX
        while x <= rect.maxX {
            var y = offsetY < 0 ? offsetY + step : offsetY
            while y <= rect.maxY {
                ctx.fillEllipse(in: CGRect(x: x - dotRadius, y: y - dotRadius, width: dotRadius * 2, height: dotRadius * 2))
                y += step
            }
            x += step
        }
    }
}

/// Frame-rate-independent inertial deceleration tuned for calm, controlled canvas panning.
struct CanvasPanDeceleration {
    static let defaultRate: CGFloat = 0.992 // Faster, more controlled decay than UIScrollView.normal (0.998)
    static let launchDamping: CGFloat = 0.65
    static let minimumLaunchSpeed: CGFloat = 180.0
    static let stopSpeed: CGFloat = 18.0
    static let maxLaunchSpeed: CGFloat = 2800.0

    var velocity: CGPoint
    let rate: CGFloat

    init(velocity: CGPoint, rate: CGFloat = CanvasPanDeceleration.defaultRate) {
        let damped = CGPoint(x: velocity.x * Self.launchDamping, y: velocity.y * Self.launchDamping)
        let speed = hypot(damped.x, damped.y)
        if speed > Self.maxLaunchSpeed, speed > 0 {
            let scale = Self.maxLaunchSpeed / speed
            self.velocity = CGPoint(x: damped.x * scale, y: damped.y * scale)
        } else {
            self.velocity = damped
        }
        self.rate = rate
    }

    var isActive: Bool {
        hypot(velocity.x, velocity.y) >= Self.stopSpeed
    }

    /// Advances inertia by `dt` seconds and returns the exact analytical screen-space displacement.
    mutating func step(dt: TimeInterval) -> CGPoint {
        let clampedDt = max(0, min(dt, 1.0 / 30.0))
        guard clampedDt > 0, isActive else {
            velocity = .zero
            return .zero
        }
        let decay = pow(rate, CGFloat(clampedDt * 1000.0))
        let lnRatePerSec = log(rate) * 1000.0
        let factor = (decay - 1.0) / lnRatePerSec
        let displacement = CGPoint(x: velocity.x * factor, y: velocity.y * factor)
        velocity = CGPoint(x: velocity.x * decay, y: velocity.y * decay)
        if !isActive {
            velocity = .zero
        }
        return displacement
    }
}

/// Touch-first infinite canvas backed by `CanvasSession` in `notes-core`.
///
/// Renders cards in CoreAnimation world space with viewport culling, supports pan/pinch,
/// card drag + resize with Rust-powered snapping guides and haptics, marquee selection,
/// inline text editing, click-to-load `WKWebView` cards with PNG preview snapshots,
/// folder grouping, clipboard, media import, missing-asset relink, attachments panel,
/// undo/redo, and conflict-checked autosave.
@MainActor
final class CanvasViewController: UIViewController {
    private static let pasteboardType = "world.happydiamond.happynotes.canvas-cards"
    private static let minZoom: CGFloat = 0.12
    private static let maxZoom: CGFloat = 4.0
    private static let autosaveDelay: TimeInterval = 1.0

    let canvasPath: String
    let spaceRootPath: String?
    weak var delegate: CanvasViewControllerDelegate?

    private let store: NotesStore
    private var session: CanvasSession?
    private(set) var canvasState: CanvasStateDto?

    private let gridView = CanvasGridBackgroundView()
    /// Hosted as a non-scrolling `UIScrollView` so UIKit's native iOS 26/27
    /// `topEdgeEffect` (`.soft`) renders the system progressive header blur
    /// automatically behind the navigation bar title and controls.
    private let viewportContainer = UIScrollView()
    private let worldView = CanvasWorldView()
    /// The box and handles for resizing several selected objects together.
    private let groupSelectionView = CanvasGroupSelectionView()
    private let guideOverlay = CanvasGuideOverlayView()

    // Floating glass zoom pill
    private let toolbarBlur = UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterial))
    private let zoomButton = UIButton(type: .system)

    // Floating glass selection bar, shown in selection mode in place of the zoom pill
    private let selectionBar = UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterial))
    private let selectAllButton = UIButton(type: .system)
    private let selectionCountLabel = UILabel()
    private let selectionActionsButton = UIButton(type: .system)
    private let selectionDoneButton = UIButton(type: .system)

    // Viewport state
    private(set) var panOffset: CGPoint = CGPoint(x: 40, y: 80)
    private(set) var zoomScale: CGFloat = 1.0
    private var hasCenteredInitialViewport = false

    // Mounted card views (viewport-culled)
    private var cardViews: [String: CanvasCardView] = [:]
    /// Settings ▸ Canvas ▸ Corner Radius, kept in sync by the settings observer.
    private var cardCornerRadiusPercent: CGFloat = 5
    /// Each image or video card's media aspect, kept after its view is unmounted so cards
    /// off screen still count by their visible size (zoom to fit, marquee, guides).
    private var mediaAspects: [String: CGFloat] = [:]
    private(set) var selectedCardIDs: Set<String> = [] {
        didSet {
            guard oldValue != selectedCardIDs else { return }
            // Only a selected folder stays open, like desktop.
            if let openFolderID, !selectedCardIDs.contains(openFolderID) {
                self.openFolderID = nil
            }
            updateSelectionBar()
            updateGroupSelectionBox()
        }
    }
    /// The folder whose cards fan out above it.
    private var openFolderID: String? {
        didSet {
            guard oldValue != openFolderID else { return }
            updateVisibleCardViews()
        }
    }
    /// Cards on their way between the canvas and a folder, by ID: "entering", "waiting" to
    /// leave, or "leaving". Like desktop's `cardFlights`.
    private var flightPhases: [String: String] = [:]
    private var flightViews: [CanvasFolderFlightView] = []
    /// Folders that were ungrouped, kept until their cards have flown out.
    private var departingCardViews: [String: CanvasCardView] = [:]
    /// Holds the flying cards above every card, in world coordinates like `worldView`.
    private let flightLayerView = UIView()
    /// The folder that the cards being dragged would drop into.
    private var dropFolderID: String?
    /// Where cards that drop into a folder start their flight, when not at their saved place.
    private var pendingFlightHomes: [String: CGRect] = [:]
    /// A card dragged out of a folder is already in its place, so it doesn't fly.
    private var pendingDraggedOutID: String?
    /// Pans the canvas so an opened folder's cards show.
    private var folderRevealClock: CanvasFolderClock?
    /// Selection mode, entered with Select: tapping an object adds it to the selection or
    /// removes it, and tapping empty canvas leaves the mode, like Done. The selection bar at the
    /// bottom shows the count, Select All, the selection's actions and Done.
    private(set) var isSelectionMode = false
    private var excerptCache: [String: String] = [:]
    private var linkPreviewCache: [String: CachedLinkPreviewDto] = [:]
    private var webPreviewPathCache: [String: String] = [:]

    // Drag / resize / marquee gesture state
    private enum DragMode {
        case none
        case panning
        case movingCards(startFrames: [String: CGRect], anchorID: String, initialRect: CGRect)
        case resizingCard(cardID: String, corner: CanvasResizeCorner, initialRect: CGRect)
        case resizingGroup(corner: CanvasResizeCorner, start: [String: GroupResizeStart], groupRect: CGRect, minScale: CGFloat)
        case marquee(startPoint: CGPoint)
        case draggingFolderMember(folderID: String)
        case scrollingFolderFan(folderID: String)
    }

    private var dragMode: DragMode = .none
    private var lastPanTouchCount: Int = 0
    private var smoothedPanVelocity: CGPoint = .zero
    private var lastPanSampleTime: CFTimeInterval = 0
    private var panDeceleration: CanvasPanDeceleration?
    private var decelerationDisplayLink: CADisplayLink?
    private var lastDecelerationTimestamp: CFTimeInterval = 0
    private var previousPinchScale: CGFloat = 1.0
    private var isPinching = false
    private var didPinchDuringPanGesture = false
    private var pinchEndedAt: CFTimeInterval = 0
    private var lastSnappedX = false
    private var lastSnappedY = false
    /// Whether the current move or resize snaps and shows guidelines ("Show Object Guidelines").
    private var guidesActive = false
    private let snapHaptic = UIImpactFeedbackGenerator(style: .light)

    // Pending pickers
    private var relinkingCardID: String?
    private var pendingInsertWorldPoint: CGPoint?
    private weak var canvasPanGesture: UIPanGestureRecognizer?
    private weak var doubleTapGesture: UITapGestureRecognizer?
    /// The selection when the current pan's first finger landed. Only objects selected
    /// before the touch began can be dragged, so holding an unselected object (which
    /// selects it for its menu) and then dragging pans the canvas instead.
    private var selectionAtTouchDown: Set<String> = []
    /// Where the current pan's first finger landed, in viewport coordinates. The object to
    /// drag is the one under this point, not under the point where the drag is recognised.
    private var panTouchDownLocation: CGPoint?
    /// The on-screen-size stand-in lifted for an object's menu, kept so dismissal
    /// shrinks the same view back into place.
    private var cardMenuPreview: (cardID: String, view: UIView)?
    /// Whether an object's menu is up or on its way out. See `performAfterCardMenu`.
    private var cardMenuShowing = false
    private var afterCardMenu: (() -> Void)?
    /// The card whose media shows in the media viewer. Hidden on the canvas meanwhile, so
    /// its media is never in two places, like desktop's `inMediaViewer`.
    private var mediaViewerCardID: String? {
        didSet {
            guard oldValue != mediaViewerCardID else { return }
            if let oldValue {
                cardViews[oldValue]?.alpha = 1
            }
            if let mediaViewerCardID {
                cardViews[mediaViewerCardID]?.alpha = 0
            }
            applyMediaViewerFolderHiding()
        }
    }

    // Autosave & observers
    private var autosaveTimer: Timer?
    private var isSaving = false
    /// Set once the canvas is in the Trash, so leaving it doesn't save it back.
    private var isTrashed = false
    private var backgroundObserver: NSObjectProtocol?
    private var bookmarksObserver: NSObjectProtocol?
    private var settingsObserver: NSObjectProtocol?
    private var moreBarButtonItem: UIBarButtonItem?

    init(store: NotesStore, canvasPath: String, spaceRootPath: String? = nil) {
        self.store = store
        self.canvasPath = canvasPath
        self.spaceRootPath = spaceRootPath ?? store.bookmarkSpaceRoot(forPath: canvasPath)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    deinit {
        decelerationDisplayLink?.invalidate()
        autosaveTimer?.invalidate()
        if let backgroundObserver {
            NotificationCenter.default.removeObserver(backgroundObserver)
        }
        if let bookmarksObserver {
            store.notificationCenter.removeObserver(bookmarksObserver)
        }
        if let settingsObserver {
            store.notificationCenter.removeObserver(settingsObserver)
        }
        if let session {
            let store = self.store
            Task { @MainActor in
                store.closeCanvasSession(session)
            }
        }
    }

    // MARK: - Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        navigationItem.largeTitleDisplayMode = .never
        let url = URL(fileURLWithPath: canvasPath)
        let baseName = url.lastPathComponent.hasSuffix(".canvas.json")
            ? String(url.lastPathComponent.dropLast(".canvas.json".count))
            : url.deletingPathExtension().lastPathComponent
        navigationItem.title = baseName

        configureNavigationItems()
        configureCanvasHierarchy()
        configureFloatingToolbar()
        configureSelectionBar()
        configureGestures()
        observeLifecycle()

        Task { @MainActor [weak self] in
            await self?.loadCanvasSession()
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        updateRootTabBarVisibility(documentVisible: true, animated: animated)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        reopenMediaPickerIfLeftOpen()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stopPanDeceleration()
        endAnyActiveTextEditing()
        triggerAutosaveImmediately()
        updateRootTabBarVisibility(documentVisible: false, animated: animated)
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        syncScrollEdgeContainerGeometry()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        syncScrollEdgeContainerGeometry()

        if !hasCenteredInitialViewport, canvasState != nil, viewportContainer.bounds.width > 0 {
            hasCenteredInitialViewport = true
            zoomToFit(animated: false)
        } else {
            updateVisibleCardViews()
        }
    }

    /// Keeps the backing scroll view's `contentSize` taller than its bounds and
    /// `contentOffset` at `.zero` (past `-adjustedContentInset.top`) so UIKit's
    /// native iOS 26/27 `.soft` top scroll-edge blur stays active over the canvas.
    private func syncScrollEdgeContainerGeometry() {
        let topInset = max(viewportContainer.adjustedContentInset.top, view.safeAreaInsets.top, 100)
        let targetContentSize = CGSize(
            width: viewportContainer.bounds.width,
            height: viewportContainer.bounds.height + topInset + 1
        )
        if viewportContainer.contentSize != targetContentSize {
            viewportContainer.contentSize = targetContentSize
        }
        if viewportContainer.contentOffset != .zero {
            viewportContainer.contentOffset = .zero
        }
        gridView.frame = viewportContainer.bounds
        guideOverlay.frame = viewportContainer.bounds
    }

    // MARK: - Setup

    private func configureNavigationItems() {
        let more = UIBarButtonItem(
            image: UIImage(systemName: "ellipsis.circle"),
            menu: makeNavigationMenu()
        )
        more.accessibilityLabel = "Canvas options"
        moreBarButtonItem = more
        navigationItem.rightBarButtonItem = more

        setContentScrollView(viewportContainer, for: .top)
        if #available(iOS 26.0, *) {
            viewportContainer.topEdgeEffect.style = .soft
            viewportContainer.topEdgeEffect.isHidden = false
            viewportContainer.bottomEdgeEffect.isHidden = true
            viewportContainer.leftEdgeEffect.isHidden = true
            viewportContainer.rightEdgeEffect.isHidden = true
        } else {
            let blurred = UINavigationBarAppearance()
            blurred.configureWithTransparentBackground()
            blurred.backgroundEffect = UIBlurEffect(style: .systemUltraThinMaterial)
            navigationItem.standardAppearance = blurred
            navigationItem.scrollEdgeAppearance = blurred
            navigationItem.compactAppearance = blurred
        }
    }

    private func refreshNavigationMenu() {
        moreBarButtonItem?.menu = makeNavigationMenu()
    }

    private func makeUndoRedoActions() -> [UIMenuElement] {
        let canUndo = canvasState?.canUndo ?? false
        let canRedo = canvasState?.canRedo ?? false
        let undoAction = UIAction(
            title: "Undo",
            image: UIImage(systemName: "arrow.uturn.backward"),
            attributes: canUndo ? [] : .disabled
        ) { [weak self] _ in
            self?.performUndo()
        }
        let redoAction = UIAction(
            title: "Redo",
            image: UIImage(systemName: "arrow.uturn.forward"),
            attributes: canRedo ? [] : .disabled
        ) { [weak self] _ in
            self?.performRedo()
        }
        return [undoAction, redoAction]
    }

    /// Select (enter selection mode) and Select All, for the canvas and ⋯ menus.
    private func makeSelectActions() -> [UIMenuElement] {
        let hasObjects = !selectableCardIDs.isEmpty
        var actions: [UIMenuElement] = []
        if !isSelectionMode {
            actions.append(UIAction(
                title: "Select",
                image: UIImage(systemName: "checkmark.circle"),
                attributes: hasObjects ? [] : .disabled
            ) { [weak self] _ in
                self?.setSelectionMode(true)
            })
        }
        actions.append(UIAction(
            title: "Select All",
            image: UIImage(systemName: "checklist"),
            attributes: hasObjects ? [] : .disabled
        ) { [weak self] _ in
            self?.selectAllCards()
        })
        return actions
    }

    private func makeNavigationMenu() -> UIMenu {
        let bookmarked = store.isBookmarked(path: canvasPath)
        let bookmarkAction = UIAction(
            title: bookmarked ? "Remove Bookmark" : "Bookmark",
            image: UIImage(systemName: bookmarked ? "bookmark.slash" : "bookmark")
        ) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in
                try? await self.store.setBookmarked(!bookmarked, path: self.canvasPath)
                self.refreshNavigationMenu()
            }
        }

        let insertMenu = UIMenu(
            title: "Insert",
            image: UIImage(systemName: "plus"),
            children: makeAddCardMenu(at: nil).children
        )

        let attachmentsAction = UIAction(
            title: "Attachments",
            image: UIImage(systemName: "paperclip")
        ) { [weak self] _ in
            self?.presentAttachmentsPanel()
        }

        let pasteAction = UIAction(
            title: "Paste",
            image: UIImage(systemName: "doc.on.clipboard")
        ) { [weak self] _ in
            self?.pasteFromClipboard(at: nil)
        }

        let zoomFitAction = UIAction(
            title: "Zoom to Fit",
            image: UIImage(systemName: "arrow.up.left.and.arrow.down.right")
        ) { [weak self] _ in
            self?.zoomToFit(animated: true)
        }

        let guidelinesShown = store.settings().appearance.canvasObjectGuidelines
        let guidelinesAction = UIAction(
            title: "Show Object Guidelines",
            image: UIImage(systemName: "ruler"),
            state: guidelinesShown ? .on : .off
        ) { [weak self] _ in
            self?.setObjectGuidelinesShown(!guidelinesShown)
        }

        let gridDotsShown = store.settings().appearance.canvasGridDots
        let gridDotsAction = UIAction(
            title: "Show Grid Dots",
            image: UIImage(systemName: "circle.grid.3x3"),
            state: gridDotsShown ? .on : .off
        ) { [weak self] _ in
            self?.setGridDotsShown(!gridDotsShown)
        }

        let revealAction = FilesAppRevealer.makeAction(forPath: canvasPath)

        let saveAction = UIAction(
            title: "Save",
            image: UIImage(systemName: "square.and.arrow.down")
        ) { [weak self] _ in
            self?.triggerAutosaveImmediately()
        }

        let trashAction = UIAction(
            title: "Move to Trash",
            image: UIImage(systemName: "trash"),
            attributes: .destructive
        ) { [weak self] _ in
            self?.promptMoveToTrash()
        }

        return UIMenu(children: [
            UIMenu(options: .displayInline, children: [insertMenu, pasteAction]),
            UIMenu(options: .displayInline, children: makeSelectActions()),
            UIMenu(options: .displayInline, children: makeUndoRedoActions()),
            UIMenu(options: .displayInline, children: [attachmentsAction, zoomFitAction, guidelinesAction, gridDotsAction]),
            UIMenu(options: .displayInline, children: [bookmarkAction, revealAction, saveAction]),
            UIMenu(options: .displayInline, children: [trashAction]),
        ])
    }

    /// Moves the canvas file to the Trash after confirming (desktop's "Move to Trash").
    /// Pending changes are saved first so the trashed file holds them.
    func promptMoveToTrash() {
        MoveToTrashConfirmation.present(
            fileName: URL(fileURLWithPath: canvasPath).lastPathComponent,
            from: self
        ) { [weak self] in
            self?.moveToTrash()
        }
    }

    private func moveToTrash() {
        Task { @MainActor [weak self] in
            guard let self, !self.isTrashed else { return }
            self.endAnyActiveTextEditing()
            self.autosaveTimer?.invalidate()
            self.autosaveTimer = nil
            // Skip the save when the file changed on disk: its conflict prompt
            // would outlive the canvas.
            if let session = self.session,
               (try? self.store.canvasSessionDiskChanged(session, path: self.canvasPath)) != true
            {
                await self.saveIfNeeded()
            }
            self.isTrashed = true
            do {
                try await self.store.trashItem(path: self.canvasPath)
                self.delegate?.canvasViewControllerDidMoveToTrash(self)
            } catch {
                self.isTrashed = false
                self.showErrorAlert(title: "Unable to Move to Trash", message: error.localizedDescription)
            }
        }
    }

    /// Same setting as desktop's View ▸ Show Object Guidelines: snapping and alignment and
    /// spacing guidelines while moving or resizing objects.
    private func setObjectGuidelinesShown(_ shown: Bool) {
        do {
            try store.mutateSettings { $0.appearance.canvasObjectGuidelines = shown }
        } catch {
            showErrorAlert(title: "Could Not Save Setting", message: error.localizedDescription)
        }
        if !shown {
            endGuides()
        }
        refreshNavigationMenu()
    }

    private func applyCornerRadiusPercent(_ percent: CGFloat) {
        guard percent != cardCornerRadiusPercent else { return }
        cardCornerRadiusPercent = percent
        for view in cardViews.values {
            view.cornerRadiusPercent = percent
        }
    }

    /// Same setting as desktop's Canvas ▸ Show Grid Dots: the dot grid behind the objects.
    private func setGridDotsShown(_ shown: Bool) {
        do {
            try store.mutateSettings { $0.appearance.canvasGridDots = shown }
        } catch {
            showErrorAlert(title: "Could Not Save Setting", message: error.localizedDescription)
        }
        gridView.showsDots = store.settings().appearance.canvasGridDots
        refreshNavigationMenu()
    }

    private func configureCanvasHierarchy() {
        viewportContainer.translatesAutoresizingMaskIntoConstraints = false
        viewportContainer.isScrollEnabled = false
        viewportContainer.bounces = false
        viewportContainer.showsVerticalScrollIndicator = false
        viewportContainer.showsHorizontalScrollIndicator = false
        viewportContainer.contentInsetAdjustmentBehavior = .always
        viewportContainer.clipsToBounds = true
        // Scrolling is ours, so don't hold touches back from text and buttons inside cards.
        viewportContainer.delaysContentTouches = false
        viewportContainer.backgroundColor = .systemBackground
        view.addSubview(viewportContainer)

        gridView.frame = viewportContainer.bounds
        gridView.showsDots = store.settings().appearance.canvasGridDots
        cardCornerRadiusPercent = CGFloat(store.settings().appearance.canvasCornerRadius)
        viewportContainer.addSubview(gridView)

        worldView.layer.anchorPoint = .zero
        worldView.frame = CGRect(x: 0, y: 0, width: 1, height: 1)
        worldView.clipsToBounds = false
        viewportContainer.addSubview(worldView)

        groupSelectionView.isHidden = true
        groupSelectionView.onDragHandle = { [weak self] corner, gesture in
            self?.handleGroupResize(corner: corner, gesture: gesture)
        }
        worldView.addSubview(groupSelectionView)
        worldView.groupSelectionView = groupSelectionView

        flightLayerView.layer.anchorPoint = .zero
        flightLayerView.frame = CGRect(x: 0, y: 0, width: 1, height: 1)
        flightLayerView.clipsToBounds = false
        flightLayerView.isUserInteractionEnabled = false
        viewportContainer.addSubview(flightLayerView)

        guideOverlay.frame = viewportContainer.bounds
        viewportContainer.addSubview(guideOverlay)

        NSLayoutConstraint.activate([
            viewportContainer.topAnchor.constraint(equalTo: view.topAnchor),
            viewportContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            viewportContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            viewportContainer.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        let bgContextMenu = UIContextMenuInteraction(delegate: self)
        viewportContainer.addInteraction(bgContextMenu)
        viewportContainer.addInteraction(UIDropInteraction(delegate: self))
    }

    private func configureFloatingToolbar() {
        toolbarBlur.translatesAutoresizingMaskIntoConstraints = false
        toolbarBlur.layer.cornerRadius = 20
        toolbarBlur.layer.cornerCurve = .continuous
        toolbarBlur.clipsToBounds = true
        toolbarBlur.layer.borderWidth = 1.0 / UIScreen.main.scale
        toolbarBlur.layer.borderColor = UIColor.separator.resolvedColor(with: traitCollection).cgColor

        var zoomConfig = UIButton.Configuration.plain()
        zoomConfig.title = "100%"
        zoomConfig.buttonSize = .small
        zoomConfig.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 14, bottom: 6, trailing: 14)
        zoomButton.configuration = zoomConfig
        zoomButton.translatesAutoresizingMaskIntoConstraints = false
        zoomButton.accessibilityLabel = "Reset Zoom"
        zoomButton.addAction(UIAction { [weak self] _ in self?.toggleZoomFitOrReset() }, for: .touchUpInside)

        toolbarBlur.contentView.addSubview(zoomButton)
        view.addSubview(toolbarBlur)

        NSLayoutConstraint.activate([
            zoomButton.topAnchor.constraint(equalTo: toolbarBlur.contentView.topAnchor),
            zoomButton.leadingAnchor.constraint(equalTo: toolbarBlur.contentView.leadingAnchor),
            zoomButton.trailingAnchor.constraint(equalTo: toolbarBlur.contentView.trailingAnchor),
            zoomButton.bottomAnchor.constraint(equalTo: toolbarBlur.contentView.bottomAnchor),

            toolbarBlur.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            toolbarBlur.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -16),
            toolbarBlur.heightAnchor.constraint(equalToConstant: 40),
        ])

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in
            self.toolbarBlur.layer.borderColor = UIColor.separator.resolvedColor(with: self.traitCollection).cgColor
        }
    }

    private func configureSelectionBar() {
        selectionBar.translatesAutoresizingMaskIntoConstraints = false
        selectionBar.layer.cornerRadius = 22
        selectionBar.layer.cornerCurve = .continuous
        selectionBar.clipsToBounds = true
        selectionBar.layer.borderWidth = 1.0 / UIScreen.main.scale
        selectionBar.layer.borderColor = UIColor.separator.resolvedColor(with: traitCollection).cgColor
        selectionBar.isHidden = true
        selectionBar.alpha = 0

        var selectAllConfig = UIButton.Configuration.plain()
        selectAllConfig.title = "Select All"
        selectAllConfig.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 14, bottom: 6, trailing: 6)
        selectAllButton.configuration = selectAllConfig
        selectAllButton.addAction(UIAction { [weak self] _ in self?.toggleSelectAll() }, for: .touchUpInside)

        selectionCountLabel.font = .preferredFont(forTextStyle: .subheadline)
        selectionCountLabel.adjustsFontForContentSizeCategory = true
        selectionCountLabel.textColor = .secondaryLabel
        selectionCountLabel.textAlignment = .center
        selectionCountLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        var actionsConfig = UIButton.Configuration.plain()
        actionsConfig.image = UIImage(systemName: "ellipsis.circle")
        actionsConfig.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 8, bottom: 6, trailing: 8)
        selectionActionsButton.configuration = actionsConfig
        selectionActionsButton.showsMenuAsPrimaryAction = true
        selectionActionsButton.accessibilityLabel = "Selection actions"

        var doneConfig = UIButton.Configuration.plain()
        doneConfig.title = "Done"
        doneConfig.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var attributes = attributes
            attributes.font = UIFont.systemFont(ofSize: UIFont.preferredFont(forTextStyle: .body).pointSize, weight: .semibold)
            return attributes
        }
        doneConfig.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 6, bottom: 6, trailing: 14)
        selectionDoneButton.configuration = doneConfig
        selectionDoneButton.addAction(UIAction { [weak self] _ in self?.setSelectionMode(false) }, for: .touchUpInside)

        let stack = UIStackView(arrangedSubviews: [
            selectAllButton, selectionCountLabel, selectionActionsButton, selectionDoneButton,
        ])
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 4
        stack.setCustomSpacing(12, after: selectAllButton)
        stack.setCustomSpacing(12, after: selectionCountLabel)
        stack.translatesAutoresizingMaskIntoConstraints = false
        selectionBar.contentView.addSubview(stack)
        view.addSubview(selectionBar)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: selectionBar.contentView.topAnchor),
            stack.leadingAnchor.constraint(equalTo: selectionBar.contentView.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: selectionBar.contentView.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: selectionBar.contentView.bottomAnchor),

            selectionBar.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            selectionBar.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -16),
            selectionBar.leadingAnchor.constraint(greaterThanOrEqualTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16),
            selectionBar.heightAnchor.constraint(equalToConstant: 44),
        ])

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in
            self.selectionBar.layer.borderColor = UIColor.separator.resolvedColor(with: self.traitCollection).cgColor
        }
        updateSelectionBar()
    }

    // MARK: - Selection Mode

    /// Enters or leaves selection mode. Entering keeps the current selection (the pressed
    /// object, when entered from its menu); leaving with Done clears it, like Photos and Files.
    func setSelectionMode(_ enabled: Bool) {
        guard enabled != isSelectionMode else { return }
        isSelectionMode = enabled
        endAnyActiveTextEditing()
        // Double-tapping opens or edits an object, and on empty canvas inserts a text card;
        // in selection mode every tap only selects, and without waiting for a second tap.
        doubleTapGesture?.isEnabled = !enabled
        if !enabled {
            selectedCardIDs.removeAll()
            updateVisibleCardViews()
        }
        updateSelectionBar()
        refreshNavigationMenu()

        let showing = enabled ? selectionBar : toolbarBlur
        let hiding = enabled ? toolbarBlur : selectionBar
        showing.isHidden = false
        showing.transform = CGAffineTransform(translationX: 0, y: 12).scaledBy(x: 0.96, y: 0.96)
        UIView.animate(withDuration: 0.25, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) {
            showing.alpha = 1
            showing.transform = .identity
            hiding.alpha = 0
            hiding.transform = CGAffineTransform(translationX: 0, y: 12).scaledBy(x: 0.96, y: 0.96)
        } completion: { _ in
            guard self.isSelectionMode == enabled else { return }
            hiding.isHidden = true
            hiding.transform = .identity
        }
        UIAccessibility.post(notification: .screenChanged, argument: enabled ? selectionBar : nil)
    }

    /// The top-level objects, the ones Select All selects.
    private var selectableCardIDs: Set<String> {
        Set(canvasState?.cards.filter { $0.folderId == nil }.map(\.id) ?? [])
    }

    private func toggleSelectAll() {
        let all = selectableCardIDs
        selectedCardIDs = (!all.isEmpty && all.isSubset(of: selectedCardIDs)) ? [] : all
        updateVisibleCardViews()
    }

    /// Selects every top-level object. From a menu this enters selection mode, so taps can
    /// then drop objects; ⌘A on a keyboard just selects, like desktop.
    private func selectAllCards(entersSelectionMode: Bool = true) {
        if entersSelectionMode, !isSelectionMode {
            setSelectionMode(true)
        }
        selectedCardIDs = selectableCardIDs
        updateVisibleCardViews()
    }

    private func updateSelectionBar() {
        guard isViewLoaded, isSelectionMode else { return }
        let count = selectedCardIDs.count
        selectionCountLabel.text = count == 0
            ? "Select Objects"
            : (count == 1 ? "1 Selected" : "\(count) Selected")

        let all = selectableCardIDs
        var selectAllConfig = selectAllButton.configuration ?? .plain()
        selectAllConfig.title = (!all.isEmpty && all.isSubset(of: selectedCardIDs)) ? "Deselect All" : "Select All"
        selectAllButton.configuration = selectAllConfig
        selectAllButton.isEnabled = !all.isEmpty

        selectionActionsButton.isEnabled = count > 0
        selectionActionsButton.menu = count > 0 ? makeSelectionActionsMenu() : nil
    }

    /// The selection bar's menu: what the object menu offers for several objects at once.
    private func makeSelectionActionsMenu() -> UIMenu {
        let ids = Array(selectedCardIDs)
        let selectedCards = canvasState?.cards.filter { selectedCardIDs.contains($0.id) } ?? []

        let clipboard = UIMenu(options: .displayInline, preferredElementSize: .medium, children: [
            UIAction(title: "Cut", image: UIImage(systemName: "scissors")) { [weak self] _ in
                self?.cutCardsToClipboard(ids)
            },
            UIAction(title: "Copy", image: UIImage(systemName: "doc.on.doc")) { [weak self] _ in
                self?.copyCardsToClipboard(ids)
            },
        ])

        var organize: [UIMenuElement] = []
        if !(selectedCards.count == 1 && selectedCards[0].kind == "folder") {
            organize.append(UIAction(title: "Group into Folder", image: UIImage(systemName: "folder.badge.plus")) { [weak self] _ in
                self?.groupSelectedCards()
            })
        }
        if selectedCards.contains(where: { $0.kind == "folder" }) {
            organize.append(UIAction(title: "Ungroup", image: UIImage(systemName: "folder.badge.minus")) { [weak self] _ in
                self?.ungroupCards(ids)
            })
        }

        let delete = UIAction(title: "Delete", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
            self?.removeSelectedCards(ids)
        }

        let title = ids.count == 1 ? "1 object" : "\(ids.count) objects"
        return UIMenu(title: title, children: [
            clipboard,
            UIMenu(options: .displayInline, children: organize),
            UIMenu(options: .displayInline, children: [delete]),
        ])
    }

    private func configureGestures() {
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handleCanvasPan(_:)))
        canvasPanGesture = pan
        pan.minimumNumberOfTouches = 1
        pan.maximumNumberOfTouches = 2
        pan.allowedScrollTypesMask = .continuous
        pan.delegate = self
        viewportContainer.addGestureRecognizer(pan)

        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
        pinch.delegate = self
        viewportContainer.addGestureRecognizer(pinch)

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        tap.delegate = self
        viewportContainer.addGestureRecognizer(tap)

        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        doubleTap.delegate = self
        doubleTapGesture = doubleTap
        viewportContainer.addGestureRecognizer(doubleTap)
        tap.require(toFail: doubleTap)

        let marquee = UILongPressGestureRecognizer(target: self, action: #selector(handleMarqueeLongPress(_:)))
        marquee.minimumPressDuration = 0.35
        marquee.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]
        marquee.delegate = self
        viewportContainer.addGestureRecognizer(marquee)
    }

    private func observeLifecycle() {
        backgroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.triggerAutosaveImmediately()
            }
        }
        bookmarksObserver = store.notificationCenter.addObserver(
            forName: NotesStore.bookmarksDidChangeNotification,
            object: store,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshNavigationMenu()
            }
        }
        settingsObserver = store.notificationCenter.addObserver(
            forName: NotesStore.settingsDidChangeNotification,
            object: store,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let appearance = self.store.settings().appearance
                self.gridView.showsDots = appearance.canvasGridDots
                self.applyCornerRadiusPercent(CGFloat(appearance.canvasCornerRadius))
                self.refreshNavigationMenu()
            }
        }
    }

    // MARK: - Session Loading & Synchronization

    func loadCanvasSession() async {
        do {
            let opened = try await store.openCanvasSession(path: canvasPath)
            if let previous = session {
                store.closeCanvasSession(previous)
            }
            session = opened
            refreshStateFromSession()
            if viewIfLoaded?.window != nil {
                reopenMediaPickerIfLeftOpen()
            }
            if !hasCenteredInitialViewport, viewportContainer.bounds.width > 0 {
                hasCenteredInitialViewport = true
                zoomToFit(animated: false)
            }
        } catch {
            showErrorAlert(title: "Could Not Open Canvas", message: error.localizedDescription)
        }
    }

    func refreshStateFromSession() {
        guard let session else { return }
        do {
            let state = try session.state()
            // Cards that moved between the canvas and a folder fly there, like desktop.
            let flights = canvasState.map { planFolderFlights(from: $0, to: state) } ?? []
            if !flights.isEmpty {
                finishFolderFlights()
            }
            canvasState = state
            refreshNavigationMenu()
            let validIDs = Set(state.cards.map(\.id))
            selectedCardIDs = selectedCardIDs.intersection(validIDs)
            if let openFolderID, !validIDs.contains(openFolderID) {
                self.openFolderID = nil
            }
            for flight in flights {
                flightPhases[flight.card.id] = flight.phase
            }
            let departing = Set(flights.filter(\.folderLeaves).map(\.folderID))
            syncCardViews(for: state, keeping: departing)
            applyWorldTransform()
            startFolderFlights(flights)
        } catch {
            showErrorAlert(title: "Canvas Error", message: error.localizedDescription)
        }
    }

    /// Drops the views of cards that are gone. The folders in `departing` stay until their
    /// cards have flown out of them.
    private func syncCardViews(for state: CanvasStateDto, keeping departing: Set<String> = []) {
        let validIDs = Set(state.cards.map(\.id))
        for (id, view) in cardViews where !validIDs.contains(id) {
            if departing.contains(id) {
                view.isUserInteractionEnabled = false
                departingCardViews[id] = view
            } else {
                view.removeFromSuperview()
            }
            cardViews.removeValue(forKey: id)
        }
        updateVisibleCardViews()
    }

    /// Each folder's cards, from back to front like desktop's folder contents.
    private func folderMembers(in state: CanvasStateDto) -> [String: [CanvasCardDto]] {
        var members: [String: [(offset: Int, card: CanvasCardDto)]] = [:]
        for (offset, card) in state.cards.enumerated() {
            if let folderID = card.folderId {
                members[folderID, default: []].append((offset, card))
            }
        }
        return members.mapValues { cards in
            cards.sorted { ($0.card.zIndex, $0.offset) < ($1.card.zIndex, $1.offset) }.map(\.card)
        }
    }

    private func folderMember(_ card: CanvasCardDto) -> CanvasFolderView.Member {
        CanvasFolderView.Member(card: card, excerpt: excerptForCard(card), linkPreview: linkPreviewCache[card.id])
    }

    /// Passes the folder's state to its view.
    private func configureFolder(_ view: CanvasCardView, card: CanvasCardDto, members: [CanvasCardDto]) {
        guard let folder = view.folderView else { return }
        folder.flights = flightPhases
        folder.configure(
            title: card.title?.isEmpty == false ? card.title! : "Folder",
            members: members.map(folderMember)
        )
        folder.isOpen = openFolderID == card.id
        folder.isDropTarget = dropFolderID == card.id
        folder.onExpandedChange = { [weak self] in
            self?.updateVisibleCardViews()
        }
    }

    private func updateVisibleCardViews() {
        guard let state = canvasState else { return }
        let visibleWorld = visibleWorldRect().insetBy(dx: -320 / max(zoomScale, 0.2), dy: -320 / max(zoomScale, 0.2))

        let membersByFolder = folderMembers(in: state)

        // Top-level cards (cards inside a folder stay collapsed inside the folder until opened/ungrouped).
        let topLevel = state.cards
            .filter { $0.folderId == nil }
            .sorted { $0.zIndex < $1.zIndex }

        var keepMounted: Set<String> = []
        for card in topLevel {
            let cardRect = CGRect(
                x: card.position.x,
                y: card.position.y,
                width: card.size.width,
                height: card.size.height
            )
            let isSelected = selectedCardIDs.contains(card.id)
            let isActiveWeb = cardViews[card.id]?.isWebActive == true
            let isEditing = cardViews[card.id]?.isEditingText == true
            // An open folder's cards reach far above it.
            let isOpenFolder = card.id == openFolderID
            guard visibleWorld.intersects(cardRect) || isSelected || isActiveWeb || isEditing || isOpenFolder else {
                continue
            }
            keepMounted.insert(card.id)

            let excerpt = excerptForCard(card)
            let webPreviewPath = webPreviewPathForCard(card)

            let view: CanvasCardView
            if let existing = cardViews[card.id] {
                view = existing
                worldView.bringSubviewToFront(existing)
            } else {
                view = CanvasCardView(card: card)
                view.delegate = self
                if card.id == mediaViewerCardID {
                    view.alpha = 0
                }
                mediaAspects[card.id] = view.mediaAspect ?? mediaAspects[card.id]
                worldView.addSubview(view)
                cardViews[card.id] = view
            }
            view.update(
                card: card,
                excerpt: excerpt,
                linkPreview: linkPreviewCache[card.id],
                webPreviewPath: webPreviewPath
            )
            view.isSelectedCard = isSelected
            // An open folder's cards cover its corners.
            view.showsResizeHandles = selectedCardIDs.count == 1 && !isOpenFolder
            view.canvasZoom = zoomScale
            view.cornerRadiusPercent = cardCornerRadiusPercent
            // A card that flies to or from a folder shows in its flight instead.
            view.isHidden = flightPhases[card.id] != nil
            if card.kind == "folder" {
                configureFolder(view, card: card, members: membersByFolder[card.id] ?? [])
            }
        }

        for (id, view) in cardViews where !keepMounted.contains(id) {
            view.removeFromSuperview()
            cardViews.removeValue(forKey: id)
        }
        // An open folder covers the cards around it until every card is back inside.
        for view in cardViews.values where view.folderView?.isExpanded == true {
            worldView.bringSubviewToFront(view)
        }
        for view in departingCardViews.values {
            view.folderView?.flights = flightPhases
            view.canvasZoom = zoomScale
        }
        updateGroupSelectionBox()
    }

    /// Fits the group box around the selection when several objects are selected, above every
    /// card. Hidden for a single object (which has its own handles), while an open folder's
    /// cards fan out over the selection, or while a selected object flies to or from a folder.
    private func updateGroupSelectionBox() {
        guard isViewLoaded else { return }
        let views = selectedCardIDs.compactMap { cardViews[$0] }
        let shows = selectedCardIDs.count > 1
            && views.count == selectedCardIDs.count
            && !(openFolderID.map(selectedCardIDs.contains) ?? false)
            && !selectedCardIDs.contains(where: { flightPhases[$0] != nil })
        guard shows else {
            groupSelectionView.isHidden = true
            return
        }
        groupSelectionView.canvasZoom = zoomScale
        groupSelectionView.selectionRect = views
            .map { $0.visibleFrame(for: $0.frame) }
            .reduce(CGRect.null) { $0.union($1) }
        groupSelectionView.isHidden = false
        worldView.bringSubviewToFront(groupSelectionView)
    }

    private func excerptForCard(_ card: CanvasCardDto) -> String? {
        guard (card.kind == "markdown" || card.kind == "note"),
              let ref = card.relativePath,
              let session
        else {
            return nil
        }
        if let cached = excerptCache[ref] {
            return cached
        }
        let loaded: String? = (try? store.bookmarkManager.withAccess(toPath: canvasPath) {
            try session.noteExcerpt(reference: ref)
        }) ?? nil
        if let loaded {
            excerptCache[ref] = loaded
            return loaded
        }
        return nil
    }

    private func webPreviewPathForCard(_ card: CanvasCardDto) -> String? {
        guard card.kind == "web", let session else { return nil }
        if let cached = webPreviewPathCache[card.id] {
            return cached
        }
        let loaded: String? = (try? store.bookmarkManager.withAccess(toPath: canvasPath) {
            try session.webPreviewPath(cardId: card.id)
        }) ?? nil
        if let loaded {
            webPreviewPathCache[card.id] = loaded
            return loaded
        }
        return nil
    }

    // MARK: - Coordinate Conversion & Viewport

    func screenToWorld(_ point: CGPoint) -> CGPoint {
        CGPoint(
            x: (point.x - panOffset.x) / zoomScale,
            y: (point.y - panOffset.y) / zoomScale
        )
    }

    func worldToScreen(_ point: CGPoint) -> CGPoint {
        CGPoint(
            x: point.x * zoomScale + panOffset.x,
            y: point.y * zoomScale + panOffset.y
        )
    }

    func visibleWorldRect() -> CGRect {
        let bounds = viewportContainer.bounds
        let origin = screenToWorld(bounds.origin)
        return CGRect(
            x: origin.x,
            y: origin.y,
            width: bounds.width / max(zoomScale, 0.01),
            height: bounds.height / max(zoomScale, 0.01)
        )
    }

    private func applyWorldTransform() {
        worldView.transform = CGAffineTransform(translationX: panOffset.x, y: panOffset.y)
            .scaledBy(x: zoomScale, y: zoomScale)
        flightLayerView.transform = worldView.transform
        gridView.panOffset = panOffset
        gridView.zoomScale = zoomScale
        guideOverlay.panOffset = panOffset
        guideOverlay.zoomScale = zoomScale

        var config = zoomButton.configuration ?? .plain()
        config.title = "\(Int(round(zoomScale * 100)))%"
        zoomButton.configuration = config

        updateVisibleCardViews()
    }

    func zoomToFit(animated: Bool) {
        stopPanDeceleration()
        guard let state = canvasState else { return }
        let topLevel = state.cards.filter { $0.folderId == nil }
        let bounds = viewportContainer.bounds
        guard bounds.width > 0, bounds.height > 0 else { return }

        let targetOffset: CGPoint
        let targetScale: CGFloat

        if topLevel.isEmpty {
            targetScale = 1.0
            targetOffset = CGPoint(x: bounds.midX, y: bounds.midY)
        } else {
            var union = CGRect.null
            for card in topLevel {
                union = union.union(cardVisibleRect(card))
            }
            let insetBounds = bounds.inset(by: UIEdgeInsets(
                top: view.safeAreaInsets.top + 36,
                left: 36,
                bottom: view.safeAreaInsets.bottom + 84,
                right: 36
            ))
            let sx = insetBounds.width / max(union.width, 1)
            let sy = insetBounds.height / max(union.height, 1)
            targetScale = max(Self.minZoom, min(1.0, min(sx, sy)))
            targetOffset = CGPoint(
                x: insetBounds.midX - union.midX * targetScale,
                y: insetBounds.midY - union.midY * targetScale
            )
        }

        let apply = {
            self.zoomScale = targetScale
            self.panOffset = targetOffset
            self.applyWorldTransform()
        }
        if animated {
            UIView.animate(withDuration: 0.25, delay: 0, options: [.curveEaseOut], animations: apply)
        } else {
            apply()
        }
    }

    private func toggleZoomFitOrReset() {
        stopPanDeceleration()
        if abs(zoomScale - 1.0) < 0.05 {
            zoomToFit(animated: true)
        } else {
            let center = CGPoint(x: viewportContainer.bounds.midX, y: viewportContainer.bounds.midY)
            let worldCenter = screenToWorld(center)
            UIView.animate(withDuration: 0.22) {
                self.zoomScale = 1.0
                self.panOffset = CGPoint(x: center.x - worldCenter.x, y: center.y - worldCenter.y)
                self.applyWorldTransform()
            }
        }
    }

    // MARK: - Gestures

    /// The card view that `view` belongs to, if it is part of one.
    private func cardView(containing view: UIView) -> CanvasCardView? {
        var current: UIView? = view
        while let candidate = current, candidate !== worldView {
            if let card = candidate as? CanvasCardView {
                return card
            }
            current = candidate.superview
        }
        return nil
    }

    private func hitCardView(at screenPoint: CGPoint) -> CanvasCardView? {
        let worldPoint = screenToWorld(screenPoint)
        guard let state = canvasState else { return nil }
        let topLevel = state.cards
            .filter { $0.folderId == nil }
            .sorted { $0.zIndex > $1.zIndex }
        for card in topLevel {
            if cardVisibleRect(card).contains(worldPoint) {
                return cardViews[card.id]
            }
        }
        return nil
    }

    @objc private func handleTap(_ gesture: UITapGestureRecognizer) {
        let loc = gesture.location(in: viewportContainer)
        endAnyActiveTextEditing()
        // In selection mode, or with Shift or Command held (iPad keyboard), a tap adds the
        // object to the selection or removes it. In selection mode, a tap on empty canvas acts
        // like Done; outside it, a Shift- or Command-tap there keeps the selection.
        let toggles = isSelectionMode || !gesture.modifierFlags.isDisjoint(with: [.shift, .command])
        if !toggles, let member = folderMemberHit(at: loc) {
            activateFolderMember(member.card)
            return
        }
        if let hit = hitCardView(at: loc) {
            let id = hit.card.id
            if !toggles, hit.card.kind == "folder", isOnFolderBody(hit, at: loc) {
                // A tap opens the folder, like desktop's click. A tap on an open folder closes it.
                if openFolderID == id {
                    selectedCardIDs.removeAll()
                } else {
                    toggleFolder(id)
                }
            } else if !toggles {
                selectedCardIDs = [id]
            } else if selectedCardIDs.contains(id) {
                selectedCardIDs.remove(id)
            } else {
                selectedCardIDs.insert(id)
            }
            if toggles {
                UISelectionFeedbackGenerator().selectionChanged()
            }
        } else if isSelectionMode {
            setSelectionMode(false)
        } else if !toggles {
            selectedCardIDs.removeAll()
        }
        updateVisibleCardViews()
    }

    @objc private func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
        let loc = gesture.location(in: viewportContainer)
        if !isSelectionMode, let member = folderMemberHit(at: loc) {
            activateFolderMember(member.card)
            return
        }
        guard let hit = hitCardView(at: loc) else {
            // Double-tap empty space inserts a new text card at that spot.
            let worldPt = screenToWorld(loc)
            insertCard(.text(text: ""), at: worldPt, startEditing: true)
            return
        }
        if hit.card.kind == "folder" {
            // Like desktop: a double tap on the name renames the folder; on the folder it opens it once.
            if !isOnFolderBody(hit, at: loc) {
                selectedCardIDs = [hit.card.id]
                updateVisibleCardViews()
                promptRenameCard(hit.card)
            } else if openFolderID == hit.card.id {
                selectedCardIDs.removeAll()
                updateVisibleCardViews()
            } else {
                toggleFolder(hit.card.id)
            }
            return
        }
        selectedCardIDs = [hit.card.id]
        updateVisibleCardViews()

        switch hit.card.kind {
        case "text":
            hit.beginInlineTextEditing()
        case "markdown", "note":
            openCardTarget(hit.card)
        case "image", "video":
            openMediaViewer(for: hit.card)
        case "link":
            if let raw = hit.card.url, let url = URL(string: raw) {
                UIApplication.shared.open(url)
            }
        case "web":
            hit.activateWebView()
        default:
            break
        }
    }

    @objc private func handleCanvasPan(_ gesture: UIPanGestureRecognizer) {
        let loc = gesture.location(in: viewportContainer)
        let translation = gesture.translation(in: viewportContainer)
        let now = CACurrentMediaTime()

        switch gesture.state {
        case .began:
            stopPanDeceleration()
            endAnyActiveTextEditing()
            didPinchDuringPanGesture = isPinching || (now - pinchEndedAt < 0.15)
            // A card in an open folder's fan is dragged out of it; a scroll over the fan moves
            // its cards along.
            let folderStart = gesture.numberOfTouches == 0 ? loc : (panTouchDownLocation ?? loc)
            if !didPinchDuringPanGesture, gesture.numberOfTouches <= 1,
               let folderMode = folderPanMode(for: gesture, at: folderStart)
            {
                dragMode = folderMode
            // On mobile, an object must already be selected before dragging moves it;
            // dragging anywhere else (including unselected objects) pans the canvas.
            } else if gesture.numberOfTouches == 1,
               !gesture.modifierFlags.contains(.alternate),
               !didPinchDuringPanGesture,
               let hit = hitCardView(at: panTouchDownLocation ?? loc),
               !hit.isWebActive,
               selectedCardIDs.contains(hit.card.id),
               selectionAtTouchDown.contains(hit.card.id)
            {
                var frames: [String: CGRect] = [:]
                for id in selectedCardIDs {
                    if let view = cardViews[id] {
                        frames[id] = view.frame
                    }
                }
                if let initialRect = frames[hit.card.id] {
                    beginGuides(excluding: selectedCardIDs)
                    lastSnappedX = false
                    lastSnappedY = false
                    dragMode = .movingCards(startFrames: frames, anchorID: hit.card.id, initialRect: initialRect)
                } else {
                    dragMode = .panning
                    lastPanTouchCount = gesture.numberOfTouches
                    smoothedPanVelocity = .zero
                    lastPanSampleTime = now
                    gesture.setTranslation(.zero, in: viewportContainer)
                }
            } else {
                dragMode = .panning
                lastPanTouchCount = gesture.numberOfTouches
                smoothedPanVelocity = .zero
                lastPanSampleTime = now
                gesture.setTranslation(.zero, in: viewportContainer)
            }

        case .changed:
            switch dragMode {
            case .panning:
                gesture.setTranslation(.zero, in: viewportContainer)
                let touchCount = gesture.numberOfTouches
                if isPinching {
                    didPinchDuringPanGesture = true
                    smoothedPanVelocity = .zero
                    lastPanTouchCount = touchCount
                    lastPanSampleTime = now
                    return
                }
                if didPinchDuringPanGesture {
                    // After a two-finger pinch, ignore trailing 1-finger movement as fingers lift
                    // so zooming does not accidentally pan the canvas at gesture end.
                    smoothedPanVelocity = .zero
                    lastPanTouchCount = touchCount
                    lastPanSampleTime = now
                    return
                }
                if touchCount != lastPanTouchCount {
                    lastPanTouchCount = touchCount
                    lastPanSampleTime = now
                    return
                }
                panOffset = CGPoint(
                    x: panOffset.x + translation.x,
                    y: panOffset.y + translation.y
                )
                let dt = now - lastPanSampleTime
                if dt > 0.001, dt < 0.1 {
                    let instant = CGPoint(x: translation.x / CGFloat(dt), y: translation.y / CGFloat(dt))
                    if smoothedPanVelocity == .zero {
                        smoothedPanVelocity = instant
                    } else {
                        smoothedPanVelocity = CGPoint(
                            x: smoothedPanVelocity.x * 0.45 + instant.x * 0.55,
                            y: smoothedPanVelocity.y * 0.45 + instant.y * 0.55
                        )
                    }
                }
                lastPanSampleTime = now
                applyWorldTransform()

            case .movingCards(let startFrames, let anchorID, let initialRect):
                let rawDx = translation.x / zoomScale
                let rawDy = translation.y / zoomScale
                // Snap what shows of the card, not its stored frame.
                let initialVisible = cardViews[anchorID]?.visibleFrame(for: initialRect) ?? initialRect
                let candidate = GuideRectDto(
                    x: Double(initialVisible.minX + rawDx),
                    y: Double(initialVisible.minY + rawDy),
                    width: Double(initialVisible.width),
                    height: Double(initialVisible.height)
                )
                if guidesActive, let session, let snapped = try? session.snapMove(rect: candidate, threshold: snapThreshold) {
                    applySnapFeedback(snapped)

                    let dx = CGFloat(snapped.x) - initialVisible.minX
                    let dy = CGFloat(snapped.y) - initialVisible.minY
                    for (id, frame) in startFrames {
                        cardViews[id]?.frame = frame.offsetBy(dx: dx, dy: dy)
                    }
                } else {
                    for (id, frame) in startFrames {
                        cardViews[id]?.frame = frame.offsetBy(dx: rawDx, dy: rawDy)
                    }
                }
                updateGroupSelectionBox()
                updateDropFolder(at: loc, movingIDs: Set(startFrames.keys))

            case .draggingFolderMember(let folderID):
                guard let folder = cardViews[folderID]?.folderView else { break }
                folder.updateDrag(
                    translation: CGPoint(x: translation.x / zoomScale, y: translation.y / zoomScale),
                    location: folder.convert(loc, from: viewportContainer)
                )

            case .scrollingFolderFan(let folderID):
                gesture.setTranslation(.zero, in: viewportContainer)
                guard let folder = cardViews[folderID]?.folderView else { break }
                let delta = abs(translation.x) > abs(translation.y) ? translation.x : translation.y
                folder.scrollFan(by: delta / max(24, 68 * folder.unit * zoomScale))

            default:
                break
            }

        case .ended, .cancelled, .failed:
            switch dragMode {
            case .panning:
                if gesture.state == .ended, !didPinchDuringPanGesture, !isPinching, (now - pinchEndedAt >= 0.15) {
                    let idleTime = now - lastPanSampleTime
                    if idleTime < 0.06 {
                        let gestureVel = gesture.velocity(in: viewportContainer)
                        let launchVelocity = hypot(smoothedPanVelocity.x, smoothedPanVelocity.y) >= CanvasPanDeceleration.minimumLaunchSpeed
                            ? smoothedPanVelocity
                            : gestureVel
                        startPanDeceleration(velocity: launchVelocity)
                    }
                }
                didPinchDuringPanGesture = false
            case .movingCards(let startFrames, let anchorID, let initialRect):
                endGuides()
                let dropTarget = dropFolderID
                setDropFolder(nil, movingIDs: Set(startFrames.keys))
                if let dropTarget, gesture.state == .ended {
                    dropCards(startFrames, into: dropTarget)
                } else if let finalFrame = cardViews[anchorID]?.frame {
                    let dx = Double(finalFrame.minX - initialRect.minX)
                    let dy = Double(finalFrame.minY - initialRect.minY)
                    if abs(dx) > 0.25 || abs(dy) > 0.25 {
                        commitMove(cardIDs: Array(startFrames.keys), delta: CanvasPositionDto(x: dx, y: dy))
                    } else {
                        for (id, frame) in startFrames {
                            cardViews[id]?.frame = frame
                        }
                    }
                }
            case .draggingFolderMember(let folderID):
                guard let view = cardViews[folderID], let folder = view.folderView else { break }
                if gesture.state == .ended, let out = folder.finishDrag() {
                    takeOutOfFolder(
                        memberID: out.memberID,
                        center: CGPoint(x: view.frame.minX + out.center.x, y: view.frame.minY + out.center.y)
                    )
                } else {
                    folder.cancelDrag()
                }
            case .scrollingFolderFan(let folderID):
                cardViews[folderID]?.folderView?.settleFan()
            default:
                break
            }
            dragMode = .none

        default:
            break
        }
    }

    func startPanDeceleration(velocity: CGPoint) {
        stopPanDeceleration()
        guard hypot(velocity.x, velocity.y) >= CanvasPanDeceleration.minimumLaunchSpeed else {
            return
        }
        panDeceleration = CanvasPanDeceleration(velocity: velocity)
        lastDecelerationTimestamp = 0
        let link = CADisplayLink(target: self, selector: #selector(handleDecelerationTick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        decelerationDisplayLink = link
    }

    func stopPanDeceleration() {
        folderRevealClock?.stop()
        folderRevealClock = nil
        decelerationDisplayLink?.invalidate()
        decelerationDisplayLink = nil
        panDeceleration = nil
        lastDecelerationTimestamp = 0
    }

    @objc private func handleDecelerationTick(_ link: CADisplayLink) {
        guard var inertia = panDeceleration else {
            stopPanDeceleration()
            return
        }
        let dt: TimeInterval
        if lastDecelerationTimestamp == 0 {
            dt = link.targetTimestamp - link.timestamp
        } else {
            dt = link.timestamp - lastDecelerationTimestamp
        }
        lastDecelerationTimestamp = link.timestamp

        let delta = inertia.step(dt: dt)
        panOffset = CGPoint(x: panOffset.x + delta.x, y: panOffset.y + delta.y)
        applyWorldTransform()

        if inertia.isActive {
            panDeceleration = inertia
        } else {
            stopPanDeceleration()
        }
    }

    @objc private func handlePinch(_ gesture: UIPinchGestureRecognizer) {
        let centroid = gesture.location(in: viewportContainer)
        switch gesture.state {
        case .began:
            isPinching = true
            didPinchDuringPanGesture = true
            smoothedPanVelocity = .zero
            stopPanDeceleration()
            previousPinchScale = gesture.scale
        case .changed:
            guard previousPinchScale > 0 else { return }
            let factor = gesture.scale / previousPinchScale
            previousPinchScale = gesture.scale
            let oldScale = zoomScale
            let clamped = max(Self.minZoom, min(Self.maxZoom, oldScale * factor))
            let appliedFactor = clamped / oldScale
            zoomScale = clamped
            panOffset = CGPoint(
                x: centroid.x - (centroid.x - panOffset.x) * appliedFactor,
                y: centroid.y - (centroid.y - panOffset.y) * appliedFactor
            )
            applyWorldTransform()
        case .ended, .cancelled, .failed:
            isPinching = false
            pinchEndedAt = CACurrentMediaTime()
            smoothedPanVelocity = .zero
            stopPanDeceleration()
        default:
            break
        }
    }

    @objc private func handleMarqueeLongPress(_ gesture: UILongPressGestureRecognizer) {
        let loc = gesture.location(in: viewportContainer)
        switch gesture.state {
        case .began:
            guard hitCardView(at: loc) == nil else { return }
            dragMode = .marquee(startPoint: loc)
            guideOverlay.marqueeRect = CGRect(origin: loc, size: .zero)
        case .changed:
            guard case .marquee(let start) = dragMode else { return }
            let screenRect = CGRect(
                x: min(start.x, loc.x),
                y: min(start.y, loc.y),
                width: abs(loc.x - start.x),
                height: abs(loc.y - start.y)
            )
            guideOverlay.marqueeRect = screenRect
            let worldOrigin = screenToWorld(screenRect.origin)
            let worldRect = CGRect(
                x: worldOrigin.x,
                y: worldOrigin.y,
                width: screenRect.width / zoomScale,
                height: screenRect.height / zoomScale
            )
            if let state = canvasState {
                selectedCardIDs = Set(
                    state.cards
                        .filter { $0.folderId == nil }
                        .filter { cardVisibleRect($0).intersects(worldRect) }
                        .map(\.id)
                )
                updateVisibleCardViews()
            }
        case .ended, .cancelled, .failed:
            guideOverlay.marqueeRect = nil
            if case .marquee = dragMode {
                dragMode = .none
            }
        default:
            break
        }
    }

    private func beginGuides(excluding excludedIDs: Set<String>) {
        guidesActive = store.settings().appearance.canvasObjectGuidelines
        guard guidesActive, let session, let state = canvasState else { return }
        let refs: [GuideRectDto] = state.cards
            .filter { $0.folderId == nil && !excludedIDs.contains($0.id) }
            .map {
                let rect = cardVisibleRect($0)
                return GuideRectDto(
                    x: Double(rect.minX),
                    y: Double(rect.minY),
                    width: Double(rect.width),
                    height: Double(rect.height)
                )
            }
        try? session.beginGuideSession(references: refs)
        let vis = visibleWorldRect()
        try? session.setGuideViewport(rect: GuideRectDto(
            x: Double(vis.minX),
            y: Double(vis.minY),
            width: Double(vis.width),
            height: Double(vis.height)
        ))
    }

    /// The part of `card` that shows: for an image or video, its media at its own aspect,
    /// centred in the stored frame, like desktop. Every other card fills its frame.
    private func cardVisibleRect(_ card: CanvasCardDto) -> CGRect {
        let rect = CGRect(x: card.position.x, y: card.position.y, width: card.size.width, height: card.size.height)
        let aspect = cardViews[card.id].map(\.mediaAspect) ?? mediaAspects[card.id]
        return CanvasCardView.visibleRect(of: rect, aspect: aspect)
    }

    private func endGuides() {
        if guidesActive {
            try? session?.endGuideSession()
        }
        guidesActive = false
        guideOverlay.clearGuides()
    }

    // MARK: - Session Mutations (Each Gesture = One Undo Entry)

    func insertCard(_ newCard: NewCanvasCardDto, at worldPoint: CGPoint? = nil, startEditing: Bool = false) {
        guard let session else { return }
        let target = worldPoint ?? screenToWorld(CGPoint(x: viewportContainer.bounds.midX, y: viewportContainer.bounds.midY))
        do {
            let newID = try session.insertCard(
                card: newCard,
                position: CanvasPositionDto(x: Double(target.x), y: Double(target.y)),
                scale: 1.0
            )
            selectedCardIDs = [newID]
            refreshStateFromSession()
            scheduleAutosave()
            if startEditing {
                cardViews[newID]?.beginInlineTextEditing()
            }
        } catch {
            showErrorAlert(title: "Could Not Insert Card", message: error.localizedDescription)
        }
    }

    /// Inserts a file card for each of `paths`, in order, at `worldPoint` (the
    /// middle of the view when nil), each cascaded 20 points from the one before
    /// as desktop does, and selects them all.
    private func insertFileCards(_ paths: [String], at worldPoint: CGPoint?) {
        guard let session, !paths.isEmpty else { return }
        let target = worldPoint ?? screenToWorld(CGPoint(x: viewportContainer.bounds.midX, y: viewportContainer.bounds.midY))
        let step = 20 / max(zoomScale, 0.01)
        var insertedIDs: [String] = []
        for (index, path) in paths.enumerated() {
            let offset = CGFloat(index) * step
            do {
                insertedIDs.append(try session.insertCard(
                    card: .file(path: path),
                    position: CanvasPositionDto(x: Double(target.x + offset), y: Double(target.y + offset)),
                    scale: 1.0
                ))
            } catch {
                showErrorAlert(title: "Could Not Insert Card", message: error.localizedDescription)
                break
            }
        }
        guard !insertedIDs.isEmpty else { return }
        selectedCardIDs = Set(insertedIDs)
        refreshStateFromSession()
        scheduleAutosave()
    }

    private func commitMove(cardIDs: [String], delta: CanvasPositionDto) {
        guard let session else { return }
        if (try? session.moveCards(cardIds: cardIDs, delta: delta)) == true {
            refreshStateFromSession()
            scheduleAutosave()
        }
    }

    private func commitGeometry(cardID: String, rect: CGRect) {
        guard let session else { return }
        let pos = CanvasPositionDto(x: Double(rect.minX), y: Double(rect.minY))
        let size = CanvasSizeDto(width: Double(rect.width), height: Double(rect.height))
        if (try? session.setGeometry(cardId: cardID, position: pos, size: size)) == true {
            refreshStateFromSession()
            scheduleAutosave()
        }
    }

    func performUndo() {
        guard let session, (try? session.undo()) == true else { return }
        refreshStateFromSession()
        scheduleAutosave()
    }

    func performRedo() {
        guard let session, (try? session.redo()) == true else { return }
        refreshStateFromSession()
        scheduleAutosave()
    }

    private func removeSelectedCards(_ ids: [String]) {
        guard let session, !ids.isEmpty else { return }
        if (try? session.removeCards(cardIds: ids)) == true {
            selectedCardIDs.subtract(ids)
            refreshStateFromSession()
            scheduleAutosave()
        }
    }

    private func duplicateCard(_ id: String) {
        guard let session else { return }
        if let newID = try? session.duplicateCard(cardId: id) {
            selectedCardIDs = [newID]
            refreshStateFromSession()
            scheduleAutosave()
        }
    }

    /// Groups the selection into a new folder, then asks for the folder's name,
    /// like desktop's Group into Folder. A single card can be grouped on its own.
    private func groupSelectedCards() {
        guard let session, !selectedCardIDs.isEmpty else { return }
        if let folderID = try? session.groupCards(cardIds: Array(selectedCardIDs), minimumWidth: 260) {
            selectedCardIDs = [folderID]
            refreshStateFromSession()
            scheduleAutosave()
            // Ask for the name once the cards have flown into the folder.
            DispatchQueue.main.asyncAfter(deadline: .now() + (flightViews.isEmpty ? 0 : 0.55)) { [weak self] in
                guard let self, let folder = self.canvasState?.cards.first(where: { $0.id == folderID }) else { return }
                self.promptRenameCard(folder)
            }
        }
    }

    /// Ungroups the folders among `ids`; the other cards stay selected next to the released ones.
    private func ungroupCards(_ ids: [String]) {
        guard let session, let state = canvasState else { return }
        let folderIDs = Set(state.cards.filter { $0.kind == "folder" && ids.contains($0.id) }.map(\.id))
        guard !folderIDs.isEmpty,
              let released = try? session.ungroupCards(cardIds: Array(folderIDs))
        else {
            return
        }
        selectedCardIDs = selectedCardIDs.subtracting(folderIDs).union(released)
        refreshStateFromSession()
        scheduleAutosave()
    }

    private func reorderCard(_ id: String, toFront: Bool) {
        guard let session else { return }
        if (try? session.reorderCard(cardId: id, toFront: toFront)) == true {
            refreshStateFromSession()
            scheduleAutosave()
        }
    }

    /// Moves a card one layer up (`forward`) or down.
    private func reorderCardStep(_ id: String, forward: Bool) {
        guard let session else { return }
        if (try? session.reorderCardStep(cardId: id, forward: forward)) == true {
            refreshStateFromSession()
            scheduleAutosave()
        }
    }

    private func cutCardsToClipboard(_ ids: [String]) {
        guard copyCardsToClipboard(ids) else { return }
        removeSelectedCards(ids)
    }

    @discardableResult
    private func copyCardsToClipboard(_ ids: [String]) -> Bool {
        guard let session, !ids.isEmpty,
              let payload = try? session.buildCopyPayload(cardIds: ids)
        else {
            return false
        }
        var item: [String: Any] = [
            Self.pasteboardType: Data(payload.serializedCards.utf8),
        ]
        if !payload.plainText.isEmpty {
            item[UTType.utf8PlainText.identifier] = payload.plainText
        }
        UIPasteboard.general.setItems([item])
        return true
    }

    /// Checks types only, so it never triggers the system paste prompt.
    private var canPasteFromClipboard: Bool {
        let pasteboard = UIPasteboard.general
        return pasteboard.contains(pasteboardTypes: [Self.pasteboardType])
            || pasteboard.hasStrings || pasteboard.hasURLs || pasteboard.hasImages
            || pasteboard.types.contains { Self.mediaType($0) != nil }
    }

    func pasteFromClipboard(at worldPoint: CGPoint?) {
        guard let session else { return }
        let target = worldPoint ?? screenToWorld(CGPoint(x: viewportContainer.bounds.midX, y: viewportContainer.bounds.midY))
        if let data = UIPasteboard.general.data(forPasteboardType: Self.pasteboardType),
           let serialized = String(data: data, encoding: .utf8)
        {
            do {
                let result = try store.bookmarkManager.withAccess(toPath: canvasPath) {
                    try session.pasteCards(
                        serialized: serialized,
                        position: CanvasPositionDto(x: Double(target.x), y: Double(target.y))
                    )
                }
                if let result, !result.ids.isEmpty {
                    selectedCardIDs = Set(result.ids)
                    refreshStateFromSession()
                    scheduleAutosave()
                    return
                }
            } catch {
                showErrorAlert(title: "Could Not Paste", message: error.localizedDescription)
                return
            }
        }

        let media = UIPasteboard.general.itemProviders.filter(Self.canImportMedia)
        if !media.isEmpty {
            importMedia(media, at: target)
            return
        }

        if let str = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines), !str.isEmpty {
            let mediaLinks = pastedMediaLinks(text: str)
            if !mediaLinks.isEmpty {
                offerPastedMediaDownload(mediaLinks, at: target, linkText: str)
                return
            }
            if let url = URL(string: str), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" {
                insertCard(.link(url: str), at: target)
            } else {
                insertCard(.text(text: str), at: target)
            }
        }
    }

    /// Like desktop, pasting only image/video links (e.g. an X post's video)
    /// offers to download them into the media folder as file cards.
    private func offerPastedMediaDownload(_ links: [PastedMediaLinkDto], at target: CGPoint, linkText: String) {
        guard let first = links.first else { return }
        let title = links.count > 1
            ? "Download \(links.count) media items?"
            : (first.isVideo ? "Download video?" : "Download image?")
        let message = links.count > 1
            ? links.prefix(3).map(\.label).joined(separator: ", ")
            : first.source
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        if links.count == 1 {
            alert.addAction(UIAlertAction(title: "Paste Link", style: .default) { [weak self] _ in
                self?.insertCard(.link(url: linkText), at: target)
            })
        }
        let download = UIAlertAction(title: "Download", style: .default) { [weak self] _ in
            self?.downloadPastedMedia(links, at: target)
        }
        alert.addAction(download)
        alert.preferredAction = download
        present(alert, animated: true)
    }

    private func downloadPastedMedia(_ links: [PastedMediaLinkDto], at target: CGPoint) {
        let store = self.store
        let canvasPath = self.canvasPath
        Task { @MainActor [weak self] in
            for (index, link) in links.enumerated() {
                do {
                    let imported = try await store.downloadPastedMedia(link, targetDocumentPath: canvasPath)
                    guard let self else { return }
                    // Cascade several items, as desktop does.
                    let offset = CGFloat(index * 20) / max(self.zoomScale, 0.01)
                    self.insertCard(.file(path: imported.path), at: CGPoint(x: target.x + offset, y: target.y + offset))
                } catch {
                    self?.showErrorAlert(title: "Could not import media", message: error.localizedDescription)
                    return
                }
            }
        }
    }

    // MARK: - Add Card Menus & Pickers

    private func makeAddCardMenu(at worldPoint: CGPoint?) -> UIMenu {
        let text = UIAction(title: "Text Card", image: UIImage(systemName: "text.alignleft")) { [weak self] _ in
            self?.insertCard(.text(text: ""), at: worldPoint, startEditing: true)
        }
        let link = UIAction(title: "Link Card…", image: UIImage(systemName: "link")) { [weak self] _ in
            self?.promptForURLCard(isWeb: false, at: worldPoint)
        }
        let web = UIAction(title: "Web Card…", image: UIImage(systemName: "globe")) { [weak self] _ in
            self?.promptForURLCard(isWeb: true, at: worldPoint)
        }
        let folder = UIAction(title: "Folder", image: UIImage(systemName: "folder")) { [weak self] _ in
            self?.insertCard(.folder, at: worldPoint)
        }
        // Same name as desktop's canvas "Insert ▸ Image/Video". Picks ones already in the
        // Space; the picker's "Import from Photos…" brings new ones in from the photo library.
        let media = UIAction(title: "Image/Video…", image: UIImage(systemName: "photo")) { [weak self] _ in
            self?.presentMediaPicker(at: worldPoint)
        }
        let file = UIAction(title: "Insert File…", image: UIImage(systemName: "doc.badge.plus")) { [weak self] _ in
            self?.pendingInsertWorldPoint = worldPoint
            self?.relinkingCardID = nil
            self?.presentDocumentPicker(forRelink: false)
        }
        return UIMenu(children: [
            UIMenu(options: .displayInline, children: [text, link, web, folder]),
            UIMenu(options: .displayInline, children: [media, file]),
        ])
    }

    private func promptForURLCard(isWeb: Bool, at worldPoint: CGPoint?) {
        let alert = UIAlertController(
            title: isWeb ? "New Web Card" : "New Link Card",
            message: "Enter a website URL (http or https).",
            preferredStyle: .alert
        )
        alert.addTextField { field in
            field.placeholder = "https://example.com"
            field.keyboardType = .URL
            field.autocapitalizationType = .none
            field.autocorrectionType = .no
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Add", style: .default) { [weak self, weak alert] _ in
            guard let raw = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !raw.isEmpty
            else {
                return
            }
            let normalized = raw.contains("://") ? raw : "https://" + raw
            self?.insertCard(isWeb ? .web(url: normalized) : .link(url: normalized), at: worldPoint)
        })
        present(alert, animated: true)
    }

    private func promptRenameCard(_ card: CanvasCardDto) {
        let alert = UIAlertController(
            title: card.kind == "folder" ? "Rename Folder" : "Rename Card",
            message: nil,
            preferredStyle: .alert
        )
        alert.addTextField { field in
            field.text = card.title ?? ""
            field.placeholder = "Title"
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Rename", style: .default) { [weak self, weak alert] _ in
            guard let self, let session = self.session,
                  let name = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !name.isEmpty
            else {
                return
            }
            do {
                if card.kind == "folder" {
                    _ = try session.renameFolder(folderId: card.id, title: name)
                } else {
                    _ = try self.store.bookmarkManager.withAccess(toPath: self.canvasPath) {
                        try session.renameCard(cardId: card.id, newName: name)
                    }
                }
                self.refreshStateFromSession()
                self.scheduleAutosave()
            } catch {
                self.showErrorAlert(title: "Rename Failed", message: error.localizedDescription)
            }
        })
        present(alert, animated: true)
    }

    /// A media picker sheet to reopen when the user comes back to a canvas tab
    /// they left with "Open in New Tab", keyed by `mediaPickerRestorationKey`.
    private struct MediaPickerToRestore {
        let worldPoint: CGPoint?
        let state: SpaceMediaPickerViewController.RestorableState
    }

    private static var mediaPickersToRestore: [String: MediaPickerToRestore] = [:]

    /// This canvas's tab and file. Switching tabs replaces the canvas screen, so the
    /// sheet can't stay up; it is reopened by the next screen for the same tab.
    private var mediaPickerRestorationKey: String {
        let tab = (parent as? DocumentTabContainerViewController)?.tabID.map(String.init) ?? "-"
        return tab + "|" + BookmarkManager.normalizePath(canvasPath)
    }

    private func reopenMediaPickerIfLeftOpen() {
        // The tab may appear before its session (and attachment list) is ready.
        guard session != nil, presentedViewController == nil,
              let pending = Self.mediaPickersToRestore.removeValue(forKey: mediaPickerRestorationKey)
        else {
            return
        }
        presentMediaPicker(at: pending.worldPoint, restoring: pending.state)
    }

    /// Lets the user pick images and videos that are already in the Space (inserted
    /// as cards at `worldPoint`, without copying them) or import some from Photos.
    /// Outside a Space, goes straight to the photo library.
    private func presentMediaPicker(
        at worldPoint: CGPoint?,
        restoring state: SpaceMediaPickerViewController.RestorableState? = nil
    ) {
        guard let spaceRootPath else {
            pendingInsertWorldPoint = worldPoint
            presentPhotoPicker(from: self)
            return
        }
        let spaceName = store.spaces().first {
            BookmarkManager.normalizePath($0.path) == BookmarkManager.normalizePath(spaceRootPath)
        }?.name ?? URL(fileURLWithPath: spaceRootPath).lastPathComponent
        let picker = SpaceMediaPickerViewController.makePresentation(
            store: store,
            spaceRootPath: spaceRootPath,
            spaceName: spaceName,
            canvasPaths: canvasAttachments().map(\.localPath),
            onPick: { [weak self] entries in
                self?.insertFileCards(entries.map(\.path), at: worldPoint)
            },
            onImportFromPhotos: { [weak self] presenter in
                self?.pendingInsertWorldPoint = worldPoint
                self?.presentPhotoPicker(from: presenter)
            },
            onOpenInNewTab: { [weak self] entry, state in
                guard let self else { return }
                // Keep the sheet with this tab: close it while the new tab opens and
                // reopen it, as it was, when the user comes back here.
                Self.mediaPickersToRestore[self.mediaPickerRestorationKey] = MediaPickerToRestore(
                    worldPoint: worldPoint,
                    state: state
                )
                self.dismiss(animated: false)
                self.delegate?.canvasViewController(self, didRequestOpenFileInNewTabAt: entry.path, kind: entry.kind)
            },
            restoring: state
        )
        present(picker, animated: true)
    }

    /// Presents the photo library from `presenter`: the canvas, or the media picker
    /// sheet, which cancelling goes back to.
    private func presentPhotoPicker(from presenter: UIViewController) {
        var config = PHPickerConfiguration()
        config.selectionLimit = 0
        config.selection = .ordered
        config.filter = .any(of: [.images, .videos])
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = self
        presenter.present(picker, animated: true)
    }

    private func presentDocumentPicker(forRelink: Bool) {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: false)
        picker.allowsMultipleSelection = false
        picker.delegate = self
        present(picker, animated: true)
    }

    private func canvasAttachments() -> [GroupedAttachmentDto] {
        guard let session else { return [] }
        return (try? store.bookmarkManager.withAccess(toPath: canvasPath) {
            try session.collectAttachments()
        }) ?? []
    }

    private func presentAttachmentsPanel() {
        guard session != nil else { return }
        let sheet = NoteAttachmentsViewController(attachments: canvasAttachments())
        sheet.delegate = self
        let nav = UINavigationController(rootViewController: sheet)
        present(nav, animated: true)
    }

    // MARK: - Folders

    /// Opens the folder, or closes it when it is open, like desktop's `toggleFolder`.
    private func toggleFolder(_ id: String) {
        if openFolderID == id {
            openFolderID = nil
            return
        }
        selectedCardIDs = [id]
        openFolderID = id
        updateVisibleCardViews()
        revealOpenFolder()
    }

    /// Whether a touch on `cardView`, a folder, lands on the folder rather than its name.
    private func isOnFolderBody(_ cardView: CanvasCardView, at screenPoint: CGPoint) -> Bool {
        guard let folder = cardView.folderView else { return true }
        return folder.convert(screenPoint, from: viewportContainer).y < folder.labelTop
    }

    /// The card in the open folder's fan under `screenPoint`.
    private func folderMemberHit(at screenPoint: CGPoint) -> (folderID: String, card: CanvasCardDto)? {
        guard let id = openFolderID, let folder = cardViews[id]?.folderView else { return nil }
        guard let index = folder.memberIndex(at: folder.convert(screenPoint, from: viewportContainer)) else { return nil }
        return (id, folder.members[index].card)
    }

    private func folderPanMode(for gesture: UIPanGestureRecognizer, at point: CGPoint) -> DragMode? {
        guard let id = openFolderID, let folder = cardViews[id]?.folderView else { return nil }
        let local = folder.convert(point, from: viewportContainer)
        if gesture.numberOfTouches == 0 {
            guard folder.canScrollFan, folder.fanAreaContains(local) else { return nil }
            gesture.setTranslation(.zero, in: viewportContainer)
            return .scrollingFolderFan(folderID: id)
        }
        guard let index = folder.memberIndex(at: local) else { return nil }
        folder.beginDrag(index: index)
        return .draggingFolderMember(folderID: id)
    }

    /// Opens a card from a folder, like desktop's `openFolderMember`.
    private func activateFolderMember(_ card: CanvasCardDto) {
        switch card.kind {
        case "link", "web":
            if let raw = card.url, let url = URL(string: raw) {
                UIApplication.shared.open(url)
            }
        case "text":
            break
        case "image", "video" where card.resolvedPath != nil:
            openMediaViewer(for: card)
        default:
            if card.relativePath != nil {
                openCardTarget(card)
            }
        }
    }

    /// Pans just enough to show the cards that fan out above the open folder. A fan wider
    /// than the screen is centered instead.
    private func revealOpenFolder() {
        guard let id = openFolderID,
              let card = canvasState?.cards.first(where: { $0.id == id }),
              cardViews[id]?.folderView?.members.isEmpty == false
        else { return }
        let unit = card.size.width / 196 * zoomScale
        let corner = worldToScreen(CGPoint(x: card.position.x, y: card.position.y))
        let bounds = viewportContainer.bounds
        let insets = view.safeAreaInsets
        func shift(_ start: CGFloat, _ end: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat {
            if end - start > high - low {
                return (low + high) / 2 - (start + end) / 2
            }
            return max(low - start, 0) + min(high - end, 0)
        }
        let dx = shift(corner.x - 85 * unit, corner.x + 281 * unit, insets.left + 12, bounds.width - insets.right - 12)
        let dy = shift(
            corner.y - 185 * unit,
            corner.y + card.size.height * zoomScale,
            insets.top + 12,
            bounds.height - insets.bottom - 72
        )
        guard abs(dx) > 0.5 || abs(dy) > 0.5 else { return }
        stopPanDeceleration()
        var progress = CanvasFolderAnimatedValue(0)
        progress.animate(to: 1, duration: 0.42, easing: .outCubic)
        var applied: CGFloat = 0
        let clock = CanvasFolderClock { [weak self] now in
            guard let self else { return false }
            _ = progress.step(now)
            let step = progress.value - applied
            applied = progress.value
            self.panOffset = CGPoint(x: self.panOffset.x + dx * step, y: self.panOffset.y + dy * step)
            self.applyWorldTransform()
            return progress.isAnimating
        }
        folderRevealClock = clock
        clock.start()
    }

    /// Takes a card dragged out of the open folder and leaves it centered at `center`.
    private func takeOutOfFolder(memberID: String, center: CGPoint) {
        guard let session, let card = canvasState?.cards.first(where: { $0.id == memberID }) else { return }
        let position = CanvasPositionDto(
            x: Double(center.x) - card.size.width / 2,
            y: Double(center.y) - card.size.height / 2
        )
        pendingDraggedOutID = memberID
        defer { pendingDraggedOutID = nil }
        if (try? session.takeOutOfFolder(cardId: memberID, position: position)) == true {
            refreshStateFromSession()
            scheduleAutosave()
        }
    }

    /// Places the card in the first free spot beside its folder, like desktop.
    private func takeOutBesideFolder(folderID: String, memberID: String) {
        guard let session, let state = canvasState,
              let folder = state.cards.first(where: { $0.id == folderID })
        else { return }
        var x = folder.position.x + folder.size.width + 24
        var y = folder.position.y
        while state.cards.contains(where: { abs($0.position.x - x) < 1 && abs($0.position.y - y) < 1 }) {
            x += 24
            y += 24
        }
        if (try? session.takeOutOfFolder(cardId: memberID, position: CanvasPositionDto(x: x, y: y))) == true {
            refreshStateFromSession()
            scheduleAutosave()
        }
    }

    /// The front folder under `screenPoint` that dragged cards would drop into.
    private func folderAt(_ screenPoint: CGPoint, excluding excluded: Set<String>) -> String? {
        guard let state = canvasState else { return nil }
        let point = screenToWorld(screenPoint)
        let folders = state.cards
            .filter { $0.folderId == nil && $0.kind == "folder" && !excluded.contains($0.id) }
            .sorted { $0.zIndex > $1.zIndex }
        for folder in folders {
            let unit = folder.size.width / 196
            let body = CGRect(
                x: folder.position.x + 3.25 * unit,
                y: folder.position.y + 4 * unit,
                width: 189.5 * unit,
                height: 141.5 * unit
            )
            if body.contains(point) {
                return folder.id
            }
        }
        return nil
    }

    private func updateDropFolder(at screenPoint: CGPoint, movingIDs: Set<String>) {
        // Folders don't go into folders.
        let movesFolder = canvasState?.cards.contains { movingIDs.contains($0.id) && $0.kind == "folder" } ?? false
        setDropFolder(movesFolder ? nil : folderAt(screenPoint, excluding: movingIDs), movingIDs: movingIDs)
    }

    /// Marks the folder that dragged cards would drop into. The cards fade a little, to show
    /// the folder behind them.
    private func setDropFolder(_ id: String?, movingIDs: Set<String>) {
        guard id != dropFolderID else { return }
        let previous = dropFolderID
        dropFolderID = id
        for folderID in [previous, id].compactMap({ $0 }) {
            cardViews[folderID]?.folderView?.isDropTarget = folderID == id
        }
        let views = movingIDs.compactMap { cardViews[$0] }
        UIView.animate(withDuration: 0.12, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
            for view in views {
                view.alpha = id == nil ? 1 : 0.6
            }
        }
    }

    /// Drops the dragged cards into a folder. They fly in from where they were let go.
    private func dropCards(_ startFrames: [String: CGRect], into folderID: String) {
        guard let session else { return }
        let ids = Array(startFrames.keys)
        for id in ids {
            if let frame = cardViews[id]?.frame {
                pendingFlightHomes[id] = frame
            }
        }
        defer { pendingFlightHomes = [:] }
        if (try? session.addToFolder(folderId: folderID, cardIds: ids)) == true {
            selectedCardIDs = [folderID]
            refreshStateFromSession()
            scheduleAutosave()
        } else {
            for (id, frame) in startFrames {
                cardViews[id]?.frame = frame
            }
        }
    }

    // MARK: Folder flights

    private struct PlannedFolderFlight {
        var card: CanvasCardDto
        var entering: Bool
        var folderID: String
        var index: Int
        /// The folder's opening in canvas coordinates, for cards that leave.
        var door: CanvasFolderView.Door?
        var waits: Bool
        var folderLeaves: Bool
        /// A folder made for the cards that fly into it, which grows in.
        var folderIsNew = false
        var home: CGRect
        /// The card as it looked on the canvas, for cards that enter.
        var snapshot: UIImage?

        var phase: String { entering ? "entering" : waits ? "waiting" : "leaving" }
    }

    /// Finds the cards that moved between the canvas and a folder, like desktop's `planFlights`.
    private func planFolderFlights(from old: CanvasStateDto, to new: CanvasStateDto) -> [PlannedFolderFlight] {
        guard viewIfLoaded?.window != nil else { return [] }
        let oldOnCanvas = Dictionary(old.cards.filter { $0.folderId == nil }.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var oldInFolder: [String: (folderID: String, index: Int)] = [:]
        for (folderID, members) in folderMembers(in: old) {
            for (index, member) in members.enumerated() {
                oldInFolder[member.id] = (folderID, index)
            }
        }
        let newIDs = Set(new.cards.map(\.id))
        let newOnCanvas = new.cards.filter { $0.folderId == nil }
        let newFolderIDs = Set(newOnCanvas.filter { $0.kind == "folder" }.map(\.id))
        let oldIDs = Set(old.cards.map(\.id))
        var flights: [PlannedFolderFlight] = []

        for (folderID, members) in folderMembers(in: new) where newFolderIDs.contains(folderID) {
            for (index, member) in members.enumerated() {
                guard let card = oldOnCanvas[member.id] else { continue }
                let isMedia = card.kind == "image" || card.kind == "video"
                // Media looks the same in a folder. Other cards blend into their folder look.
                let snapshot = isMedia ? nil : cardViews[card.id].flatMap(renderSnapshot)
                flights.append(PlannedFolderFlight(
                    card: card,
                    entering: true,
                    folderID: folderID,
                    index: index,
                    door: nil,
                    waits: false,
                    folderLeaves: false,
                    home: pendingFlightHomes[card.id]
                        ?? CGRect(x: card.position.x, y: card.position.y, width: card.size.width, height: card.size.height),
                    snapshot: snapshot
                ))
                flights[flights.count - 1].folderIsNew = !oldIDs.contains(folderID)
            }
        }
        for next in newOnCanvas {
            guard let source = oldInFolder[next.id],
                  next.id != pendingDraggedOutID,
                  let folderView = cardViews[source.folderID]?.folderView,
                  let folderCard = old.cards.first(where: { $0.id == source.folderID })
            else { continue }
            let leaves = !newIDs.contains(source.folderID)
            var door = folderView.doorGeometry(index: source.index)
            door.center.x += folderCard.position.x
            door.center.y += folderCard.position.y
            flights.append(PlannedFolderFlight(
                card: next,
                entering: false,
                folderID: source.folderID,
                index: source.index,
                door: door,
                waits: leaves && !folderView.isOpen,
                folderLeaves: leaves,
                home: CGRect(x: next.position.x, y: next.position.y, width: next.size.width, height: next.size.height),
                snapshot: nil
            ))
        }
        return flights
    }

    private func startFolderFlights(_ planned: [PlannedFolderFlight]) {
        guard !planned.isEmpty, let state = canvasState else { return }
        var appearing: Set<String> = []
        for flight in planned {
            let id = flight.card.id
            let door: CanvasFolderView.Door
            if let planned = flight.door {
                door = planned
            } else if let folderView = cardViews[flight.folderID]?.folderView,
                      let folder = state.cards.first(where: { $0.id == flight.folderID })
            {
                var opening = folderView.doorGeometry(index: flight.index)
                opening.center.x += folder.position.x
                opening.center.y += folder.position.y
                door = opening
                if flight.folderIsNew {
                    appearing.insert(flight.folderID)
                }
            } else {
                // The folder isn't on screen: the card goes straight in.
                flightPhases[id] = nil
                continue
            }

            var overlay = flight.snapshot
            if !flight.entering, flight.card.kind != "image", flight.card.kind != "video", let view = cardViews[id] {
                view.isHidden = false
                overlay = renderSnapshot(of: view)
                view.isHidden = true
            }
            let flightView = CanvasFolderFlightView(
                member: folderMember(flight.card),
                entering: flight.entering,
                door: door,
                home: CGPoint(x: flight.home.midX, y: flight.home.midY),
                overlay: overlay,
                waits: flight.waits,
                delay: Double(min(flightViews.count, 10)) * 0.024 + (flight.waits ? 0.18 : 0),
                cornerRadiusPercent: cardCornerRadiusPercent,
                zoom: zoomScale
            )
            flightView.onLaunch = { [weak self] in
                guard let self, !flight.entering else { return }
                self.setFlightPhase(id, "leaving")
            }
            flightView.onFinish = { [weak self, weak flightView] in
                guard let self, let flightView else { return }
                self.finishFolderFlight(flightView)
            }
            flightLayerView.addSubview(flightView)
            flightViews.append(flightView)
            flightView.start()
        }
        // A folder made for cards that fly into it grows in.
        for id in appearing {
            cardViews[id]?.folderView?.playAppear()
        }
        applyFlightPhases()
    }

    private func setFlightPhase(_ id: String, _ phase: String?) {
        flightPhases[id] = phase
        applyFlightPhases()
    }

    /// Shows each flying card in its flight rather than its place, and fades out ungrouped
    /// folders once their cards have left.
    private func applyFlightPhases() {
        for view in cardViews.values {
            view.isHidden = flightPhases[view.card.id] != nil
            view.folderView?.flights = flightPhases
        }
        for view in departingCardViews.values {
            guard let folder = view.folderView else { continue }
            folder.flights = flightPhases
            if !folder.isLaunching, view.alpha == 1 {
                UIView.animate(withDuration: 0.26) {
                    view.alpha = 0
                }
            }
        }
    }

    private func finishFolderFlight(_ flightView: CanvasFolderFlightView) {
        flightPhases[flightView.cardID] = nil
        flightView.removeFromSuperview()
        flightViews.removeAll { $0 === flightView }
        if flightViews.isEmpty {
            finishFolderFlights()
        } else {
            applyFlightPhases()
        }
    }

    /// Puts every card where it belongs.
    private func finishFolderFlights() {
        for view in flightViews {
            view.stop()
            view.removeFromSuperview()
        }
        flightViews.removeAll()
        flightPhases.removeAll()
        for view in departingCardViews.values {
            view.removeFromSuperview()
        }
        departingCardViews.removeAll()
        applyFlightPhases()
    }

    /// A picture of `view` as it looks on the canvas.
    private func renderSnapshot(of view: UIView) -> UIImage? {
        let size = view.bounds.size
        guard size.width >= 1, size.height >= 1 else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = min(max(1, zoomScale * (view.window?.screen.scale ?? 2)), 1024 / max(size.width, size.height))
        format.opaque = false
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            view.layer.render(in: context.cgContext)
        }
    }

    private func makeFolderMemberMenu(folderID: String, member: CanvasCardDto) -> UIMenu {
        var open: [UIMenuElement] = []
        let isMissing = member.relativePath != nil && member.resolvedPath == nil
        if let raw = member.url, let url = URL(string: raw), member.relativePath == nil {
            open.append(UIAction(title: "Open in Browser", image: UIImage(systemName: "safari")) { _ in
                UIApplication.shared.open(url)
            })
        } else {
            open.append(UIAction(
                title: "Open",
                image: UIImage(systemName: "arrow.up.right.square"),
                attributes: member.resolvedPath == nil ? .disabled : []
            ) { [weak self] _ in
                if member.kind == "image" || member.kind == "video" {
                    self?.performAfterCardMenu { self?.openMediaViewer(for: member) }
                } else {
                    self?.openCardTarget(member)
                }
            })
            if let resolved = member.resolvedPath {
                if store.canOpenInTab(path: resolved) {
                    open.append(UIAction(title: "Open in New Tab", image: UIImage(systemName: "plus.square.on.square")) { [weak self] _ in
                        self?.openCardTarget(member, inNewTab: true)
                    })
                }
                open.append(FilesAppRevealer.makeAction(forPath: resolved))
            }
        }
        if isMissing {
            open.append(UIAction(title: "Locate File…", image: UIImage(systemName: "magnifyingglass")) { [weak self] _ in
                self?.relinkingCardID = member.id
                self?.presentDocumentPicker(forRelink: true)
            })
        }
        let organize: [UIMenuElement] = [
            UIAction(title: "Copy", image: UIImage(systemName: "doc.on.doc")) { [weak self] _ in
                self?.copyCardsToClipboard([member.id])
            },
            UIAction(title: "Take out of Folder", image: UIImage(systemName: "arrow.up.forward.square")) { [weak self] _ in
                self?.takeOutBesideFolder(folderID: folderID, memberID: member.id)
            },
        ]
        let delete = UIAction(title: "Delete", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
            guard let self, let session = self.session else { return }
            if (try? session.removeCards(cardIds: [member.id])) == true {
                self.refreshStateFromSession()
                self.scheduleAutosave()
            }
        }
        return UIMenu(children: [
            UIMenu(options: .displayInline, children: open),
            UIMenu(options: .displayInline, children: organize),
            UIMenu(options: .displayInline, children: [delete]),
        ])
    }

    // MARK: - Media Viewer

    /// Shows an image or video card's media in front of the canvas, zooming out of the card,
    /// with the canvas's other images and videos to swipe through, like desktop's
    /// `openMediaViewer`. "Open in New Tab" opens it in a tab instead.
    private func openMediaViewer(for card: CanvasCardDto) {
        guard let resolved = card.resolvedPath else {
            relinkingCardID = card.id
            presentDocumentPicker(forRelink: true)
            return
        }
        guard presentedViewController == nil, viewIfLoaded?.window != nil else { return }
        endAnyActiveTextEditing()

        var items = canvasAttachments().compactMap { attachment -> CanvasMediaViewerController.Item? in
            guard attachment.canPreview, !attachment.isMissing, !attachment.isRemote,
                  attachment.isImage || attachment.isVideo, !attachment.localPath.isEmpty
            else { return nil }
            return makeMediaViewerItem(
                path: attachment.localPath,
                isVideo: attachment.isVideo,
                fileName: attachment.fileName,
                cardIDs: attachment.occurrences.map(\.cardId).filter { !$0.isEmpty }
            )
        }
        var index = items.firstIndex { $0.cardIDs.contains(card.id) }
        if index == nil {
            items = [makeMediaViewerItem(
                path: resolved,
                isVideo: card.kind == "video",
                fileName: URL(fileURLWithPath: resolved).lastPathComponent,
                cardIDs: [card.id]
            )]
            index = 0
        }

        let viewer = CanvasMediaViewerController(
            items: items,
            startIndex: index ?? 0,
            openedCardID: card.id,
            accessToken: store.bookmarkManager.beginScopedAccess(forPath: canvasPath)
        )
        viewer.homeProvider = { [weak self] item, preferredCardID in
            self?.mediaViewerHome(for: item, preferredCardID: preferredCardID)
        }
        viewer.onHomeCardChange = { [weak self] id in
            self?.mediaViewerCardID = id
        }
        present(viewer, animated: false)
    }

    private func makeMediaViewerItem(
        path: String,
        isVideo: Bool,
        fileName: String,
        cardIDs: [String]
    ) -> CanvasMediaViewerController.Item {
        // The preview the cards already show, so the media flies in at once.
        let cardPaths = cardIDs.compactMap { id in canvasState?.cards.first { $0.id == id }?.resolvedPath }
        let preview = (cardPaths + [path]).lazy
            .compactMap { MediaFileLoader.cachedPreview(forKey: "\($0)#\(isVideo)") }
            .first
        var aspect: CGFloat?
        if let size = preview?.naturalSize, size.width > 0, size.height > 0 {
            aspect = size.width / size.height
        } else {
            aspect = cardIDs.lazy.compactMap { self.mediaAspects[$0] }.first
        }
        return CanvasMediaViewerController.Item(
            path: path,
            isVideo: isVideo,
            fileName: fileName,
            cardIDs: cardIDs,
            preview: preview?.image,
            aspect: aspect
        )
    }

    /// The opened card when it shows `item` and is on screen, else the first of the item's
    /// cards that is, like desktop.
    private func mediaViewerHome(
        for item: CanvasMediaViewerController.Item,
        preferredCardID: String?
    ) -> (cardID: String, home: CanvasMediaViewerController.Home)? {
        var ids = item.cardIDs
        if let preferredCardID, let index = ids.firstIndex(of: preferredCardID) {
            ids.remove(at: index)
            ids.insert(preferredCardID, at: 0)
        }
        for id in ids {
            if let home = mediaHome(forCardID: id) {
                return (id, home)
            }
        }
        return nil
    }

    /// Where a card on the canvas, or in the open folder's fan, shows its media on screen.
    private func mediaHome(forCardID id: String) -> CanvasMediaViewerController.Home? {
        guard viewportContainer.window != nil else { return nil }
        let source: (view: UIView, rect: CGRect, cornerRadius: CGFloat)
        if let cardView = cardViews[id], cardView.card.folderId == nil, !cardView.isHidden {
            source = (cardView, cardView.visibleBounds, cardView.cornerRadius)
        } else if let folderID = openFolderID,
                  let thumbnail = cardViews[folderID]?.folderView?.thumbnailView(forMemberID: id),
                  thumbnail.window != nil
        {
            source = (thumbnail, thumbnail.bounds, thumbnail.cornerRadius)
        } else {
            return nil
        }
        let rect = source.rect
        guard rect.width > 0, rect.height > 0 else { return nil }
        // Corners in window coordinates, so a card turned in the fan keeps its angle.
        let origin = source.view.convert(CGPoint(x: rect.minX, y: rect.minY), to: nil)
        let right = source.view.convert(CGPoint(x: rect.maxX, y: rect.minY), to: nil)
        let bottom = source.view.convert(CGPoint(x: rect.minX, y: rect.maxY), to: nil)
        let center = source.view.convert(CGPoint(x: rect.midX, y: rect.midY), to: nil)
        let size = CGSize(
            width: hypot(right.x - origin.x, right.y - origin.y),
            height: hypot(bottom.x - origin.x, bottom.y - origin.y)
        )
        guard size.width >= 1, size.height >= 1 else { return nil }
        let viewport = viewportContainer.convert(viewportContainer.bounds, to: nil)
        let frame = CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width, height: size.height)
        guard viewport.intersects(frame) else { return nil }
        return CanvasMediaViewerController.Home(
            center: center,
            size: size,
            rotation: atan2(right.y - origin.y, right.x - origin.x),
            cornerRadius: source.cornerRadius * size.width / rect.width
        )
    }

    /// Leaves the place of a folder's card empty while the media viewer shows it.
    private func applyMediaViewerFolderHiding() {
        for view in cardViews.values {
            guard let folder = view.folderView else { continue }
            let hidden = folder.members.contains { $0.card.id == mediaViewerCardID } ? mediaViewerCardID : nil
            if folder.hiddenMemberID != hidden {
                folder.hiddenMemberID = hidden
            }
        }
    }

    /// Runs `action` once an object's menu has put its preview back, so media zooms out of
    /// the card rather than from under the menu. Runs it now when no menu is up.
    private func performAfterCardMenu(_ action: @escaping () -> Void) {
        guard cardMenuShowing else {
            action()
            return
        }
        afterCardMenu = action
        // The menu has faded by then, though its animator can report done much later.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            self?.runAfterCardMenu()
        }
    }

    private func finishCardMenu() {
        cardMenuShowing = false
        runAfterCardMenu()
    }

    private func runAfterCardMenu() {
        let action = afterCardMenu
        afterCardMenu = nil
        action?()
    }

    private func openCardTarget(_ card: CanvasCardDto, inNewTab: Bool = false) {
        guard let resolved = card.resolvedPath else {
            relinkingCardID = card.id
            presentDocumentPicker(forRelink: true)
            return
        }
        let kind = Self.entryKind(forCardKind: card.kind)
        if inNewTab {
            delegate?.canvasViewController(self, didRequestOpenFileInNewTabAt: resolved, kind: kind)
        } else {
            delegate?.canvasViewController(self, didRequestOpenFileAt: resolved, kind: kind)
        }
    }

    private static func entryKind(forCardKind kind: String) -> EntryKindDto {
        switch kind {
        case "markdown", "note": return .markdown
        case "image": return .image
        case "video": return .video
        default: return .file
        }
    }

    private func endAnyActiveTextEditing() {
        for view in cardViews.values where view.isEditingText {
            view.endInlineTextEditing()
        }
    }

    // MARK: - Autosave & Conflict Resolution

    private func scheduleAutosave() {
        autosaveTimer?.invalidate()
        autosaveTimer = Timer.scheduledTimer(withTimeInterval: Self.autosaveDelay, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.saveIfNeeded()
            }
        }
    }

    func triggerAutosaveImmediately() {
        autosaveTimer?.invalidate()
        autosaveTimer = nil
        Task { @MainActor [weak self] in
            await self?.saveIfNeeded()
        }
    }

    private func saveIfNeeded() async {
        guard let session, !isSaving, !isTrashed else { return }
        guard (try? session.isModified()) == true else { return }
        isSaving = true
        defer { isSaving = false }

        if (try? store.canvasSessionDiskChanged(session, path: canvasPath)) == true {
            presentConflictAlert()
            return
        }

        do {
            _ = try await store.saveCanvasSession(session, path: canvasPath)
            refreshStateFromSession()
        } catch {
            showErrorAlert(title: "Could Not Save Canvas", message: error.localizedDescription)
        }
    }

    private func presentConflictAlert() {
        let alert = UIAlertController(
            title: "Canvas Changed on Disk",
            message: "This canvas was modified outside HappyNotes. Reload the disk version or save your changes as a copy?",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "Reload from Disk", style: .destructive) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.loadCanvasSession()
            }
        })
        alert.addAction(UIAlertAction(title: "Save Copy", style: .default) { [weak self] _ in
            guard let self, let session = self.session else { return }
            let url = URL(fileURLWithPath: self.canvasPath)
            let dir = url.deletingLastPathComponent()
            let stamp = Int(Date().timeIntervalSince1970)
            let copyPath = dir.appendingPathComponent("Canvas Conflict \(stamp).canvas.json").path
            Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    _ = try await self.store.saveCanvasSessionAs(session, to: copyPath)
                    self.delegate?.canvasViewController(self, didSaveAsNewPath: copyPath)
                } catch {
                    self.showErrorAlert(title: "Save Copy Failed", message: error.localizedDescription)
                }
            }
        })
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        present(alert, animated: true)
    }

    private func showErrorAlert(title: String, message: String) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }

    // MARK: - Keyboard Shortcuts

    override var keyCommands: [UIKeyCommand]? {
        var commands = super.keyCommands ?? []
        let undo = UIKeyCommand(title: "Undo", action: #selector(keyUndo), input: "z", modifierFlags: .command)
        let redo = UIKeyCommand(title: "Redo", action: #selector(keyRedo), input: "z", modifierFlags: [.command, .shift])
        let save = UIKeyCommand(title: "Save Canvas", action: #selector(keySave), input: "s", modifierFlags: .command)
        let copy = UIKeyCommand(title: "Copy Cards", action: #selector(keyCopy), input: "c", modifierFlags: .command)
        let paste = UIKeyCommand(title: "Paste Cards", action: #selector(keyPaste), input: "v", modifierFlags: .command)
        let delete = UIKeyCommand(title: "Delete Cards", action: #selector(keyDelete), input: "\u{8}", modifierFlags: [])
        commands.append(contentsOf: [undo, redo, save, copy, paste, delete])
        // Leave ⌘A to text being edited in a card.
        if !cardViews.values.contains(where: { $0.isEditingText }) {
            commands.append(UIKeyCommand(title: "Select All", action: #selector(keySelectAll), input: "a", modifierFlags: .command))
        }
        if isSelectionMode {
            commands.append(UIKeyCommand(title: "Done", action: #selector(keyEndSelectionMode), input: UIKeyCommand.inputEscape, modifierFlags: []))
        }
        return commands
    }

    @objc private func keyUndo() { performUndo() }
    @objc private func keyRedo() { performRedo() }
    @objc private func keySave() { triggerAutosaveImmediately() }
    @objc private func keyCopy() { copyCardsToClipboard(Array(selectedCardIDs)) }
    @objc private func keyPaste() { pasteFromClipboard(at: nil) }
    @objc private func keyDelete() { removeSelectedCards(Array(selectedCardIDs)) }
    @objc private func keySelectAll() { selectAllCards(entersSelectionMode: false) }
    @objc private func keyEndSelectionMode() { setSelectionMode(false) }
}

// MARK: - UIGestureRecognizerDelegate

extension CanvasViewController: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        (gestureRecognizer is UIPanGestureRecognizer && otherGestureRecognizer is UIPinchGestureRecognizer)
            || (gestureRecognizer is UIPinchGestureRecognizer && otherGestureRecognizer is UIPanGestureRecognizer)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if let touched = touch.view,
           touched.isDescendant(of: toolbarBlur)
            || touched.isDescendant(of: selectionBar)
            || touched.isDescendant(of: groupSelectionView)
        {
            return false
        }
        if let touched = touch.view, let card = cardView(containing: touched) {
            switch card.touchRegion(for: touched) {
            case .resizeHandle, .liveContent:
                // The handle's own pan, the text view or the web view takes the touch.
                return false
            case .control:
                // Taps press the button; a drag that starts on it still pans the canvas.
                if gestureRecognizer is UITapGestureRecognizer {
                    return false
                }
            case .body:
                break
            }
        }
        if gestureRecognizer === canvasPanGesture,
           gestureRecognizer.state == .possible,
           gestureRecognizer.numberOfTouches == 0
        {
            selectionAtTouchDown = selectedCardIDs
            panTouchDownLocation = touch.location(in: viewportContainer)
        }
        stopPanDeceleration()
        return true
    }
}

// MARK: - CanvasCardViewDelegate

extension CanvasViewController: CanvasCardViewDelegate {
    func canvasCardViewDidCommitText(_ cardView: CanvasCardView, text: String) {
        guard let session else { return }
        if (try? session.updateTextCard(
            cardId: cardView.card.id,
            markdown: text,
            fontSizePoints: nil,
            backgroundColor: nil,
            borderColor: nil
        )) == true {
            refreshStateFromSession()
            scheduleAutosave()
        }
    }

    func canvasCardViewDidRequestOpen(_ cardView: CanvasCardView) {
        openCardTarget(cardView.card)
    }

    func canvasCardViewDidRequestRelink(_ cardView: CanvasCardView) {
        relinkingCardID = cardView.card.id
        presentDocumentPicker(forRelink: true)
    }

    func canvasCardViewDidUpdateMediaAspect(_ cardView: CanvasCardView) {
        mediaAspects[cardView.card.id] = cardView.mediaAspect
        if selectedCardIDs.contains(cardView.card.id) {
            updateGroupSelectionBox()
        }
    }

    func canvasCardViewDidRequestFetchLinkPreview(_ cardView: CanvasCardView) {
        guard let url = cardView.card.url else { return }
        let cardID = cardView.card.id
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let preview = try await self.store.fetchLinkPreview(pageUrl: url)
                self.linkPreviewCache[cardID] = preview
                self.updateVisibleCardViews()
            } catch {
                self.showErrorAlert(title: "Preview Unavailable", message: error.localizedDescription)
            }
        }
    }

    func canvasCardViewDidRequestWebActivation(_ cardView: CanvasCardView, active: Bool) {
        if active {
            selectedCardIDs = [cardView.card.id]
            updateVisibleCardViews()
        }
    }

    func canvasCardView(_ cardView: CanvasCardView, didUpdateWebURL url: String) {
        guard let session else { return }
        if (try? session.updateWebCard(
            cardId: cardView.card.id,
            url: url,
            scrollOffset: nil,
            magnification: nil
        )) == true {
            refreshStateFromSession()
            scheduleAutosave()
        }
    }

    func canvasCardView(_ cardView: CanvasCardView, didCaptureWebSnapshot pngData: Data) {
        guard let session else { return }
        let cardID = cardView.card.id
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let savedPath = try? await self.store.saveCanvasWebPreview(
                session,
                cardID: cardID,
                pngBytes: pngData,
                canvasPath: self.canvasPath
            ) {
                self.webPreviewPathCache[cardID] = savedPath
                self.updateVisibleCardViews()
            }
        }
    }

    /// Text, notes and websites reflow their contents, so they resize freely. Every other
    /// object (images, videos, links, folders) keeps its proportions, like desktop.
    private static func resizesFreely(_ kind: String) -> Bool {
        ["text", "markdown", "note", "web"].contains(kind)
    }

    /// The snap threshold in canvas units: a constant distance on screen.
    private var snapThreshold: Double {
        6.0 / Double(max(zoomScale, 0.25))
    }

    /// Shows a snap's guidelines, with a tap of haptics as an edge first snaps.
    private func applySnapFeedback(_ snapped: CanvasGuideResultDto) {
        if (snapped.snappedX && !lastSnappedX) || (snapped.snappedY && !lastSnappedY) {
            snapHaptic.impactOccurred()
        }
        lastSnappedX = snapped.snappedX
        lastSnappedY = snapped.snappedY
        guideOverlay.alignmentGuides = snapped.alignmentGuides
        guideOverlay.spacingGuides = snapped.spacingGuides
    }

    /// Resizes `initial` by dragging `corner` by (`dx`, `dy`) canvas units, each side on its own.
    private func freeResizeRect(
        for card: CanvasCardDto,
        from initial: CGRect,
        corner: CanvasResizeCorner,
        dx: CGFloat,
        dy: CGFloat
    ) -> CGRect {
        // Notes and websites have a minimum size in notes-core, which rejects smaller ones.
        let contentScale = CGFloat(card.contentScale > 0 ? card.contentScale : 1)
        let minimum: CGSize
        switch card.kind {
        case "markdown", "note": minimum = CGSize(width: 160 * contentScale, height: 120 * contentScale)
        case "web": minimum = CGSize(width: 200 * contentScale, height: 150 * contentScale)
        default: minimum = CGSize(width: 120, height: 80)
        }
        // A card already smaller than the minimum can grow without first jumping to it.
        let minW = min(initial.width, minimum.width)
        let minH = min(initial.height, minimum.height)

        let w = max(minW, initial.width + CGFloat(corner.edgeX) * dx)
        let h = max(minH, initial.height + CGFloat(corner.edgeY) * dy)
        let x = corner.edgeX < 0 ? initial.maxX - w : initial.minX
        let y = corner.edgeY < 0 ? initial.maxY - h : initial.minY

        guard guidesActive, let session, let snapped = try? session.snapFreeResize(
            rect: GuideRectDto(x: Double(x), y: Double(y), width: Double(w), height: Double(h)),
            edgeX: corner.edgeX,
            edgeY: corner.edgeY,
            minWidth: Double(minW),
            minHeight: Double(minH),
            threshold: snapThreshold
        ) else {
            return CGRect(x: x, y: y, width: w, height: h)
        }
        applySnapFeedback(snapped)
        return CGRect(x: snapped.x, y: snapped.y, width: snapped.width, height: snapped.height)
    }

    /// Scales `initial` about the corner opposite `corner`, keeping its aspect ratio. The scale
    /// follows the drag projected onto the card's diagonal, like desktop.
    private func proportionalResizeRect(
        from initial: CGRect,
        corner: CanvasResizeCorner,
        dx: CGFloat,
        dy: CGFloat,
        minimumScale: CGFloat? = nil
    ) -> CGRect {
        guard initial.width > 0, initial.height > 0 else { return initial }
        let axisX = CGFloat(corner.edgeX) * initial.width
        let axisY = CGFloat(corner.edgeY) * initial.height
        let outward = (dx * axisX + dy * axisY) / (axisX * axisX + axisY * axisY)
        // Desktop's smallest object is 48 × 36; one already smaller can still grow.
        let minScale = minimumScale ?? Self.minimumScale(for: initial.size, minimum: Self.smallestObjectSize)
        var scale = max(minScale, 1 + outward)

        if guidesActive, let session, let snapped = try? session.snapUniformResize(
            rect: GuideRectDto(
                x: Double(initial.minX),
                y: Double(initial.minY),
                width: Double(initial.width),
                height: Double(initial.height)
            ),
            rawScale: Double(scale),
            minScale: Double(minScale),
            edgeX: corner.edgeX,
            edgeY: corner.edgeY,
            fromCenter: false,
            threshold: snapThreshold
        ), snapped.scale.isFinite, snapped.scale > 0 {
            applySnapFeedback(snapped)
            scale = max(minScale, CGFloat(snapped.scale))
        }

        let w = initial.width * scale
        let h = initial.height * scale
        return CGRect(
            x: corner.edgeX < 0 ? initial.maxX - w : initial.minX,
            y: corner.edgeY < 0 ? initial.maxY - h : initial.minY,
            width: w,
            height: h
        )
    }

    func canvasCardView(_ cardView: CanvasCardView, didDragResizeHandle corner: CanvasResizeCorner, gesture: UIPanGestureRecognizer) {
        let translation = gesture.translation(in: viewportContainer)
        let cardID = cardView.card.id

        switch gesture.state {
        case .began:
            beginGuides(excluding: [cardID])
            lastSnappedX = false
            lastSnappedY = false
            dragMode = .resizingCard(cardID: cardID, corner: corner, initialRect: cardView.frame)

        case .changed:
            guard case .resizingCard(_, _, let initial) = dragMode else { return }
            let dx = translation.x / zoomScale
            let dy = translation.y / zoomScale
            if Self.resizesFreely(cardView.card.kind) {
                cardView.frame = freeResizeRect(for: cardView.card, from: initial, corner: corner, dx: dx, dy: dy)
            } else {
                // The handles sit on the visible part of a media card, so scale that about its
                // opposite corner, then scale the stored frame by as much around its centre.
                let initialVisible = cardView.visibleFrame(for: initial)
                let resized = proportionalResizeRect(from: initialVisible, corner: corner, dx: dx, dy: dy)
                let scale = initialVisible.width > 0 ? resized.width / initialVisible.width : 1
                let width = initial.width * scale
                let height = initial.height * scale
                cardView.frame = CGRect(
                    x: resized.midX - width / 2,
                    y: resized.midY - height / 2,
                    width: width,
                    height: height
                )
            }

        case .ended, .cancelled, .failed:
            endGuides()
            commitGeometry(cardID: cardID, rect: cardView.frame)
            dragMode = .none

        default:
            break
        }
    }

    // MARK: Group resize

    /// Desktop's smallest object.
    private static let smallestObjectSize = CGSize(width: 48, height: 36)

    /// The smallest an object of `kind` may be scaled to. Notes and websites have a minimum
    /// size in notes-core (scaled with their content), which rejects smaller ones.
    private static func minimumSize(for card: CanvasCardDto) -> CGSize {
        let contentScale = CGFloat(card.contentScale > 0 ? card.contentScale : 1)
        switch card.kind {
        case "markdown", "note": return CGSize(width: 160 * contentScale, height: 120 * contentScale)
        case "web": return CGSize(width: 200 * contentScale, height: 150 * contentScale)
        default: return smallestObjectSize
        }
    }

    /// The smallest scale that keeps `size` at least `minimum`; 1 for a size already smaller,
    /// which can still grow.
    private static func minimumScale(for size: CGSize, minimum: CGSize) -> CGFloat {
        guard size.width > 0, size.height > 0 else { return 1 }
        return min(1, max(minimum.width / size.width, minimum.height / size.height))
    }

    /// An object's frame and visible part when a group resize began.
    struct GroupResizeStart {
        let frame: CGRect
        let visible: CGRect
        let minimum: CGSize
    }

    /// Scales the selection together by a corner of its box, about the opposite corner, like
    /// a single object of media: every object keeps its proportions and its place in the group.
    /// The box snaps to other objects' edges, and the whole resize is one undo step.
    private func handleGroupResize(corner: CanvasResizeCorner, gesture: UIPanGestureRecognizer) {
        let translation = gesture.translation(in: viewportContainer)

        switch gesture.state {
        case .began:
            stopPanDeceleration()
            endAnyActiveTextEditing()
            var start: [String: GroupResizeStart] = [:]
            var minScale: CGFloat = 0
            for id in selectedCardIDs {
                guard let view = cardViews[id] else { continue }
                let minimum = Self.minimumSize(for: view.card)
                start[id] = GroupResizeStart(
                    frame: view.frame,
                    visible: view.visibleFrame(for: view.frame),
                    minimum: minimum
                )
                minScale = max(minScale, Self.minimumScale(for: view.frame.size, minimum: minimum))
            }
            let groupRect = start.values.reduce(CGRect.null) { $0.union($1.visible) }
            guard start.count > 1, !groupRect.isNull, groupRect.width > 0, groupRect.height > 0 else {
                dragMode = .none
                return
            }
            beginGuides(excluding: Set(start.keys))
            lastSnappedX = false
            lastSnappedY = false
            dragMode = .resizingGroup(corner: corner, start: start, groupRect: groupRect, minScale: minScale)

        case .changed:
            guard case .resizingGroup(let corner, let start, let groupRect, let minScale) = dragMode else { return }
            let resized = proportionalResizeRect(
                from: groupRect,
                corner: corner,
                dx: translation.x / zoomScale,
                dy: translation.y / zoomScale,
                minimumScale: minScale
            )
            let scale = resized.width / groupRect.width
            // The corner opposite the dragged one stays put.
            let anchor = CGPoint(
                x: corner.edgeX < 0 ? groupRect.maxX : groupRect.minX,
                y: corner.edgeY < 0 ? groupRect.maxY : groupRect.minY
            )
            for (id, item) in start {
                cardViews[id]?.frame = Self.groupScaledFrame(item, scale: scale, anchor: anchor)
            }
            updateGroupSelectionBox()

        case .ended, .cancelled, .failed:
            guard case .resizingGroup(_, let start, _, _) = dragMode else { return }
            endGuides()
            dragMode = .none
            commitGroupGeometry(start)

        default:
            break
        }
    }

    /// Where an object goes when its group scales by `scale` about `anchor`: its visible part
    /// moves and scales with the group, and its stored frame scales by as much around it.
    private static func groupScaledFrame(_ item: GroupResizeStart, scale: CGFloat, anchor: CGPoint) -> CGRect {
        let center = CGPoint(
            x: anchor.x + (item.visible.midX - anchor.x) * scale,
            y: anchor.y + (item.visible.midY - anchor.y) * scale
        )
        // At the smallest scale, rounding must not take an object below its minimum, which
        // notes-core would reject. One already smaller doesn't shrink further.
        let width = max(item.frame.width * scale, min(item.frame.width, item.minimum.width))
        let height = max(item.frame.height * scale, min(item.frame.height, item.minimum.height))
        return CGRect(x: center.x - width / 2, y: center.y - height / 2, width: width, height: height)
    }

    private func commitGroupGeometry(_ start: [String: GroupResizeStart]) {
        let changes: [CanvasGeometryDto] = start.compactMap { id, item in
            guard let frame = cardViews[id]?.frame, frame != item.frame else { return nil }
            return CanvasGeometryDto(
                cardId: id,
                position: CanvasPositionDto(x: Double(frame.minX), y: Double(frame.minY)),
                size: CanvasSizeDto(width: Double(frame.width), height: Double(frame.height))
            )
        }
        if !changes.isEmpty, let session, (try? session.setGeometries(changes: changes)) == true {
            refreshStateFromSession()
            scheduleAutosave()
            return
        }
        for (id, item) in start {
            cardViews[id]?.frame = item.frame
        }
        updateGroupSelectionBox()
    }
}

// MARK: - Object Context Menu

extension CanvasViewController {
    /// The menu for a long-pressed (force-pressed) object, modeled on desktop's object menu.
    /// Cut, Copy, Group, Ungroup and Delete act on `selection`, the selection the menu will
    /// apply once it shows; the rest act on `card`. `worldPoint` is where the press landed,
    /// used as the Paste position.
    fileprivate func makeCardMenu(
        for cardView: CanvasCardView,
        selection: Set<String>,
        pasteAt worldPoint: CGPoint
    ) -> UIMenu {
        let card = cardView.card
        let ids = Array(selection)
        let isMissingFile = card.relativePath != nil && card.resolvedPath == nil

        // Open / Edit / Locate, plus kind-specific actions.
        var primary: [UIMenuElement] = []
        switch card.kind {
        case "text":
            primary.append(UIAction(title: "Edit text", image: UIImage(systemName: "pencil")) { [weak cardView] _ in
                cardView?.beginInlineTextEditing()
            })
        case "folder":
            let isOpen = openFolderID == card.id
            primary.append(UIAction(title: isOpen ? "Close" : "Open", image: UIImage(systemName: isOpen ? "folder" : "folder.fill")) { [weak self] _ in
                self?.toggleFolder(card.id)
            })
        case "web":
            primary.append(UIAction(title: "Open in Browser", image: UIImage(systemName: "safari")) { _ in
                guard let raw = card.url, let url = URL(string: raw) else { return }
                UIApplication.shared.open(url)
            })
            primary.append(UIAction(
                title: cardView.isWebActive ? "Unload Website" : "Load Website",
                image: UIImage(systemName: cardView.isWebActive ? "stop.circle" : "globe")
            ) { [weak cardView] _ in
                if cardView?.isWebActive == true {
                    cardView?.deactivateWebView()
                } else {
                    cardView?.activateWebView()
                }
            })
        case "link":
            primary.append(UIAction(title: "Open", image: UIImage(systemName: "arrow.up.right.square")) { _ in
                guard let raw = card.url, let url = URL(string: raw) else { return }
                UIApplication.shared.open(url)
            })
            if linkPreviewCache[card.id] == nil {
                primary.append(UIAction(title: "Load Link Preview", image: UIImage(systemName: "photo")) { [weak self, weak cardView] _ in
                    guard let self, let cardView else { return }
                    self.canvasCardViewDidRequestFetchLinkPreview(cardView)
                })
            }
        default:
            if isMissingFile {
                primary.append(UIAction(title: "Locate File…", image: UIImage(systemName: "magnifyingglass")) { [weak self] _ in
                    self?.relinkingCardID = card.id
                    self?.presentDocumentPicker(forRelink: true)
                })
            } else if let resolved = card.resolvedPath {
                primary.append(UIAction(title: "Open", image: UIImage(systemName: "arrow.up.right.square")) { [weak self] _ in
                    if card.kind == "image" || card.kind == "video" {
                        // Zooms out of the card once the menu has put it back.
                        self?.performAfterCardMenu { self?.openMediaViewer(for: card) }
                    } else {
                        self?.openCardTarget(card)
                    }
                })
                if store.canOpenInTab(path: resolved) {
                    primary.append(UIAction(title: "Open in New Tab", image: UIImage(systemName: "plus.square.on.square")) { [weak self] _ in
                        self?.openCardTarget(card, inNewTab: true)
                    })
                }
                primary.append(FilesAppRevealer.makeAction(forPath: resolved))
            }
        }
        // Folders rename their title; file-backed objects rename the file they show.
        if card.kind == "folder" || card.resolvedPath != nil {
            primary.append(UIAction(title: "Rename", image: UIImage(systemName: "pencil.line")) { [weak self] _ in
                self?.promptRenameCard(card)
            })
        }

        // Clipboard row, shown as icons across the top of the section.
        let clipboard = UIMenu(options: .displayInline, preferredElementSize: .medium, children: [
            UIAction(title: "Cut", image: UIImage(systemName: "scissors")) { [weak self] _ in
                self?.cutCardsToClipboard(ids)
            },
            UIAction(title: "Copy", image: UIImage(systemName: "doc.on.doc")) { [weak self] _ in
                self?.copyCardsToClipboard(ids)
            },
            UIAction(
                title: "Paste",
                image: UIImage(systemName: "doc.on.clipboard"),
                attributes: canPasteFromClipboard ? [] : .disabled
            ) { [weak self] _ in
                self?.pasteFromClipboard(at: worldPoint)
            },
        ])

        var organize: [UIMenuElement] = []
        if !isSelectionMode {
            organize.append(UIAction(title: "Select", image: UIImage(systemName: "checkmark.circle")) { [weak self] _ in
                self?.setSelectionMode(true)
            })
        }
        organize.append(UIAction(title: "Duplicate", image: UIImage(systemName: "square.on.square")) { [weak self] _ in
            self?.duplicateCard(card.id)
        })
        let selectedCards = canvasState?.cards.filter { selection.contains($0.id) } ?? []
        if !(selectedCards.count == 1 && selectedCards[0].kind == "folder") {
            organize.append(UIAction(title: "Group into Folder", image: UIImage(systemName: "folder.badge.plus")) { [weak self] _ in
                self?.groupSelectedCards()
            })
        }
        if selectedCards.contains(where: { $0.kind == "folder" }) {
            organize.append(UIAction(title: "Ungroup", image: UIImage(systemName: "folder.badge.minus")) { [weak self] _ in
                self?.ungroupCards(ids)
            })
        }

        let arrange = UIMenu(title: "Arrange", image: UIImage(systemName: "square.3.layers.3d"), children: [
            UIAction(title: "Bring to front", image: UIImage(systemName: "square.3.layers.3d.top.filled")) { [weak self] _ in
                self?.reorderCard(card.id, toFront: true)
            },
            UIAction(title: "Bring forward", image: UIImage(systemName: "square.2.layers.3d.top.filled")) { [weak self] _ in
                self?.reorderCardStep(card.id, forward: true)
            },
            UIAction(title: "Send backward", image: UIImage(systemName: "square.2.layers.3d.bottom.filled")) { [weak self] _ in
                self?.reorderCardStep(card.id, forward: false)
            },
            UIAction(title: "Send to back", image: UIImage(systemName: "square.3.layers.3d.bottom.filled")) { [weak self] _ in
                self?.reorderCard(card.id, toFront: false)
            },
        ])
        organize.append(arrange)

        let delete = UIAction(title: "Delete", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
            self?.removeSelectedCards(ids)
        }

        let title = ids.count > 1 ? "\(ids.count) objects" : ""
        return UIMenu(title: title, children: [
            clipboard,
            UIMenu(options: .displayInline, children: primary),
            UIMenu(options: .displayInline, children: organize),
            UIMenu(options: .displayInline, children: [delete]),
        ])
    }

    func cardMenuForTesting(cardID: String) -> UIMenu? {
        guard let cardView = cardViews[cardID] else { return nil }
        return makeCardMenu(for: cardView, selection: [cardID], pasteAt: .zero)
    }

    func folderMemberMenuForTesting(folderID: String, memberID: String) -> UIMenu? {
        guard let member = canvasState?.cards.first(where: { $0.id == memberID && $0.folderId == folderID })
        else { return nil }
        return makeFolderMemberMenu(folderID: folderID, member: member)
    }

    func groupCardsForTesting(_ cardIDs: [String]) -> String? {
        guard let session,
              let folderID = try? session.groupCards(cardIds: cardIDs, minimumWidth: 260)
        else { return nil }
        refreshStateFromSession()
        return folderID
    }

    /// The view UIKit lifts while a menu is open and shrinks back into on dismissal.
    ///
    /// An object's menu lifts a snapshot of the object at its on-screen size. Lifting the
    /// object's own view doesn't work: it lives in the zoomed `worldView`, and UIKit grows
    /// and shrinks a view from its unzoomed size, so the object balloons to 100% as the menu
    /// opens and closes. The real object is hidden while the snapshot stands in for it.
    /// The canvas menu lifts nothing: it is anchored to an invisible point where the press
    /// landed, instead of UIKit's default of lifting the whole canvas.
    fileprivate static let memberMenuPrefix = "folder-member:"

    /// The ID of the folder card whose menu `configuration` shows, if it is one.
    fileprivate static func folderMemberID(of configuration: UIContextMenuConfiguration) -> String? {
        guard let id = configuration.identifier as? String, id.hasPrefix(memberMenuPrefix) else { return nil }
        return String(id.dropFirst(memberMenuPrefix.count))
    }

    /// Lifts a card from an open folder's fan, upright and at its size on screen.
    private func folderMemberPreview(memberID: String) -> UITargetedPreview? {
        guard let folderID = openFolderID,
              let folder = cardViews[folderID]?.folderView,
              let thumbnail = folder.thumbnailView(forMemberID: memberID),
              thumbnail.window != nil
        else { return nil }
        let previewView: UIView
        let key = Self.memberMenuPrefix + memberID
        if let cached = cardMenuPreview, cached.cardID == key {
            previewView = cached.view
        } else {
            let scale = zoomScale
            let size = CGSize(width: thumbnail.bounds.width * scale, height: thumbnail.bounds.height * scale)
            guard size.width >= 1, size.height >= 1 else { return nil }
            let shadowOpacity = thumbnail.layer.shadowOpacity
            thumbnail.layer.shadowOpacity = 0
            let image = UIGraphicsImageRenderer(size: size).image { context in
                context.cgContext.scaleBy(x: scale, y: scale)
                thumbnail.layer.render(in: context.cgContext)
            }
            thumbnail.layer.shadowOpacity = shadowOpacity
            previewView = UIImageView(image: image)
            cardMenuPreview = (key, previewView)
        }
        let parameters = UIPreviewParameters()
        parameters.visiblePath = UIBezierPath(
            roundedRect: CGRect(origin: .zero, size: previewView.bounds.size),
            cornerRadius: thumbnail.cornerRadius * zoomScale
        )
        parameters.backgroundColor = .clear
        let center = thumbnail.superview?.convert(thumbnail.center, to: viewportContainer) ?? .zero
        return UITargetedPreview(
            view: previewView,
            parameters: parameters,
            target: UIPreviewTarget(container: viewportContainer, center: center)
        )
    }

    fileprivate func targetedPreview(for configuration: UIContextMenuConfiguration) -> UITargetedPreview? {
        if let memberID = Self.folderMemberID(of: configuration) {
            return folderMemberPreview(memberID: memberID)
        }
        if let id = configuration.identifier as? String {
            guard let cardView = cardViews[id], cardView.window != nil else { return nil }
            let previewView: UIView
            if let cached = cardMenuPreview, cached.cardID == id {
                previewView = cached.view
            } else {
                // A static image, so hiding the real object afterwards can't blank it.
                let scale = zoomScale
                let size = CGSize(width: cardView.bounds.width * scale, height: cardView.bounds.height * scale)
                guard size.width >= 1, size.height >= 1 else { return nil }
                let image = UIGraphicsImageRenderer(size: size).image { context in
                    context.cgContext.scaleBy(x: scale, y: scale)
                    cardView.drawHierarchy(in: cardView.bounds, afterScreenUpdates: false)
                }
                previewView = UIImageView(image: image)
                cardMenuPreview = (id, previewView)
            }
            let parameters = UIPreviewParameters()
            let visible = cardView.visibleBounds
            parameters.visiblePath = UIBezierPath(
                roundedRect: CGRect(
                    x: visible.minX * zoomScale,
                    y: visible.minY * zoomScale,
                    width: visible.width * zoomScale,
                    height: visible.height * zoomScale
                ),
                cornerRadius: cardView.cornerRadius * zoomScale
            )
            parameters.backgroundColor = .clear
            let target = UIPreviewTarget(
                container: viewportContainer,
                center: worldView.convert(cardView.center, to: viewportContainer)
            )
            return UITargetedPreview(view: previewView, parameters: parameters, target: target)
        }
        if let anchor = (configuration.identifier as? NSValue)?.cgPointValue {
            let parameters = UIPreviewParameters()
            parameters.visiblePath = UIBezierPath(rect: .zero)
            parameters.backgroundColor = .clear
            let target = UIPreviewTarget(container: viewportContainer, center: anchor)
            return UITargetedPreview(
                view: UIView(frame: CGRect(x: 0, y: 0, width: 1, height: 1)),
                parameters: parameters,
                target: target
            )
        }
        return nil
    }
}

// MARK: - Background Context Menu

extension CanvasViewController: UIContextMenuInteractionDelegate {
    func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction,
        configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
        let worldPt = screenToWorld(location)
        cardMenuPreview = nil
        // Leave long presses on text being edited (selection, loupe), a loaded website
        // (link menus) and resize handles (dragging) to those views.
        if let touched = viewportContainer.hitTest(location, with: nil),
           touched.isDescendant(of: groupSelectionView)
        {
            return nil
        }
        if let touched = viewportContainer.hitTest(location, with: nil),
           let card = cardView(containing: touched)
        {
            switch card.touchRegion(for: touched) {
            case .liveContent, .resizeHandle:
                return nil
            case .body, .control:
                break
            }
        }
        // A card in an open folder's fan has its own menu, like desktop's.
        if !isSelectionMode, let member = folderMemberHit(at: location) {
            let identifier = Self.memberMenuPrefix + member.card.id
            return UIContextMenuConfiguration(identifier: identifier as NSString, previewProvider: nil) { [weak self] _ in
                self?.makeFolderMemberMenu(folderID: member.folderID, member: member.card)
            }
        }
        // The canvas's interaction serves the object menu too, so one press shows one menu.
        // Pressing an unselected object selects only it, but not until the menu actually
        // shows (`willDisplayMenuFor`): a press that turns into a drag must not select.
        if let hit = hitCardView(at: location) {
            let cardID = hit.card.id
            // In selection mode, pressing an unselected object adds it to the selection.
            let selection = selectedCardIDs.contains(cardID)
                ? selectedCardIDs
                : (isSelectionMode ? selectedCardIDs.union([cardID]) : [cardID])
            return UIContextMenuConfiguration(identifier: cardID as NSString, previewProvider: nil) { [weak self, weak hit] _ in
                guard let self, let hit else { return nil }
                return self.makeCardMenu(for: hit, selection: selection, pasteAt: worldPt)
            }
        }
        // The press location doubles as the identifier, so the preview can anchor the menu there.
        return UIContextMenuConfiguration(identifier: NSValue(cgPoint: location), previewProvider: nil) { [weak self] _ in
            guard let self else { return nil }
            let paste = UIAction(title: "Paste Here", image: UIImage(systemName: "doc.on.clipboard")) { [weak self] _ in
                self?.pasteFromClipboard(at: worldPt)
            }
            let addMenu = self.makeAddCardMenu(at: worldPt)
            return UIMenu(children: [
                UIMenu(options: .displayInline, children: [
                    UIMenu(title: "Insert", image: UIImage(systemName: "plus"), children: addMenu.children),
                    paste,
                ]),
                UIMenu(options: .displayInline, children: self.makeSelectActions()),
                UIMenu(options: .displayInline, children: self.makeUndoRedoActions()),
            ])
        }
    }

    func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction,
        configuration: UIContextMenuConfiguration,
        highlightPreviewForItemWithIdentifier identifier: NSCopying
    ) -> UITargetedPreview? {
        targetedPreview(for: configuration)
    }

    func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction,
        configuration: UIContextMenuConfiguration,
        dismissalPreviewForItemWithIdentifier identifier: NSCopying
    ) -> UITargetedPreview? {
        targetedPreview(for: configuration)
    }

    func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction,
        willDisplayMenuFor configuration: UIContextMenuConfiguration,
        animator: UIContextMenuInteractionAnimating?
    ) {
        if Self.folderMemberID(of: configuration) != nil || configuration.identifier is String {
            cardMenuShowing = true
        }
        if let memberID = Self.folderMemberID(of: configuration) {
            // The lifted card leaves its place in the fan empty, like a card shown elsewhere on desktop.
            if let folderID = openFolderID {
                cardViews[folderID]?.folderView?.hiddenMemberID = memberID
            }
            return
        }
        guard let id = configuration.identifier as? String else { return }
        if !selectedCardIDs.contains(id) {
            if isSelectionMode {
                selectedCardIDs.insert(id)
            } else {
                selectedCardIDs = [id]
            }
            updateVisibleCardViews()
        }
        // The lifted snapshot stands in for the object, so don't show it twice.
        cardViews[id]?.alpha = 0
    }

    func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction,
        willEndFor configuration: UIContextMenuConfiguration,
        animator: UIContextMenuInteractionAnimating?
    ) {
        if Self.folderMemberID(of: configuration) != nil {
            let restore = { [weak self] in
                guard let self else { return }
                for view in self.cardViews.values {
                    view.folderView?.hiddenMemberID = nil
                }
                self.applyMediaViewerFolderHiding()
                if self.cardMenuPreview?.cardID.hasPrefix(Self.memberMenuPrefix) == true {
                    self.cardMenuPreview = nil
                }
                self.finishCardMenu()
            }
            if let animator {
                animator.addCompletion(restore)
            } else {
                restore()
            }
            return
        }
        guard let id = configuration.identifier as? String else { return }
        // Bring the object back once the snapshot has settled into its place.
        let restore = { [weak self] in
            guard let self else { return }
            self.cardViews[id]?.alpha = id == self.mediaViewerCardID ? 0 : 1
            if self.cardMenuPreview?.cardID == id {
                self.cardMenuPreview = nil
            }
            self.finishCardMenu()
        }
        if let animator {
            animator.addCompletion(restore)
        } else {
            restore()
        }
    }
}

// MARK: - PHPickerViewControllerDelegate & UIDocumentPickerDelegate

extension CanvasViewController: PHPickerViewControllerDelegate {
    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        guard !results.isEmpty else {
            // Cancelled: back to whatever it was presented from (the media picker sheet).
            picker.dismiss(animated: true)
            return
        }
        // Picked: close the photo library and the media picker sheet under it.
        dismiss(animated: true)
        let targetPoint = pendingInsertWorldPoint
        pendingInsertWorldPoint = nil
        importMedia(results.map(\.itemProvider), at: targetPoint)
    }
}

extension CanvasViewController: UIDropInteractionDelegate {
    func dropInteraction(_ interaction: UIDropInteraction, canHandle session: UIDropSession) -> Bool {
        self.session != nil && session.items.contains { Self.canImportMedia($0.itemProvider) }
    }

    func dropInteraction(_ interaction: UIDropInteraction, sessionDidUpdate session: UIDropSession) -> UIDropProposal {
        UIDropProposal(operation: .copy)
    }

    func dropInteraction(_ interaction: UIDropInteraction, performDrop session: UIDropSession) {
        let target = screenToWorld(session.location(in: viewportContainer))
        importMedia(session.items.map(\.itemProvider).filter(Self.canImportMedia), at: target)
    }

    private nonisolated static func mediaType(_ identifier: String) -> UTType? {
        guard let type = UTType(identifier),
              type.conforms(to: .movie) || type.conforms(to: .video) || type.conforms(to: .image)
        else { return nil }
        return type
    }

    private static func canImportMedia(_ provider: NSItemProvider) -> Bool {
        provider.registeredTypeIdentifiers.contains { mediaType($0) != nil || $0 == UTType.fileURL.identifier }
    }

    @discardableResult
    func importMedia(_ providers: [NSItemProvider], at targetPoint: CGPoint?) -> Task<Void, Never> {
        // Start every load before performDrop returns, while the drop grants access.
        let loads = providers.map(Self.stageMedia)
        return Task { @MainActor [weak self] in
            var paths: [String] = []
            var failure: Error?
            // Consume in source order even when iCloud finishes downloads out of order.
            for load in loads {
                for await result in load {
                    do {
                        let url = try result.get()
                        defer { try? FileManager.default.removeItem(at: url) }
                        guard let self else { continue }
                        let imported = try await store.importLocalMedia(
                            sourcePath: url.path,
                            targetDocumentPath: canvasPath
                        )
                        paths.append(imported.path)
                    } catch {
                        failure = error
                    }
                }
            }
            self?.insertFileCards(paths, at: targetPoint)
            if let failure {
                self?.showErrorAlert(title: "Media Import Failed", message: failure.localizedDescription)
            }
        }
    }

    private static func stageMedia(_ provider: NSItemProvider) -> AsyncStream<Result<URL, Error>> {
        let types = provider.registeredTypeIdentifiers.compactMap(mediaType)
        // Movies can also offer a still preview.
        let type = types.first { !$0.conforms(to: .image) } ?? types.first
        return AsyncStream { stream in
            // The provider can delete its temporary file as soon as the callback returns.
            let stage: @Sendable (URL?, Error?) -> Void = { url, error in
                stream.yield(Result {
                    guard let url, url.isFileURL else { throw error ?? CocoaError(.fileReadUnknown) }
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    let sourceType = UTType(filenameExtension: url.pathExtension).flatMap { Self.mediaType($0.identifier) }
                    guard let format = type ?? sourceType else { throw CocoaError(.fileReadUnknown) }
                    let base = FileManager.default.temporaryDirectory
                        .appendingPathComponent("canvas_import_\(UUID().uuidString)")
                    // The shared importer doesn't accept HEIC or TIFF.
                    if format.conforms(to: .image),
                       let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                       let identifier = CGImageSourceGetType(source),
                       let imageType = UTType(identifier as String),
                       [.heic, .heif, .tiff, .bmp].contains(imageType) {
                        guard let data = UIImage(contentsOfFile: url.path)?.pngData() else {
                            throw CocoaError(.fileReadCorruptFile)
                        }
                        let staged = base.appendingPathExtension("png")
                        try data.write(to: staged, options: .atomic)
                        return staged
                    }
                    let staged = base.appendingPathExtension(format.preferredFilenameExtension ?? sourceType?.preferredFilenameExtension ?? "dat")
                    try FileManager.default.copyItem(at: url, to: staged)
                    return staged
                })
                stream.finish()
            }
            if let type {
                provider.loadFileRepresentation(forTypeIdentifier: type.identifier, completionHandler: stage)
            } else {
                // Files may supply only a security-scoped file URL.
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, error in
                    stage(item as? URL ?? (item as? Data).flatMap { URL(dataRepresentation: $0, relativeTo: nil) }, error)
                }
            }
        }
    }
}

extension CanvasViewController: UIDocumentPickerDelegate {
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first else { return }
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed { url.stopAccessingSecurityScopedResource() }
        }

        if let cardID = relinkingCardID {
            relinkingCardID = nil
            guard let session else { return }
            do {
                _ = try store.bookmarkManager.withAccess(toPath: canvasPath) {
                    try session.relinkCard(cardId: cardID, filePath: url.path)
                }
                refreshStateFromSession()
                scheduleAutosave()
            } catch {
                showErrorAlert(title: "Relink Failed", message: error.localizedDescription)
            }
        } else {
            let targetPoint = pendingInsertWorldPoint
            pendingInsertWorldPoint = nil
            insertCard(.file(path: url.path), at: targetPoint)
        }
    }
}

// MARK: - NoteAttachmentsDelegate (Jump to Attachment Card)

extension CanvasViewController: NoteAttachmentsDelegate {
    func noteAttachments(_ controller: NoteAttachmentsViewController, jumpTo occurrence: AttachmentOccurrenceDto) {
        controller.dismiss(animated: true)
        guard let state = canvasState else { return }
        if let card = state.cards.first(where: { $0.id == occurrence.cardId || $0.relativePath == occurrence.reference }) {
            selectedCardIDs = [card.id]
            let center = CGPoint(x: viewportContainer.bounds.midX, y: viewportContainer.bounds.midY)
            let cardCenter = CGPoint(x: card.position.x + card.size.width / 2, y: card.position.y + card.size.height / 2)
            UIView.animate(withDuration: 0.25) {
                self.panOffset = CGPoint(
                    x: center.x - cardCenter.x * self.zoomScale,
                    y: center.y - cardCenter.y * self.zoomScale
                )
                self.applyWorldTransform()
            }
        }
    }

    func noteAttachments(_ controller: NoteAttachmentsViewController, preview attachment: GroupedAttachmentDto) {
        controller.dismiss(animated: true)
        guard !attachment.localPath.isEmpty else { return }
        let kind: EntryKindDto = attachment.isVideo ? .video : (attachment.isImage ? .image : .file)
        delegate?.canvasViewController(self, didRequestOpenFileAt: attachment.localPath, kind: kind)
    }
}
