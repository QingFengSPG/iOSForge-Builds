import SwiftUI

private enum ASMRNodeFilter: String, CaseIterable, Identifiable {
    case all = "全部"
    case folders = "文件夹"
    case audio = "音频"
    case video = "视频"

    var id: String { rawValue }
}

struct ASMRHomeView: View {
    @ObservedObject private var audioPlayer = AudioPlayerManager.shared

    @State private var currentPath: String = "/"
    @State private var folderPasswords: [String: String] = [:]
    @State private var nodes: [ASMRNode] = []
    @State private var isLoading: Bool = false
    @State private var errorMessage: String?

    @State private var filter: ASMRNodeFilter = .all
    @AppStorage("qf_asmr_sort_option") private var sortOptionRaw: String = ASMRSortOption.defaultOrder.rawValue
    @State private var isSearchExpanded: Bool = false
    @State private var searchQuery: String = ""
    @State private var isSearchMode: Bool = false
    @State private var searchResults: [ASMRNode] = []

    @State private var showingSiteConfigSheet: Bool = false
    @State private var passwordPromptPath: String?
    @State private var passwordInput: String = ""

    @State private var activeVideoVM: HybridVideoPlayerViewModel?
    @State private var isResolvingVideo: Bool = false
    @State private var toastText: String?
    @State private var toastTask: Task<Void, Never>?

    private var sortOption: ASMRSortOption {
        ASMRSortOption(rawValue: sortOptionRaw) ?? .defaultOrder
    }

    private var displayedNodes: [ASMRNode] {
        let base = isSearchMode ? searchResults : nodes
        let filtered: [ASMRNode]
        switch filter {
        case .all:
            filtered = base
        case .folders:
            filtered = base.filter { $0.isDir }
        case .audio:
            filtered = base.filter { $0.mediaKind == .audio }
        case .video:
            filtered = base.filter { $0.mediaKind == .video }
        }
        return ASMRService.sortNodes(filtered, by: sortOption)
    }

    private var currentHostLabel: String {
        URL(string: ASMRConfig.baseURLString)?.host ?? "asmrgay.com"
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
                QFPageHeader(
                    iconName: "headphones",
                    title: "小耳朵"
                ) {
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            isSearchExpanded.toggle()
                            if !isSearchExpanded && isSearchMode {
                                searchQuery = ""
                                isSearchMode = false
                                searchResults = []
                            }
                        }
                    } label: {
                        Image(systemName: isSearchExpanded ? "xmark.circle" : "magnifyingglass")
                    }

                    Button {
                        showingSiteConfigSheet = true
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                    }

                    Button {
                        Task { await loadCurrentDirectory() }
                    } label: {
                        Image(systemName: "arrow.triangle.2.circlepath")
                    }
                }

                if isSearchExpanded {
                    searchBar
                        .padding(.horizontal, 16)
                        .padding(.bottom, 10)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }

                if !isSearchMode {
                    breadcrumbBar
                }

                filterChipsRow

                ScrollView {
                    if isLoading && displayedNodes.isEmpty {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text(isSearchMode ? "正在搜索文件夹资源..." : "正在读取目录...")
                                .font(.subheadline)
                                .foregroundColor(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.top, 80)
                    } else if let errorMessage, displayedNodes.isEmpty {
                        errorStateView(message: errorMessage)
                    } else if displayedNodes.isEmpty {
                        emptyStateView
                    } else {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(displayedNodes.enumerated()), id: \.element.id) { index, node in
                                nodeRow(node)
                                if index < displayedNodes.count - 1 {
                                    Divider()
                                        .padding(.leading, 68)
                                }
                            }
                        }
                        .background(AppTheme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .stroke(AppTheme.hairline, lineWidth: 0.8)
                        )
                        .padding(.horizontal, 16)
                        .padding(.top, 6)
                        .padding(.bottom, 26)
                    }
                }
                .refreshable {
                    if isSearchMode {
                        await performSearch()
                    } else {
                        await loadCurrentDirectory()
                    }
                }
            }
            .background(AppTheme.canvas.ignoresSafeArea())

            if isResolvingVideo {
                HStack(spacing: 8) {
                    ProgressView().tint(.white)
                    Text("正在解析视频直链...")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(.white)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Color.black.opacity(0.8), in: Capsule())
                .padding(.bottom, 24)
            } else if let toastText {
                Text(toastText)
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 9)
                    .background(Color.black.opacity(0.82), in: Capsule())
                    .padding(.bottom, 20)
            }
        }
        .sheet(isPresented: $showingSiteConfigSheet) {
            ASMRSiteConfigSheet {
                currentPath = "/"
                Task { await loadCurrentDirectory() }
            }
        }
        .sheet(
            isPresented: Binding(
                get: { passwordPromptPath != nil },
                set: { active in
                    if !active { passwordPromptPath = nil }
                }
            )
        ) {
            if let path = passwordPromptPath {
                ASMRPasswordSheet(
                    folderPath: path,
                    password: $passwordInput,
                    onConfirm: { pwd in
                        folderPasswords[path] = pwd
                        passwordPromptPath = nil
                        passwordInput = ""
                        Task { await loadDirectory(path: path) }
                    }
                )
            }
        }
        .fullScreenCover(
            isPresented: Binding(
                get: { activeVideoVM != nil },
                set: { active in
                    if !active {
                        activeVideoVM?.cleanupOnDismiss()
                        activeVideoVM = nil
                    }
                }
            )
        ) {
            if let vm = activeVideoVM {
                LandscapeFullscreenPlayerView(viewModel: vm) {
                    vm.cleanupOnDismiss()
                    activeVideoVM = nil
                }
            }
        }
        .task {
            if nodes.isEmpty {
                await loadDirectory(path: currentPath)
            }
        }
    }

    // MARK: - Search & Breadcrumb Bars

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.subheadline)
                .foregroundColor(.secondary)

            TextField("搜索站点文件夹、音频或视频", text: $searchQuery)
                .font(.subheadline)
                .submitLabel(.search)
                .onSubmit {
                    Task { await performSearch() }
                }

            if !searchQuery.isEmpty || isSearchMode {
                Button {
                    searchQuery = ""
                    isSearchMode = false
                    searchResults = []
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

    private var breadcrumbBar: some View {
        let segments = pathSegments(for: currentPath)

        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                if currentPath != "/" {
                    Button {
                        navigateUp()
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "chevron.left")
                                .font(.caption2.weight(.bold))
                            Text("上一级")
                                .font(.caption.weight(.medium))
                        }
                        .foregroundColor(AppTheme.emerald)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(AppTheme.emeraldSoftFill, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    Task { await loadDirectory(path: "/") }
                } label: {
                    Text("根目录")
                        .font(.caption.weight(currentPath == "/" ? .semibold : .regular))
                        .foregroundColor(currentPath == "/" ? AppTheme.emerald : .secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(AppTheme.card, in: Capsule())
                        .overlay(Capsule().stroke(AppTheme.hairline, lineWidth: 0.7))
                }
                .buttonStyle(.plain)

                ForEach(segments, id: \.path) { segment in
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundColor(.secondary.opacity(0.6))

                    Button {
                        Task { await loadDirectory(path: segment.path) }
                    } label: {
                        Text(segment.title)
                            .font(.caption.weight(segment.path == currentPath ? .semibold : .regular))
                            .foregroundColor(segment.path == currentPath ? AppTheme.emerald : .secondary)
                            .lineLimit(1)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(AppTheme.card, in: Capsule())
                            .overlay(Capsule().stroke(AppTheme.hairline, lineWidth: 0.7))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
        }
    }

    private var filterChipsRow: some View {
        HStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(ASMRNodeFilter.allCases) { item in
                        let isSelected = filter == item
                        Button {
                            filter = item
                        } label: {
                            Text(item.rawValue)
                                .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                                .padding(.horizontal, 13)
                                .padding(.vertical, 6)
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
                }
            }

            Menu {
                ForEach(ASMRSortOption.allCases) { option in
                    Button {
                        sortOptionRaw = option.rawValue
                    } label: {
                        if sortOption == option {
                            Label(option.title, systemImage: "checkmark")
                        } else {
                            Label(option.title, systemImage: option.symbolName)
                        }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: sortOption.symbolName)
                        .font(.system(size: 11.5, weight: .semibold))
                    Text(sortOption.shortLabel)
                        .font(.system(size: 12.5, weight: .medium))
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9.5, weight: .semibold))
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .background(
                    sortOption == .defaultOrder ? AppTheme.card : AppTheme.emeraldSoftFill,
                    in: Capsule()
                )
                .overlay(
                    Capsule().stroke(
                        sortOption == .defaultOrder ? AppTheme.hairline : AppTheme.emerald,
                        lineWidth: sortOption == .defaultOrder ? 0.8 : 1.0
                    )
                )
                .foregroundColor(sortOption == .defaultOrder ? .primary.opacity(0.85) : AppTheme.emerald)
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
    }

    // MARK: - Row & Playback Routing

    private func nodeRow(_ node: ASMRNode) -> some View {
        let isAudioPlaying = node.mediaKind == .audio && audioPlayer.currentTrack?.id == "asmr_\(node.path)"

        return Button {
            handleNodeTap(node)
        } label: {
            HStack(spacing: 12) {
                nodeLeadingIcon(node, isAudioPlaying: isAudioPlaying)

                VStack(alignment: .leading, spacing: 3) {
                    Text(node.name)
                        .font(.system(size: 14.5, weight: isAudioPlaying ? .bold : .medium))
                        .foregroundColor(isAudioPlaying ? AppTheme.emerald : .primary)
                        .lineLimit(2)

                    HStack(spacing: 6) {
                        Text(nodeKindTag(node.mediaKind))
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(node.isDir ? AppTheme.emerald : .secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(node.isDir ? AppTheme.emeraldSoftFill : AppTheme.canvas, in: Capsule())

                        if !node.formattedSize.isEmpty {
                            Text(node.formattedSize)
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }

                        if !node.formattedModifiedDate.isEmpty {
                            Text(node.formattedModifiedDate)
                                .font(.caption2.monospacedDigit())
                                .foregroundColor(.secondary.opacity(0.85))
                        }
                    }
                }

                Spacer(minLength: 6)

                if node.isDir {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(.secondary.opacity(0.7))
                } else if isAudioPlaying {
                    Image(systemName: audioPlayer.isPlaying ? "waveform" : "pause.fill")
                        .font(.subheadline)
                        .foregroundColor(AppTheme.emerald)
                } else if node.mediaKind == .audio || node.mediaKind == .video {
                    Image(systemName: "play.circle")
                        .font(.title3)
                        .foregroundColor(AppTheme.emerald.opacity(0.85))
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func nodeLeadingIcon(_ node: ASMRNode, isAudioPlaying: Bool) -> some View {
        if !node.thumb.isEmpty, let url = URL(string: node.thumb) {
            AsyncImage(url: url) { phase in
                switch phase {
                case .success(let image):
                    image.resizable().scaledToFill()
                default:
                    fallbackSymbolIcon(node, isAudioPlaying: isAudioPlaying)
                }
            }
            .frame(width: 44, height: 44)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        } else {
            fallbackSymbolIcon(node, isAudioPlaying: isAudioPlaying)
                .frame(width: 44, height: 44)
        }
    }

    private func fallbackSymbolIcon(_ node: ASMRNode, isAudioPlaying: Bool) -> some View {
        let symbol: String
        let tint: Color
        switch node.mediaKind {
        case .folder:
            symbol = "folder.fill"
            tint = AppTheme.emerald
        case .audio:
            symbol = isAudioPlaying ? "waveform" : "headphones"
            tint = AppTheme.emerald
        case .video:
            symbol = "play.rectangle.fill"
            tint = .blue
        case .image:
            symbol = "photo"
            tint = .secondary
        case .other:
            symbol = "doc"
            tint = .secondary
        }

        return RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(node.isDir || node.mediaKind == .audio ? AppTheme.emeraldSoftFill : AppTheme.canvas)
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(AppTheme.hairline, lineWidth: 0.6)
            )
            .overlay(
                Image(systemName: symbol)
                    .font(.system(size: 18, weight: .medium))
                    .foregroundColor(tint)
            )
    }

    private func nodeKindTag(_ kind: ASMRMediaKind) -> String {
        switch kind {
        case .folder: return "文件夹"
        case .audio: return "音频"
        case .video: return "视频"
        case .image: return "图片"
        case .other: return "文件"
        }
    }

    // MARK: - States

    private func errorStateView(message: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "wifi.exclamationmark")
                .font(.system(size: 32, weight: .light))
                .foregroundColor(.secondary)
            Text(message)
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
            HStack(spacing: 10) {
                Button("重试") {
                    Task { await loadCurrentDirectory() }
                }
                .buttonStyle(.bordered)

                Button("切换站点/镜像") {
                    showingSiteConfigSheet = true
                }
                .buttonStyle(.borderedProminent)
                .tint(AppTheme.emerald)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 64)
        .padding(.horizontal, 24)
    }

    private var emptyStateView: some View {
        VStack(spacing: 10) {
            Image(systemName: "folder")
                .font(.system(size: 34, weight: .light))
                .foregroundColor(.secondary)
            Text("当前文件夹暂无匹配媒体")
                .font(.subheadline)
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 70)
    }

    // MARK: - Actions

    private func handleNodeTap(_ node: ASMRNode) {
        if node.isDir {
            isSearchMode = false
            Task { await loadDirectory(path: node.path) }
            return
        }

        switch node.mediaKind {
        case .audio:
            playAudioNode(node)
        case .video:
            Task { await playVideoNode(node) }
        default:
            showToast("暂不支持预览此文件类型")
        }
    }

    private func playAudioNode(_ node: ASMRNode) {
        let sourceList = ASMRService.sortNodes(isSearchMode ? searchResults : nodes, by: sortOption)
        let folderCover = sourceList.first(where: { $0.mediaKind == .image && !$0.rawURL.isEmpty })?.rawURL
            ?? sourceList.first(where: { !$0.thumb.isEmpty })?.thumb
            ?? ""
        let audioNodes = sourceList.filter { $0.mediaKind == .audio }
        let tracks = audioNodes.map { $0.toMusicTrack(folderCover: folderCover) }
        let targetTrack = node.toMusicTrack(folderCover: folderCover)

        audioPlayer.play(track: targetTrack, in: tracks.isEmpty ? [targetTrack] : tracks)
        NotificationCenter.default.post(name: Notification.Name("QFOpenFullMusicPlayer"), object: nil)
    }

    private func playVideoNode(_ node: ASMRNode) async {
        if audioPlayer.isPlaying {
            audioPlayer.pause()
        }

        isResolvingVideo = true
        let sourceList = ASMRService.sortNodes(isSearchMode ? searchResults : nodes, by: sortOption)
        let videoNodes = sourceList.filter { $0.mediaKind == .video }
        let targetVideos = videoNodes.isEmpty ? [node] : videoNodes
        let startIndex = targetVideos.firstIndex(where: { $0.path == node.path }) ?? 0

        var episodes: [VideoEpisode] = []
        for (idx, item) in targetVideos.enumerated() {
            let resolvedURL: String
            if item.path == node.path {
                if !item.rawURL.isEmpty {
                    resolvedURL = item.rawURL
                } else {
                    do {
                        let url = try await ASMRService.shared.resolvePlayableURL(
                            for: item.path,
                            password: folderPasswords[currentPath] ?? ""
                        )
                        resolvedURL = url.absoluteString
                    } catch {
                        isResolvingVideo = false
                        showToast(error.localizedDescription)
                        return
                    }
                }
            } else if !item.rawURL.isEmpty {
                resolvedURL = item.rawURL
            } else {
                resolvedURL = ASMRService.directFallbackURLString(for: item.path, sign: item.sign)
            }

            episodes.append(
                VideoEpisode(
                    index: idx,
                    title: item.name,
                    url: resolvedURL
                )
            )
        }

        let sourceLine = VideoPlaySource(name: "小耳朵直链", episodes: episodes)
        let detail = VideoDetail(
            sourceId: ASMRService.asmrServerKey,
            sourceName: currentHostLabel,
            vodId: node.path,
            title: node.name,
            cover: node.thumb,
            desc: currentPath,
            playSources: [sourceLine]
        )
        let vm = HybridVideoPlayerViewModel(
            detail: detail,
            playSource: sourceLine,
            initialEpisodeIndex: startIndex
        )
        isResolvingVideo = false
        activeVideoVM = vm
        vm.loadEpisode(at: startIndex)
    }

    private func loadCurrentDirectory() async {
        await loadDirectory(path: currentPath)
    }

    private func loadDirectory(path: String) async {
        isLoading = true
        errorMessage = nil
        currentPath = path
        let pwd = folderPasswords[path] ?? ""

        do {
            let result = try await ASMRService.shared.listDirectory(path: path, password: pwd)
            nodes = result.nodes
        } catch ASMRError.passwordRequired {
            passwordPromptPath = path
            errorMessage = "该目录受密码保护，请输入访问密码"
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    private func performSearch() async {
        let kw = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !kw.isEmpty else { return }

        isSearchMode = true
        isLoading = true
        errorMessage = nil

        do {
            let results = try await ASMRService.shared.search(
                keywords: kw,
                parent: currentPath,
                password: folderPasswords[currentPath] ?? ""
            )
            searchResults = results
            if results.isEmpty {
                errorMessage = "未搜索到匹配资源"
            }
        } catch {
            // 部分站关闭了全局搜索接口时，自动退化为当前目录关键词过滤
            let localMatches = nodes.filter {
                $0.name.localizedCaseInsensitiveContains(kw)
            }
            if !localMatches.isEmpty {
                searchResults = localMatches
                errorMessage = nil
            } else {
                searchResults = []
                errorMessage = error.localizedDescription
            }
        }
        isLoading = false
    }

    private func navigateUp() {
        let components = currentPath.split(separator: "/").dropLast()
        let parent = components.isEmpty ? "/" : "/" + components.joined(separator: "/")
        Task { await loadDirectory(path: parent) }
    }

    private func pathSegments(for path: String) -> [(title: String, path: String)] {
        let parts = path.split(separator: "/").map(String.init)
        var result: [(title: String, path: String)] = []
        var running = ""
        for part in parts {
            running += "/" + part
            result.append((part, running))
        }
        return result
    }

    private func showToast(_ text: String) {
        toastText = text
        toastTask?.cancel()
        toastTask = Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled else { return }
            if toastText == text {
                toastText = nil
            }
        }
    }
}

// MARK: - Site Config & Folder Password Sheets

private struct ASMRSiteConfigSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var baseURL: String = ASMRConfig.baseURLString
    @State private var token: String = ASMRConfig.authToken
    let onSaved: () -> Void

    var body: some View {
        NavigationView {
            Form {
                Section("快捷站点预设") {
                    ForEach(ASMRConfig.presetSites, id: \.url) { preset in
                        Button {
                            baseURL = preset.url
                        } label: {
                            HStack {
                                Text(preset.name)
                                    .foregroundColor(.primary)
                                Spacer()
                                if ASMRConfig.normalizeBaseURL(baseURL) == preset.url {
                                    Image(systemName: "checkmark")
                                        .foregroundColor(AppTheme.emerald)
                                }
                            }
                        }
                    }
                }

                Section("自定义 AList 站点与凭据") {
                    TextField("站点地址 (如 https://www.asmrgay.com)", text: $baseURL)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)

                    SecureField("可选 Authorization Token", text: $token)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                }
            }
            .navigationTitle("小耳朵站点配置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        ASMRConfig.baseURLString = baseURL
                        ASMRConfig.authToken = token
                        onSaved()
                        dismiss()
                    }
                    .disabled(baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}

private struct ASMRPasswordSheet: View {
    @Environment(\.dismiss) private var dismiss
    let folderPath: String
    @Binding var password: String
    let onConfirm: (String) -> Void

    var body: some View {
        NavigationView {
            Form {
                Section("目录密码") {
                    Text(folderPath)
                        .font(.caption)
                        .foregroundColor(.secondary)
                    SecureField("输入该文件夹访问密码", text: $password)
                }
            }
            .navigationTitle("受保护文件夹")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("进入") {
                        onConfirm(password)
                    }
                }
            }
        }
    }
}

#if DEBUG
struct ASMRHomeView_Previews: PreviewProvider {
    static var previews: some View {
        ASMRHomeView()
    }
}
#endif
