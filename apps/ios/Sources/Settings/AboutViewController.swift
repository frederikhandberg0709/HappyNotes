import UIKit

/// About screen presenting HappyNotes branding, app & Rust core version, and
/// open-source description matching desktop's About settings page.
final class AboutViewController: UIViewController {
    private enum Section: Int, CaseIterable {
        case hero
        case details
    }

    private struct DetailRow {
        let title: String
        let value: String
    }

    private let store: NotesStore
    private let tableView = UITableView(frame: .zero, style: .insetGrouped)
    private let detailRows: [DetailRow]

    init(store: NotesStore) {
        self.store = store
        let shortVersion = SettingsViewController.shortAppVersion()
        let build = (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String) ?? ""
        let appVersion = build.isEmpty || build == shortVersion ? shortVersion : "\(shortVersion) (\(build))"
        self.detailRows = [
            DetailRow(title: "App Version", value: appVersion),
            DetailRow(title: "Core Engine", value: store.coreVersion),
            DetailRow(title: "License", value: "Free & Open Source"),
        ]
        super.init(nibName: nil, bundle: nil)
        title = "About"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        navigationItem.largeTitleDisplayMode = .never

        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.backgroundColor = .systemGroupedBackground
        tableView.alwaysBounceVertical = true
        tableView.cellLayoutMarginsFollowReadableWidth = true
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 52
        tableView.dataSource = self
        tableView.register(AboutHeroCell.self, forCellReuseIdentifier: AboutHeroCell.reuseID)
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "DetailCell")
        view.addSubview(tableView)

        NSLayoutConstraint.activate([
            tableView.topAnchor.constraint(equalTo: view.topAnchor),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }
}

extension AboutViewController: UITableViewDataSource {
    func numberOfSections(in tableView: UITableView) -> Int {
        Section.allCases.count
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch Section(rawValue: section)! {
        case .hero: return 1
        case .details: return detailRows.count
        }
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        switch Section(rawValue: indexPath.section)! {
        case .hero:
            let cell = tableView.dequeueReusableCell(withIdentifier: AboutHeroCell.reuseID, for: indexPath) as! AboutHeroCell
            cell.configure(version: SettingsViewController.shortAppVersion())
            return cell

        case .details:
            let cell = tableView.dequeueReusableCell(withIdentifier: "DetailCell", for: indexPath)
            let row = detailRows[indexPath.row]
            var content = cell.defaultContentConfiguration()
            content.text = row.title
            content.secondaryText = row.value
            content.secondaryTextProperties.color = .secondaryLabel
            content.prefersSideBySideTextAndSecondaryText = true
            cell.contentConfiguration = content
            cell.selectionStyle = .none
            return cell
        }
    }
}

private final class AboutHeroCell: UITableViewCell {
    static let reuseID = "AboutHeroCell"

    private let iconContainer = UIView()
    private let iconImageView = UIImageView()
    private let nameLabel = UILabel()
    private let versionLabel = UILabel()
    private let descriptionLabel = UILabel()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none

        iconContainer.translatesAutoresizingMaskIntoConstraints = false
        iconContainer.layer.cornerRadius = 16
        iconContainer.layer.cornerCurve = .continuous
        iconContainer.clipsToBounds = true

        iconImageView.translatesAutoresizingMaskIntoConstraints = false
        iconImageView.contentMode = .center
        iconImageView.tintColor = .white
        let symbol = UIImage(
            systemName: "note.text",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 30, weight: .medium)
        )
        iconImageView.image = symbol
        iconContainer.addSubview(iconImageView)

        nameLabel.text = "HappyNotes"
        nameLabel.font = .preferredFont(forTextStyle: .title2)
        nameLabel.adjustsFontForContentSizeCategory = true
        if let descriptor = nameLabel.font.fontDescriptor.withSymbolicTraits(.traitBold) {
            nameLabel.font = UIFont(descriptor: descriptor, size: 0)
        }
        nameLabel.textColor = .label

        versionLabel.font = .preferredFont(forTextStyle: .footnote)
        versionLabel.adjustsFontForContentSizeCategory = true
        versionLabel.textColor = .secondaryLabel

        descriptionLabel.text = "A beautiful, free & open-source notes app to write what's on your mind and brainstorm freely."
        descriptionLabel.font = .preferredFont(forTextStyle: .subheadline)
        descriptionLabel.adjustsFontForContentSizeCategory = true
        descriptionLabel.textColor = .secondaryLabel
        descriptionLabel.numberOfLines = 0

        let titleStack = UIStackView(arrangedSubviews: [nameLabel, versionLabel])
        titleStack.axis = .vertical
        titleStack.spacing = 2

        let headerRow = UIStackView(arrangedSubviews: [iconContainer, titleStack])
        headerRow.axis = .horizontal
        headerRow.alignment = .center
        headerRow.spacing = 14

        let rootStack = UIStackView(arrangedSubviews: [headerRow, descriptionLabel])
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        rootStack.axis = .vertical
        rootStack.spacing = 12
        contentView.addSubview(rootStack)

        NSLayoutConstraint.activate([
            iconContainer.widthAnchor.constraint(equalToConstant: 60),
            iconContainer.heightAnchor.constraint(equalToConstant: 60),
            iconImageView.centerXAnchor.constraint(equalTo: iconContainer.centerXAnchor),
            iconImageView.centerYAnchor.constraint(equalTo: iconContainer.centerYAnchor),
            rootStack.topAnchor.constraint(equalTo: contentView.layoutMarginsGuide.topAnchor, constant: 8),
            rootStack.bottomAnchor.constraint(equalTo: contentView.layoutMarginsGuide.bottomAnchor, constant: -8),
            rootStack.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor),
            rootStack.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor),
        ])
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in
            self.updateBadgeColors()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func tintColorDidChange() {
        super.tintColorDidChange()
        updateBadgeColors()
    }

    func configure(version: String) {
        versionLabel.text = "Version \(version)"
        updateBadgeColors()
    }

    private func updateBadgeColors() {
        iconContainer.backgroundColor = tintColor
        iconImageView.tintColor = AppAppearance.contrastingForeground(on: tintColor, traitCollection: traitCollection)
    }
}
