import AppIntents
import Foundation

struct CurrentEpisodeResult: TransientAppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Current Episode"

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

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(episodeTitle)", subtitle: "\(podcastTitle)")
    }

    init() {
        episodeTitle = ""
        podcastTitle = ""
        publisher = ""
        episodeURL = nil
        publishedDate = .distantPast
        durationSeconds = nil
        playbackPositionSeconds = 0
        showNotes = ""
    }

    init(episodeTitle: String, podcastTitle: String, publisher: String, episodeURL: URL,
         publishedDate: Date, durationSeconds: Double?, playbackPositionSeconds: Double, showNotes: String) {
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

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<[CurrentEpisodeResult]> {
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

extension AppStore {
    func shortcutCurrentEpisodes() throws -> [CurrentEpisodeResult] {
        guard let current else { return [] }
        guard let url = URL(string: current.enclosureURL), FeedService.isSupportedURL(url) else {
            throw AppFailure.message("The current episode audio URL is invalid.")
        }
        let podcast = podcast(for: current)
        let progress = playback.progress(for: current)
        return [CurrentEpisodeResult(
            episodeTitle: current.title, podcastTitle: podcast?.title ?? "", publisher: podcast?.publisher ?? "",
            episodeURL: url, publishedDate: current.published, durationSeconds: progress?.duration ?? current.duration,
            playbackPositionSeconds: progress?.elapsed ?? current.progress, showNotes: current.notes
        )]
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
