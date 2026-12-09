import AVKit
import SwiftUI

struct FullPlayerView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var player = AudioPlayerManager.shared

    @State private var showLyricsView: Bool = false
    @State private var showQueueSheet: Bool = false
    @State private var showAddToPlaylistSheet: Bool = false
    @State private var toastMessage: String?
    @State private var isDraggingSlider: Bool = false
    @State private var sliderValue: TimeInterval = 0

    var body: some View {
        ZStack {
            ambientBackdrop

            VStack(spacing: 0) {
                topHeaderBar
                    .padding(.horizontal, 20)
                    .padding(.top, 18)
                    .padding(.bottom, 6)

                if let track = player.currentTrack {
                    if showLyricsView {
                        lyricsContentView(track: track)
                    } else {
                        artworkContentView(track: track)
                    }

                    Spacer(minLength: 8)

                    bottomControlsSection(track: track)
                        .padding(.horizontal, 28)
                        .padding(.bottom, 26)
                } else {
                    emptyStateView
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .top) {
            if let toastMessage {
                Text(toastMessage)
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(Color.black.opacity(0.78), in: Capsule())
                    .padding(.top, 56)
            }
        }
        .nativeHalfSheet(isPresented: $showQueueSheet, detents: [.medium(), .large()]) {
            PlayQueueSheetView()
        }
        .sheet(isPresented: $showAddToPlaylistSheet) {
            if let track = player.currentTrack {
                AddTrackToPlaylistSheet(track: track) { message in
                    toastMessage = message
                    Task {
                        try? await Task.sleep(nanoseconds: 2_000_000_000)
                        toastMessage = nil
                    }
                }
            }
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

    // MARK: - Ambient Material Backdrop

    @ViewBuilder
    private var ambientBackdrop: some View {
        ZStack {
            Color(.systemBackground).ignoresSafeArea()
            if let artwork = player.currentArtwork {
                Image(uiImage: artwork)
                    .resizable()
                    .scaledToFill()
                    .blur(radius: 70)
                    .opacity(0.24)
                    .ignoresSafeArea()
                Rectangle()
                    .fill(.regularMaterial)
                    .ignoresSafeArea()
            }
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

            if let track = player.currentTrack {
                Text(MetingPlatform(rawValue: track.server)?.displayName ?? "正在播放")
                    .font(.caption.weight(.medium))
                    .foregroundColor(.secondary)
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
        VStack(spacing: 22) {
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
            .frame(maxWidth: 310, maxHeight: 310)
            .aspectRatio(1, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(Color(.separator).opacity(0.5), lineWidth: 0.5)
            )
            .scaleEffect(player.isPlaying ? 1.0 : 0.92)
            .animation(.spring(response: 0.45, dampingFraction: 0.78), value: player.isPlaying)
            .padding(.horizontal, 28)
            .onTapGesture {
                withAnimation(.easeInOut(duration: 0.2)) {
                    showLyricsView = true
                }
            }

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
        return player.lyrics.isEmpty ? "暂无歌词" : "轻点查看歌词"
    }

    // MARK: - Synchronized LRC Lyrics Mode

    private func lyricsContentView(track: MusicTrack) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Group {
                    if let artwork = player.currentArtwork {
                        Image(uiImage: artwork).resizable().scaledToFill()
                    } else {
                        Color(.secondarySystemFill)
                            .overlay(Image(systemName: "music.note").foregroundColor(.secondary))
                    }
                }
                .frame(width: 44, height: 44)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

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
            .padding(.horizontal, 28)
            .padding(.vertical, 10)
            .onTapGesture {
                withAnimation(.easeInOut(duration: 0.2)) {
                    showLyricsView = false
                }
            }

            if player.isLyricsLoading {
                VStack(spacing: 12) {
                    ProgressView()
                    Text("正在加载歌词...")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if player.lyrics.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "text.quote")
                        .font(.title2)
                        .foregroundColor(.secondary)
                    Text("暂无同步歌词")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(showsIndicators: false) {
                        LazyVStack(alignment: .leading, spacing: 20) {
                            Spacer().frame(height: 28)

                            ForEach(player.lyrics) { line in
                                let isActive = line.id == player.activeLyricIndex
                                Button {
                                    player.seek(to: line.time)
                                } label: {
                                    Text(line.text)
                                        .font(isActive ? .title2.weight(.bold) : .title3.weight(.semibold))
                                        .foregroundColor(isActive ? .primary : .secondary.opacity(0.42))
                                        .multilineTextAlignment(.leading)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(.vertical, 2)
                                        .animation(.easeInOut(duration: 0.2), value: isActive)
                                }
                                .buttonStyle(.plain)
                                .id(line.id)
                            }

                            Spacer().frame(height: 56)
                        }
                        .padding(.horizontal, 28)
                    }
                    .onChange(of: player.activeLyricIndex) { activeIdx in
                        guard let activeIdx else { return }
                        withAnimation(.easeInOut(duration: 0.28)) {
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

    // MARK: - Bottom Track Info, Scrubber & Transport

    private func bottomControlsSection(track: MusicTrack) -> some View {
        let isFav = player.isFavorite(track)
        let displayedTime = isDraggingSlider ? sliderValue : player.currentTime
        let totalDuration = max(player.duration, 1)

        return VStack(spacing: 20) {
            if let errorMessage = player.errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundColor(.red)
                    .lineLimit(1)
            }

            if !showLyricsView {
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(track.name)
                            .font(.title3.weight(.bold))
                            .foregroundColor(.primary)
                            .lineLimit(1)
                        Text(track.artist)
                            .font(.body)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }

                    Spacer()

                    Button {
                        showAddToPlaylistSheet = true
                    } label: {
                        Image(systemName: "text.badge.plus")
                            .font(.subheadline.weight(.medium))
                            .foregroundColor(.secondary)
                            .frame(width: 36, height: 36)
                            .background(Color(.tertiarySystemFill), in: Circle())
                    }

                    Button {
                        Task {
                            await player.toggleFavorite(track)
                        }
                    } label: {
                        Image(systemName: isFav ? "heart.fill" : "heart")
                            .font(.title3)
                            .foregroundColor(isFav ? .red : .secondary)
                            .frame(width: 36, height: 36)
                            .background(Color(.tertiarySystemFill), in: Circle())
                    }
                }
            }

            // 现代极细进度条
            VStack(spacing: 6) {
                SlimProgressScrubber(
                    value: Binding(
                        get: { min(displayedTime, totalDuration) },
                        set: { sliderValue = $0 }
                    ),
                    total: totalDuration,
                    isDragging: $isDraggingSlider,
                    onEditingChanged: { editing in
                        if editing {
                            player.beginScrubbing()
                        } else {
                            player.endScrubbing(at: sliderValue)
                        }
                    }
                )

                HStack {
                    Text(formatTime(displayedTime))
                        .font(.caption2.monospacedDigit())
                        .foregroundColor(.secondary)
                    Spacer()
                    Text(player.duration > 0 ? "-\(formatTime(max(0, player.duration - displayedTime)))" : "--:--")
                        .font(.caption2.monospacedDigit())
                        .foregroundColor(.secondary)
                }
            }

            // 播放控制主栏
            HStack(spacing: 44) {
                Button {
                    player.playPrevious()
                } label: {
                    Image(systemName: "backward.fill")
                        .font(.system(size: 28, weight: .semibold))
                        .foregroundColor(.primary)
                        .frame(width: 52, height: 52)
                }

                Button {
                    player.togglePlayPause()
                } label: {
                    Group {
                        if player.isLoading {
                            ProgressView()
                                .frame(width: 56, height: 56)
                        } else {
                            Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: 40, weight: .bold))
                                .foregroundColor(.primary)
                                .frame(width: 56, height: 56)
                        }
                    }
                }

                Button {
                    player.playNext(userInitiated: true)
                } label: {
                    Image(systemName: "forward.fill")
                        .font(.system(size: 28, weight: .semibold))
                        .foregroundColor(.primary)
                        .frame(width: 52, height: 52)
                }
            }

            // 底部工具栏（播放模式 / 歌词切换 / AirPlay / 队列）
            HStack {
                Button {
                    player.cyclePlaybackMode()
                } label: {
                    Image(systemName: player.playbackMode.symbolName)
                        .font(.body.weight(.medium))
                        .foregroundColor(player.playbackMode == .sequential ? .secondary : .accentColor)
                        .frame(width: 40, height: 36)
                }

                Spacer()

                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        showLyricsView.toggle()
                    }
                } label: {
                    Image(systemName: showLyricsView ? "quote.bubble.fill" : "quote.bubble")
                        .font(.body.weight(.medium))
                        .foregroundColor(showLyricsView ? .accentColor : .secondary)
                        .frame(width: 40, height: 36)
                }

                Spacer()

                PlayerAirPlayButton()
                    .frame(width: 40, height: 36)

                Spacer()

                Button {
                    showQueueSheet = true
                } label: {
                    Image(systemName: "list.bullet")
                        .font(.body.weight(.medium))
                        .foregroundColor(.secondary)
                        .frame(width: 40, height: 36)
                }
            }
        }
    }

    // MARK: - Empty State

    private var emptyStateView: some View {
        VStack(spacing: 14) {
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
                .font(.title3.weight(.semibold))
                .foregroundColor(.primary)
            Text("从音乐库选择歌曲即可开始")
                .font(.subheadline)
                .foregroundColor(.secondary)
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

// MARK: - Slim Apple Music Style Progress Scrubber (iOS 15+)

private struct SlimProgressScrubber: View {
    @Binding var value: TimeInterval
    let total: TimeInterval
    @Binding var isDragging: Bool
    let onEditingChanged: (Bool) -> Void

    var body: some View {
        GeometryReader { geo in
            let width = max(1, geo.size.width)
            let ratio = max(0, min(1, total > 0 ? value / total : 0))
            let barHeight: CGFloat = isDragging ? 7 : 4

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color(.tertiarySystemFill))
                    .frame(height: barHeight)

                Capsule()
                    .fill(isDragging ? Color.accentColor : Color.primary.opacity(0.85))
                    .frame(width: width * ratio, height: barHeight)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { gesture in
                        if !isDragging {
                            isDragging = true
                            onEditingChanged(true)
                        }
                        let newRatio = max(0, min(1, gesture.location.x / width))
                        value = Double(newRatio) * total
                    }
                    .onEnded { gesture in
                        let newRatio = max(0, min(1, gesture.location.x / width))
                        value = Double(newRatio) * total
                        isDragging = false
                        onEditingChanged(false)
                    }
            )
            .animation(.easeOut(duration: 0.12), value: isDragging)
        }
        .frame(height: 22)
    }
}

// MARK: - AirPlay Route Picker

private struct PlayerAirPlayButton: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.tintColor = .secondaryLabel
        view.activeTintColor = UIColor(named: "AccentColor") ?? .systemBlue
        view.prioritizesVideoDevices = false
        return view
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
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
