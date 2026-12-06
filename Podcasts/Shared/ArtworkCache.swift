import Foundation
import ImageIO
import UIKit

/// Loads podcast artwork once, downsamples it off the main actor to the displayed pixel size, and keeps
/// the decoded thumbnails in memory so scrolling grids and lists never decode full-size artwork.
@MainActor final class ArtworkCache {
    static let shared = ArtworkCache()

    private let images = NSCache<NSString, UIImage>()
    private var loads: [String: Task<UIImage?, Never>] = [:]
    private let session: URLSession

    private init() {
        images.totalCostLimit = 96 * 1024 * 1024
        let configuration = URLSessionConfiguration.default
        configuration.urlCache = .shared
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
        if let load = loads[key] { return await load.value }
        guard FeedService.isSupportedURL(url) else { return nil }
        let session = session
        let load = Task<UIImage?, Never>.detached(priority: .utility) {
            guard let data = try? await Self.fetch(url, session: session) else { return nil }
            return Self.downsample(data, pixelSize: pixelSize)
        }
        loads[key] = load
        let image = await load.value
        loads[key] = nil
        if let image {
            let cost = Int(image.size.width * image.scale * image.size.height * image.scale * 4)
            images.setObject(image, forKey: key as NSString, cost: cost)
        }
        return image
    }

    private nonisolated static func fetch(_ url: URL, session: URLSession) async throws -> Data {
        var request = URLRequest(url: url)
        request.setValue("image/*", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let finalURL = http.url, FeedService.isSupportedURL(finalURL),
              data.count <= maximumBytes else {
            throw URLError(.badServerResponse)
        }
        return data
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
