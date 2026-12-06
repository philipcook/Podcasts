import SwiftUI

struct RootView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.scenePhase) private var scenePhase
    var uiTesting = false
    @State private var unavailableMessage: String?
    @State private var ineligible = false

    var body: some View {
        @Bindable var store = store
        Group {
            if ineligible && !uiTesting {
                ContentUnavailableView(Branding.name, systemImage: "apple.intelligence",
                                       description: Text(unavailableMessage ?? "An Apple Intelligence-capable iPhone is required."))
            } else {
                TabView(selection: $store.selectedTab) {
                    Tab("Queue", systemImage: "text.line.first.and.arrowtriangle.forward", value: 0) { QueueView() }
                    Tab("Inbox", systemImage: "tray", value: 1) { InboxView() }
                    Tab("Library", systemImage: "books.vertical", value: 2) { LibraryView() }
                    Tab("Search", systemImage: "magnifyingglass", value: 3) { SearchView() }
                    Tab("Settings", systemImage: "gearshape", value: 4) { SettingsView() }
                }
                .modifier(MiniPlayerAccessory(episode: store.current))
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
    }
}

private struct MiniPlayerAccessory: ViewModifier {
    let episode: Episode?

    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 26.1, *) {
            content.tabViewBottomAccessory(isEnabled: episode != nil) {
                if let episode {
                    MiniPlayer(episode: episode)
                }
            }
        } else if let episode {
            content.tabViewBottomAccessory {
                MiniPlayer(episode: episode)
            }
        } else {
            content
        }
    }
}

struct QueueView: View {
    @Environment(AppStore.self) private var store
    @State private var detail: Episode?
    @State private var selectedPodcast: Podcast?

    var body: some View {
        NavigationStack {
            List {
                if let current = store.current {
                    Section("Now Playing") {
                        HStack {
                            Button { store.showPlayer = true } label: { EpisodeRow(episode: current, style: .queue) }
                                .buttonStyle(.plain)
                            Button { store.playback.toggle() } label: {
                                Image(systemName: store.playback.playing ? "pause.fill" : "play.fill").font(.title2)
                            }
                            .buttonStyle(.borderless).accessibilityLabel(store.playback.playing ? "Pause" : "Play")
                        }
                        .contextMenu { EpisodeActions(episode: current, onGoToPodcast: { selectedPodcast = $0 }) }
                        .episodeListRow(currentEpisode: current)
                    }
                }
                Section("Up Next") {
                    ForEach(store.queue) { episode in
                        Button { detail = episode } label: { EpisodeRow(episode: episode, style: .queue) }.buttonStyle(.plain)
                            .contextMenu { EpisodeActions(episode: episode, onGoToPodcast: { selectedPodcast = $0 }) }
                            .accessibilityAction(named: "Move earlier") { store.move(episode, by: -1) }
                            .accessibilityAction(named: "Move later") { store.move(episode, by: 1) }
                            .episodeListRow()
                    }
                    .onMove { store.reorder(from: $0, to: $1) }
                }
            }
            .listStyle(.insetGrouped)
            .listRowSpacing(8)
            .environment(\.editMode, .constant(.active))
            .navigationTitle("Queue")
            .navigationDestination(item: $selectedPodcast) { PodcastDetail(podcast: $0) }
            .sheet(item: $detail) { episode in
                NavigationStack { EpisodeDetail(episode: episode).toolbar { Button("Done") { detail = nil } } }
            }
        }
    }
}

struct InboxView: View {
    @Environment(AppStore.self) private var store
    @State private var selectedPodcast: Podcast?

    var body: some View {
        NavigationStack {
            List(store.inbox) { episode in
                NavigationLink { EpisodeDetail(episode: episode) } label: { EpisodeRow(episode: episode, style: .inbox) }
                    .contextMenu { EpisodeActions(episode: episode, inbox: true, onGoToPodcast: { selectedPodcast = $0 }) }
                    .episodeListRow()
            }
            .listStyle(.insetGrouped)
            .listRowSpacing(8)
            .overlay {
                if store.inbox.isEmpty {
                    ContentUnavailableView("Inbox Is Empty", systemImage: "tray",
                                           description: Text("Subscribe to podcasts in Search. New episodes arrive here."))
                }
            }
            .navigationTitle("Inbox")
            .navigationDestination(item: $selectedPodcast) { PodcastDetail(podcast: $0) }
            .toolbar {
                if store.refreshing { ProgressView() }
                else { Button("Refresh", systemImage: "arrow.clockwise") { store.refresh() } }
            }
            .refreshable { await store.refreshFeeds() }
        }
    }
}

private extension View {
    func episodeListRow(currentEpisode: Episode? = nil) -> some View {
        listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
            .listRowSeparator(.hidden)
            .listRowBackground(EpisodeListRowBackground(currentEpisode: currentEpisode))
    }
}

private struct EpisodeListRowBackground: View {
    let currentEpisode: Episode?

    var body: some View {
        RoundedRectangle(cornerRadius: 20)
            .fill(Color(uiColor: .secondarySystemGroupedBackground))
            .overlay {
                if let fraction = currentEpisode?.playbackProgress?.fraction, fraction > 0 {
                    GeometryReader { geometry in
                        RoundedRectangle(cornerRadius: 6)
                            .fill(Color.accentColor.opacity(0.16))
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
