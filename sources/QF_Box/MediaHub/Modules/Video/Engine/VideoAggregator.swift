import Foundation

enum VideoAggregatorError: LocalizedError {
    case timeout(seconds: TimeInterval)

    var errorDescription: String? {
        switch self {
        case .timeout(let seconds):
            return "源请求超时（>\(Int(seconds))s 已熔断）"
        }
    }
}

/// 影视双模多源调度器与并发搜索聚合引擎
final class VideoAggregator: @unchecked Sendable {
    static let shared = VideoAggregator()

    private let lock = NSLock()
    private var providerCache: [String: (signature: String, provider: VideoSourceProvider)] = [:]

    private init() {}

    func provider(for source: VideoSourceConfig) -> VideoSourceProvider {
        let signature = "\(source.type)|\(source.content)"
        lock.lock()
        defer { lock.unlock() }

        if let cached = providerCache[source.id], cached.signature == signature {
            return cached.provider
        }

        let created: VideoSourceProvider
        if source.type == "js_script" {
            created = JSVideoSource(source: source)
        } else {
            created = CMSParser(source: source)
        }

        providerCache[source.id] = (signature: signature, provider: created)
        return created
    }

    func fetchCategories(for source: VideoSourceConfig) async throws -> [VideoCategory] {
        try await provider(for: source).fetchCategories()
    }

    func fetchVideoList(
        for source: VideoSourceConfig,
        categoryId: String?,
        page: Int
    ) async throws -> [VideoSummary] {
        try await provider(for: source).fetchVideoList(categoryId: categoryId, page: page)
    }

    func fetchDetail(for source: VideoSourceConfig, vodId: String) async throws -> VideoDetail {
        let targetProvider = provider(for: source)
        return try await Self.withTimeout(seconds: 12) {
            try await targetProvider.fetchVideoDetail(vodId: vodId)
        }
    }

    /// 使用 withTaskGroup 并发搜索全部已启用影视源，单源 5.0s 超时熔断，按返回顺序流式吐出结果
    func aggregatedSearch(
        keyword: String,
        sources: [VideoSourceConfig],
        page: Int = 1,
        perSourceTimeout: TimeInterval = 5.0
    ) -> AsyncStream<VideoSearchChunk> {
        let enabledSources = sources.filter(\.isEnabled)

        return AsyncStream { continuation in
            let parentTask = Task {
                await withTaskGroup(of: VideoSearchChunk.self) { group in
                    for source in enabledSources {
                        group.addTask {
                            do {
                                let items = try await Self.withTimeout(seconds: perSourceTimeout) {
                                    let provider = self.provider(for: source)
                                    return try await provider.search(keyword: keyword, page: page)
                                }
                                return VideoSearchChunk(
                                    sourceId: source.id,
                                    sourceName: source.name,
                                    items: items,
                                    errorDescription: nil
                                )
                            } catch {
                                return VideoSearchChunk(
                                    sourceId: source.id,
                                    sourceName: source.name,
                                    items: [],
                                    errorDescription: error.localizedDescription
                                )
                            }
                        }
                    }

                    for await chunk in group {
                        if Task.isCancelled { break }
                        continuation.yield(chunk)
                    }
                }
                continuation.finish()
            }

            continuation.onTermination = { _ in
                parentTask.cancel()
            }
        }
    }

    // MARK: - Timeout Circuit Breaker

    private static func withTimeout<T: Sendable>(
        seconds: TimeInterval,
        operation: @Sendable @escaping () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask {
                try await operation()
            }
            group.addTask {
                let ns = UInt64(max(0.1, seconds) * 1_000_000_000)
                try await Task.sleep(nanoseconds: ns)
                throw VideoAggregatorError.timeout(seconds: seconds)
            }

            guard let firstResult = try await group.next() else {
                throw CancellationError()
            }
            group.cancelAll()
            return firstResult
        }
    }
}
