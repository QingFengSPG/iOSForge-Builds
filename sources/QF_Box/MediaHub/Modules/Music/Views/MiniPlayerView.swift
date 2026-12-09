import UIKit

final class MiniPlayerView: UIView {

    var onTapCard: (() -> Void)?
    var onTapPlayPause: (() -> Void)?
    var onTapNext: (() -> Void)?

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
        imageView.contentMode = .scaleAspectFit
        imageView.tintColor = .secondaryLabel
        imageView.image = UIImage(systemName: "music.note")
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
            artworkImageView.contentMode = .scaleAspectFill
            artworkImageView.image = image
        } else {
            artworkImageView.contentMode = .scaleAspectFit
            artworkImageView.image = UIImage(systemName: "music.note")
        }
    }

    func setPlaying(_ isPlaying: Bool) {
        let symbolName = isPlaying ? "pause.fill" : "play.fill"
        var config = playPauseButton.configuration
        config?.image = UIImage(systemName: symbolName)
        playPauseButton.configuration = config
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
        NSLayoutConstraint.activate([
            artworkImageView.centerXAnchor.constraint(equalTo: artworkContainer.centerXAnchor),
            artworkImageView.centerYAnchor.constraint(equalTo: artworkContainer.centerYAnchor),
            artworkImageView.widthAnchor.constraint(lessThanOrEqualTo: artworkContainer.widthAnchor, multiplier: 0.65),
            artworkImageView.heightAnchor.constraint(lessThanOrEqualTo: artworkContainer.heightAnchor, multiplier: 0.65),
            artworkContainer.widthAnchor.constraint(equalToConstant: 36),
            artworkContainer.heightAnchor.constraint(equalToConstant: 36)
        ])

        let textStack = UIStackView(arrangedSubviews: [titleLabel, subtitleLabel])
        textStack.axis = .vertical
        textStack.spacing = 1
        textStack.alignment = .fill
        textStack.translatesAutoresizingMaskIntoConstraints = false
        textStack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        textStack.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let controlsStack = UIStackView(arrangedSubviews: [playPauseButton, nextButton])
        controlsStack.axis = .horizontal
        controlsStack.spacing = 4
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
        NSLayoutConstraint.activate([
            contentStack.leadingAnchor.constraint(equalTo: blurView.contentView.leadingAnchor, constant: 10),
            contentStack.trailingAnchor.constraint(equalTo: blurView.contentView.trailingAnchor, constant: -8),
            contentStack.centerYAnchor.constraint(equalTo: blurView.contentView.centerYAnchor),
            playPauseButton.widthAnchor.constraint(equalToConstant: 36),
            playPauseButton.heightAnchor.constraint(equalToConstant: 36),
            nextButton.widthAnchor.constraint(equalToConstant: 36),
            nextButton.heightAnchor.constraint(equalToConstant: 36)
        ])

        let tapGesture = UITapGestureRecognizer(target: self, action: #selector(handleCardTap))
        addGestureRecognizer(tapGesture)
    }

    private func updateHairlineBorderColor() {
        layer.borderColor = UIColor.separator.resolvedColor(with: traitCollection).cgColor
    }

    // MARK: - Actions

    @objc private func handleCardTap() {
        onTapCard?()
    }

    @objc private func handlePlayPause() {
        onTapPlayPause?()
    }

    @objc private func handleNext() {
        onTapNext?()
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
