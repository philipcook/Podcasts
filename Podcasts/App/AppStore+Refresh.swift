import Foundation
import Network
import AVFoundation
import SwiftData
import Observation
import OSLog
import SwiftUI
import UIKit

extension AppStore {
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
        if refreshingPush {
            refreshDeferred = true
            return
        }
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
        while refreshingPush, let task = refreshTask { await task.value }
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
    func refreshFromPush() async throws {
        // Never let an untrusted notification select URLs or request a full refresh.
        guard !Task.isCancelled, networkAvailable != false, feedMonitor.enabled else { return }
        let changes = try await feedMonitor.changedFeeds()
        await refreshChangedFeeds(changes)
    }

    func refreshChangedFeeds(_ changes: [UUID: Int],
                             loadFeed: (@Sendable (String) async throws -> PodcastFeed)? = nil) async {
        while let task = refreshTask { await task.value }
        guard !Task.isCancelled, !deferNetworkWork, feedMonitor.enabled || loadFeed != nil else { return }
        var pending: [UUID: Int] = [:]
        for podcast in podcasts {
            guard let stamp = changes[podcast.id],
                  stamp > defaults.integer(forKey: "feed.lastPush." + podcast.id.uuidString),
                  loadFeed != nil || !feedMonitor.localOnly(podcast) else { continue }
            pending[podcast.id] = stamp
        }
        guard !pending.isEmpty else { return }
        let task = beginRefresh(now: .now, manual: false, changes: pending, loadFeed: loadFeed)
        await task?.value
    }

    private func beginRefresh(now: Date, manual: Bool, changes: [UUID: Int]? = nil,
                              loadFeed: (@Sendable (String) async throws -> PodcastFeed)?) -> Task<Void, Never>? {
        if let refreshTask { return refreshTask }
        guard !podcasts.isEmpty else { return nil }
        if deferNetworkWork {
            refreshDeferred = true
            if manual { refreshMessage = String(localized: "Feed refresh is waiting for a connection.") }
            return nil
        }
        if changes == nil { refreshDeferred = false }
        if changes == nil, let nextRefreshDate, now < nextRefreshDate {
            if manual { refreshMessage = String(localized: "Feeds have already been checked this hour.") }
            AppLog.feeds.notice("Refresh skipped; next allowed \(self.nextRefreshDate?.formatted(.iso8601) ?? "never", privacy: .public)")
            return nil
        }
        refreshingPush = changes != nil
        if let changes {
            AppLog.feeds.notice("Push refresh started for \(changes.count) podcasts")
        } else {
            AppLog.feeds.notice("\(manual ? "Manual refresh" : "Refresh") started for \(self.podcasts.count) podcasts")
        }
        refreshMessage = nil
        failedFeedCount = 0
        refreshing = true
        let task = Task(priority: .utility) {
            defer {
                refreshing = false
                refreshingPush = false
                refreshTask = nil
                if refreshDeferred && !deferNetworkWork { refresh() }
            }
            await performRefresh(now: now, changes: changes, loadFeed: loadFeed)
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
                       index: inout [String: Episode]) async -> Bool {
        if case .failure(let error) = result {
            if !Task.isCancelled {
                failedFeedCount += 1
                AppLog.feeds.notice("Feed request failed: \((error as NSError).code, privacy: .public)")
            }
            return false
        }
        do {
            guard let feed = try result.get() else {
                AppLog.feeds.notice("Feed unchanged: \(podcast.id.uuidString, privacy: .public)")
                return true
            }
            AppLog.feeds.notice("Feed loaded: \(podcast.id.uuidString, privacy: .public), \(feed.episodes.count) items")
            updatePodcast(feed, podcast: podcast)
            let podcastID = podcast.id
            var batchStart = ContinuousClock.now
            var receivedForDownload: [UUID] = []
            var newest: Episode?
            var filteredCount = 0
            for (offset, item) in feed.episodes.enumerated() {
                if let episode = merge(item, into: podcast, index: &index) {
                    if EpisodeRules.matchesAutoArchiveFilter(episode.title, filters: podcast.autoArchiveFilters) {
                        episode.placement = .history
                        recordHistory(episode, played: false)
                        filteredCount += 1
                    } else {
                        if episode.published > (newest?.published ?? .distantPast) { newest = episode }
                        if podcast.autoDownload { receivedForDownload.append(episode.id) }
                    }
                }
                if (offset + 1).isMultiple(of: 50) || ContinuousClock.now - batchStart >= .milliseconds(8) {
                    if context.hasChanges { try save() }
                    startAutomaticDownloads(receivedForDownload)
                    receivedForDownload.removeAll(keepingCapacity: true)
                    // A timed suspension gives the main run loop time to render and handle input.
                    try await Task.sleep(for: .milliseconds(1))
                    batchStart = .now
                    // Stop merging if the podcast was unsubscribed during the suspension.
                    guard podcasts.contains(where: { $0 === podcast }) else {
                        AppLog.feeds.notice("Feed merge stopped after unsubscribe: \(podcastID.uuidString, privacy: .public)")
                        return false
                    }
                }
            }
            try save()
            startAutomaticDownloads(receivedForDownload)
            if let newest { feedMonitor.notify(newest, podcast: podcast) }
            if filteredCount > 0 {
                AppLog.feeds.notice("Auto-archived \(filteredCount) new episodes by title filter: \(podcast.id.uuidString, privacy: .public)")
                listeningStats.recordAutoArchived(filteredCount)
            }
            defaults.set(feed.validators, forKey: "feed.validators." + podcast.id.uuidString)
            return true
        } catch {
            AppLog.feeds.error("Feed failed: \(podcast.id.uuidString, privacy: .public): \((error as NSError).code, privacy: .public)")
            if !Task.isCancelled { report(AppFailure.message("\(podcast.displayTitle): \(error.localizedDescription)")) }
            return false
        }
    }
    private func performRefresh(now: Date, changes: [UUID: Int]?, loadFeed: (@Sendable (String) async throws -> PodcastFeed)?) async {
        var index: [String: Episode] = [:]
        for (offset, episode) in episodes.enumerated() {
            if changes != nil && changes?[episode.podcastID] == nil { continue }
            index[episode.identity] = episode
            if offset.isMultiple(of: 100) {
                do { try await Task.sleep(for: .milliseconds(1)) }
                catch is CancellationError { return }
                catch { report(error); return }
            }
        }
        let targets = changes.map { pending in podcasts.filter { pending[$0.id] != nil } } ?? podcasts
        let ordered = targets.sorted { $0.id.uuidString < $1.id.uuidString }
        guard !ordered.isEmpty, !Task.isCancelled, !deferNetworkWork else { return }
        // Charge the hourly allowance only once network work is about to start.
        if changes == nil { defaults.set(now, forKey: Self.refreshAttemptKey) }
        let cursorKey = "library.nextRefreshPodcast"
        let start = ordered.firstIndex { $0.id.uuidString == defaults.string(forKey: cursorKey) } ?? 0
        let jobs = (ordered[start...] + ordered[..<start]).map {
            RefreshJob(podcastID: $0.id, feedURL: $0.feedURL,
                       validators: defaults.dictionary(forKey: "feed.validators." + $0.id.uuidString) as? [String: String] ?? [:])
        }
        // Tests and production share one fetch path so injected loaders exercise the same task-group code.
        let fetch: @Sendable (String, [String: String]) async throws -> PodcastFeed?
        if let loadFeed { fetch = { url, _ in try await loadFeed(url) } }
        else { fetch = { url, validators in try await FeedService.refresh(url, validators: validators) } }
        // Each child returns the job it loaded, and results are matched by podcast ID and feed URL.
        // A nested scheduling function that captured a mutable counter was miscompiled under -O,
        // which applied every feed to the first pending podcast.
        await withTaskGroup(of: (RefreshJob, Result<PodcastFeed?, Error>).self) { group in
            var submitted = 0
            while submitted < min(3, jobs.count) {
                let job = jobs[submitted]
                submitted += 1
                if changes == nil { defaults.set(jobs[submitted % jobs.count].podcastID.uuidString, forKey: cursorKey) }
                group.addTask { await Self.load(job, using: fetch) }
            }
            while let (job, result) = await group.next() {
                guard !Task.isCancelled else { group.cancelAll(); return }
                // Skip podcasts unsubscribed or changed while their feed was loading.
                if let podcast = podcasts.first(where: { $0.id == job.podcastID }), podcast.feedURL == job.feedURL {
                    if await apply(result, to: podcast, index: &index), let stamp = changes?[job.podcastID] {
                        defaults.set(stamp, forKey: "feed.lastPush." + job.podcastID.uuidString)
                    }
                }
                guard submitted < jobs.count, !Task.isCancelled else { continue }
                let next = jobs[submitted]
                submitted += 1
                if changes == nil { defaults.set(jobs[submitted % jobs.count].podcastID.uuidString, forKey: cursorKey) }
                group.addTask { await Self.load(next, using: fetch) }
            }
        }
        await feedMonitor.finishAlerts()
        await maintainLibraryAndWait()
        AppLog.feeds.notice("Refresh finished\(Task.isCancelled ? " (cancelled)" : "", privacy: .public)")
    }
}
