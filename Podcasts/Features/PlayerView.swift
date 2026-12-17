import OSLog
import SwiftUI
import UIKit

private struct PlaybackSkipButton: View {
    enum Direction { case backward, forward }

    @Environment(AppStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .title3) private var compactSize: CGFloat = 24
    @State private var turns = 0
    let direction: Direction
    var compact = false

    var body: some View {
        let playback = store.playback
        let forward = direction == .forward
        let seconds = forward ? store.forwardInterval.rawValue : store.rewindInterval.rawValue
        let label: LocalizedStringKey = forward ? "Forward \(seconds) seconds" : "Rewind \(seconds) seconds"
        let chapterLabel: LocalizedStringKey = forward ? "Next chapter" : "Restart or go to previous chapter"
        let canNavigate = forward ? playback.canGoToNextChapter : playback.canGoToPreviousChapter
        let size = compact ? min(compactSize, 36) : 50

        Button {
            if forward { playback.skipForward() } else { playback.skipBackward() }
            turns += 1
        } label: {
            SkipArrow()
                .stroke(style: StrokeStyle(lineWidth: size * (compact ? 0.072 : 0.052),
                                           lineCap: .round, lineJoin: .round))
                .frame(width: size, height: size)
                .scaleEffect(x: forward ? -1 : 1, y: 1)
                .rotationEffect(.degrees(reduceMotion ? 0 : Double(turns) * (forward ? 360 : -360)))
                .animation(reduceMotion ? nil : .timingCurve(0.32, 0.08, 0.24, 1, duration: 0.44), value: turns)
                .phaseAnimator([false, true], trigger: reduceMotion ? turns : 0) { arrow, dimmed in
                    arrow.opacity(dimmed ? 0.55 : 1)
                } animation: { _ in .linear(duration: 0.06) }
                .overlay {
                    Text(verbatim: String(seconds))
                        .font(.system(size: compact ? size * 0.375 : 14, weight: compact ? .semibold : .medium))
                        .monospacedDigit()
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

    // The arrowhead extends above the ring. Keep the ring, pivot and numeral on the same centre.
    private struct SkipArrow: Shape {
        func path(in rect: CGRect) -> Path {
            let centre = CGPoint(x: rect.midX, y: rect.midY)
            let unit = rect.width / 50
            let top = centre.y - 19 * unit
            let tip = CGPoint(x: centre.x - 8 * unit, y: top)
            var path = Path()
            path.addLines([CGPoint(x: centre.x, y: top - 7 * unit), tip,
                           CGPoint(x: centre.x, y: top + 7 * unit)])
            path.move(to: tip)
            path.addLine(to: CGPoint(x: centre.x, y: top))
            path.addArc(center: centre, radius: 19 * unit, startAngle: .degrees(-90),
                        endAngle: .degrees(217), clockwise: false)
            return path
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

private struct PlayPauseButton: View {
    @Environment(AppStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .title3) private var compactSize: CGFloat = 28
    var compact = false

    var body: some View {
        let playing = store.playback.playing
        Button { store.playback.toggle() } label: {
            Symbols(progress: playing ? 1 : 0, reduceMotion: reduceMotion)
                .font(.system(size: compact ? min(compactSize, 42) : 46))
                .animation(.linear(duration: reduceMotion ? 0.14 : 0.38), value: playing)
                .frame(width: compact ? 44 : 104, height: compact ? 44 : 104)
                .compositingGroup()
                .blendMode(compact ? .normal : .destinationOut)
                .background { if !compact { Circle() } }
                .compositingGroup()
                .contentShape(Rectangle())
        }
        .accessibilityLabel(playing ? "Pause" : "Play")
    }

    // One reversible transition lets a second tap change direction even before the dot appears.
    @Animatable
    struct Symbols: View {
        var progress: Double
        let reduceMotion: Bool

        var body: some View {
            let play = reduceMotion ? 1 - progress : visibility(1 - progress)
            let pause = reduceMotion ? progress : visibility(progress)
            ZStack {
                Image(systemName: "play.fill")
                    .scaleEffect(reduceMotion ? 1 : 0.12 + 0.88 * play)
                    .opacity(play)
                Image(systemName: "pause.fill")
                    .scaleEffect(reduceMotion ? 1 : 0.12 + 0.88 * pause)
                    .opacity(pause)
                if !reduceMotion {
                    Image(systemName: "circle.fill")
                        .scaleEffect(0.18)
                        .opacity(1 - max(play, pause))
                }
            }
        }

        private func visibility(_ fraction: Double) -> Double {
            // Meet at the dot at full speed and ease only at the full-size icon.
            let t = max(0, 2 * fraction - 1)
            return t * (2 - t)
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
                PlayPauseButton(compact: true)
                    .buttonStyle(.borderless)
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

enum PlayerControlAccentSetting {
    static let key = "player.useAccentColor"
    static let defaultValue = true
}

struct PlayerView: View {
    @AppStorage(PlayerControlAccentSetting.key) private var useAccentColor = PlayerControlAccentSetting.defaultValue
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @AppStorage(PodcastArtworkBackgroundSetting.key(for: .nowPlaying))
    private var backgroundStyle = PodcastBackgroundStyle.none
    @State private var destination: PlayerDestination?
    @State private var scrubPosition: Double?
    @Environment(\.colorScheme) private var colorScheme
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
            let accent = playerAccent
            VStack(spacing: 0) {
                Group {
                    header.tint(accent)
                    if let message = store.playbackMessage {
                        Text(message).font(.caption).padding(.horizontal)
                    }
                }
                .foregroundStyle(playerForeground)
                GeometryReader { page in
                    TabView(selection: $selection) {
                        ScrollView {
                            playerContent(for: episode, availableHeight: page.size.height, accent: accent)
                                .padding(.horizontal)
                                .frame(minHeight: page.size.height)
                        }
                        .scrollBounceBehavior(.basedOnSize)
                        .tag(PlayerTab.nowPlaying)

                        ChaptersView(episode: episode, embeddedInPlayer: true,
                                     isSelected: selection == .chapters)
                            .tag(PlayerTab.chapters)
                        ShowNotesView(episode: episode, usesArtworkBackground: usesArtwork)
                            .tag(PlayerTab.showNotes)
                        TranscriptView(episode: episode)
                            .tag(PlayerTab.transcript)
                    }
                    .tabViewStyle(.page(indexDisplayMode: .never))
                }
                .podcastForeground(backgroundStyle)
                .tint(usesArtwork ? Color.white : Color.accentColor)
                .transformEnvironment(\.colorScheme) { scheme in
                    if usesArtwork { scheme = .dark }
                }
                PlayerToolbar(episode: episode) { destination = .podcast($0) }
                    .tint(accent)
                    .artworkMenuAppearance(backgroundStyle)
            }
            .contentShape(Rectangle())
            .accessibilityAction(.escape) { dismiss() }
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

    private var playerAccent: Color {
        guard useAccentColor else { return playerForeground }
        // Preserve the artwork hue while keeping labels legible on the selected capsule and glass.
        let accent = store.accentColor
        let rgb = accent.resolve(in: EnvironmentValues())
        let luminance = 0.2126 * rgb.linearRed + 0.7152 * rgb.linearGreen + 0.0722 * rgb.linearBlue
        let dark = backgroundStyle != .none || colorScheme == .dark
        let scale: Float
        let offset: Float
        if dark && luminance < 0.32 {
            offset = (0.32 - luminance) / (1 - luminance)
            scale = 1 - offset
        } else if !dark && luminance > 0.13 {
            offset = 0
            scale = 0.13 / luminance
        } else {
            return accent
        }
        return Color(.sRGBLinear, red: Double(rgb.linearRed * scale + offset),
                     green: Double(rgb.linearGreen * scale + offset),
                     blue: Double(rgb.linearBlue * scale + offset))
    }

    private var header: some View {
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
        .padding(.horizontal, 8)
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
                        .foregroundStyle(.tint)
                        .fontWeight(.semibold)
                        .fixedSize()
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .anchorPreference(key: TabBounds.self, value: .bounds) { selected ? $0 : nil }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityAddTraits(selected ? .isSelected : [])
                .id(tab)
            }
        }
        .backgroundPreferenceValue(TabBounds.self) { anchor in
            GeometryReader { proxy in
                if let anchor {
                    let bounds = proxy[anchor]
                    Capsule()
                        .fill(.tint.opacity(0.14))
                        .frame(height: bounds.height)
                        .modifier(TabEdge(edge: .leading, inset: bounds.minX))
                        .modifier(TabEdge(edge: .trailing, inset: proxy.size.width - bounds.maxX))
                        .frame(maxHeight: .infinity)
                }
            }
            .allowsHitTesting(false)
        }
    }

    private struct TabBounds: PreferenceKey {
        static var defaultValue: Anchor<CGRect>? { nil }

        static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
            value = value ?? nextValue()
        }
    }

    private func playerContent(for episode: Episode, availableHeight: CGFloat, accent: Color) -> some View {
        let playback = store.playback
        // Give titles, the scrubber and transport controls room before scrolling on shorter screens.
        let artworkSize = min(280, max(112, availableHeight - 364))
        return VStack(spacing: 0) {
            Spacer(minLength: 12)
            EpisodeArtwork(episode: episode, surface: .nowPlaying, size: artworkSize)
            Spacer(minLength: 16)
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
            Spacer(minLength: 16)
            VStack {
                Slider(value: Binding(get: { scrubPosition ?? playback.position }, set: { scrubPosition = $0 }),
                       in: 0...max(1, playback.duration)) { editing in
                    if !editing, let value = scrubPosition { playback.seek(value); scrubPosition = nil }
                }
                .tint(accent)
                .accessibilityLabel("Playback position")
                HStack {
                    Text(TimeText.clock(scrubPosition ?? playback.position))
                    Spacer()
                    Text("-" + TimeText.clock(max(0, playback.duration - (scrubPosition ?? playback.position))))
                }.font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 16)
            HStack(spacing: 22) {
                PlaybackSkipButton(direction: .backward)
                PlayPauseButton()
                PlaybackSkipButton(direction: .forward)
            }
            .frame(maxWidth: .infinity)
            .buttonStyle(.plain)
            .symbolRenderingMode(.monochrome)
            .foregroundStyle(playerForeground)
            Spacer(minLength: 16)
        }
    }
}

// The edge expanding towards the new tab moves first, whichever direction we travel.
private struct TabEdge: ViewModifier {
    let edge: Edge.Set
    let inset: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var displayedInset: CGFloat

    init(edge: Edge.Set, inset: CGFloat) {
        self.edge = edge
        self.inset = inset
        _displayedInset = State(initialValue: inset)
    }

    func body(content: Content) -> some View {
        content
            .padding(edge, displayedInset)
            .onChange(of: inset) { old, new in
                let animation = Animation.easeInOut(duration: 0.30).delay(new < old ? 0 : 0.09)
                withAnimation(reduceMotion ? nil : animation) {
                    displayedInset = new
                }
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
