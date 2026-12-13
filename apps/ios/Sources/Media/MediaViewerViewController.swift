import AVFoundation
import AVKit
import UIKit

/// Secondary-column page for an image or video file, matching the desktop
/// `ImageTabView` and `VideoTabView`.
///
/// - Images fit the page above the file name. Pinch zooms up to 6× and
///   rubber-bands below the fitted size, double-tap toggles 2× at the tap, and the
///   name fades out while the image is zoomed.
/// - Videos play inline in an `AVPlayerViewController` sized to the video, so the
///   system controls sit on the picture, above the file name.
///
/// The page holds security-scoped access to the file's Space while it is open,
/// since `AVPlayer` reads the file for as long as it plays.
final class MediaViewerViewController: UIViewController {
    let filePath: String

    private let store: NotesStore
    private let entry: FileEntryDto
    private var accessToken: ScopedAccessToken?

    private static let contentMargin: CGFloat = 20
    private static let captionSpacing: CGFloat = 12

    /// The area media fills at its fitted size, above the caption.
    private let mediaLayoutGuide = UILayoutGuide()
    private let captionLabel = UILabel()
    private let statusLabel = UILabel()
    private let spinner = UIActivityIndicatorView(style: .medium)

    private var imageView: ZoomableImageView?

    private let videoStage = UIView()
    private var playerController: AVPlayerViewController?
    private var videoAspectRatio: CGFloat = 16.0 / 9.0
    private var itemStatusObservation: NSKeyValueObservation?

    private var isVideo: Bool { entry.kind == .video }

    init(store: NotesStore, entry: FileEntryDto) {
        self.store = store
        self.entry = entry
        self.filePath = entry.path
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    deinit {
        itemStatusObservation?.invalidate()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        navigationItem.largeTitleDisplayMode = .never

        accessToken = store.bookmarkManager.beginScopedAccess(forPath: filePath)

        configureLayout()
        updateCaption()

        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (self: Self, _) in
            self.updateCaption()
        }
        registerForTraitChanges([UITraitHorizontalSizeClass.self]) { (self: Self, _) in
            self.updateRootTabBarVisibility(documentVisible: self.view.window != nil, animated: false)
        }

        if isVideo {
            loadVideo()
        } else {
            loadImage()
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        updateRootTabBarVisibility(documentVisible: true, animated: animated)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        // Full-screen playback presents over this page; keep it playing.
        guard presentedViewController == nil else { return }
        updateRootTabBarVisibility(documentVisible: false, animated: animated)
        playerController?.player?.pause()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let mediaFrame = mediaLayoutGuide.layoutFrame
        imageView?.fitRect = mediaFrame
        if let playerView = playerController?.view {
            playerView.frame = AVMakeRect(
                aspectRatio: CGSize(width: videoAspectRatio, height: 1),
                insideRect: videoStage.bounds
            ).integral
        }
    }

    // MARK: - Layout

    private func configureLayout() {
        view.addLayoutGuide(mediaLayoutGuide)

        captionLabel.translatesAutoresizingMaskIntoConstraints = false
        captionLabel.textAlignment = .center
        captionLabel.numberOfLines = 1
        captionLabel.lineBreakMode = .byTruncatingMiddle
        captionLabel.accessibilityTraits = .staticText
        view.addSubview(captionLabel)

        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.font = .preferredFont(forTextStyle: .body)
        statusLabel.adjustsFontForContentSizeCategory = true
        statusLabel.textColor = .secondaryLabel
        statusLabel.textAlignment = .center
        statusLabel.numberOfLines = 0
        statusLabel.isHidden = true
        view.addSubview(statusLabel)

        spinner.translatesAutoresizingMaskIntoConstraints = false
        spinner.hidesWhenStopped = true
        view.addSubview(spinner)

        let safeArea = view.safeAreaLayoutGuide
        let margin = Self.contentMargin
        NSLayoutConstraint.activate([
            captionLabel.leadingAnchor.constraint(equalTo: safeArea.leadingAnchor, constant: margin),
            captionLabel.trailingAnchor.constraint(equalTo: safeArea.trailingAnchor, constant: -margin),
            captionLabel.bottomAnchor.constraint(equalTo: safeArea.bottomAnchor, constant: -margin),

            // Media fills the width at its fitted size.
            mediaLayoutGuide.topAnchor.constraint(equalTo: safeArea.topAnchor, constant: margin),
            mediaLayoutGuide.leadingAnchor.constraint(equalTo: safeArea.leadingAnchor),
            mediaLayoutGuide.trailingAnchor.constraint(equalTo: safeArea.trailingAnchor),
            mediaLayoutGuide.bottomAnchor.constraint(equalTo: captionLabel.topAnchor, constant: -Self.captionSpacing),

            spinner.centerXAnchor.constraint(equalTo: mediaLayoutGuide.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: mediaLayoutGuide.centerYAnchor),

            statusLabel.centerXAnchor.constraint(equalTo: mediaLayoutGuide.centerXAnchor),
            statusLabel.centerYAnchor.constraint(equalTo: mediaLayoutGuide.centerYAnchor),
            statusLabel.widthAnchor.constraint(lessThanOrEqualTo: mediaLayoutGuide.widthAnchor, constant: -2 * margin),
            statusLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 440),
        ])
    }

    private func updateCaption() {
        captionLabel.attributedText = FileDisplayFormatting.attributedFileName(
            baseName: entry.baseName,
            visibleExtension: entry.visibleExtension,
            font: .preferredFont(forTextStyle: .subheadline),
            textColor: .secondaryLabel,
            extensionColor: .tertiaryLabel
        )
        let name = FileDisplayFormatting.plainDisplayName(for: entry)
        captionLabel.accessibilityLabel = name
        imageView?.imageView.accessibilityLabel = name
    }

    private func showStatus(_ message: String) {
        spinner.stopAnimating()
        statusLabel.text = message
        statusLabel.isHidden = false
    }

    // MARK: - Image

    private func loadImage() {
        let imageView = ZoomableImageView()
        imageView.translatesAutoresizingMaskIntoConstraints = false
        imageView.imageView.accessibilityLabel = FileDisplayFormatting.plainDisplayName(for: entry)
        imageView.alpha = 0
        imageView.onZoomedChange = { [weak self] zoomed in
            // A zoomed image extends behind the name.
            UIView.animate(withDuration: 0.16, delay: 0, options: [.beginFromCurrentState, .curveEaseInOut]) {
                self?.captionLabel.alpha = zoomed ? 0 : 1
            }
        }
        // Full-bleed so a zoomed image can pan behind the bars.
        view.insertSubview(imageView, at: 0)
        NSLayoutConstraint.activate([
            imageView.topAnchor.constraint(equalTo: view.topAnchor),
            imageView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            imageView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        self.imageView = imageView

        spinner.startAnimating()
        let path = filePath
        Task { @MainActor [weak self] in
            do {
                let image = try await MediaFileLoader.loadImage(atPath: path)
                guard let self else { return }
                self.spinner.stopAnimating()
                self.view.layoutIfNeeded()
                imageView.image = image
                UIView.animate(withDuration: 0.16) {
                    imageView.alpha = 1
                }
            } catch {
                self?.showStatus("Unable to display image.")
            }
        }
    }

    // MARK: - Video

    private func loadVideo() {
        videoStage.translatesAutoresizingMaskIntoConstraints = false
        view.insertSubview(videoStage, at: 0)
        NSLayoutConstraint.activate([
            videoStage.topAnchor.constraint(equalTo: mediaLayoutGuide.topAnchor),
            videoStage.leadingAnchor.constraint(equalTo: mediaLayoutGuide.leadingAnchor),
            videoStage.trailingAnchor.constraint(equalTo: mediaLayoutGuide.trailingAnchor),
            videoStage.bottomAnchor.constraint(equalTo: mediaLayoutGuide.bottomAnchor),
        ])

        spinner.startAnimating()
        let path = filePath
        Task { @MainActor [weak self] in
            do {
                let url = try await MediaFileLoader.prepareFile(atPath: path)
                let asset = AVURLAsset(url: url)
                let isPlayable = try await asset.load(.isPlayable)
                let tracks = try await asset.loadTracks(withMediaType: .video)
                var aspectRatio: CGFloat?
                if let track = tracks.first {
                    let (size, transform) = try await track.load(.naturalSize, .preferredTransform)
                    let oriented = CGRect(origin: .zero, size: size).applying(transform)
                    if oriented.width != 0, oriented.height != 0 {
                        aspectRatio = abs(oriented.width) / abs(oriented.height)
                    }
                }
                guard let self else { return }
                guard isPlayable, !tracks.isEmpty else {
                    self.showStatus("Unable to play video.")
                    return
                }
                if let aspectRatio {
                    self.videoAspectRatio = aspectRatio
                }
                self.attachPlayer(AVPlayerItem(asset: asset))
            } catch {
                self?.showVideoError(error)
            }
        }
    }

    private func attachPlayer(_ item: AVPlayerItem) {
        let controller = AVPlayerViewController()
        controller.player = AVPlayer(playerItem: item)
        controller.videoGravity = .resizeAspect
        controller.view.backgroundColor = .black
        controller.view.accessibilityLabel = FileDisplayFormatting.plainDisplayName(for: entry)

        addChild(controller)
        videoStage.addSubview(controller.view)
        controller.didMove(toParent: self)
        playerController = controller
        view.setNeedsLayout()

        itemStatusObservation = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            DispatchQueue.main.async {
                self?.playerItemStatusChanged(item)
            }
        }
    }

    private func playerItemStatusChanged(_ item: AVPlayerItem) {
        switch item.status {
        case .readyToPlay:
            spinner.stopAnimating()
        case .failed:
            playerController?.view.isHidden = true
            showVideoError(item.error)
        default:
            break
        }
    }

    private func showVideoError(_ error: Error?) {
        let reason = error?.localizedDescription ?? ""
        showStatus(reason.isEmpty ? "Unable to play video." : "Unable to play video: \(reason)")
    }
}
