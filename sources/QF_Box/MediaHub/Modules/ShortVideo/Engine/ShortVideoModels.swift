import Foundation

enum ShortVideoSourceConfig {
    static let pluginId = "com.hghubx.huangguo"
    static let sourceName = "黄果短剧"
    static let protocolName = "dx150-edge-v1"
    static let primaryOrigin = "https://huangguoai.com"
    static let publishOrigin = "https://gitlab.com/huangguotv"
    static let imageDecryptKey = "f5d965df75336270"
    static let imageDecryptIV = "97b60394abc2fbe1"
}

enum ShortVideoChannelKind: String, Hashable, Sendable {
    case video
    case post
}

struct ShortVideoSortOption: Identifiable, Hashable, Sendable {
    var id: String { value }
    let value: String
    let label: String
}

struct ShortVideoChannel: Identifiable, Hashable, Sendable {
    let id: String
    let label: String
    let iconName: String
    let kind: ShortVideoChannelKind
    let sorts: [ShortVideoSortOption]

    static let allChannels: [ShortVideoChannel] = [
        ShortVideoChannel(
            id: "newest",
            label: "最近上新",
            iconName: "clock",
            kind: .video,
            sorts: []
        ),
        ShortVideoChannel(
            id: "recommend",
            label: "热门推荐",
            iconName: "star",
            kind: .video,
            sorts: []
        ),
        ShortVideoChannel(
            id: "ai-duanju",
            label: "AI成人短剧",
            iconName: "film",
            kind: .video,
            sorts: [
                ShortVideoSortOption(value: "latest", label: "最新"),
                ShortVideoSortOption(value: "hot_window", label: "热播"),
                ShortVideoSortOption(value: "random", label: "随机")
            ]
        ),
        ShortVideoChannel(
            id: "ai-manju",
            label: "AI成人漫剧",
            iconName: "sparkles",
            kind: .video,
            sorts: [
                ShortVideoSortOption(value: "latest", label: "最新"),
                ShortVideoSortOption(value: "hot_window", label: "热播"),
                ShortVideoSortOption(value: "random", label: "随机")
            ]
        ),
        ShortVideoChannel(
            id: "original",
            label: "原创",
            iconName: "rosette",
            kind: .video,
            sorts: [
                ShortVideoSortOption(value: "全部原创", label: "全部原创"),
                ShortVideoSortOption(value: "原创漫剧", label: "原创漫剧"),
                ShortVideoSortOption(value: "原创短剧", label: "原创短剧")
            ]
        ),
        ShortVideoChannel(
            id: "remen-chigua",
            label: "吃瓜视频",
            iconName: "flame",
            kind: .post,
            sorts: [
                ShortVideoSortOption(value: "latest", label: "最新")
            ]
        )
    ]
}

enum ShortVideoRankKind: String, CaseIterable, Identifiable, Sendable {
    case hot = "hot"
    case recommend = "recommend"
    case potential = "potential"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .hot: return "热门榜"
        case .recommend: return "推荐榜"
        case .potential: return "潜力榜"
        }
    }
}

struct ShortVideoAuthor: Hashable, Sendable {
    let id: Int
    let name: String
    let avatar: String
}

struct ShortVideoItem: Identifiable, Hashable, Sendable {
    var id: String { "\(kind.rawValue)_\(itemId)" }
    let itemId: Int
    let kind: ShortVideoChannelKind
    let title: String
    let cover: String
    let description: String
    let episodeCount: Int
    let isFinished: Bool
    let isOriginal: Bool
    let hotCount: Int
    let score: Double
    let tags: [String]
    let createdAt: String
    let durationText: String
    let cateName: String
    let rank: Int?
    let author: ShortVideoAuthor?

    var formattedHotCount: String {
        Self.formatCount(hotCount)
    }

    var formattedEpisodeBadge: String {
        if kind == .post {
            return "吃瓜"
        }
        if episodeCount > 0 {
            return isFinished ? "全\(episodeCount)集" : "更新\(episodeCount)集"
        }
        return cateName.isEmpty ? "短剧" : cateName
    }

    static func formatCount(_ count: Int) -> String {
        if count >= 100_000_000 {
            return String(format: "%.1f亿", Double(count) / 100_000_000.0)
        }
        if count >= 10_000 {
            return String(format: "%.1f万", Double(count) / 10_000.0)
        }
        return "\(max(0, count))"
    }
}

struct ShortVideoPage: Sendable {
    let items: [ShortVideoItem]
    let page: Int
    let totalPages: Int
    let totalCount: Int

    var hasMore: Bool {
        page < totalPages && !items.isEmpty
    }
}

struct ShortVideoEpisode: Identifiable, Hashable, Sendable {
    var id: Int { ep }
    let ep: Int
    let title: String
    let durationText: String
    let directURL: String
}

struct ShortPlaybackResult: Sendable {
    let urls: [URL]
    let customHeaders: [String: String]
}

struct ShortVideoDetail: Sendable {
    let id: Int
    let kind: ShortVideoChannelKind
    let title: String
    let cover: String
    let description: String
    let episodeCount: Int
    let isFinished: Bool
    let score: Double
    let hotCount: Int
    let likeCount: Int
    let collectCount: Int
    let commentCount: Int
    let tags: [String]
    let actors: [String]
    let createdAt: String
    let author: ShortVideoAuthor?
    let episodes: [ShortVideoEpisode]
    let postPlayURL: String
    let postImages: [String]
}

struct ShortTagItem: Identifiable, Hashable, Sendable {
    var id: String { name }
    let name: String
    let slug: String
    let count: Int

    init(name: String, slug: String, count: Int = 0) {
        self.name = name
        self.slug = slug
        self.count = count
    }
}

struct ShortTagGroup: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let tags: [ShortTagItem]
}

struct ShortTagCatalog: Sendable {
    let hot: [ShortTagItem]
    let groups: [ShortTagGroup]
}

struct ShortSearchHotItem: Identifiable, Hashable, Sendable {
    var id: Int { videoId }
    let videoId: Int
    let title: String
    let plays: String
}

struct ShortCommentItem: Identifiable, Hashable, Sendable {
    let id: String
    let authorName: String
    let authorAvatar: String
    let content: String
    let createdAt: String
    let likeCount: Int
}

enum ShortVideoTagExclusionStore {
    private static let storageKey = "qf_short_video_excluded_tags"

    static func loadExcludedTags() -> [String] {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode([String].self, from: data) else {
            return []
        }
        return normalize(decoded)
    }

    static func saveExcludedTags(_ tags: [String]) {
        let normalized = normalize(tags)
        if normalized.isEmpty {
            UserDefaults.standard.removeObject(forKey: storageKey)
        } else if let encoded = try? JSONEncoder().encode(normalized) {
            UserDefaults.standard.set(encoded, forKey: storageKey)
        }
    }

    static func containsTag(_ candidate: String, in list: [String]) -> Bool {
        let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return list.contains { $0.caseInsensitiveCompare(trimmed) == .orderedSame }
    }

    static func toggleTag(_ tagName: String, in current: [String]) -> [String] {
        let trimmed = tagName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return current }
        var updated = current
        if let idx = updated.firstIndex(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            updated.remove(at: idx)
        } else {
            updated.append(trimmed)
        }
        let normalized = normalize(updated)
        saveExcludedTags(normalized)
        return normalized
    }

    static func removeTag(_ tagName: String, from current: [String]) -> [String] {
        let trimmed = tagName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return current }
        let updated = current.filter { $0.caseInsensitiveCompare(trimmed) != .orderedSame }
        let normalized = normalize(updated)
        saveExcludedTags(normalized)
        return normalized
    }

    static func filterExcluded(_ items: [ShortVideoItem], excludedTags: [String]) -> [ShortVideoItem] {
        guard !excludedTags.isEmpty else { return items }
        return items.filter { item in
            !item.tags.contains { tag in
                containsTag(tag, in: excludedTags)
            }
        }
    }

    private static func normalize(_ raw: [String]) -> [String] {
        var result: [String] = []
        for entry in raw {
            let trimmed = entry.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if !result.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) {
                result.append(trimmed)
            }
        }
        return result
    }
}
