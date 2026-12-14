import UIKit

/// The tabs button: a rounded square showing how many tabs are open. Tapping it
/// shows the tab overview; touching and holding it shows tab actions
/// (`menuProvider`). Each screen gets its own instance (a bar button item can be
/// in one bar only); every instance keeps its count current from
/// `NotesStore.tabsDidChangeNotification`.
@MainActor
final class TabsBarButtonItem: UIBarButtonItem {
    private weak var store: NotesStore?
    private var observer: NSObjectProtocol?
    private(set) var tabCount = -1

    init(
        store: NotesStore,
        onShowTabs: @escaping () -> Void,
        menuProvider: @escaping () -> [UIMenuElement]
    ) {
        self.store = store
        super.init()
        primaryAction = UIAction(title: "Tabs") { _ in onShowTabs() }
        menu = UIMenu(children: [
            UIDeferredMenuElement.uncached { completion in
                completion(menuProvider())
            },
        ])
        accessibilityLabel = "Tabs"
        observer = store.notificationCenter.addObserver(
            forName: NotesStore.tabsDidChangeNotification,
            object: store,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshCount()
            }
        }
        refreshCount()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    deinit {
        if let observer {
            store?.notificationCenter.removeObserver(observer)
        }
    }

    func refreshCount() {
        guard let store else { return }
        let count = store.tabsState().tabs.count
        guard count != tabCount else { return }
        tabCount = count
        image = Self.image(count: count)
        accessibilityValue = count == 1 ? "1 tab" : "\(count) tabs"
    }

    /// A template image of a rounded square with `count` inside, sized like an
    /// SF Symbol in a navigation bar.
    static func image(count: Int) -> UIImage {
        let size = CGSize(width: 24, height: 24)
        let text: String
        switch count {
        case ..<1: text = ""
        case 1...99: text = "\(count)"
        default: text = "∞"
        }
        let image = UIGraphicsImageRenderer(size: size).image { _ in
            let rect = CGRect(x: 2.5, y: 2.5, width: 19, height: 19)
            let path = UIBezierPath(roundedRect: rect, cornerRadius: 5)
            path.lineWidth = 1.8
            UIColor.black.setStroke()
            path.stroke()
            guard !text.isEmpty else { return }
            let fontSize: CGFloat = text.count > 1 ? 10.5 : 12
            let font = UIFont.systemFont(ofSize: fontSize, weight: .semibold)
            let attributes: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: UIColor.black,
            ]
            let textSize = (text as NSString).size(withAttributes: attributes)
            let origin = CGPoint(
                x: rect.midX - textSize.width / 2,
                y: rect.midY - textSize.height / 2
            )
            (text as NSString).draw(at: origin, withAttributes: attributes)
        }
        return image.withRenderingMode(.alwaysTemplate)
    }
}
