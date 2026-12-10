import UIKit

final class MiniPlayerView: UIView {

    var onTapCard: (() -> Void)?
    var onTapPlayPause: (() -> Void)?
    var onTapNext: (() -> Void)?
    var onTapClose: (() -> Void)?

    private var progressRatio: CGFloat = 0
    private var progressWidthConstraint: NSLayoutConstraint?

    private let blurView: UIVisualEffectView = {
        let effect = UIBlurEffect(style: .systemChromeMaterial)
        let view = UIVisualEffectView(effect: effect)
        view.translatesAutoresizingMaskIntoConstraints = false
        view.layer.cornerRadius = 14
        view.layer.cornerCurve = .continuous
        view.clipsToBounds = true
        return view
    }()

    private let artworkContainer: UIView = {
        let view = UIView()
        view.translatesAutoresizingMaskIntoConstraints = false
        view.backgroundColor = .secondarySystemFill
        view.layer.cornerRadius = 8
        view.layer.cornerCurve = .continuous
        view.clipsToBounds = true
        return view
    }()

    private let artworkImageView: UIImageView = {
        let imageView = UIImageView()
        imageView.translatesAutoresizingMaskIntoConstraints = false
        imageView.contentMode = .scaleAspectFill
        imageView.isHidden = true
        return imageView
    }()

    private let placeholderSymbolView: UIImageView = {
        let imageView = UIImageView()
        imageView.translatesAutoresizingMaskIntoConstraints = false
        imageView.contentMode = .scaleAspectFit
        imageView.tintColor = .secondaryLabel
        imageView.image = UIImage(
            systemName: "music.note",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .medium)
        )
        return imageView
    }()

    private let titleLabel: UILabel = {
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = .preferredFont(forTextStyle: .subheadline).withWeight(.semibold)
        label.textColor = .label
        label.numberOfLines = 1
        return label
    }()

    private let subtitleLabel: UILabel = {
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = .preferredFont(forTextStyle: .caption1)
        label.textColor = .secondaryLabel
        label.numberOfLines = 1
        return label
    }()

    private lazy var playPauseButton: UIButton = {
        var config = UIButton.Configuration.plain()
        config.image = UIImage(systemName: "play.fill")
        config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold)
        config.baseForegroundColor = .label
        config.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 6, bottom: 6, trailing: 6)

        let button = UIButton(configuration: config)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.accessibilityLabel = "播放或暂停"
        button.addTarget(self, action: #selector(handlePlayPause), for: .touchUpInside)
        return button
    }()

    private lazy var nextButton: UIButton = {
        var config = UIButton.Configuration.plain()
        config.image = UIImage(systemName: "forward.fill")
        config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
        config.baseForegroundColor = .label
        config.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 6, bottom: 6, trailing: 6)

        let button = UIButton(configuration: config)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.accessibilityLabel = "下一首"
        button.addTarget(self, action: #selector(handleNext), for: .touchUpInside)
        return button
    }()

    private lazy var closeButton: UIButton = {
        var config = UIButton.Configuration.plain()
        config.image = UIImage(systemName: "xmark")
        config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
        config.baseForegroundColor = .secondaryLabel
        config.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 6, bottom: 6, trailing: 6)

        let button = UIButton(configuration: config)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.accessibilityLabel = "关闭悬浮播放栏"
        button.addTarget(self, action: #selector(handleClose), for: .touchUpInside)
        return button
    }()

    private let progressTrackView: UIView = {
        let view = UIView()
        view.translatesAutoresizingMaskIntoConstraints = false
        view.backgroundColor = .clear
        return view
    }()

    private let progressFillView: UIView = {
        let view = UIView()
        view.translatesAutoresizingMaskIntoConstraints = false
        view.backgroundColor = UIColor(red: 236.0 / 255.0, green: 65.0 / 255.0, blue: 65.0 / 255.0, alpha: 1.0)
        return view
    }()

    // MARK: - Init

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupView()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupView()
    }

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: 52)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        progressWidthConstraint?.constant = blurView.bounds.width * progressRatio
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) {
            updateHairlineBorderColor()
        }
    }

    // MARK: - Public API

    func configure(title: String, subtitle: String, artwork: UIImage?, isPlaying: Bool) {
        titleLabel.text = title
        subtitleLabel.text = subtitle
        setArtwork(artwork)
        setPlaying(isPlaying)
    }

    func setArtwork(_ image: UIImage?) {
        if let image {
            artworkImageView.image = image
            artworkImageView.isHidden = false
            placeholderSymbolView.isHidden = true
        } else {
            artworkImageView.image = nil
            artworkImageView.isHidden = true
            placeholderSymbolView.isHidden = false
        }
    }

    func setPlaying(_ isPlaying: Bool) {
        let symbolName = isPlaying ? "pause.fill" : "play.fill"
        var config = playPauseButton.configuration
        config?.image = UIImage(systemName: symbolName)
        playPauseButton.configuration = config
    }

    func setProgress(_ ratio: CGFloat) {
        let clamped = max(0, min(1, ratio))
        progressRatio = clamped
        progressWidthConstraint?.constant = blurView.bounds.width * clamped
    }

    // MARK: - Setup

    private func setupView() {
        backgroundColor = .clear
        layer.cornerRadius = 14
        layer.cornerCurve = .continuous
        layer.borderWidth = 1.0 / UIScreen.main.scale
        updateHairlineBorderColor()

        addSubview(blurView)
        NSLayoutConstraint.activate([
            blurView.topAnchor.constraint(equalTo: topAnchor),
            blurView.leadingAnchor.constraint(equalTo: leadingAnchor),
            blurView.trailingAnchor.constraint(equalTo: trailingAnchor),
            blurView.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])

        artworkContainer.addSubview(artworkImageView)
        artworkContainer.addSubview(placeholderSymbolView)
        NSLayoutConstraint.activate([
            artworkContainer.widthAnchor.constraint(equalToConstant: 36),
            artworkContainer.heightAnchor.constraint(equalToConstant: 36),
            artworkImageView.topAnchor.constraint(equalTo: artworkContainer.topAnchor),
            artworkImageView.bottomAnchor.constraint(equalTo: artworkContainer.bottomAnchor),
            artworkImageView.leadingAnchor.constraint(equalTo: artworkContainer.leadingAnchor),
            artworkImageView.trailingAnchor.constraint(equalTo: artworkContainer.trailingAnchor),
            placeholderSymbolView.centerXAnchor.constraint(equalTo: artworkContainer.centerXAnchor),
            placeholderSymbolView.centerYAnchor.constraint(equalTo: artworkContainer.centerYAnchor)
        ])

        let textStack = UIStackView(arrangedSubviews: [titleLabel, subtitleLabel])
        textStack.axis = .vertical
        textStack.spacing = 1
        textStack.alignment = .fill
        textStack.translatesAutoresizingMaskIntoConstraints = false
        textStack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        textStack.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let controlsStack = UIStackView(arrangedSubviews: [playPauseButton, nextButton, closeButton])
        controlsStack.axis = .horizontal
        controlsStack.spacing = 2
        controlsStack.alignment = .center
        controlsStack.translatesAutoresizingMaskIntoConstraints = false
        controlsStack.setContentCompressionResistancePriority(.required, for: .horizontal)
        controlsStack.setContentHuggingPriority(.required, for: .horizontal)

        let contentStack = UIStackView(arrangedSubviews: [artworkContainer, textStack, controlsStack])
        contentStack.axis = .horizontal
        contentStack.spacing = 10
        contentStack.alignment = .center
        contentStack.translatesAutoresizingMaskIntoConstraints = false

        blurView.contentView.addSubview(contentStack)
        blurView.contentView.addSubview(progressTrackView)
        progressTrackView.addSubview(progressFillView)

        let widthConstraint = progressFillView.widthAnchor.constraint(equalToConstant: 0)
        progressWidthConstraint = widthConstraint

        NSLayoutConstraint.activate([
            contentStack.leadingAnchor.constraint(equalTo: blurView.contentView.leadingAnchor, constant: 10),
            contentStack.trailingAnchor.constraint(equalTo: blurView.contentView.trailingAnchor, constant: -6),
            contentStack.centerYAnchor.constraint(equalTo: blurView.contentView.centerYAnchor),
            playPauseButton.widthAnchor.constraint(equalToConstant: 32),
            playPauseButton.heightAnchor.constraint(equalToConstant: 32),
            nextButton.widthAnchor.constraint(equalToConstant: 32),
            nextButton.heightAnchor.constraint(equalToConstant: 32),
            closeButton.widthAnchor.constraint(equalToConstant: 30),
            closeButton.heightAnchor.constraint(equalToConstant: 30),

            progressTrackView.leadingAnchor.constraint(equalTo: blurView.contentView.leadingAnchor),
            progressTrackView.trailingAnchor.constraint(equalTo: blurView.contentView.trailingAnchor),
            progressTrackView.bottomAnchor.constraint(equalTo: blurView.contentView.bottomAnchor),
            progressTrackView.heightAnchor.constraint(equalToConstant: 2),

            progressFillView.leadingAnchor.constraint(equalTo: progressTrackView.leadingAnchor),
            progressFillView.topAnchor.constraint(equalTo: progressTrackView.topAnchor),
            progressFillView.bottomAnchor.constraint(equalTo: progressTrackView.bottomAnchor),
            widthConstraint
        ])

        let tapGesture = UITapGestureRecognizer(target: self, action: #selector(handleCardTap))
        addGestureRecognizer(tapGesture)
    }

    private func updateHairlineBorderColor() {
        layer.borderColor = UIColor.separator.resolvedColor(with: traitCollection).cgColor
    }

    // MARK: - Actions

    @objc private func handleCardTap() {
        UIView.animate(withDuration: 0.08, animations: {
            self.transform = CGAffineTransform(scaleX: 0.985, y: 0.985)
        }) { _ in
            UIView.animate(withDuration: 0.14) {
                self.transform = .identity
            }
        }
        onTapCard?()
    }

    @objc private func handlePlayPause() {
        onTapPlayPause?()
    }

    @objc private func handleNext() {
        onTapNext?()
    }

    @objc private func handleClose() {
        onTapClose?()
    }
}

private extension UIFont {
    func withWeight(_ weight: UIFont.Weight) -> UIFont {
        let descriptor = fontDescriptor.addingAttributes([
            .traits: [UIFontDescriptor.TraitKey.weight: weight]
        ])
        return UIFont(descriptor: descriptor, size: 0)
    }
}
