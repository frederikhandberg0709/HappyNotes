import UIKit

/// Opens and closes the tab overview the way Safari does: the screen shrinks
/// into the selected tab's card, and the chosen card grows back to fill the
/// screen.
///
/// The zoom maps the part of the screen a tab's preview shows (the document
/// between the bars) onto the card, so the shrinking screen lands exactly on
/// the card's preview. Opening, the card fades in over it near the end, which
/// also covers previews that aren't snapshots (Quick Look thumbnails,
/// placeholders). Closing, the card's border and close button fade at once and
/// its preview grows with the screen, then fades into the live screen (a tab
/// just switched to may still be loading its document). With Reduce Motion on,
/// or without a card to zoom to, the overview cross-fades instead.
@MainActor
final class TabOverviewTransition: NSObject, UIViewControllerTransitioningDelegate {
    /// The selected tab's id when the animation starts.
    var selectedTabID: () -> Int32 = { 0 }
    /// Where the selected tab's preview sits on screen, in window coordinates
    /// (nil when that screen isn't showing).
    var previewFrame: () -> CGRect? = { nil }

    func animationController(
        forPresented presented: UIViewController,
        presenting: UIViewController,
        source: UIViewController
    ) -> UIViewControllerAnimatedTransitioning? {
        // Taken now: once the transition starts, the presenting screen draws
        // empty.
        let screen = UIAccessibility.isReduceMotionEnabled ? nil : Self.snapshot(presenting.view, afterScreenUpdates: false)
        return Animator(transition: self, presenting: true, screen: screen)
    }

    func animationController(forDismissed dismissed: UIViewController) -> UIViewControllerAnimatedTransitioning? {
        Animator(transition: self, presenting: false, screen: nil)
    }

    /// An image of `view` as it looks on screen.
    fileprivate static func snapshot(_ view: UIView?, afterScreenUpdates: Bool) -> UIView? {
        guard let view, view.window != nil, view.bounds.width > 1, view.bounds.height > 1 else { return nil }
        let format = UIGraphicsImageRendererFormat(for: view.traitCollection)
        format.opaque = true
        let image = UIGraphicsImageRenderer(bounds: view.bounds, format: format).image { _ in
            view.drawHierarchy(in: view.bounds, afterScreenUpdates: afterScreenUpdates)
        }
        return UIImageView(image: image)
    }

    @MainActor
    private final class Animator: NSObject, UIViewControllerAnimatedTransitioning {
        static let zoomDuration: TimeInterval = 0.45
        static let fadeDuration: TimeInterval = 0.25

        private weak var transition: TabOverviewTransition?
        private let presenting: Bool
        private let presentingScreen: UIView?

        init(transition: TabOverviewTransition, presenting: Bool, screen: UIView?) {
            self.transition = transition
            self.presenting = presenting
            self.presentingScreen = screen
        }

        func transitionDuration(using context: UIViewControllerContextTransitioning?) -> TimeInterval {
            UIAccessibility.isReduceMotionEnabled ? Self.fadeDuration : Self.zoomDuration
        }

        func animateTransition(using context: UIViewControllerContextTransitioning) {
            if presenting {
                animatePresentation(context)
            } else {
                animateDismissal(context)
            }
        }

        // MARK: - Open

        private func animatePresentation(_ context: UIViewControllerContextTransitioning) {
            let container = context.containerView
            guard let toController = context.viewController(forKey: .to),
                  let toView = context.view(forKey: .to) ?? toController.view
            else {
                context.completeTransition(false)
                return
            }
            toView.frame = context.finalFrame(for: toController)
            container.addSubview(toView)
            toView.layoutIfNeeded()

            guard !UIAccessibility.isReduceMotionEnabled,
                  let transition,
                  let overview = Self.overview(in: toController),
                  let cell = overview.zoomCell(forTab: transition.selectedTabID()),
                  let fromView = context.viewController(forKey: .from)?.view,
                  let screen = presentingScreen
            else {
                crossFade(in: toView, context: context)
                return
            }

            let card = cell.cardView
            let zoom = ZoomView(
                screen: screen,
                images: cell.zoomImages(),
                screenFrame: fromView.convert(fromView.bounds, to: container),
                cardFrame: card.convert(card.bounds, to: container),
                source: Self.sourceFrame(transition.previewFrame(), in: container),
                cardCornerRadius: card.layer.cornerRadius,
                screenCornerRadius: Self.screenCornerRadius(of: container)
            )
            zoom.showScreen()
            zoom.cardView.alpha = 0
            container.addSubview(zoom)
            card.alpha = 0
            overview.gridView.alpha = 0

            let animator = UIViewPropertyAnimator(duration: Self.zoomDuration, dampingRatio: 0.88) {
                zoom.showCard()
                overview.gridView.alpha = 1
            }
            animator.addCompletion { _ in
                card.alpha = 1
                zoom.removeFromSuperview()
                context.completeTransition(!context.transitionWasCancelled)
            }
            animator.startAnimation()
            UIView.animate(withDuration: 0.2, delay: Self.zoomDuration * 0.4, options: .curveEaseOut) {
                zoom.cardView.alpha = 1
            }
        }

        // MARK: - Close

        private func animateDismissal(_ context: UIViewControllerContextTransitioning) {
            let container = context.containerView
            guard let fromController = context.viewController(forKey: .from),
                  let fromView = context.view(forKey: .from) ?? fromController.view
            else {
                context.completeTransition(false)
                return
            }
            let toController = context.viewController(forKey: .to)
            let toView = context.view(forKey: .to)
            if let toView, let toController {
                toView.frame = context.finalFrame(for: toController)
                container.insertSubview(toView, belowSubview: fromView)
                toView.layoutIfNeeded()
            }

            // The tab chosen may be new (New Tab, Open Quickly) and not on the
            // grid yet; reload so its card is there to zoom from.
            let overview = Self.overview(in: fromController)
            overview?.reload(animated: false)
            let screenView = toView ?? toController?.view
            guard !UIAccessibility.isReduceMotionEnabled,
                  let transition,
                  let overview,
                  let cell = overview.zoomCell(forTab: transition.selectedTabID()),
                  let screenView,
                  let screen = screenView.snapshotView(afterScreenUpdates: true)
                      ?? TabOverviewTransition.snapshot(screenView, afterScreenUpdates: true)
            else {
                crossFade(out: fromView, context: context)
                return
            }

            let card = cell.cardView
            let zoom = ZoomView(
                screen: screen,
                images: cell.zoomImages(),
                screenFrame: screenView.convert(screenView.bounds, to: container),
                cardFrame: card.convert(card.bounds, to: container),
                source: Self.sourceFrame(transition.previewFrame(), in: container),
                cardCornerRadius: card.layer.cornerRadius,
                screenCornerRadius: Self.screenCornerRadius(of: container)
            )
            zoom.showCard()
            zoom.contentView.alpha = 1
            container.addSubview(zoom)
            card.alpha = 0

            let animator = UIViewPropertyAnimator(duration: Self.zoomDuration, dampingRatio: 0.9) {
                zoom.showScreen()
                overview.gridView.alpha = 0
            }
            animator.addCompletion { _ in
                card.alpha = 1
                overview.gridView.alpha = 1
                let finished = !context.transitionWasCancelled
                if finished {
                    fromView.removeFromSuperview()
                }
                // The container goes away with the overview; finish the fade
                // into the live screen on the window.
                if finished, let window = container.window {
                    zoom.frame = container.convert(zoom.frame, to: window)
                    window.addSubview(zoom)
                } else {
                    zoom.removeFromSuperview()
                }
                context.completeTransition(finished)
                UIView.animate(withDuration: 0.2, delay: 0, options: .curveEaseOut, animations: {
                    zoom.alpha = 0
                }, completion: { _ in
                    zoom.removeFromSuperview()
                })
            }
            animator.startAnimation()
            UIView.animate(withDuration: 0.15, delay: 0, options: .curveEaseIn) {
                zoom.cardView.alpha = 0
            }
        }

        // MARK: - Fallback

        private func crossFade(in view: UIView, context: UIViewControllerContextTransitioning) {
            view.alpha = 0
            UIView.animate(withDuration: Self.fadeDuration, animations: {
                view.alpha = 1
            }, completion: { _ in
                context.completeTransition(!context.transitionWasCancelled)
            })
        }

        private func crossFade(out view: UIView, context: UIViewControllerContextTransitioning) {
            UIView.animate(withDuration: Self.fadeDuration, animations: {
                view.alpha = 0
            }, completion: { _ in
                let finished = !context.transitionWasCancelled
                if finished {
                    view.removeFromSuperview()
                }
                view.alpha = 1
                context.completeTransition(finished)
            })
        }

        // MARK: - Helpers

        private static func overview(in controller: UIViewController) -> TabOverviewViewController? {
            if let overview = controller as? TabOverviewViewController {
                return overview
            }
            return (controller as? UINavigationController)?.viewControllers.first as? TabOverviewViewController
        }

        /// The preview's frame in `container`, or the screen between the bars
        /// when it isn't known.
        private static func sourceFrame(_ windowFrame: CGRect?, in container: UIView) -> CGRect {
            if let windowFrame, windowFrame.width > 1, windowFrame.height > 1 {
                return container.convert(windowFrame, from: nil)
            }
            let insets = container.safeAreaInsets
            return container.bounds.inset(by: UIEdgeInsets(top: insets.top, left: 0, bottom: insets.bottom, right: 0))
        }

        /// Roughly the display's own corner radius, so the screen doesn't show
        /// square corners as it starts to shrink.
        private static func screenCornerRadius(of container: UIView) -> CGFloat {
            guard (container.window?.safeAreaInsets.bottom ?? 0) > 0 else { return 0 }
            return container.traitCollection.userInterfaceIdiom == .pad ? 18 : 44
        }
    }
}

/// The moving piece: a snapshot of the screen in a rounded clip that goes
/// between the whole screen and a card. The card's images sit on the part of
/// the screen they show, so they grow and shrink with it.
@MainActor
private final class ZoomView: UIView {
    /// The card as shown on the grid: preview, border and close button.
    let cardView: UIImageView
    /// The card's preview alone.
    let contentView: UIImageView

    private let screen: UIView
    private let screenFrame: CGRect
    private let cardFrame: CGRect
    private let cardCornerRadius: CGFloat
    private let screenCornerRadius: CGFloat
    /// The screen's scale and origin when it fits the card.
    private let scale: CGFloat
    private let screenOriginInCard: CGPoint
    /// The part of the screen the card shows, in screen coordinates.
    private let cardRectOnScreen: CGRect

    /// `source` is the part of the screen the card's preview shows (filling
    /// the card's width, top-aligned, like `TabPreviewView`); frames are in the
    /// superview's coordinates.
    init(
        screen: UIView,
        images: (card: UIImage, content: UIImage),
        screenFrame: CGRect,
        cardFrame: CGRect,
        source: CGRect,
        cardCornerRadius: CGFloat,
        screenCornerRadius: CGFloat
    ) {
        self.screen = screen
        self.screenFrame = screenFrame
        self.cardFrame = cardFrame
        self.cardCornerRadius = cardCornerRadius
        self.screenCornerRadius = screenCornerRadius
        let scale = max(cardFrame.width / max(1, source.width), cardFrame.height / max(1, source.height))
        self.scale = scale
        let origin = CGPoint(
            x: (cardFrame.width - source.width * scale) / 2 - (source.minX - screenFrame.minX) * scale,
            y: -(source.minY - screenFrame.minY) * scale
        )
        self.screenOriginInCard = origin
        self.cardRectOnScreen = CGRect(
            x: -origin.x / scale,
            y: -origin.y / scale,
            width: cardFrame.width / scale,
            height: cardFrame.height / scale
        )
        self.cardView = UIImageView(image: images.card)
        self.contentView = UIImageView(image: images.content)
        super.init(frame: screenFrame)
        clipsToBounds = true
        layer.cornerCurve = .continuous
        isUserInteractionEnabled = false

        screen.bounds = CGRect(origin: .zero, size: screenFrame.size)
        addSubview(screen)
        contentView.alpha = 0
        addSubview(contentView)
        addSubview(cardView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func showCard() {
        frame = cardFrame
        layer.cornerRadius = cardCornerRadius
        screen.transform = CGAffineTransform(scaleX: scale, y: scale)
        screen.center = CGPoint(
            x: screenOriginInCard.x + screenFrame.width * scale / 2,
            y: screenOriginInCard.y + screenFrame.height * scale / 2
        )
        let cardBounds = CGRect(origin: .zero, size: cardFrame.size)
        cardView.frame = cardBounds
        contentView.frame = cardBounds
    }

    func showScreen() {
        frame = screenFrame
        layer.cornerRadius = screenCornerRadius
        screen.transform = .identity
        screen.center = CGPoint(x: screenFrame.width / 2, y: screenFrame.height / 2)
        cardView.frame = cardRectOnScreen
        contentView.frame = cardRectOnScreen
    }
}
