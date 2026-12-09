import GRDB
import SwiftUI

private struct PlayerLaunchItem: Identifiable {
    let id = UUID()
    let detail: VideoDetail
    let playSource: VideoPlaySource
    let episodeIndex: Int
}

struct VideoDetailView: View {
    let summary: VideoSummary
    let source: VideoSourceConfig

    @State private var detail: VideoDetail?
    @State private var isLoading: Bool = true
    @State private var errorMessage: String?

    @State private var selectedSourceIndex: Int = 0
    @State private var watchRecord: VideoRecord?
    @State private var showEpisodeSheet: Bool = false
    @State private var playerLaunchItem: PlayerLaunchItem?

    var body: some View {
        ScrollView {
            if isLoading {
                VStack(spacing: 12) {
                    ProgressView()
                    Text("正在加载影视详情...")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 80)
            } else if let errorMessage {
                VStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.title2)
                        .foregroundColor(.secondary)
                    Text(errorMessage)
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                    Button("重试") {
                        Task { await loadDetail() }
                    }
                    .buttonStyle(.bordered)
                }
                .padding(24)
            } else if let detail {
                detailContent(detail)
            }
        }
        .background(Color(.systemBackground))
        .navigationTitle(summary.title)
        .navigationBarTitleDisplayMode(.inline)
        .nativeHalfSheet(isPresented: $showEpisodeSheet, detents: [.medium(), .large()]) {
            if let detail, detail.playSources.indices.contains(selectedSourceIndex) {
                DetailEpisodesSheet(
                    detail: detail,
                    playSource: detail.playSources[selectedSourceIndex],
                    lastEpisodeIndex: watchRecord?.lastEpisodeIndex
                ) { episodeIndex in
                    showEpisodeSheet = false
                    launchPlayer(detail: detail, sourceIndex: selectedSourceIndex, episodeIndex: episodeIndex)
                }
            }
        }
        .fullScreenCover(item: $playerLaunchItem) { launch in
            HybridVideoPlayerView(
                detail: launch.detail,
                playSource: launch.playSource,
                episodeIndex: launch.episodeIndex
            )
            .onDisappear {
                Task { await loadWatchRecord() }
            }
        }
        .task {
            await loadWatchRecord()
            await loadDetail()
        }
    }

    // MARK: - Content

    @ViewBuilder
    private func detailContent(_ detail: VideoDetail) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            // 顶部信息区
            HStack(alignment: .top, spacing: 14) {
                posterView(urlString: detail.cover.isEmpty ? summary.cover : detail.cover)

                VStack(alignment: .leading, spacing: 8) {
                    Text(detail.title)
                        .font(.title3.weight(.semibold))
                        .foregroundColor(.primary)
                        .lineLimit(2)

                    Text("片源：\(detail.sourceName)")
                        .font(.caption)
                        .foregroundColor(.secondary)

                    if let record = watchRecord, record.introSkipSec > 0 {
                        Text("片头跳过：\(Int(record.introSkipSec)) 秒")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }

                    Spacer(minLength: 4)

                    HStack(spacing: 10) {
                        Button {
                            let targetEp = watchRecord?.lastEpisodeIndex ?? 0
                            launchPlayer(detail: detail, sourceIndex: selectedSourceIndex, episodeIndex: targetEp)
                        } label: {
                            Label(
                                watchRecord != nil ? "继续播放" : "立即播放",
                                systemImage: "play.fill"
                            )
                            .font(.subheadline.weight(.semibold))
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(detail.playSources.isEmpty)

                        Button {
                            Task { await toggleFavorite(detail: detail) }
                        } label: {
                            Image(systemName: (watchRecord?.isFavorite ?? false) ? "heart.fill" : "heart")
                                .font(.body)
                                .foregroundColor((watchRecord?.isFavorite ?? false) ? .red : .primary)
                        }
                        .buttonStyle(.bordered)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)

            // 简介
            if !detail.desc.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("简介")
                        .font(.headline)
                    Text(detail.desc)
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .lineSpacing(3)
                }
                .padding(.horizontal, 16)
            }

            // 线路与选集
            if detail.playSources.isEmpty {
                Text("暂无可用播放线路")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .padding(.horizontal, 16)
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("播放线路")
                            .font(.headline)
                        Spacer()
                        Button("选集抽屉") {
                            showEpisodeSheet = true
                        }
                        .font(.subheadline)
                    }
                    .padding(.horizontal, 16)

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(Array(detail.playSources.enumerated()), id: \.offset) { idx, src in
                                Button {
                                    selectedSourceIndex = idx
                                } label: {
                                    Text(src.name)
                                        .font(.subheadline.weight(.medium))
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 6)
                                        .background(
                                            idx == selectedSourceIndex
                                                ? Color.accentColor
                                                : Color(.secondarySystemGroupedBackground),
                                            in: Capsule()
                                        )
                                        .foregroundColor(idx == selectedSourceIndex ? .white : .primary)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 16)
                    }

                    if detail.playSources.indices.contains(selectedSourceIndex) {
                        let episodes = detail.playSources[selectedSourceIndex].episodes
                        let columns = [
                            GridItem(.adaptive(minimum: 84), spacing: 8)
                        ]

                        LazyVGrid(columns: columns, spacing: 8) {
                            ForEach(episodes) { ep in
                                let isLastWatched = watchRecord?.lastEpisodeIndex == ep.index
                                Button {
                                    launchPlayer(
                                        detail: detail,
                                        sourceIndex: selectedSourceIndex,
                                        episodeIndex: ep.index
                                    )
                                } label: {
                                    Text(ep.title)
                                        .font(.caption.weight(.medium))
                                        .lineLimit(1)
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 10)
                                        .padding(.horizontal, 6)
                                        .background(
                                            isLastWatched
                                                ? Color.accentColor.opacity(0.15)
                                                : Color(.secondarySystemGroupedBackground),
                                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        )
                                        .foregroundColor(isLastWatched ? .accentColor : .primary)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                }
            }
        }
        .padding(.bottom, 24)
    }

    private func posterView(urlString: String) -> some View {
        Group {
            if let url = URL(string: urlString), !urlString.isEmpty {
                AsyncImage(url: url) { phase in
                    switch phase {
                    case .success(let image):
                        image.resizable().scaledToFill()
                    default:
                        posterPlaceholder
                    }
                }
            } else {
                posterPlaceholder
            }
        }
        .frame(width: 110, height: 155)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var posterPlaceholder: some View {
        Image(systemName: "film")
            .font(.title2)
            .foregroundColor(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Actions & DB

    private func loadDetail() async {
        isLoading = true
        errorMessage = nil
        do {
            detail = try await VideoAggregator.shared.fetchDetail(for: source, vodId: summary.vodId)
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    private func loadWatchRecord() async {
        watchRecord = try? await DatabaseManager.shared.read { db in
            try VideoRecord.fetchOne(db, key: summary.id)
        }
    }

    private func toggleFavorite(detail: VideoDetail) async {
        let newFavorite = !(watchRecord?.isFavorite ?? false)
        let record = VideoRecord(
            id: detail.id,
            sourceId: detail.sourceId,
            vodId: detail.vodId,
            title: detail.title,
            coverURL: detail.cover,
            isFavorite: newFavorite,
            lastEpisodeIndex: watchRecord?.lastEpisodeIndex ?? 0,
            lastPositionSec: watchRecord?.lastPositionSec ?? 0,
            introSkipSec: watchRecord?.introSkipSec ?? 0,
            updatedAt: Date()
        )
        watchRecord = record
        try? await DatabaseManager.shared.write { db in
            try record.save(db)
        }
    }

    private func launchPlayer(detail: VideoDetail, sourceIndex: Int, episodeIndex: Int) {
        guard detail.playSources.indices.contains(sourceIndex) else { return }
        let playSource = detail.playSources[sourceIndex]
        let safeEpIdx = max(0, min(episodeIndex, max(0, playSource.episodes.count - 1)))
        playerLaunchItem = PlayerLaunchItem(
            detail: detail,
            playSource: playSource,
            episodeIndex: safeEpIdx
        )
    }
}

private struct DetailEpisodesSheet: View {
    @Environment(\.dismiss) private var dismiss
    let detail: VideoDetail
    let playSource: VideoPlaySource
    let lastEpisodeIndex: Int?
    let onSelectEpisode: (Int) -> Void

    var body: some View {
        NavigationView {
            List(playSource.episodes) { ep in
                let isLast = lastEpisodeIndex == ep.index
                Button {
                    onSelectEpisode(ep.index)
                } label: {
                    HStack {
                        Text(ep.title)
                            .foregroundColor(isLast ? .accentColor : .primary)
                        Spacer()
                        if isLast {
                            Text("上次观看")
                                .font(.caption)
                                .foregroundColor(.accentColor)
                        }
                    }
                }
                .buttonStyle(.plain)
            }
            .listStyle(.insetGrouped)
            .navigationTitle("\(detail.title) · \(playSource.name)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }
}
