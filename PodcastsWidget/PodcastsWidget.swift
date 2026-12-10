import SwiftUI
import WidgetKit

@main struct PodcastsWidgetBundle: WidgetBundle {
    var body: some Widget {
        NowPlayingWidget()
    }
}

struct NowPlayingWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetSnapshot.kind, provider: NowPlayingProvider()) { entry in
            NowPlayingWidgetView(entry: entry)
        }
        .configurationDisplayName("Now Playing")
        .description("Control the current episode and see what’s Up Next.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct NowPlayingEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot?
}

struct NowPlayingProvider: TimelineProvider {
    func placeholder(in context: Context) -> NowPlayingEntry {
        NowPlayingEntry(date: .now, snapshot: .preview)
    }

    func getSnapshot(in context: Context, completion: @escaping (NowPlayingEntry) -> Void) {
        let saved = Self.currentSnapshot()
        completion(NowPlayingEntry(date: .now, snapshot: context.isPreview && saved?.player == nil ? .preview : saved))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<NowPlayingEntry>) -> Void) {
        let snapshot = Self.currentSnapshot()
        let entry = NowPlayingEntry(date: .now, snapshot: snapshot)
        // The app reloads the widget on every change; refresh at the projected end so a finished episode does not keep counting.
        if let player = snapshot?.player, player.advancing,
           let end = player.playbackInterval(at: snapshot?.generated ?? .now)?.upperBound {
            completion(Timeline(entries: [entry], policy: .after(end)))
        } else {
            completion(Timeline(entries: [entry], policy: .never))
        }
    }

    static func currentSnapshot(now: Date = .now) -> WidgetSnapshot? {
        guard var snapshot = WidgetSnapshot.load() else { return nil }
        if let player = snapshot.player, player.advancing,
           let interval = player.playbackInterval(at: snapshot.generated), interval.upperBound <= now {
            snapshot.player?.playing = false
            snapshot.player?.advancing = false
            snapshot.player?.episode.position = player.episode.duration ?? player.episode.position
        }
        return snapshot
    }
}

extension WidgetSnapshot {
    static let preview: WidgetSnapshot = {
        let now = Date.now
        func item(_ title: String, _ podcast: String, daysAgo: Double, position: Double = 0, duration: Double) -> Item {
            Item(id: UUID(), title: title, podcastTitle: podcast, published: now.addingTimeInterval(-daysAgo * 86_400),
                 artworkFile: nil, position: position, duration: duration)
        }
        return WidgetSnapshot(
            generated: now,
            player: Player(episode: item("The Long Way Round", "Morning Stories", daysAgo: 1, position: 96, duration: 2_835),
                           isCurrent: true, playing: false, advancing: false, speed: 1),
            upNext: [
                item("Inside the Archive", "History Hour", daysAgo: 2, duration: 3_120),
                item("Weekend Briefing", "The Daily Brief", daysAgo: 3, duration: 1_500),
                item("Small Wonders", "Science Weekly", daysAgo: 4, duration: 2_280)
            ],
            upNextCount: 3, rewindSeconds: 30, forwardSeconds: 60, accent: [0.58, 0.44, 0.86]
        )
    }()
}

#Preview(as: .systemSmall) {
    NowPlayingWidget()
} timeline: {
    NowPlayingEntry(date: .now, snapshot: .preview)
    NowPlayingEntry(date: .now, snapshot: nil)
}

#Preview(as: .systemMedium) {
    NowPlayingWidget()
} timeline: {
    NowPlayingEntry(date: .now, snapshot: .preview)
}
