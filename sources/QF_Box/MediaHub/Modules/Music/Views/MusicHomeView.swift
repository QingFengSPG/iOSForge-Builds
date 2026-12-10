import GRDB
import SwiftUI

private enum NeteaseMainTab: String, CaseIterable, Identifiable {
    case recommend = "推荐"
    case toplists = "排行榜"
    case mine = "我的"

    var id: String { rawValue }
}

private enum LocalPlaylistFilter: String, CaseIterable, Identifiable {
    case all = "全部歌单"
    case custom = "自建歌单"
    case imported = "导入歌单"

    var id: String { rawValue }
}

private enum MusicTheme {
    static let neteaseRed = Color(red: 236.0 / 255.0, green: 65.0 / 255.0, blue: 65.0 / 255.0)
    static let neteaseRedSoft = Color(red: 236.0 / 255.0, green: 65.0 / 255.0, blue: 65.0 / 255.0).opacity(0.12)
}

struct MusicHomeView: View {
    @ObservedObject private var player = AudioPlayerManager.shared

    @State private var activeTab: NeteaseMainTab = .recommend
    @State private var platform: MetingPlatform = .netease
    @State private var playlistFilter: LocalPlaylistFilter = .all

    // 网易云真实推荐数据
    @State private var recommendedPlaylists: [NeteaseRecommendedPlaylist] = []
    @State private var recommendedNewSongs: [MusicTrack] = []
    @State private var toplists: [NeteaseToplistSummary] = []
    @State private var isLoadingRecommend: Bool = false
    @State private var recommendError: String?

    // 搜索与直接导入结果
    @State private var searchQuery: String = ""
    @State private var isSearchMode: Bool = false
    @State private var searchResults: [MusicTrack] = []
    @State private var searchError: String?
    @State private var isSearching: Bool = false

    // 本地收藏与歌单
    @State private var favoriteTracks: [MusicTrack] = []
    @State private var selectedRemotePlaylist: PlaylistRouteTarget?
    @State private var selectedLocalPlaylist: MusicPlaylist?
    @State private var navigateToFavoritesDetail: Bool = false

    // 弹窗状态
    @State private var showingImportSheet: Bool = false
    @State private var importInputText: String = ""
    @State private var isImportingPlaylist: Bool = false
    @State private var importErrorText: String?

    @State private var showingCreatePlaylistSheet: Bool = false
    @State private var renamingPlaylist: MusicPlaylist?
    @State private var trackForPlaylistPicker: MusicTrack?

    @State private var toastText: String?
    @State private var toastDismissTask: Task<Void, Never>?

    var body: some View {
        ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
                neteaseTopSearchBar
                if !isSearchMode {
                    neteaseTabStrip
                }

                if isSearchMode {
                    searchResultBody
                } else {
                    switch activeTab {
                    case .recommend:
                        recommendTabBody
                    case .toplists:
                        toplistsTabBody
                    case .mine:
                        mineTabBody
                    }
                }
            }
            .background(AppTheme.canvas.ignoresSafeArea())

            if let toastText {
                Text(toastText)
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 9)
                    .background(Color.black.opacity(0.82), in: Capsule())
                    .padding(.bottom, 18)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .background(
            Group {
                NavigationLink(
                    destination: remotePlaylistDestination,
                    isActive: Binding(
                        get: { selectedRemotePlaylist != nil },
                        set: { active in
                            if !active { selectedRemotePlaylist = nil }
                        }
                    ),
                    label: { EmptyView() }
                )

                NavigationLink(
                    destination: localPlaylistDestination,
                    isActive: Binding(
                        get: { selectedLocalPlaylist != nil },
                        set: { active in
                            if !active { selectedLocalPlaylist = nil }
                        }
                    ),
                    label: { EmptyView() }
                )

                NavigationLink(
                    destination: MusicPlaylistDetailView(
                        mode: .favorites,
                        onShowToast: showToast
                    ),
                    isActive: $navigateToFavoritesDetail,
                    label: { EmptyView() }
                )
            }
            .hidden()
        )
        .sheet(isPresented: $showingImportSheet) {
            PlaylistImportSheet(
                platform: $platform,
                inputText: $importInputText,
                isSubmitting: isImportingPlaylist,
                errorText: importErrorText,
                onImport: { rawInput in
                    Task {
                        await importAndSavePlaylist(from: rawInput)
                    }
                }
            )
            .onDisappear {
                importErrorText = nil
            }
        }
        .sheet(isPresented: $showingCreatePlaylistSheet) {
            CreatePlaylistSheet(titleText: "新建歌单", placeholder: "输入歌单名称", initialName: "") { name in
                Task {
                    if let created = await player.createPlaylist(name: name) {
                        showToast("已创建歌单「\(created.name)」")
                        activeTab = .mine
                    }
                }
            }
        }
        .sheet(item: $renamingPlaylist) { target in
            CreatePlaylistSheet(titleText: "重命名歌单", placeholder: "输入新的歌单名称", initialName: target.name) { newName in
                Task {
                    await player.renamePlaylist(target.id, name: newName)
                    showToast("歌单已重命名为「\(newName)」")
                }
            }
        }
        .sheet(item: $trackForPlaylistPicker) { track in
            AddTrackToPlaylistSheet(track: track) { message in
                showToast(message)
            }
        }
        .task {
            await loadFavorites()
            await player.refreshPlaylists()
            if recommendedPlaylists.isEmpty && recommendedNewSongs.isEmpty {
                await loadRecommendations()
            }
        }
        .onChange(of: player.favoriteIDs) { _ in
            Task { await loadFavorites() }
        }
    }

    // MARK: - Netease Cloud Music Top Search Bar

    private var neteaseTopSearchBar: some View {
        HStack(spacing: 10) {
            Menu {
                Section("音乐搜索平台") {
                    ForEach(MetingPlatform.allCases) { item in
                        Button {
                            platform = item
                        } label: {
                            if item == platform {
                                Label(item.displayName, systemImage: "checkmark")
                            } else {
                                Text(item.displayName)
                            }
                        }
                    }
                }

                Section("Meting 播放音质 (br)") {
                    ForEach(MetingAudioQuality.allCases) { q in
                        Button {
                            player.audioQuality = q
                            showToast("已切换播放音质：\(q.displayName)")
                        } label: {
                            if player.audioQuality == q {
                                Label(q.displayName, systemImage: "checkmark")
                            } else {
                                Text(q.displayName)
                            }
                        }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Circle()
                        .fill(MusicTheme.neteaseRed)
                        .frame(width: 8, height: 8)
                    Text(platform.shortName)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundColor(.primary)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundColor(.secondary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7.5)
                .background(AppTheme.card, in: Capsule())
                .overlay(Capsule().stroke(AppTheme.hairline, lineWidth: 0.8))
            }

            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 13.5))
                    .foregroundColor(.secondary)

                TextField("搜索歌曲、歌手或粘贴歌单链接", text: $searchQuery)
                    .font(.system(size: 13.5))
                    .submitLabel(.search)
                    .onSubmit {
                        handleSearchSubmit()
                    }

                if !searchQuery.isEmpty || isSearchMode {
                    Button {
                        searchQuery = ""
                        isSearchMode = false
                        searchResults = []
                        searchError = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 14))
                            .foregroundColor(.secondary)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7.5)
            .background(AppTheme.card, in: Capsule())
            .overlay(Capsule().stroke(AppTheme.hairline, lineWidth: 0.8))

            Button {
                showingImportSheet = true
            } label: {
                Image(systemName: "link.badge.plus")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundColor(.primary)
                    .frame(width: 32, height: 32)
            }
            .accessibilityLabel("导入歌单")

            Button {
                showingCreatePlaylistSheet = true
            } label: {
                Image(systemName: "plus.circle")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundColor(.primary)
                    .frame(width: 32, height: 32)
            }
            .accessibilityLabel("新建歌单")
        }
        .padding(.horizontal, 14)
        .padding(.top, 10)
        .padding(.bottom, 8)
    }

    // MARK: - Netease Channel Tab Strip

    private var neteaseTabStrip: some View {
        HStack(spacing: 24) {
            ForEach(NeteaseMainTab.allCases) { tab in
                let isSelected = activeTab == tab
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        activeTab = tab
                    }
                } label: {
                    VStack(spacing: 5) {
                        Text(tab.rawValue)
                            .font(.system(size: isSelected ? 17 : 15.5, weight: isSelected ? .bold : .medium))
                            .foregroundColor(isSelected ? .primary : .secondary)

                        Capsule()
                            .fill(isSelected ? MusicTheme.neteaseRed : Color.clear)
                            .frame(width: 20, height: 3)
                    }
                }
                .buttonStyle(.plain)
            }

            Spacer()

            Text(player.audioQuality.shortBadge)
                .font(.system(size: 10.5, weight: .bold))
                .foregroundColor(MusicTheme.neteaseRed)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(MusicTheme.neteaseRedSoft, in: Capsule())
        }
        .padding(.horizontal, 18)
        .padding(.bottom, 6)
    }

    // MARK: - Tab 1: Netease Recommend Page

    private var recommendTabBody: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                neteaseQuickCardsRow

                if isLoadingRecommend && recommendedPlaylists.isEmpty && recommendedNewSongs.isEmpty {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("正在同步网易云真实推荐...")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 48)
                } else if let recommendError, recommendedPlaylists.isEmpty && recommendedNewSongs.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "wifi.exclamationmark")
                            .font(.title2)
                            .foregroundColor(.secondary)
                        Text(recommendError)
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                        Button("重新获取推荐") {
                            Task { await loadRecommendations() }
                        }
                        .buttonStyle(.bordered)
                        .tint(MusicTheme.neteaseRed)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 36)
                } else {
                    if !recommendedPlaylists.isEmpty {
                        recommendedPlaylistsSection
                    }

                    if !recommendedNewSongs.isEmpty {
                        recommendedNewSongsSection
                    }

                    if !toplists.isEmpty {
                        featuredChartsStripSection
                    }
                }
            }
            .padding(.top, 8)
            .padding(.bottom, 26)
        }
        .refreshable {
            await loadRecommendations()
        }
    }

    private var neteaseQuickCardsRow: some View {
        let dayOfMonth = Calendar.current.component(.day, from: Date())

        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                // 每日推荐卡片
                Button {
                    if let first = recommendedNewSongs.first {
                        player.play(track: first, in: recommendedNewSongs)
                        showToast("正在播放每日推荐新歌")
                    } else {
                        Task { await loadRecommendations() }
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            ZStack {
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(Color.white.opacity(0.2))
                                    .frame(width: 34, height: 34)
                                Text("\(dayOfMonth)")
                                    .font(.system(size: 16, weight: .bold).monospacedDigit())
                                    .foregroundColor(.white)
                            }
                            Spacer()
                            Image(systemName: "play.circle.fill")
                                .font(.title3)
                                .foregroundColor(.white.opacity(0.92))
                        }

                        Spacer(minLength: 0)

                        Text("每日推荐")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundColor(.white)
                        Text(recommendedNewSongs.first?.name ?? "网易云实时推荐")
                            .font(.system(size: 11))
                            .foregroundColor(.white.opacity(0.85))
                            .lineLimit(1)
                    }
                    .padding(12)
                    .frame(width: 142, height: 102)
                    .background(
                        LinearGradient(
                            colors: [MusicTheme.neteaseRed, Color(red: 196.0 / 255.0, green: 42.0 / 255.0, blue: 47.0 / 255.0)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                    )
                }
                .buttonStyle(.plain)

                // 飙升榜卡片
                Button {
                    if let surge = toplists.first {
                        selectedRemotePlaylist = PlaylistRouteTarget(
                            id: surge.id,
                            platform: .netease,
                            title: surge.name,
                            coverURL: surge.coverURL,
                            subtitle: surge.updateFrequency
                        )
                    } else {
                        activeTab = .toplists
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Image(systemName: "flame.fill")
                                .font(.system(size: 17, weight: .bold))
                                .foregroundColor(.white)
                                .frame(width: 34, height: 34)
                                .background(Color.white.opacity(0.18), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.bold))
                                .foregroundColor(.white.opacity(0.85))
                        }

                        Spacer(minLength: 0)

                        Text(toplists.first?.name ?? "热歌飙升榜")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundColor(.white)
                            .lineLimit(1)
                        Text("全网热度实时同步")
                            .font(.system(size: 11))
                            .foregroundColor(.white.opacity(0.82))
                            .lineLimit(1)
                    }
                    .padding(12)
                    .frame(width: 142, height: 102)
                    .background(
                        LinearGradient(
                            colors: [Color(red: 58.0 / 255.0, green: 44.0 / 255.0, blue: 56.0 / 255.0), Color(red: 28.0 / 255.0, green: 25.0 / 255.0, blue: 32.0 / 255.0)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                    )
                }
                .buttonStyle(.plain)

                // 红心收藏卡片
                Button {
                    activeTab = .mine
                } label: {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Image(systemName: "heart.fill")
                                .font(.system(size: 16, weight: .bold))
                                .foregroundColor(MusicTheme.neteaseRed)
                                .frame(width: 34, height: 34)
                                .background(MusicTheme.neteaseRedSoft, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            Spacer()
                            Text("\(favoriteTracks.count)")
                                .font(.caption.weight(.bold).monospacedDigit())
                                .foregroundColor(.secondary)
                        }

                        Spacer(minLength: 0)

                        Text("我喜欢的音乐")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundColor(.primary)
                            .lineLimit(1)
                        Text("自建歌单 · 导入管理")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                    .padding(12)
                    .frame(width: 142, height: 102)
                    .background(AppTheme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(AppTheme.hairline, lineWidth: 0.8)
                    )
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)
        }
    }

    private var recommendedPlaylistsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("推荐歌单")
                    .font(.system(size: 17, weight: .bold))
                Spacer()
                Button {
                    Task { await loadRecommendations() }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.system(size: 11, weight: .semibold))
                        Text("刷新")
                            .font(.caption.weight(.medium))
                    }
                    .foregroundColor(.secondary)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(recommendedPlaylists) { item in
                        Button {
                            selectedRemotePlaylist = PlaylistRouteTarget(
                                id: item.id,
                                platform: .netease,
                                title: item.name,
                                coverURL: item.coverURL,
                                subtitle: item.copywriter.isEmpty ? "网易云精选推荐歌单" : item.copywriter
                            )
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                ZStack(alignment: .topTrailing) {
                                    RemoteCoverImage(urlString: item.coverURL, cornerRadius: 12)
                                        .frame(width: 116, height: 116)

                                    if item.playCount > 0 {
                                        HStack(spacing: 3) {
                                            Image(systemName: "play.fill")
                                                .font(.system(size: 8))
                                            Text(formatPlayCount(item.playCount))
                                                .font(.system(size: 10, weight: .semibold))
                                        }
                                        .foregroundColor(.white)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 3)
                                        .background(Color.black.opacity(0.48), in: Capsule())
                                        .padding(6)
                                    }
                                }

                                Text(item.name)
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundColor(.primary)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                                    .frame(width: 116, alignment: .leading)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    private var recommendedNewSongsSection: some View {
        let columns = chunkTracks(recommendedNewSongs, size: 3)

        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Text("推荐好歌")
                    .font(.system(size: 17, weight: .bold))

                Button {
                    if let first = recommendedNewSongs.first {
                        player.play(track: first, in: recommendedNewSongs)
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "play.fill")
                            .font(.system(size: 9))
                        Text("播放")
                            .font(.caption.weight(.semibold))
                    }
                    .foregroundColor(.primary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4.5)
                    .background(AppTheme.card, in: Capsule())
                    .overlay(Capsule().stroke(AppTheme.hairline, lineWidth: 0.8))
                }
                .buttonStyle(.plain)

                Spacer()
            }
            .padding(.horizontal, 16)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(Array(columns.enumerated()), id: \.offset) { _, group in
                        VStack(spacing: 10) {
                            ForEach(group) { track in
                                compactNeteaseSongCell(track: track, queue: recommendedNewSongs)
                            }
                        }
                        .frame(width: 306)
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    private func compactNeteaseSongCell(track: MusicTrack, queue: [MusicTrack]) -> some View {
        let isCurrent = player.currentTrack?.id == track.id
        let isFav = player.isFavorite(track)

        return HStack(spacing: 10) {
            Button {
                if isCurrent {
                    NotificationCenter.default.post(name: Notification.Name("QFOpenFullMusicPlayer"), object: nil)
                } else {
                    player.play(track: track, in: queue)
                }
            } label: {
                HStack(spacing: 10) {
                    ZStack {
                        RemoteCoverImage(urlString: track.albumPic, cornerRadius: 8)
                            .frame(width: 50, height: 50)

                        if isCurrent {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color.black.opacity(0.38))
                                .frame(width: 50, height: 50)
                            Image(systemName: player.isPlaying ? "waveform" : "play.fill")
                                .font(.caption.weight(.bold))
                                .foregroundColor(.white)
                        }
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        Text(track.name)
                            .font(.system(size: 14.5, weight: isCurrent ? .bold : .medium))
                            .foregroundColor(isCurrent ? MusicTheme.neteaseRed : .primary)
                            .lineLimit(1)

                        HStack(spacing: 5) {
                            Text(player.audioQuality.shortBadge)
                                .font(.system(size: 9, weight: .bold))
                                .foregroundColor(MusicTheme.neteaseRed)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 3)
                                        .stroke(MusicTheme.neteaseRed.opacity(0.6), lineWidth: 0.7)
                                )

                            Text(track.artist)
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                        }
                    }

                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                Task { await player.toggleFavorite(track) }
            } label: {
                Image(systemName: isFav ? "heart.fill" : "heart")
                    .font(.system(size: 14))
                    .foregroundColor(isFav ? MusicTheme.neteaseRed : .secondary.opacity(0.7))
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)

            Button {
                trackForPlaylistPicker = track
            } label: {
                Image(systemName: "plus.circle")
                    .font(.system(size: 15))
                    .foregroundColor(.secondary)
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(AppTheme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(AppTheme.hairline, lineWidth: 0.6)
        )
    }

    private var featuredChartsStripSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("官方热榜")
                    .font(.system(size: 17, weight: .bold))
                Spacer()
                Button("全部榜单") {
                    activeTab = .toplists
                }
                .font(.caption.weight(.medium))
                .foregroundColor(MusicTheme.neteaseRed)
            }
            .padding(.horizontal, 16)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 12) {
                    ForEach(toplists.prefix(6)) { chart in
                        Button {
                            selectedRemotePlaylist = PlaylistRouteTarget(
                                id: chart.id,
                                platform: .netease,
                                title: chart.name,
                                coverURL: chart.coverURL,
                                subtitle: chart.updateFrequency
                            )
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                RemoteCoverImage(urlString: chart.coverURL, cornerRadius: 12)
                                    .frame(width: 108, height: 108)
                                Text(chart.name)
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundColor(.primary)
                                    .lineLimit(1)
                                    .frame(width: 108, alignment: .leading)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    // MARK: - Tab 2: Netease Toplists

    private var toplistsTabBody: some View {
        ScrollView {
            LazyVStack(spacing: 12) {
                if toplists.isEmpty && isLoadingRecommend {
                    ProgressView("正在加载网易云榜单...")
                        .padding(.top, 70)
                } else if toplists.isEmpty {
                    VStack(spacing: 10) {
                        Text("暂无榜单数据")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                        Button("重试") {
                            Task { await loadRecommendations() }
                        }
                        .buttonStyle(.bordered)
                        .tint(MusicTheme.neteaseRed)
                    }
                    .padding(.top, 60)
                } else {
                    ForEach(toplists) { chart in
                        Button {
                            selectedRemotePlaylist = PlaylistRouteTarget(
                                id: chart.id,
                                platform: .netease,
                                title: chart.name,
                                coverURL: chart.coverURL,
                                subtitle: chart.description.isEmpty ? chart.updateFrequency : chart.description
                            )
                        } label: {
                            HStack(spacing: 14) {
                                RemoteCoverImage(urlString: chart.coverURL, cornerRadius: 12)
                                    .frame(width: 72, height: 72)

                                VStack(alignment: .leading, spacing: 5) {
                                    HStack {
                                        Text(chart.name)
                                            .font(.system(size: 16, weight: .bold))
                                            .foregroundColor(.primary)
                                        Spacer()
                                        Text(chart.updateFrequency)
                                            .font(.caption2.weight(.medium))
                                            .foregroundColor(MusicTheme.neteaseRed)
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 3)
                                            .background(MusicTheme.neteaseRedSoft, in: Capsule())
                                    }

                                    Text(chart.description.isEmpty ? "网易云音乐官方权威榜单" : chart.description)
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                        .lineLimit(2)
                                }
                            }
                            .padding(12)
                            .background(AppTheme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .stroke(AppTheme.hairline, lineWidth: 0.8)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 26)
        }
        .refreshable {
            await loadRecommendations()
        }
    }

    // MARK: - Tab 3: Netease "我的" (Favorites + Custom / Imported Playlists)

    private var mineTabBody: some View {
        let filteredPlaylists: [MusicPlaylist] = {
            switch playlistFilter {
            case .all:
                return player.playlists
            case .custom:
                return player.playlists.filter { $0.sourcePlaylistId == nil }
            case .imported:
                return player.playlists.filter { $0.sourcePlaylistId != nil }
            }
        }()

        return ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                // 1. 我喜欢的音乐 置顶卡片
                HStack(spacing: 14) {
                    Button {
                        navigateToFavoritesDetail = true
                    } label: {
                        HStack(spacing: 14) {
                            ZStack {
                                if let firstCover = favoriteTracks.first?.albumPic, !firstCover.isEmpty {
                                    RemoteCoverImage(urlString: firstCover, cornerRadius: 12)
                                        .frame(width: 60, height: 60)
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .fill(Color.black.opacity(0.42))
                                        .frame(width: 60, height: 60)
                                } else {
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .fill(
                                            LinearGradient(
                                                colors: [MusicTheme.neteaseRed, Color(red: 185.0 / 255.0, green: 36.0 / 255.0, blue: 42.0 / 255.0)],
                                                startPoint: .topLeading,
                                                endPoint: .bottomTrailing
                                            )
                                        )
                                        .frame(width: 60, height: 60)
                                }
                                Image(systemName: "heart.fill")
                                    .font(.title3)
                                    .foregroundColor(.white)
                            }

                            VStack(alignment: .leading, spacing: 4) {
                                Text("我喜欢的音乐")
                                    .font(.system(size: 16, weight: .bold))
                                    .foregroundColor(.primary)
                                Text("\(favoriteTracks.count) 首")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }

                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    Button {
                        if let first = favoriteTracks.first {
                            player.play(track: first, in: favoriteTracks)
                        } else {
                            navigateToFavoritesDetail = true
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "play.fill")
                                .font(.caption2)
                            Text("心动播放")
                                .font(.caption.weight(.semibold))
                        }
                        .foregroundColor(MusicTheme.neteaseRed)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(MusicTheme.neteaseRedSoft, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
                .padding(14)
                .background(AppTheme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(AppTheme.hairline, lineWidth: 0.8)
                )

                // 2. 自建 / 导入歌单管理栏
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 10) {
                        ForEach(LocalPlaylistFilter.allCases) { filter in
                            let selected = playlistFilter == filter
                            Button {
                                playlistFilter = filter
                            } label: {
                                Text(filter.rawValue)
                                    .font(.system(size: 13, weight: selected ? .semibold : .regular))
                                    .foregroundColor(selected ? .primary : .secondary)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .background(selected ? AppTheme.card : Color.clear, in: Capsule())
                                    .overlay(
                                        Capsule().stroke(selected ? AppTheme.hairline : Color.clear, lineWidth: 0.8)
                                    )
                            }
                            .buttonStyle(.plain)
                        }

                        Spacer()

                        Button {
                            showingCreatePlaylistSheet = true
                        } label: {
                            Label("新建", systemImage: "plus")
                                .font(.caption.weight(.semibold))
                                .foregroundColor(MusicTheme.neteaseRed)
                        }
                        .buttonStyle(.plain)

                        Button {
                            showingImportSheet = true
                        } label: {
                            Label("导入", systemImage: "square.and.arrow.down")
                                .font(.caption.weight(.semibold))
                                .foregroundColor(.primary)
                        }
                        .buttonStyle(.plain)
                    }

                    if filteredPlaylists.isEmpty {
                        VStack(spacing: 12) {
                            Image(systemName: "music.note.list")
                                .font(.system(size: 32, weight: .light))
                                .foregroundColor(.secondary)
                            Text("暂无歌单")
                                .font(.headline)
                            Text("你可以创建自己的本地歌单，或粘贴网易云/QQ歌单分享链接导入")
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 20)

                            HStack(spacing: 12) {
                                Button("新建歌单") {
                                    showingCreatePlaylistSheet = true
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(MusicTheme.neteaseRed)

                                Button("导入歌单") {
                                    showingImportSheet = true
                                }
                                .buttonStyle(.bordered)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 34)
                        .background(AppTheme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .stroke(AppTheme.hairline, lineWidth: 0.8)
                        )
                    } else {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(filteredPlaylists.enumerated()), id: \.element.id) { index, playlist in
                                localPlaylistRow(playlist)
                                if index < filteredPlaylists.count - 1 {
                                    Divider().padding(.leading, 82)
                                }
                            }
                        }
                        .background(AppTheme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .stroke(AppTheme.hairline, lineWidth: 0.8)
                        )
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 26)
        }
    }

    private func localPlaylistRow(_ playlist: MusicPlaylist) -> some View {
        let count = player.playlistTrackCounts[playlist.id] ?? 0
        return HStack(spacing: 12) {
            Button {
                selectedLocalPlaylist = playlist
            } label: {
                HStack(spacing: 12) {
                    RemoteCoverImage(urlString: playlist.coverURL, cornerRadius: 10)
                        .frame(width: 56, height: 56)

                    VStack(alignment: .leading, spacing: 4) {
                        Text(playlist.name)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(.primary)
                            .lineLimit(1)

                        HStack(spacing: 6) {
                            Text("\(count) 首")
                                .font(.caption)
                                .foregroundColor(.secondary)

                            if let server = playlist.sourceServer {
                                Text("\(MetingPlatform(rawValue: server)?.shortName ?? server)导入")
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundColor(MusicTheme.neteaseRed)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1.5)
                                    .background(MusicTheme.neteaseRedSoft, in: Capsule())
                            }
                        }
                    }

                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Menu {
                Button {
                    renamingPlaylist = playlist
                } label: {
                    Label("重命名歌单", systemImage: "pencil")
                }

                Button(role: .destructive) {
                    Task {
                        await player.deletePlaylist(playlist.id)
                        showToast("已删除歌单「\(playlist.name)」")
                    }
                } label: {
                    Label("删除歌单", systemImage: "trash")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .frame(width: 32, height: 32)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    // MARK: - Search Results Body

    private var searchResultBody: some View {
        Group {
            if isSearching {
                Spacer()
                ProgressView("正在搜索...")
                Spacer()
            } else if let searchError {
                Spacer()
                VStack(spacing: 10) {
                    Image(systemName: "magnifyingglass")
                        .font(.title2)
                        .foregroundColor(.secondary)
                    Text(searchError)
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                    Button("返回推荐") {
                        searchQuery = ""
                        isSearchMode = false
                    }
                    .buttonStyle(.bordered)
                }
                .padding(.horizontal, 28)
                Spacer()
            } else {
                ScrollView {
                    VStack(spacing: 12) {
                        HStack {
                            Text("\(platform.shortName)搜索结果 · \(searchResults.count) 首")
                                .font(.caption.weight(.medium))
                                .foregroundColor(.secondary)
                            Spacer()
                            if let first = searchResults.first {
                                Button {
                                    player.play(track: first, in: searchResults)
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: "play.fill").font(.caption2)
                                        Text("播放全部").font(.caption.weight(.semibold))
                                    }
                                    .foregroundColor(MusicTheme.neteaseRed)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .background(MusicTheme.neteaseRedSoft, in: Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 16)

                        LazyVStack(spacing: 0) {
                            ForEach(Array(searchResults.enumerated()), id: \.element.id) { index, track in
                                MusicTrackRow(
                                    track: track,
                                    index: index,
                                    queue: searchResults,
                                    onAddToPlaylist: { trackForPlaylistPicker = track },
                                    onShowToast: showToast
                                )
                                if index < searchResults.count - 1 {
                                    Divider().padding(.leading, 72)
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
                    .padding(.top, 8)
                    .padding(.bottom, 26)
                }
            }
        }
    }

    @ViewBuilder
    private var remotePlaylistDestination: some View {
        if let target = selectedRemotePlaylist {
            MusicPlaylistDetailView(
                mode: .remote(
                    id: target.id,
                    platform: target.platform,
                    title: target.title,
                    coverURL: target.coverURL,
                    subtitle: target.subtitle
                ),
                onShowToast: showToast
            )
        }
    }

    @ViewBuilder
    private var localPlaylistDestination: some View {
        if let playlist = selectedLocalPlaylist {
            MusicPlaylistDetailView(
                mode: .local(playlist),
                onShowToast: showToast
            )
        }
    }

    // MARK: - Actions

    private func loadRecommendations() async {
        isLoadingRecommend = true
        recommendError = nil

        do {
            let bundle = try await MetingService.shared.fetchNeteaseRecommendations()
            recommendedPlaylists = bundle.playlists
            recommendedNewSongs = bundle.newSongs
            toplists = bundle.toplists
            if bundle.playlists.isEmpty && bundle.newSongs.isEmpty && bundle.toplists.isEmpty {
                recommendError = "暂时未能获取到网易云推荐数据"
            }
        } catch {
            recommendError = error.localizedDescription
        }

        isLoadingRecommend = false
    }

    private func handleSearchSubmit() {
        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        if trimmed.contains("http") || trimmed.contains("163cn.tv") || trimmed.contains("playlist") ||
            (trimmed.count >= 6 && trimmed.allSatisfy(\.isNumber)) {
            Task {
                await importAndSavePlaylist(from: trimmed)
            }
            return
        }

        isSearchMode = true
        isSearching = true
        searchError = nil

        Task {
            do {
                let tracks = try await MetingService.shared.search(keyword: trimmed, platform: platform)
                searchResults = tracks
                if tracks.isEmpty {
                    searchError = MetingError.emptyResults.localizedDescription
                }
            } catch {
                searchResults = []
                searchError = error.localizedDescription
            }
            isSearching = false
        }
    }

    private func importAndSavePlaylist(from rawInput: String) async {
        isImportingPlaylist = true
        importErrorText = nil
        do {
            let result = try await MetingService.shared.importPlaylist(
                from: rawInput,
                fallbackPlatform: platform
            )
            platform = result.platform
            showingImportSheet = false
            importInputText = ""

            if result.tracks.isEmpty {
                showToast("歌单解析成功但暂无可播放曲目")
                isImportingPlaylist = false
                return
            }

            if let saved = await player.saveImportedPlaylist(
                title: result.title,
                coverURL: result.coverURL,
                server: result.platform,
                playlistId: result.playlistId,
                tracks: result.tracks
            ) {
                activeTab = .mine
                isSearchMode = false
                try? await Task.sleep(nanoseconds: 250_000_000)
                selectedLocalPlaylist = saved
                showToast("已导入「\(saved.name)」（\(result.tracks.count) 首）")
            }
        } catch {
            importErrorText = error.localizedDescription
            if !showingImportSheet {
                showToast(error.localizedDescription)
            }
        }
        isImportingPlaylist = false
    }

    private func loadFavorites() async {
        do {
            favoriteTracks = try await DatabaseManager.shared.read { db in
                try MusicTrack
                    .filter(MusicTrack.Columns.isFavorite == true)
                    .order(MusicTrack.Columns.addedAt.desc)
                    .fetchAll(db)
            }
        } catch {
            favoriteTracks = []
        }
    }

    private func showToast(_ text: String) {
        withAnimation(.easeInOut(duration: 0.2)) {
            toastText = text
        }
        toastDismissTask?.cancel()
        toastDismissTask = Task {
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.2)) {
                toastText = nil
            }
        }
    }

    private func formatPlayCount(_ count: Int64) -> String {
        if count >= 100_000_000 {
            return String(format: "%.1f亿", Double(count) / 100_000_000.0)
        }
        if count >= 10_000 {
            return "\(count / 10_000)万"
        }
        return "\(count)"
    }

    private func chunkTracks(_ items: [MusicTrack], size: Int) -> [[MusicTrack]] {
        guard size > 0, !items.isEmpty else { return [] }
        return stride(from: 0, to: items.count, by: size).map { idx in
            Array(items[idx..<min(idx + size, items.count)])
        }
    }
}

// MARK: - Playlist Detail Page (Remote Netease / Local Custom / Favorites)

private struct PlaylistRouteTarget: Identifiable, Hashable {
    let id: String
    let platform: MetingPlatform
    let title: String
    let coverURL: String
    let subtitle: String
}

private enum MusicPlaylistDetailMode {
    case remote(id: String, platform: MetingPlatform, title: String, coverURL: String, subtitle: String)
    case local(MusicPlaylist)
    case favorites
}

private struct MusicPlaylistDetailView: View {
    let mode: MusicPlaylistDetailMode
    let onShowToast: (String) -> Void

    @ObservedObject private var player = AudioPlayerManager.shared
    @State private var tracks: [MusicTrack] = []
    @State private var playlistTitle: String = ""
    @State private var coverURL: String = ""
    @State private var subtitleText: String = ""
    @State private var isLoading: Bool = true
    @State private var errorMessage: String?
    @State private var trackForPicker: MusicTrack?

    private var playlistMemoryKey: String {
        switch mode {
        case .remote(let id, let platform, _, _, _):
            return "remote_\(platform.rawValue)_\(id)"
        case .local(let playlist):
            return "local_\(playlist.id)"
        case .favorites:
            return "favorites"
        }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                headerBanner

                if isLoading {
                    ProgressView("正在加载歌单曲目...")
                        .padding(.top, 50)
                } else if let errorMessage, tracks.isEmpty {
                    VStack(spacing: 10) {
                        Text(errorMessage)
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                        Button("重试") {
                            Task { await loadTracks() }
                        }
                        .buttonStyle(.bordered)
                    }
                    .padding(.top, 40)
                } else if tracks.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "music.note")
                            .font(.title2)
                            .foregroundColor(.secondary)
                        Text("歌单暂时还没有歌曲")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    }
                    .padding(.top, 48)
                } else {
                    HStack(spacing: 8) {
                        Button {
                            if let first = tracks.first {
                                player.play(track: first, in: tracks, playlistKey: playlistMemoryKey)
                            }
                        } label: {
                            HStack(spacing: 7) {
                                Image(systemName: "play.circle.fill")
                                    .font(.title3)
                                    .foregroundColor(MusicTheme.neteaseRed)
                                Text("播放全部")
                                    .font(.system(size: 15, weight: .bold))
                                    .foregroundColor(.primary)
                                Text("(\(tracks.count))")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        }
                        .buttonStyle(.plain)

                        Spacer(minLength: 6)

                        if let memory = player.memory(forPlaylistKey: playlistMemoryKey),
                           let savedTrack = tracks.first(where: { $0.id == memory.trackId }) {
                            HStack(spacing: 5) {
                                Button {
                                    player.play(
                                        track: savedTrack,
                                        in: tracks,
                                        playlistKey: playlistMemoryKey,
                                        initialPosition: memory.positionSeconds
                                    )
                                    let posSuffix = memory.positionSeconds >= 1 ? " · \(formatMemoryTime(memory.positionSeconds))" : ""
                                    onShowToast("续播「\(savedTrack.name)」\(posSuffix)")
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: "clock.arrow.circlepath")
                                            .font(.system(size: 10.5, weight: .semibold))
                                        Text(memory.positionSeconds >= 1 ? "续播 \(formatMemoryTime(memory.positionSeconds))" : "续播上次")
                                            .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                                    }
                                    .foregroundColor(MusicTheme.neteaseRed)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 5)
                                    .background(MusicTheme.neteaseRedSoft, in: Capsule())
                                }
                                .buttonStyle(.plain)

                                Button {
                                    player.clearMemory(forPlaylistKey: playlistMemoryKey)
                                    onShowToast("已清除此歌单播放记忆")
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 9.5, weight: .bold))
                                        .foregroundColor(.secondary)
                                        .frame(width: 22, height: 22)
                                        .background(Color.secondary.opacity(0.12), in: Circle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("清除此歌单播放记忆")
                            }
                        }
                    }
                    .padding(.horizontal, 16)

                    LazyVStack(spacing: 0) {
                        ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                            MusicTrackRow(
                                track: track,
                                index: index,
                                queue: tracks,
                                playlistKey: playlistMemoryKey,
                                onAddToPlaylist: { trackForPicker = track },
                                onRemoveFromPlaylist: removeHandler(for: track),
                                onShowToast: onShowToast
                            )
                            if index < tracks.count - 1 {
                                Divider().padding(.leading, 72)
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
            }
            .padding(.bottom, 28)
        }
        .background(AppTheme.canvas.ignoresSafeArea())
        .navigationTitle(playlistTitle.isEmpty ? "歌单" : playlistTitle)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $trackForPicker) { track in
            AddTrackToPlaylistSheet(track: track, onComplete: onShowToast)
        }
        .task {
            await loadTracks()
        }
        .onChange(of: player.favoriteIDs) { _ in
            if case .favorites = mode {
                Task { await loadTracks() }
            }
        }
    }

    private var headerBanner: some View {
        HStack(spacing: 14) {
            RemoteCoverImage(urlString: coverURL, cornerRadius: 14)
                .frame(width: 96, height: 96)

            VStack(alignment: .leading, spacing: 6) {
                Text(playlistTitle)
                    .font(.system(size: 17, weight: .bold))
                    .foregroundColor(.primary)
                    .lineLimit(2)

                if !subtitleText.isEmpty {
                    Text(subtitleText)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(2)
                }

                HStack(spacing: 8) {
                    if case .remote(let remoteId, let platform, _, _, _) = mode, !tracks.isEmpty {
                        Button {
                            Task {
                                if let saved = await player.saveImportedPlaylist(
                                    title: playlistTitle,
                                    coverURL: coverURL,
                                    server: platform,
                                    playlistId: remoteId,
                                    tracks: tracks
                                ) {
                                    onShowToast("已收藏到我的歌单「\(saved.name)」")
                                }
                            }
                        } label: {
                            Label("收藏歌单", systemImage: "folder.badge.plus")
                                .font(.caption.weight(.semibold))
                                .foregroundColor(.white)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(MusicTheme.neteaseRed, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    } else if case .local(let localPlaylist) = mode,
                              let sourceId = localPlaylist.sourcePlaylistId,
                              let serverRaw = localPlaylist.sourceServer,
                              let platform = MetingPlatform(rawValue: serverRaw) {
                        Button {
                            Task {
                                if let updated = try? await MetingService.shared.importPlaylist(
                                    from: sourceId,
                                    fallbackPlatform: platform
                                ), !updated.tracks.isEmpty {
                                    _ = await player.saveImportedPlaylist(
                                        title: localPlaylist.name,
                                        coverURL: updated.coverURL.isEmpty ? localPlaylist.coverURL : updated.coverURL,
                                        server: platform,
                                        playlistId: sourceId,
                                        tracks: updated.tracks
                                    )
                                    tracks = updated.tracks
                                    onShowToast("已同步最新歌单曲目（\(updated.tracks.count) 首）")
                                }
                            }
                        } label: {
                            Label("同步最新", systemImage: "arrow.triangle.2.circlepath")
                                .font(.caption.weight(.semibold))
                                .foregroundColor(MusicTheme.neteaseRed)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(MusicTheme.neteaseRedSoft, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Spacer(minLength: 0)
        }
        .padding(16)
        .background(AppTheme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(AppTheme.hairline, lineWidth: 0.8)
        )
        .padding(.horizontal, 16)
        .padding(.top, 10)
    }

    private func removeHandler(for track: MusicTrack) -> (() -> Void)? {
        switch mode {
        case .local(let playlist):
            return {
                Task {
                    await player.removeTrack(trackId: track.id, fromPlaylistId: playlist.id)
                    tracks.removeAll { $0.id == track.id }
                    onShowToast("已从歌单移出「\(track.name)」")
                }
            }
        case .favorites:
            return {
                Task {
                    await player.toggleFavorite(track)
                    tracks.removeAll { $0.id == track.id }
                }
            }
        case .remote:
            return nil
        }
    }

    private func loadTracks() async {
        isLoading = true
        errorMessage = nil

        switch mode {
        case .remote(let id, let platform, let title, let cover, let subtitle):
            playlistTitle = title
            coverURL = cover
            subtitleText = subtitle
            do {
                let fetched = try await MetingService.shared.fetchPlaylist(id: id, platform: platform)
                tracks = fetched
                if coverURL.isEmpty, let first = fetched.first?.albumPic {
                    coverURL = first
                }
            } catch {
                errorMessage = error.localizedDescription
            }

        case .local(let playlist):
            playlistTitle = playlist.name
            coverURL = playlist.coverURL
            subtitleText = playlist.sourcePlaylistId != nil ? "外部导入歌单" : "自建歌单"
            let fetched = await player.fetchTracks(forPlaylistId: playlist.id)
            tracks = fetched
            if coverURL.isEmpty, let first = fetched.first?.albumPic {
                coverURL = first
            }

        case .favorites:
            playlistTitle = "我喜欢的音乐"
            subtitleText = "本地红心收藏曲库"
            let fetched = (try? await DatabaseManager.shared.read { db in
                try MusicTrack
                    .filter(MusicTrack.Columns.isFavorite == true)
                    .order(MusicTrack.Columns.addedAt.desc)
                    .fetchAll(db)
            }) ?? []
            tracks = fetched
            coverURL = fetched.first?.albumPic ?? ""
        }

        isLoading = false
    }

    private func formatMemoryTime(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}

// MARK: - Reusable Song Row & Playlist Sheets

private struct MusicTrackRow: View {
    let track: MusicTrack
    let index: Int
    let queue: [MusicTrack]
    var playlistKey: String? = nil
    let onAddToPlaylist: () -> Void
    var onRemoveFromPlaylist: (() -> Void)? = nil
    let onShowToast: (String) -> Void

    @ObservedObject private var player = AudioPlayerManager.shared

    var body: some View {
        let isCurrent = player.currentTrack?.id == track.id
        let isFav = player.isFavorite(track)

        HStack(spacing: 12) {
            Button {
                if isCurrent {
                    NotificationCenter.default.post(name: Notification.Name("QFOpenFullMusicPlayer"), object: nil)
                } else {
                    player.play(track: track, in: queue, playlistKey: playlistKey)
                }
            } label: {
                HStack(spacing: 12) {
                    Text("\(index + 1)")
                        .font(.caption.monospacedDigit().weight(.medium))
                        .foregroundColor(isCurrent ? MusicTheme.neteaseRed : .secondary)
                        .frame(width: 24)

                    RemoteCoverImage(urlString: track.albumPic, cornerRadius: 8)
                        .frame(width: 46, height: 46)

                    VStack(alignment: .leading, spacing: 3) {
                        Text(track.name)
                            .font(.system(size: 15, weight: isCurrent ? .bold : .medium))
                            .foregroundColor(isCurrent ? MusicTheme.neteaseRed : .primary)
                            .lineLimit(1)

                        HStack(spacing: 5) {
                            Text(player.audioQuality.shortBadge)
                                .font(.system(size: 9, weight: .bold))
                                .foregroundColor(MusicTheme.neteaseRed)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 3)
                                        .stroke(MusicTheme.neteaseRed.opacity(0.6), lineWidth: 0.7)
                                )

                            Text(track.artist)
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                        }
                    }

                    Spacer()

                    if isCurrent {
                        Image(systemName: player.isPlaying ? "waveform" : "pause.fill")
                            .font(.subheadline)
                            .foregroundColor(MusicTheme.neteaseRed)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                Task { await player.toggleFavorite(track) }
            } label: {
                Image(systemName: isFav ? "heart.fill" : "heart")
                    .font(.system(size: 15))
                    .foregroundColor(isFav ? MusicTheme.neteaseRed : .secondary.opacity(0.65))
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)

            Menu {
                Button {
                    player.play(track: track, in: queue, playlistKey: playlistKey)
                } label: {
                    Label("立即播放", systemImage: "play.fill")
                }

                Button {
                    player.enqueuePlayNext(track)
                    onShowToast("已添加到下一首播放")
                } label: {
                    Label("下一首播放", systemImage: "text.insert")
                }

                Button {
                    onAddToPlaylist()
                } label: {
                    Label("添加到歌单", systemImage: "text.badge.plus")
                }

                Button {
                    Task { await player.toggleFavorite(track) }
                } label: {
                    Label(isFav ? "取消红心" : "红心收藏", systemImage: isFav ? "heart.slash" : "heart")
                }

                if let onRemoveFromPlaylist {
                    Divider()
                    Button(role: .destructive) {
                        onRemoveFromPlaylist()
                    } label: {
                        Label("从本列表移除", systemImage: "trash")
                    }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 14))
                    .foregroundColor(.secondary)
                    .frame(width: 28, height: 28)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }
}

struct AddTrackToPlaylistSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var player = AudioPlayerManager.shared

    let track: MusicTrack
    let onComplete: (String) -> Void

    @State private var newPlaylistName: String = ""
    @State private var showingInlineCreate: Bool = false

    var body: some View {
        NavigationView {
            List {
                Section {
                    HStack(spacing: 10) {
                        RemoteCoverImage(urlString: track.albumPic, cornerRadius: 8)
                            .frame(width: 42, height: 42)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(track.name)
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                            Text(track.artist)
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                        }
                    }
                }

                Section {
                    if showingInlineCreate {
                        HStack {
                            TextField("输入新歌单名称", text: $newPlaylistName)
                            Button("创建并加入") {
                                let name = newPlaylistName.trimmingCharacters(in: .whitespacesAndNewlines)
                                guard !name.isEmpty else { return }
                                Task {
                                    if let created = await player.createPlaylist(name: name, initialTracks: [track]) {
                                        onComplete("已创建「\(created.name)」并加入歌曲")
                                        dismiss()
                                    }
                                }
                            }
                            .font(.caption.weight(.semibold))
                            .foregroundColor(MusicTheme.neteaseRed)
                            .disabled(newPlaylistName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    } else {
                        Button {
                            showingInlineCreate = true
                        } label: {
                            Label("新建歌单并加入", systemImage: "plus.circle.fill")
                                .foregroundColor(MusicTheme.neteaseRed)
                        }
                    }
                }

                Section("选择已有歌单") {
                    if player.playlists.isEmpty {
                        Text("暂无自建歌单，请先在上方新建")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    } else {
                        ForEach(player.playlists) { playlist in
                            Button {
                                Task {
                                    let added = await player.addTracks([track], toPlaylistId: playlist.id)
                                    if added > 0 {
                                        onComplete("已加入歌单「\(playlist.name)」")
                                    } else {
                                        onComplete("歌曲已在「\(playlist.name)」中")
                                    }
                                    dismiss()
                                }
                            } label: {
                                HStack(spacing: 12) {
                                    RemoteCoverImage(urlString: playlist.coverURL, cornerRadius: 8)
                                        .frame(width: 44, height: 44)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(playlist.name)
                                            .font(.body)
                                            .foregroundColor(.primary)
                                            .lineLimit(1)
                                        Text("\(player.playlistTrackCounts[playlist.id] ?? 0) 首")
                                            .font(.caption)
                                            .foregroundColor(.secondary)
                                    }
                                    Spacer()
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("添加到歌单")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .task {
                await player.refreshPlaylists()
            }
        }
    }
}

private struct CreatePlaylistSheet: View {
    @Environment(\.dismiss) private var dismiss
    let titleText: String
    let placeholder: String
    let onConfirm: (String) -> Void

    @State private var name: String

    init(titleText: String, placeholder: String, initialName: String, onConfirm: @escaping (String) -> Void) {
        self.titleText = titleText
        self.placeholder = placeholder
        self.onConfirm = onConfirm
        _name = State(initialValue: initialName)
    }

    var body: some View {
        NavigationView {
            Form {
                Section {
                    TextField(placeholder, text: $name)
                }
            }
            .navigationTitle(titleText)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("确定") {
                        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty else { return }
                        onConfirm(trimmed)
                        dismiss()
                    }
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}

private struct PlaylistImportSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var platform: MetingPlatform
    @Binding var inputText: String
    let isSubmitting: Bool
    let errorText: String?
    let onImport: (String) -> Void

    var body: some View {
        NavigationView {
            Form {
                Section {
                    Picker("默认平台", selection: $platform) {
                        ForEach(MetingPlatform.allCases) { item in
                            Text(item.displayName).tag(item)
                        }
                    }

                    TextField("粘贴歌单分享文案、短链或数字 ID", text: $inputText)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        if let errorText, !errorText.isEmpty {
                            Text(errorText)
                                .foregroundColor(MusicTheme.neteaseRed)
                        }
                        Text("支持网易云 / QQ 音乐完整分享文本、163cn.tv 短链接、歌单链接及纯数字 ID（如 2619366284），导入后自动保存到「我的歌单」。")
                    }
                }
            }
            .navigationTitle("导入歌单")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isSubmitting {
                        ProgressView()
                    } else {
                        Button("导入并保存") {
                            onImport(inputText)
                        }
                        .disabled(inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
        }
    }
}

private struct RemoteCoverImage: View {
    let urlString: String
    var cornerRadius: CGFloat = 10

    var body: some View {
        Group {
            if let url = URL(string: urlString), !urlString.isEmpty {
                AsyncImage(url: url) { phase in
                    switch phase {
                    case .success(let image):
                        image
                            .resizable()
                            .scaledToFill()
                    default:
                        placeholder
                    }
                }
            } else {
                placeholder
            }
        }
        .background(AppTheme.canvas)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .stroke(AppTheme.hairline, lineWidth: 0.5)
        )
    }

    private var placeholder: some View {
        Image(systemName: "music.note")
            .font(.subheadline)
            .foregroundColor(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

#if DEBUG
struct MusicHomeView_Previews: PreviewProvider {
    static var previews: some View {
        MusicHomeView()
    }
}
#endif
