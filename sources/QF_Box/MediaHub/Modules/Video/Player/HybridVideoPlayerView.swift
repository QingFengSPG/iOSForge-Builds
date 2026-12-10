import AVFoundation
import AVKit
import GRDB
import MediaPlayer
import SwiftUI
import UIKit
import WebKit

#if canImport(KSPlayer)
import KSPlayer
#endif

// MARK: - Player Backend & Sleep Timer

enum VideoEngineBackend: String {
    case avPlayer = "AVPlayer"
    case ksPlayer = "KSPlayer"
    case webEmbed = "WebPlayer"

    static func requiresFallback(for url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        let scheme = url.scheme?.lowercased() ?? ""
        let unsupportedExtensions: Set<String> = ["mkv", "flv", "avi", "rmvb", "wmv", "f4v", "mpg", "mpeg"]
        let unsupportedSchemes: Set<String> = ["rtmp", "rtsp"]
        return unsupportedExtensions.contains(ext) || unsupportedSchemes.contains(scheme)
    }

    static func isWebSharePage(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        let path = url.path.lowercased()
        if ["html", "htm", "php", "asp", "aspx", "jsp"].contains(ext) {
            return true
        }
        if ext.isEmpty && (path.contains("/share/") || path.contains("/play/") || path.contains("/player")) {
            return true
        }
        return false
    }
}

enum FullscreenOrientationPreference: String, Sendable {
    case auto
    case landscape
    case portrait
}

enum SleepTimerOption: Equatable {
    case off
    case minutes(Int)
    case endOfEpisode

    var label: String {
        switch self {
        case .off: return "关闭定时"
        case .minutes(let min): return "\(min) 分钟后关闭"
        case .endOfEpisode: return "播完本集暂停"
        }
    }
}

// MARK: - Global Active Video Playback Coordinator (Prevents Overlapping Players)

@MainActor
private final class ActiveVideoPlaybackCoordinator {
    static let shared = ActiveVideoPlaybackCoordinator()
    private weak var activeViewModel: HybridVideoPlayerViewModel?

    func claimActive(_ viewModel: HybridVideoPlayerViewModel) {
        if let previous = activeViewModel, previous !== viewModel {
            previous.cleanupOnDismiss()
        }
        activeViewModel = viewModel
    }

    func releaseIfActive(_ viewModel: HybridVideoPlayerViewModel) {
        if activeViewModel === viewModel {
            activeViewModel = nil
        }
    }
}

// MARK: - Player ViewModel

@MainActor
final class HybridVideoPlayerViewModel: ObservableObject {
    let detail: VideoDetail
    @Published private(set) var playSource: VideoPlaySource

    @Published var currentEpisodeIndex: Int
    @Published private(set) var isPlaying: Bool = false
    @Published private(set) var isBuffering: Bool = false
    @Published private(set) var currentTime: TimeInterval = 0
    @Published private(set) var duration: TimeInterval = 0
    @Published var playbackRate: Float = 1.0
    @Published var isLongPressSpeedActive: Bool = false
    @Published var introSkipSec: Double = 0
    @Published private(set) var backend: VideoEngineBackend = .avPlayer
    @Published private(set) var hudMessage: String?
    @Published private(set) var errorMessage: String?
    @Published private(set) var isPiPSupported: Bool = AVPictureInPictureController.isPictureInPictureSupported()
    @Published private(set) var isPiPReady: Bool = false
    @Published private(set) var isPiPActive: Bool = false
    @Published private(set) var hasLoadedInitialEpisode: Bool = false
    @Published private(set) var naturalVideoSize: CGSize = .zero
    @Published var fullscreenPreference: FullscreenOrientationPreference = .auto

    var prefersPortraitFullscreen: Bool {
        switch fullscreenPreference {
        case .portrait:
            return true
        case .landscape:
            return false
        case .auto:
            return naturalVideoSize.height > naturalVideoSize.width * 1.05
        }
    }

    // 定时关闭状态
    @Published private(set) var sleepTimerOption: SleepTimerOption = .off
    @Published private(set) var sleepTimerRemainingSec: Int = 0

    fileprivate let avPlayer = AVPlayer()
    private var pipController: AVPictureInPictureController?
    private var pipPossibleObservation: NSKeyValueObservation?
    private var pipActiveObservation: NSKeyValueObservation?
    private var pipDelegateBridge: PiPDelegateBridge?
    private weak var currentPiPLayer: AVPlayerLayer?
    private var timeObserverToken: Any?
    private var statusObservation: NSKeyValueObservation?
    private var durationObservation: NSKeyValueObservation?
    private var presentationSizeObservation: NSKeyValueObservation?
    private var bufferEmptyObservation: NSKeyValueObservation?
    private var likelyKeepUpObservation: NSKeyValueObservation?
    private var endObserver: NSObjectProtocol?

    private var isScrubbing = false
    private var lastSavedRecordTime: TimeInterval = 0
    private var hudDismissTask: Task<Void, Never>?
    private var sleepTimerTask: Task<Void, Never>?
    private var episodeResolveTask: Task<Void, Never>?
    private var pendingInitialSeekTime: TimeInterval?
    private var hasRetriedAVPlayerWithHeaders = false

    var customHTTPHeaders: [String: String]?
    var episodeURLResolver: ((_ episodeIndex: Int, _ episode: VideoEpisode) async throws -> String)?

    var currentEpisode: VideoEpisode? {
        guard playSource.episodes.indices.contains(currentEpisodeIndex) else { return nil }
        return playSource.episodes[currentEpisodeIndex]
    }

    init(detail: VideoDetail, playSource: VideoPlaySource, initialEpisodeIndex: Int = 0) {
        self.detail = detail
        self.playSource = playSource
        self.currentEpisodeIndex = max(0, min(initialEpisodeIndex, max(0, playSource.episodes.count - 1)))
        setupTimeObserver()
        ActiveVideoPlaybackCoordinator.shared.claimActive(self)
    }

    // MARK: - Lifecycle & Episode Control

    func startIfNeeded(autoPlay: Bool = true) async {
        guard !hasLoadedInitialEpisode else { return }
        hasLoadedInitialEpisode = true

        if AudioPlayerManager.shared.isPlaying {
            AudioPlayerManager.shared.pause()
        }

        var resumePosition: TimeInterval?
        let recordId = detail.id
        if !detail.sourceId.hasPrefix("secret_"),
           !detail.sourceId.hasPrefix("iptv_"),
           let record = try? await DatabaseManager.shared.read({ db in
               try VideoRecord.fetchOne(db, key: recordId)
           }) {
            introSkipSec = record.introSkipSec
            if record.lastEpisodeIndex >= 0 && record.lastEpisodeIndex < playSource.episodes.count {
                currentEpisodeIndex = record.lastEpisodeIndex
                if record.lastPositionSec > 5 {
                    resumePosition = record.lastPositionSec
                }
            }
        }

        if autoPlay && !playSource.episodes.isEmpty {
            loadEpisode(at: currentEpisodeIndex, initialSeek: resumePosition)
        }
    }

    func switchPlaySource(_ newSource: VideoPlaySource, episodeIndex: Int) {
        playSource = newSource
        loadEpisode(at: episodeIndex)
    }

    func loadEpisode(at index: Int, initialSeek: TimeInterval? = nil) {
        guard playSource.episodes.indices.contains(index) else { return }
        ActiveVideoPlaybackCoordinator.shared.claimActive(self)
        if AudioPlayerManager.shared.isPlaying {
            AudioPlayerManager.shared.pause()
        }
        saveWatchProgress(force: true)

        episodeResolveTask?.cancel()
        episodeResolveTask = nil
        hasLoadedInitialEpisode = true
        currentEpisodeIndex = index
        errorMessage = nil
        isBuffering = true
        currentTime = 0
        duration = 0
        naturalVideoSize = .zero
        hasRetriedAVPlayerWithHeaders = false

        let episode = playSource.episodes[index]
        let rawURLString = episode.url.trimmingCharacters(in: .whitespacesAndNewlines)

        if (rawURLString.isEmpty || rawURLString.hasPrefix("hg://")), let resolver = episodeURLResolver {
            cleanupAVPlayerObservers()
            avPlayer.pause()
            avPlayer.replaceCurrentItem(with: nil)

            episodeResolveTask = Task { [weak self] in
                guard let self else { return }
                do {
                    let resolvedString = try await resolver(index, episode)
                    guard !Task.isCancelled, self.currentEpisodeIndex == index else { return }
                    let cleaned = resolvedString.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard let resolvedURL = URL(string: cleaned) else {
                        self.isBuffering = false
                        self.errorMessage = "无效的视频播放地址"
                        return
                    }
                    var updatedEpisodes = self.playSource.episodes
                    if updatedEpisodes.indices.contains(index) {
                        updatedEpisodes[index] = VideoEpisode(
                            index: episode.index,
                            title: episode.title,
                            url: cleaned
                        )
                        self.playSource = VideoPlaySource(name: self.playSource.name, episodes: updatedEpisodes)
                    }
                    self.beginPlaybackForResolvedURL(resolvedURL, initialSeek: initialSeek)
                } catch {
                    guard !Task.isCancelled, self.currentEpisodeIndex == index else { return }
                    self.isBuffering = false
                    self.isPlaying = false
                    self.errorMessage = error.localizedDescription
                }
            }
            return
        }

        guard let url = URL(string: rawURLString) else {
            isBuffering = false
            errorMessage = "无效的视频播放地址"
            return
        }

        beginPlaybackForResolvedURL(url, initialSeek: initialSeek)
    }

    private func beginPlaybackForResolvedURL(_ url: URL, initialSeek: TimeInterval?) {
        if let initialSeek, initialSeek > 0 {
            pendingInitialSeekTime = initialSeek
        } else if introSkipSec > 0 {
            pendingInitialSeekTime = introSkipSec
        } else {
            pendingInitialSeekTime = nil
        }

        if VideoEngineBackend.isWebSharePage(url) {
            switchToWebEmbed(url: url)
        } else if VideoEngineBackend.requiresFallback(for: url) {
            switchToKSPlayer(url: url)
        } else {
            startAVPlayer(url: url, useCustomHeaders: customHTTPHeaders != nil)
        }
    }

    func playNextEpisode() {
        let nextIndex = currentEpisodeIndex + 1
        guard playSource.episodes.indices.contains(nextIndex) else { return }
        loadEpisode(at: nextIndex)
    }

    func togglePlayPause() {
        if backend == .avPlayer {
            if isPlaying {
                avPlayer.pause()
                isPlaying = false
                saveWatchProgress(force: true)
            } else {
                if AudioPlayerManager.shared.isPlaying {
                    AudioPlayerManager.shared.pause()
                }
                activateVideoAudioSession()
                avPlayer.play()
                avPlayer.rate = isLongPressSpeedActive ? 2.0 : playbackRate
                isPlaying = true
            }
        } else {
            isPlaying.toggle()
        }
    }

    func pausePlayback() {
        if backend == .avPlayer {
            avPlayer.pause()
        }
        isPlaying = false
        saveWatchProgress(force: true)
    }

    func setPlaybackRate(_ rate: Float) {
        playbackRate = rate
        if backend == .avPlayer && isPlaying && !isLongPressSpeedActive {
            avPlayer.rate = rate
        }
        showHUD("\(String(format: "%.2g", rate))x 倍速")
    }

    func setLongPress2x(_ active: Bool) {
        guard isLongPressSpeedActive != active else { return }
        isLongPressSpeedActive = active
        if backend == .avPlayer && isPlaying {
            avPlayer.rate = active ? 2.0 : playbackRate
        }
    }

    func beginScrubbing() {
        isScrubbing = true
    }

    func endScrubbing(at targetTime: TimeInterval) {
        isScrubbing = false
        seek(to: targetTime)
    }

    func seekBy(_ deltaSeconds: TimeInterval) {
        let target = currentTime + deltaSeconds
        seek(to: target)
        let prefix = deltaSeconds >= 0 ? "快进" : "快退"
        showHUD("\(prefix) \(Int(abs(deltaSeconds))) 秒")
    }

    func seek(to seconds: TimeInterval) {
        let clamped = max(0, duration > 0 ? min(seconds, duration) : seconds)
        currentTime = clamped
        if backend == .avPlayer {
            let cm = CMTime(seconds: clamped, preferredTimescale: 600)
            avPlayer.seek(to: cm, toleranceBefore: .zero, toleranceAfter: .zero)
        }
    }

    func setIntroSkipSeconds(_ seconds: Double) {
        introSkipSec = max(0, seconds)
        saveWatchProgress(force: true)
        if introSkipSec > 0 {
            showHUD("已设置跳过片头 \(Int(introSkipSec)) 秒")
        } else {
            showHUD("已关闭自动跳过片头")
        }
    }

    // MARK: - Sleep Timer

    func setSleepTimer(_ option: SleepTimerOption) {
        sleepTimerTask?.cancel()
        sleepTimerTask = nil
        sleepTimerOption = option

        switch option {
        case .off:
            sleepTimerRemainingSec = 0
            showHUD("已取消定时关闭")
        case .endOfEpisode:
            sleepTimerRemainingSec = 0
            showHUD("将在本集播完后自动暂停")
        case .minutes(let mins):
            let totalSec = max(1, mins) * 60
            sleepTimerRemainingSec = totalSec
            showHUD("将在 \(mins) 分钟后暂停播放")

            sleepTimerTask = Task { [weak self] in
                while let self, !Task.isCancelled, self.sleepTimerRemainingSec > 0 {
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    guard !Task.isCancelled else { return }
                    self.sleepTimerRemainingSec -= 1
                    if self.sleepTimerRemainingSec <= 0 {
                        self.sleepTimerOption = .off
                        self.pausePlayback()
                        self.showHUD("定时时间到，已暂停播放", autoDismissAfter: 2.5)
                        return
                    }
                }
            }
        }
    }

    // MARK: - PiP & HUD

    func configurePiP(with playerLayer: AVPlayerLayer) {
        guard AVPictureInPictureController.isPictureInPictureSupported() else {
            if isPiPSupported { isPiPSupported = false }
            if isPiPReady { isPiPReady = false }
            return
        }
        if !isPiPSupported {
            isPiPSupported = true
        }

        if let existing = pipController, existing.isPictureInPictureActive {
            return
        }

        if currentPiPLayer === playerLayer, let existing = pipController {
            let ready = existing.isPictureInPicturePossible
            if isPiPReady != ready {
                isPiPReady = ready
            }
            return
        }

        cleanupPiPObservers()
        currentPiPLayer = playerLayer

        guard let controller = AVPictureInPictureController(playerLayer: playerLayer) else {
            pipController = nil
            if isPiPReady { isPiPReady = false }
            return
        }
        if #available(iOS 14.2, *) {
            // 仅由播控按钮手动触发画中画，避免切换全屏或返回页面时系统自动弹出画中画
            controller.canStartPictureInPictureAutomaticallyFromInline = false
        }

        let bridge = PiPDelegateBridge(viewModel: self)
        controller.delegate = bridge
        pipDelegateBridge = bridge
        pipController = controller

        pipPossibleObservation = controller.observe(\.isPictureInPicturePossible, options: [.initial, .new]) { [weak self] pip, _ in
            let possible = pip.isPictureInPicturePossible
            Task { @MainActor [weak self] in
                guard let self, self.isPiPReady != possible else { return }
                self.isPiPReady = possible
            }
        }
        pipActiveObservation = controller.observe(\.isPictureInPictureActive, options: [.initial, .new]) { [weak self] pip, _ in
            let active = pip.isPictureInPictureActive
            Task { @MainActor [weak self] in
                guard let self, self.isPiPActive != active else { return }
                self.isPiPActive = active
            }
        }
    }

    func togglePiP() {
        guard backend == .avPlayer else {
            showHUD("当前播放内核暂不支持画中画")
            return
        }
        guard AVPictureInPictureController.isPictureInPictureSupported() else {
            showHUD("当前设备不支持画中画")
            return
        }

        activateVideoAudioSession()

        if let layer = currentPiPLayer, pipController == nil {
            configurePiP(with: layer)
        }

        guard let pipController else {
            showHUD("画中画初始化中，请稍候重试")
            return
        }

        if pipController.isPictureInPictureActive {
            pipController.stopPictureInPicture()
            return
        }

        if !isPlaying {
            avPlayer.play()
            avPlayer.rate = isLongPressSpeedActive ? 2.0 : playbackRate
            isPlaying = true
        }

        if pipController.isPictureInPicturePossible {
            pipController.startPictureInPicture()
        } else {
            showHUD("请等待视频画面就绪后再试")
        }
    }

    func stopPiP() {
        if let pipController, pipController.isPictureInPictureActive {
            pipController.stopPictureInPicture()
        }
    }

    fileprivate func handlePiPWillStart() {
        if !isPiPActive {
            isPiPActive = true
        }
    }

    fileprivate func handlePiPDidStop() {
        if isPiPActive {
            isPiPActive = false
        }
        if backend == .avPlayer {
            let actuallyPlaying = (avPlayer.timeControlStatus != .paused)
            if isPlaying != actuallyPlaying {
                isPlaying = actuallyPlaying
            }
        }
    }

    fileprivate func handlePiPFailed(_ message: String) {
        isPiPActive = false
        showHUD("画中画启动失败：\(message)", autoDismissAfter: 2.2)
    }

    private func cleanupPiPObservers() {
        pipPossibleObservation?.invalidate()
        pipPossibleObservation = nil
        pipActiveObservation?.invalidate()
        pipActiveObservation = nil
        pipController?.delegate = nil
        pipDelegateBridge = nil
        pipController = nil
        if isPiPReady { isPiPReady = false }
        if isPiPActive { isPiPActive = false }
    }

    private func activateVideoAudioSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .moviePlayback, options: [])
        try? session.setActive(true)
    }

    func showHUD(_ text: String, autoDismissAfter: TimeInterval = 1.5) {
        hudMessage = text
        hudDismissTask?.cancel()
        if autoDismissAfter > 0 {
            hudDismissTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(autoDismissAfter * 1_000_000_000))
                guard !Task.isCancelled else { return }
                self?.hudMessage = nil
            }
        }
    }

    func clearHUD() {
        hudDismissTask?.cancel()
        hudMessage = nil
    }

    func retryCurrentEpisode() {
        loadEpisode(at: currentEpisodeIndex)
    }

    func forceWebEmbedCurrentEpisode() {
        guard let ep = currentEpisode,
              let url = URL(string: ep.url.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return
        }
        errorMessage = nil
        switchToWebEmbed(url: url)
    }

    func cleanupOnDismiss() {
        episodeResolveTask?.cancel()
        episodeResolveTask = nil
        sleepTimerTask?.cancel()
        sleepTimerTask = nil
        saveWatchProgress(force: true)
        if let pipController, pipController.isPictureInPictureActive {
            pipController.stopPictureInPicture()
        }
        cleanupPiPObservers()
        currentPiPLayer = nil
        cleanupAVPlayerObservers()
        avPlayer.pause()
        avPlayer.replaceCurrentItem(with: nil)
        if let token = timeObserverToken {
            avPlayer.removeTimeObserver(token)
            timeObserverToken = nil
        }
        if isPlaying {
            isPlaying = false
        }
        ActiveVideoPlaybackCoordinator.shared.releaseIfActive(self)
    }

    // MARK: - Private AVPlayer & Fallbacks

    private func startAVPlayer(url: URL, useCustomHeaders: Bool = false) {
        backend = .avPlayer
        activateVideoAudioSession()
        cleanupAVPlayerObservers()

        let item: AVPlayerItem
        if useCustomHeaders || customHTTPHeaders != nil {
            var headers = customHTTPHeaders ?? [:]
            if headers["User-Agent"] == nil {
                headers["User-Agent"] = NetworkClient.defaultUserAgent
            }
            let asset = AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
            item = AVPlayerItem(asset: asset)
        } else {
            item = AVPlayerItem(url: url)
        }

        observeAVPlayerItem(item, sourceURL: url)
        avPlayer.replaceCurrentItem(with: item)
        avPlayer.play()
        if playbackRate != 1.0 {
            avPlayer.rate = playbackRate
        }
        isPlaying = true
    }

    private func switchToKSPlayer(url: URL) {
        cleanupAVPlayerObservers()
        avPlayer.pause()
        avPlayer.replaceCurrentItem(with: nil)
        backend = .ksPlayer
        isPiPReady = false
        isPiPActive = false

        #if canImport(KSPlayer)
        isBuffering = false
        isPlaying = true
        showHUD("已切换 KSPlayer 软解引擎")
        #else
        isBuffering = false
        isPlaying = false
        let ext = url.pathExtension.isEmpty ? "非标流" : url.pathExtension.uppercased()
        errorMessage = "当前格式（\(ext)）暂不支持硬解，请切换其它线路或尝试网页模式"
        #endif
    }

    private func switchToWebEmbed(url: URL) {
        cleanupAVPlayerObservers()
        avPlayer.pause()
        avPlayer.replaceCurrentItem(with: nil)
        backend = .webEmbed
        isPiPReady = false
        isPiPActive = false
        isBuffering = false
        isPlaying = true
        showHUD("已切换网页播放线路")
    }

    private func handleAVPlayerFailure(error: Error?, url: URL) {
        let nsError = error as NSError?
        let isNetworkError = nsError?.domain == NSURLErrorDomain

        if !hasRetriedAVPlayerWithHeaders &&
            nsError?.code != NSURLErrorCannotFindHost &&
            nsError?.code != NSURLErrorNotConnectedToInternet {
            hasRetriedAVPlayerWithHeaders = true
            startAVPlayer(url: url, useCustomHeaders: true)
            return
        }

        if isNetworkError {
            isBuffering = false
            isPlaying = false
            let host = url.host ?? "媒体服务器"
            let detailDesc = nsError?.localizedDescription ?? "网络连接失败"
            errorMessage = "无法连接 \(host)：\(detailDesc)"
            return
        }

        Task { @MainActor [weak self] in
            guard let self else { return }
            if let (data, _) = try? await NetworkClient.shared.requestData(url: url, timeout: 5),
               let prefix = String(data: data.prefix(256), encoding: .utf8)?.lowercased(),
               prefix.contains("<html") || prefix.contains("<!doctype") {
                self.switchToWebEmbed(url: url)
                return
            }

            #if canImport(KSPlayer)
            self.switchToKSPlayer(url: url)
            #else
            self.isBuffering = false
            self.isPlaying = false
            let reason = error?.localizedDescription ?? "视频流加载或解码失败"
            self.errorMessage = "播放失败：\(reason)"
            #endif
        }
    }

    private func setupTimeObserver() {
        let interval = CMTime(seconds: 0.5, preferredTimescale: 600)
        timeObserverToken = avPlayer.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] cmTime in
            Task { @MainActor [weak self] in
                guard let self, self.backend == .avPlayer, !self.isScrubbing else { return }
                let sec = CMTimeGetSeconds(cmTime)
                guard sec.isFinite else { return }
                self.currentTime = max(0, sec)
                if abs(self.currentTime - self.lastSavedRecordTime) >= 5 {
                    self.saveWatchProgress(force: false)
                }
            }
        }
    }

    private func observeAVPlayerItem(_ item: AVPlayerItem, sourceURL: URL) {
        statusObservation = item.observe(\.status, options: [.initial, .new]) { [weak self] observed, _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch observed.status {
                case .readyToPlay:
                    self.isBuffering = false
                    let dur = CMTimeGetSeconds(observed.duration)
                    if dur.isFinite && dur > 0 {
                        self.duration = dur
                    }
                    let size = observed.presentationSize
                    if size.width > 0 && size.height > 0 {
                        self.naturalVideoSize = size
                    }
                    if let pendingSeek = self.pendingInitialSeekTime {
                        self.pendingInitialSeekTime = nil
                        if dur <= 0 || pendingSeek < dur - 5 {
                            self.seek(to: pendingSeek)
                            if pendingSeek == self.introSkipSec && self.introSkipSec > 0 {
                                self.showHUD("已自动跳过片头 \(Int(self.introSkipSec)) 秒")
                            }
                        }
                    }
                case .failed:
                    self.handleAVPlayerFailure(error: observed.error, url: sourceURL)
                case .unknown:
                    break
                @unknown default:
                    break
                }
            }
        }

        durationObservation = item.observe(\.duration, options: [.new]) { [weak self] observed, _ in
            Task { @MainActor [weak self] in
                let dur = CMTimeGetSeconds(observed.duration)
                if dur.isFinite && dur > 0 {
                    self?.duration = dur
                }
            }
        }

        presentationSizeObservation = item.observe(\.presentationSize, options: [.initial, .new]) { [weak self] observed, _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let size = observed.presentationSize
                if size.width > 0 && size.height > 0 {
                    self.naturalVideoSize = size
                }
            }
        }

        bufferEmptyObservation = item.observe(\.isPlaybackBufferEmpty, options: [.new]) { [weak self] observed, _ in
            Task { @MainActor [weak self] in
                if observed.isPlaybackBufferEmpty {
                    self?.isBuffering = true
                }
            }
        }

        likelyKeepUpObservation = item.observe(\.isPlaybackLikelyToKeepUp, options: [.new]) { [weak self] observed, _ in
            Task { @MainActor [weak self] in
                if observed.isPlaybackLikelyToKeepUp {
                    self?.isBuffering = false
                }
            }
        }

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.sleepTimerOption == .endOfEpisode {
                    self.sleepTimerOption = .off
                    self.isPlaying = false
                    self.showHUD("本集已播完，定时暂停", autoDismissAfter: 2.5)
                    return
                }
                if self.playSource.episodes.indices.contains(self.currentEpisodeIndex + 1) {
                    self.playNextEpisode()
                } else {
                    self.isPlaying = false
                }
            }
        }
    }

    private func cleanupAVPlayerObservers() {
        statusObservation?.invalidate()
        statusObservation = nil
        durationObservation?.invalidate()
        durationObservation = nil
        presentationSizeObservation?.invalidate()
        presentationSizeObservation = nil
        bufferEmptyObservation?.invalidate()
        bufferEmptyObservation = nil
        likelyKeepUpObservation?.invalidate()
        likelyKeepUpObservation = nil
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
    }

    private func saveWatchProgress(force: Bool) {
        guard !detail.sourceId.hasPrefix("secret_"), !detail.sourceId.hasPrefix("iptv_") else { return }
        if !force && currentTime <= 0 { return }
        lastSavedRecordTime = currentTime

        let detail = self.detail
        let episodeIdx = self.currentEpisodeIndex
        let posSec = self.currentTime
        let skipSec = self.introSkipSec

        Task {
            try? await DatabaseManager.shared.write { db in
                let existing = try VideoRecord.fetchOne(db, key: detail.id)
                let record = VideoRecord(
                    id: detail.id,
                    sourceId: detail.sourceId,
                    vodId: detail.vodId,
                    title: detail.title,
                    coverURL: detail.cover,
                    isFavorite: existing?.isFavorite ?? false,
                    lastEpisodeIndex: episodeIdx,
                    lastPositionSec: posSec,
                    introSkipSec: skipSec,
                    updatedAt: Date()
                )
                try record.save(db)
            }
        }
    }
}

// MARK: - Unified Player Stage View (Inline Box & Landscape Fullscreen)

struct VideoPlayerStageView: View {
    @ObservedObject var viewModel: HybridVideoPlayerViewModel
    let isFullscreen: Bool
    let onToggleFullscreen: () -> Void

    @State private var showControls: Bool = true
    @State private var isControlsLocked: Bool = false
    @State private var showEpisodeDrawer: Bool = false
    @State private var showCustomSleepTimerInput: Bool = false
    @State private var customSleepMinutesText: String = "20"
    @State private var isDraggingSlider: Bool = false
    @State private var sliderTime: TimeInterval = 0
    @State private var autoHideTask: Task<Void, Never>?

    var body: some View {
        ZStack {
            Color.black

            PlayerSurfaceRepresentable(
                viewModel: viewModel,
                isGesturesLocked: isControlsLocked,
                onSingleTap: handleSurfaceTap,
                onDoubleTap: {
                    if !isControlsLocked {
                        viewModel.togglePlayPause()
                    }
                }
            )

            centerStatusOverlay

            if viewModel.isPiPActive {
                VStack(spacing: 10) {
                    Image(systemName: "pip.fill")
                        .font(.title2)
                        .foregroundColor(AppTheme.emerald)
                    Text("正在画中画模式播放")
                        .font(.subheadline.weight(.medium))
                        .foregroundColor(.white)
                    Button("返回窗口播放") {
                        viewModel.togglePiP()
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(AppTheme.emerald, in: Capsule())
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.black.opacity(0.96))
            } else if showControls {
                if isControlsLocked {
                    lockedOnlyOverlay
                        .transition(.opacity)
                } else {
                    unlockedControlsOverlay
                        .transition(.opacity)
                }
            }

            if showEpisodeDrawer && !isControlsLocked {
                episodeDrawerOverlay
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                    .zIndex(20)
            }

            if showCustomSleepTimerInput {
                customSleepTimerOverlay
                    .transition(.opacity)
                    .zIndex(30)
            }
        }
        .onChange(of: viewModel.currentTime) { newVal in
            if !isDraggingSlider {
                sliderTime = newVal
            }
        }
        .onAppear {
            sliderTime = viewModel.currentTime
            scheduleAutoHideControls()
        }
        .onDisappear {
            autoHideTask?.cancel()
        }
    }

    // MARK: - Center Status & Error Card

    @ViewBuilder
    private var centerStatusOverlay: some View {
        VStack(spacing: 12) {
            if viewModel.isLongPressSpeedActive && !isControlsLocked {
                hudBadge(text: "2.0x 倍速播放中", systemImage: "forward.fill")
            } else if let hud = viewModel.hudMessage {
                hudBadge(text: hud, systemImage: nil)
            }

            if viewModel.isBuffering && viewModel.errorMessage == nil {
                ProgressView()
                    .progressViewStyle(.circular)
                    .tint(.white)
                    .scaleEffect(1.1)
            }

            if let errorMessage = viewModel.errorMessage {
                VStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.title3)
                        .foregroundColor(.yellow)
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundColor(.white)
                        .multilineTextAlignment(.center)
                        .lineLimit(3)

                    HStack(spacing: 10) {
                        Button("重试") {
                            viewModel.retryCurrentEpisode()
                        }
                        .font(.caption.weight(.semibold))
                        .buttonStyle(.bordered)
                        .tint(.white)

                        Button("网页模式") {
                            viewModel.forceWebEmbedCurrentEpisode()
                        }
                        .font(.caption.weight(.semibold))
                        .buttonStyle(.borderedProminent)
                        .tint(AppTheme.emerald)
                    }
                }
                .padding(14)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .padding(.horizontal, 20)
            }
        }
        .allowsHitTesting(viewModel.errorMessage != nil)
    }

    private func hudBadge(text: String, systemImage: String?) -> some View {
        HStack(spacing: 6) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.caption.weight(.semibold))
            }
            Text(text)
                .font(.caption.weight(.medium))
                .monospacedDigit()
        }
        .foregroundColor(.white)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color.black.opacity(0.7), in: Capsule())
    }

    // MARK: - Locked Overlay (Only Lock Button)

    private var lockedOnlyOverlay: some View {
        HStack {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    isControlsLocked = false
                    showControls = true
                }
                viewModel.showHUD("已解锁屏幕播控")
                scheduleAutoHideControls()
            } label: {
                Image(systemName: "lock.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(width: 40, height: 40)
                    .background(Color.black.opacity(0.6), in: Circle())
                    .overlay(Circle().stroke(AppTheme.emerald, lineWidth: 1))
            }
            .padding(.leading, isFullscreen ? 24 : 12)

            Spacer()
        }
    }

    // MARK: - Unlocked Controls Overlay (Top + Middle Seek10/Play + Bottom Progress/Speed/Fullscreen)

    private var unlockedControlsOverlay: some View {
        ZStack {
            VStack(spacing: 0) {
                topBar
                Spacer()
                if viewModel.backend != .webEmbed {
                    bottomProgressBar
                }
            }

            // 中部：锁屏按钮（左侧） + 快退10s / 暂停播放 / 快进10s（居中）
            ZStack {
                HStack {
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            isControlsLocked = true
                            showEpisodeDrawer = false
                            showControls = true
                        }
                        viewModel.showHUD("已锁定屏幕播控")
                        scheduleAutoHideControls()
                    } label: {
                        Image(systemName: "lock.open")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundColor(.white)
                            .frame(width: 36, height: 36)
                            .background(Color.black.opacity(0.45), in: Circle())
                    }
                    .padding(.leading, isFullscreen ? 24 : 12)

                    Spacer()
                }

                if viewModel.backend != .webEmbed && viewModel.errorMessage == nil {
                    HStack(spacing: isFullscreen ? 44 : 26) {
                        Button {
                            viewModel.seekBy(-10)
                            scheduleAutoHideControls()
                        } label: {
                            Image(systemName: "gobackward.10")
                                .font(.system(size: isFullscreen ? 22 : 18, weight: .semibold))
                                .foregroundColor(.white)
                                .frame(width: isFullscreen ? 48 : 40, height: isFullscreen ? 48 : 40)
                                .background(Color.black.opacity(0.45), in: Circle())
                        }

                        Button {
                            viewModel.togglePlayPause()
                            scheduleAutoHideControls()
                        } label: {
                            Image(systemName: viewModel.isPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: isFullscreen ? 26 : 22, weight: .bold))
                                .foregroundColor(.white)
                                .frame(width: isFullscreen ? 58 : 48, height: isFullscreen ? 58 : 48)
                                .background(Color.black.opacity(0.55), in: Circle())
                        }

                        Button {
                            viewModel.seekBy(10)
                            scheduleAutoHideControls()
                        } label: {
                            Image(systemName: "goforward.10")
                                .font(.system(size: isFullscreen ? 22 : 18, weight: .semibold))
                                .foregroundColor(.white)
                                .frame(width: isFullscreen ? 48 : 40, height: isFullscreen ? 48 : 40)
                                .background(Color.black.opacity(0.45), in: Circle())
                        }
                    }
                }
            }
        }
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            if isFullscreen {
                Button(action: onToggleFullscreen) {
                    Image(systemName: "chevron.backward")
                        .font(.body.weight(.semibold))
                        .foregroundColor(.white)
                        .frame(width: 34, height: 34)
                        .background(Color.black.opacity(0.45), in: Circle())
                }
            }

            VStack(alignment: .leading, spacing: 1) {
                if isFullscreen {
                    Text(viewModel.detail.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.white)
                        .lineLimit(1)
                }
                if let ep = viewModel.currentEpisode {
                    Text(ep.title)
                        .font(.caption.weight(.medium))
                        .foregroundColor(.white.opacity(0.9))
                        .lineLimit(1)
                }
            }

            if viewModel.sleepTimerOption != .off {
                HStack(spacing: 3) {
                    Image(systemName: "timer")
                    Text(sleepTimerBadgeText)
                }
                .font(.caption2.weight(.semibold).monospacedDigit())
                .foregroundColor(.white)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(AppTheme.emerald, in: Capsule())
            }

            Spacer()

            if isFullscreen {
                Button {
                    let targetPortrait = !viewModel.prefersPortraitFullscreen
                    viewModel.fullscreenPreference = targetPortrait ? .portrait : .landscape
                    viewModel.showHUD(targetPortrait ? "已切换竖屏全屏" : "已切换横屏全屏")
                    scheduleAutoHideControls()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: viewModel.prefersPortraitFullscreen ? "rectangle" : "rectangle.portrait")
                            .font(.system(size: 12, weight: .semibold))
                        Text(viewModel.prefersPortraitFullscreen ? "横屏" : "竖屏")
                            .font(.caption2.weight(.semibold))
                    }
                    .foregroundColor(.white)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(Color.black.opacity(0.45), in: Capsule())
                }
            }

            // 定时关闭按钮
            Menu {
                Button("关闭定时") { viewModel.setSleepTimer(.off) }
                Button("15 分钟后关闭") { viewModel.setSleepTimer(.minutes(15)) }
                Button("30 分钟后关闭") { viewModel.setSleepTimer(.minutes(30)) }
                Button("45 分钟后关闭") { viewModel.setSleepTimer(.minutes(45)) }
                Button("60 分钟后关闭") { viewModel.setSleepTimer(.minutes(60)) }
                Button("自定义时间...") {
                    if case .minutes(let min) = viewModel.sleepTimerOption {
                        customSleepMinutesText = "\(min)"
                    } else {
                        customSleepMinutesText = "20"
                    }
                    withAnimation(.easeInOut(duration: 0.18)) {
                        showCustomSleepTimerInput = true
                    }
                }
                Divider()
                Button("播完本集暂停") { viewModel.setSleepTimer(.endOfEpisode) }
            } label: {
                Image(systemName: viewModel.sleepTimerOption == .off ? "timer" : "moon.zzz.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(viewModel.sleepTimerOption == .off ? .white : AppTheme.emerald)
                    .frame(width: 32, height: 32)
                    .background(Color.black.opacity(0.45), in: Circle())
            }

            // 片头跳过菜单
            Menu {
                Button("关闭片头跳过") { viewModel.setIntroSkipSeconds(0) }
                Button("跳过 30 秒") { viewModel.setIntroSkipSeconds(30) }
                Button("跳过 60 秒") { viewModel.setIntroSkipSeconds(60) }
                Button("跳过 90 秒") { viewModel.setIntroSkipSeconds(90) }
                Button("跳过 120 秒") { viewModel.setIntroSkipSeconds(120) }
                if viewModel.currentTime > 5 {
                    Divider()
                    Button("设当前(\(Int(viewModel.currentTime))s)为片头") {
                        viewModel.setIntroSkipSeconds(viewModel.currentTime)
                    }
                }
            } label: {
                Image(systemName: "forward.end")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(viewModel.introSkipSec > 0 ? AppTheme.emerald : .white)
                    .frame(width: 32, height: 32)
                    .background(Color.black.opacity(0.45), in: Circle())
            }

            if viewModel.isPiPSupported && viewModel.backend == .avPlayer {
                Button {
                    viewModel.togglePiP()
                    scheduleAutoHideControls()
                } label: {
                    Image(systemName: viewModel.isPiPActive ? "pip.exit" : "pip.enter")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(
                            viewModel.isPiPActive
                                ? AppTheme.emerald
                                : (viewModel.isPiPReady ? .white : .white.opacity(0.6))
                        )
                        .frame(width: 32, height: 32)
                        .background(Color.black.opacity(0.45), in: Circle())
                }
            }

            AirPlayRoutePickerView()
                .frame(width: 32, height: 32)

            if !viewModel.playSource.episodes.isEmpty {
                Button {
                    toggleEpisodeDrawer()
                } label: {
                    if isFullscreen {
                        HStack(spacing: 4) {
                            Image(systemName: "square.grid.2x2")
                                .font(.system(size: 12.5, weight: .semibold))
                            Text("选集")
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .foregroundColor(showEpisodeDrawer ? AppTheme.emerald : .white)
                        .padding(.horizontal, 10)
                        .frame(height: 32)
                        .background(Color.black.opacity(0.45), in: Capsule())
                    } else {
                        Image(systemName: "square.grid.2x2")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(showEpisodeDrawer ? AppTheme.emerald : .white)
                            .frame(width: 32, height: 32)
                            .background(Color.black.opacity(0.45), in: Circle())
                    }
                }
            }
        }
        .padding(.horizontal, isFullscreen ? 22 : 12)
        .padding(.top, isFullscreen ? 14 : 10)
        .padding(.bottom, 12)
        .background(
            LinearGradient(
                colors: [Color.black.opacity(0.65), Color.clear],
                startPoint: .top,
                endPoint: .bottom
            )
        )
    }

    private var bottomProgressBar: some View {
        let displayedTime = isDraggingSlider ? sliderTime : viewModel.currentTime
        let maxDur = max(viewModel.duration, 1)

        return HStack(spacing: 10) {
            Text(formatTime(displayedTime))
                .font(.system(size: 11, weight: .medium).monospacedDigit())
                .foregroundColor(.white)

            VideoProgressScrubber(
                value: Binding(
                    get: { min(displayedTime, maxDur) },
                    set: { sliderTime = $0 }
                ),
                total: maxDur,
                isDragging: $isDraggingSlider,
                onEditingChanged: { editing in
                    if editing {
                        autoHideTask?.cancel()
                        viewModel.beginScrubbing()
                    } else {
                        viewModel.endScrubbing(at: sliderTime)
                        scheduleAutoHideControls()
                    }
                }
            )

            Text(viewModel.duration > 0 ? formatTime(viewModel.duration) : "--:--")
                .font(.system(size: 11, weight: .medium).monospacedDigit())
                .foregroundColor(.white.opacity(0.85))

            // 进度条内嵌倍速选择
            Menu {
                ForEach([Float(0.75), 1.0, 1.25, 1.5, 2.0], id: \.self) { rate in
                    Button {
                        viewModel.setPlaybackRate(rate)
                        scheduleAutoHideControls()
                    } label: {
                        if viewModel.playbackRate == rate {
                            Label("\(String(format: "%.2g", rate))x", systemImage: "checkmark")
                        } else {
                            Text("\(String(format: "%.2g", rate))x")
                        }
                    }
                }
            } label: {
                Text(viewModel.playbackRate == 1.0 ? "倍速" : "\(String(format: "%.2g", viewModel.playbackRate))x")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(viewModel.playbackRate == 1.0 ? .white : AppTheme.emerald)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.white.opacity(0.18), in: Capsule())
            }

            // 全屏横屏播放切换按钮
            Button(action: onToggleFullscreen) {
                Image(systemName: isFullscreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(width: 28, height: 28)
            }
        }
        .padding(.horizontal, isFullscreen ? 22 : 12)
        .padding(.top, 14)
        .padding(.bottom, isFullscreen ? 16 : 10)
        .background(
            LinearGradient(
                colors: [Color.clear, Color.black.opacity(0.72)],
                startPoint: .top,
                endPoint: .bottom
            )
        )
    }

    private var sleepTimerBadgeText: String {
        switch viewModel.sleepTimerOption {
        case .off:
            return ""
        case .endOfEpisode:
            return "本集后停"
        case .minutes:
            let m = viewModel.sleepTimerRemainingSec / 60
            let s = viewModel.sleepTimerRemainingSec % 60
            return String(format: "%02d:%02d", m, s)
        }
    }

    private var customSleepTimerOverlay: some View {
        ZStack {
            Color.black.opacity(0.55)
                .ignoresSafeArea()
                .onTapGesture {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        showCustomSleepTimerInput = false
                    }
                }

            VStack(spacing: 12) {
                Text("自定义定时关闭")
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.white)

                HStack(spacing: 8) {
                    TextField("分钟", text: $customSleepMinutesText)
                        .keyboardType(.numberPad)
                        .font(.body.monospacedDigit())
                        .foregroundColor(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(Color.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                    Text("分钟")
                        .font(.caption)
                        .foregroundColor(.white.opacity(0.8))
                }

                HStack(spacing: 8) {
                    ForEach([-5, 5, 10, 30], id: \.self) { delta in
                        Button(delta > 0 ? "+\(delta)" : "\(delta)") {
                            let current = Int(customSleepMinutesText) ?? 20
                            let updated = max(1, min(1440, current + delta))
                            customSleepMinutesText = "\(updated)"
                        }
                        .font(.caption.weight(.medium))
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(Color.white.opacity(0.15), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }
                }

                HStack(spacing: 10) {
                    Button("取消") {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            showCustomSleepTimerInput = false
                        }
                    }
                    .font(.caption.weight(.medium))
                    .foregroundColor(.white.opacity(0.85))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(Color.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                    Button("确定") {
                        let trimmed = customSleepMinutesText.trimmingCharacters(in: .whitespacesAndNewlines)
                        if let mins = Int(trimmed), mins >= 1 {
                            viewModel.setSleepTimer(.minutes(min(mins, 1440)))
                        }
                        withAnimation(.easeInOut(duration: 0.18)) {
                            showCustomSleepTimerInput = false
                        }
                        scheduleAutoHideControls()
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(AppTheme.emerald, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
            }
            .padding(16)
            .frame(width: 260)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(Color.white.opacity(0.18), lineWidth: 0.8)
            )
        }
    }

    private func handleSurfaceTap() {
        if showEpisodeDrawer {
            closeEpisodeDrawer()
            return
        }
        withAnimation(.easeInOut(duration: 0.2)) {
            showControls.toggle()
        }
        if showControls {
            scheduleAutoHideControls()
        } else {
            autoHideTask?.cancel()
        }
    }

    private func toggleEpisodeDrawer() {
        if showEpisodeDrawer {
            closeEpisodeDrawer()
        } else {
            autoHideTask?.cancel()
            withAnimation(.easeOut(duration: 0.22)) {
                showEpisodeDrawer = true
            }
        }
    }

    private func closeEpisodeDrawer() {
        withAnimation(.easeOut(duration: 0.2)) {
            showEpisodeDrawer = false
        }
        if showControls {
            scheduleAutoHideControls()
        }
    }

    private var episodeDrawerOverlay: some View {
        let columnCount = isFullscreen ? 4 : 3
        let drawerWidth: CGFloat = isFullscreen ? 312 : 212
        let gridColumns = Array(repeating: GridItem(.flexible(), spacing: 8), count: columnCount)

        return HStack(spacing: 0) {
            Color.black.opacity(0.26)
                .contentShape(Rectangle())
                .onTapGesture {
                    closeEpisodeDrawer()
                }

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Text("选集")
                        .font(.system(size: isFullscreen ? 15 : 13, weight: .bold))
                        .foregroundColor(.white)

                    Text("\(viewModel.playSource.name) · \(viewModel.playSource.episodes.count)集")
                        .font(.system(size: isFullscreen ? 11.5 : 10))
                        .foregroundColor(.white.opacity(0.65))
                        .lineLimit(1)

                    Spacer()

                    Button {
                        closeEpisodeDrawer()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(.white.opacity(0.85))
                            .frame(width: 24, height: 24)
                            .background(Color.white.opacity(0.12), in: Circle())
                    }
                    .buttonStyle(.plain)
                }
                .padding(.top, isFullscreen ? 14 : 10)
                .padding(.horizontal, 12)

                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        LazyVGrid(columns: gridColumns, spacing: 8) {
                            ForEach(viewModel.playSource.episodes) { episode in
                                let isCurrent = episode.index == viewModel.currentEpisodeIndex
                                Button {
                                    viewModel.loadEpisode(at: episode.index)
                                    closeEpisodeDrawer()
                                } label: {
                                    ZStack {
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .fill(
                                                isCurrent
                                                    ? AppTheme.emerald.opacity(0.28)
                                                    : Color.white.opacity(0.08)
                                            )
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                    .stroke(
                                                        isCurrent ? AppTheme.emerald : Color.white.opacity(0.22),
                                                        lineWidth: isCurrent ? 1.2 : 0.8
                                                    )
                                            )

                                        Text(episode.title)
                                            .font(.system(size: isFullscreen ? 12 : 10.5, weight: isCurrent ? .semibold : .medium))
                                            .foregroundColor(isCurrent ? AppTheme.emerald : .white)
                                            .multilineTextAlignment(.center)
                                            .lineLimit(2)
                                            .minimumScaleFactor(0.7)
                                            .padding(.horizontal, 4)
                                    }
                                    .aspectRatio(1, contentMode: .fit)
                                    .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                }
                                .buttonStyle(.plain)
                                .id(episode.index)
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.bottom, 12)
                    }
                    .onAppear {
                        proxy.scrollTo(viewModel.currentEpisodeIndex, anchor: .center)
                    }
                }
            }
            .frame(width: drawerWidth)
            .frame(maxHeight: .infinity)
            .background(
                ZStack {
                    Rectangle().fill(.ultraThinMaterial)
                    Color.black.opacity(0.34)
                }
                .environment(\.colorScheme, .dark)
            )
            .overlay(alignment: .leading) {
                Rectangle()
                    .fill(Color.white.opacity(0.16))
                    .frame(width: 0.8)
            }
        }
    }

    private func scheduleAutoHideControls() {
        autoHideTask?.cancel()
        autoHideTask = Task {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled, viewModel.isPlaying, !isDraggingSlider, !showEpisodeDrawer else { return }
            withAnimation(.easeInOut(duration: 0.2)) {
                showControls = false
            }
        }
    }

    private func formatTime(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "00:00" }
        let total = Int(seconds)
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%02d:%02d", m, s)
    }
}

// MARK: - Landscape Fullscreen Container

struct LandscapeFullscreenPlayerView: View {
    @ObservedObject var viewModel: HybridVideoPlayerViewModel
    let onExit: () -> Void

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VideoPlayerStageView(
                viewModel: viewModel,
                isFullscreen: true,
                onToggleFullscreen: onExit
            )
        }
        .statusBar(hidden: true)
        .onAppear {
            applyFullscreenOrientation(prefersPortrait: viewModel.prefersPortraitFullscreen)
        }
        .onChange(of: viewModel.prefersPortraitFullscreen) { prefersPortrait in
            applyFullscreenOrientation(prefersPortrait: prefersPortrait)
        }
        .onDisappear {
            AppDelegate.updateOrientation(to: .portrait, preferred: .portrait)
            viewModel.fullscreenPreference = .auto
        }
    }

    private func applyFullscreenOrientation(prefersPortrait: Bool) {
        if prefersPortrait {
            AppDelegate.updateOrientation(to: .portrait, preferred: .portrait)
        } else {
            AppDelegate.updateOrientation(to: .landscape, preferred: .landscapeRight)
        }
    }
}

// MARK: - Custom Slim Video Scrubber (iOS 15+)

private struct VideoProgressScrubber: View {
    @Binding var value: TimeInterval
    let total: TimeInterval
    @Binding var isDragging: Bool
    let onEditingChanged: (Bool) -> Void

    var body: some View {
        GeometryReader { geo in
            let width = max(1, geo.size.width)
            let ratio = max(0, min(1, total > 0 ? value / total : 0))
            let barHeight: CGFloat = isDragging ? 6 : 3.5

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.white.opacity(0.3))
                    .frame(height: barHeight)

                Capsule()
                    .fill(AppTheme.emerald)
                    .frame(width: width * ratio, height: barHeight)

                Circle()
                    .fill(Color.white)
                    .frame(width: isDragging ? 14 : 10, height: isDragging ? 14 : 10)
                    .offset(x: max(0, min(width - (isDragging ? 14 : 10), width * ratio - (isDragging ? 7 : 5))))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { gesture in
                        if !isDragging {
                            isDragging = true
                            onEditingChanged(true)
                        }
                        let newRatio = max(0, min(1, gesture.location.x / width))
                        value = Double(newRatio) * total
                    }
                    .onEnded { gesture in
                        let newRatio = max(0, min(1, gesture.location.x / width))
                        value = Double(newRatio) * total
                        isDragging = false
                        onEditingChanged(false)
                    }
            )
        }
        .frame(height: 22)
    }
}

// MARK: - PiP Delegate Bridge

private final class PiPDelegateBridge: NSObject, AVPictureInPictureControllerDelegate {
    private weak var viewModel: HybridVideoPlayerViewModel?

    init(viewModel: HybridVideoPlayerViewModel) {
        self.viewModel = viewModel
    }

    func pictureInPictureControllerWillStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        Task { @MainActor [weak viewModel] in
            viewModel?.handlePiPWillStart()
        }
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        Task { @MainActor [weak viewModel] in
            viewModel?.handlePiPDidStop()
        }
    }

    func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        failedToStartPictureInPictureWithError error: Error
    ) {
        let message = error.localizedDescription
        Task { @MainActor [weak viewModel] in
            viewModel?.handlePiPFailed(message)
        }
    }

    func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
    ) {
        completionHandler(true)
    }
}

// MARK: - AirPlay Route Picker

private struct AirPlayRoutePickerView: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.tintColor = .white
        view.activeTintColor = AppTheme.emeraldUI
        view.prioritizesVideoDevices = true
        return view
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}

// MARK: - UIKit Surface + Gestures (Brightness / Volume / Seek / 2.0x Long Press)

private struct PlayerSurfaceRepresentable: UIViewRepresentable {
    @ObservedObject var viewModel: HybridVideoPlayerViewModel
    let isGesturesLocked: Bool
    let onSingleTap: () -> Void
    let onDoubleTap: () -> Void

    func makeUIView(context: Context) -> PlayerContainerUIView {
        let view = PlayerContainerUIView(viewModel: viewModel)
        view.isGesturesLocked = isGesturesLocked
        view.onSingleTap = onSingleTap
        view.onDoubleTap = onDoubleTap
        return view
    }

    func updateUIView(_ uiView: PlayerContainerUIView, context: Context) {
        uiView.isGesturesLocked = isGesturesLocked
        uiView.onSingleTap = onSingleTap
        uiView.onDoubleTap = onDoubleTap
        uiView.syncBackend()
    }

    static func dismantleUIView(_ uiView: PlayerContainerUIView, coordinator: ()) {
        uiView.detachLayer()
    }
}

private final class PlayerContainerUIView: UIView {
    private enum PanMode {
        case none
        case brightness
        case volume
        case seek
    }

    private let viewModel: HybridVideoPlayerViewModel
    private let playerLayer = AVPlayerLayer()
    private let volumeView = MPVolumeView(frame: .zero)
    private var volumeSlider: UISlider?

    #if canImport(KSPlayer)
    private var ksPlayerView: IOSVideoPlayerView?
    private var loadedKSURL: String?
    #endif

    private var webEmbedView: WKWebView?
    private var loadedWebURL: String?

    private var singleTapGesture: UITapGestureRecognizer?
    private var doubleTapGesture: UITapGestureRecognizer?
    private var panGesture: UIPanGestureRecognizer?
    private var longPressGesture: UILongPressGestureRecognizer?
    private var lastSyncedBackend: VideoEngineBackend?

    var isGesturesLocked: Bool = false
    var onSingleTap: (() -> Void)?
    var onDoubleTap: (() -> Void)?

    private var panMode: PanMode = .none
    private var initialBrightness: CGFloat = 0.5
    private var initialVolume: Float = 0.5
    private var initialSeekTime: TimeInterval = 0
    private var targetSeekTime: TimeInterval = 0

    init(viewModel: HybridVideoPlayerViewModel) {
        self.viewModel = viewModel
        super.init(frame: .zero)
        backgroundColor = .black

        playerLayer.player = viewModel.avPlayer
        playerLayer.videoGravity = .resizeAspect
        layer.addSublayer(playerLayer)

        setupHiddenVolumeControl()
        setupGestures()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func detachLayer() {
        playerLayer.player = nil
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        schedulePiPBindIfNeeded()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        playerLayer.frame = bounds
        webEmbedView?.frame = bounds
        #if canImport(KSPlayer)
        ksPlayerView?.frame = bounds
        #endif
    }

    func syncBackend() {
        let backend = viewModel.backend
        playerLayer.isHidden = (backend != .avPlayer)

        if backend == .avPlayer && lastSyncedBackend != .avPlayer {
            schedulePiPBindIfNeeded()
        }
        lastSyncedBackend = backend

        let allowMediaGestures = !isGesturesLocked && (backend != .webEmbed)
        singleTapGesture?.isEnabled = (backend != .webEmbed)
        doubleTapGesture?.isEnabled = allowMediaGestures
        panGesture?.isEnabled = allowMediaGestures
        longPressGesture?.isEnabled = allowMediaGestures

        if backend == .webEmbed, let ep = viewModel.currentEpisode, let url = URL(string: ep.url) {
            if webEmbedView == nil {
                let config = WKWebViewConfiguration()
                config.allowsInlineMediaPlayback = true
                config.allowsPictureInPictureMediaPlayback = true
                config.mediaTypesRequiringUserActionForPlayback = []
                let webView = WKWebView(frame: bounds, configuration: config)
                webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                webView.backgroundColor = .black
                webView.isOpaque = false
                webView.customUserAgent = NetworkClient.defaultUserAgent
                webView.navigationDelegate = self
                addSubview(webView)
                webEmbedView = webView
            }
            if loadedWebURL != ep.url {
                loadedWebURL = ep.url
                webEmbedView?.load(URLRequest(url: url))
            }
            webEmbedView?.isHidden = false
        } else {
            webEmbedView?.isHidden = true
            if loadedWebURL != nil {
                loadedWebURL = nil
                webEmbedView?.loadHTMLString("", baseURL: nil)
            }
        }

        #if canImport(KSPlayer)
        if backend == .ksPlayer, let ep = viewModel.currentEpisode, let url = URL(string: ep.url) {
            if ksPlayerView == nil {
                KSOptions.firstPlayerType = KSMEPlayer.self
                let ksView = IOSVideoPlayerView()
                ksView.frame = bounds
                ksView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                insertSubview(ksView, at: 0)
                ksPlayerView = ksView
            }
            if loadedKSURL != ep.url {
                loadedKSURL = ep.url
                ksPlayerView?.set(url: url, options: KSOptions())
            }
            ksPlayerView?.isHidden = false
            if viewModel.isPlaying {
                ksPlayerView?.play()
            } else {
                ksPlayerView?.pause()
            }
        } else {
            ksPlayerView?.pause()
            ksPlayerView?.isHidden = true
        }
        #endif
    }

    private func schedulePiPBindIfNeeded() {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.window != nil, self.viewModel.backend == .avPlayer else { return }
            self.viewModel.configurePiP(with: self.playerLayer)
        }
    }

    private func setupHiddenVolumeControl() {
        volumeView.alpha = 0.001
        volumeView.isUserInteractionEnabled = false
        addSubview(volumeView)
        volumeSlider = volumeView.subviews.first(where: { $0 is UISlider }) as? UISlider
    }

    private func setupGestures() {
        let singleTap = UITapGestureRecognizer(target: self, action: #selector(handleSingleTap))
        singleTap.numberOfTapsRequired = 1

        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap))
        doubleTap.numberOfTapsRequired = 2
        singleTap.require(toFail: doubleTap)

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
        longPress.minimumPressDuration = 0.45

        singleTapGesture = singleTap
        doubleTapGesture = doubleTap
        panGesture = pan
        longPressGesture = longPress

        addGestureRecognizer(singleTap)
        addGestureRecognizer(doubleTap)
        addGestureRecognizer(pan)
        addGestureRecognizer(longPress)
    }

    @objc private func handleSingleTap() {
        onSingleTap?()
    }

    @objc private func handleDoubleTap() {
        onDoubleTap?()
    }

    @objc private func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
        switch gesture.state {
        case .began:
            viewModel.setLongPress2x(true)
        case .ended, .cancelled, .failed:
            viewModel.setLongPress2x(false)
        default:
            break
        }
    }

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        let translation = gesture.translation(in: self)
        let location = gesture.location(in: self)

        switch gesture.state {
        case .began:
            panMode = .none
            initialBrightness = UIScreen.main.brightness
            initialVolume = volumeSlider?.value ?? AVAudioSession.sharedInstance().outputVolume
            initialSeekTime = viewModel.currentTime
            targetSeekTime = initialSeekTime

        case .changed:
            if panMode == .none {
                if abs(translation.x) > abs(translation.y), abs(translation.x) > 8 {
                    panMode = .seek
                    viewModel.beginScrubbing()
                } else if abs(translation.y) > 8 {
                    panMode = location.x < bounds.width * 0.5 ? .brightness : .volume
                }
            }

            switch panMode {
            case .brightness:
                let delta = -translation.y / max(bounds.height * 0.7, 200)
                let newBrightness = max(0, min(1, initialBrightness + delta))
                UIScreen.main.brightness = newBrightness
                viewModel.showHUD("亮度 \(Int(round(newBrightness * 100)))%", autoDismissAfter: 0)

            case .volume:
                let delta = Float(-translation.y / max(bounds.height * 0.7, 200))
                let newVolume = max(0, min(1, initialVolume + delta))
                if volumeSlider == nil {
                    volumeSlider = volumeView.subviews.first(where: { $0 is UISlider }) as? UISlider
                }
                volumeSlider?.setValue(newVolume, animated: false)
                viewModel.showHUD("音量 \(Int(round(newVolume * 100)))%", autoDismissAfter: 0)

            case .seek:
                let total = max(viewModel.duration, 120)
                let deltaSeconds = Double(translation.x / max(bounds.width, 320)) * min(total, 180)
                targetSeekTime = max(0, min(viewModel.duration > 0 ? viewModel.duration : total, initialSeekTime + deltaSeconds))
                let sign = deltaSeconds >= 0 ? "+" : "-"
                viewModel.showHUD(
                    "\(formatShortTime(targetSeekTime)) (\(sign)\(Int(abs(deltaSeconds)))s)",
                    autoDismissAfter: 0
                )

            case .none:
                break
            }

        case .ended, .cancelled:
            let endedMode = panMode
            if endedMode == .seek {
                viewModel.endScrubbing(at: targetSeekTime)
            }
            panMode = .none
            if endedMode != .none, let msg = viewModel.hudMessage, !msg.isEmpty {
                viewModel.showHUD(msg, autoDismissAfter: 0.6)
            } else {
                viewModel.clearHUD()
            }

        default:
            break
        }
    }

    private func formatShortTime(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}

extension PlayerContainerUIView: WKNavigationDelegate {
    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        guard let url = navigationAction.request.url else {
            decisionHandler(.cancel)
            return
        }
        let scheme = url.scheme?.lowercased() ?? ""
        if scheme == "http" || scheme == "https" || url.absoluteString == "about:blank" {
            decisionHandler(.allow)
        } else {
            decisionHandler(.cancel)
        }
    }
}
