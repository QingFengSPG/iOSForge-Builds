import SwiftUI
import UIKit
import WebKit

struct NovelBookmark: Codable, Identifiable, Equatable {
    var id: String { url }
    let title: String
    let url: String
}

enum NovelBookmarkStore {
    private static let key = "novel_browser_bookmarks"

    static func load() -> [NovelBookmark] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let items = try? JSONDecoder().decode([NovelBookmark].self, from: data) else {
            return []
        }
        return items
    }

    static func save(_ bookmarks: [NovelBookmark]) {
        if let data = try? JSONEncoder().encode(bookmarks) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    static func isBookmarked(url: String) -> Bool {
        load().contains { $0.url == url }
    }

    static func toggle(title: String, url: String) -> Bool {
        var current = load()
        if let idx = current.firstIndex(where: { $0.url == url }) {
            current.remove(at: idx)
            save(current)
            return false
        } else {
            let safeTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
            current.insert(NovelBookmark(title: safeTitle.isEmpty ? url : safeTitle, url: url), at: 0)
            save(current)
            return true
        }
    }
}

// MARK: - SwiftUI Wrapper

struct NovelBrowserSheetView: UIViewControllerRepresentable {
    let initialURL: URL?
    let onImportedBook: (NovelBook, [NovelChapter]) -> Void

    func makeUIViewController(context: Context) -> UINavigationController {
        let vc = NovelBrowserViewController(initialURL: initialURL)
        vc.onBookReady = { book, chapters in
            onImportedBook(book, chapters)
        }
        let nav = UINavigationController(rootViewController: vc)
        nav.navigationBar.prefersLargeTitles = false
        return nav
    }

    func updateUIViewController(_ uiViewController: UINavigationController, context: Context) {}
}

// MARK: - Browser ViewController

final class NovelBrowserViewController: UIViewController {

    var onBookReady: ((NovelBook, [NovelChapter]) -> Void)?

    private let initialURL: URL?
    private var webView: WKWebView!
    private var progressObservation: NSKeyValueObservation?
    private var canGoBackObservation: NSKeyValueObservation?
    private var canGoForwardObservation: NSKeyValueObservation?
    private var urlObservation: NSKeyValueObservation?

    private let addressField: UITextField = {
        let field = UITextField()
        field.placeholder = "输入小说网址或搜索书名"
        field.font = .preferredFont(forTextStyle: .subheadline)
        field.backgroundColor = .secondarySystemFill
        field.layer.cornerRadius = 10
        field.layer.cornerCurve = .continuous
        field.clearButtonMode = .whileEditing
        field.autocapitalizationType = .none
        field.autocorrectionType = .no
        field.keyboardType = .webSearch
        field.returnKeyType = .go
        field.leftView = UIView(frame: CGRect(x: 0, y: 0, width: 10, height: 1))
        field.leftViewMode = .always
        field.translatesAutoresizingMaskIntoConstraints = false
        return field
    }()

    private let progressView: UIProgressView = {
        let bar = UIProgressView(progressViewStyle: .bar)
        bar.translatesAutoresizingMaskIntoConstraints = false
        bar.isHidden = true
        return bar
    }()

    private let bottomToolbar: UIToolbar = {
        let toolbar = UIToolbar()
        toolbar.translatesAutoresizingMaskIntoConstraints = false
        let appearance = UIToolbarAppearance()
        appearance.configureWithDefaultBackground()
        toolbar.standardAppearance = appearance
        if #available(iOS 15.0, *) {
            toolbar.scrollEdgeAppearance = appearance
        }
        return toolbar
    }()

    private lazy var backBarButton = UIBarButtonItem(
        image: UIImage(systemName: "chevron.left"),
        style: .plain,
        target: self,
        action: #selector(handleBack)
    )

    private lazy var forwardBarButton = UIBarButtonItem(
        image: UIImage(systemName: "chevron.right"),
        style: .plain,
        target: self,
        action: #selector(handleForward)
    )

    private lazy var refreshBarButton = UIBarButtonItem(
        image: UIImage(systemName: "arrow.clockwise"),
        style: .plain,
        target: self,
        action: #selector(handleRefresh)
    )

    private lazy var bookmarkBarButton = UIBarButtonItem(
        image: UIImage(systemName: "bookmark"),
        style: .plain,
        target: self,
        action: #selector(handleToggleBookmark)
    )

    private lazy var extractButton: UIButton = {
        var config = UIButton.Configuration.filled()
        config.title = "进入阅读"
        config.image = UIImage(systemName: "book.fill")
        config.imagePadding = 6
        config.cornerStyle = .capsule
        config.buttonSize = .small
        config.baseBackgroundColor = UIColor(named: "AccentColor") ?? .systemBlue
        let btn = UIButton(configuration: config)
        btn.addTarget(self, action: #selector(handleExtractAndRead), for: .touchUpInside)
        return btn
    }()

    // MARK: - Init

    init(initialURL: URL? = nil) {
        self.initialURL = initialURL
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        self.initialURL = nil
        super.init(coder: coder)
    }

    deinit {
        progressObservation?.invalidate()
        canGoBackObservation?.invalidate()
        canGoForwardObservation?.invalidate()
        urlObservation?.invalidate()
    }

    // MARK: - Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        setupNavigationBar()
        setupWebView()
        setupLayout()
        compileAdBlockRules()
        observeWebViewState()

        if let initialURL {
            load(url: initialURL)
        } else if let firstBookmark = NovelBookmarkStore.load().first,
                  let bookmarkURL = URL(string: firstBookmark.url) {
            load(url: bookmarkURL)
        } else if let defaultSearch = URL(string: "https://cn.bing.com") {
            load(url: defaultSearch)
        }
    }

    // MARK: - Setup

    private func setupNavigationBar() {
        let closeItem = UIBarButtonItem(
            title: "关闭",
            style: .plain,
            target: self,
            action: #selector(handleClose)
        )
        let bookmarksListItem = UIBarButtonItem(
            image: UIImage(systemName: "list.star"),
            style: .plain,
            target: self,
            action: #selector(handleShowBookmarks)
        )

        navigationItem.leftBarButtonItem = closeItem
        navigationItem.rightBarButtonItem = bookmarksListItem

        addressField.delegate = self
        let container = UIView(frame: CGRect(x: 0, y: 0, width: 240, height: 34))
        container.addSubview(addressField)
        NSLayoutConstraint.activate([
            addressField.topAnchor.constraint(equalTo: container.topAnchor),
            addressField.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            addressField.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            addressField.trailingAnchor.constraint(equalTo: container.trailingAnchor)
        ])
        navigationItem.titleView = container

        let navAppearance = UINavigationBarAppearance()
        navAppearance.configureWithDefaultBackground()
        navigationController?.navigationBar.standardAppearance = navAppearance
        navigationController?.navigationBar.scrollEdgeAppearance = navAppearance
    }

    private func setupWebView() {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.defaultWebpagePreferences.allowsContentJavaScript = true

        webView = WKWebView(frame: .zero, configuration: config)
        webView.translatesAutoresizingMaskIntoConstraints = false
        webView.customUserAgent = NetworkClient.defaultUserAgent
        webView.allowsBackForwardNavigationGestures = true
        webView.navigationDelegate = self
        webView.uiDelegate = self
    }

    private func setupLayout() {
        view.addSubview(webView)
        view.addSubview(progressView)
        view.addSubview(bottomToolbar)

        backBarButton.isEnabled = false
        forwardBarButton.isEnabled = false

        let flex = UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil)
        let extractBarItem = UIBarButtonItem(customView: extractButton)
        bottomToolbar.items = [
            backBarButton,
            flex,
            forwardBarButton,
            flex,
            refreshBarButton,
            flex,
            bookmarkBarButton,
            flex,
            extractBarItem
        ]

        NSLayoutConstraint.activate([
            progressView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            progressView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            progressView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            progressView.heightAnchor.constraint(equalToConstant: 2),

            webView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            webView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            webView.bottomAnchor.constraint(equalTo: bottomToolbar.topAnchor),

            bottomToolbar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            bottomToolbar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            bottomToolbar.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor)
        ])
    }

    private func compileAdBlockRules() {
        guard let url = Bundle.main.url(forResource: "AdBlockRules", withExtension: "json"),
              let jsonRules = try? String(contentsOf: url, encoding: .utf8) else {
            return
        }

        WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: "MediaHubAdBlockRules",
            encodedContentRuleList: jsonRules
        ) { [weak self] ruleList, error in
            guard let self, let ruleList, error == nil else { return }
            DispatchQueue.main.async {
                self.webView.configuration.userContentController.add(ruleList)
            }
        }
    }

    private func observeWebViewState() {
        progressObservation = webView.observe(\.estimatedProgress, options: [.new]) { [weak self] webView, _ in
            guard let self else { return }
            let progress = Float(webView.estimatedProgress)
            self.progressView.progress = progress
            self.progressView.isHidden = progress >= 1.0
        }

        canGoBackObservation = webView.observe(\.canGoBack, options: [.initial, .new]) { [weak self] webView, _ in
            self?.backBarButton.isEnabled = webView.canGoBack
        }

        canGoForwardObservation = webView.observe(\.canGoForward, options: [.initial, .new]) { [weak self] webView, _ in
            self?.forwardBarButton.isEnabled = webView.canGoForward
        }

        urlObservation = webView.observe(\.url, options: [.new]) { [weak self] webView, _ in
            guard let self, let current = webView.url else { return }
            if !self.addressField.isFirstResponder {
                self.addressField.text = current.absoluteString
            }
            self.updateBookmarkIcon(for: current.absoluteString)
        }
    }

    // MARK: - Navigation Helpers

    private func loadInput(_ input: String) {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        if trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://"),
           let url = URL(string: trimmed) {
            load(url: url)
            return
        }

        // 类似域名则自动补全 https://
        if trimmed.contains(".") && !trimmed.contains(" "),
           let url = URL(string: "https://\(trimmed)") {
            load(url: url)
            return
        }

        // 关键词搜索兜底
        let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? trimmed
        if let searchURL = URL(string: "https://cn.bing.com/search?q=\(encoded)") {
            load(url: searchURL)
        }
    }

    private func load(url: URL) {
        webView.load(URLRequest(url: url))
    }

    private func updateBookmarkIcon(for urlString: String) {
        let saved = NovelBookmarkStore.isBookmarked(url: urlString)
        bookmarkBarButton.image = UIImage(systemName: saved ? "bookmark.fill" : "bookmark")
    }

    // MARK: - Actions

    @objc private func handleClose() {
        dismiss(animated: true)
    }

    @objc private func handleBack() {
        if webView.canGoBack {
            webView.goBack()
        }
    }

    @objc private func handleForward() {
        if webView.canGoForward {
            webView.goForward()
        }
    }

    @objc private func handleRefresh() {
        webView.reload()
    }

    @objc private func handleToggleBookmark() {
        guard let currentURL = webView.url?.absoluteString else { return }
        let isSaved = NovelBookmarkStore.toggle(title: webView.title ?? currentURL, url: currentURL)
        bookmarkBarButton.image = UIImage(systemName: isSaved ? "bookmark.fill" : "bookmark")
    }

    @objc private func handleShowBookmarks() {
        let bookmarks = NovelBookmarkStore.load()
        let alert = UIAlertController(title: "网页书签", message: bookmarks.isEmpty ? "暂无书签收藏" : nil, preferredStyle: .actionSheet)
        for item in bookmarks {
            alert.addAction(UIAlertAction(title: item.title, style: .default) { [weak self] _ in
                if let url = URL(string: item.url) {
                    self?.load(url: url)
                }
            })
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        if let popover = alert.popoverPresentationController {
            popover.barButtonItem = navigationItem.rightBarButtonItem
        }
        present(alert, animated: true)
    }

    @objc private func handleExtractAndRead() {
        guard let jsURL = Bundle.main.url(forResource: "ReadabilityExtractor", withExtension: "js"),
              let extractorScript = try? String(contentsOf: jsURL, encoding: .utf8) else {
            showAlert(title: "提取失败", message: "未找到 ReadabilityExtractor.js 资源文件")
            return
        }

        let currentURLString = webView.url?.absoluteString ?? ""
        let rule = NovelParserService.shared.customRule(for: currentURLString)
        let ruleJSONLiteral: String
        if let json = rule?.encodedJSON(),
           let escapedData = try? JSONEncoder().encode(json),
           let escaped = String(data: escapedData, encoding: .utf8) {
            ruleJSONLiteral = escaped
        } else {
            ruleJSONLiteral = "null"
        }

        setExtractLoading(true)

        let fullScript = """
        \(extractorScript)
        window.__mediaHubExtract(\(ruleJSONLiteral));
        """

        webView.evaluateJavaScript(fullScript) { [weak self] result, error in
            guard let self else { return }
            if let error {
                self.setExtractLoading(false)
                self.showAlert(title: "网页脚本执行失败", message: error.localizedDescription)
                return
            }

            guard let jsonString = result as? String,
                  let data = jsonString.data(using: .utf8),
                  let extraction = try? JSONDecoder().decode(JSExtractionResult.self, from: data) else {
                self.setExtractLoading(false)
                self.showAlert(title: "提取失败", message: "未能解析网页返回的数据结构")
                return
            }

            Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    let imported = try await NovelParserService.shared.importBookFromExtraction(extraction)
                    self.setExtractLoading(false)
                    if let onBookReady = self.onBookReady {
                        onBookReady(imported.book, imported.chapters)
                    } else {
                        let readerVC = UIHostingController(
                            rootView: NovelReaderView(book: imported.book, initialChapters: imported.chapters)
                        )
                        self.navigationController?.pushViewController(readerVC, animated: true)
                    }
                } catch {
                    self.setExtractLoading(false)
                    self.showAlert(title: "加入阅读失败", message: error.localizedDescription)
                }
            }
        }
    }

    private func setExtractLoading(_ loading: Bool) {
        extractButton.isEnabled = !loading
        var config = extractButton.configuration
        config?.showsActivityIndicator = loading
        config?.title = loading ? "解析中" : "进入阅读"
        extractButton.configuration = config
    }

    private func showAlert(title: String, message: String) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "确定", style: .default))
        present(alert, animated: true)
    }
}

// MARK: - UITextFieldDelegate

extension NovelBrowserViewController: UITextFieldDelegate {
    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        textField.resignFirstResponder()
        loadInput(textField.text ?? "")
        return true
    }
}

// MARK: - WKNavigationDelegate & WKUIDelegate

extension NovelBrowserViewController: WKNavigationDelegate, WKUIDelegate {
    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        guard let url = navigationAction.request.url else {
            decisionHandler(.cancel)
            return
        }

        let scheme = url.scheme?.lowercased() ?? ""
        // 拦截非 http/https 外部 App 跳转 Scheme，防止小说网站恶意唤起第三方应用
        if scheme == "http" || scheme == "https" || url.absoluteString == "about:blank" {
            decisionHandler(.allow)
        } else {
            decisionHandler(.cancel)
        }
    }

    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        // target="_blank" 链接在当前 WebView 内加载，防止弹窗失控
        if navigationAction.targetFrame == nil, let url = navigationAction.request.url {
            let scheme = url.scheme?.lowercased() ?? ""
            if scheme == "http" || scheme == "https" {
                webView.load(navigationAction.request)
            }
        }
        return nil
    }
}
