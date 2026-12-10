import CommonCrypto
import Foundation
import SwiftUI
import UIKit

/// 图片加载与 AES-128-CBC 解密管线（带内存缓存与明文 Magic Header 自动兼容）
final class ShortVideoImageLoader: @unchecked Sendable {
    static let shared = ShortVideoImageLoader()

    private let cache = NSCache<NSString, UIImage>()
    private let session: URLSession
    private let keyData: Data
    private let ivData: Data

    private init() {
        cache.countLimit = 220
        cache.totalCostLimit = 64 * 1024 * 1024

        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 20
        config.urlCache = URLCache(
            memoryCapacity: 24 * 1024 * 1024,
            diskCapacity: 120 * 1024 * 1024,
            diskPath: "qf_short_video_img_cache"
        )
        self.session = URLSession(configuration: config)
        self.keyData = Data(ShortVideoSourceConfig.imageDecryptKey.utf8)
        self.ivData = Data(ShortVideoSourceConfig.imageDecryptIV.utf8)
    }

    func cachedImage(for urlString: String) -> UIImage? {
        guard !urlString.isEmpty else { return nil }
        return cache.object(forKey: urlString as NSString)
    }

    func loadImage(from urlString: String, origin: String) async -> UIImage? {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if let cached = cache.object(forKey: trimmed as NSString) {
            return cached
        }

        guard let url = URL(string: trimmed) else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 12)
        request.setValue(NetworkClient.defaultUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("\(origin)/", forHTTPHeaderField: "Referer")

        do {
            let (data, response) = try await session.data(for: request)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                return nil
            }
            guard !data.isEmpty else { return nil }

            let image: UIImage?
            if Self.hasPlainImageHeader(data), let direct = UIImage(data: data) {
                image = direct
            } else if let decrypted = Self.decryptAES128CBC(data: data, key: keyData, iv: ivData),
                      let decoded = UIImage(data: decrypted) {
                image = decoded
            } else {
                image = UIImage(data: data)
            }

            if let image {
                let cost = Int(image.size.width * image.size.height * image.scale * 4)
                cache.setObject(image, forKey: trimmed as NSString, cost: max(1, cost))
            }
            return image
        } catch {
            return nil
        }
    }

    private static func hasPlainImageHeader(_ data: Data) -> Bool {
        guard data.count >= 4 else { return false }
        let bytes = [UInt8](data.prefix(12))
        // JPEG: FF D8 FF
        if bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF { return true }
        // PNG: 89 50 4E 47
        if bytes[0] == 0x89 && bytes[1] == 0x50 && bytes[2] == 0x4E && bytes[3] == 0x47 { return true }
        // GIF: 47 49 46 38
        if bytes[0] == 0x47 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x38 { return true }
        // WEBP: RIFF....WEBP
        if bytes.count >= 12 &&
            bytes[0] == 0x52 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x46 &&
            bytes[8] == 0x57 && bytes[9] == 0x45 && bytes[10] == 0x42 && bytes[11] == 0x50 {
            return true
        }
        return false
    }

    private static func decryptAES128CBC(data: Data, key: Data, iv: Data) -> Data? {
        guard key.count == kCCKeySizeAES128, iv.count == kCCBlockSizeAES128, !data.isEmpty else {
            return nil
        }

        let bufferSize = data.count + kCCBlockSizeAES128
        var decryptedData = Data(count: bufferSize)
        var numBytesDecrypted: size_t = 0

        let status = decryptedData.withUnsafeMutableBytes { outPtr in
            data.withUnsafeBytes { inPtr in
                key.withUnsafeBytes { keyPtr in
                    iv.withUnsafeBytes { ivPtr in
                        CCCrypt(
                            CCOperation(kCCDecrypt),
                            CCAlgorithm(kCCAlgorithmAES),
                            CCOptions(kCCOptionPKCS7Padding),
                            keyPtr.baseAddress,
                            key.count,
                            ivPtr.baseAddress,
                            inPtr.baseAddress,
                            data.count,
                            outPtr.baseAddress,
                            bufferSize,
                            &numBytesDecrypted
                        )
                    }
                }
            }
        }

        guard status == kCCSuccess else { return nil }
        decryptedData.removeSubrange(numBytesDecrypted..<decryptedData.count)
        return decryptedData
    }
}

struct ShortEncryptedImage: View {
    let urlString: String
    var placeholderSymbol: String = "film"

    @State private var image: UIImage?
    @State private var didAttemptLoad = false

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                AppTheme.canvas
                    .overlay(
                        Image(systemName: placeholderSymbol)
                            .font(.system(size: 22, weight: .light))
                            .foregroundColor(.secondary.opacity(0.55))
                    )
            }
        }
        .task(id: urlString) {
            if let cached = ShortVideoImageLoader.shared.cachedImage(for: urlString) {
                image = cached
                didAttemptLoad = true
                return
            }
            image = nil
            didAttemptLoad = false
            let origin = await HuangguoEdgeClient.shared.currentOrigin()
            let loaded = await ShortVideoImageLoader.shared.loadImage(from: urlString, origin: origin)
            if !Task.isCancelled {
                image = loaded
                didAttemptLoad = true
            }
        }
    }
}
