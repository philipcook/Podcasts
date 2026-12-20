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
                TabView(selection: $selection) {
                    VStack(spacing: 0) {
                        GeometryReader { page in
                            ScrollView {
                                playerContent(for: episode, availableHeight: page.size.height, accent: accent)
                                    .padding(.horizontal)
                                    .frame(minHeight: page.size.height)
                            }
                            .scrollBounceBehavior(.basedOnSize)
                        }
                        PlayerToolbar(episode: episode) { destination = .podcast($0) }
                            .tint(accent)
                            .artworkMenuAppearance(backgroundStyle)
                    }
                    .tag(PlayerTab.nowPlaying)

                    ChaptersView(episode: episode, embeddedInPlayer: true,
                                 isSelected: selection == .chapters)
                        .tag(PlayerTab.chapters)
                    ShowNotesView(episode: episode, usesArtworkBackground: usesArtwork)
                        .tag(PlayerTab.showNotes)
                    TranscriptView(episode: episode, isSelected: selection == .transcript)
                        .tag(PlayerTab.transcript)
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                .podcastForeground(backgroundStyle)
                .tint(usesArtwork ? Color.white : Color.accentColor)
                .transformEnvironment(\.colorScheme) { scheme in
                    if usesArtwork { scheme = .dark }
                }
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
    var isSelected = true
    @State private var presentation: (Input, Presentation)? = nil

    private struct Input: Equatable {
        let episodeID: UUID
        let mediaID: String?
        let segments: [TranscriptSegment]
    }

    struct Presentation: Sendable {
        struct Timing: Sendable {
            let index: Int
            let start: Double
            let end: Double
            let maximumEnd: Double
        }

        let id = UUID()
        let segments: [TranscriptSegment]
        let paragraphs: [TranscriptSegment]
        let copyText: String
        let timings: [Timing]

        func passage(at time: Double) -> Int? {
            guard time.isFinite else { return nil }
            var lower = 0
            var upper = timings.count
            while lower < upper {
                let middle = (lower + upper) / 2
                if timings[middle].start <= time { lower = middle + 1 }
                else { upper = middle }
            }
            while lower > 0 {
                lower -= 1
                let timing = timings[lower]
                if timing.maximumEnd <= time { break }
                if time < timing.end { return timing.index }
            }
            return nil
        }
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
        let sorted = segments.enumerated().filter {
            $0.element.start.isFinite && $0.element.end.isFinite && $0.element.end > $0.element.start
        }.sorted {
            $0.element.start == $1.element.start ? $0.offset < $1.offset : $0.element.start < $1.element.start
        }
        var maximumEnd = -Double.infinity
        let timings = sorted.map { index, segment in
            maximumEnd = max(maximumEnd, segment.end)
            return Presentation.Timing(index: index, start: segment.start, end: segment.end, maximumEnd: maximumEnd)
        }
        return Presentation(segments: segments, paragraphs: paragraphs, copyText: copyText, timings: timings)
    }

    var body: some View {
        let input = Input(episodeID: episode.id, mediaID: episode.savedTranscriptMediaID, segments: episode.savedTranscript)
        let content = presentation.flatMap { $0.0 == input ? $0.1 : nil }
        Group {
            if let content {
                TranscriptContent(episode: episode, content: content, isSelected: isSelected,
                                  canSeek: store.playback.canSeekTranscript(for: episode))
                    .id(content.id)
            } else if input.segments.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        Button("Copy Transcript", systemImage: "doc.on.doc") {}
                            .disabled(true)
                        AnalysisStatus(episode: episode)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
                }
            } else {
                ProgressView()
            }
        }
        .task(id: input) {
            let prepared = await Self.prepare(input.segments)
            guard !Task.isCancelled else { return }
            presentation = (input, prepared)
        }
    }
}

struct TranscriptSearch {
    struct Match: Sendable {
        let passage: Int
        let range: Range<String.Index>
    }

    struct Results: Sendable {
        var matches: [Match] = []
        var byPassage: [Int: [Int]] = [:]
    }

    @concurrent nonisolated static func find(_ query: String, in segments: [TranscriptSegment]) async -> Results {
        guard !query.isEmpty else { return Results() }
        var results = Results()
        for (index, segment) in segments.enumerated() {
            guard !Task.isCancelled else { return Results() }
            let text = segment.text
            var start = text.startIndex
            while start < text.endIndex,
                  let range = text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive],
                                         range: start..<text.endIndex, locale: .current),
                  !range.isEmpty {
                results.byPassage[index, default: []].append(results.matches.count)
                results.matches.append(Match(passage: index, range: range))
                start = range.upperBound
            }
        }
        return results
    }
}

private struct TranscriptContent: View {
    @Environment(AppStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let episode: Episode
    let content: TranscriptView.Presentation
    let isSelected: Bool
    let canSeek: Bool
    @State private var following = true
    @State private var query = ""
    @State private var results = TranscriptSearch.Results()
    @State private var selectedMatch: Int?
    @State private var visiblePassages: Set<Int> = []
    @State private var searching = false
    @State private var highlightedPassage: Int?
    @State private var searchFocused = false

    private var followingAnimation: Animation? {
        reduceMotion ? nil : .smooth(duration: 0.55)
    }

    var body: some View {
        let active = canSeek ? content.passage(at: store.playback.position) : nil
        ScrollViewReader { proxy in
            VStack(alignment: .leading, spacing: 8) {
                Button("Copy Transcript", systemImage: "doc.on.doc") {
                    UIPasteboard.general.string = content.copyText
                }
                .disabled(content.segments.isEmpty)

                if !content.segments.isEmpty {
                    searchControls(proxy: proxy)
                }

                GeometryReader { viewport in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 4) {
                            if content.segments.isEmpty {
                                AnalysisStatus(episode: episode)
                            }
                            ForEach(content.segments.indices, id: \.self) { index in
                                passage(index, active: active)
                                    .anchorPreference(key: TranscriptPassageBounds.self, value: .bounds) {
                                        [index: $0]
                                    }
                                    .id(index)
                                    .onScrollVisibilityChange { visible in
                                        if visible { visiblePassages.insert(index) }
                                        else { visiblePassages.remove(index) }
                                    }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .backgroundPreferenceValue(TranscriptPassageBounds.self) { bounds in
                            GeometryReader { geometry in
                                if canSeek, let highlightedPassage, let anchor = bounds[highlightedPassage] {
                                    let frame = geometry[anchor]
                                    RoundedRectangle(cornerRadius: 6)
                                        .fill(.tint.opacity(0.2))
                                        .frame(width: frame.width, height: frame.height)
                                        .offset(x: frame.minX, y: frame.minY)
                                        .animation(followingAnimation, value: highlightedPassage)
                                }
                            }
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                        }
                        // Allow the first and last passages to reach the reading position too.
                        .padding(.vertical, content.segments.isEmpty ? 8 : viewport.size.height / 2)
                    }
                    .accessibilityIdentifier("transcript-reader")
                    .scrollDismissesKeyboard(.interactively)
                    .onChange(of: viewport.size) {
                        if following && isSelected, let active { scroll(to: active, proxy: proxy) }
                    }
                    .onScrollPhaseChange { _, phase in
                        if phase == .interacting { pauseFollowing() }
                    }
                    .accessibilityScrollAction { edge in
                        pauseFollowing()
                        let target: Int?
                        switch edge {
                        case .top:
                            target = visiblePassages.min().map { max(0, $0 - 1) }
                        case .bottom:
                            target = visiblePassages.max().map { min(content.segments.count - 1, $0 + 1) }
                        default:
                            target = nil
                        }
                        if let target { scroll(to: target, proxy: proxy) }
                    }
                }
                .overlay(alignment: .bottom) {
                    if canSeek && !following {
                        Button("Resume Following", systemImage: "location.fill") {
                            following = true
                            AppLog.ui.notice("Resumed transcript following")
                            if let active { scroll(to: active, proxy: proxy) }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.white)
                        .foregroundStyle(.black)
                        .padding(.bottom, 8)
                    }
                }
            }
            .padding(.horizontal)
            .padding(.top, 8)
            .onChange(of: active, initial: true) {
                if let active {
                    highlightedPassage = active
                } else if !canSeek || highlightedPassage.map({ store.playback.position < content.segments[$0].start }) == true {
                    highlightedPassage = nil
                }
                if following && isSelected, let active { scroll(to: active, proxy: proxy) }
            }
            .onChange(of: isSelected) {
                if following && isSelected, let active { scroll(to: active, proxy: proxy) }
                if !isSelected { searchFocused = false }
            }
            .onChange(of: query) {
                results = TranscriptSearch.Results()
                selectedMatch = nil
                searching = !query.isEmpty
                if !query.isEmpty { pauseFollowing() }
            }
            .task(id: query) {
                let searched = query
                let found = await TranscriptSearch.find(searched, in: content.segments)
                guard !Task.isCancelled, searched == query else { return }
                results = found
                searching = false
            }
        }
    }

    private func searchControls(proxy: ScrollViewProxy) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                TranscriptSearchBar(text: $query, isFocused: $searchFocused)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, -8)
                if searchFocused {
                    Button("Done") { searchFocused = false }
                        .accessibilityIdentifier("transcript-search-done")
                }
            }
            if !query.isEmpty {
                HStack {
                    if searching {
                        Text("Searching")
                    } else if results.matches.isEmpty {
                        Text("No Matches")
                    } else if let selectedMatch {
                        Text("Match \(selectedMatch + 1) of \(results.matches.count)")
                    } else {
                        Text("\(results.matches.count) matches")
                    }
                    Spacer()
                    Button("Previous Match", systemImage: "chevron.up") { navigate(-1, proxy: proxy) }
                        .disabled(results.matches.isEmpty)
                    Button("Next Match", systemImage: "chevron.down") { navigate(1, proxy: proxy) }
                        .disabled(results.matches.isEmpty)
                }
                .font(.caption)
                .buttonStyle(.borderless)
                .labelStyle(.iconOnly)
            }
        }
    }

    private func passage(_ index: Int, active: Int?) -> some View {
        let segment = content.segments[index]
        return Group {
            if canSeek {
                Button {
                    if store.playback.canSeekTranscript(for: episode) {
                        store.playback.seek(segment.start)
                    }
                } label: {
                    passageText(index)
                }
                .buttonStyle(.plain)
                .accessibilityHint("Seek to this passage")
                .accessibilityValue(active == index ? Text("Current passage") : Text(""))
                .accessibilityIdentifier("transcript-passage-\(index)")
            } else {
                passageText(index)
            }
        }
    }

    private func passageText(_ index: Int) -> some View {
        highlightedText(index)
            .foregroundStyle(.primary)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 3)
            .padding(.horizontal, 4)
            .contentShape(Rectangle())
    }

    private func highlightedText(_ index: Int) -> Text {
        let text = content.segments[index].text
        var result = Text("")
        var start = text.startIndex
        for matchIndex in results.byPassage[index] ?? [] {
            let range = results.matches[matchIndex].range
            let prefix = Text(String(text[start..<range.lowerBound]))
            result = Text("\(result)\(prefix)")
            let match = Text(String(text[range])).bold().underline()
                .foregroundColor(matchIndex == selectedMatch ? .accentColor : nil)
            result = Text("\(result)\(match)")
            start = range.upperBound
        }
        let suffix = Text(String(text[start...]))
        return Text("\(result)\(suffix)")
    }

    private func navigate(_ direction: Int, proxy: ScrollViewProxy) {
        guard !results.matches.isEmpty else { return }
        pauseFollowing()
        let count = results.matches.count
        let next = selectedMatch.map { ($0 + direction + count) % count } ?? (direction > 0 ? 0 : count - 1)
        selectedMatch = next
        scroll(to: results.matches[next].passage, proxy: proxy)
    }

    private func pauseFollowing() {
        guard following else { return }
        following = false
        AppLog.ui.notice("Paused transcript following")
    }

    private func scroll(to index: Int, proxy: ScrollViewProxy) {
        withAnimation(followingAnimation) {
            proxy.scrollTo(index, anchor: .center)
        }
    }
}

private struct TranscriptPassageBounds: PreferenceKey {
    static var defaultValue: [Int: Anchor<CGRect>] { [:] }

    static func reduce(value: inout [Int: Anchor<CGRect>], nextValue: () -> [Int: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, latest in latest })
    }
}

private struct TranscriptSearchBar: UIViewRepresentable {
    @Environment(\.colorScheme) private var colorScheme
    @Binding var text: String
    @Binding var isFocused: Bool

    func makeUIView(context: Context) -> UISearchBar {
        let searchBar = UISearchBar()
        searchBar.searchBarStyle = .prominent
        searchBar.backgroundImage = UIImage()
        searchBar.placeholder = String(localized: "Search Transcript")
        searchBar.autocorrectionType = .no
        searchBar.autocapitalizationType = .none
        searchBar.searchTextField.adjustsFontForContentSizeCategory = true
        searchBar.searchTextField.font = .preferredFont(forTextStyle: .body)
        searchBar.delegate = context.coordinator
        return searchBar
    }

    func updateUIView(_ searchBar: UISearchBar, context: Context) {
        context.coordinator.text = $text
        context.coordinator.isFocused = $isFocused
        searchBar.overrideUserInterfaceStyle = colorScheme == .dark ? .dark : .light
        if searchBar.text != text { searchBar.text = text }
        if !isFocused && searchBar.searchTextField.isFirstResponder {
            searchBar.searchTextField.resignFirstResponder()
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UISearchBar, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width >= 0 else { return nil }
        // SwiftUI can probe an HStack child at zero width; UISearchBar requires a usable width.
        let height = uiView.sizeThatFits(CGSize(width: max(width, 320), height: 0)).height
        return CGSize(width: width, height: height)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text, isFocused: $isFocused)
    }

    final class Coordinator: NSObject, UISearchBarDelegate {
        var text: Binding<String>
        var isFocused: Binding<Bool>

        init(text: Binding<String>, isFocused: Binding<Bool>) {
            self.text = text
            self.isFocused = isFocused
        }

        func searchBarTextDidBeginEditing(_ searchBar: UISearchBar) {
            isFocused.wrappedValue = true
            AppLog.ui.notice("Focused transcript search")
        }

        func searchBarTextDidEndEditing(_ searchBar: UISearchBar) {
            if isFocused.wrappedValue { isFocused.wrappedValue = false }
            AppLog.ui.notice("Dismissed transcript search keyboard")
        }

        func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) {
            text.wrappedValue = searchText
        }

        func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
            searchBar.searchTextField.resignFirstResponder()
        }
    }
}
