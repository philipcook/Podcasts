import Foundation
import FoundationModels
import OSLog
import SwiftData

enum LibrarySchemaV2: VersionedSchema {
    static let versionIdentifier = Schema.Version(2, 0, 0)
    static var models: [any PersistentModel.Type] { [LibrarySchemaV1.Podcast.self, LibrarySchemaV4.Episode.self] }
}

enum LibrarySchemaV3: VersionedSchema {
    static let versionIdentifier = Schema.Version(3, 0, 0)
    static var models: [any PersistentModel.Type] {
        [LibrarySchemaV1.Podcast.self, LibrarySchemaV4.Episode.self, ShortcutChapterJob.self]
    }
}

enum LibrarySchemaV4: VersionedSchema {
    static let versionIdentifier = Schema.Version(4, 0, 0)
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
    static let versionIdentifier = Schema.Version(5, 0, 0)
    static var models: [any PersistentModel.Type] { [Podcast.self, LibrarySchemaV7.Episode.self, ShortcutChapterJob.self] }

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

enum LibrarySchemaV6: VersionedSchema {
    static let versionIdentifier = Schema.Version(6, 0, 0)
    static var models: [any PersistentModel.Type] { [Podcast.self, LibrarySchemaV7.Episode.self, ShortcutChapterJob.self] }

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
        var autoArchiveFilters: [AutoArchiveFilter] = []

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

enum LibrarySchemaV7: VersionedSchema {
    static let versionIdentifier = Schema.Version(7, 0, 0)
    static var models: [any PersistentModel.Type] { [Podcast.self, Episode.self, ShortcutChapterJob.self] }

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
}

enum LibrarySchemaV8: VersionedSchema {
    static let versionIdentifier = Schema.Version(8, 0, 0)
    static var models: [any PersistentModel.Type] { [Podcast.self, Episode.self, ShortcutChapterJob.self] }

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
}

enum LibrarySchema: VersionedSchema {
    static let versionIdentifier = Schema.Version(9, 0, 0)
    static var models: [any PersistentModel.Type] { [Podcast.self, Episode.self, ShortcutChapterJob.self] }
}

enum LibraryMigration: SchemaMigrationPlan {
    static var schemas: [any VersionedSchema.Type] {
        [LibrarySchemaV1.self, LibrarySchemaV2.self, LibrarySchemaV3.self, LibrarySchemaV4.self,
         LibrarySchemaV5.self, LibrarySchemaV6.self, LibrarySchemaV7.self, LibrarySchemaV8.self, LibrarySchema.self]
    }
    static var stages: [MigrationStage] {
        [.lightweight(fromVersion: LibrarySchemaV1.self, toVersion: LibrarySchemaV2.self),
         .lightweight(fromVersion: LibrarySchemaV2.self, toVersion: LibrarySchemaV3.self),
         .lightweight(fromVersion: LibrarySchemaV3.self, toVersion: LibrarySchemaV4.self),
         .lightweight(fromVersion: LibrarySchemaV4.self, toVersion: LibrarySchemaV5.self),
         .lightweight(fromVersion: LibrarySchemaV5.self, toVersion: LibrarySchemaV6.self),
         .lightweight(fromVersion: LibrarySchemaV6.self, toVersion: LibrarySchemaV7.self),
         .lightweight(fromVersion: LibrarySchemaV7.self, toVersion: LibrarySchemaV8.self),
         .lightweight(fromVersion: LibrarySchemaV8.self, toVersion: LibrarySchema.self)]
    }
}
