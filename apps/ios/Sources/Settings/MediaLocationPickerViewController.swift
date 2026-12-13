import UIKit

/// Sub-screen for choosing `GeneralSettingsDto.mediaFolderMode` ("Save Media To").
final class MediaLocationPickerViewController: UIViewController {
    private struct Option {
        let mode: MediaFolderModeDto
        let title: String
        let subtitle: String
    }

    private let options: [Option] = [
        Option(
            mode: .spaceSubfolder,
            title: "Subfolder in Space",
            subtitle: "Save into a shared folder inside your Space (for example, Media)."
        ),
        Option(
            mode: .spaceRoot,
            title: "Space folder",
            subtitle: "Save directly in the root folder of your Space."
        ),
        Option(
            mode: .currentFileFolder,
            title: "Same folder as current file",
            subtitle: "Save next to the note or canvas you are editing."
        ),
        Option(
            mode: .currentFileSubfolder,
            title: "Subfolder in current file's folder",
            subtitle: "Save into a subfolder next to the note or canvas."
        ),
    ]

    private let store: NotesStore
    private let tableView = UITableView(frame: .zero, style: .insetGrouped)
    private var settingsObserver: NSObjectProtocol?
    private(set) var selectedMode: MediaFolderModeDto

    init(store: NotesStore) {
        self.store = store
        self.selectedMode = store.settings().general.mediaFolderMode
        super.init(nibName: nil, bundle: nil)
        title = "Save Media To"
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

        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.backgroundColor = .systemGroupedBackground
        tableView.alwaysBounceVertical = true
        tableView.cellLayoutMarginsFollowReadableWidth = true
        tableView.dataSource = self
        tableView.delegate = self
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "OptionCell")
        view.addSubview(tableView)

        NSLayoutConstraint.activate([
            tableView.topAnchor.constraint(equalTo: view.topAnchor),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        settingsObserver = store.notificationCenter.addObserver(
            forName: NotesStore.settingsDidChangeNotification,
            object: store,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.selectedMode = self.store.settings().general.mediaFolderMode
                self.tableView.reloadData()
            }
        }
    }

    func selectMode(_ mode: MediaFolderModeDto) {
        do {
            let saved = try store.mutateSettings { $0.general.mediaFolderMode = mode }
            selectedMode = saved.general.mediaFolderMode
            tableView.reloadData()
        } catch {
            let alert = UIAlertController(
                title: "Could Not Save Settings",
                message: error.localizedDescription,
                preferredStyle: .alert
            )
            alert.addAction(UIAlertAction(title: "OK", style: .default))
            present(alert, animated: true)
        }
    }
}

extension MediaLocationPickerViewController: UITableViewDataSource {
    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        options.count
    }

    func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        "Applies to newly dropped, pasted, and imported images and videos. Existing media files are not moved."
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "OptionCell", for: indexPath)
        let option = options[indexPath.row]
        var content = cell.defaultContentConfiguration()
        content.text = option.title
        content.secondaryText = option.subtitle
        content.secondaryTextProperties.color = .secondaryLabel
        content.secondaryTextProperties.numberOfLines = 0
        cell.contentConfiguration = content
        cell.accessoryType = option.mode == selectedMode ? .checkmark : .none
        return cell
    }
}

extension MediaLocationPickerViewController: UITableViewDelegate {
    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        selectMode(options[indexPath.row].mode)
    }
}
