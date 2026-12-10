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
    case invalidPayloadFormat
    case htmlResponse
    case searchNotSupported

    var errorDescription: String? {
        switch self {
        case .invalidBaseURL(let url):
            return "无效的影视源地址: \(url)"
        case .detailNotFound:
            return "未获取到该影视的详情数据"
        case .invalidPayloadFormat:
            return "影视源返回数据格式无法解析"
        case .htmlResponse:
            return "片源返回了网页拦截或错误页（请尝试切换其它片源）"
        case .searchNotSupported:
            return "该片源暂不支持搜索"
        }
    }
}

/// 标准苹果 CMS (MacCMS v10) JSON & XML 双格式解析器
final class CMSParser: VideoSourceProvider, @unchecked Sendable {
    private let sourceId: String
    private let sourceName: String
    private let baseURLString: String
    private let networkClient: NetworkClient
    private let cacheLock = NSLock()
    private var detailCache: [String: VideoDetail] = [:]

    init(source: VideoSourceConfig, networkClient: NetworkClient = .shared) {
        self.sourceId = source.id
        self.sourceName = source.name
        self.baseURLString = source.content.trimmingCharacters(in: .whitespacesAndNewlines)
        self.networkClient = networkClient
    }

    func fetchCategories() async throws -> [VideoCategory] {
        // 标准苹果 CMS 仅在 ac=list 返回完整分类节点（体积小且无需先请求大体积 videolist）
        let listURL = try buildURL(queryItems: [
            URLQueryItem(name: "ac", value: "list"),
            URLQueryItem(name: "pg", value: "1")
        ])
        let listPayload = try await fetchCMSPayload(url: listURL, timeout: 15)
        if !listPayload.categories.isEmpty {
            return listPayload.categories
        }

        let fallbackURL = try buildURL(queryItems: [
            URLQueryItem(name: "ac", value: "videolist"),
            URLQueryItem(name: "pg", value: "1")
        ])
        let fallbackPayload = try await fetchCMSPayload(url: fallbackURL, timeout: 15)
        return fallbackPayload.categories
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
        let payload = try await fetchCMSPayload(url: url, timeout: 15)
        cacheDetails(from: payload.videos)
        return payload.videos.map { toSummary($0) }
    }

    func search(keyword: String, page: Int) async throws -> [VideoSummary] {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let url = try buildURL(queryItems: [
            URLQueryItem(name: "ac", value: "videolist"),
            URLQueryItem(name: "wd", value: trimmed),
            URLQueryItem(name: "pg", value: String(max(1, page)))
        ])
        let payload = try await fetchCMSPayload(url: url, timeout: 8)
        cacheDetails(from: payload.videos)
        return payload.videos.map { toSummary($0) }
    }

    func fetchVideoDetail(vodId: String) async throws -> VideoDetail {
        if let cached = cachedDetail(for: vodId) {
            return cached
        }

        let url = try buildURL(queryItems: [
            URLQueryItem(name: "ac", value: "videolist"),
            URLQueryItem(name: "ids", value: vodId)
        ])
        let payload = try await fetchCMSPayload(url: url, timeout: 12)
        guard let item = payload.videos.first else {
            throw VideoSourceError.detailNotFound
        }

        let detail = buildDetail(from: item)
        storeDetail(detail)
        return detail
    }

    private func buildDetail(from item: ParsedCMSVideo) -> VideoDetail {
        let playSources = Self.parsePlaySources(
            from: item.playFrom,
            urls: item.playURL
        )
        let rawDesc = item.content.isEmpty ? item.blurb : item.content

        return VideoDetail(
            sourceId: sourceId,
            sourceName: sourceName,
            vodId: item.vodId,
            title: item.vodName,
            cover: item.vodPic,
            desc: Self.stripHTML(rawDesc),
            playSources: playSources
        )
    }

    private func cacheDetails(from items: [ParsedCMSVideo]) {
        let built: [VideoDetail] = items.compactMap { item in
            let detail = buildDetail(from: item)
            return detail.playSources.isEmpty ? nil : detail
        }
        guard !built.isEmpty else { return }

        cacheLock.lock()
        defer { cacheLock.unlock() }
        for detail in built {
            detailCache[detail.vodId] = detail
        }
    }

    private func cachedDetail(for vodId: String) -> VideoDetail? {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return detailCache[vodId]
    }

    private func storeDetail(_ detail: VideoDetail) {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        detailCache[detail.vodId] = detail
    }

    // MARK: - Unified JSON / XML Fetch & Parse

    private func fetchCMSPayload(
        url: URL,
        timeout: TimeInterval,
        allowHTTPSFallback: Bool = true
    ) async throws -> ParsedCMSPayload {
        do {
            let (data, _) = try await networkClient.requestData(url: url, timeout: timeout)
            guard !data.isEmpty else {
                throw NetworkError.emptyData
            }
            return try Self.parseCMSPayload(from: data)
        } catch {
            if allowHTTPSFallback, let httpsURL = Self.httpsEquivalent(of: url) {
                return try await fetchCMSPayload(
                    url: httpsURL,
                    timeout: timeout,
                    allowHTTPSFallback: false
                )
            }
            throw error
        }
    }

    private enum PayloadFormat {
        case xml
        case htmlOrUnknownTag
        case jsonOrOther
    }

    private static func parseCMSPayload(from data: Data) throws -> ParsedCMSPayload {
        switch detectPayloadFormat(data) {
        case .xml:
            do {
                return try CMSXMLParser.parse(data: data)
            } catch {
                // 若 XML 中混入极少数 HTML 转义符导致 XMLParser 报 111 等异常，优先友好报错
                throw VideoSourceError.invalidPayloadFormat
            }

        case .htmlOrUnknownTag:
            // 部分 PHP 接口会在 JSON 前输出 <br /><b>Warning</b> 提示，尝试从首个 '{' 抢救解析
            if let recovered = extractEmbeddedJSONPayload(from: data) {
                return recovered
            }
            throw VideoSourceError.htmlResponse

        case .jsonOrOther:
            if let text = String(data: data, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
               !text.hasPrefix("{"),
               text.contains("不支持搜索") || text.contains("搜索已关闭") || text.contains("禁止搜索") {
                throw VideoSourceError.searchNotSupported
            }
            return try decodeJSONPayload(from: data)
        }
    }

    private static func detectPayloadFormat(_ data: Data) -> PayloadFormat {
        var trimmedStart = 0
        while trimmedStart < data.count {
            let byte = data[trimmedStart]
            if byte == 0xEF || byte == 0xBB || byte == 0xBF ||
               byte == 0x20 || byte == 0x0A || byte == 0x0D || byte == 0x09 {
                trimmedStart += 1
                continue
            }
            break
        }

        guard trimmedStart < data.count else {
            return .jsonOrOther
        }

        guard data[trimmedStart] == UInt8(ascii: "<") else {
            return .jsonOrOther
        }

        let sampleEnd = min(data.count, trimmedStart + 256)
        let prefix = (String(data: data[trimmedStart..<sampleEnd], encoding: .utf8) ?? "")
            .lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)

        // 仅当开头匹配标准 MacCMS XML 根节点或声明时才送入 XMLParser，杜绝把 HTML 网页当 XML 解析引发 error 111
        let xmlMarkers = ["<?xml", "<rss", "<list", "<class", "<video"]
        if xmlMarkers.contains(where: { prefix.hasPrefix($0) }) {
            return .xml
        }

        return .htmlOrUnknownTag
    }

    private static func extractEmbeddedJSONPayload(from data: Data) -> ParsedCMSPayload? {
        guard let firstBrace = data.firstIndex(of: UInt8(ascii: "{")),
              let lastBrace = data.lastIndex(of: UInt8(ascii: "}")),
              firstBrace < lastBrace else {
            return nil
        }
        let slice = data[firstBrace...lastBrace]
        return try? decodeJSONPayload(from: Data(slice))
    }

    private static func decodeJSONPayload(from data: Data) throws -> ParsedCMSPayload {
        do {
            let decoded = try JSONDecoder().decode(CMSListResponse.self, from: data)
            let rawClasses = (decoded.classList ?? []).filter {
                !$0.typeId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                !$0.typeName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }

            // 过滤 MacCMS 树形分组中的父级容器分类（例如 奶香香/新极品/奥斯卡 的顶级空分类）
            // 以及小说/美图等非影视图文分类及其子分类
            let parentIDsWithChildren = Set(rawClasses.compactMap { cls in
                (cls.typePid.isEmpty || cls.typePid == "0") ? nil : cls.typePid
            })
            let nonVodParentIDs = Set(rawClasses.filter { cls in
                parentIDsWithChildren.contains(cls.typeId) && Self.isNonVideoCategoryName(cls.typeName)
            }.map(\.typeId))

            let leafClasses = rawClasses.filter { cls in
                !parentIDsWithChildren.contains(cls.typeId) &&
                !nonVodParentIDs.contains(cls.typePid) &&
                !Self.isNonVideoCategoryName(cls.typeName)
            }
            let effectiveClasses = leafClasses.isEmpty
                ? rawClasses.filter { !Self.isNonVideoCategoryName($0.typeName) }
                : leafClasses

            let categories = effectiveClasses.map {
                VideoCategory(id: $0.typeId, name: $0.typeName)
            }
            let videos = (decoded.list ?? []).map {
                ParsedCMSVideo(
                    vodId: $0.vodId,
                    vodName: $0.vodName,
                    vodPic: $0.vodPic ?? "",
                    vodRemarks: $0.vodRemarks ?? "",
                    blurb: $0.vodBlurb ?? "",
                    content: $0.vodContent ?? "",
                    playFrom: $0.vodPlayFrom ?? "",
                    playURL: $0.vodPlayUrl ?? ""
                )
            }
            return ParsedCMSPayload(categories: categories, videos: videos)
        } catch {
            throw NetworkError.decodingError(error)
        }
    }

    private static func isNonVideoCategoryName(_ name: String) -> Bool {
        let lower = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let nonVideoTokens = ["小说", "美图", "图库", "图片", "写真图", "漫画连载", "有声书", "电台", "文章", "资讯"]
        return nonVideoTokens.contains { lower.contains($0) }
    }

    private static func httpsEquivalent(of url: URL) -> URL? {
        guard url.scheme?.lowercased() == "http",
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return nil
        }
        components.scheme = "https"
        return components.url
    }

    // MARK: - Helpers

    private func toSummary(_ item: ParsedCMSVideo) -> VideoSummary {
        VideoSummary(
            sourceId: sourceId,
            sourceName: sourceName,
            vodId: item.vodId,
            title: item.vodName,
            cover: item.vodPic,
            remarks: item.vodRemarks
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

        // 将直接视频流线路（如 m3u8 / mp4）优先排在网页分享线路（如 /share/）之前
        return result.sorted { lhs, rhs in
            let lhsDirect = isDirectStreamSource(lhs)
            let rhsDirect = isDirectStreamSource(rhs)
            if lhsDirect != rhsDirect {
                return lhsDirect
            }
            return false
        }
    }

    private static func isDirectStreamSource(_ source: VideoPlaySource) -> Bool {
        if source.name.lowercased().contains("m3u8") {
            return true
        }
        guard let firstURL = source.episodes.first?.url.lowercased() else {
            return false
        }
        return firstURL.contains(".m3u8") || firstURL.contains(".mp4")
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

// MARK: - Unified Internal Models

private struct ParsedCMSPayload {
    let categories: [VideoCategory]
    let videos: [ParsedCMSVideo]
}

private struct ParsedCMSVideo {
    let vodId: String
    let vodName: String
    let vodPic: String
    let vodRemarks: String
    let blurb: String
    let content: String
    let playFrom: String
    let playURL: String
}

// MARK: - MacCMS XML (<rss version="5.1">) Parser

private final class CMSXMLParser: NSObject, XMLParserDelegate {
    private var categories: [VideoCategory] = []
    private var videos: [ParsedCMSVideo] = []

    private var currentElement = ""
    private var currentText = ""

    private var isInClassSection = false
    private var currentCategoryId: String?

    private var isInVideo = false
    private var vodId = ""
    private var vodName = ""
    private var vodPic = ""
    private var vodRemarks = ""
    private var vodContent = ""
    private var playFlags: [String] = []
    private var playGroups: [String] = []
    private var currentDDFlag = ""

    static func parse(data: Data) throws -> ParsedCMSPayload {
        let delegate = CMSXMLParser()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        guard parser.parse() else {
            throw parser.parserError ?? VideoSourceError.invalidPayloadFormat
        }
        return ParsedCMSPayload(categories: delegate.categories, videos: delegate.videos)
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        currentElement = elementName.lowercased()
        currentText = ""

        switch currentElement {
        case "class":
            isInClassSection = true
        case "ty" where isInClassSection:
            currentCategoryId = attributeDict["id"]
        case "video":
            isInVideo = true
            vodId = ""
            vodName = ""
            vodPic = ""
            vodRemarks = ""
            vodContent = ""
            playFlags = []
            playGroups = []
        case "dd" where isInVideo:
            currentDDFlag = attributeDict["flag"] ?? ""
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        currentText += string
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        if let str = String(data: CDATABlock, encoding: .utf8) {
            currentText += str
        }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let tag = elementName.lowercased()
        let trimmed = currentText.trimmingCharacters(in: .whitespacesAndNewlines)

        if isInClassSection {
            if tag == "ty", let catId = currentCategoryId, !catId.isEmpty, !trimmed.isEmpty {
                categories.append(VideoCategory(id: catId, name: trimmed))
                currentCategoryId = nil
            } else if tag == "class" {
                isInClassSection = false
            }
        } else if isInVideo {
            switch tag {
            case "id":
                vodId = trimmed
            case "name":
                vodName = trimmed
            case "pic":
                vodPic = trimmed
            case "note":
                vodRemarks = trimmed
            case "des":
                vodContent = trimmed
            case "dd":
                if !trimmed.isEmpty {
                    let flagName = currentDDFlag.isEmpty ? "线路 \(playFlags.count + 1)" : currentDDFlag
                    playFlags.append(flagName)
                    playGroups.append(trimmed)
                }
                currentDDFlag = ""
            case "video":
                if !vodId.isEmpty {
                    videos.append(
                        ParsedCMSVideo(
                            vodId: vodId,
                            vodName: vodName.isEmpty ? "未命名" : vodName,
                            vodPic: vodPic,
                            vodRemarks: vodRemarks,
                            blurb: "",
                            content: vodContent,
                            playFrom: playFlags.joined(separator: "$$$"),
                            playURL: playGroups.joined(separator: "$$$")
                        )
                    )
                }
                isInVideo = false
            default:
                break
            }
        }

        currentText = ""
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
    let typePid: String
    let typeName: String

    enum CodingKeys: String, CodingKey {
        case typeId = "type_id"
        case typePid = "type_pid"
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

        if let pidStr = try? container.decode(String.self, forKey: .typePid) {
            self.typePid = pidStr
        } else if let pidInt = try? container.decode(Int.self, forKey: .typePid) {
            self.typePid = String(pidInt)
        } else {
            self.typePid = "0"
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
