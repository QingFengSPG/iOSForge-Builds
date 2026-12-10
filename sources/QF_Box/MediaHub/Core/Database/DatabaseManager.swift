import Foundation
import GRDB

enum DatabaseError: LocalizedError {
    case notInitialized
    case applicationSupportUnavailable

    var errorDescription: String? {
        switch self {
        case .notInitialized:
            return "数据库尚未初始化"
        case .applicationSupportUnavailable:
            return "无法访问应用本地存储目录"
        }
    }
}

final class DatabaseManager: @unchecked Sendable {
    static let shared = DatabaseManager()

    private let lock = NSLock()
    private var _dbWriter: (any DatabaseWriter)?

    /// 供主应用使用的持久化数据库路径
    private static let databaseFileName = "app_database.sqlite"
    private static let directoryName = "MediaHub"

    private init() {}

    /// 供单元测试或 SwiftUI 预览注入自定义 DatabaseWriter（如内存数据库）
    init(dbWriter: any DatabaseWriter) throws {
        self._dbWriter = dbWriter
        try Self.migrator.migrate(dbWriter)
    }

    /// 创建用于单元测试或 SwiftUI Preview 的内存数据库实例
    static func makeInMemory() throws -> DatabaseManager {
        var config = Configuration()
        config.foreignKeysEnabled = true
        let dbQueue = try DatabaseQueue(configuration: config)
        return try DatabaseManager(dbWriter: dbQueue)
    }

    /// 初始化磁盘数据库并执行 Schema 迁移（幂等，可重复安全调用）
    func setup() throws {
        lock.lock()
        defer { lock.unlock() }

        if _dbWriter != nil {
            return
        }

        if ProcessInfo.processInfo.environment["XCODE_RUNNING_FOR_PREVIEWS"] == "1" {
            var previewConfig = Configuration()
            previewConfig.foreignKeysEnabled = true
            let previewQueue = try DatabaseQueue(configuration: previewConfig)
            try Self.migrator.migrate(previewQueue)
            _dbWriter = previewQueue
            return
        }

        let dbURL = try Self.databaseFileURL()
        var config = Configuration()
        config.foreignKeysEnabled = true
        config.prepareDatabase { db in
            // 启用外键约束及合理的忙等待超时，减少并发读写冲突
            try db.execute(sql: "PRAGMA busy_timeout = 5000")
        }

        let dbPool = try DatabasePool(path: dbURL.path, configuration: config)
        try Self.migrator.migrate(dbPool)
        _dbWriter = dbPool
    }

    /// 获取已初始化的 DatabaseWriter；若尚未显式调用 setup()，会自动尝试初始化
    func writer() throws -> any DatabaseWriter {
        lock.lock()
        if let existing = _dbWriter {
            lock.unlock()
            return existing
        }
        lock.unlock()

        try setup()

        lock.lock()
        defer { lock.unlock() }
        guard let initialized = _dbWriter else {
            throw DatabaseError.notInitialized
        }
        return initialized
    }

    // MARK: - Async Read / Write Helpers (iOS 15+)

    func read<T: Sendable>(_ value: @Sendable @escaping (Database) throws -> T) async throws -> T {
        let dbWriter = try writer()
        return try await dbWriter.read(value)
    }

    func write<T: Sendable>(_ updates: @Sendable @escaping (Database) throws -> T) async throws -> T {
        let dbWriter = try writer()
        return try await dbWriter.write(updates)
    }

    /// 获取数据库文件大小（字节），用于设置页缓存统计与清理展示
    func databaseFileSizeBytes() -> Int64 {
        guard let url = try? Self.databaseFileURL() else { return 0 }
        let walURL = URL(fileURLWithPath: url.path + "-wal")
        let shmURL = URL(fileURLWithPath: url.path + "-shm")
        let fm = FileManager.default
        return [url, walURL, shmURL].reduce(Int64(0)) { partial, fileURL in
            let attrs = try? fm.attributesOfItem(atPath: fileURL.path)
            let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
            return partial + size
        }
    }

    // MARK: - Path Resolution

    private static func databaseFileURL() throws -> URL {
        guard let appSupportURL = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first else {
            throw DatabaseError.applicationSupportUnavailable
        }

        let folderURL = appSupportURL.appendingPathComponent(directoryName, isDirectory: true)
        if !FileManager.default.fileExists(atPath: folderURL.path) {
            try FileManager.default.createDirectory(
                at: folderURL,
                withIntermediateDirectories: true,
                attributes: nil
            )
        }
        return folderURL.appendingPathComponent(databaseFileName, isDirectory: false)
    }

    // MARK: - GRDB Migrations

    private static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()

        #if DEBUG
        // 开发阶段若修改已有迁移结构可按需开启；默认保留增量迁移习惯
        migrator.eraseDatabaseOnSchemaChange = false
        #endif

        migrator.registerMigration("v1_initial_schema") { db in
            // 1. 影视源配置表
            try db.create(table: VideoSourceConfig.databaseTableName) { t in
                t.primaryKey("id", .text).notNull()
                t.column("name", .text).notNull()
                t.column("type", .text).notNull()
                t.column("content", .text).notNull()
                t.column("isEnabled", .boolean).notNull().defaults(to: true)
                t.column("sortOrder", .integer).notNull().defaults(to: 0)
            }
            try db.create(
                index: "idx_video_sources_sort_order",
                on: VideoSourceConfig.databaseTableName,
                columns: ["sortOrder"]
            )

            // 2. 影视收藏与观看历史表
            try db.create(table: VideoRecord.databaseTableName) { t in
                t.primaryKey("id", .text).notNull()
                t.column("sourceId", .text).notNull()
                t.column("vodId", .text).notNull()
                t.column("title", .text).notNull()
                t.column("coverURL", .text).notNull().defaults(to: "")
                t.column("isFavorite", .boolean).notNull().defaults(to: false)
                t.column("lastEpisodeIndex", .integer).notNull().defaults(to: 0)
                t.column("lastPositionSec", .double).notNull().defaults(to: 0)
                t.column("introSkipSec", .double).notNull().defaults(to: 0)
                t.column("updatedAt", .datetime).notNull()
            }
            try db.create(
                index: "idx_video_records_updated_at",
                on: VideoRecord.databaseTableName,
                columns: ["updatedAt"]
            )
            try db.create(
                index: "idx_video_records_favorite",
                on: VideoRecord.databaseTableName,
                columns: ["isFavorite", "updatedAt"]
            )

            // 3. 音乐曲目与本地歌单表
            try db.create(table: MusicTrack.databaseTableName) { t in
                t.primaryKey("id", .text).notNull()
                t.column("server", .text).notNull()
                t.column("trackId", .text).notNull()
                t.column("name", .text).notNull()
                t.column("artist", .text).notNull()
                t.column("albumPic", .text).notNull().defaults(to: "")
                t.column("isFavorite", .boolean).notNull().defaults(to: false)
                t.column("addedAt", .datetime).notNull()
            }
            try db.create(
                index: "idx_music_tracks_added_at",
                on: MusicTrack.databaseTableName,
                columns: ["addedAt"]
            )

            // 4. 小说书架表
            try db.create(table: NovelBook.databaseTableName) { t in
                t.primaryKey("bookId", .text).notNull()
                t.column("title", .text).notNull()
                t.column("author", .text)
                t.column("tocURL", .text).notNull()
                t.column("currentChapterIndex", .integer).notNull().defaults(to: 0)
                t.column("scrollOffset", .double).notNull().defaults(to: 0)
                t.column("customRuleJSON", .text)
                t.column("updatedAt", .datetime).notNull()
            }
            try db.create(
                index: "idx_novel_books_updated_at",
                on: NovelBook.databaseTableName,
                columns: ["updatedAt"]
            )

            // 5. 小说章节与正文缓存表
            try db.create(table: NovelChapter.databaseTableName) { t in
                t.primaryKey("chapterId", .text).notNull()
                t.column("bookId", .text)
                    .notNull()
                    .references(NovelBook.databaseTableName, column: "bookId", onDelete: .cascade)
                t.column("index", .integer).notNull()
                t.column("title", .text).notNull()
                t.column("sourceURL", .text).notNull()
                t.column("content", .text)
            }
            try db.create(
                index: "idx_novel_chapters_book_index",
                on: NovelChapter.databaseTableName,
                columns: ["bookId", "index"]
            )
        }

        migrator.registerMigration("v2_builtin_video_sources") { db in
            let builtInSources: [VideoSourceConfig] = [
                VideoSourceConfig(
                    id: "builtin_maotai_josn",
                    name: "茅台资源 (综合)",
                    type: "cms_json",
                    content: "https://caiji.maotaizy.cc/api.php/provide/vod/at/josn/",
                    isEnabled: true,
                    sortOrder: 0
                ),
                VideoSourceConfig(
                    id: "builtin_maotai_xmlsea",
                    name: "茅台资源 (海洋/飞飞/赞片)",
                    type: "cms_json",
                    content: "https://caiji.maotaizy.cc/api.php/provide/vod/at/xmlsea/",
                    isEnabled: false,
                    sortOrder: 1
                ),
                VideoSourceConfig(
                    id: "builtin_maotai_xml",
                    name: "茅台资源 (苹果CMS XML)",
                    type: "cms_json",
                    content: "https://caiji.maotaizy.cc/api.php/provide/vod/at/xml/",
                    isEnabled: false,
                    sortOrder: 2
                ),
                VideoSourceConfig(
                    id: "builtin_maotai_mtyun_xml",
                    name: "茅台资源 (多米 mtyun)",
                    type: "cms_json",
                    content: "https://caiji.maotaizy.cc/api.php/provide/vod/from/mtyun/at/xml/",
                    isEnabled: false,
                    sortOrder: 3
                )
            ]

            for source in builtInSources {
                if try VideoSourceConfig.fetchOne(db, key: source.id) == nil {
                    try source.insert(db)
                }
            }
        }

        migrator.registerMigration("v3_replace_maotai_with_verified_sources") { db in
            // 删除之前内置的茅台资源（包含 ID 及 URL 匹配）
            try db.execute(
                sql: "DELETE FROM video_sources WHERE id LIKE 'builtin_maotai_%' OR content LIKE '%maotaizy.cc%'"
            )

            let verifiedSources: [VideoSourceConfig] = [
                VideoSourceConfig(
                    id: "builtin_jinying_m3u8",
                    name: "金鹰资源",
                    type: "cms_json",
                    content: "http://jyzyapi.com/provide/vod/from/jinyingm3u8",
                    isEnabled: true,
                    sortOrder: 0
                ),
                VideoSourceConfig(
                    id: "builtin_shandian_m3u8",
                    name: "闪电资源",
                    type: "cms_json",
                    content: "http://sdzyapi.com/api.php/provide/vod/from/sdm3u8",
                    isEnabled: true,
                    sortOrder: 1
                ),
                VideoSourceConfig(
                    id: "builtin_hongniu_m3u8",
                    name: "红牛资源 (备用)",
                    type: "cms_json",
                    content: "https://hongniuzy2.com/api.php/provide/vod/from/hnm3u8",
                    isEnabled: false,
                    sortOrder: 2
                )
            ]

            for source in verifiedSources {
                if try VideoSourceConfig.fetchOne(db, key: source.id) == nil {
                    try source.insert(db)
                }
            }
        }

        migrator.registerMigration("v4_upgrade_builtin_sources_https_and_enable_backup") { db in
            // 升级内置片源至 HTTPS，降低明文 HTTP 在移动端被运营商网页劫持的概率
            try db.execute(
                sql: "UPDATE video_sources SET content = ? WHERE id = ? AND content = ?",
                arguments: [
                    "https://jyzyapi.com/provide/vod/from/jinyingm3u8",
                    "builtin_jinying_m3u8",
                    "http://jyzyapi.com/provide/vod/from/jinyingm3u8"
                ]
            )
            try db.execute(
                sql: "UPDATE video_sources SET content = ? WHERE id = ? AND content = ?",
                arguments: [
                    "https://sdzyapi.com/api.php/provide/vod/from/sdm3u8",
                    "builtin_shandian_m3u8",
                    "http://sdzyapi.com/api.php/provide/vod/from/sdm3u8"
                ]
            )
            // 启用红牛资源作为 HTTPS 备用直连源，便于多源并发搜索与首屏容灾
            try db.execute(
                sql: "UPDATE video_sources SET isEnabled = 1, name = ? WHERE id = ?",
                arguments: ["红牛资源", "builtin_hongniu_m3u8"]
            )
        }

        migrator.registerMigration("v5_music_playlists") { db in
            try db.create(table: MusicPlaylist.databaseTableName) { t in
                t.primaryKey("id", .text).notNull()
                t.column("name", .text).notNull()
                t.column("coverURL", .text).notNull().defaults(to: "")
                t.column("sourceServer", .text)
                t.column("sourcePlaylistId", .text)
                t.column("createdAt", .datetime).notNull()
                t.column("updatedAt", .datetime).notNull()
            }
            try db.create(
                index: "idx_music_playlists_updated_at",
                on: MusicPlaylist.databaseTableName,
                columns: ["updatedAt"]
            )

            try db.create(table: MusicPlaylistTrack.databaseTableName) { t in
                t.primaryKey("id", .text).notNull()
                t.column("playlistId", .text)
                    .notNull()
                    .references(MusicPlaylist.databaseTableName, column: "id", onDelete: .cascade)
                t.column("trackId", .text).notNull()
                t.column("server", .text).notNull()
                t.column("rawTrackId", .text).notNull()
                t.column("name", .text).notNull()
                t.column("artist", .text).notNull()
                t.column("albumPic", .text).notNull().defaults(to: "")
                t.column("sortOrder", .integer).notNull().defaults(to: 0)
                t.column("addedAt", .datetime).notNull()
            }
            try db.create(
                index: "idx_music_playlist_tracks_playlist",
                on: MusicPlaylistTrack.databaseTableName,
                columns: ["playlistId", "sortOrder"]
            )
        }

        migrator.registerMigration("v6_builtin_verified_enabled_sources") { db in
            // 仅内置页面当前启用的常规影视源（已排除禁用源、403 异常镜像与重复 HTTP 域名）
            let candidates: [(id: String, name: String, url: String)] = [
                ("builtin_iqiyi_vod", "爱奇艺资源", "https://iqiyizyapi.com/api.php/provide/vod"),
                ("builtin_360_vod", "360资源", "https://360zyzz.com/api.php/provide/vod"),
                ("builtin_ikun_vod", "iKun资源", "https://ikunzyapi.com/api.php/provide/vod"),
                ("builtin_ukoo_vod", "U酷资源", "https://api.ukuapi88.com/api.php/provide/vod"),
                ("builtin_yzzy_vod", "优质资源", "https://api.yzzy-api.com/inc/apijson.php"),
                ("builtin_guangsu_vod", "光速资源", "https://api.guangsuapi.com/api.php/provide/vod"),
                ("builtin_ruyi_vod", "如意资源", "https://cj.rycjapi.com/api.php/provide/vod"),
                ("builtin_kuaiche_vod", "快车资源", "https://caiji.kuaichezy.org/api.php/provide/vod"),
                ("builtin_xinlang_vod", "新浪资源", "https://api.xinlangapi.com/xinlangapi.php/provide/vod"),
                ("builtin_wujin_vod", "无尽资源", "https://api.wujinapi.com/api.php/provide/vod"),
                ("builtin_baofeng_vod", "暴风资源", "https://bfzyapi.com/api.php/provide/vod"),
                ("builtin_jisu_vod", "极速资源", "https://jszyapi.com/api.php/provide/vod"),
                ("builtin_maoyan_vod", "猫眼资源", "https://api.maoyanapi.top/api.php/provide/vod"),
                ("builtin_dytt_vod", "天堂资源", "https://caiji.dyttzyapi.com/api.php/provide/vod"),
                ("builtin_suoni_vod", "索尼资源", "https://suoniapi.com/api.php/provide/vod"),
                ("builtin_huya_vod", "虎牙资源", "https://www.huyaapi.com/api.php/provide/vod"),
                ("builtin_haohua_vod", "豪华资源", "https://hhzyapi.com/api.php/provide/vod"),
                ("builtin_subo_vod", "速播资源", "https://subocaiji.com/api.php/provide/vod"),
                ("builtin_liangzi_vod", "量子资源", "https://cj.lziapi.com/api.php/provide/vod"),
                ("builtin_feifan_vod", "非凡资源", "https://api.ffzyapi.com/api.php/provide/vod"),
                ("builtin_modu_vod", "魔都资源", "https://caiji.moduapi.cc/api.php/provide/vod"),
                ("builtin_yaya_vod", "鸭鸭资源", "https://cj.yayazy.net/api.php/provide/vod"),
                ("builtin_baiduyun_vod", "百度云资源", "https://api.apibdzy.com/api.php/provide/vod"),
                ("builtin_aidan_vod", "艾旦资源", "https://lovedan.net/api.php/provide/vod"),
                ("builtin_tianya_vod", "天涯资源", "https://tyyszyapi.com/api.php/provide/vod"),
                ("builtin_niuniu_vod", "牛牛资源", "https://api.niuniuzy.me/api.php/provide/vod")
            ]

            let existing = try VideoSourceConfig.fetchAll(db)
            var existingNormalizedURLs = Set(existing.map {
                $0.content
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                    .lowercased()
            })
            var nextOrder = (existing.map(\.sortOrder).max() ?? -1) + 1

            for item in candidates {
                let normalized = item.url
                    .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                    .lowercased()
                guard try VideoSourceConfig.fetchOne(db, key: item.id) == nil,
                      !existingNormalizedURLs.contains(normalized) else {
                    continue
                }

                let config = VideoSourceConfig(
                    id: item.id,
                    name: item.name,
                    type: "cms_json",
                    content: item.url,
                    isEnabled: true,
                    sortOrder: nextOrder
                )
                try config.insert(db)
                existingNormalizedURLs.insert(normalized)
                nextOrder += 1
            }
        }

        return migrator
    }
}
