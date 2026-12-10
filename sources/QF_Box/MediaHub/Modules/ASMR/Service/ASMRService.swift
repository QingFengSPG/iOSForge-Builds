import Foundation

enum ASMRConfig {
    static let defaultBaseURL = "https://www.asmrgay.com"
    static let baseURLDefaultsKey = "qf_asmr_base_url"
    static let tokenDefaultsKey = "qf_asmr_auth_token"

    static let presetSites: [(name: String, url: String)] = [
        ("ASMR 主站 (www.asmrgay.com)", "https://www.asmrgay.com"),
        ("ASMR 备用 (asmrgay.com)", "https://asmrgay.com"),
        ("ASMR 镜像 (www.asmrgay.net)", "https://www.asmrgay.net"),
        ("ASMR 镜像 (www.asmr.pw)", "https://www.asmr.pw")
    ]

    static var baseURLString: String {
        get {
            let stored = UserDefaults.standard.string(forKey: baseURLDefaultsKey)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if let stored, !stored.isEmpty {
                return normalizeBaseURL(stored)
            }
            return defaultBaseURL
        }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                UserDefaults.standard.removeObject(forKey: baseURLDefaultsKey)
            } else {
                UserDefaults.standard.set(normalizeBaseURL(trimmed), forKey: baseURLDefaultsKey)
            }
        }
    }

    static var authToken: String {
        get {
            UserDefaults.standard.string(forKey: tokenDefaultsKey) ?? ""
        }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                UserDefaults.standard.removeObject(forKey: tokenDefaultsKey)
            } else {
                UserDefaults.standard.set(trimmed, forKey: tokenDefaultsKey)
            }
        }
    }

    static func normalizeBaseURL(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if !value.hasPrefix("http://") && !value.hasPrefix("https://") {
            value = "https://" + value
        }
        while value.hasSuffix("/") {
            value.removeLast()
        }
        return value
    }
}

enum ASMRMediaKind: String, Sendable {
    case folder
    case audio
    case video
    case image
    case other

    static func classify(name: String, isDir: Bool, alistType: Int?) -> ASMRMediaKind {
        if isDir { return .folder }
        let ext = (name as NSString).pathExtension.lowercased()
        let audioExts: Set<String> = ["mp3", "flac", "wav", "m4a", "aac", "ogg", "opus", "wma", "alac", "ape"]
        let videoExts: Set<String> = ["mp4", "mov", "m4v", "m3u8", "mkv", "flv", "webm", "ts", "avi", "rmvb"]
        let imageExts: Set<String> = ["jpg", "jpeg", "png", "webp", "gif", "bmp"]

        if audioExts.contains(ext) { return .audio }
        if videoExts.contains(ext) { return .video }
        if imageExts.contains(ext) { return .image }

        // AList v3 文件类型枚举兜底：2=video, 3=audio, 5=image
        switch alistType {
        case 3: return .audio
        case 2: return .video
        case 5: return .image
        default: return .other
        }
    }
}

struct ASMRNode: Identifiable, Hashable, Sendable {
    var id: String { path }
    let name: String
    let path: String
    let isDir: Bool
    let size: Int64
    let modified: String
    let thumb: String
    let rawURL: String
    let sign: String
    let mediaKind: ASMRMediaKind

    var formattedSize: String {
        guard !isDir, size > 0 else { return "" }
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: size)
    }

    func toMusicTrack(folderCover: String = "") -> MusicTrack {
        let cover = !thumb.isEmpty ? thumb : folderCover
        return MusicTrack(
            id: "asmr_\(path)",
            server: ASMRService.asmrServerKey,
            trackId: path,
            name: (name as NSString).deletingPathExtension.isEmpty ? name : (name as NSString).deletingPathExtension,
            artist: "小耳朵 · ASMR",
            albumPic: cover,
            isFavorite: false,
            addedAt: Date()
        )
    }
}

struct ASMRDirectoryResult: Sendable {
    let path: String
    let nodes: [ASMRNode]
    let total: Int
    let readme: String
}

enum ASMRError: LocalizedError {
    case invalidBaseURL
    case passwordRequired(String)
    case serverMessage(String)
    case htmlBlocked
    case playableURLNotFound

    var errorDescription: String? {
        switch self {
        case .invalidBaseURL:
            return "小耳朵站点地址格式无效"
        case .passwordRequired(let msg):
            return msg.isEmpty ? "该文件夹需要访问密码" : msg
        case .serverMessage(let msg):
            return msg
        case .htmlBlocked:
            return "站点返回了网页拦截或需要网络代理（可在右上角切换镜像地址后重试）"
        case .playableURLNotFound:
            return "未能解析该文件的播放直链"
        }
    }
}

final class ASMRService: Sendable {
    static let shared = ASMRService()
    static let asmrServerKey = "asmr"

    private let networkClient: NetworkClient

    init(networkClient: NetworkClient = .shared) {
        self.networkClient = networkClient
    }

    // MARK: - Directory Listing (AList v3 + HTML Fallback)

    func listDirectory(
        path: String,
        password: String = "",
        page: Int = 1,
        perPage: Int = 150
    ) async throws -> ASMRDirectoryResult {
        let normalizedPath = Self.normalizeFolderPath(path)
        let base = ASMRConfig.baseURLString

        guard let apiURL = URL(string: "\(base)/api/fs/list") else {
            throw ASMRError.invalidBaseURL
        }

        let payload: [String: Any] = [
            "path": normalizedPath,
            "password": password,
            "page": page,
            "per_page": perPage,
            "refresh": false
        ]
        let bodyData = try JSONSerialization.data(withJSONObject: payload)

        let data = try await sendAListPost(url: apiURL, body: bodyData, base: base, timeout: 14)

        if Self.looksLikeHTML(data) {
            // 若目标并非 AList 而是静态目录索引页，尝试提取文件夹和音视频链接
            if let pageURL = URL(string: base + Self.percentEncodePath(normalizedPath)),
               let htmlNodes = Self.parseHTMLDirectoryIfPossible(data: data, baseURL: base, currentPath: normalizedPath, sourceURL: pageURL),
               !htmlNodes.isEmpty {
                return ASMRDirectoryResult(path: normalizedPath, nodes: htmlNodes, total: htmlNodes.count, readme: "")
            }
            throw ASMRError.htmlBlocked
        }

        let decoded = try JSONDecoder().decode(AListListResponse.self, from: data)
        try Self.validateAListCode(code: decoded.code, message: decoded.message)

        let rawItems = decoded.data?.content ?? []
        let nodes: [ASMRNode] = rawItems.map { item in
            let itemPath = normalizedPath == "/"
                ? "/\(item.name)"
                : "\(normalizedPath)/\(item.name)"
            return ASMRNode(
                name: item.name,
                path: itemPath,
                isDir: item.isDir ?? false,
                size: item.size ?? 0,
                modified: item.modified ?? "",
                thumb: Self.resolveAbsoluteURL(item.thumb ?? "", base: base),
                rawURL: Self.resolveAbsoluteURL(item.rawUrl ?? "", base: base),
                sign: item.sign ?? "",
                mediaKind: ASMRMediaKind.classify(name: item.name, isDir: item.isDir ?? false, alistType: item.type)
            )
        }

        let sorted = Self.sortNodes(nodes)
        return ASMRDirectoryResult(
            path: normalizedPath,
            nodes: sorted,
            total: decoded.data?.total ?? sorted.count,
            readme: decoded.data?.readme ?? ""
        )
    }

    // MARK: - Search

    func search(
        keywords: String,
        parent: String = "/",
        password: String = ""
    ) async throws -> [ASMRNode] {
        let trimmed = keywords.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let base = ASMRConfig.baseURLString

        guard let apiURL = URL(string: "\(base)/api/fs/search") else {
            throw ASMRError.invalidBaseURL
        }

        let payload: [String: Any] = [
            "parent": Self.normalizeFolderPath(parent),
            "keywords": trimmed,
            "scope": 0,
            "page": 1,
            "per_page": 80,
            "password": password
        ]
        let bodyData = try JSONSerialization.data(withJSONObject: payload)
        let data = try await sendAListPost(url: apiURL, body: bodyData, base: base, timeout: 12)

        if Self.looksLikeHTML(data) {
            throw ASMRError.htmlBlocked
        }

        let decoded = try JSONDecoder().decode(AListSearchResponse.self, from: data)
        try Self.validateAListCode(code: decoded.code, message: decoded.message)

        let nodes: [ASMRNode] = (decoded.data?.content ?? []).map { item in
            let parentPath = Self.normalizeFolderPath(item.parent ?? "/")
            let fullPath = parentPath == "/" ? "/\(item.name)" : "\(parentPath)/\(item.name)"
            return ASMRNode(
                name: item.name,
                path: fullPath,
                isDir: item.isDir ?? false,
                size: item.size ?? 0,
                modified: "",
                thumb: Self.resolveAbsoluteURL(item.thumb ?? "", base: base),
                rawURL: "",
                sign: "",
                mediaKind: ASMRMediaKind.classify(name: item.name, isDir: item.isDir ?? false, alistType: item.type)
            )
        }

        return Self.sortNodes(nodes)
    }

    // MARK: - Resolve Playable URL (/api/fs/get + /d/ fallback)

    func resolvePlayableURL(for path: String, password: String = "") async throws -> URL {
        // 若传入本身已是 http/https 直链，直接返回
        if path.hasPrefix("http://") || path.hasPrefix("https://"), let direct = URL(string: path) {
            return direct
        }

        let base = ASMRConfig.baseURLString
        let normalizedPath = Self.normalizeFolderPath(path)

        if let getURL = URL(string: "\(base)/api/fs/get") {
            let payload: [String: Any] = [
                "path": normalizedPath,
                "password": password
            ]
            if let bodyData = try? JSONSerialization.data(withJSONObject: payload),
               let data = try? await sendAListPost(url: getURL, body: bodyData, base: base, timeout: 12),
               !Self.looksLikeHTML(data),
               let decoded = try? JSONDecoder().decode(AListGetResponse.self, from: data) {
                if let raw = decoded.data?.rawUrl, !raw.isEmpty {
                    let resolved = Self.resolveAbsoluteURL(raw, base: base)
                    if let url = URL(string: resolved) {
                        return url
                    }
                }
                if let sign = decoded.data?.sign, !sign.isEmpty,
                   let fallback = buildDirectDownloadURL(base: base, path: normalizedPath, sign: sign) {
                    return fallback
                }
            }
        }

        if let directFallback = buildDirectDownloadURL(base: base, path: normalizedPath, sign: nil) {
            return directFallback
        }

        throw ASMRError.playableURLNotFound
    }

    // MARK: - Helpers

    private func sendAListPost(url: URL, body: Data, base: String, timeout: TimeInterval) async throws -> Data {
        var headers: [String: String] = [
            "Content-Type": "application/json",
            "Accept": "application/json, text/plain, */*",
            "Origin": base,
            "Referer": "\(base)/"
        ]
        let token = ASMRConfig.authToken
        if !token.isEmpty {
            headers["Authorization"] = token
        }
        let (data, _) = try await networkClient.requestData(
            url: url,
            method: "POST",
            headers: headers,
            body: body,
            timeout: timeout
        )
        return data
    }

    static func directFallbackURLString(for path: String, sign: String = "") -> String {
        let base = ASMRConfig.baseURLString
        let encodedPath = percentEncodePath(normalizeFolderPath(path))
        var urlString = "\(base)/d\(encodedPath)"
        if !sign.isEmpty {
            let encodedSign = sign.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? sign
            urlString += "?sign=\(encodedSign)"
        }
        return urlString
    }

    private func buildDirectDownloadURL(base: String, path: String, sign: String?) -> URL? {
        let encodedPath = Self.percentEncodePath(path)
        var urlString = "\(base)/d\(encodedPath)"
        if let sign, !sign.isEmpty {
            let encodedSign = sign.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? sign
            urlString += "?sign=\(encodedSign)"
        }
        return URL(string: urlString)
    }

    private static func validateAListCode(code: Int, message: String?) throws {
        guard code == 200 else {
            let msg = message ?? "请求失败 (code \(code))"
            if code == 403 || msg.lowercased().contains("password") || msg.contains("密码") {
                throw ASMRError.passwordRequired(msg)
            }
            throw ASMRError.serverMessage(msg)
        }
    }

    private static func normalizeFolderPath(_ raw: String) -> String {
        var path = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if path.isEmpty { return "/" }
        if !path.hasPrefix("/") { path = "/" + path }
        while path.count > 1 && path.hasSuffix("/") {
            path.removeLast()
        }
        return path
    }

    private static func percentEncodePath(_ path: String) -> String {
        let segments = path.split(separator: "/", omittingEmptySubsequences: true)
        if segments.isEmpty { return "/" }
        let encoded = segments.map { segment in
            String(segment).addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String(segment)
        }
        return "/" + encoded.joined(separator: "/")
    }

    private static func resolveAbsoluteURL(_ raw: String, base: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://") {
            return trimmed
        }
        if trimmed.hasPrefix("//") {
            return "https:" + trimmed
        }
        if trimmed.hasPrefix("/") {
            return base + trimmed
        }
        return "\(base)/\(trimmed)"
    }

    private static func sortNodes(_ nodes: [ASMRNode]) -> [ASMRNode] {
        nodes.sorted { lhs, rhs in
            if lhs.isDir != rhs.isDir {
                return lhs.isDir
            }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    private static func looksLikeHTML(_ data: Data) -> Bool {
        let sample = String(data: data.prefix(256), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() ?? ""
        return sample.hasPrefix("<!doctype") || sample.hasPrefix("<html") || sample.hasPrefix("<head")
    }

    private static func parseHTMLDirectoryIfPossible(
        data: Data,
        baseURL: String,
        currentPath: String,
        sourceURL: URL
    ) -> [ASMRNode]? {
        guard let html = String(data: data, encoding: .utf8) else { return nil }
        guard let regex = try? NSRegularExpression(pattern: #"<a\s+[^>]*href\s*=\s*["']([^"']+)["'][^>]*>(.*?)</a>"#, options: [.caseInsensitive]) else {
            return nil
        }

        let range = NSRange(html.startIndex..<html.endIndex, in: html)
        let matches = regex.matches(in: html, options: [], range: range)
        var nodes: [ASMRNode] = []
        var seen = Set<String>()

        for match in matches {
            guard match.numberOfRanges >= 3,
                  let hrefRange = Range(match.range(at: 1), in: html),
                  let labelRange = Range(match.range(at: 2), in: html) else {
                continue
            }
            let href = String(html[hrefRange]).trimmingCharacters(in: .whitespacesAndNewlines)
            let label = String(html[labelRange]).replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)

            if href.isEmpty || href == "../" || href == "/" || href.hasPrefix("#") || href.hasPrefix("javascript:") {
                continue
            }

            let isDir = href.hasSuffix("/")
            let cleanName = (label.isEmpty ? (href as NSString).lastPathComponent : label)
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !cleanName.isEmpty, cleanName != ".." else { continue }

            let kind = ASMRMediaKind.classify(name: cleanName, isDir: isDir, alistType: nil)
            if !isDir && kind != .audio && kind != .video { continue }

            let resolvedURL = URL(string: href, relativeTo: sourceURL)?.absoluteString ?? resolveAbsoluteURL(href, base: baseURL)
            let nodePath = currentPath == "/" ? "/\(cleanName)" : "\(currentPath)/\(cleanName)"
            guard !seen.contains(nodePath) else { continue }
            seen.insert(nodePath)

            nodes.append(
                ASMRNode(
                    name: cleanName,
                    path: nodePath,
                    isDir: isDir,
                    size: 0,
                    modified: "",
                    thumb: "",
                    rawURL: isDir ? "" : resolvedURL,
                    sign: "",
                    mediaKind: kind
                )
            )
        }
        return nodes.isEmpty ? nil : sortNodes(nodes)
    }
}

// MARK: - AList V3 Response Models

private struct AListListResponse: Decodable {
    let code: Int
    let message: String?
    let data: ListData?

    struct ListData: Decodable {
        let content: [Item]?
        let total: Int?
        let readme: String?
    }

    struct Item: Decodable {
        let name: String
        let size: Int64?
        let isDir: Bool?
        let modified: String?
        let sign: String?
        let thumb: String?
        let type: Int?
        let rawUrl: String?

        enum CodingKeys: String, CodingKey {
            case name, size, modified, sign, thumb, type
            case isDir = "is_dir"
            case rawUrl = "raw_url"
        }
    }
}

private struct AListSearchResponse: Decodable {
    let code: Int
    let message: String?
    let data: SearchData?

    struct SearchData: Decodable {
        let content: [Item]?
    }

    struct Item: Decodable {
        let parent: String?
        let name: String
        let isDir: Bool?
        let size: Int64?
        let type: Int?
        let thumb: String?

        enum CodingKeys: String, CodingKey {
            case parent, name, size, type, thumb
            case isDir = "is_dir"
        }
    }
}

private struct AListGetResponse: Decodable {
    let code: Int
    let message: String?
    let data: ItemData?

    struct ItemData: Decodable {
        let rawUrl: String?
        let sign: String?
        let thumb: String?

        enum CodingKeys: String, CodingKey {
            case sign, thumb
            case rawUrl = "raw_url"
        }
    }
}
