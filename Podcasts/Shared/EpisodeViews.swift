import SwiftUI
import UIKit
import WebKit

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
            ZStack {
                if style != .compact {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: "Ag").font(rowFont(subheadlineFontSize))
                        Text(verbatim: "Ag").font(rowFont(headlineFontSize, weight: .bold))
                            .lineLimit(2, reservesSpace: true)
                        Text(verbatim: "Ag").font(rowFont(subheadlineFontSize))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .hidden()
                    .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 2) {
                    if style == .compact {
                        Text(episode.title).font(rowFont(headlineFontSize, weight: .semibold)).lineLimit(2, reservesSpace: true).truncationMode(.tail)
                        Text(TimeText.remaining(episode)).font(rowFont(subheadlineFontSize)).foregroundStyle(.secondary).lineLimit(1)
                        Text(podcast?.displayTitle ?? "Podcast").font(rowFont(captionFontSize)).foregroundStyle(.secondary).lineLimit(1)
                    } else {
                        if showsPodcastName {
                            Text(podcast?.displayTitle ?? "Podcast").font(rowFont(subheadlineFontSize)).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Text(episode.title).font(rowFont(headlineFontSize, weight: .bold)).lineLimit(2).truncationMode(.tail)
                        Text(metadata)
                            .font(rowFont(subheadlineFontSize))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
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
        }
        .contentShape(Rectangle())
    }

    private func rowFont(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .system(size: size * textScale, weight: weight)
    }

    private var metadata: String {
        if episode.downloadState == "Downloading" {
            let progress = episode.downloadProgress.isFinite ? min(max(episode.downloadProgress, 0), 1) : 0
            return String(localized: "Downloading... \(Int((progress * 100).rounded()))%")
        }
        let published = episode.published == .distantPast
            ? "Publish date unknown"
            : publishedDate
        let duration = TimeText.listDuration(episode)
        if episode.localFilename == nil, let size = episode.fileSize, size > 0 {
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

extension View {
    func episodeRowInsets() -> some View {
        listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))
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
                    title: podcastsByID[entry.key]?.displayTitle ?? String(localized: "Unknown Podcast"),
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
        case .goToPodcast: "Podcast"
        case .download: "Download"
        case .play: "Play"
        case .playNext: "Play Next"
        case .playLast: "Play Last"
        case .archive: "Archive"
        case .moveToInbox: "Move to Inbox"
        case .moveToSomeday: "Move to Someday"
        case .markUnplayed: "Mark Unplayed"
        case .markPlayed: "Mark Played"
        case .generateChapters: "Generate Chapters"
        }
    }

    func title(for episode: Episode) -> LocalizedStringKey {
        if self == .archive && episode.placement == .history { return "Unarchive" }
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
            case .archive:
                if episode.placement == .history { store.moveToInbox(episode) }
                else { store.archive(episode) }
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
    var excludedActions: Set<EpisodeAction> = []
    var onGoToPodcast: ((Podcast) -> Void)?

    private var contextActions: [EpisodeAction?] {
        if inbox || episode.placement == .inbox {
            return [
                .goToPodcast, nil,
                .download, .play, .playNext, .playLast, nil,
                .moveToSomeday, nil,
                .markPlayed, .archive, nil,
                .generateChapters
            ]
        }
        if episode.placement == .queued || episode.placement == .current {
            return [
                .goToPodcast, nil,
                .play, .playNext, .playLast, nil,
                .moveToInbox, .moveToSomeday, nil,
                .markPlayed, .archive, nil,
                .generateChapters
            ]
        }
        if episode.placement == .someday {
            return [
                .goToPodcast, nil,
                .play, .playNext, .playLast, nil,
                .moveToInbox, nil,
                .markPlayed, .archive, nil,
                .generateChapters
            ]
        }
        if episode.placement == .history {
            return [
                .play, .playNext, .playLast, nil,
                .moveToInbox, .moveToSomeday, nil,
                .markUnplayed, .archive, nil,
                .generateChapters
            ]
        }
        return EpisodeAction.allCases.map(Optional.some)
    }

    private static let playbackRow: [EpisodeAction] = [.play, .playNext, .playLast]

    var body: some View {
        ForEach(Array(contextActions.enumerated()), id: \.offset) { _, action in
            if let action {
                if action == .play {
                    ControlGroup {
                        ForEach(Self.playbackRow) { button(for: $0) }
                    }
                } else if !Self.playbackRow.contains(action) {
                    button(for: action)
                }
            } else {
                Divider()
            }
        }
        Divider()
        Button("Share Episode", systemImage: "square.and.arrow.up") {
            store.sharePodcast(episode)
        }
        .disabled(store.sharingEpisodeID != nil)
    }

    @ViewBuilder private func button(for action: EpisodeAction) -> some View {
        if !excludedActions.contains(action),
           action.isVisible(for: episode, inbox: inbox,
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
