import Foundation
import GRDB

// MARK: - 1. 影视源配置表
struct VideoSourceConfig: Codable, FetchableRecord, PersistableRecord, Identifiable, Equatable, Sendable {
    static let databaseTableName = "video_sources"

    var id: String              // UUID
    var name: String            // 源名称
    var type: String            // "cms_json" | "js_script"
    var content: String         // API URL 或 JS 脚本源码
    var isEnabled: Bool
    var sortOrder: Int

    enum Columns {
        static let id = Column(CodingKeys.id)
        static let name = Column(CodingKeys.name)
        static let type = Column(CodingKeys.type)
        static let content = Column(CodingKeys.content)
        static let isEnabled = Column(CodingKeys.isEnabled)
        static let sortOrder = Column(CodingKeys.sortOrder)
    }
}

// MARK: - 2. 影视收藏与观看历史表
struct VideoRecord: Codable, FetchableRecord, PersistableRecord, Identifiable, Equatable, Sendable {
    static let databaseTableName = "video_records"

    var id: String              // "\(sourceId)_\(vodId)"
    var sourceId: String
    var vodId: String
    var title: String
    var coverURL: String
    var isFavorite: Bool
    var lastEpisodeIndex: Int
    var lastPositionSec: Double
    var introSkipSec: Double
    var updatedAt: Date

    enum Columns {
        static let id = Column(CodingKeys.id)
        static let sourceId = Column(CodingKeys.sourceId)
        static let vodId = Column(CodingKeys.vodId)
        static let title = Column(CodingKeys.title)
        static let coverURL = Column(CodingKeys.coverURL)
        static let isFavorite = Column(CodingKeys.isFavorite)
        static let lastEpisodeIndex = Column(CodingKeys.lastEpisodeIndex)
        static let lastPositionSec = Column(CodingKeys.lastPositionSec)
        static let introSkipSec = Column(CodingKeys.introSkipSec)
        static let updatedAt = Column(CodingKeys.updatedAt)
    }
}

// MARK: - 3. 音乐曲目与本地歌单表
struct MusicTrack: Codable, FetchableRecord, PersistableRecord, Identifiable, Equatable, Sendable {
    static let databaseTableName = "music_tracks"

    var id: String              // "\(server)_\(trackId)"
    var server: String          // "netease" | "tencent"
    var trackId: String
    var name: String
    var artist: String
    var albumPic: String
    var isFavorite: Bool
    var addedAt: Date

    enum Columns {
        static let id = Column(CodingKeys.id)
        static let server = Column(CodingKeys.server)
        static let trackId = Column(CodingKeys.trackId)
        static let name = Column(CodingKeys.name)
        static let artist = Column(CodingKeys.artist)
        static let albumPic = Column(CodingKeys.albumPic)
        static let isFavorite = Column(CodingKeys.isFavorite)
        static let addedAt = Column(CodingKeys.addedAt)
    }
}

struct MusicPlaylist: Codable, FetchableRecord, PersistableRecord, Identifiable, Equatable, Sendable {
    static let databaseTableName = "music_playlists"

    var id: String
    var name: String
    var coverURL: String
    var sourceServer: String?
    var sourcePlaylistId: String?
    var createdAt: Date
    var updatedAt: Date

    enum Columns {
        static let id = Column(CodingKeys.id)
        static let name = Column(CodingKeys.name)
        static let coverURL = Column(CodingKeys.coverURL)
        static let sourceServer = Column(CodingKeys.sourceServer)
        static let sourcePlaylistId = Column(CodingKeys.sourcePlaylistId)
        static let createdAt = Column(CodingKeys.createdAt)
        static let updatedAt = Column(CodingKeys.updatedAt)
    }
}

struct MusicPlaylistTrack: Codable, FetchableRecord, PersistableRecord, Identifiable, Equatable, Sendable {
    static let databaseTableName = "music_playlist_tracks"

    var id: String              // "\(playlistId)_\(trackId)"，防止同一歌单重复加入
    var playlistId: String
    var trackId: String         // "\(server)_\(rawTrackId)"
    var server: String
    var rawTrackId: String
    var name: String
    var artist: String
    var albumPic: String
    var sortOrder: Int
    var addedAt: Date

    func toMusicTrack() -> MusicTrack {
        MusicTrack(
            id: trackId,
            server: server,
            trackId: rawTrackId,
            name: name,
            artist: artist,
            albumPic: albumPic,
            isFavorite: false,
            addedAt: addedAt
        )
    }

    enum Columns {
        static let id = Column(CodingKeys.id)
        static let playlistId = Column(CodingKeys.playlistId)
        static let trackId = Column(CodingKeys.trackId)
        static let server = Column(CodingKeys.server)
        static let rawTrackId = Column(CodingKeys.rawTrackId)
        static let name = Column(CodingKeys.name)
        static let artist = Column(CodingKeys.artist)
        static let albumPic = Column(CodingKeys.albumPic)
        static let sortOrder = Column(CodingKeys.sortOrder)
        static let addedAt = Column(CodingKeys.addedAt)
    }
}

// MARK: - 4. 小说书架表
struct NovelBook: Codable, FetchableRecord, PersistableRecord, Identifiable, Equatable, Sendable {
    static let databaseTableName = "novel_books"

    var bookId: String          // tocURL 的 SHA256
    var title: String
    var author: String?
    var tocURL: String          // 目录页源地址
    var currentChapterIndex: Int
    var scrollOffset: Double
    var customRuleJSON: String? // 可选自定义 CSS 选择器规则
    var updatedAt: Date

    var id: String { bookId }

    enum Columns {
        static let bookId = Column(CodingKeys.bookId)
        static let title = Column(CodingKeys.title)
        static let author = Column(CodingKeys.author)
        static let tocURL = Column(CodingKeys.tocURL)
        static let currentChapterIndex = Column(CodingKeys.currentChapterIndex)
        static let scrollOffset = Column(CodingKeys.scrollOffset)
        static let customRuleJSON = Column(CodingKeys.customRuleJSON)
        static let updatedAt = Column(CodingKeys.updatedAt)
    }
}

// MARK: - 5. 小说章节与正文缓存表
struct NovelChapter: Codable, FetchableRecord, PersistableRecord, Identifiable, Equatable, Sendable {
    static let databaseTableName = "novel_chapters"

    var chapterId: String       // "\(bookId)_\(index)"
    var bookId: String
    var index: Int
    var title: String
    var sourceURL: String
    var content: String?        // 提取清洗后的正文，未缓存时为 nil

    var id: String { chapterId }

    enum Columns {
        static let chapterId = Column(CodingKeys.chapterId)
        static let bookId = Column(CodingKeys.bookId)
        static let index = Column(CodingKeys.index)
        static let title = Column(CodingKeys.title)
        static let sourceURL = Column(CodingKeys.sourceURL)
        static let content = Column(CodingKeys.content)
    }
}
