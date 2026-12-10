import SwiftUI

struct IPTVHomeView: View {
    @State private var sources: [IPTVSourceConfig] = IPTVConfigStore.allSources()
    @State private var selectedSourceId: String = IPTVConfigStore.selectedSourceId
    @State private var epgURLString: String = IPTVConfigStore.epgURLString
    @State private var logoTemplateString: String = IPTVConfigStore.logoTemplateString

    @State private var channels: [IPTVChannel] = []
    @State private var epgIndex: IPTVEPGIndex = .empty
    @State private var favoriteNames: Set<String> = IPTVConfigStore.loadFavorites()

    @State private var selectedGroup: String = "__ALL__"
    @State private var isSearchExpanded: Bool = false
    @State private var searchQuery: String = ""

    @State private var isLoading: Bool = false
    @State private var isLoadingEPG: Bool = false
    @State private var errorMessage: String?
    @State private var showingSettingsSheet: Bool = false

    private var selectedSource: IPTVSourceConfig {
        sources.first(where: { $0.id == selectedSourceId }) ?? sources[0]
    }

    private var availableGroups: [String] {
        var seen = Set<String>()
        var result: [String] = []
        for ch in channels {
            if seen.insert(ch.group).inserted {
                result.append(ch.group)
            }
        }
        return result
    }

    private var filteredChannels: [IPTVChannel] {
        let base: [IPTVChannel]
        if selectedGroup == "__FAV__" {
            base = channels.filter { favoriteNames.contains($0.name) }
        } else if selectedGroup == "__ALL__" {
            base = channels
        } else {
            base = channels.filter { $0.group == selectedGroup }
        }

        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return base }

        let lower = trimmed.lowercased()
        return base.filter { ch in
            if ch.name.lowercased().contains(lower) || ch.group.lowercased().contains(lower) {
                return true
            }
            if let prog = epgIndex.summary(for: ch).current?.title.lowercased(), prog.contains(lower) {
                return true
            }
            return false
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            QFPageHeader(
                iconName: "tv",
                title: "直播",
                subtitle: headerSubtitle
            ) {
                Button {
                    showingSettingsSheet = true
                } label: {
                    Image(systemName: "slider.horizontal.3")
                }

                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        isSearchExpanded.toggle()
                        if !isSearchExpanded {
                            searchQuery = ""
                        }
                    }
                } label: {
                    Image(systemName: isSearchExpanded ? "xmark.circle" : "magnifyingglass")
                }

                Button {
                    Task { await reloadAll(forceEPG: true) }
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

            if !channels.isEmpty {
                groupChipStrip
            }

            ScrollView {
                if isLoading && channels.isEmpty {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("正在加载直播频道与 EPG 节目单...")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 90)
                } else if let errorMessage, channels.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "wifi.exclamationmark")
                            .font(.system(size: 32, weight: .light))
                            .foregroundColor(.secondary)
                        Text(errorMessage)
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                        HStack(spacing: 10) {
                            Button("重试") {
                                Task { await reloadAll(forceEPG: false) }
                            }
                            .buttonStyle(.bordered)

                            Button("切换/导入直播源") {
                                showingSettingsSheet = true
                            }
                            .font(.subheadline.weight(.medium))
                            .foregroundColor(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(AppTheme.emerald, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 24)
                    .padding(.top, 70)
                } else if filteredChannels.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: selectedGroup == "__FAV__" ? "heart.slash" : "tv")
                            .font(.system(size: 32, weight: .light))
                            .foregroundColor(.secondary)
                        Text(selectedGroup == "__FAV__" ? "暂无收藏的电视频道" : "未找到匹配的直播频道")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 80)
                } else {
                    LazyVStack(spacing: 10) {
                        ForEach(filteredChannels) { channel in
                            let summary = epgIndex.summary(for: channel)
                            let fav = favoriteNames.contains(channel.name)
                            NavigationLink {
                                IPTVPlayerDetailView(
                                    channel: channel,
                                    epgSummary: summary,
                                    logoTemplate: logoTemplateString,
                                    isFavorite: fav,
                                    onToggleFavorite: { toggleFavorite(channel.name) }
                                )
                            } label: {
                                IPTVChannelCard(
                                    channel: channel,
                                    epgSummary: summary,
                                    logoTemplate: logoTemplateString,
                                    isFavorite: fav,
                                    onToggleFavorite: { toggleFavorite(channel.name) }
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 4)
                    .padding(.bottom, 26)
                }
            }
            .refreshable {
                await reloadAll(forceEPG: true)
            }
        }
        .background(AppTheme.canvas.ignoresSafeArea())
        .sheet(isPresented: $showingSettingsSheet) {
            IPTVSourceSettingsSheet(
                sources: $sources,
                selectedSourceId: $selectedSourceId,
                epgURLString: $epgURLString,
                logoTemplateString: $logoTemplateString,
                onApplyAndReload: { forceEPG in
                    Task { await reloadAll(forceEPG: forceEPG) }
                }
            )
        }
        .task {
            if channels.isEmpty {
                await reloadAll(forceEPG: false)
            }
        }
    }

    private var headerSubtitle: String {
        if isLoading {
            return "\(selectedSource.name) · 加载中..."
        }
        let epgTag = isLoadingEPG
            ? "EPG 解析中"
            : (epgIndex.channelCount > 0 ? "EPG \(epgIndex.channelCount) 路" : "无 EPG")
        return "\(selectedSource.name) · \(channels.count) 台 · \(epgTag)"
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.subheadline)
                .foregroundColor(.secondary)

            TextField("搜索频道名或正在播出的节目（如 CCTV、卫视）", text: $searchQuery)
                .font(.subheadline)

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

    private var groupChipStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                groupChip(title: "全部", id: "__ALL__")
                groupChip(title: "收藏", id: "__FAV__")
                ForEach(availableGroups, id: \.self) { group in
                    groupChip(title: group, id: group)
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 10)
        }
    }

    private func groupChip(title: String, id: String) -> some View {
        let active = selectedGroup == id
        return Button {
            selectedGroup = id
        } label: {
            Text(title)
                .font(.system(size: 13, weight: active ? .semibold : .regular))
                .foregroundColor(active ? AppTheme.emerald : .primary.opacity(0.85))
                .padding(.horizontal, 13)
                .padding(.vertical, 6)
                .background(active ? AppTheme.emeraldSoftFill : AppTheme.card, in: Capsule())
                .overlay(
                    Capsule().stroke(
                        active ? AppTheme.emerald : AppTheme.hairline,
                        lineWidth: active ? 1.0 : 0.8
                    )
                )
        }
        .buttonStyle(.plain)
    }

    private func toggleFavorite(_ channelName: String) {
        if favoriteNames.contains(channelName) {
            favoriteNames.remove(channelName)
        } else {
            favoriteNames.insert(channelName)
        }
        IPTVConfigStore.saveFavorites(favoriteNames)
    }

    private func reloadAll(forceEPG: Bool) async {
        isLoading = true
        isLoadingEPG = true
        errorMessage = nil

        let currentSource = selectedSource
        let targetEPGURL = epgURLString
        IPTVConfigStore.selectedSourceId = currentSource.id

        async let epgTask = IPTVService.shared.fetchEPGIfNeeded(
            epgURLString: targetEPGURL,
            forceRefresh: forceEPG
        )

        do {
            let loaded = try await IPTVService.shared.fetchChannels(for: currentSource)
            channels = loaded
            if selectedGroup != "__ALL__" && selectedGroup != "__FAV__" && !loaded.contains(where: { $0.group == selectedGroup }) {
                selectedGroup = "__ALL__"
            }
        } catch {
            errorMessage = error.localizedDescription
        }

        epgIndex = await epgTask
        isLoadingEPG = false
        isLoading = false
    }
}

// MARK: - Channel Row Card

private struct IPTVChannelCard: View {
    let channel: IPTVChannel
    let epgSummary: IPTVChannelEPGSummary
    let logoTemplate: String
    let isFavorite: Bool
    let onToggleFavorite: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            IPTVLogoImageView(channel: channel, logoTemplate: logoTemplate)
                .frame(width: 48, height: 48)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(AppTheme.hairline, lineWidth: 0.7)
                )

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(channel.name)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(.primary)
                        .lineLimit(1)

                    if channel.lines.count > 1 {
                        Text("\(channel.lines.count)路")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(AppTheme.emerald)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(AppTheme.emeraldSoftFill, in: Capsule())
                    }
                }

                if let current = epgSummary.current {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(AppTheme.emerald)
                            .frame(width: 5.5, height: 5.5)
                        Text("\(current.timeRangeText) \(current.title)")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }

                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(Color(.secondarySystemFill))
                                .frame(height: 2.5)
                            Capsule()
                                .fill(AppTheme.emerald)
                                .frame(
                                    width: max(4, geo.size.width * current.progress()),
                                    height: 2.5
                                )
                        }
                    }
                    .frame(height: 3)
                } else {
                    Text(channel.group)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 4)

            Button(action: onToggleFavorite) {
                Image(systemName: isFavorite ? "heart.fill" : "heart")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(isFavorite ? .red : .secondary.opacity(0.75))
                    .frame(width: 30, height: 30)
            }
            .buttonStyle(.plain)

            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(.secondary.opacity(0.6))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(AppTheme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(AppTheme.hairline, lineWidth: 0.8)
        )
    }
}

// MARK: - IPTV Source & EPG/Logo Settings Sheet

private struct IPTVSourceSettingsSheet: View {
    @Environment(\.dismiss) private var dismiss

    @Binding var sources: [IPTVSourceConfig]
    @Binding var selectedSourceId: String
    @Binding var epgURLString: String
    @Binding var logoTemplateString: String
    let onApplyAndReload: (_ forceEPG: Bool) -> Void

    @State private var showingAddForm: Bool = false
    @State private var newName: String = ""
    @State private var newInputMode: Int = 0 // 0 = URL, 1 = Raw Text
    @State private var newURL: String = ""
    @State private var newRawText: String = ""

    @State private var draftEPG: String = ""
    @State private var draftLogo: String = ""

    var body: some View {
        NavigationView {
            Form {
                Section {
                    ForEach(sources) { src in
                        Button {
                            selectedSourceId = src.id
                            IPTVConfigStore.selectedSourceId = src.id
                            onApplyAndReload(false)
                            dismiss()
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Text(src.name)
                                            .font(.body)
                                            .foregroundColor(.primary)
                                        if src.isBuiltin {
                                            Text("内置")
                                                .font(.caption2)
                                                .foregroundColor(.secondary)
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 1)
                                                .background(Color(.secondarySystemFill), in: Capsule())
                                        }
                                    }
                                    Text(src.hasInlineContent ? "本地粘贴 M3U / TXT 文本" : src.urlString)
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                                if src.id == selectedSourceId {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundColor(AppTheme.emerald)
                                }
                            }
                        }
                    }
                    .onDelete(perform: deleteCustomSources)

                    Button {
                        withAnimation { showingAddForm.toggle() }
                    } label: {
                        Label(showingAddForm ? "收起导入面板" : "导入自定义直播源 (.m3u / .txt)", systemImage: "plus.circle")
                            .foregroundColor(AppTheme.emerald)
                    }
                } header: {
                    Text("直播源订阅 (\(sources.count))")
                }

                if showingAddForm {
                    Section {
                        TextField("源名称（例如：自用高清源）", text: $newName)
                        Picker("导入方式", selection: $newInputMode) {
                            Text("订阅链接").tag(0)
                            Text("粘贴 M3U/TXT").tag(1)
                        }
                        .pickerStyle(.segmented)

                        if newInputMode == 0 {
                            TextField("https://example.com/live.m3u", text: $newURL)
                                .keyboardType(.URL)
                                .autocapitalization(.none)
                                .disableAutocorrection(true)
                        } else {
                            TextEditor(text: $newRawText)
                                .font(.caption.monospaced())
                                .frame(minHeight: 110)
                                .autocapitalization(.none)
                                .disableAutocorrection(true)
                        }

                        Button("保存并切换") {
                            saveNewSource()
                        }
                        .disabled(
                            newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                            (newInputMode == 0
                                ? newURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                : newRawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        )
                    } header: {
                        Text("新增直播源")
                    }
                }

                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("EPG 节目单地址 (XMLTV)")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        TextField(IPTVConfigStore.defaultEPGURL, text: $draftEPG)
                            .keyboardType(.URL)
                            .autocapitalization(.none)
                            .disableAutocorrection(true)
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text("台标库模板（自动替换“节目名”）")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        TextField(IPTVConfigStore.defaultLogoTemplate, text: $draftLogo)
                            .keyboardType(.URL)
                            .autocapitalization(.none)
                            .disableAutocorrection(true)
                    }

                    HStack {
                        Button("恢复肥羊默认配置") {
                            draftEPG = IPTVConfigStore.defaultEPGURL
                            draftLogo = IPTVConfigStore.defaultLogoTemplate
                        }
                        .font(.caption.weight(.medium))
                        .foregroundColor(.secondary)

                        Spacer()

                        Button("应用并刷新 EPG") {
                            epgURLString = draftEPG.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                ? IPTVConfigStore.defaultEPGURL
                                : draftEPG.trimmingCharacters(in: .whitespacesAndNewlines)
                            logoTemplateString = draftLogo.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                ? IPTVConfigStore.defaultLogoTemplate
                                : draftLogo.trimmingCharacters(in: .whitespacesAndNewlines)
                            IPTVConfigStore.epgURLString = epgURLString
                            IPTVConfigStore.logoTemplateString = logoTemplateString
                            onApplyAndReload(true)
                            dismiss()
                        }
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(AppTheme.emerald)
                    }
                } header: {
                    Text("EPG 节目单与台标库")
                } footer: {
                    Text("默认使用 https://epg.v1.mk/fy.xml 解析节目预告，并通过 https://epg.v1.mk/logo/节目名.png 匹配台标。")
                }
            }
            .navigationTitle("直播设置与片源")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .onAppear {
                draftEPG = epgURLString
                draftLogo = logoTemplateString
            }
        }
    }

    private func saveNewSource() {
        let trimmedName = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        let config = IPTVSourceConfig(
            id: "custom_\(UUID().uuidString)",
            name: trimmedName,
            urlString: newInputMode == 0 ? newURL.trimmingCharacters(in: .whitespacesAndNewlines) : "",
            rawText: newInputMode == 1 ? newRawText : nil,
            isBuiltin: false
        )
        var customs = IPTVConfigStore.loadCustomSources()
        customs.append(config)
        IPTVConfigStore.saveCustomSources(customs)
        sources = IPTVConfigStore.allSources()
        selectedSourceId = config.id
        IPTVConfigStore.selectedSourceId = config.id
        onApplyAndReload(false)
        dismiss()
    }

    private func deleteCustomSources(at offsets: IndexSet) {
        let targets = offsets.map { sources[$0] }.filter { !$0.isBuiltin }
        guard !targets.isEmpty else { return }
        let targetIDs = Set(targets.map(\.id))
        let remainingCustoms = IPTVConfigStore.loadCustomSources().filter { !targetIDs.contains($0.id) }
        IPTVConfigStore.saveCustomSources(remainingCustoms)
        sources = IPTVConfigStore.allSources()
        if targetIDs.contains(selectedSourceId) {
            selectedSourceId = IPTVConfigStore.builtInSources[0].id
            IPTVConfigStore.selectedSourceId = selectedSourceId
            onApplyAndReload(false)
        }
    }
}
