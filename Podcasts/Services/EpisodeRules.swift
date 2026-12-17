import Foundation

enum EpisodeRules {
    enum NextChapterAction {
        case seek(ChapterGroup)
        case complete
    }

    static func expired(_ episode: Episode, podcast: Podcast, now: Date, defaultDays: Int = 0) -> Bool {
        let days = podcast.inactiveDays < 0 ? defaultDays : podcast.inactiveDays
        guard episode.placement == .inbox || episode.placement == .queued,
              days > 0 else { return false }
        let origin = episode.lastActivity ?? episode.arrived
        return now.timeIntervalSince(origin) >= Double(days) * 86400
    }

    /// Case- and diacritic-insensitive title matching. Empty filter text never matches.
    static func matchesAutoArchiveFilter(_ title: String, filters: [AutoArchiveFilter]) -> Bool {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]
        return filters.contains { filter in
            let text = filter.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return false }
            return switch filter.match {
            case .beginsWith: title.range(of: text, options: options.union(.anchored)) != nil
            case .endsWith: title.range(of: text, options: options.union([.anchored, .backwards])) != nil
            case .contains: title.range(of: text, options: options) != nil
            case .exact: title.compare(text, options: options) == .orderedSame
            }
        }
    }

    static func excess(_ episodes: [Episode], limit: Int) -> [Episode] {
        guard limit > 0 else { return [] }
        return Array(episodes.filter { $0.placement == .inbox || $0.placement == .queued }
            .sorted {
                let lhsQueued = $0.placement == .queued
                let rhsQueued = $1.placement == .queued
                if lhsQueued != rhsQueued { return lhsQueued }
                if lhsQueued, $0.queueOrder != $1.queueOrder { return $0.queueOrder < $1.queueOrder }
                if $0.published != $1.published { return $0.published > $1.published }
                return $0.identity < $1.identity
            }.dropFirst(limit))
    }

    static func completionBoundary(duration: Double, skipLast: Double) -> Double {
        max(0, duration - max(0, skipLast))
    }

    static func initialPosition(progress: Double, duration: Double?, skipFirst: Double, skipLast: Double) -> Double {
        let position = progress > 0 ? progress : max(0, skipFirst)
        guard let duration, duration.isFinite, duration > 0 else { return position }
        return min(position, completionBoundary(duration: duration, skipLast: skipLast))
    }

    struct ChapterSkip {
        let chapter: Chapter
        /// Start of the next selected chapter, or nil when no selected chapter follows and the episode is complete.
        let target: Double?
    }

    /// Skips from a deselected chapter straight to the start of the next selected (or replayed) chapter,
    /// passing over any further deselected chapters and gaps in one seek.
    static func chapterSkip(at time: Double, chapters: [Chapter], bypassIDs: Set<String>) -> ChapterSkip? {
        guard time.isFinite else { return nil }
        func plays(_ chapter: Chapter) -> Bool { chapter.isIncluded || bypassIDs.contains(chapter.id) }
        func contains(_ chapter: Chapter) -> Bool { chapter.start <= time && time < chapter.end }
        guard !chapters.contains(where: { plays($0) && contains($0) }),
              let chapter = chapters.first(where: { !plays($0) && contains($0) }) else { return nil }
        let next = chapters.filter { plays($0) && $0.start > time }.min { $0.start < $1.start }
        return ChapterSkip(chapter: chapter, target: next?.start)
    }

    /// Chapter start times at which playback must leave a deselected chapter.
    static func skipBoundaries(chapters: [Chapter]) -> [Double] {
        Array(Set(chapters.filter { !$0.isIncluded && $0.end - $0.start > 0.05 }.map(\.start))).sorted()
    }

    static func previousChapter(at time: Double, chapters: [Chapter], recentStart: Double? = nil) -> ChapterGroup? {
        guard time.isFinite else { return nil }
        let included = ChapterGroup.groups(for: chapters).filter(\.isIncluded)
        guard let first = included.first else { return nil }
        let currentID = chapters.first(where: { $0.isIncluded && $0.start <= time && time < $0.end })?.id
        if let currentID, let current = included.firstIndex(where: { $0.memberIDs.contains(currentID) }) {
            let group = included[current]
            if time > group.start && recentStart != group.start { return group }
            return included[max(0, current - 1)]
        }
        return included.last(where: { $0.start <= time }) ?? first
    }

    static func nextChapter(at time: Double, chapters: [Chapter]) -> NextChapterAction? {
        nextChapter(at: time, chapters: chapters, included: ChapterGroup.groups(for: chapters).filter(\.isIncluded))
    }

    static func nextChapter(at time: Double, chapters: [Chapter], included: [ChapterGroup]) -> NextChapterAction? {
        guard time.isFinite, let last = included.last else { return nil }
        if contains(time, group: last, chapters: chapters) { return .complete }
        if let next = included.first(where: { $0.start > time }) { return .seek(next) }
        return nil
    }

    private static func contains(_ time: Double, group: ChapterGroup, chapters: [Chapter]) -> Bool {
        let ids = Set(group.memberIDs)
        return chapters.contains { ids.contains($0.id) && $0.start <= time && time < $0.end }
    }
}
