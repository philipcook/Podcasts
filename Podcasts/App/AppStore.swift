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
    var errorMessage: String?
    var refreshing = false
    private(set) var networkAvailable: Bool?
    @ObservationIgnored private var pathMonitor: NWPathMonitor?
    @ObservationIgnored private var refreshDeferred = false
    private(set) var failedFeedCount = 0
    var refreshMessage: String?
    var playbackMessage: String?
    private(set) var preparingStreamID: UUID?
    @ObservationIgnored private var streamPreparation: Task<Void, Never>?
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
        monitor.pathUpdateHandler = { [weak self] path in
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
            download(episode)
        }
    }

    var showPlayer = false { didSet { if showPlayer != oldValue { AppLog.ui.notice("Player sheet \(self.showPlayer ? "opened" : "closed", privacy: .public)") } } }
    var subscriptionSheet: SubscriptionSheet? {
        didSet {
            AppLog.ui.notice("Subscription sheet \(self.subscriptionSheet == nil ? "closed" : "opened", privacy: .public)")
        }
    }
    var selectedTab = 0 { didSet { if selectedTab != oldValue { AppLog.ui.notice("Selected tab \(self.selectedTab)") } } }
    var accentColor = Color(uiColor: .systemBlue)
    var backgroundAccentColor = Color(uiColor: .systemBackground)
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
    @ObservationIgnored private let logger = AppLog.library
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var maintenanceTask: Task<Void, Never>?
    @ObservationIgnored private var accentArtworkTask: Task<Void, Never>?
    @ObservationIgnored private var accentArtworkKey: String?
    @ObservationIgnored private var launched = false
    @ObservationIgnored let defaults: UserDefaults
    private static let refreshAttemptKey = "library.lastFeedRefreshAttempt"
    private static let episodeArtworkFeedMetadataVersionKey = "feeds.episodeArtworkMetadataVersion"
    static let includedChapterKindsKey = "chapters.includedKinds"
    private static let rewindIntervalKey = "playback.rewindInterval"
    private static let forwardIntervalKey = "playback.forwardInterval"
    private static let queueCustomOrderKey = "queue.customOrder"
    private static let automaticDownloadAnalysisKey = "chapters.automaticDownloadAnalysis"
    private static let showChapterTitleKey = "playback.showChapterTitle"
    private static let swipeActionsKey = "episode.swipeActions"
    private(set) var swipeActions: [String: String]
    var includedChapterKinds: Set<ChapterKind>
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
    var automaticallyAnalyzeDownloads: Bool {
        didSet {
            guard automaticallyAnalyzeDownloads != oldValue else { return }
            defaults.set(automaticallyAnalyzeDownloads, forKey: Self.automaticDownloadAnalysisKey)
            AppLog.chapters.notice("Automatic download analysis: \(self.automaticallyAnalyzeDownloads, privacy: .public)")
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

    private func useCustomQueueOrder() {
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
        includedChapterKinds = Set((defaults.stringArray(forKey: Self.includedChapterKindsKey) ?? [])
            .compactMap(ChapterKind.init(rawValue:)))
        rewindInterval = PlaybackSkipInterval(rawValue: defaults.integer(forKey: Self.rewindIntervalKey)) ?? .thirty
        forwardInterval = PlaybackSkipInterval(rawValue: defaults.integer(forKey: Self.forwardIntervalKey)) ?? .sixty
        automaticallyAnalyzeDownloads = defaults.object(forKey: Self.automaticDownloadAnalysisKey) as? Bool ?? true
        showChapterTitle = defaults.bool(forKey: Self.showChapterTitleKey)
        container = context.container
        context.autosaveEnabled = false
        podcasts = try context.fetch(FetchDescriptor<Podcast>())
        Self.migrateEpisodeArtworkFeedMetadata(in: defaults, podcastIDs: podcasts.map(\.id))
        episodes = try context.fetch(FetchDescriptor<Episode>())
        shortcutChapterJobs = try context.fetch(FetchDescriptor<ShortcutChapterJob>())
        episodesByID = Dictionary(uniqueKeysWithValues: episodes.map { ($0.id, $0) })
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
        for episode in episodes {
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

    func save() throws { try context.save() }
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
            download(episode)
        }
    }

    /// Download starts save before resuming their task, so interactive actions start them with the deferred save.
    func deferInteractionDownload(_ episode: Episode) -> Bool {
        guard interactionDepth > 0 else { return false }
        if !interactionDownloads.contains(where: { $0.id == episode.id }) {
            interactionDownloads.append((episode.id, episode.placement))
        }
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
    func importNewSubscription(_ feed: PodcastFeed, into podcast: Podcast) {
        // A new podcast UUID cannot have existing episodes. Only deduplicate this feed.
        var index: [String: Episode] = [:]
        index.reserveCapacity(feed.episodes.count)
        updatePodcast(feed, podcast: podcast)
        let latest = feed.episodes.max { $0.published < $1.published }?.key
        for item in feed.episodes {
            if let episode = merge(item, into: podcast, index: &index), item.key != latest { episode.placement = .history }
        }
    }
    private func updatePodcast(_ feed: PodcastFeed, podcast: Podcast) {
        if podcast.title != feed.title { podcast.title = feed.title }
        if podcast.publisher != feed.publisher { podcast.publisher = feed.publisher }
        if podcast.summary != feed.summary { podcast.summary = feed.summary }
        if podcast.artworkURL != feed.artworkURL {
            podcast.artworkURL = feed.artworkURL
            refreshAccentColor()
        }
        if podcast.language != feed.language { podcast.language = feed.language }
        podcast.lastRefreshed = .now
    }
    @discardableResult
    private func merge(_ item: FeedEpisode, into podcast: Podcast, index: inout [String: Episode]) -> Episode? {
        let identity = podcast.id.uuidString + "|" + item.key
        if let episode = index[identity] {
            if let url = item.chapterURL { defaults.set(url, forKey: "publisher.url.\(episode.id)") }
            if episode.enclosureURL != item.enclosureURL {
                guard episode.placement != .current else { return nil }
                episode.enclosureURL = item.enclosureURL
                if episode.localFilename == nil { episode.fileSize = nil }
            }
            if episode.title != item.title { episode.title = item.title }
            if episode.episodeArtworkURL != item.artworkURL { episode.episodeArtworkURL = item.artworkURL }
            if episode.notes != item.notes { episode.notes = item.notes }
            if episode.published != item.published { episode.published = item.published }
            if episode.duration == nil, let duration = item.duration { episode.duration = duration }
            if episode.localFilename == nil, let size = item.fileSize, episode.fileSize != size { episode.fileSize = size }
            return nil
        } else {
            let episode = Episode(podcastID: podcast.id, identity: identity, title: item.title,
                                  enclosureURL: item.enclosureURL, published: item.published,
                                  duration: item.duration, notes: item.notes)
            if let url = item.chapterURL { defaults.set(url, forKey: "publisher.url.\(episode.id)") }
            episode.episodeArtworkURL = item.artworkURL
            episode.fileSize = item.fileSize
            episode.placement = .inbox
            context.insert(episode)
            episodes.append(episode)
            episodesByID[episode.id] = episode
            index[identity] = episode
            return episode
        }
    }
    func refresh(manual: Bool = false) {
        _ = beginRefresh(now: .now, manual: manual, loadFeed: nil)
    }
    func refreshArtwork(for podcast: Podcast) async throws {
        let previousURL = podcast.artworkURL
        let feed = try await FeedService.load(podcast.feedURL)
        guard let artworkURL = feed.artworkURL, let url = URL(string: artworkURL) else {
            throw AppFailure.message("The podcast feed does not provide artwork.")
        }
        let (data, _) = try await FeedService.fetchData(url, accept: "image/*")
        guard let image = UIImage(data: data) else {
            throw AppFailure.message("The podcast artwork is not a valid image.")
        }
        try Task.checkCancellation()
        guard podcasts.contains(where: { $0.id == podcast.id }), podcast.artworkURL == previousURL else {
            throw AppFailure.message("The podcast changed while its artwork was refreshing. Try again.")
        }
        podcast.artworkURL = artworkURL
        do {
            try save()
        } catch {
            podcast.artworkURL = previousURL
            throw error
        }
        URLCache.shared.removeCachedResponse(for: URLRequest(url: url))
        ArtworkCache.shared.replace(data, for: url)
        refreshedArtwork[artworkURL] = ArtworkCache.downsample(data, pixelSize: 1024) ?? image
        accentArtworkKey = nil
        refreshAccentColor()
    }
    func refreshFeeds(now: Date = .now, manual: Bool = false,
                      loadFeed: (@Sendable (String) async throws -> PodcastFeed)? = nil) async {
        guard !Task.isCancelled, let task = beginRefresh(now: now, manual: manual, loadFeed: loadFeed) else { return }
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        if manual && !Task.isCancelled {
            if networkAvailable == false { refreshMessage = String(localized: "Feed refresh is waiting for a connection.") }
            else if task.isCancelled { return }
            else if failedFeedCount > 0 { refreshMessage = String(localized: "Some feeds could not be refreshed.") }
            else { refreshMessage = String(localized: "Feeds are up to date.") }
        }
    }
    private func beginRefresh(now: Date, manual: Bool,
                              loadFeed: (@Sendable (String) async throws -> PodcastFeed)?) -> Task<Void, Never>? {
        if let refreshTask { return refreshTask }
        guard !podcasts.isEmpty else { return nil }
        if deferNetworkWork {
            refreshDeferred = true
            if manual { refreshMessage = String(localized: "Feed refresh is waiting for a connection.") }
            return nil
        }
        refreshDeferred = false
        if let nextRefreshDate, now < nextRefreshDate {
            if manual { refreshMessage = String(localized: "Feeds have already been checked this hour.") }
            AppLog.feeds.notice("Refresh skipped; next allowed \(self.nextRefreshDate?.formatted(.iso8601) ?? "never", privacy: .public)")
            return nil
        }
        AppLog.feeds.notice("\(manual ? "Manual refresh" : "Refresh") started for \(self.podcasts.count) podcasts")
        refreshMessage = nil
        failedFeedCount = 0
        refreshing = true
        let task = Task(priority: .utility) {
            defer {
                refreshing = false
                refreshTask = nil
                if refreshDeferred && networkAvailable == true { refresh() }
            }
            await performRefresh(now: now, loadFeed: loadFeed)
        }
        refreshTask = task
        return task
    }
    private struct RefreshJob: Sendable {
        let podcastID: UUID
        let feedURL: String
        let validators: [String: String]
    }
    nonisolated private static func load(_ job: RefreshJob,
                                         using fetch: @escaping @Sendable (String, [String: String]) async throws -> PodcastFeed?)
        async -> (RefreshJob, Result<PodcastFeed?, Error>) {
        do {
            return (job, .success(try await fetch(job.feedURL, job.validators)))
        } catch {
            return (job, .failure(error))
        }
    }
    private func apply(_ result: Result<PodcastFeed?, Error>, to podcast: Podcast,
                       index: inout [String: Episode]) async {
        if case .failure(let error) = result {
            if !Task.isCancelled {
                failedFeedCount += 1
                AppLog.feeds.notice("Feed request failed: \((error as NSError).code, privacy: .public)")
            }
            return
        }
        do {
            guard let feed = try result.get() else {
                AppLog.feeds.notice("Feed unchanged: \(podcast.id.uuidString, privacy: .public)")
                return
            }
            AppLog.feeds.notice("Feed loaded: \(podcast.id.uuidString, privacy: .public), \(feed.episodes.count) items")
            updatePodcast(feed, podcast: podcast)
            var batchStart = ContinuousClock.now
            var receivedForDownload: [UUID] = []
            var filteredCount = 0
            for (offset, item) in feed.episodes.enumerated() {
                if let episode = merge(item, into: podcast, index: &index) {
                    if EpisodeRules.matchesAutoArchiveFilter(episode.title, filters: podcast.autoArchiveFilters) {
                        episode.placement = .history
                        filteredCount += 1
                    } else if podcast.autoDownload {
                        receivedForDownload.append(episode.id)
                    }
                }
                if (offset + 1).isMultiple(of: 50) || ContinuousClock.now - batchStart >= .milliseconds(8) {
                    if context.hasChanges { try save() }
                    startAutomaticDownloads(receivedForDownload)
                    receivedForDownload.removeAll(keepingCapacity: true)
                    // A timed suspension gives the main run loop time to render and handle input.
                    try await Task.sleep(for: .milliseconds(1))
                    batchStart = .now
                }
            }
            try save()
            startAutomaticDownloads(receivedForDownload)
            if filteredCount > 0 {
                AppLog.feeds.notice("Auto-archived \(filteredCount) new episodes by title filter: \(podcast.id.uuidString, privacy: .public)")
                listeningStats.recordAutoArchived(filteredCount)
            }
            defaults.set(feed.validators, forKey: "feed.validators." + podcast.id.uuidString)
        } catch {
            AppLog.feeds.error("Feed failed: \(podcast.id.uuidString, privacy: .public): \((error as NSError).code, privacy: .public)")
            if !Task.isCancelled { report(AppFailure.message("\(podcast.title): \(error.localizedDescription)")) }
        }
    }
    private func performRefresh(now: Date, loadFeed: (@Sendable (String) async throws -> PodcastFeed)?) async {
        var index: [String: Episode] = [:]
        for (offset, episode) in episodes.enumerated() {
            index[episode.identity] = episode
            if offset.isMultiple(of: 100) {
                do { try await Task.sleep(for: .milliseconds(1)) }
                catch is CancellationError { return }
                catch { report(error); return }
            }
        }
        let ordered = podcasts.sorted { $0.id.uuidString < $1.id.uuidString }
        guard !ordered.isEmpty, !Task.isCancelled, !deferNetworkWork else { return }
        // Charge the hourly allowance only once network work is about to start.
        defaults.set(now, forKey: Self.refreshAttemptKey)
        let cursorKey = "library.nextRefreshPodcast"
        let start = ordered.firstIndex { $0.id.uuidString == defaults.string(forKey: cursorKey) } ?? 0
        let jobs = (ordered[start...] + ordered[..<start]).map {
            RefreshJob(podcastID: $0.id, feedURL: $0.feedURL,
                       validators: defaults.dictionary(forKey: "feed.validators." + $0.id.uuidString) as? [String: String] ?? [:])
        }
        // Tests and production share one fetch path so injected loaders exercise the same task-group code.
        let fetch: @Sendable (String, [String: String]) async throws -> PodcastFeed? = loadFeed.map { load in
            { url, _ in try await load(url) }
        } ?? { url, validators in try await FeedService.refresh(url, validators: validators) }
        // Each child returns the job it loaded, and results are matched by podcast ID and feed URL.
        // A nested scheduling function that captured a mutable counter was miscompiled under -O,
        // which applied every feed to the first pending podcast.
        await withTaskGroup(of: (RefreshJob, Result<PodcastFeed?, Error>).self) { group in
            var submitted = 0
            while submitted < min(3, jobs.count) {
                let job = jobs[submitted]
                submitted += 1
                defaults.set(jobs[submitted % jobs.count].podcastID.uuidString, forKey: cursorKey)
                group.addTask { await Self.load(job, using: fetch) }
            }
            while let (job, result) = await group.next() {
                guard !Task.isCancelled else { group.cancelAll(); return }
                // Skip podcasts unsubscribed or changed while their feed was loading.
                if let podcast = podcasts.first(where: { $0.id == job.podcastID }), podcast.feedURL == job.feedURL {
                    await apply(result, to: podcast, index: &index)
                }
                guard submitted < jobs.count, !Task.isCancelled else { continue }
                let next = jobs[submitted]
                submitted += 1
                defaults.set(jobs[submitted % jobs.count].podcastID.uuidString, forKey: cursorKey)
                group.addTask { await Self.load(next, using: fetch) }
            }
        }
        await maintainLibraryAndWait()
        AppLog.feeds.notice("Refresh finished\(Task.isCancelled ? " (cancelled)" : "", privacy: .public)")
    }

    func playFromHomeScreen() throws {
        guard current != nil || !queue.isEmpty else {
            throw AppFailure.message("There is no current episode and Up Next is empty.")
        }
        if current != nil {
            playback.resume()
        } else if let next = nextPlayableEpisode {
            play(next)
        } else {
            throw AppFailure.message(String(localized: "No queued episode is available offline."))
        }
        if let playbackMessage { throw AppFailure.message(playbackMessage) }
        if playback.startFailed {
            throw AppFailure.message(errorMessage ?? "Playback could not start.")
        }
    }

    func readableAudio(_ episode: Episode) -> URL? {
        audioURL(episode).flatMap { FileManager.default.isReadableFile(atPath: $0.path) ? $0 : nil }
    }

    func playbackSource(_ episode: Episode) throws -> URL {
        if let local = readableAudio(episode) { return local }
        if let file = audioURL(episode) {
            // Only a confirmed missing file is eligible for a streaming fallback.
            do { _ = try FileManager.default.attributesOfItem(atPath: file.path) }
            catch let error as CocoaError where [.fileNoSuchFile, .fileReadNoSuchFile].contains(error.code) {
                if networkAvailable == false {
                    throw AppFailure.message(String(localized: "The downloaded audio is missing. Download this episode again when connected."))
                }
                return try streamURL(episode)
            }
            throw AppFailure.message(String(localized: "The downloaded audio is temporarily unreadable."))
        }
        guard networkAvailable != false else {
            throw AppFailure.message(String(localized: "This episode needs a connection to play."))
        }
        return try streamURL(episode)
    }

    private func streamURL(_ episode: Episode) throws -> URL {
        guard let url = URL(string: episode.enclosureURL), FeedService.isSupportedURL(url) else {
            throw AppFailure.message(String(localized: "The episode audio URL is invalid."))
        }
        return url
    }

    var nextPlayableEpisode: Episode? {
        networkAvailable == false ? queue.first { readableAudio($0) != nil } : queue.first
    }

    func cancelStreamPreparation() {
        streamPreparation?.cancel()
        streamPreparation = nil
        preparingStreamID = nil
    }

    func play(_ episode: Episode) {
        cancelStreamPreparation()
        playbackMessage = nil
        logger.notice("Play \(episode.id.uuidString, privacy: .public) [\(episode.id.uuidString, privacy: .public)]")
        if current?.id == episode.id {
            playback.resume()
            return
        }
        do {
            let source = try playbackSource(episode)
            let asset = AVURLAsset(url: source)
            if !source.isFileURL, current != nil {
                // Keep the existing player intact while checking a remote replacement.
                let previous = current?.id
                preparingStreamID = episode.id
                streamPreparation = Task {
                    defer { if !Task.isCancelled { cancelStreamPreparation() } }
                    do {
                        let playable = try await asset.load(.isPlayable)
                        try Task.checkCancellation()
                        guard playable else { throw AppFailure.message(String(localized: "This episode could not be played.")) }
                        guard current?.id == previous, self.episode(withID: episode.id) != nil else { return }
                        let latest = try playbackSource(episode)
                        if latest == source { beginPlayback(episode, asset: asset) }
                        else if latest.isFileURL { beginPlayback(episode, asset: AVURLAsset(url: latest)) }
                    } catch {
                        if !Task.isCancelled { playbackMessage = error.localizedDescription }
                    }
                }
            } else {
                beginPlayback(episode, asset: asset)
            }
        } catch {
            AppLog.playback.notice("Playback selection unavailable")
            playbackMessage = error.localizedDescription
        }
    }

    private func beginPlayback(_ episode: Episode, asset: AVURLAsset) {
        playback.stop()
        var movedToQueue: Episode?
        if let old = current {
            old.placement = .queued
            movedToQueue = old
            let rest = queue.filter { $0.id != old.id && $0.id != episode.id }
            assignOrder([old] + rest)
            useCustomQueueOrder()
        }
        if episode.played { episode.progress = 0 }
        currentEpisode = episode
        episode.placement = .current
        episode.played = false
        episode.lastActivity = .now
        persist()
        if let movedToQueue { download(movedToQueue) }
        refreshAccentColor()
        playback.load(episode, autoplay: true, preparedAsset: asset)
    }
    func enqueue(_ episode: Episode, first: Bool) {
        guard episode.placement != .current else { return }
        logger.notice("Queue \(first ? "next" : "last", privacy: .public): \(episode.id.uuidString, privacy: .public)")
        let movedToQueue = episode.placement != .queued
        let original = queue
        var rest = original.filter { $0.id != episode.id }
        episode.placement = .queued
        if episode.played { episode.progress = 0 }
        episode.played = false
        if first { rest.insert(episode, at: 0) } else { rest.append(episode) }
        assignOrder(rest)
        if rest.map(\.id) != original.map(\.id) { useCustomQueueOrder() }
        enforceRetention()
        if movedToQueue && episode.placement == .queued { download(episode) }
    }
    func moveToInbox(_ episode: Episode) {
        logger.notice("Move to Inbox: \(episode.id.uuidString, privacy: .public)")
        let movedToInbox = episode.placement != .inbox
        if episode.placement == .current { playback.stop() }
        episode.placement = .inbox
        if episode.played { episode.progress = 0 }
        episode.played = false
        enforceRetention()
        if movedToInbox, episode.placement == .inbox, podcast(for: episode)?.autoDownload == true {
            download(episode)
        }
    }
    func moveToSomeday(_ episode: Episode) {
        logger.notice("Move to Someday: \(episode.id.uuidString, privacy: .public)")
        if episode.placement == .current {
            playback.stop()
            currentEpisode = nil
        }
        episode.placement = .someday
        if episode.played { episode.progress = 0 }
        episode.played = false
        persist()
        download(episode)
        refreshAccentColor()
    }
    func archive(_ episode: Episode, played: Bool = false) {
        logger.notice("Archive\(played ? " as played" : "", privacy: .public): \(episode.id.uuidString, privacy: .public)")
        let wasCurrent = episode.placement == .current
        archiveWithoutSaving(episode, played: played)
        persist()
        if wasCurrent { refreshAccentColor() }
    }

    func markUnplayed(_ episode: Episode) {
        logger.notice("Mark unplayed: \(episode.id.uuidString, privacy: .public)")
        if episode.placement == .history {
            episode.progress = 0
            moveToInbox(episode)
            return
        }
        episode.played = false
        episode.progress = 0
        persist()
    }

    func archiveAll(for podcast: Podcast) {
        let active = episodes.filter { $0.podcastID == podcast.id && $0.placement != .history }
        guard !active.isEmpty else { return }
        logger.notice("Archive all for podcast: \(podcast.id.uuidString, privacy: .public)")
        for episode in active {
            archiveWithoutSaving(episode)
        }
        persist()
        refreshAccentColor()
    }

    func markAllPlayed(for podcast: Podcast) {
        let unplayed = episodes.filter { $0.podcastID == podcast.id && !$0.played }
        guard !unplayed.isEmpty else { return }
        logger.notice("Mark all played for podcast: \(podcast.id.uuidString, privacy: .public)")
        for episode in unplayed {
            archiveWithoutSaving(episode, played: true)
        }
        persist()
        refreshAccentColor()
    }

    func refreshAccentColor() {
        let episode = current ?? episodes
            .filter { $0.lastActivity != nil }
            .max { ($0.lastActivity ?? .distantPast) < ($1.lastActivity ?? .distantPast) }
        guard let episode,
              let rawURL = podcast(for: episode)?.artworkURL,
              let url = URL(string: rawURL) else {
            accentArtworkTask?.cancel()
            accentArtworkKey = nil
            accentColor = Color(uiColor: .systemBlue)
            backgroundAccentColor = Color(uiColor: .systemBackground)
            return
        }

        let key = "\(episode.id.uuidString):\(rawURL)"
        guard accentArtworkKey != key else { return }

        accentArtworkTask?.cancel()
        accentArtworkKey = key
        accentColor = Color(uiColor: .systemBlue)
        backgroundAccentColor = Color(uiColor: .systemBackground)
        accentArtworkTask = Task { [weak self] in
            do {
                guard let image = await ArtworkCache.shared.image(for: url, pixelSize: 256) else {
                    throw AppFailure.message("Artwork could not be loaded for the accent color.")
                }
                try Task.checkCancellation()
                guard let color = ArtworkAccent.color(from: image),
                      let backgroundColor = ArtworkAccent.backgroundColor(from: image),
                      let self,
                      self.accentArtworkKey == key else { return }
                self.accentColor = Color(uiColor: color)
                self.backgroundAccentColor = Color(uiColor: backgroundColor)
            } catch is CancellationError {
            } catch {
                self?.logger.error("Artwork accent color: \((error as NSError).code, privacy: .public)")
            }
        }
    }

    private func archiveWithoutSaving(_ episode: Episode, played: Bool = false) {
        if episode.placement == .current { playback.stop() }
        episode.placement = .history
        if played { episode.played = true }
        removeAudio(episode)
    }

    func completeCurrent() {
        guard let current else { return }
        let next = playback.consumeEndTimer(for: current.id) ? nil : nextPlayableEpisode
        logger.notice("Completed \(current.id.uuidString, privacy: .public); next: \(next?.id.uuidString ?? "none", privacy: .public)")
        archive(current, played: true)
        if let next { play(next) }
    }
    func reorder(from source: IndexSet, to destination: Int) {
        var reordered = queue
        let original = reordered.map(\.id)
        reordered.move(fromOffsets: source, toOffset: destination)
        guard reordered.map(\.id) != original else { return }
        assignOrder(reordered)
        useCustomQueueOrder()
        persist()
    }
    func move(_ episode: Episode, by offset: Int) {
        var rows = queue
        guard let index = rows.firstIndex(where: { $0.id == episode.id }) else { return }
        let destination = min(rows.count - 1, max(0, index + offset))
        guard index != destination else { return }
        rows.swapAt(index, destination)
        assignOrder(rows)
        useCustomQueueOrder()
        persist()
    }
    private func assignOrder(_ episodes: [Episode]) {
        for (index, episode) in episodes.enumerated() where episode.queueOrder != index {
            episode.queueOrder = index
        }
    }
    private func episodeLimit(_ podcast: Podcast) -> Int {
        podcast.episodeLimit < 0 ? defaults.integer(forKey: "retention.limit") : podcast.episodeLimit
    }
    private func hasRetention(_ podcast: Podcast) -> Bool {
        episodeLimit(podcast) > 0 || (podcast.inactiveDays < 0 ? defaults.integer(forKey: "retention.days") : podcast.inactiveDays) > 0
    }
    func enforceRetention(now: Date = .now) {
        guard podcasts.contains(where: hasRetention) else {
            if context.hasChanges { persist() }
            return
        }
        let active = episodes.lazy.filter { $0.placement == .inbox || $0.placement == .queued }
        let grouped = Dictionary(grouping: active, by: \.podcastID)
        for podcast in podcasts {
            guard hasRetention(podcast) else { continue }
            let rows = grouped[podcast.id] ?? []
            for episode in rows where EpisodeRules.expired(episode, podcast: podcast, now: now, defaultDays: defaults.integer(forKey: "retention.days")) {
                archiveWithoutSaving(episode)
            }
            for episode in EpisodeRules.excess(rows, limit: episodeLimit(podcast)) { archiveWithoutSaving(episode) }
        }
        if context.hasChanges { persist() }
    }
    func settingsChanged() {
        persist()
        enforceRetention()
    }
    /// Saves the filters and archives matching Inbox episodes. Queue, Someday and Now Playing are left alone.
    func setAutoArchiveFilters(_ filters: [AutoArchiveFilter], for podcast: Podcast) {
        guard podcast.autoArchiveFilters != filters else { return }
        podcast.autoArchiveFilters = filters
        let matches = episodes.filter {
            $0.podcastID == podcast.id && $0.placement == .inbox
                && EpisodeRules.matchesAutoArchiveFilter($0.title, filters: filters)
        }
        for episode in matches { archiveWithoutSaving(episode) }
        persist()
        AppLog.feeds.notice("Auto-archive filters for \(podcast.id.uuidString, privacy: .public): \(filters.count) filters, archived \(matches.count)")
        listeningStats.recordAutoArchived(matches.count)
        if !matches.isEmpty { refreshAccentColor() }
    }
    func setAutomaticDownloadAnalysisOverride(_ enabled: Bool?, for podcast: Podcast) {
        let previous = podcast.automaticDownloadAnalysisOverride
        guard previous != enabled else { return }
        podcast.automaticDownloadAnalysisOverride = enabled
        do {
            try save()
            let setting = enabled.map { $0 ? "on" : "off" } ?? "app default"
            AppLog.chapters.notice("Automatic download analysis for \(podcast.id.uuidString, privacy: .public): \(setting, privacy: .public)")
        } catch {
            podcast.automaticDownloadAnalysisOverride = previous
            report(error)
        }
    }
    func setChapterIncluded(_ included: Bool, group: ChapterGroup, in episode: Episode) {
        let ids = Set(group.memberIDs)
        var chapters = episode.chapters
        for index in chapters.indices where ids.contains(chapters[index].id) {
            chapters[index].inclusionOverride = included
        }
        episode.chapters = chapters
        logger.notice("Chapter selection: \(episode.id.uuidString, privacy: .public), \(group.id, privacy: .public), included=\(included)")
        persist()
    }

    func generate(_ episode: Episode) {
        logger.notice("Generate chapters: \(episode.id.uuidString, privacy: .public)")
        if episode.analysisState == "Chapters ready" || episode.analysisState == "Chapters ready with basic titles" {
            episode.workingChapters = []
            episode.completedChunks = 0
        }
        episode.pendingGeneration = true
        episode.analysisError = nil
        persist()
        if episode.localFilename == nil {
            do { try downloads.start(episode) }
            catch {
                episode.pendingGeneration = false
                episode.analysisState = "Download failed"
                episode.analysisError = error.localizedDescription
                persist()
                report(error)
            }
        }
        else {
            resumeAnalysis()
            enqueueShortcutChapters(episode)
        }
    }
    func resumeAnalysis() {
        analysis.resume()
        BackgroundWork.schedule()
    }
    func audioURL(_ episode: Episode) -> URL? {
        episode.localFilename.map { DownloadManager.directory.appendingPathComponent($0) }
    }
    func removeDownloadedAudio(_ episode: Episode) {
        if current?.id == episode.id { playback.stop() }
        removeAudio(episode)
        persist()
    }
    private func removeAudio(_ episode: Episode) {
        analysis.cancel(episode.id)
        downloads.cancel(episode.id, token: episode.downloadToken)
        episode.downloadToken = nil
        episode.pendingGeneration = false
        episode.downloadState = "Not downloaded"
        episode.downloadProgress = 0
        let jobs = shortcutChapterJobs.filter { $0.episodeID == episode.id }
        for job in jobs {
            context.delete(job)
            shortcutChapterJobs.removeAll { $0.id == job.id }
        }
        if let url = audioURL(episode) {
            do {
                try FileManager.default.removeItem(at: url)
                episode.localFilename = nil
                try? FileManager.default.removeItem(at: url.appendingPathExtension("speech"))
            }
            catch {
                // Retain the path so a failed deletion is visible and can be retried.
                episode.downloadState = "Could not delete download"
                report(error)
            }
        }
        if !jobs.isEmpty {
            AppLog.chapters.notice("Removed chapter jobs for \(episode.id.uuidString, privacy: .public)")
            Task { self.dispatchShortcutChapters() }
        }
    }
    private func maintainLibrary() {
        guard maintenanceTask == nil else { return }
        maintenanceTask = Task(priority: .utility) {
            defer { maintenanceTask = nil }
            await reconcileAudio()
            guard !Task.isCancelled else { return }
            await enforceRetentionIncrementally()
        }
    }
    private func maintainLibraryAndWait() async {
        guard !Task.isCancelled else { return }
        maintainLibrary()
        guard let task = maintenanceTask else { return }
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }
    private func enforceRetentionIncrementally() async {
        guard podcasts.contains(where: hasRetention) else { return }
        var grouped: [UUID: [Episode]] = [:]
        for (offset, episode) in episodes.enumerated() {
            grouped[episode.podcastID, default: []].append(episode)
            if (offset + 1).isMultiple(of: 100) {
                do { try await Task.sleep(for: .milliseconds(1)) }
                catch is CancellationError { return }
                catch { report(error); return }
            }
        }
        for podcast in podcasts where hasRetention(podcast) {
            let rows = grouped[podcast.id] ?? []
            let expired = rows.filter { EpisodeRules.expired($0, podcast: podcast, now: .now, defaultDays: defaults.integer(forKey: "retention.days")) }
            let expiredIDs = Set(expired.map(\.id))
            let excess = EpisodeRules.excess(rows.filter { !expiredIDs.contains($0.id) }, limit: episodeLimit(podcast))
            for (offset, episode) in (expired + excess).enumerated() {
                guard !Task.isCancelled else {
                    if context.hasChanges { persist() }
                    return
                }
                // Playback may have started while this maintenance task was suspended.
                if episode.placement == .inbox || episode.placement == .queued { archiveWithoutSaving(episode) }
                if (offset + 1).isMultiple(of: 50) {
                    if context.hasChanges { persist() }
                    do { try await Task.sleep(for: .milliseconds(1)) }
                    catch is CancellationError { return }
                    catch { report(error); return }
                }
            }
            if context.hasChanges { persist() }
        }
    }
    private func reconcileAudio() async {
        var files: [UUID: URL] = [:]
        for (offset, episode) in episodes.enumerated() {
            if let url = audioURL(episode) { files[episode.id] = url }
            if (offset + 1).isMultiple(of: 100) {
                do { try await Task.sleep(for: .milliseconds(1)) }
                catch is CancellationError { return }
                catch { report(error); return }
            }
        }
        guard !files.isEmpty else { return }
        let audioFiles = files
        let work = Task.detached(priority: .utility) {
            var missing: [UUID: URL] = [:]
            for (id, url) in audioFiles {
                try Task.checkCancellation()
                do {
                    _ = try FileManager.default.attributesOfItem(atPath: url.path)
                } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
                    missing[id] = url
                } catch {
                    AppLog.downloads.error("Could not verify download: \((error as NSError).code, privacy: .public)")
                }
            }
            return missing
        }
        let missing: [UUID: URL]
        do {
            missing = try await withTaskCancellationHandler {
                try await work.value
            } onCancel: {
                work.cancel()
            }
            try Task.checkCancellation()
        } catch is CancellationError { return }
        catch { report(error); return }
        for (offset, episode) in episodes.enumerated() {
            if let url = missing[episode.id], audioURL(episode) == url {
                episode.localFilename = nil
                episode.downloadState = "Download missing"
                episode.pendingGeneration = false
                episode.analysisError = "Downloaded audio is missing. Download it again to run analysis."
            }
            if (offset + 1).isMultiple(of: 100) {
                if context.hasChanges { persist() }
                do { try await Task.sleep(for: .milliseconds(1)) }
                catch is CancellationError { return }
                catch { report(error); return }
            }
        }
        if context.hasChanges { persist() }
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
