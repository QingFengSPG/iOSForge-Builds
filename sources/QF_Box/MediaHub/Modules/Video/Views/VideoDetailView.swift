import GRDB
import SwiftUI
import UIKit

struct VideoDetailView: View {
    let summary: VideoSummary
    let source: VideoSourceConfig

    @State private var detail: VideoDetail?
    @State private var isLoading: Bool = true
    @State private var errorMessage: String?

    @State private var selectedSourceIndex: Int = 0
    @State private var watchRecord: VideoRecord?
    @State private var isDescExpanded: Bool = false
    @State private var showEpisodeSheet: Bool = false

    @State private var playerVM: HybridVideoPlayerViewModel?
    @State private var isFullscreen: Bool = false

    var body: some View {
        VStack(spacing: 0) {
            // 1. 顶部固定 16:9 视频播放框
            topPlayerBox

            // 2. 下方可滚动的影视介绍与选集线路
            ScrollView {
                if isLoading {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text("正在加载详情...")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 60)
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
                    detailBelowPlayerContent(detail)
                }
            }
            .background(AppTheme.canvas)
        }
        .background(AppTheme.canvas.ignoresSafeArea())
        .background(
            PopCleanupObserver {
                playerVM?.cleanupOnDismiss()
            }
        )
        .navigationTitle(summary.title)
        .navigationBarTitleDisplayMode(.inline)
        .nativeHalfSheet(isPresented: $showEpisodeSheet, detents: [.medium(), .large()]) {
            if let detail, detail.playSources.indices.contains(selectedSourceIndex) {
                DetailEpisodesSheet(
                    detail: detail,
                    playSource: detail.playSources[selectedSourceIndex],
                    activeEpisodeIndex: playerVM?.currentEpisodeIndex ?? watchRecord?.lastEpisodeIndex
                ) { episodeIndex in
                    showEpisodeSheet = false
                    playInTopBox(detail: detail, sourceIndex: selectedSourceIndex, episodeIndex: episodeIndex)
                }
            }
        }
        .fullScreenCover(isPresented: $isFullscreen) {
            if let playerVM {
                LandscapeFullscreenPlayerView(viewModel: playerVM) {
                    isFullscreen = false
                }
            }
        }
        .task {
            await loadWatchRecord()
            await loadDetail()
        }
    }

    // MARK: - Top Pinned 16:9 Player Box

    private var topPlayerBox: some View {
        ZStack {
            Color.black

            if let playerVM {
                if !isFullscreen {
                    VideoPlayerStageView(
                        viewModel: playerVM,
                        isFullscreen: false,
                        onToggleFullscreen: {
                            isFullscreen = true
                        }
                    )
                }
            } else {
                // 加载详情前的海报占位预览
                ZStack {
                    if let url = URL(string: summary.cover), !summary.cover.isEmpty {
                        AsyncImage(url: url) { phase in
                            if case .success(let image) = phase {
                                image
                                    .resizable()
                                    .scaledToFill()
                                    .blur(radius: 14)
                                    .opacity(0.45)
                            }
                        }
                    }

                    if isLoading {
                        ProgressView()
                            .tint(.white)
                    } else {
                        VStack(spacing: 8) {
                            Image(systemName: "play.slash")
                                .font(.title2)
                                .foregroundColor(.white.opacity(0.75))
                            Text("暂无可播放线路")
                                .font(.caption)
                                .foregroundColor(.white.opacity(0.75))
                        }
                    }
                }
                .clipped()
            }
        }
        .aspectRatio(16.0 / 9.0, contentMode: .fit)
        .frame(maxWidth: .infinity)
        .clipped()
    }

    // MARK: - Below-Player Content (Info + Sources + Episodes)

    @ViewBuilder
    private func detailBelowPlayerContent(_ detail: VideoDetail) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            // 标题与操作条卡片
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(detail.title)
                            .font(.system(size: 18, weight: .bold))
                            .foregroundColor(.primary)
                            .lineLimit(2)

                        HStack(spacing: 8) {
                            Text(detail.sourceName)
                                .font(.caption.weight(.medium))
                                .foregroundColor(AppTheme.emerald)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(AppTheme.emeraldSoftFill, in: Capsule())

                            if let vm = playerVM, let ep = vm.currentEpisode {
                                Text("正在播放：\(ep.title)")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }

                    Spacer()

                    Button {
                        Task { await toggleFavorite(detail: detail) }
                    } label: {
                        Image(systemName: (watchRecord?.isFavorite ?? false) ? "heart.fill" : "heart")
                            .font(.body)
                            .foregroundColor((watchRecord?.isFavorite ?? false) ? .red : .primary)
                            .frame(width: 38, height: 38)
                            .background(AppTheme.canvas, in: Circle())
                            .overlay(Circle().stroke(AppTheme.hairline, lineWidth: 0.8))
                    }
                    .buttonStyle(.plain)
                }

                // 简介（折叠/展开）
                if !detail.desc.isEmpty {
                    Divider()

                    VStack(alignment: .leading, spacing: 6) {
                        Text("简介")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.primary)

                        Text(detail.desc)
                            .font(.system(size: 13.5))
                            .foregroundColor(.secondary)
                            .lineSpacing(4)
                            .lineLimit(isDescExpanded ? nil : 3)

                        Button(isDescExpanded ? "收起" : "展开全文") {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                isDescExpanded.toggle()
                            }
                        }
                        .font(.caption.weight(.medium))
                        .foregroundColor(AppTheme.emerald)
                    }
                }
            }
            .padding(16)
            .background(AppTheme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(AppTheme.hairline, lineWidth: 0.8)
            )
            .padding(.horizontal, 16)
            .padding(.top, 14)

            // 线路与选集卡片
            VStack(alignment: .leading, spacing: 14) {
                if detail.playSources.isEmpty {
                    Text("暂无可用播放线路")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .padding(16)
                } else {
                    HStack {
                        Text("选集与线路")
                            .font(.subheadline.weight(.semibold))
                        Spacer()
                        Button("全部选集") {
                            showEpisodeSheet = true
                        }
                        .font(.caption.weight(.medium))
                        .foregroundColor(AppTheme.emerald)
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 16)

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(Array(detail.playSources.enumerated()), id: \.offset) { idx, src in
                                let isSelected = idx == selectedSourceIndex
                                Button {
                                    selectedSourceIndex = idx
                                } label: {
                                    Text(src.name)
                                        .font(.caption.weight(.semibold))
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 7)
                                        .background(
                                            isSelected ? AppTheme.emeraldSoftFill : AppTheme.canvas,
                                            in: Capsule()
                                        )
                                        .overlay(
                                            Capsule().stroke(
                                                isSelected ? AppTheme.emerald : AppTheme.hairline,
                                                lineWidth: isSelected ? 1 : 0.8
                                            )
                                        )
                                        .foregroundColor(isSelected ? AppTheme.emerald : .primary)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 16)
                    }

                    if detail.playSources.indices.contains(selectedSourceIndex) {
                        let currentLine = detail.playSources[selectedSourceIndex]
                        let columns = [
                            GridItem(.adaptive(minimum: 76), spacing: 8)
                        ]

                        LazyVGrid(columns: columns, spacing: 8) {
                            ForEach(currentLine.episodes) { ep in
                                let isActive = isEpisodeActive(sourceName: currentLine.name, episodeIndex: ep.index)
                                Button {
                                    playInTopBox(
                                        detail: detail,
                                        sourceIndex: selectedSourceIndex,
                                        episodeIndex: ep.index
                                    )
                                } label: {
                                    Text(ep.title)
                                        .font(.caption.weight(isActive ? .semibold : .medium))
                                        .lineLimit(1)
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 10)
                                        .padding(.horizontal, 6)
                                        .background(
                                            isActive ? AppTheme.emeraldSoftFill : AppTheme.canvas,
                                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        )
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                .stroke(
                                                    isActive ? AppTheme.emerald : AppTheme.hairline,
                                                    lineWidth: isActive ? 1.0 : 0.8
                                                )
                                        )
                                        .foregroundColor(isActive ? AppTheme.emerald : .primary)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.bottom, 16)
                    }
                }
            }
            .background(AppTheme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(AppTheme.hairline, lineWidth: 0.8)
            )
            .padding(.horizontal, 16)
        }
        .padding(.bottom, 28)
    }

    private func isEpisodeActive(sourceName: String, episodeIndex: Int) -> Bool {
        if let vm = playerVM {
            return vm.playSource.name == sourceName && vm.currentEpisodeIndex == episodeIndex
        }
        return watchRecord?.lastEpisodeIndex == episodeIndex
    }

    // MARK: - Data Loading & Inline Playback

    private func loadDetail() async {
        isLoading = true
        errorMessage = nil
        do {
            let loaded = try await VideoAggregator.shared.fetchDetail(for: source, vodId: summary.vodId)
            detail = loaded
            isLoading = false

            if playerVM == nil, let firstSource = loaded.playSources.first {
                let startEp = min(watchRecord?.lastEpisodeIndex ?? 0, max(0, firstSource.episodes.count - 1))
                let vm = HybridVideoPlayerViewModel(
                    detail: loaded,
                    playSource: firstSource,
                    initialEpisodeIndex: startEp
                )
                playerVM = vm
                await vm.startIfNeeded(autoPlay: true)
            }
        } catch {
            errorMessage = error.localizedDescription
            isLoading = false
        }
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
            lastEpisodeIndex: playerVM?.currentEpisodeIndex ?? watchRecord?.lastEpisodeIndex ?? 0,
            lastPositionSec: playerVM?.currentTime ?? watchRecord?.lastPositionSec ?? 0,
            introSkipSec: playerVM?.introSkipSec ?? watchRecord?.introSkipSec ?? 0,
            updatedAt: Date()
        )
        watchRecord = record
        try? await DatabaseManager.shared.write { db in
            try record.save(db)
        }
    }

    private func playInTopBox(detail: VideoDetail, sourceIndex: Int, episodeIndex: Int) {
        guard detail.playSources.indices.contains(sourceIndex) else { return }
        let targetSource = detail.playSources[sourceIndex]
        let safeEpIdx = max(0, min(episodeIndex, max(0, targetSource.episodes.count - 1)))

        if let vm = playerVM {
            if vm.playSource.name == targetSource.name {
                vm.loadEpisode(at: safeEpIdx)
            } else {
                vm.switchPlaySource(targetSource, episodeIndex: safeEpIdx)
            }
        } else {
            let vm = HybridVideoPlayerViewModel(
                detail: detail,
                playSource: targetSource,
                initialEpisodeIndex: safeEpIdx
            )
            playerVM = vm
            vm.loadEpisode(at: safeEpIdx)
        }
    }
}

// MARK: - UIKit Pop Detection (Cleanups Only When Detail View Is Popped)

private struct PopCleanupObserver: UIViewControllerRepresentable {
    let onPop: () -> Void

    func makeUIViewController(context: Context) -> PopObserverViewController {
        let vc = PopObserverViewController()
        vc.onPop = onPop
        return vc
    }

    func updateUIViewController(_ uiViewController: PopObserverViewController, context: Context) {
        uiViewController.onPop = onPop
    }

    final class PopObserverViewController: UIViewController {
        var onPop: (() -> Void)?

        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            let parentMoving = parent?.isMovingFromParent ?? false
            let parentDismissed = parent?.isBeingDismissed ?? false
            if isMovingFromParent || parentMoving || isBeingDismissed || parentDismissed {
                onPop?()
            }
        }
    }
}

// MARK: - Episode Drawer Sheet

private struct DetailEpisodesSheet: View {
    @Environment(\.dismiss) private var dismiss
    let detail: VideoDetail
    let playSource: VideoPlaySource
    let activeEpisodeIndex: Int?
    let onSelectEpisode: (Int) -> Void

    var body: some View {
        NavigationView {
            List(playSource.episodes) { ep in
                let isCurrent = activeEpisodeIndex == ep.index
                Button {
                    onSelectEpisode(ep.index)
                } label: {
                    HStack {
                        Text(ep.title)
                            .foregroundColor(isCurrent ? AppTheme.emerald : .primary)
                        Spacer()
                        if isCurrent {
                            Text("正在播放")
                                .font(.caption)
                                .foregroundColor(AppTheme.emerald)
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
