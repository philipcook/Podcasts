import Foundation
import FoundationModels
import SwiftData

enum Placement: String, Codable {
    case history, inbox, queued, current
}

enum Inactivity: Int, CaseIterable, Identifiable {
    case never = 0, oneDay = 1, twoDays = 2, oneWeek = 7
    var id: Int { rawValue }
    var label: String {
        switch self {
        case .never: "Never"
        case .oneDay: "After 1 Day"
        case .twoDays: "After 2 Days"
        case .oneWeek: "After 1 Week"
        }
    }
}

@Model final class Podcast {
    @Attribute(.unique) var id: UUID
    @Attribute(.unique) var feedURL: String
    var catalogID: Int?
    var title: String
    var publisher: String
    var summary: String? = nil
    var artworkURL: String?
    var language: String
    var autoDownload: Bool
    var skipAdsOverride: Bool?
    var skipFirst: Double
    var skipLast: Double
    var inactiveDays: Int
    var episodeLimit: Int
    var lastRefreshed: Date?

    var skipAds: Bool {
        get { skipAdsOverride ?? (UserDefaults.standard.object(forKey: "skipAds") as? Bool ?? true) }
        set { skipAdsOverride = newValue }
    }

    init(feedURL: String, title: String, publisher: String, artworkURL: String? = nil,
         catalogID: Int? = nil, language: String = "en") {
        id = UUID()
        self.feedURL = feedURL
        self.title = title
        self.publisher = publisher
        self.artworkURL = artworkURL
        self.catalogID = catalogID
        self.language = language
        autoDownload = false
        skipFirst = 0
        skipLast = 0
        inactiveDays = 0
        episodeLimit = 0
    }
}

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

struct Chapter: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var title: String
    var start: Double
    var end: Double
    var isAdvertisement: Bool
    // Optional for chapters and analysis checkpoints written before markers existed.
    var marker: ChapterKind? = nil
    var inclusionOverride: Bool? = nil
    /// Apple Intelligence declined this span; it is kept as content and never skipped.
    var unclassified: Bool? = nil

    var kind: ChapterKind { marker ?? (isAdvertisement ? .advert : .content) }
    var displayTitle: String { kind.label ?? title }

    func isIncluded(skipAds: Bool) -> Bool {
        switch kind {
        case .content: true
        case .advert: inclusionOverride ?? !skipAds
        case .intro, .promotion, .outro: inclusionOverride ?? false
        }
    }
}

@Model final class Episode {
    @Attribute(.unique) var id: UUID
    @Attribute(.unique) var identity: String
    var podcastID: UUID
    var title: String
    var enclosureURL: String
    var published: Date
    var duration: Double?
    var fileSize: Int64?
    var notes: String
    var placementRaw: String
    var queueOrder: Int
    var progress: Double
    var played: Bool
    var arrived: Date
    var lastActivity: Date?
    var localFilename: String?
    var downloadState: String
    var downloadProgress: Double
    var downloadToken: String?
    var analysisState: String
    var analysisError: String?
    var pendingGeneration: Bool
    var transcript: [TranscriptSegment]
    var chapters: [Chapter]
    var analysisMediaID: String?
    var analysisPrompt: String?
    var workingMediaID: String?
    var workingPrompt: String?
    var workingTranscript: [TranscriptSegment]
    var workingChapters: [Chapter]
    var completedChunks: Int

    var placement: Placement {
        get { Placement(rawValue: placementRaw) ?? .history }
        set { placementRaw = newValue.rawValue }
    }

    var playbackProgress: EpisodePlaybackProgress? {
        EpisodePlaybackProgress(elapsed: progress, duration: duration)
    }

    init(podcastID: UUID, identity: String, title: String, enclosureURL: String,
         published: Date, duration: Double? = nil, notes: String = "", now: Date = .now) {
        id = UUID()
        self.podcastID = podcastID
        self.identity = identity
        self.title = title
        self.enclosureURL = enclosureURL
        self.published = published
        self.duration = duration
        self.notes = notes
        placementRaw = Placement.history.rawValue
        queueOrder = 0
        progress = 0
        played = false
        arrived = now
        downloadState = "Not downloaded"
        downloadProgress = 0
        analysisState = "Not generated"
        pendingGeneration = false
        transcript = []
        chapters = []
        workingTranscript = []
        workingChapters = []
        completedChunks = 0
    }
}

struct EpisodePlaybackProgress {
    let elapsed: Double
    let duration: Double

    init?(elapsed: Double, duration: Double?) {
        guard let duration, duration.isFinite, duration > 0 else { return nil }
        self.duration = duration
        self.elapsed = elapsed.isFinite ? min(max(0, elapsed), duration) : 0
    }

    var fraction: Double { elapsed / duration }
    var remaining: Double { duration - elapsed }
}

enum LibrarySchema: VersionedSchema {
    static var versionIdentifier = Schema.Version(1, 0, 0)
    static var models: [any PersistentModel.Type] { [Podcast.self, Episode.self] }
}

enum LibraryMigration: SchemaMigrationPlan {
    static var schemas: [any VersionedSchema.Type] { [LibrarySchema.self] }
    static var stages: [MigrationStage] { [] }
}

enum AppFailure: LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self { case .message(let text): text }
    }
}

enum Branding {
    static var name: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "Podcasts"
    }
}

enum TimeText {
    static func clock(_ seconds: Double) -> String {
        let value = Int(max(0, seconds.isFinite ? seconds : 0))
        return value >= 3600
            ? String(format: "%d:%02d:%02d", value / 3600, value / 60 % 60, value % 60)
            : String(format: "%d:%02d", value / 60, value % 60)
    }

    static func remaining(_ episode: Episode) -> String {
        guard let duration = episode.duration else { return "Duration unknown" }
        return "\(clock(max(0, duration - episode.progress))) remaining"
    }

    static func listDuration(_ episode: Episode) -> String {
        guard let progress = episode.playbackProgress, progress.elapsed > 0 else {
            return roundedDuration(episode.duration)
        }
        return "\(roundedDuration(progress.remaining)) left"
    }

    static func roundedDuration(_ seconds: Double?) -> String {
        guard let seconds, seconds.isFinite, seconds >= 0,
              (seconds / 60).rounded() < Double(Int.max) else {
            return "Duration unknown"
        }
        let minutes = Int((seconds / 60).rounded())
        let hours = minutes / 60
        let remainder = minutes % 60
        return hours > 0 ? (remainder > 0 ? "\(hours)h \(remainder)m" : "\(hours)h") : "\(minutes)m"
    }
}

enum FileSizeText {
    static func format(_ bytes: Int64) -> String {
        if bytes >= 1_000_000 {
            return "\((Double(bytes) / 1_000_000).formatted(.number.precision(.fractionLength(0)))) MB"
        }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
