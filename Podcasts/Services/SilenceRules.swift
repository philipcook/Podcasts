import CoreMedia
import Foundation

enum SilenceLevel: String, CaseIterable, Sendable {
    case off, mild, medium, max

    static let key = "playback.trimSilence"
    static func key(for podcast: UUID) -> String { "\(key).\(podcast)" }

    static func effective(for podcast: UUID, in defaults: UserDefaults) -> Self {
        for name in [key(for: podcast), key] {
            if let value = defaults.string(forKey: name), let level = Self(rawValue: value) { return level }
        }
        return .off
    }

    var title: String {
        switch self {
        case .off: String(localized: "Off")
        case .mild: String(localized: "Mild")
        case .medium: String(localized: "Medium")
        case .max: String(localized: "Max")
        }
    }

    var timing: (minimum: Double, retain: Double)? {
        switch self {
        case .off: nil
        case .mild: (1.2, 0.7)
        case .medium: (0.8, 0.4)
        case .max: (0.5, 0.25)
        }
    }
}

/// All external positions use the original episode clock. Each cut collapses to one join.
struct SilenceTimeline: Sendable {
    static let timescale: CMTimeScale = 600

    static func ticks(_ seconds: Double, rounding: FloatingPointRoundingRule = .toNearestOrAwayFromZero) -> Int64? {
        let scaled = seconds * Double(timescale)
        // Multiplying a representable tick's seconds can put it just above
        // the integer. Compare in seconds before rounding up a second time.
        if rounding == .up, let nearest = Int64(exactly: scaled.rounded()),
           Self.seconds(nearest) >= seconds { return nearest }
        return Int64(exactly: scaled.rounded(rounding))
    }

    static func seconds(_ ticks: Int64) -> Double {
        Double(ticks) / Double(timescale)
    }

    struct Cut: Sendable, Equatable {
        let start, end, join: Int64
    }
    private(set) var cuts: [Cut] = []

    init(pauses: [Range<Double>] = [], level: SilenceLevel = .off, speed: Double = 1) {
        guard let timing = level.timing else { return }
        let margin = max(timing.retain, 0.15 * speed) / 2
        var removed: Int64 = 0
        for pause in pauses {
            guard pause.upperBound - pause.lowerBound + 1e-8 >= timing.minimum else { continue }
            // Round inwards on the composition's timebase, avoiding cumulative timing drift.
            let scale = Double(Self.timescale)
            guard let start = Int64(exactly: ceil((pause.lowerBound + margin) * scale - 1e-8)),
                  let end = Int64(exactly: floor((pause.upperBound - margin) * scale + 1e-8)),
                  start > (cuts.last?.end ?? 0), end > start,
                  end - start >= Int64(0.08 * scale) else { continue }
            cuts.append(Cut(start: start, end: end, join: start - removed))
            removed += end - start
        }
    }

    private func preceding(_ matches: (Cut) -> Bool) -> Cut? {
        var low = 0, high = cuts.count
        while low < high {
            let mid = (low + high) / 2
            if matches(cuts[mid]) { low = mid + 1 } else { high = mid }
        }
        return low == 0 ? nil : cuts[low - 1]
    }

    func playbackTime(_ original: Double, rounding: FloatingPointRoundingRule = .toNearestOrAwayFromZero) -> CMTime {
        guard let tick = Self.ticks(original, rounding: rounding) else { return .invalid }
        let cut = preceding { $0.start <= tick }
        let value = cut.map { $0.join + max(0, tick - $0.end) } ?? tick
        return CMTime(value: value, timescale: Self.timescale)
    }

    func playback(_ original: Double) -> Double {
        playbackTime(original).seconds
    }

    func original(_ playback: Double) -> Double {
        guard let tick = Self.ticks(playback), let cut = preceding({ $0.join <= tick }) else { return playback }
        let (value, overflow) = tick.addingReportingOverflow(cut.end - cut.join)
        return overflow ? playback : Self.seconds(value)
    }

    // Count only whole cuts crossed. Rounding each sample independently would
    // otherwise add fractional ticks to the listening statistics.
    func removedBefore(_ playback: Double) -> Double {
        guard let tick = Self.ticks(playback), let cut = preceding({ $0.join <= tick }) else { return 0 }
        return Self.seconds(cut.end - cut.join)
    }
}
