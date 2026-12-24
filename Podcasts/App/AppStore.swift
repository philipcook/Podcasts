import Foundation
import Network
import AVFoundation
import SwiftData
import Observation
import OSLog
import SwiftUI
import UIKit

enum EpisodeList: String {
    case queue, inbox, someday
}

@Observable @MainActor final class AppStore {
    let context: ModelContext
    @ObservationIgnored let container: ModelContainer
    var podcasts: [Podcast] = []
    var episodes: [Episode] = []
    var shortcutChapterJobs: [ShortcutChapterJob] = []
    var sharingEpisodeID: UUID?
    var sharingPodcastID: UUID?
    var errorMessage: String?
    var refreshing = false
    private(set) var networkAvailable: Bool?
    @ObservationIgnored private var pathMonitor: NWPathMonitor?
    @ObservationIgnored var refreshDeferred = false
    let feedMonitor = FeedMonitor()
    var failedFeedCount = 0
    var refreshMessage: String?
    var playbackMessage: String?
    var preparingStreamID: UUID?
    @ObservationIgnored var streamPreparation: Task<Void, Never>?
    @ObservationIgnored private var interactionDepth = 0
    @ObservationIgnored private var interactionWork: Task<Void, Never>?
    @ObservationIgnored private var interactionDownloads: [(id: UUID, placement: Placement)] = []
    /// Long enough for the context menu dismissal to begin before the save occupies the main actor.
    private static let interactionSaveDelay = Duration.milliseconds(400)

    var deferNetworkWork: Bool { networkAvailable == false || (pathMonitor != nil && networkAvailable == nil) }

    private(set) var usesMobileData = false
    func downloadPolicyChanged() { resumeWaitingDownloads() }

    func monitorNetwork() {
        guard pathMonitor == nil else { return }
        let monitor = NWPathMonitor()
        pathMonitor = monitor
        monitor.pathUpdateHandler = { @Sendable [weak self] path in
            let available = path.status == .satisfied
            let mobile = path.usesInterfaceType(.cellular)
            Task { @MainActor in
                guard let self else { return }
                let changedInterface = self.usesMobileData != mobile
                self.usesMobileData = mobile
                self.updateNetwork(available)
                if changedInterface && !mobile && available { self.resumeWaitingDownloads() }
            }
        }
        monitor.start(queue: DispatchQueue(label: "org.philipcook.Podcasts.network"))
    }

    func updateNetwork(_ available: Bool) {
        guard networkAvailable != available else { return }
        networkAvailable = available
        AppLog.feeds.notice("Network available: \(available, privacy: .public)")
        if !available, refreshing {
            refreshTask?.cancel()
            refreshDeferred = true
        }
        if available {
            refreshMessage = nil
            playbackMessage = nil
            resumeWaitingDownloads()
            if refreshDeferred { refresh() }
        }
    }

    func resumeWaitingDownloads() {
        guard !deferNetworkWork else { return }
        for episode in episodes where ["Waiting for connection", "Waiting for Wi-Fi"].contains(episode.downloadState) {
            startRequestedDownload(episode)
        }
    }

    var showPlayer = false { didSet { if showPlayer != oldValue { AppLog.ui.notice("Player sheet \(self.showPlayer ? "opened" : "closed", privacy: .public)") } } }
    var subscriptionSheet: SubscriptionSheet? {
        didSet {
            AppLog.ui.notice("Subscription sheet \(self.subscriptionSheet == nil ? "closed" : "opened", privacy: .public)")
        }
    }
    enum InboxRoute: Hashable {
        case episode(UUID)
        case podcast(UUID)
    }
    var inboxPath: [InboxRoute] = []

    func openEpisodeAlert(_ identifier: String) {
        guard let id = EpisodeAlert.episodeID(from: identifier) else { return }
        showPlayer = false
        subscriptionSheet = nil
        selectedTab = 1
        guard episode(withID: id) != nil else {
            inboxPath = []
            refreshMessage = String(localized: "This episode is no longer in your library.")
            AppLog.ui.notice("Opened Inbox for a removed episode notification")
            return
        }
        inboxPath = [.episode(id)]
        AppLog.ui.notice("Opened episode details in Inbox from notification")
    }

    var selectedTab = 0 { didSet { if selectedTab != oldValue { AppLog.ui.notice("Selected tab \(self.selectedTab)") } } }
    var accentColor = Color(uiColor: ArtworkAccent.fallbackColor)
    var backgroundAccentColor = Color(uiColor: ArtworkAccent.neutralProgressColor)
    var refreshedArtwork: [String: UIImage] = [:]
    @ObservationIgnored lazy var downloads = DownloadManager(store: self)
    @ObservationIgnored lazy var listeningStats = ListeningStats(defaults: defaults)
    @ObservationIgnored lazy var playback = PlaybackController(store: self)
    @ObservationIgnored lazy var analysis = AnalysisCoordinator(store: self)
    @ObservationIgnored lazy var widgets = WidgetPublisher(store: self)
    @ObservationIgnored var shortcutNotifier: @MainActor (Episode) async throws -> Void = {
        try await ChapterAutomation.transcriptAvailable(for: $0)
    }
    @ObservationIgnored var shortcutDispatchAttempts: [UUID: UUID] = [:]
    @ObservationIgnored let logger = AppLog.library
    @ObservationIgnored var refreshingPush = false
    @ObservationIgnored var refreshTask: Task<Void, Never>?
    @ObservationIgnored var maintenanceTask: Task<Void, Never>?
    @ObservationIgnored var accentArtworkTask: Task<Void, Never>?
    @ObservationIgnored var accentArtworkKey: String?
    @ObservationIgnored private var launched = false
    @ObservationIgnored let defaults: UserDefaults
    static let refreshAttemptKey = "library.lastFeedRefreshAttempt"
    private static let episodeArtworkFeedMetadataVersionKey = "feeds.episodeArtworkMetadataVersion"
    private static let markerLeadInMigrationKey = "chapters.markerLeadInApplied"
    static let includedChapterKindsKey = "chapters.includedKinds"
    private static let rewindIntervalKey = "playback.rewindInterval"
    private static let forwardIntervalKey = "playback.forwardInterval"
    private static let queueCustomOrderKey = "queue.customOrder"
    private static let showChapterTitleKey = "playback.showChapterTitle"
    private static let swipeActionsKey = "episode.swipeActions"
    private(set) var swipeActions: [String: String]
    static let chapterRulesKey = "chapters.playbackRules"
    var chapterRules: [String: String]
    private(set) var queueOldestFirst: Bool
    private(set) var inboxOldestFirst: Bool
    private(set) var somedayOldestFirst: Bool
    private(set) var queueUsesCustomOrder: Bool
    var rewindInterval: PlaybackSkipInterval {
        didSet {
            guard rewindInterval != oldValue else { return }
            defaults.set(rewindInterval.rawValue, forKey: Self.rewindIntervalKey)
            AppLog.playback.notice("Rewind interval: \(self.rewindInterval.rawValue, privacy: .public)s")
            playback.refreshRemoteSkipIntervals()
        }
    }
    var forwardInterval: PlaybackSkipInterval {
        didSet {
            guard forwardInterval != oldValue else { return }
            defaults.set(forwardInterval.rawValue, forKey: Self.forwardIntervalKey)
            AppLog.playback.notice("Forward interval: \(self.forwardInterval.rawValue, privacy: .public)s")
            playback.refreshRemoteSkipIntervals()
        }
    }
    var showChapterTitle: Bool {
        didSet {
            guard showChapterTitle != oldValue else { return }
            defaults.set(showChapterTitle, forKey: Self.showChapterTitleKey)
            AppLog.playback.notice("Show chapter title in mini-player: \(self.showChapterTitle, privacy: .public)")
            playback.refreshNowPlaying()
            widgets.setNeedsPublish()
        }
    }

    var nextRefreshDate: Date? {
        (defaults.object(forKey: Self.refreshAttemptKey) as? Date)?
            .addingTimeInterval(3600)
    }

    var currentEpisode: Episode?
    @ObservationIgnored var episodesByID: [UUID: Episode] = [:]
    var current: Episode? {
        if let currentEpisode, currentEpisode.placement == .current { return currentEpisode }
        return episodes.first { $0.placement == .current }
    }
    func episode(withID id: UUID) -> Episode? { episodesByID[id] ?? episodes.first { $0.id == id } }
    private var episodeListsVersion = 0
    @ObservationIgnored private var episodeLists: [EpisodeList: [Episode]] = [:]

    private func cachedEpisodes(for list: EpisodeList, build: () -> [Episode]) -> [Episode] {
        _ = episodeListsVersion
        if let cached = episodeLists[list] { return cached }
        let rows = withObservationTracking(build) { [weak self] in
            // Model mutations are main-actor isolated; invalidate before the next list read.
            MainActor.assumeIsolated {
                self?.episodeLists.removeValue(forKey: list)
                self?.episodeListsVersion &+= 1
            }
        }
        episodeLists[list] = rows
        return rows
    }

    var queue: [Episode] {
        cachedEpisodes(for: .queue) {
            let queued = episodes.filter { $0.placement == .queued }
            guard queueUsesCustomOrder else { return sortedByPublication(queued, oldestFirst: queueOldestFirst) }
            return queued.sorted {
                if $0.queueOrder != $1.queueOrder { return $0.queueOrder < $1.queueOrder }
                return $0.identity < $1.identity
            }
        }
    }
    var inbox: [Episode] {
        cachedEpisodes(for: .inbox) {
            sortedByPublication(episodes.filter { $0.placement == .inbox && !$0.played },
                                oldestFirst: inboxOldestFirst)
        }
    }
    var someday: [Episode] {
        cachedEpisodes(for: .someday) {
            sortedByPublication(episodes.filter { $0.placement == .someday }, oldestFirst: somedayOldestFirst)
        }
    }

    private func sortedByPublication(_ episodes: [Episode], oldestFirst: Bool) -> [Episode] {
        episodes.sorted {
            if $0.published != $1.published {
                return oldestFirst ? $0.published < $1.published : $0.published > $1.published
            }
            return $0.identity < $1.identity
        }
    }

    func setSort(for list: EpisodeList, oldestFirst: Bool) {
        switch list {
        case .queue:
            queueOldestFirst = oldestFirst
            if queueUsesCustomOrder {
                queueUsesCustomOrder = false
                defaults.set(false, forKey: Self.queueCustomOrderKey)
            }
        case .inbox:
            inboxOldestFirst = oldestFirst
        case .someday:
            somedayOldestFirst = oldestFirst
        }
        defaults.set(oldestFirst, forKey: "sort.\(list.rawValue).oldestFirst")
        AppLog.ui.notice("Sort \(list.rawValue, privacy: .public) oldest first: \(oldestFirst, privacy: .public)")
    }

    func useManualQueueOrder() {
        useCustomQueueOrder()
    }

    func useCustomQueueOrder() {
        guard !queueUsesCustomOrder else { return }
        queueUsesCustomOrder = true
        defaults.set(true, forKey: Self.queueCustomOrderKey)
        AppLog.library.notice("Queue switched to custom order")
    }

    init(context: ModelContext, defaults: UserDefaults = .standard) throws {
        self.context = context
        self.defaults = defaults
        swipeActions = defaults.dictionary(forKey: Self.swipeActionsKey) as? [String: String] ?? [:]
        queueOldestFirst = defaults.bool(forKey: "sort.queue.oldestFirst")
        inboxOldestFirst = defaults.bool(forKey: "sort.inbox.oldestFirst")
        somedayOldestFirst = defaults.bool(forKey: "sort.someday.oldestFirst")
        queueUsesCustomOrder = defaults.bool(forKey: Self.queueCustomOrderKey)
        chapterRules = defaults.dictionary(forKey: Self.chapterRulesKey) as? [String: String] ?? [:]
        rewindInterval = PlaybackSkipInterval(rawValue: defaults.integer(forKey: Self.rewindIntervalKey)) ?? .thirty
        forwardInterval = PlaybackSkipInterval(rawValue: defaults.integer(forKey: Self.forwardIntervalKey)) ?? .sixty
        showChapterTitle = defaults.bool(forKey: Self.showChapterTitleKey)
        container = context.container
        context.autosaveEnabled = false
        podcasts = try context.fetch(FetchDescriptor<Podcast>())
        Self.migrateEpisodeArtworkFeedMetadata(in: defaults, podcastIDs: podcasts.map(\.id))
        episodes = try context.fetch(FetchDescriptor<Episode>())
        shortcutChapterJobs = try context.fetch(FetchDescriptor<ShortcutChapterJob>())
        episodesByID = Dictionary(episodes.map { ($0.id, $0) }) { first, duplicate in
            AppLog.library.error("Duplicate episode ID: \(first.id.uuidString, privacy: .public)")
            return first
        }
        currentEpisode = episodes.first { $0.placement == .current }
        for episode in episodes where episode.analysisMediaID != nil &&
            episode.analysisState != "Regenerate chapters for updated markers" &&
            episode.analysisPrompt?.hasPrefix(ChapterAnalysisVersion.importPrefix) != true &&
            episode.analysisPrompt?.hasPrefix(ChapterAnalysisVersion.prefix) != true {
            guard episode.chapters.contains(where: { $0.kind == .intro || $0.kind == .outro }) else { continue }
            let matchingSpeech = episode.savedTranscriptMediaID == episode.analysisMediaID ? episode.savedTranscript : []
            let edges = EpisodeBookends(speech: matchingSpeech, show: podcast(for: episode)?.title ?? "",
                                        duration: episode.duration ?? 0)
            if let repaired = edges.repairing(episode.chapters) {
                episode.chapters = repaired
                if !episode.pendingGeneration { episode.analysisState = "Regenerate chapters for updated markers" }
            }
        }
        var migratedBreaks = 0
        for episode in episodes {
            migratedBreaks += ShortcutChapters.migrateLegacyUnconfirmedBreaks(&episode.chapters)
            if episode.hasImportedChapters, let first = episode.chapters.first, first.start > 0 {
                let speechStart = episode.savedTranscriptMediaID == episode.analysisMediaID
                    ? episode.savedTranscript.first?.start : nil
                ShortcutChapters.coverOpening(&episode.chapters, firstSpeech: speechStart)
            }
            if episode.analysisState == "Chapters ready with basic titles" { episode.analysisState = "Chapters ready" }
            if let message = episode.analysisError, let suffix = message.range(of: "Some editorial chapters have basic titles.") {
                let remaining = message[..<suffix.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
                episode.analysisError = remaining.isEmpty ? nil : remaining
            }
        }
        if migratedBreaks > 0 {
            AppLog.chapters.notice("Reclassified \(migratedBreaks, privacy: .public) legacy imported breaks as adverts")
        }
        if !defaults.bool(forKey: Self.markerLeadInMigrationKey) {
            var led = 0
            for episode in episodes where episode.analysisMediaID != nil &&
                episode.savedTranscriptMediaID == episode.analysisMediaID {
                let chapters = ChapterValidation.leadingIntoMarkers(episode.chapters, transcript: episode.savedTranscript)
                guard chapters != episode.chapters else { continue }
                episode.chapters = chapters
                led += 1
            }
            defaults.set(true, forKey: Self.markerLeadInMigrationKey)
            AppLog.chapters.notice("Started saved markers before their first word in \(led, privacy: .public) episodes")
        }
        if context.hasChanges { persist() }
    }
    func podcast(for episode: Episode) -> Podcast? { podcasts.first { $0.id == episode.podcastID } }
    func swipeAction(section: EpisodeSwipeSection, gesture: EpisodeSwipeGesture) -> EpisodeAction? {
        guard let value = swipeActions["\(section.rawValue).\(gesture.rawValue)"],
              let action = EpisodeAction(rawValue: value), section.actions.contains(action) else { return nil }
        return action
    }

    func setSwipeAction(_ action: EpisodeAction?, section: EpisodeSwipeSection, gesture: EpisodeSwipeGesture) {
        if let action, !section.actions.contains(action) { return }
        let key = "\(section.rawValue).\(gesture.rawValue)"
        guard swipeActions[key] != action?.rawValue else { return }
        swipeActions[key] = action?.rawValue
        defaults.set(swipeActions, forKey: Self.swipeActionsKey)
        AppLog.ui.notice("Swipe action \(key, privacy: .public): \(action?.rawValue ?? "none", privacy: .public)")
    }
    // Views observe only the version, so reading a cached count never mutates observed state mid-render.
    private var unplayedCountsVersion = 0
    @ObservationIgnored private var unplayedCounts: [UUID: Int]?

    func unplayedEpisodeCount(for podcast: Podcast) -> Int {
        _ = unplayedCountsVersion
        if let unplayedCounts { return unplayedCounts[podcast.id, default: 0] }
        let counts = withObservationTracking {
            episodes.reduce(into: [UUID: Int]()) { counts, episode in
                if !episode.played && episode.placement != .history {
                    counts[episode.podcastID, default: 0] += 1
                }
            }
        } onChange: { [weak self] in
            // Library models are main-actor owned; invalidate synchronously before the next read.
            MainActor.assumeIsolated {
                self?.unplayedCounts = nil
                self?.unplayedCountsVersion &+= 1
            }
        }
        unplayedCounts = counts
        return counts[podcast.id, default: 0]
    }

    static func migrateEpisodeArtworkFeedMetadata(in defaults: UserDefaults, podcastIDs: [UUID]) {
        guard defaults.integer(forKey: episodeArtworkFeedMetadataVersionKey) < 2 else { return }
        for id in podcastIDs {
            defaults.removeObject(forKey: "feed.validators." + id.uuidString)
        }
        defaults.set(2, forKey: episodeArtworkFeedMetadataVersionKey)
        AppLog.feeds.notice("Cleared cached feed validators to refresh episode artwork metadata")
    }

    private(set) var historyRevision = 0
    @ObservationIgnored private var historyChanged = false

    func recordHistory(_ episode: Episode, played: Bool) {
        episode.historyDate = .now
        episode.historyPlayed = played
        historyChanged = true
    }

    func save() throws {
        try context.save()
        if historyChanged {
            historyChanged = false
            historyRevision += 1
        }
    }
    func persist() {
        if interactionDepth > 0 {
            scheduleInteractionWork()
            return
        }
        do { try save() } catch { report(error) }
    }

    /// Runs a context menu or swipe action without waiting for the main-actor SwiftData save or download
    /// bookkeeping, which otherwise delays the menu dismissal and row update. Model changes apply immediately.
    func performInteraction(_ action: () -> Void) {
        interactionDepth += 1
        defer { interactionDepth -= 1 }
        action()
    }

    private func scheduleInteractionWork() {
        guard interactionWork == nil else { return }
        interactionWork = Task { [weak self] in
            try? await Task.sleep(for: Self.interactionSaveDelay)
            guard !Task.isCancelled else { return }
            self?.finishInteractionWork()
        }
    }

    /// Saves deferred action changes and starts their downloads. Also called on backgrounding and termination.
    func finishInteractionWork() {
        interactionWork?.cancel()
        interactionWork = nil
        let pending = interactionDownloads
        interactionDownloads = []
        guard context.hasChanges || !pending.isEmpty else { return }
        logger.notice("Saving deferred action changes; downloads: \(pending.count, privacy: .public)")
        if context.hasChanges { persist() }
        for (id, placement) in pending {
            // Skip episodes moved elsewhere before the deferred work ran.
            guard let episode = episode(withID: id), episode.placement == placement else { continue }
            startRequestedDownload(episode)
        }
    }

    func cancelDeferredDownload(_ episode: Episode) {
        interactionDownloads.removeAll { $0.id == episode.id }
    }

    /// Download starts save before resuming their task, so interactive actions start them with the deferred save.
    func deferInteractionDownload(_ episode: Episode) -> Bool {
        guard interactionDepth > 0 else { return false }
        cancelDeferredDownload(episode)
        interactionDownloads.append((episode.id, episode.placement))
        scheduleInteractionWork()
        return true
    }
    func report(_ error: Error) {
        logger.error("\((error as NSError).code, privacy: .public)")
        errorMessage = error.localizedDescription
    }

    func launch() {
        guard !launched else { return }
        launched = true
        logger.notice("Launch: \(self.podcasts.count) podcasts, \(self.episodes.count) episodes")
        playback.restore()
        retryRemovedAudio()
        downloads.reconnect()
        for episode in episodes where episode.placement == .queued || episode.placement == .current {
            preparePlaybackChapters(episode)
        }
        if shortcutChapterAutomationEnabled {
            for episode in episodes where episode.pendingGeneration && episode.localFilename != nil {
                enqueueShortcutChapters(episode, dispatch: false)
            }
        }
        dispatchShortcutChapters()
        maintainLibrary()
        refreshAccentColor()
        widgets.publish()
        refresh()
        BackgroundWork.schedule()
    }
    func foreground() {
        logger.notice("Foreground")
        resumeWaitingDownloads()
        HomeScreenSceneDelegate.updateShortcut(playing: playback.playing || playback.isStarting)
        maintainLibrary()
        resumeAnalysis()
        dispatchShortcutChapters()
        refreshAccentColor()
        widgets.setNeedsPublish()
        refresh()
        BackgroundWork.schedule()
    }

}

struct OPMLImportSummary {
    let imported: Int
    let skipped: Int
    let failures: [String]

    var message: String {
        var lines = ["Imported \(imported) feed\(imported == 1 ? "" : "s")."]
        if skipped > 0 {
            lines.append("Skipped \(skipped) duplicate or already subscribed feed entr\(skipped == 1 ? "y" : "ies").")
        }
        if !failures.isEmpty {
            lines.append("Could not import \(failures.count) feed\(failures.count == 1 ? "" : "s"):")
            lines.append(contentsOf: failures.prefix(3))
            if failures.count > 3 {
                lines.append("and \(failures.count - 3) more.")
            }
        }
        return lines.joined(separator: "\n")
    }
}
