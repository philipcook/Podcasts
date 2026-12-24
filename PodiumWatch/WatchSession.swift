import Foundation
import Observation
import OSLog
import WatchConnectivity
import WidgetKit

@MainActor @Observable final class WatchRemote: NSObject, WCSessionDelegate {
    static let shared = WatchRemote()
    private(set) var player: WatchPlayer?
    private(set) var disconnected = false
    private(set) var busy = false
    private(set) var queue: [WatchReply.Row] = []
    private(set) var chapters: [WatchReply.Row] = []
    private(set) var moreQueue = false
    private(set) var moreChapters = false
    var message: String?
    var page = 0
    var showingChapters = false
    private var active = false
    private var awaitingStart = false
    private var pending: WatchRequest?
    private var widgetRequest: WatchRequest?
    private var selection: UUID?
    private var timeout: Task<Void, Never>?

    override init() {
        super.init()
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    func home() {
        page = 0
        showingChapters = false
    }

    func widgetAction(episode: UUID, play: Bool) {
        home()
        widgetRequest = WatchRequest(action: play ? .play : .pause, expectedEpisode: episode)
        refresh()
    }

    func receiveBackgroundUpdate() async {
        let session = WCSession.default
        // Allow activation and queued delegate callbacks to finish before watchOS suspends us.
        for _ in 0..<40 {
            if session.activationState == .activated && !session.hasContentPending { break }
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
        }
        if let data = session.receivedApplicationContext["player"] as? Data,
           let state = try? JSONDecoder().decode(WatchPlayer.self, from: data) {
            apply(state)
        }
    }

    func setActive(_ value: Bool) {
        active = value
        if value { refresh() }
    }

    func refresh() {
        guard active, pending == nil else { return }
        guard WCSession.default.activationState == .activated else {
            if WCSession.default.activationState == .notActivated { WCSession.default.activate() }
            return
        }
        if let request = widgetRequest {
            widgetRequest = nil
            guard WCSession.default.isReachable, abs(request.sent.timeIntervalSinceNow) < 8 else {
                unavailable()
                return
            }
            send(request)
        } else if WCSession.default.isReachable {
            send(WatchRequest(action: .refresh, expectedEpisode: player?.episode))
        } else {
            unavailable()
        }
    }

    nonisolated func queueArtwork(for id: String) async -> Data? {
        guard WCSession.default.isReachable else { return nil }
        return await withCheckedContinuation { continuation in
            WCSession.default.sendMessage(["queueArtwork": id], replyHandler: { reply in
                continuation.resume(returning: reply["image"] as? Data)
            }, errorHandler: { _ in
                continuation.resume(returning: nil)
            })
        }
    }

    func perform(_ action: WatchRequest.Action) {
        guard !busy, active else { return }
        guard WCSession.default.isReachable else { unavailable(); return }
        send(WatchRequest(action: action, expectedEpisode: player?.episode))
    }

    private func send(_ request: WatchRequest) {
        guard let data = try? JSONEncoder().encode(request) else { return }
        pending = request
        busy = request.action != .refresh
        timeout?.cancel()
        timeout = Task {
            try? await Task.sleep(for: .seconds(9))
            if !Task.isCancelled, pending?.id == request.id { unavailable() }
        }
        transmit(data, request: request)
    }

    // WCSession delivers these callbacks away from the main actor.
    private nonisolated func transmit(_ data: Data, request: WatchRequest) {
        WCSession.default.sendMessageData(data, replyHandler: { [weak self] data in
            let reply = try? JSONDecoder().decode(WatchReply.self, from: data)
            Task { @MainActor in self?.receive(reply, for: request) }
        }, errorHandler: { [weak self] _ in
            Task { @MainActor in self?.receive(nil, for: request) }
        })
    }

    private func receive(_ reply: WatchReply?, for request: WatchRequest) {
        guard pending?.id == request.id else { return }
        guard let reply else { unavailable(); return }
        timeout?.cancel()
        pending = nil
        busy = false
        let reconnected = disconnected
        if reconnected { AppLog.watch.notice("Reconnected to iPhone") }
        disconnected = false
        apply(reply.player)
        if let error = reply.message, request.action != .refresh || selection != nil || awaitingStart {
            message = error
            awaitingStart = false
            selection = nil
            if case .episode = request.action { perform(.queue(0)) }
            if case .chapter = request.action { showingChapters = false }
        } else {
            switch request.action {
            case .queue(let offset):
                queue = merge(queue, reply.rows, offset)
                moreQueue = reply.more
            case .chapters(let offset):
                chapters = merge(chapters, reply.rows, offset)
                moreChapters = reply.more
            case .play: awaitingStart = true
            case .pause: awaitingStart = false
            case .episode(let id):
                selection = id
                awaitingStart = true
            case .chapter: home()
            default: break
            }
        }
        if let selection, reply.player.preparing != selection {
            self.selection = nil
            if reply.player.episode == selection { home() }
            else { message = reply.message ?? String(localized: "Could not switch episodes.") }
        }
        if reply.player.speed > 0 { awaitingStart = false }
        if widgetRequest != nil { refresh() }
        else if reconnected && request.action == .refresh {
            if showingChapters { perform(.chapters(0)) }
            else if page == 1 { perform(.queue(0)) }
        }
    }

    private func merge(_ previous: [WatchReply.Row], _ rows: [WatchReply.Row], _ offset: Int) -> [WatchReply.Row] {
        var seen = Set<String>()
        return (Array(previous.prefix(offset)) + rows).filter { seen.insert($0.id).inserted }
    }

    private func apply(_ state: WatchPlayer) {
        guard player.map({ state.date >= $0.date }) ?? true else { return }
        if state.episode != player?.episode {
            chapters = []
            showingChapters = false
            queue = []
        }
        if !state.hasChapters { showingChapters = false }
        player = state
        let old = WatchCache.player
        WatchCache.player = state
        if old?.episode != state.episode || old?.playing != state.playing || old?.speed != state.speed ||
            abs((old?.elapsed(at: state.date) ?? 0) - state.position) > 5 ||
            WatchRemote.lastReload.timeIntervalSinceNow < -300 {
            Self.lastReload = .now
            WidgetCenter.shared.reloadTimelines(ofKind: WatchCache.kind)
        }
    }

    private static var lastReload = Date.distantPast

    private func unavailable() {
        timeout?.cancel()
        pending = nil
        widgetRequest = nil
        selection = nil
        awaitingStart = false
        busy = false
        // Reachability can drop before watchOS dims the screen. Never discard
        // the displayed player or leave the current page on a transport failure.
        guard active else { return }
        if !disconnected { AppLog.watch.notice("iPhone unavailable") }
        disconnected = true
    }

    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState,
                             error: Error?) {
        Task { @MainActor in
            if state == .activated { self.refresh() }
            else { self.unavailable() }
        }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        Task { @MainActor in
            guard self.active else { return }
            if WCSession.default.isReachable { self.refresh() }
            else { self.unavailable() }
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext context: [String: Any]) {
        guard let data = context["player"] as? Data,
              let state = try? JSONDecoder().decode(WatchPlayer.self, from: data) else { return }
        Task { @MainActor in self.apply(state) }
    }
}
