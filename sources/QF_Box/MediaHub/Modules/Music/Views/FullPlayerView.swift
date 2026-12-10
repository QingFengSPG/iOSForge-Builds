import AVKit
import Combine
import SwiftUI
import UIKit

struct FullPlayerView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var player = AudioPlayerManager.shared

    @State private var showLyricsView: Bool = false
    @State private var showQueueSheet: Bool = false
    @State private var showAddToPlaylistSheet: Bool = false
    @State private var showSleepTimerSheet: Bool = false
    @State private var toastMessage: String?
    @State private var isDraggingSlider: Bool = false
    @State private var sliderValue: TimeInterval = 0
    @State private var discRotationDegrees: Double = 0
    @State private var backdropBaseColor: Color = Color(red: 28.0 / 255.0, green: 74.0 / 255.0, blue: 109.0 / 255.0)

    private let rotationTimer = Timer.publish(every: 1.0 / 30.0, on: .main, in: .common).autoconnect()

    var body: some View {
        ZStack {
            smoothBackdrop

            VStack(spacing: 0) {
                topHeaderBar
                    .padding(.horizontal, 18)
                    .padding(.top, 10)
                    .padding(.bottom, 2)

                if let track = player.currentTrack {
                    if showLyricsView {
                        lyricsContentView(track: track)
                    } else {
                        vinylStageView
                    }

                    bottomControlsSection(track: track)
                        .padding(.horizontal, 24)
                        .padding(.bottom, 16)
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
                    .font(.caption.weight(.medium))
                    .foregroundColor(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(Color.black.opacity(0.72), in: Capsule())
                    .padding(.top, 56)
            }
        }
        .nativeHalfSheet(isPresented: $showQueueSheet, detents: [.medium(), .large()]) {
            PlayQueueSheetView()
        }
        .nativeHalfSheet(isPresented: $showSleepTimerSheet, detents: [.medium(), .large()]) {
            AudioSleepTimerSheetView { message in
                showToast(message)
            }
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
        .onChange(of: player.currentArtwork) { newImage in
            updateBackdropColor(from: newImage)
        }
        .onReceive(rotationTimer) { _ in
            guard player.isPlaying, !showLyricsView, player.currentTrack != nil else { return }
            discRotationDegrees = (discRotationDegrees + 0.5).truncatingRemainder(dividingBy: 360)
        }
        .onAppear {
            sliderValue = player.currentTime
            updateBackdropColor(from: player.currentArtwork)
        }
    }

    // MARK: - Smooth Dominant-Color Gradient Backdrop (1:1 Clean Slate Mood)

    private var smoothBackdrop: some View {
        LinearGradient(
            colors: [
                backdropBaseColor,
                backdropBaseColor.opacity(0.84),
                Color(red: 12.0 / 255.0, green: 26.0 / 255.0, blue: 40.0 / 255.0)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
        .background(Color(red: 12.0 / 255.0, green: 26.0 / 255.0, blue: 40.0 / 255.0))
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 0.45), value: backdropBaseColor)
    }

    // MARK: - Top Header Bar

    private var topHeaderBar: some View {
        HStack {
            Button {
                dismiss()
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 19, weight: .light))
                    .foregroundColor(.white.opacity(0.82))
                    .frame(width: 36, height: 36)
            }

            Spacer()

            if let track = player.currentTrack {
                let headerTitle = track.server == ASMRService.asmrServerKey
                    ? "小耳朵 · 音频"
                    : (MetingPlatform(rawValue: track.server)?.displayName ?? "热门音乐")
                VStack(spacing: 3) {
                    Text(headerTitle)
                        .font(.system(size: 14, weight: .regular))
                        .foregroundColor(.white.opacity(0.84))
                        .lineLimit(1)

                    if player.sleepTimerOption != .off {
                        Button {
                            showSleepTimerSheet = true
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "timer")
                                Text(sleepTimerBadgeLabel)
                            }
                            .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                            .foregroundColor(AppTheme.emerald)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2)
                            .background(Color.white.opacity(0.14), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Spacer()

            Button {
                showAddToPlaylistSheet = true
            } label: {
                Image(systemName: "arrow.uturn.forward.circle")
                    .font(.system(size: 21, weight: .ultraLight))
                    .foregroundColor(.white.opacity(0.78))
                    .frame(width: 36, height: 36)
            }
        }
    }

    // MARK: - 1:1 Vinyl Turntable Stage (No Extra Text Below Disc)

    private var vinylStageView: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let discSize = min(max(220, w - 82), max(220, h - 135), 298)
            let coverSize = discSize * 0.655
            let haloSize = discSize + 20
            let discTopOffset: CGFloat = max(84, (h - discSize) * 0.44)
            let pivotY: CGFloat = max(24, discTopOffset - 76)

            ZStack(alignment: .top) {
                // 黑胶唱片盘体
                ZStack {
                    // 暗色半透明外圈光晕
                    Circle()
                        .fill(Color.black.opacity(0.16))
                        .frame(width: haloSize, height: haloSize)

                    // 黑色黑胶圆盘
                    Circle()
                        .fill(
                            RadialGradient(
                                colors: [
                                    Color(red: 26.0 / 255.0, green: 26.0 / 255.0, blue: 28.0 / 255.0),
                                    Color(red: 11.0 / 255.0, green: 11.0 / 255.0, blue: 13.0 / 255.0),
                                    Color(red: 21.0 / 255.0, green: 21.0 / 255.0, blue: 24.0 / 255.0),
                                    Color(red: 8.0 / 255.0, green: 8.0 / 255.0, blue: 10.0 / 255.0)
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
                                    Color.white.opacity(0.08),
                                    Color.white.opacity(0.0),
                                    Color.white.opacity(0.05),
                                    Color.white.opacity(0.0)
                                ],
                                center: .center
                            )
                            .clipShape(Circle())
                        )
                        .overlay(vinylGrooveRings(discSize: discSize))

                    // 中央圆形封面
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
                                    .foregroundColor(.white.opacity(0.65))
                            }
                        }
                    }
                    .frame(width: coverSize, height: coverSize)
                    .clipShape(Circle())
                    .rotationEffect(.degrees(discRotationDegrees))
                }
                .frame(width: haloSize, height: haloSize)
                .position(x: w * 0.5, y: discTopOffset + haloSize * 0.5)
                .contentShape(Circle())
                .onTapGesture {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        showLyricsView = true
                    }
                }

                // 居中白色唱针支点 + 弯折唱臂 + 唱头（暂停时抬起于唱片右上缘，播放时落于黑胶纹路）
                TurntableTonearmView(isPlaying: player.isPlaying)
                    .frame(width: 260, height: 140)
                    .position(x: w * 0.5, y: pivotY + 48)
                    .allowsHitTesting(false)
            }
            .frame(width: w, height: h)
        }
    }

    private func vinylGrooveRings(discSize: CGFloat) -> some View {
        ZStack {
            ForEach([0.96, 0.91, 0.86, 0.81, 0.76, 0.71], id: \.self) { ratio in
                Circle()
                    .stroke(Color.white.opacity(0.045), lineWidth: 0.65)
                    .frame(width: discSize * ratio, height: discSize * ratio)
            }
        }
    }

    // MARK: - Synchronized LRC Lyrics Mode

    private func lyricsContentView(track: MusicTrack) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Group {
                    if let artwork = player.currentArtwork {
                        Image(uiImage: artwork).resizable().scaledToFill()
                    } else {
                        Color.white.opacity(0.1)
                            .overlay(Image(systemName: "music.note").foregroundColor(.white.opacity(0.7)))
                    }
                }
                .frame(width: 38, height: 38)
                .clipShape(Circle())

                VStack(alignment: .leading, spacing: 2) {
                    Text(track.name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.white)
                        .lineLimit(1)
                    Text(track.artist)
                        .font(.caption)
                        .foregroundColor(.white.opacity(0.65))
                        .lineLimit(1)
                }

                Spacer()

                Text("返回唱片")
                    .font(.caption2)
                    .foregroundColor(.white.opacity(0.55))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Color.white.opacity(0.12), in: Capsule())
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation(.easeInOut(duration: 0.2)) {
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
                        .foregroundColor(.white.opacity(0.55))
                    Text("暂无同步歌词，轻点返回唱片")
                        .font(.subheadline)
                        .foregroundColor(.white.opacity(0.6))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .onTapGesture {
                    withAnimation(.easeInOut(duration: 0.2)) {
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
                        .padding(.horizontal, 24)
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

    // MARK: - Bottom Track Info, Scrubber, Transport & 5-Icon Bar (1:1 Spacing)

    private func bottomControlsSection(track: MusicTrack) -> some View {
        let isFav = player.isFavorite(track)
        let displayedTime = isDraggingSlider ? sliderValue : player.currentTime
        let totalDuration = max(player.duration, 1)

        return VStack(spacing: 16) {
            if let errorMessage = player.errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundColor(Color(red: 1.0, green: 0.45, blue: 0.45))
                    .lineLimit(1)
            }

            // 1. 歌曲名 + 歌手 + 音质胶囊 | 喜欢心形 + 歌词入口
            HStack(alignment: .center, spacing: 14) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(track.name)
                        .font(.system(size: 19, weight: .medium))
                        .foregroundColor(.white.opacity(0.95))
                        .lineLimit(1)

                    HStack(spacing: 8) {
                        Text(track.artist)
                            .font(.system(size: 13.5, weight: .regular))
                            .foregroundColor(.white.opacity(0.62))
                            .lineLimit(1)

                        if track.server == ASMRService.asmrServerKey {
                            Text("原档直链")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundColor(.white.opacity(0.78))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 2.5)
                                .background(Color.white.opacity(0.14), in: Capsule())
                        } else {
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
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundColor(.white.opacity(0.78))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 2.5)
                                    .background(Color.white.opacity(0.14), in: Capsule())
                            }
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
                        .font(.system(size: 22, weight: .light))
                        .foregroundColor(isFav ? Color(red: 236.0 / 255.0, green: 65.0 / 255.0, blue: 65.0 / 255.0) : .white.opacity(0.86))
                        .frame(width: 34, height: 34)
                }

                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        showLyricsView.toggle()
                    }
                } label: {
                    Image(systemName: showLyricsView ? "text.bubble.fill" : "text.bubble")
                        .font(.system(size: 21, weight: .light))
                        .foregroundColor(.white.opacity(0.82))
                        .frame(width: 34, height: 34)
                }
            }

            // 2. 极细白线进度条 + 左右小号时间戳
            VStack(spacing: 3) {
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
                        .font(.system(size: 10.5, weight: .regular).monospacedDigit())
                        .foregroundColor(.white.opacity(0.45))
                    Spacer()
                    Text(player.duration > 0 ? formatTime(player.duration) : "--:--")
                        .font(.system(size: 10.5, weight: .regular).monospacedDigit())
                        .foregroundColor(.white.opacity(0.45))
                }
            }

            // 3. 主播控 5 按钮（循环 / 上一首 / 播放暂停 / 下一首 / 队列）
            HStack {
                Button {
                    player.cyclePlaybackMode()
                    showToast(player.playbackMode.title)
                } label: {
                    Image(systemName: player.playbackMode.symbolName)
                        .font(.system(size: 21, weight: .light))
                        .foregroundColor(.white.opacity(0.68))
                        .frame(width: 36, height: 36)
                }

                Spacer()

                Button {
                    player.playPrevious()
                } label: {
                    Image(systemName: "backward.end.fill")
                        .font(.system(size: 22, weight: .medium))
                        .foregroundColor(.white.opacity(0.86))
                        .frame(width: 44, height: 44)
                }

                Spacer()

                Button {
                    player.togglePlayPause()
                } label: {
                    Group {
                        if player.isLoading {
                            ProgressView()
                                .tint(.white)
                                .frame(width: 52, height: 52)
                        } else {
                            Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: 34, weight: .bold))
                                .foregroundColor(.white.opacity(0.82))
                                .frame(width: 52, height: 52)
                        }
                    }
                }

                Spacer()

                Button {
                    player.playNext(userInitiated: true)
                } label: {
                    Image(systemName: "forward.end.fill")
                        .font(.system(size: 22, weight: .medium))
                        .foregroundColor(.white.opacity(0.86))
                        .frame(width: 44, height: 44)
                }

                Spacer()

                Button {
                    showQueueSheet = true
                } label: {
                    Image(systemName: "text.line.first.and.arrowtriangle.forward")
                        .font(.system(size: 20, weight: .light))
                        .foregroundColor(.white.opacity(0.68))
                        .frame(width: 36, height: 36)
                }
            }
            .padding(.top, 2)

            // 4. 底部 5 项轻量功能图标栏（歌词/唱盘、定时关闭、加歌单、AirPlay、更多）
            HStack {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        showLyricsView.toggle()
                    }
                } label: {
                    Image(systemName: showLyricsView ? "opticaldisc" : "iphone")
                        .font(.system(size: 16, weight: .light))
                        .foregroundColor(.white.opacity(0.55))
                        .frame(width: 36, height: 30)
                }

                Spacer()

                Button {
                    showSleepTimerSheet = true
                } label: {
                    Image(systemName: player.sleepTimerOption == .off ? "timer" : "moon.zzz.fill")
                        .font(.system(size: 16, weight: player.sleepTimerOption == .off ? .light : .semibold))
                        .foregroundColor(player.sleepTimerOption == .off ? .white.opacity(0.55) : AppTheme.emerald)
                        .frame(width: 36, height: 30)
                }

                Spacer()

                Button {
                    showAddToPlaylistSheet = true
                } label: {
                    Image(systemName: "folder.badge.plus")
                        .font(.system(size: 16, weight: .light))
                        .foregroundColor(.white.opacity(0.55))
                        .frame(width: 36, height: 30)
                }

                Spacer()

                PlayerAirPlayButton()
                    .frame(width: 36, height: 30)

                Spacer()

                Menu {
                    Button {
                        showSleepTimerSheet = true
                    } label: {
                        Label("定时关闭 (\(player.sleepTimerOption == .off ? "未开启" : sleepTimerBadgeLabel))", systemImage: "timer")
                    }

                    if track.server != ASMRService.asmrServerKey {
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
                            Label("音质选择 (\(player.audioQuality.shortBadge))", systemImage: "hifispeaker")
                        }
                    }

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
                        withAnimation(.easeInOut(duration: 0.2)) {
                            showLyricsView.toggle()
                        }
                    } label: {
                        Label(showLyricsView ? "查看黑胶唱片" : "查看同步歌词", systemImage: showLyricsView ? "opticaldisc" : "text.quote")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundColor(.white.opacity(0.55))
                        .frame(width: 36, height: 30)
                }
            }
            .padding(.top, 4)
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

    // MARK: - Dominant Color Extractor

    private func updateBackdropColor(from image: UIImage?) {
        guard let image, let extracted = Self.extractMoodColor(from: image) else {
            backdropBaseColor = Color(red: 28.0 / 255.0, green: 74.0 / 255.0, blue: 109.0 / 255.0)
            return
        }
        backdropBaseColor = extracted
    }

    private static func extractMoodColor(from image: UIImage) -> Color? {
        guard let cgImage = image.cgImage else { return nil }
        var bitmap = [UInt8](repeating: 0, count: 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: &bitmap,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        context.interpolationQuality = .medium
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: 1, height: 1))

        // 将主色调压暗并保留色彩倾向，确保与参考图一致的通透高级感
        let r = Double(bitmap[0]) / 255.0
        let g = Double(bitmap[1]) / 255.0
        let b = Double(bitmap[2]) / 255.0

        let maxC = max(r, g, b)
        let scale = maxC > 0.01 ? min(0.46 / maxC, 1.0) : 1.0
        let targetR = max(0.08, min(0.36, r * scale * 0.92 + 0.04))
        let targetG = max(0.11, min(0.38, g * scale * 0.92 + 0.05))
        let targetB = max(0.14, min(0.45, b * scale * 0.92 + 0.07))

        return Color(red: targetR, green: targetG, blue: targetB)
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

    private var sleepTimerBadgeLabel: String {
        switch player.sleepTimerOption {
        case .off:
            return ""
        case .afterCurrentTrack:
            return "本首后停"
        case .minutes:
            return formatCountdown(player.sleepTimerRemainingSeconds)
        }
    }

    private func formatCountdown(_ totalSeconds: Int) -> String {
        let clamped = max(0, totalSeconds)
        let hours = clamped / 3600
        let mins = (clamped % 3600) / 60
        let secs = clamped % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, mins, secs)
        }
        return String(format: "%02d:%02d", mins, secs)
    }

    private func formatTime(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "00:00" }
        let totalSeconds = Int(seconds)
        let mins = totalSeconds / 60
        let secs = totalSeconds % 60
        return String(format: "%02d:%02d", mins, secs)
    }
}

// MARK: - 1:1 Centered Turntable Tonearm (Matches Screenshot Geometry)

private struct TurntableTonearmView: View {
    let isPlaying: Bool

    // 容器尺寸 260 x 140，支点严格位于水平中心 (x = 130, y = 22)
    private let pivot = CGPoint(x: 130, y: 22)

    var body: some View {
        ZStack(alignment: .topLeading) {
            // 旋转唱臂 + 矩形双槽唱头
            ZStack(alignment: .topLeading) {
                TonearmArmPath(pivot: pivot)
                    .stroke(Color.white, style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))

                // 白色矩形唱头（带两道细纹）
                RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                    .fill(Color.white)
                    .frame(width: 24, height: 11)
                    .overlay(
                        HStack(spacing: 3) {
                            Spacer(minLength: 8)
                            Rectangle()
                                .fill(Color.black.opacity(0.26))
                                .frame(width: 1.4, height: 6.5)
                            Rectangle()
                                .fill(Color.black.opacity(0.26))
                                .frame(width: 1.4, height: 6.5)
                        }
                        .padding(.trailing, 3)
                    )
                    .rotationEffect(.degrees(11))
                    .position(x: pivot.x + 114, y: pivot.y + 84)
            }
            .rotationEffect(
                .degrees(isPlaying ? 15 : 0),
                anchor: UnitPoint(x: pivot.x / 260.0, y: pivot.y / 140.0)
            )
            .animation(.spring(response: 0.52, dampingFraction: 0.8), value: isPlaying)

            // 顶部居中支点圆盘（固定在旋转轴处）
            ZStack {
                Circle()
                    .fill(Color.white.opacity(0.32))
                    .frame(width: 30, height: 30)
                Circle()
                    .fill(Color.white)
                    .frame(width: 20, height: 20)
                Circle()
                    .fill(Color.black.opacity(0.22))
                    .frame(width: 7, height: 7)
            }
            .position(pivot)
        }
        .shadow(color: Color.black.opacity(0.25), radius: 5, x: 0, y: 2)
    }
}

private struct TonearmArmPath: Shape {
    let pivot: CGPoint

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: pivot)
        path.addLine(to: CGPoint(x: pivot.x + 60, y: pivot.y + 66))
        path.addQuadCurve(
            to: CGPoint(x: pivot.x + 76, y: pivot.y + 76),
            control: CGPoint(x: pivot.x + 66, y: pivot.y + 73)
        )
        path.addLine(to: CGPoint(x: pivot.x + 104, y: pivot.y + 82))
        return path
    }
}

// MARK: - Slim White Progress Scrubber (1:1 Thin Line + Small Dot)

private struct SlimProgressScrubber: View {
    @Binding var value: TimeInterval
    let total: TimeInterval
    @Binding var isDragging: Bool
    let onEditingChanged: (Bool) -> Void

    var body: some View {
        GeometryReader { geo in
            let width = max(1, geo.size.width)
            let ratio = max(0, min(1, total > 0 ? value / total : 0))
            let barHeight: CGFloat = isDragging ? 3.5 : 1.6
            let thumbSize: CGFloat = isDragging ? 11 : 7

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.white.opacity(0.22))
                    .frame(height: barHeight)

                Capsule()
                    .fill(Color.white.opacity(0.88))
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
        .frame(height: 20)
    }
}

// MARK: - AirPlay Route Picker

private struct PlayerAirPlayButton: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.tintColor = UIColor.white.withAlphaComponent(0.55)
        view.activeTintColor = UIColor(red: 236.0 / 255.0, green: 65.0 / 255.0, blue: 65.0 / 255.0, alpha: 1.0)
        view.prioritizesVideoDevices = false
        return view
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}

// MARK: - Sleep Timer Sheet (Presets + Custom Duration)

private struct AudioSleepTimerSheetView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var player = AudioPlayerManager.shared

    let onSelectFeedback: (String) -> Void

    @State private var customMinutesText: String = "20"

    private let presetMinutes = [10, 15, 30, 45, 60, 90]

    var body: some View {
        NavigationView {
            List {
                if player.sleepTimerOption != .off {
                    Section {
                        HStack(spacing: 12) {
                            Image(systemName: "moon.zzz.fill")
                                .font(.title3)
                                .foregroundColor(AppTheme.emerald)

                            VStack(alignment: .leading, spacing: 2) {
                                Text("定时关闭运行中")
                                    .font(.subheadline.weight(.semibold))
                                Text(statusDescription)
                                    .font(.caption.monospacedDigit())
                                    .foregroundColor(.secondary)
                            }

                            Spacer()

                            Button("关闭定时") {
                                player.setSleepTimer(.off)
                                onSelectFeedback("已关闭定时关闭")
                                dismiss()
                            }
                            .buttonStyle(.bordered)
                            .tint(.red)
                        }
                        .padding(.vertical, 4)
                    }
                }

                Section("快捷时长") {
                    LazyVGrid(
                        columns: [
                            GridItem(.flexible(), spacing: 10),
                            GridItem(.flexible(), spacing: 10),
                            GridItem(.flexible(), spacing: 10)
                        ],
                        spacing: 10
                    ) {
                        ForEach(presetMinutes, id: \.self) { mins in
                            let isSelected = player.sleepTimerOption == .minutes(mins)
                            Button {
                                player.setSleepTimer(.minutes(mins))
                                onSelectFeedback("已设置 \(mins) 分钟后暂停")
                                dismiss()
                            } label: {
                                Text("\(mins) 分钟")
                                    .font(.subheadline.weight(isSelected ? .semibold : .medium))
                                    .foregroundColor(isSelected ? .white : .primary)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 10)
                                    .background(
                                        isSelected ? AppTheme.emerald : Color.secondary.opacity(0.14),
                                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 6)

                    Button {
                        player.setSleepTimer(.afterCurrentTrack)
                        onSelectFeedback("将在播完当前音频后暂停")
                        dismiss()
                    } label: {
                        HStack {
                            Label("播完本首后暂停", systemImage: "music.note")
                            Spacer()
                            if player.sleepTimerOption == .afterCurrentTrack {
                                Image(systemName: "checkmark")
                                    .foregroundColor(AppTheme.emerald)
                            }
                        }
                    }
                }

                Section("自定义时间 (1 - 1440 分钟)") {
                    HStack(spacing: 10) {
                        TextField("输入分钟数", text: $customMinutesText)
                            .keyboardType(.numberPad)
                            .textFieldStyle(.roundedBorder)

                        Text("分钟")
                            .font(.subheadline)
                            .foregroundColor(.secondary)

                        Button("设定") {
                            applyCustomMinutes()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(AppTheme.emerald)
                    }
                    .padding(.vertical, 4)

                    HStack(spacing: 10) {
                        ForEach([-10, -5, 5, 10], id: \.self) { delta in
                            Button(delta > 0 ? "+\(delta)分" : "\(delta)分") {
                                let base = Int(customMinutesText) ?? 20
                                let updated = max(1, min(1440, base + delta))
                                customMinutesText = "\(updated)"
                            }
                            .buttonStyle(.bordered)
                            .frame(maxWidth: .infinity)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("定时关闭")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        dismiss()
                    }
                }
            }
        }
        .onAppear {
            if case .minutes(let mins) = player.sleepTimerOption {
                customMinutesText = "\(mins)"
            }
        }
    }

    private var statusDescription: String {
        switch player.sleepTimerOption {
        case .off:
            return "未开启"
        case .afterCurrentTrack:
            return "将在当前音频播放结束后自动暂停"
        case .minutes:
            let total = max(0, player.sleepTimerRemainingSeconds)
            let h = total / 3600
            let m = (total % 3600) / 60
            let s = total % 60
            if h > 0 {
                return String(format: "剩余 %d:%02d:%02d 后暂停播放", h, m, s)
            }
            return String(format: "剩余 %02d:%02d 后暂停播放", m, s)
        }
    }

    private func applyCustomMinutes() {
        let digits = customMinutesText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let mins = Int(digits), mins >= 1 else {
            onSelectFeedback("请输入 1 - 1440 的整数分钟")
            return
        }
        let clamped = min(mins, 1440)
        player.setSleepTimer(.minutes(clamped))
        onSelectFeedback("已设置 \(clamped) 分钟后暂停")
        dismiss()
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
