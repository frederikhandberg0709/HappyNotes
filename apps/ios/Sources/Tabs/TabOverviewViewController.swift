import UIKit

/// All open tabs as a grid of cards with previews, like Safari's tab overview.
///
/// Tap a card to switch to that tab. Close a tab with its close button, by
/// swiping the card sideways, or from its context menu. Drag a card to reorder.
/// The bottom bar has **New Tab**, **Open Quickly** (opens the file in a new
/// tab) and **Done** (back to the selected tab).
@MainActor
final class TabOverviewViewController: UIViewController {
    weak var actions: DocumentTabActionsDelegate?
    /// Called by Done; the presenter dismisses and shows the selected tab.
    var onDone: (() -> Void)?

    private let store: NotesStore
    private let thumbnails: TabThumbnailStore
    private var collectionView: UICollectionView!
    private var dataSource: UICollectionViewDiffableDataSource<Int, Int32>!
    private var tabsByID: [Int32: TabDto] = [:]
    private var orderedIDs: [Int32] = []
    private(set) var selectedTabID: Int32 = 0
    private var observer: NSObjectProtocol?
    private let emptyView = UIContentUnavailableView(configuration: .empty())

    init(store: NotesStore, thumbnails: TabThumbnailStore? = nil) {
        self.store = store
        self.thumbnails = thumbnails ?? .shared
        super.init(nibName: nil, bundle: nil)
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

    /// Tab ids in grid order (for tests).
    var displayedTabIDs: [Int32] {
        orderedIDs
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        navigationItem.largeTitleDisplayMode = .never
        configureCollectionView()
        configureEmptyView()
        configureToolbar()

        observer = store.notificationCenter.addObserver(
            forName: NotesStore.tabsDidChangeNotification,
            object: store,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.reload(animated: true)
            }
        }
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in
            self.reconfigureAll()
        }
        reload(animated: false)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        _ = revealTab(selectedTabID)
    }

    func reload(animated: Bool) {
        let state = store.tabsState()
        let previous = tabsByID
        let previousSelection = selectedTabID
        tabsByID = Dictionary(uniqueKeysWithValues: state.tabs.map { ($0.id, $0) })
        orderedIDs = state.tabs.map(\.id)
        selectedTabID = state.selectedTabId

        var snapshot = NSDiffableDataSourceSnapshot<Int, Int32>()
        snapshot.appendSections([0])
        snapshot.appendItems(orderedIDs)
        let changed = orderedIDs.filter { id in
            previous[id] != nil
                && (previous[id] != tabsByID[id] || id == selectedTabID || id == previousSelection)
        }
        snapshot.reconfigureItems(changed)
        dataSource.apply(snapshot, animatingDifferences: animated && view.window != nil)

        let count = orderedIDs.count
        navigationItem.title = count == 1 ? "1 Tab" : "\(count) Tabs"
        emptyView.isHidden = count > 0
        collectionView.isHidden = count == 0
    }

    // MARK: - Setup

    private func configureCollectionView() {
        let layout = UICollectionViewCompositionalLayout { _, environment in
            let width = environment.container.effectiveContentSize.width
            let columns = max(2, Int((width + 16) / 220))
            let spacing: CGFloat = 16
            let itemWidth = (width - 32 - spacing * CGFloat(columns - 1)) / CGFloat(columns)
            let cardHeight = itemWidth * 1.3 + TabOverviewCell.titleHeight
            let itemSize = NSCollectionLayoutSize(widthDimension: .absolute(itemWidth), heightDimension: .absolute(cardHeight))
            let item = NSCollectionLayoutItem(layoutSize: itemSize)
            let groupSize = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .absolute(cardHeight))
            let group = NSCollectionLayoutGroup.horizontal(layoutSize: groupSize, repeatingSubitem: item, count: columns)
            group.interItemSpacing = .fixed(spacing)
            let section = NSCollectionLayoutSection(group: group)
            section.interGroupSpacing = 20
            section.contentInsets = NSDirectionalEdgeInsets(top: 16, leading: 16, bottom: 24, trailing: 16)
            return section
        }

        collectionView = UICollectionView(frame: view.bounds, collectionViewLayout: layout)
        collectionView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        collectionView.backgroundColor = .clear
        collectionView.alwaysBounceVertical = true
        collectionView.delegate = self
        collectionView.dragDelegate = self
        collectionView.dropDelegate = self
        collectionView.dragInteractionEnabled = true
        collectionView.accessibilityIdentifier = "TabOverviewGrid"
        view.addSubview(collectionView)

        let registration = UICollectionView.CellRegistration<TabOverviewCell, Int32> { [weak self] cell, _, id in
            guard let self, let tab = self.tabsByID[id] else { return }
            self.configure(cell, with: tab)
        }
        dataSource = UICollectionViewDiffableDataSource(collectionView: collectionView) { collectionView, indexPath, id in
            collectionView.dequeueConfiguredReusableCell(using: registration, for: indexPath, item: id)
        }
    }

    private func configure(_ cell: TabOverviewCell, with tab: TabDto) {
        let id = tab.id
        cell.configure(
            title: TabMenus.attributedTitle(for: tab, font: .preferredFont(forTextStyle: .footnote)),
            plainTitle: TabMenus.plainTitle(for: tab),
            symbolName: TabMenus.symbolName(for: tab),
            selected: id == selectedTabID,
            representedID: id
        )
        cell.onClose = { [weak self] in
            self?.actions?.tabActions(closeTabs: [id])
        }
        let style = traitCollection.userInterfaceStyle
        guard let path = tab.path else {
            // An empty tab shows the screen it was left on (Files, Search…).
            if let snapshot = thumbnails.snapshot(forTab: id, style: style) {
                cell.setPreview(snapshot, placeholderSymbol: nil, mode: .snapshot)
            } else {
                cell.setPreview(nil, placeholderSymbol: TabMenus.symbolName(for: tab))
            }
            return
        }
        if let snapshot = thumbnails.snapshot(forPath: path, style: style) {
            cell.setPreview(snapshot, placeholderSymbol: nil, mode: .snapshot)
            return
        }
        cell.setPreview(nil, placeholderSymbol: TabMenus.symbolName(for: tab))
        let size = CGSize(width: 240, height: 320)
        thumbnails.fallbackThumbnail(
            forPath: path,
            size: size,
            scale: traitCollection.displayScale,
            style: style,
            bookmarkManager: store.bookmarkManager
        ) { [weak cell] image in
            guard let cell, cell.representedID == id, let image else { return }
            let mode: TabOverviewCell.PreviewMode = (tab.kind == .image || tab.kind == .video) ? .fill : .fit
            cell.setPreview(image, placeholderSymbol: nil, mode: mode)
        }
    }

    private func reconfigureAll() {
        var snapshot = dataSource.snapshot()
        snapshot.reconfigureItems(snapshot.itemIdentifiers)
        dataSource.apply(snapshot, animatingDifferences: false)
    }

    private func configureEmptyView() {
        var configuration = UIContentUnavailableConfiguration.empty()
        configuration.image = UIImage(systemName: "square.on.square")
        configuration.text = "No Tabs"
        configuration.secondaryText = "Open a file in a new tab, or find one with Open Quickly."
        emptyView.configuration = configuration
        emptyView.frame = view.bounds
        emptyView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(emptyView)
    }

    private func configureToolbar() {
        let newTab = UIBarButtonItem(
            image: UIImage(systemName: "plus"),
            primaryAction: UIAction(title: "New Tab") { [weak self] _ in
                self?.actions?.tabActionsNewTab()
            }
        )
        newTab.accessibilityLabel = "New Tab"

        // On iOS 26 the toolbar already draws a glass capsule around the item,
        // so the button itself stays plain; earlier versions need its own fill.
        var quickConfiguration: UIButton.Configuration
        if #available(iOS 26.0, *) {
            quickConfiguration = .plain()
            quickConfiguration.baseForegroundColor = .label
        } else {
            quickConfiguration = .gray()
            quickConfiguration.cornerStyle = .capsule
        }
        quickConfiguration.title = "Open Quickly"
        quickConfiguration.image = UIImage(systemName: "magnifyingglass")
        quickConfiguration.imagePadding = 6
        let quickButton = UIButton(configuration: quickConfiguration, primaryAction: UIAction { [weak self] _ in
            self?.actions?.tabActionsOpenQuickly()
        })
        quickButton.accessibilityIdentifier = "TabOverviewOpenQuickly"
        let openQuickly = UIBarButtonItem(customView: quickButton)

        let done = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in
            self?.onDone?()
        })

        toolbarItems = [
            newTab,
            UIBarButtonItem(systemItem: .flexibleSpace),
            openQuickly,
            UIBarButtonItem(systemItem: .flexibleSpace),
            done,
        ]

        navigationItem.rightBarButtonItem = UIBarButtonItem(
            image: UIImage(systemName: "ellipsis.circle"),
            menu: UIMenu(children: [
                UIDeferredMenuElement.uncached { [weak self] completion in
                    guard let self else { return completion([]) }
                    completion(TabMenus.closeManyActions(
                        keepingTab: self.selectedTabID == 0 ? nil : self.selectedTabID,
                        tabCount: self.orderedIDs.count,
                        delegate: self.actions
                    ))
                },
            ])
        )
        navigationItem.rightBarButtonItem?.accessibilityLabel = "Tab Options"
    }

    /// Scrolls tab `id`'s card onto the screen, unless it's already fully there.
    private func revealTab(_ id: Int32) -> IndexPath? {
        guard let index = orderedIDs.firstIndex(of: id) else { return nil }
        let indexPath = IndexPath(item: index, section: 0)
        collectionView.layoutIfNeeded()
        let visible = collectionView.bounds.inset(by: collectionView.adjustedContentInset)
        if let frame = collectionView.layoutAttributesForItem(at: indexPath)?.frame, !visible.contains(frame) {
            collectionView.scrollToItem(at: indexPath, at: .centeredVertically, animated: false)
            collectionView.layoutIfNeeded()
        }
        return indexPath
    }

    // MARK: - Open and Close Animation

    /// Tab `id`'s card, scrolled into view, for the open and close zoom
    /// (`TabOverviewTransition`).
    func zoomCell(forTab id: Int32) -> TabOverviewCell? {
        loadViewIfNeeded()
        view.layoutIfNeeded()
        guard let indexPath = revealTab(id),
              let cell = collectionView.cellForItem(at: indexPath) as? TabOverviewCell
        else {
            return nil
        }
        cell.layoutIfNeeded()
        return cell
    }

    /// The cards, faded in and out around the zooming one.
    var gridView: UIView {
        loadViewIfNeeded()
        return collectionView
    }
}

// MARK: - UICollectionViewDelegate

extension TabOverviewViewController: UICollectionViewDelegate {
    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: false)
        guard let id = dataSource.itemIdentifier(for: indexPath) else { return }
        actions?.tabActions(selectTab: id)
    }

    func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
        point: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard let indexPath = indexPaths.first, let id = dataSource.itemIdentifier(for: indexPath) else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            guard let self else { return nil }
            return TabMenus.menu(
                forTab: id,
                tabCount: self.orderedIDs.count,
                hasFile: self.tabsByID[id]?.path != nil,
                delegate: self.actions
            )
        }
    }
}

// MARK: - Reordering

extension TabOverviewViewController: UICollectionViewDragDelegate, UICollectionViewDropDelegate {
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
        actions?.tabActions(moveTabFrom: source.item, to: target)
    }
}

// MARK: - Cell

/// A tab card: the preview with a close button, and the file name below.
/// Swiping the card sideways closes the tab.
final class TabOverviewCell: UICollectionViewCell {
    static let titleHeight: CGFloat = 30

    var onClose: (() -> Void)?
    private(set) var representedID: Int32 = 0

    /// Holds the card and its title; moves with the finger when swiping to close.
    private let swipeView = UIView()
    private let card = UIView()
    private let previewView = TabPreviewView()
    private let placeholderView = UIImageView()
    private let iconView = UIImageView()
    private let titleLabel = UILabel()
    private let closeButton = UIButton(type: .system)
    private var swipeStartCenter: CGPoint = .zero

    /// The card itself (preview and close button), without the title below.
    var cardView: UIView {
        card
    }

    /// Images of the card for the zoom animation: as shown, and its preview
    /// alone (no border or close button), sharp enough to fill the screen.
    func zoomImages() -> (card: UIImage, content: UIImage) {
        card.layoutIfNeeded()
        let displayScale = max(1, traitCollection.displayScale)
        let screenWidth = window?.bounds.width ?? card.bounds.width
        let format = UIGraphicsImageRendererFormat(for: traitCollection)
        let shown = UIGraphicsImageRenderer(bounds: card.bounds, format: format).image { context in
            card.layer.render(in: context.cgContext)
        }

        // About the resolution of the snapshot the preview was made from.
        format.scale = max(displayScale, 2 * screenWidth / max(1, card.bounds.width))
        let borderWidth = card.layer.borderWidth
        card.layer.borderWidth = 0
        closeButton.isHidden = true
        let content = UIGraphicsImageRenderer(bounds: card.bounds, format: format).image { context in
            card.layer.render(in: context.cgContext)
        }
        closeButton.isHidden = false
        card.layer.borderWidth = borderWidth
        return (shown, content)
    }

    override init(frame: CGRect) {
        super.init(frame: frame)

        swipeView.frame = contentView.bounds
        swipeView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        contentView.addSubview(swipeView)

        card.translatesAutoresizingMaskIntoConstraints = false
        card.backgroundColor = .systemBackground
        card.layer.cornerRadius = 16
        card.layer.cornerCurve = .continuous
        card.layer.masksToBounds = true
        card.layer.borderColor = UIColor.separator.cgColor
        card.layer.borderWidth = 1
        swipeView.addSubview(card)

        previewView.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(previewView)

        placeholderView.translatesAutoresizingMaskIntoConstraints = false
        placeholderView.contentMode = .scaleAspectFit
        placeholderView.tintColor = .tertiaryLabel
        placeholderView.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 34, weight: .light)
        card.addSubview(placeholderView)

        var closeConfiguration = UIButton.Configuration.filled()
        closeConfiguration.image = UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .bold))
        closeConfiguration.cornerStyle = .capsule
        closeConfiguration.baseBackgroundColor = UIColor.systemGray.withAlphaComponent(0.75)
        closeConfiguration.baseForegroundColor = .white
        closeConfiguration.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 6, bottom: 6, trailing: 6)
        closeButton.configuration = closeConfiguration
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        closeButton.accessibilityLabel = "Close Tab"
        closeButton.addAction(UIAction { [weak self] _ in self?.onClose?() }, for: .primaryActionTriggered)
        card.addSubview(closeButton)

        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.contentMode = .scaleAspectFit
        iconView.tintColor = .secondaryLabel
        iconView.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 12)
        iconView.setContentHuggingPriority(.required, for: .horizontal)

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.lineBreakMode = .byTruncatingMiddle
        titleLabel.adjustsFontForContentSizeCategory = true

        let titleRow = UIStackView(arrangedSubviews: [iconView, titleLabel])
        titleRow.translatesAutoresizingMaskIntoConstraints = false
        titleRow.axis = .horizontal
        titleRow.spacing = 5
        titleRow.alignment = .center
        swipeView.addSubview(titleRow)

        NSLayoutConstraint.activate([
            card.topAnchor.constraint(equalTo: swipeView.topAnchor),
            card.leadingAnchor.constraint(equalTo: swipeView.leadingAnchor),
            card.trailingAnchor.constraint(equalTo: swipeView.trailingAnchor),
            card.bottomAnchor.constraint(equalTo: swipeView.bottomAnchor, constant: -Self.titleHeight),

            previewView.topAnchor.constraint(equalTo: card.topAnchor),
            previewView.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            previewView.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            previewView.bottomAnchor.constraint(equalTo: card.bottomAnchor),

            placeholderView.centerXAnchor.constraint(equalTo: card.centerXAnchor),
            placeholderView.centerYAnchor.constraint(equalTo: card.centerYAnchor),

            closeButton.topAnchor.constraint(equalTo: card.topAnchor, constant: 8),
            closeButton.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -8),

            titleRow.topAnchor.constraint(equalTo: card.bottomAnchor, constant: 8),
            titleRow.centerXAnchor.constraint(equalTo: swipeView.centerXAnchor),
            titleRow.leadingAnchor.constraint(greaterThanOrEqualTo: swipeView.leadingAnchor, constant: 4),
            titleRow.trailingAnchor.constraint(lessThanOrEqualTo: swipeView.trailingAnchor, constant: -4),
        ])

        let swipe = UIPanGestureRecognizer(target: self, action: #selector(handleSwipe(_:)))
        swipe.delegate = self
        contentView.addGestureRecognizer(swipe)

        isAccessibilityElement = true
        accessibilityCustomActions = [
            UIAccessibilityCustomAction(name: "Close Tab") { [weak self] _ in
                self?.onClose?()
                return true
            },
        ]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        swipeView.transform = .identity
        swipeView.alpha = 1
        card.alpha = 1
        previewView.setImage(nil, mode: .snapshot)
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        updateBorder(selected: accessibilityTraits.contains(.selected))
    }

    func configure(
        title: NSAttributedString,
        plainTitle: String,
        symbolName: String,
        selected: Bool,
        representedID: Int32
    ) {
        self.representedID = representedID
        titleLabel.attributedText = title
        iconView.image = UIImage(systemName: symbolName)
        accessibilityLabel = plainTitle
        accessibilityTraits = selected ? [.button, .selected] : .button
        updateBorder(selected: selected)
    }

    enum PreviewMode {
        /// A snapshot of the document: fills the card, top-aligned like a page.
        case snapshot
        /// A file thumbnail that fills the card (images, videos).
        case fill
        /// A file thumbnail shown whole (text pages, document icons).
        case fit
    }


    func setPreview(_ image: UIImage?, placeholderSymbol: String?, mode: PreviewMode = .snapshot) {
        previewView.setImage(image, mode: mode)
        previewView.backgroundColor = mode == .fit && image != nil ? .secondarySystemBackground : .clear
        placeholderView.image = placeholderSymbol.map { UIImage(systemName: $0) } ?? nil
        placeholderView.isHidden = image != nil
    }

    private func updateBorder(selected: Bool) {
        card.layer.borderColor = (selected ? UIColor.tintColor : UIColor.separator).resolvedColor(with: traitCollection).cgColor
        card.layer.borderWidth = selected ? 3 : 1
    }

    /// Moves the card sideways with the finger, fading it as it goes.
    func setSwipeOffset(_ offset: CGFloat) {
        swipeView.transform = CGAffineTransform(translationX: offset, y: 0)
        swipeView.alpha = max(0.2, 1 - abs(offset) / max(1, bounds.width * 1.5))
    }

    @objc private func handleSwipe(_ gesture: UIPanGestureRecognizer) {
        let translation = gesture.translation(in: self)
        switch gesture.state {
        case .changed:
            setSwipeOffset(translation.x)
        case .ended, .cancelled:
            let velocity = gesture.velocity(in: self).x
            let shouldClose = gesture.state == .ended
                && (abs(translation.x) > bounds.width * 0.5 || abs(velocity) > 900)
            if shouldClose {
                let direction: CGFloat = (translation.x + velocity * 0.1) < 0 ? -1 : 1
                UIView.animate(withDuration: 0.18, animations: {
                    self.swipeView.transform = CGAffineTransform(translationX: direction * self.bounds.width * 1.5, y: 0)
                    self.swipeView.alpha = 0
                }, completion: { _ in
                    self.onClose?()
                })
            } else {
                UIView.animate(withDuration: 0.25, delay: 0, usingSpringWithDamping: 0.8, initialSpringVelocity: 0) {
                    self.swipeView.transform = .identity
                    self.swipeView.alpha = 1
                }
            }
        default:
            break
        }
    }
}

extension TabOverviewCell: UIGestureRecognizerDelegate {
    /// Only clearly sideways drags close a tab; vertical drags scroll the grid.
    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return true }
        let velocity = pan.velocity(in: self)
        return abs(velocity.x) > abs(velocity.y) * 1.5
    }
}

/// A tab card's preview. Lays its image out itself whenever its size changes,
/// so the image is never stretched: a snapshot fills the card from the top
/// (its first lines, cut off below), `.fill` fills it centered, `.fit` shows
/// the whole image.
final class TabPreviewView: UIView {
    private let imageView = UIImageView()
    private var mode: TabOverviewCell.PreviewMode = .snapshot

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        imageView.contentMode = .scaleToFill
        addSubview(imageView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Where the image sits, in this view's coordinates (for tests).
    var imageFrame: CGRect {
        imageView.frame
    }

    func setImage(_ image: UIImage?, mode: TabOverviewCell.PreviewMode) {
        imageView.image = image
        self.mode = mode
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let size = imageView.image?.size, size.width > 0, size.height > 0,
              bounds.width > 0, bounds.height > 0
        else {
            imageView.frame = bounds
            return
        }
        let scale = mode == .fit
            ? min(bounds.width / size.width, bounds.height / size.height)
            : max(bounds.width / size.width, bounds.height / size.height)
        let fitted = CGSize(width: size.width * scale, height: size.height * scale)
        let y = mode == .snapshot ? 0 : (bounds.height - fitted.height) / 2
        imageView.frame = CGRect(
            x: (bounds.width - fitted.width) / 2,
            y: y,
            width: fitted.width,
            height: fitted.height
        )
    }
}
