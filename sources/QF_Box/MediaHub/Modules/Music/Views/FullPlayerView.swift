import SwiftUI

struct FullPlayerView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var player = AudioPlayerManager.shared

    @State private var showLyricsView: Bool = false
    @State private var showQueueSheet: Bool = false
    @State private var isDraggingSlider: Bool = false
    @State private var sliderValue: TimeInterval = 0

    var body: some View {
        VStack(spacing: 0) {
            topHeaderBar
                .padding(.horizontal, 20)
                .padding(.top, 16)
                .padding(.bottom, 8)

            if let track = player.currentTrack {
                if showLyricsView {
                    lyricsContentView
                } else {
                    artworkContentView(track: track)
                }

                Spacer(minLength: 12)

                bottomControlsSection(track: track)
                    .padding(.horizontal, 24)
                    .padding(.bottom, 28)
            } else {
                emptyStateView
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemBackground).ignoresSafeArea())
        .nativeHalfSheet(isPresented: $showQueueSheet, detents: [.medium(), .large()]) {
            PlayQueueSheetView()
        }
        .onChange(of: player.currentTime) { newTime in
            if !isDraggingSlider {
                sliderValue = newTime
            }
        }
        .onAppear {
            sliderValue = player.currentTime
        }
    }

    // MARK: - Top Header

    private var topHeaderBar: some View {
        HStack {
            Button {
                dismiss()
            } label: {
                Image(systemName: "chevron.down")
                    .font(.body.weight(.semibold))
                    .foregroundColor(.secondary)
                    .frame(width: 36, height: 36)
            }

            Spacer()

            if player.currentTrack != nil {
                Picker("模式", selection: $showLyricsView) {
                    Text("封面").tag(false)
                    Text("歌词").tag(true)
                }
                .pickerStyle(.segmented)
                .frame(width: 140)
            }

            Spacer()

            Button {
                showQueueSheet = true
            } label: {
                Image(systemName: "list.bullet")
                    .font(.body.weight(.semibold))
                    .foregroundColor(player.queue.isEmpty ? .secondary.opacity(0.4) : .primary)
                    .frame(width: 36, height: 36)
            }
            .disabled(player.queue.isEmpty)
        }
    }

    // MARK: - Artwork Mode

    private func artworkContentView(track: MusicTrack) -> some View {
        VStack(spacing: 24) {
            Spacer(minLength: 8)

            Group {
                if let artwork = player.currentArtwork {
                    Image(uiImage: artwork)
                        .resizable()
                        .scaledToFill()
                } else {
                    ZStack {
                        Color(.secondarySystemGroupedBackground)
                        Image(systemName: "music.note")
                            .font(.system(size: 64, weight: .regular))
                            .foregroundColor(.secondary)
                    }
                }
            }
            .frame(maxWidth: 300, maxHeight: 300)
            .aspectRatio(1, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(Color(.separator), lineWidth: 0.5)
            )
            .padding(.horizontal, 32)
            .onTapGesture {
                withAnimation(.easeInOut(duration: 0.2)) {
                    showLyricsView = true
                }
            }

            // 单行当前歌词预览，点击切换完整歌词视图
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    showLyricsView = true
                }
            } label: {
                Text(currentLyricPreviewText)
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .padding(.horizontal, 28)
            }
            .buttonStyle(.plain)

            Spacer(minLength: 8)
        }
    }

    private var currentLyricPreviewText: String {
        if player.isLyricsLoading {
            return "正在加载歌词..."
        }
        if let index = player.activeLyricIndex, player.lyrics.indices.contains(index) {
            return player.lyrics[index].text
        }
        return player.lyrics.isEmpty ? "暂无同步歌词 · 点击查看" : "点击查看完整歌词"
    }

    // MARK: - Synchronized LRC Lyrics Mode

    private var lyricsContentView: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let track = player.currentTrack {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(track.name)
                            .font(.headline)
                            .foregroundColor(.primary)
                            .lineLimit(1)
                        Text(track.artist)
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                    Spacer()
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 10)
            }

            Divider()

            if player.isLyricsLoading {
                VStack(spacing: 12) {
                    ProgressView()
                    Text("正在获取 LRC 歌词...")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if player.lyrics.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "text.quote")
                        .font(.title2)
                        .foregroundColor(.secondary)
                    Text("暂无歌词")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(showsIndicators: false) {
                        LazyVStack(alignment: .leading, spacing: 18) {
                            Spacer().frame(height: 24)

                            ForEach(player.lyrics) { line in
                                let isActive = line.id == player.activeLyricIndex
                                Button {
                                    player.seek(to: line.time)
                                } label: {
                                    Text(line.text)
                                        .font(isActive ? .title3.weight(.bold) : .body.weight(.medium))
                                        .foregroundColor(isActive ? .primary : .secondary.opacity(0.65))
                                        .multilineTextAlignment(.leading)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(.vertical, 2)
                                }
                                .buttonStyle(.plain)
                                .id(line.id)
                            }

                            Spacer().frame(height: 48)
                        }
                        .padding(.horizontal, 24)
                    }
                    .onChange(of: player.activeLyricIndex) { activeIdx in
                        guard let activeIdx else { return }
                        withAnimation(.easeInOut(duration: 0.25)) {
                            proxy.scrollTo(activeIdx, anchor: .center)
                        }
                    }
                    .onAppear {
                        if let activeIdx = player.activeLyricIndex {
                            proxy.scrollTo(activeIdx, anchor: .center)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Bottom Track Info, Slider & Transport Controls

    private func bottomControlsSection(track: MusicTrack) -> some View {
        let isFav = player.isFavorite(track)
        let displayedTime = isDraggingSlider ? sliderValue : player.currentTime
        let totalDuration = max(player.duration, 1)

        return VStack(spacing: 16) {
            if let errorMessage = player.errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundColor(.red)
                    .lineLimit(1)
            }

            if !showLyricsView {
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(track.name)
                            .font(.title3.weight(.semibold))
                            .foregroundColor(.primary)
                            .lineLimit(1)
                        Text(track.artist)
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }

                    Spacer()

                    Button {
                        Task {
                            await player.toggleFavorite(track)
                        }
                    } label: {
                        Image(systemName: isFav ? "heart.fill" : "heart")
                            .font(.title3)
                            .foregroundColor(isFav ? .red : .secondary)
                    }
                }
            }

            VStack(spacing: 4) {
                Slider(
                    value: Binding(
                        get: { min(displayedTime, totalDuration) },
                        set: { sliderValue = $0 }
                    ),
                    in: 0...totalDuration,
                    onEditingChanged: { editing in
                        isDraggingSlider = editing
                        if editing {
                            player.beginScrubbing()
                        } else {
                            player.endScrubbing(at: sliderValue)
                        }
                    }
                )
                .tint(.accentColor)

                HStack {
                    Text(formatTime(displayedTime))
                        .font(.caption.monospacedDigit())
                        .foregroundColor(.secondary)
                    Spacer()
                    Text(player.duration > 0 ? formatTime(player.duration) : "--:--")
                        .font(.caption.monospacedDigit())
                        .foregroundColor(.secondary)
                }
            }

            HStack(spacing: 0) {
                Button {
                    player.cyclePlaybackMode()
                } label: {
                    Image(systemName: player.playbackMode.symbolName)
                        .font(.title3)
                        .foregroundColor(.secondary)
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel(player.playbackMode.title)

                Spacer()

                Button {
                    player.playPrevious()
                } label: {
                    Image(systemName: "backward.fill")
                        .font(.title2)
                        .foregroundColor(.primary)
                        .frame(width: 48, height: 48)
                }

                Spacer()

                Button {
                    player.togglePlayPause()
                } label: {
                    Group {
                        if player.isLoading {
                            ProgressView()
                                .frame(width: 58, height: 58)
                        } else {
                            Image(systemName: player.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                                .font(.system(size: 58))
                                .foregroundColor(.primary)
                        }
                    }
                }

                Spacer()

                Button {
                    player.playNext(userInitiated: true)
                } label: {
                    Image(systemName: "forward.fill")
                        .font(.title2)
                        .foregroundColor(.primary)
                        .frame(width: 48, height: 48)
                }

                Spacer()

                Button {
                    Task {
                        await player.toggleFavorite(track)
                    }
                } label: {
                    Image(systemName: isFav ? "heart.fill" : "heart")
                        .font(.title3)
                        .foregroundColor(isFav ? .red : .secondary)
                        .frame(width: 44, height: 44)
                }
            }
        }
    }

    // MARK: - Empty State

    private var emptyStateView: some View {
        VStack(spacing: 16) {
            Spacer()
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color(.secondarySystemGroupedBackground))
                .frame(width: 220, height: 220)
                .overlay(
                    Image(systemName: "music.note")
                        .font(.system(size: 52))
                        .foregroundColor(.secondary)
                )

            Text("未在播放")
                .font(.title2.weight(.semibold))
                .foregroundColor(.primary)
            Text("前往音乐页搜索歌曲或导入歌单即可开始播放")
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            Spacer()
        }
    }

    private func formatTime(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "00:00" }
        let totalSeconds = Int(seconds)
        let mins = totalSeconds / 60
        let secs = totalSeconds % 60
        return String(format: "%02d:%02d", mins, secs)
    }
}

// MARK: - Play Queue Sheet (UISheetPresentationController)

private struct PlayQueueSheetView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var player = AudioPlayerManager.shared

    var body: some View {
        NavigationView {
            List {
                if player.queue.isEmpty {
                    Text("当前播放队列为空")
                        .foregroundColor(.secondary)
                } else {
                    ForEach(Array(player.queue.enumerated()), id: \.element.id) { index, track in
                        let isCurrent = index == player.currentIndex
                        Button {
                            player.playTrack(at: index)
                        } label: {
                            HStack(spacing: 12) {
                                Text("\(index + 1)")
                                    .font(.caption.monospacedDigit())
                                    .foregroundColor(.secondary)
                                    .frame(width: 24)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(track.name)
                                        .font(.body)
                                        .foregroundColor(isCurrent ? .accentColor : .primary)
                                        .lineLimit(1)
                                    Text(track.artist)
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                        .lineLimit(1)
                                }

                                Spacer()

                                if isCurrent {
                                    Image(systemName: player.isPlaying ? "speaker.wave.2.fill" : "speaker.fill")
                                        .foregroundColor(.accentColor)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                    .onDelete { offsets in
                        player.removeFromQueue(at: offsets)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("播放队列 (\(player.queue.count))")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    if !player.queue.isEmpty {
                        Button("清空", role: .destructive) {
                            player.stopAndClear()
                            dismiss()
                        }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        dismiss()
                    }
                }
            }
        }
    }
}

#if DEBUG
struct FullPlayerView_Previews: PreviewProvider {
    static var previews: some View {
        FullPlayerView()
    }
}
#endif
