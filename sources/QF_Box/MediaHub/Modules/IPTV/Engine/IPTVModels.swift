import Foundation

struct IPTVSourceConfig: Identifiable, Codable, Hashable, Sendable {
    let id: String
    var name: String
    var urlString: String
    var rawText: String?
    var isBuiltin: Bool

    var hasInlineContent: Bool {
        !(rawText?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
    }
}

struct IPTVStreamLine: Identifiable, Hashable, Sendable {
    var id: String { url }
    let title: String
    let url: String
}

struct IPTVChannel: Identifiable, Hashable, Sendable {
    var id: String { "\(group)|\(name)" }
    let name: String
    let tvgId: String
    let tvgName: String
    let group: String
    let playlistLogo: String
    let lines: [IPTVStreamLine]
}

struct IPTVProgramme: Identifiable, Hashable, Sendable {
    var id: String { "\(channelKey)_\(Int(start.timeIntervalSince1970))_\(title)" }
    let channelKey: String
    let start: Date
    let stop: Date
    let title: String

    var timeRangeText: String {
        let f = IPTVDateFormatterCache.hhmm
        return "\(f.string(from: start)) - \(f.string(from: stop))"
    }

    func progress(at date: Date = Date()) -> Double {
        let total = stop.timeIntervalSince(start)
        guard total > 0 else { return 0 }
        let elapsed = date.timeIntervalSince(start)
        return min(1.0, max(0.0, elapsed / total))
    }
}

struct IPTVChannelEPGSummary: Sendable {
    let current: IPTVProgramme?
    let next: IPTVProgramme?
    let todaySchedule: [IPTVProgramme]
}

enum IPTVDateFormatterCache {
    static let hhmm: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm"
        return formatter
    }()
}

enum IPTVConfigStore {
    static let defaultEPGURL = "https://epg.v1.mk/fy.xml"
    static let defaultLogoTemplate = "https://epg.v1.mk/logo/节目名.png"

    private static let epgKey = "qf_iptv_epg_url"
    private static let logoTemplateKey = "qf_iptv_logo_template"
    private static let customSourcesKey = "qf_iptv_custom_sources"
    private static let selectedSourceIdKey = "qf_iptv_selected_source_id"
    private static let favoritesKey = "qf_iptv_favorite_channels"

    static let builtInSources: [IPTVSourceConfig] = [
        IPTVSourceConfig(
            id: "builtin_guovin_cn",
            name: "央视卫视精选 (公开)",
            urlString: "https://raw.githubusercontent.com/Guovin/iptv-api/gd/output/result.m3u",
            rawText: nil,
            isBuiltin: true
        ),
        IPTVSourceConfig(
            id: "builtin_iptvorg_cn",
            name: "IPTV-Org 中国频道",
            urlString: "https://iptv-org.github.io/iptv/countries/cn.m3u",
            rawText: nil,
            isBuiltin: true
        )
    ]

    static var epgURLString: String {
        get {
            let stored = UserDefaults.standard.string(forKey: epgKey)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return stored.isEmpty ? defaultEPGURL : stored
        }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed == defaultEPGURL {
                UserDefaults.standard.removeObject(forKey: epgKey)
            } else {
                UserDefaults.standard.set(trimmed, forKey: epgKey)
            }
        }
    }

    static var logoTemplateString: String {
        get {
            let stored = UserDefaults.standard.string(forKey: logoTemplateKey)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return stored.isEmpty ? defaultLogoTemplate : stored
        }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed == defaultLogoTemplate {
                UserDefaults.standard.removeObject(forKey: logoTemplateKey)
            } else {
                UserDefaults.standard.set(trimmed, forKey: logoTemplateKey)
            }
        }
    }

    static func loadCustomSources() -> [IPTVSourceConfig] {
        guard let data = UserDefaults.standard.data(forKey: customSourcesKey),
              let decoded = try? JSONDecoder().decode([IPTVSourceConfig].self, from: data) else {
            return []
        }
        return decoded
    }

    static func saveCustomSources(_ sources: [IPTVSourceConfig]) {
        if sources.isEmpty {
            UserDefaults.standard.removeObject(forKey: customSourcesKey)
        } else if let encoded = try? JSONEncoder().encode(sources) {
            UserDefaults.standard.set(encoded, forKey: customSourcesKey)
        }
    }

    static func allSources() -> [IPTVSourceConfig] {
        builtInSources + loadCustomSources()
    }

    static var selectedSourceId: String {
        get {
            UserDefaults.standard.string(forKey: selectedSourceIdKey) ?? builtInSources[0].id
        }
        set {
            UserDefaults.standard.set(newValue, forKey: selectedSourceIdKey)
        }
    }

    static func loadFavorites() -> Set<String> {
        let array = UserDefaults.standard.stringArray(forKey: favoritesKey) ?? []
        return Set(array)
    }

    static func saveFavorites(_ favorites: Set<String>) {
        UserDefaults.standard.set(Array(favorites), forKey: favoritesKey)
    }

    /// 按台标模板（如 `https://epg.v1.mk/logo/节目名.png`）将 `节目名` / `{name}` 替换为实际频道名，并提供归一化与 M3U 自带台标兜底链
    static func logoCandidateURLs(
        for channel: IPTVChannel,
        template: String = IPTVConfigStore.logoTemplateString
    ) -> [URL] {
        var candidates: [URL] = []
        var seen = Set<String>()

        func appendCandidate(_ rawURLString: String) {
            let trimmed = rawURLString.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  let url = URL(string: trimmed),
                  seen.insert(url.absoluteString).inserted else {
                return
            }
            candidates.append(url)
        }

        let effectiveTemplate = template.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? defaultLogoTemplate
            : template.trimmingCharacters(in: .whitespacesAndNewlines)

        var namesToTry: [String] = []
        let primary = cleanProgramNameForLogo(channel.name)
        if !primary.isEmpty { namesToTry.append(primary) }

        let rawTrimmed = channel.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !rawTrimmed.isEmpty && !namesToTry.contains(rawTrimmed) {
            namesToTry.append(rawTrimmed)
        }

        let cleanedTvgName = cleanProgramNameForLogo(channel.tvgName)
        if !cleanedTvgName.isEmpty && !namesToTry.contains(cleanedTvgName) {
            namesToTry.append(cleanedTvgName)
        }

        // 处理诸如 CCTV-1 -> CCTV1
        let hyphenFree = primary.replacingOccurrences(of: "-", with: "")
        if !hyphenFree.isEmpty && !namesToTry.contains(hyphenFree) {
            namesToTry.append(hyphenFree)
        }

        for candidateName in namesToTry {
            if let encoded = candidateName.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) {
                let built: String
                if effectiveTemplate.contains("节目名") {
                    built = effectiveTemplate.replacingOccurrences(of: "节目名", with: encoded)
                } else if effectiveTemplate.contains("{name}") {
                    built = effectiveTemplate.replacingOccurrences(of: "{name}", with: encoded)
                } else {
                    let base = effectiveTemplate.hasSuffix("/") ? effectiveTemplate : "\(effectiveTemplate)/"
                    built = "\(base)\(encoded).png"
                }
                appendCandidate(built)
            }
        }

        if !channel.playlistLogo.isEmpty {
            appendCandidate(channel.playlistLogo)
        }

        return candidates
    }

    static func cleanProgramNameForLogo(_ rawName: String) -> String {
        var name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        // 去除 iptv-org 等常见的后缀标注，如 "Anhui TV (1080p) [Not 24/7]"
        name = name.replacingOccurrences(
            of: #"\s*(\[[^\]]+\]|\([^)]+\))"#,
            with: "",
            options: .regularExpression
        )
        for suffix in [" 超清", " 高清", " 标清", " HD", " FHD", " 4K"] {
            if name.uppercased().hasSuffix(suffix.uppercased()) {
                name = String(name.dropLast(suffix.count))
            }
        }
        return name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func normalizeChannelKey(_ raw: String) -> String {
        let cleaned = cleanProgramNameForLogo(raw)
        return cleaned
            .replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: "_", with: "")
            .replacingOccurrences(of: " ", with: "")
            .lowercased()
    }
}
