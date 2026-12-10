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

struct PlaylistPlaybackMemory: Codable, Equatable, Sendable {
    let playlistKey: String
    let trackId: String
    let trackName: String
    let positionSeconds: TimeInterval
    let updatedAt: Date
}

enum AudioSleepTimerOption: Equatable, Sendable {
    case off
    case minutes(Int)
    case afterCurrentTrack

    var title: String {
        switch self {
        case .off:
            return "未开启"
        case .minutes(let min):
            return "\(min) 分钟后暂停"
        case .afterCurrentTrack:
            return "播完本首暂停"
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
    @Published private(set) var playlists: [MusicPlaylist] = []
    @Published private(set) var playlistTrackCounts: [String: Int] = [:]
    @Published var playbackMode: PlaybackMode = .sequential
    @Published var audioQuality: MetingAudioQuality = MetingConfig.audioQuality {
        didSet {
            MetingConfig.audioQuality = audioQuality
        }
    }
    @Published private(set) var sleepTimerOption: AudioSleepTimerOption = .off
    @Published private(set) var sleepTimerRemainingSeconds: Int = 0
    @Published private(set) var playlistMemories: [String: PlaylistPlaybackMemory] = [:]
    @Published private(set) var activePlaylistKey: String?

    // MARK: - Private Properties

    private static let playlistMemoriesKey = "qf_music_playlist_memories_v1"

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
    private var streamResolveTask: Task<Void, Never>?
    private var sleepTimerTask: Task<Void, Never>?
    private var sleepDeadline: Date?
    private var pendingSeekOnReady: (trackId: String, seconds: TimeInterval)?
    private var lastMemorySavedDate: Date = .distantPast
    private var isUserScrubbing = false
    private var hasRetriedQualityFallback = false

    // MARK: - Init

    private init(metingService: MetingService = .shared) {
        self.metingService = metingService
        artworkCache.countLimit = 40
        player.automaticallyWaitsToMinimizeStalling = true
        loadPlaylistMemories()

        setupPeriodicTimeObserver()
        setupRemoteCommandCenter()
        setupAudioSessionObservers()

        Task {
            await refreshFavorites()
            await refreshPlaylists()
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

    func play(
        track: MusicTrack,
        in trackList: [MusicTrack],
        playlistKey: String? = nil,
        initialPosition: TimeInterval = 0
    ) {
        let resolvedQueue = trackList.isEmpty ? [track] : trackList
        queue = resolvedQueue
        activePlaylistKey = playlistKey
        let index = resolvedQueue.firstIndex(where: { $0.id == track.id }) ?? 0
        playTrack(at: index, initialPosition: initialPosition)
    }

    func playTrack(
        at index: Int,
        qualityOverride: MetingAudioQuality? = nil,
        initialPosition: TimeInterval = 0
    ) {
        guard queue.indices.contains(index) else { return }

        streamResolveTask?.cancel()
        currentIndex = index
        let track = queue[index]
        currentTrack = track
        errorMessage = nil
        isLoading = true
        currentTime = max(0, initialPosition)
        duration = 0
        lyrics = []
        activeLyricIndex = nil
        currentArtwork = nil
        hasRetriedQualityFallback = (qualityOverride != nil)
        pendingSeekOnReady = initialPosition > 1 ? (track.id, initialPosition) : nil

        if activePlaylistKey != nil {
            persistActivePlaylistMemory(positionOverride: initialPosition > 0 ? initialPosition : 0, force: true)
        }

        if track.server == ASMRService.asmrServerKey {
            activateAudioSession()
            cleanupCurrentItemObservers()
            player.pause()
            player.replaceCurrentItem(with: nil)

            let targetTrackId = track.id
            let path = track.trackId
            streamResolveTask = Task { [weak self] in
                guard let self else { return }
                do {
                    let resolvedURL = try await ASMRService.shared.resolvePlayableURL(for: path)
                    guard !Task.isCancelled, self.currentTrack?.id == targetTrackId else { return }
                    let headers = [
                        "User-Agent": NetworkClient.defaultUserAgent,
                        "Referer": "\(ASMRConfig.baseURLString)/"
                    ]
                    self.startAVPlayerPlayback(url: resolvedURL, headers: headers, track: track)
                } catch {
                    guard !Task.isCancelled, self.currentTrack?.id == targetTrackId else { return }
                    self.isLoading = false
                    self.isPlaying = false
                    self.errorMessage = error.localizedDescription
                }
            }
            updateNowPlayingInfo()
            loadLyrics(for: track)
            loadArtwork(for: track)
            return
        }

        let targetQuality = qualityOverride ?? audioQuality

        // 每次起播或切歌实时构造 Meting type=url&br=... 地址，交由 AVPlayer 处理 302 重定向
        guard let streamURL = metingService.streamURL(
            server: track.server,
            trackId: track.trackId,
            quality: targetQuality
        ) else {
            isLoading = false
            isPlaying = false
            errorMessage = MetingError.invalidTrackURL.localizedDescription
            return
        }

        activateAudioSession()
        cleanupCurrentItemObservers()
        let headers = ["User-Agent": NetworkClient.defaultUserAgent]
        startAVPlayerPlayback(url: streamURL, headers: headers, track: track)
        updateNowPlayingInfo()
        loadLyrics(for: track)
        loadArtwork(for: track)
    }

    private func startAVPlayerPlayback(url: URL, headers: [String: String], track: MusicTrack) {
        let asset = AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
        let item = AVPlayerItem(asset: asset)

        observePlayerItem(item)
        player.replaceCurrentItem(with: item)
        player.play()
        isPlaying = true
        updateNowPlayingInfo()
    }

    func enqueuePlayNext(_ track: MusicTrack) {
        if queue.isEmpty || currentTrack == nil {
            play(track: track, in: [track])
            return
        }

        var updated = queue
        if let existingIdx = updated.firstIndex(where: { $0.id == track.id }) {
            if existingIdx == currentIndex { return }
            updated.remove(at: existingIdx)
            if existingIdx < currentIndex {
                currentIndex = max(0, currentIndex - 1)
            }
        }
        let insertIndex = min(currentIndex + 1, updated.count)
        updated.insert(track, at: insertIndex)
        queue = updated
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
        persistActivePlaylistMemory(force: true)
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
        persistActivePlaylistMemory(positionOverride: clamped, force: true)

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

    func setSleepTimer(_ option: AudioSleepTimerOption) {
        sleepTimerTask?.cancel()
        sleepTimerTask = nil
        sleepDeadline = nil

        switch option {
        case .off:
            sleepTimerOption = .off
            sleepTimerRemainingSeconds = 0

        case .afterCurrentTrack:
            sleepTimerOption = .afterCurrentTrack
            sleepTimerRemainingSeconds = 0

        case .minutes(let rawMinutes):
            let clampedMinutes = max(1, min(rawMinutes, 1440))
            let totalSeconds = clampedMinutes * 60
            sleepTimerOption = .minutes(clampedMinutes)
            sleepTimerRemainingSeconds = totalSeconds
            let deadline = Date().addingTimeInterval(TimeInterval(totalSeconds))
            sleepDeadline = deadline

            sleepTimerTask = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    guard let self, !Task.isCancelled, let activeDeadline = self.sleepDeadline else { return }
                    let remaining = Int(ceil(activeDeadline.timeIntervalSinceNow))
                    if remaining <= 0 {
                        self.pause()
                        self.sleepTimerOption = .off
                        self.sleepTimerRemainingSeconds = 0
                        self.sleepDeadline = nil
                        self.sleepTimerTask = nil
                        return
                    }
                    self.sleepTimerRemainingSeconds = remaining
                }
            }
        }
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
        persistActivePlaylistMemory(force: true)
        activePlaylistKey = nil
        pendingSeekOnReady = nil
        lyricsTask?.cancel()
        artworkTask?.cancel()
        streamResolveTask?.cancel()
        setSleepTimer(.off)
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

    // MARK: - Playlist Playback Memory

    func memory(forPlaylistKey key: String) -> PlaylistPlaybackMemory? {
        playlistMemories[key]
    }

    func clearMemory(forPlaylistKey key: String) {
        playlistMemories.removeValue(forKey: key)
        if activePlaylistKey == key {
            activePlaylistKey = nil
        }
        savePlaylistMemoriesToDefaults()
    }

    private func loadPlaylistMemories() {
        guard let data = UserDefaults.standard.data(forKey: Self.playlistMemoriesKey),
              let decoded = try? JSONDecoder().decode([String: PlaylistPlaybackMemory].self, from: data) else {
            return
        }
        playlistMemories = decoded
    }

    private func savePlaylistMemoriesToDefaults() {
        if playlistMemories.count > 80 {
            let trimmed = playlistMemories
                .sorted { $0.value.updatedAt > $1.value.updatedAt }
                .prefix(60)
            playlistMemories = Dictionary(uniqueKeysWithValues: trimmed.map { ($0.key, $0.value) })
        }
        if let encoded = try? JSONEncoder().encode(playlistMemories) {
            UserDefaults.standard.set(encoded, forKey: Self.playlistMemoriesKey)
        }
    }

    private func persistActivePlaylistMemory(positionOverride: TimeInterval? = nil, force: Bool) {
        guard let key = activePlaylistKey, let track = currentTrack else { return }
        let now = Date()
        if !force, now.timeIntervalSince(lastMemorySavedDate) < 2.0 {
            return
        }
        lastMemorySavedDate = now
        let pos = max(0, positionOverride ?? currentTime)
        playlistMemories[key] = PlaylistPlaybackMemory(
            playlistKey: key,
            trackId: track.id,
            trackName: track.name,
            positionSeconds: pos,
            updatedAt: now
        )
        savePlaylistMemoriesToDefaults()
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

    // MARK: - Playlists (GRDB Persistence)

    func refreshPlaylists() async {
        do {
            let result = try await DatabaseManager.shared.read { db -> ([MusicPlaylist], [String: Int]) in
                let lists = try MusicPlaylist
                    .order(MusicPlaylist.Columns.updatedAt.desc)
                    .fetchAll(db)
                let allTracks = try MusicPlaylistTrack.fetchAll(db)
                var counts: [String: Int] = [:]
                for row in allTracks {
                    counts[row.playlistId, default: 0] += 1
                }
                return (lists, counts)
            }
            playlists = result.0
            playlistTrackCounts = result.1
        } catch {
            // 预览或数据库未就绪时忽略
        }
    }

    @discardableResult
    func createPlaylist(name: String, initialTracks: [MusicTrack] = []) async -> MusicPlaylist? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let now = Date()
        let playlist = MusicPlaylist(
            id: UUID().uuidString,
            name: trimmed,
            coverURL: initialTracks.first?.albumPic ?? "",
            sourceServer: nil,
            sourcePlaylistId: nil,
            createdAt: now,
            updatedAt: now
        )
        let dedupedTracks = MetingService.deduplicateTracks(initialTracks)

        do {
            try await DatabaseManager.shared.write { db in
                try playlist.insert(db)
                for (idx, track) in dedupedTracks.enumerated() {
                    let item = MusicPlaylistTrack(
                        id: "\(playlist.id)_\(track.id)",
                        playlistId: playlist.id,
                        trackId: track.id,
                        server: track.server,
                        rawTrackId: track.trackId,
                        name: track.name,
                        artist: track.artist,
                        albumPic: track.albumPic,
                        sortOrder: idx,
                        addedAt: now
                    )
                    try item.insert(db)
                }
            }
            await refreshPlaylists()
            return playlist
        } catch {
            return nil
        }
    }

    @discardableResult
    func saveImportedPlaylist(
        title: String,
        coverURL: String,
        server: MetingPlatform,
        playlistId: String,
        tracks: [MusicTrack]
    ) async -> MusicPlaylist? {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalTitle = trimmedTitle.isEmpty ? "\(server.shortName)歌单 \(playlistId)" : trimmedTitle
        let dedupedTracks = MetingService.deduplicateTracks(tracks)
        let resolvedCover = !coverURL.isEmpty ? coverURL : (dedupedTracks.first?.albumPic ?? "")
        let localId = "imported_\(server.rawValue)_\(playlistId)"
        let now = Date()

        let playlist = MusicPlaylist(
            id: localId,
            name: finalTitle,
            coverURL: resolvedCover,
            sourceServer: server.rawValue,
            sourcePlaylistId: playlistId,
            createdAt: now,
            updatedAt: now
        )

        do {
            try await DatabaseManager.shared.write { db in
                try playlist.save(db)
                try db.execute(
                    sql: "DELETE FROM music_playlist_tracks WHERE playlistId = ?",
                    arguments: [localId]
                )
                for (idx, track) in dedupedTracks.enumerated() {
                    let row = MusicPlaylistTrack(
                        id: "\(localId)_\(track.id)",
                        playlistId: localId,
                        trackId: track.id,
                        server: track.server,
                        rawTrackId: track.trackId,
                        name: track.name,
                        artist: track.artist,
                        albumPic: track.albumPic,
                        sortOrder: idx,
                        addedAt: now
                    )
                    try row.insert(db)
                }
            }
            await refreshPlaylists()
            return playlist
        } catch {
            return nil
        }
    }

    @discardableResult
    func addTracks(_ tracks: [MusicTrack], toPlaylistId playlistId: String) async -> Int {
        let deduped = MetingService.deduplicateTracks(tracks)
        guard !deduped.isEmpty else { return 0 }
        let now = Date()

        do {
            let addedCount = try await DatabaseManager.shared.write { db -> Int in
                guard var playlist = try MusicPlaylist.fetchOne(db, key: playlistId) else {
                    return 0
                }
                let existingRows = try MusicPlaylistTrack
                    .filter(MusicPlaylistTrack.Columns.playlistId == playlistId)
                    .fetchAll(db)
                let existingTrackIDs = Set(existingRows.map(\.trackId))
                var nextOrder = (existingRows.map(\.sortOrder).max() ?? -1) + 1
                var count = 0

                for track in deduped {
                    guard !existingTrackIDs.contains(track.id) else { continue }
                    let row = MusicPlaylistTrack(
                        id: "\(playlistId)_\(track.id)",
                        playlistId: playlistId,
                        trackId: track.id,
                        server: track.server,
                        rawTrackId: track.trackId,
                        name: track.name,
                        artist: track.artist,
                        albumPic: track.albumPic,
                        sortOrder: nextOrder,
                        addedAt: now
                    )
                    try row.insert(db)
                    nextOrder += 1
                    count += 1
                }

                if playlist.coverURL.isEmpty, let firstPic = deduped.first(where: { !$0.albumPic.isEmpty })?.albumPic {
                    playlist.coverURL = firstPic
                }
                playlist.updatedAt = now
                try playlist.save(db)
                return count
            }
            await refreshPlaylists()
            return addedCount
        } catch {
            return 0
        }
    }

    func removeTrack(trackId: String, fromPlaylistId playlistId: String) async {
        let rowId = "\(playlistId)_\(trackId)"
        do {
            try await DatabaseManager.shared.write { db in
                try MusicPlaylistTrack.deleteOne(db, key: rowId)
                if var playlist = try MusicPlaylist.fetchOne(db, key: playlistId) {
                    playlist.updatedAt = Date()
                    try playlist.save(db)
                }
            }
            await refreshPlaylists()
        } catch {
            await refreshPlaylists()
        }
    }

    func renamePlaylist(_ playlistId: String, name: String) async {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            try await DatabaseManager.shared.write { db in
                if var playlist = try MusicPlaylist.fetchOne(db, key: playlistId) {
                    playlist.name = trimmed
                    playlist.updatedAt = Date()
                    try playlist.save(db)
                }
            }
            await refreshPlaylists()
        } catch {
            await refreshPlaylists()
        }
    }

    func deletePlaylist(_ playlistId: String) async {
        do {
            _ = try await DatabaseManager.shared.write { db in
                try MusicPlaylist.deleteOne(db, key: playlistId)
            }
            await refreshPlaylists()
        } catch {
            await refreshPlaylists()
        }
    }

    func fetchTracks(forPlaylistId playlistId: String) async -> [MusicTrack] {
        (try? await DatabaseManager.shared.read { db in
            let rows = try MusicPlaylistTrack
                .filter(MusicPlaylistTrack.Columns.playlistId == playlistId)
                .order(MusicPlaylistTrack.Columns.sortOrder.asc)
                .fetchAll(db)
            return rows.map { $0.toMusicTrack() }
        }) ?? []
    }

    // MARK: - Lyrics & Artwork

    private func loadLyrics(for track: MusicTrack) {
        lyricsTask?.cancel()
        guard track.server != ASMRService.asmrServerKey else {
            lyrics = []
            activeLyricIndex = nil
            isLyricsLoading = false
            return
        }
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

        let urlString: String
        if !track.albumPic.isEmpty {
            urlString = track.albumPic
        } else if track.server == ASMRService.asmrServerKey {
            return
        } else {
            urlString = metingService.pictureURL(server: track.server, trackId: track.trackId)?.absoluteString ?? ""
        }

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
                if self.isPlaying && self.activePlaylistKey != nil {
                    self.persistActivePlaylistMemory(force: false)
                }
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
                    if let pending = self.pendingSeekOnReady, pending.trackId == self.currentTrack?.id {
                        self.pendingSeekOnReady = nil
                        if durSeconds <= 0 || pending.seconds < durSeconds - 2 {
                            self.seek(to: pending.seconds)
                        }
                    }
                    self.updateNowPlayingInfo()
                case .failed:
                    if !self.hasRetriedQualityFallback && self.audioQuality == .lossless {
                        self.hasRetriedQualityFallback = true
                        self.playTrack(at: self.currentIndex, qualityOverride: .veryHigh)
                        return
                    }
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
                guard let self else { return }
                if self.sleepTimerOption == .afterCurrentTrack {
                    self.pause()
                    self.setSleepTimer(.off)
                } else {
                    self.playNext(userInitiated: false)
                }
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
