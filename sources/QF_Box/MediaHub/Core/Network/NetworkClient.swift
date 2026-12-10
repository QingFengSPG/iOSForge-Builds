import Foundation

enum NetworkError: LocalizedError {
    case invalidURL(String)
    case invalidResponse
    case httpError(statusCode: Int, data: Data?)
    case decodingError(Error)
    case emptyData

    var errorDescription: String? {
        switch self {
        case .invalidURL(let url):
            return "无效的请求地址: \(url)"
        case .invalidResponse:
            return "服务器响应格式异常"
        case .httpError(let statusCode, _):
            return "网络请求失败 (HTTP \(statusCode))"
        case .decodingError(let error):
            return "数据解析失败: \(error.localizedDescription)"
        case .emptyData:
            return "返回数据为空"
        }
    }
}

final class NetworkClient: Sendable {
    static let shared = NetworkClient()

    static let defaultUserAgent =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"

    private let session: URLSession

    init(configuration: URLSessionConfiguration = .default) {
        let config = (configuration.copy() as? URLSessionConfiguration) ?? .default
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 20
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.session = URLSession(configuration: config)
    }

    func requestData(
        url: URL,
        method: String = "GET",
        headers: [String: String] = [:],
        body: Data? = nil,
        timeout: TimeInterval = 10
    ) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = method
        request.httpBody = body
        request.setValue(Self.defaultUserAgent, forHTTPHeaderField: "User-Agent")

        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }

        let (data, response) = try await session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw NetworkError.invalidResponse
        }

        guard (200...299).contains(httpResponse.statusCode) else {
            throw NetworkError.httpError(statusCode: httpResponse.statusCode, data: data)
        }

        return (data, httpResponse)
    }

    func getText(
        url: URL,
        headers: [String: String] = [:],
        timeout: TimeInterval = 10
    ) async throws -> String {
        let (data, response) = try await requestData(
            url: url,
            method: "GET",
            headers: headers,
            timeout: timeout
        )
        let encoding = Self.textEncoding(from: response) ?? .utf8
        if let text = String(data: data, encoding: encoding) {
            return text
        }
        if let utf8 = String(data: data, encoding: .utf8) {
            return utf8
        }
        throw NetworkError.invalidResponse
    }

    func getJSON<T: Decodable>(
        _ type: T.Type,
        url: URL,
        headers: [String: String] = [:],
        timeout: TimeInterval = 10,
        decoder: JSONDecoder = JSONDecoder()
    ) async throws -> T {
        let (data, _) = try await requestData(
            url: url,
            method: "GET",
            headers: headers,
            timeout: timeout
        )
        do {
            return try decoder.decode(T.self, from: data)
        } catch {
            throw NetworkError.decodingError(error)
        }
    }

    private static func textEncoding(from response: HTTPURLResponse) -> String.Encoding? {
        guard let encodingName = response.textEncodingName else { return nil }
        let cfEncoding = CFStringConvertIANACharSetNameToEncoding(encodingName as CFString)
        guard cfEncoding != kCFStringEncodingInvalidId else { return nil }
        let nsEncoding = CFStringConvertEncodingToNSStringEncoding(cfEncoding)
        return String.Encoding(rawValue: nsEncoding)
    }
}
