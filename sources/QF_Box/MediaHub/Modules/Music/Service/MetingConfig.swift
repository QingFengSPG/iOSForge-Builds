import Foundation

enum MetingPlatform: String, CaseIterable, Identifiable, Codable, Sendable {
    case netease
    case tencent

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .netease:
            return "网易云音乐"
        case .tencent:
            return "QQ 音乐"
        }
    }

    var shortName: String {
        switch self {
        case .netease:
            return "网易云"
        case .tencent:
            return "QQ音乐"
        }
    }
}

enum MetingConfig {
    static let defaultBaseURL = "https://api.qijieya.cn/meting/"
    static let baseURLDefaultsKey = "meting_api_base_url"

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

    static func normalizeBaseURL(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if !value.hasPrefix("http://") && !value.hasPrefix("https://") {
            value = "https://" + value
        }
        if !value.hasSuffix("/") {
            value += "/"
        }
        return value
    }

    static func resetToDefault() {
        UserDefaults.standard.removeObject(forKey: baseURLDefaultsKey)
    }
}
