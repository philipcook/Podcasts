import Foundation

/// Commands are interactive only. Never put a transport command in a background transfer.
struct WatchRequest: Codable, Sendable {
    enum Action: Codable, Sendable, Equatable {
        case refresh, play, pause, backward, forward, previous, next
        case episode(UUID), chapter(String)
        case queue(Int), chapters(Int)

        var isRead: Bool {
            switch self {
            case .refresh, .queue, .chapters: true
            default: false
            }
        }
    }

    var id = UUID()
    var sent = Date()
    let action: Action
    let expectedEpisode: UUID?
}

struct WatchPlayer: Codable, Sendable {
    var date = Date()
    var episode: UUID?
    var title = ""
    var podcast = ""
    var playing = false
    var speed = 0.0
    var position = 0.0
    var duration = 0.0
    var backward = 30
    var forward = 60
    var hasQueue = false
    var chapter: String?
    var chapterTitle: String?
    var chapterStarts: [Double]?
    var hasChapters = false
    var preparing: UUID?
    var artwork: Data?
    var tint: [Double] = []

    func elapsed(at now: Date) -> Double {
        let value = position + max(0, now.timeIntervalSince(date)) * speed
        return min(max(0, value), duration > 0 ? duration : .greatestFiniteMagnitude)
    }
}

struct WatchReply: Codable, Sendable {
    struct Row: Codable, Identifiable, Sendable {
        let id: String
        let title: String
        let seconds: Double
        var artwork: Data?
    }
    var player: WatchPlayer
    var rows: [Row] = []
    var more = false
    var message: String?
}

#if os(watchOS)
import AppIntents

enum WatchCache {
    static let kind = "PodiumRemote"
    private static let key = "watch.player.v1"
    private static var defaults: UserDefaults? { UserDefaults(suiteName: "group.org.philipcook.Podcasts") }

    static var player: WatchPlayer? {
        get {
            guard let data = defaults?.data(forKey: key) else { return nil }
            return try? JSONDecoder().decode(WatchPlayer.self, from: data)
        }
        set { defaults?.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: key) }
    }
}

/// Open the app for a live WCSession. The extension itself cannot own the session.
struct WatchPlaybackIntent: AppIntent {
    static let title: LocalizedStringResource = "Control Podium"
    static let isDiscoverable = false
    static var supportedModes: IntentModes { .foreground(.immediate) }

    @Parameter(title: "Episode") var episode: String
    @Parameter(title: "Play") var play: Bool

    init() {}
    init(episode: UUID, play: Bool) {
        self.episode = episode.uuidString
        self.play = play
    }

    @MainActor func perform() async throws -> some IntentResult {
        #if !WATCH_WIDGET
        if let id = UUID(uuidString: episode) {
            WatchRemote.shared.widgetAction(episode: id, play: play)
        }
        #endif
        return .result()
    }
}
#endif
