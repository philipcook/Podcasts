import SwiftUI
import WidgetKit

struct NowPlayingWidgetView: View {
    let entry: NowPlayingEntry
    @Environment(\.widgetFamily) private var family

    private var snapshot: WidgetSnapshot? { entry.snapshot }
    private var accent: Color {
        guard let c = snapshot?.accent, c.count >= 3 else { return .accentColor }
        return Color(red: c[0], green: c[1], blue: c[2])
    }

    var body: some View {
        Group {
            switch family {
            case .systemMedium:
                HStack(spacing: 14) {
                    player
                        .frame(maxWidth: .infinity)
                    UpNextList(items: snapshot?.upNext ?? [], count: snapshot?.upNextCount ?? 0, accent: accent)
                        .frame(maxWidth: .infinity)
                }
            default:
                player
            }
        }
        .tint(accent)
        .widgetURL(WidgetSnapshot.openPlayerURL)
        .containerBackground(for: .widget) {
            LinearGradient(colors: [accent.opacity(0.22), accent.opacity(0.06)], startPoint: .topLeading, endPoint: .bottomTrailing)
                .background(Color(.systemBackground))
        }
    }

    @ViewBuilder private var player: some View {
        if let snapshot, let player = snapshot.player {
            PlayerView(player: player, snapshot: snapshot, accent: accent)
        } else {
            NothingPlayingView(accent: accent)
        }
    }
}

// MARK: - Player

private struct PlayerView: View {
    let player: WidgetSnapshot.Player
    let snapshot: WidgetSnapshot
    let accent: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                ArtworkView(file: player.episode.artworkFile, size: 36, accent: accent)
                VStack(alignment: .leading, spacing: 1) {
                    Text(player.episode.podcastTitle)
                        .font(.caption.weight(.semibold))
                    Group {
                        if player.isCurrent {
                            Text(player.episode.published, format: .dateTime.day().month(.abbreviated))
                        } else {
                            Text("Up Next")
                        }
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }
                .lineLimit(1)
            }
            Text(player.episode.title)
                .font(.subheadline.weight(.bold))
                .lineLimit(1)
            ProgressSection(player: player, generated: snapshot.generated)
            Spacer(minLength: 0)
            Controls(player: player, rewind: snapshot.rewindSeconds, forward: snapshot.forwardSeconds, accent: accent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

private struct ProgressSection: View {
    let player: WidgetSnapshot.Player
    let generated: Date

    var body: some View {
        let duration = player.episode.duration ?? 0
        let position = min(player.episode.position, duration > 0 ? duration : player.episode.position)
        let liveInterval = player.advancing ? player.playbackInterval(at: generated) : nil
        // Timer-driven views size differently from static ones, so fix their heights to keep the layout identical when playing and paused.
        VStack(spacing: 3) {
            Group {
                if let liveInterval {
                    ProgressView(timerInterval: liveInterval, countsDown: false, label: { EmptyView() }, currentValueLabel: { EmptyView() })
                } else {
                    ProgressView(value: duration > 0 ? position / duration : 0)
                }
            }
            .labelsHidden()
            .frame(height: Self.barHeight)
            times(position: position, duration: duration, liveInterval: liveInterval)
                .frame(height: Self.timesHeight)
                .contentTransition(.identity)
        }
        .progressViewStyle(.linear)
        .font(.caption2.monospacedDigit())
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }

    /// Uses timer text in both states, frozen with `pauseTime` when paused, so play/pause does not swap views.
    private func times(position: Double, duration: Double, liveInterval: ClosedRange<Date>?) -> some View {
        let showsSpeed = liveInterval != nil && player.speed != 1
        let pauseTime: Date? = liveInterval == nil ? generated : nil
        let start = generated.addingTimeInterval(-position)
        let textInterval = liveInterval ?? start...start.addingTimeInterval(max(duration, position))
        return HStack(spacing: 4) {
            Group {
                if showsSpeed {
                    Text("\(Text(player.speed, format: .number.precision(.fractionLength(0...2))))×")
                } else {
                    Text(timerInterval: textInterval, pauseTime: pauseTime, countsDown: false)
                }
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            if duration > 0 {
                Text("−\(Text(timerInterval: textInterval, pauseTime: pauseTime, countsDown: true))")
                    .multilineTextAlignment(.trailing)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
    }

    private static let barHeight: CGFloat = 4
    private static let timesHeight: CGFloat = 14
}

private struct Controls: View {
    let player: WidgetSnapshot.Player
    let rewind: Int
    let forward: Int
    let accent: Color

    var body: some View {
        HStack {
            Button(intent: WidgetSkipIntent(forward: false)) {
                Image(systemName: Self.symbol("gobackward", rewind))
                    .font(.title3)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .foregroundStyle(accent)
            .widgetAccentable()
            .accessibilityLabel(Text("Skip Back"))
            .disabled(!player.isCurrent)
            Button(intent: WidgetPlayPauseIntent()) {
                Image(systemName: player.playing ? "pause.fill" : "play.fill")
                    .font(.title3)
                    .foregroundStyle(.white)
                    .frame(width: 40, height: 40)
                    .background(Circle().fill(accent).widgetAccentable())
            }
            .accessibilityLabel(player.playing ? Text("Pause") : Text("Play"))
            Button(intent: WidgetSkipIntent(forward: true)) {
                Image(systemName: Self.symbol("goforward", forward))
                    .font(.title3)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .foregroundStyle(accent)
            .widgetAccentable()
            .accessibilityLabel(Text("Skip Forward"))
            .disabled(!player.isCurrent)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .frame(height: 40)
    }

    /// SF Symbols only provide numbered skip glyphs for common intervals.
    static func symbol(_ base: String, _ seconds: Int) -> String {
        [5, 10, 15, 30, 45, 60, 75, 90].contains(seconds) ? "\(base).\(seconds)" : base
    }
}

// MARK: - Up Next

private struct UpNextList: View {
    let items: [WidgetSnapshot.Item]
    let count: Int
    let accent: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text("Up Next")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(accent)
                    .widgetAccentable()
                Spacer(minLength: 4)
                if count > 0 {
                    Text(count, format: .number)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            if items.isEmpty {
                Spacer(minLength: 0)
                Text("No more episodes queued")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .multilineTextAlignment(.center)
                Spacer(minLength: 0)
            } else {
                ForEach(items.prefix(WidgetSnapshot.upNextLimit)) { item in
                    Button(intent: WidgetPlayEpisodeIntent(episodeID: item.id)) {
                        HStack(spacing: 8) {
                            ArtworkView(file: item.artworkFile, size: 30, accent: accent)
                            VStack(alignment: .leading, spacing: 0) {
                                Text(item.title)
                                    .font(.caption.weight(.semibold))
                                Text(item.podcastTitle)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            .lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint(Text("Plays this episode"))
                }
                Spacer(minLength: 0)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }
}

// MARK: - Shared pieces

private struct NothingPlayingView: View {
    let accent: Color

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: "waveform")
                .font(.title2)
                .foregroundStyle(accent)
                .widgetAccentable()
            Text("Nothing Playing")
                .font(.subheadline.weight(.semibold))
            Text("Add episodes to Up Next")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct ArtworkView: View {
    let file: String?
    let size: CGFloat
    let accent: Color

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .widgetAccentedRenderingMode(.desaturated)
                    .scaledToFill()
            } else {
                ZStack {
                    accent.opacity(0.25)
                    Image(systemName: "waveform")
                        .font(.system(size: size * 0.4))
                        .foregroundStyle(accent)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.2, style: .continuous))
        .accessibilityHidden(true)
    }

    private var image: UIImage? {
        guard let file, let directory = WidgetSnapshot.artworkDirectory else { return nil }
        return UIImage(contentsOfFile: directory.appendingPathComponent(file).path)
    }
}
