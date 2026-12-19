import Accelerate
import UIKit

// A folder on the canvas, ported from desktop's CanvasFolderCard.qml. Its cards peek out of
// the closed folder and fan out above it when it opens. The layout uses a 196 × 196 grid that
// scales with the folder, and every animation follows desktop's durations and curves.

// MARK: - Animation

/// The easing curves desktop's folder animates with (Qt's easing types).
enum CanvasFolderEasing {
    case linear
    case outCubic
    case inOutQuad
    case outBack
    /// A cubic Bézier from (0, 0) to (1, 1), like Qt's `Easing.BezierSpline`.
    case bezier(CGFloat, CGFloat, CGFloat, CGFloat)

    func callAsFunction(_ progress: CGFloat) -> CGFloat {
        let t = min(max(progress, 0), 1)
        switch self {
        case .linear:
            return t
        case .outCubic:
            let p = 1 - t
            return 1 - p * p * p
        case .inOutQuad:
            return t < 0.5 ? 2 * t * t : 1 - pow(-2 * t + 2, 2) / 2
        case .outBack:
            let c1: CGFloat = 1.70158
            let c3 = c1 + 1
            let p = t - 1
            return 1 + c3 * p * p * p + c1 * p * p
        case let .bezier(x1, y1, x2, y2):
            return Self.bezier(t, x1, y1, x2, y2)
        }
    }

    private static func bezier(_ x: CGFloat, _ x1: CGFloat, _ y1: CGFloat, _ x2: CGFloat, _ y2: CGFloat) -> CGFloat {
        func curve(_ s: CGFloat, _ a: CGFloat, _ b: CGFloat) -> CGFloat {
            let r = 1 - s
            return 3 * r * r * s * a + 3 * r * s * s * b + s * s * s
        }
        func slope(_ s: CGFloat) -> CGFloat {
            let r = 1 - s
            return 3 * r * r * x1 + 6 * r * s * (x2 - x1) + 3 * s * s * (1 - x2)
        }
        // Newton's method, with bisection when it doesn't settle.
        var s = x
        for _ in 0..<8 {
            let error = curve(s, x1, x2) - x
            if abs(error) < 1e-5 { return curve(s, y1, y2) }
            let d = slope(s)
            if abs(d) < 1e-6 { break }
            s = min(max(s - error / d, 0), 1)
        }
        var low: CGFloat = 0
        var high: CGFloat = 1
        s = x
        for _ in 0..<32 {
            let value = curve(s, x1, x2)
            if abs(value - x) < 1e-5 { break }
            if value < x { low = s } else { high = s }
            s = (low + high) / 2
        }
        return curve(s, y1, y2)
    }
}

/// A number that eases to new targets, like a QML property with a `Behavior`: each new
/// target starts a new animation from wherever the value is now.
struct CanvasFolderAnimatedValue {
    private(set) var value: CGFloat
    private(set) var target: CGFloat
    private(set) var isAnimating = false
    private var from: CGFloat
    private var startTime: CFTimeInterval = 0
    private var delay: CFTimeInterval = 0
    private var duration: CFTimeInterval = 0
    private var easing: CanvasFolderEasing = .linear

    init(_ value: CGFloat) {
        self.value = value
        target = value
        from = value
    }

    mutating func animate(
        to newTarget: CGFloat,
        duration: CFTimeInterval,
        delay: CFTimeInterval = 0,
        easing: CanvasFolderEasing,
        now: CFTimeInterval = CACurrentMediaTime()
    ) {
        guard newTarget != target else { return }
        target = newTarget
        guard duration > 0 else {
            set(newTarget)
            return
        }
        from = value
        startTime = now
        self.delay = delay
        self.duration = duration
        self.easing = easing
        isAnimating = true
    }

    /// Jumps to `newValue` without animating.
    mutating func set(_ newValue: CGFloat) {
        value = newValue
        target = newValue
        from = newValue
        isAnimating = false
    }

    /// Advances to `now`. Returns whether the value changed.
    mutating func step(_ now: CFTimeInterval) -> Bool {
        guard isAnimating else { return false }
        let t = (now - startTime - delay) / duration
        if t < 0 { return false }
        if t >= 1 {
            value = target
            isAnimating = false
            return true
        }
        value = from + (target - from) * easing(CGFloat(t))
        return true
    }
}

/// Calls `onTick` every frame while running. `onTick` returns whether to keep going.
@MainActor
final class CanvasFolderClock {
    private var link: CADisplayLink?
    private let onTick: (CFTimeInterval) -> Bool

    init(onTick: @escaping (CFTimeInterval) -> Bool) {
        self.onTick = onTick
    }

    var isRunning: Bool { link != nil }

    func start() {
        guard link == nil else { return }
        let target = Target()
        target.clock = self
        let link = CADisplayLink(target: target, selector: #selector(Target.fire(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func stop() {
        link?.invalidate()
        link = nil
    }

    fileprivate func fire() {
        if !onTick(CACurrentMediaTime()) {
            stop()
        }
    }

    /// Holds the clock weakly, since the display link holds its target strongly.
    @MainActor
    private final class Target: NSObject {
        weak var clock: CanvasFolderClock?

        @objc func fire(_ link: CADisplayLink) {
            guard let clock else {
                link.invalidate()
                return
            }
            clock.fire()
        }
    }
}

private func mix(_ from: CGFloat, _ to: CGFloat, _ amount: CGFloat) -> CGFloat {
    from + (to - from) * amount
}

private func clamp(_ value: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat {
    min(max(value, low), high)
}

private extension UIColor {
    /// This colour with `other` laid over it at `fraction`, like Qt's `tint`.
    func folderBlend(_ other: UIColor, _ fraction: CGFloat) -> UIColor {
        var r1: CGFloat = 0, g1: CGFloat = 0, b1: CGFloat = 0, a1: CGFloat = 0
        var r2: CGFloat = 0, g2: CGFloat = 0, b2: CGFloat = 0, a2: CGFloat = 0
        getRed(&r1, green: &g1, blue: &b1, alpha: &a1)
        other.getRed(&r2, green: &g2, blue: &b2, alpha: &a2)
        return UIColor(
            red: mix(r1, r2, fraction),
            green: mix(g1, g2, fraction),
            blue: mix(b1, b2, fraction),
            alpha: mix(a1, a2, fraction)
        )
    }
}

// MARK: - Thumbnail

/// A small picture of a card inside a canvas folder, like desktop's CanvasFolderThumbnail.
/// Media fills the view and is cropped to its shape, so resizing the view to the media's own
/// shape reveals all of it. Other cards show as a page with their name and an excerpt.
@MainActor
final class CanvasFolderThumbnailView: UIView {
    private(set) var card: CanvasCardDto?
    private var excerpt = ""
    private var linkPreview: CachedLinkPreviewDto?

    /// Settings ▸ Canvas ▸ Corner Radius, as a share of the shorter side.
    var cornerRadiusPercent: CGFloat = 5 {
        didSet { if oldValue != cornerRadiusPercent { setNeedsLayout() } }
    }

    /// The page's outline width in this view's units: one point on screen.
    var borderWidth: CGFloat = 1 {
        didSet { if oldValue != borderWidth { pageView.layer.borderWidth = borderWidth } }
    }

    var shadowStrength: CGFloat = 1 {
        didSet { if oldValue != shadowStrength { layer.shadowOpacity = Float(0.3 * shadowStrength) } }
    }

    /// Called when an image arrives, so a folder can refresh its frosted front.
    var onContentChange: (() -> Void)?

    /// Width over height of the media, once known.
    private(set) var mediaAspect: CGFloat?

    var cornerRadius: CGFloat { cornerRadiusPercent / 100 * min(bounds.width, bounds.height) }

    private var wantsContent = false
    private var loadTask: Task<Void, Never>?
    private var loadedKey: String?

    private let clipView = UIView()
    private let imageView = UIImageView()
    private let playHalo = UIView()
    private let playView = UIImageView()
    private let pageView = UIView()
    private let pageContent = UIView()
    private let linkImageView = UIImageView()
    private let iconView = UIImageView()
    private let headingLabel = UILabel()
    private let excerptLabel = UILabel()

    /// Pages keep one layout and scale with the thumbnail.
    private static let layoutWidth: CGFloat = 180

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.3

        clipView.clipsToBounds = true
        clipView.layer.cornerCurve = .continuous
        addSubview(clipView)

        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        imageView.backgroundColor = .tertiarySystemBackground
        clipView.addSubview(imageView)

        pageView.layer.cornerCurve = .continuous
        pageView.clipsToBounds = true
        pageView.layer.borderWidth = 1
        clipView.addSubview(pageView)

        pageContent.layer.anchorPoint = .zero
        pageView.addSubview(pageContent)

        linkImageView.contentMode = .scaleAspectFill
        linkImageView.clipsToBounds = true
        pageContent.addSubview(linkImageView)

        iconView.contentMode = .scaleAspectFit
        iconView.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 28, weight: .regular)
        pageContent.addSubview(iconView)

        headingLabel.font = .systemFont(ofSize: 17, weight: .semibold)
        headingLabel.lineBreakMode = .byTruncatingTail
        pageContent.addSubview(headingLabel)

        excerptLabel.font = .systemFont(ofSize: 13)
        excerptLabel.lineBreakMode = .byTruncatingTail
        pageContent.addSubview(excerptLabel)

        // Desktop's play glyph: a white circle with a soft dark halo.
        playHalo.backgroundColor = UIColor(white: 0, alpha: 0.22)
        clipView.addSubview(playHalo)
        playView.image = UIImage(systemName: "play.circle.fill")?
            .applyingSymbolConfiguration(UIImage.SymbolConfiguration(paletteColors: [.black.withAlphaComponent(0.75), .white]))
        playView.contentMode = .scaleAspectFit
        clipView.addSubview(playView)

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in
            self.applyCard()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    deinit {
        loadTask?.cancel()
    }

    func configure(card newCard: CanvasCardDto, excerpt newExcerpt: String?, linkPreview newPreview: CachedLinkPreviewDto?) {
        let excerptText = Self.pageExcerpt(for: newCard, excerpt: newExcerpt)
        guard card != newCard || excerpt != excerptText || linkPreview != newPreview else { return }
        let sourceChanged = card?.kind != newCard.kind
            || card?.resolvedPath != newCard.resolvedPath
            || linkPreview?.imagePath != newPreview?.imagePath
        card = newCard
        excerpt = excerptText
        linkPreview = newPreview
        if sourceChanged {
            loadTask?.cancel()
            loadTask = nil
            loadedKey = nil
            imageView.image = nil
            linkImageView.image = nil
            mediaAspect = initialMediaAspect()
        }
        applyCard()
        if sourceChanged, wantsContent {
            loadContentIfNeeded()
        }
        setNeedsLayout()
    }

    /// The size this card has on the canvas: its frame, fitted to the media's shape.
    var canvasSize: CGSize {
        guard let card else { return bounds.size }
        let size = CGSize(width: card.size.width, height: card.size.height)
        guard let aspect = mediaAspect, aspect > 0 else { return size }
        return CGSize(width: min(size.width, size.height * aspect), height: min(size.height, size.width / aspect))
    }

    /// Starts loading the image this thumbnail shows. Folders only load the cards near the fan.
    func loadContentIfNeeded() {
        wantsContent = true
        guard let card, let source = mediaSource(for: card) else { return }
        let key = "\(source.path)#\(source.isVideo)"
        guard loadedKey != key else { return }
        loadedKey = key
        if let cached = MediaFileLoader.cachedPreview(forKey: key) {
            apply(cached, toLink: source.isLink)
            return
        }
        loadTask?.cancel()
        loadTask = Task { @MainActor [weak self] in
            guard let preview = try? await MediaFileLoader.loadPreview(
                atPath: source.path,
                isVideo: source.isVideo,
                maxPixelSize: 800,
                cacheKey: key
            ) else { return }
            guard let self, !Task.isCancelled, self.loadedKey == key else { return }
            self.apply(preview, toLink: source.isLink)
        }
    }

    private func mediaSource(for card: CanvasCardDto) -> (path: String, isVideo: Bool, isLink: Bool)? {
        switch card.kind {
        case "image", "video":
            guard let path = card.resolvedPath else { return nil }
            return (path, card.kind == "video", false)
        case "link":
            guard let path = linkPreview?.imagePath, !path.isEmpty else { return nil }
            return (path, false, true)
        default:
            return nil
        }
    }

    private func apply(_ preview: MediaFileLoader.Preview, toLink: Bool) {
        if toLink {
            linkImageView.image = preview.image
        } else {
            imageView.image = preview.image
            mediaAspect = Self.aspect(of: preview.naturalSize) ?? Self.aspect(of: preview.image.size)
        }
        setNeedsLayout()
        onContentChange?()
    }

    private func initialMediaAspect() -> CGFloat? {
        guard let card, card.kind == "image" || card.kind == "video", let path = card.resolvedPath else { return nil }
        let isVideo = card.kind == "video"
        if let cached = MediaFileLoader.cachedPreview(forKey: "\(path)#\(isVideo)"),
           let aspect = Self.aspect(of: cached.naturalSize)
        {
            return aspect
        }
        return isVideo ? 16.0 / 9.0 : nil
    }

    private static func aspect(of size: CGSize) -> CGFloat? {
        guard size.width > 0, size.height > 0 else { return nil }
        let aspect = abs(size.width) / abs(size.height)
        return aspect.isFinite ? aspect : nil
    }

    /// The text under a page's heading. Notes often start with their own name, which is
    /// already the heading.
    private static func pageExcerpt(for card: CanvasCardDto, excerpt: String?) -> String {
        if card.kind == "text" {
            return card.markdownSource ?? ""
        }
        let note = (excerpt ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let name = card.referenceBaseName
        guard !name.isEmpty,
              let firstLine = note.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first,
              firstLine.trimmingCharacters(in: .whitespaces) == name,
              let range = note.range(of: name)
        else {
            return note
        }
        return String(note[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var showsMedia: Bool {
        guard let card else { return false }
        return (card.kind == "image" || card.kind == "video") && card.resolvedPath != nil
    }

    private var displayName: String {
        guard let card else { return "" }
        if !card.referenceBaseName.isEmpty {
            return card.referenceBaseName
        }
        if let title = card.title, !title.isEmpty, title != card.url {
            return title
        }
        if let title = linkPreview?.title, !title.isEmpty {
            return title
        }
        if let url = card.url, !url.isEmpty {
            return url
        }
        return card.kind == "text" ? "Text" : card.kind
    }

    private func applyCard() {
        guard let card else { return }
        let media = showsMedia
        imageView.isHidden = !media
        pageView.isHidden = media
        let video = card.kind == "video" && media
        playView.isHidden = !video
        playHalo.isHidden = !video

        let base = UIColor.secondarySystemGroupedBackground.resolvedColor(with: traitCollection)
        let text = UIColor.label.resolvedColor(with: traitCollection)
        let customBackground = card.kind == "text" ? card.backgroundColor.flatMap(AppAppearance.rawColor(hex:)) : nil
        let customBorder = card.kind == "text" ? card.borderColor.flatMap(AppAppearance.rawColor(hex:)) : nil
        let background = customBackground ?? base
        let foreground = customBackground.map {
            AppAppearance.contrastingForeground(on: $0, traitCollection: traitCollection)
        } ?? text
        pageView.backgroundColor = background
        pageView.layer.borderColor = (customBorder ?? background.folderBlend(text.withAlphaComponent(1), 0.14)).cgColor

        headingLabel.isHidden = card.kind == "text"
        headingLabel.text = displayName
        headingLabel.textColor = foreground
        excerptLabel.text = excerpt
        excerptLabel.textColor = foreground
        excerptLabel.isHidden = excerpt.isEmpty
        excerptLabel.alpha = headingLabel.isHidden ? 1 : 0.7

        iconView.image = UIImage(systemName: Self.symbol(for: card.kind))
        iconView.tintColor = foreground.withAlphaComponent(0.55)
        setNeedsLayout()
    }

    private static func symbol(for kind: String) -> String {
        switch kind {
        case "markdown", "note": return "doc.text"
        case "image": return "photo"
        case "video": return "video"
        case "link": return "link"
        case "web": return "globe"
        case "text": return "text.alignleft"
        default: return "doc"
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let size = bounds.size
        let radius = cornerRadius
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        clipView.frame = bounds
        clipView.layer.cornerRadius = radius
        imageView.frame = clipView.bounds
        pageView.frame = clipView.bounds
        pageView.layer.cornerRadius = radius

        // A soft shadow that reaches a little below the card, like desktop's.
        let spread = min(size.width, size.height) * 0.13
        layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: radius).cgPath
        layer.shadowRadius = spread * 0.5
        layer.shadowOffset = CGSize(width: 0, height: spread * 0.4)

        let glyphSize = 48 * min(1.5, min(size.width, size.height) * 0.3 / 48)
        playView.frame = CGRect(
            x: (size.width - glyphSize) / 2,
            y: (size.height - glyphSize) / 2,
            width: glyphSize,
            height: glyphSize
        )
        let halo = glyphSize * 0.86
        playHalo.frame = CGRect(x: (size.width - halo) / 2, y: (size.height - halo) / 2, width: halo, height: halo)
        playHalo.layer.cornerRadius = halo / 2
        CATransaction.commit()

        layoutPage()
    }

    private func layoutPage() {
        guard !pageView.isHidden, bounds.width > 0 else { return }
        let scale = bounds.width / Self.layoutWidth
        pageContent.transform = .identity
        pageContent.bounds = CGRect(x: 0, y: 0, width: Self.layoutWidth, height: max(0, bounds.height / scale))
        pageContent.center = .zero
        pageContent.transform = CGAffineTransform(scaleX: scale, y: scale)

        let inset: CGFloat = 14
        let width = Self.layoutWidth - 2 * inset
        let height = max(0, bounds.height / scale - 2 * inset)
        let hasExcerpt = !excerpt.isEmpty
        let showsLinkImage = card?.kind == "link" && linkImageView.image != nil

        linkImageView.isHidden = !showsLinkImage
        linkImageView.frame = CGRect(x: inset, y: inset, width: width, height: height * 0.56)
        iconView.isHidden = showsLinkImage || hasExcerpt
        iconView.frame = CGRect(x: inset, y: inset, width: 34, height: 34)

        var headingBottom: CGFloat = 0
        if !headingLabel.isHidden {
            let top: CGFloat = hasExcerpt ? 0 : showsLinkImage ? height * 0.56 + 10 : 46
            headingLabel.numberOfLines = hasExcerpt ? 2 : 4
            let available = max(0, height - top)
            let fitted = headingLabel.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
            let headingHeight = min(fitted, available)
            headingLabel.frame = CGRect(x: inset, y: inset + top, width: width, height: headingHeight)
            headingBottom = top + headingHeight
        }
        if hasExcerpt {
            let top = headingLabel.isHidden ? 0 : headingBottom + 8
            let available = max(0, height - top)
            let lineHeight = excerptLabel.font.lineHeight
            excerptLabel.numberOfLines = max(1, Int(available / lineHeight))
            let fitted = excerptLabel.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
            excerptLabel.frame = CGRect(x: inset, y: inset + top, width: width, height: min(fitted, available))
            excerptLabel.isHidden = available < lineHeight * 0.8
        }
    }
}

// MARK: - Folder

/// A folder on the canvas. Draws in a 196 × 196 grid scaled to its bounds. The fan of cards
/// reaches far above the bounds when the folder opens, so the view doesn't clip.
@MainActor
final class CanvasFolderView: UIView {
    struct Member: Equatable {
        var card: CanvasCardDto
        var excerpt: String?
        var linkPreview: CachedLinkPreviewDto?
    }

    /// A card's place at the folder's opening: its center, size and rotation in degrees.
    struct Door {
        var center: CGPoint
        var size: CGSize
        var rotation: CGFloat
    }

    // MARK: Inputs

    private(set) var title = ""
    private(set) var members: [Member] = []

    var isOpen = false {
        didSet {
            guard oldValue != isOpen else { return }
            hoveredIndex = -1
            cancelDrag()
            updateTargets()
        }
    }

    var isSelected = false {
        didSet { if oldValue != isSelected { updateTargets() } }
    }

    /// Cards dragged over the folder would drop into it.
    var isDropTarget = false {
        didSet { if oldValue != isDropTarget { updateTargets() } }
    }

    var canvasZoom: CGFloat = 1 {
        didSet { if oldValue != canvasZoom { applyLayout() } }
    }

    var cornerRadiusPercent: CGFloat = 5 {
        didSet {
            guard oldValue != cornerRadiusPercent else { return }
            thumbnails.forEach { $0.cornerRadiusPercent = cornerRadiusPercent }
            frostingDirty = true
            startClock()
        }
    }

    /// Cards between the canvas and this folder, by ID: "entering", "waiting" to leave, or "leaving".
    var flights: [String: String] = [:] {
        didSet {
            guard oldValue != flights else { return }
            for (index, member) in members.enumerated() {
                let id = member.card.id
                if oldValue[id] != flights[id] {
                    applyFlight(flights[id], at: index)
                }
            }
            updateTargets()
        }
    }

    /// A card shown elsewhere (its menu is open). Its place in the fan stays empty.
    var hiddenMemberID: String? {
        didSet { if oldValue != hiddenMemberID { updateTargets() } }
    }

    /// Called when `isExpanded` changes while the folder animates.
    var onExpandedChange: (() -> Void)?

    /// Covers the cards around it until every card is back inside.
    private(set) var isExpanded = false

    /// Whether a card waits to rise out of the folder before it flies to the canvas.
    var isLaunching: Bool { members.contains { flights[$0.card.id] == "waiting" } }

    var unit: CGFloat { bounds.width / 196 }

    /// The top of the name below the folder. Taps above it open the folder.
    var labelTop: CGFloat { 154 * unit }

    // MARK: State

    private let fanReach = 2
    private var scrolledCenter: CGFloat = 2
    private var isHovered = false
    private var hoveredIndex = -1
    private var pressedIndex = -1

    private(set) var dragIndex = -1
    private var dragX = CanvasFolderAnimatedValue(0)
    private var dragY = CanvasFolderAnimatedValue(0)
    private var dragReturning = false
    private var dragOutside = false

    private var fold = CanvasFolderAnimatedValue(0)
    private var openness = CanvasFolderAnimatedValue(0)
    private var highlight = CanvasFolderAnimatedValue(0)
    private var shownCenter = CanvasFolderAnimatedValue(0)
    private var appearScale = CanvasFolderAnimatedValue(1)

    private struct MemberState {
        var rise = CanvasFolderAnimatedValue(0)
        var raised = CanvasFolderAnimatedValue(0)
        var press = CanvasFolderAnimatedValue(0)
        var push = CanvasFolderAnimatedValue(0)
        var pull = CanvasFolderAnimatedValue(0)
        var lift = CanvasFolderAnimatedValue(0)
    }

    private var memberStates: [MemberState] = []
    private var thumbnails: [CanvasFolderThumbnailView] = []

    // MARK: Views

    /// Everything the frosted front blurs.
    private let behindView = UIView()
    private let tabLayer = CALayer()
    private let backLayer = CALayer()
    private let frontView = UIView()
    private let glassLayer = CALayer()
    private let tintLayer = CAGradientLayer()
    private let borderLayer = CAShapeLayer()
    private let labelView = UIView()
    private let labelPill = UIView()
    private let nameLabel = UILabel()
    private let detailsLabel = UILabel()
    private let previousButton = FanButton(direction: -1)
    private let nextButton = FanButton(direction: 1)

    private lazy var clock = CanvasFolderClock { [weak self] now in
        self?.tick(now) ?? false
    }

    private var frostingDirty = true
    private var labelFontUnit: CGFloat = 0
    private var frostContext: CGContext?
    private var frostScratch: UnsafeMutableRawPointer?

    /// Desktop blurs the front at a fixed resolution, so it looks the same at every zoom.
    private static let frostSize = (width: 190, height: 104)

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = false
        backgroundColor = .clear

        behindView.isUserInteractionEnabled = false
        behindView.clipsToBounds = false
        behindView.layer.addSublayer(tabLayer)
        behindView.layer.addSublayer(backLayer)
        addSubview(behindView)

        frontView.isUserInteractionEnabled = false
        frontView.layer.anchorPoint = CGPoint(x: 0.5, y: 1)
        frontView.layer.shadowColor = UIColor.black.cgColor
        glassLayer.masksToBounds = true
        glassLayer.contentsGravity = .resize
        frontView.layer.addSublayer(glassLayer)
        tintLayer.masksToBounds = true
        frontView.layer.addSublayer(tintLayer)
        borderLayer.fillColor = UIColor.clear.cgColor
        frontView.layer.addSublayer(borderLayer)
        addSubview(frontView)

        labelView.isUserInteractionEnabled = false
        labelPill.layer.cornerCurve = .continuous
        labelView.addSubview(labelPill)
        nameLabel.textAlignment = .center
        nameLabel.lineBreakMode = .byTruncatingMiddle
        labelView.addSubview(nameLabel)
        detailsLabel.textAlignment = .center
        detailsLabel.lineBreakMode = .byTruncatingMiddle
        labelView.addSubview(detailsLabel)
        addSubview(labelView)

        for button in [previousButton, nextButton] {
            button.alpha = 0
            button.isHidden = true
            button.addAction(UIAction { [weak self, weak button] _ in
                guard let self, let button else { return }
                self.scrollTo(self.fanCenter.rounded() + CGFloat(button.direction * 3))
            }, for: .primaryActionTriggered)
            addSubview(button)
        }
        previousButton.accessibilityLabel = "Previous cards"
        nextButton.accessibilityLabel = "More cards"

        addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(handleHover(_:))))

        isAccessibilityElement = true
        accessibilityTraits = .button

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in
            self.applyColors()
            self.frostingDirty = true
            self.startClock()
        }
        applyColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    deinit {
        frostScratch?.deallocate()
    }

    // MARK: Content

    func configure(title newTitle: String, members newMembers: [Member]) {
        if newTitle != title {
            title = newTitle
            nameLabel.text = newTitle
            labelFontUnit = 0
        }
        guard newMembers != members else {
            updateDetails()
            return
        }
        let previousIDs = members.map(\.card.id)
        members = newMembers

        while thumbnails.count < members.count {
            let thumbnail = CanvasFolderThumbnailView()
            thumbnail.cornerRadiusPercent = cornerRadiusPercent
            thumbnail.onContentChange = { [weak self] in
                self?.frostingDirty = true
                self?.applyLayout()
                self?.startClock()
            }
            behindView.addSubview(thumbnail)
            thumbnails.append(thumbnail)
            memberStates.append(MemberState())
        }
        while thumbnails.count > members.count {
            thumbnails.removeLast().removeFromSuperview()
            memberStates.removeLast()
        }
        // Slots follow the number of cards, so editing one card keeps the others in place.
        for (index, member) in members.enumerated() {
            thumbnails[index].configure(card: member.card, excerpt: member.excerpt, linkPreview: member.linkPreview)
            let previousID = index < previousIDs.count ? previousIDs[index] : nil
            if previousID != member.card.id {
                let previousPhase = previousID.flatMap { flights[$0] }
                let phase = flights[member.card.id]
                if previousID == nil || previousPhase != phase {
                    applyFlight(phase, at: index)
                }
            }
        }
        if dragIndex >= members.count {
            dragIndex = -1
            dragReturning = false
        }
        updateDetails()
        frostingDirty = true
        updateTargets()
        applyLayout()
    }

    private func updateDetails() {
        let count = members.count
        let details: String
        if count == 0 {
            details = "Empty"
        } else if members.allSatisfy({ $0.card.relativePath != nil }) {
            details = count == 1 ? "1 file" : "\(count) files"
        } else {
            details = count == 1 ? "1 item" : "\(count) items"
        }
        if detailsLabel.text != details {
            detailsLabel.text = details
        }
        accessibilityLabel = [title, details].filter { !$0.isEmpty }.joined(separator: ", ")
    }

    /// The member card shown at `index`, for menus and previews.
    func thumbnailView(forMemberID id: String) -> CanvasFolderThumbnailView? {
        guard let index = members.firstIndex(where: { $0.card.id == id }) else { return nil }
        return thumbnails[index]
    }

    /// Grows the folder in, like desktop does when cards fly into a new folder.
    func playAppear() {
        appearScale.set(0.82)
        appearScale.animate(to: 1, duration: 0.32, easing: .outBack)
        applyLayout()
        startClock()
    }

    // MARK: Geometry

    private var overflowing: Bool { members.count > 2 * fanReach + 1 }
    private var maximumCenter: CGFloat { CGFloat(members.count - 1 - fanReach) }

    private var fanCenter: CGFloat {
        overflowing
            ? clamp(scrolledCenter, CGFloat(fanReach), maximumCenter)
            : CGFloat(members.count - 1) / 2
    }

    private var exchanging: Bool { members.contains { flights[$0.card.id] != nil } }
    private var peeking: Bool { isHovered && !members.isEmpty }
    private var dragging: Bool { dragIndex >= 0 && !dragReturning }

    private var hiddenIndex: Int {
        guard let hiddenMemberID else { return -1 }
        return members.firstIndex { $0.card.id == hiddenMemberID } ?? -1
    }

    private var raisedIndex: Int {
        if !isOpen || dragging { return -1 }
        let hidden = hiddenIndex
        return hidden >= 0 ? hidden : hoveredIndex
    }

    /// The resting place of a card in the open fan, in grid units around its center.
    private func fanPlace(_ slot: CGFloat, push: CGFloat, lift: CGFloat) -> (x: CGFloat, y: CGFloat, angle: CGFloat) {
        let angle = 13.2 * slot + push
        let radians = angle * .pi / 180
        return (98 + (300 + lift) * sin(radians), 199 - (300 + lift) * cos(radians), angle)
    }

    /// How visible a card is when it scrolls past the end of the fan.
    private func slotOpacity(_ slot: CGFloat) -> CGFloat {
        clamp(CGFloat(fanReach + 1) - abs(slot), 0, 1)
    }

    /// Cards at this height just clear the folder's front.
    private func doorY(_ slot: CGFloat) -> CGFloat {
        -22 + 4 * abs(slot)
    }

    /// Where a card enters or leaves the folder: above the front, or at its place in the open fan.
    func doorGeometry(index: Int) -> Door {
        let reach = CGFloat(fanReach)
        let slot = clamp(CGFloat(index) - fanCenter, -reach, reach)
        let place = isOpen ? fanPlace(slot, push: 0, lift: 0) : (98 + 15 * slot, doorY(slot), 3 * slot)
        let scale = (isOpen ? 1 : 0.93) * unit
        return Door(
            center: CGPoint(x: place.0 * unit, y: place.1 * unit),
            size: CGSize(width: 89 * scale, height: 120 * scale),
            rotation: place.2
        )
    }

    /// The card in the open fan under `point`, in this view's coordinates. The areas stay put
    /// while the cards above them move.
    func memberIndex(at point: CGPoint) -> Int? {
        guard isOpen, !dragReturning else { return nil }
        let u = unit
        for index in members.indices.reversed() {
            let slot = CGFloat(index) - shownCenter.value
            guard slotOpacity(slot) > 0.5, !dragging || dragIndex == index else { continue }
            let place = fanPlace(slot, push: 0, lift: 0)
            let dx = point.x - place.x * u
            let dy = point.y - place.y * u
            let radians = place.angle * .pi / 180
            let localX = dx * cos(radians) + dy * sin(radians)
            let localY = -dx * sin(radians) + dy * cos(radians)
            if abs(localX) <= 89 * u / 2, abs(localY) <= 120 * u / 2 {
                return index
            }
        }
        return nil
    }

    /// The open fan's area, where a scroll moves the cards along it.
    func fanAreaContains(_ point: CGPoint) -> Bool {
        let u = unit
        return CGRect(x: -120 * u, y: -185 * u, width: 436 * u, height: 200 * u).contains(point)
    }

    var canScrollFan: Bool { isOpen && overflowing && !dragging }

    /// Whether a touch at `point` belongs to the folder: its body, or the open fan.
    func containsInteractivePoint(_ point: CGPoint) -> Bool {
        if bounds.contains(point) { return true }
        for button in [previousButton, nextButton] where !button.isHidden && button.alpha > 0.01 {
            if button.frame.contains(point) { return true }
        }
        return memberIndex(at: point) != nil
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        containsInteractivePoint(point)
    }

    // MARK: Fan scrolling

    func scrollTo(_ position: CGFloat) {
        guard overflowing else { return }
        scrolledCenter = clamp(position, CGFloat(fanReach), maximumCenter)
        updateTargets()
    }

    /// Scrolls by `step` cards, as a trackpad or wheel does over the fan.
    func scrollFan(by step: CGFloat) {
        scrollTo(fanCenter - step)
    }

    func settleFan() {
        scrollTo(fanCenter.rounded())
    }

    // MARK: Dragging a card out

    func beginDrag(index: Int) {
        guard members.indices.contains(index) else { return }
        dragReturning = false
        dragIndex = index
        dragX.set(0)
        dragY.set(0)
        dragOutside = false
        pressedIndex = -1
        updateTargets()
    }

    /// Moves the dragged card by `translation`, with the finger at `location`, both in this
    /// view's coordinates.
    func updateDrag(translation: CGPoint, location: CGPoint) {
        guard dragging else { return }
        dragX.set(translation.x)
        dragY.set(translation.y)
        let u = unit
        dragOutside = location.x < -120 * u || location.x > 316 * u
            || location.y < -185 * u || location.y > bounds.height
        frostingDirty = true
        updateTargets()
        applyLayout()
    }

    /// Lets go of the dragged card. Returns the card and its center when it leaves the folder;
    /// otherwise the card goes back to its place in the fan.
    func finishDrag() -> (memberID: String, center: CGPoint)? {
        guard dragging else { return nil }
        guard dragOutside else {
            cancelDrag()
            return nil
        }
        let index = dragIndex
        let center = thumbnails[index].center
        let id = members[index].card.id
        dragIndex = -1
        dragOutside = false
        dragX.set(0)
        dragY.set(0)
        updateTargets()
        return (id, center)
    }

    func cancelDrag() {
        guard dragging else { return }
        dragOutside = false
        dragReturning = true
        dragX.animate(to: 0, duration: 0.26, easing: .outCubic)
        dragY.animate(to: 0, duration: 0.26, easing: .outCubic)
        updateTargets()
    }

    // MARK: Pointer and touch

    @objc private func handleHover(_ gesture: UIHoverGestureRecognizer) {
        switch gesture.state {
        case .began, .changed:
            let point = gesture.location(in: self)
            isHovered = bounds.contains(point)
            hoveredIndex = memberIndex(at: point) ?? -1
        default:
            isHovered = false
            hoveredIndex = -1
        }
        updateTargets()
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesBegan(touches, with: event)
        guard let touch = touches.first, isOpen, !dragging else { return }
        let index = memberIndex(at: touch.location(in: self)) ?? -1
        pressedIndex = index
        // A finger raises the card it presses, as hovering does with a pointer.
        if touch.type == .direct {
            hoveredIndex = index
        }
        updateTargets()
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesEnded(touches, with: event)
        releaseTouch(touches)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesCancelled(touches, with: event)
        releaseTouch(touches)
    }

    private func releaseTouch(_ touches: Set<UITouch>) {
        pressedIndex = -1
        if touches.first?.type == .direct {
            hoveredIndex = -1
        }
        updateTargets()
    }

    // MARK: Animation

    private func applyFlight(_ phase: String?, at index: Int) {
        guard memberStates.indices.contains(index) else { return }
        if phase == "waiting" {
            memberStates[index].lift.animate(to: 1, duration: 0.2, easing: .outCubic)
        } else if phase != nil {
            memberStates[index].lift.set(1)
        } else if memberStates[index].lift.value > 0 {
            memberStates[index].lift.animate(to: 0, duration: 0.3, easing: .inOutQuad)
        }
        frostingDirty = true
    }

    /// Points every animated value at its target, like desktop's bindings.
    private func updateTargets() {
        let now = CACurrentMediaTime()
        fold.animate(
            to: isOpen ? 1 : (isDropTarget || exchanging) ? 0.45 : peeking ? 0.3 : 0,
            duration: 0.46, easing: .outCubic, now: now
        )
        openness.animate(to: isOpen ? 1 : 0, duration: 0.6, easing: .linear, now: now)
        highlight.animate(
            to: isDropTarget || (isSelected && !isOpen) ? 1 : 0,
            duration: 0.14, easing: .outCubic, now: now
        )
        shownCenter.animate(to: fanCenter, duration: 0.26, easing: .outCubic, now: now)

        let riseTarget: CGFloat = isOpen ? 1 : isDropTarget ? 0.06 : (peeking && !exchanging) ? 0.1 : 0
        let raised = raisedIndex
        let hidden = hiddenIndex
        let reach = CGFloat(fanReach)
        for index in memberStates.indices {
            let fanSlot = CGFloat(index) - shownCenter.value
            let slot = isOpen ? fanSlot : clamp(fanSlot, -reach, reach)
            // Cards leave the folder from the middle outwards.
            memberStates[index].rise.animate(
                to: riseTarget, duration: 0.52, delay: 0.028 * Double(min(3, abs(slot))),
                easing: .bezier(0.3, 0.2, 0.1, 1), now: now
            )
            // The pointer can raise a card while another one returns to its gap.
            let isRaised = raised == index || (raised >= 0 && hoveredIndex == index)
            memberStates[index].raised.animate(to: isRaised ? 1 : 0, duration: 0.22, easing: .outCubic, now: now)
            let isPressed = pressedIndex == index && !dragging
            memberStates[index].press.animate(to: isPressed ? 1 : 0, duration: 0.11, easing: .outCubic, now: now)
            // Neighbors make room for the raised card, and clear the way for one that leaves the fan.
            let push: CGFloat = raised < 0 ? 0
                : CGFloat((index - raised).signum()) * (hidden >= 0 || pressedIndex == raised ? 7.5 : 3.2)
            memberStates[index].push.animate(to: push, duration: 0.22, easing: .outCubic, now: now)
            let pulled: CGFloat = dragIndex == index && dragOutside ? 1 : 0
            if dragIndex == index {
                memberStates[index].pull.animate(to: pulled, duration: 0.2, easing: .outCubic, now: now)
            } else {
                memberStates[index].pull.set(pulled)
            }
        }
        updateFanButtons()
        updateExpanded(notify: false)
        startClock()
    }

    private var anyAnimating: Bool {
        if fold.isAnimating || openness.isAnimating || highlight.isAnimating || shownCenter.isAnimating
            || appearScale.isAnimating || dragX.isAnimating || dragY.isAnimating
        {
            return true
        }
        return memberStates.contains {
            $0.rise.isAnimating || $0.raised.isAnimating || $0.press.isAnimating
                || $0.push.isAnimating || $0.pull.isAnimating || $0.lift.isAnimating
        }
    }

    private func startClock() {
        guard window != nil else { return }
        clock.start()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            clock.stop()
        } else if anyAnimating || frostingDirty {
            clock.start()
        }
    }

    private func tick(_ now: CFTimeInterval) -> Bool {
        var changed = false
        changed = fold.step(now) || changed
        changed = openness.step(now) || changed
        changed = highlight.step(now) || changed
        changed = shownCenter.step(now) || changed
        changed = appearScale.step(now) || changed
        changed = dragX.step(now) || changed
        changed = dragY.step(now) || changed
        for index in memberStates.indices {
            changed = memberStates[index].rise.step(now) || changed
            changed = memberStates[index].raised.step(now) || changed
            changed = memberStates[index].press.step(now) || changed
            changed = memberStates[index].push.step(now) || changed
            changed = memberStates[index].pull.step(now) || changed
            changed = memberStates[index].lift.step(now) || changed
        }
        if dragReturning, !dragX.isAnimating, !dragY.isAnimating {
            // A card on its way back to the fan is no longer held.
            dragReturning = false
            dragIndex = -1
            updateTargets()
            changed = true
        }
        if changed {
            frostingDirty = true
            applyLayout()
        }
        if frostingDirty {
            renderFrosting()
        }
        updateExpanded(notify: true)
        return anyAnimating
    }

    private func updateExpanded(notify: Bool) {
        let expanded = isOpen || openness.value > 0.001 || dragIndex >= 0 || exchanging
        guard expanded != isExpanded else { return }
        isExpanded = expanded
        if notify {
            onExpandedChange?()
        }
    }

    private var fanButtonsShown: (previous: Bool, next: Bool) = (false, false)

    private func updateFanButtons() {
        let shows = isOpen && overflowing && !dragging
        let previous = shows && fanCenter > CGFloat(fanReach)
        let next = shows && fanCenter < maximumCenter
        guard previous != fanButtonsShown.previous || next != fanButtonsShown.next else { return }
        fanButtonsShown = (previous, next)
        for (button, visible) in [(previousButton, previous), (nextButton, next)] {
            if visible { button.isHidden = false }
            UIView.animate(withDuration: 0.2, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                button.alpha = visible ? 1 : 0
            } completion: { _ in
                if button.alpha == 0 { button.isHidden = true }
            }
        }
    }

    // MARK: Layout

    override func layoutSubviews() {
        super.layoutSubviews()
        frostingDirty = true
        applyLayout()
        startClock()
    }

    private func applyLayout() {
        let u = unit
        guard u > 0 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)

        let scale = appearScale.value
        behindView.transform = .identity
        behindView.frame = bounds
        let appear = CGAffineTransform(translationX: bounds.midX, y: bounds.midY)
            .scaledBy(x: scale, y: scale)
            .translatedBy(x: -bounds.midX, y: -bounds.midY)
        behindView.transform = appear

        tabLayer.frame = CGRect(x: 7 * u, y: (4 - 5 * fold.value) * u, width: 71 * u, height: 60 * u)
        tabLayer.cornerRadius = 9 * u
        backLayer.frame = CGRect(x: 7 * u, y: tabLayer.frame.minY + 12 * u, width: 182 * u, height: 128 * u)
        backLayer.cornerRadius = 14 * u

        for index in thumbnails.indices {
            layoutMember(index)
        }
        layoutFront(appear: appear)
        layoutLabel(appear: appear)
        layoutFanButtons()

        CATransaction.commit()
    }

    private func layoutMember(_ index: Int) {
        let u = unit
        let view = thumbnails[index]
        let state = memberStates[index]
        let reach = CGFloat(fanReach)
        // Cards beyond the fan wait at its ends in the closed folder.
        let fanSlot = CGFloat(index) - shownCenter.value
        let slot = isOpen ? fanSlot : clamp(fanSlot, -reach, reach)
        let rise = state.rise.value
        let spread = pow(max(0, rise), 1.45)
        let place = fanPlace(slot, push: state.push.value, lift: 10 * state.raised.value)
        let dragged = dragIndex == index
        let lift = state.lift.value
        let pull = state.pull.value

        let centerX = u * mix(98 + 15 * slot, place.x, spread) + (dragged ? dragX.value : 0)
        let centerY = u * mix(mix(78 + 4 * abs(slot), place.y, rise), isOpen ? place.y : doorY(slot), lift)
            + (dragged ? dragY.value : 0)
        let canvasSize = view.canvasSize
        let width = mix(89 * u, canvasSize.width, pull)
        let height = mix(120 * u, canvasSize.height, pull)
        let rotation = mix(mix(3 * slot, place.angle, spread), 0, pull)
        let scale = mix(mix(0.93, 1, rise) * (1 + 0.08 * state.raised.value) * (1 - 0.06 * state.press.value), 1, pull)

        let phase = flights[members[index].card.id]
        let away = phase == "entering" || phase == "leaving"
        let opacity = away || hiddenIndex == index ? 0 : max(slotOpacity(fanSlot), min(1, 3 * lift))

        view.transform = .identity
        view.bounds = CGRect(x: 0, y: 0, width: max(1, width), height: max(1, height))
        view.center = CGPoint(x: centerX, y: centerY)
        view.transform = CGAffineTransform(rotationAngle: rotation * .pi / 180).scaledBy(x: scale, y: scale)
        view.alpha = opacity
        view.isHidden = opacity <= 0
        view.layer.zPosition = pull > 0 ? 1 : 0
        view.shadowStrength = 0.55 + 0.45 * rise
        view.borderWidth = 1 / max(canvasZoom, 0.01)
        if abs(fanSlot) < reach + 2 || lift > 0 {
            view.loadContentIfNeeded()
        }
    }

    private func layoutFront(appear: CGAffineTransform) {
        let u = unit
        let width = 189.5 * u
        let height = 104 * u
        let radius = 13 * u
        frontView.layer.transform = CATransform3DIdentity
        frontView.bounds = CGRect(x: 0, y: 0, width: width, height: height)
        frontView.center = CGPoint(x: 3.25 * u + width / 2, y: 41.5 * u + height).applying(appear)

        // Tilt the top edge toward the viewer around the bottom edge.
        var transform = CATransform3DIdentity
        transform.m34 = -1 / max(550 * u, 0.001)
        transform = CATransform3DRotate(transform, -32 * fold.value * .pi / 180, 1, 0, 0)
        let scale = appearScale.value
        frontView.layer.transform = CATransform3DConcat(transform, CATransform3DMakeScale(scale, scale, 1))

        let bounds = frontView.bounds
        frontView.layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: radius).cgPath
        frontView.layer.shadowRadius = 8 * u
        frontView.layer.shadowOffset = CGSize(width: 0, height: 7 * u)

        glassLayer.frame = bounds
        glassLayer.cornerRadius = radius
        tintLayer.frame = bounds
        tintLayer.cornerRadius = radius

        let amount = highlight.value
        let borderWidth = (1 + amount) / max(canvasZoom, 0.01)
        borderLayer.frame = bounds
        borderLayer.lineWidth = borderWidth
        borderLayer.path = UIBezierPath(
            roundedRect: bounds.insetBy(dx: borderWidth / 2, dy: borderWidth / 2),
            cornerRadius: max(0, radius - borderWidth / 2)
        ).cgPath
        borderLayer.strokeColor = restingBorderColor.folderBlend(highlightColor, amount).cgColor
    }

    private func layoutLabel(appear: CGAffineTransform) {
        let u = unit
        labelView.transform = .identity
        labelView.frame = CGRect(x: 0, y: labelTop, width: 196 * u, height: 42 * u)
        let scale = appearScale.value
        if scale != 1 {
            labelView.center = labelView.center.applying(appear)
            labelView.transform = CGAffineTransform(scaleX: scale, y: scale)
        }

        if labelFontUnit != u {
            labelFontUnit = u
            nameLabel.font = .systemFont(ofSize: max(0.1, 13 * u), weight: .medium)
            detailsLabel.font = .systemFont(ofSize: max(0.1, 11 * u))
        }
        nameLabel.frame = CGRect(x: 4 * u, y: 5 * u, width: 188 * u, height: 18 * u)
        detailsLabel.frame = CGRect(x: 0, y: 25 * u, width: 196 * u, height: ceil(detailsLabel.font.lineHeight))

        let amount = highlight.value
        let textWidth = min(nameLabel.bounds.width, nameLabel.intrinsicContentSize.width)
        let pillWidth = textWidth + 14 * u
        labelPill.frame = CGRect(x: nameLabel.frame.midX - pillWidth / 2, y: nameLabel.frame.midY - 10 * u, width: pillWidth, height: 20 * u)
        labelPill.layer.cornerRadius = 5 * u
        labelPill.alpha = amount
        labelPill.isHidden = amount <= 0
        labelPill.backgroundColor = highlightColor
        let text = UIColor.label.resolvedColor(with: traitCollection)
        nameLabel.textColor = text.folderBlend(.white, amount)

        // Fades out as zooming out shrinks the name, instead of popping away.
        labelView.alpha = clamp((u * canvasZoom - 0.3) / 0.15, 0, 1)
    }

    private func layoutFanButtons() {
        let u = unit
        let zoom = max(canvasZoom, 0.01)
        // A constant size on screen, a little larger for a finger than desktop's.
        let side = 30 * clamp(u * zoom, 0.8, 1.4) / zoom
        for button in [previousButton, nextButton] {
            let place = fanPlace(CGFloat(button.direction * (fanReach + 1)), push: 0, lift: 0)
            button.bounds = CGRect(x: 0, y: 0, width: side, height: side)
            button.center = CGPoint(x: place.x * u, y: place.y * u)
            button.zoom = zoom
        }
    }

    // MARK: Colors

    private var isDark: Bool { traitCollection.userInterfaceStyle == .dark }

    private var highlightColor: UIColor {
        (tintColor ?? .systemBlue).resolvedColor(with: traitCollection)
    }

    private var restingBorderColor: UIColor {
        isDark ? UIColor(white: 1, alpha: 0.16) : UIColor(white: 0, alpha: 0.09)
    }

    override func tintColorDidChange() {
        super.tintColorDidChange()
        applyLayout()
    }

    private func applyColors() {
        let back = isDark
            ? UIColor(red: 0x5b / 255, green: 0x5b / 255, blue: 0x60 / 255, alpha: 1)
            : UIColor(red: 0xc4 / 255, green: 0xc4 / 255, blue: 0xc6 / 255, alpha: 1)
        tabLayer.backgroundColor = back.cgColor
        backLayer.backgroundColor = back.cgColor
        tintLayer.colors = isDark
            ? [UIColor(red: 0.47, green: 0.47, blue: 0.5, alpha: 0.62).cgColor,
               UIColor(red: 0.36, green: 0.36, blue: 0.39, alpha: 0.72).cgColor]
            : [UIColor(white: 1, alpha: 0.74).cgColor, UIColor(white: 0.97, alpha: 0.74).cgColor]
        frontView.layer.shadowOpacity = isDark ? 0.4 : 0.2
        detailsLabel.textColor = UIColor.label.resolvedColor(with: traitCollection).withAlphaComponent(0.5)
        applyLayout()
    }

    // MARK: Frosting

    /// Draws what lies behind the front into a small bitmap and blurs it, like desktop's
    /// frosted glass. Only redrawn when the cards or the back move.
    private func renderFrosting() {
        frostingDirty = false
        let u = unit
        guard u > 0, let context = makeFrostContext() else { return }
        let width = Self.frostSize.width
        let height = Self.frostSize.height
        let front = CGRect(x: 3.25 * u, y: 41.5 * u, width: 189.5 * u, height: 104 * u)

        context.saveGState()
        context.setFillColor(UIColor.systemBackground.resolvedColor(with: traitCollection).cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        // UIKit's coordinates, with the front's rectangle filling the bitmap.
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        context.scaleBy(x: CGFloat(width) / front.width, y: CGFloat(height) / front.height)
        context.translateBy(x: -front.minX, y: -front.minY)
        context.interpolationQuality = .low

        render(tabLayer, in: context)
        render(backLayer, in: context)
        // Only the cards over the front show through it.
        let reach = front.insetBy(dx: -8 * u, dy: -8 * u)
        for view in thumbnails where !view.isHidden && view.frame.intersects(reach) {
            context.saveGState()
            context.setAlpha(view.alpha)
            render(view.layer, in: context)
            context.restoreGState()
        }
        context.restoreGState()

        if let data = context.data, let scratch = frostScratch {
            var source = vImage_Buffer(data: data, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: context.bytesPerRow)
            var destination = vImage_Buffer(data: scratch, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: context.bytesPerRow)
            // Four box blurs make a strong, smooth blur, close to desktop's.
            let kernel: UInt32 = 27
            let flags = vImage_Flags(kvImageEdgeExtend)
            for _ in 0..<2 {
                vImageBoxConvolve_ARGB8888(&source, &destination, nil, 0, 0, kernel, kernel, nil, flags)
                vImageBoxConvolve_ARGB8888(&destination, &source, nil, 0, 0, kernel, kernel, nil, flags)
            }
        }
        glassLayer.contents = context.makeImage()
    }

    /// Draws `layer` where it sits in this view, with its transform.
    private func render(_ layer: CALayer, in context: CGContext) {
        context.saveGState()
        context.translateBy(x: layer.position.x, y: layer.position.y)
        context.concatenate(CATransform3DGetAffineTransform(layer.transform))
        context.translateBy(
            x: -layer.bounds.width * layer.anchorPoint.x - layer.bounds.minX,
            y: -layer.bounds.height * layer.anchorPoint.y - layer.bounds.minY
        )
        layer.render(in: context)
        context.restoreGState()
    }

    private func makeFrostContext() -> CGContext? {
        if let frostContext { return frostContext }
        let width = Self.frostSize.width
        let height = Self.frostSize.height
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return nil }
        frostContext = context
        frostScratch = UnsafeMutableRawPointer.allocate(byteCount: context.bytesPerRow * height, alignment: 16)
        return context
    }
}

/// The round button at either end of an open fan that holds more than five cards.
private final class FanButton: UIControl {
    let direction: Int
    var zoom: CGFloat = 1 {
        didSet { if oldValue != zoom { setNeedsLayout() } }
    }

    private let chevron = UIImageView()

    init(direction: Int) {
        self.direction = direction
        super.init(frame: .zero)
        accessibilityTraits = .button
        isAccessibilityElement = true
        backgroundColor = .secondarySystemGroupedBackground
        chevron.image = UIImage(systemName: direction < 0 ? "chevron.left" : "chevron.right")
        chevron.contentMode = .scaleAspectFit
        chevron.tintColor = .label
        chevron.isUserInteractionEnabled = false
        addSubview(chevron)
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in
            self.layer.borderColor = UIColor.label.resolvedColor(with: self.traitCollection).withAlphaComponent(0.14).cgColor
        }
        layer.borderColor = UIColor.label.resolvedColor(with: traitCollection).withAlphaComponent(0.14).cgColor
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isHighlighted: Bool {
        didSet {
            transform = isHighlighted ? CGAffineTransform(scaleX: 0.92, y: 0.92) : .identity
            backgroundColor = UIColor.secondarySystemGroupedBackground.withAlphaComponent(1)
                .resolvedColor(with: traitCollection)
                .folderBlend(.label.resolvedColor(with: traitCollection), isHighlighted ? 0.12 : 0)
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.width / 2
        layer.borderWidth = 1 / max(zoom, 0.01)
        let side = bounds.width * 14 / 30
        chevron.frame = CGRect(x: (bounds.width - side) / 2, y: (bounds.height - side) / 2, width: side, height: side)
    }
}

// MARK: - Flight

/// Carries a card between its place on the canvas and the opening of a folder, like desktop's
/// CanvasFolderFlight. Lives in world coordinates, above the cards.
@MainActor
final class CanvasFolderFlightView: UIView {
    let cardID: String
    let entering: Bool

    var onLaunch: (() -> Void)?
    var onFinish: (() -> Void)?

    private let card: CanvasCardDto
    private let door: CanvasFolderView.Door
    private let home: CGPoint
    private let delay: CFTimeInterval
    private let thumbnail = CanvasFolderThumbnailView()
    /// The card as it looks on the canvas. Cards that look different in a folder blend into it.
    private let overlay: UIImageView?
    /// 0 at the folder, 1 on the canvas.
    private var progress: CanvasFolderAnimatedValue
    private var launched: Bool
    private var startTime: CFTimeInterval = 0
    private var finished = false

    private lazy var clock = CanvasFolderClock { [weak self] now in
        self?.tick(now) ?? false
    }

    init(
        member: CanvasFolderView.Member,
        entering: Bool,
        door: CanvasFolderView.Door,
        home: CGPoint,
        overlay image: UIImage?,
        waits: Bool,
        delay: CFTimeInterval,
        cornerRadiusPercent: CGFloat,
        zoom: CGFloat
    ) {
        card = member.card
        cardID = member.card.id
        self.entering = entering
        self.door = door
        self.home = home
        self.delay = delay
        progress = CanvasFolderAnimatedValue(entering ? 1 : 0)
        // Stay hidden during the delay while the folder still shows the card.
        launched = !waits
        overlay = image.map { UIImageView(image: $0) }
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        isHidden = !launched
        thumbnail.cornerRadiusPercent = cornerRadiusPercent
        thumbnail.borderWidth = 1 / max(zoom, 0.01)
        thumbnail.configure(card: member.card, excerpt: member.excerpt, linkPreview: member.linkPreview)
        thumbnail.loadContentIfNeeded()
        addSubview(thumbnail)
        if let overlay {
            overlay.contentMode = .scaleToFill
            overlay.layer.anchorPoint = .zero
            addSubview(overlay)
        }
        applyLayout()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func start() {
        startTime = CACurrentMediaTime()
        clock.start()
    }

    func stop() {
        clock.stop()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { clock.stop() }
    }

    private func tick(_ now: CFTimeInterval) -> Bool {
        if !progress.isAnimating, progress.value == (entering ? 1 : 0), !finished {
            guard now - startTime >= delay else { return true }
            launched = true
            isHidden = false
            onLaunch?()
            progress.animate(
                to: entering ? 0 : 1,
                duration: 0.44,
                easing: entering ? .bezier(0.32, 0.12, 0.25, 1) : .bezier(0.3, 0.1, 0.15, 1),
                now: now
            )
        }
        _ = progress.step(now)
        applyLayout()
        if !progress.isAnimating, !finished {
            finished = true
            onFinish?()
            return false
        }
        return true
    }

    private func applyLayout() {
        let p = progress.value
        let homeSize = thumbnail.canvasSize
        let width = max(1, mix(door.size.width, homeSize.width, p))
        let height = max(1, mix(door.size.height, homeSize.height, p))
        // Rise a little on the way, like a tossed card.
        let distance = hypot(home.x - door.center.x, home.y - door.center.y)
        let toss = sin(.pi * p) * min(60, 0.14 * distance)
        transform = .identity
        bounds = CGRect(x: 0, y: 0, width: width, height: height)
        center = CGPoint(x: mix(door.center.x, home.x, p), y: mix(door.center.y, home.y, p) - toss)
        transform = CGAffineTransform(rotationAngle: mix(door.rotation, 0, p) * .pi / 180)

        thumbnail.frame = bounds
        // Cards have no shadow on the canvas.
        thumbnail.shadowStrength = 0.55 * (1 - p) + 0.45 * sin(.pi * p)
        if let overlay, let size = overlay.image?.size, size.width > 0, size.height > 0 {
            overlay.transform = .identity
            overlay.bounds = CGRect(origin: .zero, size: CGSize(width: homeSize.width, height: homeSize.height))
            overlay.center = .zero
            overlay.transform = CGAffineTransform(scaleX: width / homeSize.width, y: height / homeSize.height)
            overlay.alpha = clamp((p - 0.4) / 0.5, 0, 1)
        }
    }
}
