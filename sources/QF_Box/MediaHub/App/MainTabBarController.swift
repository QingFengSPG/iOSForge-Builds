import Combine
import SwiftUI
import UIKit

final class MainTabBarController: UIViewController {

    private enum Layout {
        static let tabBarContentHeight: CGFloat = 52
        static let miniPlayerHeight: CGFloat = 52
        static let miniPlayerHorizontalInset: CGFloat = 12
        static let miniPlayerBottomSpacing: CGFloat = 8
        static let miniPlayerAdditionalInset: CGFloat = miniPlayerHeight + miniPlayerBottomSpacing * 2
        static let tabDotSize: CGFloat = 3.5
    }

    private struct TabConfig {
        let title: String
        let imageName: String
        let selectedImageName: String
        let controller: UINavigationController
    }

    private var tabs: [TabConfig] = []
    private var selectedIndex: Int = 0
    private var activeChildController: UIViewController?

    private let contentContainerView: UIView = {
        let view = UIView()
        view.translatesAutoresizingMaskIntoConstraints = false
        view.backgroundColor = AppTheme.canvasUI
        return view
    }()

    private let bottomBarContainer: UIView = {
        let view = UIView()
        view.translatesAutoresizingMaskIntoConstraints = false
        view.backgroundColor = AppTheme.cardUI
        return view
    }()

    private let bottomBarTopHairline: UIView = {
        let view = UIView()
        view.translatesAutoresizingMaskIntoConstraints = false
        view.backgroundColor = AppTheme.hairlineUI
        return view
    }()

    private let tabButtonsStackView: UIStackView = {
        let stack = UIStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .horizontal
        stack.distribution = .fillEqually
        stack.alignment = .fill
        return stack
    }()

    private var tabButtons: [QFTabBarItemButton] = []

    private let activeTabDotView: UIView = {
        let view = UIView()
        view.backgroundColor = AppTheme.emeraldUI
        view.layer.cornerRadius = Layout.tabDotSize / 2
        view.isUserInteractionEnabled = false
        return view
    }()

    private let miniPlayerView = MiniPlayerView()
    private var splashHostingController: UIHostingController<WelcomeSplashView>?
    private var isMiniPlayerVisible = false
    private var isTabBarHidden = false
    private var cancellables = Set<AnyCancellable>()

    private var contentBottomToTabBar: NSLayoutConstraint?
    private var contentBottomToSuperview: NSLayoutConstraint?

    // MARK: - Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = AppTheme.canvasUI
        configureTabs()
        configureLayout()
        configureMiniPlayer()
        bindAudioPlayer()
        selectTab(at: 0, animated: false)
        presentWelcomeSplashIfNeeded()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updateActiveTabDotPosition(animated: false)
    }

    // MARK: - Tabs Setup

    private func configureTabs() {
        tabs = [
            TabConfig(
                title: "影视",
                imageName: "film",
                selectedImageName: "film.fill",
                controller: makeTabNavigationController(rootView: VideoHomeView(), title: "影视")
            ),
            TabConfig(
                title: "直播",
                imageName: "tv",
                selectedImageName: "tv.fill",
                controller: makeTabNavigationController(rootView: IPTVHomeView(), title: "直播")
            ),
            TabConfig(
                title: "音乐",
                imageName: "music.note",
                selectedImageName: "music.note",
                controller: makeTabNavigationController(rootView: MusicHomeView(), title: "音乐")
            ),
            TabConfig(
                title: "小耳朵",
                imageName: "headphones",
                selectedImageName: "headphones",
                controller: makeTabNavigationController(rootView: ASMRHomeView(), title: "小耳朵")
            ),
            TabConfig(
                title: "阅读",
                imageName: "book",
                selectedImageName: "book.fill",
                controller: makeTabNavigationController(rootView: BookshelfView(), title: "阅读")
            ),
            TabConfig(
                title: "我的",
                imageName: "person",
                selectedImageName: "person.fill",
                controller: makeTabNavigationController(rootView: SettingsView(), title: "我的")
            )
        ]
    }

    private func makeTabNavigationController<Content: View>(
        rootView: Content,
        title: String
    ) -> UINavigationController {
        let hostingController = UIHostingController(rootView: rootView)
        hostingController.title = title

        let navController = UINavigationController(rootViewController: hostingController)
        navController.navigationBar.prefersLargeTitles = false
        navController.setNavigationBarHidden(true, animated: false)
        navController.interactivePopGestureRecognizer?.delegate = nil
        navController.delegate = self

        let navAppearance = UINavigationBarAppearance()
        navAppearance.configureWithOpaqueBackground()
        navAppearance.backgroundColor = AppTheme.canvasUI
        navAppearance.shadowColor = .clear
        navController.navigationBar.standardAppearance = navAppearance
        navController.navigationBar.compactAppearance = navAppearance
        navController.navigationBar.scrollEdgeAppearance = navAppearance
        navController.navigationBar.tintColor = AppTheme.emeraldUI
        return navController
    }

    // MARK: - Container & 6-Tab Custom Bar

    private func configureLayout() {
        view.addSubview(contentContainerView)
        view.addSubview(bottomBarContainer)
        bottomBarContainer.addSubview(bottomBarTopHairline)
        bottomBarContainer.addSubview(tabButtonsStackView)
        bottomBarContainer.addSubview(activeTabDotView)

        let toTabBar = contentContainerView.bottomAnchor.constraint(equalTo: bottomBarContainer.topAnchor)
        let toSuperview = contentContainerView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        contentBottomToTabBar = toTabBar
        contentBottomToSuperview = toSuperview

        NSLayoutConstraint.activate([
            contentContainerView.topAnchor.constraint(equalTo: view.topAnchor),
            contentContainerView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            contentContainerView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            toTabBar,

            bottomBarContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            bottomBarContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            bottomBarContainer.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            bottomBarTopHairline.topAnchor.constraint(equalTo: bottomBarContainer.topAnchor),
            bottomBarTopHairline.leadingAnchor.constraint(equalTo: bottomBarContainer.leadingAnchor),
            bottomBarTopHairline.trailingAnchor.constraint(equalTo: bottomBarContainer.trailingAnchor),
            bottomBarTopHairline.heightAnchor.constraint(equalToConstant: 0.5),

            tabButtonsStackView.topAnchor.constraint(equalTo: bottomBarContainer.topAnchor),
            tabButtonsStackView.leadingAnchor.constraint(equalTo: bottomBarContainer.leadingAnchor, constant: 4),
            tabButtonsStackView.trailingAnchor.constraint(equalTo: bottomBarContainer.trailingAnchor, constant: -4),
            tabButtonsStackView.heightAnchor.constraint(equalToConstant: Layout.tabBarContentHeight),
            tabButtonsStackView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor)
        ])

        for (index, tab) in tabs.enumerated() {
            let button = QFTabBarItemButton(
                title: tab.title,
                normalImage: UIImage(systemName: tab.imageName),
                selectedImage: UIImage(systemName: tab.selectedImageName)
            )
            button.tag = index
            button.addTarget(self, action: #selector(handleTabTapped(_:)), for: .touchUpInside)
            tabButtons.append(button)
            tabButtonsStackView.addArrangedSubview(button)
        }
    }

    @objc private func handleTabTapped(_ sender: QFTabBarItemButton) {
        let index = sender.tag
        if index == selectedIndex {
            tabs[index].controller.popToRootViewController(animated: true)
            return
        }
        selectTab(at: index, animated: true)
    }

    private func selectTab(at index: Int, animated: Bool) {
        guard tabs.indices.contains(index) else { return }
        selectedIndex = index

        let targetNav = tabs[index].controller
        if activeChildController !== targetNav {
            if let current = activeChildController {
                current.willMove(toParent: nil)
                current.view.removeFromSuperview()
                current.removeFromParent()
            }

            addChild(targetNav)
            targetNav.view.translatesAutoresizingMaskIntoConstraints = false
            contentContainerView.addSubview(targetNav.view)
            NSLayoutConstraint.activate([
                targetNav.view.topAnchor.constraint(equalTo: contentContainerView.topAnchor),
                targetNav.view.bottomAnchor.constraint(equalTo: contentContainerView.bottomAnchor),
                targetNav.view.leadingAnchor.constraint(equalTo: contentContainerView.leadingAnchor),
                targetNav.view.trailingAnchor.constraint(equalTo: contentContainerView.trailingAnchor)
            ])
            targetNav.didMove(toParent: self)
            activeChildController = targetNav
        }

        for (idx, button) in tabButtons.enumerated() {
            button.setSelected(idx == index)
        }

        let topVC = targetNav.topViewController
        let shouldHideBar = topVC?.hidesBottomBarWhenPushed ?? false
        setBottomBarHidden(shouldHideBar, animated: false)

        let hasTrack = AudioPlayerManager.shared.currentTrack != nil
        setMiniPlayerVisible(hasTrack && !shouldHideBar, animated: false)

        updateActiveTabDotPosition(animated: animated)
    }

    private func setBottomBarHidden(_ hidden: Bool, animated: Bool) {
        guard isTabBarHidden != hidden else { return }
        isTabBarHidden = hidden

        contentBottomToTabBar?.isActive = !hidden
        contentBottomToSuperview?.isActive = hidden

        let apply = {
            self.bottomBarContainer.alpha = hidden ? 0 : 1
            self.bottomBarContainer.isUserInteractionEnabled = !hidden
            self.view.layoutIfNeeded()
        }

        if animated {
            UIView.animate(withDuration: 0.2, delay: 0, options: [.curveEaseInOut], animations: apply)
        } else {
            apply()
        }
    }

    private func updateActiveTabDotPosition(animated: Bool) {
        guard tabButtons.indices.contains(selectedIndex) else { return }
        bottomBarContainer.layoutIfNeeded()
        let selectedButton = tabButtons[selectedIndex]
        let buttonFrame = selectedButton.convert(selectedButton.bounds, to: bottomBarContainer)
        let targetFrame = CGRect(
            x: buttonFrame.midX - Layout.tabDotSize / 2,
            y: Layout.tabBarContentHeight - Layout.tabDotSize - 2.0,
            width: Layout.tabDotSize,
            height: Layout.tabDotSize
        )

        if animated {
            UIView.animate(withDuration: 0.2, delay: 0, options: [.curveEaseInOut]) {
                self.activeTabDotView.frame = targetFrame
            }
        } else {
            activeTabDotView.frame = targetFrame
        }
    }

    // MARK: - Global Floating MiniPlayer

    private func configureMiniPlayer() {
        miniPlayerView.translatesAutoresizingMaskIntoConstraints = false
        miniPlayerView.alpha = 0
        miniPlayerView.isUserInteractionEnabled = false
        view.addSubview(miniPlayerView)

        NSLayoutConstraint.activate([
            miniPlayerView.leadingAnchor.constraint(
                equalTo: view.leadingAnchor,
                constant: Layout.miniPlayerHorizontalInset
            ),
            miniPlayerView.trailingAnchor.constraint(
                equalTo: view.trailingAnchor,
                constant: -Layout.miniPlayerHorizontalInset
            ),
            miniPlayerView.bottomAnchor.constraint(
                equalTo: bottomBarContainer.topAnchor,
                constant: -Layout.miniPlayerBottomSpacing
            ),
            miniPlayerView.heightAnchor.constraint(equalToConstant: Layout.miniPlayerHeight)
        ])

        miniPlayerView.onTapCard = { [weak self] in
            self?.presentFullPlayerModal()
        }

        miniPlayerView.onTapPlayPause = {
            AudioPlayerManager.shared.togglePlayPause()
        }

        miniPlayerView.onTapNext = {
            AudioPlayerManager.shared.playNext(userInitiated: true)
        }

        miniPlayerView.onTapClose = {
            AudioPlayerManager.shared.stopAndClear()
        }

        NotificationCenter.default.addObserver(
            forName: Notification.Name("QFOpenFullMusicPlayer"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.presentFullPlayerModal()
            }
        }
    }

    private func bindAudioPlayer() {
        let player = AudioPlayerManager.shared

        Publishers.CombineLatest3(
            player.$currentTrack,
            player.$isPlaying,
            player.$currentArtwork
        )
        .receive(on: RunLoop.main)
        .sink { [weak self] track, isPlaying, artwork in
            guard let self else { return }
            if let track {
                self.miniPlayerView.configure(
                    title: track.name,
                    subtitle: track.artist,
                    artwork: artwork,
                    isPlaying: isPlaying
                )
                let shouldShow = !self.selectedTopViewControllerHidesBottomBar()
                self.setMiniPlayerVisible(shouldShow, animated: true)
            } else {
                self.miniPlayerView.setProgress(0)
                self.setMiniPlayerVisible(false, animated: true)
            }
        }
        .store(in: &cancellables)

        Publishers.CombineLatest(player.$currentTime, player.$duration)
            .receive(on: RunLoop.main)
            .sink { [weak self] currentTime, duration in
                guard let self else { return }
                let ratio = duration > 0 ? CGFloat(currentTime / duration) : 0
                self.miniPlayerView.setProgress(ratio)
            }
            .store(in: &cancellables)
    }

    private func selectedTopViewControllerHidesBottomBar() -> Bool {
        guard tabs.indices.contains(selectedIndex) else { return false }
        return tabs[selectedIndex].controller.topViewController?.hidesBottomBarWhenPushed ?? false
    }

    func setMiniPlayerVisible(_ visible: Bool, animated: Bool = true) {
        guard isMiniPlayerVisible != visible else { return }
        isMiniPlayerVisible = visible
        updateChildSafeAreaInsets()

        let changes = {
            self.miniPlayerView.alpha = visible ? 1 : 0
            self.miniPlayerView.isUserInteractionEnabled = visible
        }

        if animated {
            UIView.animate(withDuration: 0.22, delay: 0, options: [.curveEaseInOut], animations: changes)
        } else {
            changes()
        }
    }

    private func updateChildSafeAreaInsets() {
        let bottomInset = isMiniPlayerVisible ? Layout.miniPlayerAdditionalInset : 0
        for tab in tabs {
            if let root = tab.controller.viewControllers.first {
                root.additionalSafeAreaInsets.bottom = bottomInset
            }
        }
    }

    private func presentFullPlayerModal() {
        guard presentedViewController == nil else { return }
        let fullPlayerVC = UIHostingController(rootView: FullPlayerView())
        fullPlayerVC.modalPresentationStyle = .fullScreen
        fullPlayerVC.modalTransitionStyle = .coverVertical
        present(fullPlayerVC, animated: true)
    }

    // MARK: - Opening Welcome Splash

    private func presentWelcomeSplashIfNeeded() {
        let splashView = WelcomeSplashView { [weak self] in
            guard let self, let splashVC = self.splashHostingController else { return }
            splashVC.willMove(toParent: nil)
            splashVC.view.removeFromSuperview()
            splashVC.removeFromParent()
            self.splashHostingController = nil
        }

        let host = UIHostingController(rootView: splashView)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        addChild(host)
        view.addSubview(host.view)

        NSLayoutConstraint.activate([
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])

        host.didMove(toParent: self)
        splashHostingController = host
    }
}

// MARK: - UINavigationControllerDelegate

extension MainTabBarController: UINavigationControllerDelegate {
    func navigationController(
        _ navigationController: UINavigationController,
        willShow viewController: UIViewController,
        animated: Bool
    ) {
        let isRoot = navigationController.viewControllers.first === viewController
        navigationController.setNavigationBarHidden(isRoot, animated: animated)

        let hidesBar = viewController.hidesBottomBarWhenPushed
        setBottomBarHidden(hidesBar, animated: animated)

        let hasTrack = AudioPlayerManager.shared.currentTrack != nil
        setMiniPlayerVisible(hasTrack && !hidesBar, animated: animated)
    }
}

// MARK: - Custom 6-Slot Tab Bar Button

private final class QFTabBarItemButton: UIControl {
    private let normalImage: UIImage?
    private let selectedImage: UIImage?

    private let iconImageView: UIImageView = {
        let imageView = UIImageView()
        imageView.translatesAutoresizingMaskIntoConstraints = false
        imageView.contentMode = .scaleAspectFit
        imageView.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 18, weight: .medium)
        return imageView
    }()

    private let titleLabel: UILabel = {
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.textAlignment = .center
        label.font = UIFont.systemFont(ofSize: 10, weight: .medium)
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.85
        return label
    }()

    init(title: String, normalImage: UIImage?, selectedImage: UIImage?) {
        self.normalImage = normalImage
        self.selectedImage = selectedImage ?? normalImage
        super.init(frame: .zero)
        titleLabel.text = title
        setupUI()
        setSelected(false)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupUI() {
        addSubview(iconImageView)
        addSubview(titleLabel)

        NSLayoutConstraint.activate([
            iconImageView.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            iconImageView.centerXAnchor.constraint(equalTo: centerXAnchor),
            iconImageView.widthAnchor.constraint(equalToConstant: 24),
            iconImageView.heightAnchor.constraint(equalToConstant: 22),

            titleLabel.topAnchor.constraint(equalTo: iconImageView.bottomAnchor, constant: 2),
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            titleLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2)
        ])
    }

    func setSelected(_ selected: Bool) {
        iconImageView.image = selected ? selectedImage : normalImage
        iconImageView.tintColor = selected ? AppTheme.emeraldUI : .secondaryLabel
        titleLabel.textColor = selected ? AppTheme.emeraldUI : .secondaryLabel
        titleLabel.font = UIFont.systemFont(ofSize: 10, weight: selected ? .semibold : .medium)
    }
}
