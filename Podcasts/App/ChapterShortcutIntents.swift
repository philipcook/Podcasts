import AppIntents
import Foundation

struct TranscriptResult: TransientAppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Transcript"

    @Property(title: "Status")
    var status: TranscriptStatus

    @Property(title: "Chapter Request URL")
    var chapterRequestURL: URL?

    @Property(title: "Text")
    var text: String

    @Property(title: "Episode Title")
    var episodeTitle: String

    @Property(title: "Retry After Seconds")
    var retryAfterSeconds: Int?

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(stringLiteral: status == .ready ? text : "Transcript pending")
    }

    init() {
        status = .ready
        text = ""
        episodeTitle = ""
        retryAfterSeconds = nil
    }

    init(status: TranscriptStatus, text: String, episodeTitle: String, retryAfterSeconds: Int?, chapterRequestURL: URL? = nil) {
        self.chapterRequestURL = chapterRequestURL
        self.status = status
        self.text = text
        self.episodeTitle = episodeTitle
        self.retryAfterSeconds = retryAfterSeconds
    }
}

enum TranscriptStatus: String, AppEnum {
    case ready, pending

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Transcript Status"
    static let caseDisplayRepresentations: [TranscriptStatus: DisplayRepresentation] = [
        .ready: "Ready",
        .pending: "Pending"
    ]
}

@MainActor func shortcutStore() async throws -> AppStore {
    // An intent can launch the app in the background; give app initialisation a moment.
    for _ in 0..<20 {
        if let store = AppDelegate.store { return store }
        try await Task.sleep(for: .milliseconds(100))
    }
    throw AppFailure.message("\(Branding.name) could not open its library.")
}

struct GetTranscriptIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Transcript"
    static let description = IntentDescription(
        "Returns an episode's timestamped transcript, one \"mm:ss.mmm text\" line per sentence. If necessary the episode is downloaded and transcribed on this iPhone. When that takes longer than about 25 seconds the Status is Pending: wait Retry After Seconds and run this action again."
    )

    @Parameter(title: "Episode URL", description: "The request URL from the notification, or an episode audio URL. Leave empty for the episode now playing.")
    var url: URL?

    @Parameter(title: "Transcribe If Necessary", default: true)
    var generateIfNecessary: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("Get transcript for \(\.$url)") { \.$generateIfNecessary }
    }

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<TranscriptResult> {
        let store = try await shortcutStore()
        let episode = try store.shortcutEpisode(for: url)
        AppLog.chapters.notice("Shortcut Get Transcript: \(episode.id.uuidString, privacy: .public)")
        if let text = store.shortcutTranscript(for: episode) {
            return .result(value: TranscriptResult(status: .ready, text: text, episodeTitle: episode.title, retryAfterSeconds: nil, chapterRequestURL: store.transcriptReference(for: episode, text: text, requestedURL: url)))
        }
        guard generateIfNecessary else {
            throw AppFailure.message("\(episode.title) has not been transcribed.")
        }
        store.requestShortcutTranscript(episode)
        // Shortcuts abandons an action after about 30 seconds, so report Pending before then.
        let deadline = ContinuousClock.now + .seconds(24)
        while ContinuousClock.now < deadline {
            try await Task.sleep(for: .seconds(1))
            if let text = store.shortcutTranscript(for: episode) {
                return .result(value: TranscriptResult(status: .ready, text: text, episodeTitle: episode.title, retryAfterSeconds: nil, chapterRequestURL: store.transcriptReference(for: episode, text: text, requestedURL: url)))
            }
            if let failure = store.shortcutTranscriptFailure(episode) { throw AppFailure.message(failure) }
        }
        AppLog.chapters.notice("Shortcut transcript pending: \(episode.id.uuidString, privacy: .public), \(episode.analysisState, privacy: .public)")
        return .result(value: TranscriptResult(status: .pending, text: "", episodeTitle: episode.title, retryAfterSeconds: 20))
    }
}

struct ImportChaptersIntent: AppIntent {
    static let title: LocalizedStringResource = "Import Chapters"
    static let description = IntentDescription(
        "Replaces an episode's chapters with timestamped lines such as \"04:15 Topic\". Titles starting Advert:, Promotion:, Intro or Outro are markers, which follow Chapter Defaults. Unsupported Promotion markers are treated as Adverts. Chapter starts use the supplied timestamps."
    )

    @Parameter(title: "Chapters", inputConnectionBehavior: .connectToPreviousIntentResult)
    var chapters: String

    @Parameter(title: "Episode URL", description: "The Chapter Request URL returned by Get Transcript or supplied in the notification.")
    var url: URL?

    static var parameterSummary: some ParameterSummary {
        Summary("Import \(\.$chapters) into \(\.$url)")
    }

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<Int> {
        let store = try await shortcutStore()
        let episode = try store.shortcutEpisode(for: url)
        guard let host = url?.host, ["transcript-request.invalid", "chapter-request.invalid"].contains(host) else {
            throw AppFailure.message("Pass the Chapter Request URL from Get Transcript or the notification.")
        }
        do {
            let imported = try store.importShortcutChapters(chapters, into: episode)
            store.defaults.removeObject(forKey: "shortcut.manual.\(episode.id)")
            return .result(value: imported.count)
        } catch {
            AppLog.chapters.error("Shortcut import failed: \(episode.id.uuidString, privacy: .public): \((error as NSError).code, privacy: .public)")
            if let job = store.shortcutChapterJobs.first(where: {
                $0.episodeID == episode.id && $0.mediaID == episode.localFilename && $0.status == .processing
            }) {
                store.dismissShortcutNotification(for: job)
                job.status = .failed
                job.error = error.localizedDescription
                store.persist()
                store.dispatchShortcutChapters()
            }
            throw error
        }
    }
}

struct PodcastsShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: GetCurrentEpisodesIntent(), phrases: ["Get current episode in \(.applicationName)"],
                    shortTitle: "Get Current Episodes", systemImageName: "music.note.list")
        AppShortcut(intent: GetPlaybackInfoIntent(), phrases: ["Get playback info in \(.applicationName)"],
                    shortTitle: "Get Playback Info", systemImageName: "play.circle")
        AppShortcut(intent: GetQueueCountIntent(), phrases: ["Get queue count in \(.applicationName)"],
                    shortTitle: "Get Queue Count", systemImageName: "list.number")
        AppShortcut(intent: PlayOrPauseIntent(), phrases: ["Play or pause \(.applicationName)"],
                    shortTitle: "Play or Pause", systemImageName: "playpause")
        AppShortcut(intent: GetTranscriptIntent(), phrases: ["Get transcript in \(.applicationName)"],
                    shortTitle: "Get Transcript", systemImageName: "text.quote")
        AppShortcut(intent: ImportChaptersIntent(), phrases: ["Import chapters in \(.applicationName)"],
                    shortTitle: "Import Chapters", systemImageName: "list.bullet.rectangle")
        AppShortcut(intent: ResumePlaybackIntent(), phrases: ["Resume playback in \(.applicationName)"],
                    shortTitle: "Resume Playback", systemImageName: "play.fill")
        AppShortcut(intent: PausePlaybackIntent(), phrases: ["Pause playback in \(.applicationName)"],
                    shortTitle: "Pause Playback", systemImageName: "pause.fill")
        AppShortcut(intent: FindEpisodesIntent(), phrases: ["Find episodes in \(.applicationName)"],
                    shortTitle: "Find Episodes", systemImageName: "magnifyingglass")
        AppShortcut(intent: AddEpisodeToQueueIntent(), phrases: ["Add an episode to the queue in \(.applicationName)"],
                    shortTitle: "Add to Queue", systemImageName: "text.badge.plus")
    }
}
