import Combine
import SwiftUI
import UIKit

final class MainTabBarController: UITabBarController {

    private enum Layout {
        static let miniPlayerHeight: CGFloat = 52
        static let miniPlayerHorizontalInset: CGFloat = 12
        static let miniPlayerBottomSpacing: CGFloat = 8
        static let miniPlayerAdditionalInset: CGFloat = miniPlayerHeight + miniPlayerBottomSpacing * 2
    }

    private let miniPlayerView = MiniPlayerView()
    private var isMiniPlayerVisible = true
    private var cancellables = Set<AnyCancellable>()

    // MARK: - Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        configureAppearance()
        configureTabs()
        configureMiniPlayer()
        bindAudioPlayer()
        updateChildSafeAreaInsets()
    }

    // MARK: - Appearance (iOS 15+ Native Material)

    private func configureAppearance() {
        let tabAppearance = UITabBarAppearance()
        tabAppearance.configureWithDefaultBackground()
        tabBar.standardAppearance = tabAppearance
        if #available(iOS 15.0, *) {
            tabBar.scrollEdgeAppearance = tabAppearance
        }
        tabBar.tintColor = UIColor(named: "AccentColor") ?? .systemBlue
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

        let readerNav = makeTabNavigationController(
            rootView: BookshelfView(),
            title: "阅读",
            imageName: "book",
            selectedImageName: "book.fill",
            tag: 2
        )

        let settingsNav = makeTabNavigationController(
            rootView: SettingsView(),
            title: "设置",
            imageName: "gearshape",
            selectedImageName: "gearshape.fill",
            tag: 3
        )

        viewControllers = [videoNav, musicNav, readerNav, settingsNav]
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
        hostingController.navigationItem.largeTitleDisplayMode = .always

        let navController = UINavigationController(rootViewController: hostingController)
        navController.navigationBar.prefersLargeTitles = true
        navController.delegate = self

        let navAppearance = UINavigationBarAppearance()
        navAppearance.configureWithDefaultBackground()
        navController.navigationBar.standardAppearance = navAppearance
        navController.navigationBar.compactAppearance = navAppearance
        navController.navigationBar.scrollEdgeAppearance = navAppearance

        navController.tabBarItem = UITabBarItem(
            title: title,
            image: UIImage(systemName: imageName),
            selectedImage: UIImage(systemName: selectedImageName)
        )
        navController.tabBarItem.tag = tag

        return navController
    }

    // MARK: - Global Floating MiniPlayer

    private func configureMiniPlayer() {
        miniPlayerView.translatesAutoresizingMaskIntoConstraints = false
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

        miniPlayerView.configure(
            title: "未在播放",
            subtitle: "前往音乐页搜索或导入歌单",
            artwork: nil,
            isPlaying: false
        )

        miniPlayerView.onTapCard = { [weak self] in
            self?.presentFullPlayerModal()
        }

        miniPlayerView.onTapPlayPause = {
            AudioPlayerManager.shared.togglePlayPause()
        }

        miniPlayerView.onTapNext = {
            AudioPlayerManager.shared.playNext(userInitiated: true)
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
            } else {
                self.miniPlayerView.configure(
                    title: "未在播放",
                    subtitle: "轻点音乐页曲目开始播放",
                    artwork: nil,
                    isPlaying: false
                )
                self.miniPlayerView.setProgress(0)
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
        let fullPlayerVC = UIHostingController(rootView: FullPlayerView())
        fullPlayerVC.modalPresentationStyle = .pageSheet
        if let sheet = fullPlayerVC.sheetPresentationController {
            sheet.detents = [.large()]
            sheet.prefersGrabberVisible = true
            sheet.preferredCornerRadius = 20
        }
        present(fullPlayerVC, animated: true)
    }
}

// MARK: - UINavigationControllerDelegate

extension MainTabBarController: UINavigationControllerDelegate {
    func navigationController(
        _ navigationController: UINavigationController,
        willShow viewController: UIViewController,
        animated: Bool
    ) {
        // 当二级页面隐藏底部 TabBar 时，同步隐藏全局悬浮 MiniPlayer
        let shouldShowMiniPlayer = !viewController.hidesBottomBarWhenPushed
        setMiniPlayerVisible(shouldShowMiniPlayer, animated: animated)
    }
}
