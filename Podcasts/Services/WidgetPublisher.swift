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
    private var reportedUnavailable = false

    init(store: AppStore) { self.store = store }

    private var enabled: Bool {
        guard !Self.disabled, let store, AppDelegate.store === store else { return false }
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

    func publish() {
        guard enabled else { return }
        observeIfNeeded()
        pending?.cancel()
        pending = nil
        let previous = writing
        writing = Task { [weak self] in
            await previous?.value
            await self?.write()
        }
    }

    /// Records a paused state synchronously; used when the app is about to terminate.
    func publishStopped() {
        guard enabled, var snapshot = last, snapshot.player?.isCurrent == true else { return }
        snapshot.generated = .now
        snapshot.player?.playing = false
        snapshot.player?.advancing = false
        if let store, let current = store.current {
            snapshot.player?.episode.position = store.playback.progress(for: current)?.elapsed ?? current.progress
        }
        save(snapshot)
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
            "\(store.playback.playing)", "\(store.playback.isStarting)", "\(store.playback.duration)",
            "\(store.rewindInterval.rawValue)", "\(store.forwardInterval.rawValue)",
            "\(store.accentColor)", "\(store.queue.count)"
        ]
        let episodes = [store.current].compactMap(\.self) + store.queue.prefix(WidgetSnapshot.upNextLimit + 1)
        for episode in episodes {
            let podcast = store.podcast(for: episode)
            state.append("\(episode.id)|\(episode.title)|\(episode.duration ?? 0)|\(podcast?.title ?? "")|\(podcast?.artworkURL ?? "")")
        }
        return state
    }

    private func write() async {
        guard let store, let directory = WidgetSnapshot.artworkDirectory else {
            if !reportedUnavailable {
                reportedUnavailable = true
                AppLog.ui.error("Widget App Group container is unavailable")
            }
            return
        }
        let featured = ([store.current ?? store.nextPlayableEpisode].compactMap(\.self) + store.queue)
            .prefix(WidgetSnapshot.upNextLimit + 1)
        var artwork: [UUID: String] = [:]
        for podcast in featured.compactMap({ store.podcast(for: $0) }) where artwork[podcast.id] == nil {
            artwork[podcast.id] = await artworkFile(for: podcast, in: directory)
        }
        guard !Task.isCancelled else { return }
        let snapshot = makeSnapshot(store, artwork: artwork)
        if let last, last.rendersSame(as: snapshot) { return }
        guard save(snapshot) else { return }
        removeUnusedArtwork(in: directory, keeping: Set(artwork.values))
        AppLog.ui.notice("Widget updated: player=\(snapshot.player != nil, privacy: .public) playing=\(snapshot.player?.playing ?? false, privacy: .public) upNext=\(snapshot.upNext.count, privacy: .public)")
    }

    @discardableResult private func save(_ snapshot: WidgetSnapshot) -> Bool {
        guard let url = WidgetSnapshot.fileURL else { return false }
        do {
            try JSONEncoder().encode(snapshot).write(to: url, options: [.atomic])
            last = snapshot
            WidgetCenter.shared.reloadTimelines(ofKind: WidgetSnapshot.kind)
            return true
        } catch {
            AppLog.ui.error("Widget snapshot write failed: \((error as NSError).code, privacy: .public)")
            return false
        }
    }

    private func makeSnapshot(_ store: AppStore, artwork: [UUID: String]) -> WidgetSnapshot {
        func item(_ episode: Episode, current: Bool = false) -> WidgetSnapshot.Item {
            let progress = store.playback.progress(for: episode)
            let duration = progress.map(\.duration).flatMap { $0 > 0 ? $0 : nil } ?? episode.duration
            return WidgetSnapshot.Item(id: episode.id, title: current ? store.playback.displayTitle(for: episode) : episode.title,
                                       podcastTitle: store.podcast(for: episode)?.title ?? "",
                                       published: episode.published, artworkFile: artwork[episode.podcastID],
                                       position: progress?.elapsed ?? episode.progress, duration: duration)
        }
        let current = store.current
        let featured = current ?? store.nextPlayableEpisode
        let playback = store.playback
        let player = featured.map {
            WidgetSnapshot.Player(episode: item($0, current: current != nil), isCurrent: current != nil,
                                  playing: current != nil && (playback.playing || playback.isStarting),
                                  advancing: current != nil && playback.playing && !playback.isStarting,
                                  speed: playback.effectiveSpeed)
        }
        let upNext = store.queue.filter { $0.id != featured?.id }
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        let accent = UIColor(store.accentColor).getRed(&red, green: &green, blue: &blue, alpha: &alpha)
            ? [red, green, blue].map(Double.init) : nil
        return WidgetSnapshot(generated: .now, player: player,
                              upNext: upNext.prefix(WidgetSnapshot.upNextLimit).map { item($0) },
                              upNextCount: upNext.count,
                              rewindSeconds: store.rewindInterval.rawValue,
                              forwardSeconds: store.forwardInterval.rawValue,
                              accent: accent)
    }

    private func artworkFile(for podcast: Podcast, in directory: URL) async -> String? {
        guard let raw = podcast.artworkURL, let url = URL(string: raw) else { return nil }
        let name = "\(podcast.id.uuidString)-\(Self.stableHash(raw)).jpg"
        let file = directory.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: file.path) { return name }
        guard let image = await ArtworkCache.shared.image(for: url, pixelSize: 240),
              let data = image.jpegData(compressionQuality: 0.85) else { return nil }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: file, options: [.atomic])
            return name
        } catch {
            AppLog.ui.error("Widget artwork write failed: \((error as NSError).code, privacy: .public)")
            return nil
        }
    }

    private func removeUnusedArtwork(in directory: URL, keeping names: Set<String>) {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        for name in files where !names.contains(name) {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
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
