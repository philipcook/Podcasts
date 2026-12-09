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
    static let category = "chapterAutomation"
    private static let logger = AppLog.chapters
    static var isEnabled: Bool { UserDefaults.standard.bool(forKey: settingKey) }

    static func requestAuthorization() async {
        do {
            let granted = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert])
            logger.notice("Shortcut notification authorization: \(granted ? "granted" : "denied", privacy: .public)")
        } catch {
            logger.error("Shortcut notification authorization failed: \((error as NSError).code, privacy: .public)")
        }
    }

    static func transcriptAvailable(for episode: Episode) async throws {
        guard let store = AppDelegate.store, let job = store.shortcutChapterJobs.first(where: {
            $0.episodeID == episode.id && $0.status == .processing && $0.mediaID == episode.localFilename
        }), let reference = store.shortcutReference(job, episode: episode) else {
            throw AppFailure.message("Chapter request expired.")
        }
        let content = UNMutableNotificationContent()
        content.title = notificationTitle
        content.body = reference.absoluteString
        content.interruptionLevel = .passive
        content.categoryIdentifier = category
        content.userInfo = ["episodeID": episode.id.uuidString]
        let identifier = "\(category)-\(episode.id.uuidString)"
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else {
            throw AppFailure.message("Notifications are not enabled for Shortcut chapters.")
        }
        try await center.add(request)
        logger.notice("Posted Transcript Available notification: \(episode.id.uuidString, privacy: .public)")
        Task {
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
            var validated = entry
            if entry.kind != .content && entry.time > 0 && abs(transcript[index].start - entry.time) > 2 {
                validated.kind = .content
            }
            starts.append((index, validated))
        }
        // Preserve speech before the first marker as editorial content.
        if starts[0].index > 0 {
            starts.insert((0, Entry(time: 0, kind: .content, title: "")), at: 0)
        }
        let edge = min(120, end * 0.1)
        var seenIntro = false
        for index in starts.indices {
            let kind = starts[index].entry.kind
            if kind == .intro {
                if seenIntro || starts[index].entry.time > edge { starts[index].entry.kind = .content }
                seenIntro = true
            } else if kind == .outro && (index != starts.count - 1 || starts[index].entry.time < end - edge) {
                starts[index].entry.kind = .content
            }
        }
        var contentNumber = 0
        var chapters = starts.enumerated().map { position, item in
            let isLast = position == starts.count - 1
            let lastIndex = isLast ? transcript.count - 1 : starts[position + 1].index - 1
            var title = item.entry.title
            if item.entry.kind == .content {
                contentNumber += 1
                if title.isEmpty { title = "Chapter \(contentNumber)" }
            }
            return Chapter(id: "\(transcript[item.index].id)-\(transcript[lastIndex].id)", title: title,
                           start: position == 0 && (item.entry.kind == .content || item.entry.time < 1) ? 0 : transcript[item.index].start,
                           end: isLast ? end : transcript[starts[position + 1].index].start,
                           isAdvertisement: item.entry.kind == .advert, marker: item.entry.kind, imported: true)
        }
        if let first = chapters.first, first.start > 0 {
            chapters.insert(Chapter(id: "leading-content", title: "Editorial content", start: 0, end: first.start,
                                    isAdvertisement: false, marker: .content, imported: true), at: 0)
        }
        return chapters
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
    private func attemptKey(_ job: ShortcutChapterJob) -> String { "shortcut.attempt." + job.id.uuidString }
    private func expiryKey(_ job: ShortcutChapterJob) -> String { "shortcut.expiry." + job.id.uuidString }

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

    func enqueueShortcutChapters(_ episode: Episode, dispatch: Bool = true) {
        let requestedByShortcut = clearShortcutRequest(episode.id)
        if requestedByShortcut {
            do { try save() }
            catch { report(error) }
        }
        guard ChapterAutomation.isEnabled, let mediaID = episode.localFilename, !requestedByShortcut else { return }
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
        guard ChapterAutomation.isEnabled else { return }
        let invalid = shortcutChapterJobs.filter { job in
            if job.status == .direct { return false }
            if job.status == .completed { return true }
            guard let episode = episode(withID: job.episodeID) else { return true }
            return episode.localFilename != job.mediaID
        }
        for job in invalid {
            context.delete(job)
            shortcutChapterJobs.removeAll { $0.id == job.id }
        }
        if !invalid.isEmpty {
            do { try save() }
            catch { report(error); return }
        }
        for job in shortcutChapterJobs where job.status == .processing {
            if defaults.double(forKey: expiryKey(job)) <= Date.now.timeIntervalSince1970 {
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
        let imported = try ShortcutChapters.chapters(from: text, transcript: episode.savedTranscript,
                                                     duration: episode.duration)
        let chapters = applyingChapterDefaults(to: EpisodeBookends(speech: episode.savedTranscript, show: podcast(for: episode)?.title ?? "", duration: episode.duration ?? 0).repairing(imported) ?? imported, podcastID: episode.podcastID)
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
