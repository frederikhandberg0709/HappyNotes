import UIKit

/// A file row (list) or card (grid) with a preview of the file: the tab snapshot
/// when there is one, the picture itself for images and videos, or a Quick Look
/// thumbnail. Where Used, Open Quickly and the media picker share the List/Grid
/// toggle and layouts in `FilePreviewLayout`.
final class FilePreviewCell: UICollectionViewListCell {
    private var gridCard: UIView?

    override var isHighlighted: Bool {
        didSet {
            guard oldValue != isHighlighted, let gridCard else { return }
            if UIAccessibility.isReduceMotionEnabled {
                gridCard.transform = .identity
                gridCard.alpha = isHighlighted ? 0.8 : 1
                return
            }
            gridCard.alpha = 1
            let target = isHighlighted ? CGAffineTransform(scaleX: 0.96, y: 0.96) : .identity
            UIView.animate(
                withDuration: isHighlighted ? 0.18 : 0.25,
                delay: 0,
                options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseOut]
            ) {
                gridCard.transform = target
            }
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        gridCard?.layer.removeAllAnimations()
        gridCard?.transform = .identity
        gridCard?.alpha = 1
    }

    private let preview = UIImageView()
    var previewImage: UIImage? {
        guard let image = preview.image, !image.isSymbolImage else { return nil }
        return image
    }

    private var previewMode: UIView.ContentMode = .scaleAspectFill
    private let details = UIListContentView(configuration: .subtitleCell())
    private let badgeLabel = UILabel()
    private var path: String?
    private var alignsSeparator = false

    /// - Parameters:
    ///   - badge: Short status ("Active", "Recent"…), trailing in both layouts.
    ///   - showsDisclosure: Adds a disclosure indicator to list rows.
    func configure(
        kind: EntryKindDto,
        path: String?,
        title: NSAttributedString,
        subtitle: String?,
        subtitleLineBreakMode: NSLineBreakMode = .byTruncatingTail,
        badge: String? = nil,
        showsDisclosure: Bool = false,
        previewMode: UIView.ContentMode = .scaleAspectFill,
        grid: Bool
    ) {
        if preview.superview == nil {
            badgeLabel.font = .preferredFont(forTextStyle: .caption1)
            badgeLabel.adjustsFontForContentSizeCategory = true
            badgeLabel.textColor = .secondaryLabel
            badgeLabel.setContentHuggingPriority(.required, for: .horizontal)
            badgeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
            let detailsRow = UIStackView(arrangedSubviews: [details, badgeLabel])
            detailsRow.alignment = .center
            detailsRow.isLayoutMarginsRelativeArrangement = true
            detailsRow.directionalLayoutMargins.trailing = grid ? 16 : 0
            let stack = UIStackView(arrangedSubviews: [preview, detailsRow])
            stack.axis = grid ? .vertical : .horizontal
            stack.alignment = grid ? .fill : .center
            stack.translatesAutoresizingMaskIntoConstraints = false
            contentView.addSubview(stack)
            NSLayoutConstraint.activate([
                stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: grid ? 0 : 8),
                stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: grid ? 0 : -8),
                stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: grid ? 0 : 14),
                stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            ])
            if grid {
                preview.heightAnchor.constraint(equalTo: preview.widthAnchor, multiplier: 0.55).isActive = true
                automaticallyUpdatesBackgroundConfiguration = false
                backgroundConfiguration = .clear()
                stack.layer.cornerRadius = 18
                stack.layer.cornerCurve = .continuous
                stack.clipsToBounds = true
                stack.backgroundColor = .secondarySystemGroupedBackground
                gridCard = stack
            } else {
                preview.widthAnchor.constraint(equalToConstant: 54).isActive = true
                preview.heightAnchor.constraint(equalToConstant: 54).isActive = true
                preview.layer.cornerRadius = 9
            }
            preview.clipsToBounds = true
            preview.backgroundColor = .tertiarySystemFill
            preview.tintColor = .secondaryLabel
            preview.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
            preview.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            isAccessibilityElement = true
            accessibilityTraits = .button
        }
        self.path = path
        self.previewMode = previewMode
        preview.contentMode = .center
        preview.image = UIImage(systemName: FileDisplayFormatting.symbolName(for: kind))
        var content = UIListContentConfiguration.subtitleCell()
        content.attributedText = title
        content.secondaryText = subtitle
        content.secondaryTextProperties.color = .secondaryLabel
        content.secondaryTextProperties.lineBreakMode = subtitleLineBreakMode
        if grid { content.image = preview.image }
        details.configuration = content
        if !grid, !alignsSeparator, let text = details.textLayoutGuide {
            // Separators start under the name, not under the preview.
            separatorLayoutGuide.leadingAnchor.constraint(equalTo: text.leadingAnchor).isActive = true
            alignsSeparator = true
        }
        // List rows show the badge as an accessory, like the other lists.
        badgeLabel.text = badge
        badgeLabel.isHidden = !grid || badge == nil
        if !grid {
            var accessories: [UICellAccessory] = []
            if let badge {
                accessories.append(.label(text: badge, options: .init(font: .preferredFont(forTextStyle: .caption1))))
            }
            if showsDisclosure {
                accessories.append(.disclosureIndicator())
            }
            self.accessories = accessories
        }
        accessibilityLabel = [title.string, subtitle, badge].compactMap { $0 }.joined(separator: ", ")
    }

    /// Shows `image` as the preview, unless the cell was reused for another file.
    func show(_ image: UIImage, for path: String) {
        guard self.path == path else { return }
        preview.contentMode = previewMode
        preview.image = image
    }

    /// Fills the preview of a cell configured for `path`: the tab snapshot when
    /// there is a current one, the image or video itself, `canvasPreview` for
    /// canvases (Quick Look would show the canvas JSON), or a Quick Look thumbnail.
    func loadPreview(
        path: String,
        kind: EntryKindDto,
        modifiedMs: UInt64? = nil,
        bookmarkManager: BookmarkManager,
        canvasPreview: (() async -> UIImage?)? = nil
    ) {
        let style = traitCollection.userInterfaceStyle
        let thumbnails = TabThumbnailStore.shared
        // Images and videos show the media itself: a video tab's snapshot is black
        // (the player layer doesn't render into snapshots).
        if kind != .image, kind != .video, let snapshot = thumbnails.snapshot(forPath: path, style: style) {
            show(snapshot, for: path)
            return
        }
        switch kind {
        case .image, .video:
            let cacheKey = path + "#file-preview-\(modifiedMs ?? 0)"
            // Synchronously when cached, so reconfiguring while typing doesn't flash the symbol.
            if let cached = MediaFileLoader.cachedPreview(forKey: cacheKey) {
                show(cached.image, for: path)
                return
            }
            Task { [weak self] in
                let token = bookmarkManager.beginScopedAccess(forPath: path)
                defer { token?.invalidate() }
                let preview = try? await MediaFileLoader.loadPreview(
                    atPath: path, isVideo: kind == .video, maxPixelSize: 800,
                    cacheKey: cacheKey
                )
                if let image = preview?.image { self?.show(image, for: path) }
            }
        case .canvas:
            guard let canvasPreview else { return }
            Task { [weak self] in
                if let image = await canvasPreview() { self?.show(image, for: path) }
            }
        case .folder:
            break
        case .markdown, .file:
            thumbnails.fallbackThumbnail(
                forPath: path, size: CGSize(width: 360, height: 480),
                scale: traitCollection.displayScale, style: style, bookmarkManager: bookmarkManager
            ) { [weak self] image in
                if let image { self?.show(image, for: path) }
            }
        }
    }
}

/// The List/Grid layouts and toggle shared by file preview sheets.
@MainActor
enum FilePreviewLayout {
    /// A list (in `listAppearance`) or a grid of cards: one column on iPhone, as
    /// many 300-point columns as fit on iPad.
    static func layout(
        grid: Bool,
        listAppearance: UICollectionLayoutListConfiguration.Appearance = .insetGrouped,
        showsHeader: Bool = true
    ) -> UICollectionViewLayout {
        UICollectionViewCompositionalLayout { _, environment in
            let section: NSCollectionLayoutSection
            if grid {
                let width = environment.container.effectiveContentSize.width
                let columns = environment.traitCollection.userInterfaceIdiom == .phone
                    ? 1 : max(1, Int(width / 300))
                let size = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .estimated(260))
                let group = NSCollectionLayoutGroup.horizontal(
                    layoutSize: size, repeatingSubitem: NSCollectionLayoutItem(layoutSize: size), count: columns
                )
                group.interItemSpacing = .fixed(14)
                section = NSCollectionLayoutSection(group: group)
                section.interGroupSpacing = 14
                section.contentInsets = .init(top: showsHeader ? 0 : 18, leading: 18, bottom: 18, trailing: 18)
            } else {
                var configuration = UICollectionLayoutListConfiguration(appearance: listAppearance)
                configuration.backgroundColor = .clear
                section = .list(using: configuration, layoutEnvironment: environment)
                if showsHeader { section.contentInsets.top = 0 }
            }
            guard showsHeader else { return section }
            section.boundarySupplementaryItems = [
                NSCollectionLayoutBoundarySupplementaryItem(
                    layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .estimated(56)),
                    elementKind: UICollectionView.elementKindSectionHeader, alignment: .top
                )
            ]
            return section
        }
    }

    /// The List/Grid segmented control, as a toolbar item.
    static func makeToggleItem(grid: Bool, onChange: @escaping (_ grid: Bool) -> Void) -> UIBarButtonItem {
        let item = UIBarButtonItem(customView: makeToggle(grid: grid, onChange: onChange))
        if #available(iOS 26.0, *) {
            // The segmented control already draws its own glass background.
            item.hidesSharedBackground = true
        }
        return item
    }

    /// The List/Grid toggle in its own transparent toolbar, for floating over
    /// content: in a bar the control keeps its Liquid Glass look. Touches outside
    /// the toggle pass through to the content below.
    static func makeFloatingToggleBar(
        grid: Bool, onChange: @escaping (_ grid: Bool) -> Void
    ) -> (bar: UIToolbar, toggle: UISegmentedControl) {
        let item = makeToggleItem(grid: grid, onChange: onChange)
        let toggle = item.customView as! UISegmentedControl
        let bar = PassthroughToolbar()
        bar.passthroughExcept = toggle
        let appearance = UIToolbarAppearance()
        appearance.configureWithTransparentBackground()
        bar.standardAppearance = appearance
        bar.compactAppearance = appearance
        bar.scrollEdgeAppearance = appearance
        bar.items = [.flexibleSpace(), item, .flexibleSpace()]
        return (bar, toggle)
    }

    /// The List/Grid segmented control.
    static func makeToggle(grid: Bool, onChange: @escaping (_ grid: Bool) -> Void) -> UISegmentedControl {
        let toggle = UISegmentedControl(items: [
            UIImage(systemName: "list.bullet")!,
            UIImage(systemName: "square.grid.2x2")!,
        ])
        toggle.imageForSegment(at: 0)?.accessibilityLabel = "List"
        toggle.imageForSegment(at: 1)?.accessibilityLabel = "Grid"
        toggle.setWidth(64, forSegmentAt: 0)
        toggle.setWidth(64, forSegmentAt: 1)
        toggle.selectedSegmentIndex = grid ? 1 : 0
        toggle.addAction(UIAction { [weak toggle] _ in
            guard let toggle else { return }
            onChange(toggle.selectedSegmentIndex == 1)
        }, for: .valueChanged)
        return toggle
    }

    /// Switches `collectionView` to the `grid` layout, reloading its cells with
    /// `reload` and keeping the first visible item at the top.
    static func switchLayout(
        of collectionView: UICollectionView,
        grid: Bool,
        listAppearance: UICollectionLayoutListConfiguration.Appearance = .insetGrouped,
        showsHeader: Bool = true,
        reload: () -> Void
    ) {
        let first = collectionView.indexPathsForVisibleItems.min()
        let next = layout(grid: grid, listAppearance: listAppearance, showsHeader: showsHeader)
        collectionView.setCollectionViewLayout(next, animated: false)
        reload()
        if let first, first.item > 0, first.item < collectionView.numberOfItems(inSection: first.section) {
            collectionView.scrollToItem(at: first, at: .top, animated: false)
        } else {
            collectionView.setContentOffset(CGPoint(x: 0, y: -collectionView.adjustedContentInset.top), animated: false)
        }
    }
}

/// A toolbar that only takes touches on one view, letting the rest through.
private final class PassthroughToolbar: UIToolbar {
    weak var passthroughExcept: UIView?

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard let target = passthroughExcept,
              target.bounds.insetBy(dx: -8, dy: -8).contains(convert(point, to: target))
        else { return nil }
        return super.hitTest(point, with: event)
    }
}
