import GRDB
import SwiftUI

struct SettingsView: View {
    @State private var dbSizeText: String = "-"
    @State private var tableCountsText: String = "-"
    @State private var metingBaseURL: String = MetingConfig.baseURLString
    @State private var savedBannerText: String?

    var body: some View {
        List {
            Section {
                NavigationLink {
                    VideoSourceManagerView()
                } label: {
                    settingsRowLabel(
                        title: "影视源管理",
                        systemImage: "film.stack",
                        badgeColor: .blue
                    )
                }
            } header: {
                Text("扩展与片源")
            }

            Section {
                VStack(alignment: .leading, spacing: 8) {
                    settingsRowLabel(
                        title: "Meting API 地址",
                        systemImage: "music.note",
                        badgeColor: .pink
                    )

                    TextField(MetingConfig.defaultBaseURL, text: $metingBaseURL)
                        .font(.subheadline)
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
                        savedBannerText = "已保存：\(metingBaseURL)"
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
                Text("音乐接口")
            }

            Section {
                HStack {
                    settingsRowLabel(
                        title: "本地数据",
                        systemImage: "internaldrive",
                        badgeColor: .gray
                    )
                    Spacer()
                    Text(tableCountsText)
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }

                HStack {
                    settingsRowLabel(
                        title: "占用空间",
                        systemImage: "externaldrive",
                        badgeColor: .teal
                    )
                    Spacer()
                    Text(dbSizeText)
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }

                Button("清理离线章节与图片缓存", role: .destructive) {
                    clearOfflineCaches()
                }
            } header: {
                Text("存储与缓存")
            } footer: {
                Text("仅清理小说缓存正文与网络图片缓存，保留书架目录、片源配置与音乐收藏。")
            }

            Section {
                HStack {
                    Text("版本")
                    Spacer()
                    Text("1.0.0 · iOS 15.0+")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
            } header: {
                Text("关于")
            }
        }
        .listStyle(.insetGrouped)
        .onAppear {
            metingBaseURL = MetingConfig.baseURLString
            refreshDatabaseStatus()
        }
    }

    private func settingsRowLabel(title: String, systemImage: String, badgeColor: Color) -> some View {
        HStack(spacing: 12) {
            Image(systemName: systemImage)
                .font(.subheadline.weight(.medium))
                .foregroundColor(.white)
                .frame(width: 28, height: 28)
                .background(badgeColor, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            Text(title)
                .foregroundColor(.primary)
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
                    return "源 \(sources) · 收藏 \(tracks) · 书架 \(books)"
                }
                await MainActor.run {
                    tableCountsText = summary
                }
            } catch {
                await MainActor.run {
                    tableCountsText = "-"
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
                savedBannerText = "缓存已清理"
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
