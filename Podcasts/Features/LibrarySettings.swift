import SwiftUI

struct LibraryView: View {
    @Environment(AppStore.self) private var store
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 12), count: 3)
    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: columns, spacing: 24) {
                    ForEach(store.podcasts.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }) { podcast in
                        NavigationLink { PodcastDetail(podcast: podcast) } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                GeometryReader { geometry in
                                    PodcastArtwork(url: podcast.artworkURL, size: geometry.size.width)
                                }.aspectRatio(1, contentMode: .fit)
                                Text(podcast.title).font(.headline).lineLimit(2).foregroundStyle(.primary)
                                Text(podcast.publisher).font(.caption).lineLimit(1).foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("podcast-card-\(podcast.id.uuidString)")
                        .accessibilityLabel("Open \(podcast.title), by \(podcast.publisher)")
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
        }
    }
}

struct PodcastDetail: View {
    @Environment(AppStore.self) private var store
    let podcast: Podcast
    @State private var settings = false
    var body: some View {
        List {
            Section {
                HStack {
                    PodcastArtwork(url: podcast.artworkURL, size: 80)
                    VStack(alignment: .leading) {
                        Text(podcast.title).font(.headline)
                        Text(podcast.publisher).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
            }
            Section("Episodes") {
                ForEach(store.episodes.filter { $0.podcastID == podcast.id }.sorted { $0.published > $1.published }) { episode in
                    NavigationLink { EpisodeDetail(episode: episode) } label: {
                        VStack(alignment: .leading) {
                            EpisodeRow(episode: episode)
                            if episode.placement == .history {
                                Text(episode.played ? "Played" : "Archived / not in Inbox").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .contextMenu { EpisodeActions(episode: episode, inbox: episode.placement == .history || episode.placement == .inbox) }
                }
            }
        }
        .navigationTitle(podcast.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button("Podcast Settings", systemImage: "gearshape") { settings = true }
                .accessibilityLabel("Podcast Settings")
        }
        .sheet(isPresented: $settings) {
            NavigationStack {
                PodcastSettings(podcast: podcast)
                    .toolbar { Button("Done") { settings = false } }
            }
        }
    }
}

struct PodcastSettings: View {
    @Environment(AppStore.self) private var store
    @Bindable var podcast: Podcast
    @State private var firstText = ""
    @State private var lastText = ""
    @State private var skipError: String?
    var body: some View {
        Form {
            Section {
                Toggle("Auto Download", isOn: $podcast.autoDownload).onChange(of: podcast.autoDownload) { store.settingsChanged() }
            } footer: { Text("Automatically download active episodes. Completed downloads are queued for transcription and chapter generation.") }
            Section("Playback") {
                Toggle("Skip Ads", isOn: $podcast.skipAds).onChange(of: podcast.skipAds) { store.settingsChanged() }
                Text("AI-identified sponsor and ad breaks are skipped only when playing the exact downloaded audio analyzed. Open Chapters to inspect or replay skipped sections.")
                    .font(.caption).foregroundStyle(.secondary)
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
                    ForEach(Inactivity.allCases) { Text($0.label).tag($0.rawValue) }
                }.onChange(of: podcast.inactiveDays) { store.settingsChanged() }
                Picker("Episode Limit", selection: $podcast.episodeLimit) {
                    Text("No Limit").tag(0)
                    Text("1 most recent").tag(1)
                    Text("2 most recent").tag(2)
                }.onChange(of: podcast.episodeLimit) { store.settingsChanged() }
            } footer: {
                Text("Applies to Inbox and Up Next. Now Playing is excluded, even while paused. Inactivity is measured since last playback, or arrival if never played. Archiving removes downloads but keeps episode history.")
            }
        }
        .navigationTitle("Podcast Settings")
        .navigationBarTitleDisplayMode(.inline)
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

struct SettingsView: View {
    @Environment(AppStore.self) private var store
    @State private var prompt = ChapterPrompt.current
    @State private var promptError: String?
    @State private var saved = false
    @State private var importingOPML = false
    @State private var showingImporter = false
    @State private var showingExporter = false
    @State private var exportDocument = OPMLDocument()
    @State private var opmlMessage: String?
    var body: some View {
        NavigationStack {
            Form {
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
                Section("Chapter Prompt") {
                    TextEditor(text: $prompt).frame(minHeight: 200).accessibilityLabel("Chapter Prompt")
                        .onChange(of: prompt) { saved = false }
                    Text("\(prompt.count) / 5,000 characters").font(.caption).foregroundStyle(.secondary)
                    Button("Save Prompt") {
                        do {
                            try ChapterPrompt.validate(prompt)
                            UserDefaults.standard.set(prompt, forKey: ChapterPrompt.key)
                            promptError = nil
                            saved = true
                        } catch { promptError = error.localizedDescription }
                    }
                    if saved { Label("Prompt saved", systemImage: "checkmark").foregroundStyle(.green) }
                    if let promptError { Text(promptError).foregroundStyle(.red) }
                }
                Section {
                    Text("The initial text is a starter prompt. Replace it with your preferred prompt. Existing chapters change only when regenerated.")
                    Text("Apple Speech transcribes downloaded audio. Apple Intelligence generates topic and sponsor/ad chapters on this iPhone. Generated boundaries may be wrong; inspect chapters or disable ad skipping in podcast settings.")
                    if let message = AIAvailability.message { Text(message).foregroundStyle(.secondary) }
                }
                Section("About") { Text(Branding.name) }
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
