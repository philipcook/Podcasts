import OSLog
import SwiftUI
import UIKit

private struct PlaybackSkipButton: View {
    enum Direction { case backward, forward }

    @Environment(AppStore.self) private var store
    let direction: Direction
    var compact = false

    var body: some View {
        let playback = store.playback
        let forward = direction == .forward
        let seconds = forward ? store.forwardInterval.rawValue : store.rewindInterval.rawValue
        let label: LocalizedStringKey = forward ? "Forward \(seconds) seconds" : "Rewind \(seconds) seconds"
        let chapterLabel: LocalizedStringKey = forward ? "Next chapter" : "Restart or go to previous chapter"
        let canNavigate = forward ? playback.canGoToNextChapter : playback.canGoToPreviousChapter

        Button {
            if forward { playback.skipForward() } else { playback.skipBackward() }
        } label: {
            Group {
                if compact {
                    Image(systemName: forward ? "goforward.\(seconds)" : "gobackward.\(seconds)")
                        .font(.title3)
                } else {
                    Image(systemName: forward ? "goforward" : "gobackward")
                        .font(.system(size: 46, weight: .light))
                        .overlay {
                            Text(verbatim: String(seconds))
                                .font(.system(size: 14, weight: .medium))
                                .offset(y: 3)
                        }
                }
            }
            .frame(width: compact ? 44 : 64, height: compact ? 44 : 64)
            .contentShape(Rectangle())
        }
        .buttonStyle(SkipGestureStyle(onHold: navigate))
        .accessibilityLabel(label)
        .accessibilityActions {
            if canNavigate {
                Button(action: navigate) { Text(chapterLabel) }
            }
        }
    }

    private func navigate() {
        if direction == .forward { store.playback.nextChapter() }
        else { store.playback.previousChapter() }
    }

    private struct SkipGestureStyle: PrimitiveButtonStyle {
        let onHold: () -> Void

        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .gesture(LongPressGesture().exclusively(before: TapGesture()).onEnded { result in
                    switch result {
                    case .first: onHold()
                    case .second: configuration.trigger()
                    }
                })
        }
    }
}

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
                        .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 8)
                // Match the tab bar's visible height, excluding the bottom safe area.
                .frame(minHeight: 62)
                .contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel("Open player")
            HStack(spacing: 0) {
                PlaybackSkipButton(direction: .backward, compact: true)
                Button { store.playback.toggle() } label: {
                    Image(systemName: store.playback.playing ? "pause.fill" : "play.fill")
                        .font(.title3)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(store.playback.playing ? "Pause" : "Play")
                PlaybackSkipButton(direction: .forward, compact: true)
            }
            .foregroundStyle(.tint)
        }
        .padding(.horizontal)
        .podcastForeground(backgroundStyle)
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
    @State private var selection = PlayerTab.nowPlaying
    @State private var hasMoreTabs = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private enum PlayerTab: String, CaseIterable {
        case nowPlaying, chapters, showNotes, transcript

        var title: LocalizedStringKey {
            switch self {
            case .nowPlaying: "Now Playing"
            case .chapters: "Chapters"
            case .showNotes: "Show Notes"
            case .transcript: "Transcript"
            }
        }
    }

    enum PlayerDestination: Hashable, Identifiable {
        case episode
        case podcast(Podcast)
        var id: Self { self }
    }

    @ViewBuilder
    private func destinationView(for episode: Episode, destination: PlayerDestination) -> some View {
        switch destination {
        case .episode: EpisodeDetail(episode: episode)
        case .podcast(let podcast): PodcastDetail(podcast: podcast)
        }
    }

    var body: some View {
        if let episode = store.current {
            let usesArtwork = backgroundStyle != .none
            VStack(spacing: 0) {
                Group {
                    header(for: episode)
                    if let message = store.playbackMessage {
                        Text(message).font(.caption).padding(.horizontal)
                    }
                }
                .foregroundStyle(playerForeground)
                GeometryReader { page in
                    TabView(selection: $selection) {
                        ScrollView {
                            playerContent(for: episode)
                                .padding(.horizontal)
                                .frame(minHeight: page.size.height)
                        }
                        .scrollBounceBehavior(.basedOnSize)
                        .contentMargins(.bottom, page.safeAreaInsets.bottom, for: .scrollContent)
                        .tag(PlayerTab.nowPlaying)

                        ChaptersView(episode: episode, embeddedInPlayer: true,
                                     isSelected: selection == .chapters)
                            .contentMargins(.bottom, page.safeAreaInsets.bottom, for: .scrollContent)
                            .tag(PlayerTab.chapters)
                        ShowNotesView(episode: episode, usesArtworkBackground: usesArtwork)
                            .contentMargins(.bottom, page.safeAreaInsets.bottom, for: .scrollContent)
                            .tag(PlayerTab.showNotes)
                        TranscriptView(episode: episode)
                            .contentMargins(.bottom, page.safeAreaInsets.bottom, for: .scrollContent)
                            .tag(PlayerTab.transcript)
                    }
                    .tabViewStyle(.page(indexDisplayMode: .never))
                    // Let rows scroll behind the home indicator while keeping the last row reachable.
                    .ignoresSafeArea(.container, edges: .bottom)
                }
                .podcastForeground(backgroundStyle)
                .tint(usesArtwork ? Color.white : Color.accentColor)
                .transformEnvironment(\.colorScheme) { scheme in
                    if usesArtwork { scheme = .dark }
                }
            }
            .contentShape(Rectangle())
            .gesture(PlayerSwipeDismiss {
                AppLog.ui.notice("Dismissed player with a downward swipe")
                dismiss()
            })
            .preferredColorScheme(backgroundStyle == .artwork ? .dark : nil)
            .task(id: episode.localFilename) { store.loadPublisherChapters(for: episode) }
            .sheet(item: $destination) { item in
                NavigationStack {
                    destinationView(for: episode, destination: item)
                        .toolbar { Button("Done") { destination = nil } }
                }
            }
            .background {
                if usesArtwork {
                    PodcastArtworkBackground(url: store.podcast(for: episode)?.displayArtworkURL,
                                             surface: .nowPlaying, episode: episode)
                }
            }
        } else {
            NavigationStack {
                ContentUnavailableView("Nothing Playing", systemImage: "play.circle")
                    .toolbar { Button("Close") { dismiss() } }
            }
        }
    }

    private var playerForeground: Color {
        backgroundStyle == .none ? Color(uiColor: .label) : .white
    }

    private func header(for episode: Episode) -> some View {
        HStack(spacing: 0) {
            Button { dismiss() } label: {
                Image(systemName: "chevron.down").frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("Close")
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    tabs.font(.headline)
                }
                .scrollIndicators(.hidden)
                .onScrollGeometryChange(for: Bool.self) { geometry in
                    geometry.visibleRect.maxX < geometry.contentSize.width - 1
                } action: { _, more in
                    hasMoreTabs = more
                }
                .mask {
                    HStack(spacing: 0) {
                        Rectangle()
                        LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                            .frame(width: hasMoreTabs ? 36 : 0)
                    }
                }
                .onChange(of: selection) {
                    withAnimation(pageAnimation) {
                        proxy.scrollTo(selection, anchor: .center)
                    }
                    AppLog.ui.notice("Selected player tab: \(self.selection.rawValue, privacy: .public)")
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity)
            Menu {
                PlayerPreferences(episode: episode)
                Divider()
                EpisodeActions(episode: episode, isNowPlaying: true,
                               onGoToPodcast: { destination = .podcast($0) })
            } label: {
                Image(systemName: "ellipsis").frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .foregroundStyle(Color.primary)
            .artworkMenuAppearance(backgroundStyle)
            .accessibilityLabel("Episode actions")
        }
        .buttonStyle(.plain)
        .padding(.vertical, 4)
    }

    private var pageAnimation: Animation? {
        reduceMotion ? nil : .snappy
    }

    private var tabs: some View {
        HStack(spacing: 0) {
            ForEach(PlayerTab.allCases, id: \.self) { tab in
                let selected = tab == selection
                Button {
                    withAnimation(pageAnimation) { selection = tab }
                } label: {
                    Text(tab.title)
                        .fontWeight(.semibold)
                        .fixedSize()
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background {
                            if selected {
                                Capsule().fill(playerForeground.opacity(0.14))
                            }
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityAddTraits(selected ? .isSelected : [])
                .id(tab)
            }
        }
    }

    private func playerContent(for episode: Episode) -> some View {
        let playback = store.playback
        return VStack(spacing: 0) {
            Spacer(minLength: 12)
            EpisodeArtwork(episode: episode, surface: .nowPlaying, size: 280)
            Spacer(minLength: 20)
            VStack(spacing: 6) {
                if let podcast = store.podcast(for: episode) {
                    Button { destination = .podcast(podcast) } label: {
                        Text(podcast.displayTitle)
                            .multilineTextAlignment(.center)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                }
                Button { destination = .episode } label: { Text(episode.title).font(.title2.bold()).multilineTextAlignment(.center) }
                    .buttonStyle(.plain)
                if let title = playback.currentChapterTitle(for: episode) {
                    Text(title)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
            }
            if playback.loading { ProgressView("Loading audio…") }
            Spacer(minLength: 20)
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
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 24)
            HStack(spacing: 22) {
                PlaybackSkipButton(direction: .backward)
                Button { playback.toggle() } label: {
                    Image(systemName: playback.playing ? "pause.circle.fill" : "play.circle.fill")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 104, height: 104)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(playback.playing ? "Pause" : "Play")
                PlaybackSkipButton(direction: .forward)
            }
            .frame(maxWidth: .infinity)
            .buttonStyle(.plain)
            .symbolRenderingMode(.monochrome)
            .foregroundStyle(playerForeground)
            Spacer(minLength: 24)
        }
    }
}

private struct PlayerSwipeDismiss: UIGestureRecognizerRepresentable {
    let onDismiss: () -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
        Coordinator()
    }

    func makeUIGestureRecognizer(context: Context) -> UISwipeGestureRecognizer {
        let swipe = UISwipeGestureRecognizer()
        swipe.direction = .down
        swipe.cancelsTouchesInView = false
        swipe.delegate = context.coordinator
        return swipe
    }

    func handleUIGestureRecognizerAction(_ recognizer: UISwipeGestureRecognizer, context: Context) {
        if recognizer.state == .recognized { onDismiss() }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            true
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            // Check before scrolling starts so a swipe back to the top never dismisses the player.
            var view = touch.view
            while let current = view {
                if let scroll = current as? UIScrollView,
                   scroll.contentOffset.y + scroll.adjustedContentInset.top > 1 {
                    return false
                }
                if current === gestureRecognizer.view { break }
                view = current.superview
            }
            return true
        }
    }
}

struct ShowNotesView: View {
    let episode: Episode
    let usesArtworkBackground: Bool

    var body: some View {
        ScrollView {
            ShowNotes(html: episode.notes, usesArtworkBackground: usesArtworkBackground)
                .padding(.horizontal)
                .padding(.vertical, 8)
        }
    }
}

struct ChaptersView: View {
    @Environment(AppStore.self) private var store
    @AppStorage(AnalysisLog.settingKey) private var recordAnalysisLog = false
    let episode: Episode
    var embeddedInPlayer = false
    var isSelected = false

    var body: some View {
        let chapters = ChapterGroup.groups(for: episode.chapters)
        let ready = isSelected && !chapters.isEmpty && store.playback.canUseTimeline(for: episode)
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if embeddedInPlayer && canCopyLog { copyLogButton }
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
            .onChange(of: ready ? episode.id : nil, initial: true) { _, episodeID in
                guard episodeID != nil,
                      let current = ChapterGroup.current(in: chapters, at: store.playback.position) else { return }
                // No anchor means SwiftUI moves only as far as needed to reveal the row.
                proxy.scrollTo(current.id)
            }
        }
        .navigationTitle("Chapters")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !embeddedInPlayer && canCopyLog {
                ToolbarItem(placement: .topBarLeading) {
                    copyLogButton.labelStyle(.iconOnly)
                }
            }
        }
    }

    private var canCopyLog: Bool {
        recordAnalysisLog || AnalysisLog.exists(for: episode.id)
    }

    private var copyLogButton: some View {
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
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 20) {
                Button("Copy Transcript", systemImage: "doc.on.doc") {
                    guard let content else { return }
                    UIPasteboard.general.string = content.copyText
                }
                .disabled(paragraphs.isEmpty)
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
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!canSeek)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal)
            .padding(.vertical, 8)
        }
        .task(id: input) {
            let prepared = await Self.prepare(input.segments)
            guard !Task.isCancelled else { return }
            presentation = (input, prepared)
        }
    }
}
