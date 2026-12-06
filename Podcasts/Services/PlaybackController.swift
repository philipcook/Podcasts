import AVFoundation
import MediaPlayer
import Observation
import UIKit

@Observable @MainActor final class PlaybackController {
    private(set) var playing = false
    private(set) var position: Double = 0
    private(set) var duration: Double = 0
    private(set) var loading = false
    @ObservationIgnored private weak var store: AppStore?
    @ObservationIgnored private let player = AVPlayer()
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var statusObserver: NSKeyValueObservation?
    @ObservationIgnored private var notifications: [NSObjectProtocol] = []
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var loadedID: UUID?
    @ObservationIgnored private var usesAnalyzedAudio = false
    @ObservationIgnored private var bypassChapterID: String?
    @ObservationIgnored private var seekInProgress = false
    @ObservationIgnored private var lastSaved: Double = 0
    @ObservationIgnored private var interruptionWasPlaying = false

    init(store: AppStore) {
        self.store = store
        player.automaticallyWaitsToMinimizeStalling = true
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main) {
            [weak self] time in
            Task { @MainActor in self?.tick(time.seconds) }
        }
        observeAudioSession()
        configureRemoteCommands()
    }
    deinit {
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        notifications.forEach(NotificationCenter.default.removeObserver)
        loadTask?.cancel()
    }
    private var playWhenReady = false
    private var loadFailed = false
    func restore() {
        guard loadedID == nil else { return }
        if let episode = store?.current { load(episode, autoplay: false) }
    }
    func load(_ episode: Episode, autoplay: Bool) {
        loadTask?.cancel()
        loadedID = episode.id
        playWhenReady = autoplay
        loadFailed = false
        loading = true
        bypassChapterID = nil
        position = episode.progress
        duration = episode.duration ?? 0
        lastSaved = position
        let local = store?.audioURL(episode)
        let source = local ?? URL(string: episode.enclosureURL)
        usesAnalyzedAudio = local != nil && episode.analysisMediaID == episode.localFilename
        guard let source else {
            loading = false
            store?.report(AppFailure.message("The episode audio URL is invalid."))
            return
        }
        let asset = AVURLAsset(url: source)
        let item = AVPlayerItem(asset: asset)
        let episodeID = episode.id
        player.replaceCurrentItem(with: item)
        statusObserver = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            if item.status == .failed {
                let message = item.error?.localizedDescription ?? "The episode audio could not be played."
                Task { @MainActor in
                    guard self?.player.currentItem === item else { return }
                    self?.loading = false
                    self?.pause()
                    self?.store?.report(AppFailure.message(message))
                }
            }
        }
        loadTask = Task {
            do {
                let measured = try await asset.load(.duration).seconds
                try Task.checkCancellation()
                guard loadedID == episodeID else { return }
                if measured.isFinite, measured > 0 {
                    duration = measured
                    episode.duration = measured
                }
                let podcast = store?.podcast(for: episode)
                let initial = EpisodeRules.initialPosition(progress: episode.progress,
                                                           duration: duration > 0 ? duration : nil,
                                                           skipFirst: podcast?.skipFirst ?? 0,
                                                           skipLast: podcast?.skipLast ?? 0)
                await player.seek(to: CMTime(seconds: initial, preferredTimescale: 600),
                                  toleranceBefore: .zero, toleranceAfter: .zero)
                try Task.checkCancellation()
                guard loadedID == episodeID else { return }
                position = initial
                loading = false
                store?.persist()
                updateNowPlaying()
                if playWhenReady { resume() }
                await updateArtwork(episode)
            } catch is CancellationError { }
            catch {
                guard loadedID == episodeID else { return }
                loading = false
                playing = false
                loadFailed = true
                store?.report(error)
            }
        }
    }
    func toggle() { (playing || (loading && playWhenReady)) ? pause() : resume() }
    func progress(for episode: Episode) -> EpisodePlaybackProgress? {
        guard episode.id == loadedID else { return episode.playbackProgress }
        return EpisodePlaybackProgress(elapsed: position, duration: duration)
    }
    func canSwitchToDownload(_ episode: Episode) -> Bool {
        guard episode.id == loadedID, let local = store?.audioURL(episode),
              let asset = player.currentItem?.asset as? AVURLAsset else { return false }
        return asset.url != local
    }
    func switchToDownload(_ episode: Episode) {
        guard canSwitchToDownload(episode) else { return }
        let autoplay = playing
        pause()
        load(episode, autoplay: autoplay)
    }
    func resume() {
        if loading { playWhenReady = true; return }
        if (loadedID == nil || player.currentItem?.status == .failed || loadFailed), let current = store?.current { load(current, autoplay: true); return }
        guard loadedID != nil else { return }
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
            try AVAudioSession.sharedInstance().setActive(true)
            playing = true
            player.play()
            updateNowPlaying()
        } catch { store?.report(error) }
    }
    func pause() {
        playWhenReady = false
        player.pause()
        playing = false
        saveProgress()
        updateNowPlaying()
    }
    func stop() {
        pause()
        loadTask?.cancel()
        loadedID = nil
        loading = false
        seekInProgress = false
        statusObserver = nil
        player.replaceCurrentItem(with: nil)
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }
    func seek(_ seconds: Double, replayChapter: Chapter? = nil) {
        guard seconds.isFinite, loadedID != nil else { return }
        bypassChapterID = replayChapter?.id
        let target = max(0, duration > 0 ? min(duration, seconds) : seconds)
        let id = loadedID
        seekInProgress = true
        position = target
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) {
            [weak self] finished in
            Task { @MainActor in
                guard self?.loadedID == id else { return }
                self?.seekInProgress = false
                if finished { self?.saveProgress(); self?.updateNowPlaying() }
            }
        }
    }
    func skip(_ offset: Double) { seek(position + offset) }
    func seek(to chapter: Chapter, in episode: Episode) {
        guard canUseTimeline(for: episode) else { return }
        seek(chapter.start, replayChapter: chapter.kind == .content ? nil : chapter)
    }
    func previousChapter() {
        guard let episode = store?.current, canUseTimeline(for: episode),
              let chapter = EpisodeRules.previousChapter(at: position, chapters: episode.chapters) else { return }
        seek(to: chapter, in: episode)
    }
    func next() { store?.completeCurrent() }
    func canUseTimeline(for episode: Episode) -> Bool {
        usesAnalyzedAudio && loadedID == episode.id &&
            episode.localFilename != nil && episode.localFilename == episode.analysisMediaID
    }
    func analysisUpdated() {
        guard let current = store?.current else { return }
        usesAnalyzedAudio = store?.audioURL(current) != nil && current.analysisMediaID == current.localFilename
        // A stream opened before download completion must not acquire local-audio timestamps.
        if player.currentItem?.asset is AVURLAsset,
           let asset = player.currentItem?.asset as? AVURLAsset,
           asset.url != store?.audioURL(current) { usesAnalyzedAudio = false }
    }
    private func tick(_ seconds: Double) {
        guard !loading, !seekInProgress, let loadedID, let episode = store?.current, episode.id == loadedID,
              seconds.isFinite else { return }
        position = max(0, seconds)
        if let bypassChapterID, let chapter = episode.chapters.first(where: { $0.id == bypassChapterID }),
           position >= chapter.end { self.bypassChapterID = nil }
        guard playing else { return }
        let boundary = EpisodeRules.completionBoundary(duration: duration, skipLast: store?.podcast(for: episode)?.skipLast ?? 0)
        if duration > 0, position >= boundary {
            next()
            return
        }
        if canUseTimeline(for: episode),
           let chapter = EpisodeRules.excludedChapter(at: position, chapters: episode.chapters,
                                                      skipAds: store?.podcast(for: episode)?.skipAds ?? true,
                                                      bypassID: bypassChapterID) {
            seek(chapter.end)
            return
        }
        if abs(position - lastSaved) >= 5 { saveProgress(); updateNowPlaying() }
    }
    private func saveProgress() {
        guard let current = store?.current, current.id == loadedID else { return }
        if playing || current.progress != position { current.lastActivity = .now }
        current.progress = position
        lastSaved = position
        store?.persist()
    }
    private func updateNowPlaying() {
        guard let current = store?.current else { return }
        var info = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
        info[MPMediaItemPropertyTitle] = current.title
        info[MPMediaItemPropertyArtist] = store?.podcast(for: current)?.title ?? Branding.name
        info[MPMediaItemPropertyPlaybackDuration] = duration
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = position
        info[MPNowPlayingInfoPropertyPlaybackRate] = playing ? 1 : 0
        info[MPNowPlayingInfoPropertyMediaType] = MPNowPlayingInfoMediaType.audio.rawValue
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
    private func updateArtwork(_ episode: Episode) async {
        guard let raw = store?.podcast(for: episode)?.artworkURL, let url = URL(string: raw) else { return }
        do {
            let (data, _) = try await FeedService.fetchData(url)
            guard loadedID == episode.id, let image = UIImage(data: data) else { return }
            var info = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
            MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        } catch is CancellationError { }
        catch { store?.report(AppFailure.message("Lock-screen artwork: \(error.localizedDescription)")) }
    }
    private func configureRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [weak self] _ in Task { @MainActor in self?.resume() }; return .success }
        center.pauseCommand.addTarget { [weak self] _ in Task { @MainActor in self?.pause() }; return .success }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in Task { @MainActor in self?.toggle() }; return .success }
        center.nextTrackCommand.addTarget { [weak self] _ in Task { @MainActor in self?.next() }; return .success }
        center.skipBackwardCommand.preferredIntervals = [30]
        center.skipForwardCommand.preferredIntervals = [60]
        center.skipBackwardCommand.addTarget { [weak self] _ in Task { @MainActor in self?.skip(-30) }; return .success }
        center.skipForwardCommand.addTarget { [weak self] _ in Task { @MainActor in self?.skip(60) }; return .success }
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            Task { @MainActor in self?.seek(event.positionTime) }
            return .success
        }
    }
    private func observeAudioSession() {
        notifications.append(NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification,
                                                                    object: nil, queue: .main) { [weak self] note in
            let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt)
                .flatMap(AVAudioSession.InterruptionType.init(rawValue:))
            let options = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            Task { @MainActor in
                guard let self else { return }
                if type == .began { self.interruptionWasPlaying = self.playing; self.pause() }
                else if AVAudioSession.InterruptionOptions(rawValue: options).contains(.shouldResume), self.interruptionWasPlaying { self.resume() }
            }
        })
        notifications.append(NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification,
                                                                    object: nil, queue: .main) { [weak self] note in
            let reason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            if reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue {
                Task { @MainActor in self?.pause() }
            }
        })
        notifications.append(NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime,
                                                                    object: nil, queue: .main) { [weak self] note in
            guard let item = note.object as? AVPlayerItem else { return }
            Task { @MainActor in
                guard item === self?.player.currentItem, self?.playing == true else { return }
                self?.next()
            }
        })
    }
}
