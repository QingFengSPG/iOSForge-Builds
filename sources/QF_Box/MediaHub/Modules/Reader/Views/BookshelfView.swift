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
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12)
    ]

    var body: some View {
        VStack(spacing: 0) {
            QFPageHeader(
                iconName: "book",
                title: "阅读",
                subtitle: "内置嗅探 · 纯净阅读"
            ) {
                if !items.isEmpty {
                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            isGridMode.toggle()
                        }
                    } label: {
                        Image(systemName: isGridMode ? "list.bullet" : "square.grid.2x2")
                    }
                }

                Button {
                    browserTarget = BrowserLaunchTarget(url: nil)
                } label: {
                    Image(systemName: "safari")
                }
            }

            if items.isEmpty && bookmarks.isEmpty {
                emptyShelfView
            } else if isGridMode {
                gridShelfView
            } else {
                listShelfView
            }
        }
        .background(AppTheme.canvas.ignoresSafeArea())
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

    // MARK: - Grid Mode

    private var gridShelfView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if !bookmarks.isEmpty {
                    bookmarksStrip
                }

                if items.isEmpty {
                    emptyBooksInlinePrompt
                } else {
                    LazyVGrid(columns: gridColumns, spacing: 16) {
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
            .padding(.top, 4)
            .padding(.bottom, 24)
        }
    }

    // MARK: - List Mode

    private var listShelfView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if !bookmarks.isEmpty {
                    bookmarksStrip
                }

                if !items.isEmpty {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                            Button {
                                openBook(item.book)
                            } label: {
                                bookListRow(item)
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                bookContextMenu(item)
                            }

                            if index < items.count - 1 {
                                Divider()
                                    .padding(.leading, 72)
                            }
                        }
                    }
                    .background(AppTheme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .stroke(AppTheme.hairline, lineWidth: 0.8)
                    )
                    .padding(.horizontal, 16)
                }
            }
            .padding(.top, 4)
            .padding(.bottom, 24)
        }
    }

    // MARK: - Shared Subviews

    private var bookmarksStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(bookmarks) { bookmark in
                    Button {
                        browserTarget = BrowserLaunchTarget(url: URL(string: bookmark.url))
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "bookmark.fill")
                                .font(.caption2)
                                .foregroundColor(AppTheme.emerald)
                            Text(bookmark.title)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundColor(.primary)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6.5)
                        .background(AppTheme.emeraldSoftFill, in: Capsule())
                        .overlay(Capsule().stroke(AppTheme.emerald.opacity(0.6), lineWidth: 0.8))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
        }
    }

    private var emptyShelfView: some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: "books.vertical")
                .font(.system(size: 38, weight: .light))
                .foregroundColor(.secondary)
            Text("书架暂无藏书")
                .font(.headline)
            Text("打开内置浏览器访问小说页面，点击「进入阅读」")
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 36)

            Button {
                browserTarget = BrowserLaunchTarget(url: nil)
            } label: {
                Text("打开内置浏览器")
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(AppTheme.primaryPillText)
                    .padding(.horizontal, 22)
                    .padding(.vertical, 10)
                    .background(AppTheme.primaryPillFill, in: Capsule())
            }
            .buttonStyle(.plain)
            .padding(.top, 4)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyBooksInlinePrompt: some View {
        VStack(spacing: 10) {
            Text("暂无书架藏书")
                .font(.headline)
            Button {
                browserTarget = BrowserLaunchTarget(url: nil)
            } label: {
                Text("打开浏览器找书")
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(AppTheme.primaryPillText)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 9)
                    .background(AppTheme.primaryPillFill, in: Capsule())
            }
            .buttonStyle(.plain)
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
                    .font(.system(size: 15, weight: .medium))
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
                        .foregroundColor(AppTheme.emerald)
                }
            }

            Spacer()

            Text(item.progressRatioText)
                .font(.caption.monospacedDigit().weight(.semibold))
                .foregroundColor(AppTheme.emerald)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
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
}

// MARK: - Editorial Book Cover Card

private struct BookCoverCard: View {
    let item: BookshelfItem

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ZStack(alignment: .leading) {
                AppTheme.card

                Rectangle()
                    .fill(AppTheme.hairline)
                    .frame(width: 1)
                    .padding(.leading, 8)

                VStack(alignment: .leading, spacing: 6) {
                    Text(item.book.title)
                        .font(.system(size: 14, weight: .semibold))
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
                            Text("离线")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundColor(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(AppTheme.emerald, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                        }
                        Spacer()
                        Text(item.progressRatioText)
                            .font(.caption2.monospacedDigit().weight(.semibold))
                            .foregroundColor(AppTheme.emerald)
                    }
                }
                .padding(.leading, 14)
                .padding(.trailing, 9)
                .padding(.vertical, 10)
            }
            .aspectRatio(2.0 / 3.0, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(AppTheme.hairline, lineWidth: 0.8)
            )

            Text(item.book.title)
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(.primary)
                .lineLimit(1)

            Text("\(item.book.currentChapterIndex + 1)/\(max(1, item.totalChapters)) 章")
                .font(.system(size: 11))
                .foregroundColor(.secondary)
                .lineLimit(1)
        }
    }
}

private struct BookSpineThumb: View {
    let title: String

    var body: some View {
        ZStack(alignment: .leading) {
            AppTheme.canvas
            Rectangle()
                .fill(AppTheme.hairline)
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
                .stroke(AppTheme.hairline, lineWidth: 0.6)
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
