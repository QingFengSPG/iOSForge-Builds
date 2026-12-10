import SwiftUI

struct ShortVideoHomeView: View {
    @State private var selectedChannel: ShortVideoChannel = ShortVideoChannel.allChannels[0]
    @State private var selectedSort: String = ""
    @State private var selectedTag: ShortTagItem?
    @State private var selectedTagSort: String = "latest"

    @State private var items: [ShortVideoItem] = []
    @State private var currentPage: Int = 1
    @State private var hasMorePages: Bool = true
    @State private var isLoading: Bool = false
    @State private var isLoadingMore: Bool = false
    @State private var errorMessage: String?

    @State private var isSearchExpanded: Bool = false
    @State private var searchQuery: String = ""
    @State private var searchScope: ShortVideoChannelKind? = nil
    @State private var isSearchMode: Bool = false
    @State private var searchHotItems: [ShortSearchHotItem] = []

    @State private var showingRankSheet: Bool = false
    @State private var showingTagsSheet: Bool = false
    @State private var tagCatalog: ShortTagCatalog = ShortTagCatalog(hot: [], groups: [])
    @State private var isTagCatalogLoading: Bool = false
    @State private var navigatedHotItem: ShortVideoItem?
    @State private var pushHotDetail: Bool = false

    private let gridColumns = [
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10)
    ]

    private var isPostFeedLayout: Bool {
        if isSearchMode {
            return searchScope == .post
        }
        return selectedChannel.kind == .post
    }

    var body: some View {
        VStack(spacing: 0) {
            QFPageHeader(
                iconName: "play.square.stack",
                title: "短视频"
            ) {
                Button {
                    showingRankSheet = true
                } label: {
                    Image(systemName: "chart.bar.fill")
                }

                Button {
                    openTagFilterSheet()
                } label: {
                    Image(systemName: selectedTag == nil ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                        .foregroundColor(selectedTag == nil ? .primary.opacity(0.82) : AppTheme.emerald)
                }

                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        isSearchExpanded.toggle()
                        if isSearchExpanded && searchHotItems.isEmpty {
                            Task { searchHotItems = await HuangguoEdgeClient.shared.fetchSearchHot() }
                        }
                        if !isSearchExpanded && isSearchMode {
                            clearSearchAndReload()
                        }
                    }
                } label: {
                    Image(systemName: isSearchExpanded ? "xmark.circle" : "magnifyingglass")
                }

                Button {
                    Task { await reloadFeed(resetPage: true) }
                } label: {
                    Image(systemName: "arrow.triangle.2.circlepath")
                }
            }

            if isSearchExpanded {
                searchPanel
                    .padding(.horizontal, 16)
                    .padding(.bottom, 10)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }

            if let selectedTag {
                activeTagBanner(selectedTag)
            } else if !isSearchMode {
                channelStrip
                if !selectedChannel.sorts.isEmpty {
                    sortStrip
                }
            }

            ScrollView {
                if isLoading && items.isEmpty {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("正在加载短视频内容...")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 90)
                } else if let errorMessage, items.isEmpty {
                    errorView(message: errorMessage)
                } else if items.isEmpty {
                    emptyView
                } else {
                    if isPostFeedLayout {
                        LazyVStack(spacing: 12) {
                            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                                NavigationLink {
                                    ShortVideoDetailView(summary: item) { tagName in
                                        applyTagFilter(ShortTagItem(name: tagName, slug: tagName))
                                    }
                                } label: {
                                    ShortPostFeedCard(item: item)
                                }
                                .buttonStyle(.plain)
                                .onAppear {
                                    if index >= items.count - 4 && hasMorePages && !isLoadingMore && !isLoading {
                                        Task { await loadNextPage() }
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 6)
                        .padding(.bottom, 26)
                    } else {
                        LazyVGrid(columns: gridColumns, spacing: 12) {
                            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                                NavigationLink {
                                    ShortVideoDetailView(summary: item) { tagName in
                                        applyTagFilter(ShortTagItem(name: tagName, slug: tagName))
                                    }
                                } label: {
                                    ShortVideoPosterCard(item: item)
                                }
                                .buttonStyle(.plain)
                                .onAppear {
                                    if index >= items.count - 6 && hasMorePages && !isLoadingMore && !isLoading {
                                        Task { await loadNextPage() }
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 6)
                        .padding(.bottom, 26)
                    }

                    if isLoadingMore {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text("正在加载更多...")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        .padding(.bottom, 20)
                    }
                }
            }
            .refreshable {
                await reloadFeed(resetPage: true)
            }
        }
        .background(AppTheme.canvas.ignoresSafeArea())
        .navigationTitle("短视频")
        .navigationBarTitleDisplayMode(.inline)
        .background(
            NavigationLink(
                destination: Group {
                    if let hotItem = navigatedHotItem {
                        ShortVideoDetailView(summary: hotItem) { tagName in
                            applyTagFilter(ShortTagItem(name: tagName, slug: tagName))
                        }
                    }
                },
                isActive: $pushHotDetail,
                label: { EmptyView() }
            )
            .hidden()
        )
        .sheet(isPresented: $showingRankSheet) {
            ShortVideoRankSheet { rankItem in
                navigatedHotItem = rankItem
                showingRankSheet = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                    pushHotDetail = true
                }
            }
        }
        .sheet(isPresented: $showingTagsSheet) {
            ShortVideoTagFilterSheet(
                catalog: tagCatalog,
                isLoading: isTagCatalogLoading,
                selectedTag: selectedTag,
                selectedSort: $selectedTagSort,
                onSelectTag: { tag in
                    showingTagsSheet = false
                    applyTagFilter(tag)
                },
                onClearFilter: {
                    showingTagsSheet = false
                    selectedTag = nil
                    Task { await reloadFeed(resetPage: true) }
                }
            )
        }
        .onChange(of: selectedTagSort) { _ in
            if selectedTag != nil {
                Task { await reloadFeed(resetPage: true) }
            }
        }
        .task {
            if items.isEmpty {
                await reloadFeed(resetPage: true)
            }
        }
    }

    // MARK: - Search Panel & Channel / Sort Strips

    private var searchPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.subheadline)
                    .foregroundColor(.secondary)

                TextField("搜索短剧、漫剧、吃瓜关键字", text: $searchQuery)
                    .font(.subheadline)
                    .submitLabel(.search)
                    .onSubmit {
                        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty else { return }
                        isSearchMode = true
                        selectedTag = nil
                        Task { await reloadFeed(resetPage: true) }
                    }

                if !searchQuery.isEmpty || isSearchMode {
                    Button {
                        clearSearchAndReload()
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

            if isSearchMode {
                HStack(spacing: 8) {
                    searchScopePill(title: "全部", scope: nil)
                    searchScopePill(title: "短剧/漫剧", scope: .video)
                    searchScopePill(title: "吃瓜", scope: .post)
                }
            } else if !searchHotItems.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        Text("热搜:")
                            .font(.caption2.weight(.semibold))
                            .foregroundColor(.secondary)

                        ForEach(searchHotItems.prefix(12)) { hot in
                            Button {
                                searchQuery = hot.title
                                isSearchMode = true
                                selectedTag = nil
                                Task { await reloadFeed(resetPage: true) }
                            } label: {
                                Text(hot.title)
                                    .font(.caption2)
                                    .lineLimit(1)
                                    .foregroundColor(.primary.opacity(0.85))
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 4)
                                    .background(AppTheme.card, in: Capsule())
                                    .overlay(Capsule().stroke(AppTheme.hairline, lineWidth: 0.6))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }

    private func searchScopePill(title: String, scope: ShortVideoChannelKind?) -> some View {
        let active = searchScope == scope
        return Button {
            searchScope = scope
            Task { await reloadFeed(resetPage: true) }
        } label: {
            Text(title)
                .font(.caption.weight(active ? .semibold : .regular))
                .foregroundColor(active ? AppTheme.emerald : .secondary)
                .padding(.horizontal, 11)
                .padding(.vertical, 5)
                .background(active ? AppTheme.emeraldSoftFill : AppTheme.card, in: Capsule())
                .overlay(
                    Capsule().stroke(active ? AppTheme.emerald : AppTheme.hairline, lineWidth: active ? 1 : 0.7)
                )
        }
        .buttonStyle(.plain)
    }

    private var channelStrip: some View {
        HStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(ShortVideoChannel.allChannels) { ch in
                        let isSelected = selectedChannel.id == ch.id
                        Button {
                            selectedChannel = ch
                            selectedSort = ch.sorts.first?.value ?? ""
                            Task { await reloadFeed(resetPage: true) }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: ch.iconName)
                                    .font(.system(size: 11, weight: .semibold))
                                Text(ch.label)
                                    .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                            }
                            .padding(.horizontal, 13)
                            .padding(.vertical, 6)
                            .background(isSelected ? AppTheme.emeraldSoftFill : AppTheme.card, in: Capsule())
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

            Button {
                openTagFilterSheet()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "line.3.horizontal.decrease")
                        .font(.system(size: 11, weight: .semibold))
                    Text("筛选")
                        .font(.system(size: 12.5, weight: .semibold))
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .background(AppTheme.card, in: Capsule())
                .overlay(Capsule().stroke(AppTheme.hairline, lineWidth: 0.8))
                .foregroundColor(.primary.opacity(0.85))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
    }

    private var sortStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(selectedChannel.sorts) { opt in
                    let active = (selectedSort.isEmpty ? selectedChannel.sorts.first?.value : selectedSort) == opt.value
                    Button {
                        selectedSort = opt.value
                        Task { await reloadFeed(resetPage: true) }
                    } label: {
                        Text(opt.label)
                            .font(.caption.weight(active ? .semibold : .regular))
                            .foregroundColor(active ? .white : .secondary)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 4)
                            .background(active ? AppTheme.emerald : AppTheme.card, in: Capsule())
                            .overlay(
                                Capsule().stroke(active ? AppTheme.emerald : AppTheme.hairline, lineWidth: 0.7)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
        }
    }

    private func activeTagBanner(_ tag: ShortTagItem) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "number")
                .font(.caption.weight(.bold))
                .foregroundColor(AppTheme.emerald)
            Text(tag.name)
                .font(.caption.weight(.semibold))
                .foregroundColor(.primary)
                .lineLimit(1)

            Spacer()

            HStack(spacing: 4) {
                tagSortMiniPill(title: "最新", value: "latest")
                tagSortMiniPill(title: "最热", value: "hot")
            }

            Button("筛选") {
                openTagFilterSheet()
            }
            .font(.caption.weight(.medium))
            .foregroundColor(AppTheme.emerald)

            Button("清除") {
                selectedTag = nil
                Task { await reloadFeed(resetPage: true) }
            }
            .font(.caption.weight(.medium))
            .foregroundColor(.secondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(AppTheme.card, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(AppTheme.hairline, lineWidth: 0.7))
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
    }

    private func tagSortMiniPill(title: String, value: String) -> some View {
        let active = selectedTagSort == value
        return Button {
            guard selectedTagSort != value else { return }
            selectedTagSort = value
            Task { await reloadFeed(resetPage: true) }
        } label: {
            Text(title)
                .font(.system(size: 11, weight: active ? .semibold : .regular))
                .foregroundColor(active ? .white : .secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(active ? AppTheme.emerald : AppTheme.canvas, in: Capsule())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Error / Empty States

    private func errorView(message: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "wifi.exclamationmark")
                .font(.system(size: 32, weight: .light))
                .foregroundColor(.secondary)
            Text(message)
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
            Button("重试") {
                Task { await reloadFeed(resetPage: true) }
            }
            .buttonStyle(.borderedProminent)
            .tint(AppTheme.emerald)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 70)
        .padding(.horizontal, 24)
    }

    private var emptyView: some View {
        VStack(spacing: 10) {
            Image(systemName: "play.square.stack")
                .font(.system(size: 34, weight: .light))
                .foregroundColor(.secondary)
            Text("暂无相关短视频内容")
                .font(.subheadline)
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 80)
    }

    // MARK: - Actions & Pagination

    private func clearSearchAndReload() {
        searchQuery = ""
        isSearchMode = false
        searchScope = nil
        Task { await reloadFeed(resetPage: true) }
    }

    private func applyTagFilter(_ tag: ShortTagItem) {
        isSearchMode = false
        selectedTag = tag
        Task { await reloadFeed(resetPage: true) }
    }

    private func openTagFilterSheet() {
        showingTagsSheet = true
        if !isTagCatalogLoading {
            Task { await loadTagCatalog() }
        }
    }

    private func loadTagCatalog() async {
        isTagCatalogLoading = true
        if let fetched = try? await HuangguoEdgeClient.shared.fetchTagCatalog(
            currentItems: items,
            kind: selectedChannel.kind
        ) {
            tagCatalog = fetched
        }
        isTagCatalogLoading = false
    }

    private func reloadFeed(resetPage: Bool) async {
        if resetPage {
            currentPage = 1
            hasMorePages = true
        }
        isLoading = true
        errorMessage = nil

        do {
            let result = try await fetchPage(page: 1)
            items = result.items
            currentPage = result.page
            hasMorePages = result.hasMore
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    private func loadNextPage() async {
        guard hasMorePages, !isLoadingMore else { return }
        isLoadingMore = true
        let targetPage = currentPage + 1
        do {
            let result = try await fetchPage(page: targetPage)
            let existingIDs = Set(items.map(\.id))
            let appended = result.items.filter { !existingIDs.contains($0.id) }
            items.append(contentsOf: appended)
            currentPage = result.page
            hasMorePages = result.hasMore && !appended.isEmpty
        } catch {
            // 分页加载失败静默保留当前列表
        }
        isLoadingMore = false
    }

    private func fetchPage(page: Int) async throws -> ShortVideoPage {
        if let selectedTag {
            return try await HuangguoEdgeClient.shared.fetchTagVideos(
                tag: selectedTag,
                preferredKind: selectedChannel.kind,
                page: page,
                sort: selectedTagSort
            )
        }
        if isSearchMode {
            let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            return try await HuangguoEdgeClient.shared.search(query: q, kind: searchScope, page: page)
        }
        let sortVal = selectedSort.isEmpty ? (selectedChannel.sorts.first?.value ?? "") : selectedSort
        return try await HuangguoEdgeClient.shared.fetchFeed(
            channel: selectedChannel,
            sort: sortVal,
            page: page
        )
    }
}

// MARK: - 3-Column Drama / Comic Poster Card (AppTheme)

private struct ShortVideoPosterCard: View {
    let item: ShortVideoItem

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ZStack {
                ShortEncryptedImage(urlString: item.cover, placeholderSymbol: "play.rectangle.fill")
                    .aspectRatio(0.75, contentMode: .fill)
                    .clipped()

                VStack {
                    HStack {
                        Text(item.formattedEpisodeBadge)
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(Color.black.opacity(0.62), in: Capsule())

                        Spacer(minLength: 2)

                        if item.isOriginal {
                            Text("原创")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundColor(.white)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(AppTheme.emerald, in: Capsule())
                        }
                    }
                    .padding(5)

                    Spacer()

                    HStack(spacing: 4) {
                        if item.score > 0 {
                            HStack(spacing: 2) {
                                Image(systemName: "star.fill")
                                    .font(.system(size: 8.5))
                                    .foregroundColor(.yellow)
                                Text(String(format: "%.1f", item.score))
                                    .font(.system(size: 9.5, weight: .bold).monospacedDigit())
                                    .foregroundColor(.white)
                            }
                        }

                        Spacer(minLength: 2)

                        if item.hotCount > 0 {
                            HStack(spacing: 2) {
                                Image(systemName: "flame.fill")
                                    .font(.system(size: 8.5))
                                    .foregroundColor(.orange)
                                Text(item.formattedHotCount)
                                    .font(.system(size: 9.5, weight: .medium).monospacedDigit())
                                    .foregroundColor(.white.opacity(0.92))
                            }
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 5)
                    .background(
                        LinearGradient(
                            colors: [Color.clear, Color.black.opacity(0.78)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                }
            }
            .aspectRatio(0.75, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(AppTheme.hairline, lineWidth: 0.7)
            )

            Text(item.title)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundColor(.primary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)

            HStack(spacing: 4) {
                if let author = item.author {
                    Text(author.name)
                        .font(.system(size: 10.5))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                } else if let firstTag = item.tags.first {
                    Text("#\(firstTag)")
                        .font(.system(size: 10.5))
                        .foregroundColor(AppTheme.emerald)
                        .lineLimit(1)
                }
            }
        }
    }
}

// MARK: - Editorial Feed Card for "吃瓜视频" (Widescreen 16:9 + Full Headline)

private struct ShortPostFeedCard: View {
    let item: ShortVideoItem

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ZStack {
                ShortEncryptedImage(urlString: item.cover, placeholderSymbol: "flame.fill")
                    .aspectRatio(16.0 / 9.0, contentMode: .fill)
                    .clipped()

                VStack {
                    HStack {
                        Text("吃瓜视频")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .background(AppTheme.emerald, in: Capsule())

                        Spacer()

                        if item.hotCount > 0 {
                            HStack(spacing: 3) {
                                Image(systemName: "flame.fill")
                                    .font(.system(size: 10))
                                    .foregroundColor(.orange)
                                Text("\(item.formattedHotCount) 热度")
                                    .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                                    .foregroundColor(.white)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .background(Color.black.opacity(0.65), in: Capsule())
                        }
                    }
                    .padding(10)

                    Spacer()
                }
            }
            .aspectRatio(16.0 / 9.0, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

            Text(item.title)
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(.primary)
                .lineLimit(3)
                .multilineTextAlignment(.leading)

            HStack(spacing: 6) {
                ForEach(item.tags.prefix(3), id: \.self) { tag in
                    Text("#\(tag)")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundColor(AppTheme.emerald)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(AppTheme.emeraldSoftFill, in: Capsule())
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                if !item.createdAt.isEmpty {
                    Text(String(item.createdAt.prefix(10)))
                        .font(.caption2.monospacedDigit())
                        .foregroundColor(.secondary)
                }
            }
        }
        .padding(12)
        .background(AppTheme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(AppTheme.hairline, lineWidth: 0.8)
        )
    }
}

// MARK: - Rankings Sheet

private struct ShortVideoRankSheet: View {
    @Environment(\.dismiss) private var dismiss
    let onSelect: (ShortVideoItem) -> Void

    @State private var selectedKind: ShortVideoRankKind = .hot
    @State private var items: [ShortVideoItem] = []
    @State private var isLoading: Bool = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationView {
            VStack(spacing: 0) {
                Picker("榜单类型", selection: $selectedKind) {
                    ForEach(ShortVideoRankKind.allCases) { kind in
                        Text(kind.title).tag(kind)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)

                if isLoading && items.isEmpty {
                    Spacer()
                    ProgressView("正在加载榜单...")
                    Spacer()
                } else if let errorMessage, items.isEmpty {
                    Spacer()
                    VStack(spacing: 10) {
                        Text(errorMessage)
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                        Button("重试") {
                            Task { await loadRank() }
                        }
                        .buttonStyle(.bordered)
                    }
                    Spacer()
                } else {
                    List {
                        ForEach(Array(items.enumerated()), id: \.element.id) { idx, item in
                            Button {
                                onSelect(item)
                            } label: {
                                HStack(spacing: 12) {
                                    Text("\(item.rank ?? (idx + 1))")
                                        .font(.headline.monospacedDigit())
                                        .foregroundColor(rankColor(idx + 1))
                                        .frame(width: 26)

                                    ShortEncryptedImage(urlString: item.cover)
                                        .frame(width: 50, height: 66)
                                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(item.title)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundColor(.primary)
                                            .lineLimit(2)

                                        HStack(spacing: 6) {
                                            Text(item.formattedEpisodeBadge)
                                                .font(.caption2)
                                                .foregroundColor(AppTheme.emerald)
                                            if item.score > 0 {
                                                Text(String(format: "%.1f分", item.score))
                                                    .font(.caption2.monospacedDigit())
                                                    .foregroundColor(.secondary)
                                            }
                                            if item.hotCount > 0 {
                                                Text("· \(item.formattedHotCount)热播")
                                                    .font(.caption2.monospacedDigit())
                                                    .foregroundColor(.secondary)
                                            }
                                        }
                                    }

                                    Spacer()
                                }
                                .padding(.vertical, 2)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle("短剧榜单")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .onChange(of: selectedKind) { _ in
                Task { await loadRank() }
            }
            .onChange(of: selectedTagSort) { _ in
            if selectedTag != nil {
                Task { await reloadFeed(resetPage: true) }
            }
        }
        .task {
                await loadRank()
            }
        }
    }

    private func rankColor(_ rank: Int) -> Color {
        switch rank {
        case 1: return .orange
        case 2: return AppTheme.emerald
        case 3: return .blue
        default: return .secondary
        }
    }

    private func loadRank() async {
        isLoading = true
        errorMessage = nil
        do {
            items = try await HuangguoEdgeClient.shared.fetchRank(kind: selectedKind)
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }
}

// MARK: - Grouped Tag Filter Sheet

private struct ShortVideoTagFilterSheet: View {
    @Environment(\.dismiss) private var dismiss
    let catalog: ShortTagCatalog
    let isLoading: Bool
    let selectedTag: ShortTagItem?
    @Binding var selectedSort: String
    let onSelectTag: (ShortTagItem) -> Void
    let onClearFilter: () -> Void

    private let columns = [
        GridItem(.adaptive(minimum: 84), spacing: 8)
    ]

    var body: some View {
        NavigationView {
            ScrollView {
                if isLoading && catalog.hot.isEmpty && catalog.groups.isEmpty {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("正在从视频源获取标签...")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    }
                    .padding(.top, 60)
                } else {
                    VStack(alignment: .leading, spacing: 18) {
                        HStack(spacing: 10) {
                            Picker("排序", selection: $selectedSort) {
                                Text("最新排序").tag("latest")
                                Text("最热排序").tag("hot")
                            }
                            .pickerStyle(.segmented)

                            if selectedTag != nil {
                                Button("清除筛选") {
                                    onClearFilter()
                                }
                                .font(.caption.weight(.semibold))
                                .foregroundColor(.red)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(Color.red.opacity(0.1), in: Capsule())
                            }
                        }

                        if !catalog.hot.isEmpty {
                            tagSectionView(title: "热门标签", tags: catalog.hot)
                        }

                        ForEach(catalog.groups) { group in
                            tagSectionView(title: group.name, tags: group.tags)
                        }
                    }
                    .padding(16)
                }
            }
            .background(AppTheme.canvas.ignoresSafeArea())
            .navigationTitle("按标签筛选")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }

    private func tagSectionView(title: String, tags: [ShortTagItem]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.subheadline.weight(.bold))
                .foregroundColor(.primary)

            LazyVGrid(columns: columns, spacing: 8) {
                ForEach(tags) { tag in
                    let isSelected = selectedTag?.id == tag.id || selectedTag?.name == tag.name
                    Button {
                        onSelectTag(tag)
                    } label: {
                        Text(tag.count > 1 ? "#\(tag.name) · \(tag.count)" : "#\(tag.name)")
                            .font(.caption.weight(isSelected ? .bold : .medium))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                            .frame(maxWidth: .infinity)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 9)
                            .background(
                                isSelected ? AppTheme.emerald : AppTheme.card,
                                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .stroke(isSelected ? AppTheme.emerald : AppTheme.hairline, lineWidth: 0.7)
                            )
                            .foregroundColor(isSelected ? .white : .primary)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}
