import UIKit

/// Root Settings screen for iOS & iPadOS, backed by Rust's `SettingsDto`.
///
/// Only sections that apply on iOS are shown (Appearance, Markdown Editor, Canvas,
/// Media, About); desktop-only window chrome, backdrop, and layout options are hidden.
/// Every change persists immediately through `NotesStore` and applies live across
/// open windows and note editors.
final class SettingsViewController: UIViewController {
    enum SectionID: Int, CaseIterable {
        case appearance
        case markdownEditor
        case canvas
        case media
        case about

        var title: String {
            switch self {
            case .appearance: return "Appearance"
            case .markdownEditor: return "Markdown Editor"
            case .canvas: return "Canvas"
            case .media: return "Media"
            case .about: return "About"
            }
        }

        var footer: String? {
            switch self {
            case .appearance:
                return "Follow your system or choose a light or dark theme and accent color."
            case .markdownEditor:
                return "Font size scales on top of your system text size. Default editing mode chooses how Markdown files open."
            case .canvas:
                return "Grid dots move and zoom with the canvas. Object guidelines show alignment and equal-spacing guides and snap objects while you move or resize them. Corner radius is a percentage of each object's shorter side, so corners look the same at any size."
            case .media:
                return "Choose where dropped, pasted, and imported images and videos are saved."
            case .about:
                return nil
            }
        }
    }

    enum RowID: Equatable {
        case theme
        case accentColor
        case textScale
        case defaultEditingMode
        case mediaAlignment
        case canvasGridDots
        case canvasObjectGuidelines
        case canvasCornerRadius
        case mediaLocation
        case mediaFolder
        case about
    }

    private struct SectionModel {
        let id: SectionID
        let rows: [RowID]
    }

    private let store: NotesStore
    private let defaults: SettingsConstantsDto
    private let presets: [PrimaryColorPresetDto]

    private let tableView = UITableView(frame: .zero, style: .insetGrouped)
    private let searchController = UISearchController(searchResultsController: nil)
    private var settingsObserver: NSObjectProtocol?

    private(set) var currentSettings: SettingsDto
    private var filterQuery = ""
    private var visibleSections: [SectionModel] = []

    init(store: NotesStore) {
        self.store = store
        self.defaults = store.settingsDefaults
        self.presets = store.accentColorPresets
        self.currentSettings = store.settings()
        super.init(nibName: nil, bundle: nil)
        title = "Settings"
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
        navigationItem.largeTitleDisplayMode = .always

        configureSearch()
        configureTableView()
        registerObservers()
        rebuildModel(reloadTable: true)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        refreshFromStore()
    }

    // MARK: - Setup

    private func configureSearch() {
        searchController.obscuresBackgroundDuringPresentation = false
        searchController.searchResultsUpdater = self
        searchController.searchBar.placeholder = "Search Settings"
        searchController.searchBar.autocapitalizationType = .none
        searchController.searchBar.autocorrectionType = .no
        navigationItem.searchController = searchController
        navigationItem.hidesSearchBarWhenScrolling = false
        definesPresentationContext = true
    }

    private func configureTableView() {
        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.backgroundColor = .systemGroupedBackground
        tableView.alwaysBounceVertical = true
        tableView.keyboardDismissMode = .onDrag
        tableView.cellLayoutMarginsFollowReadableWidth = true
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 52
        tableView.dataSource = self
        tableView.delegate = self

        tableView.register(PopupMenuSettingCell.self, forCellReuseIdentifier: PopupMenuSettingCell.reuseID)
        tableView.register(AccentColorSwatchesCell.self, forCellReuseIdentifier: AccentColorSwatchesCell.reuseID)
        tableView.register(TextScaleSliderCell.self, forCellReuseIdentifier: TextScaleSliderCell.reuseID)
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "ValueDisclosureCell")
        tableView.register(SwitchSettingCell.self, forCellReuseIdentifier: SwitchSettingCell.reuseID)
        tableView.register(PercentSliderCell.self, forCellReuseIdentifier: PercentSliderCell.reuseID)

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
                self?.refreshFromStore()
            }
        }
    }

    // MARK: - Data & Filtering

    func refreshFromStore() {
        let latest = store.settings()
        let structuralChange = Self.showsMediaFolderRow(for: latest.general.mediaFolderMode)
            != Self.showsMediaFolderRow(for: currentSettings.general.mediaFolderMode)
        let changed = latest != currentSettings
        currentSettings = latest
        if structuralChange || changed || visibleSections.isEmpty {
            rebuildModel(reloadTable: true)
        }
    }

    static func showsMediaFolderRow(for mode: MediaFolderModeDto) -> Bool {
        mode == .spaceSubfolder || mode == .currentFileSubfolder
    }

    private var searchTerms: [String] {
        filterQuery
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
    }

    private func rebuildModel(reloadTable: Bool) {
        let terms = searchTerms
        var sections: [SectionModel] = []

        for section in SectionID.allCases {
            let candidates = availableRows(in: section)
            let matched = terms.isEmpty
                ? candidates
                : candidates.filter { row in
                    let haystack = searchText(for: row, in: section)
                    return terms.allSatisfy { haystack.contains($0) }
                }
            if !matched.isEmpty {
                sections.append(SectionModel(id: section, rows: matched))
            }
        }

        visibleSections = sections
        updateEmptyState()
        if reloadTable, isViewLoaded {
            tableView.reloadData()
        }
    }

    private func availableRows(in section: SectionID) -> [RowID] {
        switch section {
        case .appearance:
            return [.theme, .accentColor]
        case .markdownEditor:
            return [.textScale, .defaultEditingMode, .mediaAlignment]
        case .canvas:
            return [.canvasGridDots, .canvasObjectGuidelines, .canvasCornerRadius]
        case .media:
            if Self.showsMediaFolderRow(for: currentSettings.general.mediaFolderMode) {
                return [.mediaLocation, .mediaFolder]
            }
            return [.mediaLocation]
        case .about:
            return [.about]
        }
    }

    private func searchText(for row: RowID, in section: SectionID) -> String {
        let extra: String
        switch row {
        case .theme:
            extra = "theme system light dark appearance color scheme"
        case .accentColor:
            let names = presets.map(\.name).joined(separator: " ")
            extra = "accent color primary colour tint gray grey monochrome \(names)"
        case .textScale:
            extra = "font size text scale zoom typography reset default"
        case .defaultEditingMode:
            extra = "default editing mode live preview source mode markdown open"
        case .mediaAlignment:
            extra = "media alignment image video photo picture left center"
        case .canvasGridDots:
            extra = "show grid dots dotted background pattern"
        case .canvasObjectGuidelines:
            extra = "object guidelines smart guides snap snapping align alignment spacing"
        case .canvasCornerRadius:
            extra = "object card corner radius rounded round square border reset default"
        case .mediaLocation:
            extra = "save media to location attachments images videos subfolder space folder current file"
        case .mediaFolder:
            extra = "media folder path attachments images videos subfolder directory choose browse reset default \(currentSettings.general.mediaFolderPath)"
        case .about:
            extra = "about happynotes version core open source info"
        }
        return "\(section.title.lowercased()) \(extra.lowercased())"
    }

    private func updateEmptyState() {
        guard visibleSections.isEmpty else {
            contentUnavailableConfiguration = nil
            return
        }
        var configuration = UIContentUnavailableConfiguration.empty()
        configuration.image = UIImage(systemName: "magnifyingglass")
        configuration.text = "No Matching Settings"
        configuration.secondaryText = "Try a different search term."
        var button = UIButton.Configuration.gray()
        button.title = "Clear Search"
        button.cornerStyle = .capsule
        configuration.button = button
        configuration.buttonProperties.primaryAction = UIAction { [weak self] _ in
            self?.clearSearch()
        }
        contentUnavailableConfiguration = configuration
    }

    private func clearSearch() {
        searchController.searchBar.text = ""
        filterQuery = ""
        rebuildModel(reloadTable: true)
    }

    // MARK: - Settings Mutations

    func updateTheme(_ theme: ThemeModeDto) {
        mutate { $0.appearance.theme = theme }
    }

    func updatePrimaryColor(_ hex: String) {
        mutate { $0.appearance.primaryColor = hex }
    }

    func updateTextScale(_ scale: Double, reloadTable: Bool = false) {
        do {
            let saved = try store.mutateSettings { $0.markdownEditor.textScale = scale }
            currentSettings = saved
            if reloadTable {
                tableView.reloadData()
            }
        } catch {
            presentSaveError(error)
        }
    }

    func updateDefaultSourceMode(_ sourceMode: Bool) {
        mutate { $0.markdownEditor.defaultSourceMode = sourceMode }
    }

    func updateMediaAlignment(_ alignment: MediaAlignmentDto) {
        mutate { $0.markdownEditor.mediaAlignment = alignment }
    }

    func updateCanvasGridDots(_ shown: Bool) {
        mutateWithoutReload { $0.appearance.canvasGridDots = shown }
    }

    func updateCanvasObjectGuidelines(_ shown: Bool) {
        mutateWithoutReload { $0.appearance.canvasObjectGuidelines = shown }
    }

    func updateCanvasCornerRadius(_ percent: Int32) {
        mutateWithoutReload { $0.appearance.canvasCornerRadius = percent }
    }

    /// For switches and sliders, which show their new value themselves: skips the table
    /// reload so the control keeps its own animation or drag.
    private func mutateWithoutReload(_ transform: (inout SettingsDto) -> Void) {
        do {
            currentSettings = try store.mutateSettings(transform)
        } catch {
            presentSaveError(error)
            rebuildModel(reloadTable: true)
        }
    }

    private func mutate(_ transform: (inout SettingsDto) -> Void) {
        do {
            currentSettings = try store.mutateSettings(transform)
            rebuildModel(reloadTable: true)
        } catch {
            presentSaveError(error)
        }
    }

    private func presentSaveError(_ error: Error) {
        let alert = UIAlertController(
            title: "Could Not Save Settings",
            message: error.localizedDescription,
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }

    // MARK: - Display Labels

    static func themeLabel(for theme: ThemeModeDto) -> String {
        switch theme {
        case .system: return "System"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }

    static func mediaAlignmentLabel(for alignment: MediaAlignmentDto) -> String {
        switch alignment {
        case .left: return "Left"
        case .center: return "Center"
        }
    }

    static func mediaFolderModeLabel(for mode: MediaFolderModeDto) -> String {
        switch mode {
        case .spaceSubfolder: return "Subfolder in Space"
        case .spaceRoot: return "Space folder"
        case .currentFileFolder: return "Same folder as current file"
        case .currentFileSubfolder: return "Subfolder in current file's folder"
        }
    }

    static func shortAppVersion(bundle: Bundle = .main) -> String {
        (bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "0.1.0"
    }

    // MARK: - Testing Hooks

    var visibleRowIDsForTesting: [RowID] {
        visibleSections.flatMap(\.rows)
    }

    var emptyStateTextForTesting: String? {
        (contentUnavailableConfiguration as? UIContentUnavailableConfiguration)?.text
    }

    func setSearchQueryForTesting(_ query: String) {
        filterQuery = query
        rebuildModel(reloadTable: true)
    }

    func indexPathForTesting(row: RowID) -> IndexPath? {
        for (sectionIndex, section) in visibleSections.enumerated() {
            if let rowIndex = section.rows.firstIndex(of: row) {
                return IndexPath(row: rowIndex, section: sectionIndex)
            }
        }
        return nil
    }
}

// MARK: - UITableViewDataSource

extension SettingsViewController: UITableViewDataSource {
    func numberOfSections(in tableView: UITableView) -> Int {
        visibleSections.count
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        visibleSections[section].rows.count
    }

    func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        visibleSections[section].id.title
    }

    func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        // Hide long footers while searching so filtered results stay compact.
        guard searchTerms.isEmpty else { return nil }
        return visibleSections[section].id.footer
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let row = visibleSections[indexPath.section].rows[indexPath.row]
        switch row {
        case .theme:
            let cell = tableView.dequeueReusableCell(withIdentifier: PopupMenuSettingCell.reuseID, for: indexPath) as! PopupMenuSettingCell
            let current = currentSettings.appearance.theme
            let actions: [UIAction] = [ThemeModeDto.system, .light, .dark].map { mode in
                UIAction(
                    title: Self.themeLabel(for: mode),
                    state: mode == current ? .on : .off
                ) { [weak self] _ in
                    self?.updateTheme(mode)
                }
            }
            cell.configure(
                title: "Theme",
                selectedTitle: Self.themeLabel(for: current),
                menu: UIMenu(options: .singleSelection, children: actions)
            )
            return cell

        case .accentColor:
            let cell = tableView.dequeueReusableCell(withIdentifier: AccentColorSwatchesCell.reuseID, for: indexPath) as! AccentColorSwatchesCell
            cell.configure(
                presets: presets,
                selectedHex: currentSettings.appearance.primaryColor
            ) { [weak self] hex in
                self?.updatePrimaryColor(hex)
            }
            return cell

        case .textScale:
            let cell = tableView.dequeueReusableCell(withIdentifier: TextScaleSliderCell.reuseID, for: indexPath) as! TextScaleSliderCell
            cell.configure(
                scale: currentSettings.markdownEditor.textScale,
                defaults: defaults,
                onChange: { [weak self] newScale in
                    self?.updateTextScale(newScale)
                },
                onReset: { [weak self] in
                    guard let self else { return }
                    self.updateTextScale(self.defaults.defaultTextScale, reloadTable: false)
                }
            )
            return cell

        case .defaultEditingMode:
            let cell = tableView.dequeueReusableCell(withIdentifier: PopupMenuSettingCell.reuseID, for: indexPath) as! PopupMenuSettingCell
            let sourceMode = currentSettings.markdownEditor.defaultSourceMode
            let actions = [
                UIAction(title: "Live Preview", state: sourceMode ? .off : .on) { [weak self] _ in
                    self?.updateDefaultSourceMode(false)
                },
                UIAction(title: "Source Mode", state: sourceMode ? .on : .off) { [weak self] _ in
                    self?.updateDefaultSourceMode(true)
                },
            ]
            cell.configure(
                title: "Default Editing Mode",
                selectedTitle: sourceMode ? "Source Mode" : "Live Preview",
                menu: UIMenu(options: .singleSelection, children: actions)
            )
            return cell

        case .mediaAlignment:
            let cell = tableView.dequeueReusableCell(withIdentifier: PopupMenuSettingCell.reuseID, for: indexPath) as! PopupMenuSettingCell
            let current = currentSettings.markdownEditor.mediaAlignment
            let actions: [UIAction] = [MediaAlignmentDto.left, .center].map { alignment in
                UIAction(
                    title: Self.mediaAlignmentLabel(for: alignment),
                    state: alignment == current ? .on : .off
                ) { [weak self] _ in
                    self?.updateMediaAlignment(alignment)
                }
            }
            cell.configure(
                title: "Media Alignment",
                selectedTitle: Self.mediaAlignmentLabel(for: current),
                menu: UIMenu(options: .singleSelection, children: actions)
            )
            return cell

        case .canvasGridDots:
            let cell = tableView.dequeueReusableCell(withIdentifier: SwitchSettingCell.reuseID, for: indexPath) as! SwitchSettingCell
            cell.configure(title: "Show Grid Dots", isOn: currentSettings.appearance.canvasGridDots) { [weak self] isOn in
                self?.updateCanvasGridDots(isOn)
            }
            return cell

        case .canvasObjectGuidelines:
            let cell = tableView.dequeueReusableCell(withIdentifier: SwitchSettingCell.reuseID, for: indexPath) as! SwitchSettingCell
            cell.configure(title: "Object Guidelines", isOn: currentSettings.appearance.canvasObjectGuidelines) { [weak self] isOn in
                self?.updateCanvasObjectGuidelines(isOn)
            }
            return cell

        case .canvasCornerRadius:
            let cell = tableView.dequeueReusableCell(withIdentifier: PercentSliderCell.reuseID, for: indexPath) as! PercentSliderCell
            cell.configure(
                title: "Corner Radius",
                value: Int(currentSettings.appearance.canvasCornerRadius),
                range: Int(defaults.minCanvasCornerRadius)...Int(defaults.maxCanvasCornerRadius),
                defaultValue: Int(defaults.defaultCanvasCornerRadius)
            ) { [weak self] percent in
                self?.updateCanvasCornerRadius(Int32(percent))
            }
            return cell

        case .mediaLocation:
            let cell = tableView.dequeueReusableCell(withIdentifier: "ValueDisclosureCell", for: indexPath)
            var content = cell.defaultContentConfiguration()
            content.text = "Save Media To"
            content.secondaryText = Self.mediaFolderModeLabel(for: currentSettings.general.mediaFolderMode)
            content.secondaryTextProperties.color = .secondaryLabel
            content.secondaryTextProperties.numberOfLines = 1
            content.prefersSideBySideTextAndSecondaryText = true
            cell.contentConfiguration = content
            cell.accessoryType = .disclosureIndicator
            cell.selectionStyle = .default
            return cell

        case .mediaFolder:
            let cell = tableView.dequeueReusableCell(withIdentifier: "ValueDisclosureCell", for: indexPath)
            var content = cell.defaultContentConfiguration()
            content.text = "Media Folder"
            content.secondaryText = currentSettings.general.mediaFolderPath
            content.secondaryTextProperties.color = .secondaryLabel
            content.secondaryTextProperties.numberOfLines = 1
            content.prefersSideBySideTextAndSecondaryText = true
            cell.contentConfiguration = content
            cell.accessoryType = .disclosureIndicator
            cell.selectionStyle = .default
            return cell

        case .about:
            let cell = tableView.dequeueReusableCell(withIdentifier: "ValueDisclosureCell", for: indexPath)
            var content = cell.defaultContentConfiguration()
            content.text = "About HappyNotes"
            content.secondaryText = "v\(Self.shortAppVersion())"
            content.secondaryTextProperties.color = .secondaryLabel
            content.prefersSideBySideTextAndSecondaryText = true
            cell.contentConfiguration = content
            cell.accessoryType = .disclosureIndicator
            cell.selectionStyle = .default
            return cell
        }
    }
}

// MARK: - UITableViewDelegate

extension SettingsViewController: UITableViewDelegate {
    func tableView(_ tableView: UITableView, shouldHighlightRowAt indexPath: IndexPath) -> Bool {
        switch visibleSections[indexPath.section].rows[indexPath.row] {
        case .mediaLocation, .mediaFolder, .about:
            return true
        case .theme, .accentColor, .textScale, .defaultEditingMode, .mediaAlignment,
             .canvasGridDots, .canvasObjectGuidelines, .canvasCornerRadius:
            return false
        }
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch visibleSections[indexPath.section].rows[indexPath.row] {
        case .mediaLocation:
            let picker = MediaLocationPickerViewController(store: store)
            navigationController?.pushViewController(picker, animated: true)
        case .mediaFolder:
            let editor = MediaFolderEditorViewController(store: store)
            navigationController?.pushViewController(editor, animated: true)
        case .about:
            let about = AboutViewController(store: store)
            navigationController?.pushViewController(about, animated: true)
        case .theme, .accentColor, .textScale, .defaultEditingMode, .mediaAlignment,
             .canvasGridDots, .canvasObjectGuidelines, .canvasCornerRadius:
            break
        }
    }
}

// MARK: - UISearchResultsUpdating

extension SettingsViewController: UISearchResultsUpdating {
    func updateSearchResults(for searchController: UISearchController) {
        let query = searchController.searchBar.text ?? ""
        guard query != filterQuery else { return }
        filterQuery = query
        rebuildModel(reloadTable: true)
    }
}

// MARK: - Custom Settings Cells

/// Settings row with a whole-percent slider, a value readout and a Default button.
private final class PercentSliderCell: UITableViewCell {
    static let reuseID = "PercentSliderCell"

    private let titleLabel = UILabel()
    private let valueLabel = UILabel()
    private let resetButton = UIButton(type: .system)
    private let slider = UISlider()

    private var range = 0...100
    private var defaultValue = 0
    private var committedValue = 0
    private var onChange: ((Int) -> Void)?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none

        titleLabel.font = .preferredFont(forTextStyle: .body)
        titleLabel.textColor = .label
        titleLabel.adjustsFontForContentSizeCategory = true

        valueLabel.font = .monospacedDigitSystemFont(ofSize: UIFont.preferredFont(forTextStyle: .subheadline).pointSize, weight: .medium)
        valueLabel.textColor = .secondaryLabel
        valueLabel.textAlignment = .right
        valueLabel.setContentHuggingPriority(.required, for: .horizontal)

        var resetConfig = UIButton.Configuration.tinted()
        resetConfig.title = "Default"
        resetConfig.cornerStyle = .capsule
        resetConfig.buttonSize = .mini
        resetConfig.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 10, bottom: 4, trailing: 10)
        resetButton.configuration = resetConfig
        resetButton.addTarget(self, action: #selector(handleReset), for: .touchUpInside)
        resetButton.setContentHuggingPriority(.required, for: .horizontal)

        let headerRow = UIStackView(arrangedSubviews: [titleLabel, valueLabel, resetButton])
        headerRow.axis = .horizontal
        headerRow.alignment = .center
        headerRow.spacing = 10

        slider.isContinuous = true
        slider.addTarget(self, action: #selector(handleSliderChanged), for: .valueChanged)

        let stack = UIStackView(arrangedSubviews: [headerRow, slider])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.spacing = 10
        contentView.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: contentView.layoutMarginsGuide.topAnchor, constant: 4),
            stack.bottomAnchor.constraint(equalTo: contentView.layoutMarginsGuide.bottomAnchor, constant: -4),
            stack.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func configure(
        title: String,
        value: Int,
        range: ClosedRange<Int>,
        defaultValue: Int,
        onChange: @escaping (Int) -> Void
    ) {
        titleLabel.text = title
        slider.accessibilityLabel = title
        resetButton.accessibilityLabel = "Reset \(title) to Default"
        self.range = range
        self.defaultValue = defaultValue
        self.onChange = onChange
        committedValue = min(max(value, range.lowerBound), range.upperBound)
        slider.minimumValue = Float(range.lowerBound)
        slider.maximumValue = Float(range.upperBound)
        slider.value = Float(committedValue)
        updateReadout(committedValue)
    }

    private func updateReadout(_ value: Int) {
        valueLabel.text = "\(value)%"
        slider.accessibilityValue = "\(value) percent"
        let isModified = value != defaultValue
        resetButton.isEnabled = isModified
        resetButton.alpha = isModified ? 1.0 : 0.45
    }

    private func commit(_ value: Int) {
        updateReadout(value)
        guard value != committedValue else { return }
        committedValue = value
        onChange?(value)
    }

    @objc private func handleSliderChanged() {
        let value = min(max(Int(slider.value.rounded()), range.lowerBound), range.upperBound)
        slider.value = Float(value)
        commit(value)
    }

    @objc private func handleReset() {
        slider.setValue(Float(defaultValue), animated: true)
        commit(defaultValue)
    }
}

/// Settings row with a leading label and a trailing `UISwitch`.
private final class SwitchSettingCell: UITableViewCell {
    static let reuseID = "SwitchSettingCell"

    private let toggle = UISwitch()
    private var onChange: ((Bool) -> Void)?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
        toggle.addTarget(self, action: #selector(handleToggle), for: .valueChanged)
        accessoryView = toggle
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func configure(title: String, isOn: Bool, onChange: @escaping (Bool) -> Void) {
        var content = defaultContentConfiguration()
        content.text = title
        content.textProperties.numberOfLines = 0
        contentConfiguration = content
        toggle.isOn = isOn
        toggle.accessibilityLabel = title
        self.onChange = onChange
    }

    @objc private func handleToggle() {
        onChange?(toggle.isOn)
    }
}

/// Settings row with a leading label and a native iOS pop-up `UIMenu` button.
private final class PopupMenuSettingCell: UITableViewCell {
    static let reuseID = "PopupMenuSettingCell"

    private let titleLabel = UILabel()
    private let menuButton = UIButton(type: .system)

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none

        titleLabel.font = .preferredFont(forTextStyle: .body)
        titleLabel.textColor = .label
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.numberOfLines = 0
        titleLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)

        var buttonConfig = UIButton.Configuration.plain()
        buttonConfig.baseForegroundColor = .secondaryLabel
        buttonConfig.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 8, bottom: 6, trailing: 0)
        buttonConfig.indicator = .popup
        buttonConfig.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var attrs = incoming
            attrs.font = .preferredFont(forTextStyle: .body)
            return attrs
        }
        menuButton.configuration = buttonConfig
        menuButton.showsMenuAsPrimaryAction = true
        menuButton.changesSelectionAsPrimaryAction = true
        menuButton.contentHorizontalAlignment = .trailing
        menuButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        menuButton.setContentHuggingPriority(.required, for: .horizontal)

        let stack = UIStackView(arrangedSubviews: [titleLabel, menuButton])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 12
        contentView.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: contentView.layoutMarginsGuide.topAnchor, constant: 2),
            stack.bottomAnchor.constraint(equalTo: contentView.layoutMarginsGuide.bottomAnchor, constant: -2),
            stack.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor),
            contentView.heightAnchor.constraint(greaterThanOrEqualToConstant: 46),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func configure(title: String, selectedTitle: String, menu: UIMenu) {
        titleLabel.text = title
        menuButton.menu = menu
        var config = menuButton.configuration
        config?.title = selectedTitle
        menuButton.configuration = config
        menuButton.accessibilityLabel = title
        menuButton.accessibilityValue = selectedTitle
    }
}

/// Settings row displaying the canonical accent-color presets as tactile circular swatches.
private final class AccentColorSwatchesCell: UITableViewCell {
    static let reuseID = "AccentColorSwatchesCell"

    private let titleLabel = UILabel()
    private let valueLabel = UILabel()
    private let swatchStrip = WrappingSwatchView()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none

        titleLabel.text = "Accent Color"
        titleLabel.font = .preferredFont(forTextStyle: .body)
        titleLabel.textColor = .label
        titleLabel.adjustsFontForContentSizeCategory = true

        valueLabel.font = .preferredFont(forTextStyle: .body)
        valueLabel.textColor = .secondaryLabel
        valueLabel.adjustsFontForContentSizeCategory = true
        valueLabel.setContentHuggingPriority(.required, for: .horizontal)

        let headerRow = UIStackView(arrangedSubviews: [titleLabel, valueLabel])
        headerRow.axis = .horizontal
        headerRow.alignment = .center
        headerRow.spacing = 8

        let stack = UIStackView(arrangedSubviews: [headerRow, swatchStrip])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.spacing = 12
        contentView.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: contentView.layoutMarginsGuide.topAnchor, constant: 4),
            stack.bottomAnchor.constraint(equalTo: contentView.layoutMarginsGuide.bottomAnchor, constant: -4),
            stack.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func configure(
        presets: [PrimaryColorPresetDto],
        selectedHex: String,
        onSelect: @escaping (String) -> Void
    ) {
        let normalizedSelected = selectedHex.lowercased()
        let activeName = presets.first(where: { $0.hex.lowercased() == normalizedSelected })?.name ?? ""
        valueLabel.text = activeName
        swatchStrip.configure(presets: presets, selectedHex: normalizedSelected, onSelect: onSelect)
    }
}

/// Flow-wrapping row of circular color swatch buttons that adapts cleanly from
/// Slide Over / iPhone SE widths up to full-screen iPad without clipping.
private final class WrappingSwatchView: UIView {
    private var buttons: [SwatchButton] = []
    private let itemSize: CGFloat = 30
    private let itemSpacing: CGFloat = 4
    private let lineSpacing: CGFloat = 8
    private var lastWidth: CGFloat = 0

    func configure(
        presets: [PrimaryColorPresetDto],
        selectedHex: String,
        onSelect: @escaping (String) -> Void
    ) {
        if buttons.count != presets.count {
            for button in buttons { button.removeFromSuperview() }
            buttons = presets.map { _ in
                let button = SwatchButton()
                addSubview(button)
                return button
            }
        }
        for (button, preset) in zip(buttons, presets) {
            let isSelected = preset.hex.lowercased() == selectedHex
            let color = AppAppearance.rawColor(hex: preset.hex) ?? .systemBlue
            button.configure(name: preset.name, color: color, selected: isSelected) {
                onSelect(preset.hex)
            }
        }
        setNeedsLayout()
        invalidateIntrinsicContentSize()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let available = bounds.width
        guard available > 0 else { return }
        if abs(available - lastWidth) > 0.5 {
            lastWidth = available
            invalidateIntrinsicContentSize()
        }

        let perRow = max(1, Int(floor((available + itemSpacing) / (itemSize + itemSpacing))))
        let rowCount = Int(ceil(Double(buttons.count) / Double(perRow)))
        let totalInFullRow = min(buttons.count, perRow)
        let extraSpacing: CGFloat = (rowCount == 1 && totalInFullRow > 1)
            ? min(16, max(itemSpacing, (available - CGFloat(totalInFullRow) * itemSize) / CGFloat(totalInFullRow - 1)))
            : itemSpacing

        for (index, button) in buttons.enumerated() {
            let row = index / perRow
            let col = index % perRow
            let x = CGFloat(col) * (itemSize + extraSpacing)
            let y = CGFloat(row) * (itemSize + lineSpacing)
            button.frame = CGRect(x: x, y: y, width: itemSize, height: itemSize)
        }
    }

    override var intrinsicContentSize: CGSize {
        let width = lastWidth > 0 ? lastWidth : 310
        let perRow = max(1, Int(floor((width + itemSpacing) / (itemSize + itemSpacing))))
        let rows = max(1, Int(ceil(Double(max(1, buttons.count)) / Double(perRow))))
        let height = CGFloat(rows) * itemSize + CGFloat(max(0, rows - 1)) * lineSpacing
        return CGSize(width: UIView.noIntrinsicMetric, height: height)
    }
}

private final class SwatchButton: UIControl {
    private let ringView = UIView()
    private let fillView = UIView()
    private var onTap: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        ringView.isUserInteractionEnabled = false
        ringView.backgroundColor = .clear
        ringView.layer.borderWidth = 2
        addSubview(ringView)

        fillView.isUserInteractionEnabled = false
        fillView.layer.borderWidth = 0.75
        addSubview(fillView)

        addTarget(self, action: #selector(handleTap), for: .touchUpInside)
        isAccessibilityElement = true

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in
            self.updateBorderColors()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func configure(name: String, color: UIColor, selected: Bool, onTap: @escaping () -> Void) {
        self.onTap = onTap
        fillView.backgroundColor = color
        isSelected = selected
        accessibilityLabel = name
        accessibilityTraits = selected ? [.button, .selected] : [.button]
        updateBorderColors()
    }

    private func updateBorderColors() {
        ringView.layer.borderColor = isSelected
            ? UIColor.label.resolvedColor(with: traitCollection).cgColor
            : UIColor.clear.cgColor
        fillView.layer.borderColor = UIColor.label.withAlphaComponent(0.18).resolvedColor(with: traitCollection).cgColor
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let ringSize = min(bounds.width, bounds.height) - 2
        ringView.frame = CGRect(
            x: (bounds.width - ringSize) / 2,
            y: (bounds.height - ringSize) / 2,
            width: ringSize,
            height: ringSize
        )
        ringView.layer.cornerRadius = ringSize / 2

        let fillSize = ringSize - 8
        fillView.frame = CGRect(
            x: (bounds.width - fillSize) / 2,
            y: (bounds.height - fillSize) / 2,
            width: fillSize,
            height: fillSize
        )
        fillView.layer.cornerRadius = fillSize / 2
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        let expanded = bounds.insetBy(dx: -4, dy: -7)
        return expanded.contains(point)
    }

    override var isHighlighted: Bool {
        didSet {
            UIView.animate(withDuration: 0.12) {
                self.transform = self.isHighlighted ? CGAffineTransform(scaleX: 0.9, y: 0.9) : .identity
            }
        }
    }

    @objc private func handleTap() {
        UISelectionFeedbackGenerator().selectionChanged()
        onTap?()
    }
}

/// Settings row for Markdown Editor `textScale`: snapped slider, tabular percentage
/// readout, pill Default button, and a live preview sentence scaled at the active size.
private final class TextScaleSliderCell: UITableViewCell {
    static let reuseID = "TextScaleSliderCell"

    private let titleLabel = UILabel()
    private let valueLabel = UILabel()
    private let resetButton = UIButton(type: .system)
    private let slider = UISlider()
    private let previewLabel = UILabel()

    private var defaults: SettingsConstantsDto?
    private var lastCommittedScale: Double = 1.0
    private var onChange: ((Double) -> Void)?
    private var onReset: (() -> Void)?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none

        titleLabel.text = "Font Size"
        titleLabel.font = .preferredFont(forTextStyle: .body)
        titleLabel.textColor = .label
        titleLabel.adjustsFontForContentSizeCategory = true

        valueLabel.font = .monospacedDigitSystemFont(ofSize: UIFont.preferredFont(forTextStyle: .subheadline).pointSize, weight: .medium)
        valueLabel.textColor = .secondaryLabel
        valueLabel.textAlignment = .right
        valueLabel.setContentHuggingPriority(.required, for: .horizontal)

        var resetConfig = UIButton.Configuration.tinted()
        resetConfig.title = "Default"
        resetConfig.cornerStyle = .capsule
        resetConfig.buttonSize = .mini
        resetConfig.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 10, bottom: 4, trailing: 10)
        resetButton.configuration = resetConfig
        resetButton.accessibilityLabel = "Reset Font Size to Default"
        resetButton.addTarget(self, action: #selector(handleReset), for: .touchUpInside)
        resetButton.setContentHuggingPriority(.required, for: .horizontal)

        let headerRow = UIStackView(arrangedSubviews: [titleLabel, valueLabel, resetButton])
        headerRow.axis = .horizontal
        headerRow.alignment = .center
        headerRow.spacing = 10

        slider.isContinuous = true
        slider.accessibilityLabel = "Font Size"
        slider.addTarget(self, action: #selector(handleSliderChanged), for: .valueChanged)

        previewLabel.text = "The quick brown fox jumps over the lazy dog."
        previewLabel.textColor = .secondaryLabel
        previewLabel.numberOfLines = 0

        let stack = UIStackView(arrangedSubviews: [headerRow, slider, previewLabel])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.spacing = 10
        contentView.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: contentView.layoutMarginsGuide.topAnchor, constant: 4),
            stack.bottomAnchor.constraint(equalTo: contentView.layoutMarginsGuide.bottomAnchor, constant: -4),
            stack.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor),
        ])

        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (self: Self, _) in
            self.updatePreviewFont(scale: self.lastCommittedScale)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func configure(
        scale: Double,
        defaults: SettingsConstantsDto,
        onChange: @escaping (Double) -> Void,
        onReset: @escaping () -> Void
    ) {
        self.defaults = defaults
        self.onChange = onChange
        self.onReset = onReset
        self.lastCommittedScale = scale

        slider.minimumValue = Float(defaults.minTextScale)
        slider.maximumValue = Float(defaults.maxTextScale)
        slider.value = Float(scale)
        updateReadout(scale: scale, defaults: defaults)
    }

    private func snapped(_ raw: Double, defaults: SettingsConstantsDto) -> Double {
        let step = defaults.textScaleStep > 0 ? defaults.textScaleStep : 0.05
        let snapped = (raw / step).rounded() * step
        return max(defaults.minTextScale, min(defaults.maxTextScale, snapped))
    }

    private func updateReadout(scale: Double, defaults: SettingsConstantsDto) {
        let percent = Int((scale * 100).rounded())
        valueLabel.text = "\(percent)%"
        slider.accessibilityValue = "\(percent) percent"
        let isModified = abs(scale - defaults.defaultTextScale) > defaults.textScaleStep / 2
        resetButton.isEnabled = isModified
        resetButton.alpha = isModified ? 1.0 : 0.45
        updatePreviewFont(scale: scale)
    }

    private func updatePreviewFont(scale: Double) {
        previewLabel.font = MarkdownPresentationApplier.bodyFont(
            for: traitCollection,
            textScale: CGFloat(scale)
        )
    }

    @objc private func handleSliderChanged() {
        guard let defaults else { return }
        let next = snapped(Double(slider.value), defaults: defaults)
        slider.value = Float(next)
        updateReadout(scale: next, defaults: defaults)
        guard abs(next - lastCommittedScale) > 0.001 else { return }
        lastCommittedScale = next
        onChange?(next)
        invalidateTableRowHeightIfNeeded()
    }

    @objc private func handleReset() {
        guard let defaults else { return }
        let target = defaults.defaultTextScale
        slider.setValue(Float(target), animated: true)
        lastCommittedScale = target
        updateReadout(scale: target, defaults: defaults)
        onReset?()
        invalidateTableRowHeightIfNeeded()
    }

    private func invalidateTableRowHeightIfNeeded() {
        var view: UIView? = superview
        while let current = view {
            if let tableView = current as? UITableView {
                UIView.performWithoutAnimation {
                    tableView.beginUpdates()
                    tableView.endUpdates()
                }
                return
            }
            view = current.superview
        }
    }
}
