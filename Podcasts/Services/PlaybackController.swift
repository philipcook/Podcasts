import OSLog
import AVFoundation
import MediaPlayer
import Observation
import UIKit

enum PlaybackRequest: String {
    case user, interruption, downloadHandoff, queueAdvance

    var reportsActivationFailure: Bool { self == .user }
}

struct PlaybackInterruption {
    private var episodeID: UUID?

    mutating func begin(playing episode: UUID?) {
        episodeID = episode
    }

    mutating func cancel() {
        episodeID = nil
    }

    mutating func end(shouldResume: Bool, current: UUID?) -> PlaybackRequest? {
        defer { cancel() }
        guard shouldResume, let episodeID, episodeID == current else { return nil }
        return .interruption
    }
}

@Observable @MainActor final class PlaybackController {
    private(set) var playing = false { didSet { updateHomeScreenShortcut() } }
    private(set) var position: Double = 0
    private(set) var duration: Double = 0
    private(set) var loading = false { didSet { updateHomeScreenShortcut() } }
    private(set) var startFailed = false
    var hasStartedPlayback: Bool { playing && hasPlayedCurrentItem }
    var isStarting: Bool { (loading && playWhenReady != nil) || (playing && !hasPlayedCurrentItem) }
    private var hasPlayedCurrentItem = false
    @ObservationIgnored private weak var store: AppStore?
    @ObservationIgnored private let player = AVPlayer()
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var skipBoundaryObserver: Any?
    private struct ChapterSnapshot {
        let episodeID: UUID
        let chapters: [Chapter]
        let groups: [ChapterGroup]
        let included: [ChapterGroup]
        let boundaries: [Double]

        init(_ episode: Episode) {
            episodeID = episode.id
            chapters = episode.chapters
            groups = ChapterGroup.groups(for: chapters)
            included = groups.filter(\.isIncluded)
            boundaries = EpisodeRules.skipBoundaries(chapters: chapters)
        }
    }
    private var chapterSnapshot: ChapterSnapshot?
    @ObservationIgnored private var skipBoundaryTimes: [Double] = []
    @ObservationIgnored private var statusObserver: NSKeyValueObservation?
    @ObservationIgnored private var playbackObserver: NSKeyValueObservation?
    @ObservationIgnored private var notifications: [NSObjectProtocol] = []
    @ObservationIgnored private var pendingLoadSeek: Double?
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    private var loadedID: UUID?
    private var loadedMediaID: String?
    @ObservationIgnored private var replayIDs: Set<Chapter.ID> = []
    @ObservationIgnored private var replayEnd: Double?
    @ObservationIgnored private var seekInProgress = false
    @ObservationIgnored private var monitor: Task<Void, Never>?
    @ObservationIgnored private var recovery = PlaybackRecovery()
    @ObservationIgnored private var chapterSkipGuard = ChapterSkipGuard()
    @ObservationIgnored private var deferredAudio: (AVAsset, SilenceTimeline)?
    private(set) var advancing = false
    @ObservationIgnored private var seekGeneration = 0
    @ObservationIgnored private var chapterBack: (generation: Int, start: Double, expiry: ContinuousClock.Instant)?
    @ObservationIgnored private var lastSaved: Double = 0
    @ObservationIgnored private var interruption = PlaybackInterruption()
    @ObservationIgnored private var audioSessionActive = false
    @ObservationIgnored private var playbackRateOverride: Double?

    @ObservationIgnored private var analysisQueue: Task<Void, Never>?
    @ObservationIgnored private var activeAnalysis: Task<Void, Never>?
    @ObservationIgnored private var analysingDownload: URL?
    @ObservationIgnored private var trimTask: Task<Void, Never>?
    @ObservationIgnored private var pauses: [Range<Double>]?
    @ObservationIgnored private var timeline = SilenceTimeline()
    @ObservationIgnored private var originalAsset: AVURLAsset?
    private(set) var preparingSilence = false
    private(set) var silenceUnavailable = false

    init(store: AppStore) {
        self.store = store
        player.automaticallyWaitsToMinimizeStalling = true
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main) {
            [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                let time = self.player.currentTime().seconds
                if self.playing, !self.seekInProgress, !self.loading {
                    self.store?.listeningStats.advance(to: time, timeline: self.timeline)
                }
                self.tick(self.timeline.original(time))
            }
        }
        playbackObserver = player.observe(\.timeControlStatus, options: [.new]) { @Sendable [weak self] player, _ in
            guard let item = player.currentItem else { return }
            Task { @MainActor in
                guard let self, self.playing, self.player.currentItem === item else { return }
                let status = self.player.timeControlStatus
                let reason = self.player.reasonForWaitingToPlay?.rawValue ?? "none"
                AppLog.playback.notice("Player status=\(status.rawValue, privacy: .public) waiting=\(reason, privacy: .public) seeking=\(self.seekInProgress, privacy: .public)")
                if status == .playing { self.hasPlayedCurrentItem = true }
                self.setAdvancing(status == .playing && !self.seekInProgress)
            }
        }
        observeAudioSession()
        configureRemoteCommands()
        observeChapterMetadata()
    }
    isolated deinit {
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        if let skipBoundaryObserver { player.removeTimeObserver(skipBoundaryObserver) }
        notifications.forEach(NotificationCenter.default.removeObserver)
        monitor?.cancel()
        loadTask?.cancel()
        trimTask?.cancel()
    }
    private var playWhenReady: PlaybackRequest? { didSet { updateHomeScreenShortcut() } }
    private var headphoneControls: HeadphoneControls { HeadphoneControls.current(in: store?.defaults ?? .standard) }
    private func updateHomeScreenShortcut() {
        guard let store, AppDelegate.store === store else { return }
        HomeScreenSceneDelegate.updateShortcut(playing: playing || (loading && playWhenReady != nil))
    }
    private var loadFailed = false
    func restore() {
        guard loadedID == nil else { return }
        guard let store, let episode = store.current else { return }
        if store.readableAudio(episode) != nil {
            load(episode, autoplay: nil)
        } else {
            position = episode.progress
            duration = episode.duration ?? 0
            updateNowPlaying()
        }
    }
    func load(_ episode: Episode, autoplay: PlaybackRequest?, preparedAsset: AVURLAsset? = nil,
              seekTarget: Double? = nil) {
        player.pause()
        finishListening()
        monitor?.cancel()
        playing = false
        advancing = false
        loadTask?.cancel()
        resetSilence()
        if loadedID != episode.id { playbackRateOverride = nil }
        AppLog.playback.notice("Load \(episode.id.uuidString, privacy: .public) request=\(autoplay?.rawValue ?? "none", privacy: .public) progress=\(Int(episode.progress))s local=\(episode.localFilename != nil)")
        if let endTimerEpisode, endTimerEpisode != episode.id { setTimer(minutes: nil) }
        loadedID = episode.id
        playWhenReady = autoplay
        loadFailed = false
        startFailed = false
        hasPlayedCurrentItem = false
        loading = true
        replayIDs = []
        replayEnd = nil
        pendingLoadSeek = seekTarget
        position = seekTarget ?? episode.progress
        duration = episode.duration ?? 0
        lastSaved = position
        guard let library = store else { return }
        let asset: AVURLAsset
        do {
            if let preparedAsset { asset = preparedAsset }
            else { asset = AVURLAsset(url: try library.playbackSource(episode)) }
        } catch {
            loadedMediaID = nil
            loading = false
            playWhenReady = nil
            loadFailed = true
            startFailed = true
            deactivateAudioSession()
            library.playbackMessage = error.localizedDescription
            return
        }
        loadedMediaID = asset.url.isFileURL ? episode.localFilename : nil
        let item = AVPlayerItem(asset: asset)
        let episodeID = episode.id
        originalAsset = asset.url.isFileURL ? asset : nil
        install(item)
        loadTask = Task {
            do {
                let measured = try await asset.load(.duration).seconds
                try Task.checkCancellation()
                guard loadedID == episodeID else { return }
                if measured.isFinite, measured > 0 {
                    duration = measured
                    episode.duration = measured
                }
                try await prepareCachedAudio(asset, episode: episode, library: library)
                try Task.checkCancellation()
                guard !loadFailed else { return }
                let podcast = store?.podcast(for: episode)
                let initial = EpisodeRules.initialPosition(progress: episode.progress,
                                                           duration: duration > 0 ? duration : nil,
                                                           skipFirst: podcast?.skipFirst ?? 0,
                                                           skipLast: podcast?.skipLast ?? 0)
                // A second skip can arrive while preparing the downloaded item.
                repeat {
                    let target = pendingLoadSeek ?? initial
                    pendingLoadSeek = nil
                    position = duration > 0 ? min(duration, target) : target
                    let landed = await player.seek(to: timeline.playbackTime(position),
                                                   toleranceBefore: .zero, toleranceAfter: .zero)
                    try Task.checkCancellation()
                    if !landed, !timeline.cuts.isEmpty {
                        restoreOriginal(reason: .seek)
                        return
                    }
                } while pendingLoadSeek != nil
                guard loadedID == episodeID else { return }
                loading = false
                AppLog.playback.notice("Ready at \(Int(initial))s of \(Int(self.duration))s")
                store?.persist()
                updateNowPlaying()
                updateSkipBoundaries(for: episode)
                if let playWhenReady { resume(request: playWhenReady) }
                refreshSilence(deferInitialSwitch: true)
                await updateArtwork(episode)
            } catch is CancellationError { }
            catch {
                guard !Task.isCancelled, player.currentItem === item else { return }
                failLoad(error)
            }
        }
    }
    private func install(_ item: AVPlayerItem) {
        statusObserver = nil
        updateSkipBoundaries(for: nil)
        player.replaceCurrentItem(with: item)
        // AVFoundation can report item status from a background queue.
        statusObserver = item.observe(\.status, options: [.initial, .new]) { @Sendable [weak self] item, _ in
            if item.status == .failed {
                let message = item.error?.localizedDescription ?? "The episode audio could not be played."
                Task { @MainActor in
                    guard self?.player.currentItem === item else { return }
                    if let self, !self.timeline.cuts.isEmpty {
                        self.restoreOriginal(reason: .playbackItem)
                        return
                    }
                    if let self, let episode = self.downloadedStream {
                        self.load(episode, autoplay: self.playing ? .downloadHandoff : self.playWhenReady,
                                  seekTarget: self.position)
                        return
                    }
                    self?.failLoad(AppFailure.message(message))
                }
            }
        }
    }

    private func resetSilence() {
        chapterSkipGuard = ChapterSkipGuard()
        deferredAudio = nil
        trimTask?.cancel()
        originalAsset = nil
        pauses = nil
        timeline = SilenceTimeline()
        preparingSilence = false
        silenceUnavailable = false
        seekGeneration += 1
        seekInProgress = false
    }

    // Only a cache hit may delay first play for composition. Never wait for a decode.
    private func prepareCachedAudio(_ asset: AVURLAsset, episode: Episode, library: AppStore) async throws {
        let level = SilenceLevel.effective(for: episode.podcastID, in: library.defaults)
        guard asset.url.isFileURL, duration > 0, level != .off, !silenceUnavailable else { return }
        let speed = effectiveSpeed
        do {
            guard let ranges = try await SilenceCache.shared.lookup(asset.url, duration: duration) else { return }
            try Task.checkCancellation()
            pauses = ranges
            guard let next = await SilenceAnalysisService.changedTimeline(
                pauses: ranges, level: level, speed: speed, current: timeline
            ) else { return }
            let audio = try await SilenceAnalysisService.composition(url: asset.url, timeline: next, duration: duration)
            try Task.checkCancellation()
            guard originalAsset === asset, episode.localFilename == loadedMediaID,
                  speed == effectiveSpeed, level == SilenceLevel.effective(for: episode.podcastID, in: library.defaults)
            else { return }
            timeline = next
            install(AVPlayerItem(asset: audio))
            AppLog.playback.notice("Starting with cached silence cuts")
        } catch {
            try Task.checkCancellation()
            AppLog.playback.notice("Cached silence preparation unavailable, starting with original audio")
        }
    }

    func refreshSilence(deferInitialSwitch: Bool = false) {
        guard !loading, !loadFailed, let store, let episode = store.current,
              episode.id == loadedID, episode.localFilename == loadedMediaID,
              let asset = originalAsset, duration > 0 else { return }
        let level = SilenceLevel.effective(for: episode.podcastID, in: store.defaults)
        // Keep an in-flight decode when the level or speed changes. Read the
        // latest settings after decoding, before constructing the composition.
        if level != .off, preparingSilence, pauses == nil { return }
        deferredAudio = nil
        let previous = trimTask
        previous?.cancel()
        preparingSilence = false
        if silenceUnavailable && level != .off { return }
        silenceUnavailable = false
        guard level != .off else {
            if !timeline.cuts.isEmpty { switchAudio(asset, to: SilenceTimeline()) }
            return
        }
        let duration = self.duration
        preparingSilence = true
        AppLog.playback.notice("Preparing silence trimming level=\(level.rawValue, privacy: .public) speed=\(self.effectiveSpeed, privacy: .public)")
        trimTask = Task(priority: .utility) { [weak self] in
            do {
                // A cancelled decoder must finish before another preparation starts.
                if let previous { await previous.value }
                try Task.checkCancellation()
                let ranges: [Range<Double>]
                if let cached = self?.pauses { ranges = cached }
                else {
                    if self?.analysingDownload == asset.url, let job = self?.activeAnalysis {
                        await job.value
                        try Task.checkCancellation()
                    }
                    ranges = try await SilenceAnalysisService.cachedAnalysis(asset.url, duration: duration)
                }
                try Task.checkCancellation()
                guard let self, self.originalAsset === asset else { return }
                self.pauses = ranges
                let latest = SilenceLevel.effective(for: episode.podcastID, in: store.defaults)
                AppLog.playback.notice("Building silence timeline level=\(latest.rawValue, privacy: .public) speed=\(self.effectiveSpeed, privacy: .public)")
                let change = await SilenceAnalysisService.changedTimeline(pauses: ranges, level: latest,
                                                                          speed: self.effectiveSpeed, current: self.timeline)
                try Task.checkCancellation()
                guard let next = change else {
                    self.preparingSilence = false
                    return
                }
                let audio: AVAsset
                if next.cuts.isEmpty { audio = asset }
                else { audio = try await SilenceAnalysisService.composition(url: asset.url, timeline: next, duration: duration) }
                try Task.checkCancellation()
                guard self.originalAsset === asset else { return }
                self.preparingSilence = false
                guard episode.localFilename == self.loadedMediaID, store.current?.id == episode.id,
                      !self.loadFailed else { return }
                if deferInitialSwitch && self.playing && self.timeline.cuts.isEmpty {
                    self.deferredAudio = (audio, next)
                    AppLog.playback.notice("Deferring initial silence cuts until pause or seek")
                } else {
                    self.switchAudio(audio, to: next)
                }
            } catch is CancellationError {
                AppLog.playback.notice("Silence preparation cancelled")
            } catch {
                guard !Task.isCancelled, let self, self.originalAsset === asset,
                      self.loadedID == episode.id, self.loadedMediaID == episode.localFilename else { return }
                let reason = error as? SilenceAnalysisService.Failure ?? .decoding
                self.restoreOriginal(reason: reason)
            }
        }
    }

    private func restoreOriginal(reason: SilenceAnalysisService.Failure) {
        trimTask?.cancel()
        preparingSilence = false
        deferredAudio = nil
        silenceUnavailable = true
        AppLog.playback.notice("Trim Silence unavailable reason=\(reason.rawValue, privacy: .public); using original audio")
        if loading, !timeline.cuts.isEmpty, let episode = store?.current, episode.id == loadedID {
            load(episode, autoplay: playWhenReady, preparedAsset: originalAsset, seekTarget: position)
            silenceUnavailable = true
            return
        }
        if let originalAsset, !timeline.cuts.isEmpty {
            let clock = player.currentTime().seconds
            let observed = clock.isFinite ? timeline.original(clock) : .nan
            let bounded = duration > 0 && observed.isFinite ? min(duration, observed) : observed
            position = PlaybackRecovery.restorationPosition(saved: position, observed: bounded,
                                                             preservingSeek: seekInProgress || reason == .seek)
            switchAudio(originalAsset, to: SilenceTimeline(), recovering: true)
        }
    }

    private func beginListening() {
        guard playing, !loading, !seekInProgress, let store, let episode = store.current,
              episode.id == loadedID else { return }
        store.listeningStats.begin(at: player.currentTime().seconds, rate: effectiveSpeed,
                                   id: episode.podcastID, title: store.podcast(for: episode)?.displayTitle ?? episode.title)
    }

    private func finishListening() {
        store?.listeningStats.advance(to: player.currentTime().seconds, timeline: timeline)
        store?.listeningStats.end()
    }

    private func switchAudio(_ asset: AVAsset, to next: SilenceTimeline, recovering: Bool = false,
                             target: Double? = nil) {
        if seekInProgress && !recovering && target == nil {
            deferredAudio = (asset, next)
            AppLog.playback.notice("Deferring audio switch until seek completes")
            return
        }
        let current = player.currentTime().seconds
        if target == nil, !recovering, player.currentItem?.status == .readyToPlay, current.isFinite {
            position = timeline.original(current)
        }
        AppLog.playback.notice("Switching audio with \(next.cuts.count, privacy: .public) silence cuts")
        player.pause()
        finishListening()
        timeline = next
        let item = AVPlayerItem(asset: asset)
        install(item)
        updateSkipBoundaries(for: store?.current)
        seekPlayer(to: target ?? chapterSkipGuard.retryPosition ?? position)
        if playing { player.playImmediately(atRate: Float(effectiveSpeed)) }
    }

    private func failLoad(_ error: Error) {
        guard !loadFailed else { return }
        AppLog.playback.error("Load failed: \((error as NSError).code, privacy: .public)")
        loadTask?.cancel()
        loadFailed = true
        loading = false
        pause()
        startFailed = true
        store?.report(error)
    }
    func toggle() { (playing || (loading && playWhenReady != nil)) ? pause() : resume() }
    func progress(for episode: Episode) -> EpisodePlaybackProgress? {
        guard episode.id == loadedID else { return episode.playbackProgress }
        return EpisodePlaybackProgress(elapsed: position, duration: duration)
    }
    func downloadCompleted(for episode: Episode) {
        guard let store, let local = store.readableAudio(episode) else { return }
        if let duration = episode.duration, duration > 0,
           SilenceLevel.effective(for: episode.podcastID, in: store.defaults) != .off {
            let previous = analysisQueue
            analysisQueue = Task(priority: .utility) { [weak self] in
                await previous?.value
                guard let self, self.originalAsset?.url != local,
                      FileManager.default.isReadableFile(atPath: local.path) else { return }
                self.analysingDownload = local
                let job = Task(priority: .utility) {
                    do {
                        AppLog.playback.notice("Preparing silence cache for download")
                        _ = try await SilenceAnalysisService.cachedAnalysis(local, duration: duration)
                        AppLog.playback.notice("Download silence analysis finished")
                    } catch {
                        AppLog.playback.notice("Download silence analysis unavailable")
                    }
                }
                self.activeAnalysis = job
                await job.value
                self.activeAnalysis = nil
                self.analysingDownload = nil
            }
        }
        guard episode.id == loadedID, player.currentItem != nil, originalAsset?.url != local else { return }
        if playing {
            AppLog.playback.notice("Keeping stream until pause or seek")
            return
        }
        load(episode, autoplay: playWhenReady, seekTarget: loading ? pendingLoadSeek : position)
    }

    private var downloadedStream: Episode? {
        guard loadedMediaID == nil, let store, let episode = store.current,
              episode.id == loadedID, store.readableAudio(episode) != nil else { return nil }
        return episode
    }

    func resume(request: PlaybackRequest = .user) {
        interruption.cancel()
        store?.playbackMessage = nil
        guard !playing else { return }
        startFailed = false
        if let store, store.networkAvailable == false, loadedMediaID == nil, let current = store.current {
            if store.readableAudio(current) != nil { load(current, autoplay: request); return }
            startFailed = true
            do { _ = try store.playbackSource(current) }
            catch { store.playbackMessage = error.localizedDescription }
            return
        }
        if let store, let current = store.current {
            store.preparePlaybackChapters(current, downloadForPlayback: true)
        }
        if loading {
            playWhenReady = request
            store?.widgets.publishPlayback()
            return
        }
        if (loadedID == nil || player.currentItem?.status == .failed || loadFailed), let current = store?.current {
            load(current, autoplay: request)
            return
        }
        guard loadedID != nil else { return }
        playWhenReady = nil
        AppLog.playback.notice("Play at \(Int(self.position))s request=\(request.rawValue, privacy: .public)")
        do {
            if !audioSessionActive {
                try AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
                try AVAudioSession.sharedInstance().setActive(true)
                audioSessionActive = true
            }
            playing = true
            startMonitoring()
            beginListening()
            player.playImmediately(atRate: Float(effectiveSpeed))
            updateNowPlaying()
            store?.widgets.publishPlayback()
        } catch {
            let failure = error as NSError
            let state = switch UIApplication.shared.applicationState {
            case .active: "active"
            case .inactive: "inactive"
            case .background: "background"
            @unknown default: "unknown"
            }
            AppLog.playback.notice("Audio session start failed request=\(request.rawValue, privacy: .public) state=\(state, privacy: .public) domain=\(failure.domain, privacy: .public) code=\(failure.code, privacy: .public)")
            if request.reportsActivationFailure {
                startFailed = true
                store?.report(error)
            }
            updateNowPlaying()
            store?.widgets.publishPlayback()
        }
    }
    static let speeds = [0.75, 1, 1.25, 1.5, 1.75, 2, 2.5, 3]
    var effectiveSpeed: Double {
        if let playbackRateOverride, Self.speeds.contains(playbackRateOverride) { return playbackRateOverride }
        guard let store else { return 1 }
        let local = store.current.map { store.defaults.double(forKey: "speed.\($0.podcastID)") } ?? 0
        let speed = local > 0 ? local : store.defaults.double(forKey: "playback.speed")
        return Self.speeds.contains(speed) ? speed : 1
    }
    func setPlaybackRate(_ rate: Double) {
        guard Self.speeds.contains(rate) else { return }
        finishListening()
        playbackRateOverride = rate
        refreshSilence()
        if playing { player.rate = Float(rate); beginListening() }
        AppLog.playback.notice("Playback rate set to \(rate, privacy: .public)x")
        updateNowPlaying()
    }
    func refreshSpeed() {
        finishListening()
        playbackRateOverride = nil
        refreshSilence()
        if playing { player.rate = Float(effectiveSpeed); beginListening(); updateNowPlaying() }
    }
    private var endTimerEpisode: UUID?
    private(set) var timerLabel = "Off"
    @ObservationIgnored private var timerTask: Task<Void, Never>?
    func setTimer(minutes: Int?, episode: UUID? = nil) {
        timerTask?.cancel()
        endTimerEpisode = episode
        timerLabel = episode == nil ? "Off" : "End of episode"
        guard let minutes else { return }
        timerLabel = "\(minutes) min"
        timerTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(minutes * 60)) } catch { return }
            self?.pause()
            self?.setTimer(minutes: nil)
        }
    }
    func consumeEndTimer(for id: UUID) -> Bool {
        guard endTimerEpisode == id else { return false }
        setTimer(minutes: nil)
        return true
    }
    private func setAdvancing(_ value: Bool) {
        guard advancing != value else { return }
        advancing = value
        updateNowPlaying()
        // Coalesce transient waiting states during a normal seek.
        if value { store?.widgets.publishPlayback() }
    }

    private func startMonitoring() {
        monitor?.cancel()
        recovery = PlaybackRecovery()
        monitor = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                guard let self, self.playing, self.audioSessionActive, !Task.isCancelled else { return }
                self.checkProgress()
            }
        }
    }

    private func checkProgress() {
        guard !loading, !loadFailed, let item = player.currentItem, item.status != .failed,
              loadedID == store?.current?.id else { return }
        let time = player.currentTime().seconds
        let action = recovery.sample(time: time, seeking: seekInProgress,
                                     local: originalAsset != nil, trimmed: !timeline.cuts.isEmpty)
        guard action != .wait else { return }
        if let episode = downloadedStream {
            AppLog.playback.notice("Recovering stalled stream from download")
            load(episode, autoplay: .downloadHandoff, seekTarget: position)
            return
        }
        AppLog.playback.notice("Playback stalled at \(self.position, privacy: .public)s clock=\(time, privacy: .public) seeking=\(self.seekInProgress, privacy: .public) recovery=\(String(describing: action), privacy: .public)")
        setAdvancing(false)
        switch action {
        case .retry:
            finishListening()
            if seekInProgress || originalAsset != nil {
                seekPlayer(to: chapterSkipGuard.retryPosition ?? position)
            } else {
                beginListening()
            }
            player.playImmediately(atRate: Float(effectiveSpeed))
        case .restoreOriginal:
            restoreOriginal(reason: .stall)
        case .pause:
            seekGeneration += 1
            seekInProgress = false
            item.cancelPendingSeeks()
            pause()
            loadFailed = true
            store?.playbackMessage = String(localized: "Playback stalled. Press Play to try again.")
        case .wait: break
        }
    }

    func pause() {
        interruption.cancel()
        pausePlayer()
        deactivateAudioSession()
    }
    private func pausePlayer() {
        pauseAndSave()
        guard !loadFailed else { return }
        if !loading, let episode = downloadedStream {
            load(episode, autoplay: nil, seekTarget: position)
        } else if !seekInProgress, let (audio, next) = deferredAudio {
            deferredAudio = nil
            switchAudio(audio, to: next)
        }
    }
    private func pauseAndSave() {
        monitor?.cancel()
        advancing = false
        store?.cancelStreamPreparation()
        if playing { AppLog.playback.notice("Pause at \(Int(self.position))s") }
        playWhenReady = nil
        player.pause()
        finishListening()
        playing = false
        saveProgress()
        updateNowPlaying()
        store?.widgets.publishPlayback()
    }
    private func deactivateAudioSession() {
        guard audioSessionActive else { return }
        audioSessionActive = false
        do {
            try AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        } catch {
            let failure = error as NSError
            AppLog.playback.notice("Audio session deactivation failed domain=\(failure.domain, privacy: .public) code=\(failure.code, privacy: .public)")
        }
    }
    func stop() {
        interruption.cancel()
        pauseAndSave()
        deactivateAudioSession()
        if loadedID != nil { AppLog.playback.notice("Stop") }
        loadTask?.cancel()
        resetSilence()
        loadedID = nil
        loadedMediaID = nil
        loading = false
        seekInProgress = false
        statusObserver = nil
        updateSkipBoundaries(for: nil)
        player.replaceCurrentItem(with: nil)
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }
    func seek(_ seconds: Double, replayGroup: ChapterGroup? = nil) {
        chapterSkipGuard = ChapterSkipGuard()
        performSeek(seconds, replayGroup: replayGroup)
    }

    private func performSeek(_ seconds: Double, replayGroup: ChapterGroup? = nil) {
        guard seconds.isFinite, loadedID != nil else { return }
        AppLog.playback.notice("Seek \(Int(self.position))s → \(Int(seconds))s\(replayGroup == nil ? "" : " (replay chapter)", privacy: .public)")
        replayIDs = Set(replayGroup?.memberIDs ?? [])
        replayEnd = replayGroup?.end
        let target = max(0, duration > 0 ? min(duration, seconds) : seconds)
        if loading {
            pendingLoadSeek = target
            position = target
            return
        }
        if let episode = downloadedStream {
            load(episode, autoplay: playing ? .downloadHandoff : playWhenReady, seekTarget: target)
            return
        }
        if let (audio, next) = deferredAudio {
            deferredAudio = nil
            switchAudio(audio, to: next, target: target)
            return
        }
        finishListening()
        seekPlayer(to: target)
    }

    private func seekPlayer(to target: Double) {
        seekGeneration += 1
        let generation = seekGeneration
        seekInProgress = true
        recovery.seeking()
        position = target
        setAdvancing(false)
        player.seek(to: timeline.playbackTime(target), toleranceBefore: .zero, toleranceAfter: .zero) {
            [weak self] finished in
            Task { @MainActor in
                guard let self, self.seekGeneration == generation else { return }
                self.seekInProgress = false
                AppLog.playback.notice("Seek completed=\(finished, privacy: .public) target=\(target, privacy: .public) clock=\(self.player.currentTime().seconds, privacy: .public)")
                if !finished, !self.timeline.cuts.isEmpty {
                    self.restoreOriginal(reason: .seek)
                    return
                }
                if let (asset, timeline) = self.deferredAudio {
                    self.deferredAudio = nil
                    self.switchAudio(asset, to: timeline)
                    return
                }
                self.setAdvancing(self.playing && self.player.timeControlStatus == .playing)
                self.beginListening()
                if finished { self.saveProgress(); self.updateNowPlaying() }
            }
        }
    }
    func skipBackward() {
        guard let store else { return }
        seek(position - Double(store.rewindInterval.rawValue))
    }
    func skipForward() {
        guard let store else { return }
        seek(position + Double(store.forwardInterval.rawValue))
    }
    func seek(to chapter: ChapterGroup, in episode: Episode) {
        guard canUseTimeline(for: episode) else { return }
        seek(chapter.start, replayGroup: chapter)
    }
    var canGoToPreviousChapter: Bool {
        guard let episode = store?.current, !loading, !loadFailed, canUseTimeline(for: episode) else { return false }
        return !snapshot(for: episode).included.isEmpty
    }
    var canGoToNextChapter: Bool {
        guard let episode = store?.current, !loading, !loadFailed, canUseTimeline(for: episode) else { return false }
        let data = snapshot(for: episode)
        return EpisodeRules.nextChapter(at: position, chapters: data.chapters, included: data.included) != nil
    }
    private var canSkipCurrentEpisode: Bool {
        guard let current = store?.current, !loading, !loadFailed else { return false }
        return loadedID == current.id
    }
    func previousChapter() {
        guard let episode = store?.current, !loading, !loadFailed, canUseTimeline(for: episode) else { return }
        // Allow another hold while playback advances, unless a different seek intervened.
        let recentStart: Double? = chapterBack.flatMap { back in
            back.generation == seekGeneration && ContinuousClock.now < back.expiry ? back.start : nil
        }
        guard let chapter = EpisodeRules.previousChapter(at: position, chapters: episode.chapters,
                                                        recentStart: recentStart) else { return }
        AppLog.playback.notice("Chapter back to \(chapter.id, privacy: .public)")
        seek(chapter.start)
        chapterBack = (seekGeneration, chapter.start, .now.advanced(by: .seconds(3)))
    }
    func nextChapter() {
        guard let episode = store?.current, !loading, !loadFailed, canUseTimeline(for: episode),
              let action = EpisodeRules.nextChapter(at: position, chapters: episode.chapters) else { return }
        switch action {
        case .seek(let chapter):
            AppLog.playback.notice("Next chapter: \(chapter.id, privacy: .public)")
            seek(chapter.start)
        case .complete:
            AppLog.playback.notice("Complete from final selected chapter")
            store?.completeCurrent()
        }
    }
    func canUseTimeline(for episode: Episode) -> Bool {
        loadedID == episode.id && loadedMediaID != nil &&
            loadedMediaID == episode.localFilename && loadedMediaID == episode.analysisMediaID
    }
    func currentChapterTitle(for episode: Episode) -> String? {
        guard canUseTimeline(for: episode) else { return nil }
        let title = ChapterGroup.current(in: snapshot(for: episode).groups, at: position)?.displayTitle
        return title.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
    }
    func displayTitle(for episode: Episode) -> String {
        guard store?.showChapterTitle == true else { return episode.title }
        return currentChapterTitle(for: episode) ?? episode.title
    }
    private func snapshot(for episode: Episode) -> ChapterSnapshot {
        if let chapterSnapshot, chapterSnapshot.episodeID == episode.id { return chapterSnapshot }
        return ChapterSnapshot(episode)
    }

    private func observeChapterMetadata() {
        guard let store else { return }
        chapterSnapshot = withObservationTracking {
            guard let episode = store.current else { return nil }
            _ = episode.analysisMediaID
            _ = episode.localFilename
            return ChapterSnapshot(episode)
        } onChange: { [weak self] in
            // SwiftData mutations are main-actor owned. Never use old selections
            // between the will-change notification and the deferred rebuild.
            MainActor.assumeIsolated { self?.chapterSnapshot = nil }
            Task { @MainActor in
                guard let self else { return }
                self.observeChapterMetadata()
                self.updateSkipBoundaries(for: self.store?.current)
                self.refreshDisplayedTitleIfNeeded()
            }
        }
    }
    private func refreshDisplayedTitleIfNeeded() {
        guard let store, store.showChapterTitle, let episode = store.current,
              MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPMediaItemPropertyTitle] as? String != displayTitle(for: episode)
        else { return }
        updateNowPlaying()
    }
    func canSeekFromShortcut(_ episode: Episode) -> Bool {
        loadedID == episode.id && !loading && !loadFailed
    }
    func canSeekTranscript(for episode: Episode) -> Bool {
        !loading && !loadFailed && player.currentItem != nil && loadedID == episode.id && loadedMediaID != nil &&
            loadedMediaID == episode.localFilename && loadedMediaID == episode.savedTranscriptMediaID
    }
    private func tick(_ seconds: Double) {
        guard !loading, !loadFailed, player.currentItem != nil, !seekInProgress, let loadedID, let episode = store?.current, episode.id == loadedID,
              seconds.isFinite else { return }
        position = chapterSkipGuard.observe(max(0, seconds))
        if let replayEnd, position >= replayEnd {
            replayIDs.removeAll()
            self.replayEnd = nil
        }
        guard playing else { refreshDisplayedTitleIfNeeded(); return }
        let boundary = EpisodeRules.completionBoundary(duration: duration, skipLast: store?.podcast(for: episode)?.skipLast ?? 0)
        if duration > 0, position >= boundary {
            AppLog.playback.notice("Reached end boundary at \(Int(self.position))s")
            store?.completeCurrent()
            return
        }
        if skipDeselectedChapter(in: episode) { return }
        refreshDisplayedTitleIfNeeded()
        if abs(position - lastSaved) >= 5 { saveProgress(); updateNowPlaying() }
    }
    private func skipBoundaryReached() {
        guard !loading, !loadFailed, player.currentItem != nil, !seekInProgress, let loadedID, let episode = store?.current, episode.id == loadedID else { return }
        let seconds = timeline.original(player.currentTime().seconds)
        guard seconds.isFinite else { return }
        position = chapterSkipGuard.observe(max(0, seconds))
        skipDeselectedChapter(in: episode)
    }
    @discardableResult private func skipDeselectedChapter(in episode: Episode) -> Bool {
        guard playing, canUseTimeline(for: episode),
              let skip = EpisodeRules.chapterSkip(at: position, chapters: snapshot(for: episode).chapters, bypassIDs: replayIDs)
        else { return false }
        let end = EpisodeRules.completionBoundary(duration: duration, skipLast: store?.podcast(for: episode)?.skipLast ?? 0)
        if let target = skip.target, duration <= 0 || target < end {
            guard let destination = chapterSkipGuard.request(target) else { return false }
            AppLog.playback.notice("Auto-skip \(skip.chapter.id, privacy: .public) (\(String(describing: skip.chapter.kind), privacy: .public)) → \(Int(target))s")
            performSeek(destination)
        } else {
            AppLog.playback.notice("Auto-skip \(skip.chapter.id, privacy: .public) (\(String(describing: skip.chapter.kind), privacy: .public)) completes episode")
            store?.completeCurrent()
        }
        return true
    }
    private func updateSkipBoundaries(for episode: Episode?) {
        let times = episode.map { canUseTimeline(for: $0) ? snapshot(for: $0).boundaries : [] } ?? []
        guard times != skipBoundaryTimes else { return }
        if let skipBoundaryObserver { player.removeTimeObserver(skipBoundaryObserver) }
        skipBoundaryObserver = nil
        skipBoundaryTimes = times
        guard !times.isEmpty else { return }
        skipBoundaryObserver = player.addBoundaryTimeObserver(
            forTimes: times.map { NSValue(time: timeline.playbackTime($0, rounding: .up)) }, queue: .main) {
            [weak self] in
            Task { @MainActor in self?.skipBoundaryReached() }
        }
    }
    private func saveProgress() {
        guard let current = store?.current, current.id == loadedID else { return }
        if playing || current.progress != position { current.lastActivity = .now }
        current.progress = position
        lastSaved = position
        store?.persist()
    }
    func refreshNowPlaying(reloadArtwork: Bool = false) {
        guard let current = store?.current else { return }
        if reloadArtwork {
            MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPMediaItemPropertyArtwork] = nil
            Task { await updateArtwork(current) }
        }
        updateNowPlaying()
    }
    private func updateNowPlaying() {
        guard let current = store?.current else { return }
        var info = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
        info[MPMediaItemPropertyTitle] = displayTitle(for: current)
        info[MPMediaItemPropertyArtist] = store?.podcast(for: current)?.displayTitle ?? Branding.name
        info[MPMediaItemPropertyPlaybackDuration] = duration
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = position
        info[MPNowPlayingInfoPropertyPlaybackRate] = advancing ? effectiveSpeed : 0
        info[MPNowPlayingInfoPropertyDefaultPlaybackRate] = effectiveSpeed
        info[MPNowPlayingInfoPropertyMediaType] = MPNowPlayingInfoMediaType.audio.rawValue
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        store?.widgets.setNeedsPublish()
    }
    private func updateArtwork(_ episode: Episode) async {
        guard let raw = store?.podcast(for: episode)?.displayArtworkURL, let url = URL(string: raw) else { return }
        guard let image = await ArtworkCache.shared.image(for: url, pixelSize: 512),
              loadedID == episode.id, store?.podcast(for: episode)?.displayArtworkURL == raw else { return }
        var info = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
        // MediaPlayer renders artwork on its own queue, so the handler must not be main-actor isolated.
        info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: image.size) { @Sendable _ in image }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
    private func configureRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        // MediaPlayer may invoke command handlers off the main thread, so they only hop to the main actor.
        center.playCommand.addTarget { @Sendable [weak self] _ in Task { @MainActor in self?.resume() }; return .success }
        center.pauseCommand.addTarget { @Sendable [weak self] _ in Task { @MainActor in self?.pause() }; return .success }
        center.togglePlayPauseCommand.addTarget { @Sendable [weak self] _ in Task { @MainActor in self?.toggle() }; return .success }
        center.nextTrackCommand.addTarget { @Sendable [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if self.headphoneControls == .skipBackAndForward { self.skipForward() }
                else { self.nextChapter() }
            }
            return .success
        }
        center.previousTrackCommand.addTarget { @Sendable [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if self.headphoneControls == .skipBackAndForward { self.skipBackward() }
                else { self.previousChapter() }
            }
            return .success
        }
        refreshRemoteSkipIntervals()
        center.skipBackwardCommand.addTarget { @Sendable [weak self] _ in Task { @MainActor in self?.skipBackward() }; return .success }
        center.skipForwardCommand.addTarget { @Sendable [weak self] _ in Task { @MainActor in self?.skipForward() }; return .success }
        let speeds = Self.speeds
        center.changePlaybackRateCommand.supportedPlaybackRates = speeds.map { NSNumber(value: $0) }
        center.changePlaybackRateCommand.addTarget { @Sendable [weak self] event in
            guard let event = event as? MPChangePlaybackRateCommandEvent,
                  speeds.contains(Double(event.playbackRate)) else { return .commandFailed }
            let rate = Double(event.playbackRate)
            Task { @MainActor in self?.setPlaybackRate(rate) }
            return .success
        }
        center.changePlaybackPositionCommand.addTarget { @Sendable [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let position = event.positionTime
            Task { @MainActor in self?.seek(position) }
            return .success
        }
        observeRemoteChapterAvailability()
    }
    func refreshRemoteSkipIntervals() {
        guard let store else { return }
        let center = MPRemoteCommandCenter.shared()
        center.skipBackwardCommand.preferredIntervals = [NSNumber(value: store.rewindInterval.rawValue)]
        center.skipForwardCommand.preferredIntervals = [NSNumber(value: store.forwardInterval.rawValue)]
    }
    private var remoteSettingsRevision = 0
    func refreshRemoteCommandAvailability() {
        remoteSettingsRevision &+= 1
        updateRemoteCommands()
    }
    private func observeRemoteChapterAvailability() {
        withObservationTracking {
            _ = remoteSettingsRevision
            updateRemoteCommands()
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observeRemoteChapterAvailability() }
        }
    }
    private func updateRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        let skip = headphoneControls == .skipBackAndForward
        let previous = skip ? canSkipCurrentEpisode : canGoToPreviousChapter
        let next = skip ? canSkipCurrentEpisode : canGoToNextChapter
        if center.previousTrackCommand.isEnabled != previous { center.previousTrackCommand.isEnabled = previous }
        if center.nextTrackCommand.isEnabled != next { center.nextTrackCommand.isEnabled = next }
    }
    private func observeAudioSession() {
        notifications.append(NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification,
                                                                    object: nil, queue: .main) { [weak self] note in
            let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt)
                .flatMap(AVAudioSession.InterruptionType.init(rawValue:))
            let options = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            Task { @MainActor in
                guard let self, let type else { return }
                switch type {
                case .began:
                    AppLog.playback.notice("Audio interruption began playing=\(self.playing, privacy: .public)")
                    let wasPlaying = self.playing || self.playWhenReady == .downloadHandoff
                    self.interruption.begin(playing: wasPlaying ? self.loadedID : nil)
                    self.audioSessionActive = false
                    self.pausePlayer()
                case .ended:
                    let allowed = AVAudioSession.InterruptionOptions(rawValue: options).contains(.shouldResume)
                    let request = self.interruption.end(shouldResume: allowed, current: self.store?.current?.id)
                    AppLog.playback.notice("Audio interruption ended allowed=\(allowed, privacy: .public) resume=\(request != nil, privacy: .public)")
                    if let request { self.resume(request: request) }
                @unknown default:
                    self.interruption.cancel()
                }
            }
        })
        notifications.append(NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification,
                                                                    object: nil, queue: .main) { [weak self] note in
            let reason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            if reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue {
                AppLog.playback.notice("Audio route lost; pausing")
                Task { @MainActor in self?.pause() }
            }
        })
        notifications.append(NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime,
                                                                    object: nil, queue: .main) { [weak self] note in
            guard let item = note.object as? AVPlayerItem else { return }
            Task { @MainActor in
                guard item === self?.player.currentItem, self?.playing == true else { return }
                self?.store?.completeCurrent()
            }
        })
    }
}
