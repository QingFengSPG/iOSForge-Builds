import Foundation

struct VideoCategory: Identifiable, Hashable, Codable, Sendable {
    let id: String
    let name: String
}

struct VideoSummary: Identifiable, Hashable, Codable, Sendable {
    var id: String { "\(sourceId)_\(vodId)" }
    let sourceId: String
    let sourceName: String
    let vodId: String
    let title: String
    let cover: String
    let remarks: String
}

struct VideoEpisode: Identifiable, Hashable, Codable, Sendable {
    var id: String { "\(index)_\(title)_\(url)" }
    let index: Int
    let title: String
    let url: String
}

struct VideoPlaySource: Identifiable, Hashable, Codable, Sendable {
    var id: String { name }
    let name: String
    let episodes: [VideoEpisode]
}

struct VideoDetail: Identifiable, Hashable, Codable, Sendable {
    var id: String { "\(sourceId)_\(vodId)" }
    let sourceId: String
    let sourceName: String
    let vodId: String
    let title: String
    let cover: String
    let desc: String
    let playSources: [VideoPlaySource]
}

struct VideoSearchChunk: Sendable {
    let sourceId: String
    let sourceName: String
    let items: [VideoSummary]
    let errorDescription: String?
}
