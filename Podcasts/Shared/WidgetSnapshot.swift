import Foundation

/// Playback and Up Next state written by the app to the shared App Group container for the Home Screen widget.
/// This file is compiled into both the app and the widget extension.
struct WidgetSnapshot: Codable, Equatable, Sendable {
    struct Item: Codable, Equatable, Sendable, Identifiable {
        var id: UUID
        var title: String
        var podcastTitle: String
        var published: Date
        /// File name of the podcast artwork in `WidgetSnapshot.artworkDirectory`.
        var artworkFile: String?
        var position: Double
        var duration: Double?
    }

    struct Player: Codable, Equatable, Sendable {
        var episode: Item
        /// True when the episode is Now Playing; false when it is the next playable Up Next episode.
        var isCurrent: Bool
        /// Shows the pause control, including while playback is starting.
        var playing: Bool
        /// Playback is under way, so the widget projects progress from `generated`.
        var advancing: Bool
        var speed: Double
    }

    var generated: Date
    var player: Player?
    var upNext: [Item]
    var upNextCount: Int
    var rewindSeconds: Int
    var forwardSeconds: Int
    /// sRGB components of the app accent derived from the artwork.
    var accent: [Double]?

    static let kind = "NowPlayingWidget"
    static let appGroup = "group.org.philipcook.Podcasts"
    static let openPlayerURL = URL(string: "org.philipcook.podcasts://widget/player")!
    static let upNextLimit = 3

    static var containerURL: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)
    }
    static var fileURL: URL? { containerURL?.appendingPathComponent("WidgetSnapshot.json") }
    static var artworkDirectory: URL? { containerURL?.appendingPathComponent("WidgetArtwork", isDirectory: true) }

    static func load() -> WidgetSnapshot? {
        guard let url = fileURL, let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(WidgetSnapshot.self, from: data)
    }

    /// Whether two snapshots render the same widget. A playing episode compares its anchored start time,
    /// so periodic progress updates do not trigger reloads while playback continues as projected.
    func rendersSame(as other: WidgetSnapshot) -> Bool {
        var lhs = self, rhs = other
        lhs.generated = .distantPast
        rhs.generated = .distantPast
        if let a = player, let b = other.player, a.advancing, b.advancing {
            guard abs(a.startDate(at: generated).timeIntervalSince(b.startDate(at: other.generated))) < 2 else { return false }
            lhs.player?.episode.position = 0
            rhs.player?.episode.position = 0
        }
        return lhs == rhs
    }
}

extension WidgetSnapshot.Player {
    /// Wall-clock time at which playback would have started from zero at the current speed.
    func startDate(at generated: Date) -> Date {
        generated.addingTimeInterval(-episode.position / max(speed, 0.1))
    }

    /// Wall-clock interval over which the whole episode plays, when the duration is known.
    func playbackInterval(at generated: Date) -> ClosedRange<Date>? {
        guard let duration = episode.duration, duration > 0 else { return nil }
        let start = startDate(at: generated)
        return start...start.addingTimeInterval(duration / max(speed, 0.1))
    }
}
