import UIKit

/// Minimal Milestone 1 root screen verifying end-to-end UIKit <-> NotesFFI wiring
/// and revision-driven refreshes from `NotesStore`.
final class RootViewController: UIViewController {
    private let store: NotesStore
    private var changeObserver: NSObjectProtocol?

    private let scrollView = UIScrollView()
    private let contentWrapper = UIView()
    private let cardView = UIView()

    private let coreVersionValueLabel = UILabel()
    private let spacesCountValueLabel = UILabel()
    private let revisionsValueLabel = UILabel()

    init(store: NotesStore) {
        self.store = store
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    deinit {
        if let changeObserver {
            store.notificationCenter.removeObserver(changeObserver)
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground

        configureLayout()
        updateBorderAppearance()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in
            self.updateBorderAppearance()
        }

        changeObserver = store.notificationCenter.addObserver(
            forName: NotesStore.didChangeNotification,
            object: store,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshFromStore()
            }
        }

        refreshFromStore()
    }

    private func configureLayout() {
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.alwaysBounceVertical = true
        scrollView.showsVerticalScrollIndicator = false
        view.addSubview(scrollView)

        contentWrapper.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(contentWrapper)

        let stack = UIStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.alignment = .fill
        stack.spacing = 24
        contentWrapper.addSubview(stack)

        // Header
        let headerStack = UIStackView()
        headerStack.axis = .vertical
        headerStack.alignment = .center
        headerStack.spacing = 10

        let iconContainer = UIView()
        iconContainer.translatesAutoresizingMaskIntoConstraints = false
        iconContainer.backgroundColor = .secondarySystemBackground
        iconContainer.layer.cornerRadius = 18
        iconContainer.layer.cornerCurve = .continuous

        let iconConfig = UIImage.SymbolConfiguration(pointSize: 28, weight: .medium)
        let iconView = UIImageView(image: UIImage(systemName: "doc.richtext", withConfiguration: iconConfig))
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.tintColor = .label
        iconView.contentMode = .scaleAspectFit
        iconContainer.addSubview(iconView)

        NSLayoutConstraint.activate([
            iconContainer.widthAnchor.constraint(equalToConstant: 64),
            iconContainer.heightAnchor.constraint(equalToConstant: 64),
            iconView.centerXAnchor.constraint(equalTo: iconContainer.centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: iconContainer.centerYAnchor),
        ])

        let titleLabel = UILabel()
        titleLabel.text = "HappyNotes"
        titleLabel.font = .preferredFont(forTextStyle: .largeTitle)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = .label
        titleLabel.textAlignment = .center
        titleLabel.numberOfLines = 0

        let subtitleLabel = UILabel()
        subtitleLabel.text = "Local-first Markdown & Infinite Canvas"
        subtitleLabel.font = .preferredFont(forTextStyle: .subheadline)
        subtitleLabel.adjustsFontForContentSizeCategory = true
        subtitleLabel.textColor = .secondaryLabel
        subtitleLabel.textAlignment = .center
        subtitleLabel.numberOfLines = 0

        headerStack.addArrangedSubview(iconContainer)
        headerStack.addArrangedSubview(titleLabel)
        headerStack.addArrangedSubview(subtitleLabel)
        stack.addArrangedSubview(headerStack)

        // Info card
        cardView.translatesAutoresizingMaskIntoConstraints = false
        cardView.backgroundColor = .secondarySystemBackground
        cardView.layer.cornerRadius = 16
        cardView.layer.cornerCurve = .continuous
        cardView.layer.borderWidth = 1.0 / UIScreen.main.scale

        let rowsStack = UIStackView()
        rowsStack.translatesAutoresizingMaskIntoConstraints = false
        rowsStack.axis = .vertical
        rowsStack.spacing = 0
        cardView.addSubview(rowsStack)

        coreVersionValueLabel.accessibilityIdentifier = "coreVersionValueLabel"
        spacesCountValueLabel.accessibilityIdentifier = "spacesCountValueLabel"
        revisionsValueLabel.accessibilityIdentifier = "revisionsValueLabel"

        rowsStack.addArrangedSubview(makeRow(title: "Core", valueLabel: coreVersionValueLabel, monospaced: true))
        rowsStack.addArrangedSubview(makeSeparator())
        rowsStack.addArrangedSubview(makeRow(title: "Spaces", valueLabel: spacesCountValueLabel, monospaced: false))
        rowsStack.addArrangedSubview(makeSeparator())
        rowsStack.addArrangedSubview(makeRow(title: "Revisions", valueLabel: revisionsValueLabel, monospaced: true))

        NSLayoutConstraint.activate([
            rowsStack.topAnchor.constraint(equalTo: cardView.topAnchor),
            rowsStack.leadingAnchor.constraint(equalTo: cardView.leadingAnchor),
            rowsStack.trailingAnchor.constraint(equalTo: cardView.trailingAnchor),
            rowsStack.bottomAnchor.constraint(equalTo: cardView.bottomAnchor),
        ])

        stack.addArrangedSubview(cardView)

        let maxWidthConstraint = stack.widthAnchor.constraint(lessThanOrEqualToConstant: 440)
        let preferredWidthConstraint = stack.widthAnchor.constraint(
            equalTo: contentWrapper.widthAnchor,
            constant: -40
        )
        preferredWidthConstraint.priority = .defaultHigh

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            contentWrapper.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            contentWrapper.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
            contentWrapper.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
            contentWrapper.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            contentWrapper.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor),
            contentWrapper.heightAnchor.constraint(greaterThanOrEqualTo: scrollView.frameLayoutGuide.heightAnchor),

            stack.centerXAnchor.constraint(equalTo: contentWrapper.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: contentWrapper.centerYAnchor),
            stack.topAnchor.constraint(greaterThanOrEqualTo: contentWrapper.topAnchor, constant: 24),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: contentWrapper.bottomAnchor, constant: -24),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: contentWrapper.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: contentWrapper.trailingAnchor, constant: -20),
            maxWidthConstraint,
            preferredWidthConstraint,
        ])
    }

    private func makeRow(title: String, valueLabel: UILabel, monospaced: Bool) -> UIView {
        let row = UIStackView()
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 12
        row.isLayoutMarginsRelativeArrangement = true
        row.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 16)

        let titleLabel = UILabel()
        titleLabel.text = title
        titleLabel.font = .preferredFont(forTextStyle: .body)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = .secondaryLabel
        titleLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        if monospaced {
            let base = UIFont.preferredFont(forTextStyle: .callout)
            valueLabel.font = UIFontMetrics(forTextStyle: .callout).scaledFont(
                for: .monospacedSystemFont(ofSize: base.pointSize, weight: .regular)
            )
        } else {
            valueLabel.font = .preferredFont(forTextStyle: .callout)
        }
        valueLabel.adjustsFontForContentSizeCategory = true
        valueLabel.textColor = .label
        valueLabel.textAlignment = .right
        valueLabel.numberOfLines = 0

        row.addArrangedSubview(titleLabel)
        row.addArrangedSubview(valueLabel)
        return row
    }

    private func makeSeparator() -> UIView {
        let container = UIView()
        let line = UIView()
        line.translatesAutoresizingMaskIntoConstraints = false
        line.backgroundColor = .separator
        container.addSubview(line)

        NSLayoutConstraint.activate([
            line.topAnchor.constraint(equalTo: container.topAnchor),
            line.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            line.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 16),
            line.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            line.heightAnchor.constraint(equalToConstant: 1.0 / UIScreen.main.scale),
        ])
        return container
    }

    private func updateBorderAppearance() {
        cardView.layer.borderColor = UIColor.separator.resolvedColor(with: traitCollection).cgColor
    }

    private func refreshFromStore() {
        let version = store.coreVersion
        let spaceCount = store.spaces().count
        let rev = store.revisions

        coreVersionValueLabel.text = "notes-core \(version)"
        spacesCountValueLabel.text = "\(spaceCount)"
        revisionsValueLabel.text = "S\(rev.spaces) · W\(rev.workspace) · B\(rev.bookmarks) · C\(rev.settings)"
    }
}
