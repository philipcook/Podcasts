import Foundation
import SwiftData
import Observation
import OSLog
import SwiftUI

@Observable @MainActor final class AppStore {
    let context: ModelContext
    @ObservationIgnored let container: ModelContainer
    var podcasts: [Podcast] = []
    var episodes: [Episode] = []
    var errorMessage: String?
    var refreshing = false
    var showPlayer = false
    var selectedTab = 0
    @ObservationIgnored lazy var downloads = DownloadManager(store: self)
    @ObservationIgnored lazy var playback = PlaybackController(store: self)
    @ObservationIgnored lazy var analysis = AnalysisCoordinator(store: self)
    @ObservationIgnored private let logger = Logger(subsystem: "Podcasts", category: "Library")
    @ObservationIgnored private var refreshTask: Task<Void, Never>?

    var current: Episode? { episodes.first { $0.placement == .current } }
    var queue: [Episode] {
        episodes.filter { $0.placement == .queued }.sorted {
            if $0.queueOrder != $1.queueOrder { return $0.queueOrder < $1.queueOrder }
            return $0.identity < $1.identity
        }
    }
    var inbox: [Episode] { episodes.filter { $0.placement == .inbox }.sorted { $0.published > $1.published } }

    init(context: ModelContext) throws {
        self.context = context
        container = context.container
        context.autosaveEnabled = false
        podcasts = try context.fetch(FetchDescriptor<Podcast>())
        episodes = try context.fetch(FetchDescriptor<Episode>())
    }
    func podcast(for episode: Episode) -> Podcast? { podcasts.first { $0.id == episode.podcastID } }
    func save() throws { try context.save() }
    func persist() {
        do { try save() } catch { report(error) }
    }
    func report(_ error: Error) {
        logger.error("\(error.localizedDescription, privacy: .public)")
        errorMessage = error.localizedDescription
    }

    func launch() {
        reconcileAudio()
        enforceRetention()
        downloads.reconnect()
        playback.restore()
        refresh()
        BackgroundWork.schedule()
    }
    func foreground() {
        enforceRetention()
        resumeAnalysis()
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
        autoDownload()
    }
    func importOPML(_ data: Data) async throws -> OPMLImportSummary {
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
                let feed = try await FeedService.load(canonicalURL)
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
        podcast.title = feed.title
        podcast.publisher = feed.publisher
        podcast.artworkURL = feed.artworkURL
        podcast.language = feed.language
        podcast.lastRefreshed = .now
        let latest = feed.episodes.first?.key
        for item in feed.episodes {
            let identity = podcast.id.uuidString + "|" + item.key
            if let episode = episodes.first(where: { $0.identity == identity }) {
                if episode.enclosureURL != item.enclosureURL {
                    if episode.placement == .current {
                        // Keep the current media stable until the next refresh after playback.
                        continue
                    }

                    removeAudio(episode)
                    episode.enclosureURL = item.enclosureURL
                    episode.analysisMediaID = nil
                    episode.transcript = []
                    episode.chapters = []
                }
                episode.title = item.title
                episode.notes = item.notes
                episode.published = item.published
                if episode.duration == nil { episode.duration = item.duration }
            } else {
                let episode = Episode(podcastID: podcast.id, identity: identity, title: item.title,
                                      enclosureURL: item.enclosureURL, published: item.published,
                                      duration: item.duration, notes: item.notes)
                episode.placement = !initial || item.key == latest ? .inbox : .history
                context.insert(episode)
                episodes.append(episode)
            }
        }
    }
    func refresh() {
        guard refreshTask == nil else { return }
        refreshTask = Task {
            await refreshFeeds()
            refreshTask = nil
        }
    }
    func refreshFeeds() async {
        guard !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        for podcast in podcasts {
            do {
                try Task.checkCancellation()
                let feed = try await FeedService.load(podcast.feedURL)
                merge(feed, into: podcast, initial: false)
                try save()
            } catch is CancellationError { return }
            catch { report(AppFailure.message("\(podcast.title): \(error.localizedDescription)")) }
        }
        enforceRetention()
        autoDownload()
    }

    func play(_ episode: Episode) {
        if current?.id == episode.id {
            playback.resume()
            return
        }
        playback.stop()
        if let old = current {
            old.placement = .queued
            let rest = queue.filter { $0.id != old.id && $0.id != episode.id }
            assignOrder([old] + rest)
        }
        episode.placement = .current
        episode.played = false
        episode.lastActivity = .now
        persist()
        playback.load(episode, autoplay: true)
    }
    func enqueue(_ episode: Episode, first: Bool) {
        guard episode.placement != .current else { return }
        var rest = queue.filter { $0.id != episode.id }
        episode.placement = .queued
        episode.played = false
        if first { rest.insert(episode, at: 0) } else { rest.append(episode) }
        assignOrder(rest)
        persist()
        enforceRetention()
        autoDownload()
    }
    func moveToInbox(_ episode: Episode) {
        if episode.placement == .current { playback.stop() }
        episode.placement = .inbox
        episode.played = false
        persist()
        enforceRetention()
        autoDownload()
    }
    func archive(_ episode: Episode, played: Bool = false) {
        if episode.placement == .current { playback.stop() }
        episode.placement = .history
        if played { episode.played = true }
        removeAudio(episode)
        persist()
    }
    func completeCurrent() {
        guard let current else { return }
        let next = queue.first
        archive(current, played: true)
        if let next { play(next) }
    }
    func reorder(from source: IndexSet, to destination: Int) {
        var reordered = queue
        reordered.move(fromOffsets: source, toOffset: destination)
        assignOrder(reordered)
        persist()
    }
    func move(_ episode: Episode, by offset: Int) {
        var rows = queue
        guard let index = rows.firstIndex(where: { $0.id == episode.id }) else { return }
        let destination = min(rows.count - 1, max(0, index + offset))
        rows.swapAt(index, destination)
        assignOrder(rows)
        persist()
    }
    private func assignOrder(_ episodes: [Episode]) {
        for (index, episode) in episodes.enumerated() { episode.queueOrder = index }
    }
    func enforceRetention(now: Date = .now) {
        for podcast in podcasts {
            let rows = episodes.filter { $0.podcastID == podcast.id }
            for episode in rows where EpisodeRules.expired(episode, podcast: podcast, now: now) {
                archive(episode)
            }
            for episode in EpisodeRules.excess(rows, limit: podcast.episodeLimit) { archive(episode) }
        }
        persist()
    }
    func settingsChanged() {
        persist()
        enforceRetention()
        autoDownload()
    }
    func download(_ episode: Episode) {
        do { try downloads.start(episode) } catch { report(error) }
    }
    func cancelDownload(_ episode: Episode) {
        let token = episode.downloadToken
        episode.downloadState = "Not downloaded"
        episode.pendingGeneration = false
        episode.downloadToken = nil
        downloads.cancel(episode.id, token: token)
        persist()
    }
    func acceptDownload(id: UUID, token: String, filename: String, duration: Double) throws -> Bool {
        guard let episode = episodes.first(where: { $0.id == id }),
              episode.downloadState == "Downloading", episode.downloadToken == token else { return false }
        let previousDuration = episode.duration
        let previousProgress = episode.downloadProgress
        let previouslyPending = episode.pendingGeneration
        episode.localFilename = filename
        episode.duration = duration
        episode.downloadState = "Downloaded"
        episode.downloadProgress = 1
        episode.pendingGeneration = true
        do { try save() }
        catch {
            episode.localFilename = nil
            episode.duration = previousDuration
            episode.downloadState = "Downloading"
            episode.downloadProgress = previousProgress
            episode.pendingGeneration = previouslyPending
            throw error
        }
        return true
    }
    func downloadFailed(id: UUID, token: String, error: Error) {
        guard let episode = episodes.first(where: { $0.id == id }),
              episode.downloadState == "Downloading", episode.downloadToken == token else { return }
        episode.downloadState = "Download failed"
        episode.pendingGeneration = false
        episode.analysisError = error.localizedDescription
        persist()
        if (error as NSError).code != NSURLErrorCancelled { report(error) }
    }
    private func autoDownload() {
        for episode in episodes where episode.placement != .history && podcast(for: episode)?.autoDownload == true {
            if episode.downloadState == "Not downloaded" { download(episode) }
        }
    }
    func generate(_ episode: Episode) {
        if episode.analysisState == "Chapters ready" {
            episode.workingChapters = []
            episode.completedChunks = 0
        }
        episode.pendingGeneration = true
        episode.analysisError = nil
        persist()
        if episode.localFilename == nil { download(episode) }
        else { resumeAnalysis() }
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
        if let url = audioURL(episode) {
            do { try FileManager.default.removeItem(at: url); episode.localFilename = nil }
            catch {
                // Retain the path so a failed deletion is visible and can be retried.
                episode.downloadState = "Could not delete download"
                report(error)
            }
        }
    }
    private func reconcileAudio() {
        for episode in episodes {
            if let url = audioURL(episode), !FileManager.default.fileExists(atPath: url.path) {
                episode.localFilename = nil
                episode.downloadState = "Download missing"
                episode.pendingGeneration = false
                episode.analysisError = "Downloaded audio is missing. Download again to analyze."
            }
        }
        persist()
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
