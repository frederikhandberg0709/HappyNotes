import UIKit

/// Zoomable image page matching the desktop `ImageTabView`.
///
/// At rest the image fits `fitRect`. Pinching zooms up to `maxZoom` times the
/// fitted size and rubber-bands below it, and a double tap toggles `doubleTapZoom`
/// at the tapped point. A zoomed image pans across the whole view, so it can
/// slide behind the navigation bar, but each edge can still be brought clear of
/// the safe area.
final class ZoomableImageView: UIScrollView, UIScrollViewDelegate {
    static let doubleTapZoom: CGFloat = 2
    static let maxZoom: CGFloat = 6

    /// Where the image sits at its fitted size, in this view's frame coordinates.
    var fitRect: CGRect = .zero {
        didSet {
            if fitRect != oldValue {
                setNeedsLayout()
            }
        }
    }

    var image: UIImage? {
        get { imageView.image }
        set { setImage(newValue) }
    }

    /// Called when the image starts or stops being zoomed past its fitted size.
    var onZoomedChange: ((Bool) -> Void)?

    /// Called when a pinch lets go well below the fitted size, to close the viewer
    /// showing the image. Without it, the image just springs back.
    var onPinchClose: (() -> Void)?
    private static let pinchCloseScale: CGFloat = 0.8
    private weak var observedPinch: UIPinchGestureRecognizer?

    private(set) var isZoomed = false

    let imageView = UIImageView()
    private var lastLayoutSize: CGSize = .zero
    private var lastFitRect: CGRect = .zero
    private var lastSafeAreaInsets: UIEdgeInsets = .zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        delegate = self
        contentInsetAdjustmentBehavior = .never
        showsVerticalScrollIndicator = false
        showsHorizontalScrollIndicator = false
        decelerationRate = .fast
        bouncesZoom = true
        alwaysBounceVertical = false
        alwaysBounceHorizontal = false

        imageView.isAccessibilityElement = true
        imageView.accessibilityTraits = .image
        addSubview(imageView)

        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        addGestureRecognizer(doubleTap)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.size != lastLayoutSize || fitRect != lastFitRect || safeAreaInsets != lastSafeAreaInsets {
            lastLayoutSize = bounds.size
            lastFitRect = fitRect
            lastSafeAreaInsets = safeAreaInsets
            updateZoomScales()
        }
        updateContentInsets()
        observePinchIfNeeded()
    }

    func resetZoom(animated: Bool) {
        setZoomScale(minimumZoomScale, animated: animated)
    }

    // MARK: - UIScrollViewDelegate

    func viewForZooming(in scrollView: UIScrollView) -> UIView? {
        imageView.image == nil ? nil : imageView
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        updateZoomedState()
        updateContentInsets()
    }

    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        updateZoomedState()
        updateContentInsets()
    }

    // MARK: - Private

    private func setImage(_ newImage: UIImage?) {
        minimumZoomScale = 1
        maximumZoomScale = 1
        zoomScale = 1
        imageView.image = newImage
        let size = newImage?.size ?? .zero
        imageView.frame = CGRect(origin: .zero, size: size)
        contentSize = size
        lastLayoutSize = .zero
        setNeedsLayout()
        layoutIfNeeded()
        updateZoomedState()
    }

    private func updateZoomScales() {
        let imageSize = imageView.image?.size ?? .zero
        guard imageSize.width > 0, imageSize.height > 0, fitRect.width > 0, fitRect.height > 0 else {
            return
        }

        let previousFitScale = minimumZoomScale
        let relativeZoom = zoomScale / max(previousFitScale, .leastNonzeroMagnitude)
        let fitScale = min(fitRect.width / imageSize.width, fitRect.height / imageSize.height)

        minimumZoomScale = fitScale
        maximumZoomScale = fitScale * Self.maxZoom
        // Keep the zoom level relative to the fitted size across rotation and resizing.
        zoomScale = isZoomed ? min(maximumZoomScale, fitScale * relativeZoom) : fitScale
    }

    /// Positions the content with insets so the image is centered on `fitRect`
    /// while it is smaller than the safe area, then slides continuously toward
    /// the safe area's edges as it grows. A larger image can scroll until each of
    /// its edges reaches the safe area.
    private func updateContentInsets() {
        let content = contentSize
        let viewport = bounds.size
        let safe = bounds.size == .zero ? .zero : safeAreaInsets
        guard content.width > 0, content.height > 0 else { return }

        func leading(content: CGFloat, viewport: CGFloat, safeLeading: CGFloat, safeTrailing: CGFloat,
                     fitMin: CGFloat, fitLength: CGFloat) -> CGFloat
        {
            let safeMax = viewport - safeTrailing
            guard content < safeMax - safeLeading else { return safeLeading }
            let centered = fitMin + (fitLength - content) / 2
            return min(max(centered, safeLeading), safeMax - content)
        }

        let left = leading(content: content.width, viewport: viewport.width,
                           safeLeading: safe.left, safeTrailing: safe.right,
                           fitMin: fitRect.minX, fitLength: fitRect.width)
        let top = leading(content: content.height, viewport: viewport.height,
                          safeLeading: safe.top, safeTrailing: safe.bottom,
                          fitMin: fitRect.minY, fitLength: fitRect.height)
        let insets = UIEdgeInsets(
            top: top,
            left: left,
            bottom: max(safe.bottom, viewport.height - content.height - top),
            right: max(safe.right, viewport.width - content.width - left)
        )
        if insets != contentInset {
            contentInset = insets
        }
        // At the fitted size the image doesn't scroll, so pin it in place.
        if !isZoomed && !isZooming && !isZoomBouncing {
            let pinned = CGPoint(x: -insets.left, y: -insets.top)
            if contentOffset != pinned {
                contentOffset = pinned
            }
        }
    }

    private func updateZoomedState() {
        let zoomed = imageView.image != nil && zoomScale > minimumZoomScale * 1.0001
        guard zoomed != isZoomed else { return }
        isZoomed = zoomed
        onZoomedChange?(zoomed)
    }

    /// The pinch only exists once the image can zoom.
    private func observePinchIfNeeded() {
        guard let pinch = pinchGestureRecognizer, pinch !== observedPinch else { return }
        pinch.addTarget(self, action: #selector(handlePinchState(_:)))
        observedPinch = pinch
    }

    @objc private func handlePinchState(_ pinch: UIPinchGestureRecognizer) {
        guard pinch.state == .ended, let onPinchClose, imageView.image != nil,
              zoomScale < minimumZoomScale * Self.pinchCloseScale
        else { return }
        onPinchClose()
    }

    @objc private func handleDoubleTap(_ recognizer: UITapGestureRecognizer) {
        guard imageView.image != nil else { return }
        if isZoomed {
            resetZoom(animated: true)
            return
        }

        let bounds = imageView.bounds
        let location = recognizer.location(in: imageView)
        let focus = CGPoint(
            x: min(max(location.x, bounds.minX), bounds.maxX),
            y: min(max(location.y, bounds.minY), bounds.maxY)
        )
        let scale = min(maximumZoomScale, minimumZoomScale * Self.doubleTapZoom)
        let size = CGSize(width: self.bounds.width / scale, height: self.bounds.height / scale)
        zoom(to: CGRect(x: focus.x - size.width / 2, y: focus.y - size.height / 2,
                        width: size.width, height: size.height),
             animated: true)
    }
}
