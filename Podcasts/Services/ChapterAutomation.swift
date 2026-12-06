import Foundation
import OSLog
import UserNotifications

/// Shortcut chapter automation. When enabled, the app transcribes downloads on this iPhone and posts a
/// passive "Transcript Available" notification whose body is the episode URL. A Shortcuts automation runs
/// on that notification, reads the transcript with Get Transcript, asks a cloud model for chapters and
/// returns them with Import Chapters.
@MainActor enum ChapterAutomation {
    static let settingKey = "chapters.shortcutAutomation"
    static let notificationTitle = "Transcript Available"
    static let category = "chapterAutomation"
    private static let logger = AppLog.chapters
    /// Episodes whose download was started by Get Transcript; that Shortcut is already waiting for them.
    private static var requestedByShortcut: Set<UUID> = []

    static var isEnabled: Bool { UserDefaults.standard.bool(forKey: settingKey) }

    static func requestAuthorization() async {
        do {
            let granted = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert])
            logger.notice("Shortcut notification authorization: \(granted ? "granted" : "denied", privacy: .public)")
        } catch {
            logger.error("Shortcut notification authorization failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    static func shortcutRequestedDownload(_ id: UUID) { requestedByShortcut.insert(id) }

    static func transcriptAvailable(for episode: Episode) {
        guard isEnabled else { return }
        guard requestedByShortcut.remove(episode.id) == nil else {
            logger.notice("Skipped Transcript Available notification for Shortcut request: \(episode.title, privacy: .public)")
            return
        }
        let content = UNMutableNotificationContent()
        content.title = notificationTitle
        content.body = episode.enclosureURL
        content.interruptionLevel = .passive
        content.categoryIdentifier = category
        content.userInfo = ["episodeID": episode.id.uuidString]
        let identifier = "\(category)-\(episode.id.uuidString)"
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
        let title = episode.title
        Task {
            let center = UNUserNotificationCenter.current()
            let settings = await center.notificationSettings()
            guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else {
                logger.notice("Transcript Available notification not allowed for \(title, privacy: .public)")
                return
            }
            do {
                try await center.add(request)
                logger.notice("Posted Transcript Available notification: \(title, privacy: .public)")
            } catch {
                logger.error("Transcript Available notification failed: \(error.localizedDescription, privacy: .public)")
                return
            }
            // The automation only needs the delivery; don't leave it in Notification Centre.
            try? await Task.sleep(for: .seconds(30))
            center.removeDeliveredNotifications(withIdentifiers: [identifier])
        }
    }
}

/// Converts between the saved transcript and the plain-text formats exchanged with the Shortcut.
enum ShortcutChapters {
    struct Entry: Equatable {
        var time: Double
        var kind: ChapterKind
        var title: String
    }

    /// One `mm:ss.mmm text` line per transcript segment. Minutes are not wrapped into hours.
    static func transcriptText(_ segments: [TranscriptSegment]) -> String {
        segments.map { "\(timestamp($0.start)) \($0.text.trimmingCharacters(in: .whitespacesAndNewlines))" }
            .joined(separator: "\n")
    }

    static func timestamp(_ seconds: Double) -> String {
        let milliseconds = Int((max(0, seconds) * 1000).rounded())
        let minutes = milliseconds / 60_000
        let remainder = milliseconds % 60_000
        return String(format: "%02d:%02d.%03d", minutes, remainder / 1000, remainder % 1000)
    }

    /// Parses lines such as `04:15 Topic`, `1:02:03 Outro` or `09:40 Advert: Squarespace`. Other lines are ignored.
    static func parse(_ text: String) -> [Entry] {
        let pattern = /^\[?((?:\d{1,2}:)?\d{1,3}:\d{1,2}(?:[.,]\d+)?)\]?\s*(?:[-–—|:]\s*)?(.*)$/
        return text.split(whereSeparator: \.isNewline).compactMap { line in
            var cleaned = line.replacing("**", with: "").trimmingCharacters(in: .whitespaces)
            while let first = cleaned.first, "-*•·".contains(first) {
                cleaned = String(cleaned.dropFirst()).trimmingCharacters(in: .whitespaces)
            }
            guard let match = cleaned.wholeMatch(of: pattern), let time = seconds(String(match.1)) else { return nil }
            let (kind, title) = classify(String(match.2))
            return Entry(time: time, kind: kind, title: title)
        }
    }

    static func seconds(_ timestamp: String) -> Double? {
        let parts = timestamp.replacing(",", with: ".").split(separator: ":").map { Double($0) }
        guard parts.count == 2 || parts.count == 3, parts.allSatisfy({ $0 != nil }) else { return nil }
        return parts.reduce(0) { $0 * 60 + $1! }
    }

    static func classify(_ raw: String) -> (ChapterKind, String) {
        let title = raw.trimmingCharacters(in: .whitespaces)
        let words: [(String, ChapterKind)] = [
            ("advertisement", .advert), ("advert", .advert), ("sponsor", .advert), ("ad", .advert),
            ("self-promotion", .promotion), ("self promotion", .promotion), ("selfpromo", .promotion),
            ("promotion", .promotion), ("promo", .promotion), ("intro", .intro), ("outro", .outro)
        ]
        for (word, kind) in words {
            if title.compare(word, options: .caseInsensitive) == .orderedSame { return (kind, "") }
            if title.lowercased().hasPrefix(word + ":") {
                return (kind, String(title.dropFirst(word.count + 1)).trimmingCharacters(in: .whitespaces))
            }
        }
        return (.content, title)
    }

    /// Builds contiguous chapters from the Shortcut's list, snapping each start to a transcript segment.
    static func chapters(from text: String, transcript: [TranscriptSegment], duration: Double?) throws -> [Chapter] {
        let entries = parse(text).sorted { $0.time < $1.time }
        guard !entries.isEmpty else {
            throw AppFailure.message("No chapter timestamps were found. Each line must start with a time, such as 04:15 Topic.")
        }
        guard let lastSegment = transcript.last else {
            throw AppFailure.message("This episode has no transcript.")
        }
        let end = max(duration ?? 0, lastSegment.end)
        if let late = entries.first(where: { $0.time > end + 5 }) {
            throw AppFailure.message("The chapter at \(timestamp(late.time)) is after the end of this episode. Check the transcript matches this download.")
        }
        var starts: [(index: Int, entry: Entry)] = []
        for entry in entries {
            let index = segmentIndex(for: entry.time, in: transcript)
            if let last = starts.last, last.index >= index { continue }
            starts.append((index, entry))
        }
        // The first chapter covers any speech before its timestamp.
        starts[0].index = 0
        var contentNumber = 0
        return starts.enumerated().map { position, item in
            let isLast = position == starts.count - 1
            let lastIndex = isLast ? transcript.count - 1 : starts[position + 1].index - 1
            var title = item.entry.title
            if item.entry.kind == .content {
                contentNumber += 1
                if title.isEmpty { title = "Chapter \(contentNumber)" }
            }
            return Chapter(id: "\(transcript[item.index].id)-\(transcript[lastIndex].id)", title: title,
                           start: position == 0 ? 0 : transcript[item.index].start,
                           end: isLast ? end : transcript[starts[position + 1].index].start,
                           isAdvertisement: item.entry.kind == .advert, marker: item.entry.kind, imported: true)
        }
    }

    /// Model timestamps usually truncate a transcript line's time to whole seconds.
    static func segmentIndex(for time: Double, in transcript: [TranscriptSegment]) -> Int {
        if let index = transcript.firstIndex(where: { $0.start >= time - 0.001 && $0.start < time + 1 }) { return index }
        return transcript.indices.min { abs(transcript[$0].start - time) < abs(transcript[$1].start - time) } ?? 0
    }
}

extension Episode {
    var hasImportedChapters: Bool {
        analysisMediaID != nil && analysisMediaID == localFilename &&
            analysisPrompt?.hasPrefix(ChapterAnalysisVersion.importPrefix) == true
    }
}

extension AppStore {
    func shortcutEpisode(for url: URL?) throws -> Episode {
        guard let url else {
            guard let current else { throw AppFailure.message("Nothing is playing. Pass the episode URL from the Transcript Available notification.") }
            return current
        }
        let text = url.absoluteString.trimmingCharacters(in: .whitespacesAndNewlines)
        if let episode = episodes.first(where: { $0.enclosureURL == text || URL(string: $0.enclosureURL) == url }) {
            return episode
        }
        throw AppFailure.message("No episode in your library has the URL \(text).")
    }

    /// The saved transcript, only when it belongs to the current download.
    func shortcutTranscript(for episode: Episode) -> String? {
        guard let mediaID = episode.localFilename, episode.savedTranscriptMediaID == mediaID,
              !episode.savedTranscript.isEmpty else { return nil }
        return ShortcutChapters.transcriptText(episode.savedTranscript)
    }

    /// Downloads and transcribes the episode if needed.
    func requestShortcutTranscript(_ episode: Episode) {
        guard shortcutTranscript(for: episode) == nil else { return }
        AppLog.chapters.notice("Shortcut requested transcript: \(episode.title, privacy: .public)")
        if episode.localFilename == nil {
            ChapterAutomation.shortcutRequestedDownload(episode.id)
            guard episode.downloadState != "Downloading" else { return }
            episode.pendingGeneration = true
            episode.analysisError = nil
            persist()
            do { try downloads.start(episode) }
            catch {
                episode.pendingGeneration = false
                episode.analysisError = error.localizedDescription
                persist()
            }
            return
        }
        if !episode.pendingGeneration {
            episode.pendingGeneration = true
            episode.analysisError = nil
            persist()
        }
        resumeAnalysis()
    }

    /// Why the requested transcript cannot be produced, if work has stopped.
    func shortcutTranscriptFailure(_ episode: Episode) -> String? {
        guard !episode.pendingGeneration, episode.downloadState != "Downloading",
              shortcutTranscript(for: episode) == nil else { return nil }
        return episode.analysisError ?? "The transcript could not be generated (\(episode.analysisState))."
    }

    @discardableResult
    func importShortcutChapters(_ text: String, into episode: Episode) throws -> [Chapter] {
        guard let mediaID = episode.localFilename, episode.savedTranscriptMediaID == mediaID,
              !episode.savedTranscript.isEmpty else {
            throw AppFailure.message("\(episode.title) has no transcript for its current download. Run Get Transcript first.")
        }
        let imported = try ShortcutChapters.chapters(from: text, transcript: episode.savedTranscript,
                                                     duration: episode.duration)
        let chapters = applyingChapterDefaults(to: imported)
        analysis.cancel(episode.id)
        let previous = (episode.chapters, episode.analysisMediaID, episode.analysisPrompt, episode.analysisState,
                        episode.analysisError, episode.pendingGeneration)
        episode.chapters = chapters
        episode.analysisMediaID = mediaID
        episode.analysisPrompt = ChapterAnalysisVersion.importPrefix
        episode.analysisState = "Chapters ready"
        episode.analysisError = nil
        episode.pendingGeneration = false
        do { try save() }
        catch {
            (episode.chapters, episode.analysisMediaID, episode.analysisPrompt, episode.analysisState,
             episode.analysisError, episode.pendingGeneration) = previous
            throw error
        }
        let markers = chapters.filter { $0.kind != .content }.count
        AppLog.chapters.notice("Imported \(chapters.count) Shortcut chapters (\(markers) markers): \(episode.title, privacy: .public)")
        return chapters
    }
}
