import Foundation
import SwiftData
import OSLog

extension AppStore {
    func setNotifications(_ enabled: Bool, for shows: [Podcast]) {
        var changed = 0
        for show in shows where show.notificationsEnabled != enabled {
            show.notificationsEnabled = enabled
            changed += 1
        }
        guard changed > 0 else { return }
        persist()
        AppLog.feeds.notice("Episode notifications enabled=\(enabled, privacy: .public) for \(changed, privacy: .public) shows")
    }

    func subscribe(_ feed: PodcastFeed, catalogID: Int? = nil) throws {
        guard !podcasts.contains(where: { $0.feedURL == feed.url || (catalogID != nil && $0.catalogID == catalogID) }) else {
            throw AppFailure.message("You are already subscribed to this podcast.")
        }
        let podcast = Podcast(feedURL: feed.url, title: feed.title, publisher: feed.publisher,
                              artworkURL: feed.artworkURL, catalogID: catalogID, language: feed.language)
        try save()
        let initialCount = episodes.count
        context.insert(podcast)
        podcasts.append(podcast)
        importNewSubscription(feed, into: podcast)
        do { try save() }
        catch {
            for episode in episodes.dropFirst(initialCount) {
                episodesByID[episode.id] = nil
                defaults.removeObject(forKey: "publisher.url.\(episode.id)")
            }
            episodes.removeLast(episodes.count - initialCount)
            podcasts.removeAll { $0 === podcast }
            context.rollback()
            throw error
        }
        feedMonitor.changed(podcasts)
        AppLog.library.notice("Subscribed \(podcast.id.uuidString, privacy: .public)")
    }
    func unsubscribe(_ podcast: Podcast) throws {
        guard podcasts.contains(where: { $0.id == podcast.id }) else { return }
        AppLog.library.notice("Unsubscribed \(podcast.id.uuidString, privacy: .public)")
        let coverID = podcast.artworkOverrideID
        try delete(episodes.filter { $0.podcastID == podcast.id }, podcast: podcast)
        PodcastCover.remove(coverID)
        feedMonitor.changed(podcasts)
    }

    /// Removes episodes whose podcast no longer exists, such as rows merged by a refresh that
    /// was still running when the podcast was unsubscribed.
    func removeOrphanedEpisodes() {
        // Never treat an empty podcast list as authoritative for deleting the whole library.
        guard !podcasts.isEmpty else { return }
        let subscribed = Set(podcasts.map(\.id))
        let orphans = episodes.filter { !subscribed.contains($0.podcastID) }
        guard !orphans.isEmpty else { return }
        do {
            try delete(orphans, podcast: nil)
            AppLog.library.notice("Removed \(orphans.count, privacy: .public) episodes without a podcast")
        } catch {
            report(error)
        }
    }

    private func delete(_ removedEpisodes: [Episode], podcast: Podcast?) throws {
        try save()
        let ids = Set(removedEpisodes.map(\.id))
        let removedObjects = Set(removedEpisodes.map(ObjectIdentifier.init))
        let wasPlayingThisShow = current.map { ids.contains($0.id) } ?? false
        let filenames = removedEpisodes.compactMap(\.localFilename)
        let pendingKey = "audio.pendingRemoval"
        let prior = defaults.stringArray(forKey: pendingKey) ?? []
        defaults.set(Array(Set(prior + filenames)), forKey: pendingKey)
        let transfers = removedEpisodes.map { ($0.id, $0.downloadToken) }
        let jobs = shortcutChapterJobs.filter { ids.contains($0.episodeID) }
        let removedJobs = Set(jobs.map(ObjectIdentifier.init))
        let notifications = jobs.compactMap { job in
            shortcutNotificationID(for: job).map { (job.id, job.episodeID, $0) }
        }
        for job in jobs { context.delete(job) }
        for episode in removedEpisodes { context.delete(episode) }
        if let podcast { context.delete(podcast) }
        do { try save() }
        catch {
            context.rollback()
            defaults.set(prior, forKey: pendingKey)
            throw error
        }
        for (jobID, episodeID, identifier) in notifications {
            shortcutDispatchAttempts[jobID] = nil
            ChapterAutomation.dismiss(identifier, episodeID: episodeID)
        }
        episodes.removeAll { removedObjects.contains(ObjectIdentifier($0)) }
        if let podcast { podcasts.removeAll { $0 === podcast } }
        shortcutChapterJobs.removeAll { removedJobs.contains(ObjectIdentifier($0)) }
        if wasPlayingThisShow { currentEpisode = nil; playback.stop() }
        for (id, token) in transfers {
            analysis.cancel(id)
            downloads.cancel(id, token: token)
            episodesByID[id] = nil
        }
        retryRemovedAudio()
        refreshAccentColor()
    }

    func retryRemovedAudio() {
        let key = "audio.pendingRemoval"
        guard let pending = defaults.stringArray(forKey: key), !pending.isEmpty else { return }
        let live = Set(episodes.compactMap(\.localFilename))
        var failed: [String] = []
        for name in pending where !live.contains(name) && name == (name as NSString).lastPathComponent {
            let url = DownloadManager.directory.appendingPathComponent(name)
            do {
                for file in [url, url.appendingPathExtension("speech")] {
                    do { try FileManager.default.removeItem(at: file) }
                    catch let error as CocoaError where error.code == .fileNoSuchFile { continue }
                }
                Task(priority: .utility) { await SilenceCache.shared.remove(audio: url) }
            } catch { failed.append(name); report(error) }
        }
        defaults.set(failed, forKey: key)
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
}

struct SubscriptionSheet: Identifiable {
    let id = UUID()
    var url: String?
    var catalogID: Int?
    var loadedFeed: PodcastFeed?
}

extension AppStore {
    func openSubscription(_ url: URL) {
        do {
            let feed = try FeedService.subscriptionURL(url)
            showPlayer = false
            subscriptionSheet = SubscriptionSheet(url: feed.absoluteString)
            AppLog.ui.notice("Opened external podcast preview")
        } catch {
            AppLog.ui.notice("Rejected invalid podcast link")
            report(error)
        }
    }
}

enum PodcastArtworkChange {
    case unchanged, useFeed, replace(Data)
}

extension AppStore {
    func setPodcastOverrides(for podcast: Podcast, title: String, publisher: String,
                             artwork: PodcastArtworkChange) async throws {
        func cleaned(_ value: String) -> String? {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }

        let replacement: UUID?
        if case .replace(let jpeg) = artwork {
            replacement = try await PodcastCover.write(jpeg)
        } else {
            replacement = nil
        }
        guard podcasts.contains(where: { $0 === podcast }) else {
            PodcastCover.remove(replacement)
            throw AppFailure.message(String(localized: "This podcast is no longer in your library."))
        }

        let previous = (podcast.titleOverride, podcast.publisherOverride, podcast.artworkOverrideID)
        podcast.titleOverride = cleaned(title)
        podcast.publisherOverride = cleaned(publisher)
        switch artwork {
        case .unchanged: break
        case .useFeed, .replace: podcast.artworkOverrideID = replacement
        }
        do {
            try save()
        } catch {
            (podcast.titleOverride, podcast.publisherOverride, podcast.artworkOverrideID) = previous
            PodcastCover.remove(replacement)
            throw error
        }
        let coverChanged = previous.2 != podcast.artworkOverrideID
        if coverChanged {
            PodcastCover.remove(previous.2)
            refreshAccentColor()
        }
        if current?.podcastID == podcast.id {
            playback.refreshNowPlaying(reloadArtwork: coverChanged)
        }
        widgets.setNeedsPublish()
        logger.notice("Updated podcast display overrides for \(podcast.id.uuidString, privacy: .public)")
    }
}
