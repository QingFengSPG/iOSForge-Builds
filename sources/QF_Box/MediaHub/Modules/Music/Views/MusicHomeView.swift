import GRDB
import SwiftUI

private enum MusicTabMode: String, CaseIterable, Identifiable {
    case discover = "发现曲库"
    case favorites = "本地收藏"

    var id: String { rawValue }
}

struct MusicHomeView: View {
    @ObservedObject private var player = AudioPlayerManager.shared

    @State private var tabMode: MusicTabMode = .discover
    @State private var platform: MetingPlatform = .netease
    @State private var searchQuery: String = ""
    @State private var searchResults: [MusicTrack] = []
    @State private var favoriteTracks: [MusicTrack] = []
    @State private var resultTitleText: String?

    @State private var isLoading: Bool = false
    @State private var errorMessage: String?

    @State private var showingPlaylistSheet: Bool = false
    @State private var playlistInputText: String = ""

    var body: some View {
        VStack(spacing: 0) {
            QFPageHeader(
                iconName: "headphones",
                title: "音乐",
                subtitle: "\(platform.displayName) · 实时解析"
            ) {
                Menu {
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
                } label: {
                    Image(systemName: "arrow.left.arrow.right.circle")
                }

                Button {
                    showingPlaylistSheet = true
                } label: {
                    Image(systemName: "link.badge.plus")
                }
            }

            // 胶囊切换 + 搜索条
            VStack(spacing: 10) {
                HStack(spacing: 8) {
                    ForEach(MusicTabMode.allCases) { mode in
                        let isSelected = tabMode == mode
                        Button {
                            tabMode = mode
                        } label: {
                            Text(mode.rawValue)
                                .font(.system(size: 13.5, weight: isSelected ? .semibold : .regular))
                                .padding(.horizontal, 14)
                                .padding(.vertical, 6.5)
                                .background(
                                    isSelected ? AppTheme.emeraldSoftFill : AppTheme.card,
                                    in: Capsule()
                                )
                                .overlay(
                                    Capsule().stroke(
                                        isSelected ? AppTheme.emerald : AppTheme.hairline,
                                        lineWidth: isSelected ? 1.0 : 0.8
                                    )
                                )
                                .foregroundColor(isSelected ? AppTheme.emerald : .primary.opacity(0.85))
                        }
                        .buttonStyle(.plain)
                    }

                    Spacer()

                    Text(platform.shortName)
                        .font(.caption.weight(.medium))
                        .foregroundColor(.secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(AppTheme.card, in: Capsule())
                        .overlay(Capsule().stroke(AppTheme.hairline, lineWidth: 0.8))
                }

                if tabMode == .discover {
                    searchInputBar
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 12)

            if tabMode == .discover {
                discoverBody
            } else {
                favoritesBody
            }
        }
        .background(AppTheme.canvas.ignoresSafeArea())
        .sheet(isPresented: $showingPlaylistSheet) {
            PlaylistImportSheet(
                platform: $platform,
                inputText: $playlistInputText,
                onImport: { input in
                    showingPlaylistSheet = false
                    tabMode = .discover
                    Task {
                        await importPlaylist(from: input)
                    }
                }
            )
        }
        .onAppear {
            Task {
                await loadFavorites()
            }
        }
        .onChange(of: player.favoriteIDs) { _ in
            Task {
                await loadFavorites()
            }
        }
    }

    // MARK: - Search Input Bar

    private var searchInputBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.subheadline)
                .foregroundColor(.secondary)

            TextField("搜索歌曲、歌手或粘贴歌单链接", text: $searchQuery)
                .font(.subheadline)
                .submitLabel(.search)
                .onSubmit {
                    handleSearchSubmit()
                }

            if !searchQuery.isEmpty {
                Button {
                    searchQuery = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(AppTheme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(AppTheme.hairline, lineWidth: 0.8)
        )
    }

    // MARK: - Discover & Favorites Bodies

    @ViewBuilder
    private var discoverBody: some View {
        if isLoading {
            Spacer()
            VStack(spacing: 10) {
                ProgressView()
                Text("正在获取曲库...")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            }
            Spacer()
        } else if let errorMessage {
            Spacer()
            VStack(spacing: 10) {
                Image(systemName: "wifi.exclamationmark")
                    .font(.system(size: 32, weight: .light))
                    .foregroundColor(.secondary)
                Text(errorMessage)
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
            }
            Spacer()
        } else if searchResults.isEmpty {
            Spacer()
            VStack(spacing: 12) {
                Image(systemName: "music.note.list")
                    .font(.system(size: 36, weight: .light))
                    .foregroundColor(.secondary)
                Text("搜索歌曲或导入歌单")
                    .font(.headline)
                    .foregroundColor(.primary)
                Text("支持网易云与 QQ 音乐直链解析")
                    .font(.subheadline)
                    .foregroundColor(.secondary)

                Button {
                    showingPlaylistSheet = true
                } label: {
                    Text("导入歌单链接")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(AppTheme.primaryPillText)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 9)
                        .background(AppTheme.primaryPillFill, in: Capsule())
                }
                .buttonStyle(.plain)
                .padding(.top, 4)
            }
            Spacer()
        } else {
            trackCardScrollList(
                tracks: searchResults,
                headerTitle: resultTitleText ?? "\(searchResults.count) 首歌曲",
                allowDelete: false
            )
        }
    }

    @ViewBuilder
    private var favoritesBody: some View {
        if favoriteTracks.isEmpty {
            Spacer()
            VStack(spacing: 10) {
                Image(systemName: "heart")
                    .font(.system(size: 36, weight: .light))
                    .foregroundColor(.secondary)
                Text("暂无收藏曲目")
                    .font(.headline)
                Text("轻点歌曲右侧红心即可加入收藏")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            }
            Spacer()
        } else {
            trackCardScrollList(
                tracks: favoriteTracks,
                headerTitle: "\(favoriteTracks.count) 首收藏",
                allowDelete: true
            )
        }
    }

    // MARK: - Card Container Track List (Screenshot 2 Style)

    private func trackCardScrollList(tracks: [MusicTrack], headerTitle: String, allowDelete: Bool) -> some View {
        ScrollView {
            VStack(spacing: 12) {
                HStack {
                    Text(headerTitle)
                        .font(.caption.weight(.medium))
                        .foregroundColor(.secondary)
                    Spacer()
                    Button {
                        if let first = tracks.first {
                            player.play(track: first, in: tracks)
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "play.fill")
                                .font(.caption2)
                            Text("播放全部")
                                .font(.caption.weight(.semibold))
                        }
                        .foregroundColor(AppTheme.emerald)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(AppTheme.emeraldSoftFill, in: Capsule())
                        .overlay(Capsule().stroke(AppTheme.emerald.opacity(0.6), lineWidth: 0.8))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 16)

                LazyVStack(spacing: 0) {
                    ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                        trackRow(track: track, list: tracks, allowDelete: allowDelete)
                        if index < tracks.count - 1 {
                            Divider()
                                .padding(.leading, 72)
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
            .padding(.bottom, 22)
        }
    }

    private func trackRow(track: MusicTrack, list: [MusicTrack], allowDelete: Bool) -> some View {
        let isCurrent = player.currentTrack?.id == track.id
        let isFav = player.isFavorite(track)

        return HStack(spacing: 12) {
            Button {
                player.play(track: track, in: list)
            } label: {
                HStack(spacing: 12) {
                    TrackArtworkThumbnail(urlString: track.albumPic)

                    VStack(alignment: .leading, spacing: 3) {
                        Text(track.name)
                            .font(.system(size: 15, weight: isCurrent ? .semibold : .medium))
                            .foregroundColor(isCurrent ? AppTheme.emerald : .primary)
                            .lineLimit(1)

                        HStack(spacing: 5) {
                            Text(track.artist)
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .lineLimit(1)

                            Text("·")
                                .font(.caption)
                                .foregroundColor(.secondary)

                            Text(MetingPlatform(rawValue: track.server)?.shortName ?? track.server)
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                    }

                    Spacer()

                    if isCurrent {
                        Image(systemName: player.isPlaying ? "waveform" : "pause.fill")
                            .font(.subheadline)
                            .foregroundColor(AppTheme.emerald)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                Task {
                    await player.toggleFavorite(track)
                }
            } label: {
                Image(systemName: isFav ? "heart.fill" : "heart")
                    .font(.body)
                    .foregroundColor(isFav ? .red : .secondary.opacity(0.65))
                    .frame(width: 32, height: 32)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .contextMenu {
            Button {
                player.play(track: track, in: list)
            } label: {
                Label("立即播放", systemImage: "play.fill")
            }

            Button {
                Task {
                    await player.toggleFavorite(track)
                }
            } label: {
                Label(isFav ? "取消收藏" : "收藏歌曲", systemImage: isFav ? "heart.slash" : "heart")
            }

            if allowDelete {
                Button(role: .destructive) {
                    Task {
                        await player.toggleFavorite(track)
                    }
                } label: {
                    Label("移出收藏", systemImage: "trash")
                }
            }
        }
    }

    // MARK: - Actions

    private func handleSearchSubmit() {
        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        tabMode = .discover

        if MetingService.parsePlaylistInput(trimmed, fallbackPlatform: platform) != nil,
           trimmed.contains("http") || trimmed.contains("playlist") || trimmed.allSatisfy(\.isNumber) {
            Task {
                await importPlaylist(from: trimmed)
            }
            return
        }

        Task {
            await performSearch(keyword: trimmed)
        }
    }

    private func performSearch(keyword: String) async {
        isLoading = true
        errorMessage = nil
        resultTitleText = nil

        do {
            let tracks = try await MetingService.shared.search(keyword: keyword, platform: platform)
            searchResults = tracks
            resultTitleText = "\(tracks.count) 首匹配曲目"
            if tracks.isEmpty {
                errorMessage = MetingError.emptyResults.localizedDescription
            }
        } catch {
            searchResults = []
            errorMessage = error.localizedDescription
        }

        isLoading = false
    }

    private func importPlaylist(from input: String) async {
        isLoading = true
        errorMessage = nil
        resultTitleText = nil

        do {
            let result = try await MetingService.shared.importPlaylist(from: input, fallbackPlatform: platform)
            platform = result.platform
            searchResults = result.tracks
            resultTitleText = "\(result.platform.shortName)歌单 · \(result.tracks.count) 首"
            if result.tracks.isEmpty {
                errorMessage = "该歌单暂无可解析曲目"
            }
        } catch {
            searchResults = []
            errorMessage = error.localizedDescription
        }

        isLoading = false
    }

    private func loadFavorites() async {
        do {
            let tracks = try await DatabaseManager.shared.read { db in
                try MusicTrack
                    .filter(MusicTrack.Columns.isFavorite == true)
                    .order(MusicTrack.Columns.addedAt.desc)
                    .fetchAll(db)
            }
            favoriteTracks = tracks
        } catch {
            favoriteTracks = []
        }
    }
}

// MARK: - Subviews

private struct TrackArtworkThumbnail: View {
    let urlString: String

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
        .frame(width: 46, height: 46)
        .background(AppTheme.canvas)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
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

private struct PlaylistImportSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var platform: MetingPlatform
    @Binding var inputText: String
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

                    TextField("粘贴歌单分享链接或 ID", text: $inputText)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                } footer: {
                    Text("支持网易云 / QQ 音乐完整分享文案或纯数字 ID。")
                }
            }
            .navigationTitle("导入歌单")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("导入") {
                        onImport(inputText)
                    }
                    .disabled(inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}

#if DEBUG
struct MusicHomeView_Previews: PreviewProvider {
    static var previews: some View {
        MusicHomeView()
    }
}
#endif
