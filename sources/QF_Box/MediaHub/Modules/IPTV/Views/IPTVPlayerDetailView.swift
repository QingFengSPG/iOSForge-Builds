import SwiftUI
import UIKit

struct IPTVPlayerDetailView: View {
    let channel: IPTVChannel
    let epgSummary: IPTVChannelEPGSummary
    let logoTemplate: String
    let isFavorite: Bool
    let onToggleFavorite: () -> Void

    @State private var playerVM: HybridVideoPlayerViewModel?
    @State private var isFullscreen: Bool = false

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
                ProgressView()
                    .tint(.white)
            }
        }
        .aspectRatio(16.0 / 9.0, contentMode: .fit)
        .frame(maxWidth: .infinity)
    }

    var body: some View {
        VStack(spacing: 0) {
            topPlayerBox

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    channelHeaderCard

                    if !channel.lines.isEmpty {
                        streamLinesCard
                    }

                    scheduleCard
                }
                .padding(16)
                .padding(.bottom, 22)
            }
            .background(AppTheme.canvas)
        }
        .background(AppTheme.canvas.ignoresSafeArea())
        .background(
            IPTVPopCleanupObserver {
                playerVM?.cleanupOnDismiss()
            }
        )
        .navigationTitle(channel.name)
        .navigationBarTitleDisplayMode(.inline)
        .fullScreenCover(isPresented: $isFullscreen) {
            if let playerVM {
                LandscapeFullscreenPlayerView(viewModel: playerVM) {
                    isFullscreen = false
                }
            }
        }
        .onChange(of: isFullscreen) { _ in
            if playerVM?.isPiPActive == true {
                playerVM?.stopPiP()
            }
        }
        .task {
            guard playerVM == nil else { return }
            let episodes = channel.lines.enumerated().map { idx, line in
                VideoEpisode(index: idx, title: line.title, url: line.url)
            }
            let playSource = VideoPlaySource(name: "直播线路", episodes: episodes)
            let detail = VideoDetail(
                sourceId: "iptv_\(channel.id)",
                sourceName: "IPTV 直播",
                vodId: channel.name,
                title: channel.name,
                cover: "",
                desc: epgSummary.current?.title ?? "",
                playSources: [playSource]
            )
            let vm = HybridVideoPlayerViewModel(
                detail: detail,
                playSource: playSource,
                initialEpisodeIndex: 0
            )
            playerVM = vm
            await vm.startIfNeeded(autoPlay: true)
        }
    }

    // MARK: - Subviews

    private var channelHeaderCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                IPTVLogoImageView(channel: channel, logoTemplate: logoTemplate)
                    .frame(width: 52, height: 52)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(AppTheme.hairline, lineWidth: 0.8)
                    )

                VStack(alignment: .leading, spacing: 4) {
                    Text(channel.name)
                        .font(.system(size: 17, weight: .bold))
                        .foregroundColor(.primary)
                        .lineLimit(1)

                    HStack(spacing: 6) {
                        Text(channel.group)
                            .font(.caption.weight(.medium))
                            .foregroundColor(AppTheme.emerald)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2)
                            .background(AppTheme.emeraldSoftFill, in: Capsule())

                        Text("\(channel.lines.count) 条线路")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }

                Spacer()

                Button(action: onToggleFavorite) {
                    Image(systemName: isFavorite ? "heart.fill" : "heart")
                        .font(.body)
                        .foregroundColor(isFavorite ? .red : .primary)
                        .frame(width: 38, height: 38)
                        .background(AppTheme.canvas, in: Circle())
                        .overlay(Circle().stroke(AppTheme.hairline, lineWidth: 0.8))
                }
                .buttonStyle(.plain)
            }

            if let current = epgSummary.current {
                Divider()

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(AppTheme.emerald)
                            .frame(width: 6, height: 6)
                        Text("正在播出：\(current.title)")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.primary)
                            .lineLimit(2)
                    }

                    Text("\(current.timeRangeText)")
                        .font(.caption.monospacedDigit())
                        .foregroundColor(.secondary)

                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(Color(.secondarySystemFill))
                                .frame(height: 3.5)
                            Capsule()
                                .fill(AppTheme.emerald)
                                .frame(
                                    width: max(6, geo.size.width * current.progress()),
                                    height: 3.5
                                )
                        }
                    }
                    .frame(height: 4)

                    if let next = epgSummary.next {
                        Text("接下来：\(next.timeRangeText) \(next.title)")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                            .padding(.top, 2)
                    }
                }
            }
        }
        .padding(14)
        .background(AppTheme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(AppTheme.hairline, lineWidth: 0.8)
        )
    }

    private var streamLinesCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("切换信号线路")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                if let activeIdx = playerVM?.currentEpisodeIndex,
                   channel.lines.indices.contains(activeIdx),
                   let host = URL(string: channel.lines[activeIdx].url)?.host {
                    Text(host)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(Array(channel.lines.enumerated()), id: \.element.id) { idx, line in
                        let isSelected = (playerVM?.currentEpisodeIndex ?? 0) == idx
                        Button {
                            playerVM?.loadEpisode(at: idx)
                        } label: {
                            Text(line.title)
                                .font(.caption.weight(isSelected ? .semibold : .regular))
                                .foregroundColor(isSelected ? .white : .primary)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .background(
                                    isSelected ? AppTheme.emerald : AppTheme.canvas,
                                    in: Capsule()
                                )
                                .overlay(
                                    Capsule().stroke(
                                        isSelected ? AppTheme.emerald : AppTheme.hairline,
                                        lineWidth: 0.7
                                    )
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(14)
        .background(AppTheme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(AppTheme.hairline, lineWidth: 0.8)
        )
    }

    private var scheduleCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("今日节目单 (EPG)")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("\(epgSummary.todaySchedule.count) 档")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            if epgSummary.todaySchedule.isEmpty {
                Text("当前频道暂未匹配到今日 EPG 节目预告")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .padding(.vertical, 8)
            } else {
                VStack(spacing: 8) {
                    let currentId = epgSummary.current?.id
                    ForEach(epgSummary.todaySchedule) { prog in
                        let isLive = (prog.id == currentId)
                        HStack(spacing: 10) {
                            Text(prog.timeRangeText)
                                .font(.caption.monospacedDigit().weight(isLive ? .semibold : .regular))
                                .foregroundColor(isLive ? AppTheme.emerald : .secondary)
                                .frame(width: 92, alignment: .leading)

                            Text(prog.title)
                                .font(.subheadline.weight(isLive ? .semibold : .regular))
                                .foregroundColor(isLive ? AppTheme.emerald : .primary)
                                .lineLimit(2)

                            Spacer()

                            if isLive {
                                Text("直播中")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundColor(.white)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
                                    .background(AppTheme.emerald, in: Capsule())
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
        }
        .padding(14)
        .background(AppTheme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(AppTheme.hairline, lineWidth: 0.8)
        )
    }
}

// MARK: - Pop Cleanup Observer

private struct IPTVPopCleanupObserver: UIViewControllerRepresentable {
    let onPop: () -> Void

    func makeUIViewController(context: Context) -> PopObserverVC {
        let vc = PopObserverVC()
        vc.onPop = onPop
        return vc
    }

    func updateUIViewController(_ uiViewController: PopObserverVC, context: Context) {
        uiViewController.onPop = onPop
    }

    final class PopObserverVC: UIViewController {
        var onPop: (() -> Void)?
        private weak var observedNavController: UINavigationController?
        private weak var trackedHostVC: UIViewController?

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            var cursor: UIViewController? = self
            while let current = cursor {
                if let nav = current.navigationController, nav.viewControllers.contains(current) {
                    observedNavController = nav
                    trackedHostVC = current
                    return
                }
                cursor = current.parent
            }
        }

        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            if let nav = observedNavController, let host = trackedHostVC, !nav.viewControllers.contains(host) {
                onPop?()
                return
            }
            let parentMoving = parent?.isMovingFromParent ?? false
            let parentDismissed = parent?.isBeingDismissed ?? false
            if isMovingFromParent || parentMoving || isBeingDismissed || parentDismissed {
                onPop?()
            }
        }
    }
}
