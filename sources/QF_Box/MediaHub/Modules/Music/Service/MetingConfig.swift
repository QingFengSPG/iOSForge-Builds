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

enum MetingAudioQuality: Int, CaseIterable, Identifiable, Codable, Sendable {
    case standard = 128
    case high = 192
    case veryHigh = 320
    case lossless = 2000

    var id: Int { rawValue }

    var displayName: String {
        switch self {
        case .standard: return "标准 (128k)"
        case .high: return "较高 (192k)"
        case .veryHigh: return "极高 (320k)"
        case .lossless: return "无损 (FLAC)"
        }
    }

    var shortBadge: String {
        switch self {
        case .standard: return "128K"
        case .high: return "192K"
        case .veryHigh: return "HQ"
        case .lossless: return "SQ"
        }
    }
}

enum MetingConfig {
    static let defaultBaseURL = "https://api.qijieya.cn/meting/"
    static let baseURLDefaultsKey = "meting_api_base_url"
    static let audioQualityDefaultsKey = "meting_audio_quality"

    static var audioQuality: MetingAudioQuality {
        get {
            let stored = UserDefaults.standard.integer(forKey: audioQualityDefaultsKey)
            return MetingAudioQuality(rawValue: stored) ?? .veryHigh
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: audioQualityDefaultsKey)
        }
    }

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
