import Foundation
import Network
import AVFoundation
import SwiftData
import Observation
import OSLog
import SwiftUI
import UIKit

extension AppStore {
    func enqueue(_ episode: Episode, first: Bool) {
        enqueue([episode], first: first)
    }

    func enqueue(_ selection: [Episode], first: Bool) {
        let rows = selection.filter { $0.placement != .current }
        guard !rows.isEmpty else { return }
        logger.notice("Queue \(first ? "next" : "last", privacy: .public): \(rows.count) episodes")
        let added = rows.filter { $0.placement != .queued }
        let original = queue
        let ids = Set(rows.map(\.id))
        let rest = original.filter { !ids.contains($0.id) }
        for episode in rows {
            episode.placement = .queued
            if episode.played { episode.progress = 0 }
            episode.played = false
        }
        let reordered = first ? rows + rest : rest + rows
        assignOrder(reordered)
        if reordered.map(\.id) != original.map(\.id) { useCustomQueueOrder() }
        enforceRetention()
        for episode in added where episode.placement == .queued && !ensureChapterGeneration(episode) {
            download(episode)
        }
    }

    func moveToInbox(_ episode: Episode) {
        moveToInbox([episode])
    }

    func moveToInbox(_ rows: [Episode]) {
        logger.notice("Move to Inbox: \(rows.count) episodes")
        let added = rows.filter { $0.placement != .inbox }
        for episode in rows {
            if episode.placement == .current { playback.stop() }
            episode.placement = .inbox
            if episode.played { episode.progress = 0 }
            episode.played = false
        }
        enforceRetention()
        startAutomaticDownloads(added.map(\.id))
    }

    func moveToSomeday(_ episode: Episode) {
        moveToSomeday([episode])
    }

    func moveToSomeday(_ rows: [Episode]) {
        logger.notice("Move to Someday: \(rows.count) episodes")
        for episode in rows {
            if episode.placement == .current {
                playback.stop()
                currentEpisode = nil
            }
            episode.placement = .someday
            if episode.played { episode.progress = 0 }
            episode.played = false
        }
        persist()
        for episode in rows { download(episode) }
        refreshAccentColor()
    }

    func archive(_ episode: Episode, played: Bool = false) {
        logger.notice("Archive\(played ? " as played" : "", privacy: .public): \(episode.id.uuidString, privacy: .public)")
        let wasCurrent = episode.placement == .current
        let next = wasCurrent && !playback.consumeEndTimer(for: episode.id) ? nextPlayableEpisode : nil
        archiveWithoutSaving(episode, played: played)
        persist()
        if wasCurrent {
            logger.notice("Archived Now Playing; next: \(next?.id.uuidString ?? "none", privacy: .public)")
            if let next { play(next, request: .queueAdvance) }
            else { refreshAccentColor() }
        }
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

    func archiveWithoutSaving(_ episode: Episode, played: Bool = false) {
        if episode.placement == .current { playback.stop() }
        episode.placement = .history
        recordHistory(episode, played: played)
        if played { episode.played = true }
        removeAudio(episode)
    }

    func completeCurrent() {
        guard let current else { return }
        logger.notice("Completed \(current.id.uuidString, privacy: .public)")
        archive(current, played: true)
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
    func assignOrder(_ episodes: [Episode]) {
        for (index, episode) in episodes.enumerated() where episode.queueOrder != index {
            episode.queueOrder = index
        }
    }
}
