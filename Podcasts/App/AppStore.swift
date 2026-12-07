import Foundation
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
    var showPlayer = false { didSet { if showPlayer != oldValue { AppLog.ui.notice("Player sheet \(self.showPlayer ? "opened" : "closed", privacy: .public)") } } }
    var selectedTab = 0 { didSet { if selectedTab != oldValue { AppLog.ui.notice("Selected tab \(self.selectedTab)") } } }
    var accentColor = Color(uiColor: .systemBlue)
    var refreshedArtwork: [String: UIImage] = [:]
    @ObservationIgnored lazy var downloads = DownloadManager(store: self)
    @ObservationIgnored lazy var playback = PlaybackController(store: self)
    @ObservationIgnored lazy var analysis = AnalysisCoordinator(store: self)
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
    @ObservationIgnored private let defaults: UserDefaults
    private static let refreshAttemptKey = "library.lastFeedRefreshAttempt"
    private static let includedChapterKindsKey = "chapters.includedKinds"
    private static let rewindIntervalKey = "playback.rewindInterval"
    private static let forwardIntervalKey = "playback.forwardInterval"
    private static let continuePlayingUpNextKey = "queue.continuePlaying"
    private static let queueCustomOrderKey = "queue.customOrder"
    private static let automaticDownloadAnalysisKey = "chapters.automaticDownloadAnalysis"
    private static let swipeActionsKey = "episode.swipeActions"
    private(set) var swipeActions: [String: String]
    private(set) var includedChapterKinds: Set<ChapterKind>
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
    var continuePlayingUpNext: Bool {
        didSet {
            guard continuePlayingUpNext != oldValue else { return }
            defaults.set(continuePlayingUpNext, forKey: Self.continuePlayingUpNextKey)
            AppLog.playback.notice("Continue playing Up Next: \(self.continuePlayingUpNext, privacy: .public)")
        }
    }
    var automaticallyAnalyzeDownloads: Bool {
        didSet {
            guard automaticallyAnalyzeDownloads != oldValue else { return }
            defaults.set(automaticallyAnalyzeDownloads, forKey: Self.automaticDownloadAnalysisKey)
            AppLog.chapters.notice("Automatic download analysis: \(self.automaticallyAnalyzeDownloads, privacy: .public)")
        }
    }

    var nextRefreshDate: Date? {
        (defaults.object(forKey: Self.refreshAttemptKey) as? Date)?
            .addingTimeInterval(3600)
    }

    private var currentEpisode: Episode?
    @ObservationIgnored private var episodesByID: [UUID: Episode] = [:]
    var current: Episode? {
        if let currentEpisode, currentEpisode.placement == .current { return currentEpisode }
        return episodes.first { $0.placement == .current }
    }
    func episode(withID id: UUID) -> Episode? { episodesByID[id] ?? episodes.first { $0.id == id } }
    var queue: [Episode] {
        let queued = episodes.filter { $0.placement == .queued }
        guard queueUsesCustomOrder else { return sortedByPublication(queued, oldestFirst: queueOldestFirst) }
        return queued.sorted {
            if $0.queueOrder != $1.queueOrder { return $0.queueOrder < $1.queueOrder }
            return $0.identity < $1.identity
        }
    }
    var inbox: [Episode] {
        sortedByPublication(episodes.filter { !$0.played && ($0.placement == .history || $0.placement == .inbox) },
                            oldestFirst: inboxOldestFirst)
    }
    var someday: [Episode] {
        sortedByPublication(episodes.filter { $0.placement == .someday }, oldestFirst: somedayOldestFirst)
    }

    private func sortedByPublication(_ episodes: [Episode], oldestFirst: Bool) -> [Episode] {
        episodes.sorted {
            if $0.published != $1.published {
                return oldestFirst ? $0.published < $1.published : $0.published > $1.published
            }
            return $0.identity < $1.identity
        }
    }

    func toggleSort(for list: EpisodeList) {
        let oldestFirst: Bool
        switch list {
        case .queue:
            queueOldestFirst.toggle()
            oldestFirst = queueOldestFirst
            queueUsesCustomOrder = false
            defaults.set(false, forKey: Self.queueCustomOrderKey)
        case .inbox:
            inboxOldestFirst.toggle()
            oldestFirst = inboxOldestFirst
        case .someday:
            somedayOldestFirst.toggle()
            oldestFirst = somedayOldestFirst
        }
        defaults.set(oldestFirst, forKey: "sort.\(list.rawValue).oldestFirst")
        AppLog.ui.notice("Sort \(list.rawValue, privacy: .public) oldest first: \(oldestFirst, privacy: .public)")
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
        continuePlayingUpNext = defaults.object(forKey: Self.continuePlayingUpNextKey) as? Bool ?? true
        automaticallyAnalyzeDownloads = defaults.object(forKey: Self.automaticDownloadAnalysisKey) as? Bool ?? true
        container = context.container
        context.autosaveEnabled = false
        podcasts = try context.fetch(FetchDescriptor<Podcast>())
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
                if !episode.played { counts[episode.podcastID, default: 0] += 1 }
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
    func save() throws { try context.save() }
    func persist() {
        do { try save() } catch { report(error) }
    }
    func report(_ error: Error) {
        logger.error("\(error.localizedDescription, privacy: .public)")
        errorMessage = error.localizedDescription
    }

    func launch() {
        guard !launched else { return }
        launched = true
        logger.notice("Launch: \(self.podcasts.count) podcasts, \(self.episodes.count) episodes")
        downloads.reconnect()
        dispatchShortcutChapters()
        maintainLibrary()
        Task {
            await maintenanceTask?.value
            playback.restore()
            refreshAccentColor()
        }
        refresh()
        BackgroundWork.schedule()
    }
    func foreground() {
        logger.notice("Foreground")
        HomeScreenSceneDelegate.updateShortcut(playing: playback.playing || playback.isStarting)
        maintainLibrary()
        resumeAnalysis()
        dispatchShortcutChapters()
        refreshAccentColor()
        refresh()
        BackgroundWork.schedule()
    }
    func subscribe(_ feed: PodcastFeed, catalogID: Int? = nil) throws {
        guard !podcasts.contains(where: { $0.feedURL == feed.url || (catalogID != nil && $0.catalogID == catalogID) }) else {
            throw AppFailure.message("You are already subscribed to this podcast.")
        }
        let podcast = Podcast(feedURL: feed.url, title: feed.title, publisher: feed.publisher,
                              artworkURL: feed.artworkURL, catalogID: catalogID, language: feed.language)
        context.insert(podcast)
        podcasts.append(podcast)
        merge(feed, into: podcast, initial: true)
        try save()
        logger.notice("Subscribed \(feed.title, privacy: .public) <\(feed.url, privacy: .public)>")
    }
    func unsubscribe(_ podcast: Podcast) throws {
        guard podcasts.contains(where: { $0.id == podcast.id }) else { return }
        logger.notice("Unsubscribed \(podcast.title, privacy: .public)")
        let removedEpisodes = episodes.filter { $0.podcastID == podcast.id }
        for episode in removedEpisodes {
            removeAudio(episode)
        }
        guard !removedEpisodes.contains(where: { $0.downloadState == "Could not delete download" }) else {
            try save()
            throw AppFailure.message("Downloaded audio could not be removed. The podcast remains subscribed.")
        }
        for episode in removedEpisodes {
            if episode.placement == .current { currentEpisode = nil }
            context.delete(episode)
            episodesByID[episode.id] = nil
        }
        episodes.removeAll { $0.podcastID == podcast.id }
        context.delete(podcast)
        podcasts.removeAll { $0.id == podcast.id }
        refreshAccentColor()
        try save()
    }
    func importOPML(_ data: Data) async throws -> OPMLImportSummary {
        try await importOPML(data) { try await FeedService.load($0) }
    }
    func importOPML(_ data: Data,
                    loadFeed: @MainActor (String) async throws -> PodcastFeed) async throws -> OPMLImportSummary {
        let feedURLs = try OPMLService.feedURLs(from: data)
        var seen = Set<String>()
        var subscribedURLs = Set(podcasts.map(\.feedURL))
        var imported = 0
        var skipped = 0
        var failures: [String] = []

        for rawURL in feedURLs {
            let url: URL
            do {
                url = try FeedService.canonicalURL(rawURL)
            } catch {
                failures.append("\(rawURL): \(error.localizedDescription)")
                continue
            }

            let canonicalURL = url.absoluteString
            guard seen.insert(canonicalURL).inserted else {
                skipped += 1
                continue
            }
            guard !subscribedURLs.contains(canonicalURL) else {
                skipped += 1
                continue
            }

            do {
                let feed = try await loadFeed(canonicalURL)
                guard !subscribedURLs.contains(feed.url) else {
                    skipped += 1
                    continue
                }
                try subscribe(feed)
                subscribedURLs.insert(feed.url)
                imported += 1
            } catch {
                failures.append("\(canonicalURL): \(error.localizedDescription)")
            }
        }

        return OPMLImportSummary(imported: imported, skipped: skipped, failures: failures)
    }
    private func merge(_ feed: PodcastFeed, into podcast: Podcast, initial: Bool) {
        var index = Dictionary(episodes.map { ($0.identity, $0) }, uniquingKeysWith: { first, _ in first })
        updatePodcast(feed, podcast: podcast)
        let latest = feed.episodes.first?.key
        for item in feed.episodes {
            _ = merge(item, into: podcast, initial: initial, latest: latest, index: &index)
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
    private func merge(_ item: FeedEpisode, into podcast: Podcast, initial: Bool, latest: String?,
                       index: inout [String: Episode]) -> Episode? {
        let identity = podcast.id.uuidString + "|" + item.key
        if let episode = index[identity] {
            if episode.enclosureURL != item.enclosureURL {
                guard episode.placement != .current else { return nil }
                episode.enclosureURL = item.enclosureURL
                if episode.localFilename == nil { episode.fileSize = nil }
            }
            if episode.title != item.title { episode.title = item.title }
            if episode.notes != item.notes { episode.notes = item.notes }
            if episode.published != item.published { episode.published = item.published }
            if episode.duration == nil, let duration = item.duration { episode.duration = duration }
            if episode.localFilename == nil, let size = item.fileSize, episode.fileSize != size { episode.fileSize = size }
            return nil
        } else {
            let episode = Episode(podcastID: podcast.id, identity: identity, title: item.title,
                                  enclosureURL: item.enclosureURL, published: item.published,
                                  duration: item.duration, notes: item.notes)
            episode.fileSize = item.fileSize
            episode.placement = !initial || item.key == latest ? .inbox : .history
            context.insert(episode)
            episodes.append(episode)
            episodesByID[episode.id] = episode
            index[identity] = episode
            return episode
        }
    }
    func refresh() {
        _ = beginRefresh(now: .now, loadFeed: nil)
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
    func refreshFeeds(now: Date = .now,
                      loadFeed: (@Sendable (String) async throws -> PodcastFeed)? = nil) async {
        guard !Task.isCancelled, let task = beginRefresh(now: now, loadFeed: loadFeed) else { return }
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }
    private func beginRefresh(now: Date,
                              loadFeed: (@Sendable (String) async throws -> PodcastFeed)?) -> Task<Void, Never>? {
        if let refreshTask { return refreshTask }
        guard !podcasts.isEmpty, nextRefreshDate.map({ now >= $0 }) ?? true else {
            AppLog.feeds.notice("Refresh skipped; next allowed \(self.nextRefreshDate?.formatted(.iso8601) ?? "never", privacy: .public)")
            return nil
        }
        AppLog.feeds.notice("Refresh started for \(self.podcasts.count) podcasts")
        // Persist attempts, including failures, so reopening cannot repeatedly retry a slow feed.
        defaults.set(now, forKey: Self.refreshAttemptKey)
        refreshing = true
        let task = Task(priority: .utility) {
            defer {
                refreshing = false
                refreshTask = nil
            }
            await performRefresh(loadFeed: loadFeed)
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
                       index: inout [String: Episode], receivedForDownload: inout [UUID]) async {
        do {
            guard let feed = try result.get() else {
                AppLog.feeds.notice("Feed unchanged: \(podcast.title, privacy: .public)")
                return
            }
            AppLog.feeds.notice("Feed loaded: \(podcast.title, privacy: .public), \(feed.episodes.count) items")
            updatePodcast(feed, podcast: podcast)
            var batchStart = ContinuousClock.now
            for (offset, item) in feed.episodes.enumerated() {
                if let episode = merge(item, into: podcast, initial: false, latest: nil, index: &index),
                   podcast.autoDownload {
                    receivedForDownload.append(episode.id)
                }
                if (offset + 1).isMultiple(of: 50) || ContinuousClock.now - batchStart >= .milliseconds(8) {
                    if context.hasChanges { try save() }
                    // A timed suspension gives the main run loop time to render and handle input.
                    try await Task.sleep(for: .milliseconds(1))
                    batchStart = .now
                }
            }
            try save()
            defaults.set(feed.validators, forKey: "feed.validators." + podcast.id.uuidString)
        } catch {
            AppLog.feeds.error("Feed failed: \(podcast.title, privacy: .public): \(error.localizedDescription, privacy: .public)")
            if !Task.isCancelled { report(AppFailure.message("\(podcast.title): \(error.localizedDescription)")) }
        }
    }
    private func performRefresh(loadFeed: (@Sendable (String) async throws -> PodcastFeed)?) async {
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
        var receivedForDownload: [UUID] = []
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
                    await apply(result, to: podcast, index: &index, receivedForDownload: &receivedForDownload)
                }
                guard submitted < jobs.count, !Task.isCancelled else { continue }
                let next = jobs[submitted]
                submitted += 1
                defaults.set(jobs[submitted % jobs.count].podcastID.uuidString, forKey: cursorKey)
                group.addTask { await Self.load(next, using: fetch) }
            }
        }
        await maintainLibraryAndWait()
        await downloadReceivedEpisodes(receivedForDownload)
        AppLog.feeds.notice("Refresh finished\(Task.isCancelled ? " (cancelled)" : "", privacy: .public)")
    }

    func playFromHomeScreen() throws {
        guard current != nil || !queue.isEmpty else {
            throw AppFailure.message("There is no current episode and Up Next is empty.")
        }
        if current != nil {
            playback.resume()
        } else if let next = queue.first {
            play(next)
        }
        if playback.startFailed {
            throw AppFailure.message(errorMessage ?? "Playback could not start.")
        }
    }

    func play(_ episode: Episode) {
        logger.notice("Play \(episode.title, privacy: .public) [\(episode.id.uuidString, privacy: .public)]")
        if current?.id == episode.id {
            playback.resume()
            return
        }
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
        playback.load(episode, autoplay: true)
    }
    func enqueue(_ episode: Episode, first: Bool) {
        guard episode.placement != .current else { return }
        logger.notice("Queue \(first ? "next" : "last", privacy: .public): \(episode.title, privacy: .public)")
        let movedToQueue = episode.placement != .queued
        let original = queue
        var rest = original.filter { $0.id != episode.id }
        episode.placement = .queued
        if episode.played { episode.progress = 0 }
        episode.played = false
        if first { rest.insert(episode, at: 0) } else { rest.append(episode) }
        assignOrder(rest)
        if rest.map(\.id) != original.map(\.id) { useCustomQueueOrder() }
        persist()
        enforceRetention()
        if movedToQueue && episode.placement == .queued { download(episode) }
    }
    func moveToInbox(_ episode: Episode) {
        logger.notice("Move to Inbox: \(episode.title, privacy: .public)")
        let movedToInbox = episode.placement != .inbox
        if episode.placement == .current { playback.stop() }
        episode.placement = .inbox
        if episode.played { episode.progress = 0 }
        episode.played = false
        persist()
        enforceRetention()
        if movedToInbox, episode.placement == .inbox, podcast(for: episode)?.autoDownload == true {
            download(episode)
        }
    }
    func moveToSomeday(_ episode: Episode) {
        logger.notice("Move to Someday: \(episode.title, privacy: .public)")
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
        logger.notice("Archive\(played ? " as played" : "", privacy: .public): \(episode.title, privacy: .public)")
        archiveWithoutSaving(episode, played: played)
        persist()
        refreshAccentColor()
    }

    func markUnplayed(_ episode: Episode) {
        episode.played = false
        episode.progress = 0
        persist()
    }

    func markAllPlayed(for podcast: Podcast) {
        let unplayed = episodes.filter { $0.podcastID == podcast.id && !$0.played }
        guard !unplayed.isEmpty else { return }
        for episode in unplayed {
            archiveWithoutSaving(episode, played: true)
        }
        persist()
        refreshAccentColor()
    }

    func refreshAccentColor() {
        let lastPlayed = episodes
            .filter { $0.lastActivity != nil }
            .max { ($0.lastActivity ?? .distantPast) < ($1.lastActivity ?? .distantPast) }
        guard let episode = current ?? lastPlayed,
              let rawURL = podcast(for: episode)?.artworkURL,
              let url = URL(string: rawURL) else {
            accentArtworkTask?.cancel()
            accentArtworkKey = nil
            accentColor = Color(uiColor: .systemBlue)
            return
        }

        let key = "\(episode.id.uuidString):\(rawURL)"
        guard accentArtworkKey != key else { return }

        accentArtworkTask?.cancel()
        accentArtworkKey = key
        accentColor = Color(uiColor: .systemBlue)
        accentArtworkTask = Task { [weak self] in
            do {
                guard let image = await ArtworkCache.shared.image(for: url, pixelSize: 256) else {
                    throw AppFailure.message("Artwork could not be loaded for the accent color.")
                }
                try Task.checkCancellation()
                guard let color = ArtworkAccent.color(from: image),
                      let self,
                      self.accentArtworkKey == key else { return }
                self.accentColor = Color(uiColor: color)
            } catch is CancellationError {
            } catch {
                self?.logger.error("Artwork accent color: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private func archiveWithoutSaving(_ episode: Episode, played: Bool = false) {
        if episode.placement == .current { playback.stop() }
        episode.placement = .history
        if played { episode.played = true }
        removeAudio(episode)
    }

    private enum ArtworkAccent {
        static func color(from image: UIImage) -> UIColor? {
            guard let source = image.cgImage else { return nil }
            let width = 32
            let height = 32
            var pixels = [UInt8](repeating: 0, count: width * height * 4)
            let rendered = pixels.withUnsafeMutableBytes { buffer -> Bool in
                guard let context = CGContext(
                    data: buffer.baseAddress,
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: width * 4,
                    space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
                ) else { return false }
                context.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
                return true
            }
            guard rendered else { return nil }

            var weights = [CGFloat](repeating: 0, count: 24)
            var hueX = [CGFloat](repeating: 0, count: 24)
            var hueY = [CGFloat](repeating: 0, count: 24)
            for offset in stride(from: 0, to: pixels.count, by: 4) {
                let alpha = CGFloat(pixels[offset + 3]) / 255
                guard alpha > 0.5 else { continue }
                let color = UIColor(
                    red: CGFloat(pixels[offset]) / 255 / alpha,
                    green: CGFloat(pixels[offset + 1]) / 255 / alpha,
                    blue: CGFloat(pixels[offset + 2]) / 255 / alpha,
                    alpha: 1
                )
                var hue: CGFloat = 0
                var saturation: CGFloat = 0
                var brightness: CGFloat = 0
                color.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: nil)
                guard saturation > 0.25, brightness > 0.18, brightness < 0.92 else { continue }
                let bucket = min(23, Int(hue * 24))
                weights[bucket] += saturation
                hueX[bucket] += cos(hue * 2 * .pi) * saturation
                hueY[bucket] += sin(hue * 2 * .pi) * saturation
            }
            guard let bucket = weights.indices.max(by: { weights[$0] < weights[$1] }),
                  weights[bucket] > 0 else { return nil }
            let hue = atan2(hueY[bucket], hueX[bucket]) / (2 * .pi)
            let normalizedHue = hue < 0 ? hue + 1 : hue
            return UIColor { traits in
                UIColor(
                    hue: normalizedHue,
                    saturation: 0.78,
                    brightness: traits.userInterfaceStyle == .dark ? 0.82 : 0.62,
                    alpha: 1
                )
            }
        }
    }
    func completeCurrent() {
        guard let current else { return }
        let next = continuePlayingUpNext ? queue.first : nil
        logger.notice("Completed \(current.title, privacy: .public); next: \(next?.title ?? "none", privacy: .public)")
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
        for (index, episode) in episodes.enumerated() { episode.queueOrder = index }
    }
    func enforceRetention(now: Date = .now) {
        guard podcasts.contains(where: { $0.inactiveDays > 0 || $0.episodeLimit > 0 }) else {
            if context.hasChanges { persist() }
            return
        }
        let grouped = Dictionary(grouping: episodes, by: \.podcastID)
        for podcast in podcasts {
            guard podcast.inactiveDays > 0 || podcast.episodeLimit > 0 else { continue }
            let rows = grouped[podcast.id] ?? []
            for episode in rows where EpisodeRules.expired(episode, podcast: podcast, now: now) {
                archiveWithoutSaving(episode)
            }
            for episode in EpisodeRules.excess(rows, limit: podcast.episodeLimit) { archiveWithoutSaving(episode) }
        }
        if context.hasChanges { persist() }
    }
    func settingsChanged() {
        persist()
        enforceRetention()
    }
    func setAutomaticDownloadAnalysisOverride(_ enabled: Bool?, for podcast: Podcast) {
        let previous = podcast.automaticDownloadAnalysisOverride
        guard previous != enabled else { return }
        podcast.automaticDownloadAnalysisOverride = enabled
        do {
            try save()
            let setting = enabled.map { $0 ? "on" : "off" } ?? "app default"
            AppLog.chapters.notice("Automatic download analysis for \(podcast.title, privacy: .public): \(setting, privacy: .public)")
        } catch {
            podcast.automaticDownloadAnalysisOverride = previous
            report(error)
        }
    }
    func download(_ episode: Episode) {
        do { try downloads.start(episode) } catch { report(error) }
    }
    func cancelDownload(_ episode: Episode) {
        AppLog.downloads.notice("Cancel download: \(episode.title, privacy: .public)")
        _ = clearShortcutRequest(episode.id)
        let token = episode.downloadToken
        episode.downloadState = "Not downloaded"
        episode.pendingGeneration = false
        episode.downloadToken = nil
        downloads.cancel(episode.id, token: token)
        persist()
    }
    func acceptDownload(id: UUID, token: String, filename: String, duration: Double, fileSize: Int64? = nil) throws -> Bool {
        guard let episode = episodes.first(where: { $0.id == id }),
              episode.downloadState == "Downloading", episode.downloadToken == token else { return false }
        let previousDuration = episode.duration
        let previousFileSize = episode.fileSize
        let previousProgress = episode.downloadProgress
        let previouslyPending = episode.pendingGeneration
        episode.localFilename = filename
        episode.duration = duration
        if let fileSize, fileSize > 0 { episode.fileSize = fileSize }
        episode.downloadState = "Downloaded"
        episode.downloadProgress = 1
        let autoAnalyze = podcast(for: episode)?.automaticDownloadAnalysisOverride ?? automaticallyAnalyzeDownloads
        episode.pendingGeneration = previouslyPending || autoAnalyze
        do { try save() }
        catch {
            episode.localFilename = nil
            episode.duration = previousDuration
            episode.fileSize = previousFileSize
            episode.downloadState = "Downloading"
            episode.downloadProgress = previousProgress
            episode.pendingGeneration = previouslyPending
            throw error
        }
        AppLog.downloads.notice("Downloaded \(episode.title, privacy: .public): \(Int(duration))s, \(fileSize ?? 0) bytes")
        playback.downloadCompleted(for: episode)
        if episode.pendingGeneration {
            enqueueShortcutChapters(episode)
        } else {
            AppLog.chapters.notice("Downloaded without automatic analysis: \(episode.title, privacy: .public)")
        }
        return true
    }
    func downloadFailed(id: UUID, token: String, error: Error) {
        guard let episode = episodes.first(where: { $0.id == id }),
              episode.downloadState == "Downloading", episode.downloadToken == token else { return }
        _ = clearShortcutRequest(id)
        AppLog.downloads.error("Download failed: \(episode.title, privacy: .public): \(error.localizedDescription, privacy: .public)")
        episode.downloadState = "Download failed"
        episode.pendingGeneration = false
        episode.analysisError = error.localizedDescription
        persist()
        if (error as NSError).code != NSURLErrorCancelled { report(error) }
    }
    private func downloadReceivedEpisodes(_ ids: [UUID]) async {
        var batchStart = ContinuousClock.now
        for (offset, id) in ids.enumerated() {
            guard !Task.isCancelled else { return }
            if let episode = episode(withID: id), episode.placement == .inbox,
               podcast(for: episode)?.autoDownload == true,
               episode.downloadState == "Not downloaded" { download(episode) }
            if (offset + 1).isMultiple(of: 50) || ContinuousClock.now - batchStart >= .milliseconds(8) {
                do { try await Task.sleep(for: .milliseconds(1)) }
                catch is CancellationError { return }
                catch { report(error); return }
                batchStart = .now
            }
        }
    }
    func setChapterIncludedByDefault(_ included: Bool, kind: ChapterKind) {
        guard kind != .content else {
            AppLog.chapters.error("Editorial chapter default is not configurable")
            return
        }
        guard included != includedChapterKinds.contains(kind) else { return }
        if included { includedChapterKinds.insert(kind) }
        else { includedChapterKinds.remove(kind) }
        defaults.set(includedChapterKinds.map(\.rawValue).sorted(), forKey: Self.includedChapterKindsKey)
        AppLog.chapters.notice("Chapter default: \(kind.rawValue, privacy: .public), included=\(included, privacy: .public)")
    }
    func applyingChapterDefaults(to chapters: [Chapter]) -> [Chapter] {
        chapters.map { original in
            guard original.inclusionOverride == nil, original.kind != .content,
                  includedChapterKinds.contains(original.kind) else { return original }
            var chapter = original
            chapter.inclusionOverride = true
            return chapter
        }
    }
    func setChapterIncluded(_ included: Bool, group: ChapterGroup, in episode: Episode) {
        let ids = Set(group.memberIDs)
        var chapters = episode.chapters
        for index in chapters.indices where ids.contains(chapters[index].id) {
            chapters[index].inclusionOverride = included
        }
        episode.chapters = chapters
        logger.notice("Chapter selection: \(episode.title, privacy: .public), \(group.displayTitle, privacy: .public), included=\(included)")
        persist()
    }

    func generate(_ episode: Episode) {
        logger.notice("Generate chapters: \(episode.title, privacy: .public)")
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
            AppLog.chapters.notice("Removed chapter jobs for \(episode.title, privacy: .public)")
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
        guard podcasts.contains(where: { $0.inactiveDays > 0 || $0.episodeLimit > 0 }) else { return }
        var grouped: [UUID: [Episode]] = [:]
        for (offset, episode) in episodes.enumerated() {
            grouped[episode.podcastID, default: []].append(episode)
            if (offset + 1).isMultiple(of: 100) {
                do { try await Task.sleep(for: .milliseconds(1)) }
                catch is CancellationError { return }
                catch { report(error); return }
            }
        }
        for podcast in podcasts where podcast.inactiveDays > 0 || podcast.episodeLimit > 0 {
            let rows = grouped[podcast.id] ?? []
            let expired = rows.filter { EpisodeRules.expired($0, podcast: podcast, now: .now) }
            let expiredIDs = Set(expired.map(\.id))
            let excess = EpisodeRules.excess(rows.filter { !expiredIDs.contains($0.id) }, limit: podcast.episodeLimit)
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
