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

extension AppStore {
    func artworkURL(for episode: Episode, style: EpisodeArtworkStyle) -> String? {
        switch style {
        case .podcast: return podcast(for: episode)?.displayArtworkURL
        case .episode: return episode.episodeArtworkURL ?? podcast(for: episode)?.displayArtworkURL
        case .none: return nil
        }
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

    var body: some View {
        if style != .none {
            PodcastArtwork(url: store.artworkURL(for: episode, style: style), size: size)
        }
    }
}

extension View {
    // Supply both levels so secondary labels remain legible over the brightest part of the blur.
    func podcastForeground(_ style: PodcastBackgroundStyle) -> some View {
        foregroundStyle(
            style == .none ? Color(uiColor: .label) : .white,
            style == .none ? Color(uiColor: .secondaryLabel) : .white.opacity(style == .artwork ? 0.86 : 0.72)
        )
    }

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
    @Environment(AppStore.self) private var store
    @Environment(\.colorSchemeContrast) private var contrast
    @AppStorage private var style: PodcastBackgroundStyle
    @AppStorage private var episodeArtworkStyle: EpisodeArtworkStyle
    @State private var backdrop: UIImage?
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

    private var backgroundTaskID: BackgroundTaskID {
        BackgroundTaskID(
            style: style,
            url: effectiveArtworkURL,
            artworkID: effectiveArtworkURL.flatMap { store.refreshedArtwork[$0] }.map(ObjectIdentifier.init)
        )
    }

    var body: some View {
        Group {
            switch style {
            case .none:
                EmptyView()
            case .artwork:
                Color(white: 0.16)
                    .overlay {
                        if let backdrop {
                            Image(uiImage: backdrop)
                                .resizable()
                                .scaledToFill()
                                .scaleEffect(1.25)
                                .blur(radius: 52, opaque: true)
                        }
                    }
                    .clipped()
                    .overlay {
                        // The image is already brightness-limited. Shade the tabs and controls a little more.
                        LinearGradient(
                            colors: [.black.opacity(0.06), .clear, .black.opacity(0.16)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    }
                    .overlay(Color.black.opacity(contrast == .increased ? 0.24 : 0))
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
            case .colourWash:
                LinearGradient(
                    colors: [accentColor, washColor],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            }
        }
        .task(id: style == .none ? nil : backgroundTaskID) {
            guard style != .none else { return }
            await loadBackground()
        }
        .ignoresSafeArea(edges: surface == .miniPlayer ? [] : .all)
        .accessibilityHidden(true)
    }

    private func loadBackground() async {
        backdrop = nil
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
        if style == .artwork {
            let processed = await ArtworkBackdrop.prepare(image)
            guard !Task.isCancelled else { return }
            backdrop = processed
            return
        }
        if let color = ArtworkAccent.gradientBackgroundColor(from: image) {
            gradientColor = Color(uiColor: color)
        }
        guard let color = ArtworkAccent.backgroundColor(from: image) else { return }
        accentColor = Color(uiColor: color)
        washColor = Color(uiColor: ArtworkAccent.relatedBackgroundColor(from: color))
    }

    private struct BackgroundTaskID: Hashable {
        let style: PodcastBackgroundStyle
        let url: String?
        let artworkID: ObjectIdentifier?
    }
}

enum ArtworkBackdrop {
    // Limit each pixel independently so a bright patch on a dark cover can't wash out a control.
    // The same multiplier on all channels preserves hue. White becomes 1 / sqrt(8) (~35%),
    // while dark colours change very little. Only the small copy behind the blur is modified.
    @concurrent nonisolated static func prepare(_ image: UIImage) async -> UIImage? {
        guard let source = image.cgImage, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let side = 128
        guard let context = CGContext(
            data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
            space: space, bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.noneSkipLast.rawValue
        ), let data = context.data else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: side, height: side)
        context.setFillColor(gray: 0.16, alpha: 1)
        context.fill(bounds)
        let scale = CGFloat(side) / CGFloat(min(source.width, source.height))
        let width = CGFloat(source.width) * scale
        let height = CGFloat(source.height) * scale
        context.draw(source, in: CGRect(x: bounds.midX - width / 2, y: bounds.midY - height / 2,
                                        width: width, height: height))

        let pixels = data.assumingMemoryBound(to: UInt8.self)
        for i in stride(from: 0, to: side * side * 4, by: 4) {
            let r = Double(pixels[i]) / 255
            let g = Double(pixels[i + 1]) / 255
            let b = Double(pixels[i + 2]) / 255
            let brightness = 0.2126 * r * r + 0.7152 * g * g + 0.0722 * b * b
            let gain = 1 / sqrt(1 + 7 * brightness)
            for channel in i..<(i + 3) {
                pixels[channel] = UInt8((Double(pixels[channel]) * gain).rounded())
            }
        }
        guard let result = context.makeImage() else { return nil }
        return UIImage(cgImage: result)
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
