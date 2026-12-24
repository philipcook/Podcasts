import SwiftUI

private struct SwipeActionSettings: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        Form {
            ForEach(EpisodeSwipeSection.allCases) { section in
                Section {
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
                } header: {
                    Text(section.title)
                } footer: {
                    if section == .queue {
                        Text("A short swipe reveals buttons. A long swipe performs the long swipe action.")
                    }
                }
            }
        }
        .navigationTitle("Swipe Actions")
    }
}

struct SettingsView: View {
    @AppStorage(LibrarySort.ignoreTheKey) private var ignoreLeadingThe = true
    @AppStorage(InboxDateGroupingSetting.key) private var groupInboxByDate = true

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    NavigationLink { PlaybackSettings() } label: {
                        SettingsLabel("Playback", "play.fill", .purple)
                    }
                    NavigationLink { ChapterSettings() } label: {
                        SettingsLabel("Chapters", "list.bullet.rectangle.fill", .orange)
                    }
                    NavigationLink { DownloadsSettings() } label: {
                        SettingsLabel("Downloads & Storage", "arrow.down.circle.fill", .blue)
                    }
                }
                Section {
                    NavigationLink { AppearanceSettings() } label: {
                        SettingsLabel("Appearance", "paintpalette.fill", .pink)
                    }
                    Toggle(isOn: $groupInboxByDate) {
                        SettingsLabel("Group Inbox by Date", "tray.fill", .blue)
                    }
                    .onChange(of: groupInboxByDate) { _, enabled in
                        AppLog.ui.notice("Group Inbox by date \(enabled ? "enabled" : "disabled", privacy: .public)")
                    }
                    Toggle(isOn: $ignoreLeadingThe) {
                        SettingsLabel("Ignore “The” in Library Sorting", "textformat.abc", .teal)
                    }
                    .onChange(of: ignoreLeadingThe) { _, enabled in
                        AppLog.ui.notice("Ignore leading The in Library sorting \(enabled ? "enabled" : "disabled", privacy: .public)")
                    }
                    NavigationLink { SwipeActionSettings() } label: {
                        SettingsLabel("Swipe Actions", "hand.draw.fill", .indigo)
                    }
                }
                Section {
                    NavigationLink { RetentionSettings() } label: {
                        SettingsLabel("Episode Retention", "archivebox.fill", .brown)
                    }
                    NavigationLink { NotificationSettings() } label: {
                        SettingsLabel("Notifications", "bell.fill", .red)
                    }
                    NavigationLink { FeedMonitoringSettings() } label: {
                        SettingsLabel("Feed Monitoring", "bell.badge", .red)
                    }
                    NavigationLink { SubscriptionSettings() } label: {
                        SettingsLabel("Subscriptions", "books.vertical.fill", .orange)
                    }
                }
                Section {
                    NavigationLink { ListeningStatsView() } label: {
                        SettingsLabel("Listening Stats", "chart.bar.fill", .green)
                    }
                    ChapterQueueLink()
                }
                Section {
                    NavigationLink { SupportView() } label: {
                        SettingsLabel("Support", "questionmark.circle.fill", .blue)
                    }
                    NavigationLink { PrivacyPolicyView() } label: {
                        SettingsLabel("Privacy Policy", "hand.raised.fill", .blue)
                    }
                    NavigationLink { AboutSettings() } label: {
                        SettingsLabel("About", "info.circle.fill", .gray)
                    }
                }
            }
            .navigationTitle("Settings")
        }
    }
}

struct SettingsLabel: View {
    let title: LocalizedStringKey
    let symbol: String
    let color: Color

    init(_ title: LocalizedStringKey, _ symbol: String, _ color: Color) {
        self.title = title
        self.symbol = symbol
        self.color = color
    }

    var body: some View {
        Label {
            Text(title)
        } icon: {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: 29, height: 29)
                .background(color.gradient, in: RoundedRectangle(cornerRadius: 7))
        }
    }
}

private struct PlaybackSettings: View {
    @Environment(AppStore.self) private var store
    @AppStorage(HeadphoneControls.settingKey) private var headphoneControls = HeadphoneControls.previousAndNextChapter

    var body: some View {
        @Bindable var store = store
        Form {
            Section("Audio") { SilencePicker() }
            Section("Skip Intervals") {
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
            }
            Section {
                Picker("Headphone Controls", selection: $headphoneControls) {
                    ForEach(HeadphoneControls.allCases) { control in
                        Text(control.rawValue).tag(control)
                    }
                }
                .onChange(of: headphoneControls) { _, selection in
                    AppLog.playback.notice("Headphone controls: \(selection.rawValue, privacy: .public)")
                    store.playback.refreshRemoteCommandAvailability()
                }
            } header: {
                Text("Controls")
            } footer: {
                Text("Choose what the previous and next buttons on your headphones do.")
            }
        }
        .navigationTitle("Playback")
    }
}

private struct AboutSettings: View {
    var body: some View {
        Form {
            LabeledContent("App Name", value: Branding.name)
            if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
                LabeledContent("Version", value: version)
            }
            if let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String {
                LabeledContent("Build", value: build)
            }
        }
        .navigationTitle("About")
    }
}

private struct SubscriptionSettings: View {
    @Environment(AppStore.self) private var store
    @State private var importingOPML = false
    @State private var showingImporter = false
    @State private var showingExporter = false
    @State private var exportDocument = OPMLDocument()
    @State private var opmlMessage: String?

    var body: some View {
        Form {
            Section {
                Button("Import OPML", systemImage: "square.and.arrow.down") {
                    showingImporter = true
                }
                .disabled(importingOPML)
                if importingOPML { ProgressView("Importing feeds…") }
            } header: {
                Text("Import")
            } footer: {
                Text("Import subscriptions from another app. Existing subscriptions and their settings are preserved.")
            }
            Section {
                Button("Export OPML", systemImage: "square.and.arrow.up") {
                    let subscriptions = store.podcasts
                        .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
                        .map { (title: $0.title, feedURL: $0.feedURL) }
                    exportDocument = OPMLDocument(data: OPMLService.export(subscriptions: subscriptions))
                    showingExporter = true
                }
                .disabled(store.podcasts.isEmpty || importingOPML)
            } header: {
                Text("Export")
            } footer: {
                Text("Save your subscriptions for backup or use in another app. Files may contain private feed addresses. Share only with trusted recipients.")
            }
            if let opmlMessage {
                Text(opmlMessage).font(.footnote).textSelection(.enabled)
            }
        }
        .navigationTitle("Subscriptions")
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

private struct AppearanceSettings: View {
    @AppStorage(PlayerControlAccentSetting.key) private var useAccentColor = PlayerControlAccentSetting.defaultValue
    @Environment(AppStore.self) private var store
    @ScaledMetric(relativeTo: .headline) private var headline: CGFloat = 17
    @ScaledMetric(relativeTo: .subheadline) private var subheadline: CGFloat = 15
    @AppStorage(EpisodeRowTextSizeSetting.key) private var episodeRowTextScale = EpisodeRowTextSizeSetting.defaultValue

    var body: some View {
        @Bindable var store = store
        Form {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Podcast Name").font(.system(size: subheadline * episodeRowTextScale)).foregroundStyle(.secondary)
                    Text("Episode Title").font(.system(size: headline * episodeRowTextScale, weight: .bold))
                }
                .accessibilityElement(children: .combine)
                VStack(alignment: .leading, spacing: 8) {
                    LabeledContent("Episode Text Size", value: episodeRowTextScale, format: .percent.precision(.fractionLength(0)))
                    Slider(
                        value: $episodeRowTextScale,
                        in: EpisodeRowTextSizeSetting.range,
                        step: 0.05,
                        label: { Text("Episode Text Size") },
                        tick: { SliderTick($0) },
                        onEditingChanged: { isEditing in
                            guard !isEditing else { return }
                            AppLog.ui.notice("Episode row text size \(Int((episodeRowTextScale * 100).rounded()), privacy: .public)%")
                        }
                    )
                    .accessibilityValue(Text(episodeRowTextScale, format: .percent.precision(.fractionLength(0))))
                }
            } header: {
                Text("Episode Lists")
            } footer: {
                Text("Adjusts text size in episode rows throughout the app.")
            }
            Section {
                Toggle("Use Accent Color", isOn: $useAccentColor)
                    .onChange(of: useAccentColor) { _, enabled in
                        AppLog.ui.notice("Now Playing control accent enabled: \(enabled, privacy: .public)")
                    }
            } header: {
                Text("Now Playing")
            } footer: {
                Text("Applies to tab names, the progress bar and bottom toolbar buttons.")
            }
            Section("Mini-Player") {
                Toggle("Show Chapter Title", isOn: $store.showChapterTitle)
            }
            Section("Artwork & Backgrounds") {
                NavigationLink("Episode Artwork") {
                    Form {
                        Section {
                            ForEach(EpisodeArtworkSurface.allCases) { surface in
                                EpisodeArtworkPicker(surface: surface)
                            }
                        } footer: {
                            Text("Episode artwork falls back to podcast artwork when unavailable.")
                        }
                    }
                    .navigationTitle("Episode Artwork")
                }
                NavigationLink("Backgrounds") {
                    Form {
                        PodcastBackgroundStylePicker(surface: .nowPlaying)
                        PodcastBackgroundStylePicker(surface: .miniPlayer)
                        PodcastBackgroundStylePicker(surface: .episode)
                        PodcastBackgroundStylePicker(surface: .podcast)
                    }
                    .navigationTitle("Backgrounds")
                }
            }
        }
        .navigationTitle("Appearance")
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

private struct NotificationSettings: View {
    @Environment(AppStore.self) private var store
    @AppStorage(NotificationPreferences.showIconBadgeKey) private var showIconBadge = true
    @AppStorage(NotificationPreferences.clearOnOpenKey) private var clearOnOpen = true

    var body: some View {
        let shows = store.podcasts.sorted { $0.displayTitle.localizedStandardCompare($1.displayTitle) == .orderedAscending }
        let selected = shows.count(where: { $0.notificationsEnabled })
        let monitor = store.feedMonitor
        Form {
            Section {
                Toggle("Show Badge", isOn: $showIconBadge)
                    .onChange(of: showIconBadge) { _, enabled in
                        AppDelegate.setAppIconBadgeEnabled(enabled)
                        AppLog.ui.notice("App icon notification badge \(enabled ? "enabled" : "disabled", privacy: .public)")
                    }
                Toggle("Clear Notifications on Open", isOn: $clearOnOpen)
                    .onChange(of: clearOnOpen) { _, enabled in
                        AppLog.ui.notice("Clear notifications on open \(enabled ? "enabled" : "disabled", privacy: .public)")
                    }
            } header: {
                Text("App Icon")
            } footer: {
                Text("Clearing notifications also clears the app icon badge.")
            }
            if !monitor.enabled || !monitor.alerts {
                Section {
                    NavigationLink("Feed Monitoring") { FeedMonitoringSettings() }
                } footer: {
                    Text("Enable Feed Monitoring and New Episode Alerts to receive notifications for selected shows.")
                }
            }
            if shows.isEmpty {
                ContentUnavailableView("No Subscriptions", systemImage: "bell")
            } else {
                Section {
                    if selected > 0 {
                        Button("Turn Off for All Shows", systemImage: "bell.slash") {
                            store.setNotifications(false, for: shows)
                        }
                    }
                    if selected < shows.count {
                        Button("Turn On for All Shows", systemImage: "bell") {
                            store.setNotifications(true, for: shows)
                        }
                    }
                } footer: {
                    Text("\(selected) of \(shows.count) shows selected. Only monitored shows can send new episode alerts.")
                }
                Section {
                    ForEach(shows) { show in
                        Toggle(isOn: store.notificationBinding(for: show)) {
                            HStack(spacing: 12) {
                                PodcastArtwork(url: show.displayArtworkURL, size: 44)
                                    .accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(show.displayTitle).font(.headline)
                                    if !show.displayPublisher.isEmpty {
                                        Text(show.displayPublisher).font(.subheadline).foregroundStyle(.secondary)
                                    }
                                }
                            }
                            .padding(.vertical, 6)
                        }
                    }
                }
            }
        }
        .navigationTitle("Notifications")
        .navigationBarTitleDisplayMode(.inline)
    }
}

extension AppStore {
    func notificationBinding(for show: Podcast) -> Binding<Bool> {
        Binding(get: { show.notificationsEnabled }, set: { self.setNotifications($0, for: [show]) })
    }
}

private struct FeedMonitoringSettings: View {
    @Environment(AppStore.self) private var store
    @State private var host = ""
    @State private var code = ""
    @State private var confirmForget = false

    var body: some View {
        let monitor = store.feedMonitor
        Form {
            Section {
                if monitor.enabled {
                    Toggle("New Episode Alerts", isOn: Binding(get: { monitor.alerts }, set: { enabled in
                        if enabled { Task { await monitor.requestAlerts() } }
                        else { monitor.setAlerts(false) }
                    }))
                    Button("Update Registration") { monitor.retry(store.podcasts) }
                    Button("Stop Monitoring", role: .destructive) { monitor.stop() }
                } else if monitor.stopping {
                    Button("Retry Removal") { monitor.stop() }
                    Button("Forget This Server", role: .destructive) { confirmForget = true }
                        .confirmationDialog("The server may retain your subscriptions and token for up to 30 days.",
                                            isPresented: $confirmForget, titleVisibility: .visible) {
                            Button("Forget This Server", role: .destructive) { monitor.forget() }
                        }
                } else {
                    TextField("Worker hostname", text: $host)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                    SecureField("Pairing code", text: $code)
                    Button("Start Monitoring") {
                        monitor.pair(host: host.trimmingCharacters(in: .whitespacesAndNewlines),
                                     code: code.trimmingCharacters(in: .whitespacesAndNewlines), podcasts: store.podcasts)
                        code = ""
                    }
                }
                if !monitor.pushStatus.isEmpty { Text(monitor.pushStatus).foregroundStyle(.secondary) }
                if !monitor.status.isEmpty { Text(monitor.status).foregroundStyle(.secondary) }
            } footer: {
                Text("Podium sends the Worker your push token, public feed URLs or Apple Podcasts IDs, and personal Patreon RSS links. These links grant access to your paid content. The Worker encrypts them in storage. Turn off individual shows below.")
            }
            if monitor.enabled {
                Section {
                    Picker("Polling Interval", selection: Binding(
                        get: { monitor.pollMinutes }, set: { monitor.setPollMinutes($0) }
                    )) {
                        Text("15 minutes").tag(15)
                        Text("30 minutes").tag(30)
                        Text("1 hour").tag(60)
                        Text("2 hours").tag(120)
                    }
                } header: {
                    Text("Cloudflare Feed Checks")
                } footer: {
                    Text("More frequent checks use more D1 writes. The Worker checks up to six feeds per minute. Silent pushes can refresh changed shows up to twice an hour. Routine refreshes remain hourly. iOS may delay delivery.")
                }
                Section("Coverage") {
                    let total = store.podcasts.count
                    let registered = store.podcasts.filter { monitor.registeredShow($0) }.count
                    let active = store.podcasts.filter { monitor.active($0) }.count
                    if monitor.coverageLoaded {
                        Text("\(active) of \(total) shows monitored")
                            .font(.headline)
                        Text("\(registered) registered · \(total - registered) unregistered")
                    } else {
                        Text("Coverage hasn’t been confirmed yet.")
                            .foregroundStyle(.secondary)
                    }
                    if monitor.remaining > 0 {
                        ProgressView("Checking public feeds · \(monitor.remaining) remaining")
                    }
                    Button("Refresh Coverage") { monitor.updateCoverage() }
                }
                CloudflareUsageSection(monitor: monitor)
                Section("Shows") {
                    ForEach(store.podcasts.sorted { $0.displayTitle.localizedStandardCompare($1.displayTitle) == .orderedAscending }) { show in
                        HStack(spacing: 12) {
                            PodcastArtwork(url: show.displayArtworkURL, size: 44)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 5) {
                                Text(show.displayTitle)
                                Text(monitor.reason(show)).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if !monitor.requiresLocalMonitoring(show) {
                                Toggle("Monitor this show", isOn: Binding(
                                    get: { !monitor.localOnly(show) },
                                    set: { monitor.setLocalOnly(show, !$0) }
                                ))
                                .labelsHidden()
                                .accessibilityLabel("Monitor \(show.displayTitle)")
                            }
                        }
                    }
                }
            }
        }
        .onAppear { monitor.updateCoverage() }
        .navigationTitle("Feed Monitoring")
    }
}

private struct CloudflareUsageSection: View {
    let monitor: FeedMonitor
    @State private var usage: FeedMonitor.CloudflareUsage?
    @State private var loading = true
    @State private var refreshID = 0

    var body: some View {
        Section {
            if let usage {
                meter("Worker requests", usage.requests, limit: 100_000)
                meter("D1 rows read", usage.rowsRead, limit: 5_000_000)
                meter("D1 rows written", usage.rowsWritten, limit: 100_000)
                LabeledContent("Updated") {
                    Text(usage.asOf, format: .dateTime.day().month().hour().minute())
                }
                .foregroundStyle(.secondary)
            } else if loading {
                ProgressView("Loading usage…")
            } else {
                Text("Usage unavailable. Check the Worker’s Cloudflare Analytics setup and try again.")
                    .foregroundStyle(.secondary)
            }
            Button("Refresh Usage") { refreshID += 1 }
                .disabled(loading)
                .task(id: refreshID) {
                    loading = true
                    let snapshot = try? await monitor.cloudflareUsage()
                    guard !Task.isCancelled else { return }
                    usage = snapshot
                    loading = false
                    AppLog.feeds.notice("Cloudflare usage available: \(snapshot != nil)")
                }
        } header: {
            Text("Cloudflare Usage")
        } footer: {
            Text("Account-wide estimates against daily Free plan limits. Usage resets at midnight UTC. Analytics may be delayed.")
        }
    }

    private func meter(_ label: LocalizedStringKey, _ used: Int, limit: Int) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label)
            Text("\(used, format: .number) of \(limit, format: .number)")
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(.secondary)
            ProgressView(value: Double(min(used, limit)), total: Double(limit))
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .combine)
    }
}
