import Foundation

enum MetingError: LocalizedError {
    case invalidBaseURL
    case invalidPlaylistInput
    case invalidTrackURL
    case emptyResults

    var errorDescription: String? {
        switch self {
        case .invalidBaseURL:
            return "Meting API 地址格式无效"
        case .invalidPlaylistInput:
            return "未能识别有效的歌单 ID 或分享链接"
        case .invalidTrackURL:
            return "无法生成音频播放地址"
        case .emptyResults:
            return "未找到相关曲目"
        }
    }
}

struct NeteaseRecommendedPlaylist: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let coverURL: String
    let playCount: Int64
    let trackCount: Int
    let copywriter: String
}

struct NeteaseToplistSummary: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let coverURL: String
    let updateFrequency: String
    let description: String
}

struct NeteaseRecommendationsBundle: Sendable {
    let playlists: [NeteaseRecommendedPlaylist]
    let newSongs: [MusicTrack]
    let toplists: [NeteaseToplistSummary]
}

struct ImportedPlaylistResult: Sendable {
    let platform: MetingPlatform
    let playlistId: String
    let title: String
    let coverURL: String
    let tracks: [MusicTrack]
}

final class MetingService: Sendable {
    static let shared = MetingService()

    private let networkClient: NetworkClient

    init(networkClient: NetworkClient = .shared) {
        self.networkClient = networkClient
    }

    // MARK: - Search (Qijieya Meting + Direct Fallback)

    func search(
        keyword: String,
        platform: MetingPlatform,
        page: Int = 1,
        limit: Int = 30
    ) async throws -> [MusicTrack] {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        // 1. 优先按祈杰 Meting 文档携带 page / limit / search_type 请求
        let metingURL = try buildURL(
            server: platform.rawValue,
            type: "search",
            id: trimmed,
            extraItems: [
                URLQueryItem(name: "page", value: String(max(1, page))),
                URLQueryItem(name: "limit", value: String(limit)),
                URLQueryItem(name: "search_type", value: "1")
            ]
        )

        if let rawTracks = try? await networkClient.getJSON([MetingRawTrack].self, url: metingURL, timeout: 10) {
            let mapped = Self.deduplicateTracks(
                rawTracks.compactMap { $0.toMusicTrack(server: platform.rawValue, service: self) }
            )
            if !mapped.isEmpty {
                return mapped
            }
        }

        // 2. Meting type=search 节点受限返回空数组时，自动回退平台官方搜索索引（播放仍走 Meting type=url）
        switch platform {
        case .netease:
            return try await searchNeteaseDirect(keyword: trimmed, page: page, limit: limit)
        case .tencent:
            return try await searchTencentDirect(keyword: trimmed, page: page, limit: limit)
        }
    }

    func fetchSong(id trackId: String, platform: MetingPlatform) async throws -> MusicTrack? {
        let url = try buildURL(server: platform.rawValue, type: "song", id: trackId)
        let rawTracks = try await networkClient.getJSON([MetingRawTrack].self, url: url, timeout: 10)
        return rawTracks.first?.toMusicTrack(server: platform.rawValue, service: self)
    }

    // MARK: - Playlists & Import

    func fetchPlaylist(id playlistId: String, platform: MetingPlatform) async throws -> [MusicTrack] {
        let trimmed = playlistId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw MetingError.invalidPlaylistInput
        }

        let url = try buildURL(server: platform.rawValue, type: "playlist", id: trimmed)
        do {
            let rawTracks = try await networkClient.getJSON([MetingRawTrack].self, url: url, timeout: 15)
            let mapped = Self.deduplicateTracks(
                rawTracks.compactMap { $0.toMusicTrack(server: platform.rawValue, service: self) }
            )
            if !mapped.isEmpty {
                return mapped
            }
        } catch {
            if platform != .netease {
                throw error
            }
        }

        // 网易云备用歌单详情兜底（兼容 Meting 临时波动）
        if platform == .netease,
           let detail = try? await fetchNeteasePlaylistDetail(id: trimmed),
           !detail.tracks.isEmpty {
            return detail.tracks
        }

        return []
    }

    func importPlaylist(
        from input: String,
        fallbackPlatform: MetingPlatform
    ) async throws -> ImportedPlaylistResult {
        var resolvedInput = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !resolvedInput.isEmpty else {
            throw MetingError.invalidPlaylistInput
        }

        var parsed = Self.parsePlaylistInput(resolvedInput, fallbackPlatform: fallbackPlatform)

        // 支持短链接（如 163cn.tv / c6.y.qq.com）与分享文案中的 URL 重定向解析
        if parsed == nil, let shareURL = Self.extractFirstHTTPURL(from: resolvedInput) {
            if let redirected = await resolveRedirectedURL(shareURL) {
                resolvedInput = redirected
                parsed = Self.parsePlaylistInput(redirected, fallbackPlatform: fallbackPlatform)
            }
        }

        guard let parsed else {
            throw MetingError.invalidPlaylistInput
        }

        if parsed.platform == .netease {
            async let metingTracksTask = try? fetchPlaylist(id: parsed.playlistId, platform: .netease)
            async let metaTask = try? fetchNeteasePlaylistDetail(id: parsed.playlistId)

            let metingTracks = (await metingTracksTask) ?? []
            let detailMeta = await metaTask

            let resolvedTracks = Self.deduplicateTracks(
                !metingTracks.isEmpty ? metingTracks : (detailMeta?.tracks ?? [])
            )
            let title = (detailMeta?.title.isEmpty == false ? detailMeta?.title : nil)
                ?? "网易云歌单 \(parsed.playlistId)"
            let coverURL = (detailMeta?.coverURL.isEmpty == false ? detailMeta?.coverURL : nil)
                ?? resolvedTracks.first?.albumPic
                ?? ""

            return ImportedPlaylistResult(
                platform: .netease,
                playlistId: parsed.playlistId,
                title: title,
                coverURL: Self.httpsURLString(coverURL),
                tracks: resolvedTracks
            )
        } else {
            let tracks = try await fetchPlaylist(id: parsed.playlistId, platform: .tencent)
            return ImportedPlaylistResult(
                platform: .tencent,
                playlistId: parsed.playlistId,
                title: "QQ音乐歌单 \(parsed.playlistId)",
                coverURL: Self.httpsURLString(tracks.first?.albumPic ?? ""),
                tracks: tracks
            )
        }
    }

    // MARK: - Real Netease Cloud Music Recommendations

    func fetchNeteaseRecommendations() async throws -> NeteaseRecommendationsBundle {
        async let playlistsTask = fetchPersonalizedPlaylists(limit: 18)
        async let newSongsTask = fetchPersonalizedNewSongs(limit: 24)
        async let toplistsTask = fetchNeteaseToplists()

        let playlists = (try? await playlistsTask) ?? []
        let newSongs = (try? await newSongsTask) ?? []
        let toplists = (try? await toplistsTask) ?? []

        // 推荐歌单与榜单之间也做 ID 去重，确保推荐流无任何重复项
        let playlistIDs = Set(playlists.map(\.id))
        let uniqueToplists = toplists.filter { !playlistIDs.contains($0.id) }

        return NeteaseRecommendationsBundle(
            playlists: playlists,
            newSongs: newSongs,
            toplists: uniqueToplists
        )
    }

    // MARK: - Lyrics, Stream & Picture URLs (Qijieya Docs)

    func fetchLyrics(server: String, trackId: String) async throws -> String {
        let url = try buildURL(server: server, type: "lrc", id: trackId)
        let rawText = try await networkClient.getText(url: url)

        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("{"),
           let data = trimmed.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let lrc = json["lrc"] as? String {
                return lrc
            }
            if let lyric = json["lyric"] as? String {
                return lyric
            }
        }
        return rawText
    }

    /// 每次起播或切歌时实时拼接 type=url & br=<音质>，交由 AVPlayer 处理 302 重定向（严禁持久化 CDN 直链）
    func streamURL(
        server: String,
        trackId: String,
        quality: MetingAudioQuality = MetingConfig.audioQuality
    ) -> URL? {
        try? buildURL(
            server: server,
            type: "url",
            id: trackId,
            extraItems: [URLQueryItem(name: "br", value: String(quality.rawValue))]
        )
    }

    /// 祈杰文档规范：type=pic&id=...&cover=500
    func pictureURL(server: String, trackId: String, cover: Int = 500) -> URL? {
        try? buildURL(
            server: server,
            type: "pic",
            id: trackId,
            extraItems: [URLQueryItem(name: "cover", value: String(cover))]
        )
    }

    // MARK: - Playlist Share Link Parsing

    /// 支持纯数字 ID、网易云/QQ 音乐各种分享链接与文案
    static func parsePlaylistInput(
        _ rawInput: String,
        fallbackPlatform: MetingPlatform
    ) -> (platform: MetingPlatform, playlistId: String)? {
        let input = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty else { return nil }

        // 1. 纯数字歌单 ID
        if input.range(of: #"^\d{4,}$"#, options: .regularExpression) != nil {
            return (fallbackPlatform, input)
        }

        // 2. 识别平台关键词
        let lowercased = input.lowercased()
        let detectedPlatform: MetingPlatform
        if lowercased.contains("163.com") || lowercased.contains("163cn.tv") {
            detectedPlatform = .netease
        } else if lowercased.contains("qq.com") {
            detectedPlatform = .tencent
        } else {
            detectedPlatform = fallbackPlatform
        }

        // 3. 匹配各种分享路径：?id=、&id=、#/playlist?id=、/playlist/123456、disstid=、taoge.html?id=
        let patterns = [
            #"[?&#]id=(\d+)"#,
            #"playlist/(\d+)"#,
            #"disstid=(\d+)"#,
            #"/taoge\.html\?[^#\s]*\bid=(\d+)"#
        ]

        for pattern in patterns {
            if let id = firstMatch(pattern: pattern, in: input) {
                return (detectedPlatform, id)
            }
        }

        return nil
    }

    static func deduplicateTracks(_ tracks: [MusicTrack]) -> [MusicTrack] {
        var seenIDs = Set<String>()
        var seenSignatures = Set<String>()
        var unique: [MusicTrack] = []
        unique.reserveCapacity(tracks.count)

        for track in tracks {
            let signature = "\(track.server)|\(track.name.lowercased())|\(track.artist.lowercased())"
            if seenIDs.contains(track.id) || seenSignatures.contains(signature) {
                continue
            }
            seenIDs.insert(track.id)
            seenSignatures.insert(signature)
            unique.append(track)
        }
        return unique
    }

    // MARK: - Private Netease / QQ Direct Endpoints

    private func fetchPersonalizedPlaylists(limit: Int) async throws -> [NeteaseRecommendedPlaylist] {
        guard let url = URL(string: "https://music.163.com/api/personalized/playlist?limit=\(limit)") else {
            return []
        }
        let res = try await networkClient.getJSON(
            NeteasePersonalizedPlaylistResponse.self,
            url: url,
            headers: ["Referer": "https://music.163.com/"],
            timeout: 10
        )

        var seen = Set<String>()
        var result: [NeteaseRecommendedPlaylist] = []
        for item in res.result ?? [] {
            let id = String(item.id)
            guard !seen.contains(id) else { continue }
            seen.insert(id)
            result.append(
                NeteaseRecommendedPlaylist(
                    id: id,
                    name: item.name,
                    coverURL: Self.httpsURLString(item.picUrl ?? ""),
                    playCount: item.playCount ?? 0,
                    trackCount: item.trackCount ?? 0,
                    copywriter: item.copywriter ?? ""
                )
            )
        }
        return result
    }

    private func fetchPersonalizedNewSongs(limit: Int) async throws -> [MusicTrack] {
        guard let url = URL(string: "https://music.163.com/api/personalized/newsong?limit=\(limit)") else {
            return []
        }
        let res = try await networkClient.getJSON(
            NeteasePersonalizedNewSongResponse.self,
            url: url,
            headers: ["Referer": "https://music.163.com/"],
            timeout: 10
        )

        let tracks: [MusicTrack] = (res.result ?? []).compactMap { item in
            let id = String(item.id)
            let artistNames = (item.song?.artists ?? []).map(\.name).filter { !$0.isEmpty }
            let artist = artistNames.isEmpty ? "未知歌手" : artistNames.joined(separator: " / ")
            let rawPic = item.picUrl ?? item.song?.album?.picUrl ?? ""
            let cover = !rawPic.isEmpty
                ? Self.httpsURLString(rawPic)
                : (pictureURL(server: MetingPlatform.netease.rawValue, trackId: id, cover: 500)?.absoluteString ?? "")

            return MusicTrack(
                id: "netease_\(id)",
                server: MetingPlatform.netease.rawValue,
                trackId: id,
                name: item.name,
                artist: artist,
                albumPic: cover,
                isFavorite: false,
                addedAt: Date()
            )
        }
        return Self.deduplicateTracks(tracks)
    }

    private func fetchNeteaseToplists() async throws -> [NeteaseToplistSummary] {
        guard let url = URL(string: "https://music.163.com/api/toplist") else {
            return []
        }
        let res = try await networkClient.getJSON(
            NeteaseToplistResponse.self,
            url: url,
            headers: ["Referer": "https://music.163.com/"],
            timeout: 10
        )

        var seen = Set<String>()
        var result: [NeteaseToplistSummary] = []
        for item in (res.list ?? []).prefix(16) {
            let id = String(item.id)
            guard !seen.contains(id) else { continue }
            seen.insert(id)
            result.append(
                NeteaseToplistSummary(
                    id: id,
                    name: item.name,
                    coverURL: Self.httpsURLString(item.coverImgUrl ?? ""),
                    updateFrequency: item.updateFrequency ?? "每日更新",
                    description: item.description ?? ""
                )
            )
        }
        return result
    }

    private func fetchNeteasePlaylistDetail(id: String) async throws -> (title: String, coverURL: String, tracks: [MusicTrack]) {
        guard let url = URL(string: "https://music.163.com/api/v6/playlist/detail?id=\(id)") else {
            return ("", "", [])
        }
        let res = try await networkClient.getJSON(
            NeteasePlaylistDetailResponse.self,
            url: url,
            headers: ["Referer": "https://music.163.com/"],
            timeout: 12
        )

        let title = res.playlist?.name ?? ""
        let cover = Self.httpsURLString(res.playlist?.coverImgUrl ?? "")
        let tracks: [MusicTrack] = (res.playlist?.tracks ?? []).compactMap { track in
            let tid = String(track.id)
            let artist = (track.ar ?? []).map(\.name).filter { !$0.isEmpty }.joined(separator: " / ")
            let pic = Self.httpsURLString(track.al?.picUrl ?? "")
            return MusicTrack(
                id: "netease_\(tid)",
                server: MetingPlatform.netease.rawValue,
                trackId: tid,
                name: track.name,
                artist: artist.isEmpty ? "未知歌手" : artist,
                albumPic: pic,
                isFavorite: false,
                addedAt: Date()
            )
        }
        return (title, cover, Self.deduplicateTracks(tracks))
    }

    private func searchNeteaseDirect(keyword: String, page: Int, limit: Int) async throws -> [MusicTrack] {
        var components = URLComponents(string: "https://music.163.com/api/search/get/web")
        components?.queryItems = [
            URLQueryItem(name: "s", value: keyword),
            URLQueryItem(name: "type", value: "1"),
            URLQueryItem(name: "offset", value: String(max(0, (page - 1) * limit))),
            URLQueryItem(name: "limit", value: String(limit))
        ]
        guard let url = components?.url else {
            throw MetingError.invalidBaseURL
        }

        let res = try await networkClient.getJSON(
            NeteaseSearchResponse.self,
            url: url,
            headers: ["Referer": "https://music.163.com/"],
            timeout: 10
        )

        let tracks: [MusicTrack] = (res.result?.songs ?? []).compactMap { song in
            let id = String(song.id)
            let artistNames = (song.artists ?? []).map(\.name).filter { !$0.isEmpty }
            let artist = artistNames.isEmpty ? "未知歌手" : artistNames.joined(separator: " / ")

            var cover = Self.httpsURLString(song.album?.picUrl ?? "")
            if cover.isEmpty, let picId = song.album?.picId, picId > 0 {
                cover = pictureURL(server: MetingPlatform.netease.rawValue, trackId: String(picId), cover: 500)?.absoluteString ?? ""
            }

            return MusicTrack(
                id: "netease_\(id)",
                server: MetingPlatform.netease.rawValue,
                trackId: id,
                name: song.name,
                artist: artist,
                albumPic: cover,
                isFavorite: false,
                addedAt: Date()
            )
        }
        return Self.deduplicateTracks(tracks)
    }

    private func searchTencentDirect(keyword: String, page: Int, limit: Int) async throws -> [MusicTrack] {
        var components = URLComponents(string: "https://c.y.qq.com/soso/fcgi-bin/client_search_cp")
        components?.queryItems = [
            URLQueryItem(name: "w", value: keyword),
            URLQueryItem(name: "format", value: "json"),
            URLQueryItem(name: "p", value: String(max(1, page))),
            URLQueryItem(name: "n", value: String(limit))
        ]
        guard let url = components?.url else {
            throw MetingError.invalidBaseURL
        }

        let res = try await networkClient.getJSON(
            QQSearchResponse.self,
            url: url,
            headers: ["Referer": "https://y.qq.com/"],
            timeout: 10
        )

        let tracks: [MusicTrack] = (res.data?.song?.list ?? []).compactMap { item in
            guard let mid = item.songmid, !mid.isEmpty else { return nil }
            let artists = (item.singer ?? []).map(\.name).filter { !$0.isEmpty }.joined(separator: " / ")
            let cover: String
            if let albumMid = item.albummid, !albumMid.isEmpty {
                cover = "https://y.gtimg.cn/music/photo_new/T002R500x500M000\(albumMid).jpg"
            } else {
                cover = pictureURL(server: MetingPlatform.tencent.rawValue, trackId: mid, cover: 500)?.absoluteString ?? ""
            }
            return MusicTrack(
                id: "tencent_\(mid)",
                server: MetingPlatform.tencent.rawValue,
                trackId: mid,
                name: item.songname,
                artist: artists.isEmpty ? "未知歌手" : artists,
                albumPic: cover,
                isFavorite: false,
                addedAt: Date()
            )
        }
        return Self.deduplicateTracks(tracks)
    }

    private func resolveRedirectedURL(_ url: URL) async -> String? {
        var request = URLRequest(url: url, timeoutInterval: 8)
        request.httpMethod = "GET"
        request.setValue(NetworkClient.defaultUserAgent, forHTTPHeaderField: "User-Agent")

        guard let (data, response) = try? await URLSession.shared.data(for: request) else {
            return nil
        }
        if let finalURL = response.url?.absoluteString,
           Self.parsePlaylistInput(finalURL, fallbackPlatform: .netease) != nil {
            return finalURL
        }
        if let html = String(data: data.prefix(4096), encoding: .utf8),
           Self.parsePlaylistInput(html, fallbackPlatform: .netease) != nil {
            return html
        }
        return response.url?.absoluteString
    }

    // MARK: - Helpers

    private func buildURL(
        server: String,
        type: String,
        id: String,
        extraItems: [URLQueryItem] = []
    ) throws -> URL {
        guard var components = URLComponents(string: MetingConfig.baseURLString) else {
            throw MetingError.invalidBaseURL
        }
        var items = components.queryItems ?? []
        let reservedKeys = Set(["server", "type", "id"] + extraItems.map(\.name))
        items.removeAll { reservedKeys.contains($0.name) }
        items.append(contentsOf: [
            URLQueryItem(name: "server", value: server),
            URLQueryItem(name: "type", value: type),
            URLQueryItem(name: "id", value: id)
        ])
        items.append(contentsOf: extraItems)
        components.queryItems = items

        guard let url = components.url else {
            throw MetingError.invalidBaseURL
        }
        return url
    }

    private static func httpsURLString(_ raw: String) -> String {
        if raw.hasPrefix("http://") {
            return "https://" + raw.dropFirst("http://".count)
        }
        return raw
    }

    private static func extractFirstHTTPURL(from text: String) -> URL? {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else {
            return nil
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return detector.firstMatch(in: text, options: [], range: range)?.url
    }

    private static func firstMatch(pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: range),
              match.numberOfRanges > 1,
              let captureRange = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return String(text[captureRange])
    }
}

// MARK: - Defensive Meting & Netease / QQ JSON Models

private struct MetingRawTrack: Decodable {
    let name: String
    let artist: String
    let trackId: String?
    let pic: String

    enum CodingKeys: String, CodingKey {
        case name, title, artist, author, id, songid, mid, url, pic, cover, lrc
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)

        let rawName = (try? container.decodeIfPresent(String.self, forKey: .name))
            ?? (try? container.decodeIfPresent(String.self, forKey: .title))
            ?? ""
        self.name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)

        if let artistString = try? container.decodeIfPresent(String.self, forKey: .artist) {
            self.artist = artistString
        } else if let artistArray = try? container.decodeIfPresent([String].self, forKey: .artist) {
            self.artist = artistArray.joined(separator: " / ")
        } else if let authorString = try? container.decodeIfPresent(String.self, forKey: .author) {
            self.artist = authorString
        } else {
            self.artist = "未知歌手"
        }

        let rawPic = (try? container.decodeIfPresent(String.self, forKey: .pic))
            ?? (try? container.decodeIfPresent(String.self, forKey: .cover))
            ?? ""
        self.pic = rawPic

        let urlString = try? container.decodeIfPresent(String.self, forKey: .url)
        let lrcString = try? container.decodeIfPresent(String.self, forKey: .lrc)

        self.trackId = Self.decodeStringOrInt(container, key: .id)
            ?? Self.decodeStringOrInt(container, key: .songid)
            ?? Self.decodeStringOrInt(container, key: .mid)
            ?? Self.extractQueryID(from: urlString)
            ?? Self.extractQueryID(from: lrcString)
            ?? Self.extractQueryID(from: rawPic)
    }

    func toMusicTrack(server: String, service: MetingService) -> MusicTrack? {
        guard !name.isEmpty, let trackId, !trackId.isEmpty else {
            return nil
        }
        var resolvedPic = !pic.isEmpty ? pic : (service.pictureURL(server: server, trackId: trackId)?.absoluteString ?? "")
        if resolvedPic.hasPrefix("http://") {
            resolvedPic = "https://" + resolvedPic.dropFirst("http://".count)
        }
        return MusicTrack(
            id: "\(server)_\(trackId)",
            server: server,
            trackId: trackId,
            name: name,
            artist: artist.isEmpty ? "未知歌手" : artist,
            albumPic: resolvedPic,
            isFavorite: false,
            addedAt: Date()
        )
    }

    private static func decodeStringOrInt(
        _ container: KeyedDecodingContainer<CodingKeys>,
        key: CodingKeys
    ) -> String? {
        if let str = try? container.decodeIfPresent(String.self, forKey: key), !str.isEmpty {
            return str
        }
        if let intVal = try? container.decodeIfPresent(Int64.self, forKey: key) {
            return String(intVal)
        }
        return nil
    }

    private static func extractQueryID(from urlString: String?) -> String? {
        guard let urlString,
              let components = URLComponents(string: urlString),
              let idValue = components.queryItems?.first(where: { $0.name == "id" })?.value,
              !idValue.isEmpty else {
            return nil
        }
        return idValue
    }
}

private struct NeteasePersonalizedPlaylistResponse: Decodable {
    let result: [Item]?
    struct Item: Decodable {
        let id: Int64
        let name: String
        let picUrl: String?
        let playCount: Int64?
        let trackCount: Int?
        let copywriter: String?
    }
}

private struct NeteasePersonalizedNewSongResponse: Decodable {
    let result: [Item]?
    struct Item: Decodable {
        let id: Int64
        let name: String
        let picUrl: String?
        let song: Song?
    }
    struct Song: Decodable {
        let artists: [Artist]?
        let album: Album?
    }
    struct Artist: Decodable {
        let name: String
    }
    struct Album: Decodable {
        let picUrl: String?
    }
}

private struct NeteaseToplistResponse: Decodable {
    let list: [Item]?
    struct Item: Decodable {
        let id: Int64
        let name: String
        let coverImgUrl: String?
        let updateFrequency: String?
        let description: String?
    }
}

private struct NeteasePlaylistDetailResponse: Decodable {
    let playlist: Playlist?
    struct Playlist: Decodable {
        let name: String?
        let coverImgUrl: String?
        let tracks: [Track]?
    }
    struct Track: Decodable {
        let id: Int64
        let name: String
        let ar: [Artist]?
        let al: Album?
    }
    struct Artist: Decodable {
        let name: String
    }
    struct Album: Decodable {
        let picUrl: String?
    }
}

private struct NeteaseSearchResponse: Decodable {
    let result: ResultBody?
    struct ResultBody: Decodable {
        let songs: [Song]?
    }
    struct Song: Decodable {
        let id: Int64
        let name: String
        let artists: [Artist]?
        let album: Album?
    }
    struct Artist: Decodable {
        let name: String
    }
    struct Album: Decodable {
        let picUrl: String?
        let picId: Int64?
    }
}

private struct QQSearchResponse: Decodable {
    let data: DataBody?
    struct DataBody: Decodable {
        let song: SongBody?
    }
    struct SongBody: Decodable {
        let list: [Item]?
    }
    struct Item: Decodable {
        let songmid: String?
        let songname: String
        let albummid: String?
        let singer: [Singer]?
    }
    struct Singer: Decodable {
        let name: String
    }
}
