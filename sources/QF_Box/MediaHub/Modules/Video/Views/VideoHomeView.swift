import GRDB
import SwiftUI

struct VideoHomeView: View {
    @State private var sources: [VideoSourceConfig] = []
    @State private var selectedSourceId: String?

    @State private var categories: [VideoCategory] = []
    @State private var selectedCategoryId: String? = nil
    @State private var videos: [VideoSummary] = []
    @State private var currentPage: Int = 1

    @State private var searchQuery: String = ""
    @State private var isSearchingMode: Bool = false
    @State private var searchChunks: [VideoSearchChunk] = []
    @State private var searchTask: Task<Void, Never>?

    @State private var isLoading: Bool = false
    @State private var errorMessage: String?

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
        ScrollView {
            if sources.isEmpty {
                emptySourcesGuide
            } else if isSearchingMode {
                concurrentSearchContent
            } else {
                browseContent
            }
        }
        .background(Color(.systemBackground))
        .searchable(
            text: $searchQuery,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: "多源并发搜索影片"
        )
        .onSubmit(of: .search) {
            startConcurrentSearch()
        }
        .onChange(of: searchQuery) { newValue in
            if newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && isSearchingMode {
                cancelSearch()
            }
        }
        .toolbar {
            ToolbarItem(placement: .navigationBarLeading) {
                NavigationLink {
                    VideoHistoryView(sources: sources)
                } label: {
                    Image(systemName: "clock")
                }
                .accessibilityLabel("观看历史与收藏")
            }

            ToolbarItem(placement: .navigationBarTrailing) {
                HStack(spacing: 12) {
                    if !sources.filter(\.isEnabled).isEmpty {
                        Menu {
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
                        } label: {
                            HStack(spacing: 4) {
                                Text(selectedSource?.name ?? "选择源")
                                    .font(.subheadline)
                                Image(systemName: "chevron.down")
                                    .font(.caption2)
                            }
                        }
                    }

                    NavigationLink {
                        VideoSourceManagerView()
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                    }
                    .accessibilityLabel("片源管理")
                }
            }
        }
        .onAppear {
            loadSourcesFromDB()
        }
    }

    // MARK: - Browse Mode

    @ViewBuilder
    private var browseContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            if !categories.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        categoryChip(title: "全部", id: nil)
                        ForEach(categories) { category in
                            categoryChip(title: category.name, id: category.id)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                }
            }

            if isLoading && videos.isEmpty {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("正在加载片库...")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 60)
            } else if let errorMessage, videos.isEmpty {
                VStack(spacing: 10) {
                    Text(errorMessage)
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                    Button("重新加载") {
                        Task { await loadBrowseData(reset: true) }
                    }
                    .buttonStyle(.bordered)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 60)
                .padding(.horizontal, 24)
            } else {
                LazyVGrid(columns: gridColumns, spacing: 14) {
                    ForEach(videos) { item in
                        if let source = selectedSource {
                            NavigationLink {
                                VideoDetailView(summary: item, source: source)
                            } label: {
                                VideoPosterCard(summary: item)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, categories.isEmpty ? 12 : 0)

                if !videos.isEmpty {
                    Button {
                        Task { await loadNextPage() }
                    } label: {
                        HStack(spacing: 8) {
                            if isLoading { ProgressView() }
                            Text(isLoading ? "加载中..." : "加载下一页")
                        }
                        .font(.subheadline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                    }
                    .buttonStyle(.bordered)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 16)
                    .disabled(isLoading)
                }
            }
        }
    }

    private func categoryChip(title: String, id: String?) -> some View {
        let isSelected = selectedCategoryId == id
        return Button {
            selectedCategoryId = id
            Task { await loadBrowseData(reset: true) }
        } label: {
            Text(title)
                .font(.subheadline.weight(.medium))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(
                    isSelected ? Color.accentColor : Color(.secondarySystemGroupedBackground),
                    in: Capsule()
                )
                .foregroundColor(isSelected ? .white : .primary)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Concurrent Multi-Source Search Mode

    @ViewBuilder
    private var concurrentSearchContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(isLoading ? "正在并发检索已启用源..." : "聚合搜索完成")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                Spacer()
                if isLoading {
                    ProgressView()
                }
                Button("返回浏览") {
                    searchQuery = ""
                    cancelSearch()
                }
                .font(.subheadline)
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)

            ForEach(searchChunks, id: \.sourceId) { chunk in
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text(chunk.sourceName)
                            .font(.headline)
                        Spacer()
                        if let err = chunk.errorDescription {
                            Text(err)
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                        } else {
                            Text("\(chunk.items.count) 条结果")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                    .padding(.horizontal, 16)

                    if !chunk.items.isEmpty,
                       let source = sources.first(where: { $0.id == chunk.sourceId }) {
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
        }
        .padding(.bottom, 20)
    }

    private var emptySourcesGuide: some View {
        VStack(spacing: 14) {
            Image(systemName: "film.stack")
                .font(.system(size: 44))
                .foregroundColor(.secondary)
            Text("暂无已配置的影视源")
                .font(.headline)
            Text("请先在「片源管理」中添加苹果 CMS v10 JSON 接口地址或自定义 JS 扩展脚本。")
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            NavigationLink("前往配置片源") {
                VideoSourceManagerView()
            }
            .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 90)
    }

    // MARK: - Data Loading

    private func loadSourcesFromDB() {
        Task {
            let fetched = (try? await DatabaseManager.shared.read { db in
                try VideoSourceConfig
                    .order(VideoSourceConfig.Columns.sortOrder.asc)
                    .fetchAll(db)
            }) ?? []

            let previousSelected = selectedSourceId
            sources = fetched

            if selectedSource == nil {
                selectedSourceId = fetched.first(where: \.isEnabled)?.id ?? fetched.first?.id
            }

            if !isSearchingMode && (videos.isEmpty || previousSelected != selectedSource?.id) {
                await loadCategoriesAndInitialList()
            }
        }
    }

    private func selectSource(_ source: VideoSourceConfig) {
        selectedSourceId = source.id
        selectedCategoryId = nil
        categories = []
        videos = []
        Task {
            await loadCategoriesAndInitialList()
        }
    }

    private func loadCategoriesAndInitialList() async {
        guard let source = selectedSource else { return }
        isLoading = true
        errorMessage = nil
        currentPage = 1

        async let catsTask = VideoAggregator.shared.fetchCategories(for: source)
        async let listTask = VideoAggregator.shared.fetchVideoList(for: source, categoryId: nil, page: 1)

        do {
            let (cats, list) = try await (catsTask, listTask)
            categories = cats
            videos = list
        } catch {
            // 若分类获取失败，仍尝试加载默认列表
            if let list = try? await VideoAggregator.shared.fetchVideoList(for: source, categoryId: nil, page: 1) {
                videos = list
            } else {
                errorMessage = error.localizedDescription
            }
        }
        isLoading = false
    }

    private func loadBrowseData(reset: Bool) async {
        guard let source = selectedSource else { return }
        if reset {
            currentPage = 1
            videos = []
        }
        isLoading = true
        errorMessage = nil

        do {
            let pageItems = try await VideoAggregator.shared.fetchVideoList(
                for: source,
                categoryId: selectedCategoryId,
                page: currentPage
            )
            if reset {
                videos = pageItems
            } else {
                let existingIDs = Set(videos.map(\.id))
                let uniqueNew = pageItems.filter { !existingIDs.contains($0.id) }
                videos.append(contentsOf: uniqueNew)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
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
                perSourceTimeout: 5.0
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

// MARK: - Subviews

private struct VideoPosterCard: View {
    let summary: VideoSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .bottomTrailing) {
                Group {
                    if let url = URL(string: summary.cover), !summary.cover.isEmpty {
                        AsyncImage(url: url) { phase in
                            switch phase {
                            case .success(let image):
                                image.resizable().scaledToFill()
                            default:
                                placeholder
                            }
                        }
                    } else {
                        placeholder
                    }
                }
                .frame(height: 155)
                .frame(maxWidth: .infinity)
                .background(Color(.secondarySystemGroupedBackground))
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                if !summary.remarks.isEmpty {
                    Text(summary.remarks)
                        .font(.caption2.weight(.medium))
                        .foregroundColor(.white)
                        .lineLimit(1)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                        .padding(5)
                }
            }

            Text(summary.title)
                .font(.caption.weight(.medium))
                .foregroundColor(.primary)
                .lineLimit(1)
        }
    }

    private var placeholder: some View {
        Image(systemName: "film")
            .font(.title3)
            .foregroundColor(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct VideoHistoryView: View {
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
                    Text("仅看收藏").tag(true)
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
            }

            if filteredRecords.isEmpty {
                Section {
                    Text(filterFavoritesOnly ? "暂无收藏影视" : "暂无观看历史")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
            } else {
                Section {
                    ForEach(filteredRecords) { record in
                        let matchedSource = sources.first(where: { $0.id == record.sourceId })
                        let summary = VideoSummary(
                            sourceId: record.sourceId,
                            sourceName: matchedSource?.name ?? "已删除源",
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
        .navigationTitle("历史与收藏")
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
                Text("上次看至第 \(record.lastEpisodeIndex + 1) 集 · \(Int(record.lastPositionSec))s")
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
            records = (try? await DatabaseManager.shared.read { db in
                try VideoRecord
                    .order(VideoRecord.Columns.updatedAt.desc)
                    .fetchAll(db)
            }) ?? []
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
