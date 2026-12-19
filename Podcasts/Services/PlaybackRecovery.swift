/// Sample the media clock independently of AVPlayer's periodic callbacks, which
/// can stop during a stall. Only sustained progress replenishes the retry budget.
struct PlaybackRecovery {
    enum Action { case wait, retry, restoreOriginal, pause }
    private var previous: Double?
    private var missed = 0
    private var healthy = 0
    private var retried = false

    static func restorationPosition(saved: Double, observed: Double, preservingSeek: Bool) -> Double {
        guard !preservingSeek, observed.isFinite else { return saved }
        return max(saved, observed)
    }

    mutating func seeking() {
        previous = nil
        missed = 0
        healthy = 0
    }

    // Called every two seconds. Give network buffering substantially longer.
    mutating func sample(time: Double, seeking: Bool, local: Bool, trimmed: Bool) -> Action {
        defer { previous = time }
        if !seeking, time.isFinite, let previous, time > previous + 0.05 {
            missed = 0
            healthy += 1
            if healthy >= 5 { retried = false }
            return .wait
        }
        healthy = 0
        missed += 1
        guard missed >= (local ? 3 : 15) else { return .wait }
        missed = 0
        if !retried {
            retried = true
            return .retry
        }
        return trimmed ? .restoreOriginal : .pause
    }
}

/// Shared by the periodic and boundary observers. A seek completion is not
/// evidence that playback has moved beyond its landing point.
struct ChapterSkipGuard {
    private(set) var destination: Int64?
    private var landing: Int64?

    var retryPosition: Double? { destination.map(SilenceTimeline.seconds) }

    mutating func request(_ target: Double) -> Double? {
        guard let tick = SilenceTimeline.ticks(target, rounding: .up),
              tick != destination else { return nil }
        destination = tick
        landing = nil
        return SilenceTimeline.seconds(tick)
    }

    mutating func observe(_ position: Double) -> Double {
        guard let destination, let tick = SilenceTimeline.ticks(position) else { return position }
        let target = SilenceTimeline.seconds(destination)
        // One tick of tolerance applies only to this automatic landing.
        if position < target, target - position <= SilenceTimeline.seconds(1) + 1e-9 {
            landing = destination
            return target
        }
        if position >= target + 0.1 {
            self = ChapterSkipGuard()
            return position
        }
        if let landing {
            // A failed seek may leave us inside the break. Permit another
            // attempt only after at least 100 ms of forward media progress.
            if tick >= landing, tick - landing >= Int64(SilenceTimeline.timescale / 10) {
                self = ChapterSkipGuard()
            }
        } else {
            landing = tick
        }
        return position
    }
}
