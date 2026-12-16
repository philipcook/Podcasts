import SwiftUI

struct ChapterSettings: View {
    @Environment(AppStore.self) private var store
    @AppStorage(ChapterAutomation.settingKey) private var shortcutChapters = false
    @AppStorage(AnalysisLog.settingKey) private var recordAnalysisLog = false

    var body: some View {
        @Bindable var store = store
        Form {
            Section {
                Toggle("Automatically Analyze Downloads", isOn: $store.automaticallyAnalyzeDownloads)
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
                Text("Chapter Generation")
            } footer: {
                Text("Automatically generate chapters for new downloads. Individual podcasts can override this default. You can also generate chapters on demand.")
            }
            if shortcutChapters {
                Section {
                    NavigationLink("Set Up Shortcut Automation") { ShortcutSetupView() }
                } footer: {
                    Text("This iPhone transcribes the audio. Your shortcut identifies chapters and may send transcripts to a service you choose.")
                }
            }
            if !shortcutChapters, let message = AIAvailability.message {
                Section { Text(message).foregroundStyle(.secondary) }
            }
            Section {
                ForEach([ChapterKind.intro, .advert, .promotion, .outro], id: \.self) { kind in
                    if kind == .intro || kind == .outro {
                        ChapterRuleMenu(kind: kind)
                    } else if let label = kind.label {
                        Toggle(label, isOn: Binding(
                            get: { store.chapterDefault(kind) == .include },
                            set: { store.setChapterIncludedByDefault($0, kind: kind) }
                        ))
                    }
                }
            } header: {
                Text("Chapter Defaults")
            } footer: {
                Text("Choose which chapters play when generated or imported. Each podcast can override these defaults. Saved selections stay the same.")
            }
            Section("Processing") { ChapterQueueLink() }
            Section {
                Toggle("Record Analysis Log", isOn: $recordAnalysisLog)
                    .onChange(of: recordAnalysisLog) { _, enabled in
                        AppLog.chapters.notice("Analysis log \(enabled ? "enabled" : "disabled", privacy: .public)")
                        if !enabled { AnalysisLog.removeAll() }
                    }
            } header: {
                Text("Diagnostics")
            } footer: {
                Text("Records what the model was shown and returned for each episode, and the raw output of Shortcut imports. Copy it from the Chapters screen to investigate inaccurate chapters. Logs include transcript excerpts and stay on this iPhone. Turning this off deletes them.")
            }
        }
        .navigationTitle("Chapters")
    }
}

struct ChapterRuleMenu: View {
    @Environment(AppStore.self) private var store
    let kind: ChapterKind
    var podcastID: UUID? = nil
    @State private var editingDuration = false
    @State private var duration = ""

    private var selection: ChapterPlaybackRule? {
        if let podcastID { return store.chapterOverride(kind, podcastID: podcastID) }
        return store.chapterDefault(kind)
    }

    private var seconds: Int? {
        guard let value = Int(duration), value > 0 else { return nil }
        return value
    }

    private func label(for rule: ChapterPlaybackRule) -> String {
        switch rule {
        case .include: String(localized: "Include")
        case .skip: String(localized: "Skip")
        case .skipUnder(let seconds): String(localized: "Skip under \(seconds) s")
        }
    }

    var body: some View {
        let fallback = store.chapterDefault(kind)
        let effective = selection ?? fallback
        let title = kind.label ?? kind.rawValue
        Menu {
            Picker(title, selection: Binding(
                get: { selection },
                set: { store.setChapterRule($0, kind: kind, podcastID: podcastID) }
            )) {
                if podcastID != nil {
                    Text("\(label(for: fallback)) (App Default)").tag(ChapterPlaybackRule?.none)
                }
                Text("Include").tag(Optional(ChapterPlaybackRule.include))
                Text("Skip").tag(Optional(ChapterPlaybackRule.skip))
                if case .skipUnder = selection {
                    Text(label(for: effective)).tag(selection)
                }
            }
            .pickerStyle(.inline)
            if kind == .intro || kind == .outro {
                Button(durationAction) {
                    if case .skipUnder(let value) = effective { duration = String(value) }
                    else { duration = "" }
                    editingDuration = true
                }
            }
        } label: {
            LabeledContent(title, value: label(for: effective))
        }
        .alert(kind == .intro ? "Skip Intro If Shorter Than" : "Skip Outro If Shorter Than",
               isPresented: $editingDuration) {
            TextField("Seconds", text: $duration).keyboardType(.numberPad)
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                if let seconds { store.setChapterRule(.skipUnder(seconds), kind: kind, podcastID: podcastID) }
            }
            .disabled(seconds == nil)
        } message: {
            Text("Enter a positive number of whole seconds. Chapters of this length or longer will play.")
        }
    }

    private var durationAction: LocalizedStringKey {
        if case .skipUnder = selection { return "Edit Duration…" }
        return "Skip If Shorter Than…"
    }
}

struct ShortcutSetupView: View {
    var body: some View {
        List {
            Section("Notifications") {
                Text("Allow notifications for this app. In Shortcuts, create an automation that runs immediately when you receive a notification from this app titled “\(ChapterAutomation.notificationTitle)”.")
            }
            Section("Get the Transcript") {
                Text("Use Get URLs from Input on the notification body. Pass the private request URL to Get Transcript. If the status is Pending, wait for the suggested retry interval and try again.")
            }
            Section("Import Chapters") {
                Text("Use your model to identify chapters in the transcript. Pass the result and the same request URL to Import Chapters. A successful import starts the next request.")
                Text("Your shortcut may send transcripts to another service. Check its privacy policy before sharing.")
            }
        }
        .navigationTitle("Shortcut Automation")
    }
}

struct ChapterQueueLink: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        let entries = ChapterQueueEntry.entries(episodes: store.episodes, jobs: store.shortcutChapterJobs)
        let failed = entries.count { $0.needsAttention }
        NavigationLink {
            ChapterQueueView()
        } label: {
            LabeledContent {
                if failed > 0 {
                    Text("\(failed) failed").foregroundStyle(.red)
                } else if !entries.isEmpty {
                    Text("\(entries.count) pending")
                }
            } label: {
                SettingsLabel("Chapter Queue", "hourglass", .teal)
            }
        }
    }
}

private extension ChapterQueueEntry {
    func isProcessing(activeID: UUID?) -> Bool {
        episode.id == activeID || job?.status == .processing || episode.downloadState == "Downloading"
    }

    var needsAttention: Bool {
        job?.status == .failed || job?.error != nil || episode.analysisError != nil
    }
}

private struct ChapterQueueView: View {
    @Environment(AppStore.self) private var store
    @AppStorage(ChapterAutomation.settingKey) private var shortcutChapters = false

    var body: some View {
        let entries = ChapterQueueEntry.entries(episodes: store.episodes, jobs: store.shortcutChapterJobs)
        let activeID = store.analysis.activeID
        let pending = entries.filter { !$0.needsAttention }
        List {
            group("Processing", pending.filter { $0.isProcessing(activeID: activeID) })
            group("Waiting", pending.filter { !$0.isProcessing(activeID: activeID) })
            group("Needs Attention", entries.filter(\.needsAttention))
        }
        .overlay {
            if entries.isEmpty {
                ContentUnavailableView("No Chapters Queued", systemImage: "hourglass",
                                       description: Text("Episodes waiting for chapter generation will appear here."))
            }
        }
        .navigationTitle("Chapter Queue")
    }

    @ViewBuilder
    private func group(_ title: LocalizedStringKey, _ entries: [ChapterQueueEntry]) -> some View {
        if !entries.isEmpty {
            Section(title) {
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
        }
    }
}
