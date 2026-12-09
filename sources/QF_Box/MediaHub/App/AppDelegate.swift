import AVFoundation
import MediaPlayer
import UIKit

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool {
        configureDatabase()
        configureAudioSession(application)
        return true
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
