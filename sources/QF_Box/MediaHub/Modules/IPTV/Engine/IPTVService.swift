import Foundation
import SwiftUI
import UIKit

final class IPTVEPGIndex: @unchecked Sendable {
    private let programmesByExactKey: [String: [IPTVProgramme]]
    private let programmesByNormalizedKey: [String: [IPTVProgramme]]
    let loadedAt: Date
    let channelCount: Int

    static let empty = IPTVEPGIndex(byExact: [:], byNormalized: [:], loadedAt: .distantPast, channelCount: 0)

    init(
        byExact: [String: [IPTVProgramme]],
        byNormalized: [String: [IPTVProgramme]],
        loadedAt: Date,
        channelCount: Int
    ) {
        self.programmesByExactKey = byExact
        self.programmesByNormalizedKey = byNormalized
        self.loadedAt = loadedAt
        self.channelCount = channelCount
    }

    func summary(for channel: IPTVChannel, at now: Date = Date()) -> IPTVChannelEPGSummary {
        let keysToCheck = [
            channel.name.trimmingCharacters(in: .whitespacesAndNewlines),
            channel.tvgId.trimmingCharacters(in: .whitespacesAndNewlines),
            channel.tvgName.trimmingCharacters(in: .whitespacesAndNewlines)
        ].filter { !$0.isEmpty }

        var list: [IPTVProgramme]?
        for key in keysToCheck {
            if let exact = programmesByExactKey[key], !exact.isEmpty {
                list = exact
                break
            }
        }

        if list == nil {
            for key in keysToCheck {
                let norm = IPTVConfigStore.normalizeChannelKey(key)
                if !norm.isEmpty, let normMatch = programmesByNormalizedKey[norm], !normMatch.isEmpty {
                    list = normMatch
                    break
                }
            }
        }

        guard let list, !list.isEmpty else {
            return IPTVChannelEPGSummary(current: nil, next: nil, todaySchedule: [])
        }

        let currentIdx = list.firstIndex { $0.start <= now && $0.stop > now }
        let current = currentIdx.map { list[$0] }
        let next: IPTVProgramme?
        if let currentIdx, list.indices.contains(currentIdx + 1) {
            next = list[currentIdx + 1]
        } else {
            next = list.first { $0.start > now }
        }

        let cal = Calendar.current
        let todayList = list.filter { cal.isDate($0.start, inSameDayAs: now) }
        return IPTVChannelEPGSummary(
            current: current,
            next: next,
            todaySchedule: todayList.isEmpty ? list : todayList
        )
    }
}

actor IPTVService {
    static let shared = IPTVService()

    private let session: URLSession
    private var cachedEPG: (url: String, index: IPTVEPGIndex)?

    private init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 35
        self.session = URLSession(configuration: config)
    }

    // MARK: - Playlist Fetch & Parse (M3U / TXT)

    func fetchChannels(for source: IPTVSourceConfig) async throws -> [IPTVChannel] {
        let text: String
        if let raw = source.rawText, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            text = raw
        } else {
            let trimmedURL = source.urlString.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let url = URL(string: trimmedURL) else {
                throw URLError(.badURL)
            }
            var request = URLRequest(url: url, timeoutInterval: 20)
            request.setValue(
                "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148",
                forHTTPHeaderField: "User-Agent"
            )
            let (data, response) = try await session.data(for: request)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                throw NetworkError.httpError(statusCode: http.statusCode, data: data)
            }
            guard let decoded = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .ascii) else {
                throw NetworkError.emptyData
            }
            text = decoded
        }

        return Self.parsePlaylist(text: text)
    }

    static func parsePlaylist(text: String) -> [IPTVChannel] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let lines = trimmed.components(separatedBy: .newlines)
        let isM3U = lines.contains { $0.trimmingCharacters(in: .whitespaces).hasPrefix("#EXTINF") }
            || trimmed.hasPrefix("#EXTM3U")

        var orderedKeys: [String] = []
        var groupedChannels: [String: (name: String, tvgId: String, tvgName: String, group: String, logo: String, lines: [IPTVStreamLine], seenURLs: Set<String>)] = [:]

        func appendStream(name: String, tvgId: String, tvgName: String, group: String, logo: String, streamURL: String) {
            let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanURL = streamURL.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanGroup = sanitizeGroupName(group)
            guard !cleanName.isEmpty,
                  !cleanURL.isEmpty,
                  cleanURL.contains("://"),
                  !isMetadataNoiseGroup(cleanGroup) else {
                return
            }

            let key = "\(cleanGroup)|\(cleanName)"
            if var existing = groupedChannels[key] {
                if existing.seenURLs.insert(cleanURL).inserted {
                    let lineIndex = existing.lines.count + 1
                    existing.lines.append(IPTVStreamLine(title: "线路 \(lineIndex)", url: cleanURL))
                }
                if existing.logo.isEmpty && !logo.isEmpty {
                    existing.logo = logo
                }
                groupedChannels[key] = existing
            } else {
                orderedKeys.append(key)
                let seen: Set<String> = [cleanURL]
                groupedChannels[key] = (
                    name: cleanName,
                    tvgId: tvgId,
                    tvgName: tvgName,
                    group: cleanGroup,
                    logo: logo,
                    lines: [IPTVStreamLine(title: "线路 1", url: cleanURL)],
                    seenURLs: seen
                )
            }
        }

        if isM3U {
            var currentName = ""
            var currentTvgId = ""
            var currentTvgName = ""
            var currentGroup = "默认分组"
            var currentLogo = ""
            var hasPendingExtInf = false

            for rawLine in lines {
                let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !line.isEmpty else { continue }

                if line.hasPrefix("#EXTINF") {
                    hasPendingExtInf = true
                    currentTvgId = extractAttribute("tvg-id", from: line)
                    currentTvgName = extractAttribute("tvg-name", from: line)
                    currentLogo = extractAttribute("tvg-logo", from: line)
                    let groupVal = extractAttribute("group-title", from: line)
                    currentGroup = groupVal.isEmpty ? "默认分组" : groupVal

                    if let commaIndex = line.lastIndex(of: ",") {
                        currentName = String(line[line.index(after: commaIndex)...]).trimmingCharacters(in: .whitespacesAndNewlines)
                    } else {
                        currentName = currentTvgName.isEmpty ? currentTvgId : currentTvgName
                    }
                } else if line.hasPrefix("#") {
                    continue
                } else if hasPendingExtInf {
                    let subURLs = line.components(separatedBy: "#")
                    for subURL in subURLs {
                        appendStream(
                            name: currentName,
                            tvgId: currentTvgId,
                            tvgName: currentTvgName,
                            group: currentGroup,
                            logo: currentLogo,
                            streamURL: subURL
                        )
                    }
                    hasPendingExtInf = false
                }
            }
        } else {
            // TXT 格式：`分类名,#genre#` 与 `频道名,http://...#http://...`
            var currentGroup = "默认分组"
            for rawLine in lines {
                let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !line.isEmpty else { continue }

                if line.contains(",#genre#") {
                    let groupName = line.replacingOccurrences(of: ",#genre#", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
                    if !groupName.isEmpty {
                        currentGroup = groupName
                    }
                    continue
                }

                let parts = line.split(separator: ",", maxSplits: 1, omittingEmptySubsequences: false)
                guard parts.count == 2 else { continue }
                let chName = String(parts[0]).trimmingCharacters(in: .whitespacesAndNewlines)
                let rawURLPart = String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines)
                for subURL in rawURLPart.components(separatedBy: "#") {
                    appendStream(
                        name: chName,
                        tvgId: chName,
                        tvgName: chName,
                        group: currentGroup,
                        logo: "",
                        streamURL: subURL
                    )
                }
            }
        }

        return orderedKeys.compactMap { key in
            guard let item = groupedChannels[key] else { return nil }
            return IPTVChannel(
                name: item.name,
                tvgId: item.tvgId,
                tvgName: item.tvgName,
                group: item.group,
                playlistLogo: item.logo,
                lines: item.lines
            )
        }
    }

    private static func extractAttribute(_ key: String, from extInfLine: String) -> String {
        let escapedKey = NSRegularExpression.escapedPattern(for: key)
        let pattern = "(?:^|\\s)\(escapedKey)=[\"']([^\"']*)[\"']"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: extInfLine, range: NSRange(extInfLine.startIndex..., in: extInfLine)),
              let range = Range(match.range(at: 1), in: extInfLine) else {
            return ""
        }
        return String(extInfLine[range]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func sanitizeGroupName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "其他" : trimmed
    }

    private static func isMetadataNoiseGroup(_ group: String) -> Bool {
        let lower = group.lowercased()
        return lower.contains("更新时间") || lower.contains("公告") || lower.contains("免责")
    }

    // MARK: - XMLTV EPG Fetch & Streaming SAX Parse

    func fetchEPGIfNeeded(epgURLString: String, forceRefresh: Bool = false) async -> IPTVEPGIndex {
        let trimmed = epgURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed) else {
            return .empty
        }

        if !forceRefresh,
           let cached = cachedEPG,
           cached.url == trimmed,
           Date().timeIntervalSince(cached.index.loadedAt) < 1800 {
            return cached.index
        }

        do {
            var request = URLRequest(url: url, timeoutInterval: 25)
            request.setValue(
                "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148",
                forHTTPHeaderField: "User-Agent"
            )
            let (data, response) = try await session.data(for: request)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                return cachedEPG?.index ?? .empty
            }

            let parsed = await Task.detached(priority: .utility) {
                IPTVXMLTVParser.parse(data: data)
            }.value
            cachedEPG = (trimmed, parsed)
            return parsed
        } catch {
            return cachedEPG?.index ?? .empty
        }
    }
}

// MARK: - Streaming XMLTV Parser (Windowed Around Today to Minimize RAM)

private final class IPTVXMLTVParser: NSObject, XMLParserDelegate {
    private let minWindow: Date
    private let maxWindow: Date

    private var byExact: [String: [IPTVProgramme]] = [:]
    private var byNormalized: [String: [IPTVProgramme]] = [:]
    private var channelNames: Set<String> = []

    private var currentElement = ""
    private var currentText = ""

    private var activeChannelAttr = ""
    private var activeStart: Date?
    private var activeStop: Date?
    private var activeTitle = ""

    private let primaryDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMddHHmmss Z"
        return f
    }()

    private let compactDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: 8 * 3600)
        f.dateFormat = "yyyyMMddHHmmss"
        return f
    }()

    init(now: Date = Date()) {
        self.minWindow = now.addingTimeInterval(-6 * 3600)
        self.maxWindow = now.addingTimeInterval(30 * 3600)
        super.init()
    }

    static func parse(data: Data) -> IPTVEPGIndex {
        let parserDelegate = IPTVXMLTVParser()
        let parser = XMLParser(data: data)
        parser.delegate = parserDelegate
        parser.parse()

        for (k, v) in parserDelegate.byExact {
            parserDelegate.byExact[k] = v.sorted { $0.start < $1.start }
        }
        for (k, v) in parserDelegate.byNormalized {
            parserDelegate.byNormalized[k] = v.sorted { $0.start < $1.start }
        }

        return IPTVEPGIndex(
            byExact: parserDelegate.byExact,
            byNormalized: parserDelegate.byNormalized,
            loadedAt: Date(),
            channelCount: parserDelegate.channelNames.count
        )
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

        if currentElement == "channel" {
            if let chId = attributeDict["id"], !chId.isEmpty {
                channelNames.insert(chId)
            }
        } else if currentElement == "programme" {
            activeChannelAttr = (attributeDict["channel"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            activeStart = parseXMLTVDate(attributeDict["start"])
            activeStop = parseXMLTVDate(attributeDict["stop"])
            activeTitle = ""
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        currentText += string
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let tag = elementName.lowercased()
        let trimmed = currentText.trimmingCharacters(in: .whitespacesAndNewlines)

        if tag == "title", !activeChannelAttr.isEmpty {
            activeTitle = trimmed
        } else if tag == "programme" {
            if let start = activeStart,
               let stop = activeStop,
               !activeChannelAttr.isEmpty,
               !activeTitle.isEmpty,
               stop >= minWindow,
               start <= maxWindow {
                let programme = IPTVProgramme(
                    channelKey: activeChannelAttr,
                    start: start,
                    stop: stop,
                    title: activeTitle
                )
                byExact[activeChannelAttr, default: []].append(programme)
                let norm = IPTVConfigStore.normalizeChannelKey(activeChannelAttr)
                if !norm.isEmpty {
                    byNormalized[norm, default: []].append(programme)
                }
            }
            activeChannelAttr = ""
            activeStart = nil
            activeStop = nil
            activeTitle = ""
        }
        currentText = ""
    }

    private func parseXMLTVDate(_ raw: String?) -> Date? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let d = primaryDateFormatter.date(from: trimmed) {
            return d
        }
        let prefix14 = String(trimmed.prefix(14))
        return compactDateFormatter.date(from: prefix14)
    }
}

// MARK: - IPTV Channel Logo Loader with Multi-Candidate Fallback

@MainActor
final class IPTVLogoCache {
    static let shared = IPTVLogoCache()
    private let cache = NSCache<NSString, UIImage>()
    private var failedURLs = Set<String>()

    private init() {
        cache.countLimit = 400
    }

    func cachedImage(for urls: [URL]) -> UIImage? {
        for url in urls {
            if let img = cache.object(forKey: url.absoluteString as NSString) {
                return img
            }
        }
        return nil
    }

    func fetchFirstValid(urls: [URL]) async -> UIImage? {
        for url in urls {
            let key = url.absoluteString
            if let cached = cache.object(forKey: key as NSString) {
                return cached
            }
            if failedURLs.contains(key) {
                continue
            }
            var request = URLRequest(url: url, timeoutInterval: 8)
            request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
            if let (data, response) = try? await URLSession.shared.data(for: request),
               let http = response as? HTTPURLResponse,
               (200...299).contains(http.statusCode),
               let image = UIImage(data: data) {
                cache.setObject(image, forKey: key as NSString)
                return image
            } else {
                failedURLs.insert(key)
            }
        }
        return nil
    }
}

struct IPTVLogoImageView: View {
    let channel: IPTVChannel
    let logoTemplate: String

    @State private var image: UIImage?
    @State private var didAttemptLoad = false

    private var candidateURLs: [URL] {
        IPTVConfigStore.logoCandidateURLs(for: channel, template: logoTemplate)
    }

    private var loadToken: String {
        "\(channel.id)|\(logoTemplate)"
    }

    var body: some View {
        ZStack {
            AppTheme.canvas

            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .padding(4)
            } else {
                VStack(spacing: 1) {
                    Image(systemName: "tv")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundColor(AppTheme.emerald.opacity(0.8))
                }
            }
        }
        .task(id: loadToken) {
            let urls = candidateURLs
            if let hit = IPTVLogoCache.shared.cachedImage(for: urls) {
                image = hit
                return
            }
            image = nil
            didAttemptLoad = false
            let fetched = await IPTVLogoCache.shared.fetchFirstValid(urls: urls)
            if !Task.isCancelled {
                image = fetched
                didAttemptLoad = true
            }
        }
    }
}
