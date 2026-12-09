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

final class MetingService: Sendable {
    static let shared = MetingService()

    private let networkClient: NetworkClient

    init(networkClient: NetworkClient = .shared) {
        self.networkClient = networkClient
    }

    // MARK: - Public API

    func search(keyword: String, platform: MetingPlatform) async throws -> [MusicTrack] {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let url = try buildURL(server: platform.rawValue, type: "search", id: trimmed)
        let rawTracks = try await networkClient.getJSON([MetingRawTrack].self, url: url)
        return rawTracks.compactMap { $0.toMusicTrack(server: platform.rawValue, service: self) }
    }

    func fetchPlaylist(id playlistId: String, platform: MetingPlatform) async throws -> [MusicTrack] {
        let trimmed = playlistId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw MetingError.invalidPlaylistInput
        }

        let url = try buildURL(server: platform.rawValue, type: "playlist", id: trimmed)
        let rawTracks = try await networkClient.getJSON([MetingRawTrack].self, url: url, timeout: 15)
        return rawTracks.compactMap { $0.toMusicTrack(server: platform.rawValue, service: self) }
    }

    func importPlaylist(from input: String, fallbackPlatform: MetingPlatform) async throws -> (platform: MetingPlatform, tracks: [MusicTrack]) {
        guard let parsed = Self.parsePlaylistInput(input, fallbackPlatform: fallbackPlatform) else {
            throw MetingError.invalidPlaylistInput
        }
        let tracks = try await fetchPlaylist(id: parsed.playlistId, platform: parsed.platform)
        return (parsed.platform, tracks)
    }

    func fetchLyrics(server: String, trackId: String) async throws -> String {
        let url = try buildURL(server: server, type: "lrc", id: trackId)
        let rawText = try await networkClient.getText(url: url)

        // 兼容少数 Meting 实例返回 JSON 包裹歌词的情况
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

    /// 每次起播或切歌时实时拼接 type=url 请求地址，交由 AVPlayer 处理 302 重定向（严禁持久化 CDN 直链）
    func streamURL(server: String, trackId: String) -> URL? {
        try? buildURL(server: server, type: "url", id: trackId)
    }

    func pictureURL(server: String, trackId: String) -> URL? {
        try? buildURL(server: server, type: "pic", id: trackId)
    }

    // MARK: - Playlist Share Link Parsing

    /// 支持纯数字 ID、网易云分享链接/文本、QQ 音乐分享链接/文本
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

        // 3. 匹配常见参数与路径格式：?id=123456、&id=123456、/playlist/123456、/playlist/123456.html
        let patterns = [
            #"[?&]id=(\d+)"#,
            #"/playlist/(\d+)"#,
            #"/taoge\.html\?[^#\s]*\bid=(\d+)"#
        ]

        for pattern in patterns {
            if let id = firstMatch(pattern: pattern, in: input) {
                return (detectedPlatform, id)
            }
        }

        return nil
    }

    // MARK: - Helpers

    private func buildURL(server: String, type: String, id: String) throws -> URL {
        guard var components = URLComponents(string: MetingConfig.baseURLString) else {
            throw MetingError.invalidBaseURL
        }
        var items = components.queryItems ?? []
        items.removeAll { ["server", "type", "id"].contains($0.name) }
        items.append(contentsOf: [
            URLQueryItem(name: "server", value: server),
            URLQueryItem(name: "type", value: type),
            URLQueryItem(name: "id", value: id)
        ])
        components.queryItems = items

        guard let url = components.url else {
            throw MetingError.invalidBaseURL
        }
        return url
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

// MARK: - Defensive Meting JSON Decoding

private struct MetingRawTrack: Decodable {
    let name: String
    let artist: String
    let trackId: String?
    let pic: String

    enum CodingKeys: String, CodingKey {
        case name
        case title
        case artist
        case author
        case id
        case songid
        case mid
        case url
        case pic
        case cover
        case lrc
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
        let resolvedPic = !pic.isEmpty ? pic : (service.pictureURL(server: server, trackId: trackId)?.absoluteString ?? "")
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
              let idItem = components.queryItems?.first(where: { $0.name == "id" }),
              let value = idItem.value,
              !value.isEmpty else {
            return nil
        }
        return value
    }
}
