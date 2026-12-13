import AVFoundation
import UIKit

/// Inline preview of an image or video embedded in a note (`RenderedMediaDto`),
/// drawn in the space Rust reserves for it (`MediaBlockFormatDto.reservedHeight`).
///
/// Tapping the picture opens the full-screen media viewer; a video's play button
/// plays it in place, like desktop's `RenderedMedia.qml`.
final class InlineMediaView: UIView {
    var onOpen: ((InlineMediaView) -> Void)?

    private(set) var media: RenderedMediaDto
    private(set) var layout: MediaLayoutDto?

    private let imageView = UIImageView()
    private let captionLabel = UILabel()
    private let playButton = UIButton(type: .system)
    private var playerLayer: AVPlayerLayer?
    private var player: AVPlayer?
    private var endObserver: NSObjectProtocol?

    init(media: RenderedMediaDto) {
        self.media = media
        super.init(frame: .zero)
        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        imageView.layer.cornerRadius = 8
        imageView.layer.cornerCurve = .continuous
        imageView.backgroundColor = .secondarySystemFill
        imageView.isUserInteractionEnabled = true
        addSubview(imageView)

        captionLabel.textColor = .secondaryLabel
        captionLabel.textAlignment = .center
        captionLabel.numberOfLines = 1
        captionLabel.lineBreakMode = .byTruncatingTail
        addSubview(captionLabel)

        var config = UIButton.Configuration.filled()
        config.image = UIImage(systemName: "play.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .bold))
        config.cornerStyle = .capsule
        config.baseBackgroundColor = UIColor.black.withAlphaComponent(0.55)
        config.baseForegroundColor = .white
        playButton.configuration = config
        playButton.accessibilityLabel = "Play Video"
        playButton.addAction(UIAction { [weak self] _ in self?.togglePlayback() }, for: .touchUpInside)
        addSubview(playButton)

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap))
        imageView.addGestureRecognizer(tap)

        isAccessibilityElement = true
        accessibilityTraits = .button
        update(media: media)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    deinit {
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
        }
    }

    func update(media: RenderedMediaDto) {
        let changedFile = media.fileUrl != self.media.fileUrl
        self.media = media
        if changedFile {
            stopPlayback()
            imageView.image = nil
        }
        playButton.isHidden = !media.isVideo
        captionLabel.text = media.alt
        let name = media.alt.isEmpty ? media.fileName : media.alt
        accessibilityLabel = media.isVideo ? "Play video: \(name)" : name
        accessibilityHint = "Opens in the media viewer"
    }

    func setPreview(image: UIImage?, layout: MediaLayoutDto) {
        imageView.image = image
        self.layout = layout
        captionLabel.font = .systemFont(ofSize: max(9, CGFloat(layout.captionFontSize)))
        captionLabel.isHidden = layout.captionHeight <= 0 || media.alt.isEmpty
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let mediaHeight = CGFloat(layout?.mediaHeight ?? Double(bounds.height))
        let mediaRect = CGRect(x: 0, y: 0, width: bounds.width, height: min(bounds.height, mediaHeight))
        imageView.frame = mediaRect
        playerLayer?.frame = imageView.bounds
        captionLabel.frame = CGRect(x: 0, y: mediaRect.maxY, width: bounds.width, height: max(0, bounds.height - mediaRect.maxY))
        playButton.frame = CGRect(x: mediaRect.midX - 26, y: mediaRect.midY - 26, width: 52, height: 52)
    }

    override func accessibilityActivate() -> Bool {
        onOpen?(self)
        return true
    }

    @objc private func handleTap() {
        if player != nil {
            togglePlayback()
            return
        }
        onOpen?(self)
    }

    private func togglePlayback() {
        if let player {
            if player.timeControlStatus == .playing {
                player.pause()
                setPlayGlyph(playing: false)
            } else {
                player.play()
                setPlayGlyph(playing: true)
            }
            return
        }
        guard media.isVideo, let url = URL(string: media.fileUrl) else { return }
        let player = AVPlayer(url: url)
        let layer = AVPlayerLayer(player: player)
        layer.videoGravity = .resizeAspect
        layer.frame = imageView.bounds
        layer.backgroundColor = UIColor.black.cgColor
        imageView.layer.addSublayer(layer)
        playerLayer = layer
        self.player = player
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: player.currentItem,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.stopPlayback()
            }
        }
        player.play()
        setPlayGlyph(playing: true)
    }

    func stopPlayback() {
        player?.pause()
        playerLayer?.removeFromSuperlayer()
        playerLayer = nil
        player = nil
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
        setPlayGlyph(playing: false)
    }

    private func setPlayGlyph(playing: Bool) {
        var config = playButton.configuration
        config?.image = UIImage(
            systemName: playing ? "pause.fill" : "play.fill",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .bold)
        )
        playButton.configuration = config
        playButton.accessibilityLabel = playing ? "Pause Video" : "Play Video"
        playButton.alpha = playing ? 0.6 : 1
    }
}
