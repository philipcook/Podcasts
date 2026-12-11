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
    struct Cut: Sendable, Equatable {
        let start, end, join: Double
    }
    private(set) var cuts: [Cut] = []

    init(pauses: [Range<Double>] = [], level: SilenceLevel = .off, speed: Double = 1) {
        guard let timing = level.timing else { return }
        let margin = max(timing.retain, 0.15 * speed) / 2
        var removed = 0.0
        for pause in pauses {
            guard pause.upperBound - pause.lowerBound + 1e-8 >= timing.minimum else { continue }
            // Round inwards on the composition's timebase, avoiding cumulative timing drift.
            let start = ceil((pause.lowerBound + margin) * 600 - 1e-8) / 600
            let end = floor((pause.upperBound - margin) * 600 + 1e-8) / 600
            guard end - start >= 0.08, start > (cuts.last?.end ?? 0) else { continue }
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

    func playback(_ original: Double) -> Double {
        guard let cut = preceding({ $0.start <= original }) else { return original }
        return cut.join + max(0, original - cut.end)
    }

    func original(_ playback: Double) -> Double {
        guard let cut = preceding({ $0.join <= playback + 1e-8 }) else { return playback }
        return cut.end + (playback - cut.join)
    }
}
