import SwiftUI

struct PodcastDetail: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @AppStorage(PodcastArtworkBackgroundSetting.key(for: .podcast))
    private var backgroundStyle = PodcastBackgroundStyle.none
    let podcast: Podcast
    @State private var settings = false
    @State private var expandedDescription = false
    @State private var episodeFilter = EpisodeFilter.all
    @State private var searchText = ""
    @State private var refreshingArtwork = false
    @State private var selectedEpisode: Episode?
    @State private var confirmingMarkAllPlayed = false
    @State private var confirmingArchiveAll = false

    private enum EpisodeFilter: String, CaseIterable, Identifiable {
        case all = "All", unplayed = "Unplayed", played = "Played", archive = "Archive"
        var id: String { rawValue }

        func includes(_ episode: Episode) -> Bool {
            switch self {
            case .all: true
            case .unplayed: !episode.played
            case .played: episode.played
            case .archive: episode.placement == .history
            }
        }
    }

    private var visibleEpisodes: [Episode] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return store.episodes.filter {
            $0.podcastID == podcast.id &&
            episodeFilter.includes($0) &&
            (query.isEmpty || $0.title.localizedStandardContains(query))
        }.sorted { $0.published > $1.published }
    }

    private var podcastArtworkView: some View {
        PodcastArtwork(url: podcast.displayArtworkURL, size: 240)
            .overlay {
                if refreshingArtwork {
                    ProgressView()
                        .padding()
                        .background(.regularMaterial, in: Circle())
                }
            }
            .contentShape(Rectangle())
            .onLongPressGesture { refreshArtwork() }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Podcast artwork")
            .accessibilityHint("Touch and hold to refresh artwork")
            .accessibilityAction(named: "Refresh artwork") { refreshArtwork() }
    }

    private func episodeRow(_ episode: Episode) -> some View {
        Button { selectedEpisode = episode } label: {
            EpisodeRow(episode: episode, artworkSurface: .library, style: .queue,
                       showsPodcastName: false)
        }
        .buttonStyle(.plain)
        .contextMenu { EpisodeActions(episode: episode, inbox: episode.placement == .inbox) }
        .modifier(EpisodeSwipeActions(episode: episode, section: .library,
                                      inbox: episode.placement == .inbox))
        .listRowSeparator(.hidden)
        .episodeRowInsets()
    }

    private var hasUnplayedEpisodes: Bool {
        store.episodes.contains { $0.podcastID == podcast.id && !$0.played }
    }

    private var hasArchivableEpisodes: Bool {
        store.episodes.contains { $0.podcastID == podcast.id && $0.placement != .history }
    }

    private var podcastActionsMenu: some View {
        Menu("Podcast actions", systemImage: "ellipsis.circle") {
            Button("Share Podcast", systemImage: "square.and.arrow.up") {
                store.sharePodcast(podcast)
            }
            .disabled(store.sharingPodcastID != nil)
            Button("Copy Feed", systemImage: "doc.on.doc") {
                store.copyPodcastFeed(podcast)
            }
            Button("Mark All as Played", systemImage: "checkmark.circle") {
                confirmingMarkAllPlayed = true
            }
            .disabled(!hasUnplayedEpisodes)
            Button("Archive All", systemImage: "archivebox") {
                confirmingArchiveAll = true
            }
            .disabled(!hasArchivableEpisodes)
        }
    }

    var body: some View {
        List {
            Section {
                VStack(spacing: 12) {
                    podcastArtworkView
                    Text(podcast.displayTitle).font(.title2.bold()).multilineTextAlignment(.center)
                    Text(podcast.displayPublisher).font(.subheadline).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    if let summary = podcast.summary, !summary.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(summary)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .lineLimit(expandedDescription ? nil : 4)
                                .accessibilityIdentifier("podcast-description")
                            Button(expandedDescription ? "Less" : "More...") {
                                expandedDescription.toggle()
                            }
                            .font(.subheadline)
                            .buttonStyle(.plain)
                            .foregroundStyle(.tint)
                            .accessibilityLabel(expandedDescription ? "Show less description" : "Show full description")
                            .accessibilityIdentifier("podcast-description-toggle")
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .listRowBackground(Color.clear)
            }
            Section("Episodes") {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search episodes", text: $searchText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("podcast-episode-search")
                    if !searchText.isEmpty {
                        Button { searchText = "" } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Clear episode search")
                    }
                }
                if visibleEpisodes.isEmpty {
                    ContentUnavailableView("No Matching Episodes", systemImage: "magnifyingglass",
                                           description: Text("Try another search or episode filter."))
                }
                ForEach(visibleEpisodes) { episode in
                    episodeRow(episode)
                }
            }
        }
        .listStyle(.insetGrouped)
        .listRowSpacing(8)
        .scrollContentBackground(.hidden)
        .listRowBackground(Rectangle().fill(.regularMaterial))
        .background {
            PodcastArtworkBackground(url: podcast.displayArtworkURL, surface: .podcast)
        }
        .foregroundStyle(backgroundStyle == .none ? Color(uiColor: .label) : .white)
        .tint(backgroundStyle == .none ? Color.accentColor : Color.white)
        .navigationTitle(podcast.displayTitle)
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $selectedEpisode) { EpisodeDetail(episode: $0) }
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Menu {
                    Picker("Episodes", selection: $episodeFilter) {
                        ForEach(EpisodeFilter.allCases) { filter in
                            Text(LocalizedStringKey(filter.rawValue)).tag(filter)
                        }
                    }
                } label: {
                    Image(systemName: episodeFilter == .all
                          ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                }
                .accessibilityLabel("Filter episodes")
                .accessibilityValue(Text(LocalizedStringKey(episodeFilter.rawValue)))
                podcastActionsMenu
                Button("Podcast Settings", systemImage: "gearshape") { settings = true }
                    .accessibilityLabel("Podcast Settings")
            }
        }
        .confirmationDialog("Mark all episodes as played?", isPresented: $confirmingMarkAllPlayed,
                            titleVisibility: .visible) {
            Button("Mark All as Played", role: .destructive) {
                store.markAllPlayed(for: podcast)
            }
        } message: {
            Text("All unplayed episodes will be archived, including those outside the current filter. Downloaded audio will be removed and playback will stop if an affected episode is playing.")
        }
        .confirmationDialog("Archive all episodes?", isPresented: $confirmingArchiveAll,
                            titleVisibility: .visible) {
            Button("Archive All", role: .destructive) {
                store.archiveAll(for: podcast)
            }
        } message: {
            Text("All episodes will be archived, including those outside the current filter. Downloaded audio will be removed and playback will stop if an affected episode is playing. Played status and progress will be kept.")
        }
        .sheet(isPresented: $settings) {
            NavigationStack {
                PodcastSettings(podcast: podcast) {
                    settings = false
                    dismiss()
                }
                    .toolbar { Button("Done") { settings = false } }
            }
        }
    }

    private func refreshArtwork() {
        guard !refreshingArtwork else { return }
        refreshingArtwork = true
        Task {
            defer { refreshingArtwork = false }
            do {
                try await store.refreshArtwork(for: podcast)
            } catch is CancellationError {
            } catch {
                store.report(AppFailure.message("Artwork refresh failed: \(error.localizedDescription)"))
            }
        }
    }
}

struct PodcastSettings: View {
    @Environment(AppStore.self) private var store
    @Bindable var podcast: Podcast
    @AppStorage("retention.limit") private var defaultEpisodeLimit = 0
    @AppStorage("retention.days") private var defaultInactiveDays = 0
    var onUnsubscribe: () -> Void
    @State private var firstText = ""
    @State private var lastText = ""
    @State private var skipError: String?
    @State private var customizing = false
    @State private var confirmingUnsubscribe = false
    private var defaultAnalysisLabel: String {
        String(localized: store.automaticallyAnalyzeDownloads ? "On" : "Off")
    }
    private var defaultInactiveDaysLabel: String {
        (Inactivity(rawValue: defaultInactiveDays) ?? .never).label
    }
    private var defaultEpisodeLimitLabel: String {
        defaultEpisodeLimit > 0 ? "\(defaultEpisodeLimit) most recent" : String(localized: "No Limit")
    }
    var body: some View {
        Form {
            Section {
                Button("Customize Podcast", systemImage: "pencil") { customizing = true }
                    .sheet(isPresented: $customizing) { PodcastOverridesView(podcast: podcast) }
            }
            Section {
                Toggle("Notifications", isOn: store.notificationBinding(for: podcast))
                Toggle("Auto-Download", isOn: Binding(
                    get: { podcast.autoDownload },
                    set: { store.setAutoDownload($0, for: podcast) }
                ))
                Picker("Analyze Downloads", selection: Binding(
                    get: { podcast.automaticDownloadAnalysisOverride },
                    set: { store.setAutomaticDownloadAnalysisOverride($0, for: podcast) }
                )) {
                    Text("\(defaultAnalysisLabel) (App Default)").tag(Bool?.none)
                    Text("On").tag(Optional(true))
                    Text("Off").tag(Optional(false))
                } currentValueLabel: {
                    if let override = podcast.automaticDownloadAnalysisOverride {
                        Text(override ? "On" : "Off")
                    } else {
                        Text(defaultAnalysisLabel)
                    }
                }
            } footer: {
                Text("Auto-Download downloads new Inbox episodes. Moving an episode to Queue or Someday downloads it regardless of this setting. Analyze Downloads controls whether downloads are transcribed and queued for chapters.")
            }
            PodcastPlaybackPreferences(podcast: podcast)
            Section("Playback") {
                LabeledContent("Skip First (seconds)") {
                    TextField("0", text: $firstText).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                        .accessibilityLabel("Skip First")
                }
                LabeledContent("Skip Last (seconds)") {
                    TextField("0", text: $lastText).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                        .accessibilityLabel("Skip Last")
                }
                Button("Save Skip Times") { saveSkipTimes() }
                if let skipError { Text(skipError).foregroundStyle(.red) }
            }
            Section {
                Picker("Inactive Episodes", selection: $podcast.inactiveDays) {
                    Text("\(defaultInactiveDaysLabel) (App Default)").tag(-1)
                    ForEach(Inactivity.allCases) { Text($0.label).tag($0.rawValue) }
                } currentValueLabel: {
                    Text(Inactivity(rawValue: podcast.inactiveDays)?.label ?? defaultInactiveDaysLabel)
                }.onChange(of: podcast.inactiveDays) { store.settingsChanged() }
                Picker("Episode Limit", selection: $podcast.episodeLimit) {
                    Text("\(defaultEpisodeLimitLabel) (App Default)").tag(-1)
                    Text("No Limit").tag(0)
                    Text("1 most recent").tag(1)
                    Text("2 most recent").tag(2)
                    ForEach([5, 10, 20], id: \.self) { Text("\($0) most recent").tag($0) }
                } currentValueLabel: {
                    let limit = podcast.episodeLimit == -1 ? defaultEpisodeLimit : podcast.episodeLimit
                    if limit > 0 { Text("\(limit) most recent") }
                    else { Text("No Limit") }
                }.onChange(of: podcast.episodeLimit) { store.settingsChanged() }
            } footer: {
                Text("Applies to Inbox and Up Next. Now Playing is excluded, even while paused. Inactivity is measured since last playback, or arrival if never played. Archiving removes downloads but keeps episode history.")
            }
            Section {
                NavigationLink {
                    AutoArchiveFiltersView(podcast: podcast)
                } label: {
                    LabeledContent("Auto-Archive Filters") {
                        Text(podcast.autoArchiveFilters.isEmpty ? String(localized: "None")
                             : podcast.autoArchiveFilters.count.formatted())
                    }
                }
            } footer: {
                Text("New episodes whose titles match a filter are archived instead of arriving in the Inbox.")
            }
            Section {
                Button("Unsubscribe from Podcast", role: .destructive) {
                    confirmingUnsubscribe = true
                }
            }
        }
        .navigationTitle("Podcast Settings")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Unsubscribe from \(podcast.displayTitle)?", isPresented: $confirmingUnsubscribe,
                            titleVisibility: .visible) {
            Button("Unsubscribe", role: .destructive) {
                do {
                    try store.unsubscribe(podcast)
                    onUnsubscribe()
                } catch {
                    store.report(error)
                }
            }
        } message: {
            Text("This removes the podcast and its episodes from your library, including downloaded audio.")
        }
        .onAppear {
            firstText = podcast.skipFirst.formatted(.number.grouping(.never))
            lastText = podcast.skipLast.formatted(.number.grouping(.never))
        }
    }
    private func saveSkipTimes() {
        let separator = Locale.current.decimalSeparator ?? "."
        guard let first = Double(firstText.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: separator, with: ".")),
              let last = Double(lastText.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: separator, with: ".")),
              first.isFinite, last.isFinite, first >= 0, last >= 0 else {
            skipError = "Enter nonnegative numbers of seconds."
            return
        }
        podcast.skipFirst = first
        podcast.skipLast = last
        skipError = nil
        store.settingsChanged()
    }
}

struct AutoArchiveFiltersView: View {
    @Environment(AppStore.self) private var store
    var podcast: Podcast
    @State private var match = TitleMatch.contains
    @State private var text = ""

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canAdd: Bool {
        !trimmed.isEmpty && !podcast.autoArchiveFilters.contains {
            $0.match == match && $0.text.compare(trimmed, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }
    }

    var body: some View {
        Form {
            Section {
                Picker("Match", selection: $match) {
                    ForEach(TitleMatch.allCases) { Text($0.label).tag($0) }
                }
                TextField("Episode Title Text", text: $text)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .submitLabel(.done)
                    .onSubmit(add)
                Button("Add Filter", action: add)
                    .disabled(!canAdd)
            } header: {
                Text("New Filter")
            } footer: {
                Text("Matching ignores case and accents. Adding a filter also archives matching episodes already in the Inbox. Queue, Someday and Now Playing are not affected.")
            }
            Section("Filters") {
                if podcast.autoArchiveFilters.isEmpty {
                    Text("No filters").foregroundStyle(.secondary)
                }
                ForEach(podcast.autoArchiveFilters) { filter in
                    LabeledContent(filter.match.label) {
                        Text("“\(filter.text)”")
                    }
                }
                .onDelete { offsets in
                    var filters = podcast.autoArchiveFilters
                    filters.remove(atOffsets: offsets)
                    store.setAutoArchiveFilters(filters, for: podcast)
                }
            }
        }
        .navigationTitle("Auto-Archive Filters")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !podcast.autoArchiveFilters.isEmpty { EditButton() }
        }
    }

    private func add() {
        guard canAdd else { return }
        store.setAutoArchiveFilters(podcast.autoArchiveFilters + [AutoArchiveFilter(match: match, text: trimmed)],
                                    for: podcast)
        text = ""
    }
}

struct ChapterQueueEntry: Identifiable {
    let episode: Episode
    let job: ShortcutChapterJob?
    var id: UUID { episode.id }

    static func entries(episodes: [Episode], jobs: [ShortcutChapterJob]) -> [ChapterQueueEntry] {
        let visibleJobs = jobs.filter { $0.status != .direct && $0.status != .completed }
            .sorted { $0.order < $1.order }
        let episodesByID = Dictionary(uniqueKeysWithValues: episodes.map { ($0.id, $0) })
        var jobsByEpisode: [UUID: ShortcutChapterJob] = [:]
        for job in visibleJobs {
            guard let episode = episodesByID[job.episodeID] else { continue }
            if jobsByEpisode[job.episodeID] == nil ||
                (jobsByEpisode[job.episodeID]?.mediaID != episode.localFilename && job.mediaID == episode.localFilename) {
                jobsByEpisode[job.episodeID] = job
            }
        }
        var seen: Set<UUID> = []
        let pending = episodes.filter(\.pendingGeneration)
        let ordered = pending + visibleJobs.compactMap { episodesByID[$0.episodeID] }
        return ordered.compactMap { episode in
            guard seen.insert(episode.id).inserted else { return nil }
            return ChapterQueueEntry(episode: episode, job: jobsByEpisode[episode.id])
        }
    }

    func status(activeID: UUID?) -> String {
        if episode.pendingGeneration && episode.localFilename == nil { return "Downloading audio" }
        if episode.pendingGeneration && episode.id == activeID { return episode.analysisState }
        if let job, job.status == .processing { return "Waiting for Shortcut chapters" }
        if let job, job.status == .failed { return "Shortcut failed" }
        if episode.pendingGeneration {
            return episode.analysisError == nil ? "Queued for on-device analysis" : episode.analysisState
        }
        return "Queued for Shortcut"
    }
}
