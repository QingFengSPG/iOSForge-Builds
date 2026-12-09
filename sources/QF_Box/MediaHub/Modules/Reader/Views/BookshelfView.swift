import GRDB
import SwiftUI

private struct BookshelfItem: Identifiable, Equatable {
    var book: NovelBook
    var totalChapters: Int
    var cachedChapters: Int

    var id: String { book.bookId }

    var progressRatioText: String {
        guard totalChapters > 0 else { return "0%" }
        let percent = Int(round(Double(book.currentChapterIndex + 1) / Double(totalChapters) * 100.0))
        return "\(min(100, max(1, percent)))%"
    }
}

private struct ReaderLaunchTarget: Identifiable {
    let id = UUID()
    let book: NovelBook
    let chapters: [NovelChapter]
}

private struct BrowserLaunchTarget: Identifiable {
    let id = UUID()
    let url: URL?
}

struct BookshelfView: View {
    @State private var items: [BookshelfItem] = []
    @State private var bookmarks: [NovelBookmark] = []
    @State private var browserTarget: BrowserLaunchTarget?
    @State private var readerTarget: ReaderLaunchTarget?

    @AppStorage("bookshelf_grid_mode") private var isGridMode: Bool = true

    private let gridColumns = [
        GridItem(.flexible(), spacing: 14),
        GridItem(.flexible(), spacing: 14),
        GridItem(.flexible(), spacing: 14)
    ]

    var body: some View {
        Group {
            if items.isEmpty && bookmarks.isEmpty {
                emptyShelfView
            } else if isGridMode {
                gridShelfView
            } else {
                listShelfView
            }
        }
        .background(Color(.systemBackground))
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                HStack(spacing: 12) {
                    if !items.isEmpty {
                        Button {
                            withAnimation(.easeInOut(duration: 0.18)) {
                                isGridMode.toggle()
                            }
                        } label: {
                            Image(systemName: isGridMode ? "list.bullet" : "square.grid.2x2")
                        }
                        .accessibilityLabel(isGridMode ? "切换列表视图" : "切换网格视图")
                    }

                    Button {
                        browserTarget = BrowserLaunchTarget(url: nil)
                    } label: {
                        Image(systemName: "safari")
                    }
                    .accessibilityLabel("打开内置浏览器")
                }
            }
        }
        .fullScreenCover(item: $browserTarget) { target in
            NovelBrowserSheetView(initialURL: target.url) { book, chapters in
                browserTarget = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                    readerTarget = ReaderLaunchTarget(book: book, chapters: chapters)
                }
            }
            .onDisappear {
                refreshBookshelf()
            }
        }
        .fullScreenCover(item: $readerTarget) { target in
            NovelReaderView(book: target.book, initialChapters: target.chapters)
                .onDisappear {
                    refreshBookshelf()
                }
        }
        .onAppear {
            refreshBookshelf()
        }
    }

    // MARK: - Grid Mode (Apple Books Style)

    private var gridShelfView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if !bookmarks.isEmpty {
                    bookmarksStrip
                }

                if items.isEmpty {
                    emptyBooksInlinePrompt
                } else {
                    LazyVGrid(columns: gridColumns, spacing: 18) {
                        ForEach(items) { item in
                            Button {
                                openBook(item.book)
                            } label: {
                                BookCoverCard(item: item)
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                bookContextMenu(item)
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                }
            }
            .padding(.top, 10)
            .padding(.bottom, 24)
        }
    }

    // MARK: - List Mode

    private var listShelfView: some View {
        List {
            if !bookmarks.isEmpty {
                Section {
                    ForEach(bookmarks) { bookmark in
                        Button {
                            browserTarget = BrowserLaunchTarget(url: URL(string: bookmark.url))
                        } label: {
                            HStack {
                                Label(bookmark.title, systemImage: "bookmark")
                                    .foregroundColor(.primary)
                                    .lineLimit(1)
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    Text("书签")
                }
            }

            if !items.isEmpty {
                Section {
                    ForEach(items) { item in
                        Button {
                            openBook(item.book)
                        } label: {
                            bookListRow(item)
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            bookContextMenu(item)
                        }
                    }
                    .onDelete(perform: deleteItems)
                } header: {
                    Text("书架 (\(items.count))")
                }
            }
        }
        .listStyle(.insetGrouped)
    }

    // MARK: - Shared Subviews

    private var bookmarksStrip: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("常用书签")
                .font(.subheadline.weight(.semibold))
                .foregroundColor(.secondary)
                .padding(.horizontal, 16)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(bookmarks) { bookmark in
                        Button {
                            browserTarget = BrowserLaunchTarget(url: URL(string: bookmark.url))
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "bookmark.fill")
                                    .font(.caption2)
                                    .foregroundColor(.accentColor)
                                Text(bookmark.title)
                                    .font(.caption.weight(.medium))
                                    .foregroundColor(.primary)
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(Color(.secondarySystemFill), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    private var emptyShelfView: some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: "books.vertical")
                .font(.system(size: 40, weight: .light))
                .foregroundColor(.secondary)
            Text("书架暂无藏书")
                .font(.headline)
            Text("打开内置浏览器访问小说页并点击「进入阅读」")
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 36)

            Button {
                browserTarget = BrowserLaunchTarget(url: nil)
            } label: {
                Label("打开浏览器", systemImage: "safari")
                    .font(.subheadline.weight(.semibold))
            }
            .buttonStyle(.borderedProminent)
            .padding(.top, 4)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyBooksInlinePrompt: some View {
        VStack(spacing: 10) {
            Text("暂无书架藏书")
                .font(.headline)
            Button("打开浏览器找书") {
                browserTarget = BrowserLaunchTarget(url: nil)
            }
            .buttonStyle(.bordered)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 60)
    }

    @ViewBuilder
    private func bookContextMenu(_ item: BookshelfItem) -> some View {
        Button {
            openBook(item.book)
        } label: {
            Label("继续阅读", systemImage: "book.fill")
        }

        Button {
            browserTarget = BrowserLaunchTarget(url: URL(string: item.book.tocURL))
        } label: {
            Label("在浏览器中打开", systemImage: "safari")
        }

        Button(role: .destructive) {
            deleteBook(item.book)
        } label: {
            Label("移出书架", systemImage: "trash")
        }
    }

    private func bookListRow(_ item: BookshelfItem) -> some View {
        HStack(spacing: 12) {
            BookSpineThumb(title: item.book.title)
                .frame(width: 44, height: 60)

            VStack(alignment: .leading, spacing: 4) {
                Text(item.book.title)
                    .font(.body.weight(.medium))
                    .foregroundColor(.primary)
                    .lineLimit(1)

                HStack(spacing: 6) {
                    if let author = item.book.author, !author.isEmpty {
                        Text(author)
                        Text("·")
                    }
                    Text("\(item.book.currentChapterIndex + 1)/\(max(1, item.totalChapters)) 章")
                }
                .font(.caption)
                .foregroundColor(.secondary)
                .lineLimit(1)

                if item.cachedChapters > 0 {
                    Text("已缓存 \(item.cachedChapters) 章")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
            }

            Spacer()

            Text(item.progressRatioText)
                .font(.caption.monospacedDigit())
                .foregroundColor(.secondary)
        }
        .contentShape(Rectangle())
    }

    // MARK: - Actions

    private func refreshBookshelf() {
        bookmarks = NovelBookmarkStore.load()
        Task {
            let loaded: [BookshelfItem] = (try? await DatabaseManager.shared.read { db in
                let books = try NovelBook
                    .order(NovelBook.Columns.updatedAt.desc)
                    .fetchAll(db)

                return try books.map { book in
                    let total = try NovelChapter
                        .filter(NovelChapter.Columns.bookId == book.bookId)
                        .fetchCount(db)
                    let cached = try NovelChapter
                        .filter(NovelChapter.Columns.bookId == book.bookId)
                        .filter(NovelChapter.Columns.content != nil)
                        .fetchCount(db)
                    return BookshelfItem(book: book, totalChapters: total, cachedChapters: cached)
                }
            }) ?? []
            items = loaded
        }
    }

    private func openBook(_ book: NovelBook) {
        readerTarget = ReaderLaunchTarget(book: book, chapters: [])
    }

    private func deleteBook(_ book: NovelBook) {
        items.removeAll { $0.book.bookId == book.bookId }
        Task {
            try? await DatabaseManager.shared.write { db in
                try NovelBook.deleteOne(db, key: book.bookId)
            }
        }
    }

    private func deleteItems(at offsets: IndexSet) {
        let targets = offsets.map { items[$0].book }
        items.remove(atOffsets: offsets)
        Task {
            try? await DatabaseManager.shared.write { db in
                for book in targets {
                    try NovelBook.deleteOne(db, key: book.bookId)
                }
            }
        }
    }
}

// MARK: - Editorial Book Cover Card

private struct BookCoverCard: View {
    let item: BookshelfItem

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .leading) {
                Color(.secondarySystemGroupedBackground)

                // 左侧极细书脊纹理线
                Rectangle()
                    .fill(Color(.separator).opacity(0.45))
                    .frame(width: 1)
                    .padding(.leading, 8)

                VStack(alignment: .leading, spacing: 6) {
                    Text(item.book.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.primary)
                        .lineLimit(3)
                        .multilineTextAlignment(.leading)

                    if let author = item.book.author, !author.isEmpty {
                        Text(author)
                            .font(.caption2)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }

                    Spacer()

                    HStack {
                        if item.cachedChapters > 0 {
                            Image(systemName: "arrow.down.circle.fill")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        Text(item.progressRatioText)
                            .font(.caption2.monospacedDigit().weight(.medium))
                            .foregroundColor(.secondary)
                    }
                }
                .padding(.leading, 15)
                .padding(.trailing, 10)
                .padding(.vertical, 10)
            }
            .aspectRatio(2.0 / 3.0, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(Color(.separator).opacity(0.55), lineWidth: 0.5)
            )

            Text("\(item.book.currentChapterIndex + 1)/\(max(1, item.totalChapters)) 章")
                .font(.caption2)
                .foregroundColor(.secondary)
                .lineLimit(1)
        }
    }
}

private struct BookSpineThumb: View {
    let title: String

    var body: some View {
        ZStack(alignment: .leading) {
            Color(.secondarySystemGroupedBackground)
            Rectangle()
                .fill(Color(.separator).opacity(0.5))
                .frame(width: 1)
                .padding(.leading, 5)
            Text(String(title.prefix(2)))
                .font(.caption.weight(.semibold))
                .foregroundColor(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.leading, 4)
        }
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .stroke(Color(.separator).opacity(0.5), lineWidth: 0.5)
        )
    }
}

#if DEBUG
struct BookshelfView_Previews: PreviewProvider {
    static var previews: some View {
        BookshelfView()
    }
}
#endif
