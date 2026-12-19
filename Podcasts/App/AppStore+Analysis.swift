import Foundation
import Network
import AVFoundation
import SwiftData
import Observation
import OSLog
import SwiftUI
import UIKit

extension AppStore {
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
        episode.automaticInboxDownload = false
        episode.pendingGeneration = true
        episode.analysisError = nil
        persist()
        if episode.localFilename == nil {
            if deferInteractionDownload(episode) { return }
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

    func preparePlaybackChapters(_ episode: Episode, downloadForPlayback: Bool = false) {
        // Player restoration must not silently request an offline copy.
        guard downloadForPlayback || episode.localFilename != nil || podcast(for: episode)?.autoDownload == true else { return }
        if !ensureChapterGeneration(episode), episode.localFilename == nil,
           downloadForPlayback || episode.pendingGeneration {
            if downloadForPlayback { download(episode) }
            else { startRequestedDownload(episode) }
        }
    }

    @discardableResult
    func ensureChapterGeneration(_ episode: Episode) -> Bool {
        if let mediaID = episode.localFilename,
           episode.analysisMediaID == mediaID,
           episode.analysisState != "Regenerate chapters for updated markers" {
            return false
        }
        guard !episode.pendingGeneration,
              episode.analysisState != "Generation failed",
              episode.analysisState != "Download failed" else { return false }
        generate(episode)
        return true
    }

    func resumeAnalysis() {
        analysis.resume()
        BackgroundWork.schedule()
    }
    func audioURL(_ episode: Episode) -> URL? {
        episode.localFilename.map { DownloadManager.directory.appendingPathComponent($0) }
    }
    func removeDownloadedAudio(_ episode: Episode) {
        removeDownloadedAudio([episode])
    }

    func removeDownloadedAudio(_ selected: [Episode]) {
        let files = selected.filter { $0.localFilename != nil }
        guard !files.isEmpty else { return }
        AppLog.downloads.notice("Removing \(files.count) downloads")
        if let current, files.contains(where: { $0.id == current.id }) { playback.stop() }
        for episode in files { removeAudio(episode) }
        persist()
    }

    func removeAudio(_ episode: Episode) {
        cancelDeferredDownload(episode)
        analysis.cancel(episode.id)
        downloads.cancel(episode.id, token: episode.downloadToken)
        episode.downloadToken = nil
        episode.automaticInboxDownload = false
        episode.pendingGeneration = false
        episode.downloadState = "Not downloaded"
        episode.downloadProgress = 0
        let jobs = shortcutChapterJobs.filter { $0.episodeID == episode.id }
        for job in jobs {
            dismissShortcutNotification(for: job)
            shortcutDispatchAttempts[job.id] = nil
            context.delete(job)
            shortcutChapterJobs.removeAll { $0.id == job.id }
        }
        if let url = audioURL(episode) {
            do {
                try FileManager.default.removeItem(at: url)
                episode.localFilename = nil
                try? FileManager.default.removeItem(at: url.appendingPathExtension("speech"))
                Task(priority: .utility) { await SilenceCache.shared.remove(audio: url) }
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
}
