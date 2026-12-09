import GRDB
import SwiftUI

private enum MusicTabMode: String, CaseIterable, Identifiable {
    case discover = "搜索 / 歌单"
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
    @State private var resultBannerText: String?

    @State private var isLoading: Bool = false
    @State private var errorMessage: String?

    @State private var showingPlaylistSheet: Bool = false
    @State private var playlistInputText: String = ""

    var body: some View {
        List {
            Section {
                Picker("视图", selection: $tabMode) {
                    ForEach(MusicTabMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))

                if tabMode == .discover {
                    Picker("音源平台", selection: $platform) {
                        ForEach(MetingPlatform.allCases) { item in
                            Text(item.displayName).tag(item)
                        }
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                }
            }

            if tabMode == .discover {
                discoverSection
            } else {
                favoritesSection
            }
        }
        .listStyle(.insetGrouped)
        .searchable(
            text: $searchQuery,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: "搜索歌曲或粘贴歌单链接"
        )
        .onSubmit(of: .search) {
            handleSearchSubmit()
        }
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    showingPlaylistSheet = true
                } label: {
                    Image(systemName: "text.badge.plus")
                }
                .accessibilityLabel("导入歌单")
            }
        }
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

    // MARK: - Sections

    @ViewBuilder
    private var discoverSection: some View {
        if isLoading {
            Section {
                HStack(spacing: 12) {
                    ProgressView()
                    Text("正在请求 Meting 接口...")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
                .padding(.vertical, 8)
            }
        } else if let errorMessage {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Label("请求失败", systemImage: "exclamationmark.triangle")
                        .font(.headline)
                        .foregroundColor(.primary)
                    Text(errorMessage)
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
                .padding(.vertical, 6)
            }
        } else if searchResults.isEmpty {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Label("开始聆听", systemImage: "music.note")
                        .font(.headline)
                        .foregroundColor(.primary)
                    Text("在上方输入歌名、歌手进行搜索，或直接粘贴网易云 / QQ 音乐歌单分享链接导入。")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
                .padding(.vertical, 6)
            }
        } else {
            Section {
                ForEach(searchResults) { track in
                    trackRow(track: track, list: searchResults)
                }
            } header: {
                HStack {
                    Text(resultBannerText ?? "搜索结果 (\(searchResults.count))")
                    Spacer()
                    Button("播放全部") {
                        if let first = searchResults.first {
                            player.play(track: first, in: searchResults)
                        }
                    }
                    .font(.caption.weight(.semibold))
                }
            }
        }
    }

    @ViewBuilder
    private var favoritesSection: some View {
        if favoriteTracks.isEmpty {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Label("暂无本地收藏", systemImage: "heart")
                        .font(.headline)
                        .foregroundColor(.primary)
                    Text("在搜索结果或播放页点击红心，即可将曲目保存至本地数据库（仅存储歌曲标识，播放时实时获取音频直链）。")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
                .padding(.vertical, 6)
            }
        } else {
            Section {
                ForEach(favoriteTracks) { track in
                    trackRow(track: track, list: favoriteTracks)
                }
                .onDelete(perform: deleteFavorites)
            } header: {
                HStack {
                    Text("本地收藏 (\(favoriteTracks.count))")
                    Spacer()
                    Button("播放全部") {
                        if let first = favoriteTracks.first {
                            player.play(track: first, in: favoriteTracks)
                        }
                    }
                    .font(.caption.weight(.semibold))
                }
            }
        }
    }

    // MARK: - Track Row

    private func trackRow(track: MusicTrack, list: [MusicTrack]) -> some View {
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
                            .font(.body)
                            .foregroundColor(isCurrent ? .accentColor : .primary)
                            .lineLimit(1)

                        HStack(spacing: 6) {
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
                        Image(systemName: player.isPlaying ? "speaker.wave.2.fill" : "speaker.fill")
                            .font(.subheadline)
                            .foregroundColor(.accentColor)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)

            Button {
                Task {
                    await player.toggleFavorite(track)
                }
            } label: {
                Image(systemName: isFav ? "heart.fill" : "heart")
                    .font(.body)
                    .foregroundColor(isFav ? .red : .secondary)
                    .padding(.leading, 4)
            }
            .buttonStyle(.borderless)
        }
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
        resultBannerText = nil

        do {
            let tracks = try await MetingService.shared.search(keyword: keyword, platform: platform)
            searchResults = tracks
            resultBannerText = "搜索结果 (\(tracks.count))"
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
        resultBannerText = nil

        do {
            let result = try await MetingService.shared.importPlaylist(from: input, fallbackPlatform: platform)
            platform = result.platform
            searchResults = result.tracks
            resultBannerText = "\(result.platform.shortName)歌单 (\(result.tracks.count) 首)"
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

    private func deleteFavorites(at offsets: IndexSet) {
        let targets = offsets.map { favoriteTracks[$0] }
        favoriteTracks.remove(atOffsets: offsets)
        Task {
            for track in targets {
                if player.isFavorite(track) {
                    await player.toggleFavorite(track)
                }
            }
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
        .frame(width: 44, height: 44)
        .background(Color(.secondarySystemFill))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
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
                    Picker("默认平台（纯数字 ID 时生效）", selection: $platform) {
                        ForEach(MetingPlatform.allCases) { item in
                            Text(item.displayName).tag(item)
                        }
                    }

                    TextField("粘贴歌单分享链接或歌单 ID", text: $inputText)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                } header: {
                    Text("歌单链接解析")
                } footer: {
                    Text("支持完整分享文案或链接，例如 https://music.163.com/#/playlist?id=123456 或 QQ 音乐歌单链接。")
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
