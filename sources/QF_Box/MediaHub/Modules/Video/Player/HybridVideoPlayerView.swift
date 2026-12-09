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

// MARK: - Player Backend Mode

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

// MARK: - Player ViewModel

@MainActor
final class HybridVideoPlayerViewModel: ObservableObject {
    let detail: VideoDetail
    let playSource: VideoPlaySource

    @Published var currentEpisodeIndex: Int
    @Published private(set) var isPlaying: Bool = false
    @Published private(set) var isBuffering: Bool = true
    @Published private(set) var currentTime: TimeInterval = 0
    @Published private(set) var duration: TimeInterval = 0
    @Published var playbackRate: Float = 1.0
    @Published var isLongPressSpeedActive: Bool = false
    @Published var introSkipSec: Double = 0
    @Published private(set) var backend: VideoEngineBackend = .avPlayer
    @Published private(set) var hudMessage: String?
    @Published private(set) var errorMessage: String?
    @Published private(set) var isPiPPossible: Bool = false

    fileprivate let avPlayer = AVPlayer()
    private var pipController: AVPictureInPictureController?
    private var timeObserverToken: Any?
    private var statusObservation: NSKeyValueObservation?
    private var durationObservation: NSKeyValueObservation?
    private var bufferEmptyObservation: NSKeyValueObservation?
    private var likelyKeepUpObservation: NSKeyValueObservation?
    private var endObserver: NSObjectProtocol?

    private var isScrubbing = false
    private var lastSavedRecordTime: TimeInterval = 0
    private var hudDismissTask: Task<Void, Never>?
    private var pendingInitialSeekTime: TimeInterval?
    private var hasRetriedAVPlayerWithHeaders = false

    var currentEpisode: VideoEpisode? {
        guard playSource.episodes.indices.contains(currentEpisodeIndex) else { return nil }
        return playSource.episodes[currentEpisodeIndex]
    }

    init(detail: VideoDetail, playSource: VideoPlaySource, initialEpisodeIndex: Int) {
        self.detail = detail
        self.playSource = playSource
        self.currentEpisodeIndex = max(0, min(initialEpisodeIndex, max(0, playSource.episodes.count - 1)))

        setupTimeObserver()
    }

    func start() async {
        // 避免与全局音乐模块同时发声
        if AudioPlayerManager.shared.isPlaying {
            AudioPlayerManager.shared.pause()
        }

        // 读取该剧集的片头跳过秒数与历史断点
        var resumePosition: TimeInterval?
        let recordId = detail.id
        if let record = try? await DatabaseManager.shared.read({ db in
            try VideoRecord.fetchOne(db, key: recordId)
        }) {
            introSkipSec = record.introSkipSec
            if record.lastEpisodeIndex == currentEpisodeIndex && record.lastPositionSec > 5 {
                resumePosition = record.lastPositionSec
            }
        }

        loadEpisode(at: currentEpisodeIndex, initialSeek: resumePosition)
    }

    func loadEpisode(at index: Int, initialSeek: TimeInterval? = nil) {
        guard playSource.episodes.indices.contains(index) else { return }
        saveWatchProgress(force: true)

        currentEpisodeIndex = index
        errorMessage = nil
        isBuffering = true
        currentTime = 0
        duration = 0
        hasRetriedAVPlayerWithHeaders = false

        let episode = playSource.episodes[index]
        guard let url = URL(string: episode.url.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            isBuffering = false
            errorMessage = "无效的视频播放地址"
            return
        }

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
            startAVPlayer(url: url)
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
                avPlayer.play()
                avPlayer.rate = isLongPressSpeedActive ? 2.0 : playbackRate
                isPlaying = true
            }
        } else {
            isPlaying.toggle()
        }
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

    func configurePiP(with playerLayer: AVPlayerLayer) {
        guard AVPictureInPictureController.isPictureInPictureSupported() else {
            isPiPPossible = false
            return
        }
        if pipController == nil {
            pipController = AVPictureInPictureController(playerLayer: playerLayer)
            isPiPPossible = pipController != nil
        }
    }

    func togglePiP() {
        guard let pipController else { return }
        if pipController.isPictureInPictureActive {
            pipController.stopPictureInPicture()
        } else {
            pipController.startPictureInPicture()
        }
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

    func cleanupOnDismiss() {
        saveWatchProgress(force: true)
        cleanupAVPlayerObservers()
        avPlayer.pause()
        avPlayer.replaceCurrentItem(with: nil)
        if let token = timeObserverToken {
            avPlayer.removeTimeObserver(token)
            timeObserverToken = nil
        }
    }

    // MARK: - Private AVPlayer & KSPlayer Fallback

    private func startAVPlayer(url: URL, useCustomHeaders: Bool = false) {
        backend = .avPlayer
        cleanupAVPlayerObservers()

        let item: AVPlayerItem
        if useCustomHeaders {
            let headers = ["User-Agent": NetworkClient.defaultUserAgent]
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

    func retryCurrentEpisode() {
        loadEpisode(at: currentEpisodeIndex)
    }

    func forceWebEmbedCurrentEpisode() {
        guard let ep = currentEpisode, let url = URL(string: ep.url.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return
        }
        errorMessage = nil
        switchToWebEmbed(url: url)
    }

    private func switchToKSPlayer(url: URL) {
        cleanupAVPlayerObservers()
        avPlayer.pause()
        avPlayer.replaceCurrentItem(with: nil)
        backend = .ksPlayer
        isPiPPossible = false

        #if canImport(KSPlayer)
        isBuffering = false
        isPlaying = true
        showHUD("已切换 KSPlayer 软解引擎")
        #else
        isBuffering = false
        isPlaying = false
        let ext = url.pathExtension.isEmpty ? "非标流" : url.pathExtension.uppercased()
        errorMessage = "当前格式（\(ext)）暂不支持直接硬解，请切换其它线路或使用网页模式播放"
        #endif
    }

    private func handleAVPlayerFailure(error: Error?, url: URL) {
        let nsError = error as NSError?
        let isNetworkError = nsError?.domain == NSURLErrorDomain

        // 非 DNS/断网错误时，优先用自定义 UA 重试一次（兼容部分校验浏览器 UA 的 HLS CDN）
        if !hasRetriedAVPlayerWithHeaders && nsError?.code != NSURLErrorCannotFindHost && nsError?.code != NSURLErrorNotConnectedToInternet {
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
            // 若该地址实际返回了 HTML（网页播放器重定向），自动切入 WKWebView 兜底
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

    private func switchToWebEmbed(url: URL) {
        cleanupAVPlayerObservers()
        avPlayer.pause()
        avPlayer.replaceCurrentItem(with: nil)
        backend = .webEmbed
        isPiPPossible = false
        isBuffering = false
        isPlaying = true
        showHUD("已切换网页播放线路")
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

// MARK: - Hybrid Video Player SwiftUI View

struct HybridVideoPlayerView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var viewModel: HybridVideoPlayerViewModel

    @State private var showControls: Bool = true
    @State private var showEpisodesSheet: Bool = false
    @State private var isDraggingSlider: Bool = false
    @State private var sliderTime: TimeInterval = 0
    @State private var autoHideTask: Task<Void, Never>?

    init(detail: VideoDetail, playSource: VideoPlaySource, episodeIndex: Int) {
        _viewModel = StateObject(
            wrappedValue: HybridVideoPlayerViewModel(
                detail: detail,
                playSource: playSource,
                initialEpisodeIndex: episodeIndex
            )
        )
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            // 视频渲染层 + 手势层
            PlayerSurfaceRepresentable(
                viewModel: viewModel,
                onSingleTap: toggleControlsVisibility,
                onDoubleTap: { viewModel.togglePlayPause() }
            )
            .ignoresSafeArea()

            // 中央缓冲 / 错误提示 / 手势 HUD
            centerOverlay

            // 上下控制栏
            if showControls {
                controlsOverlay
                    .transition(.opacity)
            }
        }
        .statusBar(hidden: !showControls)
        .nativeHalfSheet(isPresented: $showEpisodesSheet, detents: [.medium(), .large()]) {
            PlayerEpisodesSheet(viewModel: viewModel)
        }
        .onChange(of: viewModel.currentTime) { newVal in
            if !isDraggingSlider {
                sliderTime = newVal
            }
        }
        .onAppear {
            Task {
                await viewModel.start()
            }
            scheduleAutoHideControls()
        }
        .onDisappear {
            autoHideTask?.cancel()
            viewModel.cleanupOnDismiss()
        }
    }

    // MARK: - Overlays

    @ViewBuilder
    private var centerOverlay: some View {
        VStack(spacing: 12) {
            if viewModel.isLongPressSpeedActive {
                hudBadge(text: "2.0x 倍速播放中", systemImage: "forward.fill")
            } else if let hud = viewModel.hudMessage {
                hudBadge(text: hud, systemImage: nil)
            }

            if viewModel.isBuffering && viewModel.errorMessage == nil {
                ProgressView()
                    .progressViewStyle(.circular)
                    .tint(.white)
                    .scaleEffect(1.2)
            }

            if let errorMessage = viewModel.errorMessage {
                VStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.title2)
                        .foregroundColor(.yellow)
                    Text(errorMessage)
                        .font(.subheadline)
                        .foregroundColor(.white)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 16)

                    HStack(spacing: 10) {
                        Button("重试") {
                            viewModel.retryCurrentEpisode()
                        }
                        .buttonStyle(.bordered)
                        .tint(.white)

                        Button("网页模式") {
                            viewModel.forceWebEmbedCurrentEpisode()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(AppTheme.emerald)
                    }
                }
                .padding(18)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .padding(.horizontal, 24)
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
                .font(.subheadline.weight(.medium))
                .monospacedDigit()
        }
        .foregroundColor(.white)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color.black.opacity(0.68), in: Capsule())
    }

    private var controlsOverlay: some View {
        VStack(spacing: 0) {
            // 顶部栏
            HStack(spacing: 12) {
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.body.weight(.semibold))
                        .foregroundColor(.white)
                        .frame(width: 36, height: 36)
                        .background(Color.black.opacity(0.45), in: Circle())
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(viewModel.detail.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.white)
                        .lineLimit(1)
                    if let ep = viewModel.currentEpisode {
                        Text("\(ep.title) · \(viewModel.backend.rawValue)")
                            .font(.caption)
                            .foregroundColor(.white.opacity(0.8))
                            .lineLimit(1)
                    }
                }

                Spacer()

                // 片头跳过设置菜单
                Menu {
                    Button("关闭片头跳过") { viewModel.setIntroSkipSeconds(0) }
                    Button("跳过 30 秒") { viewModel.setIntroSkipSeconds(30) }
                    Button("跳过 60 秒") { viewModel.setIntroSkipSeconds(60) }
                    Button("跳过 90 秒") { viewModel.setIntroSkipSeconds(90) }
                    Button("跳过 120 秒") { viewModel.setIntroSkipSeconds(120) }
                    if viewModel.currentTime > 5 {
                        Divider()
                        Button("设当前位置（\(Int(viewModel.currentTime))s）为片头") {
                            viewModel.setIntroSkipSeconds(viewModel.currentTime)
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "forward.end")
                        Text(viewModel.introSkipSec > 0 ? "\(Int(viewModel.introSkipSec))s" : "片头")
                    }
                    .font(.caption.weight(.medium))
                    .foregroundColor(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.black.opacity(0.45), in: Capsule())
                }

                if viewModel.isPiPPossible {
                    Button {
                        viewModel.togglePiP()
                    } label: {
                        Image(systemName: "pip.enter")
                            .font(.body)
                            .foregroundColor(.white)
                            .frame(width: 34, height: 34)
                            .background(Color.black.opacity(0.45), in: Circle())
                    }
                }

                AirPlayRoutePickerView()
                    .frame(width: 34, height: 34)
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)

            Spacer()

            // 底部控制栏（网页内嵌线路使用网页自身播控条）
            if viewModel.backend != .webEmbed {
                VStack(spacing: 10) {
                    let displayedTime = isDraggingSlider ? sliderTime : viewModel.currentTime
                    let maxDur = max(viewModel.duration, 1)

                    HStack(spacing: 10) {
                        Text(formatTime(displayedTime))
                            .font(.caption.monospacedDigit())
                            .foregroundColor(.white)

                        Slider(
                            value: Binding(
                                get: { min(displayedTime, maxDur) },
                                set: { sliderTime = $0 }
                            ),
                            in: 0...maxDur,
                            onEditingChanged: { editing in
                                isDraggingSlider = editing
                                if editing {
                                    autoHideTask?.cancel()
                                    viewModel.beginScrubbing()
                                } else {
                                    viewModel.endScrubbing(at: sliderTime)
                                    scheduleAutoHideControls()
                                }
                            }
                        )
                        .tint(.accentColor)

                        Text(viewModel.duration > 0 ? formatTime(viewModel.duration) : "--:--")
                            .font(.caption.monospacedDigit())
                            .foregroundColor(.white.opacity(0.85))
                    }

                    HStack(spacing: 18) {
                        Button {
                            viewModel.togglePlayPause()
                            scheduleAutoHideControls()
                        } label: {
                            Image(systemName: viewModel.isPlaying ? "pause.fill" : "play.fill")
                                .font(.title3)
                                .foregroundColor(.white)
                                .frame(width: 36, height: 36)
                        }

                        Button {
                            viewModel.playNextEpisode()
                            scheduleAutoHideControls()
                        } label: {
                            Image(systemName: "forward.end.fill")
                                .font(.body)
                                .foregroundColor(
                                    viewModel.playSource.episodes.indices.contains(viewModel.currentEpisodeIndex + 1)
                                        ? .white
                                        : .white.opacity(0.35)
                                )
                                .frame(width: 36, height: 36)
                        }
                        .disabled(!viewModel.playSource.episodes.indices.contains(viewModel.currentEpisodeIndex + 1))

                        Spacer()

                        Menu {
                            ForEach([Float(0.75), 1.0, 1.25, 1.5, 2.0], id: \.self) { rate in
                                Button("\(String(format: "%.2g", rate))x") {
                                    viewModel.setPlaybackRate(rate)
                                }
                            }
                        } label: {
                            Text("\(String(format: "%.2g", viewModel.playbackRate))x")
                                .font(.caption.weight(.semibold))
                                .foregroundColor(.white)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(Color.white.opacity(0.18), in: Capsule())
                        }

                        Button {
                            showEpisodesSheet = true
                        } label: {
                            Label("选集", systemImage: "list.bullet")
                                .font(.caption.weight(.semibold))
                                .foregroundColor(.white)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(Color.white.opacity(0.18), in: Capsule())
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 16)
                .padding(.top, 10)
                .background(Color.black.opacity(0.5))
            }
        }
    }

    private func toggleControlsVisibility() {
        withAnimation(.easeInOut(duration: 0.2)) {
            showControls.toggle()
        }
        if showControls {
            scheduleAutoHideControls()
        } else {
            autoHideTask?.cancel()
        }
    }

    private func scheduleAutoHideControls() {
        autoHideTask?.cancel()
        autoHideTask = Task {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled, viewModel.isPlaying, !isDraggingSlider else { return }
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

// MARK: - Episode Switcher Sheet

private struct PlayerEpisodesSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var viewModel: HybridVideoPlayerViewModel

    var body: some View {
        NavigationView {
            List {
                ForEach(viewModel.playSource.episodes) { episode in
                    let isCurrent = episode.index == viewModel.currentEpisodeIndex
                    Button {
                        viewModel.loadEpisode(at: episode.index)
                        dismiss()
                    } label: {
                        HStack {
                            Text(episode.title)
                                .foregroundColor(isCurrent ? .accentColor : .primary)
                            Spacer()
                            if isCurrent {
                                Image(systemName: "play.fill")
                                    .font(.caption)
                                    .foregroundColor(.accentColor)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("选集 (\(viewModel.playSource.name))")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        dismiss()
                    }
                }
            }
        }
    }
}

// MARK: - AirPlay Route Picker

private struct AirPlayRoutePickerView: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.tintColor = .white
        view.activeTintColor = .systemBlue
        view.prioritizesVideoDevices = true
        return view
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}

// MARK: - UIKit Surface + Gestures (Brightness / Volume / Seek / 2.0x Long Press)

private struct PlayerSurfaceRepresentable: UIViewRepresentable {
    @ObservedObject var viewModel: HybridVideoPlayerViewModel
    let onSingleTap: () -> Void
    let onDoubleTap: () -> Void

    func makeUIView(context: Context) -> PlayerContainerUIView {
        let view = PlayerContainerUIView(viewModel: viewModel)
        view.onSingleTap = onSingleTap
        view.onDoubleTap = onDoubleTap
        return view
    }

    func updateUIView(_ uiView: PlayerContainerUIView, context: Context) {
        uiView.onSingleTap = onSingleTap
        uiView.onDoubleTap = onDoubleTap
        uiView.syncBackend()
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
        viewModel.configurePiP(with: playerLayer)

        setupHiddenVolumeControl()
        setupGestures()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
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
        gestureRecognizers?.forEach { $0.isEnabled = (backend != .webEmbed) }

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
