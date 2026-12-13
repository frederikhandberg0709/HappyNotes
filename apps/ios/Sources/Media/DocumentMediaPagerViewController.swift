import UIKit

/// Full-screen viewer that pages through every image and video in a note
/// (`NoteSession.documentMedia`), starting at the tapped one.
final class DocumentMediaPagerViewController: UIViewController, UIPageViewControllerDataSource, UIPageViewControllerDelegate {
    private let store: NotesStore
    private let items: [ResolvedMediaLinkDto]
    private var currentIndex: Int
    private let pageController = UIPageViewController(
        transitionStyle: .scroll,
        navigationOrientation: .horizontal,
        options: [.interPageSpacing: 16]
    )

    init(store: NotesStore, items: [ResolvedMediaLinkDto], startIndex: Int) {
        self.store = store
        let previewable = items.filter { !$0.isMissing && $0.canPreview && URL(string: $0.fileUrl)?.isFileURL == true }
        self.items = previewable
        let start = items.indices.contains(startIndex) ? items[startIndex] : nil
        self.currentIndex = start.flatMap { item in
            previewable.firstIndex(where: { $0.fileUrl == item.fileUrl && $0.start == item.start })
        } ?? 0
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    var hasItems: Bool { !items.isEmpty }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        pageController.dataSource = items.count > 1 ? self : nil
        pageController.delegate = self
        addChild(pageController)
        pageController.view.frame = view.bounds
        pageController.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(pageController.view)
        pageController.didMove(toParent: self)

        if let page = makePage(at: currentIndex) {
            pageController.setViewControllers([page], direction: .forward, animated: false)
        }
        updateTitle()
        navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
    }

    private func updateTitle() {
        title = items.count > 1 ? "\(currentIndex + 1) of \(items.count)" : nil
    }

    private func makePage(at index: Int) -> UIViewController? {
        guard items.indices.contains(index), let url = URL(string: items[index].fileUrl) else { return nil }
        let item = items[index]
        let name = item.fileName.isEmpty ? url.lastPathComponent : item.fileName
        let (base, ext) = NoteAttachmentsViewController.splitExtension(name)
        let entry = FileEntryDto(
            name: name,
            baseName: base,
            visibleExtension: ext,
            path: url.path,
            fileUrl: item.fileUrl,
            isDir: false,
            kind: item.isVideo ? .video : .image
        )
        let page = MediaViewerViewController(store: store, entry: entry)
        page.view.tag = index
        return page
    }

    func pageViewController(_ pageViewController: UIPageViewController, viewControllerBefore viewController: UIViewController) -> UIViewController? {
        makePage(at: viewController.view.tag - 1)
    }

    func pageViewController(_ pageViewController: UIPageViewController, viewControllerAfter viewController: UIViewController) -> UIViewController? {
        makePage(at: viewController.view.tag + 1)
    }

    func pageViewController(
        _ pageViewController: UIPageViewController,
        didFinishAnimating finished: Bool,
        previousViewControllers: [UIViewController],
        transitionCompleted completed: Bool
    ) {
        guard completed, let page = pageViewController.viewControllers?.first else { return }
        currentIndex = page.view.tag
        updateTitle()
    }
}
