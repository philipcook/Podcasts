import SwiftUI

struct RootView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.scenePhase) private var scenePhase
    var uiTesting = false
    @State private var miniPlayerHeight: CGFloat = 66

    var body: some View {
        @Bindable var store = store
        Group {
                TabView(selection: $store.selectedTab) {
                    Tab("Queue", systemImage: "text.line.first.and.arrowtriangle.forward", value: 0) { withMiniPlayer(QueueView()) }
                    Tab("Inbox", systemImage: store.inbox.isEmpty ? "tray" : "tray.full.fill", value: 1) { withMiniPlayer(InboxView()) }
                    Tab("Someday", systemImage: "calendar.badge.clock", value: 2) { withMiniPlayer(SomedayView()) }
                    Tab("Library", systemImage: "books.vertical", value: 3) { withMiniPlayer(LibraryView()) }
                    Tab("Settings", systemImage: "gearshape", value: 4) { withMiniPlayer(SettingsView()) }
                }
                .safeAreaInset(edge: .top, spacing: 0) {
                    if let message = store.playbackMessage {
                        HStack {
                            Text(message).font(.caption)
                            Spacer()
                            Button("Dismiss") { store.playbackMessage = nil }
                        }.padding(.horizontal)
                    }

                }
                .sheet(isPresented: $store.showPlayer) { PlayerView() }
                .sheet(item: $store.subscriptionSheet) { request in
                    if let url = request.url {
                        SubscriptionPreview(url: url).id(request.id)
                    } else {
                        SearchView()
                    }
                }
        }
        .alert("Unable to Complete Action", isPresented: Binding(get: { store.errorMessage != nil }, set: { if !$0 { store.errorMessage = nil } })) {
            Button("OK") { store.errorMessage = nil }
        } message: { Text(store.errorMessage ?? "") }
        .task {
            if !uiTesting { store.launch() }
        }
        .task {
            guard !uiTesting else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(30)) }
                catch is CancellationError { return }
                catch { store.report(error); return }
                guard scenePhase == .active else { continue }
                store.dispatchShortcutChapters()
                if AIAvailability.message == nil { store.resumeAnalysis() }
            }
        }
        .task(id: scenePhase) {
            guard !uiTesting, scenePhase == .active else { return }
            await ChapterAutomation.cleanUpDeliveredNotifications()
        }
        .onChange(of: scenePhase) { _, phase in
            guard !uiTesting else { return }
            if phase == .active {
                store.foreground()
            } else if phase == .background {
                store.finishInteractionWork()
                store.persist()
                BackgroundWork.schedule()
            }
        }
        .accentColor(store.accentColor)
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
        let queuedEpisodes = store.queue
        NavigationStack {
            List {
                if let current = store.current {
                    Section("Now Playing") {
                        Button { store.showPlayer = true } label: {
                            EpisodeRow(episode: current, artworkSurface: .queue, style: .queue,
                                       publishDateStyle: .queue)
                        }
                        .buttonStyle(.plain)
                        .contextMenu { EpisodeActions(episode: current, onGoToPodcast: { selectedPodcast = $0 }) }
                        .modifier(EpisodeSwipeActions(episode: current, section: .queue, inbox: false,
                                                      onGoToPodcast: { selectedPodcast = $0 }))
                        .episodeListRow(currentEpisode: current)
                    }
                }
                Section {
                    ForEach(queuedEpisodes) { episode in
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
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Up Next")
                        QueueRemainingTime(current: store.current, queuedEpisodes: queuedEpisodes)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .listRowSpacing(8)
            .navigationTitle("Queue")
            .navigationDestination(item: $selectedEpisode) { EpisodeDetail(episode: $0) }
            .navigationDestination(item: $selectedPodcast) { PodcastDetail(podcast: $0) }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    SortToolbarButton(list: .queue, oldestFirst: store.queueOldestFirst,
                                      customOrder: store.queueUsesCustomOrder)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    PlaybackToolbarButton()
                }
            }
        }
    }
}

private struct QueueRemainingTime: View {
    @Environment(AppStore.self) private var store
    let current: Episode?
    let queuedEpisodes: [Episode]

    var body: some View {
        if let remainingTime {
            Text(remainingTime)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .textCase(nil)
        }
    }

    private var remainingTime: String? {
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
    @AppStorage(InboxDateGroupingSetting.key) private var groupInboxByDate = true

    var body: some View {
        @Bindable var store = store
        let inboxEpisodes = store.inbox
        let groupedEpisodes = groupInboxByDate
            ? Dictionary(grouping: inboxEpisodes) { InboxDateGroup.group(for: $0.published) }
            : [:]
        NavigationStack(path: $store.inboxPath) {
            List {
                if groupInboxByDate {
                    ForEach(InboxDateGroup.allCases) { group in
                        let episodes = groupedEpisodes[group] ?? []
                        if !episodes.isEmpty {
                            Section(group.title) {
                                ForEach(episodes) { episode in
                                    inboxRow(episode)
                                }
                            }
                        }
                    }
                } else {
                    ForEach(inboxEpisodes) { episode in
                        inboxRow(episode)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .listRowSpacing(8)
            .overlay {
                if inboxEpisodes.isEmpty {
                    ContentUnavailableView("Inbox Is Empty", systemImage: "tray",
                                           description: Text("Unplayed episodes outside Queue and Someday appear here."))
                }
            }
            .safeAreaInset(edge: .top) {
                if let message = store.refreshMessage {
                    HStack {
                        Text(message).font(.caption)
                        Spacer()
                        Button("Dismiss") { store.refreshMessage = nil }
                    }.padding(.horizontal)
                }
            }
            .navigationTitle("Inbox")
            .navigationDestination(for: AppStore.InboxRoute.self) { route in
                switch route {
                case .episode(let id):
                    if let episode = store.episode(withID: id) { EpisodeDetail(episode: episode) }
                case .podcast(let id):
                    if let podcast = store.podcasts.first(where: { $0.id == id }) { PodcastDetail(podcast: podcast) }
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    SortToolbarButton(list: .inbox, oldestFirst: store.inboxOldestFirst)
                }
            }
            .refreshable { await store.refreshFeeds(manual: true) }
        }
    }

    private func inboxRow(_ episode: Episode) -> some View {
        Button { store.inboxPath.append(.episode(episode.id)) } label: {
            EpisodeRow(episode: episode, artworkSurface: .inbox, style: .inbox,
                       publishDateStyle: groupInboxByDate ? .inbox : .standard)
        }
        .buttonStyle(.plain)
        .contextMenu { EpisodeActions(episode: episode, inbox: true, onGoToPodcast: { store.inboxPath.append(.podcast($0.id)) }) }
        .modifier(EpisodeSwipeActions(episode: episode, section: .inbox, inbox: true,
                                      onGoToPodcast: { store.inboxPath.append(.podcast($0.id)) }))
        .episodeListRow()
    }
}

struct SomedayView: View {
    @Environment(AppStore.self) private var store
    @State private var selectedEpisode: Episode?
    @State private var selectedPodcast: Podcast?
    @AppStorage(SomedayPodcastGroupingSetting.key) private var groupSomedayByPodcast = false

    var body: some View {
        NavigationStack {
            List {
                if groupSomedayByPodcast {
                    ForEach(PodcastEpisodeGroup.groups(episodes: store.someday, podcasts: store.podcasts)) { group in
                        Section(group.title) {
                            ForEach(group.episodes) { episode in
                                somedayRow(episode)
                            }
                        }
                    }
                } else {
                    ForEach(store.someday) { episode in
                        somedayRow(episode)
                    }
                }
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
                    Button {
                        groupSomedayByPodcast.toggle()
                        AppLog.ui.notice(
                            "Someday grouped by podcast: \(self.groupSomedayByPodcast, privacy: .public)"
                        )
                    } label: {
                        Image(systemName: groupSomedayByPodcast ? "square.stack.3d.up.fill" : "square.stack.3d.up")
                    }
                    .accessibilityLabel("Group by Podcast")
                    .accessibilityValue(groupSomedayByPodcast ? Text("On") : Text("Off"))
                    .accessibilityIdentifier("group-someday-by-podcast")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    SortToolbarButton(list: .someday, oldestFirst: store.somedayOldestFirst)
                }
            }
        }
    }

    private func somedayRow(_ episode: Episode) -> some View {
        Button { selectedEpisode = episode } label: {
            EpisodeRow(episode: episode, artworkSurface: .someday, style: .queue)
        }
        .buttonStyle(.plain)
        .contextMenu { EpisodeActions(episode: episode, onGoToPodcast: { selectedPodcast = $0 }) }
        .modifier(EpisodeSwipeActions(episode: episode, section: .someday, inbox: false,
                                      onGoToPodcast: { selectedPodcast = $0 }))
        .episodeListRow()
    }
}

private struct SortToolbarButton: View {
    @Environment(AppStore.self) private var store
    let list: EpisodeList
    let oldestFirst: Bool
    var customOrder = false

    var body: some View {
        Menu {
            sortOption("Oldest First", selected: !customOrder && oldestFirst) {
                store.setSort(for: list, oldestFirst: true)
            }
            sortOption("Newest First", selected: !oldestFirst && !customOrder) {
                store.setSort(for: list, oldestFirst: false)
            }
            if list == .queue {
                sortOption("Manual", selected: customOrder) {
                    store.useManualQueueOrder()
                }
            }
        } label: {
            Image(systemName: "arrow.up.arrow.down")
        }
        .accessibilityLabel("Sort By")
        .accessibilityValue(customOrder ? Text("Manual") : oldestFirst ? Text("Oldest First") : Text("Newest First"))
        .accessibilityIdentifier("sort-\(list.rawValue)")
    }

    private func sortOption(_ title: LocalizedStringKey, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            if selected {
                Label(title, systemImage: "checkmark")
            } else {
                Text(title)
            }
        }
    }
}

private struct PlaybackToolbarButton: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        Button {
            store.playback.toggle()
        } label: {
            Image(systemName: store.playback.playing ? "pause.fill" : "play.fill")
        }
        .disabled(store.current == nil)
        .accessibilityLabel(store.playback.playing ? "Pause" : "Play")
        .accessibilityIdentifier("toolbar-play-pause")
    }
}

private extension View {
    func episodeListRow(currentEpisode: Episode? = nil) -> some View {
        listRowSeparator(.hidden)
            .episodeRowInsets()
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
                        Rectangle()
                            .fill(store.backgroundAccentColor)
                            .frame(width: geometry.size.width * fraction)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 20))
                    .accessibilityHidden(true)
                }
            }
    }
}
