import UIKit

/// Horizontal scrollable breadcrumb trail for the currently viewed folder inside
/// the active Space. Supports tapping any ancestor to navigate up and dropping
/// dragged items onto an ancestor to move them upward in the hierarchy.
final class BreadcrumbBarView: UIView {
    struct Crumb: Equatable {
        let title: String
        let path: String
        let isCurrent: Bool
    }

    var onSelectPath: ((String) -> Void)?
    var onDropEntry: ((FileEntryDto, String) -> Void)?

    private let scrollView = UIScrollView()
    private let stackView = UIStackView()
    private let statsLabel = UILabel()
    private let separatorView = UIView()

    private var crumbs: [Crumb] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        configureViews()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func configureViews() {
        backgroundColor = .clear

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.alwaysBounceHorizontal = true
        addSubview(scrollView)

        stackView.translatesAutoresizingMaskIntoConstraints = false
        stackView.axis = .horizontal
        stackView.alignment = .center
        stackView.spacing = 4
        scrollView.addSubview(stackView)

        statsLabel.translatesAutoresizingMaskIntoConstraints = false
        statsLabel.font = .preferredFont(forTextStyle: .caption1)
        statsLabel.adjustsFontForContentSizeCategory = true
        statsLabel.textColor = .secondaryLabel
        statsLabel.numberOfLines = 1
        addSubview(statsLabel)

        separatorView.translatesAutoresizingMaskIntoConstraints = false
        separatorView.backgroundColor = .separator
        addSubview(separatorView)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.heightAnchor.constraint(greaterThanOrEqualToConstant: 32),

            stackView.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            stackView.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            stackView.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor, constant: 16),
            stackView.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor, constant: -16),
            stackView.heightAnchor.constraint(equalTo: scrollView.frameLayoutGuide.heightAnchor),

            statsLabel.topAnchor.constraint(equalTo: scrollView.bottomAnchor, constant: 2),
            statsLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            statsLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            statsLabel.bottomAnchor.constraint(equalTo: separatorView.topAnchor, constant: -8),

            separatorView.leadingAnchor.constraint(equalTo: leadingAnchor),
            separatorView.trailingAnchor.constraint(equalTo: trailingAnchor),
            separatorView.bottomAnchor.constraint(equalTo: bottomAnchor),
            separatorView.heightAnchor.constraint(equalToConstant: 1.0 / UIScreen.main.scale),
        ])
    }

    func update(crumbs: [Crumb], statsText: String) {
        self.crumbs = crumbs
        statsLabel.text = statsText

        for view in stackView.arrangedSubviews {
            stackView.removeArrangedSubview(view)
            view.removeFromSuperview()
        }

        for (index, crumb) in crumbs.enumerated() {
            if index > 0 {
                let chevron = UIImageView(
                    image: UIImage(
                        systemName: "chevron.right",
                        withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
                    )
                )
                chevron.tintColor = .tertiaryLabel
                chevron.contentMode = .scaleAspectFit
                stackView.addArrangedSubview(chevron)
            }

            let button = CrumbButton(crumb: crumb) { [weak self] path in
                self?.onSelectPath?(path)
            } onDropEntry: { [weak self] entry, path in
                self?.onDropEntry?(entry, path)
            }
            stackView.addArrangedSubview(button)
        }

        layoutIfNeeded()
        let maxOffsetX = max(0, scrollView.contentSize.width - scrollView.bounds.width)
        if maxOffsetX > 0 {
            scrollView.setContentOffset(CGPoint(x: maxOffsetX, y: 0), animated: false)
        }
    }
}

private final class CrumbButton: UIButton, UIDropInteractionDelegate {
    private let crumb: BreadcrumbBarView.Crumb
    private let onTap: (String) -> Void
    private let onDropEntry: (FileEntryDto, String) -> Void

    init(
        crumb: BreadcrumbBarView.Crumb,
        onTap: @escaping (String) -> Void,
        onDropEntry: @escaping (FileEntryDto, String) -> Void
    ) {
        self.crumb = crumb
        self.onTap = onTap
        self.onDropEntry = onDropEntry
        super.init(frame: .zero)

        var config = UIButton.Configuration.plain()
        config.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 8, bottom: 4, trailing: 8)
        config.cornerStyle = .medium
        config.title = crumb.title
        config.baseForegroundColor = crumb.isCurrent ? .label : .secondaryLabel
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = crumb.isCurrent
                ? .preferredFont(forTextStyle: .footnote).withWeight(.semibold)
                : .preferredFont(forTextStyle: .footnote)
            return out
        }
        self.configuration = config
        self.isUserInteractionEnabled = !crumb.isCurrent
        self.accessibilityLabel = crumb.isCurrent ? "\(crumb.title), current folder" : "Go to \(crumb.title)"

        addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.onTap(self.crumb.path)
        }, for: .touchUpInside)

        if !crumb.isCurrent {
            addInteraction(UIDropInteraction(delegate: self))
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func dropInteraction(_ interaction: UIDropInteraction, canHandle session: UIDropSession) -> Bool {
        session.localDragSession != nil && session.items.contains { $0.localObject is FileEntryDto }
    }

    func dropInteraction(_ interaction: UIDropInteraction, sessionDidEnter session: UIDropSession) {
        backgroundColor = UIColor.tintColor.withAlphaComponent(0.14)
        layer.cornerRadius = 8
    }

    func dropInteraction(_ interaction: UIDropInteraction, sessionDidExit session: UIDropSession) {
        backgroundColor = .clear
    }

    func dropInteraction(_ interaction: UIDropInteraction, sessionDidUpdate session: UIDropSession) -> UIDropProposal {
        UIDropProposal(operation: .move)
    }

    func dropInteraction(_ interaction: UIDropInteraction, performDrop session: UIDropSession) {
        backgroundColor = .clear
        for item in session.items {
            if let entry = item.localObject as? FileEntryDto {
                onDropEntry(entry, crumb.path)
            }
        }
    }
}

private extension UIFont {
    func withWeight(_ weight: UIFont.Weight) -> UIFont {
        let descriptor = fontDescriptor.addingAttributes([
            .traits: [UIFontDescriptor.TraitKey.weight: weight],
        ])
        return UIFont(descriptor: descriptor, size: pointSize)
    }
}
