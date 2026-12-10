import GRDB
import SwiftUI

struct VideoHomeView: View {
    let customSources: [VideoSourceConfig]?
    let pageTitle: String
    let headerIcon: String
    let headerSubtitleFallback: String
    let showsSourceStrip: Bool
    let showsSourceManager: Bool

    init(
        customSources: [VideoSourceConfig]? = nil,
        pageTitle: String = "影视",
        headerIcon: String = "film",
        headerSubtitleFallback: String = "QF盒子 · 多源聚合",
        showsSourceStrip: Bool = false,
        showsSourceManager: Bool = true
    ) {
        self.customSources = customSources
        self.pageTitle = pageTitle
        self.headerIcon = headerIcon
        self.headerSubtitleFallback = headerSubtitleFallback
        self.showsSourceStrip = showsSourceStrip
        self.showsSourceManager = showsSourceManager
    }

    @State private var sources: [VideoSourceConfig] = []
    @State private var selectedSourceId: String?

    @State private var categories: [VideoCategory] = []
    @State private var selectedCategoryId: String? = nil
    @State private var videos: [VideoSummary] = []
    @State private var currentPage: Int = 1
    @State private var hasMorePages: Bool = true

    @State private var isSearchExpanded: Bool = false
    @State private var searchQuery: String = ""
    @State private var isSearchingMode: Bool = false
    @State private var searchChunks: [VideoSearchChunk] = []
    @State private var searchTask: Task<Void, Never>?

    @State private var isLoading: Bool = false
    @State private var isLoadingMore: Bool = false
    @State private var errorMessage: String?
    @State private var navigateToSourceManager: Bool = false
    @State private var isSourceDropdownOpen: Bool = false
    @State private var isCategoryDropdownOpen: Bool = false

    private var selectedSource: VideoSourceConfig? {
        if let selectedSourceId, let match = sources.first(where: { $0.id == selectedSourceId }) {
            return match
        }
        return sources.first(where: \.isEnabled) ?? sources.first
    }

    private let gridColumns = [
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10)
    ]

    var body: some View {
        VStack(spacing: 0) {
            QFPageHeader(
                iconName: headerIcon,
                title: pageTitle,
                subtitle: selectedSource.map { "\($0.name) · 在线直连" } ?? headerSubtitleFallback
            ) {
                Menu {
                    if !sources.filter(\.isEnabled).isEmpty {
                        Section("切换片源") {
                            ForEach(sources.filter(\.isEnabled)) { source in
                                Button {
                                    selectSource(source)
                                } label: {
                                    if source.id == selectedSource?.id {
                                        Label(source.name, systemImage: "checkmark")
                                    } else {
                                        Text(source.name)
                                    }
                                }
                            }
                        }
                    }
                    if showsSourceManager {
                        Section {
                            Button {
                                navigateToSourceManager = true
                            } label: {
                                Label("片源管理", systemImage: "slider.horizontal.3")
                            }
                        }
                    }
                } label: {
                    Image(systemName: "chart.bar.fill")
                }

                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        isSearchExpanded.toggle()
                        if !isSearchExpanded && isSearchingMode {
                            searchQuery = ""
                            cancelSearch()
                        }
                    }
                } label: {
                    Image(systemName: isSearchExpanded ? "xmark.circle" : "magnifyingglass")
                }

                Button {
                    if isSearchingMode {
                        startConcurrentSearch()
                    } else {
                        Task { await loadBrowseData(reset: true) }
                    }
                } label: {
                    Image(systemName: "arrow.triangle.2.circlepath")
                }
            }

            if isSearchExpanded {
                inlineSearchBar
                    .padding(.horizontal, 16)
                    .padding(.bottom, 10)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }

            ScrollView {
                if sources.isEmpty {
                    emptySourcesGuide
                } else if isSearchingMode {
                    concurrentSearchContent
                } else {
                    browseContent
                }
            }
            .refreshable {
                if !isSearchingMode && !sources.isEmpty {
                    await loadBrowseData(reset: true)
                }
            }
        }
        .background(AppTheme.canvas.ignoresSafeArea())
        .navigationTitle(pageTitle)
        .navigationBarTitleDisplayMode(.inline)
        .background(
            NavigationLink(
                destination: VideoSourceManagerView(),
                isActive: $navigateToSourceManager,
                label: { EmptyView() }
            )
            .hidden()
        )
        .onAppear {
            loadSourcesFromDB()
        }
    }

    // MARK: - Inline Search Bar

    private var inlineSearchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.subheadline)
                .foregroundColor(.secondary)

            TextField("搜索影片（多源并发）", text: $searchQuery)
                .font(.subheadline)
                .submitLabel(.search)
                .onSubmit {
                    startConcurrentSearch()
                }

            if !searchQuery.isEmpty {
                Button {
                    searchQuery = ""
                    if isSearchingMode {
                        cancelSearch()
                    }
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

    // MARK: - Browse Mode

    @ViewBuilder
    private var browseContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            if showsSourceStrip {
                compactTwoRowFilterPanel
            } else if !categories.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        categoryChip(title: "全部", id: nil)
                        ForEach(categories) { category in
                            categoryChip(title: category.name, id: category.id)
                        }
                    }
                    .padding(.horizontal, 16)
                }
            }

            if isLoading && videos.isEmpty {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("正在加载...")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 70)
            } else if let errorMessage, videos.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "wifi.exclamationmark")
                        .font(.system(size: 30, weight: .light))
                        .foregroundColor(.secondary)
                    Text(errorMessage)
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                    HStack(spacing: 10) {
                        Button("重试") {
                            Task { await loadCategoriesAndInitialList(allowFailover: false) }
                        }
                        .buttonStyle(.bordered)

                        let enabledSources = sources.filter(\.isEnabled)
                        if enabledSources.count > 1 {
                            Menu {
                                ForEach(enabledSources) { source in
                                    Button(source.name) {
                                        selectSource(source)
                                    }
                                }
                            } label: {
                                Label("切换片源", systemImage: "arrow.left.arrow.right")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundColor(.white)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 8)
                                    .background(AppTheme.emerald, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 60)
                .padding(.horizontal, 24)
            } else if videos.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "film")
                        .font(.system(size: 30, weight: .light))
                        .foregroundColor(.secondary)
                    Text(selectedCategoryId == nil ? "暂无影片数据" : "该分类下暂无可用影片")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                    if selectedCategoryId != nil {
                        Button("查看全部分类") {
                            selectedCategoryId = nil
                            isCategoryDropdownOpen = false
                            Task { await loadBrowseData(reset: true) }
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundColor(AppTheme.emerald)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(AppTheme.emeraldSoftFill, in: Capsule())
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 60)
            } else {
                LazyVGrid(columns: gridColumns, spacing: 14) {
                    ForEach(Array(videos.enumerated()), id: \.element.id) { index, item in
                        if let source = selectedSource {
                            NavigationLink {
                                VideoDetailView(summary: item, source: source)
                            } label: {
                                VideoPosterCard(summary: item)
                            }
                            .buttonStyle(.plain)
                            .onAppear {
                                if index >= videos.count - 4 && hasMorePages && !isLoadingMore && !isLoading {
                                    Task { await loadNextPage() }
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)

                if isLoadingMore {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("加载更多...")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                }
            }
        }
        .padding(.top, 2)
        .padding(.bottom, 22)
    }

    // MARK: - Two-Row 4-Slot Filter Bar (Reference Style)

    private struct CompactCategoryOption: Identifiable, Equatable {
        let id: String
        let categoryId: String?
        let name: String
    }

    private var splitSourceOptions: (inline: [VideoSourceConfig], remaining: [VideoSourceConfig]) {
        let enabled = sources.filter(\.isEnabled)
        guard enabled.count > 4 else { return (enabled, []) }

        var inline = Array(enabled.prefix(4))
        if let active = selectedSource,
           !inline.contains(where: { $0.id == active.id }),
           enabled.contains(where: { $0.id == active.id }) {
            inline[3] = active
        }
        let inlineIDs = Set(inline.map(\.id))
        let remaining = enabled.filter { !inlineIDs.contains($0.id) }
        return (inline, remaining)
    }

    private var splitCategoryOptions: (inline: [CompactCategoryOption], remaining: [CompactCategoryOption]) {
        var all: [CompactCategoryOption] = [
            CompactCategoryOption(id: "__ALL__", categoryId: nil, name: "全部")
        ]
        all.append(contentsOf: categories.map {
            CompactCategoryOption(id: $0.id, categoryId: $0.id, name: $0.name)
        })

        guard all.count > 4 else { return (all, []) }

        var inline = Array(all.prefix(4))
        if let activeId = selectedCategoryId,
           let activeOption = all.first(where: { $0.categoryId == activeId }),
           !inline.contains(where: { $0.id == activeOption.id }) {
            inline[3] = activeOption
        }
        let inlineIDs = Set(inline.map(\.id))
        let remaining = all.filter { !inlineIDs.contains($0.id) }
        return (inline, remaining)
    }

    @ViewBuilder
    private var compactTwoRowFilterPanel: some View {
        let sourceSplit = splitSourceOptions
        let categorySplit = splitCategoryOptions

        VStack(alignment: .leading, spacing: 10) {
            // 第一行：片源（左侧标签 + 固定 4 项 + 右侧展开箭头）
            if !sourceSplit.inline.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        filterRowBadge("片源")

                        HStack(spacing: 4) {
                            ForEach(sourceSplit.inline) { source in
                                let active = selectedSource?.id == source.id
                                Button {
                                    withAnimation(.easeInOut(duration: 0.18)) {
                                        isSourceDropdownOpen = false
                                        isCategoryDropdownOpen = false
                                    }
                                    selectSource(source)
                                } label: {
                                    Text(shortSourceLabel(source.name))
                                        .font(.system(size: 13, weight: active ? .semibold : .regular))
                                        .foregroundColor(active ? AppTheme.emerald : .primary.opacity(0.84))
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.72)
                                        .frame(maxWidth: .infinity)
                                        .padding(.horizontal, 4)
                                        .padding(.vertical, 5.5)
                                        .background(
                                            active ? AppTheme.emeraldSoftFill : Color.clear,
                                            in: Capsule()
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .frame(maxWidth: .infinity)

                        if !sourceSplit.remaining.isEmpty {
                            rowExpandArrowButton(isOpen: isSourceDropdownOpen) {
                                withAnimation(.easeInOut(duration: 0.2)) {
                                    isCategoryDropdownOpen = false
                                    isSourceDropdownOpen.toggle()
                                }
                            }
                        }
                    }

                    if isSourceDropdownOpen && !sourceSplit.remaining.isEmpty {
                        dropdownSelectionBox(
                            title: "更多影视源 (\(sourceSplit.remaining.count))",
                            needsScroll: sourceSplit.remaining.count > 12
                        ) {
                            LazyVGrid(
                                columns: [
                                    GridItem(.flexible(), spacing: 8),
                                    GridItem(.flexible(), spacing: 8),
                                    GridItem(.flexible(), spacing: 8)
                                ],
                                spacing: 8
                            ) {
                                ForEach(sourceSplit.remaining) { source in
                                    let active = selectedSource?.id == source.id
                                    Button {
                                        withAnimation(.easeInOut(duration: 0.18)) {
                                            isSourceDropdownOpen = false
                                        }
                                        selectSource(source)
                                    } label: {
                                        Text(source.name)
                                            .font(.system(size: 12.5, weight: active ? .semibold : .regular))
                                            .foregroundColor(active ? AppTheme.emerald : .primary.opacity(0.86))
                                            .lineLimit(1)
                                            .minimumScaleFactor(0.8)
                                            .frame(maxWidth: .infinity)
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 8)
                                            .background(
                                                active ? AppTheme.emeraldSoftFill : AppTheme.canvas,
                                                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            )
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                    .stroke(active ? AppTheme.emerald : AppTheme.hairline, lineWidth: 0.7)
                                            )
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                        .transition(.opacity.combined(with: .move(edge: .top)))
                    }
                }
            }

            // 第二行：当前源视频类别（左侧标签 + 固定 4 项 + 右侧展开箭头）
            if !categories.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        filterRowBadge("分类")

                        HStack(spacing: 4) {
                            ForEach(categorySplit.inline) { opt in
                                let active = selectedCategoryId == opt.categoryId
                                Button {
                                    withAnimation(.easeInOut(duration: 0.18)) {
                                        isCategoryDropdownOpen = false
                                        isSourceDropdownOpen = false
                                    }
                                    selectedCategoryId = opt.categoryId
                                    Task { await loadBrowseData(reset: true) }
                                } label: {
                                    Text(opt.name)
                                        .font(.system(size: 13, weight: active ? .semibold : .regular))
                                        .foregroundColor(active ? AppTheme.emerald : .primary.opacity(0.84))
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.72)
                                        .frame(maxWidth: .infinity)
                                        .padding(.horizontal, 4)
                                        .padding(.vertical, 5.5)
                                        .background(
                                            active ? AppTheme.emeraldSoftFill : Color.clear,
                                            in: Capsule()
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .frame(maxWidth: .infinity)

                        if !categorySplit.remaining.isEmpty {
                            rowExpandArrowButton(isOpen: isCategoryDropdownOpen) {
                                withAnimation(.easeInOut(duration: 0.2)) {
                                    isSourceDropdownOpen = false
                                    isCategoryDropdownOpen.toggle()
                                }
                            }
                        }
                    }

                    if isCategoryDropdownOpen && !categorySplit.remaining.isEmpty {
                        dropdownSelectionBox(
                            title: "更多分类 (\(categorySplit.remaining.count))",
                            needsScroll: categorySplit.remaining.count > 12
                        ) {
                            LazyVGrid(
                                columns: [
                                    GridItem(.flexible(), spacing: 8),
                                    GridItem(.flexible(), spacing: 8),
                                    GridItem(.flexible(), spacing: 8)
                                ],
                                spacing: 8
                            ) {
                                ForEach(categorySplit.remaining) { opt in
                                    let active = selectedCategoryId == opt.categoryId
                                    Button {
                                        withAnimation(.easeInOut(duration: 0.18)) {
                                            isCategoryDropdownOpen = false
                                        }
                                        selectedCategoryId = opt.categoryId
                                        Task { await loadBrowseData(reset: true) }
                                    } label: {
                                        Text(opt.name)
                                            .font(.system(size: 12.5, weight: active ? .semibold : .regular))
                                            .foregroundColor(active ? AppTheme.emerald : .primary.opacity(0.86))
                                            .lineLimit(1)
                                            .minimumScaleFactor(0.8)
                                            .frame(maxWidth: .infinity)
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 8)
                                            .background(
                                                active ? AppTheme.emeraldSoftFill : AppTheme.canvas,
                                                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            )
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                    .stroke(active ? AppTheme.emerald : AppTheme.hairline, lineWidth: 0.7)
                                            )
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                        .transition(.opacity.combined(with: .move(edge: .top)))
                    }
                }
            }
        }
        .padding(.horizontal, 16)
    }

    private func filterRowBadge(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundColor(.primary.opacity(0.78))
            .frame(width: 46, height: 28)
            .background(Color(.secondarySystemFill), in: Capsule())
    }

    private func rowExpandArrowButton(isOpen: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "chevron.down")
                .font(.system(size: 11, weight: .semibold))
                .rotationEffect(.degrees(isOpen ? 180 : 0))
                .foregroundColor(isOpen ? AppTheme.emerald : .secondary)
                .frame(width: 28, height: 28)
                .background(
                    isOpen ? AppTheme.emeraldSoftFill : Color(.secondarySystemFill),
                    in: Circle()
                )
        }
        .buttonStyle(.plain)
    }

    private func dropdownSelectionBox<Content: View>(
        title: String,
        needsScroll: Bool,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.caption.weight(.medium))
                .foregroundColor(.secondary)

            if needsScroll {
                ScrollView {
                    content()
                }
                .frame(height: 210)
            } else {
                content()
            }
        }
        .padding(12)
        .background(AppTheme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(AppTheme.hairline, lineWidth: 0.8)
        )
    }

    private func shortSourceLabel(_ name: String) -> String {
        if name.count > 4 && name.hasSuffix("资源") {
            return String(name.dropLast(2))
        }
        return name
    }

    private func categoryChip(title: String, id: String?) -> some View {
        let isSelected = selectedCategoryId == id
        return Button {
            selectedCategoryId = id
            Task { await loadBrowseData(reset: true) }
        } label: {
            Text(title)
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

    // MARK: - Concurrent Multi-Source Search Mode

    @ViewBuilder
    private var concurrentSearchContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(isLoading ? "正在并发检索已启用源..." : "聚合搜索结果")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                if isLoading {
                    ProgressView().scaleEffect(0.8)
                }
                Spacer()
                Button("返回浏览") {
                    searchQuery = ""
                    isSearchExpanded = false
                    cancelSearch()
                }
                .font(.subheadline.weight(.medium))
                .foregroundColor(AppTheme.emerald)
            }
            .padding(.horizontal, 16)
            .padding(.top, 4)

            let hitChunks = searchChunks.filter { !$0.items.isEmpty }
            let emptyOrFailedCount = searchChunks.count - hitChunks.count

            if hitChunks.isEmpty && !isLoading {
                VStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 28, weight: .light))
                        .foregroundColor(.secondary)
                    Text("未找到相关影片（已检索 \(searchChunks.count) 个片源）")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 50)
            } else {
                ForEach(hitChunks, id: \.sourceId) { chunk in
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text(chunk.sourceName)
                                .font(.headline)
                            Spacer()
                            Text("\(chunk.items.count) 条")
                                .font(.caption)
                                .foregroundColor(AppTheme.emerald)
                        }
                        .padding(.horizontal, 16)

                        if let source = sources.first(where: { $0.id == chunk.sourceId }) {
                            LazyVGrid(columns: gridColumns, spacing: 12) {
                                ForEach(chunk.items) { item in
                                    NavigationLink {
                                        VideoDetailView(summary: item, source: source)
                                    } label: {
                                        VideoPosterCard(summary: item)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal, 16)
                        }
                    }
                }

                if emptyOrFailedCount > 0 && !isLoading {
                    Text("其余 \(emptyOrFailedCount) 个片源无匹配结果或暂不支持搜索")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.horizontal, 16)
                        .padding(.top, 4)
                }
            }
        }
        .padding(.bottom, 22)
    }

    private var emptySourcesGuide: some View {
        VStack(spacing: 14) {
            Image(systemName: "film.stack")
                .font(.system(size: 38, weight: .light))
                .foregroundColor(.secondary)
            Text("暂无已配置片源")
                .font(.headline)
            Text("添加苹果 CMS 接口或 JS 扩展脚本")
                .font(.subheadline)
                .foregroundColor(.secondary)

            Button {
                navigateToSourceManager = true
            } label: {
                Text("前往片源管理")
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(AppTheme.primaryPillText)
                    .padding(.horizontal, 22)
                    .padding(.vertical, 10)
                    .background(AppTheme.primaryPillFill, in: Capsule())
            }
            .buttonStyle(.plain)
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 110)
    }

    // MARK: - Data Loading

    private func loadSourcesFromDB() {
        Task {
            let fetched: [VideoSourceConfig]
            if let customSources {
                fetched = customSources
            } else {
                fetched = (try? await DatabaseManager.shared.read { db in
                    try VideoSourceConfig
                        .order(VideoSourceConfig.Columns.sortOrder.asc)
                        .fetchAll(db)
                }) ?? []
            }

            let previousSelected = selectedSourceId
            sources = fetched

            if selectedSource == nil {
                selectedSourceId = fetched.first(where: \.isEnabled)?.id ?? fetched.first?.id
            }

            if !isSearchingMode && (videos.isEmpty || previousSelected != selectedSource?.id) {
                await loadCategoriesAndInitialList(allowFailover: previousSelected == nil)
            }
        }
    }

    private func selectSource(_ source: VideoSourceConfig) {
        selectedSourceId = source.id
        selectedCategoryId = nil
        isSourceDropdownOpen = false
        isCategoryDropdownOpen = false
        categories = []
        videos = []
        hasMorePages = true
        Task {
            await loadCategoriesAndInitialList(allowFailover: false)
        }
    }

    private func loadCategoriesAndInitialList(allowFailover: Bool = false) async {
        guard let initialSource = selectedSource else { return }
        isLoading = true
        errorMessage = nil
        currentPage = 1
        hasMorePages = true

        var candidates: [VideoSourceConfig] = [initialSource]
        if allowFailover {
            let others = sources.filter { $0.isEnabled && $0.id != initialSource.id }
            candidates.append(contentsOf: others)
        }

        var lastError: Error?

        for candidate in candidates {
            async let catsTask: [VideoCategory] = (try? await VideoAggregator.shared.fetchCategories(for: candidate)) ?? []
            async let listTask = VideoAggregator.shared.fetchVideoList(for: candidate, categoryId: nil, page: 1)

            do {
                let list = try await listTask
                let cats = await catsTask
                selectedSourceId = candidate.id
                categories = cats
                videos = list
                hasMorePages = !list.isEmpty
                errorMessage = nil
                isLoading = false
                return
            } catch {
                _ = await catsTask
                lastError = error
            }
        }

        errorMessage = lastError?.localizedDescription
        isLoading = false
    }

    private func loadBrowseData(reset: Bool) async {
        guard let source = selectedSource else { return }
        if reset {
            currentPage = 1
            hasMorePages = true
            isLoading = true
            if videos.isEmpty {
                errorMessage = nil
            }
        } else {
            isLoadingMore = true
        }

        do {
            let pageItems = try await VideoAggregator.shared.fetchVideoList(
                for: source,
                categoryId: selectedCategoryId,
                page: currentPage
            )
            if reset {
                videos = pageItems
                hasMorePages = !pageItems.isEmpty
            } else {
                let existingIDs = Set(videos.map(\.id))
                let uniqueNew = pageItems.filter { !existingIDs.contains($0.id) }
                videos.append(contentsOf: uniqueNew)
                hasMorePages = !uniqueNew.isEmpty
            }
        } catch {
            if reset {
                errorMessage = error.localizedDescription
            }
        }
        isLoading = false
        isLoadingMore = false
    }

    private func loadNextPage() async {
        currentPage += 1
        await loadBrowseData(reset: false)
    }

    private func startConcurrentSearch() {
        let keyword = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { return }

        searchTask?.cancel()
        isSearchingMode = true
        isLoading = true
        searchChunks = []

        let enabledSources = sources.filter(\.isEnabled)
        searchTask = Task {
            let stream = VideoAggregator.shared.aggregatedSearch(
                keyword: keyword,
                sources: enabledSources,
                page: 1,
                perSourceTimeout: 8.0
            )
            for await chunk in stream {
                if Task.isCancelled { break }
                searchChunks.append(chunk)
            }
            if !Task.isCancelled {
                isLoading = false
            }
        }
    }

    private func cancelSearch() {
        searchTask?.cancel()
        searchTask = nil
        isSearchingMode = false
        isLoading = false
        searchChunks = []
    }
}

// MARK: - Screenshot-Style Poster Card

private struct VideoPosterCard: View {
    let summary: VideoSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            AppTheme.card
                .aspectRatio(2.0 / 3.0, contentMode: .fit)
                .overlay(
                    Group {
                        if let url = URL(string: summary.cover), !summary.cover.isEmpty {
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
                )
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(AppTheme.hairline, lineWidth: 0.6)
                )
                .overlay(alignment: .bottomLeading) {
                    if !summary.remarks.isEmpty {
                        Text(summary.remarks)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(.white)
                            .lineLimit(1)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2.5)
                            .background(AppTheme.emerald, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                            .padding(5)
                    }
                }

            Text(summary.title)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundColor(.primary)
                .lineLimit(1)

            HStack(spacing: 4) {
                Image(systemName: "play.circle.fill")
                    .font(.system(size: 10))
                    .foregroundColor(AppTheme.emerald)
                Text(summary.sourceName)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(AppTheme.emerald)
                    .lineLimit(1)
                Spacer()
            }
        }
    }

    private var placeholder: some View {
        Image(systemName: "film")
            .font(.title3)
            .foregroundColor(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - History & Favorites

struct VideoHistoryView: View {
    let sources: [VideoSourceConfig]
    @State private var records: [VideoRecord] = []
    @State private var filterFavoritesOnly: Bool = false

    private var filteredRecords: [VideoRecord] {
        filterFavoritesOnly ? records.filter(\.isFavorite) : records
    }

    var body: some View {
        List {
            Section {
                Picker("筛选", selection: $filterFavoritesOnly) {
                    Text("全部记录").tag(false)
                    Text("我的收藏").tag(true)
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
            }

            if filteredRecords.isEmpty {
                Section {
                    Text(filterFavoritesOnly ? "暂无收藏影视" : "暂无观看记录")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
            } else {
                Section {
                    ForEach(filteredRecords) { record in
                        let matchedSource = sources.first(where: { $0.id == record.sourceId })
                        let summary = VideoSummary(
                            sourceId: record.sourceId,
                            sourceName: matchedSource?.name ?? "已移除片源",
                            vodId: record.vodId,
                            title: record.title,
                            cover: record.coverURL,
                            remarks: ""
                        )

                        if let matchedSource {
                            NavigationLink {
                                VideoDetailView(summary: summary, source: matchedSource)
                            } label: {
                                recordRow(record)
                            }
                        } else {
                            recordRow(record)
                        }
                    }
                    .onDelete(perform: deleteRecords)
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("观看记录")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            loadRecords()
        }
    }

    private func recordRow(_ record: VideoRecord) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(record.title)
                    .font(.body)
                    .foregroundColor(.primary)
                    .lineLimit(1)
                Text("看至第 \(record.lastEpisodeIndex + 1) 集 · \(Int(record.lastPositionSec)) 秒")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            Spacer()
            if record.isFavorite {
                Image(systemName: "heart.fill")
                    .font(.caption)
                    .foregroundColor(.red)
            }
        }
    }

    private func loadRecords() {
        Task {
            let fetched = (try? await DatabaseManager.shared.read { db in
                try VideoRecord
                    .order(VideoRecord.Columns.updatedAt.desc)
                    .fetchAll(db)
            }) ?? []
            records = fetched.filter { !$0.sourceId.hasPrefix("secret_") }
        }
    }

    private func deleteRecords(at offsets: IndexSet) {
        let targets = offsets.map { filteredRecords[$0] }
        let targetIds = Set(targets.map(\.id))
        records.removeAll { targetIds.contains($0.id) }
        Task {
            try? await DatabaseManager.shared.write { db in
                for item in targets {
                    try VideoRecord.deleteOne(db, key: item.id)
                }
            }
        }
    }
}

#if DEBUG
struct VideoHomeView_Previews: PreviewProvider {
    static var previews: some View {
        VideoHomeView()
    }
}
#endif
