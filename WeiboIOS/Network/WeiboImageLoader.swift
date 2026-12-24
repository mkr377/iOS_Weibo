import SwiftUI
import UIKit
import CryptoKit

// MARK: - Authenticated & Referer-Aware Weibo Image Loader with Memory + Disk Cache

final class WeiboImageLoader: @unchecked Sendable {
    static let shared = WeiboImageLoader()

    private let memoryCache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 240
        cache.totalCostLimit = 72 * 1024 * 1024
        return cache
    }()

    private let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        config.httpMaximumConnectionsPerHost = 6
        config.urlCache = nil
        return URLSession(configuration: config)
    }()

    private let diskDirectory: URL = {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        let dir = caches.appendingPathComponent("WeiboImageCache", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    private let ioQueue = DispatchQueue(label: "com.weibo.ios.image.disk", qos: .utility)

    func cachedImage(for urlString: String) -> UIImage? {
        memoryCache.object(forKey: urlString as NSString)
    }

    func loadImage(from urlString: String) async -> UIImage? {
        guard !urlString.isEmpty, let url = URL(string: urlString) else { return nil }
        let key = urlString as NSString
        if let mem = memoryCache.object(forKey: key) {
            return mem
        }

        let diskURL = diskFileURL(for: urlString)
        if let diskData = await readDisk(at: diskURL),
           let decoded = UIImage(data: diskData) {
            cacheInMemory(decoded, forKey: key)
            return decoded
        }

        var request = URLRequest(url: url)
        request.setValue("https://weibo.com/", forHTTPHeaderField: "Referer")
        request.setValue(
            "Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Mobile/15E148 Safari/604.1",
            forHTTPHeaderField: "User-Agent"
        )
        request.setValue("image/webp,image/png,image/jpeg,*/*;q=0.8", forHTTPHeaderField: "Accept")

        do {
            let (data, response) = try await session.data(for: request)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                return nil
            }
            guard let image = UIImage(data: data) else { return nil }
            cacheInMemory(image, forKey: key)
            writeDisk(data, to: diskURL)
            return image
        } catch {
            return nil
        }
    }

    func fetchRawData(from urlString: String) async throws -> Data {
        guard let url = URL(string: urlString) else {
            throw WeiboClientError.invalidURL
        }
        let diskURL = diskFileURL(for: urlString)
        if let diskData = await readDisk(at: diskURL) {
            return diskData
        }
        var request = URLRequest(url: url)
        request.setValue("https://weibo.com/", forHTTPHeaderField: "Referer")
        request.setValue(WeiboClient.desktopUserAgent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw WeiboClientError.httpError(http.statusCode, "")
        }
        writeDisk(data, to: diskURL)
        return data
    }

    func diskCacheSizeBytes() -> Int64 {
        guard let enumerator = FileManager.default.enumerator(
            at: diskDirectory,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            if let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey]),
               let size = values.fileSize {
                total += Int64(size)
            }
        }
        return total
    }

    func clearAll() {
        memoryCache.removeAllObjects()
        try? FileManager.default.removeItem(at: diskDirectory)
        try? FileManager.default.createDirectory(at: diskDirectory, withIntermediateDirectories: true)
    }

    private func cacheInMemory(_ image: UIImage, forKey key: NSString) {
        let cost = Int(image.size.width * image.size.height * image.scale * image.scale * 4)
        memoryCache.setObject(image, forKey: key, cost: max(cost, 1))
    }

    private func diskFileURL(for urlString: String) -> URL {
        let digest = SHA256.hash(data: Data(urlString.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return diskDirectory.appendingPathComponent(hex)
    }

    private func readDisk(at url: URL) async -> Data? {
        await withCheckedContinuation { continuation in
            ioQueue.async {
                let data = try? Data(contentsOf: url)
                continuation.resume(returning: data)
            }
        }
    }

    private func writeDisk(_ data: Data, to url: URL) {
        ioQueue.async {
            try? data.write(to: url, options: .atomic)
        }
    }
}

// MARK: - SwiftUI Remote Image View (No Broken Referer Images)

struct WeiboRemoteImage: View {
    let urlString: String?
    var fallbackUrlString: String? = nil
    var contentMode: ContentMode = .fill
    var placeholderColor: Color? = nil

    @Environment(\.colorScheme) private var colorScheme
    @State private var image: UIImage?
    @State private var loadedUrl: String?

    var body: some View {
        Group {
            if let uiImage = currentImage {
                Image(uiImage: uiImage)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
            } else {
                (placeholderColor ?? AppPalette.surfaceContainer(colorScheme))
            }
        }
        .task(id: urlString ?? "") {
            await loadIfNeeded()
        }
    }

    private var currentImage: UIImage? {
        if let urlString, let cached = WeiboImageLoader.shared.cachedImage(for: urlString) {
            return cached
        }
        if let image, loadedUrl == urlString {
            return image
        }
        if let fallbackUrlString, let cached = WeiboImageLoader.shared.cachedImage(for: fallbackUrlString) {
            return cached
        }
        return nil
    }

    private func loadIfNeeded() async {
        guard let urlString, !urlString.isEmpty else { return }
        if let cached = WeiboImageLoader.shared.cachedImage(for: urlString) {
            image = cached
            loadedUrl = urlString
            return
        }
        if let fetched = await WeiboImageLoader.shared.loadImage(from: urlString) {
            image = fetched
            loadedUrl = urlString
            return
        }
        if let fallbackUrlString, !fallbackUrlString.isEmpty, fallbackUrlString != urlString,
           let fetched = await WeiboImageLoader.shared.loadImage(from: fallbackUrlString) {
            image = fetched
            loadedUrl = urlString
        }
    }
}

// MARK: - Verified Avatar View (Original Official V-Badge Overlay)

struct WeiboAvatarView: View {
    let urlString: String?
    let size: CGFloat
    var verification: UserVerification? = nil
    var borderWidth: CGFloat = 0
    var borderColor: Color = .clear

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Group {
                if let urlString, !urlString.isEmpty {
                    WeiboRemoteImage(
                        urlString: urlString,
                        contentMode: .fill,
                        placeholderColor: AppPalette.surfaceContainer(colorScheme)
                    )
                } else {
                    Circle()
                        .fill(AppPalette.surfaceContainer(colorScheme))
                        .overlay(
                            Image(systemName: "person.fill")
                                .font(.system(size: size * 0.44))
                                .foregroundStyle(AppPalette.secondaryText(colorScheme))
                        )
                }
            }
            .frame(width: size, height: size)
            .clipShape(Circle())
            .overlay {
                if borderWidth > 0 {
                    Circle().strokeBorder(borderColor, lineWidth: borderWidth)
                }
            }

            if let verification {
                let badgeSize = max(14, size * 0.34)
                Image(verification.assetName)
                    .resizable()
                    .scaledToFit()
                    .frame(width: badgeSize, height: badgeSize)
                    .offset(x: 1, y: 1)
            }
        }
        .frame(width: size, height: size)
    }
}
