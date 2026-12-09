import GRDB
import SwiftUI

struct SettingsView: View {
    @State private var dbSizeText: String = "计算中..."
    @State private var tableCountsText: String = "-"
    @State private var metingBaseURL: String = MetingConfig.baseURLString
    @State private var savedBannerText: String?

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Meting API 地址")
                        .font(.subheadline)
                        .foregroundColor(.secondary)

                    TextField(MetingConfig.defaultBaseURL, text: $metingBaseURL)
                        .keyboardType(.URL)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                        .textFieldStyle(.roundedBorder)
                }
                .padding(.vertical, 4)

                HStack {
                    Button("保存配置") {
                        MetingConfig.baseURLString = metingBaseURL
                        metingBaseURL = MetingConfig.baseURLString
                        savedBannerText = "已更新为 \(metingBaseURL)"
                    }

                    Spacer()

                    Button("恢复默认") {
                        MetingConfig.resetToDefault()
                        metingBaseURL = MetingConfig.baseURLString
                        savedBannerText = "已恢复默认地址"
                    }
                    .foregroundColor(.secondary)
                }

                if let savedBannerText {
                    Text(savedBannerText)
                        .font(.caption)
                        .foregroundColor(.accentColor)
                }
            } header: {
                Text("音乐服务 (Meting)")
            } footer: {
                Text("默认对接 \(MetingConfig.defaultBaseURL)。修改后将立即作用于后续搜索、歌单解析与音频流播放。")
            }

            Section {
                NavigationLink {
                    VideoSourceManagerView()
                } label: {
                    Label("影视源管理", systemImage: "film.stack")
                }
            } header: {
                Text("片源与扩展")
            }

            Section {
                HStack {
                    Text("数据库路径")
                    Spacer()
                    Text("app_database.sqlite")
                        .foregroundColor(.secondary)
                }
                HStack {
                    Text("本地占用空间")
                    Spacer()
                    Text(dbSizeText)
                        .foregroundColor(.secondary)
                }
                HStack {
                    Text("数据表状态")
                    Spacer()
                    Text(tableCountsText)
                        .foregroundColor(.secondary)
                }
                Button("清理离线章节与网络缓存", role: .destructive) {
                    clearOfflineCaches()
                }
            } header: {
                Text("本地存储 (GRDB)")
            } footer: {
                Text("仅清理已缓存的小说正文与网络图片缓存，不会删除书架目录、影视源及音乐收藏。")
            }

            Section {
                HStack {
                    Text("最低兼容版本")
                    Spacer()
                    Text("iOS 15.0+")
                        .foregroundColor(.secondary)
                }
            } header: {
                Text("系统信息")
            }
        }
        .listStyle(.insetGrouped)
        .onAppear {
            metingBaseURL = MetingConfig.baseURLString
            refreshDatabaseStatus()
        }
    }

    private func refreshDatabaseStatus() {
        let bytes = DatabaseManager.shared.databaseFileSizeBytes()
        dbSizeText = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)

        Task {
            do {
                let summary = try await DatabaseManager.shared.read { db in
                    let sources = try VideoSourceConfig.fetchCount(db)
                    let tracks = try MusicTrack.filter(MusicTrack.Columns.isFavorite == true).fetchCount(db)
                    let books = try NovelBook.fetchCount(db)
                    return "源 \(sources) · 收藏曲目 \(tracks) · 书架 \(books)"
                }
                await MainActor.run {
                    tableCountsText = summary
                }
            } catch {
                await MainActor.run {
                    tableCountsText = "未就绪"
                }
            }
        }
    }

    private func clearOfflineCaches() {
        URLCache.shared.removeAllCachedResponses()
        Task {
            try? await DatabaseManager.shared.write { db in
                try db.execute(sql: "UPDATE novel_chapters SET content = NULL")
            }
            await MainActor.run {
                savedBannerText = "已清理小说章节缓存与网络缓存"
                refreshDatabaseStatus()
            }
        }
    }
}

#if DEBUG
struct SettingsView_Previews: PreviewProvider {
    static var previews: some View {
        SettingsView()
    }
}
#endif
