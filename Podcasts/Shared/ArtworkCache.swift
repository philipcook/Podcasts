import Foundation
import ImageIO
import UIKit

/// Loads podcast artwork once, downsamples it off the main actor to the displayed pixel size, and keeps
/// the decoded thumbnails in memory so scrolling grids and lists never decode full-size artwork.
@MainActor final class ArtworkCache {
    static let shared = ArtworkCache()

    private let images = NSCache<NSString, UIImage>()
    private var loads: [String: Task<UIImage?, Never>] = [:]
    private var keysByURL: [URL: Set<String>] = [:]
    private var versions: [URL: Int] = [:]
    private let responses = URLCache(memoryCapacity: 16 * 1024 * 1024, diskCapacity: 200 * 1024 * 1024,
                                     diskPath: "PodcastArtwork")
    private let session: URLSession

    private init() {
        images.totalCostLimit = 96 * 1024 * 1024
        let configuration = URLSessionConfiguration.default
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 30
        session = URLSession(configuration: configuration,
                             delegate: PodcastRedirects(maximumBytes: Self.maximumBytes), delegateQueue: nil)
    }

    nonisolated static let maximumBytes = 20_000_000

    nonisolated static func pixelSize(for points: CGFloat, scale: CGFloat) -> Int {
        let pixels = max(points, 1) * max(scale, 1)
        return max(64, Int((pixels / 64).rounded(.up)) * 64)
    }

    nonisolated static func key(_ url: URL, pixelSize: Int) -> String { "\(pixelSize)|\(url.absoluteString)" }

    func cachedImage(for url: URL, pixelSize: Int) -> UIImage? {
        images.object(forKey: Self.key(url, pixelSize: pixelSize) as NSString)
    }

    func image(for url: URL, pixelSize: Int) async -> UIImage? {
        let key = Self.key(url, pixelSize: pixelSize)
        if let image = images.object(forKey: key as NSString) { return image }
        let version = versions[url, default: 0]
        if let load = loads[key] {
            let image = await load.value
            return versions[url, default: 0] == version ? image : nil
        }
        let localFile = PodcastCover.localFile(for: url)
        guard localFile != nil || FeedService.isSupportedURL(url) else { return nil }
        let session = session
        let request = Self.request(url)
        let cached = localFile == nil ? responses.cachedResponse(for: request) : nil
        let load = Task<UIImage?, Never>.detached(priority: .utility) {
            let data: Data
            if let localFile {
                guard let bytes = try? Data(contentsOf: localFile) else { return nil }
                data = bytes
            } else if let cached {
                data = cached.data
            } else {
                do {
                    let (downloaded, response) = try await Self.fetch(url, session: session)
                    data = downloaded
                    await self.store(downloaded, response: response, for: url, version: version)
                } catch {
                    AppLog.library.error("Artwork load failed: \((error as NSError).code, privacy: .public)")
                    return nil
                }
            }
            return Self.downsample(data, pixelSize: pixelSize)
        }
        loads[key] = load
        let image = await load.value
        guard versions[url, default: 0] == version else { return nil }
        loads[key] = nil
        if let image {
            let cost = Int(image.size.width * image.scale * image.size.height * image.scale * 4)
            images.setObject(image, forKey: key as NSString, cost: cost)
            keysByURL[url, default: []].insert(key)
        }
        return image
    }

    func replace(_ data: Data, for url: URL) {
        versions[url, default: 0] += 1
        for key in keysByURL.removeValue(forKey: url) ?? [] { images.removeObject(forKey: key as NSString) }
        let loadingKeys = loads.keys.filter { $0.hasSuffix("|\(url.absoluteString)") }
        for key in loadingKeys {
            loads.removeValue(forKey: key)?.cancel()
        }
        responses.removeCachedResponse(for: Self.request(url))
        if let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                          headerFields: ["Content-Type": "image/*"]) {
            responses.storeCachedResponse(CachedURLResponse(response: response, data: data), for: Self.request(url))
        }
    }

    private func store(_ data: Data, response: URLResponse, for url: URL, version: Int) {
        guard versions[url, default: 0] == version else { return }
        responses.storeCachedResponse(CachedURLResponse(response: response, data: data), for: Self.request(url))
    }

    private nonisolated static func request(_ url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        request.setValue("image/*", forHTTPHeaderField: "Accept")
        return request
    }

    private nonisolated static func fetch(_ url: URL, session: URLSession) async throws -> (Data, URLResponse) {
        let request = request(url)
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let finalURL = http.url, FeedService.isSupportedURL(finalURL),
              data.count <= maximumBytes else {
            throw URLError(.badServerResponse)
        }
        return (data, response)
    }

    nonisolated static func downsample(_ data: Data, pixelSize: Int) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary)
        else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: pixelSize
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }
}
