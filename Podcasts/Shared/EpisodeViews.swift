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
        case .podcast: return store.podcast(for: episode)?.artworkURL
        case .episode: return episode.episodeArtworkURL ?? store.podcast(for: episode)?.artworkURL
        case .none: return nil
        }
    }

    var body: some View {
        if style != .none {
            PodcastArtwork(url: artworkURL, size: size)
        }
    }
}

struct PodcastArtworkBackground: View {
    let url: String?
    let surface: PodcastBackgroundSurface
    private let episode: Episode?
    private let artworkSize: CGFloat = 320
    @Environment(AppStore.self) private var store
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage private var style: PodcastBackgroundStyle
    @AppStorage private var episodeArtworkStyle: EpisodeArtworkStyle
    @State private var accentColor = Color(uiColor: .systemBlue)
    @State private var gradientColor = Color(uiColor: .systemBlue)
    @State private var washColor = Color(uiColor: .systemBlue)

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
                                        .init(color: .black.opacity(colorScheme == .dark ? 0.22 : 0.14), location: 0),
                                        .init(color: .black.opacity(colorScheme == .dark ? 0.30 : 0.22), location: 0.45),
                                        .init(color: .black.opacity(colorScheme == .dark ? 0.68 : 0.58), location: 1)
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
                                    .init(color: .black.opacity(colorScheme == .dark ? 0.24 : 0.20), location: 0),
                                    .init(color: .black.opacity(colorScheme == .dark ? 0.04 : 0.03), location: 0.48),
                                    .init(color: .black.opacity(colorScheme == .dark ? 0.46 : 0.36), location: 1)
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
                                        .init(color: .black.opacity(colorScheme == .dark ? 0.38 : 0.28), location: 1)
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
        accentColor = Color(uiColor: .systemBlue)
        gradientColor = Color(uiColor: .systemBlue)
        washColor = Color(uiColor: .systemBlue)
        guard let url = effectiveArtworkURL, let source = URL(string: url) else { return }
        let image: UIImage?
        if let refreshed = store.refreshedArtwork[url] {
            image = refreshed
        } else {
            image = await ArtworkCache.shared.image(for: source, pixelSize: 256)
        }
        guard !Task.isCancelled, let image, let color = ArtworkAccent.backgroundColor(from: image) else { return }
        accentColor = Color(uiColor: color)
        gradientColor = Color(uiColor: ArtworkAccent.gradientBackgroundColor(from: image) ?? color)
        washColor = Color(uiColor: ArtworkAccent.relatedBackgroundColor(from: color))
    }

    private struct AccentTaskID: Hashable {
        let style: PodcastBackgroundStyle
        let url: String?
        let artworkID: ObjectIdentifier?
    }
}

enum ArtworkAccent {
    static func color(from image: UIImage) -> UIColor? {
        color(from: image, saturation: 0.78, lightBrightness: 0.62, darkBrightness: 0.82)
    }

    static func backgroundColor(from image: UIImage) -> UIColor? {
        color(from: image, saturation: 0.2, lightBrightness: 0.95, darkBrightness: 0.18)
    }

    static func gradientBackgroundColor(from image: UIImage) -> UIColor? {
        color(from: image, saturation: 0.42, lightBrightness: 0.76, darkBrightness: 0.22)
    }

    static func relatedBackgroundColor(from color: UIColor) -> UIColor {
        UIColor { traits in
            let resolved = color.resolvedColor(with: traits)
            var hue: CGFloat = 0
            var saturation: CGFloat = 0
            var brightness: CGFloat = 0
            var alpha: CGFloat = 0
            guard resolved.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha) else {
                return resolved
            }
            return UIColor(
                hue: (hue + 0.12).truncatingRemainder(dividingBy: 1),
                saturation: saturation,
                brightness: brightness,
                alpha: alpha
            )
        }
    }

    private static func color(
        from image: UIImage,
        saturation outputSaturation: CGFloat,
        lightBrightness: CGFloat,
        darkBrightness: CGFloat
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
        for offset in stride(from: 0, to: pixels.count, by: 4) {
            let alpha = CGFloat(pixels[offset + 3]) / 255
            guard alpha > 0.5 else { continue }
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
              weights[bucket] > 0 else { return nil }
        let hue = atan2(hueY[bucket], hueX[bucket]) / (2 * .pi)
        let normalizedHue = hue < 0 ? hue + 1 : hue
        return UIColor { traits in
            UIColor(
                hue: normalizedHue,
                saturation: outputSaturation,
                brightness: traits.userInterfaceStyle == .dark ? darkBrightness : lightBrightness,
                alpha: 1
            )
        }
    }
}

struct EpisodeRow: View {
    enum Style { case compact, inbox, queue }
    enum PublishDateStyle { case standard, inbox, queue }

    @Environment(AppStore.self) private var store
    @ScaledMetric(relativeTo: .headline) private var headlineFontSize: CGFloat = 17
    @ScaledMetric(relativeTo: .subheadline) private var subheadlineFontSize: CGFloat = 15
    @ScaledMetric(relativeTo: .caption) private var captionFontSize: CGFloat = 12
    @ScaledMetric(relativeTo: .caption2) private var caption2FontSize: CGFloat = 11
    @AppStorage(EpisodeRowTextSizeSetting.key) private var textScale = EpisodeRowTextSizeSetting.defaultValue
    let episode: Episode
    var artworkSurface: EpisodeArtworkSurface = .library
    var style: Style = .compact
    var showsArtwork = true
    var showsPodcastName = true
    var publishDateStyle: PublishDateStyle = .standard

    var body: some View {
        let podcast = store.podcast(for: episode)
        HStack(spacing: 12) {
            if showsArtwork { EpisodeArtwork(episode: episode, surface: artworkSurface, size: 56) }
            VStack(alignment: .leading, spacing: 4) {
                if style == .compact {
                    Text(episode.title).font(rowFont(headlineFontSize, weight: .semibold)).lineLimit(2, reservesSpace: true).truncationMode(.tail)
                    Text(TimeText.remaining(episode)).font(rowFont(subheadlineFontSize)).foregroundStyle(.secondary).lineLimit(1)
                    Text(podcast?.title ?? "Podcast").font(rowFont(captionFontSize)).foregroundStyle(.secondary).lineLimit(1)
                } else {
                    if showsPodcastName {
                        Text(podcast?.title ?? "Podcast").font(rowFont(subheadlineFontSize)).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Text(episode.title).font(rowFont(headlineFontSize, weight: .bold)).lineLimit(2, reservesSpace: true).truncationMode(.tail)
                    HStack(spacing: 0) {
                        Text(metadata).lineLimit(1)
                        if style == .inbox {
                            Text(" • ").accessibilityHidden(true)
                            Image(systemName: episode.localFilename == nil ? "cloud" : "iphone")
                                .accessibilityLabel(episode.localFilename == nil ? Text("Not downloaded") : Text("Downloaded"))
                        }
                    }
                    .font(rowFont(subheadlineFontSize))
                    .foregroundStyle(.secondary)
                }
                if style == .compact &&
                    (episode.downloadState == "Downloading" || episode.localFilename != nil || episode.placement == .history) {
                    HStack {
                        if episode.downloadState == "Downloading" {
                            ProgressView(value: episode.downloadProgress).accessibilityLabel("Downloading")
                        } else if episode.localFilename != nil {
                            Label("Downloaded", systemImage: "arrow.down.circle.fill").font(rowFont(caption2FontSize)).foregroundStyle(.secondary)
                        }
                        if episode.placement == .history {
                            Text(episode.played ? "Played" : "Archived").font(rowFont(captionFontSize)).foregroundStyle(.secondary)
                        }
                    }
                    .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .contentShape(Rectangle())
    }

    private func rowFont(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .system(size: size * textScale, weight: weight)
    }

    private var metadata: String {
        let published = episode.published == .distantPast
            ? "Publish date unknown"
            : publishedDate
        let duration = TimeText.listDuration(episode)
        if style == .inbox, let size = episode.fileSize, size > 0 {
            return "\(published) • \(duration) • \(FileSizeText.format(size))"
        }
        return "\(published) • \(duration)"
    }

    private var publishedDate: String {
        switch publishDateStyle {
        case .standard:
            episode.published.formatted(date: .abbreviated, time: .omitted)
        case .inbox:
            InboxDateGroup.publishDate(for: episode.published)
        case .queue:
            EpisodePublishDate.recentWeek(for: episode.published)
        }
    }
}

enum InboxDateGroup: String, CaseIterable, Identifiable {
    case today, yesterday, pastWeek, earlier

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .today: "Today"
        case .yesterday: "Yesterday"
        case .pastWeek: "Past Week"
        case .earlier: "Earlier"
        }
    }

    static func group(for date: Date, now: Date = .now, calendar: Calendar = .current) -> Self {
        if calendar.isDate(date, inSameDayAs: now) { return .today }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: now)),
           calendar.isDate(date, inSameDayAs: yesterday) {
            return .yesterday
        }
        if let oneWeekAgo = calendar.date(byAdding: .day, value: -7, to: calendar.startOfDay(for: now)),
           calendar.startOfDay(for: date) > oneWeekAgo {
            return .pastWeek
        }
        return .earlier
    }

    static func publishDate(for date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        switch group(for: date, now: now, calendar: calendar) {
        case .today, .yesterday, .pastWeek: EpisodePublishDate.relative(for: date, now: now, calendar: calendar)
        case .earlier: EpisodePublishDate.absolute(for: date)
        }
    }
}

enum EpisodePublishDate {
    static func recentWeek(for date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        guard let oneWeekAgo = calendar.date(byAdding: .day, value: -7, to: calendar.startOfDay(for: now)),
              calendar.startOfDay(for: date) > oneWeekAgo else {
            return absolute(for: date)
        }
        return relative(for: date, now: now, calendar: calendar)
    }

    static func relative(for date: Date, now: Date, calendar: Calendar) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return String(localized: "Today") }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: now)),
           calendar.isDate(date, inSameDayAs: yesterday) {
            return String(localized: "Yesterday")
        }
        return date.formatted(.dateTime.weekday(.wide).locale(calendar.locale ?? .current))
    }

    static func absolute(for date: Date) -> String {
        date.formatted(date: .abbreviated, time: .omitted)
    }
}

enum InboxDateGroupingSetting {
    static let key = "inbox.groupByDate"
}

enum SomedayPodcastGroupingSetting {
    static let key = "someday.groupByPodcast"
}

struct PodcastEpisodeGroup: Identifiable {
    let id: UUID
    let title: String
    let episodes: [Episode]

    static func groups(episodes: [Episode], podcasts: [Podcast]) -> [PodcastEpisodeGroup] {
        let podcastsByID = Dictionary(uniqueKeysWithValues: podcasts.map { ($0.id, $0) })
        return Dictionary(grouping: episodes, by: \.podcastID)
            .map { entry in
                PodcastEpisodeGroup(
                    id: entry.key,
                    title: podcastsByID[entry.key]?.title ?? String(localized: "Unknown Podcast"),
                    episodes: entry.value
                )
            }
            .sorted {
                let comparison = $0.title.localizedStandardCompare($1.title)
                return comparison == .orderedSame ? $0.id.uuidString < $1.id.uuidString
                    : comparison == .orderedAscending
            }
    }
}

enum EpisodeRowTextSizeSetting {
    static let key = "appearance.episodeRowTextSize"
    static let range: ClosedRange<Double> = 0.75...1.5
    static let defaultValue = 1.0
}

enum EpisodeSwipeSection: String, CaseIterable, Identifiable {
    case queue, inbox, someday, library
    var id: String { rawValue }
    var title: LocalizedStringKey {
        switch self {
        case .queue: "Queue"
        case .inbox: "Inbox"
        case .someday: "Someday"
        case .library: "Library"
        }
    }

    var actions: [EpisodeAction] {
        EpisodeAction.allCases.filter { action in
            switch action {
            case .goToPodcast: self != .library
            case .download: self == .inbox || self == .library
            case .moveToInbox: self != .inbox
            default: true
            }
        }
    }
}

enum EpisodeSwipeGesture: String, CaseIterable, Identifiable {
    case longRight, shortRight, longLeft, shortLeft
    var id: String { rawValue }
    var title: LocalizedStringKey {
        switch self {
        case .longRight: "Long Swipe Right"
        case .shortRight: "Short Swipe Right"
        case .longLeft: "Long Swipe Left"
        case .shortLeft: "Short Swipe Left"
        }
    }
}

enum EpisodeAction: String, CaseIterable, Identifiable {
    case goToPodcast, download, play, playNext, playLast, archive, moveToInbox, moveToSomeday
    case markUnplayed, markPlayed, generateChapters

    var id: String { rawValue }
    var title: LocalizedStringKey {
        switch self {
        case .goToPodcast: "Go to Podcast"
        case .download: "Download"
        case .play: "Play"
        case .playNext: "Play Next"
        case .playLast: "Play Last"
        case .archive: "Archive"
        case .moveToInbox: "Move to Inbox"
        case .moveToSomeday: "Move to Someday"
        case .markUnplayed: "Mark as Unplayed"
        case .markPlayed: "Mark as Played"
        case .generateChapters: "Generate or Regenerate Chapters"
        }
    }

    func title(for episode: Episode) -> LocalizedStringKey {
        if self == .generateChapters {
            return episode.chapters.isEmpty ? "Generate Chapters" : "Regenerate Chapters"
        }
        return title
    }

    var systemImage: String {
        switch self {
        case .goToPodcast: "mic"
        case .download: "arrow.down.circle"
        case .play: "play.fill"
        case .playNext: "text.line.first.and.arrowtriangle.forward"
        case .playLast: "text.line.last.and.arrowtriangle.forward"
        case .archive: "archivebox"
        case .moveToInbox: "tray"
        case .moveToSomeday: "calendar.badge.clock"
        case .markUnplayed: "circle"
        case .markPlayed: "checkmark.circle"
        case .generateChapters: "sparkles"
        }
    }

    @MainActor func isVisible(for episode: Episode, inbox: Bool, canGoToPodcast: Bool) -> Bool {
        switch self {
        case .goToPodcast: canGoToPodcast
        case .download: inbox
        case .moveToInbox: !inbox
        case .markUnplayed: episode.played
        case .markPlayed: !episode.played
        default: true
        }
    }

    @MainActor func isEnabled(for episode: Episode) -> Bool {
        switch self {
        case .download: episode.localFilename == nil && episode.downloadState != "Downloading"
        case .playNext, .playLast: episode.placement != .current
        case .moveToSomeday: episode.placement != .someday
        case .generateChapters: !episode.pendingGeneration
        default: true
        }
    }

    @MainActor func perform(_ episode: Episode, store: AppStore, inbox: Bool,
                            onGoToPodcast: ((Podcast) -> Void)?) {
        let podcast = store.podcast(for: episode)
        guard isVisible(for: episode, inbox: inbox, canGoToPodcast: onGoToPodcast != nil && podcast != nil),
              isEnabled(for: episode) else { return }
        // Chapter generation coordinates its own saves with analysis, so it keeps saving immediately.
        guard self != .generateChapters else {
            store.generate(episode)
            return
        }
        store.performInteraction {
            switch self {
            case .goToPodcast:
                if let podcast { onGoToPodcast?(podcast) }
            case .download: store.download(episode)
            case .play: store.play(episode)
            case .playNext: store.enqueue(episode, first: true)
            case .playLast: store.enqueue(episode, first: false)
            case .archive: store.archive(episode)
            case .moveToInbox: store.moveToInbox(episode)
            case .moveToSomeday: store.moveToSomeday(episode)
            case .markUnplayed: store.markUnplayed(episode)
            case .markPlayed: store.archive(episode, played: true)
            case .generateChapters: break
            }
        }
    }
}

struct EpisodeActions: View {
    @Environment(AppStore.self) private var store
    let episode: Episode
    var inbox: Bool = false
    var onGoToPodcast: ((Podcast) -> Void)?

    var body: some View {
        ForEach(EpisodeAction.allCases) { action in
            if action.isVisible(for: episode, inbox: inbox,
                                canGoToPodcast: onGoToPodcast != nil && store.podcast(for: episode) != nil) {
                Button {
                    action.perform(episode, store: store, inbox: inbox, onGoToPodcast: onGoToPodcast)
                } label: {
                    Label(action.title(for: episode), systemImage: action.systemImage)
                }
                .disabled(!action.isEnabled(for: episode))
            }
        }
    }
}

struct EpisodeSwipePair {
    let long: EpisodeAction?
    let short: EpisodeAction?
    var allowsFullSwipe: Bool { long != nil }
    var buttons: [EpisodeAction] { [long, short].compactMap { $0 } }
}

struct EpisodeSwipeActions: ViewModifier {
    @Environment(AppStore.self) private var store
    let episode: Episode
    let section: EpisodeSwipeSection
    let inbox: Bool
    var onGoToPodcast: ((Podcast) -> Void)?

    private func available(_ gesture: EpisodeSwipeGesture) -> EpisodeAction? {
        guard let action = store.swipeAction(section: section, gesture: gesture),
              action.isVisible(for: episode, inbox: inbox,
                               canGoToPodcast: onGoToPodcast != nil && store.podcast(for: episode) != nil),
              action.isEnabled(for: episode) else { return nil }
        return action
    }

    private func button(_ action: EpisodeAction) -> some View {
        Button {
            action.perform(episode, store: store, inbox: inbox, onGoToPodcast: onGoToPodcast)
        } label: {
            Label(action.title(for: episode), systemImage: action.systemImage)
        }
    }

    func body(content: Content) -> some View {
        let right = EpisodeSwipePair(long: available(.longRight), short: available(.shortRight))
        let left = EpisodeSwipePair(long: available(.longLeft), short: available(.shortLeft))
        content
            .swipeActions(edge: .leading, allowsFullSwipe: right.allowsFullSwipe) {
                ForEach(Array(right.buttons.enumerated()), id: \.offset) { _, action in button(action) }
            }
            .swipeActions(edge: .trailing, allowsFullSwipe: left.allowsFullSwipe) {
                ForEach(Array(left.buttons.enumerated()), id: \.offset) { _, action in button(action) }
            }
    }
}

struct AnalysisStatus: View {
    @Environment(AppStore.self) private var store
    let episode: Episode
    /// Hides the idle "Not generated" state and the initial "Generate Chapters" action.
    var compact = false
    var episodePage = false
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if episode.pendingGeneration { ProgressView(episode.analysisState) }
            else if !(compact && episode.analysisState == "Not generated") &&
                        !(episodePage && episode.analysisState == "Chapters ready") {
                Text(episode.analysisState).font(.subheadline).foregroundStyle(.secondary)
            }
            if let error = episode.analysisError { Text(error).font(.caption).foregroundStyle(.red) }
            if !episode.pendingGeneration {
                let retryDeclined = episode.analysisState == "Partially classified" || episode.analysisState == "No sections classified"
                if retryDeclined || (episodePage && episode.chapters.isEmpty) ||
                    (!episodePage && (!episode.chapters.isEmpty || !compact)) {
                    let title = retryDeclined ? "Retry Unclassified Sections" : (episode.chapters.isEmpty ? "Generate Chapters" : "Regenerate Chapters")
                    Button(title, systemImage: "sparkles") {
                        store.generate(episode)
                    }
                }
            }
            if episode.downloadState == "Waiting for connection" { Text("Download waiting for a connection").font(.caption) }
            if episode.downloadState == "Downloading" || episode.downloadState == "Waiting for connection" {
                Button("Cancel Download", role: .destructive) { store.cancelDownload(episode) }
            }
        }
    }
}

struct ChapterPlaybackState {
    private let position: Double?
    private let currentID: Chapter.ID?

    init(chapters: [ChapterGroup], position: Double?) {
        let position = position.flatMap { $0.isFinite ? $0 : nil }
        self.position = position
        self.currentID = position.flatMap { ChapterGroup.current(in: chapters, at: $0)?.id }
    }

    func isPast(_ chapter: ChapterGroup) -> Bool {
        position.map { chapter.end <= $0 } ?? false
    }

    func isCurrent(_ chapter: ChapterGroup) -> Bool {
        currentID == chapter.id
    }

    func remainingTime(for chapter: ChapterGroup) -> Double {
        guard chapter.start.isFinite, chapter.end.isFinite, chapter.end >= chapter.start else { return 0 }
        guard isCurrent(chapter), let position else { return chapter.end - chapter.start }
        return max(0, chapter.end - position)
    }

    func progress(for chapter: ChapterGroup) -> Double {
        guard let position, chapter.start.isFinite, chapter.end.isFinite,
              chapter.end > chapter.start else { return 0 }
        return min(max((position - chapter.start) / (chapter.end - chapter.start), 0), 1)
    }
}

struct ChapterPlaybackRows: View {
    @Environment(AppStore.self) private var store
    let episode: Episode
    let chapters: [ChapterGroup]
    var replayOnTitleTap = false

    var body: some View {
        let position = store.current?.id == episode.id && store.playback.canUseTimeline(for: episode)
            ? store.playback.position : nil
        let state = ChapterPlaybackState(chapters: chapters, position: position)
        ForEach(chapters) { chapter in
            ChapterSelectionRow(episode: episode, chapter: chapter, replayOnTitleTap: replayOnTitleTap,
                                playbackState: state)
        }
    }
}

struct ChapterSelectionRow: View {
    @Environment(AppStore.self) private var store
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    let episode: Episode
    let chapter: ChapterGroup
    var replayOnTitleTap = false
    var playbackState: ChapterPlaybackState?

    var body: some View {
        let canReplay = replayOnTitleTap && store.playback.canUseTimeline(for: episode)
        let isPastPlayhead = replayOnTitleTap && (playbackState?.isPast(chapter) ?? false)
        let isCurrentChapter = replayOnTitleTap && (playbackState?.isCurrent(chapter) ?? false)
        let progress = playbackState?.progress(for: chapter) ?? 0
        let dimmedOpacity = colorSchemeContrast == .increased ? 0.85 : 0.65

        HStack(spacing: 0) {
            if replayOnTitleTap {
                inclusionButton { selectionIcon }
                    .accessibilityLabel("Include \(chapter.displayTitle)")
                Button { store.playback.seek(to: chapter, in: episode) } label: {
                    chapterLabel
                }
                .buttonStyle(.plain)
                .disabled(!canReplay)
                .accessibilityValue(isCurrentChapter ? "Current chapter" : (isPastPlayhead ? "Before the playhead" : ""))
                .accessibilityHint("Plays this chapter once without changing your selection.")
            } else {
                inclusionButton {
                    HStack(spacing: 0) {
                        selectionIcon
                            .accessibilityHidden(true)
                        chapterLabel
                    }
                    .contentShape(Capsule())
                }
            }
        }
        .font(.subheadline)
        .background {
            if progress > 0 {
                GeometryReader { geometry in
                    Rectangle()
                        .fill(store.backgroundAccentColor)
                        .frame(width: geometry.size.width * progress)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .clipShape(Capsule())
                .accessibilityHidden(true)
                .allowsHitTesting(false)
            }
        }
        .background(.quaternary, in: Capsule())
        .overlay {
            if isCurrentChapter {
                Capsule().strokeBorder(store.accentColor, lineWidth: 1)
                    .allowsHitTesting(false)
            }
        }
        .opacity(isPastPlayhead ? dimmedOpacity : 1)
    }

    private var selectionIcon: some View {
        Image(systemName: chapter.isIncluded ? "checkmark.circle.fill" : "circle")
            .foregroundStyle(chapter.isIncluded ? Color.accentColor : Color.secondary)
            .padding(.leading, 12)
            .padding(.trailing, 10)
            .frame(minWidth: 44, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
    }

    private var chapterLabel: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text(chapter.displayTitle)
                if chapter.containsUnclassifiedSpeech {
                    Text("Includes unclassified speech")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 4)
            Text(TimeText.clock(playbackState?.remainingTime(for: chapter) ?? (chapter.end - chapter.start)))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .padding(.trailing, 12)
        .frame(maxWidth: .infinity, minHeight: 44)
        .contentShape(Rectangle())
    }

    private func inclusionButton<Label: View>(@ViewBuilder label: () -> Label) -> some View {
        Button {
            store.setChapterIncluded(!chapter.isIncluded, group: chapter, in: episode)
        } label: { label() }
        .buttonStyle(.plain)
        .disabled(chapter.kind == .content &&
                  (episode.analysisMediaID == nil || episode.savedTranscriptMediaID != episode.analysisMediaID ||
                   episode.savedTranscript.isEmpty))
        .accessibilityValue(chapter.isIncluded ? "Included" : "Excluded")
        .accessibilityHint("Double-tap to change whether this chapter plays.")
    }
}

struct EpisodeDetail: View {
    @Environment(AppStore.self) private var store
    let episode: Episode
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack {
                    Spacer()
                    PodcastArtwork(url: store.podcast(for: episode)?.artworkURL, size: 240)
                    Spacer()
                }
                Text(store.podcast(for: episode)?.title ?? "").font(.headline).foregroundStyle(.tint)
                Text(episode.title).font(.title2.bold())
                HStack {
                    Text(episode.published == .distantPast ? "Publish date unknown" : episode.published.formatted(date: .abbreviated, time: .omitted))
                    Text(episode.duration.map(TimeText.clock) ?? "Duration unknown")
                }.font(.subheadline).foregroundStyle(.secondary)
                HStack {
                    Button("Play", systemImage: "play.fill") { store.play(episode) }.buttonStyle(.borderedProminent)
                    Menu { EpisodeActions(episode: episode, inbox: episode.placement == .inbox) }
                        label: { Image(systemName: "ellipsis.circle").font(.title) }
                        .accessibilityLabel("Episode actions")
                }
                if !episode.chapters.isEmpty {
                    let chapters = ChapterGroup.groups(for: episode.chapters)
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text("Chapters").font(.headline)
                            Spacer()
                            NavigationLink("Manage") {
                                ChaptersView(episode: episode)
                            }.font(.subheadline)
                        }
                        ChapterPlaybackRows(episode: episode, chapters: chapters)
                        if episode.analysisMediaID == nil || episode.savedTranscriptMediaID != episode.analysisMediaID ||
                            episode.savedTranscript.isEmpty {
                            Text("A matching transcript is required to exclude editorial chapters.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                Divider()
                Text("Show Notes").font(.headline)
                ShowNotes(html: episode.notes)
            }.padding()
        }
        .background {
            PodcastArtworkBackground(url: store.podcast(for: episode)?.artworkURL, surface: .episode)
        }
        .navigationTitle("Episode")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct ShowNotes: UIViewRepresentable {
    let html: String
    @State private var height: CGFloat = 1

    func makeCoordinator() -> Coordinator { Coordinator(height: $height) }
    func makeUIView(context: Context) -> ContentWebView {
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.websiteDataStore = .nonPersistent()
        let view = ContentWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.scrollView.isScrollEnabled = false
        view.isOpaque = false
        view.backgroundColor = .clear
        view.scrollView.backgroundColor = .clear
        view.onWidthChange = { [weak coordinator = context.coordinator, weak view] in
            guard let view else { return }
            coordinator?.measure(view)
        }
        context.coordinator.observeContentSize(of: view)
        return view
    }
    func updateUIView(_ view: ContentWebView, context: Context) {
        guard context.coordinator.lastHTML != html else { return }
        context.coordinator.lastHTML = html
        context.coordinator.contentVersion += 1
        view.loadHTMLString("""
        <!doctype html><html><head><meta name="viewport" content="width=device-width,initial-scale=1">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'">
        <style>:root{color-scheme:light dark}body{display:flow-root;font:-apple-system-body;margin:0;overflow-wrap:anywhere}a{color:#3983df}</style>
        </head><body>\(html)</body></html>
        """, baseURL: nil)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: ContentWebView, context: Context) -> CGSize? {
        guard let width = proposal.width else { return nil }
        return CGSize(width: width, height: height)
    }

    final class ContentWebView: WKWebView {
        var onWidthChange: (() -> Void)?
        private var lastWidth: CGFloat = 0

        override func layoutSubviews() {
            super.layoutSubviews()
            guard bounds.width > 0, bounds.width != lastWidth else { return }
            lastWidth = bounds.width
            onWidthChange?()
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var lastHTML: String?
        var contentVersion = 0
        private var height: Binding<CGFloat>
        private var contentSizeObservation: NSKeyValueObservation?

        init(height: Binding<CGFloat>) {
            self.height = height
        }

        func observeContentSize(of webView: WKWebView) {
            contentSizeObservation = webView.scrollView.observe(\.contentSize, options: [.new]) { [weak self, weak webView] _, _ in
                guard let webView else { return }
                self?.measure(webView)
            }
        }

        func measure(_ webView: WKWebView) {
            guard !webView.isLoading, webView.bounds.width > 0 else { return }
            let version = contentVersion
            let width = webView.bounds.width
            webView.evaluateJavaScript("document.body ? document.body.scrollHeight : 0") { [weak self, weak webView] result, error in
                guard let self, let webView, self.contentVersion == version, webView.bounds.width == width else { return }
                if let error {
                    AppLog.ui.error("Show notes measurement failed: \((error as NSError).code, privacy: .public)")
                } else if let value = result as? NSNumber {
                    let measuredHeight = max(1, CGFloat(truncating: value).rounded(.up))
                    if self.height.wrappedValue != measuredHeight {
                        self.height.wrappedValue = measuredHeight
                    }
                }
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            measure(webView)
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if navigationAction.navigationType == .linkActivated {
                if let url = navigationAction.request.url, url.scheme == "https" { UIApplication.shared.open(url) }
                decisionHandler(.cancel)
            } else {
                decisionHandler(navigationAction.request.url?.scheme == "about" ? .allow : .cancel)
            }
        }
    }
}
