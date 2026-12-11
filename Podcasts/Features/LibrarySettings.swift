import SwiftUI

struct LibraryView: View {
    @Environment(AppStore.self) private var store
    @State private var podcastToUnsubscribe: Podcast?
    @State private var confirmingUnsubscribe = false
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 12), count: 3)
    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: columns, spacing: 24) {
                    ForEach(store.podcasts.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }) { podcast in
                        LibraryPodcastCard(podcast: podcast) {
                            podcastToUnsubscribe = podcast
                            confirmingUnsubscribe = true
                        }
                    }
                }.padding()
            }
            .overlay {
                if store.podcasts.isEmpty {
                    ContentUnavailableView("No Subscriptions", systemImage: "books.vertical",
                                           description: Text("Find a podcast in Search to build your library."))
                }
            }
            .navigationTitle("Library")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Search", systemImage: "magnifyingglass") { store.subscriptionSheet = SubscriptionSheet() }
                        .labelStyle(.iconOnly)
                }
            }
            .navigationDestination(for: UUID.self) { id in
                if let podcast = store.podcasts.first(where: { $0.id == id }) {
                    PodcastDetail(podcast: podcast)
                }
            }
            .confirmationDialog("Unsubscribe from \(podcastToUnsubscribe?.title ?? "Podcast")?",
                                isPresented: $confirmingUnsubscribe, presenting: podcastToUnsubscribe) { podcast in
                Button("Unsubscribe", role: .destructive) {
                    do {
                        try store.unsubscribe(podcast)
                    } catch {
                        store.report(error)
                    }
                }
            } message: { _ in
                Text("This removes the podcast and its episodes from your library, including downloaded audio.")
            }
        }
    }
}

private struct LibraryPodcastCard: View {
    @Environment(AppStore.self) private var store
    let podcast: Podcast
    var onUnsubscribe: () -> Void

    var body: some View {
        let unplayedCount = store.unplayedEpisodeCount(for: podcast)
        NavigationLink(value: podcast.id) {
            VStack(alignment: .leading, spacing: 6) {
                GeometryReader { geometry in
                    PodcastArtwork(url: podcast.artworkURL, size: geometry.size.width)
                        .overlay(alignment: .topTrailing) {
                            if unplayedCount > 0 {
                                Text(unplayedCount.formatted())
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(.red, in: Capsule())
                                    .overlay {
                                        Capsule().strokeBorder(.white.opacity(0.9), lineWidth: 1.5)
                                    }
                                    .shadow(color: .black.opacity(0.4), radius: 3, y: 1)
                                    .padding(4)
                            }
                        }
                }.aspectRatio(1, contentMode: .fit)
                ZStack(alignment: .topLeading) {
                    Text("A\nA")
                        .font(.headline)
                        .opacity(0)
                    Text(podcast.title)
                        .font(.headline)
                        .lineLimit(2)
                        .foregroundStyle(.primary)
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
                Text(podcast.publisher).font(.caption).lineLimit(1).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("podcast-card-\(podcast.id.uuidString)")
        .accessibilityLabel(unplayedCount > 0
                            ? "Open \(podcast.title), by \(podcast.publisher), \(unplayedCount) unplayed episodes"
                            : "Open \(podcast.title), by \(podcast.publisher)")
        .contextMenu {
            Button("Mark All as Played", systemImage: "checkmark.circle") {
                store.markAllPlayed(for: podcast)
            }
            Button("Unsubscribe", systemImage: "trash", role: .destructive, action: onUnsubscribe)
        }
    }
}

struct PodcastDetail: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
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

    var body: some View {
        List {
            Section {
                VStack(spacing: 12) {
                    PodcastArtwork(url: podcast.artworkURL, size: 240)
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
                    Text(podcast.title).font(.title2.bold()).multilineTextAlignment(.center)
                    Text(podcast.publisher).font(.subheadline).foregroundStyle(.secondary)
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
                    Button { selectedEpisode = episode } label: {
                        EpisodeRow(episode: episode, artworkSurface: .library, style: .queue,
                                   showsPodcastName: false)
                    }
                    .buttonStyle(.plain)
                    .contextMenu { EpisodeActions(episode: episode, inbox: episode.placement == .inbox) }
                    .modifier(EpisodeSwipeActions(episode: episode, section: .library,
                                                  inbox: episode.placement == .inbox))
                    .listRowSeparator(.hidden)
                }
            }
        }
        .listStyle(.insetGrouped)
        .listRowSpacing(8)
        .scrollContentBackground(.hidden)
        .listRowBackground(Rectangle().fill(.regularMaterial))
        .background {
            PodcastArtworkBackground(url: podcast.artworkURL, surface: .podcast)
        }
        .navigationTitle(podcast.title)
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
                Menu("Podcast actions", systemImage: "ellipsis.circle") {
                    Button("Mark All as Played", systemImage: "checkmark.circle") {
                        confirmingMarkAllPlayed = true
                    }
                    .disabled(!store.episodes.contains { $0.podcastID == podcast.id && !$0.played })
                    Button("Archive All", systemImage: "archivebox") {
                        confirmingArchiveAll = true
                    }
                    .disabled(!store.episodes.contains { $0.podcastID == podcast.id && $0.placement != .history })
                }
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
    var onUnsubscribe: () -> Void
    @State private var firstText = ""
    @State private var lastText = ""
    @State private var skipError: String?
    @State private var confirmingUnsubscribe = false
    var body: some View {
        Form {
            Section {
                Toggle("Auto-Download", isOn: $podcast.autoDownload).onChange(of: podcast.autoDownload) { store.settingsChanged() }
                Picker("Analyze Downloads", selection: Binding(
                    get: { podcast.automaticDownloadAnalysisOverride },
                    set: { store.setAutomaticDownloadAnalysisOverride($0, for: podcast) }
                )) {
                    Text("Use App Default").tag(Bool?.none)
                    Text("On").tag(Optional(true))
                    Text("Off").tag(Optional(false))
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
                    Text("Use App Default").tag(-1)
                    ForEach(Inactivity.allCases) { Text($0.label).tag($0.rawValue) }
                }.onChange(of: podcast.inactiveDays) { store.settingsChanged() }
                Picker("Episode Limit", selection: $podcast.episodeLimit) {
                    Text("No Limit").tag(0)
                    Text("1 most recent").tag(1)
                    Text("2 most recent").tag(2)
                    Text("Use App Default").tag(-1)
                    ForEach([5, 10, 20], id: \.self) { Text("\($0) most recent").tag($0) }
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
        .confirmationDialog("Unsubscribe from \(podcast.title)?", isPresented: $confirmingUnsubscribe,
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

private struct SwipeActionSettings: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        Form {
            Section {
                Text("A short swipe reveals buttons. A long swipe performs the long swipe action.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            ForEach(EpisodeSwipeSection.allCases) { section in
                Section(section.title) {
                    ForEach(EpisodeSwipeGesture.allCases) { gesture in
                        Picker(gesture.title, selection: Binding(
                            get: { store.swipeAction(section: section, gesture: gesture) },
                            set: { store.setSwipeAction($0, section: section, gesture: gesture) }
                        )) {
                            Text("None").tag(Optional<EpisodeAction>.none)
                            ForEach(section.actions) { action in
                                Text(action.title).tag(Optional(action))
                            }
                        }
                        .accessibilityIdentifier("swipe-\(section.rawValue)-\(gesture.rawValue)")
                    }
                }
            }
        }
        .navigationTitle("Swipe Actions")
    }
}

struct SettingsView: View {
    @Environment(AppStore.self) private var store
    @State private var importingOPML = false
    @State private var showingImporter = false
    @State private var showingExporter = false
    @State private var exportDocument = OPMLDocument()
    @State private var opmlMessage: String?
    @AppStorage(ChapterAutomation.settingKey) private var shortcutChapters = false
    @AppStorage(HeadphoneControls.settingKey) private var headphoneControls = HeadphoneControls.previousAndNextChapter
    @AppStorage(EpisodeRowTextSizeSetting.key) private var episodeRowTextScale = EpisodeRowTextSizeSetting.defaultValue
    @AppStorage(InboxDateGroupingSetting.key) private var groupInboxByDate = true
    var body: some View {
        @Bindable var store = store
        NavigationStack {
            Form {
                ReleaseSettings()
                Section {
                    NavigationLink {
                        ListeningStatsView()
                    } label: {
                        Label("Listening Stats", systemImage: "chart.bar")
                    }
                }
                Section("Subscriptions") {
                    Button("Import OPML", systemImage: "square.and.arrow.down") {
                        showingImporter = true
                    }
                    .disabled(importingOPML)
                    Button("Export OPML", systemImage: "square.and.arrow.up") {
                        let subscriptions = store.podcasts
                            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
                            .map { (title: $0.title, feedURL: $0.feedURL) }
                        exportDocument = OPMLDocument(data: OPMLService.export(subscriptions: subscriptions))
                        showingExporter = true
                    }
                    .disabled(store.podcasts.isEmpty || importingOPML)
                    if importingOPML { ProgressView("Importing feeds…") }
                    if let opmlMessage {
                        Text(opmlMessage).font(.footnote).textSelection(.enabled)
                    }
                }
                Section("Inbox") {
                    Toggle("Group Inbox by Date", isOn: $groupInboxByDate)
                        .onChange(of: groupInboxByDate) { _, enabled in
                            AppLog.ui.notice("Group Inbox by date \(enabled ? "enabled" : "disabled", privacy: .public)")
                        }
                }
                Section("Playback") {
                    SilencePicker()
                    Toggle("Show Chapter Title in Mini-Player", isOn: $store.showChapterTitle)
                    Picker("Rewind", selection: $store.rewindInterval) {
                        ForEach(PlaybackSkipInterval.allCases, id: \.self) { interval in
                            Text("\(interval.rawValue) seconds").tag(interval)
                        }
                    }
                    Picker("Forward", selection: $store.forwardInterval) {
                        ForEach(PlaybackSkipInterval.allCases, id: \.self) { interval in
                            Text("\(interval.rawValue) seconds").tag(interval)
                        }
                    }
                    Picker("Headphone Controls", selection: $headphoneControls) {
                        ForEach(HeadphoneControls.allCases) { control in
                            Text(control.rawValue).tag(control)
                        }
                    }
                    .onChange(of: headphoneControls) { _, selection in
                        AppLog.playback.notice("Headphone controls: \(selection.rawValue, privacy: .public)")
                        store.playback.refreshRemoteCommandAvailability()
                    }
                }
                Section {
                    ForEach(EpisodeArtworkSurface.allCases) { surface in
                        EpisodeArtworkPicker(surface: surface)
                    }
                } header: {
                    Text("Episode Artwork")
                } footer: {
                    Text("Episode artwork falls back to podcast artwork when unavailable.")
                }
                Section {
                    Text("Background").font(.headline)
                    PodcastBackgroundStylePicker(surface: .nowPlaying)
                    PodcastBackgroundStylePicker(surface: .episode)
                    PodcastBackgroundStylePicker(surface: .podcast)
                    PodcastBackgroundStylePicker(surface: .miniPlayer)
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Text Size")
                        Slider(
                            value: $episodeRowTextScale,
                            in: EpisodeRowTextSizeSetting.range,
                            step: 0.05,
                            label: { Text("Text Size") },
                            tick: { SliderTick($0) },
                            onEditingChanged: { isEditing in
                                guard !isEditing else { return }
                                AppLog.ui.notice("Episode row text size \(Int((episodeRowTextScale * 100).rounded()), privacy: .public)%")
                            }
                        )
                        .accessibilityValue(Text(episodeRowTextScale, format: .percent.precision(.fractionLength(0))))
                    }
                } header: {
                        Text("Appearance")
                } footer: {
                    Text("Adjusts text size in episode rows throughout the app.")
                }
                Section {
                    NavigationLink("Swipe Actions") { SwipeActionSettings() }
                }
                Section {
                    Toggle("Automatically Analyze Downloads", isOn: $store.automaticallyAnalyzeDownloads)
                } header: {
                    Text("Chapter Analysis")
                } footer: {
                    Text("Automatically transcribe and queue chapters for new downloads. Podcasts can override this default. You can always generate chapters on demand.")
                }
                Section {
                    if let message = AIAvailability.message { Text(message).foregroundStyle(.secondary) }
                    Toggle("Chapters from Shortcut", isOn: $shortcutChapters)
                        .onChange(of: shortcutChapters) { _, enabled in
                            AppLog.chapters.notice("Shortcut chapters \(enabled ? "enabled" : "disabled", privacy: .public)")
                            if enabled {
                                for episode in store.episodes where episode.pendingGeneration && episode.localFilename != nil {
                                    store.enqueueShortcutChapters(episode, dispatch: false)
                                }
                                Task {
                                    await ChapterAutomation.requestAuthorization()
                                    store.dispatchShortcutChapters()
                                }
                            }
                            store.resumeAnalysis()
                        }
                } header: {
                    Text("Chapters")
                } footer: {
                    Text("When on, downloads are transcribed on this iPhone but not classified. A silent “\(ChapterAutomation.notificationTitle)” notification, with a private chapter request identifier as its text, can run a Shortcuts automation that uses Get Transcript and Import Chapters. Allow notifications for this to work.")
                }
                Section("Chapter Queue") {
                    let entries = ChapterQueueEntry.entries(episodes: store.episodes, jobs: store.shortcutChapterJobs)
                    if entries.isEmpty {
                        Text("No chapters queued").foregroundStyle(.secondary)
                    }
                    ForEach(entries) { entry in
                        let episode = entry.episode
                        VStack(alignment: .leading, spacing: 6) {
                            Text(episode.title)
                            Text(entry.status(activeID: store.analysis.activeID))
                                .font(.caption).foregroundStyle(.secondary)
                            if let error = episode.analysisError {
                                Text(error).font(.caption).foregroundStyle(.red)
                            }
                            if let job = entry.job {
                                if let error = job.error, error != episode.analysisError {
                                    Text(error).font(.caption).foregroundStyle(.red)
                                }
                                HStack {
                                    if job.status != .queued {
                                        Button("Retry") { store.retryShortcutChapters(job) }
                                            .disabled(!shortcutChapters)
                                    } else if episode.analysisError != nil && !episode.pendingGeneration {
                                        Button("Retry") { store.generate(episode) }
                                    }
                                    Button("Skip", role: .destructive) { store.removeShortcutChapterJob(job) }
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                    }
                }
                Section {
                    ForEach([ChapterKind.intro, .advert, .promotion, .outro], id: \.self) { kind in
                        if let label = kind.label {
                            Toggle(label, isOn: Binding(
                                get: { store.includedChapterKinds.contains(kind) },
                                set: { store.setChapterIncludedByDefault($0, kind: kind) }
                            ))
                        }
                    }
                } header: {
                    Text("Chapter Defaults")
                } footer: {
                    Text("Turn on a chapter type to play it by default when chapters are generated or imported. This does not change saved selections.")
                }
                Section("About") {
                    Text(Branding.name)
                    if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
                       let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String {
                        LabeledContent("Version", value: "\(version) (\(build))")
                    }
                }
            }
            .navigationTitle("Settings")
            .fileImporter(isPresented: $showingImporter,
                          allowedContentTypes: [OPMLDocument.contentType, .xml]) { result in
                importOPMLFile(result)
            }
            .fileExporter(isPresented: $showingExporter, document: exportDocument,
                          contentType: OPMLDocument.contentType, defaultFilename: "subscriptions") { result in
                if case .failure(let error) = result {
                    opmlMessage = "Export failed: \(error.localizedDescription)"
                } else {
                    opmlMessage = "Subscriptions exported."
                }
            }
        }
    }

    private func importOPMLFile(_ result: Result<URL, Error>) {
        guard case .success(let url) = result else {
            if case .failure(let error) = result {
                if (error as? CocoaError)?.code != .userCancelled {
                    opmlMessage = "Import failed: \(error.localizedDescription)"
                }
            }
            return
        }

        importingOPML = true
        opmlMessage = nil
        let hasAccess = url.startAccessingSecurityScopedResource()
        Task {
            defer {
                if hasAccess { url.stopAccessingSecurityScopedResource() }
                importingOPML = false
            }
            do {
                let data = try await Task.detached(priority: .userInitiated) {
                    let values = try url.resourceValues(forKeys: [.fileSizeKey])
                    guard let size = values.fileSize, size <= OPMLService.maximumFileSize else {
                        throw AppFailure.message("The OPML file is too large.")
                    }
                    return try Data(contentsOf: url)
                }.value
                let summary = try await store.importOPML(data)
                opmlMessage = summary.message
            } catch {
                opmlMessage = "Import failed: \(error.localizedDescription)"
            }
        }

    }
}

private struct PodcastBackgroundStylePicker: View {
    let surface: PodcastBackgroundSurface
    @AppStorage private var style: PodcastBackgroundStyle

    init(surface: PodcastBackgroundSurface) {
        self.surface = surface
        _style = AppStorage(
            wrappedValue: .none,
            PodcastArtworkBackgroundSetting.key(for: surface)
        )
    }

    var body: some View {
        Picker(surface.localizedTitle, selection: $style) {
            Text("None").tag(PodcastBackgroundStyle.none)
            Text("Artwork").tag(PodcastBackgroundStyle.artwork)
            Text("Gradient").tag(PodcastBackgroundStyle.gradient)
            Text("Color Wash").tag(PodcastBackgroundStyle.colourWash)
        }
        .onChange(of: style) { _, selection in
            AppLog.ui.notice("Background \(surface.rawValue) style: \(selection.rawValue, privacy: .public)")
        }
    }
}

private struct EpisodeArtworkPicker: View {
    let surface: EpisodeArtworkSurface
    @AppStorage private var style: EpisodeArtworkStyle

    init(surface: EpisodeArtworkSurface) {
        self.surface = surface
        _style = AppStorage(wrappedValue: .podcast, EpisodeArtworkSetting.key(for: surface))
    }

    var body: some View {
        Picker(surface.localizedTitle, selection: $style) {
            ForEach(EpisodeArtworkStyle.options(for: surface)) { option in
                Text(option.localizedTitle).tag(option)
            }
        }
        .onChange(of: style) { _, selection in
            AppLog.ui.notice("Episode artwork \(surface.rawValue, privacy: .public): \(selection.rawValue, privacy: .public)")
        }
    }
}

private extension EpisodeArtworkStyle {
    var localizedTitle: LocalizedStringKey {
        switch self {
        case .podcast: "Podcast"
        case .episode: "Episode"
        case .none: "None"
        }
    }
}

private extension PodcastBackgroundSurface {
    var localizedTitle: LocalizedStringKey {
        switch self {
        case .nowPlaying: "Now Playing"
        case .episode: "Episode"
        case .podcast: "Podcast"
        case .miniPlayer: "Mini-Player"
        }
    }

}

private extension EpisodeArtworkSurface {
    var localizedTitle: LocalizedStringKey {
        switch self {
        case .nowPlaying: "Now Playing"
        case .miniPlayer: "Mini-Player"
        case .queue: "Queue"
        case .inbox: "Inbox"
        case .someday: "Someday"
        case .library: "Library"
        }
    }
}
