import UIKit

/// Turns the inline HTML that Rust renders for a table cell (`RenderedCellDto.html`)
/// into an attributed string.
///
/// Rust emits a closed, well-formed vocabulary (`build_rendered_table` in
/// `notes-core`): `<b>`, `<i>`, `<s>`, `<code style>`, `<a href style>`,
/// `<span style="background-color; color; text-decoration">`, `<br/>`, and the five
/// XML entities. Parsing that subset directly avoids `NSAttributedString`'s
/// WebKit-backed HTML importer, which is slow and must not run during layout.
enum TableCellHTMLRenderer {
    /// Attribute carrying a cell link's destination so taps can open it.
    static let linkKey = NSAttributedString.Key("HappyNotesTableCellLink")

    static func attributedString(
        html: String,
        font: UIFont,
        codeFont: UIFont,
        textColor: UIColor = .label,
        isHeader: Bool = false
    ) -> NSAttributedString {
        let baseFont = isHeader ? (font.withTraits(.traitBold) ?? font) : font
        let output = NSMutableAttributedString()

        struct Style {
            var bold = false
            var italic = false
            var strike = false
            var code = false
            var underline = false
            var link: String?
            var color: UIColor?
            var background: UIColor?
        }

        var stack: [(tag: String, style: Style)] = []
        var style = Style(bold: isHeader)
        var index = html.startIndex

        func append(_ text: String) {
            guard !text.isEmpty else { return }
            var resolvedFont = style.code ? codeFont : baseFont
            var traits: UIFontDescriptor.SymbolicTraits = []
            if style.bold { traits.insert(.traitBold) }
            if style.italic { traits.insert(.traitItalic) }
            if !traits.isEmpty, let traited = resolvedFont.withTraits(traits) {
                resolvedFont = traited
            }
            var attributes: [NSAttributedString.Key: Any] = [
                .font: resolvedFont,
                .foregroundColor: style.color ?? textColor,
            ]
            if style.strike {
                attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
            }
            if style.underline || style.link != nil {
                attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
            }
            if let background = style.background {
                attributes[.backgroundColor] = background
            }
            if let link = style.link {
                attributes[linkKey] = link
            }
            output.append(NSAttributedString(string: decodeEntities(text), attributes: attributes))
        }

        while index < html.endIndex {
            guard let open = html[index...].firstIndex(of: "<") else {
                append(String(html[index...]))
                break
            }
            append(String(html[index..<open]))
            guard let close = html[open...].firstIndex(of: ">") else {
                append(String(html[open...]))
                break
            }
            let body = html[html.index(after: open)..<close].trimmingCharacters(in: .whitespaces)
            index = html.index(after: close)

            if body.hasPrefix("/") {
                let name = String(body.dropFirst()).lowercased()
                if let last = stack.lastIndex(where: { $0.tag == name }) {
                    style = stack[last].style
                    stack.removeSubrange(last...)
                }
                continue
            }

            let selfClosing = body.hasSuffix("/")
            let trimmedBody = selfClosing ? String(body.dropLast()) : body
            let name = trimmedBody.split(separator: " ", maxSplits: 1).first.map { String($0).lowercased() } ?? ""
            if name == "br" {
                append("\n")
                continue
            }
            if selfClosing { continue }

            stack.append((name, style))
            let attributes = parseAttributes(trimmedBody)
            switch name {
            case "b", "strong":
                style.bold = true
            case "i", "em":
                style.italic = true
            case "s", "del":
                style.strike = true
            case "code":
                style.code = true
                if let background = attributes["style"].flatMap({ cssValue("background-color", in: $0) }).flatMap(MathSVGRenderer.paintColor) {
                    style.background = background
                }
            case "a":
                style.link = attributes["href"].map(decodeEntities)
                if let color = attributes["style"].flatMap({ cssValue("color", in: $0) }).flatMap(MathSVGRenderer.paintColor) {
                    style.color = color
                }
            case "span":
                if let css = attributes["style"] {
                    if let color = cssValue("color", in: css).flatMap(MathSVGRenderer.paintColor) {
                        style.color = color
                    }
                    if let background = cssValue("background-color", in: css).flatMap(MathSVGRenderer.paintColor) {
                        style.background = background
                    }
                    if cssValue("text-decoration", in: css)?.contains("underline") == true {
                        style.underline = true
                    }
                }
            default:
                break
            }
        }
        return output
    }

    private static func parseAttributes(_ tagBody: String) -> [String: String] {
        var result: [String: String] = [:]
        var remainder = Substring(tagBody)
        if let space = remainder.firstIndex(of: " ") {
            remainder = remainder[space...]
        } else {
            return result
        }
        while let equals = remainder.firstIndex(of: "=") {
            let key = remainder[..<equals].trimmingCharacters(in: .whitespaces).lowercased()
            var rest = remainder[remainder.index(after: equals)...].drop(while: { $0 == " " })
            guard let quote = rest.first, quote == "\"" || quote == "'" else { break }
            rest = rest.dropFirst()
            guard let end = rest.firstIndex(of: quote) else { break }
            result[key] = String(rest[..<end])
            remainder = rest[rest.index(after: end)...]
        }
        return result
    }

    private static func cssValue(_ property: String, in css: String) -> String? {
        for declaration in css.split(separator: ";") {
            let parts = declaration.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else { continue }
            if parts[0].trimmingCharacters(in: .whitespaces).lowercased() == property {
                return parts[1].trimmingCharacters(in: .whitespaces)
            }
        }
        return nil
    }

    static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        return text
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&#x27;", with: "'")
            .replacingOccurrences(of: "&amp;", with: "&")
    }
}

extension MathSVGRenderer {
    /// CSS color value (`#hex`, `rgb()`, `rgba()`) as a `UIColor`.
    static func paintColor(_ css: String) -> UIColor? {
        paint(css, opacity: nil)
    }
}

extension UIFont {
    func withTraits(_ traits: UIFontDescriptor.SymbolicTraits) -> UIFont? {
        var combined = fontDescriptor.symbolicTraits
        combined.insert(traits)
        guard let descriptor = fontDescriptor.withSymbolicTraits(combined) else { return nil }
        return UIFont(descriptor: descriptor, size: pointSize)
    }
}
