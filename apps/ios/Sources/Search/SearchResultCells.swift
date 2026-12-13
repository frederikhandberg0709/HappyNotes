import UIKit

// MARK: - Space Section Header

/// Section header separating each Space's search results.
///
/// The currently open Space renders prominently with a larger icon, bold title,
/// and tinted "Current Space" badge. The first non-open Space optionally displays
/// a clear "Other Spaces" divider above its header so users always know at a
/// glance which Space each result belongs to.
final class SpaceSearchSectionHeaderView: UICollectionReusableView {
    static let elementKind = "SpaceSearchSectionHeader"

    private let outerStack = UIStackView()
    private let otherSpacesBanner = UIView()
    private let dividerLine = UIView()
    private let otherSpacesLabel = UILabel()

    private let headerControl = UIControl()
    private let iconImageView = UIImageView()
    private let nameLabel = UILabel()
    private let currentSpaceBadge = PaddingLabel()
    private let countLabel = UILabel()
    private let chevronImageView = UIImageView()

    private var iconWidthConstraint: NSLayoutConstraint!
    private var iconHeightConstraint: NSLayoutConstraint!
    private var onToggleCollapse: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        configureViews()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func configure(
        spaceName: String,
        icon: SpaceIconDto,
        isOpenSpace: Bool,
        isCollapsed: Bool,
        summaryText: String,
        showOtherSpacesDivider: Bool,
        otherSpacesCount: Int,
        showSeparatorAboveOtherSpaces: Bool,
        bookmarkManager: BookmarkManager,
        onToggleCollapse: @escaping () -> Void
    ) {
        self.onToggleCollapse = onToggleCollapse

        otherSpacesBanner.isHidden = !showOtherSpacesDivider
        dividerLine.isHidden = !showSeparatorAboveOtherSpaces
        if otherSpacesCount > 1 {
            otherSpacesLabel.text = "OTHER SPACES · \(otherSpacesCount)"
        } else {
            otherSpacesLabel.text = "OTHER SPACES"
        }

        let iconSize: CGFloat = isOpenSpace ? 28 : 22
        let cornerRadius: CGFloat = isOpenSpace ? 7 : 5.5
        iconWidthConstraint.constant = iconSize
        iconHeightConstraint.constant = iconSize

        iconImageView.image = SpaceIconRenderer.render(
            icon,
            accessState: .accessible,
            bookmarkManager: bookmarkManager,
            size: CGSize(width: iconSize, height: iconSize),
            cornerRadius: cornerRadius
        )
        iconImageView.tintColor = isOpenSpace ? .tintColor : .secondaryLabel

        nameLabel.text = spaceName
        if isOpenSpace {
            let base = UIFont.preferredFont(forTextStyle: .headline)
            nameLabel.font = UIFontMetrics(forTextStyle: .headline).scaledFont(
                for: .systemFont(ofSize: base.pointSize + 1, weight: .bold)
            )
            nameLabel.textColor = .label
        } else {
            let base = UIFont.preferredFont(forTextStyle: .subheadline)
            nameLabel.font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(
                for: .systemFont(ofSize: base.pointSize, weight: .semibold)
            )
            nameLabel.textColor = .secondaryLabel
        }

        currentSpaceBadge.isHidden = !isOpenSpace

        countLabel.text = summaryText
        countLabel.font = .preferredFont(forTextStyle: isOpenSpace ? .footnote : .caption1)
        countLabel.textColor = isOpenSpace ? .secondaryLabel : .tertiaryLabel

        let chevronConfig = UIImage.SymbolConfiguration(
            pointSize: isOpenSpace ? 13 : 12,
            weight: .semibold
        )
        chevronImageView.image = UIImage(
            systemName: isCollapsed ? "chevron.right" : "chevron.down",
            withConfiguration: chevronConfig
        )
        chevronImageView.tintColor = isOpenSpace ? .secondaryLabel : .tertiaryLabel

        headerControl.accessibilityLabel = isOpenSpace
            ? "\(spaceName), Current Space, \(summaryText)"
            : "\(spaceName), \(summaryText)"
        headerControl.accessibilityHint = isCollapsed
            ? "Double-tap to expand results in this Space"
            : "Double-tap to collapse results in this Space"
    }

    private func configureViews() {
        outerStack.translatesAutoresizingMaskIntoConstraints = false
        outerStack.axis = .vertical
        outerStack.spacing = 6
        addSubview(outerStack)

        // "OTHER SPACES" separator banner
        otherSpacesBanner.translatesAutoresizingMaskIntoConstraints = false
        dividerLine.translatesAutoresizingMaskIntoConstraints = false
        dividerLine.backgroundColor = .separator
        otherSpacesBanner.addSubview(dividerLine)

        otherSpacesLabel.translatesAutoresizingMaskIntoConstraints = false
        let sectionFont = UIFont.preferredFont(forTextStyle: .caption1)
        otherSpacesLabel.font = UIFontMetrics(forTextStyle: .caption1).scaledFont(
            for: .systemFont(ofSize: sectionFont.pointSize, weight: .semibold)
        )
        otherSpacesLabel.adjustsFontForContentSizeCategory = true
        otherSpacesLabel.textColor = .secondaryLabel
        otherSpacesBanner.addSubview(otherSpacesLabel)

        NSLayoutConstraint.activate([
            dividerLine.topAnchor.constraint(equalTo: otherSpacesBanner.topAnchor, constant: 4),
            dividerLine.leadingAnchor.constraint(equalTo: otherSpacesBanner.leadingAnchor),
            dividerLine.trailingAnchor.constraint(equalTo: otherSpacesBanner.trailingAnchor),
            dividerLine.heightAnchor.constraint(equalToConstant: 1.0 / UIScreen.main.scale),

            otherSpacesLabel.topAnchor.constraint(equalTo: dividerLine.bottomAnchor, constant: 12),
            otherSpacesLabel.leadingAnchor.constraint(equalTo: otherSpacesBanner.leadingAnchor, constant: 4),
            otherSpacesLabel.trailingAnchor.constraint(equalTo: otherSpacesBanner.trailingAnchor, constant: -4),
            otherSpacesLabel.bottomAnchor.constraint(equalTo: otherSpacesBanner.bottomAnchor, constant: -2),
        ])
        outerStack.addArrangedSubview(otherSpacesBanner)

        // Interactive Space header row
        headerControl.translatesAutoresizingMaskIntoConstraints = false
        headerControl.isAccessibilityElement = true
        headerControl.accessibilityTraits = [.header, .button]
        headerControl.addAction(UIAction { [weak self] _ in
            self?.onToggleCollapse?()
        }, for: .touchUpInside)

        let rowStack = UIStackView()
        rowStack.translatesAutoresizingMaskIntoConstraints = false
        rowStack.axis = .horizontal
        rowStack.alignment = .center
        rowStack.spacing = 8
        rowStack.isUserInteractionEnabled = false
        headerControl.addSubview(rowStack)

        iconImageView.translatesAutoresizingMaskIntoConstraints = false
        iconImageView.contentMode = .scaleAspectFit
        iconWidthConstraint = iconImageView.widthAnchor.constraint(equalToConstant: 28)
        iconHeightConstraint = iconImageView.heightAnchor.constraint(equalToConstant: 28)
        NSLayoutConstraint.activate([iconWidthConstraint, iconHeightConstraint])

        nameLabel.adjustsFontForContentSizeCategory = true
        nameLabel.numberOfLines = 1
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        currentSpaceBadge.text = "Current Space"
        let badgeBase = UIFont.preferredFont(forTextStyle: .caption2)
        currentSpaceBadge.font = UIFontMetrics(forTextStyle: .caption2).scaledFont(
            for: .systemFont(ofSize: badgeBase.pointSize, weight: .semibold)
        )
        currentSpaceBadge.adjustsFontForContentSizeCategory = true
        currentSpaceBadge.textColor = .tintColor
        currentSpaceBadge.backgroundColor = UIColor.tintColor.withAlphaComponent(0.14)
        currentSpaceBadge.layer.cornerRadius = 9
        currentSpaceBadge.layer.cornerCurve = .continuous
        currentSpaceBadge.clipsToBounds = true
        currentSpaceBadge.edgeInsets = UIEdgeInsets(top: 2, left: 7, bottom: 2, right: 7)
        currentSpaceBadge.setContentCompressionResistancePriority(.required, for: .horizontal)
        currentSpaceBadge.setContentHuggingPriority(.required, for: .horizontal)

        let spacer = UIView()
        spacer.setContentHuggingPriority(.fittingSizeLevel, for: .horizontal)

        countLabel.adjustsFontForContentSizeCategory = true
        countLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        countLabel.setContentHuggingPriority(.required, for: .horizontal)

        chevronImageView.contentMode = .scaleAspectFit
        chevronImageView.setContentCompressionResistancePriority(.required, for: .horizontal)
        chevronImageView.setContentHuggingPriority(.required, for: .horizontal)

        rowStack.addArrangedSubview(iconImageView)
        rowStack.addArrangedSubview(nameLabel)
        rowStack.addArrangedSubview(currentSpaceBadge)
        rowStack.addArrangedSubview(spacer)
        rowStack.addArrangedSubview(countLabel)
        rowStack.addArrangedSubview(chevronImageView)

        NSLayoutConstraint.activate([
            rowStack.topAnchor.constraint(equalTo: headerControl.topAnchor, constant: 6),
            rowStack.leadingAnchor.constraint(equalTo: headerControl.leadingAnchor, constant: 4),
            rowStack.trailingAnchor.constraint(equalTo: headerControl.trailingAnchor, constant: -4),
            rowStack.bottomAnchor.constraint(equalTo: headerControl.bottomAnchor, constant: -6),

            outerStack.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            outerStack.leadingAnchor.constraint(equalTo: leadingAnchor),
            outerStack.trailingAnchor.constraint(equalTo: trailingAnchor),
            outerStack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
        ])

        outerStack.addArrangedSubview(headerControl)
    }
}

// MARK: - Content-Matched File Header Cell

/// File group header row showing the file icon, highlighted display name (with
/// faded extension), optional relative folder subtitle, match count badge, and
/// a disclosure toggle to collapse or expand its nested match snippets.
final class SearchFileHeaderCell: UICollectionViewListCell {
    private let iconImageView = UIImageView()
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()
    private let textStack = UIStackView()
    private let countBadge = PaddingLabel()
    private let collapseButton = UIButton(type: .system)

    private var onToggleCollapse: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        configureViews()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func configure(
        group: FileSearchGroupDto,
        isCollapsed: Bool,
        onToggleCollapse: @escaping () -> Void
    ) {
        self.onToggleCollapse = onToggleCollapse

        let kind = FileDisplayFormatting.entryKind(from: group.kind)
        let symbolConfig = UIImage.SymbolConfiguration(pointSize: 16, weight: .regular)
        iconImageView.image = UIImage(
            systemName: FileDisplayFormatting.symbolName(for: kind),
            withConfiguration: symbolConfig
        )
        iconImageView.tintColor = FileDisplayFormatting.symbolTintColor(for: kind)

        let titleFont = UIFont.preferredFont(forTextStyle: .body)
        let titleBase = UIFontMetrics(forTextStyle: .body).scaledFont(
            for: .systemFont(ofSize: titleFont.pointSize, weight: .medium)
        )
        titleLabel.attributedText = FileDisplayFormatting.attributedHighlightedFileName(
            baseName: group.baseName,
            visibleExtension: group.visibleExtension,
            baseMatches: group.baseMatches,
            extensionMatches: group.extensionMatches,
            font: titleBase
        )

        var subtitleParts: [String] = []
        if !group.relativeDir.isEmpty {
            subtitleParts.append(group.relativeDir.replacingOccurrences(of: "/", with: " / "))
        }
        if group.isActiveTab {
            subtitleParts.append("Open")
        }
        if subtitleParts.isEmpty {
            subtitleLabel.isHidden = true
            subtitleLabel.text = nil
        } else {
            subtitleLabel.isHidden = false
            subtitleLabel.text = subtitleParts.joined(separator: " · ")
        }

        countBadge.text = group.truncated ? "\(group.matchCount)+" : "\(group.matchCount)"

        let chevronConfig = UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
        collapseButton.setImage(
            UIImage(systemName: isCollapsed ? "chevron.right" : "chevron.down", withConfiguration: chevronConfig),
            for: .normal
        )
        collapseButton.accessibilityLabel = isCollapsed ? "Expand matches" : "Collapse matches"

        let displayName = group.baseName + group.visibleExtension
        accessibilityLabel = "\(displayName), \(group.matchCount) \(group.matchCount == 1 ? "match" : "matches")"
    }

    private func configureViews() {
        iconImageView.translatesAutoresizingMaskIntoConstraints = false
        iconImageView.contentMode = .scaleAspectFit
        contentView.addSubview(iconImageView)

        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.numberOfLines = 1
        titleLabel.lineBreakMode = .byTruncatingMiddle

        subtitleLabel.font = .preferredFont(forTextStyle: .caption1)
        subtitleLabel.adjustsFontForContentSizeCategory = true
        subtitleLabel.textColor = .secondaryLabel
        subtitleLabel.numberOfLines = 1
        subtitleLabel.lineBreakMode = .byTruncatingMiddle

        textStack.translatesAutoresizingMaskIntoConstraints = false
        textStack.axis = .vertical
        textStack.spacing = 2
        textStack.addArrangedSubview(titleLabel)
        textStack.addArrangedSubview(subtitleLabel)
        contentView.addSubview(textStack)

        countBadge.translatesAutoresizingMaskIntoConstraints = false
        let countFont = UIFont.preferredFont(forTextStyle: .caption1)
        countBadge.font = UIFontMetrics(forTextStyle: .caption1).scaledFont(
            for: .monospacedDigitSystemFont(ofSize: countFont.pointSize, weight: .medium)
        )
        countBadge.adjustsFontForContentSizeCategory = true
        countBadge.textColor = .secondaryLabel
        countBadge.backgroundColor = .tertiarySystemFill
        countBadge.layer.cornerRadius = 9
        countBadge.layer.cornerCurve = .continuous
        countBadge.clipsToBounds = true
        countBadge.edgeInsets = UIEdgeInsets(top: 2, left: 7, bottom: 2, right: 7)
        countBadge.setContentCompressionResistancePriority(.required, for: .horizontal)
        countBadge.setContentHuggingPriority(.required, for: .horizontal)
        contentView.addSubview(countBadge)

        collapseButton.translatesAutoresizingMaskIntoConstraints = false
        collapseButton.tintColor = .tertiaryLabel
        collapseButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        collapseButton.addAction(UIAction { [weak self] _ in
            self?.onToggleCollapse?()
        }, for: .touchUpInside)
        contentView.addSubview(collapseButton)

        NSLayoutConstraint.activate([
            iconImageView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 20),
            iconImageView.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            iconImageView.widthAnchor.constraint(equalToConstant: 24),
            iconImageView.heightAnchor.constraint(equalToConstant: 24),

            textStack.leadingAnchor.constraint(equalTo: iconImageView.trailingAnchor, constant: 16),
            textStack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 10),
            textStack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -10),

            countBadge.leadingAnchor.constraint(greaterThanOrEqualTo: textStack.trailingAnchor, constant: 8),
            countBadge.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),

            collapseButton.leadingAnchor.constraint(equalTo: countBadge.trailingAnchor, constant: 2),
            collapseButton.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -10),
            collapseButton.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            collapseButton.widthAnchor.constraint(equalToConstant: 32),
            collapseButton.heightAnchor.constraint(equalToConstant: 32),
        ])

        separatorLayoutGuide.leadingAnchor.constraint(equalTo: textStack.leadingAnchor).isActive = true
    }
}

// MARK: - Nested Content Match Snippet Cell

/// Nested match excerpt row beneath a `SearchFileHeaderCell`, displaying a subtle
/// hierarchy guide bar, line/card badge, and UTF-16 highlighted snippet.
final class SearchMatchSnippetCell: UICollectionViewListCell {
    private let guideBar = UIView()
    private let locationLabel = UILabel()
    private let snippetLabel = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        configureViews()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func configure(match: GlobalSearchLineMatchDto, isOpenSpace: Bool) {
        guideBar.backgroundColor = isOpenSpace
            ? UIColor.tintColor.withAlphaComponent(0.32)
            : UIColor.separator

        if match.cardId.isEmpty {
            locationLabel.text = "L\(match.lineNumber)"
        } else {
            locationLabel.text = "Card"
        }

        snippetLabel.attributedText = FileDisplayFormatting.attributedHighlightedSnippet(
            snippet: match.snippet,
            highlightStart: match.highlightStart,
            highlightEnd: match.highlightEnd,
            font: .preferredFont(forTextStyle: .subheadline),
            textColor: .secondaryLabel
        )

        let prefix = match.cardId.isEmpty ? "Line \(match.lineNumber)" : "Canvas card"
        accessibilityLabel = "\(prefix): \(match.snippet)"
    }

    private func configureViews() {
        guideBar.translatesAutoresizingMaskIntoConstraints = false
        guideBar.layer.cornerRadius = 1
        contentView.addSubview(guideBar)

        locationLabel.translatesAutoresizingMaskIntoConstraints = false
        let locBase = UIFont.preferredFont(forTextStyle: .caption2)
        locationLabel.font = UIFontMetrics(forTextStyle: .caption2).scaledFont(
            for: .monospacedSystemFont(ofSize: locBase.pointSize, weight: .medium)
        )
        locationLabel.adjustsFontForContentSizeCategory = true
        locationLabel.textColor = .tertiaryLabel
        locationLabel.textAlignment = .right
        locationLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        locationLabel.setContentHuggingPriority(.required, for: .horizontal)
        contentView.addSubview(locationLabel)

        snippetLabel.translatesAutoresizingMaskIntoConstraints = false
        snippetLabel.adjustsFontForContentSizeCategory = true
        snippetLabel.numberOfLines = 2
        snippetLabel.lineBreakMode = .byTruncatingTail
        contentView.addSubview(snippetLabel)

        NSLayoutConstraint.activate([
            guideBar.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 31),
            guideBar.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 6),
            guideBar.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -6),
            guideBar.widthAnchor.constraint(equalToConstant: 2),

            locationLabel.leadingAnchor.constraint(equalTo: guideBar.trailingAnchor, constant: 12),
            locationLabel.firstBaselineAnchor.constraint(equalTo: snippetLabel.firstBaselineAnchor),
            locationLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 28),

            snippetLabel.leadingAnchor.constraint(equalTo: locationLabel.trailingAnchor, constant: 8),
            snippetLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
            snippetLabel.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 8),
            snippetLabel.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -8),
        ])

        separatorLayoutGuide.leadingAnchor.constraint(equalTo: locationLabel.leadingAnchor).isActive = true
    }
}

// MARK: - Padding Label Helper

final class PaddingLabel: UILabel {
    var edgeInsets = UIEdgeInsets.zero {
        didSet { invalidateIntrinsicContentSize() }
    }

    override func drawText(in rect: CGRect) {
        super.drawText(in: rect.inset(by: edgeInsets))
    }

    override var intrinsicContentSize: CGSize {
        let base = super.intrinsicContentSize
        return CGSize(
            width: base.width + edgeInsets.left + edgeInsets.right,
            height: base.height + edgeInsets.top + edgeInsets.bottom
        )
    }
}
