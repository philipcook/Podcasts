import Foundation

enum EpisodeRules {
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

    static func excludedChapter(at time: Double, chapters: [Chapter], skipAds: Bool, bypassIDs: Set<String>,
                                transcript: [TranscriptSegment] = []) -> Chapter? {
        guard var chapter = chapters.first(where: {
            !bypassIDs.contains($0.id) && time >= $0.start && time < $0.end && !$0.isIncluded &&
            ($0.kind != .advert || skipAds)
        }) else { return nil }
        if chapter.kind == .content {
            guard let speech = transcript.first(where: { time >= $0.start && time < $0.end }) else { return nil }
            chapter.end = min(chapter.end, speech.end)
        }
        return chapter
    }

    static func previousChapter(at time: Double, chapters: [Chapter]) -> ChapterGroup? {
        let ordered = ChapterGroup.groups(for: chapters)
        guard let current = ordered.lastIndex(where: { $0.start <= time }) else { return ordered.first }
        return ordered[max(0, current - 1)]
    }
}
