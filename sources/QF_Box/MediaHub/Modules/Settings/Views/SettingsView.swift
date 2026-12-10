import GRDB
import SwiftUI

struct SettingsView: View {
    @State private var dbSizeText: String = "0 KB"
    @State private var sourceCount: Int = 0
    @State private var trackCount: Int = 0
    @State private var bookCount: Int = 0
    @State private var latestRecord: VideoRecord?
    @State private var totalRecordsCount: Int = 0
    @State private var sources: [VideoSourceConfig] = []

    @State private var appearanceMode: AppAppearanceMode = AppearanceManager.currentMode
    @State private var showingAppearanceDialog: Bool = false
    @State private var showingMetingSheet: Bool = false
    @State private var showingClearCacheAlert: Bool = false
    @State private var toastMessage: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                // 居中极简页面标题（匹配参考图 2）
                Text("我的")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundColor(.primary)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 10)
                    .padding(.bottom, 2)

                // Hero 概览卡
                heroSummaryCard

                // 观看记录卡
                watchHistorySection

                // 通用设置卡
                generalSettingsSection

                if let toastMessage {
                    Text(toastMessage)
                        .font(.caption.weight(.medium))
                        .foregroundColor(AppTheme.emerald)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 2)
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 28)
        }
        .background(AppTheme.canvas.ignoresSafeArea())
        .confirmationDialog("选择外观模式", isPresented: $showingAppearanceDialog, titleVisibility: .visible) {
            ForEach(AppAppearanceMode.allCases) { mode in
                Button(mode.displayName) {
                    appearanceMode = mode
                    AppearanceManager.currentMode = mode
                }
            }
            Button("取消", role: .cancel) {}
        }
        .sheet(isPresented: $showingMetingSheet) {
            MetingAPIConfigSheet { updatedURL in
                toastMessage = "已更新 Meting 地址：\(updatedURL)"
            }
        }
        .alert("清理离线缓存", isPresented: $showingClearCacheAlert) {
            Button("取消", role: .cancel) {}
            Button("确认清理", role: .destructive) {
                clearOfflineCaches()
            }
        } message: {
            Text("将清理已缓存的小说章节正文与图片网络缓存，不会影响书架目录、片源配置和音乐收藏。")
        }
        .onAppear {
            appearanceMode = AppearanceManager.currentMode
            refreshAllStatus()
        }
    }

    // MARK: - Hero Card

    private var heroSummaryCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image("AppLogo")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 28, height: 28)
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .stroke(AppTheme.hairline, lineWidth: 0.6)
                    )
                Text("QF盒子 · 个人媒体终端")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundColor(.primary)
            }

            Text("影视源 \(sourceCount) 个 · 收藏曲目 \(trackCount) 首 · 书架 \(bookCount) 本")
                .font(.system(size: 13))
                .foregroundColor(.secondary)

            HStack {
                Spacer()
                NavigationLink {
                    VideoSourceManagerView()
                } label: {
                    HStack(spacing: 4) {
                        Text("管理片源")
                        Image(systemName: "chevron.right")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundColor(AppTheme.primaryPillText)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 9)
                    .background(AppTheme.primaryPillFill, in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(18)
        .background(AppTheme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(AppTheme.hairline, lineWidth: 0.8)
        )
    }

    // MARK: - Watch History Card

    private var watchHistorySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("观看记录")
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(.secondary)
                .padding(.leading, 4)

            VStack(spacing: 0) {
                if let record = latestRecord {
                    let matchedSource = sources.first(where: { $0.id == record.sourceId })
                    let summary = VideoSummary(
                        sourceId: record.sourceId,
                        sourceName: matchedSource?.name ?? "已移除片源",
                        vodId: record.vodId,
                        title: record.title,
                        cover: record.coverURL,
                        remarks: ""
                    )

                    Group {
                        if let matchedSource {
                            NavigationLink {
                                VideoDetailView(summary: summary, source: matchedSource)
                            } label: {
                                latestRecordRow(record)
                            }
                            .buttonStyle(.plain)
                        } else {
                            latestRecordRow(record)
                        }
                    }

                    Divider()
                        .padding(.horizontal, 16)

                    NavigationLink {
                        VideoHistoryView(sources: sources)
                    } label: {
                        HStack(spacing: 4) {
                            Text("更多（共 \(totalRecordsCount) 条）")
                            Image(systemName: "chevron.right")
                                .font(.caption2.weight(.semibold))
                        }
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundColor(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                    }
                    .buttonStyle(.plain)
                } else {
                    NavigationLink {
                        VideoHistoryView(sources: sources)
                    } label: {
                        HStack {
                            Text("暂无观看记录")
                                .font(.subheadline)
                                .foregroundColor(.secondary)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        .padding(16)
                    }
                    .buttonStyle(.plain)
                }
            }
            .background(AppTheme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(AppTheme.hairline, lineWidth: 0.8)
            )
        }
    }

    private func latestRecordRow(_ record: VideoRecord) -> some View {
        HStack(spacing: 12) {
            Group {
                if let url = URL(string: record.coverURL), !record.coverURL.isEmpty {
                    AsyncImage(url: url) { phase in
                        if case .success(let image) = phase {
                            image.resizable().scaledToFill()
                        } else {
                            recordThumbPlaceholder
                        }
                    }
                } else {
                    recordThumbPlaceholder
                }
            }
            .frame(width: 44, height: 60)
            .background(AppTheme.canvas)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

            VStack(alignment: .leading, spacing: 4) {
                Text(record.title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.primary)
                    .lineLimit(1)

                Text("看到第 \(record.lastEpisodeIndex + 1) 集 · \(formatShortTime(record.lastPositionSec))")
                    .font(.system(size: 12.5))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            Image(systemName: "play.circle")
                .font(.system(size: 24, weight: .regular))
                .foregroundColor(AppTheme.emerald)
        }
        .padding(16)
    }

    private var recordThumbPlaceholder: some View {
        Image(systemName: "film")
            .font(.caption)
            .foregroundColor(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - General Settings Card

    private var generalSettingsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("通用")
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(.secondary)
                .padding(.leading, 4)

            VStack(spacing: 0) {
                Button {
                    showingAppearanceDialog = true
                } label: {
                    generalRow(
                        icon: "circle.lefthalf.filled",
                        title: "外观模式",
                        subtitle: appearanceMode.displayName,
                        showChevron: true
                    )
                }
                .buttonStyle(.plain)

                rowDivider

                Button {
                    showingMetingSheet = true
                } label: {
                    generalRow(
                        icon: "music.note",
                        title: "音乐接口 (Meting)",
                        subtitle: MetingConfig.baseURLString,
                        showChevron: true
                    )
                }
                .buttonStyle(.plain)

                rowDivider

                NavigationLink {
                    VideoSourceManagerView()
                } label: {
                    generalRow(
                        icon: "film.stack",
                        title: "片源与扩展管理",
                        subtitle: "苹果 CMS JSON / JavaScript 扩展脚本",
                        showChevron: true
                    )
                }
                .buttonStyle(.plain)

                rowDivider

                Button {
                    showingClearCacheAlert = true
                } label: {
                    generalRow(
                        icon: "trash",
                        title: "清理离线缓存",
                        subtitle: "本地数据库占用 \(dbSizeText)",
                        showChevron: true
                    )
                }
                .buttonStyle(.plain)

                rowDivider

                NavigationLink {
                    FeedbackView()
                } label: {
                    generalRow(
                        icon: "bubble.left.and.exclamationmark.bubble.right",
                        title: "反馈",
                        subtitle: "问题反馈与功能建议",
                        showChevron: true
                    )
                }
                .buttonStyle(.plain)

                rowDivider

                generalRow(
                    icon: "info.circle",
                    title: "QF盒子",
                    subtitle: "影视 · 音乐 · 小说 · 个人终端 v1.0.0",
                    showChevron: false
                )
            }
            .background(AppTheme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(AppTheme.hairline, lineWidth: 0.8)
            )
        }
    }

    private var rowDivider: some View {
        Divider()
            .padding(.leading, 56)
            .padding(.trailing, 16)
    }

    private func generalRow(
        icon: String,
        title: String,
        subtitle: String,
        showChevron: Bool
    ) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 19, weight: .regular))
                .foregroundColor(.secondary)
                .frame(width: 26)

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 15.5, weight: .medium))
                    .foregroundColor(.primary)
                Text(subtitle)
                    .font(.system(size: 12.5))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            if showChevron {
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(.secondary.opacity(0.65))
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .contentShape(Rectangle())
    }

    // MARK: - Helpers

    private func formatShortTime(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    private func refreshAllStatus() {
        let bytes = DatabaseManager.shared.databaseFileSizeBytes()
        dbSizeText = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)

        Task {
            do {
                let snapshot = try await DatabaseManager.shared.read { db in
                    let srcList = try VideoSourceConfig
                        .order(VideoSourceConfig.Columns.sortOrder.asc)
                        .fetchAll(db)
                    let tracks = try MusicTrack
                        .filter(MusicTrack.Columns.isFavorite == true)
                        .fetchCount(db)
                    let books = try NovelBook.fetchCount(db)
                    let totalRecs = try VideoRecord.fetchCount(db)
                    let latest = try VideoRecord
                        .order(VideoRecord.Columns.updatedAt.desc)
                        .fetchOne(db)
                    return (srcList, tracks, books, totalRecs, latest)
                }

                await MainActor.run {
                    self.sources = snapshot.0
                    self.sourceCount = snapshot.0.count
                    self.trackCount = snapshot.1
                    self.bookCount = snapshot.2
                    self.totalRecordsCount = snapshot.3
                    self.latestRecord = snapshot.4
                }
            } catch {
                // 忽略预览未初始化错误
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
                toastMessage = "离线章节与图片缓存已清理"
                refreshAllStatus()
            }
        }
    }
}

// MARK: - Meting API Config Sheet

private struct MetingAPIConfigSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var baseURLText: String = MetingConfig.baseURLString
    let onSaved: (String) -> Void

    var body: some View {
        NavigationView {
            Form {
                Section {
                    TextField(MetingConfig.defaultBaseURL, text: $baseURLText)
                        .keyboardType(.URL)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                } header: {
                    Text("Meting API 地址")
                } footer: {
                    Text("默认使用 \(MetingConfig.defaultBaseURL)，修改后立即作用于搜索与播放。")
                }

                Section {
                    Button("恢复默认地址") {
                        MetingConfig.resetToDefault()
                        baseURLText = MetingConfig.baseURLString
                    }
                }
            }
            .navigationTitle("音乐接口设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        MetingConfig.baseURLString = baseURLText
                        onSaved(MetingConfig.baseURLString)
                        dismiss()
                    }
                }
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
