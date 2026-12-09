import Foundation

/// 模式二：自定义 JS 扩展影视源（依托 JSSandboxEngine 执行脚本）
final class JSVideoSource: VideoSourceProvider, @unchecked Sendable {
    private let sourceId: String
    private let sourceName: String
    private let script: String
    private let engine = JSSandboxEngine()
    private var isScriptLoaded = false
    private let loadLock = NSLock()

    init(source: VideoSourceConfig) {
        self.sourceId = source.id
        self.sourceName = source.name
        self.script = source.content
    }

    func fetchCategories() async throws -> [VideoCategory] {
        try await ensureLoaded()
        let data = try await engine.callJSONFunction("getCategories")
        let raw = try JSONDecoder().decode([JSCategoryDTO].self, from: data)
        return raw.map { VideoCategory(id: $0.id, name: $0.name) }
    }

    func fetchVideoList(categoryId: String?, page: Int) async throws -> [VideoSummary] {
        try await ensureLoaded()
        let data = try await engine.callJSONFunction(
            "getVideoList",
            arguments: [categoryId ?? "", max(1, page)]
        )
        let raw = try JSONDecoder().decode([JSVideoItemDTO].self, from: data)
        return raw.map { toSummary($0) }
    }

    func search(keyword: String, page: Int) async throws -> [VideoSummary] {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        try await ensureLoaded()
        let data = try await engine.callJSONFunction(
            "search",
            arguments: [trimmed, max(1, page)]
        )
        let raw = try JSONDecoder().decode([JSVideoItemDTO].self, from: data)
        return raw.map { toSummary($0) }
    }

    func fetchVideoDetail(vodId: String) async throws -> VideoDetail {
        try await ensureLoaded()
        let data = try await engine.callJSONFunction("getVideoDetail", arguments: [vodId])
        let raw = try JSONDecoder().decode(JSDetailDTO.self, from: data)

        let playSources = (raw.playSources ?? []).map { source in
            let episodes = source.episodes.enumerated().map { idx, ep in
                VideoEpisode(index: idx, title: ep.title, url: ep.url)
            }
            return VideoPlaySource(name: source.name, episodes: episodes)
        }

        return VideoDetail(
            sourceId: sourceId,
            sourceName: sourceName,
            vodId: raw.vodId,
            title: raw.title,
            cover: raw.cover ?? "",
            desc: raw.desc ?? "",
            playSources: playSources
        )
    }

    // MARK: - Private

    private func ensureLoaded() async throws {
        let alreadyLoaded: Bool = loadLock.withLock { isScriptLoaded }
        if alreadyLoaded { return }

        try await engine.loadScript(script)
        loadLock.withLock {
            isScriptLoaded = true
        }
    }

    private func toSummary(_ item: JSVideoItemDTO) -> VideoSummary {
        VideoSummary(
            sourceId: sourceId,
            sourceName: sourceName,
            vodId: item.vodId,
            title: item.title,
            cover: item.cover ?? "",
            remarks: item.remarks ?? ""
        )
    }
}

private extension NSLock {
    func withLock<T>(_ body: () -> T) -> T {
        lock()
        defer { unlock() }
        return body()
    }
}

// MARK: - JS Bridge DTOs

private struct JSCategoryDTO: Decodable {
    let id: String
    let name: String

    enum CodingKeys: String, CodingKey {
        case id, name
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let s = try? c.decode(String.self, forKey: .id) {
            id = s
        } else if let i = try? c.decode(Int.self, forKey: .id) {
            id = String(i)
        } else {
            id = ""
        }
        name = (try? c.decode(String.self, forKey: .name)) ?? ""
    }
}

private struct JSVideoItemDTO: Decodable {
    let vodId: String
    let title: String
    let cover: String?
    let remarks: String?

    enum CodingKeys: String, CodingKey {
        case vodId, title, cover, remarks
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let s = try? c.decode(String.self, forKey: .vodId) {
            vodId = s
        } else if let i = try? c.decode(Int64.self, forKey: .vodId) {
            vodId = String(i)
        } else {
            vodId = UUID().uuidString
        }
        title = (try? c.decode(String.self, forKey: .title)) ?? "未命名"
        cover = try? c.decodeIfPresent(String.self, forKey: .cover)
        remarks = try? c.decodeIfPresent(String.self, forKey: .remarks)
    }
}

private struct JSDetailDTO: Decodable {
    let vodId: String
    let title: String
    let cover: String?
    let desc: String?
    let playSources: [JSPlaySourceDTO]?

    enum CodingKeys: String, CodingKey {
        case vodId, title, cover, desc, playSources
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let s = try? c.decode(String.self, forKey: .vodId) {
            vodId = s
        } else if let i = try? c.decode(Int64.self, forKey: .vodId) {
            vodId = String(i)
        } else {
            vodId = ""
        }
        title = (try? c.decode(String.self, forKey: .title)) ?? "未命名"
        cover = try? c.decodeIfPresent(String.self, forKey: .cover)
        desc = try? c.decodeIfPresent(String.self, forKey: .desc)
        playSources = try? c.decodeIfPresent([JSPlaySourceDTO].self, forKey: .playSources)
    }
}

private struct JSPlaySourceDTO: Decodable {
    let name: String
    let episodes: [JSEpisodeDTO]
}

private struct JSEpisodeDTO: Decodable {
    let title: String
    let url: String
}
