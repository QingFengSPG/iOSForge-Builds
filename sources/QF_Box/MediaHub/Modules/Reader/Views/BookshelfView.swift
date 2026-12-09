import GRDB
import SwiftUI

private struct BookshelfItem: Identifiable, Equatable {
    var book: NovelBook
    var totalChapters: Int
    var cachedChapters: Int

    var id: String { book.bookId }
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

    var body: some View {
        List {
            if items.isEmpty {
                Section {
                    VStack(alignment: .leading, spacing: 10) {
                        Label("书架空空如也", systemImage: "books.vertical")
                            .font(.headline)
                            .foregroundColor(.primary)
                        Text("使用内置浏览器访问任意小说网站目录页或正文页，点击底部「进入阅读」即可自动提取目录与正文并加入书架。")
                            .font(.subheadline)
                            .foregroundColor(.secondary)

                        Button {
                            browserTarget = BrowserLaunchTarget(url: nil)
                        } label: {
                            Label("打开内置浏览器", systemImage: "safari")
                                .font(.subheadline.weight(.semibold))
                        }
                        .buttonStyle(.borderedProminent)
                        .padding(.top, 4)
                    }
                    .padding(.vertical, 6)
                } header: {
                    Text("开始阅读")
                }
            } else {
                Section {
                    ForEach(items) { item in
                        Button {
                            openBook(item.book)
                        } label: {
                            bookRow(item)
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button {
                                openBook(item.book)
                            } label: {
                                Label("继续阅读", systemImage: "book.fill")
                            }

                            Button {
                                browserTarget = BrowserLaunchTarget(url: URL(string: item.book.tocURL))
                            } label: {
                                Label("在内置浏览器打开", systemImage: "safari")
                            }

                            Button(role: .destructive) {
                                deleteBook(item.book)
                            } label: {
                                Label("从书架移除", systemImage: "trash")
                            }
                        }
                    }
                    .onDelete(perform: deleteItems)
                } header: {
                    Text("我的书架 (\(items.count))")
                }
            }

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
                    Text("网页书签")
                }
            }
        }
        .listStyle(.insetGrouped)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    browserTarget = BrowserLaunchTarget(url: nil)
                } label: {
                    Label("内置浏览器", systemImage: "safari")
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

    // MARK: - Row

    private func bookRow(_ item: BookshelfItem) -> some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color(.secondarySystemFill))
                .frame(width: 44, height: 58)
                .overlay(
                    Image(systemName: "book.closed")
                        .font(.body)
                        .foregroundColor(.secondary)
                )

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
                    Text("读至第 \(item.book.currentChapterIndex + 1) / \(max(1, item.totalChapters)) 章")
                }
                .font(.caption)
                .foregroundColor(.secondary)
                .lineLimit(1)

                if item.cachedChapters > 0 {
                    Text("已离线缓存 \(item.cachedChapters) 章")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
            }

            Spacer()

            Image(systemName: "chevron.right")
                .font(.caption)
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

#if DEBUG
struct BookshelfView_Previews: PreviewProvider {
    static var previews: some View {
        BookshelfView()
    }
}
#endif
