import Foundation
import FoundationModels
import OSLog
import SwiftData

struct TranscriptSegment: Codable, Equatable, Identifiable, Sendable {
    var id: Int
    var start: Double
    var end: Double
    var text: String
}

@Generable
enum ChapterKind: String, Codable, Sendable {
    case content, intro, advert, promotion, outro

    var label: String? {
        switch self {
        case .content: nil
        case .intro: "Intro"
        case .advert: "Advert"
        case .promotion: "Promotion"
        case .outro: "Outro"
        }
    }
}

enum UnclassifiedReason: String, Codable, Sendable { case refusal, invalidBoundaries }

struct Chapter: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var title: String
    var start: Double
    var end: Double
    var isAdvertisement: Bool
    // Optional for chapters and analysis checkpoints written before markers existed.
    var marker: ChapterKind? = nil
    var inclusionOverride: Bool? = nil
    /// Unclassified speech is playable. Older checkpoints contain only the flag for a refusal.
    var unclassified: Bool? = nil
    var unclassifiedReason: UnclassifiedReason? = nil
    var topicError: String? = nil
    /// Chapters imported from the Shortcut keep their own titles instead of numbered segments.
    var imported: Bool? = nil

    var kind: ChapterKind { marker ?? (isAdvertisement ? .advert : .content) }
    var displayTitle: String {
        guard let label = kind.label else {
            return title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? String(localized: "Editorial content") : title
        }
        return imported == true && !title.isEmpty ? "\(label): \(title)" : label
    }

    var isIncluded: Bool { inclusionOverride ?? (kind == .content) }
}

// Navigation groups can span pauses. Only the original speech intervals are used for skipping.
struct ChapterGroup: Identifiable {
    let id: Chapter.ID
    var memberIDs: [Chapter.ID]
    let kind: ChapterKind
    let displayTitle: String
    let start: Double
    var end: Double
    let isIncluded: Bool
    var containsUnclassifiedSpeech: Bool

    static func current(in chapters: [ChapterGroup], at position: Double) -> ChapterGroup? {
        guard position.isFinite else { return nil }
        return chapters.last { $0.start <= position && position < $0.end }
    }

    static func groups(for chapters: [Chapter]) -> [ChapterGroup] {
        var result: [ChapterGroup] = []
        var number = 0
        for chapter in chapters {
            if chapter.imported != true, let i = result.indices.last, result[i].kind == chapter.kind,
               result[i].isIncluded == chapter.isIncluded,
               result[i].containsUnclassifiedSpeech == (chapter.unclassified == true),
               chapter.kind == .content || chapter.start - result[i].end <= 3 {
                result[i].memberIDs.append(chapter.id)
                result[i].end = max(result[i].end, chapter.end)
                if chapter.unclassified == true { result[i].containsUnclassifiedSpeech = true }
            } else {
                if chapter.kind == .content && chapter.imported != true { number += 1 }
                result.append(ChapterGroup(id: chapter.id, memberIDs: [chapter.id], kind: chapter.kind,
                                           displayTitle: chapter.imported == true ? chapter.displayTitle
                                               : chapter.kind.label ?? "Segment \(number)",
                                           start: chapter.start, end: chapter.end, isIncluded: chapter.isIncluded,
                                           containsUnclassifiedSpeech: chapter.unclassified == true))
            }
        }
        return result
    }
}
