import Foundation
import JavaScriptCore

enum JSSandboxError: LocalizedError {
    case contextCreationFailed
    case scriptException(String)
    case missingFunction(String)
    case invalidReturnValue(String)

    var errorDescription: String? {
        switch self {
        case .contextCreationFailed:
            return "JavaScriptCore 沙盒初始化失败"
        case .scriptException(let message):
            return "JS 脚本执行异常: \(message)"
        case .missingFunction(let name):
            return "JS 脚本缺少必需函数: \(name)"
        case .invalidReturnValue(let name):
            return "JS 函数 \(name) 返回格式无效"
        }
    }
}

/// 基于 JavaScriptCore 的独立沙盒引擎：运行于专用串行队列，注入同步阻塞的 httpGet / httpPost 桥接
final class JSSandboxEngine: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.qfbox.mediahub.jssandbox", qos: .userInitiated)
    private let session: URLSession
    private var context: JSContext?
    private var lastExceptionMessage: String?

    init(requestTimeout: TimeInterval = 8.0) {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = requestTimeout
        config.timeoutIntervalForResource = requestTimeout * 2
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.session = URLSession(configuration: config)
    }

    func loadScript(_ script: String) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async { [weak self] in
                guard let self else { return }
                do {
                    try self.prepareContext(with: script)
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    func callJSONFunction(_ name: String, arguments: [Any] = []) async throws -> Data {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
            queue.async { [weak self] in
                guard let self else { return }
                do {
                    let data = try self.evaluateJSONFunctionSync(name, arguments: arguments)
                    continuation.resume(returning: data)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    // MARK: - Private JSContext Setup & Execution (Serial Queue Only)

    private func prepareContext(with script: String) throws {
        guard let ctx = JSContext() else {
            throw JSSandboxError.contextCreationFailed
        }

        lastExceptionMessage = nil
        ctx.exceptionHandler = { [weak self] _, exception in
            self?.lastExceptionMessage = exception?.toString() ?? "未知 JS 错误"
        }

        injectBridgeFunctions(into: ctx)
        ctx.evaluateScript(script)

        if let err = lastExceptionMessage {
            throw JSSandboxError.scriptException(err)
        }

        self.context = ctx
    }

    private func evaluateJSONFunctionSync(_ name: String, arguments: [Any]) throws -> Data {
        guard let ctx = context else {
            throw JSSandboxError.contextCreationFailed
        }

        lastExceptionMessage = nil
        guard let fn = ctx.objectForKeyedSubscript(name),
              !fn.isUndefined,
              !fn.isNull else {
            throw JSSandboxError.missingFunction(name)
        }

        let result = fn.call(withArguments: arguments)

        if let err = lastExceptionMessage {
            throw JSSandboxError.scriptException(err)
        }

        guard let result, !result.isUndefined, !result.isNull else {
            throw JSSandboxError.invalidReturnValue(name)
        }

        if result.isString, let jsonString = result.toString(), let data = jsonString.data(using: .utf8) {
            return data
        }

        // 兼容脚本直接返回 JS 对象或数组的情况
        if let object = result.toObject(),
           JSONSerialization.isValidJSONObject(object) {
            return try JSONSerialization.data(withJSONObject: object)
        }

        throw JSSandboxError.invalidReturnValue(name)
    }

    private func injectBridgeFunctions(into ctx: JSContext) {
        let httpGet: @convention(block) (String, JSValue?) -> String = { [weak self] urlString, headersVal in
            guard let self else { return "" }
            let headers = Self.extractHeaders(from: headersVal)
            return self.performSyncHTTP(method: "GET", urlString: urlString, body: nil, headers: headers)
        }

        let httpPost: @convention(block) (String, String?, JSValue?) -> String = { [weak self] urlString, body, headersVal in
            guard let self else { return "" }
            let headers = Self.extractHeaders(from: headersVal)
            return self.performSyncHTTP(method: "POST", urlString: urlString, body: body, headers: headers)
        }

        let consoleLog: @convention(block) (JSValue?) -> Void = { value in
            #if DEBUG
            if let text = value?.toString() {
                print("[JSSandbox] \(text)")
            }
            #endif
        }

        ctx.setObject(httpGet, forKeyedSubscript: "httpGet" as NSString)
        ctx.setObject(httpPost, forKeyedSubscript: "httpPost" as NSString)

        let consoleObj = JSValue(newObjectIn: ctx)
        consoleObj?.setObject(consoleLog, forKeyedSubscript: "log" as NSString)
        ctx.setObject(consoleObj, forKeyedSubscript: "console" as NSString)
    }

    private func performSyncHTTP(
        method: String,
        urlString: String,
        body: String?,
        headers: [String: String]
    ) -> String {
        guard let url = URL(string: urlString.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return ""
        }

        var request = URLRequest(url: url, timeoutInterval: 8.0)
        request.httpMethod = method
        request.setValue(NetworkClient.defaultUserAgent, forHTTPHeaderField: "User-Agent")

        if let body, !body.isEmpty {
            request.httpBody = body.data(using: .utf8)
        }

        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }

        let semaphore = DispatchSemaphore(value: 0)
        var resultText = ""

        let task = session.dataTask(with: request) { data, response, _ in
            defer { semaphore.signal() }
            guard let data else { return }
            if let http = response as? HTTPURLResponse,
               let encodingName = http.textEncodingName {
                let cfEnc = CFStringConvertIANACharSetNameToEncoding(encodingName as CFString)
                if cfEnc != kCFStringEncodingInvalidId {
                    let nsEnc = CFStringConvertEncodingToNSStringEncoding(cfEnc)
                    if let decoded = String(data: data, encoding: String.Encoding(rawValue: nsEnc)) {
                        resultText = decoded
                        return
                    }
                }
            }
            resultText = String(data: data, encoding: .utf8) ?? ""
        }
        task.resume()

        let waitResult = semaphore.wait(timeout: .now() + 9.0)
        if waitResult == .timedOut {
            task.cancel()
        }
        return resultText
    }

    private static func extractHeaders(from value: JSValue?) -> [String: String] {
        guard let value, !value.isUndefined, !value.isNull,
              let dict = value.toDictionary() else {
            return [:]
        }
        var result: [String: String] = [:]
        for (key, val) in dict {
            result[String(describing: key)] = String(describing: val)
        }
        return result
    }
}
