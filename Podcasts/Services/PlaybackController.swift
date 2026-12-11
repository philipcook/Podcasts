import OSLog
import AVFoundation
import MediaPlayer
import Observation
import UIKit

@Observable @MainActor final class PlaybackController {
    private(set) var playing = false { didSet { updateHomeScreenShortcut() } }
    private(set) var position: Double = 0
    private(set) var duration: Double = 0
    private(set) var loading = false { didSet { updateHomeScreenShortcut() } }
    private(set) var startFailed = false
    var hasStartedPlayback: Bool { playing && hasPlayedCurrentItem }
    var isStarting: Bool { (loading && playWhenReady) || (playing && !hasPlayedCurrentItem) }
    private var hasPlayedCurrentItem = false
    @ObservationIgnored private weak var store: AppStore?
    @ObservationIgnored private let player = AVPlayer()
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var skipBoundaryObserver: Any?
    @ObservationIgnored private var skipBoundaryTimes: [Double] = []
    @ObservationIgnored private var statusObserver: NSKeyValueObservation?
    @ObservationIgnored private var playbackObserver: NSKeyValueObservation?
    @ObservationIgnored private var notifications: [NSObjectProtocol] = []
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    private var loadedID: UUID?
    private var loadedMediaID: String?
    @ObservationIgnored private var replayIDs: Set<Chapter.ID> = []
    @ObservationIgnored private var replayEnd: Double?
    @ObservationIgnored private var seekInProgress = false
    @ObservationIgnored private var lastSaved: Double = 0
    @ObservationIgnored private var interruptionWasPlaying = false
    @ObservationIgnored private var audioSessionActive = false
    @ObservationIgnored private var playbackRateOverride: Double?

    init(store: AppStore) {
        self.store = store
        player.automaticallyWaitsToMinimizeStalling = true
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main) {
            [weak self] time in
            Task { @MainActor in self?.tick(time.seconds) }
        }
        playbackObserver = player.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
            guard player.timeControlStatus == .playing, let item = player.currentItem else { return }
            Task { @MainActor in
                guard let self, self.playing, self.player.currentItem === item else { return }
                self.hasPlayedCurrentItem = true
            }
        }
        observeAudioSession()
        configureRemoteCommands()
        observeChapterMetadata()
    }
    deinit {
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        if let skipBoundaryObserver { player.removeTimeObserver(skipBoundaryObserver) }
        notifications.forEach(NotificationCenter.default.removeObserver)
        loadTask?.cancel()
    }
    private var playWhenReady = false { didSet { updateHomeScreenShortcut() } }
    private func updateHomeScreenShortcut() {
        guard let store, AppDelegate.store === store else { return }
        HomeScreenSceneDelegate.updateShortcut(playing: playing || (loading && playWhenReady))
    }
    private var loadFailed = false
    func restore() {
        guard loadedID == nil else { return }
        guard let store, let episode = store.current else { return }
        if store.readableAudio(episode) != nil {
            load(episode, autoplay: false)
        } else {
            position = episode.progress
            duration = episode.duration ?? 0
            updateNowPlaying()
        }
    }
    func load(_ episode: Episode, autoplay: Bool, preparedAsset: AVURLAsset? = nil) {
        loadTask?.cancel()
        if loadedID != episode.id { playbackRateOverride = nil }
        AppLog.playback.notice("Load \(episode.id.uuidString, privacy: .public) autoplay=\(autoplay) progress=\(Int(episode.progress))s local=\(episode.localFilename != nil)")
        if let endTimerEpisode, endTimerEpisode != episode.id { setTimer(minutes: nil) }
        loadedID = episode.id
        playWhenReady = autoplay
        loadFailed = false
        startFailed = false
        hasPlayedCurrentItem = false
        loading = true
        replayIDs = []
        replayEnd = nil
        position = episode.progress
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
            playWhenReady = false
            loadFailed = true
            startFailed = true
            library.playbackMessage = error.localizedDescription
            return
        }
        loadedMediaID = asset.url.isFileURL ? episode.localFilename : nil
        let item = AVPlayerItem(asset: asset)
        let episodeID = episode.id
        player.replaceCurrentItem(with: item)
        statusObserver = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            if item.status == .failed {
                let message = item.error?.localizedDescription ?? "The episode audio could not be played."
                Task { @MainActor in
                    guard self?.player.currentItem === item else { return }
                    self?.failLoad(AppFailure.message(message))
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
                AppLog.playback.notice("Ready at \(Int(initial))s of \(Int(self.duration))s")
                store?.persist()
                updateNowPlaying()
                updateSkipBoundaries(for: episode)
                if playWhenReady { resume() }
                await updateArtwork(episode)
            } catch is CancellationError { }
            catch {
                guard !Task.isCancelled, player.currentItem === item else { return }
                failLoad(error)
            }
        }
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
    func toggle() { (playing || (loading && playWhenReady)) ? pause() : resume() }
    func progress(for episode: Episode) -> EpisodePlaybackProgress? {
        guard episode.id == loadedID else { return episode.playbackProgress }
        return EpisodePlaybackProgress(elapsed: position, duration: duration)
    }
    func downloadCompleted(for episode: Episode) {
        guard episode.id == loadedID, let local = store?.audioURL(episode),
              let asset = player.currentItem?.asset as? AVURLAsset, asset.url != local else { return }
        let autoplay = playing || (loading && playWhenReady)
        pause()
        load(episode, autoplay: autoplay)
    }
    func resume() {
        store?.playbackMessage = nil
        guard !playing else { return }
        startFailed = false
        if let store, store.networkAvailable == false, loadedMediaID == nil, let current = store.current {
            if store.readableAudio(current) != nil { load(current, autoplay: true); return }
            startFailed = true
            do { _ = try store.playbackSource(current) }
            catch { store.playbackMessage = error.localizedDescription }
            return
        }
        if loading { playWhenReady = true; return }
        if (loadedID == nil || player.currentItem?.status == .failed || loadFailed), let current = store?.current { load(current, autoplay: true); return }
        guard loadedID != nil else { return }
        playWhenReady = false
        AppLog.playback.notice("Play at \(Int(self.position))s")
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
            try AVAudioSession.sharedInstance().setActive(true)
            audioSessionActive = true
            playing = true
            player.playImmediately(atRate: Float(effectiveSpeed))
            updateNowPlaying()
        } catch {
            startFailed = true
            store?.report(error)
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
        playbackRateOverride = rate
        if playing { player.rate = Float(rate) }
        AppLog.playback.notice("Playback rate set to \(rate, privacy: .public)x")
        updateNowPlaying()
    }
    func refreshSpeed() {
        playbackRateOverride = nil
        if playing { player.rate = Float(effectiveSpeed); updateNowPlaying() }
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
    func pause() {
        store?.cancelStreamPreparation()
        if playing { AppLog.playback.notice("Pause at \(Int(self.position))s") }
        playWhenReady = false
        player.pause()
        playing = false
        saveProgress()
        updateNowPlaying()
        if audioSessionActive {
            do {
                try AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
                audioSessionActive = false
            } catch { store?.report(error) }
        }
    }
    func stop() {
        pause()
        if loadedID != nil { AppLog.playback.notice("Stop") }
        loadTask?.cancel()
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
        guard seconds.isFinite, loadedID != nil else { return }
        AppLog.playback.notice("Seek \(Int(self.position))s → \(Int(seconds))s\(replayGroup == nil ? "" : " (replay chapter)", privacy: .public)")
        replayIDs = Set(replayGroup?.memberIDs ?? [])
        replayEnd = replayGroup?.end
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
        return EpisodeRules.previousChapter(at: position, chapters: episode.chapters) != nil
    }
    var canGoToNextChapter: Bool {
        guard let episode = store?.current, !loading, !loadFailed, canUseTimeline(for: episode) else { return false }
        return EpisodeRules.nextChapter(at: position, chapters: episode.chapters) != nil
    }
    private var canSkipCurrentEpisode: Bool {
        guard let current = store?.current, !loading, !loadFailed else { return false }
        return loadedID == current.id
    }
    func previousChapter() {
        guard let episode = store?.current, !loading, !loadFailed, canUseTimeline(for: episode),
              let chapter = EpisodeRules.previousChapter(at: position, chapters: episode.chapters) else { return }
        AppLog.playback.notice("Previous chapter: \(chapter.id, privacy: .public)")
        seek(chapter.start)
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
        let title = ChapterGroup.current(in: ChapterGroup.groups(for: episode.chapters), at: position)?.displayTitle
        return title.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
    }
    func displayTitle(for episode: Episode) -> String {
        guard store?.showChapterTitle == true else { return episode.title }
        return currentChapterTitle(for: episode) ?? episode.title
    }
    private func observeChapterMetadata() {
        guard let store else { return }
        withObservationTracking {
            if let episode = store.current {
                _ = episode.chapters
                _ = episode.analysisMediaID
                _ = episode.localFilename
            }
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.observeChapterMetadata()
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
        loadedID == episode.id && loadedMediaID != nil &&
            loadedMediaID == episode.localFilename && loadedMediaID == episode.savedTranscriptMediaID
    }
    private func tick(_ seconds: Double) {
        guard !loading, !loadFailed, player.currentItem != nil, !seekInProgress, let loadedID, let episode = store?.current, episode.id == loadedID,
              seconds.isFinite else { return }
        position = max(0, seconds)
        updateSkipBoundaries(for: episode)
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
        let seconds = player.currentTime().seconds
        guard seconds.isFinite else { return }
        position = max(0, seconds)
        skipDeselectedChapter(in: episode)
    }
    @discardableResult private func skipDeselectedChapter(in episode: Episode) -> Bool {
        guard playing, canUseTimeline(for: episode),
              let skip = EpisodeRules.chapterSkip(at: position, chapters: episode.chapters, bypassIDs: replayIDs)
        else { return false }
        let end = EpisodeRules.completionBoundary(duration: duration, skipLast: store?.podcast(for: episode)?.skipLast ?? 0)
        if let target = skip.target, duration <= 0 || target < end {
            AppLog.playback.notice("Auto-skip \(skip.chapter.id, privacy: .public) (\(String(describing: skip.chapter.kind), privacy: .public)) → \(Int(target))s")
            seek(target)
        } else {
            AppLog.playback.notice("Auto-skip \(skip.chapter.id, privacy: .public) (\(String(describing: skip.chapter.kind), privacy: .public)) completes episode")
            store?.completeCurrent()
        }
        return true
    }
    private func updateSkipBoundaries(for episode: Episode?) {
        let times = episode.map { canUseTimeline(for: $0) ? EpisodeRules.skipBoundaries(chapters: $0.chapters) : [] } ?? []
        guard times != skipBoundaryTimes else { return }
        if let skipBoundaryObserver { player.removeTimeObserver(skipBoundaryObserver) }
        skipBoundaryObserver = nil
        skipBoundaryTimes = times
        guard !times.isEmpty else { return }
        skipBoundaryObserver = player.addBoundaryTimeObserver(
            forTimes: times.map { NSValue(time: CMTime(seconds: $0, preferredTimescale: 600)) }, queue: .main) {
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
    func refreshNowPlaying() {
        guard store?.current != nil else { return }
        updateNowPlaying()
    }
    private func updateNowPlaying() {
        guard let current = store?.current else { return }
        var info = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
        info[MPMediaItemPropertyTitle] = displayTitle(for: current)
        info[MPMediaItemPropertyArtist] = store?.podcast(for: current)?.title ?? Branding.name
        info[MPMediaItemPropertyPlaybackDuration] = duration
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = position
        info[MPNowPlayingInfoPropertyPlaybackRate] = playing ? effectiveSpeed : 0
        info[MPNowPlayingInfoPropertyDefaultPlaybackRate] = effectiveSpeed
        info[MPNowPlayingInfoPropertyMediaType] = MPNowPlayingInfoMediaType.audio.rawValue
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        store?.widgets.setNeedsPublish()
    }
    private func updateArtwork(_ episode: Episode) async {
        guard let raw = store?.podcast(for: episode)?.artworkURL, let url = URL(string: raw) else { return }
        guard let image = await ArtworkCache.shared.image(for: url, pixelSize: 512),
              loadedID == episode.id else { return }
        var info = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
        info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
    private func configureRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [weak self] _ in Task { @MainActor in self?.resume() }; return .success }
        center.pauseCommand.addTarget { [weak self] _ in Task { @MainActor in self?.pause() }; return .success }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in Task { @MainActor in self?.toggle() }; return .success }
        center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if HeadphoneControls.current == .skipBackAndForward { self.skipForward() }
                else { self.nextChapter() }
            }
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if HeadphoneControls.current == .skipBackAndForward { self.skipBackward() }
                else { self.previousChapter() }
            }
            return .success
        }
        refreshRemoteSkipIntervals()
        center.skipBackwardCommand.addTarget { [weak self] _ in Task { @MainActor in self?.skipBackward() }; return .success }
        center.skipForwardCommand.addTarget { [weak self] _ in Task { @MainActor in self?.skipForward() }; return .success }
        center.changePlaybackRateCommand.supportedPlaybackRates = Self.speeds.map { NSNumber(value: $0) }
        center.changePlaybackRateCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackRateCommandEvent,
                  Self.speeds.contains(Double(event.playbackRate)) else { return .commandFailed }
            let rate = Double(event.playbackRate)
            Task { @MainActor in self?.setPlaybackRate(rate) }
            return .success
        }
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            Task { @MainActor in self?.seek(event.positionTime) }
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
    func refreshRemoteCommandAvailability() {
        observeRemoteChapterAvailability()
    }
    private func observeRemoteChapterAvailability() {
        let availability = withObservationTracking {
            (previous: canGoToPreviousChapter, next: canGoToNextChapter, skip: canSkipCurrentEpisode)
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observeRemoteChapterAvailability() }
        }
        let center = MPRemoteCommandCenter.shared()
        if HeadphoneControls.current == .skipBackAndForward {
            center.previousTrackCommand.isEnabled = availability.skip
            center.nextTrackCommand.isEnabled = availability.skip
        } else {
            center.previousTrackCommand.isEnabled = availability.previous
            center.nextTrackCommand.isEnabled = availability.next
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
                AppLog.playback.notice("Audio interruption \(type == .began ? "began" : "ended", privacy: .public)")
                if type == .began {
                    self.interruptionWasPlaying = self.playing
                    self.audioSessionActive = false
                    self.pause()
                }
                else if AVAudioSession.InterruptionOptions(rawValue: options).contains(.shouldResume), self.interruptionWasPlaying { self.resume() }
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
