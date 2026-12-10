import AppIntents
import Foundation

// Widget button intents. They are compiled into both targets; as audio playback intents the system
// performs them in the app process, so the extension's copies never run.

struct WidgetPlayPauseIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Play or Pause"
    static let isDiscoverable = false

    @MainActor func perform() async throws -> some IntentResult {
        #if !WIDGET_EXTENSION
        let store = try await shortcutStore()
        AppLog.playback.notice("Widget Play or Pause")
        try store.shortcutPlayOrPause()
        store.widgets.publish()
        #endif
        return .result()
    }
}

struct WidgetSkipIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Skip"
    static let isDiscoverable = false

    @Parameter(title: "Forward")
    var forward: Bool

    init() { forward = true }
    init(forward: Bool) { self.forward = forward }

    @MainActor func perform() async throws -> some IntentResult {
        #if !WIDGET_EXTENSION
        let store = try await shortcutStore()
        AppLog.playback.notice("Widget skip \(forward ? "forward" : "backward", privacy: .public)")
        if store.current != nil {
            forward ? store.playback.skipForward() : store.playback.skipBackward()
        }
        store.widgets.publish()
        #endif
        return .result()
    }
}

struct WidgetPlayEpisodeIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Play Episode"
    static let isDiscoverable = false

    @Parameter(title: "Episode ID")
    var episodeID: String

    init() { episodeID = "" }
    init(episodeID: UUID) { self.episodeID = episodeID.uuidString }

    @MainActor func perform() async throws -> some IntentResult {
        #if !WIDGET_EXTENSION
        let store = try await shortcutStore()
        guard let id = UUID(uuidString: episodeID), let episode = store.episode(withID: id),
              episode.placement == .queued || episode.placement == .current else {
            store.widgets.publish()
            throw AppFailure.message(String(localized: "This episode is no longer in Up Next."))
        }
        AppLog.playback.notice("Widget play \(id.uuidString, privacy: .public)")
        store.play(episode)
        store.widgets.publish()
        #endif
        return .result()
    }
}
