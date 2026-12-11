import Foundation
import FoundationModels
import OSLog
import SwiftData

enum HeadphoneControls: String, CaseIterable, Identifiable {
    case skipBackAndForward = "Skip Back & Forward"
    case previousAndNextChapter = "Previous & Next Chapter"

    static let settingKey = "playback.headphoneControls"
    static var current: Self {
        UserDefaults.standard.string(forKey: settingKey).flatMap(Self.init(rawValue:)) ?? .previousAndNextChapter
    }

    var id: String { rawValue }
}

enum PodcastBackgroundStyle: String, CaseIterable, Identifiable {
    case none, artwork, gradient, colourWash

    var id: String { rawValue }
}

enum PodcastBackgroundSurface: String, CaseIterable, Identifiable {
    case nowPlaying, episode, podcast, miniPlayer

    var id: String { rawValue }
}

enum EpisodeArtworkStyle: String, CaseIterable, Identifiable {
    case podcast, episode, none

    var id: String { rawValue }

    static func options(for surface: EpisodeArtworkSurface) -> [Self] {
        surface == .nowPlaying || surface == .miniPlayer ? [.podcast, .episode] : allCases
    }
}

enum EpisodeArtworkSurface: String, CaseIterable, Identifiable {
    case nowPlaying, miniPlayer, queue, inbox, someday, library

    var id: String { rawValue }
}

enum EpisodeArtworkSetting {
    static func key(for surface: EpisodeArtworkSurface) -> String {
        "appearance.episodeArtwork.\(surface.rawValue)"
    }
}

enum PodcastArtworkBackgroundSetting {
    private static let legacyStyleKey = "appearance.backgroundStyle"
    private static let legacySurfacesKey = "appearance.backgroundSurfaces"
    private static let legacyArtworkKey = "appearance.podcastArtworkBackground"
    private static let legacyDefaultSurfaces: Set<PodcastBackgroundSurface> = [.nowPlaying, .episode, .podcast]

    static func key(for surface: PodcastBackgroundSurface) -> String {
        "appearance.backgroundStyle.\(surface.rawValue)"
    }

    private static func surfaces(from rawValue: String) -> Set<PodcastBackgroundSurface> {
        Set(rawValue.split(separator: ",").compactMap { PodcastBackgroundSurface(rawValue: String($0)) })
    }

    static func migrateLegacyValue(in defaults: UserDefaults) {
        if defaults.object(forKey: legacyStyleKey) == nil,
           let wasEnabled = defaults.object(forKey: legacyArtworkKey) as? Bool {
            defaults.set((wasEnabled ? PodcastBackgroundStyle.artwork : .none).rawValue, forKey: legacyStyleKey)
        }
        if let legacyValue = defaults.string(forKey: legacyStyleKey),
           let legacyStyle = legacyValue == "accent"
               ? PodcastBackgroundStyle.colourWash : PodcastBackgroundStyle(rawValue: legacyValue) {
            let selectedSurfaces = defaults.string(forKey: legacySurfacesKey)
                .map(surfaces(from:)) ?? legacyDefaultSurfaces
            for surface in PodcastBackgroundSurface.allCases where defaults.object(forKey: key(for: surface)) == nil {
                let style = selectedSurfaces.contains(surface) ? legacyStyle : .none
                defaults.set(style.rawValue, forKey: key(for: surface))
                if legacyValue == "accent", style == .colourWash {
                    AppLog.ui.notice("Migrated background \(surface.rawValue, privacy: .public) from accent to colour wash")
                }
            }
            defaults.removeObject(forKey: legacyStyleKey)
            defaults.removeObject(forKey: legacySurfacesKey)
            defaults.removeObject(forKey: legacyArtworkKey)
        }
        for surface in PodcastBackgroundSurface.allCases where defaults.string(forKey: key(for: surface)) == "accent" {
            defaults.set(PodcastBackgroundStyle.colourWash.rawValue, forKey: key(for: surface))
            AppLog.ui.notice("Migrated background \(surface.rawValue, privacy: .public) from accent to colour wash")
        }
    }
}

enum PlaybackSkipInterval: Int, CaseIterable {
    case ten = 10, fifteen = 15, thirty = 30, fortyFive = 45, sixty = 60
}

enum Placement: String, Codable {
    case history, inbox, queued, current, someday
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

enum TitleMatch: String, Codable, CaseIterable, Identifiable, Sendable {
    case beginsWith, endsWith, contains, exact

    var id: String { rawValue }
    var label: String {
        switch self {
        case .beginsWith: String(localized: "Begins With")
        case .endsWith: String(localized: "Ends With")
        case .contains: String(localized: "Contains")
        case .exact: String(localized: "Is Exactly")
        }
    }
}

struct AutoArchiveFilter: Codable, Equatable, Hashable, Identifiable, Sendable {
    var id = UUID()
    var match: TitleMatch
    var text: String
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
    var automaticDownloadAnalysisOverride: Bool?
    // Retained for existing SwiftData stores. Playback uses chapter selections instead.
    var skipAdsOverride: Bool?
    var skipFirst: Double
    var skipLast: Double
    var inactiveDays: Int
    var episodeLimit: Int
    var lastRefreshed: Date?
    var autoArchiveFilters: [AutoArchiveFilter] = []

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
        inactiveDays = -1
        episodeLimit = -1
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
        guard let label = kind.label else { return title }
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

@Model final class Episode {
    @Attribute(.unique) var id: UUID
    @Attribute(.unique) var identity: String
    var podcastID: UUID
    var title: String
    var enclosureURL: String
    var episodeArtworkURL: String?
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
    var transcriptMediaID: String?
    var chapters: [Chapter]
    var analysisMediaID: String?
    var analysisPrompt: String?
    var workingMediaID: String?
    var workingPrompt: String?
    var workingTranscript: [TranscriptSegment]
    var workingChapters: [Chapter]
    var completedChunks: Int

    // Older builds saved completed speech in the chapter checkpoint before publishing it.
    var hasLegacySpeechCheckpoint: Bool {
        transcriptMediaID == nil && workingMediaID != nil && !workingTranscript.isEmpty
    }

    var savedTranscript: [TranscriptSegment] { hasLegacySpeechCheckpoint ? workingTranscript : transcript }

    var savedTranscriptMediaID: String? {
        hasLegacySpeechCheckpoint ? workingMediaID : (transcriptMediaID ?? analysisMediaID)
    }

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
        episodeArtworkURL = nil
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

enum ShortcutJobState: String {
    case queued = "Queued", processing = "Processing", failed = "Failed", completed = "Completed", direct = "Direct"
}

extension ShortcutChapterJob {
    var status: ShortcutJobState {
        get { ShortcutJobState(rawValue: state) ?? .failed }
        set { state = newValue.rawValue }
    }
}

@Model final class ShortcutChapterJob {
    @Attribute(.unique) var id: UUID
    var episodeID: UUID
    var mediaID: String
    var order: Int
    var state: String
    var error: String?

    init(episodeID: UUID, mediaID: String, order: Int) {
        id = UUID()
        self.episodeID = episodeID
        self.mediaID = mediaID
        self.order = order
        state = "Queued"
    }
}

enum LibrarySchemaV2: VersionedSchema {
    static var versionIdentifier = Schema.Version(2, 0, 0)
    static var models: [any PersistentModel.Type] { [LibrarySchemaV1.Podcast.self, LibrarySchemaV4.Episode.self] }
}

enum LibrarySchemaV3: VersionedSchema {
    static var versionIdentifier = Schema.Version(3, 0, 0)
    static var models: [any PersistentModel.Type] {
        [LibrarySchemaV1.Podcast.self, LibrarySchemaV4.Episode.self, ShortcutChapterJob.self]
    }
}

enum LibrarySchemaV4: VersionedSchema {
    static var versionIdentifier = Schema.Version(4, 0, 0)
    static var models: [any PersistentModel.Type] {
        [LibrarySchemaV5.Podcast.self, Episode.self, ShortcutChapterJob.self]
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
        var transcriptMediaID: String?
        var chapters: [Chapter]
        var analysisMediaID: String?
        var analysisPrompt: String?
        var workingMediaID: String?
        var workingPrompt: String?
        var workingTranscript: [TranscriptSegment]
        var workingChapters: [Chapter]
        var completedChunks: Int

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
}

enum LibrarySchemaV5: VersionedSchema {
    static var versionIdentifier = Schema.Version(5, 0, 0)
    static var models: [any PersistentModel.Type] { [Podcast.self, Episode.self, ShortcutChapterJob.self] }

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
        var automaticDownloadAnalysisOverride: Bool?
        var skipAdsOverride: Bool?
        var skipFirst: Double
        var skipLast: Double
        var inactiveDays: Int
        var episodeLimit: Int
        var lastRefreshed: Date?

        init(feedURL: String, title: String, publisher: String) {
            id = UUID()
            self.feedURL = feedURL
            self.title = title
            self.publisher = publisher
            language = "en"
            autoDownload = false
            skipFirst = 0
            skipLast = 0
            inactiveDays = -1
            episodeLimit = -1
        }
    }
}

enum LibrarySchema: VersionedSchema {
    static var versionIdentifier = Schema.Version(6, 0, 0)
    static var models: [any PersistentModel.Type] { [Podcast.self, Episode.self, ShortcutChapterJob.self] }
}

enum LibraryMigration: SchemaMigrationPlan {
    static var schemas: [any VersionedSchema.Type] {
        [LibrarySchemaV1.self, LibrarySchemaV2.self, LibrarySchemaV3.self, LibrarySchemaV4.self,
         LibrarySchemaV5.self, LibrarySchema.self]
    }
    static var stages: [MigrationStage] {
        [.lightweight(fromVersion: LibrarySchemaV1.self, toVersion: LibrarySchemaV2.self),
         .lightweight(fromVersion: LibrarySchemaV2.self, toVersion: LibrarySchemaV3.self),
         .lightweight(fromVersion: LibrarySchemaV3.self, toVersion: LibrarySchemaV4.self),
         .lightweight(fromVersion: LibrarySchemaV4.self, toVersion: LibrarySchemaV5.self),
         .lightweight(fromVersion: LibrarySchemaV5.self, toVersion: LibrarySchema.self)]
    }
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
        return "\(roundedDuration(progress.remaining)) remaining"
    }

    static func queueRemaining(_ seconds: Double) -> String? {
        guard seconds.isFinite, seconds >= 0,
              (seconds / 60).rounded() < Double(Int.max) else {
            return nil
        }
        return String(localized: "\(roundedDuration(seconds)) remaining")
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
