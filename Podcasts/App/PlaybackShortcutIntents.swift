import AppIntents
import Foundation

struct ShortcutEpisodeEntity: AppEntity, Identifiable {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Episode"
    static let defaultQuery = ShortcutEpisodeQuery()

    @Property(title: "Episode ID")
    var episodeID: String

    @Property(title: "Episode Title")
    var episodeTitle: String

    @Property(title: "Podcast Title")
    var podcastTitle: String

    @Property(title: "Publisher")
    var publisher: String

    @Property(title: "Episode URL")
    var episodeURL: URL?

    @Property(title: "Published Date")
    var publishedDate: Date

    @Property(title: "Duration Seconds")
    var durationSeconds: Double?

    @Property(title: "Playback Position Seconds")
    var playbackPositionSeconds: Double

    @Property(title: "Show Notes")
    var showNotes: String

    var id: String { episodeID }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(episodeTitle)", subtitle: "\(podcastTitle)")
    }

    init() {
        episodeID = ""
        episodeTitle = ""
        podcastTitle = ""
        publisher = ""
        episodeURL = nil
        publishedDate = .distantPast
        durationSeconds = nil
        playbackPositionSeconds = 0
        showNotes = ""
    }

    init(episodeID: UUID, episodeTitle: String, podcastTitle: String, publisher: String, episodeURL: URL?,
         publishedDate: Date, durationSeconds: Double?, playbackPositionSeconds: Double, showNotes: String) {
        self.episodeID = episodeID.uuidString
        self.episodeTitle = episodeTitle
        self.podcastTitle = podcastTitle
        self.publisher = publisher
        self.episodeURL = episodeURL
        self.publishedDate = publishedDate
        self.durationSeconds = durationSeconds
        self.playbackPositionSeconds = playbackPositionSeconds
        self.showNotes = showNotes
    }
}

struct GetCurrentEpisodesIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Current Episodes"
    static let description = IntentDescription(
        "Returns details of the Now Playing episode, including while paused. Returns an empty list when there is no current episode."
    )

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<[ShortcutEpisodeEntity]> {
        let store = try await shortcutStore()
        return .result(value: try store.shortcutCurrentEpisodes())
    }
}

struct GetPlaybackInfoIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Playback Info"
    static let description = IntentDescription("Returns true if the app is playing, otherwise false.")

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<Bool> {
        let store = try await shortcutStore()
        return .result(value: store.playback.playing)
    }
}

struct GetQueueCountIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Queue Count"
    static let description = IntentDescription("Returns the number of episodes in Up Next, excluding Now Playing.")

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<Int> {
        let store = try await shortcutStore()
        return .result(value: store.queue.count)
    }
}

struct PlayOrPauseIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Play or Pause"
    static let description = IntentDescription(
        "Pauses playback or resumes the current episode. If there is no current episode, plays the first episode in Up Next."
    )

    @MainActor func perform() async throws -> some IntentResult {
        let store = try await shortcutStore()
        try store.shortcutPlayOrPause()
        return .result()
    }
}

struct ResumePlaybackIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Resume Playback"
    static let description = IntentDescription(
        "Resumes the current episode, or starts the first episode in Up Next when nothing is selected."
    )

    @MainActor func perform() async throws -> some IntentResult {
        let store = try await shortcutStore()
        try store.playFromHomeScreen()
        return .result()
    }
}

struct PausePlaybackIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Pause Playback"
    static let description = IntentDescription("Pauses the current episode without changing the queue.")

    @MainActor func perform() async throws -> some IntentResult {
        let store = try await shortcutStore()
        store.playback.pause()
        return .result()
    }
}

extension AppStore {
    func shortcutCurrentEpisodes() throws -> [ShortcutEpisodeEntity] {
        guard let current else { return [] }
        guard let url = URL(string: current.enclosureURL), FeedService.isSupportedURL(url) else {
            throw AppFailure.message("The current episode audio URL is invalid.")
        }
        return [shortcutEpisodeEntity(for: current, validatedURL: url)]
    }

    func shortcutEpisodeEntity(for episode: Episode, validatedURL: URL? = nil) -> ShortcutEpisodeEntity {
        let podcast = podcast(for: episode)
        let progress = playback.progress(for: episode)
        let audioURL = validatedURL ?? URL(string: episode.enclosureURL).flatMap {
            FeedService.isSupportedURL($0) ? $0 : nil
        }
        return ShortcutEpisodeEntity(
            episodeID: episode.id, episodeTitle: episode.title, podcastTitle: podcast?.displayTitle ?? "",
            publisher: podcast?.displayPublisher ?? "", episodeURL: audioURL, publishedDate: episode.published,
            durationSeconds: progress?.duration ?? episode.duration,
            playbackPositionSeconds: progress?.elapsed ?? episode.progress, showNotes: episode.notes
        )
    }

    func shortcutPlayOrPause() throws {
        guard current != nil || !queue.isEmpty else {
            throw AppFailure.message("There is no current episode and Up Next is empty.")
        }
        AppLog.playback.notice("Shortcut Play or Pause")
        if current != nil {
            playback.toggle()
        } else {
            try playFromHomeScreen()
            return
        }
        if let playbackMessage { throw AppFailure.message(playbackMessage) }
        if playback.startFailed {
            throw AppFailure.message(errorMessage ?? "Playback could not start.")
        }
    }

}
