import Foundation
import Network
import AVFoundation
import SwiftData
import Observation
import OSLog
import SwiftUI
import UIKit

extension AppStore {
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

    func maintainLibrary() {
        guard maintenanceTask == nil else { return }
        maintenanceTask = Task(priority: .utility) {
            defer { maintenanceTask = nil }
            removeOrphanedEpisodes()
            await reconcileAudio()
            guard !Task.isCancelled else { return }
            await enforceRetentionIncrementally()
        }
    }
    func maintainLibraryAndWait() async {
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
