import AVKit
import Combine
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
    @State private var discRotationDegrees: Double = 0

    private let rotationTimer = Timer.publish(every: 1.0 / 30.0, on: .main, in: .common).autoconnect()

    var body: some View {
        ZStack {
            ambientBackdrop

            VStack(spacing: 0) {
                topHeaderBar
                    .padding(.horizontal, 20)
                    .padding(.top, 14)
                    .padding(.bottom, 4)

                if let track = player.currentTrack {
                    if showLyricsView {
                        lyricsContentView(track: track)
                    } else {
                        vinylStageView(track: track)
                    }

                    bottomControlsSection(track: track)
                        .padding(.horizontal, 26)
                        .padding(.bottom, 22)
                } else {
                    emptyStateView
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .preferredColorScheme(.dark)
        .overlay(alignment: .top) {
            if let toastMessage {
                Text(toastMessage)
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(Color.black.opacity(0.75), in: Capsule())
                    .padding(.top, 56)
            }
        }
        .nativeHalfSheet(isPresented: $showQueueSheet, detents: [.medium(), .large()]) {
            PlayQueueSheetView()
        }
        .sheet(isPresented: $showAddToPlaylistSheet) {
            if let track = player.currentTrack {
                AddTrackToPlaylistSheet(track: track) { message in
                    showToast(message)
                }
            }
        }
        .onChange(of: player.currentTime) { newTime in
            if !isDraggingSlider {
                sliderValue = newTime
            }
        }
        .onReceive(rotationTimer) { _ in
            guard player.isPlaying, !showLyricsView, player.currentTrack != nil else { return }
            discRotationDegrees = (discRotationDegrees + 0.55).truncatingRemainder(dividingBy: 360)
        }
        .onAppear {
            sliderValue = player.currentTime
        }
    }

    // MARK: - Netease Atmospheric Deep Backdrop

    @ViewBuilder
    private var ambientBackdrop: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 23.0 / 255.0, green: 62.0 / 255.0, blue: 92.0 / 255.0),
                    Color(red: 13.0 / 255.0, green: 34.0 / 255.0, blue: 53.0 / 255.0),
                    Color(red: 9.0 / 255.0, green: 21.0 / 255.0, blue: 34.0 / 255.0)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()

            if let artwork = player.currentArtwork {
                Image(uiImage: artwork)
                    .resizable()
                    .scaledToFill()
                    .scaleEffect(1.35)
                    .blur(radius: 75)
                    .opacity(0.72)
                    .ignoresSafeArea()

                LinearGradient(
                    colors: [
                        Color.black.opacity(0.34),
                        Color.black.opacity(0.46),
                        Color.black.opacity(0.68)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .ignoresSafeArea()
            }
        }
    }

    // MARK: - Top Header Bar

    private var topHeaderBar: some View {
        HStack {
            Button {
                dismiss()
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundColor(.white.opacity(0.88))
                    .frame(width: 36, height: 36)
            }

            Spacer()

            if let track = player.currentTrack {
                VStack(spacing: 1) {
                    Text(MetingPlatform(rawValue: track.server)?.displayName ?? "网易云音乐")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundColor(.white.opacity(0.86))
                }
            }

            Spacer()

            Button {
                withAnimation(.easeInOut(duration: 0.22)) {
                    showLyricsView.toggle()
                }
            } label: {
                Image(systemName: showLyricsView ? "opticaldisc" : "quote.bubble")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundColor(.white.opacity(0.85))
                    .frame(width: 36, height: 36)
            }
        }
    }

    // MARK: - Center Vinyl Turntable Stage (Netease Cloud Music Style)

    private func vinylStageView(track: MusicTrack) -> some View {
        GeometryReader { geo in
            let availableH = max(240, geo.size.height)
            let discSize = min(max(210, geo.size.width - 78), availableH * 0.68, 296)
            let coverSize = discSize * 0.65

            VStack(spacing: 0) {
                Spacer(minLength: 4)

                ZStack(alignment: .top) {
                    // 黑胶唱片主体（居中下移，给上方唱针留出优雅位置）
                    ZStack {
                        // 外圈半透明玻璃光晕环
                        Circle()
                            .fill(Color.white.opacity(0.08))
                            .frame(width: discSize + 18, height: discSize + 18)

                        // 黑胶唱片纹理盘面
                        Circle()
                            .fill(
                                RadialGradient(
                                    colors: [
                                        Color(red: 36.0 / 255.0, green: 36.0 / 255.0, blue: 40.0 / 255.0),
                                        Color(red: 12.0 / 255.0, green: 12.0 / 255.0, blue: 14.0 / 255.0),
                                        Color(red: 22.0 / 255.0, green: 22.0 / 255.0, blue: 25.0 / 255.0),
                                        Color(red: 10.0 / 255.0, green: 10.0 / 255.0, blue: 12.0 / 255.0)
                                    ],
                                    center: .center,
                                    startRadius: coverSize * 0.48,
                                    endRadius: discSize * 0.5
                                )
                            )
                            .frame(width: discSize, height: discSize)
                            .overlay(
                                AngularGradient(
                                    colors: [
                                        Color.white.opacity(0.0),
                                        Color.white.opacity(0.11),
                                        Color.white.opacity(0.0),
                                        Color.white.opacity(0.08),
                                        Color.white.opacity(0.0)
                                    ],
                                    center: .center
                                )
                                .clipShape(Circle())
                            )
                            .overlay(vinylGrooveRings(discSize: discSize))

                        // 中央圆形封面图（随播放缓慢旋转，暂停停在当前角度）
                        Group {
                            if let artwork = player.currentArtwork {
                                Image(uiImage: artwork)
                                    .resizable()
                                    .scaledToFill()
                            } else {
                                ZStack {
                                    Color.white.opacity(0.08)
                                    Image(systemName: "music.note")
                                        .font(.system(size: 46, weight: .light))
                                        .foregroundColor(.white.opacity(0.7))
                                }
                            }
                        }
                        .frame(width: coverSize, height: coverSize)
                        .clipShape(Circle())
                        .overlay(
                            Circle()
                                .stroke(Color.black.opacity(0.55), lineWidth: 2)
                        )
                        .rotationEffect(.degrees(discRotationDegrees))
                    }
                    .padding(.top, 52)
                    .contentShape(Circle())
                    .onTapGesture {
                        withAnimation(.easeInOut(duration: 0.22)) {
                            showLyricsView = true
                        }
                    }

                    // 顶部白色唱针与支点
                    TurntableTonearmView(isPlaying: player.isPlaying)
                        .frame(width: 140, height: 112)
                        .offset(x: 42, y: 0)
                        .allowsHitTesting(false)
                }

                Spacer(minLength: 10)

                // 单行实时歌词预览（点击进入完整滚动歌词）
                Button {
                    withAnimation(.easeInOut(duration: 0.22)) {
                        showLyricsView = true
                    }
                } label: {
                    Text(currentLyricPreviewText)
                        .font(.system(size: 13.5, weight: .regular))
                        .foregroundColor(.white.opacity(0.66))
                        .lineLimit(1)
                        .padding(.horizontal, 28)
                }
                .buttonStyle(.plain)

                Spacer(minLength: 8)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func vinylGrooveRings(discSize: CGFloat) -> some View {
        ZStack {
            ForEach([0.94, 0.88, 0.82, 0.76, 0.70], id: \.self) { ratio in
                Circle()
                    .stroke(Color.white.opacity(0.05), lineWidth: 0.7)
                    .frame(width: discSize * ratio, height: discSize * ratio)
            }
        }
    }

    private var currentLyricPreviewText: String {
        if player.isLyricsLoading {
            return "正在加载歌词..."
        }
        if let index = player.activeLyricIndex, player.lyrics.indices.contains(index) {
            return player.lyrics[index].text
        }
        return player.lyrics.isEmpty ? "暂无歌词 · 轻点查看" : "轻点唱片查看同步歌词"
    }

    // MARK: - Synchronized LRC Lyrics Mode

    private func lyricsContentView(track: MusicTrack) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Group {
                    if let artwork = player.currentArtwork {
                        Image(uiImage: artwork).resizable().scaledToFill()
                    } else {
                        Color.white.opacity(0.1)
                            .overlay(Image(systemName: "music.note").foregroundColor(.white.opacity(0.7)))
                    }
                }
                .frame(width: 42, height: 42)
                .clipShape(Circle())

                VStack(alignment: .leading, spacing: 2) {
                    Text(track.name)
                        .font(.subheadline.weight(.bold))
                        .foregroundColor(.white)
                        .lineLimit(1)
                    Text(track.artist)
                        .font(.caption)
                        .foregroundColor(.white.opacity(0.68))
                        .lineLimit(1)
                }

                Spacer()

                Text("点击返回唱片")
                    .font(.caption2)
                    .foregroundColor(.white.opacity(0.45))
            }
            .padding(.horizontal, 26)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation(.easeInOut(duration: 0.22)) {
                    showLyricsView = false
                }
            }

            if player.isLyricsLoading {
                VStack(spacing: 12) {
                    ProgressView().tint(.white)
                    Text("正在加载歌词...")
                        .font(.subheadline)
                        .foregroundColor(.white.opacity(0.7))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if player.lyrics.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "text.quote")
                        .font(.title2)
                        .foregroundColor(.white.opacity(0.6))
                    Text("暂无同步歌词")
                        .font(.subheadline)
                        .foregroundColor(.white.opacity(0.65))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .onTapGesture {
                    withAnimation(.easeInOut(duration: 0.22)) {
                        showLyricsView = false
                    }
                }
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
                                        .foregroundColor(isActive ? .white : .white.opacity(0.42))
                                        .multilineTextAlignment(.leading)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(.vertical, 2)
                                        .animation(.easeInOut(duration: 0.2), value: isActive)
                                }
                                .buttonStyle(.plain)
                                .id(line.id)
                            }

                            Spacer().frame(height: 48)
                        }
                        .padding(.horizontal, 26)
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

    // MARK: - Bottom Track Info, Scrubber, Transport & Utility Row

    private func bottomControlsSection(track: MusicTrack) -> some View {
        let isFav = player.isFavorite(track)
        let displayedTime = isDraggingSlider ? sliderValue : player.currentTime
        let totalDuration = max(player.duration, 1)

        return VStack(spacing: 18) {
            if let errorMessage = player.errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundColor(Color(red: 1.0, green: 0.45, blue: 0.45))
                    .lineLimit(1)
            }

            // 1. 歌名 / 歌手 / 音质标签 + 喜欢 / 加入歌单图标（匹配参考图比例）
            HStack(alignment: .center, spacing: 14) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(track.name)
                        .font(.system(size: 20, weight: .bold))
                        .foregroundColor(.white)
                        .lineLimit(1)

                    HStack(spacing: 8) {
                        Text(track.artist)
                            .font(.system(size: 14))
                            .foregroundColor(.white.opacity(0.68))
                            .lineLimit(1)

                        Menu {
                            ForEach(MetingAudioQuality.allCases) { quality in
                                Button {
                                    player.audioQuality = quality
                                    player.playTrack(at: player.currentIndex)
                                    showToast("已切换音质：\(quality.displayName)")
                                } label: {
                                    if player.audioQuality == quality {
                                        Label(quality.displayName, systemImage: "checkmark")
                                    } else {
                                        Text(quality.displayName)
                                    }
                                }
                            }
                        } label: {
                            Text(player.audioQuality.shortBadge)
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundColor(.white.opacity(0.85))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 2.5)
                                .background(Color.white.opacity(0.16), in: Capsule())
                        }
                    }
                }

                Spacer()

                Button {
                    Task {
                        await player.toggleFavorite(track)
                    }
                } label: {
                    Image(systemName: isFav ? "heart.fill" : "heart")
                        .font(.system(size: 23, weight: .regular))
                        .foregroundColor(isFav ? Color(red: 236.0 / 255.0, green: 65.0 / 255.0, blue: 65.0 / 255.0) : .white.opacity(0.88))
                        .frame(width: 34, height: 34)
                }

                Button {
                    showAddToPlaylistSheet = true
                } label: {
                    Image(systemName: "text.badge.plus")
                        .font(.system(size: 21, weight: .regular))
                        .foregroundColor(.white.opacity(0.88))
                        .frame(width: 34, height: 34)
                }
            }

            // 2. 极细白色进度条 + 左右时间戳
            VStack(spacing: 4) {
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
                        .font(.system(size: 11, weight: .regular).monospacedDigit())
                        .foregroundColor(.white.opacity(0.55))
                    Spacer()
                    Text(player.duration > 0 ? formatTime(player.duration) : "--:--")
                        .font(.system(size: 11, weight: .regular).monospacedDigit())
                        .foregroundColor(.white.opacity(0.55))
                }
            }

            // 3. 主播放控制栏（循环模式 / 上一曲 / 播放暂停 / 下一曲 / 播放列表）
            HStack {
                Button {
                    player.cyclePlaybackMode()
                    showToast(player.playbackMode.title)
                } label: {
                    Image(systemName: player.playbackMode.symbolName)
                        .font(.system(size: 20, weight: .regular))
                        .foregroundColor(.white.opacity(0.82))
                        .frame(width: 38, height: 38)
                }

                Spacer()

                Button {
                    player.playPrevious()
                } label: {
                    Image(systemName: "backward.end.fill")
                        .font(.system(size: 24, weight: .medium))
                        .foregroundColor(.white.opacity(0.92))
                        .frame(width: 48, height: 48)
                }

                Spacer()

                Button {
                    player.togglePlayPause()
                } label: {
                    Group {
                        if player.isLoading {
                            ProgressView()
                                .tint(.white)
                                .frame(width: 56, height: 56)
                        } else {
                            Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: 36, weight: .bold))
                                .foregroundColor(.white)
                                .frame(width: 56, height: 56)
                        }
                    }
                }

                Spacer()

                Button {
                    player.playNext(userInitiated: true)
                } label: {
                    Image(systemName: "forward.end.fill")
                        .font(.system(size: 24, weight: .medium))
                        .foregroundColor(.white.opacity(0.92))
                        .frame(width: 48, height: 48)
                }

                Spacer()

                Button {
                    showQueueSheet = true
                } label: {
                    Image(systemName: "list.bullet")
                        .font(.system(size: 20, weight: .regular))
                        .foregroundColor(.white.opacity(0.82))
                        .frame(width: 38, height: 38)
                }
            }

            // 4. 底部 5 项轻量功能图标栏（歌词 / 音质 / 收藏到歌单 / AirPlay / 更多）
            HStack {
                Button {
                    withAnimation(.easeInOut(duration: 0.22)) {
                        showLyricsView.toggle()
                    }
                } label: {
                    Image(systemName: showLyricsView ? "opticaldisc" : "quote.bubble")
                        .font(.system(size: 16, weight: .light))
                        .foregroundColor(.white.opacity(showLyricsView ? 0.95 : 0.62))
                        .frame(width: 38, height: 32)
                }

                Spacer()

                Menu {
                    ForEach(MetingAudioQuality.allCases) { quality in
                        Button {
                            player.audioQuality = quality
                            player.playTrack(at: player.currentIndex)
                            showToast("已切换音质：\(quality.displayName)")
                        } label: {
                            if player.audioQuality == quality {
                                Label(quality.displayName, systemImage: "checkmark")
                            } else {
                                Text(quality.displayName)
                            }
                        }
                    }
                } label: {
                    Image(systemName: "waveform")
                        .font(.system(size: 16, weight: .light))
                        .foregroundColor(.white.opacity(0.62))
                        .frame(width: 38, height: 32)
                }

                Spacer()

                Button {
                    showAddToPlaylistSheet = true
                } label: {
                    Image(systemName: "folder.badge.plus")
                        .font(.system(size: 16, weight: .light))
                        .foregroundColor(.white.opacity(0.62))
                        .frame(width: 38, height: 32)
                }

                Spacer()

                PlayerAirPlayButton()
                    .frame(width: 38, height: 32)

                Spacer()

                Menu {
                    Button {
                        showAddToPlaylistSheet = true
                    } label: {
                        Label("添加到歌单", systemImage: "text.badge.plus")
                    }

                    Button {
                        player.seek(to: 0)
                        if !player.isPlaying {
                            player.resume()
                        }
                    } label: {
                        Label("从头播放本曲", systemImage: "arrow.counterclockwise")
                    }

                    Button {
                        withAnimation(.easeInOut(duration: 0.22)) {
                            showLyricsView.toggle()
                        }
                    } label: {
                        Label(showLyricsView ? "查看黑胶唱片" : "查看滚动歌词", systemImage: showLyricsView ? "opticaldisc" : "quote.bubble")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundColor(.white.opacity(0.62))
                        .frame(width: 38, height: 32)
                }
            }
            .padding(.top, 2)
        }
    }

    // MARK: - Empty State

    private var emptyStateView: some View {
        VStack(spacing: 14) {
            Spacer()
            ZStack {
                Circle()
                    .fill(Color.white.opacity(0.08))
                    .frame(width: 220, height: 220)
                Image(systemName: "opticaldisc")
                    .font(.system(size: 72, weight: .ultraLight))
                    .foregroundColor(.white.opacity(0.6))
            }

            Text("未在播放")
                .font(.title3.weight(.semibold))
                .foregroundColor(.white)
            Text("从音乐库选择歌曲即可开始")
                .font(.subheadline)
                .foregroundColor(.white.opacity(0.65))
            Spacer()
        }
    }

    private func showToast(_ text: String) {
        toastMessage = text
        Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if toastMessage == text {
                toastMessage = nil
            }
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

// MARK: - Turntable Tonearm View (Animated White Arm & Pivot Hub)

private struct TurntableTonearmView: View {
    let isPlaying: Bool

    var body: some View {
        ZStack(alignment: .topLeading) {
            // 旋转唱臂 + 唱头（以支点圆心为轴心）
            TonearmBodyShape()
                .stroke(Color.white, style: StrokeStyle(lineWidth: 4.5, lineCap: .round, lineJoin: .round))
                .overlay(
                    RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                        .fill(Color.white)
                        .frame(width: 18, height: 10)
                        .overlay(
                            HStack(spacing: 2.5) {
                                Rectangle()
                                    .fill(Color.black.opacity(0.25))
                                    .frame(width: 1.5, height: 6)
                                Rectangle()
                                    .fill(Color.black.opacity(0.25))
                                    .frame(width: 1.5, height: 6)
                            }
                        )
                        .rotationEffect(.degrees(12))
                        .position(x: 112, y: 84)
                )
                .rotationEffect(
                    .degrees(isPlaying ? 0 : -26),
                    anchor: UnitPoint(x: 22.0 / 140.0, y: 18.0 / 112.0)
                )
                .animation(.spring(response: 0.55, dampingFraction: 0.78), value: isPlaying)

            // 顶部支点圆盘（固定在旋转轴处）
            ZStack {
                Circle()
                    .fill(Color.white.opacity(0.32))
                    .frame(width: 28, height: 28)
                Circle()
                    .fill(Color.white)
                    .frame(width: 18, height: 18)
                Circle()
                    .fill(Color.black.opacity(0.28))
                    .frame(width: 6, height: 6)
            }
            .position(x: 22, y: 18)
        }
        .shadow(color: Color.black.opacity(0.28), radius: 6, x: 0, y: 3)
    }
}

private struct TonearmBodyShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        // 从支点 (22, 18) 斜向下弯折至唱片边缘唱头处
        path.move(to: CGPoint(x: 22, y: 18))
        path.addLine(to: CGPoint(x: 68, y: 69))
        path.addQuadCurve(
            to: CGPoint(x: 82, y: 78),
            control: CGPoint(x: 74, y: 76)
        )
        path.addLine(to: CGPoint(x: 105, y: 83))
        return path
    }
}

// MARK: - Slim White Progress Scrubber (iOS 15+)

private struct SlimProgressScrubber: View {
    @Binding var value: TimeInterval
    let total: TimeInterval
    @Binding var isDragging: Bool
    let onEditingChanged: (Bool) -> Void

    var body: some View {
        GeometryReader { geo in
            let width = max(1, geo.size.width)
            let ratio = max(0, min(1, total > 0 ? value / total : 0))
            let barHeight: CGFloat = isDragging ? 4.5 : 2.5
            let thumbSize: CGFloat = isDragging ? 13 : 9

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.white.opacity(0.25))
                    .frame(height: barHeight)

                Capsule()
                    .fill(Color.white.opacity(0.92))
                    .frame(width: width * ratio, height: barHeight)

                Circle()
                    .fill(Color.white)
                    .frame(width: thumbSize, height: thumbSize)
                    .offset(x: max(0, min(width - thumbSize, width * ratio - thumbSize * 0.5)))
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
        view.tintColor = UIColor.white.withAlphaComponent(0.65)
        view.activeTintColor = UIColor(red: 236.0 / 255.0, green: 65.0 / 255.0, blue: 65.0 / 255.0, alpha: 1.0)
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
                                        .foregroundColor(isCurrent ? Color(red: 236.0 / 255.0, green: 65.0 / 255.0, blue: 65.0 / 255.0) : .primary)
                                        .lineLimit(1)
                                    Text(track.artist)
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                        .lineLimit(1)
                                }

                                Spacer()

                                if isCurrent {
                                    Image(systemName: player.isPlaying ? "speaker.wave.2.fill" : "speaker.fill")
                                        .foregroundColor(Color(red: 236.0 / 255.0, green: 65.0 / 255.0, blue: 65.0 / 255.0))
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
