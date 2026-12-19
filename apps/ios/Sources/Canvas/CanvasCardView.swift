import AVFoundation
import UIKit
import WebKit

/// Corner identifier for card resize handles.
enum CanvasResizeCorner: CaseIterable {
    case topLeft
    case topRight
    case bottomLeft
    case bottomRight

    var edgeX: Int32 {
        switch self {
        case .topLeft, .bottomLeft: return -1
        case .topRight, .bottomRight: return 1
        }
    }

    var edgeY: Int32 {
        switch self {
        case .topLeft, .topRight: return -1
        case .bottomLeft, .bottomRight: return 1
        }
    }
}

@MainActor
protocol CanvasCardViewDelegate: AnyObject {
    func canvasCardViewDidCommitText(_ cardView: CanvasCardView, text: String)
    func canvasCardViewDidRequestOpen(_ cardView: CanvasCardView)
    func canvasCardViewDidRequestRelink(_ cardView: CanvasCardView)
    func canvasCardViewDidRequestFetchLinkPreview(_ cardView: CanvasCardView)
    func canvasCardViewDidRequestWebActivation(_ cardView: CanvasCardView, active: Bool)
    func canvasCardView(_ cardView: CanvasCardView, didUpdateWebURL url: String)
    func canvasCardView(_ cardView: CanvasCardView, didCaptureWebSnapshot pngData: Data)
    func canvasCardView(_ cardView: CanvasCardView, didDragResizeHandle corner: CanvasResizeCorner, gesture: UIPanGestureRecognizer)
    func canvasCardViewDidUpdateMediaAspect(_ cardView: CanvasCardView)
}

/// Which part of a card a touch landed on. The canvas uses it to decide which of its own
/// gestures (pan, tap, pinch) may take the touch.
enum CanvasCardTouchRegion {
    /// The card itself: the canvas selects, moves and opens it.
    case body
    /// A resize handle of the selected card, which runs its own pan.
    case resizeHandle
    /// A button in the card. Taps go to the button; a drag still pans the canvas.
    case control
    /// Text being edited or a loaded website, which takes every touch itself.
    case liveContent
}

/// CoreAnimation-backed UIKit view representing a single `CanvasCardDto` in world coordinates.
///
/// Renders `text`, `image`, `video`, `markdown`/`note`, `link`, `web` (click-to-load
/// `WKWebView` with cached PNG snapshot at rest), and `folder` cards cleanly.
final class CanvasCardView: UIView {
    private(set) var card: CanvasCardDto
    weak var delegate: CanvasCardViewDelegate?

    var isSelectedCard: Bool = false {
        didSet {
            guard oldValue != isSelectedCard else { return }
            updateSelectionAppearance()
        }
    }

    /// Whether a selected card shows its resize handles. Off while several objects are
    /// selected, so only the selection border marks each one.
    var showsResizeHandles: Bool = true {
        didSet {
            guard oldValue != showsResizeHandles else { return }
            updateSelectionAppearance()
        }
    }

    /// The canvas zoom. Cards are drawn in canvas units and scaled by the zoom, so the
    /// selection border, resting border and resize handles divide by it to keep the same
    /// on-screen size at any zoom, like desktop.
    var canvasZoom: CGFloat = 1 {
        didSet {
            guard oldValue != canvasZoom else { return }
            surfaceView.layer.borderWidth = restingBorderWidth / chromeZoom
            missingFileView?.zoom = chromeZoom
            folderView?.canvasZoom = canvasZoom
            setNeedsLayout()
        }
    }

    private var chromeZoom: CGFloat { max(canvasZoom, 0.01) }

    /// Settings ▸ Canvas ▸ Corner Radius, as a percentage of the visible card's shorter
    /// side, so corners look the same at any size (like desktop).
    var cornerRadiusPercent: CGFloat = 5 {
        didSet {
            guard oldValue != cornerRadiusPercent else { return }
            folderView?.cornerRadiusPercent = cornerRadiusPercent
            setNeedsLayout()
        }
    }

    /// Corner radius of the visible card, in canvas units. Folders keep their own shape.
    var cornerRadius: CGFloat {
        if card.kind == "folder" { return Self.folderCornerRadius }
        let visible = visibleBounds
        return max(0, cornerRadiusPercent / 100 * min(visible.width, visible.height))
    }

    private static let folderCornerRadius: CGFloat = 12

    /// On-screen sizes, in points, of the chrome that ignores zoom.
    private static let restingBorderWidth: CGFloat = 1
    /// A missing file's amber border is a little heavier, like desktop's, so it stands out.
    private static let missingBorderWidth: CGFloat = 1.5
    fileprivate static let selectionBorderWidth: CGFloat = 2
    fileprivate static let handleDotSize: CGFloat = 12
    /// The touch area of a resize handle, centred on its corner.
    fileprivate static let handleTouchSize: CGFloat = 44

    private(set) var isEditingText = false
    private(set) var isWebActive = false

    private let surfaceView = UIView()
    private let contentContainer = UIView()
    private let selectionBorder = CAShapeLayer()
    private var resizeHandles: [CanvasResizeCorner: UIView] = [:]

    // Text card
    private var textView: UITextView?

    // Image / video / web snapshot
    private var imageView: UIImageView?
    private var videoBadgeView: UIView?
    private var mediaLoadTask: Task<Void, Never>?
    private var loadedMediaKey: String?

    /// Width over height of an image or video card's media, once known. Like desktop, the
    /// card shows its media whole: everything visible (surface, border, selection, handles,
    /// touch area) is the largest rect of this aspect centred in the card's stored frame.
    private(set) var mediaAspect: CGFloat? {
        didSet {
            guard oldValue != mediaAspect else { return }
            setNeedsLayout()
            delegate?.canvasCardViewDidUpdateMediaAspect(self)
        }
    }

    /// The part of `bounds` the card draws in. See `mediaAspect`.
    var visibleBounds: CGRect { Self.visibleRect(of: bounds, aspect: mediaAspect) }

    /// The visible part of a card whose frame (in its superview) is `frame`.
    func visibleFrame(for frame: CGRect) -> CGRect { Self.visibleRect(of: frame, aspect: mediaAspect) }

    /// The largest rect of `aspect` centred in `rect`, or `rect` itself when there is none.
    static func visibleRect(of rect: CGRect, aspect: CGFloat?) -> CGRect {
        guard let aspect, aspect > 0, aspect.isFinite, rect.width > 0, rect.height > 0 else { return rect }
        let width = min(rect.width, rect.height * aspect)
        let height = min(rect.height, rect.width / aspect)
        return CGRect(x: rect.midX - width / 2, y: rect.midY - height / 2, width: width, height: height)
    }

    // Stands in for a card whose file is gone.
    private var missingFileView: CanvasMissingFileView?

    // Markdown / link / folder views
    private var headerLabel: UILabel?
    private var bodyLabel: UILabel?
    private var footerLabel: UILabel?
    private var actionButton: UIButton?
    private var iconView: UIImageView?

    // Click-to-load WKWebView
    private var webView: WKWebView?
    private var webBar: UIView?
    private var webURLLabel: UILabel?

    /// A folder draws itself, with its cards fanning out above it when it opens.
    private(set) var folderView: CanvasFolderView?

    private var cachedExcerpt: String?
    private var cachedLinkPreview: CachedLinkPreviewDto?
    private var cachedWebPreviewPath: String?

    init(card: CanvasCardDto) {
        self.card = card
        super.init(frame: CGRect(
            x: card.position.x,
            y: card.position.y,
            width: card.size.width,
            height: card.size.height
        ))
        setupChrome()
        rebuildContentForKind()
        applyCardVisuals()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    deinit {
        mediaLoadTask?.cancel()
    }

    // MARK: - Setup

    private func setupChrome() {
        clipsToBounds = false
        backgroundColor = .clear

        // Framed and rounded in `layoutSubviews`, to the visible part of the card.
        surfaceView.layer.cornerCurve = .continuous
        surfaceView.layer.borderWidth = restingBorderWidth
        surfaceView.clipsToBounds = true
        addSubview(surfaceView)

        contentContainer.translatesAutoresizingMaskIntoConstraints = false
        surfaceView.addSubview(contentContainer)

        NSLayoutConstraint.activate([
            contentContainer.topAnchor.constraint(equalTo: surfaceView.topAnchor),
            contentContainer.leadingAnchor.constraint(equalTo: surfaceView.leadingAnchor),
            contentContainer.trailingAnchor.constraint(equalTo: surfaceView.trailingAnchor),
            contentContainer.bottomAnchor.constraint(equalTo: surfaceView.bottomAnchor),
        ])

        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOffset = CGSize(width: 0, height: 3)
        layer.shadowRadius = 10
        layer.shadowOpacity = 0.08

        selectionBorder.fillColor = UIColor.clear.cgColor
        selectionBorder.lineWidth = Self.selectionBorderWidth
        selectionBorder.isHidden = true
        layer.addSublayer(selectionBorder)

        for corner in CanvasResizeCorner.allCases {
            let handle = Self.makeResizeHandle(accent: tintColor)
            let pan = UIPanGestureRecognizer(target: self, action: #selector(handleResizePan(_:)))
            handle.addGestureRecognizer(pan)
            addSubview(handle)
            resizeHandles[corner] = handle
        }

        let pointer = UIPointerInteraction(delegate: self)
        surfaceView.addInteraction(pointer)

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in
            self.applyCardVisuals()
            self.updateSelectionAppearance()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if let folderView {
            // Bounds and center, since the folder scales itself in when it is created.
            folderView.bounds = CGRect(origin: .zero, size: bounds.size)
            folderView.center = CGPoint(x: bounds.midX, y: bounds.midY)
        }
        let visible = visibleBounds
        let radius = cornerRadius
        surfaceView.frame = visible
        surfaceView.layer.cornerRadius = radius
        // Sublayer changes would otherwise animate implicitly, lagging behind a resize or zoom.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // The selection border sits just outside the card, a constant 2 points on screen.
        let borderWidth = Self.selectionBorderWidth / chromeZoom
        let borderPath = UIBezierPath(
            roundedRect: visible.insetBy(dx: -borderWidth / 2, dy: -borderWidth / 2),
            cornerRadius: radius + borderWidth / 2
        )
        selectionBorder.path = borderPath.cgPath
        selectionBorder.lineWidth = borderWidth
        selectionBorder.frame = bounds
        layer.shadowPath = UIBezierPath(roundedRect: visible, cornerRadius: radius).cgPath
        CATransaction.commit()

        let handleScale = CGAffineTransform(scaleX: 1 / chromeZoom, y: 1 / chromeZoom)
        for (corner, handle) in resizeHandles {
            handle.transform = handleScale
            handle.center = cornerPoint(corner)
        }
    }

    /// A resize handle: a round dot in a square touch area, sized in screen points (the owner
    /// scales it by 1 / zoom). The dot has tag 99, for recolouring its border.
    fileprivate static func makeResizeHandle(accent: UIColor) -> UIView {
        let touch = handleTouchSize
        let handle = UIView(frame: CGRect(x: 0, y: 0, width: touch, height: touch))
        handle.backgroundColor = .clear
        handle.isHidden = true

        let dotSize = handleDotSize
        let dot = UIView(frame: CGRect(
            x: (touch - dotSize) / 2,
            y: (touch - dotSize) / 2,
            width: dotSize,
            height: dotSize
        ))
        dot.backgroundColor = .systemBackground
        dot.layer.cornerRadius = dotSize / 2
        dot.layer.borderWidth = 2
        dot.layer.shadowColor = UIColor.black.cgColor
        dot.layer.shadowOpacity = 0.2
        dot.layer.shadowRadius = 2
        dot.layer.shadowOffset = CGSize(width: 0, height: 1)
        dot.layer.borderColor = accent.cgColor
        dot.isUserInteractionEnabled = false
        dot.tag = 99
        handle.addSubview(dot)
        return handle
    }

    /// The handle among `handles` (centred on `corners`, in canvas units) whose touch area,
    /// a square measured in screen points around its corner, holds `point`; the nearest when
    /// several do. The areas shrink on a box that is small on screen, so its middle can still
    /// be grabbed.
    fileprivate static func handle(
        at point: CGPoint,
        in handles: [CanvasResizeCorner: UIView],
        corners: (CanvasResizeCorner) -> CGPoint,
        box: CGRect,
        zoom: CGFloat
    ) -> UIView? {
        let shortSide = min(box.width, box.height) * zoom
        let reach = min(handleTouchSize / 2, max(handleDotSize, shortSide / 3))
        var best: (handle: UIView, distance: CGFloat)?
        for (corner, handle) in handles where !handle.isHidden {
            let corner = corners(corner)
            let dx = abs(point.x - corner.x) * zoom
            let dy = abs(point.y - corner.y) * zoom
            guard dx <= reach, dy <= reach else { continue }
            let distance = max(dx, dy)
            if best == nil || distance < best!.distance {
                best = (handle, distance)
            }
        }
        return best?.handle
    }

    private func cornerPoint(_ corner: CanvasResizeCorner) -> CGPoint {
        let visible = visibleBounds
        return CGPoint(
            x: corner.edgeX < 0 ? visible.minX : visible.maxX,
            y: corner.edgeY < 0 ? visible.minY : visible.maxY
        )
    }

    /// Only the visible part of the card takes touches; around a media card's letterboxed
    /// media they go to whatever is underneath, like desktop.
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        if let folderView {
            return folderView.containsInteractivePoint(convert(point, to: folderView))
        }
        return visibleBounds.contains(point)
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if let handle = resizeHandle(at: point) {
            return handle
        }
        // A handle view's frame can reach further than `resizeHandle(at:)` allows on a card
        // that is small on screen. There, the touch belongs to the card rather than the handle.
        let hit = super.hitTest(point, with: event)
        if let hit, resizeHandles.values.contains(where: { hit.isDescendant(of: $0) }) {
            return visibleBounds.contains(point) ? self : nil
        }
        return hit
    }

    /// The selected card's resize handle under `point` (in this view's coordinates). Each
    /// handle's touch area is a square around its corner, measured in screen points so it is
    /// as easy to hit at any zoom. On a card that is small on screen the areas shrink, so the
    /// middle of the card can still be grabbed to move it.
    func resizeHandle(at point: CGPoint) -> UIView? {
        guard isSelectedCard, showsResizeHandles else { return nil }
        return Self.handle(
            at: point,
            in: resizeHandles,
            corners: cornerPoint,
            box: visibleBounds,
            zoom: chromeZoom
        )
    }

    /// Classifies a touch whose hit-test view is `view`, a descendant of this card.
    func touchRegion(for view: UIView) -> CanvasCardTouchRegion {
        if resizeHandles.values.contains(where: { view.isDescendant(of: $0) }) {
            return .resizeHandle
        }
        if isEditingText, let textView, view.isDescendant(of: textView) {
            return .liveContent
        }
        if isWebActive, let webView, view.isDescendant(of: webView) {
            return .liveContent
        }
        var current: UIView? = view
        while let candidate = current, candidate !== self {
            if candidate is UIControl {
                return .control
            }
            current = candidate.superview
        }
        return .body
    }

    // MARK: - Updating State

    func update(
        card newCard: CanvasCardDto,
        excerpt: String? = nil,
        linkPreview: CachedLinkPreviewDto? = nil,
        webPreviewPath: String? = nil
    ) {
        let kindChanged = card.kind != newCard.kind
        let resolvedChanged = card.resolvedPath != newCard.resolvedPath
        self.card = newCard
        if let excerpt { self.cachedExcerpt = excerpt }
        if let linkPreview { self.cachedLinkPreview = linkPreview }
        self.cachedWebPreviewPath = webPreviewPath

        if !isEditingText {
            frame = CGRect(
                x: newCard.position.x,
                y: newCard.position.y,
                width: newCard.size.width,
                height: newCard.size.height
            )
        }

        if kindChanged || resolvedChanged {
            rebuildContentForKind()
        }
        applyCardVisuals()
    }

    func beginInlineTextEditing() {
        guard card.kind == "text", let textView else { return }
        isEditingText = true
        textView.isEditable = true
        textView.isSelectable = true
        textView.isUserInteractionEnabled = true
        textView.becomeFirstResponder()
    }

    func endInlineTextEditing() {
        guard isEditingText, let textView else { return }
        isEditingText = false
        textView.resignFirstResponder()
        textView.isEditable = false
        textView.isSelectable = false
        textView.isUserInteractionEnabled = false
        let updated = textView.text ?? ""
        if updated != (card.markdownSource ?? "") {
            delegate?.canvasCardViewDidCommitText(self, text: updated)
        }
    }

    func activateWebView() {
        guard card.kind == "web", !isWebActive else { return }
        guard let rawURL = card.url, let url = URL(string: rawURL) else { return }
        isWebActive = true
        rebuildContentForKind()
        applyCardVisuals()
        webView?.load(URLRequest(url: url))
        delegate?.canvasCardViewDidRequestWebActivation(self, active: true)
    }

    func deactivateWebView() {
        guard card.kind == "web", isWebActive else { return }
        let activeWeb = webView
        if let activeWeb {
            let config = WKSnapshotConfiguration()
            config.snapshotWidth = NSNumber(value: Double(max(200, min(800, bounds.width))))
            activeWeb.takeSnapshot(with: config) { [weak self] image, _ in
                guard let self, let png = image?.pngData() else { return }
                Task { @MainActor in
                    self.delegate?.canvasCardView(self, didCaptureWebSnapshot: png)
                }
            }
        }
        isWebActive = false
        webView?.navigationDelegate = nil
        webView = nil
        webBar = nil
        webURLLabel = nil
        rebuildContentForKind()
        applyCardVisuals()
        delegate?.canvasCardViewDidRequestWebActivation(self, active: false)
    }

    // MARK: - Kind-Specific Content

    private func clearContent() {
        mediaLoadTask?.cancel()
        mediaLoadTask = nil
        loadedMediaKey = nil
        contentContainer.subviews.forEach { $0.removeFromSuperview() }
        textView = nil
        imageView = nil
        videoBadgeView = nil
        headerLabel = nil
        bodyLabel = nil
        footerLabel = nil
        actionButton = nil
        iconView = nil
        webView = nil
        webBar = nil
        webURLLabel = nil
        missingFileView = nil
        folderView?.removeFromSuperview()
        folderView = nil
    }

    private func rebuildContentForKind() {
        clearContent()
        mediaAspect = initialMediaAspect()

        switch card.kind {
        case "text":
            let tv = UITextView()
            tv.translatesAutoresizingMaskIntoConstraints = false
            tv.backgroundColor = .clear
            tv.textContainerInset = UIEdgeInsets(top: 14, left: 12, bottom: 14, right: 12)
            tv.isEditable = false
            tv.isSelectable = false
            tv.isUserInteractionEnabled = false
            tv.delegate = self
            contentContainer.addSubview(tv)
            NSLayoutConstraint.activate([
                tv.topAnchor.constraint(equalTo: contentContainer.topAnchor),
                tv.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor),
                tv.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor),
                tv.bottomAnchor.constraint(equalTo: contentContainer.bottomAnchor),
            ])
            textView = tv

        case "image", "video":
            if card.resolvedPath == nil {
                buildMissingFileContent()
            } else {
                let iv = UIImageView()
                iv.translatesAutoresizingMaskIntoConstraints = false
                iv.contentMode = .scaleAspectFill
                iv.clipsToBounds = true
                iv.backgroundColor = .tertiarySystemBackground
                contentContainer.addSubview(iv)
                NSLayoutConstraint.activate([
                    iv.topAnchor.constraint(equalTo: contentContainer.topAnchor),
                    iv.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor),
                    iv.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor),
                    iv.bottomAnchor.constraint(equalTo: contentContainer.bottomAnchor),
                ])
                imageView = iv

                if card.kind == "video" {
                    let badge = VideoPlayBadgeView(effect: UIBlurEffect(style: .systemUltraThinMaterialDark))
                    badge.translatesAutoresizingMaskIntoConstraints = false
                    badge.clipsToBounds = true
                    let play = UIImageView(image: UIImage(systemName: "play.fill"))
                    play.translatesAutoresizingMaskIntoConstraints = false
                    play.contentMode = .scaleAspectFit
                    play.tintColor = .white
                    badge.contentView.addSubview(play)
                    contentContainer.addSubview(badge)
                    // Sized in canvas units, so it zooms with the card: a quarter of the card's
                    // shorter side, at most 120. Larger than desktop's glyph, to suit a touch screen.
                    let preferredSize = badge.widthAnchor.constraint(equalToConstant: 120)
                    preferredSize.priority = .defaultHigh
                    NSLayoutConstraint.activate([
                        preferredSize,
                        badge.widthAnchor.constraint(lessThanOrEqualToConstant: 120),
                        badge.widthAnchor.constraint(lessThanOrEqualTo: contentContainer.widthAnchor, multiplier: 0.25),
                        badge.widthAnchor.constraint(lessThanOrEqualTo: contentContainer.heightAnchor, multiplier: 0.25),
                        badge.heightAnchor.constraint(equalTo: badge.widthAnchor),
                        badge.centerXAnchor.constraint(equalTo: contentContainer.centerXAnchor),
                        badge.centerYAnchor.constraint(equalTo: contentContainer.centerYAnchor),
                        play.widthAnchor.constraint(equalTo: badge.widthAnchor, multiplier: 0.4),
                        play.heightAnchor.constraint(equalTo: play.widthAnchor),
                        // Nudged right so the triangle looks centred in the circle.
                        NSLayoutConstraint(item: play, attribute: .centerX, relatedBy: .equal,
                                           toItem: badge.contentView, attribute: .centerX, multiplier: 1.08, constant: 0),
                        play.centerYAnchor.constraint(equalTo: badge.contentView.centerYAnchor),
                    ])
                    videoBadgeView = badge
                }
            }

        case "markdown", "note":
            if card.resolvedPath == nil {
                buildMissingFileContent()
            } else {
                let stack = UIStackView()
                stack.translatesAutoresizingMaskIntoConstraints = false
                stack.axis = .vertical
                stack.spacing = 8
                stack.isLayoutMarginsRelativeArrangement = true
                stack.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 14, leading: 14, bottom: 14, trailing: 14)

                let titleRow = UIStackView()
                titleRow.axis = .horizontal
                titleRow.alignment = .center
                titleRow.spacing = 6

                let icon = UIImageView(image: UIImage(systemName: "doc.text"))
                icon.tintColor = .secondaryLabel
                icon.setContentHuggingPriority(.required, for: .horizontal)
                iconView = icon

                let title = UILabel()
                title.font = .systemFont(ofSize: 15, weight: .semibold)
                title.textColor = .label
                title.numberOfLines = 2
                headerLabel = title

                titleRow.addArrangedSubview(icon)
                titleRow.addArrangedSubview(title)

                let body = UILabel()
                body.font = .systemFont(ofSize: 13)
                body.textColor = .secondaryLabel
                body.numberOfLines = 0
                bodyLabel = body

                stack.addArrangedSubview(titleRow)
                stack.addArrangedSubview(body)
                stack.addArrangedSubview(UIView())
                contentContainer.addSubview(stack)
                NSLayoutConstraint.activate([
                    stack.topAnchor.constraint(equalTo: contentContainer.topAnchor),
                    stack.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor),
                    stack.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor),
                    stack.bottomAnchor.constraint(equalTo: contentContainer.bottomAnchor),
                ])
            }

        case "link":
            let stack = UIStackView()
            stack.translatesAutoresizingMaskIntoConstraints = false
            stack.axis = .vertical
            stack.spacing = 6
            stack.isLayoutMarginsRelativeArrangement = true
            stack.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 12, leading: 14, bottom: 12, trailing: 14)

            let iv = UIImageView()
            iv.contentMode = .scaleAspectFill
            iv.clipsToBounds = true
            iv.layer.cornerRadius = 8
            iv.isHidden = true
            iv.heightAnchor.constraint(equalToConstant: 88).isActive = true
            imageView = iv

            let title = UILabel()
            title.font = .systemFont(ofSize: 14, weight: .semibold)
            title.textColor = .label
            title.numberOfLines = 2
            headerLabel = title

            let desc = UILabel()
            desc.font = .systemFont(ofSize: 12)
            desc.textColor = .secondaryLabel
            desc.numberOfLines = 3
            bodyLabel = desc

            let host = UILabel()
            host.font = .systemFont(ofSize: 11, weight: .medium)
            host.textColor = .tertiaryLabel
            host.lineBreakMode = .byTruncatingMiddle
            footerLabel = host

            var btnConfig = UIButton.Configuration.tinted()
            btnConfig.title = "Load Link Preview"
            btnConfig.buttonSize = .mini
            btnConfig.cornerStyle = .capsule
            let btn = UIButton(configuration: btnConfig, primaryAction: UIAction { [weak self] _ in
                guard let self else { return }
                self.delegate?.canvasCardViewDidRequestFetchLinkPreview(self)
            })
            actionButton = btn

            stack.addArrangedSubview(iv)
            stack.addArrangedSubview(title)
            stack.addArrangedSubview(desc)
            stack.addArrangedSubview(host)
            stack.addArrangedSubview(btn)
            stack.addArrangedSubview(UIView())
            contentContainer.addSubview(stack)
            NSLayoutConstraint.activate([
                stack.topAnchor.constraint(equalTo: contentContainer.topAnchor),
                stack.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor),
                stack.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor),
                stack.bottomAnchor.constraint(equalTo: contentContainer.bottomAnchor),
            ])

        case "web":
            if isWebActive {
                let bar = UIView()
                bar.translatesAutoresizingMaskIntoConstraints = false
                bar.backgroundColor = .secondarySystemBackground

                let label = UILabel()
                label.translatesAutoresizingMaskIntoConstraints = false
                label.font = .systemFont(ofSize: 12, weight: .medium)
                label.textColor = .secondaryLabel
                label.lineBreakMode = .byTruncatingMiddle
                webURLLabel = label

                let closeBtn = UIButton(type: .system, primaryAction: UIAction(image: UIImage(systemName: "xmark.circle.fill")) { [weak self] _ in
                    self?.deactivateWebView()
                })
                closeBtn.translatesAutoresizingMaskIntoConstraints = false
                closeBtn.tintColor = .secondaryLabel

                let reloadBtn = UIButton(type: .system, primaryAction: UIAction(image: UIImage(systemName: "arrow.clockwise")) { [weak self] _ in
                    self?.webView?.reload()
                })
                reloadBtn.translatesAutoresizingMaskIntoConstraints = false
                reloadBtn.tintColor = .secondaryLabel

                bar.addSubview(label)
                bar.addSubview(reloadBtn)
                bar.addSubview(closeBtn)

                let config = WKWebViewConfiguration()
                config.allowsInlineMediaPlayback = true
                let wk = WKWebView(frame: .zero, configuration: config)
                wk.translatesAutoresizingMaskIntoConstraints = false
                wk.navigationDelegate = self
                wk.allowsBackForwardNavigationGestures = true
                webView = wk
                webBar = bar

                contentContainer.addSubview(bar)
                contentContainer.addSubview(wk)

                NSLayoutConstraint.activate([
                    bar.topAnchor.constraint(equalTo: contentContainer.topAnchor),
                    bar.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor),
                    bar.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor),
                    bar.heightAnchor.constraint(equalToConstant: 36),

                    label.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 10),
                    label.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
                    label.trailingAnchor.constraint(lessThanOrEqualTo: reloadBtn.leadingAnchor, constant: -6),

                    closeBtn.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -8),
                    closeBtn.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
                    closeBtn.widthAnchor.constraint(equalToConstant: 28),
                    closeBtn.heightAnchor.constraint(equalToConstant: 28),

                    reloadBtn.trailingAnchor.constraint(equalTo: closeBtn.leadingAnchor, constant: -4),
                    reloadBtn.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
                    reloadBtn.widthAnchor.constraint(equalToConstant: 28),
                    reloadBtn.heightAnchor.constraint(equalToConstant: 28),

                    wk.topAnchor.constraint(equalTo: bar.bottomAnchor),
                    wk.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor),
                    wk.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor),
                    wk.bottomAnchor.constraint(equalTo: contentContainer.bottomAnchor),
                ])
            } else {
                let iv = UIImageView()
                iv.translatesAutoresizingMaskIntoConstraints = false
                iv.contentMode = .scaleAspectFill
                iv.clipsToBounds = true
                iv.backgroundColor = .tertiarySystemBackground
                contentContainer.addSubview(iv)
                imageView = iv

                let overlay = UIVisualEffectView(effect: UIBlurEffect(style: .systemThinMaterial))
                overlay.translatesAutoresizingMaskIntoConstraints = false
                overlay.layer.cornerRadius = 12
                overlay.clipsToBounds = true

                let stack = UIStackView()
                stack.translatesAutoresizingMaskIntoConstraints = false
                stack.axis = .vertical
                stack.alignment = .center
                stack.spacing = 6
                stack.isLayoutMarginsRelativeArrangement = true
                stack.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16)

                let globe = UIImageView(image: UIImage(systemName: "globe"))
                globe.tintColor = .secondaryLabel
                iconView = globe

                let host = UILabel()
                host.font = .systemFont(ofSize: 13, weight: .semibold)
                host.textColor = .label
                host.lineBreakMode = .byTruncatingMiddle
                headerLabel = host

                var btnConfig = UIButton.Configuration.filled()
                btnConfig.title = "Load Website"
                btnConfig.buttonSize = .small
                btnConfig.cornerStyle = .capsule
                let loadBtn = UIButton(configuration: btnConfig, primaryAction: UIAction { [weak self] _ in
                    self?.activateWebView()
                })
                actionButton = loadBtn

                stack.addArrangedSubview(globe)
                stack.addArrangedSubview(host)
                stack.addArrangedSubview(loadBtn)
                overlay.contentView.addSubview(stack)
                contentContainer.addSubview(overlay)

                NSLayoutConstraint.activate([
                    iv.topAnchor.constraint(equalTo: contentContainer.topAnchor),
                    iv.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor),
                    iv.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor),
                    iv.bottomAnchor.constraint(equalTo: contentContainer.bottomAnchor),

                    overlay.centerXAnchor.constraint(equalTo: contentContainer.centerXAnchor),
                    overlay.centerYAnchor.constraint(equalTo: contentContainer.centerYAnchor),
                    overlay.widthAnchor.constraint(lessThanOrEqualTo: contentContainer.widthAnchor, constant: -24),

                    stack.topAnchor.constraint(equalTo: overlay.contentView.topAnchor),
                    stack.leadingAnchor.constraint(equalTo: overlay.contentView.leadingAnchor),
                    stack.trailingAnchor.constraint(equalTo: overlay.contentView.trailingAnchor),
                    stack.bottomAnchor.constraint(equalTo: overlay.contentView.bottomAnchor),
                ])
            }

        case "folder":
            let folder = CanvasFolderView(frame: CGRect(origin: .zero, size: bounds.size))
            folder.canvasZoom = canvasZoom
            folder.cornerRadiusPercent = cornerRadiusPercent
            folder.isSelected = isSelectedCard
            // Above the (hidden) surface, below the selection border and resize handles.
            insertSubview(folder, aboveSubview: surfaceView)
            folderView = folder

        default:
            buildMissingFileContent()
        }
    }

    private var isFileMissing: Bool { missingFileView != nil }

    /// The media's aspect before its preview loads: from the preview cache if it is there,
    /// else 16:9 for a video, like desktop's poster placeholder. None for an image yet, nor
    /// for a missing file, whose placeholder fills the whole card.
    private func initialMediaAspect() -> CGFloat? {
        guard card.kind == "image" || card.kind == "video", let path = card.resolvedPath else { return nil }
        let isVideo = card.kind == "video"
        if let cached = MediaFileLoader.cachedPreview(forKey: Self.mediaKey(path: path, isVideo: isVideo)),
           let aspect = Self.aspect(of: cached.naturalSize)
        {
            return aspect
        }
        return isVideo ? 16.0 / 9.0 : nil
    }

    private static func mediaKey(path: String, isVideo: Bool) -> String { "\(path)#\(isVideo)" }

    private static func aspect(of size: CGSize) -> CGFloat? {
        guard size.width > 0, size.height > 0 else { return nil }
        let aspect = abs(size.width) / abs(size.height)
        return aspect.isFinite ? aspect : nil
    }

    private var restingBorderWidth: CGFloat {
        isFileMissing ? Self.missingBorderWidth : Self.restingBorderWidth
    }

    private func buildMissingFileContent() {
        let view = CanvasMissingFileView()
        view.translatesAutoresizingMaskIntoConstraints = false
        view.zoom = chromeZoom
        contentContainer.addSubview(view)
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: contentContainer.topAnchor),
            view.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor),
            view.bottomAnchor.constraint(equalTo: contentContainer.bottomAnchor),
        ])
        missingFileView = view
    }

    // MARK: - Visual Styling

    private func applyCardVisuals() {
        let customBg = card.backgroundColor.flatMap(AppAppearance.rawColor(hex:))
        let customBorder = card.borderColor.flatMap(AppAppearance.rawColor(hex:))

        // A folder has no card behind it, only its own shape.
        surfaceView.isHidden = folderView != nil
        layer.shadowOpacity = folderView != nil ? 0 : 0.08
        surfaceView.backgroundColor = customBg ?? .secondarySystemGroupedBackground
        let defaultBorder = UIColor.separator.resolvedColor(with: traitCollection)
        surfaceView.layer.borderColor = (customBorder ?? defaultBorder).cgColor
        surfaceView.layer.borderWidth = restingBorderWidth / chromeZoom

        if let missingFileView {
            // Like desktop, a missing file ignores the card's own colours so it always reads as missing.
            let base = UIColor.secondarySystemGroupedBackground.resolvedColor(with: traitCollection)
            let warning = CanvasMissingFileView.warningColor.resolvedColor(with: traitCollection)
            let isDark = traitCollection.userInterfaceStyle == .dark
            surfaceView.backgroundColor = base.blended(with: warning, fraction: isDark ? 0.09 : 0.07)
            surfaceView.layer.borderColor = warning.withAlphaComponent(0.6).cgColor
            let baseName = card.referenceBaseName.isEmpty
                ? (card.title?.isEmpty == false ? card.title! : "")
                : card.referenceBaseName
            missingFileView.setName(baseName: baseName, visibleExtension: card.referenceExtension)
            return
        }

        switch card.kind {
        case "text":
            let fontSize = CGFloat(card.fontSizePoints ?? 15.0)
            textView?.font = .systemFont(ofSize: max(11, min(48, fontSize)))
            if let customBg {
                textView?.textColor = AppAppearance.contrastingForeground(on: customBg, traitCollection: traitCollection)
            } else {
                textView?.textColor = .label
            }
            if !isEditingText {
                textView?.text = card.markdownSource ?? ""
            }

        case "image", "video":
            if let path = card.resolvedPath {
                loadMediaPreviewIfNeeded(path: path, isVideo: card.kind == "video")
            }

        case "markdown", "note":
            if let path = card.resolvedPath {
                let fallback = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
                headerLabel?.text = card.title?.isEmpty == false ? card.title : fallback
                bodyLabel?.text = cachedExcerpt?.isEmpty == false ? cachedExcerpt : "Double-tap to open note"
                let fontSize = CGFloat(card.fontSizePoints ?? 13.0)
                bodyLabel?.font = .systemFont(ofSize: max(10, min(28, fontSize)))
            }

        case "link":
            let rawURL = card.url ?? ""
            let host = URL(string: rawURL)?.host ?? rawURL
            if let preview = cachedLinkPreview {
                headerLabel?.text = preview.title.isEmpty ? (card.title ?? host) : preview.title
                bodyLabel?.text = rawURL
                bodyLabel?.isHidden = rawURL.isEmpty
                footerLabel?.text = preview.website.isEmpty ? host : preview.website
                actionButton?.isHidden = true
                if let imagePath = preview.imagePath, !imagePath.isEmpty {
                    imageView?.isHidden = false
                    loadMediaPreviewIfNeeded(path: imagePath, isVideo: false)
                }
            } else {
                headerLabel?.text = card.title?.isEmpty == false ? card.title : host
                bodyLabel?.text = rawURL
                bodyLabel?.isHidden = rawURL.isEmpty
                footerLabel?.text = host
                actionButton?.isHidden = false
            }

        case "web":
            let rawURL = card.url ?? ""
            let host = URL(string: rawURL)?.host ?? rawURL
            if isWebActive {
                webURLLabel?.text = webView?.url?.absoluteString ?? rawURL
            } else {
                headerLabel?.text = card.title?.isEmpty == false ? card.title : host
                if let snapshotPath = cachedWebPreviewPath {
                    loadMediaPreviewIfNeeded(path: snapshotPath, isVideo: false)
                }
            }

        default:
            break
        }
    }

    private func loadMediaPreviewIfNeeded(path: String, isVideo: Bool) {
        let key = Self.mediaKey(path: path, isVideo: isVideo)
        guard loadedMediaKey != key else { return }
        loadedMediaKey = key
        mediaLoadTask?.cancel()
        mediaLoadTask = Task { @MainActor [weak self] in
            guard let self else { return }
            if let preview = try? await MediaFileLoader.loadPreview(
                atPath: path,
                isVideo: isVideo,
                maxPixelSize: 800,
                cacheKey: key
            ) {
                if !Task.isCancelled {
                    self.imageView?.image = preview.image
                    if self.card.kind == "image" || self.card.kind == "video",
                       let aspect = Self.aspect(of: preview.naturalSize) ?? Self.aspect(of: preview.image.size)
                    {
                        self.mediaAspect = aspect
                    }
                }
            }
        }
    }

    private func updateSelectionAppearance() {
        let accent = (tintColor ?? .systemBlue).resolvedColor(with: traitCollection)
        selectionBorder.strokeColor = accent.cgColor
        // A selected folder highlights its front and name instead.
        selectionBorder.isHidden = !isSelectedCard || folderView != nil
        folderView?.isSelected = isSelectedCard
        for handle in resizeHandles.values {
            handle.isHidden = !(isSelectedCard && showsResizeHandles)
            if let dot = handle.viewWithTag(99) {
                dot.layer.borderColor = accent.cgColor
            }
        }
    }

    @objc private func handleResizePan(_ gesture: UIPanGestureRecognizer) {
        guard let handle = gesture.view,
              let corner = resizeHandles.first(where: { $0.value === handle })?.key
        else {
            return
        }
        delegate?.canvasCardView(self, didDragResizeHandle: corner, gesture: gesture)
    }
}

extension CanvasCardView: UITextViewDelegate {
    func textViewDidEndEditing(_ textView: UITextView) {
        endInlineTextEditing()
    }
}

extension CanvasCardView: WKNavigationDelegate {
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard let urlString = webView.url?.absoluteString else { return }
        webURLLabel?.text = urlString
        if urlString != card.url {
            delegate?.canvasCardView(self, didUpdateWebURL: urlString)
        }
    }
}

extension CanvasCardView: UIPointerInteractionDelegate {
    func pointerInteraction(_ interaction: UIPointerInteraction, styleFor region: UIPointerRegion) -> UIPointerStyle? {
        UIPointerStyle(effect: .highlight(UITargetedPreview(view: surfaceView)))
    }
}

/// The box around several selected objects, with a resize handle at each corner: dragging
/// one scales the whole selection about the opposite corner. It sits in the canvas's world
/// view like the cards, and divides its outline and handles by the zoom so they keep the
/// same size on screen. Only the handles take touches; everything inside goes to the cards.
final class CanvasGroupSelectionView: UIView {
    /// Called for each step of a handle's drag.
    var onDragHandle: ((CanvasResizeCorner, UIPanGestureRecognizer) -> Void)?

    /// The canvas zoom, for the on-screen size of the outline and handles.
    var canvasZoom: CGFloat = 1 {
        didSet {
            guard oldValue != canvasZoom else { return }
            setNeedsLayout()
        }
    }

    /// The selected objects' visible bounds, in canvas units. The box is drawn a little outside.
    var selectionRect: CGRect = .zero {
        didSet {
            guard oldValue != selectionRect else { return }
            frame = selectionRect
            setNeedsLayout()
        }
    }

    /// The gap between the objects and the box, in screen points, clear of their own borders.
    private static let padding: CGFloat = 8
    private static let outlineWidth: CGFloat = 1

    private let outline = CAShapeLayer()
    private var handles: [CanvasResizeCorner: UIView] = [:]
    private var chromeZoom: CGFloat { max(canvasZoom, 0.01) }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        clipsToBounds = false
        outline.fillColor = UIColor.clear.cgColor
        layer.addSublayer(outline)
        for corner in CanvasResizeCorner.allCases {
            let handle = CanvasCardView.makeResizeHandle(accent: tintColor)
            handle.isHidden = false
            handle.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:))))
            handle.accessibilityLabel = "Resize selection"
            addSubview(handle)
            handles[corner] = handle
        }
        updateColors()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in
            self.updateColors()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func tintColorDidChange() {
        super.tintColorDidChange()
        updateColors()
    }

    /// The box, in this view's coordinates: the selection plus the padding.
    private var boxRect: CGRect {
        let inset = Self.padding / chromeZoom
        return bounds.insetBy(dx: -inset, dy: -inset)
    }

    private func cornerPoint(_ corner: CanvasResizeCorner) -> CGPoint {
        let box = boxRect
        return CGPoint(
            x: corner.edgeX < 0 ? box.minX : box.maxX,
            y: corner.edgeY < 0 ? box.minY : box.maxY
        )
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let width = Self.outlineWidth / chromeZoom
        outline.frame = bounds
        outline.lineWidth = width
        outline.path = UIBezierPath(rect: boxRect.insetBy(dx: width / 2, dy: width / 2)).cgPath
        CATransaction.commit()

        let scale = CGAffineTransform(scaleX: 1 / chromeZoom, y: 1 / chromeZoom)
        for (corner, handle) in handles {
            handle.transform = scale
            handle.center = cornerPoint(corner)
        }
    }

    /// The handle under `point` (in this view's coordinates), if any.
    func resizeHandle(at point: CGPoint) -> UIView? {
        guard !isHidden else { return nil }
        return CanvasCardView.handle(
            at: point,
            in: handles,
            corners: cornerPoint,
            box: boxRect,
            zoom: chromeZoom
        )
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        resizeHandle(at: point)
    }

    private func updateColors() {
        let accent = (tintColor ?? .systemBlue).resolvedColor(with: traitCollection)
        outline.strokeColor = accent.withAlphaComponent(0.8).cgColor
        for handle in handles.values {
            handle.viewWithTag(99)?.layer.borderColor = accent.cgColor
        }
    }

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        guard let handle = gesture.view,
              let corner = handles.first(where: { $0.value === handle })?.key
        else {
            return
        }
        onDragHandle?(corner, gesture)
    }
}

/// The round blurred badge behind a video card's play symbol. It keeps itself a circle at any size.
private final class VideoPlayBadgeView: UIVisualEffectView {
    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = min(bounds.width, bounds.height) / 2
    }
}

/// Stands in for a card whose file is gone, like desktop: a warning sign, the file's name and
/// "Missing file". Everything is sized from the card, so it keeps the same proportions whether
/// the card is small or large, and zooms with it.
private final class CanvasMissingFileView: UIView {
    /// Matches desktop's warning amber, which is also what the Attachments panel uses.
    static let warningColor = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0xfb / 255, green: 0xbf / 255, blue: 0x24 / 255, alpha: 1)
            : UIColor(red: 0xd9 / 255, green: 0x77 / 255, blue: 0x06 / 255, alpha: 1)
    }

    /// The canvas zoom, used to hide the text once it is too small to read on screen.
    var zoom: CGFloat = 1 {
        didSet {
            guard oldValue != zoom else { return }
            setNeedsLayout()
        }
    }

    private let sign = WarningSignView()
    private let nameLabel = UILabel()
    private let statusLabel = UILabel()
    private var baseName = ""
    private var visibleExtension = ""
    private var nameFontSize: CGFloat = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear

        sign.tintColor = Self.warningColor
        addSubview(sign)

        nameLabel.textAlignment = .center
        nameLabel.lineBreakMode = .byTruncatingMiddle
        nameLabel.numberOfLines = 1
        addSubview(nameLabel)

        statusLabel.text = "Missing file"
        statusLabel.textAlignment = .center
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.numberOfLines = 1
        statusLabel.textColor = Self.warningColor
        addSubview(statusLabel)

        isAccessibilityElement = true
        accessibilityTraits = .staticText
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func setName(baseName: String, visibleExtension: String) {
        guard baseName != self.baseName || visibleExtension != self.visibleExtension else { return }
        self.baseName = baseName
        self.visibleExtension = visibleExtension
        nameFontSize = 0
        accessibilityLabel = [baseName + visibleExtension, "Missing file"]
            .filter { !$0.isEmpty }
            .joined(separator: ", ")
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // Desktop's proportions: one unit is a hundredth of the card's shorter side.
        let unit = min(bounds.width, bounds.height) / 100
        let nameSize = 7 * unit
        // Too small to read on screen: only the sign shows, larger.
        let showsText = nameSize * zoom >= 7
        let showsName = showsText && !(baseName + visibleExtension).isEmpty
        let spacing = 1.6 * unit
        let signGap = showsText ? 2.4 * unit : 0
        let signSize = max(8 / zoom, (showsText ? 18 : 40) * unit)
        let columnWidth = max(0, bounds.width * 0.84)

        if showsName, nameSize != nameFontSize {
            nameFontSize = nameSize
            nameLabel.attributedText = FileDisplayFormatting.attributedFileName(
                baseName: baseName,
                visibleExtension: visibleExtension,
                font: .boldSystemFont(ofSize: nameSize)
            )
        }
        statusLabel.font = .systemFont(ofSize: max(0.1, 5.8 * unit), weight: .medium)

        nameLabel.isHidden = !showsName
        statusLabel.isHidden = !showsText

        let nameHeight = showsName ? ceil(nameLabel.font.lineHeight) : 0
        let statusHeight = showsText ? ceil(statusLabel.font.lineHeight) : 0
        var height = signSize
        if showsName { height += signGap + spacing + nameHeight }
        if showsText { height += (showsName ? spacing : signGap + spacing) + statusHeight }

        var y = (bounds.height - height) / 2
        sign.frame = CGRect(x: (bounds.width - signSize) / 2, y: y, width: signSize, height: signSize)
        y += signSize + signGap
        let columnX = (bounds.width - columnWidth) / 2
        if showsName {
            y += spacing
            nameLabel.frame = CGRect(x: columnX, y: y, width: columnWidth, height: nameHeight)
            y += nameHeight
        }
        if showsText {
            y += spacing
            statusLabel.frame = CGRect(x: columnX, y: y, width: columnWidth, height: statusHeight)
        }
    }
}

/// Desktop's warning sign: a softly filled triangle with an exclamation mark, drawn on an 18 × 18 grid.
private final class WarningSignView: UIView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        contentMode = .redraw
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func tintColorDidChange() {
        super.tintColorDidChange()
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        let k = min(bounds.width, bounds.height) / 18
        context.scaleBy(x: k, y: k)
        let tint = tintColor ?? .systemOrange

        let triangle = UIBezierPath()
        triangle.move(to: CGPoint(x: 9, y: 2.2))
        triangle.addLine(to: CGPoint(x: 16.2, y: 14.8))
        triangle.addLine(to: CGPoint(x: 1.8, y: 14.8))
        triangle.close()
        triangle.lineJoinStyle = .round
        triangle.lineWidth = 1.5
        tint.withAlphaComponent(0.18).setFill()
        triangle.fill()
        tint.setStroke()
        triangle.stroke()

        let bar = UIBezierPath()
        bar.move(to: CGPoint(x: 9, y: 6.8))
        bar.addLine(to: CGPoint(x: 9, y: 10.6))
        bar.lineCapStyle = .round
        bar.lineWidth = 1.5
        bar.stroke()

        tint.setFill()
        UIBezierPath(arcCenter: CGPoint(x: 9, y: 12.7), radius: 0.9, startAngle: 0, endAngle: .pi * 2, clockwise: true).fill()
    }
}

private extension UIColor {
    /// This colour with `other` laid over it at `fraction` opacity, like Qt's `tint`.
    func blended(with other: UIColor, fraction: CGFloat) -> UIColor {
        var r1: CGFloat = 0, g1: CGFloat = 0, b1: CGFloat = 0, a1: CGFloat = 0
        var r2: CGFloat = 0, g2: CGFloat = 0, b2: CGFloat = 0, a2: CGFloat = 0
        getRed(&r1, green: &g1, blue: &b1, alpha: &a1)
        other.getRed(&r2, green: &g2, blue: &b2, alpha: &a2)
        return UIColor(
            red: r1 + (r2 - r1) * fraction,
            green: g1 + (g2 - g1) * fraction,
            blue: b1 + (b2 - b1) * fraction,
            alpha: a1
        )
    }
}
