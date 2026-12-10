import CoreText
import GRDB
import SwiftUI
import UIKit

// MARK: - Reader Theme & Mode

enum ReaderTheme: String, CaseIterable, Identifiable {
    case white
    case parchment
    case green
    case oledBlack

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .white: return "纯白"
        case .parchment: return "羊皮纸"
        case .green: return "护眼绿"
        case .oledBlack: return "OLED纯黑"
        }
    }

    var backgroundColor: Color {
        switch self {
        case .white: return Color(red: 1.0, green: 1.0, blue: 1.0)
        case .parchment: return Color(red: 0xF5 / 255.0, green: 0xEF / 255.0, blue: 0xE0 / 255.0)
        case .green: return Color(red: 0xDC / 255.0, green: 0xE4 / 255.0, blue: 0xDC / 255.0)
        case .oledBlack: return Color.black
        }
    }

    var uiBackgroundColor: UIColor {
        switch self {
        case .white: return .white
        case .parchment: return UIColor(red: 0xF5 / 255.0, green: 0xEF / 255.0, blue: 0xE0 / 255.0, alpha: 1)
        case .green: return UIColor(red: 0xDC / 255.0, green: 0xE4 / 255.0, blue: 0xDC / 255.0, alpha: 1)
        case .oledBlack: return .black
        }
    }

    var textColor: Color {
        switch self {
        case .white: return Color(red: 0x1C / 255.0, green: 0x1C / 255.0, blue: 0x1E / 255.0)
        case .parchment: return Color(red: 0x3B / 255.0, green: 0x2F / 255.0, blue: 0x23 / 255.0)
        case .green: return Color(red: 0x24 / 255.0, green: 0x33 / 255.0, blue: 0x26 / 255.0)
        case .oledBlack: return Color(red: 0xB8 / 255.0, green: 0xB8 / 255.0, blue: 0xBC / 255.0)
        }
    }

    var uiTextColor: UIColor {
        switch self {
        case .white: return UIColor(red: 0x1C / 255.0, green: 0x1C / 255.0, blue: 0x1E / 255.0, alpha: 1)
        case .parchment: return UIColor(red: 0x3B / 255.0, green: 0x2F / 255.0, blue: 0x23 / 255.0, alpha: 1)
        case .green: return UIColor(red: 0x24 / 255.0, green: 0x33 / 255.0, blue: 0x26 / 255.0, alpha: 1)
        case .oledBlack: return UIColor(red: 0xB8 / 255.0, green: 0xB8 / 255.0, blue: 0xBC / 255.0, alpha: 1)
        }
    }

    var secondaryTextColor: Color {
        switch self {
        case .white: return Color(red: 0x6E / 255.0, green: 0x6E / 255.0, blue: 0x73 / 255.0)
        case .parchment: return Color(red: 0x7A / 255.0, green: 0x6A / 255.0, blue: 0x58 / 255.0)
        case .green: return Color(red: 0x5B / 255.0, green: 0x6B / 255.0, blue: 0x5D / 255.0)
        case .oledBlack: return Color(red: 0x6E / 255.0, green: 0x6E / 255.0, blue: 0x73 / 255.0)
        }
    }

    var isDark: Bool {
        self == .oledBlack
    }
}

enum ReaderLayoutMode: String, CaseIterable, Identifiable {
    case paged
    case scroll

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .paged: return "左右分页"
        case .scroll: return "上下滚动"
        }
    }
}

// MARK: - CoreText Paginator

private enum ReaderPaginator {
    static func paginate(
        title: String,
        body: String,
        pageSize: CGSize,
        fontSize: CGFloat,
        lineSpacing: CGFloat,
        textColor: UIColor
    ) -> [NSAttributedString] {
        guard pageSize.width > 60, pageSize.height > 100 else {
            return [NSAttributedString(string: body)]
        }

        let fullAttr = NSMutableAttributedString()

        let titleParagraph = NSMutableParagraphStyle()
        titleParagraph.paragraphSpacing = lineSpacing + 10
        let titleAttr = NSAttributedString(
            string: title + "\n",
            attributes: [
                .font: UIFont.systemFont(ofSize: fontSize + 4, weight: .bold),
                .foregroundColor: textColor,
                .paragraphStyle: titleParagraph
            ]
        )
        fullAttr.append(titleAttr)

        let bodyParagraph = NSMutableParagraphStyle()
        bodyParagraph.lineSpacing = lineSpacing
        bodyParagraph.paragraphSpacing = lineSpacing * 0.9
        bodyParagraph.lineBreakMode = .byWordWrapping

        let bodyAttr = NSAttributedString(
            string: body,
            attributes: [
                .font: UIFont.systemFont(ofSize: fontSize, weight: .regular),
                .foregroundColor: textColor,
                .paragraphStyle: bodyParagraph
            ]
        )
        fullAttr.append(bodyAttr)

        let framesetter = CTFramesetterCreateWithAttributedString(fullAttr)
        let path = CGPath(rect: CGRect(origin: .zero, size: pageSize), transform: nil)

        var pages: [NSAttributedString] = []
        var currentIndex = 0
        let totalLength = fullAttr.length

        while currentIndex < totalLength {
            let cfRange = CFRange(location: currentIndex, length: 0)
            let frame = CTFramesetterCreateFrame(framesetter, cfRange, path, nil)
            let visibleRange = CTFrameGetVisibleStringRange(frame)
            guard visibleRange.length > 0 else { break }

            let nsRange = NSRange(location: visibleRange.location, length: visibleRange.length)
            pages.append(fullAttr.attributedSubstring(from: nsRange))
            currentIndex += visibleRange.length
        }

        return pages.isEmpty ? [fullAttr] : pages
    }
}

// MARK: - Reader View

struct NovelReaderView: View {
    @Environment(\.dismiss) private var dismiss

    @State private var book: NovelBook
    @State private var chapters: [NovelChapter]
    @State private var currentChapterIndex: Int
    @State private var chapterContent: String = ""
    @State private var isLoading: Bool = true
    @State private var errorMessage: String?

    @State private var showHUD: Bool = false
    @State private var showTypographyPanel: Bool = false
    @State private var showTOCSheet: Bool = false
    @State private var showRuleSheet: Bool = false

    @State private var pages: [NSAttributedString] = []
    @State private var currentPageIndex: Int = 0
    @State private var lastViewportSize: CGSize = .zero
    @State private var jumpToLastPageOnLoad: Bool = false
    @State private var isInitialChapterLoad: Bool = true

    @AppStorage("reader_theme") private var themeRaw: String = ReaderTheme.parchment.rawValue
    @AppStorage("reader_mode") private var modeRaw: String = ReaderLayoutMode.paged.rawValue
    @AppStorage("reader_font_size") private var fontSize: Double = 18
    @AppStorage("reader_line_spacing") private var lineSpacing: Double = 10
    @AppStorage("reader_horizontal_margin") private var horizontalMargin: Double = 20

    private var theme: ReaderTheme {
        ReaderTheme(rawValue: themeRaw) ?? .parchment
    }

    private var layoutMode: ReaderLayoutMode {
        ReaderLayoutMode(rawValue: modeRaw) ?? .paged
    }

    private var currentChapter: NovelChapter? {
        guard chapters.indices.contains(currentChapterIndex) else { return nil }
        return chapters[currentChapterIndex]
    }

    init(book: NovelBook, initialChapters: [NovelChapter] = []) {
        _book = State(initialValue: book)
        _chapters = State(initialValue: initialChapters)
        _currentChapterIndex = State(initialValue: max(0, book.currentChapterIndex))
    }

    var body: some View {
        ZStack {
            theme.backgroundColor.ignoresSafeArea()

            GeometryReader { geo in
                let contentWidth = max(120, geo.size.width - CGFloat(horizontalMargin * 2))
                let contentHeight = max(200, geo.size.height - 96)
                let pageSize = CGSize(width: contentWidth, height: contentHeight)

                Group {
                    if isLoading {
                        VStack(spacing: 12) {
                            ProgressView()
                                .tint(theme.secondaryTextColor)
                            Text("正在加载正文...")
                                .font(.subheadline)
                                .foregroundColor(theme.secondaryTextColor)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if let errorMessage {
                        VStack(spacing: 12) {
                            Text(errorMessage)
                                .font(.subheadline)
                                .foregroundColor(theme.secondaryTextColor)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 28)
                            Button("重新加载") {
                                Task { await loadChapter(at: currentChapterIndex, forceRefresh: true) }
                            }
                            .buttonStyle(.bordered)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if layoutMode == .paged {
                        pagedReaderBody(viewportSize: geo.size, pageSize: pageSize)
                    } else {
                        scrollReaderBody
                    }
                }
                .onChange(of: geo.size) { newSize in
                    lastViewportSize = newSize
                    recalculatePages(for: newSize)
                }
                .onAppear {
                    lastViewportSize = geo.size
                }
            }

            if showHUD {
                hudOverlay
                    .transition(.opacity)
            }
        }
        .preferredColorScheme(theme.isDark ? .dark : .light)
        .statusBar(hidden: !showHUD)
        .nativeHalfSheet(isPresented: $showTOCSheet, detents: [.medium(), .large()]) {
            ReaderTOCSheet(
                bookTitle: book.title,
                chapters: chapters,
                currentIndex: currentChapterIndex
            ) { selectedIndex in
                showTOCSheet = false
                jumpToLastPageOnLoad = false
                Task { await loadChapter(at: selectedIndex) }
            }
        }
        .sheet(isPresented: $showRuleSheet) {
            DomainRuleEditorSheet(
                book: book,
                sampleURL: currentChapter?.sourceURL ?? book.tocURL
            ) { updatedRule in
                Task {
                    await NovelParserService.shared.saveCustomRule(
                        updatedRule,
                        forHostOf: book.tocURL,
                        bookId: book.bookId
                    )
                    book.customRuleJSON = updatedRule?.encodedJSON()
                    await loadChapter(at: currentChapterIndex, forceRefresh: true)
                }
            }
        }
        .onChange(of: fontSize) { _ in recalculatePages(for: lastViewportSize) }
        .onChange(of: lineSpacing) { _ in recalculatePages(for: lastViewportSize) }
        .onChange(of: horizontalMargin) { _ in recalculatePages(for: lastViewportSize) }
        .onChange(of: themeRaw) { _ in recalculatePages(for: lastViewportSize) }
        .onChange(of: modeRaw) { _ in recalculatePages(for: lastViewportSize) }
        .onChange(of: currentPageIndex) { newPage in
            saveReadingProgress(pageOrOffset: Double(newPage))
        }
        .task {
            await initializeChaptersIfNeeded()
            await loadChapter(at: currentChapterIndex)
        }
    }

    // MARK: - Paged Mode

    @ViewBuilder
    private func pagedReaderBody(viewportSize: CGSize, pageSize: CGSize) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text(currentChapter?.title ?? book.title)
                    .font(.caption)
                    .foregroundColor(theme.secondaryTextColor)
                    .lineLimit(1)
                Spacer()
                Text("第 \(currentPageIndex + 1) / \(max(1, pages.count)) 页")
                    .font(.caption.monospacedDigit())
                    .foregroundColor(theme.secondaryTextColor)
            }
            .padding(.horizontal, CGFloat(horizontalMargin))
            .padding(.top, 10)
            .padding(.bottom, 6)

            TabView(selection: $currentPageIndex) {
                ForEach(Array(pages.enumerated()), id: \.offset) { idx, attrPage in
                    AttributedPageTextView(attributedText: attrPage)
                        .frame(width: pageSize.width, height: pageSize.height, alignment: .topLeading)
                        .padding(.horizontal, CGFloat(horizontalMargin))
                        .tag(idx)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .overlay(
                GeometryReader { tapGeo in
                    HStack(spacing: 0) {
                        Color.clear
                            .contentShape(Rectangle())
                            .frame(width: tapGeo.size.width * 0.3)
                            .onTapGesture {
                                goToPreviousPageOrChapter()
                            }

                        Color.clear
                            .contentShape(Rectangle())
                            .frame(width: tapGeo.size.width * 0.4)
                            .onTapGesture {
                                toggleHUD()
                            }

                        Color.clear
                            .contentShape(Rectangle())
                            .frame(width: tapGeo.size.width * 0.3)
                            .onTapGesture {
                                goToNextPageOrChapter()
                            }
                    }
                }
            )

            HStack {
                Text(book.title)
                    .font(.caption2)
                    .foregroundColor(theme.secondaryTextColor)
                    .lineLimit(1)
                Spacer()
                Text("\(currentChapterIndex + 1) / \(max(1, chapters.count)) 章")
                    .font(.caption2.monospacedDigit())
                    .foregroundColor(theme.secondaryTextColor)
            }
            .padding(.horizontal, CGFloat(horizontalMargin))
            .padding(.bottom, 10)
        }
    }

    // MARK: - Scroll Mode

    private var scrollReaderBody: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let chapter = currentChapter {
                    Text(chapter.title)
                        .font(.system(size: fontSize + 4, weight: .bold))
                        .foregroundColor(theme.textColor)
                        .padding(.top, 16)
                }

                Text(chapterContent)
                    .font(.system(size: fontSize))
                    .foregroundColor(theme.textColor)
                    .lineSpacing(lineSpacing)
                    .frame(maxWidth: .infinity, alignment: .leading)

                HStack(spacing: 12) {
                    Button {
                        jumpToLastPageOnLoad = false
                        Task { await loadChapter(at: currentChapterIndex - 1) }
                    } label: {
                        Text("上一章")
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                    }
                    .buttonStyle(.bordered)
                    .disabled(currentChapterIndex <= 0)

                    Button {
                        jumpToLastPageOnLoad = false
                        Task { await loadChapter(at: currentChapterIndex + 1) }
                    } label: {
                        Text("下一章")
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(currentChapterIndex >= chapters.count - 1)
                }
                .padding(.vertical, 24)
            }
            .padding(.horizontal, CGFloat(horizontalMargin))
        }
        .contentShape(Rectangle())
        .onTapGesture {
            toggleHUD()
        }
    }

    // MARK: - Reader HUD Overlay

    private var hudOverlay: some View {
        VStack(spacing: 0) {
            // 顶部导航条
            HStack(spacing: 12) {
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "chevron.backward")
                        .font(.body.weight(.semibold))
                        .frame(width: 36, height: 36)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(book.title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    if let chapter = currentChapter {
                        Text(chapter.title)
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                }

                Spacer()

                Button {
                    Task { await loadChapter(at: currentChapterIndex, forceRefresh: true) }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.body)
                        .frame(width: 34, height: 34)
                }
                .accessibilityLabel("重新抓取本章")

                Button {
                    showRuleSheet = true
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.body)
                        .frame(width: 34, height: 34)
                }
                .accessibilityLabel("域名提取规则")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(.ultraThinMaterial)

            Spacer()

            if showTypographyPanel {
                typographySettingsPanel
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            // 底部控制条
            HStack {
                Button {
                    jumpToLastPageOnLoad = false
                    Task { await loadChapter(at: currentChapterIndex - 1) }
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: "chevron.left")
                        Text("上一章").font(.caption2)
                    }
                }
                .disabled(currentChapterIndex <= 0)

                Spacer()

                Button {
                    showTOCSheet = true
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: "list.bullet")
                        Text("目录").font(.caption2)
                    }
                }

                Spacer()

                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        showTypographyPanel.toggle()
                    }
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: "textformat.size")
                        Text("排版").font(.caption2)
                    }
                }

                Spacer()

                Button {
                    jumpToLastPageOnLoad = false
                    Task { await loadChapter(at: currentChapterIndex + 1) }
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: "chevron.right")
                        Text("下一章").font(.caption2)
                    }
                }
                .disabled(currentChapterIndex >= chapters.count - 1)
            }
            .padding(.horizontal, 26)
            .padding(.vertical, 12)
            .background(.ultraThinMaterial)
        }
        .foregroundColor(.primary)
    }

    private var typographySettingsPanel: some View {
        VStack(spacing: 14) {
            // 4 种背景主题
            HStack(spacing: 14) {
                ForEach(ReaderTheme.allCases) { item in
                    let isSelected = item == theme
                    Button {
                        themeRaw = item.rawValue
                    } label: {
                        VStack(spacing: 4) {
                            Circle()
                                .fill(item.backgroundColor)
                                .frame(width: 34, height: 34)
                                .overlay(
                                    Circle().stroke(
                                        isSelected ? Color.accentColor : Color(.separator),
                                        lineWidth: isSelected ? 2.5 : 0.8
                                    )
                                )
                            Text(item.displayName)
                                .font(.caption2)
                                .foregroundColor(isSelected ? .accentColor : .secondary)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.plain)
                }
            }

            // 字号 (14pt - 28pt)
            HStack(spacing: 12) {
                Text("字号 \(Int(fontSize))pt")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .frame(width: 72, alignment: .leading)
                Slider(value: $fontSize, in: 14...28, step: 1)
            }

            // 行距
            HStack(spacing: 12) {
                Text("行距 \(Int(lineSpacing))pt")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .frame(width: 72, alignment: .leading)
                Slider(value: $lineSpacing, in: 4...18, step: 2)
            }

            // 边距与翻页模式
            HStack(spacing: 12) {
                Text("边距 \(Int(horizontalMargin))pt")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .frame(width: 72, alignment: .leading)
                Slider(value: $horizontalMargin, in: 14...36, step: 2)
            }

            Picker("翻页模式", selection: $modeRaw) {
                ForEach(ReaderLayoutMode.allCases) { mode in
                    Text(mode.displayName).tag(mode.rawValue)
                }
            }
            .pickerStyle(.segmented)
        }
        .padding(16)
        .background(.regularMaterial)
        .overlay(Divider(), alignment: .top)
    }

    // MARK: - Actions & Pagination

    private func toggleHUD() {
        withAnimation(.easeInOut(duration: 0.2)) {
            showHUD.toggle()
            if !showHUD {
                showTypographyPanel = false
            }
        }
    }

    private func goToPreviousPageOrChapter() {
        if currentPageIndex > 0 {
            withAnimation(.easeInOut(duration: 0.18)) {
                currentPageIndex -= 1
            }
        } else if currentChapterIndex > 0 {
            jumpToLastPageOnLoad = true
            Task { await loadChapter(at: currentChapterIndex - 1) }
        }
    }

    private func goToNextPageOrChapter() {
        if currentPageIndex < pages.count - 1 {
            withAnimation(.easeInOut(duration: 0.18)) {
                currentPageIndex += 1
            }
        } else if currentChapterIndex < chapters.count - 1 {
            jumpToLastPageOnLoad = false
            Task { await loadChapter(at: currentChapterIndex + 1) }
        }
    }

    private func initializeChaptersIfNeeded() async {
        guard chapters.isEmpty else { return }
        let targetBookId = book.bookId
        let fetched = (try? await DatabaseManager.shared.read { db in
            try NovelChapter
                .filter(NovelChapter.Columns.bookId == targetBookId)
                .order(NovelChapter.Columns.index.asc)
                .fetchAll(db)
        }) ?? []
        chapters = fetched
    }

    private func loadChapter(at index: Int, forceRefresh: Bool = false) async {
        guard chapters.indices.contains(index) else {
            isLoading = false
            errorMessage = "暂无章节数据"
            return
        }

        currentChapterIndex = index
        isLoading = true
        errorMessage = nil

        let targetChapter = chapters[index]
        do {
            let content = try await NovelPreloadManager.shared.loadChapterContent(
                book: book,
                chapter: targetChapter,
                allChapters: chapters,
                forceRefresh: forceRefresh
            )
            chapterContent = content
            chapters[index].content = content
            isLoading = false

            recalculatePages(for: lastViewportSize)
            if jumpToLastPageOnLoad {
                currentPageIndex = max(0, pages.count - 1)
                jumpToLastPageOnLoad = false
            } else if isInitialChapterLoad {
                let savedPage = max(0, Int(book.scrollOffset))
                currentPageIndex = min(savedPage, max(0, pages.count - 1))
                isInitialChapterLoad = false
            } else {
                currentPageIndex = 0
            }
            saveReadingProgress(pageOrOffset: Double(currentPageIndex))
        } catch {
            isLoading = false
            errorMessage = error.localizedDescription
        }
    }

    private func recalculatePages(for viewportSize: CGSize) {
        guard layoutMode == .paged, !chapterContent.isEmpty else { return }
        let width = max(120, viewportSize.width - CGFloat(horizontalMargin * 2))
        let height = max(200, viewportSize.height - 96)
        let title = currentChapter?.title ?? ""

        let newPages = ReaderPaginator.paginate(
            title: title,
            body: chapterContent,
            pageSize: CGSize(width: width, height: height),
            fontSize: CGFloat(fontSize),
            lineSpacing: CGFloat(lineSpacing),
            textColor: theme.uiTextColor
        )
        pages = newPages
        if currentPageIndex >= newPages.count {
            currentPageIndex = max(0, newPages.count - 1)
        }
    }

    private func saveReadingProgress(pageOrOffset: Double) {
        book.currentChapterIndex = currentChapterIndex
        book.scrollOffset = pageOrOffset
        book.updatedAt = Date()

        let snapshot = book
        Task {
            try? await DatabaseManager.shared.write { db in
                try snapshot.save(db)
            }
        }
    }
}

// MARK: - CoreText Page Renderer

private struct AttributedPageTextView: UIViewRepresentable {
    let attributedText: NSAttributedString

    func makeUIView(context: Context) -> CoreTextPageUIView {
        let view = CoreTextPageUIView()
        view.backgroundColor = .clear
        view.contentMode = .redraw
        return view
    }

    func updateUIView(_ uiView: CoreTextPageUIView, context: Context) {
        uiView.attributedText = attributedText
    }
}

private final class CoreTextPageUIView: UIView {
    var attributedText: NSAttributedString = NSAttributedString() {
        didSet { setNeedsDisplay() }
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        ctx.textMatrix = .identity
        ctx.translateBy(x: 0, y: bounds.height)
        ctx.scaleBy(x: 1, y: -1)

        let framesetter = CTFramesetterCreateWithAttributedString(attributedText)
        let path = CGPath(rect: bounds, transform: nil)
        let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0), path, nil)
        CTFrameDraw(frame, ctx)
    }
}

// MARK: - TOC Drawer

private struct ReaderTOCSheet: View {
    @Environment(\.dismiss) private var dismiss
    let bookTitle: String
    let chapters: [NovelChapter]
    let currentIndex: Int
    let onSelect: (Int) -> Void

    var body: some View {
        NavigationView {
            ScrollViewReader { proxy in
                List(chapters) { chapter in
                    let isCurrent = chapter.index == currentIndex
                    Button {
                        onSelect(chapter.index)
                    } label: {
                        HStack {
                            Text(chapter.title)
                                .font(.body)
                                .foregroundColor(isCurrent ? .accentColor : .primary)
                                .lineLimit(1)
                            Spacer()
                            if let content = chapter.content, !content.isEmpty {
                                Text("已缓存")
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .id(chapter.index)
                }
                .listStyle(.insetGrouped)
                .onAppear {
                    proxy.scrollTo(currentIndex, anchor: .center)
                }
            }
            .navigationTitle("\(bookTitle) · 目录 (\(chapters.count))")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }
}

// MARK: - Custom Domain Rule Sheet

private struct DomainRuleEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    let book: NovelBook
    let sampleURL: String
    let onSave: (NovelCustomRule?) -> Void

    @State private var tocSelector: String = ""
    @State private var contentSelector: String = ""

    private var domainHost: String {
        URL(string: sampleURL)?.host ?? "当前站点"
    }

    var body: some View {
        NavigationView {
            Form {
                Section {
                    TextField("目录链接选择器，如 #list dd a", text: $tocSelector)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                    TextField("正文容器选择器，如 #content", text: $contentSelector)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                } header: {
                    Text("\(domainHost) CSS 兜底规则")
                } footer: {
                    Text("保存后，同域名（\(domainHost)）下的所有书籍将自动复用该选择器规则；留空则使用默认启发式提取。")
                }

                Section {
                    Button("清空规则（恢复启发式）", role: .destructive) {
                        tocSelector = ""
                        contentSelector = ""
                        onSave(nil)
                        dismiss()
                    }
                }
            }
            .navigationTitle("提取规则设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存并重抓") {
                        let rule = NovelCustomRule(
                            tocSelector: tocSelector.trimmingCharacters(in: .whitespacesAndNewlines),
                            contentSelector: contentSelector.trimmingCharacters(in: .whitespacesAndNewlines)
                        )
                        onSave(rule.isEmpty ? nil : rule)
                        dismiss()
                    }
                }
            }
            .onAppear {
                if let rule = NovelParserService.shared.customRule(
                    for: sampleURL,
                    fallbackJSON: book.customRuleJSON
                ) {
                    tocSelector = rule.tocSelector ?? ""
                    contentSelector = rule.contentSelector ?? ""
                }
            }
        }
    }
}
