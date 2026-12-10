import AVFoundation
import MediaPlayer
import UIKit

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {

    static var orientationLock: UIInterfaceOrientationMask = .portrait

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool {
        configureDatabase()
        configureAudioSession(application)
        return true
    }

    func application(
        _ application: UIApplication,
        supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        Self.orientationLock
    }

    // MARK: - Orientation Helper (iOS 15 - 18+)

    @MainActor
    static func updateOrientation(to mask: UIInterfaceOrientationMask, preferred: UIInterfaceOrientation) {
        orientationLock = mask

        guard let windowScene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first else {
            return
        }

        if #available(iOS 16.0, *) {
            windowScene.keyWindow?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
            var topVC = windowScene.keyWindow?.rootViewController
            while let presented = topVC?.presentedViewController {
                presented.setNeedsUpdateOfSupportedInterfaceOrientations()
                topVC = presented
            }
            windowScene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { _ in }
        } else {
            UIDevice.current.setValue(preferred.rawValue, forKey: "orientation")
            UIViewController.attemptRotationToDeviceOrientation()
        }
    }

    // MARK: - UISceneSession Lifecycle

    func application(
        _ application: UIApplication,
        configurationForConnecting connectingSceneSession: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        UISceneConfiguration(
            name: "Default Configuration",
            sessionRole: connectingSceneSession.role
        )
    }

    // MARK: - Private Setup

    private func configureDatabase() {
        do {
            try DatabaseManager.shared.setup()
        } catch {
            assertionFailure("数据库初始化失败: \(error.localizedDescription)")
        }
    }

    private func configureAudioSession(_ application: UIApplication) {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default)
            try session.setActive(true)
            application.beginReceivingRemoteControlEvents()
        } catch {
            print("[AppDelegate] 音频会话配置失败: \(error.localizedDescription)")
        }
    }
}
