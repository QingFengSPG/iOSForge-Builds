import CryptoKit
import Foundation
import GRDB

#if canImport(SwiftSoup)
import SwiftSoup
#endif

// MARK: - Models

struct NovelCustomRule: Codable, Equatable, Sendable {
    var tocSelector: String?
    var contentSelector: String?

    var isEmpty: Bool {
        (tocSelector ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        (contentSelector ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func encodedJSON() -> String? {
        guard !isEmpty, let data = try? JSONEncoder().encode(self) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func decode(from json: String?) -> NovelCustomRule? {
        guard let json, let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(NovelCustomRule.self, from: data)
    }
}

struct ExtractedChapterDTO: Decodable, Sendable {
    let title: String
    let url: String
}

struct JSExtractionResult: Decodable, Sendable {
    let pageURL: String
    let title: String
    let author: String?
    let isContentPage: Bool
    let tocBackURL: String
    let content: String
    let chapters: [ExtractedChapterDTO]
}

enum NovelParserError: LocalizedError {
    case invalidURL
    case extractionFailed(String)
    case emptyChapters

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "无效的网页地址"
        case .extractionFailed(let msg):
            return "页面提取失败: \(msg)"
        case .emptyChapters:
            return "未能从当前页面识别出有效章节目录，可尝试在阅读器中配置域名 CSS 规则"
        }
    }
}

// MARK: - Parser Service

final class NovelParserService: Sendable {
    static let shared = NovelParserService()

    private static let domainRulePrefix = "novel_domain_rule_"

    private static let watermarkPatterns = [
        #"记住本站域名[^\n]*"#,
        #"天才一秒记住[^\n]*"#,
        #"一秒记住[^\n]*"#,
        #"手机版阅读网址[^\n]*"#,
        #"请收藏本站[^\n]*"#,
        #"本章未完[，,]?点击下一页继续阅读[^\n]*"#,
        #"www\.[a-zA-Z0-9-]+\.[a-zA-Z]{2,}"#
    ]

    private init() {}

    // MARK: - Hashing & Domain Rules

    static func sha256Hex(_ string: String) -> String {
        let digest = SHA256.hash(data: Data(string.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    func customRule(for urlString: String, fallbackJSON: String? = nil) -> NovelCustomRule? {
        if let bookRule = NovelCustomRule.decode(from: fallbackJSON), !bookRule.isEmpty {
            return bookRule
        }
        guard let host = URL(string: urlString)?.host?.lowercased(), !host.isEmpty else {
            return nil
        }
        let saved = UserDefaults.standard.string(forKey: Self.domainRulePrefix + host)
        return NovelCustomRule.decode(from: saved)
    }

    func saveCustomRule(_ rule: NovelCustomRule?, forHostOf urlString: String, bookId: String?) async {
        let encoded = rule?.encodedJSON()
        if let host = URL(string: urlString)?.host?.lowercased(), !host.isEmpty {
            let key = Self.domainRulePrefix + host
            if let encoded {
                UserDefaults.standard.set(encoded, forKey: key)
            } else {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }

        if let bookId {
            try? await DatabaseManager.shared.write { db in
                if var book = try NovelBook.fetchOne(db, key: bookId) {
                    book.customRuleJSON = encoded
                    book.updatedAt = Date()
                    try book.save(db)
                }
            }
        }
    }

    // MARK: - Build Book & Chapters from Browser JS Extraction

    func importBookFromExtraction(_ extraction: JSExtractionResult) async throws -> (book: NovelBook, chapters: [NovelChapter], startChapterIndex: Int) {
        let rule = customRule(for: extraction.pageURL)

        var resolvedTocURL = extraction.pageURL
        var resolvedTitle = extraction.title
        var resolvedAuthor = extraction.author
        var rawChapters = extraction.chapters
        var startIndex = 0

        if extraction.isContentPage {
            // 若当前为正文页且发现「目录 / 返回书页」链接，后台静默请求目录页 HTML
            if !extraction.tocBackURL.isEmpty, let tocURL = URL(string: extraction.tocBackURL) {
                resolvedTocURL = tocURL.absoluteString
                if let tocHTML = try? await NetworkClient.shared.getText(url: tocURL, timeout: 12) {
                    let parsedTOC = extractTOC(from: tocHTML, baseURL: tocURL, customRule: rule)
                    if !parsedTOC.chapters.isEmpty {
                        rawChapters = parsedTOC.chapters
                    }
                    if let tocTitle = parsedTOC.title, !tocTitle.isEmpty {
                        resolvedTitle = tocTitle
                    }
                    if resolvedAuthor == nil {
                        resolvedAuthor = parsedTOC.author
                    }
                }
            }

            // 若目录页仍未提取到（例如单章直接阅读兜底），将当前页作为单章入库
            if rawChapters.isEmpty {
                rawChapters = [ExtractedChapterDTO(title: extraction.title, url: extraction.pageURL)]
            } else if let matchedIdx = rawChapters.firstIndex(where: { Self.urlsMatch($0.url, extraction.pageURL) }) {
                startIndex = matchedIdx
            }
        } else if rawChapters.isEmpty {
            throw NovelParserError.emptyChapters
        }

        let bookId = Self.sha256Hex(resolvedTocURL)
        let existingBook = try? await DatabaseManager.shared.read { db in
            try NovelBook.fetchOne(db, key: bookId)
        }

        let finalChapterIndex = extraction.isContentPage
            ? startIndex
            : min(existingBook?.currentChapterIndex ?? 0, max(0, rawChapters.count - 1))

        let book = NovelBook(
            bookId: bookId,
            title: resolvedTitle.isEmpty ? "未命名书籍" : resolvedTitle,
            author: resolvedAuthor,
            tocURL: resolvedTocURL,
            currentChapterIndex: finalChapterIndex,
            scrollOffset: existingBook?.scrollOffset ?? 0,
            customRuleJSON: existingBook?.customRuleJSON ?? rule?.encodedJSON(),
            updatedAt: Date()
        )

        let existingContents: [String: String] = (try? await DatabaseManager.shared.read { db in
            let rows = try NovelChapter
                .filter(NovelChapter.Columns.bookId == bookId)
                .fetchAll(db)
            var map: [String: String] = [:]
            for row in rows {
                if let content = row.content, !content.isEmpty {
                    map[row.sourceURL] = content
                }
            }
            return map
        }) ?? [:]

        var chapterModels: [NovelChapter] = []
        chapterModels.reserveCapacity(rawChapters.count)

        for (idx, dto) in rawChapters.enumerated() {
            var initialContent = existingContents[dto.url]
            if extraction.isContentPage && idx == startIndex && !extraction.content.isEmpty {
                initialContent = extraction.content
            }
            chapterModels.append(
                NovelChapter(
                    chapterId: "\(bookId)_\(idx)",
                    bookId: bookId,
                    index: idx,
                    title: dto.title,
                    sourceURL: dto.url,
                    content: initialContent
                )
            )
        }

        let chaptersToSave = chapterModels
        try await DatabaseManager.shared.write { db in
            try book.save(db)
            try NovelChapter
                .filter(NovelChapter.Columns.bookId == bookId)
                .deleteAll(db)
            for chapter in chaptersToSave {
                try chapter.insert(db)
            }
        }

        return (book, chaptersToSave, finalChapterIndex)
    }

    // MARK: - Native HTML Extraction (SwiftSoup)

    func extractContent(from html: String, customRule: NovelCustomRule?) -> String {
        #if canImport(SwiftSoup)
        guard let doc = try? SwiftSoup.parse(html) else {
            return ""
        }

        if let selector = customRule?.contentSelector?.trimmingCharacters(in: .whitespacesAndNewlines),
           !selector.isEmpty,
           let customElement = try? doc.select(selector).first() {
            let text = cleanParagraphs(from: customElement)
            if text.count > 20 {
                return text
            }
        }

        guard let candidates = try? doc.select("div, article, section") else {
            return ""
        }

        var bestElement: Element?
        var bestScore: Double = 0

        for element in candidates {
            if isNoiseElement(element) { continue }
            let score = computeContentScore(for: element)
            if score > bestScore {
                bestScore = score
                bestElement = element
            }
        }

        guard let winner = bestElement, bestScore >= 60 else {
            return ""
        }
        return cleanParagraphs(from: winner)
        #else
        return fallbackStripHTML(html)
        #endif
    }

    func extractTOC(
        from html: String,
        baseURL: URL,
        customRule: NovelCustomRule?
    ) -> (title: String?, author: String?, chapters: [ExtractedChapterDTO]) {
        #if canImport(SwiftSoup)
        guard let doc = try? SwiftSoup.parse(html, baseURL.absoluteString) else {
            return (nil, nil, [])
        }

        let title = inferTitle(from: doc)
        let author = try? doc.select("meta[name=author], meta[property=og:novel:author]").first()?.attr("content")

        var seenURLs = Set<String>()
        var chapters: [ExtractedChapterDTO] = []

        func appendAnchor(_ anchor: Element) {
            guard let rawTitle = try? anchor.text().trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawTitle.isEmpty,
                  let absHref = try? anchor.absUrl("href"),
                  !absHref.isEmpty,
                  !absHref.hasPrefix("javascript:"),
                  !seenURLs.contains(absHref) else {
                return
            }
            seenURLs.insert(absHref)
            chapters.append(ExtractedChapterDTO(title: rawTitle, url: absHref))
        }

        if let tocSelector = customRule?.tocSelector?.trimmingCharacters(in: .whitespacesAndNewlines),
           !tocSelector.isEmpty,
           let customLinks = try? doc.select(tocSelector) {
            for link in customLinks {
                appendAnchor(link)
            }
            if !chapters.isEmpty {
                return (title, author, chapters)
            }
        }

        guard let containers = try? doc.select("div, ul, dl, section, tbody") else {
            return (title, author, [])
        }

        var bestLinks: [Element] = []
        var bestHits = 0

        for container in containers {
            if isNoiseElement(container) { continue }
            guard let links = try? container.select("a"), links.size() >= 5 else { continue }

            var matched: [Element] = []
            var chapterHits = 0

            for link in links {
                let text = (try? link.text().trimmingCharacters(in: .whitespacesAndNewlines)) ?? ""
                let absHref = (try? link.absUrl("href")) ?? ""
                guard !text.isEmpty, !absHref.isEmpty, !absHref.hasPrefix("javascript:") else { continue }

                if Self.isChapterTitle(text) {
                    chapterHits += 1
                    matched.append(link)
                } else if text.count >= 2 && text.count <= 45 {
                    matched.append(link)
                }
            }

            if chapterHits > bestHits || (chapterHits == bestHits && matched.count > bestLinks.count) {
                bestHits = chapterHits
                bestLinks = matched
            }
        }

        for link in bestLinks {
            appendAnchor(link)
        }
        return (title, author, chapters)
        #else
        return (nil, nil, [])
        #endif
    }

    // MARK: - Private Scoring & Cleanup

    #if canImport(SwiftSoup)
    private func isNoiseElement(_ element: Element) -> Bool {
        let tag = element.tagName().lowercased()
        if ["script", "style", "noscript", "nav", "header", "footer", "aside", "iframe"].contains(tag) {
            return true
        }
        let className = (try? element.className().lowercased()) ?? ""
        let idName = element.id().lowercased()
        let combined = "\(className) \(idName)"
        return combined.range(
            of: #"(comment|sidebar|footer|header|nav|menu|recommend|relat|share|copyright|advert|banner)"#,
            options: .regularExpression
        ) != nil
    }

    private func computeContentScore(for element: Element) -> Double {
        let text = (try? element.text().trimmingCharacters(in: .whitespacesAndNewlines)) ?? ""
        guard text.count >= 40 else { return -9999 }

        var hanziCount = 0
        var punctCount = 0
        let punctSet: Set<Character> = ["，", "。", "！", "？", "“", "”"]

        for scalar in text.unicodeScalars {
            if (0x4E00...0x9FFF).contains(scalar.value) {
                hanziCount += 1
            }
        }
        for ch in text where punctSet.contains(ch) {
            punctCount += 1
        }

        var anchorChars = 0
        if let links = try? element.select("a") {
            for link in links {
                anchorChars += ((try? link.text().trimmingCharacters(in: .whitespacesAndNewlines).count) ?? 0)
            }
        }

        return Double(hanziCount) * 1.0 + Double(punctCount) * 3.0 - Double(anchorChars) * 5.0
    }

    private func cleanParagraphs(from element: Element) -> String {
        guard let outerHTML = try? element.outerHtml(),
              let fragment = try? SwiftSoup.parseBodyFragment(outerHTML),
              let copy = fragment.body() else {
            return ""
        }

        _ = try? copy.select("script, style, noscript, iframe, ins, button, form").remove()
        if let links = try? copy.select("a") {
            for link in links {
                let text = (try? link.text().trimmingCharacters(in: .whitespacesAndNewlines)) ?? ""
                if text.count < 30 || text.range(of: #"(上一章|下一章|目录|书签|报错|催更|推荐)"#, options: .regularExpression) != nil {
                    _ = try? link.remove()
                }
            }
        }

        let rawHTML = (try? copy.html()) ?? ""
        let withNewlines = rawHTML
            .replacingOccurrences(of: #"<br\s*/?>"#, with: "\n", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"</(p|div|li|h[1-6])>"#, with: "\n", options: [.regularExpression, .caseInsensitive])

        let plainText = (try? SwiftSoup.parse(withNewlines).text()) ?? ""
        var cleaned = plainText
        for pattern in Self.watermarkPatterns {
            cleaned = cleaned.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
        }

        // SwiftSoup .text() 会折叠普通换行，因此重新从片段按标签解析段落更稳妥
        if let doc = try? SwiftSoup.parseBodyFragment(withNewlines),
           let body = doc.body() {
            var paragraphs: [String] = []
            let lines = ((try? body.html()) ?? "")
                .replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
                .components(separatedBy: .newlines)

            for line in lines {
                var text = line
                    .replacingOccurrences(of: "&nbsp;", with: " ")
                    .replacingOccurrences(of: "&amp;", with: "&")
                    .replacingOccurrences(of: "&lt;", with: "<")
                    .replacingOccurrences(of: "&gt;", with: ">")
                    .replacingOccurrences(of: "&quot;", with: "\"")

                for pattern in Self.watermarkPatterns {
                    text = text.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
                }

                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    paragraphs.append(trimmed)
                }
            }

            if !paragraphs.isEmpty {
                return paragraphs.joined(separator: "\n\n")
            }
        }

        return cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func inferTitle(from doc: Document) -> String? {
        if let h1 = try? doc.select("h1").first()?.text().trimmingCharacters(in: .whitespacesAndNewlines),
           !h1.isEmpty, h1.count <= 40 {
            return h1
        }
        if let title = try? doc.title().trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            return title.components(separatedBy: CharacterSet(charactersIn: "-_|—")).first?.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return nil
    }
    #endif

    private func fallbackStripHTML(_ html: String) -> String {
        html
            .replacingOccurrences(of: #"<br\s*/?>"#, with: "\n", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"</(p|div)>"#, with: "\n", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func isChapterTitle(_ text: String) -> Bool {
        if text.range(of: #"第[零一二三四五六七八九十百千万0-9]+[章回节卷集话]"#, options: .regularExpression) != nil {
            return true
        }
        return text.range(of: #"^\s*\d{1,5}[.、:：\s]+.{1,40}$"#, options: .regularExpression) != nil
    }

    private static func urlsMatch(_ lhs: String, _ rhs: String) -> Bool {
        func normalize(_ str: String) -> String {
            str.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        }
        return normalize(lhs) == normalize(rhs)
    }
}

// MARK: - Background Preload Queue (Max Concurrency = 2)

actor NovelPreloadManager {
    static let shared = NovelPreloadManager()

    private var inFlightChapterIDs = Set<String>()
    private var preloadTask: Task<Void, Never>?

    private init() {}

    /// 优先读取本地 SQLite 缓存；未缓存时拉取并提取正文写入数据库，随后触发后 3 章并发预加载（并发上限 2）
    func loadChapterContent(
        book: NovelBook,
        chapter: NovelChapter,
        allChapters: [NovelChapter],
        forceRefresh: Bool = false
    ) async throws -> String {
        if !forceRefresh,
           let cached = try? await DatabaseManager.shared.read({ db in
               try NovelChapter.fetchOne(db, key: chapter.chapterId)?.content
           }),
           !cached.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            schedulePreload(book: book, fromIndex: chapter.index, allChapters: allChapters)
            return cached
        }

        let content = try await fetchAndCacheChapter(book: book, chapter: chapter)
        schedulePreload(book: book, fromIndex: chapter.index, allChapters: allChapters)
        return content
    }

    func schedulePreload(book: NovelBook, fromIndex: Int, allChapters: [NovelChapter]) {
        preloadTask?.cancel()

        let nextIndices = (1...3).map { fromIndex + $0 }.filter { allChapters.indices.contains($0) }
        let candidates = nextIndices.map { allChapters[$0] }
        guard !candidates.isEmpty else { return }

        preloadTask = Task { [weak self] in
            guard let self else { return }

            // 筛选尚未缓存正文的章节
            var pending: [NovelChapter] = []
            for ch in candidates {
                if Task.isCancelled { return }
                let hasCache = (try? await DatabaseManager.shared.read { db in
                    let stored = try NovelChapter.fetchOne(db, key: ch.chapterId)?.content
                    return !(stored?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
                }) ?? false
                if !hasCache {
                    pending.append(ch)
                }
            }

            guard !pending.isEmpty else { return }

            // 滑动窗口限流：最大并发数 2
            await withTaskGroup(of: Void.self) { group in
                var iterator = pending.makeIterator()
                for _ in 0..<2 {
                    if let next = iterator.next() {
                        group.addTask {
                            _ = try? await self.fetchAndCacheChapter(book: book, chapter: next)
                        }
                    }
                }

                while await group.next() != nil {
                    if Task.isCancelled {
                        group.cancelAll()
                        return
                    }
                    if let next = iterator.next() {
                        group.addTask {
                            _ = try? await self.fetchAndCacheChapter(book: book, chapter: next)
                        }
                    }
                }
            }
        }
    }

    private func fetchAndCacheChapter(book: NovelBook, chapter: NovelChapter) async throws -> String {
        if inFlightChapterIDs.contains(chapter.chapterId) {
            // 若该章节正在预加载中，短等待后直接读库或重新请求
            try? await Task.sleep(nanoseconds: 350_000_000)
            if let cached = try? await DatabaseManager.shared.read({ db in
                try NovelChapter.fetchOne(db, key: chapter.chapterId)?.content
            }), !cached.isEmpty {
                return cached
            }
        }

        inFlightChapterIDs.insert(chapter.chapterId)
        defer { inFlightChapterIDs.remove(chapter.chapterId) }

        guard let url = URL(string: chapter.sourceURL) else {
            throw NovelParserError.invalidURL
        }

        let html = try await NetworkClient.shared.getText(url: url, timeout: 12)
        let rule = NovelParserService.shared.customRule(for: chapter.sourceURL, fallbackJSON: book.customRuleJSON)
        let extracted = NovelParserService.shared.extractContent(from: html, customRule: rule)
        let finalContent = extracted.isEmpty ? "本章正文提取为空，可点击右上角「规则」配置正文 CSS 选择器后重试。" : extracted

        try await DatabaseManager.shared.write { db in
            if var existing = try NovelChapter.fetchOne(db, key: chapter.chapterId) {
                existing.content = finalContent
                try existing.save(db)
            }
        }

        return finalContent
    }
}
