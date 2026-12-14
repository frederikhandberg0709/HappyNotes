import UIKit

/// Floating glass keyboard accessory providing quick formatting, undo/redo,
/// and keyboard dismissal backed by `NoteSession`'s `activeFormats`,
/// `toggleInlineFormat`, `toggleList`, and `applyFormatAction`.
///
/// The view itself is transparent; the controls live in a fully rounded glass
/// capsule (Liquid Glass on iOS 26+, a thin material before that) that floats
/// above the keyboard, with keyboard dismissal in a separate glass circle.
@MainActor
final class EditorFormattingAccessoryView: UIView {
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

    private enum Metrics {
        static let barHeight: CGFloat = 46
        static let buttonSize: CGFloat = 36
        static let topMargin: CGFloat = 4
        static let bottomMargin: CGFloat = 8
        static let sideMargin: CGFloat = 10
        static let groupSpacing: CGFloat = 8
        static let symbolPointSize: CGFloat = 16
        static var totalHeight: CGFloat { topMargin + barHeight + bottomMargin }
    }

    private let toolbarBackground = EditorFormattingAccessoryView.makeGlassView()
    private let dismissBackground = EditorFormattingAccessoryView.makeGlassView()
    private let scrollView = UIScrollView()
    private let stackView = UIStackView()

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
        super.init(frame: CGRect(x: 0, y: 0, width: 0, height: Metrics.totalHeight))
        autoresizingMask = [.flexibleWidth]
        backgroundColor = .clear
        configureViews()
        if #unavailable(iOS 26) {
            registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: Self, _) in
                view.setNeedsLayout()
            }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Full height of the accessory, including the transparent margins around the glass.
    /// The editor lets its text run underneath this much of the keyboard frame.
    static var floatingHeight: CGFloat { Metrics.totalHeight }

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: Metrics.totalHeight)
    }

    /// Lets taps in the transparent margins around the glass fall through to the
    /// editor instead of being swallowed by the accessory's full-width frame.
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        let hitSlop: CGFloat = 4
        return toolbarBackground.frame.insetBy(dx: -hitSlop, dy: -hitSlop).contains(point)
            || dismissBackground.frame.insetBy(dx: -hitSlop, dy: -hitSlop).contains(point)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if #unavailable(iOS 26) {
            for glass in [toolbarBackground, dismissBackground] {
                glass.layer.cornerRadius = glass.bounds.height / 2
                glass.layer.borderColor = UIColor.separator.resolvedColor(with: traitCollection).cgColor
            }
        }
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
        toolbarBackground.translatesAutoresizingMaskIntoConstraints = false
        dismissBackground.translatesAutoresizingMaskIntoConstraints = false
        addSubview(toolbarBackground)
        addSubview(dismissBackground)

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.alwaysBounceHorizontal = true
        scrollView.clipsToBounds = true
        toolbarBackground.contentView.addSubview(scrollView)

        stackView.translatesAutoresizingMaskIntoConstraints = false
        stackView.axis = .horizontal
        stackView.alignment = .center
        stackView.spacing = 2
        scrollView.addSubview(stackView)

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
        dismissBackground.contentView.addSubview(dismissButton)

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
        // Give the hairline dividers a little more breathing room than the buttons.
        for (index, view) in leadingGroup.enumerated() where !(view is UIButton) {
            stackView.setCustomSpacing(8, after: view)
            if index > 0 {
                stackView.setCustomSpacing(8, after: leadingGroup[index - 1])
            }
        }

        let inset = (Metrics.barHeight - Metrics.buttonSize) / 2
        NSLayoutConstraint.activate([
            toolbarBackground.topAnchor.constraint(equalTo: topAnchor, constant: Metrics.topMargin),
            toolbarBackground.heightAnchor.constraint(equalToConstant: Metrics.barHeight),
            toolbarBackground.leadingAnchor.constraint(
                equalTo: safeAreaLayoutGuide.leadingAnchor,
                constant: Metrics.sideMargin
            ),
            toolbarBackground.trailingAnchor.constraint(
                equalTo: dismissBackground.leadingAnchor,
                constant: -Metrics.groupSpacing
            ),

            dismissBackground.centerYAnchor.constraint(equalTo: toolbarBackground.centerYAnchor),
            dismissBackground.widthAnchor.constraint(equalToConstant: Metrics.barHeight),
            dismissBackground.heightAnchor.constraint(equalToConstant: Metrics.barHeight),
            dismissBackground.trailingAnchor.constraint(
                equalTo: safeAreaLayoutGuide.trailingAnchor,
                constant: -Metrics.sideMargin
            ),

            scrollView.topAnchor.constraint(equalTo: toolbarBackground.contentView.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: toolbarBackground.contentView.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: toolbarBackground.contentView.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: toolbarBackground.contentView.trailingAnchor),

            stackView.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            stackView.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            stackView.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor, constant: inset),
            stackView.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor, constant: -inset),
            stackView.heightAnchor.constraint(equalTo: scrollView.frameLayoutGuide.heightAnchor),

            dismissButton.centerXAnchor.constraint(equalTo: dismissBackground.contentView.centerXAnchor),
            dismissButton.centerYAnchor.constraint(equalTo: dismissBackground.contentView.centerYAnchor),
        ])
    }

    /// A fully rounded glass surface: Liquid Glass on iOS 26+, otherwise a thin
    /// system material with a hairline border and soft shadow.
    private static func makeGlassView() -> UIVisualEffectView {
        if #available(iOS 26, *) {
            let effect = UIGlassEffect()
            effect.isInteractive = true
            let view = UIVisualEffectView(effect: effect)
            view.cornerConfiguration = .capsule()
            view.clipsToBounds = true
            return view
        }
        let view = UIVisualEffectView(effect: UIBlurEffect(style: .systemThinMaterial))
        view.clipsToBounds = true
        view.layer.cornerCurve = .continuous
        view.layer.borderWidth = 1.0 / UIScreen.main.scale
        return view
    }

    private static func makeButtonConfiguration(symbol: String) -> UIButton.Configuration {
        var config = UIButton.Configuration.plain()
        config.image = UIImage(
            systemName: symbol,
            withConfiguration: UIImage.SymbolConfiguration(pointSize: Metrics.symbolPointSize, weight: .medium)
        )
        config.baseForegroundColor = .label
        config.cornerStyle = .capsule
        config.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 9, bottom: 6, trailing: 9)
        return config
    }

    private func constrainButtonSize(_ button: UIButton) {
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(greaterThanOrEqualToConstant: Metrics.buttonSize),
            button.heightAnchor.constraint(equalToConstant: Metrics.buttonSize),
        ])
    }

    private func configureIconButton(
        _ button: UIButton,
        symbol: String,
        label: String,
        action: Action
    ) {
        button.configuration = Self.makeButtonConfiguration(symbol: symbol)
        button.accessibilityLabel = label
        constrainButtonSize(button)
        button.addAction(UIAction { [weak self] _ in
            self?.onAction?(action)
        }, for: .touchUpInside)
    }

    private func configureHeadingMenuButton() {
        headingButton.configuration = Self.makeButtonConfiguration(symbol: "textformat.size")
        headingButton.accessibilityLabel = "Heading"
        headingButton.showsMenuAsPrimaryAction = true
        constrainButtonSize(headingButton)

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
        insertButton.configuration = Self.makeButtonConfiguration(symbol: "plus.circle")
        insertButton.accessibilityLabel = "Insert"
        insertButton.showsMenuAsPrimaryAction = true
        constrainButtonSize(insertButton)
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
            line.heightAnchor.constraint(equalToConstant: 20),
        ])
        return line
    }

    private func setActive(_ button: UIButton, active: Bool) {
        var config = button.configuration ?? .plain()
        config.baseForegroundColor = active ? .white : .label
        config.background.backgroundColor = active ? .tintColor : .clear
        button.configuration = config
        button.accessibilityTraits = active ? [.button, .selected] : .button
    }
}
