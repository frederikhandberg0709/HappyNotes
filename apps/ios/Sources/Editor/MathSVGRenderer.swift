import UIKit

/// Draws the SVG that Rust's math typesetter (`leaf-math` / RaTeX) produces for
/// `RenderedMathOverlayDto.svg`.
///
/// The SVG is self-contained and uses a small, fixed vocabulary: glyph outlines as
/// `<path d="M L C Q Z">`, fraction bars as `<rect>`, dashed rules as `<line>`, and
/// (rarely) `<text>` for emoji/CJK fallbacks. Rendering it with Core Graphics keeps
/// math vector-sharp at every scale without a WebView.
enum MathSVGRenderer {
    struct Document {
        var viewBox: CGRect
        var elements: [Element]
    }

    enum Element {
        case path(CGPath, fill: UIColor?, stroke: UIColor?, strokeWidth: CGFloat)
        case rect(CGRect, fill: UIColor)
        case line(from: CGPoint, to: CGPoint, color: UIColor, width: CGFloat, dash: [CGFloat])
        case text(String, origin: CGPoint, fontSize: CGFloat, color: UIColor)
    }

    private static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 256
        return cache
    }()

    /// Renders `svg` into an image of `size` points (scaled to the screen).
    static func image(svg: String, size: CGSize, scale: CGFloat) -> UIImage? {
        guard size.width > 0, size.height > 0 else { return nil }
        let key = "\(svg.hashValue)|\(svg.count)|\(size.width)x\(size.height)@\(scale)" as NSString
        if let cached = cache.object(forKey: key) {
            return cached
        }
        guard let document = parse(svg) else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        let image = renderer.image { context in
            draw(document, in: CGRect(origin: .zero, size: size), context: context.cgContext)
        }
        cache.setObject(image, forKey: key)
        return image
    }

    static func draw(_ document: Document, in rect: CGRect, context: CGContext) {
        let viewBox = document.viewBox
        guard viewBox.width > 0, viewBox.height > 0 else { return }
        context.saveGState()
        context.translateBy(x: rect.minX, y: rect.minY)
        context.scaleBy(x: rect.width / viewBox.width, y: rect.height / viewBox.height)
        context.translateBy(x: -viewBox.minX, y: -viewBox.minY)
        for element in document.elements {
            switch element {
            case let .path(path, fill, stroke, strokeWidth):
                if let fill {
                    context.addPath(path)
                    context.setFillColor(fill.cgColor)
                    context.fillPath(using: .winding)
                }
                if let stroke {
                    context.addPath(path)
                    context.setStrokeColor(stroke.cgColor)
                    context.setLineWidth(strokeWidth)
                    context.setLineCap(.round)
                    context.setLineJoin(.round)
                    context.strokePath()
                }
            case let .rect(frame, fill):
                context.setFillColor(fill.cgColor)
                context.fill(frame)
            case let .line(from, to, color, width, dash):
                context.setStrokeColor(color.cgColor)
                context.setLineWidth(width)
                context.setLineDash(phase: 0, lengths: dash)
                context.move(to: from)
                context.addLine(to: to)
                context.strokePath()
                context.setLineDash(phase: 0, lengths: [])
            case let .text(string, origin, fontSize, color):
                let font = UIFont.systemFont(ofSize: fontSize)
                UIGraphicsPushContext(context)
                (string as NSString).draw(
                    at: CGPoint(x: origin.x, y: origin.y - font.ascender),
                    withAttributes: [.font: font, .foregroundColor: color]
                )
                UIGraphicsPopContext()
            }
        }
        context.restoreGState()
    }

    // MARK: - Parsing

    static func parse(_ svg: String) -> Document? {
        let scanner = TagScanner(svg)
        var viewBox: CGRect?
        var elements: [Element] = []
        while let tag = scanner.nextTag() {
            switch tag.name {
            case "svg":
                if let box = tag.attributes["viewBox"].map(numbers), box.count == 4 {
                    viewBox = CGRect(x: box[0], y: box[1], width: box[2], height: box[3])
                } else if let w = tag.attributes["width"].flatMap(number), let h = tag.attributes["height"].flatMap(number) {
                    viewBox = CGRect(x: 0, y: 0, width: w, height: h)
                }
            case "path":
                guard let d = tag.attributes["d"], let path = pathFromData(d) else { continue }
                let fill = paint(tag.attributes["fill"] ?? "black", opacity: tag.attributes["fill-opacity"])
                let stroke = paint(tag.attributes["stroke"] ?? "none", opacity: tag.attributes["stroke-opacity"])
                let width = tag.attributes["stroke-width"].flatMap(number) ?? 1
                elements.append(.path(path, fill: fill, stroke: stroke, strokeWidth: width))
            case "rect":
                let frame = CGRect(
                    x: tag.attributes["x"].flatMap(number) ?? 0,
                    y: tag.attributes["y"].flatMap(number) ?? 0,
                    width: tag.attributes["width"].flatMap(number) ?? 0,
                    height: tag.attributes["height"].flatMap(number) ?? 0
                )
                if let fill = paint(tag.attributes["fill"] ?? "black", opacity: tag.attributes["fill-opacity"]) {
                    elements.append(.rect(frame, fill: fill))
                }
            case "line":
                let from = CGPoint(
                    x: tag.attributes["x1"].flatMap(number) ?? 0,
                    y: tag.attributes["y1"].flatMap(number) ?? 0
                )
                let to = CGPoint(
                    x: tag.attributes["x2"].flatMap(number) ?? 0,
                    y: tag.attributes["y2"].flatMap(number) ?? 0
                )
                guard let color = paint(tag.attributes["stroke"] ?? "none", opacity: tag.attributes["stroke-opacity"]) else {
                    continue
                }
                let dash = tag.attributes["stroke-dasharray"].map(numbers) ?? []
                elements.append(.line(
                    from: from,
                    to: to,
                    color: color,
                    width: tag.attributes["stroke-width"].flatMap(number) ?? 1,
                    dash: dash
                ))
            case "text":
                let origin = CGPoint(
                    x: tag.attributes["x"].flatMap(number) ?? 0,
                    y: tag.attributes["y"].flatMap(number) ?? 0
                )
                let size = tag.attributes["font-size"].flatMap(number) ?? 16
                let color = paint(tag.attributes["fill"] ?? "black", opacity: tag.attributes["fill-opacity"]) ?? .label
                elements.append(.text(unescape(tag.content), origin: origin, fontSize: size, color: color))
            default:
                continue
            }
        }
        guard let viewBox else { return nil }
        return Document(viewBox: viewBox, elements: elements)
    }

    static func number(_ value: String) -> CGFloat? {
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        let digits = trimmed.hasSuffix("pt") || trimmed.hasSuffix("px") ? String(trimmed.dropLast(2)) : trimmed
        return Double(digits).map { CGFloat($0) }
    }

    static func numbers(_ value: String) -> [CGFloat] {
        value.split(whereSeparator: { $0 == " " || $0 == "," }).compactMap { number(String($0)) }
    }

    /// Parses `none`, `#rgb`, `#rrggbb`, `rgb(r,g,b)`, and `rgba(r,g,b,a)` plus an
    /// optional `*-opacity` attribute.
    static func paint(_ value: String, opacity: String?) -> UIColor? {
        let trimmed = value.trimmingCharacters(in: .whitespaces).lowercased()
        guard trimmed != "none", !trimmed.isEmpty else { return nil }
        let alphaMultiplier = opacity.flatMap(number) ?? 1
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 1
        if trimmed.hasPrefix("#") {
            let hex = String(trimmed.dropFirst())
            let expanded = hex.count == 3 ? hex.map { "\($0)\($0)" }.joined() : hex
            guard expanded.count >= 6, let value = UInt64(expanded.prefix(6), radix: 16) else { return nil }
            r = CGFloat((value >> 16) & 0xFF) / 255
            g = CGFloat((value >> 8) & 0xFF) / 255
            b = CGFloat(value & 0xFF) / 255
            if expanded.count == 8, let alpha = UInt64(expanded.suffix(2), radix: 16) {
                a = CGFloat(alpha) / 255
            }
        } else if let open = trimmed.firstIndex(of: "("), trimmed.hasSuffix(")") {
            let parts = numbers(String(trimmed[trimmed.index(after: open)..<trimmed.index(before: trimmed.endIndex)]))
            guard parts.count >= 3 else { return nil }
            r = parts[0] / 255
            g = parts[1] / 255
            b = parts[2] / 255
            if parts.count >= 4 {
                a = parts[3] > 1 ? parts[3] / 255 : parts[3]
            }
        } else if trimmed == "black" {
            r = 0; g = 0; b = 0
        } else if trimmed == "white" {
            r = 1; g = 1; b = 1
        } else {
            return .label
        }
        return UIColor(red: r, green: g, blue: b, alpha: a * alphaMultiplier)
    }

    /// Builds a `CGPath` from SVG path data (absolute and relative M, L, H, V, C, Q, Z).
    static func pathFromData(_ data: String) -> CGPath? {
        let path = CGMutablePath()
        var tokens = PathTokenizer(data)
        var command: Character = "M"
        var current = CGPoint.zero
        var subpathStart = CGPoint.zero
        var hasPoint = false

        while let next = tokens.peek() {
            if case let .command(letter) = next {
                command = letter
                tokens.advance()
                if letter == "Z" || letter == "z" {
                    path.closeSubpath()
                    current = subpathStart
                    continue
                }
            }
            let relative = command.isLowercase
            let base = relative ? current : .zero
            func point() -> CGPoint? {
                guard let x = tokens.number(), let y = tokens.number() else { return nil }
                return CGPoint(x: base.x + x, y: base.y + y)
            }
            switch command.uppercased() {
            case "M":
                guard let p = point() else { return hasPoint ? path : nil }
                path.move(to: p)
                current = p
                subpathStart = p
                hasPoint = true
                // Subsequent coordinate pairs are implicit line-tos.
                command = relative ? "l" : "L"
            case "L":
                guard let p = point() else { return hasPoint ? path : nil }
                path.addLine(to: p)
                current = p
            case "H":
                guard let x = tokens.number() else { return path }
                current = CGPoint(x: (relative ? current.x : 0) + x, y: current.y)
                path.addLine(to: current)
            case "V":
                guard let y = tokens.number() else { return path }
                current = CGPoint(x: current.x, y: (relative ? current.y : 0) + y)
                path.addLine(to: current)
            case "C":
                guard let c1 = point(), let c2 = point(), let p = point() else { return path }
                path.addCurve(to: p, control1: c1, control2: c2)
                current = p
            case "Q":
                guard let c = point(), let p = point() else { return path }
                path.addQuadCurve(to: p, control: c)
                current = p
            default:
                // Unsupported command: skip its token to avoid looping forever.
                tokens.advance()
            }
        }
        return hasPoint ? path : nil
    }

    private static func unescape(_ text: String) -> String {
        text.replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&amp;", with: "&")
    }
}

// MARK: - Minimal XML tag scanner

private final class TagScanner {
    struct Tag {
        var name: String
        var attributes: [String: String]
        var content: String
    }

    private let chars: [Character]
    private var index = 0

    init(_ source: String) {
        chars = Array(source)
    }

    func nextTag() -> Tag? {
        while index < chars.count {
            guard chars[index] == "<" else {
                index += 1
                continue
            }
            index += 1
            if index < chars.count, chars[index] == "/" || chars[index] == "?" || chars[index] == "!" {
                skipPast(">")
                continue
            }
            let name = readName()
            var attributes: [String: String] = [:]
            var selfClosing = false
            while index < chars.count {
                skipWhitespace()
                guard index < chars.count else { break }
                if chars[index] == "/" {
                    selfClosing = true
                    index += 1
                    continue
                }
                if chars[index] == ">" {
                    index += 1
                    break
                }
                let key = readName()
                skipWhitespace()
                guard index < chars.count, chars[index] == "=" else {
                    if key.isEmpty { index += 1 }
                    continue
                }
                index += 1
                skipWhitespace()
                guard index < chars.count else { break }
                let quote = chars[index]
                if quote == "\"" || quote == "'" {
                    index += 1
                    let start = index
                    while index < chars.count, chars[index] != quote {
                        index += 1
                    }
                    attributes[key] = String(chars[start..<min(index, chars.count)])
                    index += 1
                }
            }
            var content = ""
            if !selfClosing, name == "text" {
                let start = index
                while index < chars.count, chars[index] != "<" {
                    index += 1
                }
                content = String(chars[start..<index])
            }
            return Tag(name: name, attributes: attributes, content: content)
        }
        return nil
    }

    private func readName() -> String {
        let start = index
        while index < chars.count {
            let c = chars[index]
            if c.isLetter || c.isNumber || c == "-" || c == ":" || c == "_" {
                index += 1
            } else {
                break
            }
        }
        return String(chars[start..<index])
    }

    private func skipWhitespace() {
        while index < chars.count, chars[index].isWhitespace {
            index += 1
        }
    }

    private func skipPast(_ terminator: Character) {
        while index < chars.count, chars[index] != terminator {
            index += 1
        }
        index += 1
    }
}

// MARK: - SVG path data tokenizer

private struct PathTokenizer {
    enum Token {
        case command(Character)
        case number(CGFloat)
    }

    private let chars: [Character]
    private var index = 0
    private var buffered: Token?

    init(_ data: String) {
        chars = Array(data)
    }

    mutating func peek() -> Token? {
        if buffered == nil {
            buffered = read()
        }
        return buffered
    }

    mutating func advance() {
        if buffered == nil {
            _ = read()
        }
        buffered = nil
    }

    mutating func number() -> CGFloat? {
        guard case let .number(value)? = peek() else { return nil }
        buffered = nil
        return value
    }

    private mutating func read() -> Token? {
        while index < chars.count, chars[index] == " " || chars[index] == "," || chars[index].isNewline || chars[index] == "\t" {
            index += 1
        }
        guard index < chars.count else { return nil }
        let c = chars[index]
        if c.isLetter, c != "e", c != "E" {
            index += 1
            return .command(c)
        }
        let start = index
        if chars[index] == "-" || chars[index] == "+" {
            index += 1
        }
        var sawDot = false
        while index < chars.count {
            let d = chars[index]
            if d.isNumber {
                index += 1
            } else if d == ".", !sawDot {
                sawDot = true
                index += 1
            } else if d == "e" || d == "E" {
                index += 1
                if index < chars.count, chars[index] == "-" || chars[index] == "+" {
                    index += 1
                }
            } else {
                break
            }
        }
        guard index > start, let value = Double(String(chars[start..<index])) else {
            index = max(index, start + 1)
            return read()
        }
        return .number(CGFloat(value))
    }
}
