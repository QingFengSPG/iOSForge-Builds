import AVFoundation
import Combine
import Foundation
import GRDB
import MediaPlayer
import UIKit

enum PlaybackMode: String, CaseIterable, Sendable {
    case sequential
    case repeatOne
    case shuffle

    var symbolName: String {
        switch self {
        case .sequential:
            return "repeat"
        case .repeatOne:
            return "repeat.1"
        case .shuffle:
            return "shuffle"
        }
    }

    var title: String {
        switch self {
        case .sequential:
            return "列表循环"
        case .repeatOne:
            return "单曲循环"
        case .shuffle:
            return "随机播放"
        }
    }

    func next() -> PlaybackMode {
        switch self {
        case .sequential: return .repeatOne
        case .repeatOne: return .shuffle
        case .shuffle: return .sequential
        }
    }
}

@MainActor
final class AudioPlayerManager: ObservableObject {
    static let shared = AudioPlayerManager()

    // MARK: - Published State

    @Published private(set) var currentTrack: MusicTrack?
    @Published private(set) var queue: [MusicTrack] = []
    @Published private(set) var currentIndex: Int = 0
    @Published private(set) var isPlaying: Bool = false
    @Published private(set) var isLoading: Bool = false
    @Published private(set) var currentTime: TimeInterval = 0
    @Published private(set) var duration: TimeInterval = 0
    @Published private(set) var lyrics: [LyricLine] = []
    @Published private(set) var activeLyricIndex: Int?
    @Published private(set) var isLyricsLoading: Bool = false
    @Published private(set) var currentArtwork: UIImage?
    @Published private(set) var errorMessage: String?
    @Published private(set) var favoriteIDs: Set<String> = []
    @Published var playbackMode: PlaybackMode = .sequential

    // MARK: - Private Properties

    private let player = AVPlayer()
    private let metingService: MetingService
    private let artworkCache = NSCache<NSString, UIImage>()

    private var timeObserverToken: Any?
    private var itemStatusObservation: NSKeyValueObservation?
    private var itemDurationObservation: NSKeyValueObservation?
    private var endObserver: NSObjectProtocol?
    private var interruptionObserver: NSObjectProtocol?
    private var routeChangeObserver: NSObjectProtocol?

    private var lyricsTask: Task<Void, Never>?
    private var artworkTask: Task<Void, Never>?
    private var isUserScrubbing = false

    // MARK: - Init

    private init(metingService: MetingService = .shared) {
        self.metingService = metingService
        artworkCache.countLimit = 40
        player.automaticallyWaitsToMinimizeStalling = true

        setupPeriodicTimeObserver()
        setupRemoteCommandCenter()
        setupAudioSessionObservers()

        Task {
            await refreshFavorites()
        }
    }

    deinit {
        if let token = timeObserverToken {
            player.removeTimeObserver(token)
        }
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
        }
        if let interruptionObserver {
            NotificationCenter.default.removeObserver(interruptionObserver)
        }
        if let routeChangeObserver {
            NotificationCenter.default.removeObserver(routeChangeObserver)
        }
    }

    // MARK: - Playback Controls

    func play(track: MusicTrack, in trackList: [MusicTrack]) {
        let resolvedQueue = trackList.isEmpty ? [track] : trackList
        queue = resolvedQueue
        let index = resolvedQueue.firstIndex(where: { $0.id == track.id }) ?? 0
        playTrack(at: index)
    }

    func playTrack(at index: Int) {
        guard queue.indices.contains(index) else { return }

        currentIndex = index
        let track = queue[index]
        currentTrack = track
        errorMessage = nil
        isLoading = true
        currentTime = 0
        duration = 0
        lyrics = []
        activeLyricIndex = nil
        currentArtwork = nil

        // 每次起播或切歌实时构造 Meting type=url 地址，交由 AVPlayer 处理 302 重定向
        guard let streamURL = metingService.streamURL(server: track.server, trackId: track.trackId) else {
            isLoading = false
            isPlaying = false
            errorMessage = MetingError.invalidTrackURL.localizedDescription
            return
        }

        activateAudioSession()
        cleanupCurrentItemObservers()

        let headers = ["User-Agent": NetworkClient.defaultUserAgent]
        let asset = AVURLAsset(url: streamURL, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
        let item = AVPlayerItem(asset: asset)

        observePlayerItem(item)
        player.replaceCurrentItem(with: item)
        player.play()
        isPlaying = true

        updateNowPlayingInfo()
        loadLyrics(for: track)
        loadArtwork(for: track)
    }

    func togglePlayPause() {
        guard currentTrack != nil else { return }
        if isPlaying {
            pause()
        } else {
            resume()
        }
    }

    func pause() {
        player.pause()
        isPlaying = false
        updateNowPlayingInfo()
    }

    func resume() {
        guard currentTrack != nil else { return }
        activateAudioSession()
        player.play()
        isPlaying = true
        updateNowPlayingInfo()
    }

    func playNext(userInitiated: Bool = true) {
        guard !queue.isEmpty else { return }

        let nextIndex: Int
        switch playbackMode {
        case .repeatOne where !userInitiated:
            nextIndex = currentIndex
        case .shuffle where queue.count > 1:
            var randomIndex = Int.random(in: 0..<queue.count)
            if randomIndex == currentIndex {
                randomIndex = (currentIndex + 1) % queue.count
            }
            nextIndex = randomIndex
        default:
            nextIndex = (currentIndex + 1) % queue.count
        }

        playTrack(at: nextIndex)
    }

    func playPrevious() {
        guard !queue.isEmpty else { return }

        if currentTime > 3 {
            seek(to: 0)
            return
        }

        let prevIndex: Int
        if playbackMode == .shuffle && queue.count > 1 {
            var randomIndex = Int.random(in: 0..<queue.count)
            if randomIndex == currentIndex {
                randomIndex = (currentIndex - 1 + queue.count) % queue.count
            }
            prevIndex = randomIndex
        } else {
            prevIndex = (currentIndex - 1 + queue.count) % queue.count
        }

        playTrack(at: prevIndex)
    }

    func beginScrubbing() {
        isUserScrubbing = true
    }

    func endScrubbing(at time: TimeInterval) {
        isUserScrubbing = false
        seek(to: time)
    }

    func seek(to seconds: TimeInterval) {
        let clamped = max(0, duration > 0 ? min(seconds, duration) : seconds)
        currentTime = clamped
        activeLyricIndex = LRCParser.activeLineIndex(at: clamped, in: lyrics)

        let cmTime = CMTime(seconds: clamped, preferredTimescale: 600)
        player.seek(to: cmTime, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.updateNowPlayingInfo()
            }
        }
    }

    func cyclePlaybackMode() {
        playbackMode = playbackMode.next()
    }

    func removeFromQueue(at offsets: IndexSet) {
        let removingCurrent = offsets.contains(currentIndex)
        var newQueue = queue
        for index in offsets.sorted(by: >) {
            newQueue.remove(at: index)
        }
        queue = newQueue

        if newQueue.isEmpty {
            stopAndClear()
            return
        }

        if removingCurrent {
            let safeIndex = min(currentIndex, newQueue.count - 1)
            playTrack(at: safeIndex)
        } else if let currentTrack,
                  let updatedIndex = newQueue.firstIndex(where: { $0.id == currentTrack.id }) {
            currentIndex = updatedIndex
        }
    }

    func stopAndClear() {
        lyricsTask?.cancel()
        artworkTask?.cancel()
        cleanupCurrentItemObservers()
        player.pause()
        player.replaceCurrentItem(with: nil)
        queue = []
        currentIndex = 0
        currentTrack = nil
        isPlaying = false
        isLoading = false
        currentTime = 0
        duration = 0
        lyrics = []
        activeLyricIndex = nil
        currentArtwork = nil
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    // MARK: - Favorites (GRDB Persistence)

    func isFavorite(_ track: MusicTrack) -> Bool {
        favoriteIDs.contains(track.id)
    }

    func refreshFavorites() async {
        do {
            let ids = try await DatabaseManager.shared.read { db in
                let tracks = try MusicTrack
                    .filter(MusicTrack.Columns.isFavorite == true)
                    .fetchAll(db)
                return Set(tracks.map(\.id))
            }
            favoriteIDs = ids
        } catch {
            // 数据库未就绪或预览环境下忽略
        }
    }

    func toggleFavorite(_ track: MusicTrack) async {
        let targetFavorite = !favoriteIDs.contains(track.id)
        if targetFavorite {
            favoriteIDs.insert(track.id)
        } else {
            favoriteIDs.remove(track.id)
        }

        var record = track
        record.isFavorite = targetFavorite
        record.addedAt = Date()
        let savedRecord = record

        do {
            try await DatabaseManager.shared.write { db in
                if targetFavorite {
                    try savedRecord.save(db)
                } else {
                    try MusicTrack.deleteOne(db, key: track.id)
                }
            }
        } catch {
            await refreshFavorites()
        }
    }

    // MARK: - Lyrics & Artwork

    private func loadLyrics(for track: MusicTrack) {
        lyricsTask?.cancel()
        isLyricsLoading = true

        lyricsTask = Task { [weak self] in
            guard let self else { return }
            do {
                let rawLRC = try await metingService.fetchLyrics(server: track.server, trackId: track.trackId)
                guard !Task.isCancelled else { return }
                let parsed = LRCParser.parse(rawLRC)
                self.lyrics = parsed
                self.activeLyricIndex = LRCParser.activeLineIndex(at: self.currentTime, in: parsed)
                self.isLyricsLoading = false
            } catch {
                guard !Task.isCancelled else { return }
                self.lyrics = []
                self.activeLyricIndex = nil
                self.isLyricsLoading = false
            }
        }
    }

    private func loadArtwork(for track: MusicTrack) {
        artworkTask?.cancel()

        let urlString = !track.albumPic.isEmpty
            ? track.albumPic
            : (metingService.pictureURL(server: track.server, trackId: track.trackId)?.absoluteString ?? "")

        guard let url = URL(string: urlString), !urlString.isEmpty else { return }

        if let cached = artworkCache.object(forKey: urlString as NSString) {
            currentArtwork = cached
            updateNowPlayingInfo()
            return
        }

        artworkTask = Task { [weak self] in
            guard let self else { return }
            do {
                let (data, _) = try await NetworkClient.shared.requestData(url: url, timeout: 10)
                guard !Task.isCancelled, let image = UIImage(data: data) else { return }
                self.artworkCache.setObject(image, forKey: urlString as NSString)
                self.currentArtwork = image
                self.updateNowPlayingInfo()
            } catch {
                // 封面加载失败不影响音频播放
            }
        }
    }

    // MARK: - AVPlayer Observation

    private func setupPeriodicTimeObserver() {
        let interval = CMTime(seconds: 0.25, preferredTimescale: 600)
        timeObserverToken = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let seconds = CMTimeGetSeconds(time)
                guard seconds.isFinite, !self.isUserScrubbing else { return }

                self.currentTime = max(0, seconds)
                if let itemDuration = self.player.currentItem?.duration {
                    let durSeconds = CMTimeGetSeconds(itemDuration)
                    if durSeconds.isFinite, durSeconds > 0 {
                        self.duration = durSeconds
                    }
                }
                self.activeLyricIndex = LRCParser.activeLineIndex(at: self.currentTime, in: self.lyrics)
            }
        }
    }

    private func observePlayerItem(_ item: AVPlayerItem) {
        itemStatusObservation = item.observe(\.status, options: [.initial, .new]) { [weak self] observedItem, _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch observedItem.status {
                case .readyToPlay:
                    self.isLoading = false
                    let durSeconds = CMTimeGetSeconds(observedItem.duration)
                    if durSeconds.isFinite, durSeconds > 0 {
                        self.duration = durSeconds
                    }
                    self.updateNowPlayingInfo()
                case .failed:
                    self.isLoading = false
                    self.isPlaying = false
                    self.errorMessage = observedItem.error?.localizedDescription ?? "音频加载失败"
                    self.updateNowPlayingInfo()
                case .unknown:
                    break
                @unknown default:
                    break
                }
            }
        }

        itemDurationObservation = item.observe(\.duration, options: [.new]) { [weak self] observedItem, _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let durSeconds = CMTimeGetSeconds(observedItem.duration)
                if durSeconds.isFinite, durSeconds > 0 {
                    self.duration = durSeconds
                    self.updateNowPlayingInfo()
                }
            }
        }

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.playNext(userInitiated: false)
            }
        }
    }

    private func cleanupCurrentItemObservers() {
        itemStatusObservation?.invalidate()
        itemStatusObservation = nil
        itemDurationObservation?.invalidate()
        itemDurationObservation = nil
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
    }

    // MARK: - Remote Command Center & Lock Screen Info

    private func setupRemoteCommandCenter() {
        let commandCenter = MPRemoteCommandCenter.shared()

        commandCenter.playCommand.isEnabled = true
        commandCenter.playCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.resume()
            }
            return .success
        }

        commandCenter.pauseCommand.isEnabled = true
        commandCenter.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.pause()
            }
            return .success
        }

        commandCenter.togglePlayPauseCommand.isEnabled = true
        commandCenter.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.togglePlayPause()
            }
            return .success
        }

        commandCenter.nextTrackCommand.isEnabled = true
        commandCenter.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.playNext(userInitiated: true)
            }
            return .success
        }

        commandCenter.previousTrackCommand.isEnabled = true
        commandCenter.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.playPrevious()
            }
            return .success
        }

        commandCenter.changePlaybackPositionCommand.isEnabled = true
        commandCenter.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let positionEvent = event as? MPChangePlaybackPositionCommandEvent else {
                return .commandFailed
            }
            let targetTime = positionEvent.positionTime
            Task { @MainActor [weak self] in
                self?.seek(to: targetTime)
            }
            return .success
        }
    }

    private func updateNowPlayingInfo() {
        guard let track = currentTrack else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }

        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.name,
            MPMediaItemPropertyArtist: track.artist,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: currentTime,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0
        ]

        if duration > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = duration
        }

        if let artworkImage = currentArtwork {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: artworkImage.size) { _ in
                artworkImage
            }
        }

        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    // MARK: - Audio Session

    private func activateAudioSession() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default)
            try session.setActive(true)
        } catch {
            print("[AudioPlayerManager] 激活音频会话失败: \(error.localizedDescription)")
        }
    }

    private func setupAudioSessionObservers() {
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] notification in
            guard let userInfo = notification.userInfo,
                  let typeValue = userInfo[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: typeValue) else {
                return
            }

            Task { @MainActor [weak self] in
                guard let self else { return }
                switch type {
                case .began:
                    self.pause()
                case .ended:
                    let optionsValue = userInfo[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
                    let options = AVAudioSession.InterruptionOptions(rawValue: optionsValue)
                    if options.contains(.shouldResume) {
                        self.resume()
                    }
                @unknown default:
                    break
                }
            }
        }

        routeChangeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] notification in
            guard let userInfo = notification.userInfo,
                  let reasonValue = userInfo[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  let reason = AVAudioSession.RouteChangeReason(rawValue: reasonValue) else {
                return
            }

            if reason == .oldDeviceUnavailable {
                Task { @MainActor [weak self] in
                    self?.pause()
                }
            }
        }
    }
}
