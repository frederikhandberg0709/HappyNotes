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

    // Markdown / link / folder / missing views
    private var headerLabel: UILabel?
    private var bodyLabel: UILabel?
    private var footerLabel: UILabel?
    private var actionButton: UIButton?
    private var iconView: UIImageView?

    // Click-to-load WKWebView
    private var webView: WKWebView?
    private var webBar: UIView?
    private var webURLLabel: UILabel?

    private var cachedExcerpt: String?
    private var cachedLinkPreview: CachedLinkPreviewDto?
    private var childCount: Int = 0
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

        surfaceView.translatesAutoresizingMaskIntoConstraints = false
        surfaceView.layer.cornerRadius = 12
        surfaceView.layer.cornerCurve = .continuous
        surfaceView.layer.borderWidth = 1.0
        surfaceView.clipsToBounds = true
        addSubview(surfaceView)

        contentContainer.translatesAutoresizingMaskIntoConstraints = false
        surfaceView.addSubview(contentContainer)

        NSLayoutConstraint.activate([
            surfaceView.topAnchor.constraint(equalTo: topAnchor),
            surfaceView.leadingAnchor.constraint(equalTo: leadingAnchor),
            surfaceView.trailingAnchor.constraint(equalTo: trailingAnchor),
            surfaceView.bottomAnchor.constraint(equalTo: bottomAnchor),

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
        selectionBorder.lineWidth = 2.0
        selectionBorder.isHidden = true
        layer.addSublayer(selectionBorder)

        for corner in CanvasResizeCorner.allCases {
            let handle = UIView(frame: CGRect(x: 0, y: 0, width: 22, height: 22))
            handle.backgroundColor = .clear
            handle.isHidden = true

            let dot = UIView(frame: CGRect(x: 5, y: 5, width: 12, height: 12))
            dot.backgroundColor = .systemBackground
            dot.layer.cornerRadius = 6
            dot.layer.borderWidth = 2
            dot.layer.borderColor = tintColor.cgColor
            dot.isUserInteractionEnabled = false
            dot.tag = 99
            handle.addSubview(dot)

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
        let borderPath = UIBezierPath(roundedRect: bounds.insetBy(dx: -1, dy: -1), cornerRadius: 13)
        selectionBorder.path = borderPath.cgPath
        selectionBorder.frame = bounds
        layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: 12).cgPath

        let size: CGFloat = 22
        let half = size / 2
        resizeHandles[.topLeft]?.frame = CGRect(x: -half, y: -half, width: size, height: size)
        resizeHandles[.topRight]?.frame = CGRect(x: bounds.width - half, y: -half, width: size, height: size)
        resizeHandles[.bottomLeft]?.frame = CGRect(x: -half, y: bounds.height - half, width: size, height: size)
        resizeHandles[.bottomRight]?.frame = CGRect(x: bounds.width - half, y: bounds.height - half, width: size, height: size)
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if let handle = resizeHandle(at: point) {
            return handle
        }
        return super.hitTest(point, with: event)
    }

    /// The selected card's resize handle under `point` (in this view's coordinates). Handles
    /// reach past the card's edges, so their touch area is slightly larger than they look.
    func resizeHandle(at point: CGPoint) -> UIView? {
        guard isSelectedCard else { return nil }
        for handle in resizeHandles.values where !handle.isHidden {
            let local = handle.convert(point, from: self)
            if handle.bounds.insetBy(dx: -6, dy: -6).contains(local) {
                return handle
            }
        }
        return nil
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
        folderChildCount: Int = 0,
        webPreviewPath: String? = nil
    ) {
        let kindChanged = card.kind != newCard.kind
        let resolvedChanged = card.resolvedPath != newCard.resolvedPath
        self.card = newCard
        if let excerpt { self.cachedExcerpt = excerpt }
        if let linkPreview { self.cachedLinkPreview = linkPreview }
        self.childCount = folderChildCount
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
    }

    private func rebuildContentForKind() {
        clearContent()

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
                buildMissingFileContent(symbol: card.kind == "video" ? "video.slash" : "photo")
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
                buildMissingFileContent(symbol: "doc.questionmark")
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
            let stack = UIStackView()
            stack.translatesAutoresizingMaskIntoConstraints = false
            stack.axis = .vertical
            stack.alignment = .center
            stack.spacing = 6
            stack.isLayoutMarginsRelativeArrangement = true
            stack.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16)

            let icon = UIImageView(image: UIImage(systemName: "folder.fill"))
            icon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 32, weight: .regular)
            icon.tintColor = tintColor
            iconView = icon

            let title = UILabel()
            title.font = .systemFont(ofSize: 15, weight: .semibold)
            title.textColor = .label
            title.textAlignment = .center
            title.numberOfLines = 2
            headerLabel = title

            let count = UILabel()
            count.font = .systemFont(ofSize: 12)
            count.textColor = .secondaryLabel
            footerLabel = count

            stack.addArrangedSubview(UIView())
            stack.addArrangedSubview(icon)
            stack.addArrangedSubview(title)
            stack.addArrangedSubview(count)
            stack.addArrangedSubview(UIView())
            contentContainer.addSubview(stack)
            NSLayoutConstraint.activate([
                stack.topAnchor.constraint(equalTo: contentContainer.topAnchor),
                stack.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor),
                stack.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor),
                stack.bottomAnchor.constraint(equalTo: contentContainer.bottomAnchor),
            ])

        default:
            buildMissingFileContent(symbol: "doc")
        }
    }

    private func buildMissingFileContent(symbol: String) {
        let stack = UIStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 8
        stack.isLayoutMarginsRelativeArrangement = true
        stack.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 14, leading: 14, bottom: 14, trailing: 14)

        let icon = UIImageView(image: UIImage(systemName: symbol))
        icon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 24, weight: .medium)
        icon.tintColor = .systemOrange
        iconView = icon

        let title = UILabel()
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        title.textColor = .label
        title.textAlignment = .center
        title.numberOfLines = 2
        headerLabel = title

        let subtitle = UILabel()
        subtitle.font = .systemFont(ofSize: 11)
        subtitle.textColor = .systemOrange
        subtitle.textAlignment = .center
        subtitle.text = "Missing file"
        footerLabel = subtitle

        var btnConfig = UIButton.Configuration.tinted()
        btnConfig.title = "Locate File…"
        btnConfig.buttonSize = .mini
        btnConfig.cornerStyle = .capsule
        let btn = UIButton(configuration: btnConfig, primaryAction: UIAction { [weak self] _ in
            guard let self else { return }
            self.delegate?.canvasCardViewDidRequestRelink(self)
        })
        actionButton = btn

        stack.addArrangedSubview(UIView())
        stack.addArrangedSubview(icon)
        stack.addArrangedSubview(title)
        stack.addArrangedSubview(subtitle)
        stack.addArrangedSubview(btn)
        stack.addArrangedSubview(UIView())
        contentContainer.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: contentContainer.topAnchor),
            stack.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: contentContainer.bottomAnchor),
        ])
    }

    // MARK: - Visual Styling

    private func applyCardVisuals() {
        let customBg = card.backgroundColor.flatMap(AppAppearance.rawColor(hex:))
        let customBorder = card.borderColor.flatMap(AppAppearance.rawColor(hex:))

        if card.kind == "folder" {
            surfaceView.backgroundColor = customBg ?? UIColor.secondarySystemBackground.withAlphaComponent(0.92)
        } else {
            surfaceView.backgroundColor = customBg ?? .secondarySystemGroupedBackground
        }
        let defaultBorder = UIColor.separator.resolvedColor(with: traitCollection)
        surfaceView.layer.borderColor = (customBorder ?? defaultBorder).cgColor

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
            } else {
                headerLabel?.text = card.title ?? card.relativePath ?? "Missing Media"
            }

        case "markdown", "note":
            if let path = card.resolvedPath {
                let fallback = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
                headerLabel?.text = card.title?.isEmpty == false ? card.title : fallback
                bodyLabel?.text = cachedExcerpt?.isEmpty == false ? cachedExcerpt : "Double-tap to open note"
                let fontSize = CGFloat(card.fontSizePoints ?? 13.0)
                bodyLabel?.font = .systemFont(ofSize: max(10, min(28, fontSize)))
            } else {
                headerLabel?.text = card.title ?? card.relativePath ?? "Missing Note"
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

        case "folder":
            headerLabel?.text = card.title?.isEmpty == false ? card.title : "Folder"
            footerLabel?.text = childCount == 1 ? "1 card" : "\(childCount) cards"
            iconView?.tintColor = tintColor

        default:
            headerLabel?.text = card.title ?? card.relativePath ?? card.kind
        }
    }

    private func loadMediaPreviewIfNeeded(path: String, isVideo: Bool) {
        let key = "\(path)#\(isVideo)"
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
                }
            }
        }
    }

    private func updateSelectionAppearance() {
        let accent = (tintColor ?? .systemBlue).resolvedColor(with: traitCollection)
        selectionBorder.strokeColor = accent.cgColor
        selectionBorder.isHidden = !isSelectedCard
        for handle in resizeHandles.values {
            handle.isHidden = !isSelectedCard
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

/// The round blurred badge behind a video card's play symbol. It keeps itself a circle at any size.
private final class VideoPlayBadgeView: UIVisualEffectView {
    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = min(bounds.width, bounds.height) / 2
    }
}
