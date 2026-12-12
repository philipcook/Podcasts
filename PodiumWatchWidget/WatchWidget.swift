import SwiftUI
import WidgetKit

struct RemoteEntry: TimelineEntry {
    let date: Date
    let player: WatchPlayer?
}

struct Provider: TimelineProvider {
    func placeholder(in context: Context) -> RemoteEntry {
        RemoteEntry(date: .now, player: nil)
    }

    func getSnapshot(in context: Context, completion: @escaping (RemoteEntry) -> Void) {
        completion(RemoteEntry(date: .now, player: WatchCache.player))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<RemoteEntry>) -> Void) {
        let now = Date()
        let player = WatchCache.player
        let entries = (0...15).map { minute in
            let date = now.addingTimeInterval(Double(minute * 60))
            return RemoteEntry(date: date, player: player.flatMap { date.timeIntervalSince($0.date) < 900 ? $0 : nil })
        }
        completion(Timeline(entries: entries, policy: .never))
    }
}

struct RemoteWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: RemoteEntry

    var body: some View {
        Group {
            if family == .accessoryCircular {
                ZStack {
                    AccessoryWidgetBackground()
                    Image(systemName: "waveform").font(.title2).widgetAccentable()
                }
                .accessibilityLabel("Open Podium")
            } else if let player = entry.player, let id = player.episode {
                HStack {
                    VStack(alignment: .leading) {
                        Text(player.title).font(.headline).lineLimit(2)
                        if player.duration > 0 {
                            let minutes = Int(ceil(max(0, player.duration - player.elapsed(at: entry.date)) / 60))
                            Text("\(minutes) min left").font(.caption2)
                        }
                    }
                    Spacer(minLength: 2)
                    Button(intent: WatchPlaybackIntent(episode: id, play: !player.playing)) {
                        Image(systemName: player.playing ? "pause.fill" : "play.fill")
                            .accessibilityLabel(player.playing ? Text("Pause") : Text("Play"))
                    }
                    .buttonStyle(.bordered)
                }
            } else {
                Label("Open Podium", systemImage: "waveform")
            }
        }
        .containerBackground(.fill.tertiary, for: .widget)
        .widgetURL(URL(string: "podium://player"))
    }
}

@main struct WatchWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WatchCache.kind, provider: Provider()) { RemoteWidgetView(entry: $0) }
            .configurationDisplayName("Podium")
            .description("Open Now Playing and control playback on iPhone.")
            .supportedFamilies([.accessoryCircular, .accessoryRectangular])
    }
}
