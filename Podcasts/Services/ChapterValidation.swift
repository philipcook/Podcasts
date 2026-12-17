import AVFoundation
import FoundationModels
import Observation
import OSLog
import Speech

enum ChapterValidation {
    @concurrent static func prepare(_ speech: [TranscriptSegment], show: String,
                                    duration: Double) async throws -> (EpisodeBookends, [TranscriptChunk]) {
        try Task.checkCancellation()
        let bookends = EpisodeBookends(speech: speech, show: show, duration: duration)
        let chunks = try chunks(speech)
        try Task.checkCancellation()
        return (bookends, chunks)
    }

    enum InvalidOutput: LocalizedError {
        case noChapters
        case invalidBoundaries
        case incompleteCoverage
        case overlongBreak

        var errorDescription: String? {
            switch self {
            case .noChapters: "The model returned no chapters."
            case .invalidBoundaries: "The model returned invalid or incomplete chapter boundaries. Generate again."
            case .incompleteCoverage: "The model omitted part of the transcript."
            case .overlongBreak: "The model marked an advert or promotion longer than three minutes."
            }
        }
    }

    static func chunks(_ segments: [TranscriptSegment], budget: Int = 2200) throws -> [TranscriptChunk] {
        guard !segments.isEmpty else { throw AppFailure.message("No speech was found in this episode.") }
        var groups: [[TranscriptSegment]] = []
        var current: [TranscriptSegment] = []
        var size = 0
        var ids = Set<Int>()
        var previousStart = 0.0
        for segment in segments {
            guard segment.start.isFinite, segment.end.isFinite, segment.start >= previousStart,
                  segment.end > segment.start, !segment.text.isEmpty, ids.insert(segment.id).inserted else {
                throw AppFailure.message("The transcript contains invalid audio timestamps.")
            }
            previousStart = segment.start
            let cost = segment.text.count + 24
            guard cost <= budget else {
                throw AppFailure.message("A speech segment is too large for analysis. Try transcribing again.")
            }
            if size + cost > budget, !current.isEmpty {
                groups.append(current)
                current = []
                size = 0
            }
            current.append(segment)
            size += cost
        }
        if !current.isEmpty { groups.append(current) }
        return groups.enumerated().map { index, body in
            let before = index > 0 ? Array(groups[index - 1].suffix(2)) : []
            let after = index + 1 < groups.count ? Array(groups[index + 1].prefix(2)) : []
            return TranscriptChunk(body: body, context: before + after)
        }
    }

    static func split(_ chunk: TranscriptChunk) -> (left: TranscriptChunk, right: TranscriptChunk)? {
        guard chunk.body.count > 1 else { return nil }
        let middle = chunk.body.count / 2
        let leftBody = Array(chunk.body.prefix(middle))
        let rightBody = Array(chunk.body.suffix(from: middle))
        return (
            TranscriptChunk(body: leftBody, context: Array(rightBody.prefix(2)),
                            progress: chunk.progress, partition: chunk.partition + "L", bookends: chunk.bookends,
                            logID: chunk.logID),
            TranscriptChunk(body: rightBody, context: Array(leftBody.suffix(2)),
                            progress: chunk.progress, partition: chunk.partition + "R", bookends: chunk.bookends,
                            logID: chunk.logID)
        )
    }

    static func validate(_ generated: [GeneratedSection], body: [TranscriptSegment], duration: Double) throws -> [Chapter] {
        guard !body.isEmpty, !generated.isEmpty else { throw InvalidOutput.noChapters }
        var indices: [Int: Int] = [:]
        for (index, segment) in body.enumerated() {
            guard indices.updateValue(index, forKey: segment.id) == nil else { throw InvalidOutput.invalidBoundaries }
        }
        var next = 0
        var chapters: [Chapter] = []
        for section in generated {
            guard indices[section.firstSegment] == next, let end = indices[section.lastSegment], end >= next else {
                throw InvalidOutput.invalidBoundaries
            }
            let first = body[next]
            let last = body[end]
            let title = section.kind.label ?? section.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard first.start.isFinite, last.end.isFinite, first.start >= 0, first.start < duration, last.end > first.start,
                  last.end <= duration,
                  !title.isEmpty, title.count <= 160 else {
                throw InvalidOutput.invalidBoundaries
            }
            chapters.append(Chapter(id: "\(section.firstSegment)-\(section.lastSegment)",
                                    title: title, start: first.start, end: last.end,
                                    isAdvertisement: section.kind == .advert, marker: section.kind))
            next = end + 1
        }
        guard next == body.count else { throw InvalidOutput.incompleteCoverage }
        return try reconcile(chapters)
    }

    /// A single advert or promotion range longer than this almost certainly includes editorial speech.
    static let maximumBreakDuration: Double = 180

    static func classify(_ markers: [MarkerRanges.Marker], body: [TranscriptSegment], duration: Double,
                         bookends: EpisodeBookends = EpisodeBookends()) throws -> [Chapter] {
        var next = body.startIndex
        var sections: [GeneratedSection] = []
        func append(_ range: Range<Int>, kind: ChapterKind) {
            guard !range.isEmpty else { return }
            sections.append(GeneratedSection(title: "Editorial content", firstSegment: body[range.lowerBound].id,
                                             lastSegment: body[range.upperBound - 1].id, kind: kind))
        }
        for marker in markers {
            guard let first = body[next...].firstIndex(where: { $0.id == marker.first }),
                  let last = body[first...].firstIndex(where: { $0.id == marker.last }) else {
                throw InvalidOutput.invalidBoundaries
            }
            append(next..<first, kind: .content)
            if marker.kind == .intro || marker.kind == .outro {
                let eligibleID = marker.kind == .intro ? bookends.intro : bookends.outro
                if let index = body[first...last].firstIndex(where: { $0.id == eligibleID }) {
                    append(first..<index, kind: .content)
                    append(index..<(index + 1), kind: marker.kind.chapterKind)
                    append((index + 1)..<(last + 1), kind: .content)
                } else {
                    append(first..<(last + 1), kind: .content)
                }
                next = last + 1
                continue
            }
            guard body[last].end - body[first].start <= maximumBreakDuration else {
                throw InvalidOutput.overlongBreak
            }
            var start = first
            for index in (first + 1)..<(last + 1) where body[index].start > body[index - 1].end {
                append(start..<index, kind: marker.kind.chapterKind)
                start = index
            }
            append(start..<(last + 1), kind: marker.kind.chapterKind)
            next = last + 1
        }
        append(next..<body.endIndex, kind: .content)
        return try validate(sections, body: body, duration: duration)
    }

    static func reconcile(_ chapters: [Chapter]) throws -> [Chapter] {
        var result: [Chapter] = []
        for var chapter in chapters.sorted(by: { $0.start < $1.start }) {
            if let last = result.last {
                guard chapter.start >= last.end - 0.05 else {
                    throw AppFailure.message("Generated chapters contain conflicting overlapping intervals.")
                }
                let merge = chapter.start - last.end <= (chapter.kind == .content ? 3 : 0) && chapter.kind == last.kind &&
                    chapter.unclassified != true && last.unclassified != true && chapter.topicError == last.topicError &&
                    (chapter.kind != .content || chapter.title.localizedCaseInsensitiveCompare(last.title) == .orderedSame)
                if merge {
                    if let first = last.id.split(separator: "-").first, let end = chapter.id.split(separator: "-").last,
                       Int(first) != nil, Int(end) != nil {
                        result[result.count - 1].id = "\(first)-\(end)"
                    }
                    result[result.count - 1].end = max(last.end, chapter.end)
                    continue
                }
                if chapter.start < last.end {
                    // Never skip audio that also belongs to an editorial chapter.
                    if chapter.kind == .content, last.kind != .content {
                        guard chapter.start > last.start else { throw InvalidOutput.invalidBoundaries }
                        result[result.count - 1].end = chapter.start
                    } else if chapter.kind != .content, last.kind == .content {
                        guard last.end < chapter.end else { throw InvalidOutput.invalidBoundaries }
                        chapter.start = last.end
                    }
                }
            }
            result.append(chapter)
        }
        return result
    }

    @concurrent static func reconcileForPublication(_ chapters: [Chapter]) async throws -> [Chapter] {
        try Task.checkCancellation()
        let result = try reconcile(chapters)
        try Task.checkCancellation()
        return result
    }

    /// How much earlier than its first recognised word a marker may start.
    static let markerLeadIn: Double = 1

    /// Skipping begins at a marker's first recognised word, so a sting, pause or late word timing before it would
    /// otherwise play. Each Intro, Advert, Promotion or Outro starts up to `markerLeadIn` earlier, but never before the
    /// end of the preceding speech, which keeps the editorial chapter's last word playable. Only markers that still
    /// start at a transcript line move, so applying this again leaves chapters unchanged.
    static func leadingIntoMarkers(_ chapters: [Chapter], transcript: [TranscriptSegment]) -> [Chapter] {
        var chapters = chapters
        for i in chapters.indices.dropFirst()
        where chapters[i].kind != .content && chapters[i].kind != chapters[i - 1].kind {
            let start = chapters[i].start
            guard transcript.contains(where: { abs($0.start - start) <= 0.0005 }) else { continue }
            let speechEnd = transcript.last { $0.start < start - 0.0005 }?.end ?? 0
            let earliest = max(start - markerLeadIn, speechEnd, chapters[i - 1].start + 0.05)
            guard earliest < start else { continue }
            chapters[i].start = earliest
            chapters[i - 1].end = min(chapters[i - 1].end, earliest)
        }
        return chapters
    }
}
