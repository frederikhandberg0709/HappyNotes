import UIKit

/// Screen-space overlay drawing alignment guides, spacing guides, and marquee
/// selection boxes above the infinite canvas viewport.
final class CanvasGuideOverlayView: UIView {
    var alignmentGuides: [AlignmentGuideDto] = [] {
        didSet { setNeedsDisplay() }
    }

    var spacingGuides: [SpacingGuideDto] = [] {
        didSet { setNeedsDisplay() }
    }

    /// Marquee selection rectangle in screen (overlay) coordinates.
    var marqueeRect: CGRect? {
        didSet { setNeedsDisplay() }
    }

    /// Current viewport transform from world coordinates to overlay coordinates.
    var panOffset: CGPoint = .zero {
        didSet {
            if !alignmentGuides.isEmpty || !spacingGuides.isEmpty {
                setNeedsDisplay()
            }
        }
    }

    var zoomScale: CGFloat = 1.0 {
        didSet {
            if !alignmentGuides.isEmpty || !spacingGuides.isEmpty {
                setNeedsDisplay()
            }
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        isUserInteractionEnabled = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func clearGuides() {
        alignmentGuides = []
        spacingGuides = []
    }

    private func toScreen(_ x: Double, _ y: Double) -> CGPoint {
        CGPoint(
            x: CGFloat(x) * zoomScale + panOffset.x,
            y: CGFloat(y) * zoomScale + panOffset.y
        )
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }

        let accent = tintColor ?? UIColor.systemBlue

        // 1. Marquee selection box
        if let marquee = marqueeRect {
            let normalized = marquee.standardized
            ctx.saveGState()
            ctx.setFillColor(accent.withAlphaComponent(0.12).cgColor)
            ctx.setStrokeColor(accent.withAlphaComponent(0.75).cgColor)
            ctx.setLineWidth(1.0)
            let path = UIBezierPath(roundedRect: normalized, cornerRadius: 4)
            ctx.addPath(path.cgPath)
            ctx.drawPath(using: .fillStroke)
            ctx.restoreGState()
        }

        // 2. Alignment guides
        if !alignmentGuides.isEmpty {
            ctx.saveGState()
            let guideColor = UIColor.systemPink
            ctx.setStrokeColor(guideColor.cgColor)
            ctx.setLineWidth(1.0)

            for guide in alignmentGuides {
                let start: CGPoint
                let end: CGPoint
                switch guide.orientation {
                case .vertical:
                    start = toScreen(guide.position, guide.start)
                    end = toScreen(guide.position, guide.end)
                case .horizontal:
                    start = toScreen(guide.start, guide.position)
                    end = toScreen(guide.end, guide.position)
                }
                ctx.move(to: start)
                ctx.addLine(to: end)
                ctx.strokePath()

                // Small cross markers at snapped edges/centers
                let markerRadius: CGFloat = 3.0
                for m in guide.markers {
                    let pt: CGPoint
                    switch guide.orientation {
                    case .vertical:
                        pt = toScreen(guide.position, m)
                    case .horizontal:
                        pt = toScreen(m, guide.position)
                    }
                    ctx.move(to: CGPoint(x: pt.x - markerRadius, y: pt.y - markerRadius))
                    ctx.addLine(to: CGPoint(x: pt.x + markerRadius, y: pt.y + markerRadius))
                    ctx.move(to: CGPoint(x: pt.x - markerRadius, y: pt.y + markerRadius))
                    ctx.addLine(to: CGPoint(x: pt.x + markerRadius, y: pt.y - markerRadius))
                    ctx.strokePath()
                }
            }
            ctx.restoreGState()
        }

        // 3. Spacing guides
        if !spacingGuides.isEmpty {
            ctx.saveGState()
            let spacingColor = UIColor.systemOrange
            let pillAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold),
                .foregroundColor: UIColor.white,
            ]

            for guide in spacingGuides {
                if let ext = guide.extension {
                    ctx.saveGState()
                    ctx.setStrokeColor(spacingColor.withAlphaComponent(0.45).cgColor)
                    ctx.setLineWidth(1.0)
                    ctx.setLineDash(phase: 0, lengths: [3, 3])
                    let extStart: CGPoint
                    let extEnd: CGPoint
                    switch ext.orientation {
                    case .vertical:
                        extStart = toScreen(ext.position, ext.start)
                        extEnd = toScreen(ext.position, ext.end)
                    case .horizontal:
                        extStart = toScreen(ext.start, ext.position)
                        extEnd = toScreen(ext.end, ext.position)
                    }
                    ctx.move(to: extStart)
                    ctx.addLine(to: extEnd)
                    ctx.strokePath()
                    ctx.restoreGState()
                }

                let start: CGPoint
                let end: CGPoint
                let tickDx: CGFloat
                let tickDy: CGFloat
                switch guide.orientation {
                case .horizontal:
                    start = toScreen(guide.start, guide.crossPosition)
                    end = toScreen(guide.end, guide.crossPosition)
                    tickDx = 0
                    tickDy = 4
                case .vertical:
                    start = toScreen(guide.crossPosition, guide.start)
                    end = toScreen(guide.crossPosition, guide.end)
                    tickDx = 4
                    tickDy = 0
                }

                ctx.setStrokeColor(spacingColor.cgColor)
                ctx.setLineWidth(1.25)
                ctx.move(to: start)
                ctx.addLine(to: end)
                ctx.move(to: CGPoint(x: start.x - tickDx, y: start.y - tickDy))
                ctx.addLine(to: CGPoint(x: start.x + tickDx, y: start.y + tickDy))
                ctx.move(to: CGPoint(x: end.x - tickDx, y: end.y - tickDy))
                ctx.addLine(to: CGPoint(x: end.x + tickDx, y: end.y + tickDy))
                ctx.strokePath()

                let label = "\(Int(round(guide.distance)))" as NSString
                let size = label.size(withAttributes: pillAttrs)
                let mid = CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)
                let pillRect = CGRect(
                    x: mid.x - size.width / 2 - 4,
                    y: mid.y - size.height / 2 - 2,
                    width: size.width + 8,
                    height: size.height + 4
                )
                let pillPath = UIBezierPath(roundedRect: pillRect, cornerRadius: 4)
                ctx.setFillColor(spacingColor.cgColor)
                ctx.addPath(pillPath.cgPath)
                ctx.fillPath()
                label.draw(
                    at: CGPoint(x: pillRect.minX + 4, y: pillRect.minY + 2),
                    withAttributes: pillAttrs
                )
            }
            ctx.restoreGState()
        }
    }
}
