import Foundation
import SwiftData

enum LibrarySchemaV1: VersionedSchema {
    static let versionIdentifier = Schema.Version(1, 0, 0)
    static var models: [any PersistentModel.Type] { [Podcast.self, Episode.self] }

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

        init(feedURL: String, title: String, publisher: String) {
            id = UUID()
            self.feedURL = feedURL
            self.title = title
            self.publisher = publisher
            language = "en"
            autoDownload = false
            skipFirst = 0
            skipLast = 0
            inactiveDays = 0
            episodeLimit = 0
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
