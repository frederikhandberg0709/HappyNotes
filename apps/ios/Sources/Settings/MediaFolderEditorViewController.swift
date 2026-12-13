import UIKit

/// Sub-screen for editing `GeneralSettingsDto.mediaFolderPath`, validated live by
/// Rust's `validate_media_folder_path` and optionally chosen from folders inside
/// the active Space via `resolve_chosen_media_folder`.
final class MediaFolderEditorViewController: UIViewController {
    private enum Section: Int, CaseIterable {
        case pathField
        case actions
    }

    private enum ActionRow: Equatable {
        case chooseInSpace
        case resetToDefault
    }

    private let store: NotesStore
    private let defaults: SettingsConstantsDto
    private let tableView = UITableView(frame: .zero, style: .insetGrouped)
    private let pathTextField = UITextField()
    private var settingsObserver: NSObjectProtocol?

    private var currentMode: MediaFolderModeDto
    private var persistedPath: String
    private(set) var validationError: String?

    init(store: NotesStore) {
        self.store = store
        self.defaults = store.settingsDefaults
        let general = store.settings().general
        self.currentMode = general.mediaFolderMode
        self.persistedPath = general.mediaFolderPath
        super.init(nibName: nil, bundle: nil)
        title = "Media Folder"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    deinit {
        if let settingsObserver {
            store.notificationCenter.removeObserver(settingsObserver)
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        navigationItem.largeTitleDisplayMode = .never

        configureTextField()
        configureTableView()
        registerObservers()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        commitField()
    }

    private func configureTextField() {
        pathTextField.translatesAutoresizingMaskIntoConstraints = false
        pathTextField.font = .preferredFont(forTextStyle: .body)
        pathTextField.adjustsFontForContentSizeCategory = true
        pathTextField.placeholder = defaults.defaultMediaFolderPath
        pathTextField.text = persistedPath
        pathTextField.clearButtonMode = .whileEditing
        pathTextField.autocapitalizationType = .none
        pathTextField.autocorrectionType = .no
        pathTextField.spellCheckingType = .no
        pathTextField.returnKeyType = .done
        pathTextField.accessibilityLabel = "Media folder path"
        pathTextField.delegate = self
        pathTextField.addTarget(self, action: #selector(handleTextChanged), for: .editingChanged)
    }

    private func configureTableView() {
        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.backgroundColor = .systemGroupedBackground
        tableView.alwaysBounceVertical = true
        tableView.keyboardDismissMode = .interactive
        tableView.cellLayoutMarginsFollowReadableWidth = true
        tableView.dataSource = self
        tableView.delegate = self
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "FieldCell")
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "ActionCell")
        view.addSubview(tableView)

        NSLayoutConstraint.activate([
            tableView.topAnchor.constraint(equalTo: view.topAnchor),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }

    private func registerObservers() {
        settingsObserver = store.notificationCenter.addObserver(
            forName: NotesStore.settingsDidChangeNotification,
            object: store,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let general = self.store.settings().general
                self.currentMode = general.mediaFolderMode
                self.persistedPath = general.mediaFolderPath
                if !self.pathTextField.isFirstResponder {
                    self.pathTextField.text = self.persistedPath
                }
                self.reloadActionsAndFooter()
            }
        }
    }

    private var actionRows: [ActionRow] {
        var rows: [ActionRow] = []
        if currentMode == .spaceSubfolder, store.activeWorkspace() != nil {
            rows.append(.chooseInSpace)
        }
        rows.append(.resetToDefault)
        return rows
    }

    private var canResetToDefault: Bool {
        persistedPath != defaults.defaultMediaFolderPath
            || (pathTextField.text ?? "") != defaults.defaultMediaFolderPath
            || validationError != nil
    }

    // MARK: - Validation & Persistence

    @objc private func handleTextChanged() {
        applyEditedText(pathTextField.text ?? "")
    }

    /// Validates `raw` using Rust's `validate_media_folder_path` and saves valid paths live.
    func applyEditedText(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            validationError = nil
            reloadActionsAndFooter()
            return
        }
        do {
            let result = try store.validateMediaFolder(raw)
            validationError = nil
            let saved = try store.mutateSettings { $0.general.mediaFolderPath = result.normalized }
            persistedPath = saved.general.mediaFolderPath
        } catch {
            validationError = error.localizedDescription
        }
        reloadActionsAndFooter()
    }

    /// Commits the field on Done / resign / dismissal (empty restores default `"Media"`).
    func commitField() {
        let raw = pathTextField.text ?? ""
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            validationError = nil
            if let saved = try? store.mutateSettings({ $0.general.mediaFolderPath = defaults.defaultMediaFolderPath }) {
                persistedPath = saved.general.mediaFolderPath
            }
            pathTextField.text = persistedPath
            reloadActionsAndFooter()
            return
        }
        do {
            let result = try store.validateMediaFolder(raw)
            validationError = nil
            let saved = try store.mutateSettings { $0.general.mediaFolderPath = result.normalized }
            persistedPath = saved.general.mediaFolderPath
            pathTextField.text = persistedPath
        } catch {
            validationError = error.localizedDescription
        }
        reloadActionsAndFooter()
    }

    func resetToDefault() {
        validationError = nil
        if let saved = try? store.mutateSettings({ $0.general.mediaFolderPath = defaults.defaultMediaFolderPath }) {
            persistedPath = saved.general.mediaFolderPath
        }
        pathTextField.text = persistedPath
        pathTextField.resignFirstResponder()
        reloadActionsAndFooter()
    }

    /// Applies an existing folder chosen inside `spaceRoot` via Rust's `resolve_chosen_media_folder`.
    func applyChosenFolder(at chosenPath: String, inSpace spaceRoot: String) {
        do {
            let resolved = try store.resolveMediaFolder(inSpace: spaceRoot, chosenDir: chosenPath)
            validationError = nil
            if resolved.isSpaceRoot {
                let saved = try store.mutateSettings { $0.general.mediaFolderMode = .spaceRoot }
                currentMode = saved.general.mediaFolderMode
                navigationController?.popViewController(animated: true)
            } else {
                let saved = try store.mutateSettings {
                    $0.general.mediaFolderMode = .spaceSubfolder
                    $0.general.mediaFolderPath = resolved.relativePath
                }
                currentMode = saved.general.mediaFolderMode
                persistedPath = saved.general.mediaFolderPath
                pathTextField.text = persistedPath
                reloadActionsAndFooter()
            }
        } catch {
            validationError = error.localizedDescription
            reloadActionsAndFooter()
        }
    }

    private func presentSpaceFolderPicker() {
        guard let spaceRoot = store.activeWorkspace() else { return }
        let normalized = BookmarkManager.normalizePath(spaceRoot)
        let spaceName = store.spaces().first(where: { BookmarkManager.normalizePath($0.path) == normalized })?.name
            ?? URL(fileURLWithPath: spaceRoot).lastPathComponent

        let picker = MediaSpaceFolderPickerViewController(
            store: store,
            spaceRootPath: spaceRoot,
            spaceName: spaceName,
            currentRelativePath: persistedPath
        ) { [weak self] chosenPath in
            self?.applyChosenFolder(at: chosenPath, inSpace: spaceRoot)
        }
        let navigation = UINavigationController(rootViewController: picker)
        navigation.modalPresentationStyle = .pageSheet
        present(navigation, animated: true)
    }

    private func reloadActionsAndFooter() {
        guard isViewLoaded else { return }
        guard tableView.window != nil else {
            tableView.reloadData()
            return
        }
        UIView.performWithoutAnimation {
            tableView.reloadSections(IndexSet(integer: Section.actions.rawValue), with: .none)
            // Update the path section's footer without losing first responder in pathTextField.
            tableView.beginUpdates()
            if let footer = tableView.footerView(forSection: Section.pathField.rawValue) {
                configurePathFooter(footer)
            }
            tableView.endUpdates()
        }
    }

    private var pathFooterText: String {
        if let validationError, !validationError.isEmpty {
            return validationError
        }
        if currentMode == .spaceSubfolder {
            return "Folder inside your Space (for example, Media or Assets/Images). Created automatically when needed."
        }
        return "Subfolder created next to the current note or canvas (for example, Media or Assets)."
    }

    private func configurePathFooter(_ footer: UITableViewHeaderFooterView) {
        var config = footer.defaultContentConfiguration()
        config.text = pathFooterText
        config.textProperties.color = validationError != nil ? .systemRed : .secondaryLabel
        footer.contentConfiguration = config
    }

    // MARK: - Testing Hooks

    var textFieldForTesting: UITextField { pathTextField }
}

extension MediaFolderEditorViewController: UITextFieldDelegate {
    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        commitField()
        textField.resignFirstResponder()
        return true
    }

    func textFieldDidEndEditing(_ textField: UITextField) {
        commitField()
    }
}

extension MediaFolderEditorViewController: UITableViewDataSource {
    func numberOfSections(in tableView: UITableView) -> Int {
        Section.allCases.count
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch Section(rawValue: section)! {
        case .pathField: return 1
        case .actions: return actionRows.count
        }
    }

    func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        guard Section(rawValue: section) == .pathField else { return nil }
        return pathFooterText
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        switch Section(rawValue: indexPath.section)! {
        case .pathField:
            let cell = tableView.dequeueReusableCell(withIdentifier: "FieldCell", for: indexPath)
            cell.selectionStyle = .none
            if pathTextField.superview !== cell.contentView {
                cell.contentView.addSubview(pathTextField)
                NSLayoutConstraint.activate([
                    pathTextField.topAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.topAnchor, constant: 2),
                    pathTextField.bottomAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.bottomAnchor, constant: -2),
                    pathTextField.leadingAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.leadingAnchor),
                    pathTextField.trailingAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.trailingAnchor),
                    cell.contentView.heightAnchor.constraint(greaterThanOrEqualToConstant: 46),
                ])
            }
            return cell

        case .actions:
            let cell = tableView.dequeueReusableCell(withIdentifier: "ActionCell", for: indexPath)
            var content = cell.defaultContentConfiguration()
            switch actionRows[indexPath.row] {
            case .chooseInSpace:
                content.text = "Choose Folder in Space…"
                content.textProperties.color = view.tintColor
                content.image = UIImage(systemName: "folder")
                content.imageProperties.tintColor = view.tintColor
                cell.selectionStyle = .default
            case .resetToDefault:
                content.text = "Reset to Default (\(defaults.defaultMediaFolderPath))"
                content.textProperties.color = canResetToDefault ? view.tintColor : .tertiaryLabel
                cell.selectionStyle = canResetToDefault ? .default : .none
            }
            cell.contentConfiguration = content
            return cell
        }
    }
}

extension MediaFolderEditorViewController: UITableViewDelegate {
    func tableView(_ tableView: UITableView, willDisplayFooterView view: UIView, forSection section: Int) {
        guard Section(rawValue: section) == .pathField,
              let footer = view as? UITableViewHeaderFooterView
        else {
            return
        }
        configurePathFooter(footer)
    }

    func tableView(_ tableView: UITableView, shouldHighlightRowAt indexPath: IndexPath) -> Bool {
        guard Section(rawValue: indexPath.section) == .actions else { return false }
        switch actionRows[indexPath.row] {
        case .chooseInSpace: return true
        case .resetToDefault: return canResetToDefault
        }
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard Section(rawValue: indexPath.section) == .actions else { return }
        switch actionRows[indexPath.row] {
        case .chooseInSpace:
            pathTextField.resignFirstResponder()
            presentSpaceFolderPicker()
        case .resetToDefault:
            guard canResetToDefault else { return }
            resetToDefault()
        }
    }
}

// MARK: - Space Folder Picker Sheet

/// Sheet listing the active Space's root and subfolders so the user can pick an
/// existing folder as the media destination without leaving the app.
private final class MediaSpaceFolderPickerViewController: UIViewController {
    private struct FolderItem: Hashable {
        let name: String
        let path: String
        let relativePath: String
        let depth: Int
    }

    private let store: NotesStore
    private let spaceRootPath: String
    private let spaceName: String
    private let currentRelativePath: String
    private let onSelectFolder: (String) -> Void

    private var collectionView: UICollectionView!
    private var dataSource: UICollectionViewDiffableDataSource<Int, FolderItem>!

    init(
        store: NotesStore,
        spaceRootPath: String,
        spaceName: String,
        currentRelativePath: String,
        onSelectFolder: @escaping (String) -> Void
    ) {
        self.store = store
        self.spaceRootPath = spaceRootPath
        self.spaceName = spaceName
        self.currentRelativePath = currentRelativePath
        self.onSelectFolder = onSelectFolder
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Choose Media Folder"
        view.backgroundColor = .systemGroupedBackground

        navigationItem.leftBarButtonItem = UIBarButtonItem(
            systemItem: .cancel,
            primaryAction: UIAction { [weak self] _ in
                self?.dismiss(animated: true)
            }
        )

        let config = UICollectionLayoutListConfiguration(appearance: .insetGrouped)
        let layout = UICollectionViewCompositionalLayout.list(using: config)
        collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        collectionView.alwaysBounceVertical = true
        collectionView.delegate = self
        view.addSubview(collectionView)

        NSLayoutConstraint.activate([
            collectionView.topAnchor.constraint(equalTo: view.topAnchor),
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        let currentRelative = currentRelativePath
        let registration = UICollectionView.CellRegistration<UICollectionViewListCell, FolderItem> { cell, _, item in
            var content = cell.defaultContentConfiguration()
            content.text = item.name
            content.image = UIImage(systemName: item.depth == 0 ? "tray.full.fill" : "folder.fill")
            content.imageProperties.tintColor = .tintColor
            if item.depth == 0 {
                content.secondaryText = "Space folder"
                content.secondaryTextProperties.color = .secondaryLabel
            }
            cell.contentConfiguration = content
            cell.indentationLevel = item.depth
            cell.indentationWidth = 18
            cell.accessories = (!item.relativePath.isEmpty && item.relativePath == currentRelative)
                ? [.checkmark()]
                : []
        }

        dataSource = UICollectionViewDiffableDataSource<Int, FolderItem>(
            collectionView: collectionView
        ) { collectionView, indexPath, item in
            collectionView.dequeueConfiguredReusableCell(using: registration, for: indexPath, item: item)
        }

        loadFolders()
    }

    private func loadFolders() {
        Task { [weak self] in
            guard let self else { return }
            var items: [FolderItem] = [
                FolderItem(name: spaceName, path: spaceRootPath, relativePath: "", depth: 0),
            ]
            await collectSubfolders(in: spaceRootPath, prefix: "", depth: 1, into: &items)
            var snapshot = NSDiffableDataSourceSnapshot<Int, FolderItem>()
            snapshot.appendSections([0])
            snapshot.appendItems(items, toSection: 0)
            await dataSource.apply(snapshot, animatingDifferences: false)
        }
    }

    private func collectSubfolders(
        in folderPath: String,
        prefix: String,
        depth: Int,
        into results: inout [FolderItem]
    ) async {
        guard depth <= 8 else { return }
        guard let entries = try? await store.listDirectory(folder: folderPath) else { return }
        for entry in entries where entry.isDir {
            let relative = prefix.isEmpty ? entry.name : "\(prefix)/\(entry.name)"
            results.append(FolderItem(name: entry.name, path: entry.path, relativePath: relative, depth: depth))
            await collectSubfolders(in: entry.path, prefix: relative, depth: depth + 1, into: &results)
        }
    }
}

extension MediaSpaceFolderPickerViewController: UICollectionViewDelegate {
    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: true)
        guard let item = dataSource.itemIdentifier(for: indexPath) else { return }
        dismiss(animated: true) { [onSelectFolder] in
            onSelectFolder(item.path)
        }
    }
}
