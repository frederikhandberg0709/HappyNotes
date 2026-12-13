import UIKit

/// Secondary detail column of the 3-column split view.
///
/// Displays the selected file's metadata (with faded extension matching desktop)
/// or an overview status card showing `notes-core` version and revision counters
/// when no file is selected. Milestones 3 and 6 will replace this detail view
/// with `NoteEditorViewController` and `CanvasViewController`.
final class DocumentDetailViewController: UIViewController {
    private let store: NotesStore
    private var changeObserver: NSObjectProtocol?

    private var selectedEntry: FileEntryDto?
    private var selectedSpace: SpaceDto?

    private let scrollView = UIScrollView()
    private let contentWrapper = UIView()
    private let iconContainer = UIView()
    private let iconImageView = UIImageView()
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()
    private let cardView = UIView()

    private let primaryRowTitleLabel = UILabel()
    private let primaryRowValueLabel = UILabel()
    private let coreVersionValueLabel = UILabel()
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
        navigationItem.largeTitleDisplayMode = .never

        configureLayout()
        updateBorderAppearance()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in
            self.updateBorderAppearance()
        }
        registerForTraitChanges([UITraitHorizontalSizeClass.self]) { (self: Self, _) in
            self.updateRootTabBarVisibility(documentVisible: self.view.window != nil, animated: false)
        }

        changeObserver = store.notificationCenter.addObserver(
            forName: NotesStore.didChangeNotification,
            object: store,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshContent()
            }
        }

        refreshContent()
    }

    func showFile(_ entry: FileEntryDto, inSpace space: SpaceDto) {
        selectedEntry = entry
        selectedSpace = space
        if isViewLoaded {
            refreshContent()
        }
    }

    func clearSelection() {
        selectedEntry = nil
        selectedSpace = nil
        if isViewLoaded {
            refreshContent()
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        updateRootTabBarVisibility(documentVisible: true, animated: animated)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        updateRootTabBarVisibility(documentVisible: false, animated: animated)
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

        iconContainer.translatesAutoresizingMaskIntoConstraints = false
        iconContainer.backgroundColor = .secondarySystemBackground
        iconContainer.layer.cornerRadius = 18
        iconContainer.layer.cornerCurve = .continuous

        iconImageView.translatesAutoresizingMaskIntoConstraints = false
        iconImageView.tintColor = .label
        iconImageView.contentMode = .scaleAspectFit
        iconContainer.addSubview(iconImageView)

        NSLayoutConstraint.activate([
            iconContainer.widthAnchor.constraint(equalToConstant: 64),
            iconContainer.heightAnchor.constraint(equalToConstant: 64),
            iconImageView.centerXAnchor.constraint(equalTo: iconContainer.centerXAnchor),
            iconImageView.centerYAnchor.constraint(equalTo: iconContainer.centerYAnchor),
        ])

        titleLabel.font = .preferredFont(forTextStyle: .title1)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = .label
        titleLabel.textAlignment = .center
        titleLabel.numberOfLines = 0

        subtitleLabel.font = .preferredFont(forTextStyle: .subheadline)
        subtitleLabel.adjustsFontForContentSizeCategory = true
        subtitleLabel.textColor = .secondaryLabel
        subtitleLabel.textAlignment = .center
        subtitleLabel.numberOfLines = 0

        headerStack.addArrangedSubview(iconContainer)
        headerStack.addArrangedSubview(titleLabel)
        headerStack.addArrangedSubview(subtitleLabel)
        stack.addArrangedSubview(headerStack)

        // Metadata card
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
        revisionsValueLabel.accessibilityIdentifier = "revisionsValueLabel"

        rowsStack.addArrangedSubview(makeRow(titleLabel: primaryRowTitleLabel, valueLabel: primaryRowValueLabel, monospaced: false))
        rowsStack.addArrangedSubview(makeSeparator())
        rowsStack.addArrangedSubview(makeRow(title: "Core", valueLabel: coreVersionValueLabel, monospaced: true))
        rowsStack.addArrangedSubview(makeSeparator())
        rowsStack.addArrangedSubview(makeRow(title: "Revisions", valueLabel: revisionsValueLabel, monospaced: true))

        NSLayoutConstraint.activate([
            rowsStack.topAnchor.constraint(equalTo: cardView.topAnchor),
            rowsStack.leadingAnchor.constraint(equalTo: cardView.leadingAnchor),
            rowsStack.trailingAnchor.constraint(equalTo: cardView.trailingAnchor),
            rowsStack.bottomAnchor.constraint(equalTo: cardView.bottomAnchor),
        ])

        stack.addArrangedSubview(cardView)

        let maxWidthConstraint = stack.widthAnchor.constraint(lessThanOrEqualToConstant: 460)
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
        let label = UILabel()
        label.text = title
        return makeRow(titleLabel: label, valueLabel: valueLabel, monospaced: monospaced)
    }

    private func makeRow(titleLabel: UILabel, valueLabel: UILabel, monospaced: Bool) -> UIView {
        let row = UIStackView()
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 12
        row.isLayoutMarginsRelativeArrangement = true
        row.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 16)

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
        valueLabel.numberOfLines = 1
        valueLabel.adjustsFontSizeToFitWidth = true
        valueLabel.minimumScaleFactor = 0.8
        valueLabel.lineBreakMode = .byTruncatingMiddle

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

    private func refreshContent() {
        let symbolConfig = UIImage.SymbolConfiguration(pointSize: 28, weight: .medium)
        let rev = store.revisions

        if let entry = selectedEntry {
            title = FileDisplayFormatting.plainDisplayName(for: entry)
            iconImageView.image = UIImage(
                systemName: FileDisplayFormatting.symbolName(for: entry.kind),
                withConfiguration: symbolConfig
            )
            titleLabel.attributedText = FileDisplayFormatting.attributedDisplayName(
                for: entry,
                font: .preferredFont(forTextStyle: .title1)
            )
            subtitleLabel.text = FileDisplayFormatting.kindDescription(for: entry.kind)

            primaryRowTitleLabel.text = "Location"
            primaryRowValueLabel.text = relativePath(for: entry, in: selectedSpace)
        } else {
            title = nil
            iconImageView.image = UIImage(systemName: "doc.richtext", withConfiguration: symbolConfig)
            titleLabel.text = "HappyNotes"
            subtitleLabel.text = "Select a note or canvas from your Space"

            primaryRowTitleLabel.text = "Spaces"
            primaryRowValueLabel.text = "\(store.spaces().count)"
        }

        coreVersionValueLabel.text = "notes-core \(store.coreVersion)"
        revisionsValueLabel.text = "S\(rev.spaces) · W\(rev.workspace) · B\(rev.bookmarks) · C\(rev.settings)"
    }

    private func relativePath(for entry: FileEntryDto, in space: SpaceDto?) -> String {
        guard let space else { return entry.name }
        let root = BookmarkManager.normalizePath(space.path)
        let target = BookmarkManager.normalizePath(entry.path)
        if target.hasPrefix(root + "/") {
            return space.name + "/" + String(target.dropFirst(root.count + 1))
        }
        return entry.name
    }
}
