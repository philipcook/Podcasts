import Foundation
import CryptoKit
import OSLog
import UserNotifications

/// Shortcut chapter automation. When enabled, the app transcribes downloads on this iPhone and posts a
/// passive "Transcript Available" notification whose body is the episode URL. A Shortcuts automation runs
/// on that notification, reads the transcript with Get Transcript, asks a cloud model for chapters and
/// returns them with Import Chapters.
@MainActor enum ChapterAutomation {
    static let settingKey = "chapters.shortcutAutomation"
    static let notificationTitle = "Transcript Available"
    nonisolated static let category = "chapterAutomation"
    private nonisolated static let logger = AppLog.chapters
    static func isEnabled(in defaults: UserDefaults) -> Bool { defaults.bool(forKey: settingKey) }

    static func requestAuthorization() async {
        do {
            let granted = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert])
            logger.notice("Shortcut notification authorization: \(granted ? "granted" : "denied", privacy: .public)")
        } catch {
            logger.error("Shortcut notification authorization failed: \((error as NSError).code, privacy: .public)")
        }
    }

    private nonisolated static let notificationLifetime: TimeInterval = 30

    static func notificationID(attempt: String) -> String {
        "\(category)-\(attempt)"
    }

    static func dismiss(_ identifier: String, episodeID: UUID) {
        // Earlier versions used the episode ID for every attempt.
        let legacy = "\(category)-\(episodeID.uuidString)"
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [identifier, legacy])
    }

    nonisolated static func cleanUpDeliveredNotifications() async {
        let center = UNUserNotificationCenter.current()
        let delivered = await center.deliveredNotifications()
        let now = Date.now
        var stale: [String] = []
        for notification in delivered where notification.request.content.categoryIdentifier == category {
            let remaining = notificationLifetime - max(0, now.timeIntervalSince(notification.date))
            if remaining <= 0 {
                stale.append(notification.request.identifier)
            } else {
                // A relaunch can lose the original timer before Shortcuts has picked up the request.
                scheduleRemoval(notification.request.identifier, after: remaining)
            }
        }
        guard !stale.isEmpty else { return }
        center.removeDeliveredNotifications(withIdentifiers: stale)
        logger.notice("Clearing \(stale.count, privacy: .public) stale chapter notifications")
    }

    private nonisolated static func scheduleRemoval(_ identifier: String, after delay: TimeInterval) {
        Task {
            try? await Task.sleep(for: .seconds(delay))
            UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [identifier])
        }
    }

    static func transcriptAvailable(for episode: Episode) async throws {
        guard let store = AppDelegate.store, let job = store.shortcutChapterJobs.first(where: {
            $0.episodeID == episode.id && $0.status == .processing && $0.mediaID == episode.localFilename
        }), let reference = store.shortcutReference(job, episode: episode),
           let identifier = store.shortcutNotificationID(for: job) else {
            throw AppFailure.message("Chapter request expired.")
        }
        let content = UNMutableNotificationContent()
        content.title = notificationTitle
        content.body = reference.absoluteString
        content.badge = NotificationPreferences.showIconBadge ? 1 : nil
        content.interruptionLevel = .passive
        content.categoryIdentifier = category
        content.userInfo = ["episodeID": episode.id.uuidString]
        let jobID = job.id
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else {
            throw AppFailure.message("Notifications are not enabled for Shortcut chapters.")
        }
        // A retry or skip can supersede this attempt during either notification centre call.
        @MainActor func isCurrent() -> Bool {
            store.shortcutChapterJobs.contains {
                $0.id == jobID && $0.status == .processing && store.shortcutNotificationID(for: $0) == identifier
            }
        }
        guard isCurrent() else { return }
        try await center.add(request)
        guard isCurrent() else {
            center.removeDeliveredNotifications(withIdentifiers: [identifier])
            return
        }
        logger.notice("Posted Transcript Available notification: \(episode.id.uuidString, privacy: .public)")
        scheduleRemoval(identifier, after: notificationLifetime)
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

    /// Parses lines such as `04:15 Topic`, `1:02:03 Outro` or `09:40 Advert: Squarespace`. Other lines, including the
    /// prompt's `Evidence` scan, are ignored.
    static func parse(_ text: String) -> [Entry] {
        let pattern = /^\[?((?:\d{1,2}:)?\d{1,3}:\d{1,2}(?:[.,]\d+)?)\]?\s*(?:[-–—|:]\s*)?(.*)$/
        return text.split(whereSeparator: \.isNewline).compactMap { line in
            var cleaned = line.replacing("**", with: "").trimmingCharacters(in: .whitespaces)
            while let first = cleaned.first, "-*•·".contains(first) {
                cleaned = String(cleaned.dropFirst()).trimmingCharacters(in: .whitespaces)
            }
            guard let match = cleaned.wholeMatch(of: pattern), let time = seconds(String(match.1)) else { return nil }
            // The prompt's evidence scan is working, not a chapter, even if the model puts the time first.
            guard !match.2.lowercased().hasPrefix("evidence") else { return nil }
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
        if let legacyTitle = legacyUnconfirmedBreakTitle(title) { return (.advert, legacyTitle) }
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

    static func chapters(from text: String, transcript: [TranscriptSegment], duration: Double?) throws -> [Chapter] {
        try checkedChapters(from: text, transcript: transcript, duration: duration).chapters
    }

    /// Each Shortcut start also closes the previous chapter. Breaks the model found in its evidence scan but left out
    /// of the chapter list are added, return lines and short pieces beside the Intro or Outro are tidied, and
    /// unsupported promotions are reclassified as adverts. Each change is returned for the analysis log.
    static func checkedChapters(from text: String, transcript: [TranscriptSegment], duration: Double?) throws
        -> (chapters: [Chapter], reclassified: [String], adjusted: [String]) {
        var adjusted: [String] = []
        let entries = addingEvidenceBreaks(to: parse(text).sorted { $0.time < $1.time }, text: text,
                                           transcript: transcript, adjusted: &adjusted)
        guard !entries.isEmpty else {
            throw AppFailure.message("No chapter timestamps were found. Each line must start with a time, such as 04:15 Topic.")
        }
        guard let lastSegment = transcript.last else {
            throw AppFailure.message("This episode has no transcript.")
        }
        let end = max(duration ?? 0, lastSegment.end)
        if let late = entries.first(where: { $0.time >= end }) {
            throw AppFailure.message("The chapter at \(timestamp(late.time)) must start before the end of the episode.")
        }

        var chapters: [Chapter] = []
        for entry in entries {
            if let previous = chapters.last {
                guard entry.time > previous.start else { continue }
                chapters[chapters.count - 1].end = entry.time
            }
            chapters.append(Chapter(id: "shortcut-\(entry.time)", title: entry.title,
                                    start: entry.time, end: end, isAdvertisement: entry.kind == .advert,
                                    marker: entry.kind, imported: true))
        }
        coverOpening(&chapters, firstSpeech: transcript.first?.start)
        adjusted += moveReturnLines(&chapters, transcript: transcript)
        adjusted += mergeShortPiecesIntoIntroAndOutro(&chapters)
        let reclassified = reclassifyUnsupportedPromotionsAsAdverts(&chapters, transcript: transcript)
        return (ChapterValidation.leadingIntoMarkers(chapters, transcript: transcript), reclassified, adjusted)
    }

    private static func legacyUnconfirmedBreakTitle(_ title: String) -> String? {
        for label in ["Unconfirmed advert", "Unconfirmed promotion"] {
            guard let match = title.range(of: label, options: [.anchored, .caseInsensitive]) else { continue }
            let suffix = title[match.upperBound...]
            if suffix.isEmpty { return "" }
            guard suffix.first == ":" else { continue }
            return suffix.dropFirst().trimmingCharacters(in: .whitespaces)
        }
        return nil
    }

    static func migrateLegacyUnconfirmedBreaks(_ chapters: inout [Chapter]) -> Int {
        var migrated = 0
        for i in chapters.indices where chapters[i].imported == true && chapters[i].marker == .content {
            guard let title = legacyUnconfirmedBreakTitle(chapters[i].title) else { continue }
            chapters[i].title = title
            chapters[i].marker = .advert
            chapters[i].isAdvertisement = true
            migrated += 1
        }
        return migrated
    }

    /// Reads `Evidence … | starts <time> "…" | ends <time> | Advert: Brand` lines. The ends time is the start of the
    /// break's last line.
    static func evidenceBreaks(_ text: String) -> [(start: Double, end: Double, kind: ChapterKind, title: String)] {
        let pattern = /(?i)^evidence\b.*\|\s*starts\s+([\d:.,]+).*\|\s*ends\s+([\d:.,]+)[^|]*\|([^|]*)$/
        return text.split(whereSeparator: \.isNewline).compactMap { line in
            let cleaned = line.replacing("**", with: "").trimmingCharacters(in: .whitespaces)
            guard let match = cleaned.wholeMatch(of: pattern), let start = seconds(String(match.1)),
                  let end = seconds(String(match.2)), end >= start else { return nil }
            let (kind, title) = classify(String(match.3))
            guard kind == .advert || kind == .promotion else { return nil }
            return (start, end, kind, title)
        }
    }

    /// Transcript times can differ from their millisecond text by floating-point error, such as `600 + 255.18`.
    static let lineTolerance: Double = 0.5
    /// How far past the model's reported end an added break may extend to reach its brand's last line.
    static let evidenceExtensionWindow: Double = 60

    /// Adds an advert or promotion from the evidence scan when the chapter list has nothing between its first line and
    /// the line after it, and resumes the preceding editorial chapter afterwards. Models sometimes report a break's
    /// end as the start of its last advert rather than its last line, so the break extends to the last nearby line,
    /// before the next chapter, that names one of its brands or has advert small print.
    static func addingEvidenceBreaks(to entries: [Entry], text: String, transcript: [TranscriptSegment],
                                     adjusted: inout [String]) -> [Entry] {
        var entries = entries
        let originalEntries = entries
        var addedRanges: [Range<Double>] = []
        func line(at time: Double) -> Int? {
            transcript.indices.min { abs(transcript[$0].start - time) < abs(transcript[$1].start - time) }
                .flatMap { abs(transcript[$0].start - time) <= lineTolerance ? $0 : nil }
        }
        for evidence in evidenceBreaks(text) {
            guard let first = line(at: evidence.start), var last = line(at: evidence.end), last >= first else { continue }
            let start = transcript[first].start
            let reportedLast = last
            let brands = brandWords(evidence.title)
            let nextEntry = originalEntries.first { $0.time > transcript[reportedLast].start + lineTolerance }?.time
            var candidate = reportedLast + 1
            while transcript.indices.contains(candidate),
                  transcript[candidate].start < (nextEntry ?? .infinity) - lineTolerance,
                  transcript[candidate].start - transcript[reportedLast].start <= evidenceExtensionWindow {
                if mentions(brands, transcript[candidate].text) || hasSmallPrint(transcript[candidate].text) {
                    last = candidate
                }
                candidate += 1
            }
            let lastEnd = transcript.indices.contains(last + 1) ? transcript[last + 1].start : transcript[last].end
            if last != reportedLast, lastEnd - start > ChapterValidation.maximumBreakDuration { last = reportedLast }
            let resume = transcript.indices.contains(last + 1) ? transcript[last + 1].start : nil
            let range = start ..< (resume ?? transcript[last].end)
            guard !originalEntries.contains(where: {
                $0.time >= start - lineTolerance && $0.time < range.upperBound - lineTolerance
            }), !addedRanges.contains(where: { $0.overlaps(range) }) else { continue }
            let previous = entries.last { $0.time < start - lineTolerance }
            let resumeEntry = entries.firstIndex(where: {
                abs($0.time - start) <= lineTolerance && $0.kind == .content
            })
            let resumeTitle = resumeEntry.map { entries[$0].title }
                ?? (previous?.kind == .content ? previous?.title : nil) ?? ""
            let chapter = Entry(time: start, kind: evidence.kind, title: evidence.title)
            if let resumeEntry {
                entries[resumeEntry] = chapter
            } else {
                entries.append(chapter)
            }
            if let resume {
                if !entries.contains(where: { abs($0.time - resume) <= lineTolerance }) {
                    entries.append(Entry(time: resume, kind: .content, title: resumeTitle))
                }
            }
            addedRanges.append(range)
            entries.sort { $0.time < $1.time }
            let extended = last == reportedLast ? ""
                : ", extended from \(timestamp(transcript[reportedLast].start)) to \(timestamp(transcript[last].start))"
            adjusted.append("\(timestamp(start)) added \(evidence.kind.rawValue) \(evidence.title) from evidence"
                            + extended + (resume.map { ", editorial resumes \(timestamp($0))" } ?? ""))
        }
        return entries
    }

    /// A return such as "So back to the podcast" belongs to the editorial chapter after the break, not the break.
    static func moveReturnLines(_ chapters: inout [Chapter], transcript: [TranscriptSegment]) -> [String] {
        let returnLine = /(?i)\bback to (the )?(podcast|show|episode|programme|program|conversation|interview|chat)\b|\bwhere were we\b|^(anyway|anyways|right|okay|ok|so|alright|all right)\W+(should we|let's|lets) (get|crack|move|carry|jump)/
        var moved: [String] = []
        for i in chapters.indices.dropLast() where chapters[i].kind == .advert || chapters[i].kind == .promotion {
            let inside = transcript.filter { $0.start >= chapters[i].start - 0.0005 && $0.start < chapters[i].end }
            guard inside.count > 1, let last = inside.last, last.text.firstMatch(of: returnLine) != nil else { continue }
            chapters[i].end = last.start
            chapters[i + 1].start = last.start
            moved.append("\(timestamp(last.start)) return line \"\(last.text)\" moved out of \(chapters[i].kind.rawValue) \(chapters[i].title)")
        }
        return moved
    }

    static let shortPieceDuration: Double = 20

    /// A brief editorial piece between the episode edge or a break and the Intro or Outro, such as a cold-open teaser
    /// or a final goodbye, belongs to the Intro or Outro rather than standing alone.
    static func mergeShortPiecesIntoIntroAndOutro(_ chapters: inout [Chapter]) -> [String] {
        var merged: [String] = []
        func isShortPiece(_ i: Int) -> Bool {
            chapters.indices.contains(i) && chapters[i].kind == .content
                && chapters[i].end - chapters[i].start < shortPieceDuration
        }
        func isEdgeOrBreak(_ i: Int) -> Bool {
            !chapters.indices.contains(i) || chapters[i].kind == .advert || chapters[i].kind == .promotion
        }
        var i = 0
        while i < chapters.count {
            if chapters[i].kind == .intro, isShortPiece(i - 1), isEdgeOrBreak(i - 2) {
                merged.append("\(timestamp(chapters[i - 1].start)) \"\(chapters[i - 1].title)\" merged into Intro")
                chapters[i].start = chapters[i - 1].start
                chapters.remove(at: i - 1)
                continue
            }
            if chapters[i].kind == .outro, isShortPiece(i + 1), isEdgeOrBreak(i + 2) {
                merged.append("\(timestamp(chapters[i + 1].start)) \"\(chapters[i + 1].title)\" merged into Outro")
                chapters[i].end = chapters[i + 1].end
                chapters.remove(at: i + 1)
            }
            i += 1
        }
        return merged
    }

    private static let brandStopWords: Set = ["the", "and", "for", "with", "from", "podcast", "show"]

    static func brandWords(_ title: String) -> [String] {
        title.lowercased().split { !$0.isLetter && !$0.isNumber && $0 != "'" }
            .map { $0.filter { $0.isLetter || $0.isNumber } }
            .filter { $0.count >= 3 && !brandStopWords.contains($0) }
    }

    static func mentions(_ brands: [String], _ text: String) -> Bool {
        let spoken = text.lowercased().filter { $0.isLetter || $0.isNumber }
        return brands.contains(where: spoken.contains)
    }

    /// Speech recognition garbles brand names and models sometimes name a parent brand, so advert small print also
    /// confirms a break. Editorial speech rarely contains it.
    static func hasSmallPrint(_ text: String) -> Bool {
        let pattern = #"\b18\s*(\+|plus)|\bover\s+18s?\b|\bsubject\s+to\s+availability\b|\bwhile\s+stocks?\s+last\b|\b(full\s+)?terms\s+(online|apply)\b|\bt'?s\s+(and|&)\s+c'?s\b|\brules\s+apply\b|\bgamble\s+responsibly\b"#
        return text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Imported promotions must start at a transcript line, name their subject or contain small print in their own
    /// lines, and last no longer than a plausible break. Unsupported promotions remain classified as adverts.
    static func reclassifyUnsupportedPromotionsAsAdverts(
        _ chapters: inout [Chapter], transcript: [TranscriptSegment]
    ) -> [String] {
        var reasons: [String] = []
        for i in chapters.indices where chapters[i].kind == .promotion {
            let chapter = chapters[i]
            let inside = transcript.filter { $0.start >= chapter.start - 0.0005 && $0.start < chapter.end }
            let startsAtLine = chapter.start <= (transcript.first?.start ?? 0) + 0.5
                || transcript.contains { abs($0.start - chapter.start) <= 0.5 }
            let brands = brandWords(chapter.title)
            var problems: [String] = []
            if !startsAtLine { problems.append("start is not a transcript line") }
            if !brands.isEmpty && !mentions(brands, inside.map(\.text).joined(separator: " "))
                && !inside.contains(where: { hasSmallPrint($0.text) }) {
                problems.append("\"\(chapter.title)\" is not named in its lines and they have no small print")
            }
            if chapter.end - chapter.start > ChapterValidation.maximumBreakDuration {
                problems.append("longer than three minutes")
            }
            guard !problems.isEmpty else { continue }
            chapters[i].marker = .advert
            chapters[i].isAdvertisement = true
            reasons.append("\(timestamp(chapter.start)) \(chapter.kind.rawValue) \(chapter.title): \(problems.joined(separator: "; "))")
        }
        return reasons
    }

    static func coverOpening(_ chapters: inout [Chapter], firstSpeech: Double?) {
        guard let first = chapters.first, first.start > 0 else { return }
        // Allow for millisecond rounding in the transcript sent to Shortcuts.
        let startsWithSpeech = firstSpeech.map { first.start <= $0 + 0.0005 } ?? false
        if first.kind == .content || startsWithSpeech {
            chapters[0].start = 0
        } else {
            // A late skippable marker must not absorb earlier discussion.
            chapters.insert(Chapter(id: "leading-content", title: "Opening", start: 0, end: first.start,
                                    isAdvertisement: false, marker: .content, imported: true), at: 0)
        }
    }
}

extension Episode {
    var hasImportedChapters: Bool {
        analysisMediaID != nil && analysisMediaID == localFilename &&
            analysisPrompt?.hasPrefix(ChapterAnalysisVersion.importPrefix) == true
    }
}

extension AppStore {
    private func attemptKey(_ job: ShortcutChapterJob) -> String { "shortcut.attempt." + job.id.uuidString }
    private func expiryKey(_ job: ShortcutChapterJob) -> String { "shortcut.expiry." + job.id.uuidString }

    func shortcutNotificationID(for job: ShortcutChapterJob) -> String? {
        guard let attempt = defaults.string(forKey: attemptKey(job)) else { return nil }
        return ChapterAutomation.notificationID(attempt: attempt)
    }

    func dismissShortcutNotification(for job: ShortcutChapterJob) {
        guard let identifier = shortcutNotificationID(for: job) else { return }
        ChapterAutomation.dismiss(identifier, episodeID: job.episodeID)
    }

    private func transcriptDigest(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    func transcriptReference(for episode: Episode, text: String, requestedURL: URL?) -> URL? {
        if requestedURL?.host == "chapter-request.invalid" { return requestedURL }
        guard let media = episode.localFilename else { return nil }
        let revision = transcriptDigest(media + "\n" + text)
        let nonce = UUID().uuidString
        defaults.set(nonce, forKey: "shortcut.manual.\(episode.id)")
        return URL(string: "https://transcript-request.invalid/\(episode.id)/\(nonce)/\(revision)")
    }

    func shortcutReference(_ job: ShortcutChapterJob, episode: Episode) -> URL? {
        guard defaults.double(forKey: expiryKey(job)) > Date.now.timeIntervalSince1970,
              job.status == .processing, job.mediaID == episode.localFilename,
              let attempt = defaults.string(forKey: attemptKey(job)),
              let transcript = shortcutTranscript(for: episode) else { return nil }
        let digest = transcriptDigest(transcript)
        return URL(string: "https://chapter-request.invalid/\(job.id)/\(attempt)/\(digest)")
    }

    func clearShortcutRequest(_ id: UUID) -> Bool {
        let requests = shortcutChapterJobs.filter { $0.episodeID == id && $0.status == .direct }
        for request in requests {
            context.delete(request)
            shortcutChapterJobs.removeAll { $0.id == request.id }
        }
        return !requests.isEmpty
    }

    var shortcutChapterAutomationEnabled: Bool { ChapterAutomation.isEnabled(in: defaults) }

    func enqueueShortcutChapters(_ episode: Episode, dispatch: Bool = true) {
        let requestedByShortcut = clearShortcutRequest(episode.id)
        if requestedByShortcut {
            do { try save() }
            catch { report(error) }
        }
        guard shortcutChapterAutomationEnabled, let mediaID = episode.localFilename else { return }
        guard !shortcutChapterJobs.contains(where: { $0.episodeID == episode.id && $0.mediaID == mediaID }) else { return }
        let job = ShortcutChapterJob(episodeID: episode.id, mediaID: mediaID,
                                     order: (shortcutChapterJobs.map(\.order).max() ?? 0) + 1)
        context.insert(job)
        shortcutChapterJobs.append(job)
        do {
            try save()
            AppLog.chapters.notice("Queued Shortcut chapters: \(episode.id.uuidString, privacy: .public)")
            if dispatch { dispatchShortcutChapters() }
        } catch {
            shortcutChapterJobs.removeAll { $0.id == job.id }
            context.delete(job)
            report(error)
        }
    }

    func dispatchShortcutChapters() {
        guard shortcutChapterAutomationEnabled else { return }
        let invalid = shortcutChapterJobs.filter { job in
            if job.status == .direct { return false }
            if job.status == .completed { return true }
            guard let episode = episode(withID: job.episodeID) else { return true }
            return episode.localFilename != job.mediaID
        }
        for job in invalid {
            dismissShortcutNotification(for: job)
            shortcutDispatchAttempts[job.id] = nil
            context.delete(job)
            shortcutChapterJobs.removeAll { $0.id == job.id }
        }
        if !invalid.isEmpty {
            do { try save() }
            catch { report(error); return }
        }
        for job in shortcutChapterJobs where job.status == .processing {
            if defaults.double(forKey: expiryKey(job)) <= Date.now.timeIntervalSince1970 {
                dismissShortcutNotification(for: job)
                shortcutDispatchAttempts[job.id] = nil
                job.status = .failed
                job.error = "The Shortcut did not return chapters in time."
                persist()
            }
        }
        guard !shortcutChapterJobs.contains(where: { $0.status == .processing }) else { return }
        let ready = shortcutChapterJobs.filter { job in
            guard job.status == .queued, let episode = episode(withID: job.episodeID) else { return false }
            return episode.savedTranscriptMediaID == job.mediaID && !episode.savedTranscript.isEmpty
        }
        guard let job = ready.min(by: { $0.order < $1.order }),
              let episode = episode(withID: job.episodeID) else { return }
        guard shortcutTranscript(for: episode) != nil else { return }
        job.status = .processing
        job.error = nil
        do { try save() }
        catch {
            job.status = .queued
            report(error)
            return
        }
        let jobID = job.id
        let attemptID = UUID()
        defaults.set(attemptID.uuidString, forKey: attemptKey(job))
        defaults.set(Date.now.addingTimeInterval(900).timeIntervalSince1970, forKey: expiryKey(job))
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(900))
            self?.dispatchShortcutChapters()
        }
        shortcutDispatchAttempts[jobID] = attemptID
        AppLog.chapters.notice("Dispatching Shortcut chapters: \(episode.id.uuidString, privacy: .public)")
        Task {
            guard shortcutDispatchAttempts[jobID] == attemptID else { return }
            do {
                try await shortcutNotifier(episode)
                if shortcutDispatchAttempts[jobID] == attemptID { shortcutDispatchAttempts[jobID] = nil }
            }
            catch {
                guard shortcutDispatchAttempts[jobID] == attemptID else { return }
                shortcutDispatchAttempts[jobID] = nil
                guard let current = shortcutChapterJobs.first(where: { $0.id == jobID }),
                      current.status == .processing else { return }
                dismissShortcutNotification(for: current)
                current.status = .failed
                current.error = error.localizedDescription
                do { try save() }
                catch { report(error); return }
                report(error)
                dispatchShortcutChapters()
            }
        }
    }

    func retryShortcutChapters(_ job: ShortcutChapterJob) {
        guard shortcutChapterJobs.contains(where: { $0.id == job.id }),
              job.status == .processing || job.status == .failed else { return }
        dismissShortcutNotification(for: job)
        shortcutDispatchAttempts[job.id] = nil
        job.status = .queued
        job.error = nil
        do { try save() }
        catch { report(error); return }
        AppLog.chapters.notice("Retry Shortcut chapters: \(job.episodeID.uuidString, privacy: .public)")
        dispatchShortcutChapters()
    }

    func removeShortcutChapterJob(_ job: ShortcutChapterJob) {
        guard shortcutChapterJobs.contains(where: { $0.id == job.id }) else { return }
        dismissShortcutNotification(for: job)
        shortcutDispatchAttempts[job.id] = nil
        defaults.removeObject(forKey: attemptKey(job))
        defaults.removeObject(forKey: expiryKey(job))
        context.delete(job)
        shortcutChapterJobs.removeAll { $0.id == job.id }
        persist()
        AppLog.chapters.notice("Removed Shortcut chapter job: \(job.episodeID.uuidString, privacy: .public)")
        dispatchShortcutChapters()
    }

    func shortcutEpisode(for url: URL?) throws -> Episode {
        guard let url else {
            guard let current else { throw AppFailure.message("Nothing is playing. Pass the episode URL from the Transcript Available notification.") }
            return current
        }
        if url.host == "transcript-request.invalid" {
            let parts = url.path.split(separator: "/")
            guard parts.count == 3, let id = UUID(uuidString: String(parts[0])), let episode = episode(withID: id),
                  let media = episode.localFilename, let text = shortcutTranscript(for: episode),
                  defaults.string(forKey: "shortcut.manual.\(id)") == String(parts[1]),
                  transcriptDigest(media + "\n" + text) == String(parts[2]) else {
                throw AppFailure.message("The transcript has changed or this request has already been used.")
            }
            return episode
        }
        if url.host == "chapter-request.invalid" {
            guard let id = UUID(uuidString: String(url.path.split(separator: "/").first ?? "")),
                  let job = shortcutChapterJobs.first(where: { $0.id == id }),
                  let episode = episode(withID: job.episodeID),
                  shortcutReference(job, episode: episode) == url else {
                throw AppFailure.message("This chapter request belongs to an earlier download or attempt.")
            }
            // Both Get Transcript and Import Chapters confirm receipt of this exact attempt.
            dismissShortcutNotification(for: job)
            return episode
        }
        let text = url.absoluteString.trimmingCharacters(in: .whitespacesAndNewlines)
        if let episode = episodes.first(where: { $0.enclosureURL == text || URL(string: $0.enclosureURL) == url }) {
            return episode
        }
        let matches = episodes.filter { episode in
            guard let enclosure = URL(string: episode.enclosureURL),
                  FeedService.isSupportedURL(enclosure), FeedService.isSupportedURL(url),
                  let enclosureComponents = URLComponents(url: enclosure, resolvingAgainstBaseURL: true),
                  let requestedComponents = URLComponents(url: url, resolvingAgainstBaseURL: true) else { return false }
            return enclosureComponents.scheme?.lowercased() == requestedComponents.scheme?.lowercased()
                && enclosureComponents.host?.lowercased() == requestedComponents.host?.lowercased()
                && effectivePort(enclosureComponents) == effectivePort(requestedComponents)
                && enclosureComponents.percentEncodedPath == requestedComponents.percentEncodedPath
        }
        if matches.count == 1, let episode = matches.first { return episode }
        if matches.count > 1 {
            throw AppFailure.message("More than one episode matches this audio URL. Use the current episode instead.")
        }
        throw AppFailure.message("No episode in your library matches the supplied audio URL.")
    }

    private func effectivePort(_ components: URLComponents) -> Int? {
        components.port ?? (components.scheme?.lowercased() == "https" ? 443 : 80)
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
        AppLog.chapters.notice("Shortcut requested transcript: \(episode.id.uuidString, privacy: .public)")
        if episode.localFilename == nil {
            episode.automaticInboxDownload = false
            episode.pendingGeneration = true
            episode.analysisError = nil
            if !shortcutChapterJobs.contains(where: { $0.episodeID == episode.id && $0.status == .direct }) {
                let request = ShortcutChapterJob(episodeID: episode.id, mediaID: "",
                                                 order: (shortcutChapterJobs.map(\.order).max() ?? 0) + 1)
                request.status = .direct
                context.insert(request)
                shortcutChapterJobs.append(request)
            }
            do { try save() }
            catch { episode.pendingGeneration = false; episode.analysisError = error.localizedDescription; report(error); return }
            guard episode.downloadState != "Downloading" else { return }
            do { try downloads.start(episode) }
            catch {
                _ = clearShortcutRequest(episode.id)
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
        let logID = AnalysisLog.target(episode.id)
        if logID != nil {
            AnalysisLog.append("""

            ==== \(Date.now.ISO8601Format()) Shortcut chapter import
            Episode: \(episode.title)
            Media \(mediaID), duration \(episode.duration.map(AnalysisLog.time) ?? "unknown"), \(episode.savedTranscript.count) segments
            RAW SHORTCUT OUTPUT:
            \(text)
            """, to: logID)
        }
        let imported: [Chapter]
        do {
            let checked = try ShortcutChapters.checkedChapters(from: text, transcript: episode.savedTranscript,
                                                               duration: episode.duration)
            imported = checked.chapters
            if !checked.adjusted.isEmpty {
                AppLog.chapters.notice("Adjusted \(checked.adjusted.count, privacy: .public) imported chapter boundaries: \(episode.id.uuidString, privacy: .public)")
                AnalysisLog.append("ADJUSTED:\n" + checked.adjusted.map { "  " + $0 }.joined(separator: "\n"), to: logID)
            }
            if !checked.reclassified.isEmpty {
                AppLog.chapters.notice("Reclassified \(checked.reclassified.count, privacy: .public) unsupported imported promotions as adverts: \(episode.id.uuidString, privacy: .public)")
                AnalysisLog.append("RECLASSIFIED AS ADVERTS:\n" + checked.reclassified.map { "  " + $0 }.joined(separator: "\n"), to: logID)
            }
        } catch {
            AnalysisLog.append("REJECTED: \(error.localizedDescription)", to: logID)
            throw error
        }
        if logID != nil {
            AnalysisLog.append("IMPORTED:\n" + AnalysisLog.describe(imported, transcript: episode.savedTranscript) + "\n"
                + AnalysisLog.unmarkedCues(imported, transcript: episode.savedTranscript), to: logID)
        }
        let chapters = applyingChapterDefaults(to: imported, podcastID: episode.podcastID)
        analysis.cancel(episode.id)
        let job = shortcutChapterJobs.first(where: {
            $0.episodeID == episode.id && $0.mediaID == mediaID && $0.status != .completed
        })
        let previousJobState = job?.status
        let previous = (episode.chapters, episode.analysisMediaID, episode.analysisPrompt, episode.analysisState,
                        episode.analysisError, episode.pendingGeneration)
        episode.chapters = chapters
        episode.analysisMediaID = mediaID
        episode.analysisPrompt = ChapterAnalysisVersion.importPrefix
        episode.analysisState = "Chapters ready"
        episode.analysisError = nil
        episode.pendingGeneration = false
        job?.status = .completed
        do { try save() }
        catch {
            (episode.chapters, episode.analysisMediaID, episode.analysisPrompt, episode.analysisState,
             episode.analysisError, episode.pendingGeneration) = previous
            if let previousJobState { job?.status = previousJobState }
            throw error
        }
        let markers = chapters.filter { $0.kind != .content }.count
        AppLog.chapters.notice("Imported \(chapters.count) Shortcut chapters (\(markers) markers): \(episode.id.uuidString, privacy: .public)")
        if let job {
            removeShortcutChapterJob(job)
        }
        return chapters
    }
}
