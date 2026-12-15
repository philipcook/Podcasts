import SwiftUI
import UIKit

struct MiniPlayer: View {
    @Environment(AppStore.self) private var store
    @AppStorage(PodcastArtworkBackgroundSetting.key(for: .miniPlayer))
    private var backgroundStyle = PodcastBackgroundStyle.none
    let episode: Episode
    private var podcastTitle: String {
        store.podcast(for: episode)?.displayTitle ?? ""
    }
    private var remainingText: String? {
        guard let progress = store.playback.progress(for: episode),
              progress.remaining.isFinite else {
            return nil
        }
        return TimeText.queueRemaining(progress.remaining)
    }
    var body: some View {
        HStack(spacing: 12) {
            Button { store.showPlayer = true } label: {
                HStack {
                    EpisodeArtwork(episode: episode, surface: .miniPlayer, size: 40)
                    VStack(alignment: .leading) {
                        Text(store.playback.displayTitle(for: episode)).font(.subheadline.bold()).lineLimit(1)
                        HStack(spacing: 4) {
                            if !podcastTitle.isEmpty {
                                Text(podcastTitle).lineLimit(1)
                            }
                            if let remainingText {
                                if !podcastTitle.isEmpty {
                                    Text(verbatim: "•")
                                }
                                Text(remainingText).lineLimit(1)
                            }
                        }
                        .font(.caption)
                        .foregroundStyle(backgroundStyle == .none
                                         ? Color(uiColor: .secondaryLabel)
                                         : .white.opacity(0.72))
                    }
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 8)
                // Match the tab bar's visible height, excluding the bottom safe area.
                .frame(minHeight: 62)
                .contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel("Open player")
            Button { store.playback.toggle() } label: {
                Image(systemName: store.playback.playing ? "pause.fill" : "play.fill").font(.title3)
            }.buttonStyle(.borderless).foregroundStyle(.tint).accessibilityLabel(store.playback.playing ? "Pause" : "Play")
            Button { store.playback.skipForward() } label: {
                Image(systemName: "goforward.\(store.forwardInterval.rawValue)").font(.title3)
            }.buttonStyle(.borderless).foregroundStyle(.tint).accessibilityLabel("Forward \(store.forwardInterval.rawValue) seconds")
        }
        .padding(.horizontal)
        .foregroundStyle(backgroundStyle == .none ? Color(uiColor: .label) : .white)
        .tint(backgroundStyle == .none ? Color.accentColor : Color.white)
        .background {
            PodcastArtworkBackground(
                url: store.podcast(for: episode)?.displayArtworkURL,
                surface: .miniPlayer,
                episode: episode
            )
            .clipShape(Capsule())
        }
        .glassEffect(.regular)
    }
}

struct PlayerView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @AppStorage(PodcastArtworkBackgroundSetting.key(for: .nowPlaying))
    private var backgroundStyle = PodcastBackgroundStyle.none
    @State private var destination: PlayerDestination?
    @State private var scrubPosition: Double?
    enum PlayerDestination: Hashable, Identifiable {
        case chapters, transcript, showNotes, episode
        case podcast(Podcast)
        var id: Self { self }
    }

    @ViewBuilder
    private func destinationView(for episode: Episode, destination: PlayerDestination) -> some View {
        switch destination {
        case .chapters: ChaptersView(episode: episode)
        case .transcript: TranscriptView(episode: episode)
        case .showNotes: ShowNotesView(episode: episode)
        case .episode: EpisodeDetail(episode: episode)
        case .podcast(let podcast): PodcastDetail(podcast: podcast)
        }
    }

    var body: some View {
        NavigationStack {
            if let episode = store.current {
                VStack(spacing: 0) {
                    if let message = store.playbackMessage { Text(message).font(.caption).padding(.horizontal) }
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
                        Button { destination = .showNotes } label: { Label("Show Notes", systemImage: "note.text") }
                    }
                    .font(.subheadline).buttonStyle(.plain)
                    .foregroundStyle(store.accentColor)
                    .padding([.horizontal, .bottom])
                }
                .foregroundStyle(backgroundStyle == .none ? Color(uiColor: .label) : .white)
                .tint(backgroundStyle == .none ? Color.accentColor : Color.white)
                .task(id: episode.localFilename) { store.loadPublisherChapters(for: episode) }
                .navigationTitle("Now Playing")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .principal) {
                        Text("Now Playing")
                            .font(.headline)
                            .foregroundStyle(backgroundStyle == .none ? Color(uiColor: .label) : .white)
                    }
                    ToolbarItem(placement: .topBarLeading) { Button("Close", systemImage: "chevron.down") { dismiss() } }
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            PlayerPreferences(episode: episode)
                            Divider()
                            EpisodeActions(episode: episode, showGenerateChapters: true,
                                           onGoToPodcast: { destination = .podcast($0) })
                        } label: { Image(systemName: "ellipsis") }
                            .accessibilityLabel("Episode actions")
                    }
                }
                .sheet(item: $destination) { item in
                    NavigationStack {
                        destinationView(for: episode, destination: item)
                            .toolbar { Button("Done") { destination = nil } }
                    }
                }
                .background {
                    PodcastArtworkBackground(url: store.podcast(for: episode)?.displayArtworkURL,
                                             surface: .nowPlaying, episode: episode)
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
                EpisodeArtwork(episode: episode, surface: .nowPlaying, size: 280)
                VStack(spacing: 6) {
                    if let podcast = store.podcast(for: episode) {
                        Button { destination = .podcast(podcast) } label: {
                            Text(podcast.displayTitle)
                                .multilineTextAlignment(.center)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(backgroundStyle == .none
                                         ? Color(uiColor: .secondaryLabel)
                                         : .white.opacity(0.72))
                    }
                    Button { destination = .episode } label: { Text(episode.title).font(.title2.bold()).multilineTextAlignment(.center) }
                        .buttonStyle(.plain)
                    if let title = playback.currentChapterTitle(for: episode) {
                        Text(title)
                            .foregroundStyle(backgroundStyle == .none
                                             ? Color(uiColor: .secondaryLabel)
                                             : .white.opacity(0.72))
                            .multilineTextAlignment(.center)
                    }
                }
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
                    }.font(.caption.monospacedDigit())
                        .foregroundStyle(backgroundStyle == .none
                                         ? Color(uiColor: .secondaryLabel)
                                         : .white.opacity(0.72))
                }
            }
            Spacer(minLength: 24)
            HStack(spacing: 0) {
                Button { playback.previousChapter() } label: { Image(systemName: "backward.end.fill").font(.title2) }
                    .accessibilityLabel("Previous chapter")
                    .disabled(!playback.canGoToPreviousChapter)
                    .frame(maxWidth: .infinity)
                Button { playback.skipBackward() } label: {
                    Image(systemName: "gobackward.\(store.rewindInterval.rawValue)").font(.largeTitle)
                }
                .accessibilityLabel("Rewind \(store.rewindInterval.rawValue) seconds")
                .frame(maxWidth: .infinity)
                Button { playback.toggle() } label: {
                    Image(systemName: playback.playing ? "pause.circle.fill" : "play.circle.fill").font(.system(size: 72))
                }.accessibilityLabel(playback.playing ? "Pause" : "Play")
                    .frame(maxWidth: .infinity)
                Button { playback.skipForward() } label: {
                    Image(systemName: "goforward.\(store.forwardInterval.rawValue)").font(.largeTitle)
                }
                .accessibilityLabel("Forward \(store.forwardInterval.rawValue) seconds")
                .frame(maxWidth: .infinity)
                Button { playback.nextChapter() } label: { Image(systemName: "forward.end.fill").font(.title2) }
                    .accessibilityLabel("Next chapter")
                    .disabled(!playback.canGoToNextChapter)
                    .frame(maxWidth: .infinity)
            }.frame(maxWidth: .infinity).buttonStyle(.plain)
            Spacer(minLength: 24)
        }
    }
}

struct ShowNotesView: View {
    let episode: Episode

    var body: some View {
        ScrollView {
            ShowNotes(html: episode.notes)
                .padding(.horizontal)
                .padding(.vertical, 8)
        }
        .navigationTitle("Show Notes")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct ChaptersView: View {
    @Environment(AppStore.self) private var store
    @AppStorage(AnalysisLog.settingKey) private var recordAnalysisLog = false
    let episode: Episode

    var body: some View {
        let chapters = ChapterGroup.groups(for: episode.chapters)
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                if episode.chapters.isEmpty || episode.pendingGeneration || episode.analysisError != nil {
                    AnalysisStatus(episode: episode)
                }
                if !episode.chapters.isEmpty, !store.playback.canUseTimeline(for: episode) {
                    Text("These chapters do not match the current audio. Play the analyzed download or generate chapters for this version before seeking.")
                        .font(.footnote).foregroundStyle(.orange)
                }
                ChapterPlaybackRows(episode: episode, chapters: chapters, replayOnTitleTap: true)
                if !episode.chapters.isEmpty && (episode.analysisMediaID == nil ||
                    episode.savedTranscriptMediaID != episode.analysisMediaID || episode.savedTranscript.isEmpty) {
                    Text("A matching transcript is required to exclude editorial chapters.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        }
        .navigationTitle("Chapters")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if recordAnalysisLog || AnalysisLog.exists(for: episode.id) {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Copy Analysis Log", systemImage: "doc.text.magnifyingglass") {
                        let log = AnalysisLog.contents(for: episode.id)
                            ?? "No analysis has been recorded for this episode since the log was turned on. Generate or import chapters again to record one."
                        UIPasteboard.general.string = """
                        \(log)

                        ==== Current chapters
                        \(AnalysisLog.describe(episode.chapters))

                        ==== Transcript
                        \(ShortcutChapters.transcriptText(episode.savedTranscript))
                        """
                        AppLog.chapters.notice("Copied analysis log: \(episode.id.uuidString, privacy: .public)")
                    }
                    .labelStyle(.iconOnly)
                }
            }
        }
    }
}

struct TranscriptView: View {
    @Environment(AppStore.self) private var store
    let episode: Episode
    @State private var presentation: (Input, Presentation)? = nil

    private struct Input: Equatable {
        let episodeID: UUID
        let mediaID: String?
        let segments: [TranscriptSegment]
    }

    struct Presentation: Sendable {
        let paragraphs: [TranscriptSegment]
        let copyText: String
    }

    nonisolated static func paragraphs(from transcript: [TranscriptSegment]) -> [TranscriptSegment] {
        return stride(from: 0, to: transcript.count, by: 30).map { index in
            let pieces = transcript[index..<min(index + 30, transcript.count)]
            return TranscriptSegment(id: index, start: pieces[pieces.startIndex].start,
                                     end: pieces[pieces.index(before: pieces.endIndex)].end,
                                     text: pieces.map(\.text).joined(separator: " "))
        }
    }

    @concurrent nonisolated static func prepare(_ segments: [TranscriptSegment]) async -> Presentation {
        let paragraphs = Self.paragraphs(from: segments)
        let copyText = paragraphs.map { "\(TimeText.clock($0.start))\n\($0.text)" }.joined(separator: "\n\n")
        return Presentation(paragraphs: paragraphs, copyText: copyText)
    }

    var body: some View {
        let input = Input(episodeID: episode.id, mediaID: episode.savedTranscriptMediaID, segments: episode.savedTranscript)
        let content = presentation.flatMap { $0.0 == input ? $0.1 : nil }
        let paragraphs = content?.paragraphs ?? []
        let canSeek = store.playback.canSeekTranscript(for: episode)
        List {
            if input.segments.isEmpty { AnalysisStatus(episode: episode) }
            else if content == nil { ProgressView() }
            ForEach(paragraphs) { segment in
                Button {
                    if store.playback.canSeekTranscript(for: episode) { store.playback.seek(segment.start) }
                } label: {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(TimeText.clock(segment.start)).font(.caption.monospacedDigit()).foregroundStyle(.tint)
                        Text(segment.text).foregroundStyle(.primary).textSelection(.enabled)
                    }
                }.buttonStyle(.plain).disabled(!canSeek)
            }
        }
        .task(id: input) {
            let prepared = await Self.prepare(input.segments)
            guard !Task.isCancelled else { return }
            presentation = (input, prepared)
        }
        .navigationTitle("Transcript")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button("Copy Transcript", systemImage: "doc.on.doc") {
                    guard let content else { return }
                    UIPasteboard.general.string = content.copyText
                }
                .labelStyle(.iconOnly)
                .disabled(paragraphs.isEmpty)
            }
        }
    }
}
