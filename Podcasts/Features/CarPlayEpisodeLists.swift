import CarPlay
import Observation
import OSLog
import UIKit

struct CarPlayEpisodeLists: Equatable {
    struct Row: Equatable {
        let id: UUID
        var title: String
        let show: String
        let playing: Bool
        let downloadStatus: String?
        let artworkURL: String?
        let refreshedArtworkID: ObjectIdentifier?
    }

    struct Section: Equatable {
        let title: String?
        let subtitle: String?
        let rows: [Row]
    }

    let queue: [Section]
    let inbox: [Section]
    let someday: [Section]
    let upNext: [Section]
    private let queuedDuration: Double?
    private let queueSubtitleIndex: Int?

    @MainActor init(store: AppStore, playing: Bool, itemLimit: Int, sectionLimit: Int,
                    groupInboxByDate: Bool = true, groupSomedayByPodcast: Bool = false) {
        func row(for episode: Episode, playing: Bool = false, includeDownloadStatus: Bool = false) -> Row {
            let podcast = store.podcast(for: episode)
            let artworkURL = podcast?.displayArtworkURL
            let refreshed = artworkURL.flatMap { store.refreshedArtwork[$0] }
            return Row(id: episode.id, title: episode.title,
                       show: podcast?.displayTitle ?? Branding.name,
                       playing: playing, downloadStatus: includeDownloadStatus ? Self.downloadStatus(for: episode) : nil,
                       artworkURL: artworkURL, refreshedArtworkID: refreshed.map(ObjectIdentifier.init))
        }
        func section(for episodes: [Episode], title: String? = nil, subtitle: String? = nil,
                     limit: Int, includeDownloadStatus: Bool = false) -> [Section] {
            let rows = episodes.prefix(limit).map { row(for: $0, includeDownloadStatus: includeDownloadStatus) }
            return rows.isEmpty ? [] : [Section(title: title, subtitle: subtitle, rows: rows)]
        }

        guard itemLimit > 0, sectionLimit > 0 else {
            (queue, inbox, someday, upNext) = ([], [], [], [])
            (queuedDuration, queueSubtitleIndex) = (nil, nil)
            return
        }
        let queued = store.queue
        queuedDuration = queued.reduce(Optional(0.0)) { total, episode in
            guard let total, let duration = episode.duration, duration.isFinite, duration > 0 else { return nil }
            return total + duration
        }
        let current = store.current.map {
            [Section(title: "Now Playing", subtitle: nil,
                     rows: [row(for: $0, playing: playing)])]
        } ?? []
        let remainingItems = itemLimit - current.count
        queue = current + (sectionLimit > current.count
            ? section(for: queued, title: "Up Next", limit: remainingItems) : [])
        let subtitleIndex = queued.isEmpty ? 0 : current.count
        queueSubtitleIndex = queue.indices.contains(subtitleIndex) ? subtitleIndex : nil

        if groupInboxByDate {
            let now = Date.now
            let episodes = Dictionary(grouping: store.inbox) { InboxDateGroup.group(for: $0.published, now: now) }
            var remaining = itemLimit
            var grouped: [Section] = []
            for group in InboxDateGroup.allCases where remaining > 0 && grouped.count < sectionLimit {
                let rows = (episodes[group] ?? []).prefix(remaining).map { row(for: $0, includeDownloadStatus: true) }
                guard !rows.isEmpty else { continue }
                grouped.append(Section(title: Self.title(for: group), subtitle: nil, rows: rows))
                remaining -= rows.count
            }
            inbox = grouped
        } else {
            inbox = section(for: store.inbox, limit: itemLimit, includeDownloadStatus: true)
        }
        if groupSomedayByPodcast {
            var remaining = itemLimit
            var grouped: [Section] = []
            for group in PodcastEpisodeGroup.groups(episodes: store.someday, podcasts: store.podcasts)
                where remaining > 0 && grouped.count < sectionLimit {
                let rows = group.episodes.prefix(remaining).map { row(for: $0) }
                guard !rows.isEmpty else { continue }
                grouped.append(Section(title: group.title, subtitle: nil, rows: rows))
                remaining -= rows.count
            }
            someday = grouped
        } else {
            someday = section(for: store.someday, limit: itemLimit)
        }
        upNext = section(for: queued, limit: itemLimit)
    }

    @MainActor func queueWithPlaybackState(store: AppStore) -> [Section] {
        let current = store.current
        let progress = current.flatMap { store.playback.progress(for: $0) ?? $0.playbackProgress }
        let currentTitle = current.map { store.playback.displayTitle(for: $0) }
        var sections = queue
        if let current, let currentTitle, let section = sections.first,
           var row = section.rows.first, row.id == current.id, row.title != currentTitle {
            row.title = currentTitle
            sections[0] = Section(title: section.title, subtitle: section.subtitle, rows: [row])
        }
        guard let queueSubtitleIndex, var seconds = queuedDuration else { return sections }
        if current != nil {
            guard let progress else { return sections }
            seconds += progress.remaining
        }
        let section = sections[queueSubtitleIndex]
        sections[queueSubtitleIndex] = Section(title: section.title, subtitle: TimeText.queueRemaining(seconds),
                                               rows: section.rows)
        return sections
    }

    private static func title(for group: InboxDateGroup) -> String {
        switch group {
        case .today: String(localized: "Today")
        case .yesterday: String(localized: "Yesterday")
        case .pastWeek: String(localized: "Past Week")
        case .earlier: String(localized: "Earlier")
        }
    }

    private static func downloadStatus(for episode: Episode) -> String {
        if episode.localFilename != nil { return String(localized: "Downloaded") }
        switch episode.downloadState {
        case "Downloading":
            let progress = episode.downloadProgress.isFinite ? min(max(episode.downloadProgress, 0), 1) : 0
            return String(localized: "Downloading \(Int((progress * 100).rounded()))%")
        case "Waiting for Wi-Fi": return String(localized: "Waiting for Wi-Fi")
        case "Waiting for connection": return String(localized: "Waiting for connection")
        case "Download failed": return String(localized: "Download failed")
        case "Download missing": return String(localized: "Download missing")
        default: return String(localized: "Not downloaded")
        }
    }
}
