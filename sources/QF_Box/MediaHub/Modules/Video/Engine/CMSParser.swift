import Foundation

protocol VideoSourceProvider: Sendable {
    func fetchCategories() async throws -> [VideoCategory]
    func fetchVideoList(categoryId: String?, page: Int) async throws -> [VideoSummary]
    func search(keyword: String, page: Int) async throws -> [VideoSummary]
    func fetchVideoDetail(vodId: String) async throws -> VideoDetail
}

enum VideoSourceError: LocalizedError {
    case invalidBaseURL(String)
    case detailNotFound

    var errorDescription: String? {
        switch self {
        case .invalidBaseURL(let url):
            return "无效的影视源地址: \(url)"
        case .detailNotFound:
            return "未获取到该影视的详情数据"
        }
    }
}

/// 标准苹果 CMS v10 (MacCMS) JSON 接口解析器
final class CMSParser: VideoSourceProvider, @unchecked Sendable {
    private let sourceId: String
    private let sourceName: String
    private let baseURLString: String
    private let networkClient: NetworkClient

    init(source: VideoSourceConfig, networkClient: NetworkClient = .shared) {
        self.sourceId = source.id
        self.sourceName = source.name
        self.baseURLString = source.content.trimmingCharacters(in: .whitespacesAndNewlines)
        self.networkClient = networkClient
    }

    func fetchCategories() async throws -> [VideoCategory] {
        let url = try buildURL(queryItems: [
            URLQueryItem(name: "ac", value: "videolist"),
            URLQueryItem(name: "pg", value: "1")
        ])
        let response = try await networkClient.getJSON(CMSListResponse.self, url: url, timeout: 8)
        if let classes = response.classList, !classes.isEmpty {
            return classes.map { VideoCategory(id: $0.typeId, name: $0.typeName) }
        }

        // 部分苹果 CMS 仅在 ac=list 返回分类列表
        let fallbackURL = try buildURL(queryItems: [
            URLQueryItem(name: "ac", value: "list"),
            URLQueryItem(name: "pg", value: "1")
        ])
        let fallbackResponse = try await networkClient.getJSON(CMSListResponse.self, url: fallbackURL, timeout: 8)
        return (fallbackResponse.classList ?? []).map {
            VideoCategory(id: $0.typeId, name: $0.typeName)
        }
    }

    func fetchVideoList(categoryId: String?, page: Int) async throws -> [VideoSummary] {
        var items = [
            URLQueryItem(name: "ac", value: "videolist"),
            URLQueryItem(name: "pg", value: String(max(1, page)))
        ]
        if let categoryId, !categoryId.isEmpty {
            items.append(URLQueryItem(name: "t", value: categoryId))
        }

        let url = try buildURL(queryItems: items)
        let response = try await networkClient.getJSON(CMSListResponse.self, url: url, timeout: 8)
        return (response.list ?? []).map { toSummary($0) }
    }

    func search(keyword: String, page: Int) async throws -> [VideoSummary] {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let url = try buildURL(queryItems: [
            URLQueryItem(name: "ac", value: "videolist"),
            URLQueryItem(name: "wd", value: trimmed),
            URLQueryItem(name: "pg", value: String(max(1, page)))
        ])
        let response = try await networkClient.getJSON(CMSListResponse.self, url: url, timeout: 5)
        return (response.list ?? []).map { toSummary($0) }
    }

    func fetchVideoDetail(vodId: String) async throws -> VideoDetail {
        let url = try buildURL(queryItems: [
            URLQueryItem(name: "ac", value: "videolist"),
            URLQueryItem(name: "ids", value: vodId)
        ])
        let response = try await networkClient.getJSON(CMSListResponse.self, url: url, timeout: 8)
        guard let item = response.list?.first else {
            throw VideoSourceError.detailNotFound
        }

        let playSources = Self.parsePlaySources(
            from: item.vodPlayFrom ?? "",
            urls: item.vodPlayUrl ?? ""
        )
        let rawDesc = item.vodContent?.isEmpty == false ? (item.vodContent ?? "") : (item.vodBlurb ?? "")

        return VideoDetail(
            sourceId: sourceId,
            sourceName: sourceName,
            vodId: item.vodId,
            title: item.vodName,
            cover: item.vodPic ?? "",
            desc: Self.stripHTML(rawDesc),
            playSources: playSources
        )
    }

    // MARK: - Helpers

    private func toSummary(_ item: CMSVideoItem) -> VideoSummary {
        VideoSummary(
            sourceId: sourceId,
            sourceName: sourceName,
            vodId: item.vodId,
            title: item.vodName,
            cover: item.vodPic ?? "",
            remarks: item.vodRemarks ?? ""
        )
    }

    private func buildURL(queryItems: [URLQueryItem]) throws -> URL {
        guard var components = URLComponents(string: baseURLString) else {
            throw VideoSourceError.invalidBaseURL(baseURLString)
        }
        var existing = components.queryItems ?? []
        let keys = Set(queryItems.map(\.name))
        existing.removeAll { keys.contains($0.name) }
        existing.append(contentsOf: queryItems)
        components.queryItems = existing

        guard let url = components.url else {
            throw VideoSourceError.invalidBaseURL(baseURLString)
        }
        return url
    }

    /// 解析 vod_play_from（$$$ 分隔）与 vod_play_url（组间 $$$ 分隔，集间 # 分隔，单集 集数$播放直链）
    static func parsePlaySources(from playFrom: String, urls playUrl: String) -> [VideoPlaySource] {
        let sourceNames = playFrom
            .components(separatedBy: "$$$")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }

        let urlGroups = playUrl
            .components(separatedBy: "$$$")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }

        guard !urlGroups.isEmpty else { return [] }

        var result: [VideoPlaySource] = []
        for (groupIdx, groupString) in urlGroups.enumerated() {
            let sourceTitle: String
            if sourceNames.indices.contains(groupIdx), !sourceNames[groupIdx].isEmpty {
                sourceTitle = sourceNames[groupIdx]
            } else {
                sourceTitle = "线路 \(groupIdx + 1)"
            }

            let rawEpisodes = groupString
                .components(separatedBy: "#")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }

            var episodes: [VideoEpisode] = []
            for (epIdx, rawEpisode) in rawEpisodes.enumerated() {
                let parts = rawEpisode.split(separator: "$", maxSplits: 1, omittingEmptySubsequences: false)
                if parts.count == 2 {
                    let epTitle = String(parts[0]).trimmingCharacters(in: .whitespacesAndNewlines)
                    let epURL = String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !epURL.isEmpty else { continue }
                    episodes.append(
                        VideoEpisode(
                            index: epIdx,
                            title: epTitle.isEmpty ? "第\(epIdx + 1)集" : epTitle,
                            url: epURL
                        )
                    )
                } else if rawEpisode.hasPrefix("http") {
                    episodes.append(
                        VideoEpisode(
                            index: epIdx,
                            title: "第\(epIdx + 1)集",
                            url: rawEpisode
                        )
                    )
                }
            }

            if !episodes.isEmpty {
                result.append(VideoPlaySource(name: sourceTitle, episodes: episodes))
            }
        }
        return result
    }

    private static func stripHTML(_ html: String) -> String {
        guard !html.isEmpty else { return "" }
        let replacedBreaks = html
            .replacingOccurrences(of: "<br\\s*/?>", with: "\n", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: "</p>", with: "\n", options: [.caseInsensitive])
        let stripped = replacedBreaks.replacingOccurrences(
            of: "<[^>]+>",
            with: "",
            options: .regularExpression
        )
        return stripped
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - Defensive MacCMS JSON Models

private struct CMSListResponse: Decodable {
    let classList: [CMSClassItem]?
    let list: [CMSVideoItem]?

    enum CodingKeys: String, CodingKey {
        case classList = "class"
        case list
    }
}

private struct CMSClassItem: Decodable {
    let typeId: String
    let typeName: String

    enum CodingKeys: String, CodingKey {
        case typeId = "type_id"
        case typeName = "type_name"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let str = try? container.decode(String.self, forKey: .typeId) {
            self.typeId = str
        } else if let intVal = try? container.decode(Int.self, forKey: .typeId) {
            self.typeId = String(intVal)
        } else {
            self.typeId = ""
        }
        self.typeName = (try? container.decode(String.self, forKey: .typeName)) ?? "未知分类"
    }
}

private struct CMSVideoItem: Decodable {
    let vodId: String
    let vodName: String
    let vodPic: String?
    let vodRemarks: String?
    let vodBlurb: String?
    let vodContent: String?
    let vodPlayFrom: String?
    let vodPlayUrl: String?

    enum CodingKeys: String, CodingKey {
        case vodId = "vod_id"
        case vodName = "vod_name"
        case vodPic = "vod_pic"
        case vodRemarks = "vod_remarks"
        case vodBlurb = "vod_blurb"
        case vodContent = "vod_content"
        case vodPlayFrom = "vod_play_from"
        case vodPlayUrl = "vod_play_url"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let str = try? container.decode(String.self, forKey: .vodId) {
            self.vodId = str
        } else if let intVal = try? container.decode(Int64.self, forKey: .vodId) {
            self.vodId = String(intVal)
        } else {
            self.vodId = UUID().uuidString
        }
        self.vodName = (try? container.decode(String.self, forKey: .vodName)) ?? "未命名"
        self.vodPic = try? container.decodeIfPresent(String.self, forKey: .vodPic)
        self.vodRemarks = try? container.decodeIfPresent(String.self, forKey: .vodRemarks)
        self.vodBlurb = try? container.decodeIfPresent(String.self, forKey: .vodBlurb)
        self.vodContent = try? container.decodeIfPresent(String.self, forKey: .vodContent)
        self.vodPlayFrom = try? container.decodeIfPresent(String.self, forKey: .vodPlayFrom)
        self.vodPlayUrl = try? container.decodeIfPresent(String.self, forKey: .vodPlayUrl)
    }
}
