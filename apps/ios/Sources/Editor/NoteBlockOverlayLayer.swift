import UIKit

@MainActor
protocol NoteBlockOverlayHost: AnyObject {
    /// Measured table or media sizes changed; request a new presentation so Rust
    /// reserves the new heights.
    func overlayLayerNeedsPresentationRefresh(_ layer: NoteBlockOverlayLayer)
    func overlayLayer(_ layer: NoteBlockOverlayLayer, didRequestLanguageFor block: RenderedCodeBlockDto, from sourceView: UIView)
    func overlayLayer(_ layer: NoteBlockOverlayLayer, didRequestCopy block: RenderedCodeBlockDto)
    func overlayLayer(_ layer: NoteBlockOverlayLayer, didOpenMedia media: RenderedMediaDto, from view: UIView)
    func overlayLayer(_ layer: NoteBlockOverlayLayer, didToggleHeading heading: RenderedHeadingDto)
    func overlayLayer(_ layer: NoteBlockOverlayLayer, didTapMathAt editPosition: Int32)
}

/// Owns and positions the rendered block views that sit over the live editor's
/// text: table grids, image/video previews, typeset math, code block headers, and
/// heading collapse chevrons.
///
/// Positions come from TextKit 1 line fragments of the hidden or revealed source
/// ranges that Rust reports, so overlays stay aligned while typing, rotating, and
/// resizing. Sizes measured here (table grids, media previews) are fed back to
/// Rust through `tableHeights` / `mediaHeights` in the next `PresentationRequestDto`.
@MainActor
final class NoteBlockOverlayLayer {
    weak var host: NoteBlockOverlayHost?
    weak var tableDelegate: RenderedTableViewDelegate?

    private(set) var tableHeights: [String: Int32] = [:]
    private(set) var mediaHeights: [String: Int32] = [:]

    private(set) var tableViews: [String: RenderedTableView] = [:]
    private var mediaViews: [String: InlineMediaView] = [:]
    private var mathViews: [String: UIImageView] = [:]
    private var codeHeaders: [String: CodeBlockHeaderView] = [:]
    private var headingButtons: [String: UIButton] = [:]
    private var pendingMediaLoads: Set<String> = []
    private var refreshScheduled = false

    private(set) var tables: [RenderedTableDto] = []
    private(set) var media: [RenderedMediaDto] = []
    private var math: [RenderedMathOverlayDto] = []
    private var codeBlocks: [RenderedCodeBlockDto] = []
    private var headings: [RenderedHeadingDto] = []
    private var mediaBlocks: [MediaBlockFormatDto] = []
    private var readingMode = false
    var mediaAlignment: MediaAlignmentDto = .left
    var textScale: CGFloat = 1.0

    func reset() {
        tableHeights.removeAll()
        mediaHeights.removeAll()
        for view in tableViews.values { view.removeFromSuperview() }
        for view in mediaViews.values { view.removeFromSuperview() }
        for view in mathViews.values { view.removeFromSuperview() }
        for view in codeHeaders.values { view.removeFromSuperview() }
        for view in headingButtons.values { view.removeFromSuperview() }
        tableViews.removeAll()
        mediaViews.removeAll()
        mathViews.removeAll()
        codeHeaders.removeAll()
        headingButtons.removeAll()
        tables = []
        media = []
        math = []
        codeBlocks = []
        headings = []
        mediaBlocks = []
    }

    func update(with presentation: EditorPresentationDto, readingMode: Bool) {
        tables = presentation.tables
        media = presentation.media
        math = presentation.math
        codeBlocks = presentation.codeBlocks
        headings = presentation.headings
        mediaBlocks = presentation.formatting.media
        self.readingMode = readingMode
    }

    func tableView(at index: Int) -> RenderedTableView? {
        guard index >= 0, index < tables.count else { return nil }
        return tableViews[tables[index].key]
    }

    func tableIndex(of view: RenderedTableView) -> Int? {
        tables.firstIndex(where: { $0.key == view.table.key })
    }

    // MARK: - Layout

    /// Positions every overlay. `container` shares the text view's content coordinates.
    func layout(
        in container: UIView,
        textView: UITextView,
        layoutManager: NSLayoutManager,
        textContainer: NSTextContainer,
        storageLength: Int
    ) {
        let inset = textView.textContainerInset
        let textWidth = max(1, textContainer.size.width)
        let traits = textView.traitCollection
        let scale = textView.window?.screen.scale ?? UIScreen.main.scale

        func lineRect(at characterIndex: Int) -> CGRect? {
            guard storageLength > 0 else { return nil }
            let index = max(0, min(characterIndex, storageLength - 1))
            let glyph = layoutManager.glyphIndexForCharacter(at: index)
            guard glyph < layoutManager.numberOfGlyphs else { return nil }
            return layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        }

        func usedRect(at characterIndex: Int) -> CGRect? {
            guard storageLength > 0 else { return nil }
            let index = max(0, min(characterIndex, storageLength - 1))
            let glyph = layoutManager.glyphIndexForCharacter(at: index)
            guard glyph < layoutManager.numberOfGlyphs else { return nil }
            return layoutManager.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
        }

        // Tables.
        var liveTableKeys = Set<String>()
        for (index, table) in tables.enumerated() {
            liveTableKeys.insert(table.key)
            let view = tableViews[table.key] ?? {
                let view = RenderedTableView(table: table)
                view.delegate = tableDelegate
                container.addSubview(view)
                tableViews[table.key] = view
                return view
            }()
            if view.superview !== container { container.addSubview(view) }
            let height = view.update(
                table: table,
                tableIndex: index,
                availableWidth: textWidth,
                traitCollection: traits,
                textScale: textScale
            )
            if let rect = lineRect(at: Int(table.start)) {
                view.frame.origin = CGPoint(x: inset.left, y: inset.top + rect.minY)
            }
            let measured = Int32(ceil(height))
            if abs((tableHeights[table.key] ?? 0) - measured) > 1 {
                tableHeights[table.key] = measured
                scheduleRefresh()
            }
        }
        for (key, view) in tableViews where !liveTableKeys.contains(key) {
            view.removeFromSuperview()
            tableViews.removeValue(forKey: key)
            tableHeights.removeValue(forKey: key)
        }

        // Media previews.
        var liveMedia = Set<String>()
        for item in media {
            liveMedia.insert(item.occurrenceId)
            let view = mediaViews[item.occurrenceId] ?? {
                let view = InlineMediaView(media: item)
                view.onOpen = { [weak self] view in
                    guard let self else { return }
                    self.host?.overlayLayer(self, didOpenMedia: view.media, from: view)
                }
                container.addSubview(view)
                mediaViews[item.occurrenceId] = view
                return view
            }()
            view.update(media: item)
            let cacheKey = Self.mediaCacheKey(item)
            let maxPixels = Int(min(2048, textWidth * scale * 1.2))
            guard let preview = MediaFileLoader.cachedPreview(forKey: cacheKey) else {
                view.isHidden = true
                loadPreview(item, cacheKey: cacheKey, maxPixelSize: maxPixels)
                continue
            }
            let layout = computeMediaLayout(
                naturalWidth: Double(preview.naturalSize.width),
                naturalHeight: Double(preview.naturalSize.height),
                availableWidth: Double(textWidth),
                requestedWidth: item.requestedWidth,
                isWiki: item.isWiki,
                hasCaption: !item.alt.isEmpty
            )
            let total = Int32(ceil(layout.totalHeight))
            if mediaHeights[item.occurrenceId] != total {
                mediaHeights[item.occurrenceId] = total
                scheduleRefresh()
            }
            view.setPreview(image: preview.image, layout: layout)
            let width = CGFloat(layout.mediaWidth)
            let x = inset.left + (mediaAlignment == .center ? max(0, (textWidth - width) / 2) : 0)
            let block = mediaBlocks.first(where: { $0.start == item.paragraphStart })
            var y: CGFloat?
            if item.active {
                let lastIndex = max(Int(item.paragraphStart), Int(item.paragraphEnd) - 1)
                if let used = usedRect(at: lastIndex) {
                    y = inset.top + used.maxY + CGFloat(Self.revealedGap) + CGFloat(item.stackOffset)
                }
            } else if let rect = lineRect(at: Int(item.paragraphStart)) {
                y = inset.top + rect.minY + CGFloat(block?.topMargin ?? Int32(Self.topPadding)) + CGFloat(item.stackOffset)
            }
            guard let y, item.reservedHeight > 0 || block != nil else {
                view.isHidden = true
                continue
            }
            view.isHidden = false
            view.frame = CGRect(x: x, y: y, width: width, height: CGFloat(layout.totalHeight))
        }
        for (key, view) in mediaViews where !liveMedia.contains(key) {
            view.stopPlayback()
            view.removeFromSuperview()
            mediaViews.removeValue(forKey: key)
            mediaHeights.removeValue(forKey: key)
        }

        // Math.
        var liveMath = Set<String>()
        for formula in math {
            let key = "\(formula.start):\(formula.display):\(formula.svg.hashValue)"
            liveMath.insert(key)
            let view = mathViews[key] ?? {
                let view = UIImageView()
                view.contentMode = .scaleToFill
                view.isUserInteractionEnabled = true
                view.isAccessibilityElement = true
                view.accessibilityTraits = .image
                view.accessibilityLabel = "Formula"
                let tap = MathTapGestureRecognizer(target: self, action: #selector(handleMathTap(_:)))
                view.addGestureRecognizer(tap)
                container.addSubview(view)
                mathViews[key] = view
                return view
            }()
            let size = CGSize(width: formula.width, height: formula.height)
            view.image = MathSVGRenderer.image(svg: formula.svg, size: size, scale: scale)
            (view.gestureRecognizers?.first as? MathTapGestureRecognizer)?.editPosition = formula.editPosition
            var origin: CGPoint?
            if let previewEnd = formula.previewEnd {
                let lastIndex = max(Int(formula.start), Int(previewEnd) - 1)
                if let used = usedRect(at: lastIndex) {
                    origin = CGPoint(
                        x: inset.left + (formula.display ? max(0, (textWidth - size.width) / 2) : 0),
                        y: inset.top + used.maxY + CGFloat(formula.previewOffset ?? Int32(Self.revealedGap))
                    )
                }
            } else if formula.display {
                if let rect = lineRect(at: Int(formula.start)) {
                    origin = CGPoint(
                        x: inset.left + max(0, (textWidth - size.width) / 2),
                        y: inset.top + rect.minY + CGFloat(Self.topPadding)
                    )
                }
            } else if storageLength > 0 {
                let index = max(0, min(Int(formula.start), storageLength - 1))
                let glyph = layoutManager.glyphIndexForCharacter(at: index)
                if glyph < layoutManager.numberOfGlyphs {
                    let rect = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                    let location = layoutManager.location(forGlyphAt: glyph)
                    origin = CGPoint(
                        x: inset.left + rect.minX + location.x,
                        y: inset.top + rect.minY + location.y - CGFloat(formula.ascent)
                    )
                }
            }
            if let origin {
                view.isHidden = false
                view.frame = CGRect(origin: origin, size: size)
            } else {
                view.isHidden = true
            }
        }
        for (key, view) in mathViews where !liveMath.contains(key) {
            view.removeFromSuperview()
            mathViews.removeValue(forKey: key)
        }

        // Code block headers.
        var liveCode = Set<String>()
        for block in codeBlocks {
            liveCode.insert(block.key)
            let header = codeHeaders[block.key] ?? {
                let header = CodeBlockHeaderView()
                container.addSubview(header)
                codeHeaders[block.key] = header
                return header
            }()
            header.configure(
                language: block.displayLanguage,
                editable: !readingMode,
                onLanguage: { [weak self, weak header] in
                    guard let self, let header else { return }
                    self.host?.overlayLayer(self, didRequestLanguageFor: block, from: header.languageButton)
                },
                onCopy: { [weak self] in
                    guard let self else { return }
                    self.host?.overlayLayer(self, didRequestCopy: block)
                }
            )
            if let rect = lineRect(at: Int(block.openingStart)) {
                header.frame = CGRect(
                    x: inset.left,
                    y: inset.top + rect.minY,
                    width: textWidth,
                    height: MarkdownPresentationApplier.codeHeaderHeight
                )
                header.isHidden = false
            } else {
                header.isHidden = true
            }
        }
        for (key, view) in codeHeaders where !liveCode.contains(key) {
            view.removeFromSuperview()
            codeHeaders.removeValue(forKey: key)
        }

        // Heading collapse chevrons in the left margin.
        var liveHeadings = Set<String>()
        if !readingMode {
            for heading in headings {
                liveHeadings.insert(heading.key)
                let button = headingButtons[heading.key] ?? {
                    let button = UIButton(type: .system)
                    button.tintColor = .tertiaryLabel
                    container.addSubview(button)
                    headingButtons[heading.key] = button
                    return button
                }()
                button.setImage(UIImage(
                    systemName: heading.collapsed ? "chevron.right" : "chevron.down",
                    withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
                ), for: .normal)
                button.tintColor = heading.collapsed ? .secondaryLabel : .tertiaryLabel
                button.accessibilityLabel = heading.collapsed ? "Expand Section in Editor" : "Collapse Section in Editor"
                button.accessibilityValue = heading.title
                // Same identifier: replaces the previous snapshot's action.
                button.addAction(UIAction(identifier: UIAction.Identifier("toggleHeading")) { [weak self] _ in
                    guard let self else { return }
                    self.host?.overlayLayer(self, didToggleHeading: heading)
                }, for: .touchUpInside)
                if let rect = lineRect(at: Int(heading.start)), let used = usedRect(at: Int(heading.start)) {
                    let size: CGFloat = 26
                    button.frame = CGRect(
                        x: max(0, inset.left - size + 2),
                        y: inset.top + used.minY + (min(used.height, rect.height) - size) / 2,
                        width: size,
                        height: size
                    )
                    button.isHidden = false
                } else {
                    button.isHidden = true
                }
            }
        }
        for (key, view) in headingButtons where !liveHeadings.contains(key) {
            view.removeFromSuperview()
            headingButtons.removeValue(forKey: key)
        }
    }

    /// Frame of the collapsed indicator/heading button for `key`, if visible.
    func headingButton(forKey key: String) -> UIButton? {
        headingButtons[key]
    }

    // MARK: - Helpers

    static let topPadding = 12
    static let revealedGap = 8

    static func mediaCacheKey(_ media: RenderedMediaDto) -> String {
        "\(media.fileUrl)#\(media.freshnessKey)"
    }

    private func loadPreview(_ item: RenderedMediaDto, cacheKey: String, maxPixelSize: Int) {
        guard !pendingMediaLoads.contains(cacheKey),
              let url = URL(string: item.fileUrl), url.isFileURL
        else {
            return
        }
        pendingMediaLoads.insert(cacheKey)
        let path = url.path
        let isVideo = item.isVideo
        Task { @MainActor [weak self] in
            _ = try? await MediaFileLoader.loadPreview(
                atPath: path,
                isVideo: isVideo,
                maxPixelSize: maxPixelSize,
                cacheKey: cacheKey
            )
            guard let self else { return }
            self.pendingMediaLoads.remove(cacheKey)
            self.scheduleRefresh()
        }
    }

    private func scheduleRefresh() {
        guard !refreshScheduled else { return }
        refreshScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.refreshScheduled = false
            self.host?.overlayLayerNeedsPresentationRefresh(self)
        }
    }

    @objc private func handleMathTap(_ gesture: MathTapGestureRecognizer) {
        host?.overlayLayer(self, didTapMathAt: gesture.editPosition)
    }
}

private final class MathTapGestureRecognizer: UITapGestureRecognizer {
    var editPosition: Int32 = 0
}

/// Header bar of a fenced code block card: language picker and copy button.
final class CodeBlockHeaderView: UIView {
    let languageButton = UIButton(type: .system)
    private let copyButton = UIButton(type: .system)
    private var onLanguage: (() -> Void)?
    private var onCopy: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        var languageConfig = UIButton.Configuration.plain()
        languageConfig.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 12, bottom: 4, trailing: 8)
        languageConfig.imagePlacement = .trailing
        languageConfig.imagePadding = 4
        languageConfig.image = UIImage(systemName: "chevron.down", withConfiguration: UIImage.SymbolConfiguration(pointSize: 9, weight: .semibold))
        languageConfig.baseForegroundColor = .secondaryLabel
        languageButton.configuration = languageConfig
        languageButton.addAction(UIAction { [weak self] _ in self?.onLanguage?() }, for: .touchUpInside)
        addSubview(languageButton)

        var copyConfig = UIButton.Configuration.plain()
        copyConfig.image = UIImage(systemName: "doc.on.doc", withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .medium))
        copyConfig.baseForegroundColor = .secondaryLabel
        copyConfig.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 10, bottom: 4, trailing: 12)
        copyButton.configuration = copyConfig
        copyButton.accessibilityLabel = "Copy Code"
        copyButton.addAction(UIAction { [weak self] _ in
            self?.onCopy?()
            self?.flashCopied()
        }, for: .touchUpInside)
        addSubview(copyButton)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func configure(language: String, editable: Bool, onLanguage: @escaping () -> Void, onCopy: @escaping () -> Void) {
        self.onLanguage = onLanguage
        self.onCopy = onCopy
        var config = languageButton.configuration
        var title = AttributedString(language.isEmpty ? "Plain Text" : language)
        title.font = UIFont.systemFont(ofSize: 12, weight: .medium)
        config?.attributedTitle = title
        config?.image = editable
            ? UIImage(systemName: "chevron.down", withConfiguration: UIImage.SymbolConfiguration(pointSize: 9, weight: .semibold))
            : nil
        languageButton.configuration = config
        languageButton.isUserInteractionEnabled = editable
        languageButton.accessibilityLabel = "Code language"
        languageButton.accessibilityValue = language.isEmpty ? "Plain Text" : language
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let languageSize = languageButton.sizeThatFits(bounds.size)
        languageButton.frame = CGRect(x: 0, y: 4, width: min(bounds.width * 0.6, languageSize.width), height: bounds.height - 8)
        let copySize = copyButton.sizeThatFits(bounds.size)
        copyButton.frame = CGRect(x: bounds.width - copySize.width, y: 4, width: copySize.width, height: bounds.height - 8)
    }

    private func flashCopied() {
        var config = copyButton.configuration
        config?.image = UIImage(systemName: "checkmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold))
        copyButton.configuration = config
        UIAccessibility.post(notification: .announcement, argument: "Copied")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            var config = self?.copyButton.configuration
            config?.image = UIImage(systemName: "doc.on.doc", withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .medium))
            self?.copyButton.configuration = config
        }
    }
}
