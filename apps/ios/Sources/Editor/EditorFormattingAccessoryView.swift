import UIKit

/// Native translucent keyboard accessory bar providing quick formatting, undo/redo,
/// and keyboard dismissal backed by `NoteSession`'s `activeFormats`,
/// `toggleInlineFormat`, `toggleList`, and `applyFormatAction`.
@MainActor
final class EditorFormattingAccessoryView: UIInputView {
    enum Action {
        case bold
        case italic
        case heading(level: Int) // 0 = paragraph ("text"), 1..3 = h1..h3
        case bulletList
        case numberedList
        case checklist
        case link
        case insert(String)
        case undo
        case redo
        case dismissKeyboard
    }

    var onAction: ((Action) -> Void)?

    private let scrollView = UIScrollView()
    private let stackView = UIStackView()
    private let dividerView = UIView()

    private let boldButton = UIButton(type: .system)
    private let italicButton = UIButton(type: .system)
    private let headingButton = UIButton(type: .system)
    private let bulletListButton = UIButton(type: .system)
    private let numberedListButton = UIButton(type: .system)
    private let checklistButton = UIButton(type: .system)
    private let linkButton = UIButton(type: .system)
    private let insertButton = UIButton(type: .system)
    private let undoButton = UIButton(type: .system)
    private let redoButton = UIButton(type: .system)
    private let dismissButton = UIButton(type: .system)

    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 0, height: 44), inputViewStyle: .keyboard)
        autoresizingMask = [.flexibleWidth]
        allowsSelfSizing = true
        configureViews()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: 44)
    }

    func update(activeFormats: ActiveFormatsDto?, canUndo: Bool, canRedo: Bool) {
        setActive(boldButton, active: activeFormats?.bold == true)
        setActive(italicButton, active: activeFormats?.italic == true)
        setActive(bulletListButton, active: activeFormats?.bulletList == true)
        setActive(numberedListButton, active: activeFormats?.numberedList == true)
        setActive(checklistButton, active: activeFormats?.checklist == true)
        setActive(linkButton, active: activeFormats?.link == true)

        let isHeading: Bool
        if case .heading = activeFormats?.block {
            isHeading = true
        } else {
            isHeading = false
        }
        setActive(headingButton, active: isHeading)

        undoButton.isEnabled = canUndo
        redoButton.isEnabled = canRedo
    }

    private func configureViews() {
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

        dividerView.translatesAutoresizingMaskIntoConstraints = false
        dividerView.backgroundColor = .separator
        addSubview(dividerView)

        configureIconButton(boldButton, symbol: "bold", label: "Bold", action: .bold)
        configureIconButton(italicButton, symbol: "italic", label: "Italic", action: .italic)
        configureHeadingMenuButton()
        configureIconButton(bulletListButton, symbol: "list.bullet", label: "Bulleted List", action: .bulletList)
        configureIconButton(numberedListButton, symbol: "list.number", label: "Numbered List", action: .numberedList)
        configureIconButton(checklistButton, symbol: "checklist", label: "Checklist", action: .checklist)
        configureIconButton(linkButton, symbol: "link", label: "Link", action: .link)
        configureInsertMenuButton()
        configureIconButton(undoButton, symbol: "arrow.uturn.backward", label: "Undo", action: .undo)
        configureIconButton(redoButton, symbol: "arrow.uturn.forward", label: "Redo", action: .redo)
        configureIconButton(
            dismissButton,
            symbol: "keyboard.chevron.compact.down",
            label: "Dismiss Keyboard",
            action: .dismissKeyboard
        )
        dismissButton.translatesAutoresizingMaskIntoConstraints = false
        addSubview(dismissButton)

        let leadingGroup: [UIView] = [
            boldButton,
            italicButton,
            headingButton,
            makeInlineDivider(),
            bulletListButton,
            numberedListButton,
            checklistButton,
            linkButton,
            insertButton,
            makeInlineDivider(),
            undoButton,
            redoButton,
        ]
        for view in leadingGroup {
            stackView.addArrangedSubview(view)
        }

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: dividerView.leadingAnchor),

            stackView.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            stackView.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            stackView.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor, constant: 8),
            stackView.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor, constant: -8),
            stackView.heightAnchor.constraint(equalTo: scrollView.frameLayoutGuide.heightAnchor),

            dividerView.widthAnchor.constraint(equalToConstant: 1.0 / UIScreen.main.scale),
            dividerView.heightAnchor.constraint(equalToConstant: 22),
            dividerView.centerYAnchor.constraint(equalTo: centerYAnchor),
            dividerView.trailingAnchor.constraint(equalTo: dismissButton.leadingAnchor, constant: -4),

            dismissButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            dismissButton.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -8),
            dismissButton.widthAnchor.constraint(equalToConstant: 36),
            dismissButton.heightAnchor.constraint(equalToConstant: 34),
        ])
    }

    private func configureIconButton(
        _ button: UIButton,
        symbol: String,
        label: String,
        action: Action
    ) {
        var config = UIButton.Configuration.plain()
        config.image = UIImage(
            systemName: symbol,
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .medium)
        )
        config.baseForegroundColor = .label
        config.cornerStyle = .medium
        config.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 8, bottom: 6, trailing: 8)
        button.configuration = config
        button.accessibilityLabel = label
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(greaterThanOrEqualToConstant: 34),
            button.heightAnchor.constraint(equalToConstant: 34),
        ])
        button.addAction(UIAction { [weak self] _ in
            self?.onAction?(action)
        }, for: .touchUpInside)
    }

    private func configureHeadingMenuButton() {
        var config = UIButton.Configuration.plain()
        config.image = UIImage(
            systemName: "textformat.size",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .medium)
        )
        config.baseForegroundColor = .label
        config.cornerStyle = .medium
        config.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 8, bottom: 6, trailing: 8)
        headingButton.configuration = config
        headingButton.accessibilityLabel = "Heading"
        headingButton.showsMenuAsPrimaryAction = true
        headingButton.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            headingButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 34),
            headingButton.heightAnchor.constraint(equalToConstant: 34),
        ])

        headingButton.menu = UIMenu(children: [
            UIAction(title: "Heading 1") { [weak self] _ in
                self?.onAction?(.heading(level: 1))
            },
            UIAction(title: "Heading 2") { [weak self] _ in
                self?.onAction?(.heading(level: 2))
            },
            UIAction(title: "Heading 3") { [weak self] _ in
                self?.onAction?(.heading(level: 3))
            },
            UIAction(title: "Body Text") { [weak self] _ in
                self?.onAction?(.heading(level: 0))
            },
        ])
    }

    /// Desktop's formatting toolbar "Insert" menu: every slash command.
    private func configureInsertMenuButton() {
        var config = UIButton.Configuration.plain()
        config.image = UIImage(
            systemName: "plus.circle",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .medium)
        )
        config.baseForegroundColor = .label
        config.cornerStyle = .medium
        config.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 8, bottom: 6, trailing: 8)
        insertButton.configuration = config
        insertButton.accessibilityLabel = "Insert"
        insertButton.showsMenuAsPrimaryAction = true
        insertButton.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            insertButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 34),
            insertButton.heightAnchor.constraint(equalToConstant: 34),
        ])
        insertButton.menu = UIMenu(title: "Insert", children: SlashCommand.all.map { command in
            UIAction(title: command.name, image: UIImage(systemName: command.symbol)) { [weak self] _ in
                self?.onAction?(.insert(command.id))
            }
        })
    }

    private func makeInlineDivider() -> UIView {
        let line = UIView()
        line.translatesAutoresizingMaskIntoConstraints = false
        line.backgroundColor = .separator
        NSLayoutConstraint.activate([
            line.widthAnchor.constraint(equalToConstant: 1.0 / UIScreen.main.scale),
            line.heightAnchor.constraint(equalToConstant: 18),
        ])
        return line
    }

    private func setActive(_ button: UIButton, active: Bool) {
        var config = button.configuration ?? .plain()
        config.baseForegroundColor = active ? .tintColor : .label
        config.background.backgroundColor = active ? UIColor.tintColor.withAlphaComponent(0.15) : .clear
        button.configuration = config
    }
}
