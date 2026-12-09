import SwiftUI

struct RootView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.scenePhase) private var scenePhase
    var uiTesting = false
    @State private var unavailableMessage: String?
    @State private var ineligible = false
    @State private var miniPlayerHeight: CGFloat = 66

    var body: some View {
        @Bindable var store = store
        Group {
            if ineligible && !uiTesting {
                ContentUnavailableView(Branding.name, systemImage: "apple.intelligence",
                                       description: Text(unavailableMessage ?? "An Apple Intelligence-capable iPhone is required."))
            } else {
                TabView(selection: $store.selectedTab) {
                    Tab("Queue", systemImage: "text.line.first.and.arrowtriangle.forward", value: 0) { withMiniPlayer(QueueView()) }
                    Tab("Inbox", systemImage: "tray", value: 1) { withMiniPlayer(InboxView()) }
                    Tab("Someday", systemImage: "calendar.badge.clock", value: 2) { withMiniPlayer(SomedayView()) }
                    Tab("Library", systemImage: "books.vertical", value: 3) { withMiniPlayer(LibraryView()) }
                    Tab("Settings", systemImage: "gearshape", value: 4) { withMiniPlayer(SettingsView()) }
                }
                .safeAreaInset(edge: .top, spacing: 0) {
                    if let message = unavailableMessage, !uiTesting {
                        Text(message).font(.caption).padding(10).frame(maxWidth: .infinity)
                            .background(.yellow.opacity(0.15))
                    }
                }
                .sheet(isPresented: $store.showPlayer) { PlayerView() }
            }
        }
        .alert("Unable to Complete Action", isPresented: Binding(get: { store.errorMessage != nil }, set: { if !$0 { store.errorMessage = nil } })) {
            Button("OK") { store.errorMessage = nil }
        } message: { Text(store.errorMessage ?? "") }
        .task {
            unavailableMessage = AIAvailability.message
            ineligible = AIAvailability.ineligible
            if !uiTesting && !ineligible { store.launch() }
        }
        .task {
            guard !uiTesting else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(30)) }
                catch is CancellationError { return }
                catch { store.report(error); return }
                guard scenePhase == .active else { continue }
                unavailableMessage = AIAvailability.message
                ineligible = AIAvailability.ineligible
                if unavailableMessage == nil { store.resumeAnalysis() }
            }
        }
        .onChange(of: scenePhase) { _, phase in
            guard !uiTesting else { return }
            if phase == .active {
                unavailableMessage = AIAvailability.message
                ineligible = AIAvailability.ineligible
                if !ineligible { store.foreground() }
            } else if phase == .background {
                store.persist()
                BackgroundWork.schedule()
            }
        }
        .tint(store.accentColor)
    }

    private func withMiniPlayer<Content: View>(_ content: Content) -> some View {
        content
            .contentMargins(.bottom, store.current == nil ? nil : miniPlayerHeight + 8, for: .scrollContent)
            .safeAreaBar(edge: .bottom, spacing: 0) {
                if let episode = store.current {
                    MiniPlayer(episode: episode)
                        .padding(.horizontal, 21) // Match the native tab bar's visible inset.
                        .padding(.bottom, 4)
                        .onGeometryChange(for: CGFloat.self) { geometry in
                            geometry.size.height
                        } action: { height in
                            miniPlayerHeight = height
                        }
                }
            }
    }
}

struct QueueView: View {
    @Environment(AppStore.self) private var store
    @State private var selectedEpisode: Episode?
    @State private var selectedPodcast: Podcast?

    var body: some View {
        NavigationStack {
            List {
                if let current = store.current {
                    Section("Now Playing") {
                        HStack {
                            Button { store.showPlayer = true } label: {
                                EpisodeRow(episode: current, artworkSurface: .queue, style: .queue,
                                           publishDateStyle: .queue)
                            }
                                .buttonStyle(.plain)
                            Button { store.playback.toggle() } label: {
                                Image(systemName: store.playback.playing ? "pause.fill" : "play.fill").font(.title2)
                            }
                            .buttonStyle(.borderless).accessibilityLabel(store.playback.playing ? "Pause" : "Play")
                        }
                        .contextMenu { EpisodeActions(episode: current, onGoToPodcast: { selectedPodcast = $0 }) }
                        .modifier(EpisodeSwipeActions(episode: current, section: .queue, inbox: false,
                                                      onGoToPodcast: { selectedPodcast = $0 }))
                        .episodeListRow(currentEpisode: current)
                    }
                }
                Section {
                    ForEach(store.queue) { episode in
                        Button { selectedEpisode = episode } label: {
                            EpisodeRow(episode: episode, artworkSurface: .queue, style: .queue,
                                       publishDateStyle: .queue)
                        }.buttonStyle(.plain)
                            .contextMenu { EpisodeActions(episode: episode, onGoToPodcast: { selectedPodcast = $0 }) }
                            .modifier(EpisodeSwipeActions(episode: episode, section: .queue, inbox: false,
                                                          onGoToPodcast: { selectedPodcast = $0 }))
                            .accessibilityAction(named: "Move earlier") { store.move(episode, by: -1) }
                            .accessibilityAction(named: "Move later") { store.move(episode, by: 1) }
                            .episodeListRow()
                    }
                    .onMove { store.reorder(from: $0, to: $1) }
                } header: {
                    Text("Up Next")
                } footer: {
                    if let queueRemainingTime {
                        Text(queueRemainingTime)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.top, 16)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .listRowSpacing(8)
            .navigationTitle("Queue")
            .navigationDestination(item: $selectedEpisode) { EpisodeDetail(episode: $0) }
            .navigationDestination(item: $selectedPodcast) { PodcastDetail(podcast: $0) }
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    SortToolbarButton(list: .queue, oldestFirst: store.queueOldestFirst,
                                      customOrder: store.queueUsesCustomOrder)
                    Button {
                        store.continuePlayingUpNext.toggle()
                    } label: {
                        Image(systemName: store.continuePlayingUpNext ? "play.circle.fill" : "stop.circle")
                    }
                    .accessibilityLabel("Continue Playing")
                    .accessibilityValue(store.continuePlayingUpNext ? Text("On") : Text("Off"))
                    .accessibilityIdentifier("queue-continue-playing")
                }
            }
        }
    }

    private var queueRemainingTime: String? {
        let queuedEpisodes = store.queue
        let current = store.current
        guard current != nil || !queuedEpisodes.isEmpty else { return nil }

        var totalSeconds = 0.0
        if let current {
            let playbackDuration = store.playback.duration
            let duration = playbackDuration.isFinite && playbackDuration > 0
                ? playbackDuration : current.duration
            let position = playbackDuration.isFinite && playbackDuration > 0
                ? store.playback.position : current.progress
            guard let remaining = EpisodePlaybackProgress(elapsed: position, duration: duration)?.remaining else {
                return nil
            }
            totalSeconds += remaining
        }

        for episode in queuedEpisodes {
            guard let duration = episode.duration, duration.isFinite, duration > 0 else {
                return nil
            }
            totalSeconds += duration
        }
        return TimeText.queueRemaining(totalSeconds)
    }
}

struct InboxView: View {
    @Environment(AppStore.self) private var store
    @State private var selectedPodcast: Podcast?
    @State private var selectedEpisode: Episode?
    @AppStorage(InboxDateGroupingSetting.key) private var groupInboxByDate = true

    var body: some View {
        NavigationStack {
            List {
                if groupInboxByDate {
                    ForEach(InboxDateGroup.allCases) { group in
                        let episodes = store.inbox.filter {
                            InboxDateGroup.group(for: $0.published) == group
                        }
                        if !episodes.isEmpty {
                            Section(group.title) {
                                ForEach(episodes) { episode in
                                    inboxRow(episode)
                                }
                            }
                        }
                    }
                } else {
                    ForEach(store.inbox) { episode in
                        inboxRow(episode)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .listRowSpacing(8)
            .overlay {
                if store.inbox.isEmpty {
                    ContentUnavailableView("Inbox Is Empty", systemImage: "tray",
                                           description: Text("Unplayed episodes outside Queue and Someday appear here."))
                }
            }
            .navigationTitle("Inbox")
            .navigationDestination(item: $selectedEpisode) { EpisodeDetail(episode: $0) }
            .navigationDestination(item: $selectedPodcast) { PodcastDetail(podcast: $0) }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    SortToolbarButton(list: .inbox, oldestFirst: store.inboxOldestFirst)
                }
            }
            .refreshable { await store.refreshFeeds(manual: true) }
        }
    }

    private func inboxRow(_ episode: Episode) -> some View {
        HStack(spacing: 8) {
            Button { selectedEpisode = episode } label: {
                EpisodeRow(episode: episode, artworkSurface: .inbox, style: .inbox,
                           publishDateStyle: groupInboxByDate ? .inbox : .standard)
            }
            .buttonStyle(.plain)
            Button {
                if episode.localFilename != nil { store.play(episode) }
                else { store.download(episode) }
            } label: {
                InboxEpisodeActionGlyph(
                    isDownloaded: episode.localFilename != nil,
                    isDownloading: episode.downloadState == "Downloading",
                    progress: episode.downloadProgress
                )
            }
            .buttonStyle(.plain)
            .foregroundStyle(.tint)
            .accessibilityLabel(
                episode.localFilename != nil ? "Play episode" :
                    episode.downloadState == "Downloading" ? "Downloading episode" : "Download episode"
            )
            .disabled(episode.localFilename == nil && episode.downloadState == "Downloading")
        }
        .contextMenu { EpisodeActions(episode: episode, inbox: true, onGoToPodcast: { selectedPodcast = $0 }) }
        .modifier(EpisodeSwipeActions(episode: episode, section: .inbox, inbox: true,
                                      onGoToPodcast: { selectedPodcast = $0 }))
        .episodeListRow()
    }
}

struct SomedayView: View {
    @Environment(AppStore.self) private var store
    @State private var selectedEpisode: Episode?
    @State private var selectedPodcast: Podcast?

    var body: some View {
        NavigationStack {
            List(store.someday) { episode in
                Button { selectedEpisode = episode } label: {
                    EpisodeRow(episode: episode, artworkSurface: .someday, style: .queue)
                }
                .buttonStyle(.plain)
                .contextMenu { EpisodeActions(episode: episode, onGoToPodcast: { selectedPodcast = $0 }) }
                .modifier(EpisodeSwipeActions(episode: episode, section: .someday, inbox: false,
                                              onGoToPodcast: { selectedPodcast = $0 }))
                .episodeListRow()
            }
            .listStyle(.insetGrouped)
            .listRowSpacing(8)
            .overlay {
                if store.someday.isEmpty {
                    ContentUnavailableView("Someday Is Empty", systemImage: "calendar.badge.clock",
                                           description: Text("Move episodes here to save them for later."))
                }
            }
            .navigationTitle("Someday")
            .navigationDestination(item: $selectedEpisode) { EpisodeDetail(episode: $0) }
            .navigationDestination(item: $selectedPodcast) { PodcastDetail(podcast: $0) }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    SortToolbarButton(list: .someday, oldestFirst: store.somedayOldestFirst)
                }
            }
        }
    }
}

private struct SortToolbarButton: View {
    @Environment(AppStore.self) private var store
    let list: EpisodeList
    let oldestFirst: Bool
    var customOrder = false

    var body: some View {
        Button {
            store.toggleSort(for: list)
        } label: {
            Image(systemName: customOrder ? "arrow.up.arrow.down" : oldestFirst ? "arrow.up" : "arrow.down")
        }
        .accessibilityLabel("Sort")
        .accessibilityValue(customOrder ? Text("Custom Order") : oldestFirst ? Text("Oldest First") : Text("Newest First"))
        .accessibilityIdentifier("sort-\(list.rawValue)")
    }
}

private struct InboxEpisodeActionGlyph: View {
    let isDownloaded: Bool
    let isDownloading: Bool
    let progress: Double

    private var fraction: CGFloat {
        if isDownloaded { return 1 }
        guard isDownloading, progress.isFinite else { return 0 }
        return CGFloat(min(max(progress, 0), 1))
    }

    var body: some View {
        ZStack {
            Circle()
                .stroke(style: StrokeStyle(lineWidth: 2))
                .foregroundStyle(.tint.opacity(isDownloading ? 0.25 : 1))
            Circle()
                .trim(from: 0, to: fraction)
                .stroke(style: StrokeStyle(lineWidth: 2, lineCap: fraction == 1 ? .butt : .round))
                .foregroundStyle(.tint)
                .rotationEffect(.degrees(-90))
            Image(systemName: isDownloaded ? "play.fill" : "arrow.down")
                .font(.system(size: 15, weight: isDownloaded ? .light : .black))
                .foregroundStyle(.tint)
        }
        .frame(width: 24, height: 24)
        .frame(width: 44, height: 44)
        .animation(.linear(duration: 0.2), value: fraction)
    }
}

private extension View {
    func episodeListRow(currentEpisode: Episode? = nil) -> some View {
        listRowSeparator(.hidden)
            .listRowBackground(EpisodeListRowBackground(currentEpisode: currentEpisode))
    }
}

private struct EpisodeListRowBackground: View {
    @Environment(AppStore.self) private var store
    let currentEpisode: Episode?

    var body: some View {
        RoundedRectangle(cornerRadius: 20)
            .fill(Color(uiColor: .secondarySystemGroupedBackground))
            .overlay {
                if let currentEpisode, let fraction = store.playback.progress(for: currentEpisode)?.fraction, fraction > 0 {
                    GeometryReader { geometry in
                        RoundedRectangle(cornerRadius: 6)
                            .fill(store.backgroundAccentColor)
                            .frame(width: geometry.size.width * fraction)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 16))
                    .padding(4)
                    .accessibilityHidden(true)
                }
            }
    }
}
