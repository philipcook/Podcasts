import Foundation
import os

/// Optional on-device record of chapter analysis and Shortcut imports, used to investigate inaccurate chapters.
/// Logs contain transcript excerpts, stay on this iPhone and are only shared when the user copies them.
enum AnalysisLog {
    static let settingKey = "chapters.analysisLog"
    private static let lock = OSAllocatedUnfairLock()
    private static let byteLimit = 400_000

    static var isEnabled: Bool { UserDefaults.standard.bool(forKey: settingKey) }

    private static var directory: URL {
        URL.cachesDirectory.appending(path: "AnalysisLogs", directoryHint: .isDirectory)
    }

    private static func url(for id: UUID) -> URL {
        directory.appending(path: "\(id.uuidString).log")
    }

    /// The identifier to record a run under, or nil while logging is off.
    static func target(_ id: UUID) -> UUID? { isEnabled ? id : nil }

    static func append(_ text: String, to id: UUID?) {
        guard let id else { return }
        lock.withLock {
            let url = url(for: id)
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var data = (try? Data(contentsOf: url)) ?? Data()
            data.append(Data((text + "\n").utf8))
            // Keep the most recent runs if an episode is analysed repeatedly.
            if data.count > byteLimit { data = Data(data.suffix(byteLimit)) }
            try? data.write(to: url, options: .atomic)
        }
    }

    static func contents(for id: UUID) -> String? {
        lock.withLock {
            guard let data = try? Data(contentsOf: url(for: id)), !data.isEmpty else { return nil }
            return String(decoding: data, as: UTF8.self)
        }
    }

    static func exists(for id: UUID) -> Bool {
        FileManager.default.fileExists(atPath: url(for: id).path(percentEncoded: false))
    }

    static func removeAll() {
        lock.withLock { try? FileManager.default.removeItem(at: directory) }
    }

    static func time(_ seconds: Double) -> String { ShortcutChapters.timestamp(seconds) }

    static func line(_ segment: TranscriptSegment) -> String {
        let text = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return "\(time(segment.start)) [\(segment.id)] \(text.count > 160 ? text.prefix(157) + "…" : text)"
    }

    /// Imported chapters with the transcript lines at each boundary, to show where a chapter really starts and ends.
    static func describe(_ chapters: [Chapter], transcript: [TranscriptSegment]) -> String {
        chapters.map { chapter in
            let inside = transcript.filter { $0.start >= chapter.start - 0.0005 && $0.start < chapter.end }
            var text = "  \(time(chapter.start))–\(time(chapter.end)) \(chapter.title), \(Int((chapter.end - chapter.start).rounded()))s"
            if let first = inside.first { text += "\n    from \(line(first))" }
            if let last = inside.last, last.id != inside.first?.id { text += "\n    to   \(line(last))" }
            return text
        }.joined(separator: "\n")
    }

    /// Lines with advert wording inside editorial chapters, which may be missed adverts or promotions.
    static func unmarkedCues(_ chapters: [Chapter], transcript: [TranscriptSegment]) -> String {
        let pitchCues: Set = ["website", "code", "offer", "sponsor", "podcast plug"]
        let lines = transcript.compactMap { segment -> String? in
            guard let chapter = chapters.first(where: { segment.start >= $0.start - 0.0005 && segment.start < $0.end }),
                  chapter.kind == .content else { return nil }
            let labels = ModelAnalysis.cueLabels(segment.text).filter(pitchCues.contains)
            return labels.isEmpty ? nil : "  \(line(segment)) (\(labels.joined(separator: ", ")) in \"\(chapter.title)\")"
        }
        return "UNMARKED ADVERT CUES:\n" + (lines.isEmpty ? "  none" : lines.joined(separator: "\n"))
    }

    static func describe(_ chapters: [Chapter]) -> String {
        chapters.map { chapter in
            var flags: [String] = []
            if chapter.unclassified == true { flags.append("unclassified \(chapter.unclassifiedReason?.rawValue ?? "")") }
            if !chapter.isIncluded { flags.append("skipped") }
            let suffix = flags.isEmpty ? "" : " (\(flags.joined(separator: ", ")))"
            return "  \(time(chapter.start))–\(time(chapter.end)) \(chapter.title) [\(chapter.id)]\(suffix)"
        }.joined(separator: "\n")
    }
}
