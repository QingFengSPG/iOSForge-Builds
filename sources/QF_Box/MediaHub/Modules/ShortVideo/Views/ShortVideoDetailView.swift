import SwiftUI
import UIKit

struct ShortVideoDetailView: View {
    let summary: ShortVideoItem
    var onSelectTag: ((String) -> Void)? = nil

    @State private var detail: ShortVideoDetail?
    @State private var relatedItems: [ShortVideoItem] = []
    @State private var comments: [ShortCommentItem] = []

    @State private var isLoading: Bool = true
    @State private var isCommentsLoading: Bool = false
    @State private var errorMessage: String?
    @State private var isDescExpanded: Bool = false

    @State private var playerVM: HybridVideoPlayerViewModel?
    @State private var isFullscreen: Bool = false
    @State private var isPostWithoutVideo: Bool = false

    private let episodeColumns = [
        GridItem(.adaptive(minimum: 74), spacing: 8)
    ]

    var body: some View {
        VStack(spacing: 0) {
            topPlayerBox

            ScrollView {
                if isLoading && detail == nil {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text("正在加载短剧详情...")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 60)
                } else if let errorMessage, detail == nil {
                    VStack(spacing: 12) {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.title2)
                            .foregroundColor(.secondary)
                        Text(errorMessage)
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                        Button("重试") {
                            Task { await loadDetailAndExtras() }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(AppTheme.emerald)
                    }
                    .padding(24)
                } else if let detail {
                    detailBodyContent(detail)
                }
            }
            .background(AppTheme.canvas)
        }
        .background(AppTheme.canvas.ignoresSafeArea())
        .background(
            ShortVideoPopCleanupObserver {
                playerVM?.cleanupOnDismiss()
            }
        )
        .navigationTitle(summary.title)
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
            guard detail == nil else { return }
            await loadDetailAndExtras()
        }
    }

    // MARK: - Top Pinned 16:9 Player Stage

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
            } else if isPostWithoutVideo {
                ShortEncryptedImage(urlString: summary.cover, placeholderSymbol: "flame.fill")
                    .overlay(Color.black.opacity(0.28))
                    .overlay(alignment: .bottomLeading) {
                        Text("图文吃瓜")
                            .font(.caption.weight(.semibold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(AppTheme.emerald, in: Capsule())
                            .padding(12)
                    }
            } else {
                ShortEncryptedImage(urlString: summary.cover, placeholderSymbol: "play.rectangle.fill")
                    .overlay(Color.black.opacity(0.45))

                VStack(spacing: 8) {
                    ProgressView().tint(.white)
                    Text("准备播控引擎...")
                        .font(.caption)
                        .foregroundColor(.white.opacity(0.9))
                }
            }
        }
        .frame(maxWidth: .infinity)
        .aspectRatio(16.0 / 9.0, contentMode: .fit)
        .clipped()
    }

    // MARK: - Detail Body

    private func detailBodyContent(_ detail: ShortVideoDetail) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            // 1. 基本信息卡片
            VStack(alignment: .leading, spacing: 10) {
                Text(detail.title.isEmpty ? summary.title : detail.title)
                    .font(.title3.weight(.bold))
                    .foregroundColor(.primary)

                HStack(spacing: 8) {
                    if detail.score > 0 {
                        metaBadge(String(format: "%.1f 分", detail.score), highlighted: true)
                    }
                    if detail.hotCount > 0 {
                        metaBadge("\(ShortVideoItem.formatCount(detail.hotCount)) 热度", highlighted: false)
                    }
                    if detail.kind == .video {
                        metaBadge(detail.isFinished ? "已完结 · 共\(detail.episodes.count)集" : "更新至\(detail.episodes.count)集", highlighted: false)
                    } else {
                        metaBadge("吃瓜视频", highlighted: false)
                    }
                }

                if let author = detail.author {
                    HStack(spacing: 10) {
                        ShortEncryptedImage(urlString: author.avatar, placeholderSymbol: "person.fill")
                            .frame(width: 28, height: 28)
                            .clipShape(Circle())
                        Text(author.name)
                            .font(.subheadline.weight(.medium))
                            .foregroundColor(.primary)
                        Spacer()
                        if !detail.createdAt.isEmpty {
                            Text(String(detail.createdAt.prefix(10)))
                                .font(.caption2.monospacedDigit())
                                .foregroundColor(.secondary)
                        }
                    }
                    .padding(.top, 2)
                }

                if !detail.tags.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(detail.tags, id: \.self) { tag in
                                Text("#\(tag)")
                                    .font(.caption.weight(.medium))
                                    .foregroundColor(AppTheme.emerald)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 4)
                                    .background(AppTheme.emeraldSoftFill, in: Capsule())
                            }
                        }
                    }
                }

                if !detail.description.isEmpty {
                    Divider()

                    VStack(alignment: .leading, spacing: 6) {
                        Text(detail.description)
                            .font(.footnote)
                            .foregroundColor(.secondary)
                            .lineLimit(isDescExpanded ? nil : (detail.kind == .post ? 8 : 3))

                        if detail.description.count > 90 {
                            Button(isDescExpanded ? "收起正文" : "展开全文") {
                                withAnimation(.easeInOut(duration: 0.2)) {
                                    isDescExpanded.toggle()
                                }
                            }
                            .font(.caption.weight(.medium))
                            .foregroundColor(AppTheme.emerald)
                        }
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

            // 1.5 吃瓜图文配图列表
            if !detail.postImages.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text("相关配图 (\(detail.postImages.count))")
                        .font(.headline)
                        .foregroundColor(.primary)

                    ForEach(detail.postImages, id: \.self) { imgURL in
                        ShortEncryptedImage(urlString: imgURL, placeholderSymbol: "photo")
                            .frame(maxWidth: .infinity)
                            .frame(minHeight: 180, maxHeight: 320)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .stroke(AppTheme.hairline, lineWidth: 0.6)
                            )
                    }
                }
                .padding(16)
                .background(AppTheme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(AppTheme.hairline, lineWidth: 0.8)
                )
                .padding(.horizontal, 16)
            }

            // 2. 选集 / 视频片段列表
            if let episodes = playerVM?.playSource.episodes, episodes.count > 1 || detail.kind == .video {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text(detail.kind == .post ? "视频片段" : "剧集列表")
                            .font(.headline)
                            .foregroundColor(.primary)
                        Spacer()
                        Text("共 \(episodes.count) 集")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 14)

                    LazyVGrid(columns: episodeColumns, spacing: 8) {
                        ForEach(Array(episodes.enumerated()), id: \.element.id) { index, episode in
                            let isActive = playerVM?.currentEpisodeIndex == index
                            Button {
                                playerVM?.loadEpisode(at: index)
                            } label: {
                                Text(episode.title)
                                    .font(.caption.weight(isActive ? .semibold : .regular))
                                    .lineLimit(1)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 9)
                                    .padding(.horizontal, 4)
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
                .background(AppTheme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(AppTheme.hairline, lineWidth: 0.8)
                )
                .padding(.horizontal, 16)
            }

            // 3. 相关推荐
            let visibleRelated = ShortVideoTagExclusionStore.filterExcluded(
                relatedItems,
                excludedTags: ShortVideoTagExclusionStore.loadExcludedTags()
            )
            if !visibleRelated.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    Text("相关推荐")
                        .font(.headline)
                        .foregroundColor(.primary)
                        .padding(.horizontal, 16)
                        .padding(.top, 14)

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 12) {
                            ForEach(visibleRelated) { item in
                                NavigationLink {
                                    ShortVideoDetailView(summary: item, onSelectTag: onSelectTag)
                                } label: {
                                    VStack(alignment: .leading, spacing: 6) {
                                        ShortEncryptedImage(urlString: item.cover)
                                            .frame(width: 110, height: 148)
                                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                            .overlay(alignment: .bottomTrailing) {
                                                Text(item.formattedEpisodeBadge)
                                                    .font(.system(size: 10, weight: .semibold))
                                                    .foregroundColor(.white)
                                                    .padding(.horizontal, 6)
                                                    .padding(.vertical, 2)
                                                    .background(Color.black.opacity(0.65), in: Capsule())
                                                    .padding(6)
                                            }

                                        Text(item.title)
                                            .font(.caption.weight(.medium))
                                            .foregroundColor(.primary)
                                            .lineLimit(2)
                                            .frame(width: 110, alignment: .leading)
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.bottom, 14)
                    }
                }
                .background(AppTheme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(AppTheme.hairline, lineWidth: 0.8)
                )
                .padding(.horizontal, 16)
            }

            // 4. 热门评论
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("精选评论")
                        .font(.headline)
                        .foregroundColor(.primary)
                    Spacer()
                    if isCommentsLoading {
                        ProgressView().scaleEffect(0.8)
                    } else {
                        Text("\(comments.count) 条")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 14)

                if comments.isEmpty && !isCommentsLoading {
                    Text("暂无评论")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 16)
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(comments.enumerated()), id: \.element.id) { idx, comment in
                            HStack(alignment: .top, spacing: 10) {
                                ShortEncryptedImage(urlString: comment.authorAvatar, placeholderSymbol: "person.fill")
                                    .frame(width: 30, height: 30)
                                    .clipShape(Circle())

                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        Text(comment.authorName)
                                            .font(.caption.weight(.semibold))
                                            .foregroundColor(.primary)
                                        Spacer()
                                        if !comment.createdAt.isEmpty {
                                            Text(String(comment.createdAt.prefix(16)))
                                                .font(.caption2)
                                                .foregroundColor(.secondary)
                                        }
                                    }

                                    Text(comment.content)
                                        .font(.footnote)
                                        .foregroundColor(.primary.opacity(0.9))
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)

                            if idx < comments.count - 1 {
                                Divider().padding(.leading, 56)
                            }
                        }
                    }
                    .padding(.bottom, 8)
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

    private func metaBadge(_ text: String, highlighted: Bool) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .foregroundColor(highlighted ? .white : .secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(highlighted ? AppTheme.emerald : AppTheme.canvas, in: Capsule())
    }

    // MARK: - Data & Player Bootstrap

    private func loadDetailAndExtras() async {
        isLoading = true
        errorMessage = nil
        do {
            let loadedDetail: ShortVideoDetail
            if summary.kind == .post {
                loadedDetail = try await HuangguoEdgeClient.shared.fetchPostDetail(id: summary.itemId)
            } else {
                loadedDetail = try await HuangguoEdgeClient.shared.fetchVideoDetail(id: summary.itemId)
            }
            detail = loadedDetail
            isLoading = false

            if playerVM == nil {
                if loadedDetail.kind == .post {
                    if let postPlayback = try? await HuangguoEdgeClient.shared.fetchPostPlayback(postId: loadedDetail.id),
                       !postPlayback.urls.isEmpty {
                        let postEpisodes = postPlayback.urls.enumerated().map { idx, url in
                            VideoEpisode(
                                index: idx,
                                title: postPlayback.urls.count > 1 ? "视频 \(idx + 1)" : "正片",
                                url: url.absoluteString
                            )
                        }
                        let playSource = VideoPlaySource(name: ShortVideoSourceConfig.sourceName, episodes: postEpisodes)
                        let bridgeDetail = VideoDetail(
                            sourceId: ShortVideoSourceConfig.pluginId,
                            sourceName: ShortVideoSourceConfig.sourceName,
                            vodId: "post_\(loadedDetail.id)",
                            title: loadedDetail.title.isEmpty ? summary.title : loadedDetail.title,
                            cover: loadedDetail.cover.isEmpty ? summary.cover : loadedDetail.cover,
                            desc: loadedDetail.description,
                            playSources: [playSource]
                        )
                        let vm = HybridVideoPlayerViewModel(
                            detail: bridgeDetail,
                            playSource: playSource,
                            initialEpisodeIndex: 0
                        )
                        vm.customHTTPHeaders = postPlayback.customHeaders
                        playerVM = vm
                        vm.loadEpisode(at: 0)
                    } else if let directURL = URL(string: loadedDetail.postPlayURL), !loadedDetail.postPlayURL.isEmpty {
                        let origin = await HuangguoEdgeClient.shared.currentOrigin()
                        let ep = VideoEpisode(index: 0, title: "正片", url: directURL.absoluteString)
                        let playSource = VideoPlaySource(name: ShortVideoSourceConfig.sourceName, episodes: [ep])
                        let bridgeDetail = VideoDetail(
                            sourceId: ShortVideoSourceConfig.pluginId,
                            sourceName: ShortVideoSourceConfig.sourceName,
                            vodId: "post_\(loadedDetail.id)",
                            title: loadedDetail.title.isEmpty ? summary.title : loadedDetail.title,
                            cover: loadedDetail.cover.isEmpty ? summary.cover : loadedDetail.cover,
                            desc: loadedDetail.description,
                            playSources: [playSource]
                        )
                        let vm = HybridVideoPlayerViewModel(
                            detail: bridgeDetail,
                            playSource: playSource,
                            initialEpisodeIndex: 0
                        )
                        vm.customHTTPHeaders = [
                            "Referer": "\(origin)/",
                            "User-Agent": NetworkClient.defaultUserAgent
                        ]
                        playerVM = vm
                        vm.loadEpisode(at: 0)
                    } else {
                        isPostWithoutVideo = true
                    }
                } else {
                    let origin = await HuangguoEdgeClient.shared.currentOrigin()
                    let mappedEpisodes = loadedDetail.episodes.enumerated().map { idx, ep in
                        let placeholder = ep.directURL.isEmpty ? "hg://ep/\(ep.ep)" : ep.directURL
                        return VideoEpisode(index: idx, title: ep.title, url: placeholder)
                    }
                    let playSource = VideoPlaySource(name: ShortVideoSourceConfig.sourceName, episodes: mappedEpisodes)
                    let bridgeDetail = VideoDetail(
                        sourceId: ShortVideoSourceConfig.pluginId,
                        sourceName: ShortVideoSourceConfig.sourceName,
                        vodId: "\(loadedDetail.kind.rawValue)_\(loadedDetail.id)",
                        title: loadedDetail.title.isEmpty ? summary.title : loadedDetail.title,
                        cover: loadedDetail.cover.isEmpty ? summary.cover : loadedDetail.cover,
                        desc: loadedDetail.description,
                        playSources: [playSource]
                    )
                    let vm = HybridVideoPlayerViewModel(
                        detail: bridgeDetail,
                        playSource: playSource,
                        initialEpisodeIndex: 0
                    )
                    vm.customHTTPHeaders = [
                        "Referer": "\(origin)/",
                        "User-Agent": NetworkClient.defaultUserAgent
                    ]
                    let targetId = loadedDetail.id
                    let epList = loadedDetail.episodes
                    vm.episodeURLResolver = { [weak vm] epIndex, _ in
                        let epNum = epList.indices.contains(epIndex) ? epList[epIndex].ep : (epIndex + 1)
                        let playback = try await HuangguoEdgeClient.shared.fetchVideoPlayback(videoId: targetId, episode: epNum)
                        await MainActor.run {
                            vm?.customHTTPHeaders = playback.customHeaders
                        }
                        guard let first = playback.urls.first else {
                            throw HuangguoEdgeError.playbackURLMissing
                        }
                        return first.absoluteString
                    }
                    playerVM = vm
                    vm.loadEpisode(at: 0)
                }
            }

            isCommentsLoading = true
            async let commentsTask: [ShortCommentItem] = {
                if loadedDetail.kind == .post {
                    return (try? await HuangguoEdgeClient.shared.fetchPostComments(postId: loadedDetail.id)) ?? []
                } else {
                    return (try? await HuangguoEdgeClient.shared.fetchComments(videoId: loadedDetail.id)) ?? []
                }
            }()
            async let relatedTask: [ShortVideoItem] = {
                if loadedDetail.kind == .video {
                    return (try? await HuangguoEdgeClient.shared.fetchRelated(videoId: loadedDetail.id)) ?? []
                }
                return []
            }()

            comments = await commentsTask
            relatedItems = await relatedTask
            isCommentsLoading = false
        } catch {
            errorMessage = error.localizedDescription
            isLoading = false
        }
    }
}

private struct ShortVideoPopCleanupObserver: UIViewControllerRepresentable {
    let onPop: () -> Void

    func makeUIViewController(context: Context) -> ObserverVC {
        let vc = ObserverVC()
        vc.onPop = onPop
        return vc
    }

    func updateUIViewController(_ uiViewController: ObserverVC, context: Context) {
        uiViewController.onPop = onPop
    }

    final class ObserverVC: UIViewController {
        var onPop: (() -> Void)?
        private weak var observedNav: UINavigationController?
        private weak var trackedHost: UIViewController?

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            var cursor: UIViewController? = self
            while let current = cursor {
                if let nav = current.navigationController, nav.viewControllers.contains(current) {
                    observedNav = nav
                    trackedHost = current
                    return
                }
                cursor = current.parent
            }
        }

        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            if let nav = observedNav, let host = trackedHost, !nav.viewControllers.contains(host) {
                onPop?()
                return
            }
            if isMovingFromParent || (parent?.isMovingFromParent ?? false) || isBeingDismissed || (parent?.isBeingDismissed ?? false) {
                onPop?()
            }
        }
    }
}
