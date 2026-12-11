import Foundation
import SwiftData
import OSLog

extension AppStore {
    func download(_ episode: Episode) {
        if deferInteractionDownload(episode) { return }
        do { try downloads.start(episode) } catch { report(error) }
    }
    func cancelDownload(_ episode: Episode) {
        AppLog.downloads.notice("Cancel download: \(episode.id.uuidString, privacy: .public)")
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
        AppLog.downloads.notice("Downloaded \(episode.id.uuidString, privacy: .public): \(Int(duration))s, \(fileSize ?? 0) bytes")
        loadPublisherChapters(for: episode)
        playback.downloadCompleted(for: episode)
        if episode.pendingGeneration {
            enqueueShortcutChapters(episode)
        } else {
            AppLog.chapters.notice("Downloaded without automatic analysis: \(episode.id.uuidString, privacy: .public)")
        }
        return true
    }
    func downloadFailed(id: UUID, token: String, error: Error) {
        guard let episode = episodes.first(where: { $0.id == id }),
              episode.downloadState == "Downloading", episode.downloadToken == token else { return }
        if let urlError = error as? URLError,
           [.notConnectedToInternet, .networkConnectionLost, .dataNotAllowed].contains(urlError.code) {
            episode.downloadToken = nil
            episode.downloadState = "Waiting for connection"
            episode.downloadProgress = 0
            AppLog.downloads.notice("Download deferred after connectivity loss")
            persist()
            return
        }
        _ = clearShortcutRequest(id)
        AppLog.downloads.error("Download failed: \(episode.id.uuidString, privacy: .public): \((error as NSError).code, privacy: .public)")
        episode.downloadState = "Download failed"
        episode.pendingGeneration = false
        episode.analysisError = error.localizedDescription
        persist()
        // Transport failures already appear on the affected episode.
        if (error as NSError).domain != NSURLErrorDomain { report(error) }
    }
    func startAutomaticDownloads(_ ids: [UUID]) {
        for id in ids {
            if let episode = episode(withID: id), episode.placement == .inbox,
               podcast(for: episode)?.autoDownload == true,
               episode.downloadState == "Not downloaded" {
                AppLog.downloads.notice("Auto-download: \(episode.id.uuidString, privacy: .public)")
                download(episode)
            }
        }
    }
}
