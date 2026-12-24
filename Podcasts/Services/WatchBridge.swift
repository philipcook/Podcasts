import OSLog
import UIKit
import WatchConnectivity

@MainActor final class WatchBridge: NSObject, WCSessionDelegate {
    static let shared = WatchBridge()
    private weak var store: AppStore?
    private var handled: [UUID: Date] = [:]
    private var active = false
    private var restored = false
    private var lastPlayer: WatchPlayer?
    private let thumbnails = NSCache<UIImage, NSData>()

    func start(_ store: AppStore) {
        guard WCSession.isSupported() else { return }
        self.store = store
        thumbnails.countLimit = 32
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState,
                             error: Error?) {
        Task { @MainActor in
            self.active = state == .activated
            AppLog.watch.notice("Phone session active: \(self.active, privacy: .public)")
            self.publish()
        }
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {
        Task { @MainActor in self.active = false }
    }

    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        session.activate()
    }

    nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
        Task { @MainActor in
            self.lastPlayer = nil
            self.publish()
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessageData data: Data,
                             replyHandler: @escaping (Data) -> Void) {
        // WatchConnectivity permits asynchronous replies. Transfer the callback once to the main actor.
        nonisolated(unsafe) let respond = replyHandler
        Task { @MainActor in
            guard let store = self.store,
                  let request = try? JSONDecoder().decode(WatchRequest.self, from: data) else {
                respond(Data())
                return
            }
            if !self.restored {
                self.restored = true
                store.playback.restore()
            }
            let reply = self.process(request, store: store)
            respond((try? JSONEncoder().encode(reply)) ?? Data())
        }
    }

    /// Context is replaceable display data, also available when the Watch next wakes.
    func publish() {
        guard active, let store, WCSession.default.isPaired, WCSession.default.isWatchAppInstalled else { return }
        let player = snapshot(store)
        if let lastPlayer, lastPlayer.episode == player.episode, lastPlayer.playing == player.playing,
           lastPlayer.speed == player.speed, lastPlayer.duration == player.duration,
           lastPlayer.title == player.title, lastPlayer.chapter == player.chapter,
           lastPlayer.preparing == player.preparing, lastPlayer.tint == player.tint,
           lastPlayer.artwork == player.artwork, lastPlayer.hasQueue == player.hasQueue,
           abs(lastPlayer.elapsed(at: player.date) - player.position) < 3,
           player.date.timeIntervalSince(lastPlayer.date) < 300 { return }
        do {
            try WCSession.default.updateApplicationContext(["player": try JSONEncoder().encode(player)])
            lastPlayer = player
        } catch {
            AppLog.watch.notice("Could not publish Watch player")
        }
    }

    // Resolve only visible queue items. Slow cover downloads must never hold up playback replies.
    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any],
                             replyHandler: @escaping ([String: Any]) -> Void) {
        nonisolated(unsafe) let respond = replyHandler
        let id = (message["queueArtwork"] as? String).flatMap(UUID.init(uuidString:))
        Task { @MainActor in
            guard let store = self.store, let id,
                  let data = await self.queueArtwork(id, store: store) else {
                respond([:])
                return
            }
            respond(["image": data])
        }
    }

    func artworkURL(_ episode: Episode, surface: EpisodeArtworkSurface, store: AppStore) -> URL? {
        let key = EpisodeArtworkSetting.key(for: surface)
        let style = store.defaults.string(forKey: key).flatMap(EpisodeArtworkStyle.init(rawValue:)) ?? .podcast
        return store.artworkURL(for: episode, style: style).flatMap(URL.init(string:))
    }

    func queueArtwork(_ id: UUID, store: AppStore) async -> Data? {
        guard let episode = store.episode(withID: id),
              episode.placement == .current || episode.placement == .queued,
              let url = artworkURL(episode, surface: .queue, store: store),
              let image = await ArtworkCache.shared.image(for: url, pixelSize: 128),
              artworkURL(episode, surface: .queue, store: store) == url else { return nil }
        return thumbnail(image)
    }

    private func thumbnail(_ image: UIImage) -> Data? {
        if let cached = thumbnails.object(forKey: image) { return cached as Data }
        guard let icon = image.preparingThumbnail(of: CGSize(width: 48, height: 48)),
              let data = icon.jpegData(compressionQuality: 0.55), data.count <= 3000 else { return nil }
        thumbnails.setObject(data as NSData, forKey: image)
        return data
    }

    private func snapshot(_ store: AppStore) -> WatchPlayer {
        let playback = store.playback
        var player = WatchPlayer()
        player.hasQueue = !store.queue.isEmpty
        player.preparing = store.preparingStreamID
        guard let episode = store.current else { return player }
        let progress = playback.progress(for: episode)
        player.episode = episode.id
        player.title = String(episode.title.prefix(256))
        player.podcast = String((store.podcast(for: episode)?.displayTitle ?? "").prefix(128))
        player.playing = playback.playing || playback.isStarting
        player.speed = playback.advancing ? playback.effectiveSpeed : 0
        player.position = progress?.elapsed ?? episode.progress
        player.duration = progress.map(\.duration).flatMap { $0 > 0 ? $0 : nil } ?? episode.duration ?? 0
        player.backward = store.rewindInterval.rawValue
        player.forward = store.forwardInterval.rawValue
        player.hasChapters = playback.canGoToPreviousChapter
        if player.hasChapters {
            player.chapterTitle = playback.currentChapterTitle(for: episode).map { String($0.prefix(160)) }
            let included = ChapterGroup.groups(for: episode.chapters).filter(\.isIncluded)
            player.chapter = ChapterGroup.current(in: included, at: player.position)?.id
            // Keep markers distinct on a Watch-width timeline and bound the message size.
            if player.duration > 0 {
                var markers: [Double] = []
                for group in included where group.start < player.duration {
                    if group.start - (markers.last ?? 0) >= player.duration / 40 {
                        markers.append(group.start)
                    }
                }
                player.chapterStarts = markers
            }
        }
        if let url = artworkURL(episode, surface: .nowPlaying, store: store),
           let image = ArtworkCache.shared.cachedImage(for: url, pixelSize: 256)
            ?? ArtworkCache.shared.cachedImage(for: url, pixelSize: 240)
            ?? ArtworkCache.shared.cachedImage(for: url, pixelSize: 128) {
            player.artwork = thumbnail(image)
        }
        var r = CGFloat.zero, g = CGFloat.zero, b = CGFloat.zero
        if UIColor(store.accentColor).getRed(&r, green: &g, blue: &b, alpha: nil) {
            player.tint = [Double(r), Double(g), Double(b)]
        }
        return player
    }

    func process(_ request: WatchRequest, store: AppStore) -> WatchReply {
        let playback = store.playback
        func failure(_ message: String) -> WatchReply {
            WatchReply(player: snapshot(store), message: message)
        }
        let stale = String(localized: "Playback changed on iPhone. Try again.")
        if !request.action.isRead {
            handled = handled.filter { $0.value.timeIntervalSinceNow > -60 }
            guard abs(request.sent.timeIntervalSinceNow) < 12,
                  request.expectedEpisode == store.current?.id,
                  handled.updateValue(.now, forKey: request.id) == nil else { return failure(stale) }
            AppLog.watch.notice("Received Watch playback command")
        }
        switch request.action {
        case .refresh: break
        case .play:
            do { try store.playFromHomeScreen() } catch { return failure(error.localizedDescription) }
        case .pause:
            store.cancelStreamPreparation()
            playback.pause()
        case .backward, .forward:
            guard let current = store.current, playback.canSeekFromShortcut(current) else {
                return failure(String(localized: "Start playback before skipping."))
            }
            if request.action == .forward { playback.skipForward() } else { playback.skipBackward() }
        case .previous:
            guard playback.canGoToPreviousChapter else { return failure(String(localized: "No previous chapter.")) }
            playback.previousChapter()
        case .next:
            guard playback.canGoToNextChapter else { return failure(String(localized: "No next chapter.")) }
            playback.nextChapter()
        case .episode(let id):
            guard let episode = store.queue.first(where: { $0.id == id }) else {
                return failure(String(localized: "This episode is no longer in Up Next."))
            }
            store.play(episode)
            if let message = store.playbackMessage { return failure(message) }
            if store.preparingStreamID == nil && playback.startFailed {
                return failure(String(localized: "Could not start playback on iPhone."))
            }
        case .chapter(let id):
            guard let episode = store.current, playback.canGoToPreviousChapter,
                  let group = ChapterGroup.groups(for: episode.chapters).first(where: { $0.id == id && $0.isIncluded })
            else { return failure(stale) }
            playback.seek(to: group, in: episode)
        case .queue(let offset):
            let items = store.queue.dropFirst(max(0, offset))
            let rows = items.prefix(8).map {
                WatchReply.Row(id: $0.id.uuidString, title: String($0.title.prefix(160)),
                               seconds: max(0, ($0.duration ?? 0) - $0.progress))
            }
            return WatchReply(player: snapshot(store), rows: rows, more: items.count > rows.count)
        case .chapters(let offset):
            guard let episode = store.current, request.expectedEpisode == episode.id,
                  playback.canGoToPreviousChapter else { return failure(stale) }
            let groups = ChapterGroup.groups(for: episode.chapters).filter(\.isIncluded).dropFirst(max(0, offset))
            let rows = groups.prefix(24).map {
                WatchReply.Row(id: $0.id, title: String($0.displayTitle.prefix(160)), seconds: $0.start)
            }
            return WatchReply(player: snapshot(store), rows: rows, more: groups.count > rows.count)
        }
        let failure = playback.startFailed ? String(localized: "Could not start playback on iPhone.") : nil
        let message = request.action == .refresh ? store.playbackMessage ?? failure : nil
        return WatchReply(player: snapshot(store), message: message)
    }
}
