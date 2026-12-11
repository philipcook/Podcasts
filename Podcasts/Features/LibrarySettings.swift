import SwiftUI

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
