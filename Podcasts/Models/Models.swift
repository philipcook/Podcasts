import Foundation
import FoundationModels
import OSLog
import SwiftData

enum Placement: String, Codable {
    case history, inbox, queued, current, someday
}

@Model final class Podcast {
    @Attribute(.unique) var id: UUID
    @Attribute(.unique) var feedURL: String
    var catalogID: Int?
    var title: String
    var publisher: String
    var summary: String? = nil
    var artworkURL: String?
    var titleOverride: String?
    var publisherOverride: String?
    var artworkOverrideID: UUID?

    var displayTitle: String { titleOverride ?? title }
    var displayPublisher: String { publisherOverride ?? publisher }
    var displayArtworkURL: String? {
        artworkOverrideID.map { "podium-artwork://\($0.uuidString)" } ?? artworkURL
    }

    var language: String
    var notificationsEnabled: Bool = true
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

@Model final class Episode {
    #Index<Episode>([\.historyDate, \.identity])
    // The latest event survives requeueing. Placement alone also includes untouched feed imports.
    var historyDate: Date?
    var historyPlayed: Bool = false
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
    // Travels with waiting and interrupted requests across launches.
    var automaticInboxDownload: Bool = false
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
