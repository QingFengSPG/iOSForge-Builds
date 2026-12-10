import CryptoKit
import Foundation
import SwiftSoup

enum HuangguoEdgeError: LocalizedError {
    case invalidURL
    case handshakeFailed(String)
    case cryptoFailed(String)
    case httpError(Int, String?)
    case apiError(String)
    case playbackURLMissing

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "短视频接口地址无效"
        case .handshakeFailed(let msg):
            return "安全握手失败：\(msg)"
        case .cryptoFailed(let msg):
            return "加密通信解析失败：\(msg)"
        case .httpError(let code, let msg):
            if let msg, !msg.isEmpty {
                return "请求失败 (HTTP \(code))：\(msg)"
            }
            return "网络请求失败 (HTTP \(code))"
        case .apiError(let msg):
            return msg.isEmpty ? "接口返回异常" : msg
        case .playbackURLMissing:
            return "未能获取有效视频播放地址"
        }
    }
}

private struct EdgeSession {
    let info: String
    let kid: String
    let sid: String
    let reqKey: SymmetricKey
    let resKey: SymmetricKey
    let clockOffset: Int
    let expiresAt: Int
    var seq: Int
}

private struct LegacyFallbackTrigger: Error {}

actor HuangguoEdgeClient {
    static let shared = HuangguoEdgeClient()

    private let session: URLSession
    private var activeOrigin: String = ShortVideoSourceConfig.primaryOrigin
    private var cachedSessions: [String: EdgeSession] = [:]
    private var inFlightHandshakes: [String: Task<EdgeSession, Error>] = [:]
    private var mirrorTriedOnce = false

    private init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 14
        config.timeoutIntervalForResource = 25
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.session = URLSession(configuration: config)
    }

    func currentOrigin() -> String {
        activeOrigin
    }

    // MARK: - Public Catalog & Content APIs

    func fetchFeed(
        channel: ShortVideoChannel,
        sort: String,
        page: Int,
        size: Int = 20
    ) async throws -> ShortVideoPage {
        if channel.kind == .post {
            let s = sort.trimmingCharacters(in: .whitespacesAndNewlines)
            let sortParam = s.isEmpty ? "" : "&sort=\(encSeg(s))"
            let scope = (s == "random" || s == "rand") ? "dynamic" : "public"
            let path = "/api/posts?page=\(page)&size=\(size)\(sortParam)"
            let dataObj = try await callWithAutoMirror(scope: scope, method: "GET", path: path)
            return Self.parseVideoPage(from: dataObj, fallbackPage: page, defaultKind: .post)
        }

        if channel.id == "original" {
            let cate: String
            let mappedSort: String
            if sort == "原创漫剧" {
                cate = "ai-manju"
                mappedSort = "latest"
            } else if sort == "原创短剧" {
                cate = "ai-duanju"
                mappedSort = "latest"
            } else if sort.isEmpty || sort == "全部原创" || sort == "latest" {
                cate = "all"
                mappedSort = "new"
            } else if sort == "hot_window" {
                cate = "all"
                mappedSort = "hot"
            } else {
                cate = "all"
                mappedSort = sort
            }
            let s = mappedSort.isEmpty ? "" : "&sort=\(encSeg(mappedSort))"
            let scope = (mappedSort == "random" || mappedSort == "rand") ? "dynamic" : "public"
            let path = cate == "all"
                ? "/api/videos?is_original=1&page=\(page)&size=\(size)\(s)"
                : "/api/videos/category/\(encSeg(cate))?is_original=1&page=\(page)&size=\(size)\(s)"
            let dataObj = try await callWithAutoMirror(scope: scope, method: "GET", path: path)
            return Self.parseVideoPage(from: dataObj, fallbackPage: page, defaultKind: .video)
        }

        let s = sort.trimmingCharacters(in: .whitespacesAndNewlines)
        let sortParam = s.isEmpty ? "" : "&sort=\(encSeg(s))"
        let scope = (s == "random" || s == "rand") ? "dynamic" : "public"
        let path: String
        if channel.id == "newest" {
            path = "/api/videos?page=\(page)&size=\(size)&sort=new"
        } else if channel.id == "recommend" {
            path = "/api/videos?page=\(page)&size=\(size)&sort=hot"
        } else {
            path = "/api/videos/category/\(encSeg(channel.id))?page=\(page)&size=\(size)\(sortParam)"
        }
        let dataObj = try await callWithAutoMirror(scope: scope, method: "GET", path: path)
        return Self.parseVideoPage(from: dataObj, fallbackPage: page, defaultKind: .video)
    }

    func fetchRank(kind: ShortVideoRankKind) async throws -> [ShortVideoItem] {
        let dataObj = try await callWithAutoMirror(
            scope: "public",
            method: "GET",
            path: "/api/ranks/\(kind.rawValue)"
        )
        return Self.parseRankItems(from: dataObj)
    }

    func search(
        query: String,
        kind: ShortVideoChannelKind? = nil,
        page: Int = 1,
        size: Int = 20
    ) async throws -> ShortVideoPage {
        let scopeQ: String
        switch kind {
        case .post: scopeQ = "&type=post"
        case .video: scopeQ = "&type=video"
        case .none: scopeQ = ""
        }
        let path = "/api/search?q=\(encSeg(query))&page=\(page)&size=\(size)\(scopeQ)"
        let dataObj = try await callWithAutoMirror(scope: "dynamic", method: "GET", path: path)
        return Self.parseVideoPage(from: dataObj, fallbackPage: page, defaultKind: kind ?? .video)
    }

    func fetchSearchHot() async -> [ShortSearchHotItem] {
        if let url = URL(string: "\(activeOrigin)/search/"),
           let html = try? await getHTMLText(url: url),
           let parsed = Self.parseSearchHotHTML(html), !parsed.isEmpty {
            return parsed
        }
        if let dataObj = try? await callWithAutoMirror(scope: "public", method: "GET", path: "/api/search/hot"),
           let dict = dataObj as? [String: Any],
           let rawItems = dict["items"] as? [[String: Any]] {
            return rawItems.compactMap { item in
                let vid = Self.intValue(item["video_id"] ?? item["id"])
                let title = Self.stringValue(item["title"])
                guard vid > 0, !title.isEmpty else { return nil }
                return ShortSearchHotItem(
                    videoId: vid,
                    title: title,
                    plays: Self.stringValue(item["plays"])
                )
            }
        }
        return []
    }

    func fetchHotTags() async throws -> [ShortTagItem] {
        if let url = URL(string: "\(activeOrigin)/"),
           let html = try? await getHTMLText(url: url),
           let parsed = Self.parseHotTagsHTML(html), !parsed.isEmpty {
            return parsed
        }
        let dataObj = try await callWithAutoMirror(scope: "public", method: "GET", path: "/api/tags")
        return Self.parseTagsPayload(from: dataObj)
    }

    func fetchTagCatalog(
        currentItems: [ShortVideoItem] = [],
        kind: ShortVideoChannelKind = .video
    ) async throws -> ShortTagCatalog {
        // 1. 拉取官网 SSR 热门标签与 /api/tags 建立「标签中文名 -> slug」映射表
        var slugMap: [String: String] = [:]
        var ssrHotOrder: [ShortTagItem] = []

        if let url = URL(string: "\(activeOrigin)/"),
           let html = try? await getHTMLText(url: url),
           let ssrHot = Self.parseHotTagsHTML(html) {
            ssrHotOrder = ssrHot
            for item in ssrHot where !item.slug.isEmpty {
                slugMap[item.name] = item.slug
            }
        }

        var apiCatalog = ShortTagCatalog(hot: [], groups: [])
        if let dataObj = try? await callWithAutoMirror(scope: "public", method: "GET", path: "/api/tags") {
            apiCatalog = Self.parseTagCatalog(from: dataObj)
            for t in apiCatalog.hot where !t.slug.isEmpty {
                if slugMap[t.name] == nil { slugMap[t.name] = t.slug }
            }
            for g in apiCatalog.groups {
                for t in g.tags where !t.slug.isEmpty {
                    if slugMap[t.name] == nil { slugMap[t.name] = t.slug }
                }
            }
        }

        // 2. 从真实视频列表中统计视频实际携带的标签与出现频次
        var currentTagCounts: [String: Int] = [:]
        for item in currentItems {
            for rawTag in item.tags where !rawTag.isEmpty && !rawTag.contains("黄果") {
                currentTagCounts[rawTag, default: 0] += 1
            }
        }

        var globalTagCounts = currentTagCounts
        if kind == .post {
            let p1 = try? await callWithAutoMirror(scope: "public", method: "GET", path: "/api/posts?page=1&size=100")
            let p2 = try? await callWithAutoMirror(scope: "public", method: "GET", path: "/api/posts?page=2&size=100")
            for payload in [p1, p2] {
                let parsed = Self.parseVideoPage(from: payload, fallbackPage: 1, defaultKind: .post)
                for item in parsed.items {
                    for rawTag in item.tags where !rawTag.isEmpty && !rawTag.contains("黄果") {
                        globalTagCounts[rawTag, default: 0] += 1
                    }
                }
            }
        } else {
            async let newBatch = callWithAutoMirror(scope: "public", method: "GET", path: "/api/videos?page=1&size=100&sort=new")
            async let hotBatch = callWithAutoMirror(scope: "public", method: "GET", path: "/api/videos?page=1&size=100&sort=hot")
            let batchPayloads: [Any?] = [try? await newBatch, try? await hotBatch]
            for payload in batchPayloads {
                let parsed = Self.parseVideoPage(from: payload, fallbackPage: 1, defaultKind: .video)
                for item in parsed.items {
                    for rawTag in item.tags where !rawTag.isEmpty && !rawTag.contains("黄果") {
                        globalTagCounts[rawTag, default: 0] += 1
                    }
                }
            }
        }

        // 结合官网 SSR 热门标签（SSR 自身保证有视频），确保所有高频标签都有可用结果
        for ssrTag in ssrHotOrder where globalTagCounts[ssrTag.name] == nil {
            globalTagCounts[ssrTag.name] = 1
        }

        let sortedAllTags: [ShortTagItem] = globalTagCounts
            .sorted { lhs, rhs in
                if lhs.value != rhs.value { return lhs.value > rhs.value }
                return lhs.key < rhs.key
            }
            .prefix(60)
            .map { name, count in
                ShortTagItem(name: name, slug: slugMap[name] ?? "", count: count)
            }

        var groups: [ShortTagGroup] = []
        if !currentTagCounts.isEmpty {
            let curTags = currentTagCounts
                .sorted { lhs, rhs in
                    if lhs.value != rhs.value { return lhs.value > rhs.value }
                    return lhs.key < rhs.key
                }
                .prefix(24)
                .map { name, count in
                    ShortTagItem(name: name, slug: slugMap[name] ?? "", count: count)
                }
            groups.append(ShortTagGroup(id: "current_channel_tags", name: "当前列表携带标签", tags: curTags))
        }

        // 仅保留确实出现在真实视频中的分组标签，剔除空标签
        let validTagNames = Set(globalTagCounts.keys)
        for g in apiCatalog.groups {
            let filtered = g.tags.compactMap { t -> ShortTagItem? in
                guard let count = globalTagCounts[t.name], validTagNames.contains(t.name) else { return nil }
                return ShortTagItem(name: t.name, slug: slugMap[t.name] ?? t.slug, count: count)
            }
            if !filtered.isEmpty {
                groups.append(ShortTagGroup(id: g.id, name: g.name, tags: filtered))
            }
        }

        let hotTags = Array(sortedAllTags.prefix(24))
        return ShortTagCatalog(hot: hotTags, groups: groups)
    }

    func fetchTagVideos(
        tag: ShortTagItem,
        preferredKind: ShortVideoChannelKind = .video,
        page: Int = 1,
        size: Int = 20,
        sort: String = "latest"
    ) async throws -> ShortVideoPage {
        let normalizedSort = sort == "hot" ? "hot" : "latest"

        // 1. 若为短剧/视频且存在有效 ASCII slug（如 dushi / xiandai），优先直读官网 SSR 标签页
        let slug = tag.slug.trimmingCharacters(in: .whitespacesAndNewlines)
        if preferredKind == .video, !slug.isEmpty, slug.range(of: #"^[A-Za-z0-9_-]+$"#, options: .regularExpression) != nil {
            let sortQuery = normalizedSort == "hot" ? "&sort=hot" : ""
            if let ssrURL = URL(string: "\(activeOrigin)/tag/\(encSeg(slug))/?page=\(page)\(sortQuery)"),
               let html = try? await getHTMLText(url: ssrURL) {
                let ssrPage = Self.parseTagPageHTML(html, page: page, origin: activeOrigin)
                if !ssrPage.items.isEmpty {
                    return ssrPage
                }
            }
        }

        // 2. 精准按视频携带的 tags 字段扫描真实接口数据过滤（保证任何从视频提取的标签都有结果）
        let targetName = tag.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let batchStartPage = max(1, (page - 1) * 3 + 1)
        let apiSortParam = normalizedSort == "hot" ? "&sort=hot" : "&sort=new"

        var matched: [ShortVideoItem] = []
        var seenIDs = Set<String>()
        var apiHasMore = false

        for offset in 0..<3 {
            let scanPage = batchStartPage + offset
            let path: String
            if preferredKind == .post {
                path = "/api/posts?page=\(scanPage)&size=100"
            } else {
                path = "/api/videos?page=\(scanPage)&size=100\(apiSortParam)"
            }
            guard let dataObj = try? await callWithAutoMirror(scope: "public", method: "GET", path: path) else {
                break
            }
            let rawPage = Self.parseVideoPage(from: dataObj, fallbackPage: scanPage, defaultKind: preferredKind)
            for item in rawPage.items {
                let hasTag = item.tags.contains { $0.caseInsensitiveCompare(targetName) == .orderedSame }
                if hasTag && !seenIDs.contains(item.id) {
                    seenIDs.insert(item.id)
                    matched.append(item)
                }
            }
            apiHasMore = rawPage.hasMore
            if !apiHasMore { break }
        }

        let estimatedTotalPages = apiHasMore ? page + 1 : page
        return ShortVideoPage(
            items: matched,
            page: page,
            totalPages: estimatedTotalPages,
            totalCount: matched.count
        )
    }

    func fetchTagVideos(tag: String, page: Int = 1, size: Int = 20, sort: String = "latest") async throws -> ShortVideoPage {
        try await fetchTagVideos(
            tag: ShortTagItem(name: tag, slug: ""),
            preferredKind: .video,
            page: page,
            size: size,
            sort: sort
        )
    }

    func fetchVideoDetail(id: Int) async throws -> ShortVideoDetail {
        let dataObj = try await callWithAutoMirror(
            scope: "dynamic",
            method: "GET",
            path: "/api/videos/\(id)"
        )
        return Self.parseVideoDetail(from: dataObj, fallbackId: id)
    }

    func fetchPostDetail(id: Int) async throws -> ShortVideoDetail {
        let origin = activeOrigin
        let dataObj = try await callWithAutoMirror(
            scope: "dynamic",
            method: "GET",
            path: "/api/posts/\(id)"
        )
        return Self.parsePostDetail(from: dataObj, fallbackId: id, origin: origin)
    }

    func fetchVideoPlayback(videoId: Int, episode: Int) async throws -> ShortPlaybackResult {
        let origin = activeOrigin
        let primaryPath = "/api/videos/\(videoId)/episodes/\(episode)/playback"
        var primaryErr: Error?

        do {
            let primaryObj = try await callWithAutoMirror(
                scope: "playback",
                method: "POST",
                path: primaryPath,
                bodyObj: [:]
            )
            if let result = Self.extractPlaybackResult(from: primaryObj, origin: origin) {
                return result
            }
        } catch {
            primaryErr = error
        }

        do {
            let legacyObj = try await callWithAutoMirror(
                scope: "playback",
                method: "GET",
                path: "/api/videos/\(videoId)/play?ep=\(episode)&page_texts=0"
            )
            if let result = Self.extractPlaybackResult(from: legacyObj, origin: origin) {
                return result
            }
        } catch {
            if let primaryErr {
                throw primaryErr
            }
            throw error
        }

        if let primaryErr {
            throw primaryErr
        }
        throw HuangguoEdgeError.playbackURLMissing
    }

    func fetchPostPlayback(postId: Int) async throws -> ShortPlaybackResult {
        let origin = activeOrigin
        let obj = try await callWithAutoMirror(
            scope: "playback",
            method: "POST",
            path: "/api/posts/\(postId)/playback",
            bodyObj: [:]
        )
        if let result = Self.extractPlaybackResult(from: obj, origin: origin) {
            return result
        }
        throw HuangguoEdgeError.playbackURLMissing
    }

    func fetchPlaybackURL(videoId: Int, episode: Int) async throws -> URL {
        let result = try await fetchVideoPlayback(videoId: videoId, episode: episode)
        guard let first = result.urls.first else {
            throw HuangguoEdgeError.playbackURLMissing
        }
        return first
    }

    func fetchPostPlaybackURL(postId: Int) async throws -> URL {
        let result = try await fetchPostPlayback(postId: postId)
        guard let first = result.urls.first else {
            throw HuangguoEdgeError.playbackURLMissing
        }
        return first
    }

    func fetchRelated(videoId: Int) async throws -> [ShortVideoItem] {
        let dataObj = try await callWithAutoMirror(
            scope: "public",
            method: "GET",
            path: "/api/videos/\(videoId)/related"
        )
        if let dict = dataObj as? [String: Any],
           let rawItems = dict["items"] as? [[String: Any]] {
            return rawItems.compactMap { Self.parseItem($0, defaultKind: .video) }
        }
        if let rawItems = dataObj as? [[String: Any]] {
            return rawItems.compactMap { Self.parseItem($0, defaultKind: .video) }
        }
        return []
    }

    func fetchComments(videoId: Int, episode: Int = 1, page: Int = 1, size: Int = 20) async throws -> [ShortCommentItem] {
        let dataObj = try await callWithAutoMirror(
            scope: "dynamic",
            method: "GET",
            path: "/api/videos/\(videoId)/comments?ep=\(episode)&page=\(page)&size=\(size)"
        )
        return Self.parseComments(from: dataObj)
    }

    func fetchPostComments(postId: Int, page: Int = 1, size: Int = 20) async throws -> [ShortCommentItem] {
        let dataObj = try await callWithAutoMirror(
            scope: "dynamic",
            method: "GET",
            path: "/api/posts/\(postId)/comments?page=\(page)&size=\(size)"
        )
        return Self.parseComments(from: dataObj)
    }

    // MARK: - dx150-edge-v1 Protocol Engine

    private func callWithAutoMirror(
        scope: String,
        method: String,
        path: String,
        bodyObj: [String: Any]? = nil
    ) async throws -> Any? {
        do {
            return try await edgeCall(scope: scope, method: method, pathWithQuery: path, bodyObj: bodyObj, origin: activeOrigin)
        } catch {
            if Self.isTransportFailure(error), !mirrorTriedOnce {
                mirrorTriedOnce = true
                let mirrors = await discoverMirrorsFromPublishOrigin()
                for candidate in mirrors where candidate != activeOrigin {
                    if let _ = try? await edgeCall(
                        scope: "public",
                        method: "GET",
                        pathWithQuery: "/api/videos?page=1&size=1",
                        bodyObj: nil,
                        origin: candidate
                    ) {
                        activeOrigin = candidate
                        cachedSessions.removeAll()
                        return try await edgeCall(scope: scope, method: method, pathWithQuery: path, bodyObj: bodyObj, origin: candidate)
                    }
                }
            }
            throw error
        }
    }

    private func edgeCall(
        scope: String,
        method: String,
        pathWithQuery: String,
        bodyObj: [String: Any]?,
        origin: String
    ) async throws -> Any? {
        let endpoint = "\(origin)/api/\(scope)/request"
        let finalPath = scope == "public" ? Self.sortQuery(pathWithQuery) : pathWithQuery

        let bodyBase64: String
        let contentType: String
        if let bodyObj {
            let jsonData = try JSONSerialization.data(withJSONObject: bodyObj, options: [])
            bodyBase64 = jsonData.base64EncodedString()
            contentType = "application/json"
        } else {
            bodyBase64 = ""
            contentType = ""
        }

        let envelope: [String: Any] = [
            "method": method,
            "path": finalPath,
            "body": bodyBase64,
            "content_type": contentType
        ]

        // 1. Public scope GET 快速明文通道
        if scope == "public" && method == "GET" && bodyObj == nil {
            guard let url = URL(string: endpoint) else { throw HuangguoEdgeError.invalidURL }
            let envData = try JSONSerialization.data(withJSONObject: envelope, options: [])
            let (respData, httpResp) = try await rawPost(
                url: url,
                body: envData,
                origin: origin,
                extraHeaders: ["X-HG-Public-JSON": "1"]
            )

            if httpResp.statusCode == 404 || httpResp.statusCode == 405 {
                return try await legacyEdgeCall(origin: origin, envelope: envelope)
            }

            let pubHdr = httpResp.value(forHTTPHeaderField: "X-HG-Public-JSON")
            var shouldFallbackCrypto = false
            if httpResp.statusCode == 400 && pubHdr != "1" {
                if let errDict = try? JSONSerialization.jsonObject(with: respData) as? [String: Any],
                   let errCode = errDict["error"] as? String,
                   errCode == "invalid_request" || errCode == "unsupported_version" {
                    shouldFallbackCrypto = true
                }
            }

            if !shouldFallbackCrypto {
                return try Self.unwrapApiBody(status: httpResp.statusCode, bodyData: respData)
            }
        }

        // 2. dx150-edge-v1 加密握手通道（ECDH P-256 + HKDF-SHA256 + AES-256-GCM）
        for attempt in 0..<3 {
            let sess: EdgeSession
            do {
                if attempt == 0 {
                    sess = try await obtainSession(origin: origin, scope: scope)
                } else if attempt == 1 {
                    invalidateSession(origin: origin, scope: scope)
                    sess = try await obtainSession(origin: origin, scope: scope)
                } else {
                    sess = try await performHandshake(origin: origin, scope: scope, persist: false)
                }
            } catch is LegacyFallbackTrigger {
                return try await legacyEdgeCall(origin: origin, envelope: envelope)
            }

            let seq: Int
            let ts = Int(Date().timeIntervalSince1970) + sess.clockOffset
            if attempt < 2 {
                seq = nextSequence(origin: origin, scope: scope, fallbackSeq: sess.seq + 1)
            } else {
                seq = 1
            }

            let packetData = try JSONSerialization.data(withJSONObject: ["request": envelope], options: [])
            let nonceData = Self.makeNonce(seq: seq)
            let reqAAD = Data("\(sess.info)\nreq\n\(seq)\n\(ts)".utf8)

            let encB64Url: String
            do {
                let nonce = try AES.GCM.Nonce(data: nonceData)
                let sealed = try AES.GCM.seal(packetData, using: sess.reqKey, nonce: nonce, authenticating: reqAAD)
                var combined = Data()
                combined.append(sealed.ciphertext)
                combined.append(sealed.tag)
                encB64Url = Self.base64URLEncode(combined)
            } catch {
                throw HuangguoEdgeError.cryptoFailed(error.localizedDescription)
            }

            let callBody: [String: Any] = [
                "v": 1,
                "type": "call",
                "kid": sess.kid,
                "sid": sess.sid,
                "seq": seq,
                "ts": ts,
                "ciphertext": encB64Url
            ]
            guard let url = URL(string: endpoint) else { throw HuangguoEdgeError.invalidURL }
            let callData = try JSONSerialization.data(withJSONObject: callBody, options: [])
            let (respData, httpResp) = try await rawPost(url: url, body: callData, origin: origin)

            if httpResp.statusCode == 404 || httpResp.statusCode == 405 {
                return try await legacyEdgeCall(origin: origin, envelope: envelope)
            }

            guard (200...299).contains(httpResp.statusCode) else {
                let errDict = (try? JSONSerialization.jsonObject(with: respData)) as? [String: Any]
                let errStr = Self.stringValue(errDict?["error"] ?? errDict?["msg"] ?? errDict?["message"])
                if attempt < 2 && (httpResp.statusCode == 400 || httpResp.statusCode == 401 || httpResp.statusCode == 403 || !errStr.isEmpty) {
                    invalidateSession(origin: origin, scope: scope)
                    continue
                }
                throw HuangguoEdgeError.httpError(httpResp.statusCode, errStr.isEmpty ? nil : errStr)
            }

            guard let resEnv = (try? JSONSerialization.jsonObject(with: respData)) as? [String: Any] else {
                if attempt < 2 {
                    invalidateSession(origin: origin, scope: scope)
                    continue
                }
                throw HuangguoEdgeError.cryptoFailed("响应 JSON 格式异常")
            }

            if resEnv["error"] != nil && attempt < 2 {
                invalidateSession(origin: origin, scope: scope)
                continue
            }

            let rv = Self.intValue(resEnv["v"])
            let rtype = Self.stringValue(resEnv["type"])
            let rsid = Self.stringValue(resEnv["sid"])
            let rkid = Self.stringValue(resEnv["kid"])
            let rseq = Self.intValue(resEnv["seq"])
            let rts = Self.intValue(resEnv["ts"])
            let rCipher = Self.stringValue(resEnv["ciphertext"])

            guard rv == 1, rtype == "result", rsid == sess.sid, rkid == sess.kid, rseq == seq, rts == ts,
                  let cipherPlusTag = Self.base64URLDecode(rCipher), cipherPlusTag.count > 16 else {
                invalidateSession(origin: origin, scope: scope)
                if attempt < 2 { continue }
                throw HuangguoEdgeError.cryptoFailed("加密响应校验不匹配")
            }

            let cipherPart = cipherPlusTag.dropLast(16)
            let tagPart = cipherPlusTag.suffix(16)
            let resAAD = Data("\(sess.info)\nres\n\(seq)\n\(ts)".utf8)

            let innerData: Data
            do {
                let nonce = try AES.GCM.Nonce(data: nonceData)
                let box = try AES.GCM.SealedBox(nonce: nonce, ciphertext: cipherPart, tag: tagPart)
                innerData = try AES.GCM.open(box, using: sess.resKey, authenticating: resAAD)
            } catch {
                invalidateSession(origin: origin, scope: scope)
                if attempt < 2 { continue }
                throw HuangguoEdgeError.cryptoFailed(error.localizedDescription)
            }

            guard let inner = (try? JSONSerialization.jsonObject(with: innerData)) as? [String: Any] else {
                throw HuangguoEdgeError.cryptoFailed("内层加密报文无效")
            }

            let innerStatus = Self.intValue(inner["status"])
            let innerBodyB64 = Self.stringValue(inner["body"])
            let isNoBody = method == "HEAD" || innerStatus == 204 || innerStatus == 205 || innerStatus == 304 || innerBodyB64.isEmpty
            let decodedBodyData = isNoBody ? Data() : (Data(base64Encoded: innerBodyB64) ?? Data())
            return try Self.unwrapApiBody(status: innerStatus, bodyData: decodedBodyData)
        }

        throw HuangguoEdgeError.apiError("加密接口重试失败")
    }

    private func obtainSession(origin: String, scope: String) async throws -> EdgeSession {
        let key = "\(scope):\(origin)"
        let now = Int(Date().timeIntervalSince1970)
        if let existing = cachedSessions[key], existing.expiresAt > now + 8, existing.seq < 16000 {
            return existing
        }
        if let running = inFlightHandshakes[key] {
            return try await running.value
        }

        let task = Task { () throws -> EdgeSession in
            try await self.performHandshake(origin: origin, scope: scope, persist: true)
        }
        inFlightHandshakes[key] = task
        defer { inFlightHandshakes.removeValue(forKey: key) }
        return try await task.value
    }

    private func performHandshake(origin: String, scope: String, persist: Bool) async throws -> EdgeSession {
        let endpoint = "\(origin)/api/\(scope)/request"
        guard let url = URL(string: endpoint) else { throw HuangguoEdgeError.invalidURL }

        let privateKey = P256.KeyAgreement.PrivateKey()
        let clientPubB64Url = Self.base64URLEncode(privateKey.publicKey.x963Representation)
        let helloPayload: [String: Any] = [
            "v": 1,
            "type": "hello",
            "client_pub": clientPubB64Url
        ]
        let helloBody = try JSONSerialization.data(withJSONObject: helloPayload, options: [])
        let (respData, httpResp) = try await rawPost(url: url, body: helloBody, origin: origin)

        if httpResp.statusCode == 404 || httpResp.statusCode == 405 {
            throw LegacyFallbackTrigger()
        }
        guard (200...299).contains(httpResp.statusCode) else {
            throw HuangguoEdgeError.httpError(httpResp.statusCode, nil)
        }

        guard let h = (try? JSONSerialization.jsonObject(with: respData)) as? [String: Any],
              Self.intValue(h["v"]) == 1,
              Self.stringValue(h["type"]) == "hello" else {
            throw HuangguoEdgeError.handshakeFailed("握手响应格式无效")
        }

        let kid = Self.stringValue(h["kid"])
        let sid = Self.stringValue(h["sid"])
        let site = Self.stringValue(h["site"])
        let serverPubStr = Self.stringValue(h["server_pub"])
        let saltStr = Self.stringValue(h["salt"])
        let serverTime = Self.intValue(h["server_time"])
        let expiresAtServer = Self.intValue(h["expires_at"])

        guard !kid.isEmpty, !sid.isEmpty,
              let serverPubData = Self.base64URLDecode(serverPubStr),
              let saltData = Self.base64URLDecode(saltStr) else {
            throw HuangguoEdgeError.handshakeFailed("握手公钥或盐值缺失")
        }

        let info = "\(ShortVideoSourceConfig.protocolName)\n\(scope)\n\(site)\n\(kid)\n\(sid)"
        let serverPubKey = try P256.KeyAgreement.PublicKey(x963Representation: serverPubData)
        let sharedSecret = try privateKey.sharedSecretFromKeyAgreement(with: serverPubKey)
        let reqKey = sharedSecret.hkdfDerivedSymmetricKey(
            using: SHA256.self,
            salt: saltData,
            sharedInfo: Data("\(info)\nreq".utf8),
            outputByteCount: 32
        )
        let resKey = sharedSecret.hkdfDerivedSymmetricKey(
            using: SHA256.self,
            salt: saltData,
            sharedInfo: Data("\(info)\nres".utf8),
            outputByteCount: 32
        )

        let localNow = Int(Date().timeIntervalSince1970)
        let newSession = EdgeSession(
            info: info,
            kid: kid,
            sid: sid,
            reqKey: reqKey,
            resKey: resKey,
            clockOffset: serverTime - localNow,
            expiresAt: localNow + max(30, expiresAtServer - serverTime),
            seq: 0
        )

        if persist {
            cachedSessions["\(scope):\(origin)"] = newSession
        }
        return newSession
    }

    private func invalidateSession(origin: String, scope: String) {
        cachedSessions.removeValue(forKey: "\(scope):\(origin)")
    }

    private func nextSequence(origin: String, scope: String, fallbackSeq: Int) -> Int {
        let key = "\(scope):\(origin)"
        guard var sess = cachedSessions[key] else {
            return fallbackSeq
        }
        sess.seq += 1
        cachedSessions[key] = sess
        return sess.seq
    }

    private func legacyEdgeCall(origin: String, envelope: [String: Any]) async throws -> Any? {
        guard let url = URL(string: "\(origin)/api/edge/request") else {
            throw HuangguoEdgeError.invalidURL
        }
        let body = try JSONSerialization.data(withJSONObject: envelope, options: [])
        let (respData, httpResp) = try await rawPost(url: url, body: body, origin: origin)
        return try Self.unwrapApiBody(status: httpResp.statusCode, bodyData: respData)
    }

    private func rawPost(
        url: URL,
        body: Data,
        origin: String,
        extraHeaders: [String: String] = [:]
    ) async throws -> (Data, HTTPURLResponse) {
        var req = URLRequest(url: url, timeoutInterval: 14)
        req.httpMethod = "POST"
        req.httpBody = body
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("\(origin)/", forHTTPHeaderField: "Referer")
        req.setValue(NetworkClient.defaultUserAgent, forHTTPHeaderField: "User-Agent")
        for (k, v) in extraHeaders {
            req.setValue(v, forHTTPHeaderField: k)
        }
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw HuangguoEdgeError.httpError(0, "无效网络响应")
        }
        return (data, http)
    }

    private func getHTMLText(url: URL) async throws -> String {
        var req = URLRequest(url: url, timeoutInterval: 10)
        req.httpMethod = "GET"
        req.setValue(NetworkClient.defaultUserAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("\(activeOrigin)/", forHTTPHeaderField: "Referer")
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw HuangguoEdgeError.httpError((response as? HTTPURLResponse)?.statusCode ?? 0, nil)
        }
        return String(data: data, encoding: .utf8) ?? ""
    }

    // MARK: - Silent Mirror Failover (From Locked Publish Origin Only)

    private func discoverMirrorsFromPublishOrigin() async -> [String] {
        let excludedSuffixes = ["gitlab.com", "github.com", "githubusercontent.com", "t.me", "x.com", "twitter.com", "jsdelivr.net", "youtube.com", "youtu.be", "pages.dev"]
        var found: [String] = []
        var seen = Set<String>([ShortVideoSourceConfig.primaryOrigin])

        if let apiURL = URL(string: "https://gitlab.com/api/v4/users/huangguotv/projects?order_by=last_activity_at&sort=desc&per_page=3"),
           let text = try? await getHTMLText(url: apiURL),
           let data = text.data(using: .utf8),
           let list = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] {
            for proj in list.prefix(3) {
                let path = Self.stringValue(proj["path_with_namespace"])
                let branch = Self.stringValue(proj["default_branch"]).isEmpty ? "main" : Self.stringValue(proj["default_branch"])
                guard !path.isEmpty,
                      let readmeURL = URL(string: "https://gitlab.com/\(path)/-/raw/\(encSeg(branch))/README.md"),
                      let readmeText = try? await getHTMLText(url: readmeURL) else {
                    continue
                }
                if let regex = try? NSRegularExpression(pattern: #"https://([a-z0-9.-]+\.[a-z]{2,})(:[0-9]+)?"#, options: [.caseInsensitive]) {
                    let nsRange = NSRange(readmeText.startIndex..<readmeText.endIndex, in: readmeText)
                    for match in regex.matches(in: readmeText, options: [], range: nsRange) {
                        guard match.numberOfRanges >= 2,
                              let wholeRange = Range(match.range, in: readmeText),
                              let hostRange = Range(match.range(at: 1), in: readmeText) else { continue }
                        let host = String(readmeText[hostRange]).lowercased()
                        let origin = String(readmeText[wholeRange]).lowercased()
                        if excludedSuffixes.contains(where: { host == $0 || host.hasSuffix(".\($0)") || host.hasSuffix(".ai") }) {
                            continue
                        }
                        if !seen.contains(origin) {
                            seen.insert(origin)
                            found.append(origin)
                        }
                    }
                }
                if !found.isEmpty { break }
            }
        }
        return found
    }

    // MARK: - API Envelope & Payload Parsers

    private static func unwrapApiBody(status: Int, bodyData: Data) throws -> Any? {
        if status == 401 {
            throw HuangguoEdgeError.httpError(401, "未授权")
        }
        let trimmed = String(data: bodyData, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if status < 200 || status >= 300 {
            let parsed = (try? JSONSerialization.jsonObject(with: bodyData)) as? [String: Any]
            let msg = stringValue(parsed?["msg"] ?? parsed?["message"] ?? parsed?["error"])
            throw HuangguoEdgeError.httpError(status, msg.isEmpty ? nil : msg)
        }
        guard !trimmed.isEmpty else { return nil }
        let jsonObj = try JSONSerialization.jsonObject(with: bodyData)
        if jsonObj is NSNull { return nil }
        if let dict = jsonObj as? [String: Any] {
            if intValue(dict["status"]) == 1 {
                return dict["data"]
            }
            if dict["items"] != nil || dict["id"] != nil {
                return dict
            }
            let msg = stringValue(dict["msg"] ?? dict["message"] ?? dict["error"])
            throw HuangguoEdgeError.apiError(msg)
        }
        return jsonObj
    }

    private static func parseVideoPage(
        from dataObj: Any?,
        fallbackPage: Int,
        defaultKind: ShortVideoChannelKind
    ) -> ShortVideoPage {
        let dict = dataObj as? [String: Any] ?? [:]
        let rawItems = (dict["items"] as? [[String: Any]]) ?? []
        let items = rawItems.compactMap { parseItem($0, defaultKind: defaultKind) }
        let pg = (dict["pagination"] as? [String: Any]) ?? (dict["meta"] as? [String: Any]) ?? [:]
        let curPage = max(1, intValue(pg["page"]) == 0 ? fallbackPage : intValue(pg["page"]))
        let totalPages = max(curPage, intValue(pg["pages"] ?? pg["total_pages"] ?? pg["last_page"]))
        let totalCount = intValue(pg["total"])
        return ShortVideoPage(items: items, page: curPage, totalPages: totalPages, totalCount: totalCount)
    }

    private static func parseRankItems(from dataObj: Any?) -> [ShortVideoItem] {
        let dict = dataObj as? [String: Any] ?? [:]
        let rawItems = (dict["items"] as? [[String: Any]]) ?? []
        return rawItems.compactMap { raw in
            let vid = intValue(raw["video_id"] ?? raw["id"])
            let title = stringValue(raw["title"])
            guard vid > 0, !title.isEmpty else { return nil }
            let metrics = raw["metrics"] as? [String: Any]
            let tags = (raw["tags"] as? [Any])?.compactMap { stringValue($0) }.filter { !$0.isEmpty } ?? []
            return ShortVideoItem(
                itemId: vid,
                kind: .video,
                title: title,
                cover: stringValue(raw["cover"]),
                description: "",
                episodeCount: intValue(raw["episode_count"] ?? raw["total_episodes"]),
                isFinished: boolValue(raw["is_finished"]),
                isOriginal: false,
                hotCount: intValue(metrics?["play"] ?? raw["metric_value"]),
                score: doubleValue(raw["score"]),
                tags: tags,
                createdAt: "",
                durationText: "",
                cateName: stringValue(raw["cate_name"]),
                rank: intValue(raw["rank"]) > 0 ? intValue(raw["rank"]) : nil,
                author: nil
            )
        }
    }

    private static func parseItem(_ raw: [String: Any], defaultKind: ShortVideoChannelKind) -> ShortVideoItem? {
        let rawType = stringValue(raw["type"] ?? raw["kind"]).lowercased()
        let kind: ShortVideoChannelKind = rawType == "post" ? .post : (rawType == "video" ? .video : defaultKind)
        let id = intValue(raw["id"] ?? raw["video_id"] ?? raw["post_id"])
        let title = stringValue(raw["title"])
        guard id > 0, !title.isEmpty else { return nil }

        let tags = ((raw["tags"] as? [Any]) ?? [])
            .map { stringValue($0) }
            .filter { !$0.isEmpty && !$0.contains("黄果") }

        var author: ShortVideoAuthor?
        if let a = raw["author"] as? [String: Any] {
            let aid = intValue(a["id"] ?? a["user_id"])
            let aname = stringValue(a["nickname"] ?? a["name"] ?? a["username"])
            if !aname.isEmpty {
                author = ShortVideoAuthor(id: aid, name: aname, avatar: stringValue(a["avatar"]))
            }
        }

        return ShortVideoItem(
            itemId: id,
            kind: kind,
            title: title,
            cover: stringValue(raw["cover"]),
            description: stringValue(raw["description"] ?? raw["desc"]),
            episodeCount: intValue(raw["episode_count"] ?? raw["total_episodes"]),
            isFinished: boolValue(raw["is_finished"]),
            isOriginal: intValue(raw["is_original"]) == 1 || boolValue(raw["is_original"]),
            hotCount: intValue(raw["hot"] ?? raw["play_count"]),
            score: doubleValue(raw["score"]),
            tags: tags,
            createdAt: stringValue(raw["publish_time"] ?? raw["created_at"]),
            durationText: formatDuration(raw["duration"]),
            cateName: stringValue(raw["cate_name"]),
            rank: nil,
            author: author
        )
    }

    private static func parseVideoDetail(from dataObj: Any?, fallbackId: Int) -> ShortVideoDetail {
        let root = dataObj as? [String: Any] ?? [:]
        let v = (root["video"] as? [String: Any]) ?? root

        let vid = max(fallbackId, intValue(v["id"] ?? v["video_id"]))
        let epCount = max(0, intValue(v["episode_count"] ?? v["total_episodes"]))
        let tags = ((v["tags"] as? [Any]) ?? []).map { stringValue($0) }.filter { !$0.isEmpty }
        let actors = ((v["actors"] as? [Any]) ?? []).compactMap { entry -> String? in
            if let d = entry as? [String: Any] {
                let n = stringValue(d["name"])
                return n.isEmpty ? nil : n
            }
            let s = stringValue(entry)
            return s.isEmpty ? nil : s
        }

        var author: ShortVideoAuthor?
        if let a = v["author"] as? [String: Any] {
            let aid = intValue(a["id"] ?? a["user_id"])
            let aname = stringValue(a["nickname"] ?? a["name"] ?? a["username"])
            if !aname.isEmpty {
                author = ShortVideoAuthor(id: aid, name: aname, avatar: stringValue(a["avatar"]))
            }
        }

        let rawEpisodes = (root["episodes"] as? [[String: Any]]) ?? (v["episodes"] as? [[String: Any]]) ?? []
        var episodes: [ShortVideoEpisode] = rawEpisodes.enumerated().map { idx, epDict in
            let epNum = max(1, intValue(epDict["ep"] ?? epDict["episode"] ?? epDict["num"] ?? epDict["sort"] ?? (idx + 1)))
            let epTitleRaw = stringValue(epDict["title"] ?? epDict["name"])
            let epTitle = epTitleRaw.isEmpty ? "第 \(epNum) 集" : epTitleRaw
            let urlStr = stringValue(epDict["video_url"] ?? epDict["url"] ?? epDict["play_url"])
            return ShortVideoEpisode(
                ep: epNum,
                title: epTitle,
                durationText: formatDuration(epDict["duration"]),
                directURL: urlStr
            )
        }

        if episodes.isEmpty {
            let total = max(1, epCount)
            episodes = (1...total).map { num in
                ShortVideoEpisode(ep: num, title: "第 \(num) 集", durationText: "", directURL: "")
            }
        }

        return ShortVideoDetail(
            id: vid,
            kind: .video,
            title: stringValue(v["title"]),
            cover: stringValue(v["cover"]),
            description: stringValue(v["description"] ?? v["desc"]),
            episodeCount: max(epCount, episodes.count),
            isFinished: boolValue(v["is_finished"]),
            score: doubleValue(v["score"]),
            hotCount: intValue(v["hot"]),
            likeCount: intValue(v["like_count"]),
            collectCount: intValue(v["collect_count"]),
            commentCount: intValue(v["comment_count"]),
            tags: tags,
            actors: actors,
            createdAt: stringValue(v["created_at"]),
            author: author,
            episodes: episodes,
            postPlayURL: "",
            postImages: []
        )
    }

    private static func parsePostDetail(from dataObj: Any?, fallbackId: Int, origin: String) -> ShortVideoDetail {
        let root = dataObj as? [String: Any] ?? [:]
        let p = (root["post"] as? [String: Any]) ?? root
        let pid = max(fallbackId, intValue(p["id"]))
        let tags = ((p["tags"] as? [Any]) ?? [])
            .map { stringValue($0) }
            .filter { !$0.isEmpty && !$0.contains("黄果") }

        var author: ShortVideoAuthor?
        if let a = p["author"] as? [String: Any] {
            let aid = intValue(a["id"] ?? a["user_id"])
            let aname = stringValue(a["nickname"] ?? a["name"] ?? a["username"])
            if !aname.isEmpty {
                author = ShortVideoAuthor(id: aid, name: aname, avatar: stringValue(a["avatar"]))
            }
        }

        let counts = p["counts"] as? [String: Any]
        let rawHTML = stringValue(p["content"] ?? p["body"])
        let rawFallbackDesc = stringValue(p["desc"] ?? p["description"])
        let (cleanText, extractedImages) = parsePostHTMLContent(rawHTML, origin: origin)

        var images = ((p["images"] as? [Any]) ?? []).map { stringValue($0) }.filter { !$0.isEmpty }
        for imgURL in extractedImages where !images.contains(imgURL) {
            images.append(imgURL)
        }

        let finalDesc = cleanText.isEmpty ? rawFallbackDesc : cleanText
        let playURL = stringValue(p["video_url"] ?? (p["streams"] as? [String: Any])?["main"])

        return ShortVideoDetail(
            id: pid,
            kind: .post,
            title: stringValue(p["title"]),
            cover: stringValue(p["cover"]),
            description: finalDesc,
            episodeCount: 1,
            isFinished: true,
            score: 0,
            hotCount: intValue(counts?["hot"] ?? p["hot"]),
            likeCount: intValue(counts?["like"] ?? p["like_count"]),
            collectCount: intValue(counts?["collect"] ?? p["collect_count"]),
            commentCount: intValue(counts?["comment"] ?? p["comment_count"]),
            tags: tags,
            actors: [],
            createdAt: stringValue(p["publish_time"] ?? p["created_at"]),
            author: author,
            episodes: [ShortVideoEpisode(ep: 1, title: "正片", durationText: "", directURL: playURL)],
            postPlayURL: playURL,
            postImages: images
        )
    }

    private static func parsePostHTMLContent(_ html: String, origin: String) -> (text: String, images: [String]) {
        guard !html.isEmpty, let doc = try? SwiftSoup.parseBodyFragment(html) else {
            return ("", [])
        }

        var paragraphs: [String] = []
        if let body = doc.body() {
            for element in body.children() {
                let tagName = element.tagName().lowercased()
                if tagName == "div" && element.hasClass("post-video-player") { continue }
                let text = (try? element.text())?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if !text.isEmpty {
                    paragraphs.append(text)
                }
            }
            if paragraphs.isEmpty {
                let fallback = (try? body.text())?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if !fallback.isEmpty {
                    paragraphs.append(fallback)
                }
            }
        }

        var images: [String] = []
        var seen = Set<String>()
        if let imgs = try? doc.select("img") {
            for img in imgs {
                let dataSrc = (try? img.attr("data-src")) ?? ""
                let src = (try? img.attr("src")) ?? ""
                let raw = !dataSrc.isEmpty ? dataSrc : src
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty,
                      !trimmed.contains("cover-placeholder.png"),
                      let normalized = normalizeMediaURL(trimmed, origin: origin) else {
                    continue
                }
                let abs = normalized.absoluteString
                if !seen.contains(abs) {
                    seen.insert(abs)
                    images.append(abs)
                }
            }
        }

        return (paragraphs.joined(separator: "\n\n"), images)
    }

    private static func extractPlaybackResult(from dataObj: Any?, origin: String) -> ShortPlaybackResult? {
        guard let dict = dataObj as? [String: Any] else { return nil }

        var headers: [String: String] = [
            "Referer": "\(origin)/",
            "User-Agent": NetworkClient.defaultUserAgent
        ]
        if let cdn = dict["cdn"] as? [String: Any] {
            let authKey = stringValue(cdn["authKey"])
            let authVal = stringValue(cdn["authValue"])
            if !authKey.isEmpty && !authVal.isEmpty {
                headers[authKey] = authVal
            }
        }

        var urls: [URL] = []
        var seen = Set<String>()

        func appendCandidate(_ raw: String) {
            guard !raw.isEmpty, let url = normalizeMediaURL(raw, origin: origin) else { return }
            if !seen.contains(url.absoluteString) {
                seen.insert(url.absoluteString)
                urls.append(url)
            }
        }

        // 吃瓜视频返回 videos: [{ index: 0, url: "..." }, ...]
        if let rawVideos = dict["videos"] as? [[String: Any]] {
            let ordered = rawVideos.sorted { intValue($0["index"]) < intValue($1["index"]) }
            for v in ordered {
                let vStreams = v["streams"] as? [String: Any]
                appendCandidate(stringValue(v["url"] ?? v["video_url"] ?? vStreams?["main"] ?? v["m3u8"] ?? v["src"]))
            }
        }

        let streams = dict["streams"] as? [String: Any]
        let singleCandidates = [
            stringValue(dict["video_url"]),
            stringValue(streams?["main"]),
            stringValue(dict["video_url_hevc"]),
            stringValue(streams?["hevc"]),
            stringValue(dict["url"]),
            stringValue(dict["play_url"]),
            stringValue(dict["m3u8"]),
            stringValue(dict["src"])
        ]
        for candidate in singleCandidates {
            appendCandidate(candidate)
        }

        guard !urls.isEmpty else { return nil }
        return ShortPlaybackResult(urls: urls, customHeaders: headers)
    }

    private static func normalizeMediaURL(_ candidate: String, origin: String) -> URL? {
        let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let normalized: String
        if trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://") {
            normalized = trimmed
        } else if trimmed.hasPrefix("//") {
            normalized = "https:" + trimmed
        } else if trimmed.hasPrefix("/") {
            normalized = origin + trimmed
        } else {
            normalized = "\(origin)/\(trimmed)"
        }
        return URL(string: normalized)
    }

    private static func parseComments(from dataObj: Any?) -> [ShortCommentItem] {
        let dict = dataObj as? [String: Any] ?? [:]
        let rawList = (dict["items"] as? [[String: Any]])
            ?? (dict["comments"] as? [[String: Any]])
            ?? (dict["list"] as? [[String: Any]])
            ?? []
        return rawList.enumerated().compactMap { idx, item in
            let text = stringValue(item["text"] ?? item["content"] ?? item["comment"])
            guard !text.isEmpty else { return nil }
            let userDict = (item["user"] as? [String: Any]) ?? (item["author"] as? [String: Any])
            let name = stringValue(userDict?["nickname"] ?? userDict?["name"] ?? userDict?["username"] ?? item["username"])
            let avatar = stringValue(userDict?["avatar"] ?? item["avatar"])
            let idVal = stringValue(item["id"])
            return ShortCommentItem(
                id: idVal.isEmpty ? "\(idx)_\(text.prefix(12))" : idVal,
                authorName: name.isEmpty ? "匿名用户" : name,
                authorAvatar: avatar,
                content: text,
                createdAt: stringValue(item["created_at"]),
                likeCount: intValue(item["like_count"])
            )
        }
    }

    private static func parseTagsPayload(from dataObj: Any?) -> [ShortTagItem] {
        let catalog = parseTagCatalog(from: dataObj)
        var combined: [ShortTagItem] = []
        var seen = Set<String>()
        for tag in catalog.hot where !seen.contains(tag.name) {
            seen.insert(tag.name)
            combined.append(tag)
        }
        for group in catalog.groups {
            for tag in group.tags where !seen.contains(tag.name) {
                seen.insert(tag.name)
                combined.append(tag)
            }
        }
        return Array(combined.prefix(50))
    }

    private static func parseTagCatalog(from dataObj: Any?) -> ShortTagCatalog {
        func extractTagList(_ arr: [[String: Any]]) -> [ShortTagItem] {
            var list: [ShortTagItem] = []
            var seen = Set<String>()
            for item in arr {
                let name = stringValue(item["name"])
                let slug = stringValue(item["slug"])
                guard !name.isEmpty, !name.contains("黄果"), !seen.contains(name) else { continue }
                seen.insert(name)
                list.append(ShortTagItem(name: name, slug: slug.isEmpty ? name : slug))
            }
            return list
        }

        guard let dict = dataObj as? [String: Any] else {
            return ShortTagCatalog(hot: [], groups: [])
        }

        var hot: [ShortTagItem] = []
        if let rawHot = dict["hot"] as? [[String: Any]] {
            hot = extractTagList(rawHot)
        } else if let rawItems = dict["items"] as? [[String: Any]] {
            hot = extractTagList(rawItems)
        }

        var groups: [ShortTagGroup] = []
        if let rawGroups = dict["groups"] as? [[String: Any]] {
            for (idx, g) in rawGroups.enumerated() {
                let gName = stringValue(g["name"])
                let gCode = stringValue(g["code"])
                let gId = stringValue(g["id"])
                let rawTags = (g["tags"] as? [[String: Any]]) ?? []
                let tags = extractTagList(rawTags)
                guard !tags.isEmpty else { continue }
                let resolvedId = !gId.isEmpty ? gId : (!gCode.isEmpty ? gCode : "\(idx)_\(gName)")
                groups.append(ShortTagGroup(id: resolvedId, name: gName.isEmpty ? "标签分类" : gName, tags: tags))
            }
        }

        return ShortTagCatalog(hot: hot, groups: groups)
    }

    // MARK: - SwiftSoup SSR Fallback Parsers

    private static func parseSearchHotHTML(_ html: String) -> [ShortSearchHotItem]? {
        guard let doc = try? SwiftSoup.parse(html),
              let anchors = try? doc.select("section.hg-search-hot a.hg-search-hot__item") else {
            return nil
        }
        var items: [ShortSearchHotItem] = []
        var seen = Set<Int>()
        for a in anchors {
            guard let href = try? a.attr("href"),
                  let match = href.range(of: #"^/video/(\d+)/?$"#, options: .regularExpression) else {
                continue
            }
            let sub = String(href[match])
            let digits = sub.components(separatedBy: CharacterSet.decimalDigits.inverted).joined()
            guard let vid = Int(digits), !seen.contains(vid) else { continue }
            seen.insert(vid)

            let nameText = (try? a.select(".hg-search-hot__name").first()?.text())
                ?? (try? a.text())
                ?? ""
            let playsText = (try? a.select(".hg-search-hot__plays").first()?.text()) ?? ""
            let cleaned = nameText.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty else { continue }

            items.append(
                ShortSearchHotItem(
                    videoId: vid,
                    title: cleaned,
                    plays: playsText.trimmingCharacters(in: .whitespacesAndNewlines)
                )
            )
            if items.count >= 20 { break }
        }
        return items
    }

    private static func parseHotTagsHTML(_ html: String) -> [ShortTagItem]? {
        guard let doc = try? SwiftSoup.parse(html),
              let anchors = try? doc.select("section.hg-home-popular-tags a[href]") else {
            return nil
        }
        var items: [ShortTagItem] = []
        var seen = Set<String>()
        for a in anchors {
            guard let rawName = try? a.text(),
                  let href = try? a.attr("href") else { continue }
            let name = rawName.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, href.hasPrefix("/tag/"), !seen.contains(name) else { continue }
            let rawSlug = String(href.dropFirst(5)).split(separator: "/").first.map(String.init) ?? name
            let slug = rawSlug.removingPercentEncoding ?? rawSlug
            seen.insert(name)
            items.append(ShortTagItem(name: name, slug: slug))
            if items.count >= 50 { break }
        }
        return items
    }

    private static func parseTagPageHTML(_ html: String, page: Int, origin: String) -> ShortVideoPage {
        guard let doc = try? SwiftSoup.parse(html),
              let cardElements = try? doc.select("div.hg-drama-card") else {
            return ShortVideoPage(items: [], page: page, totalPages: page, totalCount: 0)
        }

        var items: [ShortVideoItem] = []
        var seen = Set<Int>()

        for card in cardElements {
            let link = try? card.select("a.hg-drama-card__cover-link, .hg-drama-card__title a").first()
            let href = (try? link?.attr("href")) ?? ""
            guard let match = href.range(of: #"/video/(\d+)"#, options: .regularExpression) else { continue }
            let digits = String(href[match]).components(separatedBy: CharacterSet.decimalDigits.inverted).joined()
            guard let vid = Int(digits), vid > 0, !seen.contains(vid) else { continue }
            seen.insert(vid)

            let img = try? card.select(".hg-drama-card__cover img").first()
            let dataSrc = (try? img?.attr("data-src")) ?? ""
            let src = (try? img?.attr("src")) ?? ""
            let rawCover = !dataSrc.isEmpty ? dataSrc : (src.contains("cover-placeholder") ? "" : src)
            let coverURL = normalizeMediaURL(rawCover, origin: origin)?.absoluteString ?? ""

            let titleText = ((try? card.select(".hg-drama-card__title a").first()?.text()) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let altText = ((try? img?.attr("alt")) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let finalTitle = !titleText.isEmpty ? titleText : altText
            guard !finalTitle.isEmpty else { continue }

            let scoreRaw = ((try? card.select(".hg-drama-card__score").first()?.text()) ?? "")
                .replacingOccurrences(of: "分", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let score = Double(scoreRaw) ?? 0

            let epRaw = ((try? card.select(".hg-drama-card__episode").first()?.text()) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let epDigits = epRaw.components(separatedBy: CharacterSet.decimalDigits.inverted).joined()
            let epCount = Int(epDigits) ?? 0
            let isFinished = epRaw.contains("全")

            let badgesText = ((try? card.select(".hg-drama-card__badges").first()?.text()) ?? "")
            let isOriginal = badgesText.contains("原创")

            let viewsRaw = ((try? card.select(".hg-drama-card__views").first()?.text()) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let hotCount = parseViewCount(viewsRaw)

            let tagElements = try? card.select(".hg-drama-card__tags a.hg-tag")
            let tags: [String] = tagElements?.compactMap { el in
                let t = (try? el.text())?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                return t.isEmpty || t.contains("黄果") ? nil : t
            } ?? []

            items.append(
                ShortVideoItem(
                    itemId: vid,
                    kind: .video,
                    title: finalTitle,
                    cover: coverURL,
                    description: "",
                    episodeCount: epCount,
                    isFinished: isFinished,
                    isOriginal: isOriginal,
                    hotCount: hotCount,
                    score: score,
                    tags: tags,
                    createdAt: "",
                    durationText: "",
                    cateName: "短剧",
                    rank: nil,
                    author: nil
                )
            )
        }

        let hasNextLink = ((try? doc.select("a[href*='page=\(page + 1)']").isEmpty()) == false)
        let hasMore = !items.isEmpty && (hasNextLink || items.count >= 24)
        return ShortVideoPage(
            items: items,
            page: page,
            totalPages: hasMore ? page + 1 : page,
            totalCount: items.count
        )
    }

    private static func parseViewCount(_ raw: String) -> Int {
        let lower = raw.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !lower.isEmpty else { return 0 }
        let numStr = lower.replacingOccurrences(of: "[^0-9.]", with: "", options: .regularExpression)
        guard let base = Double(numStr) else { return 0 }
        if lower.contains("亿") {
            return Int(base * 100_000_000)
        }
        if lower.contains("w") || lower.contains("万") {
            return Int(base * 10_000)
        }
        return Int(base)
    }

    // MARK: - Utilities

    private static func sortQuery(_ pathWithQuery: String) -> String {
        guard let qIndex = pathWithQuery.firstIndex(of: "?") else { return pathWithQuery }
        let pathname = String(pathWithQuery[..<qIndex])
        let queryPart = String(pathWithQuery[pathWithQuery.index(after: qIndex)...])
        guard !queryPart.isEmpty else { return pathname }
        let pairs = queryPart
            .split(separator: "&", omittingEmptySubsequences: true)
            .map { part -> (String, String) in
                if let eq = part.firstIndex(of: "=") {
                    return (String(part[..<eq]), String(part[part.index(after: eq)...]))
                }
                return (String(part), "")
            }
            .sorted { $0.0 < $1.0 }
        let joined = pairs.map { $0.1.isEmpty ? $0.0 : "\($0.0)=\($0.1)" }.joined(separator: "&")
        return "\(pathname)?\(joined)"
    }

    private func encSeg(_ value: String) -> String {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&+=/?#")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    private static func makeNonce(seq: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: 8)
        var be = UInt32(truncatingIfNeeded: seq).bigEndian
        withUnsafeBytes(of: &be) { bytes.append(contentsOf: $0) }
        return Data(bytes)
    }

    private static func base64URLEncode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func base64URLDecode(_ raw: String) -> Data? {
        var str = raw
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = str.count % 4
        if remainder > 0 {
            str += String(repeating: "=", count: 4 - remainder)
        }
        return Data(base64Encoded: str)
    }

    private static func isTransportFailure(_ error: Error) -> Bool {
        if error is URLError { return true }
        let nsErr = error as NSError
        return nsErr.domain == NSURLErrorDomain
    }

    private static func stringValue(_ raw: Any?) -> String {
        switch raw {
        case let s as String:
            return s.trimmingCharacters(in: .whitespacesAndNewlines)
        case let n as NSNumber:
            return n.stringValue
        default:
            return ""
        }
    }

    private static func intValue(_ raw: Any?) -> Int {
        switch raw {
        case let i as Int:
            return i
        case let d as Double:
            return Int(d)
        case let n as NSNumber:
            return n.intValue
        case let s as String:
            return Int(s.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        default:
            return 0
        }
    }

    private static func doubleValue(_ raw: Any?) -> Double {
        switch raw {
        case let d as Double:
            return d
        case let i as Int:
            return Double(i)
        case let n as NSNumber:
            return n.doubleValue
        case let s as String:
            return Double(s.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        default:
            return 0
        }
    }

    private static func boolValue(_ raw: Any?) -> Bool {
        switch raw {
        case let b as Bool:
            return b
        case let i as Int:
            return i != 0
        case let n as NSNumber:
            return n.boolValue
        case let s as String:
            let lower = s.lowercased()
            return lower == "true" || lower == "1"
        default:
            return false
        }
    }

    private static func formatDuration(_ raw: Any?) -> String {
        let total = intValue(raw)
        guard total > 0 else { return "" }
        let m = total / 60
        let s = total % 60
        return String(format: "%02d:%02d", m, s)
    }
}
