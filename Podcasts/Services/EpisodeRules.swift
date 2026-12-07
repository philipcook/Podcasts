import Foundation

enum EpisodeRules {
    enum NextChapterAction {
        case seek(ChapterGroup)
        case complete
    }

    static func expired(_ episode: Episode, podcast: Podcast, now: Date) -> Bool {
        guard episode.placement == .inbox || episode.placement == .queued,
              podcast.inactiveDays > 0 else { return false }
        let origin = episode.lastActivity ?? episode.arrived
        return now.timeIntervalSince(origin) >= Double(podcast.inactiveDays) * 86400
    }

    static func excess(_ episodes: [Episode], limit: Int) -> [Episode] {
        guard limit > 0 else { return [] }
        return Array(episodes.filter { $0.placement == .inbox || $0.placement == .queued }
            .sorted {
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

    static func excludedChapter(at time: Double, chapters: [Chapter], bypassIDs: Set<String>,
                                transcript: [TranscriptSegment] = []) -> Chapter? {
        guard var chapter = chapters.first(where: {
            !bypassIDs.contains($0.id) && time >= $0.start && time < $0.end && !$0.isIncluded
        }) else { return nil }
        if chapter.kind == .content {
            guard let speech = transcript.first(where: { time >= $0.start && time < $0.end }) else { return nil }
            chapter.end = min(chapter.end, speech.end)
        }
        return chapter
    }

    static func previousChapter(at time: Double, chapters: [Chapter]) -> ChapterGroup? {
        guard time.isFinite else { return nil }
        let included = ChapterGroup.groups(for: chapters).filter(\.isIncluded)
        guard let first = included.first else { return nil }
        let currentID = chapters.first(where: { $0.isIncluded && $0.start <= time && time < $0.end })?.id
        if let currentID, let current = included.firstIndex(where: { $0.memberIDs.contains(currentID) }) {
            return included[max(0, current - 1)]
        }
        return included.last(where: { $0.start <= time }) ?? first
    }

    static func nextChapter(at time: Double, chapters: [Chapter]) -> NextChapterAction? {
        guard time.isFinite else { return nil }
        let included = ChapterGroup.groups(for: chapters).filter(\.isIncluded)
        guard let last = included.last else { return nil }
        if contains(time, group: last, chapters: chapters) { return .complete }
        if let next = included.first(where: { $0.start > time }) { return .seek(next) }
        return nil
    }

    private static func contains(_ time: Double, group: ChapterGroup, chapters: [Chapter]) -> Bool {
        let ids = Set(group.memberIDs)
        return chapters.contains { ids.contains($0.id) && $0.start <= time && time < $0.end }
    }
}
