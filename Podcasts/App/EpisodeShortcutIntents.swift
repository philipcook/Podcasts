import AppIntents
import Foundation

struct ShortcutEpisodeQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [ShortcutEpisodeEntity] {
        let store = try await shortcutStore()
        return await store.shortcutEpisodes(for: identifiers)
    }

    func suggestedEntities() async throws -> [ShortcutEpisodeEntity] {
        let store = try await shortcutStore()
        return await store.shortcutSuggestedEpisodes()
    }
}

enum ShortcutEpisodeCollection: String, AppEnum {
    case inbox, upNext, someday, allUnplayed

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Episode List"
    static let caseDisplayRepresentations: [ShortcutEpisodeCollection: DisplayRepresentation] = [
        .inbox: "Inbox",
        .upNext: "Up Next",
        .someday: "Someday",
        .allUnplayed: "All Unplayed"
    ]
}

struct FindEpisodesIntent: AppIntent {
    static let title: LocalizedStringResource = "Find Episodes"
    static let description = IntentDescription(
        "Finds episodes by title or podcast in Inbox, Up Next, Someday, or all unplayed episodes."
    )

    @Parameter(title: "List", default: .inbox)
    var collection: ShortcutEpisodeCollection

    @Parameter(title: "Search", description: "Optional words in the episode or podcast title.")
    var searchTerm: String?

    @Parameter(title: "Maximum Results", default: 10)
    var maximumResults: Int

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<[ShortcutEpisodeEntity]> {
        let store = try await shortcutStore()
        return .result(value: store.shortcutFindEpisodes(
            in: collection, matching: searchTerm, limit: maximumResults
        ))
    }
}

enum ShortcutQueuePosition: String, AppEnum {
    case next, last

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Queue Position"
    static let caseDisplayRepresentations: [ShortcutQueuePosition: DisplayRepresentation] = [
        .next: "Next",
        .last: "Last"
    ]
}

struct AddEpisodeToQueueIntent: AppIntent {
    static let title: LocalizedStringResource = "Add Episode to Queue"
    static let description = IntentDescription("Adds an episode next or last in Up Next without interrupting playback.")

    @Parameter(title: "Episode")
    var episode: ShortcutEpisodeEntity

    @Parameter(title: "Position", default: .last)
    var position: ShortcutQueuePosition

    @MainActor func perform() async throws -> some IntentResult {
        let store = try await shortcutStore()
        guard let id = UUID(uuidString: episode.episodeID), let resolved = store.episode(withID: id) else {
            throw AppFailure.message(String(localized: "This episode is no longer in your library."))
        }
        guard resolved.placement != .current else {
            throw AppFailure.message(String(localized: "This episode is already Now Playing."))
        }
        store.enqueue(resolved, first: position == .next)
        AppLog.playback.notice("Shortcut queued episode \(id.uuidString, privacy: .public) at \(position.rawValue, privacy: .public)")
        return .result()
    }
}

struct ShortcutChapterResult: TransientAppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Chapter"

    @Property(title: "Title")
    var title: String

    @Property(title: "Start Seconds")
    var startSeconds: Double

    @Property(title: "End Seconds")
    var endSeconds: Double

    @Property(title: "Kind")
    var kind: String

    @Property(title: "Included in Playback")
    var includedInPlayback: Bool

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)", subtitle: "\(Int(startSeconds))s")
    }

    init() {
        title = ""
        startSeconds = 0
        endSeconds = 0
        kind = ""
        includedInPlayback = true
    }

    init(chapter: Chapter) {
        title = chapter.displayTitle
        startSeconds = chapter.start
        endSeconds = chapter.end
        kind = chapter.kind.rawValue
        includedInPlayback = chapter.isIncluded
    }
}

struct GetChaptersIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Chapters"
    static let description = IntentDescription("Returns chapter titles, time ranges, kinds, and playback selections.")

    @Parameter(title: "Episode", description: "Leave empty to use Now Playing.")
    var episode: ShortcutEpisodeEntity?

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<[ShortcutChapterResult]> {
        let store = try await shortcutStore()
        let target = try store.shortcutResolveEpisode(episode)
        return .result(value: target.chapters.map(ShortcutChapterResult.init(chapter:)))
    }
}

struct SeekToTimeIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Seek to Time"
    static let description = IntentDescription("Seeks within the current episode to the specified number of seconds.")

    @Parameter(title: "Seconds")
    var seconds: Double

    @Parameter(title: "Episode", description: "Optional; if provided, it must be Now Playing.")
    var episode: ShortcutEpisodeEntity?

    @MainActor func perform() async throws -> some IntentResult {
        let store = try await shortcutStore()
        try store.shortcutSeek(to: seconds, in: episode)
        return .result()
    }
}

struct SkipToNextChapterIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Skip to Next Chapter"
    static let description = IntentDescription("Skips to the next selected chapter in Now Playing.")

    @MainActor func perform() async throws -> some IntentResult {
        let store = try await shortcutStore()
        guard store.playback.canGoToNextChapter else {
            throw AppFailure.message(String(localized: "There is no next chapter available."))
        }
        store.playback.nextChapter()
        return .result()
    }
}

struct SkipToPreviousChapterIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Skip to Previous Chapter"
    static let description = IntentDescription("Returns to the previous selected chapter in Now Playing.")

    @MainActor func perform() async throws -> some IntentResult {
        let store = try await shortcutStore()
        guard store.playback.canGoToPreviousChapter else {
            throw AppFailure.message(String(localized: "There is no previous chapter available."))
        }
        store.playback.previousChapter()
        return .result()
    }
}

struct GetShowNotesIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Show Notes"
    static let description = IntentDescription("Returns the show notes for an episode, or Now Playing when omitted.")

    @Parameter(title: "Episode", description: "Leave empty to use Now Playing.")
    var episode: ShortcutEpisodeEntity?

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let store = try await shortcutStore()
        return .result(value: try store.shortcutResolveEpisode(episode).notes)
    }
}

extension AppStore {
    func shortcutEpisodes(for identifiers: [String]) -> [ShortcutEpisodeEntity] {
        identifiers.compactMap(UUID.init(uuidString:))
            .compactMap(episode(withID:))
            .map { shortcutEpisodeEntity(for: $0) }
    }

    func shortcutSuggestedEpisodes() -> [ShortcutEpisodeEntity] {
        let suggested = (current.map { [$0] } ?? []) + queue + inbox + someday
        var seen = Set<UUID>()
        return suggested.filter { seen.insert($0.id).inserted }
            .prefix(20)
            .map { shortcutEpisodeEntity(for: $0) }
    }

    func shortcutFindEpisodes(
        in collection: ShortcutEpisodeCollection, matching searchTerm: String?, limit: Int
    ) -> [ShortcutEpisodeEntity] {
        let candidates: [Episode]
        switch collection {
        case .inbox: candidates = inbox
        case .upNext: candidates = queue
        case .someday: candidates = someday
        case .allUnplayed: candidates = episodes.filter { !$0.played && $0.placement != .history }
        }
        let term = searchTerm?.trimmingCharacters(in: .whitespacesAndNewlines).localizedLowercase ?? ""
        let matches = candidates.filter { episode in
            guard !term.isEmpty else { return true }
            let podcastTitle = podcast(for: episode)?.displayTitle ?? ""
            return episode.title.localizedLowercase.contains(term) || podcastTitle.localizedLowercase.contains(term)
        }
        return matches.prefix(min(max(limit, 1), 50)).map { shortcutEpisodeEntity(for: $0) }
    }

    func shortcutResolveEpisode(_ entity: ShortcutEpisodeEntity?) throws -> Episode {
        guard let entity else {
            guard let current else {
                throw AppFailure.message(String(localized: "Nothing is playing. Choose an episode."))
            }
            return current
        }
        guard let id = UUID(uuidString: entity.episodeID), let episode = episode(withID: id) else {
            throw AppFailure.message(String(localized: "This episode is no longer in your library."))
        }
        return episode
    }

    func shortcutSeek(to seconds: Double, in entity: ShortcutEpisodeEntity?) throws {
        guard seconds.isFinite, seconds >= 0 else {
            throw AppFailure.message(String(localized: "Enter a valid playback time in seconds."))
        }
        let target = try shortcutResolveEpisode(entity)
        guard current?.id == target.id else {
            throw AppFailure.message(String(localized: "Seek to Time only works with the Now Playing episode."))
        }
        guard playback.canSeekFromShortcut(target) else {
            throw AppFailure.message(String(localized: "Playback is not ready to seek yet."))
        }
        playback.seek(seconds)
    }
}

struct AddPodcastByURLIntent: AppIntent {
    static let title: LocalizedStringResource = "Add Podcast by URL"
    static let description = IntentDescription("Opens a podcast feed or Apple Podcasts link for review before subscribing.")
    static var supportedModes: IntentModes { .foreground }

    @Parameter(title: "Podcast URL")
    var url: URL

    @MainActor func perform() async throws -> some IntentResult {
        let store = try await shortcutStore()
        store.openSubscription(url)
        return .result()
    }
}
