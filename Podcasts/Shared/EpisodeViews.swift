import SwiftUI
import WebKit

struct PodcastArtwork: View {
    @Environment(AppStore.self) private var store
    @Environment(\.displayScale) private var displayScale
    var url: String?
    var size: CGFloat
    @State private var loaded: UIImage?
    @State private var loadedKey: String?
    @State private var failedKey: String?

    var body: some View {
        let source = url.flatMap(URL.init(string:))
        let pixelSize = ArtworkCache.pixelSize(for: size, scale: displayScale)
        let key = source.map { ArtworkCache.key($0, pixelSize: pixelSize) }
        Group {
            if let url, let image = store.refreshedArtwork[url] {
                Image(uiImage: image).resizable().scaledToFill()
            } else if let image = (loadedKey == key ? loaded : nil)
                        ?? source.flatMap({ ArtworkCache.shared.cachedImage(for: $0, pixelSize: pixelSize) }) {
                Image(uiImage: image).resizable().scaledToFill()
            } else if key != nil && failedKey == key {
                Image(systemName: "photo.badge.exclamationmark").resizable().scaledToFit().padding(size / 4).foregroundStyle(.secondary)
            } else {
                Image(systemName: "mic.fill").resizable().scaledToFit().padding(size / 4).foregroundStyle(.tint)
            }
        }
        .task(id: key) {
            guard let source, let key, loadedKey != key,
                  ArtworkCache.shared.cachedImage(for: source, pixelSize: pixelSize) == nil else { return }
            if let image = await ArtworkCache.shared.image(for: source, pixelSize: pixelSize) {
                loaded = image
                loadedKey = key
            } else if !Task.isCancelled {
                failedKey = key
            }
        }
        .frame(width: size, height: size)
        .background(.quaternary)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.08))
        .accessibilityHidden(true)
    }
}

struct EpisodeRow: View {
    enum Style { case compact, inbox, queue }
    static let listInsets = EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16)

    @Environment(AppStore.self) private var store
    @ScaledMetric(relativeTo: .headline) private var textHeight: CGFloat = 104
    let episode: Episode
    var style: Style = .compact
    var showsArtwork = true

    var body: some View {
        let podcast = store.podcast(for: episode)
        HStack(spacing: 12) {
            if showsArtwork { PodcastArtwork(url: podcast?.artworkURL, size: 56) }
            VStack(alignment: .leading, spacing: 4) {
                if style == .compact {
                    Text(episode.title).font(.headline).lineLimit(2).truncationMode(.tail)
                    Text(TimeText.remaining(episode)).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    Text(podcast?.title ?? "Podcast").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                } else {
                    Text(podcast?.title ?? "Podcast").font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    Text(episode.title).font(.headline.bold()).lineLimit(2).truncationMode(.tail)
                    Text(metadata).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                if style == .compact &&
                    (episode.downloadState == "Downloading" || episode.localFilename != nil || episode.placement == .history) {
                    HStack {
                        if episode.downloadState == "Downloading" {
                            ProgressView(value: episode.downloadProgress).accessibilityLabel("Downloading")
                        } else if episode.localFilename != nil {
                            Label("Downloaded", systemImage: "arrow.down.circle.fill").font(.caption2).foregroundStyle(.secondary)
                        }
                        if episode.placement == .history {
                            Text(episode.played ? "Played" : "Archived").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .lineLimit(1)
                }
            }
            .frame(height: textHeight, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }

    private var metadata: String {
        let published = episode.published == .distantPast
            ? "Publish date unknown"
            : episode.published.formatted(date: .abbreviated, time: .omitted)
        let duration = TimeText.listDuration(episode)
        if style == .inbox, let size = episode.fileSize, size > 0 {
            return "\(published) • \(duration) • \(FileSizeText.format(size))"
        }
        return "\(published) • \(duration)"
    }
}

enum EpisodeSwipeSection: String, CaseIterable, Identifiable {
    case queue, inbox, someday, library
    var id: String { rawValue }
    var title: LocalizedStringKey {
        switch self {
        case .queue: "Queue"
        case .inbox: "Inbox"
        case .someday: "Someday"
        case .library: "Library"
        }
    }

    var actions: [EpisodeAction] {
        EpisodeAction.allCases.filter { action in
            switch action {
            case .goToPodcast: self != .library
            case .download: self == .inbox || self == .library
            case .moveToInbox: self != .inbox
            default: true
            }
        }
    }
}

enum EpisodeSwipeGesture: String, CaseIterable, Identifiable {
    case longRight, shortRight, longLeft, shortLeft
    var id: String { rawValue }
    var title: LocalizedStringKey {
        switch self {
        case .longRight: "Long Swipe Right"
        case .shortRight: "Short Swipe Right"
        case .longLeft: "Long Swipe Left"
        case .shortLeft: "Short Swipe Left"
        }
    }
}

enum EpisodeAction: String, CaseIterable, Identifiable {
    case goToPodcast, download, play, playNext, playLast, archive, moveToInbox, moveToSomeday
    case markUnplayed, markPlayed, generateChapters

    var id: String { rawValue }
    var title: LocalizedStringKey {
        switch self {
        case .goToPodcast: "Go to Podcast"
        case .download: "Download"
        case .play: "Play"
        case .playNext: "Play Next"
        case .playLast: "Play Last"
        case .archive: "Archive"
        case .moveToInbox: "Move to Inbox"
        case .moveToSomeday: "Move to Someday"
        case .markUnplayed: "Mark as Unplayed"
        case .markPlayed: "Mark as Played"
        case .generateChapters: "Generate or Regenerate Chapters"
        }
    }

    func title(for episode: Episode) -> LocalizedStringKey {
        if self == .generateChapters {
            return episode.chapters.isEmpty ? "Generate Chapters" : "Regenerate Chapters"
        }
        return title
    }

    var systemImage: String {
        switch self {
        case .goToPodcast: "mic"
        case .download: "arrow.down.circle"
        case .play: "play.fill"
        case .playNext: "text.line.first.and.arrowtriangle.forward"
        case .playLast: "text.line.last.and.arrowtriangle.forward"
        case .archive: "archivebox"
        case .moveToInbox: "tray"
        case .moveToSomeday: "tray.2"
        case .markUnplayed: "circle"
        case .markPlayed: "checkmark.circle"
        case .generateChapters: "sparkles"
        }
    }

    @MainActor func isVisible(for episode: Episode, inbox: Bool, canGoToPodcast: Bool) -> Bool {
        switch self {
        case .goToPodcast: canGoToPodcast
        case .download: inbox
        case .moveToInbox: !inbox
        case .markUnplayed: episode.played
        case .markPlayed: !episode.played
        default: true
        }
    }

    @MainActor func isEnabled(for episode: Episode) -> Bool {
        switch self {
        case .download: episode.localFilename == nil && episode.downloadState != "Downloading"
        case .playNext, .playLast: episode.placement != .current
        case .moveToSomeday: episode.placement != .someday
        case .generateChapters: !episode.pendingGeneration
        default: true
        }
    }

    @MainActor func perform(_ episode: Episode, store: AppStore, inbox: Bool,
                            onGoToPodcast: ((Podcast) -> Void)?) {
        let podcast = store.podcast(for: episode)
        guard isVisible(for: episode, inbox: inbox, canGoToPodcast: onGoToPodcast != nil && podcast != nil),
              isEnabled(for: episode) else { return }
        switch self {
        case .goToPodcast:
            if let podcast { onGoToPodcast?(podcast) }
        case .download: store.download(episode)
        case .play: store.play(episode)
        case .playNext: store.enqueue(episode, first: true)
        case .playLast: store.enqueue(episode, first: false)
        case .archive: store.archive(episode)
        case .moveToInbox: store.moveToInbox(episode)
        case .moveToSomeday: store.moveToSomeday(episode)
        case .markUnplayed: store.markUnplayed(episode)
        case .markPlayed: store.archive(episode, played: true)
        case .generateChapters: store.generate(episode)
        }
    }
}

struct EpisodeActions: View {
    @Environment(AppStore.self) private var store
    let episode: Episode
    var inbox: Bool = false
    var onGoToPodcast: ((Podcast) -> Void)?

    var body: some View {
        ForEach(EpisodeAction.allCases) { action in
            if action.isVisible(for: episode, inbox: inbox,
                                canGoToPodcast: onGoToPodcast != nil && store.podcast(for: episode) != nil) {
                Button {
                    action.perform(episode, store: store, inbox: inbox, onGoToPodcast: onGoToPodcast)
                } label: {
                    Label(action.title(for: episode), systemImage: action.systemImage)
                }
                .disabled(!action.isEnabled(for: episode))
            }
        }
    }
}

struct EpisodeSwipePair {
    let long: EpisodeAction?
    let short: EpisodeAction?
    var allowsFullSwipe: Bool { long != nil }
    var buttons: [EpisodeAction] { [long, short].compactMap { $0 } }
}

struct EpisodeSwipeActions: ViewModifier {
    @Environment(AppStore.self) private var store
    let episode: Episode
    let section: EpisodeSwipeSection
    let inbox: Bool
    var onGoToPodcast: ((Podcast) -> Void)?

    private func available(_ gesture: EpisodeSwipeGesture) -> EpisodeAction? {
        guard let action = store.swipeAction(section: section, gesture: gesture),
              action.isVisible(for: episode, inbox: inbox,
                               canGoToPodcast: onGoToPodcast != nil && store.podcast(for: episode) != nil),
              action.isEnabled(for: episode) else { return nil }
        return action
    }

    private func button(_ action: EpisodeAction) -> some View {
        Button {
            action.perform(episode, store: store, inbox: inbox, onGoToPodcast: onGoToPodcast)
        } label: {
            Label(action.title(for: episode), systemImage: action.systemImage)
        }
    }

    func body(content: Content) -> some View {
        let right = EpisodeSwipePair(long: available(.longRight), short: available(.shortRight))
        let left = EpisodeSwipePair(long: available(.longLeft), short: available(.shortLeft))
        content
            .swipeActions(edge: .leading, allowsFullSwipe: right.allowsFullSwipe) {
                ForEach(Array(right.buttons.enumerated()), id: \.offset) { _, action in button(action) }
            }
            .swipeActions(edge: .trailing, allowsFullSwipe: left.allowsFullSwipe) {
                ForEach(Array(left.buttons.enumerated()), id: \.offset) { _, action in button(action) }
            }
    }
}

struct AnalysisStatus: View {
    @Environment(AppStore.self) private var store
    let episode: Episode
    /// Hides the idle "Not generated" state and the initial "Generate Chapters" action.
    var compact = false
    var episodePage = false
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if episode.pendingGeneration { ProgressView(episode.analysisState) }
            else if !(compact && episode.analysisState == "Not generated") &&
                        !(episodePage && episode.analysisState == "Chapters ready") {
                Text(episode.analysisState).font(.subheadline).foregroundStyle(.secondary)
            }
            if let error = episode.analysisError { Text(error).font(.caption).foregroundStyle(.red) }
            if !episode.pendingGeneration {
                let retryDeclined = episode.analysisState == "Partially classified" || episode.analysisState == "No sections classified"
                if retryDeclined || (episodePage && episode.chapters.isEmpty) ||
                    (!episodePage && (!episode.chapters.isEmpty || !compact)) {
                    let title = retryDeclined ? "Retry Unclassified Sections" : (episode.chapters.isEmpty ? "Generate Chapters" : "Regenerate Chapters")
                    Button(title, systemImage: "sparkles") {
                        store.generate(episode)
                    }
                }
            }
            if episode.downloadState == "Downloading" {
                Button("Cancel Download", role: .destructive) { store.cancelDownload(episode) }
            }
        }
    }
}

struct ChapterPlaybackState {
    private let position: Double?
    private let currentID: Chapter.ID?

    init(chapters: [ChapterGroup], position: Double?) {
        let position = position.flatMap { $0.isFinite ? $0 : nil }
        self.position = position
        self.currentID = position.flatMap { time in
            chapters.last(where: { $0.start <= time && time < $0.end })?.id
        }
    }

    func isPast(_ chapter: ChapterGroup) -> Bool {
        position.map { chapter.end <= $0 } ?? false
    }

    func isCurrent(_ chapter: ChapterGroup) -> Bool {
        currentID == chapter.id
    }

    func progress(for chapter: ChapterGroup) -> Double {
        guard let position, chapter.start.isFinite, chapter.end.isFinite,
              chapter.end > chapter.start else { return 0 }
        return min(max((position - chapter.start) / (chapter.end - chapter.start), 0), 1)
    }
}

struct ChapterSelectionRow: View {
    @Environment(AppStore.self) private var store
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    let episode: Episode
    let chapter: ChapterGroup
    var replayOnTitleTap = false
    var playbackState: ChapterPlaybackState?

    var body: some View {
        let canReplay = replayOnTitleTap && store.playback.canUseTimeline(for: episode)
        let isPastPlayhead = replayOnTitleTap && (playbackState?.isPast(chapter) ?? false)
        let isCurrentChapter = replayOnTitleTap && (playbackState?.isCurrent(chapter) ?? false)
        let progress = playbackState?.progress(for: chapter) ?? 0
        let dimmedOpacity = colorSchemeContrast == .increased ? 0.85 : 0.65

        HStack(spacing: 0) {
            if replayOnTitleTap {
                inclusionButton { selectionIcon }
                    .accessibilityLabel("Include \(chapter.displayTitle)")
                Button { store.playback.seek(to: chapter, in: episode) } label: {
                    chapterLabel
                }
                .buttonStyle(.plain)
                .disabled(!canReplay)
                .accessibilityValue(isCurrentChapter ? "Current chapter" : (isPastPlayhead ? "Before the playhead" : ""))
                .accessibilityHint("Plays this chapter once without changing your selection.")
            } else {
                inclusionButton {
                    HStack(spacing: 0) {
                        selectionIcon
                            .accessibilityHidden(true)
                        chapterLabel
                    }
                    .contentShape(Capsule())
                }
            }
        }
        .font(.subheadline)
        .background {
            if progress > 0 {
                GeometryReader { geometry in
                    RoundedRectangle(cornerRadius: 6)
                        .fill(Color.accentColor.opacity(0.16))
                        .frame(width: geometry.size.width * progress)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .clipShape(Capsule())
                .padding(4)
                .accessibilityHidden(true)
                .allowsHitTesting(false)
            }
        }
        .background(.quaternary, in: Capsule())
        .overlay {
            if isCurrentChapter {
                Capsule().strokeBorder(store.accentColor, lineWidth: 2)
                    .allowsHitTesting(false)
            }
        }
        .opacity(isPastPlayhead ? dimmedOpacity : 1)
    }

    private var selectionIcon: some View {
        Image(systemName: chapter.isIncluded ? "checkmark.circle.fill" : "circle")
            .foregroundStyle(chapter.isIncluded ? Color.accentColor : Color.secondary)
            .padding(.leading, 12)
            .padding(.trailing, 10)
            .frame(minWidth: 44, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
    }

    private var chapterLabel: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text(chapter.displayTitle)
                if chapter.containsUnclassifiedSpeech {
                    Text("Includes unclassified speech")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 4)
            Text("\(TimeText.clock(chapter.start)) – \(TimeText.clock(chapter.end))")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .padding(.trailing, 12)
        .frame(maxWidth: .infinity, minHeight: 44)
        .contentShape(Rectangle())
    }

    private func inclusionButton<Label: View>(@ViewBuilder label: () -> Label) -> some View {
        Button {
            store.setChapterIncluded(!chapter.isIncluded, group: chapter, in: episode)
        } label: { label() }
        .buttonStyle(.plain)
        .disabled(chapter.kind == .content &&
                  (episode.analysisMediaID == nil || episode.savedTranscriptMediaID != episode.analysisMediaID ||
                   episode.savedTranscript.isEmpty))
        .accessibilityValue(chapter.isIncluded ? "Included" : "Excluded")
        .accessibilityHint("Double-tap to change whether this chapter plays.")
    }
}

struct EpisodeDetail: View {
    @Environment(AppStore.self) private var store
    let episode: Episode
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack {
                    Spacer()
                    PodcastArtwork(url: store.podcast(for: episode)?.artworkURL, size: 240)
                    Spacer()
                }
                Text(store.podcast(for: episode)?.title ?? "").font(.headline).foregroundStyle(.tint)
                Text(episode.title).font(.title2.bold())
                HStack {
                    Text(episode.published == .distantPast ? "Publish date unknown" : episode.published.formatted(date: .abbreviated, time: .omitted))
                    Text(episode.duration.map(TimeText.clock) ?? "Duration unknown")
                }.font(.subheadline).foregroundStyle(.secondary)
                HStack {
                    Button("Play", systemImage: "play.fill") { store.play(episode) }.buttonStyle(.borderedProminent)
                    Menu { EpisodeActions(episode: episode, inbox: episode.placement == .history || episode.placement == .inbox) }
                        label: { Image(systemName: "ellipsis.circle").font(.title) }
                        .accessibilityLabel("Episode actions")
                }
                AnalysisStatus(episode: episode, episodePage: true)
                if !episode.chapters.isEmpty {
                    let chapters = ChapterGroup.groups(for: episode.chapters)
                    let position = store.current?.id == episode.id && store.playback.canUseTimeline(for: episode)
                        ? store.playback.position : nil
                    let playbackState = ChapterPlaybackState(chapters: chapters, position: position)
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text("Chapters").font(.headline)
                            Spacer()
                            NavigationLink("Manage") {
                                ChaptersView(episode: episode)
                            }.font(.subheadline)
                        }
                        ForEach(chapters) { chapter in
                            ChapterSelectionRow(episode: episode, chapter: chapter, playbackState: playbackState)
                        }
                        if episode.analysisMediaID == nil || episode.savedTranscriptMediaID != episode.analysisMediaID ||
                            episode.savedTranscript.isEmpty {
                            Text("A matching transcript is required to exclude editorial chapters.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                Divider()
                Text("Show Notes").font(.headline)
                ShowNotes(html: episode.notes).frame(minHeight: 300)
            }.padding()
        }
        .navigationTitle("Episode")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct ShowNotes: UIViewRepresentable {
    let html: String
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.isOpaque = false
        view.backgroundColor = .clear
        return view
    }
    func updateUIView(_ view: WKWebView, context: Context) {
        guard context.coordinator.lastHTML != html else { return }
        context.coordinator.lastHTML = html
        view.loadHTMLString("""
        <!doctype html><html><head><meta name="viewport" content="width=device-width,initial-scale=1">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'">
        <style>:root{color-scheme:light dark}body{font:-apple-system-body;margin:0;overflow-wrap:anywhere}a{color:#3983df}</style>
        </head><body>\(html)</body></html>
        """, baseURL: nil)
    }
    final class Coordinator: NSObject, WKNavigationDelegate {
        var lastHTML: String?
        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if navigationAction.navigationType == .linkActivated {
                if let url = navigationAction.request.url, url.scheme == "https" { UIApplication.shared.open(url) }
                decisionHandler(.cancel)
            } else {
                decisionHandler(navigationAction.request.url?.scheme == "about" ? .allow : .cancel)
            }
        }
    }
}
