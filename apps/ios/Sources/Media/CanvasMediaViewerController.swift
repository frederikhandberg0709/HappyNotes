import AVFoundation
import AVKit
import UIKit

/// Shows a canvas's images and videos in front of the canvas, like desktop's `MediaViewer`.
///
/// - Media zooms out of its card into the viewer over the blurred, dimmed canvas, and
///   flies back into its card on close. Media whose card is off screen fades instead.
/// - Swiping sideways pages through the canvas's other images and videos, and the card
///   of the media on show is hidden on the canvas, so it is never in two places.
/// - Swiping up or down, pinching an image well below its fitted size, tapping outside
///   the media, the close button or Escape closes the viewer.
///
/// The viewer holds `accessToken` (the canvas's Space) while it is open, since
/// `AVPlayer` reads a video for as long as it plays.
final class CanvasMediaViewerController: UIViewController {
    struct Item {
        let path: String
        let isVideo: Bool
        let fileName: String
        /// The cards on the canvas that show this file.
        let cardIDs: [String]
        /// A card's preview, shown until the full image or video loads.
        let preview: UIImage?
        /// Width over height, when known.
        let aspect: CGFloat?
    }

    /// Where a card shows its media, in window coordinates.
    struct Home {
        var center: CGPoint
        var size: CGSize
        var rotation: CGFloat
        var cornerRadius: CGFloat
    }

    /// The card that `Item` flies out of and back into, and where it is. Given the opened
    /// card, which it should prefer. Nil when none of the item's cards is on screen.
    var homeProvider: ((Item, String?) -> (cardID: String, home: Home)?)?
    /// The card to hide on the canvas while its media shows here. Nil once the viewer closes.
    var onHomeCardChange: ((String?) -> Void)?

    private enum Phase {
        case idle, opening, open, closing
    }

    private static let openDuration: TimeInterval = 0.52
    private static let closeDuration: TimeInterval = 0.4
    /// Eases out of its place before speeding up, and glides to a stop, like desktop's flight.
    private static var flightTiming: UICubicTimingParameters {
        UICubicTimingParameters(controlPoint1: CGPoint(x: 0.3, y: 0.05), controlPoint2: CGPoint(x: 0.1, y: 1))
    }

    private let items: [Item]
    private var currentIndex: Int
    private let openedCardID: String?
    private var accessToken: ScopedAccessToken?
    private var phase = Phase.idle

    private let blurView = UIVisualEffectView(effect: nil)
    private let dimView = UIView()
    private let pageController = UIPageViewController(
        transitionStyle: .scroll,
        navigationOrientation: .horizontal,
        options: [.interPageSpacing: 16]
    )
    private let closeButton = UIButton(type: .system)
    private let captionLabel = UILabel()
    private let pageControl = UIPageControl()
    private let footer = UIStackView()

    private lazy var dismissPan = UIPanGestureRecognizer(target: self, action: #selector(handleDismissPan(_:)))
    private lazy var backgroundTap = UITapGestureRecognizer(target: self, action: #selector(handleBackgroundTap(_:)))

    private var currentPage: CanvasMediaPageController? {
        pageController.viewControllers?.first as? CanvasMediaPageController
    }

    init(items: [Item], startIndex: Int, openedCardID: String?, accessToken: ScopedAccessToken?) {
        self.items = items
        self.currentIndex = items.indices.contains(startIndex) ? startIndex : 0
        self.openedCardID = openedCardID
        self.accessToken = accessToken
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .overFullScreen
        modalPresentationCapturesStatusBarAppearance = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }
    override var canBecomeFirstResponder: Bool { true }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        view.overrideUserInterfaceStyle = .dark
        view.accessibilityViewIsModal = true

        blurView.frame = view.bounds
        blurView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(blurView)

        // Lighter over the blur, so the canvas still reads through.
        dimView.backgroundColor = UIColor(white: 0, alpha: 0.5)
        dimView.frame = view.bounds
        dimView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        dimView.alpha = 0
        view.addSubview(dimView)

        pageController.dataSource = items.count > 1 ? self : nil
        pageController.delegate = self
        addChild(pageController)
        pageController.view.frame = view.bounds
        pageController.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        pageController.view.backgroundColor = .clear
        // Shown by the flight that brings the media in.
        pageController.view.alpha = 0
        view.addSubview(pageController.view)
        pageController.didMove(toParent: self)
        if let page = makePage(at: currentIndex) {
            pageController.setViewControllers([page], direction: .forward, animated: false)
        }

        configureChrome()
        updateChrome()

        dismissPan.delegate = self
        dismissPan.maximumNumberOfTouches = 1
        view.addGestureRecognizer(dismissPan)
        backgroundTap.delegate = self
        backgroundTap.cancelsTouchesInView = false
        view.addGestureRecognizer(backgroundTap)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        becomeFirstResponder()
        if phase == .idle {
            open()
        }
    }

    override func accessibilityPerformEscape() -> Bool {
        close()
        return true
    }

    override var keyCommands: [UIKeyCommand]? {
        let previous = UIKeyCommand(input: UIKeyCommand.inputLeftArrow, modifierFlags: [], action: #selector(showPreviousPage))
        let next = UIKeyCommand(input: UIKeyCommand.inputRightArrow, modifierFlags: [], action: #selector(showNextPage))
        previous.wantsPriorityOverSystemBehavior = true
        next.wantsPriorityOverSystemBehavior = true
        return [
            UIKeyCommand(title: "Close", action: #selector(closeFromCommand), input: UIKeyCommand.inputEscape),
            previous,
            next,
        ]
    }

    // MARK: - Chrome

    private func configureChrome() {
        var configuration: UIButton.Configuration
        if #available(iOS 26, *) {
            configuration = .glass()
        } else {
            configuration = .filled()
            configuration.baseBackgroundColor = UIColor(white: 0.16, alpha: 0.8)
            configuration.baseForegroundColor = .white
            configuration.cornerStyle = .capsule
        }
        configuration.image = UIImage(
            systemName: "xmark",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
        )
        closeButton.configuration = configuration
        closeButton.accessibilityLabel = "Close"
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        closeButton.addAction(UIAction { [weak self] _ in self?.close() }, for: .primaryActionTriggered)
        view.addSubview(closeButton)

        captionLabel.textAlignment = .center
        captionLabel.numberOfLines = 1
        captionLabel.lineBreakMode = .byTruncatingMiddle
        captionLabel.adjustsFontForContentSizeCategory = true

        pageControl.numberOfPages = items.count
        pageControl.hidesForSinglePage = true
        pageControl.isHidden = items.count < 2
        pageControl.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.showPage(self.pageControl.currentPage, animated: true)
        }, for: .valueChanged)

        footer.axis = .vertical
        footer.alignment = .fill
        footer.spacing = 2
        footer.translatesAutoresizingMaskIntoConstraints = false
        footer.addArrangedSubview(captionLabel)
        footer.addArrangedSubview(pageControl)
        view.addSubview(footer)

        let safeArea = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            closeButton.topAnchor.constraint(equalTo: safeArea.topAnchor, constant: 6),
            closeButton.trailingAnchor.constraint(equalTo: safeArea.trailingAnchor, constant: -12),
            closeButton.widthAnchor.constraint(equalToConstant: 44),
            closeButton.heightAnchor.constraint(equalToConstant: 44),

            footer.leadingAnchor.constraint(equalTo: safeArea.leadingAnchor, constant: 20),
            footer.trailingAnchor.constraint(equalTo: safeArea.trailingAnchor, constant: -20),
            footer.bottomAnchor.constraint(equalTo: safeArea.bottomAnchor, constant: items.count > 1 ? 0 : -14),
        ])

        closeButton.alpha = 0
        footer.alpha = 0
    }

    private func updateChrome() {
        guard items.indices.contains(currentIndex) else { return }
        let name = items[currentIndex].fileName
        let (base, ext) = NoteAttachmentsViewController.splitExtension(name)
        captionLabel.attributedText = FileDisplayFormatting.attributedFileName(
            baseName: base,
            visibleExtension: ext,
            font: .preferredFont(forTextStyle: .subheadline),
            textColor: UIColor(white: 0.9, alpha: 1),
            extensionColor: UIColor(white: 0.9, alpha: 0.5)
        )
        captionLabel.accessibilityLabel = name
        pageControl.currentPage = currentIndex
    }

    /// The caption and dots step aside while an image is zoomed, like desktop.
    private var footerAlpha: CGFloat {
        currentPage?.isZoomed == true ? 0 : 1
    }

    private func setChromeShown(_ shown: Bool) {
        closeButton.alpha = shown ? 1 : 0
        footer.alpha = shown ? footerAlpha : 0
    }

    // MARK: - Pages

    private func makePage(at index: Int) -> CanvasMediaPageController? {
        guard items.indices.contains(index) else { return nil }
        let page = CanvasMediaPageController(item: items[index], index: index, hasPageDots: items.count > 1)
        page.onZoomedChange = { [weak self, weak page] _ in
            guard let self, let page, page === self.currentPage, self.phase == .open else { return }
            UIView.animate(withDuration: 0.16, delay: 0, options: [.beginFromCurrentState, .curveEaseInOut]) {
                self.footer.alpha = self.footerAlpha
            }
        }
        page.onPinchClose = { [weak self, weak page] in
            guard let self, page === self.currentPage else { return }
            self.close()
        }
        return page
    }

    @objc private func showPreviousPage() {
        showPage(currentIndex - 1, animated: true)
    }

    @objc private func showNextPage() {
        showPage(currentIndex + 1, animated: true)
    }

    private func showPage(_ index: Int, animated: Bool) {
        guard phase == .open, index != currentIndex, let page = makePage(at: index) else {
            pageControl.currentPage = currentIndex
            return
        }
        let previous = currentPage
        let direction: UIPageViewController.NavigationDirection = index > currentIndex ? .forward : .reverse
        pageController.setViewControllers([page], direction: direction, animated: animated)
        previous?.pause()
        didShowPage(page)
    }

    private func didShowPage(_ page: CanvasMediaPageController) {
        currentIndex = page.index
        updateChrome()
        footer.alpha = footerAlpha
        onHomeCardChange?(homeProvider?(page.item, openedCardID)?.cardID)
        page.autoplay = true
    }

    // MARK: - Opening and Closing

    private func open() {
        guard let page = currentPage else {
            dismiss(animated: false)
            return
        }
        phase = .opening
        view.layoutIfNeeded()
        page.view.layoutIfNeeded()
        let target = page.view.convert(page.displayedMediaFrame, to: view)
        let destination = homeProvider?(page.item, openedCardID)
        onHomeCardChange?(destination?.cardID)

        guard let home = destination?.home else {
            pageController.view.transform = CGAffineTransform(scaleX: 0.94, y: 0.94)
            UIView.animate(withDuration: 0.22, delay: 0, options: [.curveEaseOut]) {
                self.showBackdrop(true)
                self.pageController.view.alpha = 1
                self.pageController.view.transform = .identity
                self.setChromeShown(true)
            } completion: { _ in
                self.finishOpening()
            }
            return
        }

        let flight = makeFlightView(image: page.displayImage)
        place(flight, home: home)
        view.insertSubview(flight, aboveSubview: pageController.view)
        page.setContentHidden(true)
        pageController.view.alpha = 1

        let animator = UIViewPropertyAnimator(duration: Self.openDuration, timingParameters: Self.flightTiming)
        animator.addAnimations {
            self.showBackdrop(true)
            self.place(flight, center: CGPoint(x: target.midX, y: target.midY), size: target.size, rotation: 0, cornerRadius: 0)
        }
        // The controls arrive once the media has mostly landed.
        animator.addAnimations({ self.setChromeShown(true) }, delayFactor: 0.5)
        animator.addCompletion { _ in
            page.setContentHidden(false)
            flight.removeFromSuperview()
            self.finishOpening()
        }
        animator.startAnimation()
    }

    private func finishOpening() {
        phase = .open
        currentPage?.autoplay = true
    }

    @objc private func closeFromCommand() {
        close()
    }

    func close() {
        guard phase == .open else { return }
        phase = .closing
        let page = currentPage
        page?.pause()
        let destination = page.flatMap { homeProvider?($0.item, openedCardID) }
        onHomeCardChange?(destination?.cardID)

        guard let page, let home = destination?.home else {
            UIView.animate(withDuration: 0.18, delay: 0, options: [.curveEaseOut]) {
                self.view.alpha = 0
            } completion: { _ in
                self.finishClosing()
            }
            return
        }

        let source = page.view.convert(page.displayedMediaFrame, to: view)
        let flight = makeFlightView(image: page.displayImage)
        place(flight, center: CGPoint(x: source.midX, y: source.midY), size: source.size, rotation: 0, cornerRadius: 0)
        view.insertSubview(flight, aboveSubview: pageController.view)
        page.setContentHidden(true)

        let animator = UIViewPropertyAnimator(duration: Self.closeDuration, timingParameters: Self.flightTiming)
        animator.addAnimations {
            self.showBackdrop(false)
            self.place(flight, home: home)
        }
        animator.addAnimations {
            self.setChromeShown(false)
        }
        animator.addCompletion { _ in
            self.finishClosing()
        }
        animator.startAnimation()
    }

    private func finishClosing() {
        onHomeCardChange?(nil)
        accessToken?.invalidate()
        accessToken = nil
        dismiss(animated: false)
    }

    private func showBackdrop(_ shown: Bool) {
        blurView.effect = shown ? UIBlurEffect(style: .systemThinMaterialDark) : nil
        dimView.alpha = shown ? 1 : 0
    }

    private func makeFlightView(image: UIImage?) -> UIImageView {
        let flight = UIImageView(image: image)
        flight.contentMode = .scaleAspectFill
        flight.clipsToBounds = true
        flight.layer.cornerCurve = .continuous
        flight.backgroundColor = image == nil ? UIColor(white: 0.18, alpha: 1) : .clear
        flight.isUserInteractionEnabled = false
        return flight
    }

    private func place(_ flight: UIView, home: Home) {
        place(
            flight,
            center: view.convert(home.center, from: nil),
            size: home.size,
            rotation: home.rotation,
            cornerRadius: home.cornerRadius
        )
    }

    private func place(_ flight: UIView, center: CGPoint, size: CGSize, rotation: CGFloat, cornerRadius: CGFloat) {
        flight.transform = .identity
        flight.bounds = CGRect(origin: .zero, size: size)
        flight.center = center
        flight.transform = CGAffineTransform(rotationAngle: rotation)
        flight.layer.cornerRadius = cornerRadius
    }

    // MARK: - Gestures

    @objc private func handleBackgroundTap(_ gesture: UITapGestureRecognizer) {
        guard phase == .open, let page = currentPage else { return }
        let point = gesture.location(in: view)
        let media = page.view.convert(page.displayedMediaFrame, to: view)
        if !media.contains(point) {
            close()
        }
    }

    @objc private func handleDismissPan(_ gesture: UIPanGestureRecognizer) {
        guard let page = currentPage else { return }
        let translation = gesture.translation(in: view)
        let progress = min(1, abs(translation.y) / max(1, view.bounds.height * 0.4))
        switch gesture.state {
        case .changed:
            let scale = 1 - 0.3 * progress
            page.dragTransform = CGAffineTransform(translationX: translation.x, y: translation.y)
                .scaledBy(x: scale, y: scale)
            dimView.alpha = 1 - progress
            closeButton.alpha = max(0, 1 - progress * 4)
            footer.alpha = max(0, 1 - progress * 4) * footerAlpha
        case .ended, .cancelled, .failed:
            let velocity = gesture.velocity(in: view).y
            let flung = abs(velocity) > 900 && (velocity > 0) == (translation.y > 0)
            if gesture.state == .ended, abs(translation.y) > 110 || flung {
                close()
            } else {
                UIView.animate(withDuration: 0.4, delay: 0, usingSpringWithDamping: 0.86, initialSpringVelocity: 0) {
                    page.dragTransform = .identity
                    self.dimView.alpha = 1
                    self.setChromeShown(true)
                }
            }
        default:
            break
        }
    }
}

// MARK: - UIGestureRecognizerDelegate

extension CanvasMediaViewerController: UIGestureRecognizerDelegate {
    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard phase == .open, let page = currentPage else { return false }
        if gestureRecognizer === dismissPan {
            // A zoomed image pans instead.
            guard !page.isZoomed else { return false }
            let velocity = dismissPan.velocity(in: view)
            return abs(velocity.y) > abs(velocity.x)
        }
        return true
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard let touched = touch.view else { return true }
        // Buttons, the page dots and the video controls handle their own touches.
        return !(touched is UIControl) && !touched.isDescendant(of: closeButton) && !touched.isDescendant(of: footer)
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        // Paging and image panning wait to see whether the drag closes the viewer.
        gestureRecognizer === dismissPan && otherGestureRecognizer.view is UIScrollView
            && otherGestureRecognizer is UIPanGestureRecognizer
    }
}

// MARK: - UIPageViewControllerDataSource & Delegate

extension CanvasMediaViewerController: UIPageViewControllerDataSource, UIPageViewControllerDelegate {
    func pageViewController(
        _ pageViewController: UIPageViewController,
        viewControllerBefore viewController: UIViewController
    ) -> UIViewController? {
        guard let page = viewController as? CanvasMediaPageController else { return nil }
        return makePage(at: page.index - 1)
    }

    func pageViewController(
        _ pageViewController: UIPageViewController,
        viewControllerAfter viewController: UIViewController
    ) -> UIViewController? {
        guard let page = viewController as? CanvasMediaPageController else { return nil }
        return makePage(at: page.index + 1)
    }

    func pageViewController(
        _ pageViewController: UIPageViewController,
        didFinishAnimating finished: Bool,
        previousViewControllers: [UIViewController],
        transitionCompleted completed: Bool
    ) {
        guard completed, let page = currentPage else { return }
        for previous in previousViewControllers where previous !== page {
            (previous as? CanvasMediaPageController)?.pause()
        }
        didShowPage(page)
    }
}

// MARK: - Page

/// One image or video in `CanvasMediaViewerController`. An image fits the space between
/// the close button and the caption, and zooms like `MediaViewerViewController`'s. A video
/// plays in an `AVPlayerViewController` sized to the video, over its preview until it loads.
private final class CanvasMediaPageController: UIViewController {
    let item: CanvasMediaViewerController.Item
    let index: Int

    /// Plays a video once it loads. Set when the page becomes the one on show.
    var autoplay = false {
        didSet {
            if autoplay, !oldValue {
                playerController?.player?.play()
            }
        }
    }

    var onZoomedChange: ((Bool) -> Void)?
    var onPinchClose: (() -> Void)?

    /// Holds the media, so a drag to close can move it without disturbing the paging.
    private let contentView = UIView()
    private let hasPageDots: Bool
    private var zoomView: ZoomableImageView?
    private let posterView = UIImageView()
    private var playerController: AVPlayerViewController?
    private var itemStatusObservation: NSKeyValueObservation?
    private let statusLabel = UILabel()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private var fullImage: UIImage?
    private var aspect: CGFloat

    init(item: CanvasMediaViewerController.Item, index: Int, hasPageDots: Bool) {
        self.item = item
        self.index = index
        self.hasPageDots = hasPageDots
        let previewAspect = item.preview.flatMap { image -> CGFloat? in
            image.size.height > 0 ? image.size.width / image.size.height : nil
        }
        self.aspect = item.aspect ?? previewAspect ?? (item.isVideo ? 16.0 / 9.0 : 1)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    deinit {
        itemStatusObservation?.invalidate()
    }

    var isZoomed: Bool { zoomView?.isZoomed ?? false }

    /// The sharpest image of the media at hand, for the flights in and out.
    var displayImage: UIImage? { fullImage ?? item.preview }

    var dragTransform: CGAffineTransform {
        get { contentView.transform }
        set { contentView.transform = newValue }
    }

    /// Where the media shows right now, zoom and drag included, in this page's coordinates.
    var displayedMediaFrame: CGRect {
        if let zoomView, zoomView.image != nil {
            return zoomView.imageView.convert(zoomView.imageView.bounds, to: view)
        }
        return contentView.convert(fittedMediaFrame, to: view)
    }

    func setContentHidden(_ hidden: Bool) {
        contentView.isHidden = hidden
    }

    func pause() {
        autoplay = false
        playerController?.player?.pause()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        contentView.frame = view.bounds
        contentView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(contentView)

        statusLabel.font = .preferredFont(forTextStyle: .body)
        statusLabel.adjustsFontForContentSizeCategory = true
        statusLabel.textColor = UIColor(white: 1, alpha: 0.7)
        statusLabel.textAlignment = .center
        statusLabel.numberOfLines = 0
        statusLabel.isHidden = true
        contentView.addSubview(statusLabel)

        spinner.color = .white
        spinner.hidesWhenStopped = true
        contentView.addSubview(spinner)

        if item.isVideo {
            loadVideo()
        } else {
            loadImage()
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let fit = fitRect
        zoomView?.fitRect = fit
        let media = fittedMediaFrame
        posterView.frame = media
        playerController?.view.frame = media
        spinner.center = CGPoint(x: fit.midX, y: fit.midY)
        let labelSize = statusLabel.sizeThatFits(CGSize(width: min(440, fit.width - 40), height: .greatestFiniteMagnitude))
        statusLabel.bounds = CGRect(origin: .zero, size: labelSize)
        statusLabel.center = CGPoint(x: fit.midX, y: fit.midY)
    }

    /// The space media fits in: clear of the close button above and the caption below.
    private var fitRect: CGRect {
        let safe = view.safeAreaInsets
        let side: CGFloat = traitCollection.horizontalSizeClass == .regular ? 24 : 0
        let top = safe.top + 56
        let bottom = safe.bottom + (hasPageDots ? 64 : 48)
        return CGRect(
            x: safe.left + side,
            y: top,
            width: max(1, view.bounds.width - safe.left - safe.right - 2 * side),
            height: max(1, view.bounds.height - top - bottom)
        )
    }

    /// The media at its fitted size, in `contentView`'s coordinates.
    private var fittedMediaFrame: CGRect {
        if let zoomView, let image = zoomView.image, image.size.width > 0, image.size.height > 0 {
            return AVMakeRect(aspectRatio: image.size, insideRect: fitRect)
        }
        return AVMakeRect(aspectRatio: CGSize(width: aspect, height: 1), insideRect: fitRect)
    }

    private func showStatus(_ message: String) {
        spinner.stopAnimating()
        statusLabel.text = message
        statusLabel.isHidden = false
        posterView.isHidden = true
        zoomView?.isHidden = true
        view.setNeedsLayout()
    }

    // MARK: Image

    private func loadImage() {
        let zoomView = ZoomableImageView(frame: contentView.bounds)
        zoomView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        zoomView.imageView.accessibilityLabel = item.fileName
        zoomView.onZoomedChange = { [weak self, weak zoomView] zoomed in
            guard let self else { return }
            // The full image loaded while the preview was zoomed.
            if !zoomed, let zoomView, let fullImage = self.fullImage, zoomView.image !== fullImage {
                zoomView.image = fullImage
            }
            self.onZoomedChange?(zoomed)
        }
        zoomView.onPinchClose = { [weak self] in
            self?.onPinchClose?()
        }
        contentView.insertSubview(zoomView, at: 0)
        self.zoomView = zoomView
        zoomView.image = item.preview
        if item.preview == nil {
            spinner.startAnimating()
        }

        let path = item.path
        Task { @MainActor [weak self] in
            do {
                let image = try await MediaFileLoader.loadImage(atPath: path)
                guard let self else { return }
                self.spinner.stopAnimating()
                self.fullImage = image
                // Keep the preview while it is zoomed, so the view doesn't jump.
                if !zoomView.isZoomed {
                    zoomView.image = image
                }
            } catch {
                self?.showStatus("Unable to display image.")
            }
        }
    }

    // MARK: Video

    private func loadVideo() {
        posterView.image = item.preview
        posterView.contentMode = .scaleAspectFill
        posterView.clipsToBounds = true
        posterView.isAccessibilityElement = true
        posterView.accessibilityLabel = item.fileName
        contentView.insertSubview(posterView, at: 0)
        if item.preview == nil {
            spinner.startAnimating()
        }

        let path = item.path
        Task { @MainActor [weak self] in
            do {
                let url = try await MediaFileLoader.prepareFile(atPath: path)
                let asset = AVURLAsset(url: url)
                let isPlayable = try await asset.load(.isPlayable)
                let tracks = try await asset.loadTracks(withMediaType: .video)
                var aspect: CGFloat?
                if let track = tracks.first {
                    let (size, transform) = try await track.load(.naturalSize, .preferredTransform)
                    let oriented = CGRect(origin: .zero, size: size).applying(transform)
                    if oriented.width != 0, oriented.height != 0 {
                        aspect = abs(oriented.width) / abs(oriented.height)
                    }
                }
                guard let self else { return }
                guard isPlayable, !tracks.isEmpty else {
                    self.showStatus("Unable to play video.")
                    return
                }
                if let aspect {
                    self.aspect = aspect
                }
                self.attachPlayer(AVPlayerItem(asset: asset))
            } catch {
                self?.showVideoError(error)
            }
        }
    }

    private func attachPlayer(_ playerItem: AVPlayerItem) {
        let controller = AVPlayerViewController()
        controller.player = AVPlayer(playerItem: playerItem)
        controller.videoGravity = .resizeAspect
        // The preview shows through until the first frame.
        controller.view.backgroundColor = .clear
        controller.view.accessibilityLabel = item.fileName

        addChild(controller)
        contentView.addSubview(controller.view)
        controller.didMove(toParent: self)
        playerController = controller
        view.setNeedsLayout()
        view.layoutIfNeeded()

        itemStatusObservation = playerItem.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            DispatchQueue.main.async {
                self?.playerItemStatusChanged(item)
            }
        }
        if autoplay {
            controller.player?.play()
        }
    }

    private func playerItemStatusChanged(_ playerItem: AVPlayerItem) {
        switch playerItem.status {
        case .readyToPlay:
            spinner.stopAnimating()
        case .failed:
            playerController?.view.isHidden = true
            showVideoError(playerItem.error)
        default:
            break
        }
    }

    private func showVideoError(_ error: Error?) {
        let reason = error?.localizedDescription ?? ""
        showStatus(reason.isEmpty ? "Unable to play video." : "Unable to play video: \(reason)")
    }
}
