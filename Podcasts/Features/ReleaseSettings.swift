import OSLog
import SwiftUI

struct PlayerPreferences: View {
    @Environment(AppStore.self) private var store
    @AppStorage("playback.speed") private var speed = 1.0
    let episode: Episode
    var body: some View {
        Menu("Playback Speed", systemImage: "speedometer") {
            Picker(selection: $speed) {
                ForEach(PlaybackController.speeds, id: \.self) { Text("\($0.formatted())×").tag($0) }
            } label: {
                Label("Default Playback Speed", systemImage: "speedometer")
            }
            .pickerStyle(.inline)
        }
        .labelStyle(.titleAndIcon)
        .onChange(of: speed) { store.playback.refreshSpeed() }
        Menu("Trim Silence", systemImage: "waveform.path") {
            SilencePicker(podcastID: episode.podcastID)
                .id(episode.podcastID)
                .pickerStyle(.inline)
            if episode.localFilename == nil {
                Text("Requires a downloaded episode")
            } else if store.playback.preparingSilence {
                Text("Preparing audio…")
            } else if store.playback.silenceUnavailable {
                Text("Trimming unavailable for this download")
            }
        }
        .labelStyle(.titleAndIcon)
        Menu("Sleep Timer", systemImage: "moon.zzz") {
            Button("Off") { store.playback.setTimer(minutes: nil) }
            Button("End of Episode") { store.playback.setTimer(minutes: nil, episode: episode.id) }
            ForEach([10, 15, 30, 45, 60], id: \.self) { minutes in
                Button("\(minutes) minutes") { store.playback.setTimer(minutes: minutes) }
            }
        }
        .labelStyle(.titleAndIcon)
        .accessibilityValue(store.playback.timerLabel)
    }
}

struct PodcastPlaybackPreferences: View {
    let podcast: Podcast
    @Environment(AppStore.self) private var store
    @AppStorage("playback.speed") private var defaultSpeed = 1.0
    @AppStorage private var speed: Double
    init(podcast: Podcast) {
        self.podcast = podcast
        _speed = AppStorage(wrappedValue: 0, "speed.\(podcast.id)")
    }
    private var defaultSpeedLabel: String {
        let value = PlaybackController.speeds.contains(defaultSpeed) ? defaultSpeed : 1
        return "\(value.formatted())×"
    }
    var body: some View {
        Section("Playback Preferences") {
            Picker(selection: $speed) {
                Text("\(defaultSpeedLabel) (App Default)").tag(0.0)
                ForEach(PlaybackController.speeds, id: \.self) { Text("\($0.formatted())×").tag($0) }
            } label: {
                Label("Playback Speed", systemImage: "speedometer")
            } currentValueLabel: {
                if speed == 0 { Text(defaultSpeedLabel) }
                else { Text("\(speed.formatted())×") }
            }
            .labelStyle(.titleAndIcon)
            .onChange(of: speed) { store.playback.refreshSpeed() }
            SilencePicker(podcastID: podcast.id)
            ForEach([ChapterKind.intro, .advert, .promotion, .outro], id: \.self) { kind in
                ChapterOverridePicker(podcast: podcast, kind: kind)
            }
        }
    }
}

private struct ChapterOverridePicker: View {
    @Environment(AppStore.self) private var store
    let kind: ChapterKind
    @AppStorage private var value: Bool?
    init(podcast: Podcast, kind: ChapterKind) {
        self.kind = kind
        _value = AppStorage("chapter.\(podcast.id).\(kind.rawValue)")
    }
    private var defaultValueLabel: String {
        String(localized: store.includedChapterKinds.contains(kind) ? "Include" : "Skip")
    }
    var body: some View {
        Picker(kind.label ?? kind.rawValue, selection: $value) {
            Text("\(defaultValueLabel) (App Default)").tag(Bool?.none)
            Text("Include").tag(Optional(true))
            Text("Skip").tag(Optional(false))
        } currentValueLabel: {
            if let value { Text(value ? "Include" : "Skip") }
            else { Text(defaultValueLabel) }
        }
    }
}

struct DownloadsSettings: View {
    @Environment(AppStore.self) private var store
    @AppStorage("downloads.wifiOnly") private var wifiOnly = false

    var body: some View {
        let downloaded = store.episodes.filter { $0.localFilename != nil }
        let sizes = downloaded.compactMap(\.fileSize)
        Form {
            Section("Downloads") {
                Toggle("Download Using Wi-Fi Only", isOn: $wifiOnly)
                    .onChange(of: wifiOnly) { store.downloadPolicyChanged() }
            }
            Section("Storage") {
                LabeledContent("Downloaded Episodes", value: downloaded.count, format: .number)
                LabeledContent("Storage Used") {
                    if sizes.count == downloaded.count {
                        Text(ByteCountFormatter.string(fromByteCount: sizes.reduce(0, +), countStyle: .file))
                    } else {
                        Text("Unknown")
                    }
                }
            }
            Section {
                NavigationLink("Manage Downloads") { DownloadsView() }
            } footer: {
                Text("Downloaded episodes are available offline.")
            }
        }
        .navigationTitle("Downloads & Storage")
    }
}

struct RetentionSettings: View {
    @Environment(AppStore.self) private var store
    @AppStorage("retention.limit") private var limit = 0
    @AppStorage("retention.days") private var days = 0

    var body: some View {
        Form {
            Section {
                Picker("Episode Limit", selection: $limit) {
                    Text("No Limit").tag(0)
                    ForEach([1, 2, 5, 10, 20], id: \.self) { Text("\($0) most recent").tag($0) }
                }.onChange(of: limit) { store.enforceRetention() }
                Picker("Inactive Episodes", selection: $days) {
                    ForEach(Inactivity.allCases) { Text($0.label).tag($0.rawValue) }
                }.onChange(of: days) { store.enforceRetention() }
            } header: {
                Text("Default Retention")
            } footer: {
                Text("Episodes beyond these limits are automatically archived. Archiving removes downloaded audio and keeps listening progress and history. Individual podcasts can override these defaults. Now Playing is protected.")
            }
        }
        .navigationTitle("Episode Retention")
    }
}

struct SupportView: View {
    var body: some View {
        List {
            Section("Offline Listening") {
                Text("Open Settings → Downloads & Storage → Manage Downloads before going offline. Episodes marked Downloaded are available locally.")
            }
            Section("Chapter Generation") {
                Text("Open Settings → Chapters to choose automatic analysis and which chapter types play by default.")
                NavigationLink("Shortcut Automation") { ShortcutSetupView() }
            }
            Section("Troubleshooting") {
                Text("Open Chapter Queue in Settings to inspect a waiting or failed job. Retry the affected episode when the shortcut is ready.")
            }
        }
        .navigationTitle("Support")
    }
}

struct PrivacyPolicyView: View {
    var body: some View {
        List {
            Text("Podium stores your subscriptions, playback history, downloaded audio and saved transcripts on your device.")
            Text("Podcast searches are sent to Apple. Subscribing, refreshing, streaming and downloading contact the relevant feed, artwork and audio hosts. These services receive the network information needed to respond.")
            Text("Speech transcription runs on your iPhone. If you enable Shortcut chapters, your automation can pass the transcript to a service you choose. Its privacy terms apply.")
            Text("OPML exports contain feed addresses. Private podcast feed addresses can grant access to a subscription. Share exported files only with intended recipients.")
        }
        .navigationTitle("Privacy Policy")
    }
}

private struct DownloadsView: View {
    private enum SortOrder: String {
        case date, fileSize

        func precedes(_ lhs: Episode, _ rhs: Episode) -> Bool {
            if self == .fileSize {
                let left = max(lhs.fileSize ?? 0, 0)
                let right = max(rhs.fileSize ?? 0, 0)
                if left != right { return left > right }
            }
            return lhs.published > rhs.published
        }
    }

    @Environment(AppStore.self) private var store
    @State private var selecting = false
    @AppStorage("downloads.sortOrder") private var sortOrder = SortOrder.date

    var body: some View {
        let rows = store.episodes.filter { $0.localFilename != nil || $0.downloadState != "Not downloaded" }
            .sorted(by: sortOrder.precedes)
        DownloadList(selecting: $selecting, rows: rows)
            .navigationTitle("Manage Downloads")
            .toolbar {
                if !selecting {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu("Sort By", systemImage: "arrow.up.arrow.down") {
                            Picker("Sort By", selection: $sortOrder) {
                                Text("Date").tag(SortOrder.date)
                                Text("File Size").tag(SortOrder.fileSize)
                            }
                        }
                        .labelStyle(.iconOnly)
                        .accessibilityValue(sortOrder == .date ? Text("Date") : Text("File Size"))
                    }
                }
            }
            .onChange(of: sortOrder) { _, order in
                AppLog.ui.notice("Downloads sorted by \(order.rawValue, privacy: .public)")
            }
    }
}

private struct DownloadList: View {
    @Environment(AppStore.self) private var store
    @Binding var selecting: Bool
    @State private var selection: Set<UUID> = []
    @State private var pendingRemoval: [Episode] = []
    let rows: [Episode]

    var body: some View {
        List(selection: selecting ? $selection : nil) {
            if rows.isEmpty { Text("No downloads") }
            ForEach(rows) { episode in
                EpisodeRow(episode: episode, style: .downloads)
                    .tag(episode.id)
                    .swipeActions(edge: .trailing) {
                        if !selecting { actions(for: episode) }
                    }
                    .contextMenu {
                        if !selecting { actions(for: episode) }
                    }
                    .episodeListRow()
            }
        }
        .listStyle(.insetGrouped)
        .listRowSpacing(8)
        .environment(\.editMode, .constant(selecting ? .active : .inactive))
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if selecting {
                    bulkActions
                    Button("Cancel Selection", systemImage: "xmark") { finishSelection() }
                        .labelStyle(.iconOnly)
                } else {
                    Button("Select", systemImage: "checklist") { selecting = true }
                        .labelStyle(.iconOnly)
                        .disabled(rows.isEmpty)
                }
            }
        }
        .onChange(of: rows.isEmpty) { _, empty in
            if empty { finishSelection() }
        }
        .confirmationDialog("Remove selected downloads?", isPresented: Binding(
            get: { !pendingRemoval.isEmpty },
            set: { if !$0 { pendingRemoval = [] } }
        ), titleVisibility: .visible, presenting: pendingRemoval) { files in
            Button("Remove Downloads (\(files.count))", role: .destructive) {
                store.removeDownloadedAudio(files)
                finishSelection()
            }
        } message: { _ in
            Text("This removes the audio from this iPhone and keeps your listening history.")
        }
    }

    @ViewBuilder private func actions(for episode: Episode) -> some View {
        if episode.localFilename != nil {
            Button("Remove Download", systemImage: "trash", role: .destructive) {
                store.removeDownloadedAudio(episode)
            }
        } else if episode.downloadState == "Downloading" {
            Button("Cancel Download", systemImage: "xmark.circle", role: .destructive) {
                guard episode.localFilename == nil, episode.downloadState == "Downloading" else { return }
                store.cancelDownload(episode)
            }
        } else {
            Button("Retry", systemImage: "arrow.clockwise") {
                guard episode.localFilename == nil, episode.downloadState != "Downloading" else { return }
                store.download(episode)
            }
        }
    }

    private var bulkActions: some View {
        let selected = rows.filter { selection.contains($0.id) }
        let files = selected.filter { $0.localFilename != nil }
        let pending = selected.filter { $0.localFilename == nil }
        let active = pending.filter { $0.downloadState == "Downloading" }
        let retryable = pending.filter { $0.downloadState != "Downloading" }
        return Menu {
            if selected.count < rows.count {
                Button("Select All") { selection = Set(rows.map(\.id)) }
            }
            if !selected.isEmpty {
                Button("Deselect All") { selection.removeAll() }
            }
            Divider()
            if !retryable.isEmpty {
                Button("Retry (\(retryable.count))", systemImage: "arrow.clockwise") {
                    for episode in retryable where episode.localFilename == nil && episode.downloadState != "Downloading" {
                        store.download(episode)
                    }
                    finishSelection()
                }
            }
            if !active.isEmpty {
                Button("Cancel Downloads (\(active.count))", systemImage: "xmark.circle", role: .destructive) {
                    store.cancelDownloads(active.filter { $0.localFilename == nil && $0.downloadState == "Downloading" })
                    finishSelection()
                }
            }
            if !files.isEmpty {
                Button("Remove Downloads (\(files.count))", systemImage: "trash", role: .destructive) {
                    pendingRemoval = files
                }
            }
        } label: {
            Label("Actions (\(selected.count))", systemImage: "ellipsis.circle")
                .labelStyle(.iconOnly)
        }
    }

    private func finishSelection() {
        selecting = false
        selection.removeAll()
    }
}

struct SilencePicker: View {
    @Environment(AppStore.self) private var store
    @AppStorage(SilenceLevel.key) private var global = SilenceLevel.off
    @AppStorage private var choice: String
    private let podcastID: UUID?

    init(podcastID: UUID? = nil) {
        self.podcastID = podcastID
        _choice = AppStorage(wrappedValue: podcastID == nil ? SilenceLevel.off.rawValue : "",
                             podcastID.map { SilenceLevel.key(for: $0) } ?? SilenceLevel.key)
    }

    var body: some View {
        Picker(selection: Binding(
            get: { choice },
            set: { store.setTrimSilence(SilenceLevel(rawValue: $0), for: podcastID) }
        )) {
            if podcastID != nil {
                Text("\(global.title) (App Default)").tag("")
            }
            ForEach(SilenceLevel.allCases, id: \.self) { level in
                Text(level.title).tag(level.rawValue)
            }
        } label: {
            Label("Trim Silence", systemImage: "waveform.path")
        } currentValueLabel: {
            Text((SilenceLevel(rawValue: choice) ?? global).title)
        }
        .labelStyle(.titleAndIcon)
    }
}
