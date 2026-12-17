import Foundation
import Network
import AVFoundation
import SwiftData
import Observation
import OSLog
import SwiftUI
import UIKit

extension AppStore {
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

    func play(_ episode: Episode, request: PlaybackRequest = .user) {
        cancelStreamPreparation()
        playbackMessage = nil
        logger.notice("Play \(episode.id.uuidString, privacy: .public) [\(episode.id.uuidString, privacy: .public)]")
        if current?.id == episode.id {
            preparePlaybackChapters(episode, downloadForPlayback: true)
            playback.resume(request: request)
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
                        if latest == source { beginPlayback(episode, request: request, asset: asset) }
                        else if latest.isFileURL { beginPlayback(episode, request: request, asset: AVURLAsset(url: latest)) }
                    } catch {
                        if !Task.isCancelled { playbackMessage = error.localizedDescription }
                    }
                }
            } else {
                beginPlayback(episode, request: request, asset: asset)
            }
        } catch {
            AppLog.playback.notice("Playback selection unavailable")
            playbackMessage = error.localizedDescription
        }
    }

    private func beginPlayback(_ episode: Episode, request: PlaybackRequest, asset: AVURLAsset) {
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
        if let movedToQueue { preparePlaybackChapters(movedToQueue) }
        preparePlaybackChapters(episode, downloadForPlayback: true)
        refreshAccentColor()
        playback.load(episode, autoplay: request, preparedAsset: asset)
    }

    func refreshAccentColor() {
        let episode = current ?? episodes
            .filter { $0.lastActivity != nil }
            .max { ($0.lastActivity ?? .distantPast) < ($1.lastActivity ?? .distantPast) }
        guard let episode,
              let rawURL = podcast(for: episode)?.displayArtworkURL,
              let url = URL(string: rawURL) else {
            accentArtworkTask?.cancel()
            accentArtworkKey = nil
            accentColor = Color(uiColor: ArtworkAccent.fallbackColor)
            backgroundAccentColor = Color(uiColor: ArtworkAccent.neutralProgressColor)
            return
        }

        let key = "\(episode.id.uuidString):\(rawURL)"
        guard accentArtworkKey != key else { return }

        accentArtworkTask?.cancel()
        accentArtworkKey = key
        accentColor = Color(uiColor: ArtworkAccent.fallbackColor)
        backgroundAccentColor = Color(uiColor: ArtworkAccent.neutralProgressColor)
        accentArtworkTask = Task { [weak self] in
            do {
                guard let image = await ArtworkCache.shared.image(for: url, pixelSize: 256) else {
                    throw AppFailure.message("Artwork could not be loaded for the accent color.")
                }
                try Task.checkCancellation()
                guard let self,
                      self.accentArtworkKey == key else { return }
                if let color = ArtworkAccent.color(from: image) {
                    self.accentColor = Color(uiColor: color)
                }
                if let backgroundColor = ArtworkAccent.progressColor(from: image) {
                    self.backgroundAccentColor = Color(uiColor: backgroundColor)
                }
            } catch is CancellationError {
            } catch {
                self?.logger.error("Artwork accent color: \((error as NSError).code, privacy: .public)")
            }
        }
    }
}
