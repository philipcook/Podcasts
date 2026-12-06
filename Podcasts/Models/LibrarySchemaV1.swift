import Foundation
import SwiftData

enum LibrarySchemaV1: VersionedSchema {
    static var versionIdentifier = Schema.Version(1, 0, 0)
    static var models: [any PersistentModel.Type] { [Podcast.self, Episode.self] }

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
