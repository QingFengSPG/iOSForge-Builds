import Combine
import SwiftUI
import UIKit

final class MainTabBarController: UITabBarController {

    private enum Layout {
        static let miniPlayerHeight: CGFloat = 52
        static let miniPlayerHorizontalInset: CGFloat = 12
        static let miniPlayerBottomSpacing: CGFloat = 8
        static let miniPlayerAdditionalInset: CGFloat = miniPlayerHeight + miniPlayerBottomSpacing * 2
        static let tabDotSize: CGFloat = 3.5
    }

    private let miniPlayerView = MiniPlayerView()
    private let activeTabDotView: UIView = {
        let view = UIView()
        view.backgroundColor = AppTheme.emeraldUI
        view.layer.cornerRadius = Layout.tabDotSize / 2
        view.isUserInteractionEnabled = false
        return view
    }()

    private var splashHostingController: UIHostingController<WelcomeSplashView>?
    private var isMiniPlayerVisible = false
    private var cancellables = Set<AnyCancellable>()

    // MARK: - Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        delegate = self
        configureAppearance()
        configureTabs()
        configureMiniPlayer()
        configureTabIndicatorDot()
        bindAudioPlayer()
        updateChildSafeAreaInsets()
        presentWelcomeSplashIfNeeded()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updateActiveTabDotPosition(animated: false)
    }

    // MARK: - Appearance

    private func configureAppearance() {
        let tabAppearance = UITabBarAppearance()
        tabAppearance.configureWithOpaqueBackground()
        tabAppearance.backgroundColor = AppTheme.cardUI
        tabAppearance.shadowColor = AppTheme.hairlineUI

        let appearances = [
            tabAppearance.stackedLayoutAppearance,
            tabAppearance.inlineLayoutAppearance,
            tabAppearance.compactInlineLayoutAppearance
        ]
        for itemAppearance in appearances {
            itemAppearance.selected.iconColor = AppTheme.emeraldUI
            itemAppearance.selected.titleTextAttributes = [
                .foregroundColor: AppTheme.emeraldUI,
                .font: UIFont.systemFont(ofSize: 10.5, weight: .semibold)
            ]
            itemAppearance.selected.titlePositionAdjustment = UIOffset(horizontal: 0, vertical: -2.0)

            itemAppearance.normal.iconColor = .secondaryLabel
            itemAppearance.normal.titleTextAttributes = [
                .foregroundColor: UIColor.secondaryLabel,
                .font: UIFont.systemFont(ofSize: 10.5, weight: .medium)
            ]
            itemAppearance.normal.titlePositionAdjustment = UIOffset(horizontal: 0, vertical: -2.0)
        }

        tabBar.standardAppearance = tabAppearance
        if #available(iOS 15.0, *) {
            tabBar.scrollEdgeAppearance = tabAppearance
        }
        tabBar.tintColor = AppTheme.emeraldUI
        tabBar.unselectedItemTintColor = .secondaryLabel
    }

    // MARK: - Tabs Setup

    private func configureTabs() {
        let videoNav = makeTabNavigationController(
            rootView: VideoHomeView(),
            title: "影视",
            imageName: "film",
            selectedImageName: "film.fill",
            tag: 0
        )

        let musicNav = makeTabNavigationController(
            rootView: MusicHomeView(),
            title: "音乐",
            imageName: "music.note",
            selectedImageName: "music.note",
            tag: 1
        )

        let asmrNav = makeTabNavigationController(
            rootView: ASMRHomeView(),
            title: "小耳朵",
            imageName: "headphones",
            selectedImageName: "headphones",
            tag: 2
        )

        let readerNav = makeTabNavigationController(
            rootView: BookshelfView(),
            title: "阅读",
            imageName: "book",
            selectedImageName: "book.fill",
            tag: 3
        )

        let settingsNav = makeTabNavigationController(
            rootView: SettingsView(),
            title: "我的",
            imageName: "person",
            selectedImageName: "person.fill",
            tag: 4
        )

        viewControllers = [videoNav, musicNav, asmrNav, readerNav, settingsNav]
    }

    private func makeTabNavigationController<Content: View>(
        rootView: Content,
        title: String,
        imageName: String,
        selectedImageName: String,
        tag: Int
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

        navController.tabBarItem = UITabBarItem(
            title: title,
            image: UIImage(systemName: imageName),
            selectedImage: UIImage(systemName: selectedImageName)
        )
        navController.tabBarItem.tag = tag

        return navController
    }

    // MARK: - Active Tab Emerald Dot

    private func configureTabIndicatorDot() {
        tabBar.addSubview(activeTabDotView)
    }

    private func updateActiveTabDotPosition(animated: Bool) {
        let count = max(1, viewControllers?.count ?? 5)
        let tabWidth = tabBar.bounds.width / CGFloat(count)
        let centerX = tabWidth * (CGFloat(selectedIndex) + 0.5)
        let contentHeight = max(49.0, tabBar.bounds.height - tabBar.safeAreaInsets.bottom)
        let dotY: CGFloat = contentHeight - Layout.tabDotSize - 0.5

        let targetFrame = CGRect(
            x: centerX - Layout.tabDotSize / 2,
            y: dotY,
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
                equalTo: tabBar.topAnchor,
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
                let shouldShow = !(self.selectedTopViewControllerHidesBottomBar())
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
        if let nav = selectedViewController as? UINavigationController {
            return nav.topViewController?.hidesBottomBarWhenPushed ?? false
        }
        return selectedViewController?.hidesBottomBarWhenPushed ?? false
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
        viewControllers?.forEach { vc in
            if let nav = vc as? UINavigationController,
               let root = nav.viewControllers.first {
                root.additionalSafeAreaInsets.bottom = bottomInset
            } else {
                vc.additionalSafeAreaInsets.bottom = bottomInset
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

// MARK: - UITabBarControllerDelegate & UINavigationControllerDelegate

extension MainTabBarController: UITabBarControllerDelegate, UINavigationControllerDelegate {
    func tabBarController(_ tabBarController: UITabBarController, didSelect viewController: UIViewController) {
        updateActiveTabDotPosition(animated: true)
    }

    func navigationController(
        _ navigationController: UINavigationController,
        willShow viewController: UIViewController,
        animated: Bool
    ) {
        let isRoot = navigationController.viewControllers.first === viewController
        navigationController.setNavigationBarHidden(isRoot, animated: animated)

        let hasTrack = AudioPlayerManager.shared.currentTrack != nil
        let shouldShowMiniPlayer = hasTrack && !viewController.hidesBottomBarWhenPushed
        setMiniPlayerVisible(shouldShowMiniPlayer, animated: animated)
    }
}
