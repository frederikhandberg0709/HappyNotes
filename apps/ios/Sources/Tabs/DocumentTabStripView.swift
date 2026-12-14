import UIKit

@MainActor
protocol DocumentTabActionsDelegate: AnyObject {
    func tabActions(selectTab id: Int32)
    func tabActions(closeTabs ids: [Int32])
    func tabActions(closeOtherTabsThan keepID: Int32)
    func tabActionsCloseAll()
    func tabActions(moveTabFrom from: Int, to: Int)
    func tabActionsNewTab()
    func tabActionsOpenQuickly()
    func tabActions(showTabInFiles id: Int32)
}

/// The row of tabs above an open document on iPad (regular width), like the
/// desktop tab bar. Tap selects a tab, the close button or the context menu
/// closes tabs, and dragging a tab reorders it. **New Tab** (+) sits at the end.
@MainActor
final class DocumentTabStripView: UIView {
    static let height: CGFloat = 44

    weak var delegate: DocumentTabActionsDelegate?

    private let store: NotesStore
    private var collectionView: UICollectionView!
    private var dataSource: UICollectionViewDiffableDataSource<Int, Int32>!
    private let newTabButton = UIButton(type: .system)
    private var tabsByID: [Int32: TabDto] = [:]
    private var orderedIDs: [Int32] = []
    private(set) var selectedTabID: Int32 = 0
    private var observer: NSObjectProtocol?

    init(store: NotesStore) {
        self.store = store
        super.init(frame: .zero)
        backgroundColor = .systemBackground
        configureCollectionView()
        configureNewTabButton()
        configureSeparator()
        observer = store.notificationCenter.addObserver(
            forName: NotesStore.tabsDidChangeNotification,
            object: store,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.reload(animated: true)
            }
        }
        reload(animated: false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    deinit {
        if let observer {
            store.notificationCenter.removeObserver(observer)
        }
    }

    /// Tab ids in strip order (for tests).
    var displayedTabIDs: [Int32] {
        orderedIDs
    }

    func reload(animated: Bool) {
        let state = store.tabsState()
        let previous = tabsByID
        tabsByID = Dictionary(uniqueKeysWithValues: state.tabs.map { ($0.id, $0) })
        orderedIDs = state.tabs.map(\.id)
        let selectionChanged = selectedTabID != state.selectedTabId
        selectedTabID = state.selectedTabId

        var snapshot = NSDiffableDataSourceSnapshot<Int, Int32>()
        snapshot.appendSections([0])
        snapshot.appendItems(orderedIDs)
        let changed = orderedIDs.filter { id in
            previous[id] != tabsByID[id] || selectionChanged
        }
        snapshot.reconfigureItems(changed.filter { previous[$0] != nil })
        dataSource.apply(snapshot, animatingDifferences: animated && window != nil) { [weak self] in
            self?.scrollSelectedTabIntoView(animated: animated)
        }
    }

    // MARK: - Setup

    private func configureCollectionView() {
        let itemSize = NSCollectionLayoutSize(widthDimension: .estimated(160), heightDimension: .fractionalHeight(1))
        let item = NSCollectionLayoutItem(layoutSize: itemSize)
        let group = NSCollectionLayoutGroup.horizontal(layoutSize: itemSize, subitems: [item])
        let section = NSCollectionLayoutSection(group: group)
        section.interGroupSpacing = 4
        section.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 8)
        let configuration = UICollectionViewCompositionalLayoutConfiguration()
        configuration.scrollDirection = .horizontal
        let layout = UICollectionViewCompositionalLayout(section: section, configuration: configuration)

        collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        collectionView.backgroundColor = .clear
        collectionView.showsHorizontalScrollIndicator = false
        collectionView.alwaysBounceHorizontal = true
        collectionView.delegate = self
        collectionView.dragDelegate = self
        collectionView.dropDelegate = self
        collectionView.dragInteractionEnabled = true
        collectionView.accessibilityIdentifier = "DocumentTabStrip"
        addSubview(collectionView)

        let registration = UICollectionView.CellRegistration<DocumentTabStripCell, Int32> { [weak self] cell, _, id in
            guard let self, let tab = self.tabsByID[id] else { return }
            cell.configure(with: tab, selected: id == self.selectedTabID)
            cell.onClose = { [weak self] in
                self?.delegate?.tabActions(closeTabs: [id])
            }
        }
        dataSource = UICollectionViewDiffableDataSource(collectionView: collectionView) { collectionView, indexPath, id in
            collectionView.dequeueConfiguredReusableCell(using: registration, for: indexPath, item: id)
        }
    }

    private func configureNewTabButton() {
        var configuration = UIButton.Configuration.plain()
        configuration.image = UIImage(systemName: "plus", withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .medium))
        newTabButton.configuration = configuration
        newTabButton.accessibilityLabel = "New Tab"
        newTabButton.toolTip = "New Tab"
        newTabButton.translatesAutoresizingMaskIntoConstraints = false
        newTabButton.addAction(UIAction { [weak self] _ in self?.delegate?.tabActionsNewTab() }, for: .primaryActionTriggered)
        addSubview(newTabButton)

        NSLayoutConstraint.activate([
            collectionView.topAnchor.constraint(equalTo: topAnchor),
            collectionView.bottomAnchor.constraint(equalTo: bottomAnchor),
            collectionView.leadingAnchor.constraint(equalTo: leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: newTabButton.leadingAnchor),
            newTabButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            newTabButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            newTabButton.widthAnchor.constraint(equalToConstant: 44),
            newTabButton.heightAnchor.constraint(equalToConstant: 44),
        ])
    }

    private func configureSeparator() {
        let separator = UIView()
        separator.backgroundColor = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false
        addSubview(separator)
        NSLayoutConstraint.activate([
            separator.leadingAnchor.constraint(equalTo: leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: trailingAnchor),
            separator.bottomAnchor.constraint(equalTo: bottomAnchor),
            separator.heightAnchor.constraint(equalToConstant: 1 / max(1, traitCollection.displayScale)),
        ])
    }

    private func scrollSelectedTabIntoView(animated: Bool) {
        guard let index = orderedIDs.firstIndex(of: selectedTabID) else { return }
        collectionView.scrollToItem(at: IndexPath(item: index, section: 0), at: .centeredHorizontally, animated: animated)
    }

    fileprivate func makeMenu(for id: Int32) -> UIMenu {
        TabMenus.menu(
            forTab: id,
            tabCount: orderedIDs.count,
            hasFile: tabsByID[id]?.path != nil,
            delegate: delegate
        )
    }
}

// MARK: - UICollectionViewDelegate

extension DocumentTabStripView: UICollectionViewDelegate {
    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: false)
        guard let id = dataSource.itemIdentifier(for: indexPath) else { return }
        delegate?.tabActions(selectTab: id)
    }

    func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
        point: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard let indexPath = indexPaths.first, let id = dataSource.itemIdentifier(for: indexPath) else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            self?.makeMenu(for: id)
        }
    }
}

// MARK: - Reordering

extension DocumentTabStripView: UICollectionViewDragDelegate, UICollectionViewDropDelegate {
    func collectionView(
        _ collectionView: UICollectionView,
        itemsForBeginning session: UIDragSession,
        at indexPath: IndexPath
    ) -> [UIDragItem] {
        guard let id = dataSource.itemIdentifier(for: indexPath) else { return [] }
        let item = UIDragItem(itemProvider: NSItemProvider())
        item.localObject = id
        return [item]
    }

    func collectionView(_ collectionView: UICollectionView, dragSessionIsRestrictedToDraggingApplication session: UIDragSession) -> Bool {
        true
    }

    func collectionView(
        _ collectionView: UICollectionView,
        dropSessionDidUpdate session: UIDropSession,
        withDestinationIndexPath destinationIndexPath: IndexPath?
    ) -> UICollectionViewDropProposal {
        guard session.localDragSession != nil else { return UICollectionViewDropProposal(operation: .forbidden) }
        return UICollectionViewDropProposal(operation: .move, intent: .insertAtDestinationIndexPath)
    }

    func collectionView(_ collectionView: UICollectionView, performDropWith coordinator: UICollectionViewDropCoordinator) {
        guard let item = coordinator.items.first,
              let source = item.sourceIndexPath,
              let destination = coordinator.destinationIndexPath
        else {
            return
        }
        let target = min(destination.item, max(0, orderedIDs.count - 1))
        coordinator.drop(item.dragItem, toItemAt: IndexPath(item: target, section: 0))
        delegate?.tabActions(moveTabFrom: source.item, to: target)
    }
}

// MARK: - Cell

private final class DocumentTabStripCell: UICollectionViewCell {
    var onClose: (() -> Void)?

    private let iconView = UIImageView()
    private let titleLabel = UILabel()
    private let closeButton = UIButton(type: .system)
    private let background = UIView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        background.layer.cornerRadius = 9
        background.layer.cornerCurve = .continuous
        background.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(background)

        iconView.contentMode = .scaleAspectFit
        iconView.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 13, weight: .regular)
        iconView.tintColor = .secondaryLabel
        iconView.setContentHuggingPriority(.required, for: .horizontal)

        titleLabel.lineBreakMode = .byTruncatingMiddle
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        var closeConfiguration = UIButton.Configuration.plain()
        closeConfiguration.image = UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .semibold))
        closeConfiguration.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 6, bottom: 6, trailing: 6)
        closeConfiguration.baseForegroundColor = .secondaryLabel
        closeButton.configuration = closeConfiguration
        closeButton.accessibilityLabel = "Close Tab"
        closeButton.addAction(UIAction { [weak self] _ in self?.onClose?() }, for: .primaryActionTriggered)
        closeButton.setContentHuggingPriority(.required, for: .horizontal)

        let stack = UIStackView(arrangedSubviews: [iconView, titleLabel, closeButton])
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(stack)

        let maxWidth = contentView.widthAnchor.constraint(lessThanOrEqualToConstant: 240)
        let minWidth = contentView.widthAnchor.constraint(greaterThanOrEqualToConstant: 110)
        NSLayoutConstraint.activate([
            background.topAnchor.constraint(equalTo: contentView.topAnchor),
            background.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            background.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            background.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 10),
            stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -2),
            stack.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            maxWidth,
            minWidth,
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func configure(with tab: TabDto, selected: Bool) {
        iconView.image = UIImage(systemName: TabMenus.symbolName(for: tab))
        let font = UIFont.preferredFont(forTextStyle: .subheadline)
        titleLabel.attributedText = TabMenus.attributedTitle(for: tab, font: selected ? font.withWeight(.semibold) : font)
        background.backgroundColor = selected ? .secondarySystemFill : .clear
        closeButton.alpha = selected ? 1 : 0.55
        isAccessibilityElement = true
        accessibilityLabel = TabMenus.plainTitle(for: tab)
        accessibilityTraits = selected ? [.button, .selected] : .button
        accessibilityCustomActions = [
            UIAccessibilityCustomAction(name: "Close Tab") { [weak self] _ in
                self?.onClose?()
                return true
            },
        ]
    }
}

private extension UIFont {
    func withWeight(_ weight: UIFont.Weight) -> UIFont {
        UIFont.systemFont(ofSize: pointSize, weight: weight)
    }
}
