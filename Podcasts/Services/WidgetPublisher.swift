import OSLog
import SwiftUI
import UIKit
import WidgetKit

/// Publishes Now Playing and Up Next to the Home Screen widget through the App Group container.
/// Writes are coalesced and skipped when the widget would render the same, so periodic progress
/// saves during playback do not spend the widget reload budget.
@MainActor final class WidgetPublisher {
    /// Set when the app runs with fixture data, so tests never replace the user's widget content.
    static var disabled = false

    private weak var store: AppStore?
    private var last: WidgetSnapshot?
    private var observing = false
    private var pending: Task<Void, Never>?
    private var writing: Task<Void, Never>?
    private var needsWrite = false
    private var stopped = false
    private let files = WidgetFiles()
    private var reportedUnavailable = false

    init(store: AppStore) { self.store = store }

    private var enabled: Bool {
        guard !stopped, !Self.disabled, let store, AppDelegate.store === store else { return false }
        return true
    }

    /// Publishes after a short delay, coalescing bursts of library and playback changes.
    func setNeedsPublish() {
        guard enabled, pending == nil else { return }
        pending = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            self?.pending = nil
            self?.publish()
        }
    }

    private var revision = 0

    // Remote commands may be the last work before suspension. Pre-empt any
    // artwork downloads and publish using only the files already on disk.
    func publishPlayback() {
        guard enabled else { return }
        revision += 1
        let request = revision
        writing?.cancel()
        writing = nil
        last = nil // A cancelled writer may already have queued a disk commit.
        pending?.cancel()
        pending = nil
        needsWrite = false
        let background = UIApplication.shared.beginBackgroundTask(withName: "Playback widget")
        writing = Task { [weak self] in
            defer {
                if background != .invalid { UIApplication.shared.endBackgroundTask(background) }
            }
            guard let self, self.enabled, !Task.isCancelled else { return }
            await self.write(cachedOnly: true)
            guard self.revision == request, self.enabled else { return }
            self.writing = nil
            self.setNeedsPublish()
        }
    }

    func publish() {
        guard enabled else { return }
        observeIfNeeded()
        pending?.cancel()
        pending = nil
        needsWrite = true
        guard writing == nil else { return }
        let request = revision
        writing = Task { [weak self] in
            guard let self else { return }
            defer { if self.revision == request { self.writing = nil } }
            while self.needsWrite && self.enabled && !Task.isCancelled {
                self.needsWrite = false
                await self.write()
            }
        }
    }

    /// Records a paused state synchronously; used when the app is about to terminate.
    func publishStopped() {
        guard enabled, let store else { return }
        stopped = true
        pending?.cancel()
        writing?.cancel()
        guard let directory = WidgetSnapshot.artworkDirectory, let url = WidgetSnapshot.fileURL else { return }
        let publication = makePublication(store)
        var snapshot = publication.snapshot
        snapshot.player?.playing = false
        snapshot.player?.advancing = false
        do {
            try files.commitStopped(snapshot, artwork: publication.artwork, to: url, in: directory)
            WidgetCenter.shared.reloadTimelines(ofKind: WidgetSnapshot.kind)
        } catch {
            reportWriteError(error)
        }
    }

    private func observeIfNeeded() {
        guard !observing else { return }
        observing = true
        observe()
    }

    private func observe() {
        guard let store else { return }
        withObservationTracking {
            _ = Self.trackedState(store)
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.observe()
                self?.setNeedsPublish()
            }
        }
    }

    /// Everything the widget shows except continuously changing playback position.
    private static func trackedState(_ store: AppStore) -> [String] {
        var state = [
            "\(store.playback.playing)", "\(store.playback.advancing)", "\(store.playback.isStarting)", "\(store.playback.duration)",
            "\(store.rewindInterval.rawValue)", "\(store.forwardInterval.rawValue)",
            "\(store.accentColor)", "\(store.queue.count)"
        ]
        let episodes = [store.current].compactMap(\.self) + store.queue.prefix(WidgetSnapshot.upNextLimit + 1)
        for episode in episodes {
            let podcast = store.podcast(for: episode)
            state.append("\(episode.id)|\(episode.title)|\(episode.duration ?? 0)|\(podcast?.displayTitle ?? "")|\(podcast?.displayArtworkURL ?? "")")
        }
        return state
    }

    private func write(cachedOnly: Bool = false) async {
        WatchBridge.shared.publish()
        guard let store, let directory = WidgetSnapshot.artworkDirectory, let url = WidgetSnapshot.fileURL else {
            if !reportedUnavailable {
                reportedUnavailable = true
                AppLog.ui.error("Widget App Group container is unavailable")
            }
            return
        }
        let publication = makePublication(store)
        var available: Set<String> = []
        for request in Set(publication.artwork.values) {
            guard !Task.isCancelled else { return }
            let file = directory.appendingPathComponent(request.name)
            if await WidgetFiles.exists(file) {
                available.insert(request.name)
            } else if !cachedOnly, let image = await ArtworkCache.shared.image(for: request.url, pixelSize: 240) {
                guard !Task.isCancelled else { return }
                do {
                    try await WidgetFiles.saveArtwork(image, to: file, in: directory)
                    available.insert(request.name)
                } catch is CancellationError {
                    return
                } catch {
                    AppLog.ui.error("Widget artwork write failed: \((error as NSError).code, privacy: .public)")
                }
            }
        }
        guard enabled, !Task.isCancelled else { return }
        let snapshot = WidgetFiles.attachArtwork(publication.artwork, available: available, to: publication.snapshot)
        if let last, last.rendersSame(as: snapshot) { return }
        do {
            try await files.commit(snapshot, to: url, in: directory, keeping: available)
            guard enabled, !Task.isCancelled else { return }
            last = snapshot
            WidgetCenter.shared.reloadTimelines(ofKind: WidgetSnapshot.kind)
            AppLog.ui.notice("Widget updated: player=\(snapshot.player != nil, privacy: .public) playing=\(snapshot.player?.playing ?? false, privacy: .public) upNext=\(snapshot.upNext.count, privacy: .public)")
        } catch {
            reportWriteError(error)
        }
    }

    private func reportWriteError(_ error: Error) {
        AppLog.ui.error("Widget snapshot write failed: \((error as NSError).code, privacy: .public)")
    }

    private func makePublication(_ store: AppStore) -> (snapshot: WidgetSnapshot, artwork: [UUID: WidgetArtworkRequest]) {
        var artwork: [UUID: WidgetArtworkRequest] = [:]
        func item(_ episode: Episode, current: Bool = false) -> WidgetSnapshot.Item {
            let progress = store.playback.progress(for: episode)
            let duration = progress.map(\.duration).flatMap { $0 > 0 ? $0 : nil } ?? episode.duration
            let podcast = store.podcast(for: episode)
            if let podcast, let raw = podcast.displayArtworkURL, let url = URL(string: raw) {
                artwork[episode.id] = WidgetArtworkRequest(url: url, name: "\(podcast.id.uuidString)-\(Self.stableHash(raw)).jpg")
            }
            return WidgetSnapshot.Item(id: episode.id, title: current ? store.playback.displayTitle(for: episode) : episode.title,
                                       podcastTitle: podcast?.displayTitle ?? "",
                                       published: episode.published, artworkFile: nil,
                                       position: progress?.elapsed ?? episode.progress, duration: duration)
        }
        let current = store.current
        let featured = current ?? store.nextPlayableEpisode
        let playback = store.playback
        let player = featured.map {
            WidgetSnapshot.Player(episode: item($0, current: current != nil), isCurrent: current != nil,
                                  playing: current != nil && (playback.playing || playback.isStarting),
                                  advancing: current != nil && playback.advancing,
                                  speed: playback.effectiveSpeed)
        }
        let queue = store.queue
        let upNext = queue.lazy.filter { $0.id != featured?.id }.prefix(WidgetSnapshot.upNextLimit)
        // A featured episode only comes out of Up Next when there is no current episode.
        let upNextCount = queue.count - (current == nil && featured != nil ? 1 : 0)
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        let accent = UIColor(store.accentColor).getRed(&red, green: &green, blue: &blue, alpha: &alpha)
            ? [red, green, blue].map(Double.init) : nil
        let snapshot = WidgetSnapshot(generated: .now, player: player,
                                      upNext: upNext.map { item($0) },
                                      upNextCount: upNextCount,
                                      rewindSeconds: store.rewindInterval.rawValue,
                                      forwardSeconds: store.forwardInterval.rawValue,
                                      accent: accent)
        return (snapshot, artwork)
    }

    struct WidgetArtworkRequest: Hashable, Sendable {
        let url: URL
        let name: String
    }

    struct WidgetFiles: Sendable {
        private let queue = DispatchQueue(label: "org.philipcook.Podcasts.widget-files", qos: .utility)

        @concurrent static func exists(_ file: URL) async -> Bool {
            FileManager.default.fileExists(atPath: file.path)
        }

        @concurrent static func saveArtwork(_ image: UIImage, to file: URL, in directory: URL) async throws {
            try Task.checkCancellation()
            guard let data = image.jpegData(compressionQuality: 0.85) else {
                throw AppFailure.message("Could not encode widget artwork.")
            }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: file, options: [.atomic])
        }

        static func attachArtwork(_ requests: [UUID: WidgetArtworkRequest], available: Set<String>,
                                  to snapshot: WidgetSnapshot) -> WidgetSnapshot {
            func artwork(for id: UUID) -> String? {
                guard let name = requests[id]?.name, available.contains(name) else { return nil }
                return name
            }
            var snapshot = snapshot
            if let id = snapshot.player?.episode.id {
                snapshot.player?.episode.artworkFile = artwork(for: id)
            }
            for index in snapshot.upNext.indices {
                let id = snapshot.upNext[index].id
                snapshot.upNext[index].artworkFile = artwork(for: id)
            }
            return snapshot
        }

        func commit(_ snapshot: WidgetSnapshot, to url: URL, in directory: URL, keeping names: Set<String>) async throws {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                queue.async {
                    do {
                        try JSONEncoder().encode(snapshot).write(to: url, options: [.atomic])
                        Self.removeUnusedArtwork(in: directory, keeping: names)
                        continuation.resume()
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        }

        // The publisher cancels further work before calling this. The serial queue orders this
        // write after any already-submitted commit, without waiting for artwork downloads.
        func commitStopped(_ snapshot: WidgetSnapshot, artwork: [UUID: WidgetArtworkRequest],
                           to url: URL, in directory: URL) throws {
            try queue.sync {
                let available = Set(artwork.values.map(\.name).filter {
                    FileManager.default.fileExists(atPath: directory.appendingPathComponent($0).path)
                })
                let snapshot = Self.attachArtwork(artwork, available: available, to: snapshot)
                try JSONEncoder().encode(snapshot).write(to: url, options: [.atomic])
            }
        }

        private static func removeUnusedArtwork(in directory: URL, keeping names: Set<String>) {
            do {
                for name in try FileManager.default.contentsOfDirectory(atPath: directory.path) where !names.contains(name) {
                    do {
                        try FileManager.default.removeItem(at: directory.appendingPathComponent(name))
                    } catch {
                        AppLog.ui.error("Widget artwork removal failed: \((error as NSError).code, privacy: .public)")
                    }
                }
            } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
                // Artwork directory is absent until the first successful artwork download.
            } catch {
                AppLog.ui.error("Widget artwork listing failed: \((error as NSError).code, privacy: .public)")
            }
        }
    }

    /// FNV-1a, so artwork file names stay stable across launches when a feed's artwork URL changes.
    private static func stableHash(_ string: String) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in string.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return String(hash, radix: 16)
    }
}
