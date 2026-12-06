import SwiftUI
import UIKit

struct MiniPlayer: View {
    @Environment(AppStore.self) private var store
    let episode: Episode
    var body: some View {
        HStack(spacing: 12) {
            Button { store.showPlayer = true } label: {
                HStack {
                    PodcastArtwork(url: store.podcast(for: episode)?.artworkURL, size: 40)
                    VStack(alignment: .leading) {
                        Text(episode.title).font(.subheadline.bold()).lineLimit(1)
                        Text(store.podcast(for: episode)?.title ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel("Open player")
            Button { store.playback.toggle() } label: {
                Image(systemName: store.playback.playing ? "pause.fill" : "play.fill").font(.title3)
            }.buttonStyle(.borderless).accessibilityLabel(store.playback.playing ? "Pause" : "Play")
            Button { store.playback.skip(60) } label: { Image(systemName: "goforward.60").font(.title3) }
                .buttonStyle(.borderless).accessibilityLabel("Forward 60 seconds")
        }.padding(.horizontal).padding(.vertical, 8)
    }
}

struct PlayerView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var destination: PlayerDestination?
    @State private var scrubPosition: Double?
    enum PlayerDestination: String, Identifiable {
        case chapters, transcript, queue, episode
        var id: String { rawValue }
    }
    var body: some View {
        NavigationStack {
            if let episode = store.current {
                VStack(spacing: 0) {
                    GeometryReader { viewport in
                        ScrollView {
                            playerContent(for: episode)
                                .padding([.top, .horizontal])
                                .frame(minHeight: viewport.size.height)
                        }
                    }
                    HStack(spacing: 24) {
                        Button { destination = .chapters } label: { Label("Chapters", systemImage: "list.bullet.rectangle") }
                        Button { destination = .transcript } label: { Label("Transcript", systemImage: "text.bubble") }
                        Button { destination = .queue } label: { Label("Up Next", systemImage: "list.bullet") }
                    }
                    .font(.subheadline).buttonStyle(.plain)
                    .padding([.horizontal, .bottom])
                }
                .navigationTitle("Now Playing")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) { Button("Close", systemImage: "chevron.down") { dismiss() } }
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu { EpisodeActions(episode: episode) } label: { Image(systemName: "ellipsis") }
                            .accessibilityLabel("Episode actions")
                    }
                }
                .sheet(item: $destination) { item in
                    NavigationStack {
                        Group {
                            switch item {
                            case .chapters: ChaptersView(episode: episode)
                            case .transcript: TranscriptView(episode: episode)
                            case .queue:
                                List(store.queue) { next in
                                    Button { store.play(next); destination = nil } label: { EpisodeRow(episode: next) }.buttonStyle(.plain)
                                }.navigationTitle("Up Next")
                            case .episode: EpisodeDetail(episode: episode)
                            }
                        }.toolbar { Button("Done") { destination = nil } }
                    }
                }
            } else {
                ContentUnavailableView("Nothing Playing", systemImage: "play.circle")
                    .toolbar { Button("Close") { dismiss() } }
            }
        }
    }

    private func playerContent(for episode: Episode) -> some View {
        let playback = store.playback
        return VStack(spacing: 0) {
            VStack(spacing: 24) {
                PodcastArtwork(url: store.podcast(for: episode)?.artworkURL, size: 280)
                Button { destination = .episode } label: { Text(episode.title).font(.title2.bold()).multilineTextAlignment(.center) }
                    .buttonStyle(.plain)
                Text(store.podcast(for: episode)?.title ?? "").foregroundStyle(.secondary)
                if playback.loading { ProgressView("Loading audio…") }
                VStack {
                    Slider(value: Binding(get: { scrubPosition ?? playback.position }, set: { scrubPosition = $0 }),
                           in: 0...max(1, playback.duration)) { editing in
                        if !editing, let value = scrubPosition { playback.seek(value); scrubPosition = nil }
                    }.accessibilityLabel("Playback position")
                    HStack {
                        Text(TimeText.clock(scrubPosition ?? playback.position))
                        Spacer()
                        Text("-" + TimeText.clock(max(0, playback.duration - (scrubPosition ?? playback.position))))
                    }.font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 24)
            HStack(spacing: 0) {
                Button { playback.previousChapter() } label: { Image(systemName: "backward.end.fill").font(.title2) }
                    .accessibilityLabel("Previous chapter")
                    .disabled(!playback.canUseTimeline(for: episode) || episode.chapters.isEmpty)
                    .frame(maxWidth: .infinity)
                Button { playback.skip(-30) } label: { Image(systemName: "gobackward.30").font(.largeTitle) }
                    .accessibilityLabel("Rewind 30 seconds")
                    .frame(maxWidth: .infinity)
                Button { playback.toggle() } label: {
                    Image(systemName: playback.playing ? "pause.circle.fill" : "play.circle.fill").font(.system(size: 72))
                }.accessibilityLabel(playback.playing ? "Pause" : "Play")
                    .frame(maxWidth: .infinity)
                Button { playback.skip(60) } label: { Image(systemName: "goforward.60").font(.largeTitle) }
                    .accessibilityLabel("Forward 60 seconds")
                    .frame(maxWidth: .infinity)
                Button { playback.next() } label: { Image(systemName: "forward.end.fill").font(.title2) }
                    .accessibilityLabel("Next episode")
                    .frame(maxWidth: .infinity)
            }.frame(maxWidth: .infinity).buttonStyle(.plain)
            Spacer(minLength: 24)
        }
    }
}

struct ChaptersView: View {
    @Environment(AppStore.self) private var store
    let episode: Episode
    var body: some View {
        List {
            Section {
                Text("AI-generated chapters can be inaccurate. Select a chapter to include it in playback, or tap its title to play it once without changing your selection.")
                    .font(.footnote).foregroundStyle(.secondary)
                if !episode.chapters.isEmpty, !store.playback.canUseTimeline(for: episode) {
                    Text("These chapters do not match the current audio. Play the analyzed download or generate chapters for this version before seeking.")
                        .font(.footnote).foregroundStyle(.orange)
                }
            }
            if store.podcast(for: episode)?.skipAds == false {
                Text("Skip Ads is off for this podcast. Deselected adverts will play.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if !episode.chapters.isEmpty && (episode.analysisMediaID == nil ||
                episode.savedTranscriptMediaID != episode.analysisMediaID || episode.savedTranscript.isEmpty) {
                Text("A matching transcript is required to exclude editorial chapters.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if episode.chapters.isEmpty || episode.pendingGeneration || episode.analysisError != nil {
                Section { AnalysisStatus(episode: episode) }
            }
            ForEach(ChapterGroup.groups(for: episode.chapters)) { chapter in
                HStack {
                    Button { store.playback.seek(to: chapter, in: episode) } label: {
                        HStack {
                            Image(systemName: chapter.kind == .content ? "list.bullet" : "bookmark")
                            VStack(alignment: .leading, spacing: 4) {
                                Text(chapter.displayTitle).foregroundStyle(.primary)
                                if chapter.containsUnclassifiedSpeech {
                                    Text("Includes unclassified speech").font(.caption).foregroundStyle(.secondary)
                                }
                                Text("\(TimeText.clock(chapter.start)) – \(TimeText.clock(chapter.end))")
                                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            }
                            Spacer()
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!store.playback.canUseTimeline(for: episode))
                    Toggle("Include \(chapter.displayTitle)", isOn: Binding(
                        get: { chapter.isIncluded },
                        set: { store.setChapterIncluded($0, group: chapter, in: episode) }
                    ))
                    .labelsHidden()
                    .disabled(chapter.kind == .content &&
                              (episode.analysisMediaID == nil || episode.savedTranscriptMediaID != episode.analysisMediaID ||
                               episode.savedTranscript.isEmpty))
                }
            }
        }.navigationTitle("Chapters")
    }
}

struct TranscriptView: View {
    @Environment(AppStore.self) private var store
    let episode: Episode
    static func paragraphs(from transcript: [TranscriptSegment]) -> [TranscriptSegment] {
        return stride(from: 0, to: transcript.count, by: 30).map { index in
            let pieces = transcript[index..<min(index + 30, transcript.count)]
            return TranscriptSegment(id: index, start: pieces[pieces.startIndex].start,
                                     end: pieces[pieces.index(before: pieces.endIndex)].end,
                                     text: pieces.map(\.text).joined(separator: " "))
        }
    }
    var body: some View {
        let paragraphs = Self.paragraphs(from: episode.savedTranscript)
        List {
            if paragraphs.isEmpty { AnalysisStatus(episode: episode) }
            ForEach(paragraphs) { segment in
                Button {
                    if store.playback.canSeekTranscript(for: episode) { store.playback.seek(segment.start) }
                } label: {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(TimeText.clock(segment.start)).font(.caption.monospacedDigit()).foregroundStyle(.tint)
                        Text(segment.text).foregroundStyle(.primary).textSelection(.enabled)
                    }
                }.buttonStyle(.plain).disabled(!store.playback.canSeekTranscript(for: episode))
            }
        }
        .navigationTitle("Transcript")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button("Copy Transcript", systemImage: "doc.on.doc") {
                    UIPasteboard.general.string = paragraphs
                        .map { "\(TimeText.clock($0.start))\n\($0.text)" }
                        .joined(separator: "\n\n")
                }
                .labelStyle(.iconOnly)
                .disabled(paragraphs.isEmpty)
            }
        }
    }
}
