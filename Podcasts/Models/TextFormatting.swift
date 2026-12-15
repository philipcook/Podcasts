import Foundation
import FoundationModels
import OSLog
import SwiftData

enum TimeText {
    static func clock(_ seconds: Double) -> String {
        let value = Int(max(0, seconds.isFinite ? seconds : 0))
        return value >= 3600
            ? String(format: "%d:%02d:%02d", value / 3600, value / 60 % 60, value % 60)
            : String(format: "%d:%02d", value / 60, value % 60)
    }

    static func remaining(_ episode: Episode) -> String {
        guard let duration = episode.duration else { return "Duration unknown" }
        return "\(clock(max(0, duration - episode.progress))) remaining"
    }

    static func listDuration(_ episode: Episode) -> String {
        guard let progress = episode.playbackProgress, progress.elapsed > 0 else {
            return roundedDuration(episode.duration)
        }
        return "\(roundedDuration(progress.remaining)) remaining"
    }

    static func queueRemaining(_ seconds: Double) -> String? {
        guard seconds.isFinite, seconds >= 0,
              (seconds / 60).rounded() < Double(Int.max) else {
            return nil
        }
        return String(localized: "\(roundedDuration(seconds)) remaining")
    }

    static func roundedDuration(_ seconds: Double?) -> String {
        guard let seconds, seconds.isFinite, seconds >= 0,
              (seconds / 60).rounded() < Double(Int.max) else {
            return "Duration unknown"
        }
        let minutes = Int((seconds / 60).rounded())
        let hours = minutes / 60
        let remainder = minutes % 60
        return hours > 0 ? (remainder > 0 ? "\(hours)h \(remainder)m" : "\(hours)h") : "\(minutes)m"
    }

    static func listeningStatsDuration(_ seconds: Double, locale: Locale = .autoupdatingCurrent) -> String {
        let validSeconds = max(0, seconds.isFinite ? seconds : 0)
        let wholeMinutes = floor(validSeconds / 60)
        let style = Duration.UnitsFormatStyle(
            allowedUnits: [.hours, .minutes],
            width: .abbreviated
        ).locale(locale)
        return Duration.seconds(wholeMinutes * 60).formatted(style)
    }
}

enum FileSizeText {
    static func format(_ bytes: Int64?) -> String {
        guard let bytes, bytes > 0 else { return "? MB" }
        if bytes >= 1_000_000 {
            return "\((Double(bytes) / 1_000_000).formatted(.number.precision(.fractionLength(0)))) MB"
        }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
