import GRDB
import SwiftUI

private enum MusicTabMode: String, CaseIterable, Identifiable {
    case discover = "发现"
    case favorites = "收藏"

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
            headerControlBar
                .padding(.horizontal, 16)
                .padding(.vertical, 8)

            Divider()

            if tabMode == .discover {
                discoverBody
            } else {
                favoritesBody
            }
        }
        .background(Color(.systemBackground))
        .searchable(
            text: $searchQuery,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: "歌曲、歌手或歌单链接"
        )
        .onSubmit(of: .search) {
            handleSearchSubmit()
        }
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                HStack(spacing: 12) {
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
                        Text(platform.shortName)
                            .font(.subheadline.weight(.medium))
                    }

                    Button {
                        showingPlaylistSheet = true
                    } label: {
                        Image(systemName: "link.badge.plus")
                    }
                    .accessibilityLabel("导入歌单")
                }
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

    // MARK: - Compact Header Control

    private var headerControlBar: some View {
        HStack(spacing: 12) {
            Picker("视图", selection: $tabMode) {
                ForEach(MusicTabMode.allCases) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)
        }
    }

    // MARK: - Discover Body

    @ViewBuilder
    private var discoverBody: some View {
        if isLoading {
            Spacer()
            VStack(spacing: 10) {
                ProgressView()
                Text("正在搜索...")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            }
            Spacer()
        } else if let errorMessage {
            Spacer()
            VStack(spacing: 10) {
                Image(systemName: "wifi.exclamationmark")
                    .font(.system(size: 32))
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
                Text("搜索音乐或导入歌单")
                    .font(.headline)
                    .foregroundColor(.primary)
                Text("支持网易云音乐与 QQ 音乐")
                    .font(.subheadline)
                    .foregroundColor(.secondary)

                Button {
                    showingPlaylistSheet = true
                } label: {
                    Label("导入歌单链接", systemImage: "link")
                        .font(.subheadline.weight(.medium))
                }
                .buttonStyle(.bordered)
                .padding(.top, 4)
            }
            Spacer()
        } else {
            trackListView(
                tracks: searchResults,
                headerTitle: resultTitleText ?? "\(searchResults.count) 首歌曲",
                allowDelete: false
            )
        }
    }

    // MARK: - Favorites Body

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
                    .foregroundColor(.primary)
                Text("轻点歌曲右侧红心即可加入收藏")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            }
            Spacer()
        } else {
            trackListView(
                tracks: favoriteTracks,
                headerTitle: "\(favoriteTracks.count) 首收藏",
                allowDelete: true
            )
        }
    }

    // MARK: - Shared Apple Music Style Track List

    private func trackListView(tracks: [MusicTrack], headerTitle: String, allowDelete: Bool) -> some View {
        List {
            HStack {
                Text(headerTitle)
                    .font(.subheadline.weight(.medium))
                    .foregroundColor(.secondary)
                Spacer()
                Button {
                    if let first = tracks.first {
                        player.play(track: first, in: tracks)
                    }
                } label: {
                    Label("播放全部", systemImage: "play.fill")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Color(.secondarySystemFill), in: Capsule())
                        .foregroundColor(.accentColor)
                }
                .buttonStyle(.borderless)
            }
            .listRowSeparator(.hidden)
            .padding(.vertical, 4)

            if allowDelete {
                ForEach(tracks) { track in
                    trackRow(track: track, list: tracks)
                }
                .onDelete(perform: deleteFavorites)
            } else {
                ForEach(tracks) { track in
                    trackRow(track: track, list: tracks)
                }
            }
        }
        .listStyle(.plain)
    }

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
                            .font(.body.weight(isCurrent ? .semibold : .regular))
                            .foregroundColor(isCurrent ? .accentColor : .primary)
                            .lineLimit(1)

                        HStack(spacing: 5) {
                            Text(track.artist)
                                .font(.subheadline)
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
                    .foregroundColor(isFav ? .red : .secondary.opacity(0.65))
                    .padding(.leading, 4)
            }
            .buttonStyle(.borderless)
        }
        .padding(.vertical, 3)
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
        resultTitleText = nil

        do {
            let tracks = try await MetingService.shared.search(keyword: keyword, platform: platform)
            searchResults = tracks
            resultTitleText = "\(tracks.count) 首匹配结果"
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
        .frame(width: 48, height: 48)
        .background(Color(.secondarySystemFill))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(Color(.separator).opacity(0.45), lineWidth: 0.5)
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
