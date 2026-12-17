import SwiftUI
import UIKit
import WebKit

struct PodcastArtwork: View {
    @Environment(AppStore.self) private var store
    @Environment(\.displayScale) private var displayScale
    var url: String?
    var size: CGFloat
    @State private var loaded: UIImage?
    @State private var loadedKey: String?
    @State private var failedKey: String?

    var body: some View {
        let source = url.flatMap(URL.init(string:))
        let pixelSize = ArtworkCache.pixelSize(for: size, scale: displayScale)
        let key = source.map { ArtworkCache.key($0, pixelSize: pixelSize) }
        Group {
            if let url, let image = store.refreshedArtwork[url] {
                Image(uiImage: image).resizable().scaledToFill()
            } else if let image = (loadedKey == key ? loaded : nil)
                        ?? source.flatMap({ ArtworkCache.shared.cachedImage(for: $0, pixelSize: pixelSize) }) {
                Image(uiImage: image).resizable().scaledToFill()
            } else if key != nil && failedKey == key {
                Image(systemName: "photo.badge.exclamationmark").resizable().scaledToFit().padding(size / 4).foregroundStyle(.secondary)
            } else {
                Image(systemName: "mic.fill").resizable().scaledToFit().padding(size / 4).foregroundStyle(.tint)
            }
        }
        .task(id: key) {
            guard let source, let key, loadedKey != key else { return }
            let image = await ArtworkCache.shared.image(for: source, pixelSize: pixelSize)
            guard !Task.isCancelled else { return }
            if let image {
                loaded = image
                loadedKey = key
            } else {
                failedKey = key
            }
        }
        .frame(width: size, height: size)
        .background(.quaternary)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.08))
        .accessibilityHidden(true)
    }
}

struct EpisodeArtwork: View {
    @Environment(AppStore.self) private var store
    @AppStorage private var style: EpisodeArtworkStyle
    let episode: Episode
    let surface: EpisodeArtworkSurface
    let size: CGFloat

    init(episode: Episode, surface: EpisodeArtworkSurface, size: CGFloat) {
        self.episode = episode
        self.surface = surface
        self.size = size
        _style = AppStorage(wrappedValue: .podcast, EpisodeArtworkSetting.key(for: surface))
    }

    private var artworkURL: String? {
        switch style {
        case .podcast: return store.podcast(for: episode)?.displayArtworkURL
        case .episode: return episode.episodeArtworkURL ?? store.podcast(for: episode)?.displayArtworkURL
        case .none: return nil
        }
    }

    var body: some View {
        if style != .none {
            PodcastArtwork(url: artworkURL, size: size)
        }
    }
}

extension View {
    // Artwork backgrounds use white controls. Keep their symbols legible on native menu glass.
    func artworkMenuAppearance(_ background: PodcastBackgroundStyle) -> some View {
        transformEnvironment(\.colorScheme) { scheme in
            if background != .none { scheme = .dark }
        }
    }
}

struct PodcastArtworkBackground: View {
    let url: String?
    let surface: PodcastBackgroundSurface
    private let episode: Episode?
    private let artworkSize: CGFloat = 320
    @Environment(AppStore.self) private var store
    @AppStorage private var style: PodcastBackgroundStyle
    @AppStorage private var episodeArtworkStyle: EpisodeArtworkStyle
    @State private var accentColor = Color(uiColor: ArtworkAccent.fallbackColor)
    @State private var gradientColor = Color(uiColor: ArtworkAccent.fallbackColor)
    @State private var washColor = Color(uiColor: ArtworkAccent.fallbackColor)

    init(url: String?, surface: PodcastBackgroundSurface, episode: Episode? = nil) {
        self.url = url
        self.surface = surface
        self.episode = episode
        _style = AppStorage(
            wrappedValue: .none,
            PodcastArtworkBackgroundSetting.key(for: surface)
        )
        let artworkSurface: EpisodeArtworkSurface = surface == .miniPlayer ? .miniPlayer : .nowPlaying
        _episodeArtworkStyle = AppStorage(
            wrappedValue: .podcast,
            EpisodeArtworkSetting.key(for: artworkSurface)
        )
    }

    private var effectiveArtworkURL: String? {
        guard let episode, surface == .nowPlaying || surface == .miniPlayer else { return url }
        switch episodeArtworkStyle {
        case .podcast: return url
        case .episode: return episode.episodeArtworkURL ?? url
        case .none: return nil
        }
    }

    private var accentTaskID: AccentTaskID {
        AccentTaskID(
            style: style,
            url: effectiveArtworkURL,
            artworkID: effectiveArtworkURL.flatMap { store.refreshedArtwork[$0] }.map(ObjectIdentifier.init)
        )
    }

    var body: some View {
        Group {
            if style == .none {
                EmptyView()
            } else {
                switch style {
                case .none:
                    EmptyView()
                case .artwork:
                    GeometryReader { geometry in
                        let scale = max(geometry.size.width, geometry.size.height) / artworkSize * 1.25
                        PodcastArtwork(url: effectiveArtworkURL, size: artworkSize)
                            .scaleEffect(scale)
                            .frame(width: geometry.size.width, height: geometry.size.height)
                            .blur(radius: 52)
                            .overlay {
                                LinearGradient(
                                    stops: [
                                        .init(color: .black.opacity(0.14), location: 0),
                                        .init(color: .black.opacity(0.18), location: 0.45),
                                        .init(color: .black.opacity(0.48), location: 1)
                                    ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            }
                            .clipped()
                    }
                case .gradient:
                    gradientColor
                        .overlay {
                            LinearGradient(
                                stops: [
                                    .init(color: .black.opacity(0.12), location: 0),
                                    .init(color: .black.opacity(0.02), location: 0.48),
                                    .init(color: .black.opacity(0.34), location: 1)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        }
                        .overlay {
                            GeometryReader { geometry in
                                let size = geometry.size
                                RadialGradient(
                                    stops: [
                                        .init(color: .clear, location: 0.35),
                                        .init(color: .black.opacity(0.24), location: 1)
                                    ],
                                    center: .center,
                                    startRadius: min(size.width, size.height) * 0.16,
                                    endRadius: max(size.width, size.height) * 0.72
                                )
                            }
                        }
                        .task(id: accentTaskID) {
                            await loadAccentColor()
                        }
                case .colourWash:
                    LinearGradient(
                        colors: [accentColor, washColor],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    .task(id: accentTaskID) {
                        await loadAccentColor()
                    }
                }
            }
        }
        .ignoresSafeArea(edges: surface == .miniPlayer ? [] : .all)
        .accessibilityHidden(true)
    }

    private func loadAccentColor() async {
        accentColor = Color(uiColor: ArtworkAccent.fallbackColor)
        gradientColor = Color(uiColor: ArtworkAccent.fallbackColor)
        washColor = Color(uiColor: ArtworkAccent.fallbackColor)
        guard let url = effectiveArtworkURL, let source = URL(string: url) else { return }
        let image: UIImage?
        if let refreshed = store.refreshedArtwork[url] {
            image = refreshed
        } else {
            image = await ArtworkCache.shared.image(for: source, pixelSize: 256)
        }
        guard !Task.isCancelled, let image else { return }
        if let color = ArtworkAccent.gradientBackgroundColor(from: image) {
            gradientColor = Color(uiColor: color)
        }
        guard let color = ArtworkAccent.backgroundColor(from: image) else { return }
        accentColor = Color(uiColor: color)
        washColor = Color(uiColor: ArtworkAccent.relatedBackgroundColor(from: color))
    }

    private struct AccentTaskID: Hashable {
        let style: PodcastBackgroundStyle
        let url: String?
        let artworkID: ObjectIdentifier?
    }
}

enum ArtworkAccent {
    static let fallbackColor = UIColor(red: 110 / 255, green: 119 / 255, blue: 237 / 255, alpha: 1)

    static let neutralProgressColor = UIColor { traits in
        UIColor(white: traits.userInterfaceStyle == .dark ? 0.24 : 0.9, alpha: 1)
    }

    static func color(from image: UIImage) -> UIColor? {
        color(from: image, saturation: 0.78, brightness: 0.82)
    }

    static func backgroundColor(from image: UIImage) -> UIColor? {
        color(from: image, saturation: 0.2, brightness: 0.18)
    }

    static func progressColor(from image: UIImage) -> UIColor? {
        guard let color = color(from: image, saturation: 0.2, brightness: 0.18, neutralFallback: true) else {
            return nil
        }
        var hue: CGFloat = 0
        var saturation: CGFloat = 0
        guard color.getHue(&hue, saturation: &saturation, brightness: nil, alpha: nil) else { return nil }
        guard saturation > 0 else { return neutralProgressColor }
        let progressHue = hue
        let progressSaturation = saturation
        return UIColor { traits in
            UIColor(hue: progressHue, saturation: progressSaturation,
                    brightness: traits.userInterfaceStyle == .dark ? 0.18 : 0.95, alpha: 1)
        }
    }

    static func gradientBackgroundColor(from image: UIImage) -> UIColor? {
        color(from: image, saturation: 0.42, brightness: 0.38, neutralFallback: true)
    }

    static func relatedBackgroundColor(from color: UIColor) -> UIColor {
        var hue: CGFloat = 0
        var saturation: CGFloat = 0
        var brightness: CGFloat = 0
        var alpha: CGFloat = 0
        guard color.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha) else {
            return color
        }
        return UIColor(
            hue: (hue + 0.12).truncatingRemainder(dividingBy: 1),
            saturation: saturation,
            brightness: brightness,
            alpha: alpha
        )
    }

    private static func color(
        from image: UIImage,
        saturation outputSaturation: CGFloat,
        brightness outputBrightness: CGFloat,
        neutralFallback: Bool = false
    ) -> UIColor? {
        guard let source = image.cgImage else { return nil }
        let width = 32
        let height = 32
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let rendered = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard rendered else { return nil }

        var weights = [CGFloat](repeating: 0, count: 24)
        var hueX = [CGFloat](repeating: 0, count: 24)
        var hueY = [CGFloat](repeating: 0, count: 24)
        var hasVisiblePixels = false
        for offset in stride(from: 0, to: pixels.count, by: 4) {
            let alpha = CGFloat(pixels[offset + 3]) / 255
            guard alpha > 0.5 else { continue }
            hasVisiblePixels = true
            let color = UIColor(
                red: CGFloat(pixels[offset]) / 255 / alpha,
                green: CGFloat(pixels[offset + 1]) / 255 / alpha,
                blue: CGFloat(pixels[offset + 2]) / 255 / alpha,
                alpha: 1
            )
            var hue: CGFloat = 0
            var saturation: CGFloat = 0
            var brightness: CGFloat = 0
            color.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: nil)
            guard saturation > 0.25, brightness > 0.18, brightness < 0.92 else { continue }
            let bucket = min(23, Int(hue * 24))
            weights[bucket] += saturation
            hueX[bucket] += cos(hue * 2 * .pi) * saturation
            hueY[bucket] += sin(hue * 2 * .pi) * saturation
        }
        guard let bucket = weights.indices.max(by: { weights[$0] < weights[$1] }),
              weights[bucket] > 0 else {
            return neutralFallback && hasVisiblePixels
                ? UIColor(white: outputBrightness, alpha: 1) : nil
        }
        let hue = atan2(hueY[bucket], hueX[bucket]) / (2 * .pi)
        let normalizedHue = hue < 0 ? hue + 1 : hue
        return UIColor(
            hue: normalizedHue,
            saturation: outputSaturation,
            brightness: outputBrightness,
            alpha: 1
        )
    }
}
