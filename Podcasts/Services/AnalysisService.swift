import AVFoundation
import FoundationModels
import Observation
import OSLog
import Speech

enum AIAvailability {
    static var message: String? {
        switch SystemLanguageModel.default.availability {
        case .available: nil
        case .unavailable(.deviceNotEligible):
            "This app requires an iPhone that supports Apple Intelligence."
        case .unavailable(.appleIntelligenceNotEnabled):
            "Enable Apple Intelligence in iPhone Settings to generate chapters."
        case .unavailable(.modelNotReady):
            "Apple Intelligence is preparing its on-device model. Analysis will resume when it is ready."
        case .unavailable:
            "Apple Intelligence is currently unavailable. Try again later."
        }
    }
    static var ineligible: Bool {
        if case .unavailable(.deviceNotEligible) = SystemLanguageModel.default.availability { return true }
        return false
    }
}

enum ChapterAnalysisVersion {
    // Marker instructions and chunk boundaries are compatible with v3 title-generation checkpoints.
    static let prefix = "chapter-markers-v3\n"
    /// Chapters imported from the Shortcut through the Import Chapters action.
    static let importPrefix = "chapter-import-v1\n"
}

struct GeneratedSection {
    var title: String
    var firstSegment: Int
    var lastSegment: Int
    var kind: ChapterKind
}

// A skippable opening or closing must be a single, positively identified speech segment.
struct EpisodeBookends: Sendable {
    var intro: Int?
    var outro: Int?

    init() {}

    init(speech: [TranscriptSegment], show: String, duration: Double) {
        let window = min(120, duration * 0.1)
        func words(_ text: String) -> String {
            text.lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
        }
        let name = words(show)
        func identifiesShow(_ text: String) -> Bool {
            !name.isEmpty && (" " + text + " ").contains(" " + name + " ")
        }
        for segment in speech where segment.end <= window || segment.start >= duration - window {
            let text = words(segment.text)
            guard segment.end - segment.start <= 15, text.split(separator: " ").count <= 30 else { continue }
            if intro == nil, segment.end <= window, identifiesShow(text),
               text == name || text.hasPrefix("welcome to ") || text.hasPrefix("hello this is ") || text.hasPrefix("you re listening to ") {
                intro = segment.id
            }
            if segment.start >= duration - window,
               ["thanks for listening", "thank you for listening", "thanks for tuning in"].contains(text) ||
               (identifiesShow(text) && (text.hasPrefix("that was ") || text.hasPrefix("but for now that was "))) {
                outro = segment.id
            }
        }
    }
    // Repair previously published rows before the player can use them, without running the model.
    func repairing(_ chapters: [Chapter]) -> [Chapter]? {
        var result: [Chapter] = []
        var changed = false
        var previousRestored = false
        for var chapter in chapters {
            let eligible: Int?
            switch chapter.kind {
            case .intro: eligible = intro
            case .outro: eligible = outro
            default:
                result.append(chapter)
                previousRestored = false
                continue
            }
            if let eligible, chapter.id == "\(eligible)-\(eligible)" {
                result.append(chapter)
                previousRestored = false
                continue
            }
            changed = true
            if previousRestored, let last = result.last, chapter.start - last.end <= 3 {
                result[result.count - 1].end = max(last.end, chapter.end)
                if let first = last.id.split(separator: "-").first, let end = chapter.id.split(separator: "-").last {
                    result[result.count - 1].id = "\(first)-\(end)"
                }
            } else {
                chapter.title = "Editorial content"
                chapter.marker = .content
                chapter.isAdvertisement = false
                chapter.inclusionOverride = nil
                result.append(chapter)
            }
            previousRestored = true
        }
        return changed ? result : nil
    }

}

struct TranscriptChunk: Sendable {
    var body: [TranscriptSegment]
    var context: [TranscriptSegment]
    var progress = ""
    var partition = ""
    var bookends = EpisodeBookends()
    /// Episode whose analysis log records this chunk, when logging is on.
    var logID: UUID? = nil
}

protocol AnalysisEngine: Sendable {
    var unavailableReason: String? { get }
    func checkLanguage(_ language: String) throws
    func transcribe(_ url: URL, language: String) async throws -> SpeechService.Result
    func generate(_ chunk: TranscriptChunk, duration: Double) async throws -> [Chapter]
}

struct OnDeviceAnalysisEngine: AnalysisEngine {
    var unavailableReason: String? { AIAvailability.message }
    func checkLanguage(_ language: String) throws {
        guard SystemLanguageModel.default.supportsLocale(Locale(identifier: language)) else {
            throw AppFailure.message("Apple Intelligence does not support this podcast's language (\(language)).")
        }
    }
    func transcribe(_ url: URL, language: String) async throws -> SpeechService.Result {
        try await SpeechService.transcribe(url, language: language)
    }
    func generate(_ chunk: TranscriptChunk, duration: Double) async throws -> [Chapter] {
        try await ModelAnalysis.classify(chunk, duration: duration, attempt: ModelAnalysis.markers)
    }
}

@Observable @MainActor final class AnalysisCoordinator {
    private weak var store: AppStore?
    private let engine: any AnalysisEngine
    private var task: Task<Void, Never>?
    private(set) var activeID: UUID?
    private var suspended = false
    private var retryAfter: Date?
    private var retryWake: Task<Void, Never>?
    private let busyDelay: TimeInterval

    init(store: AppStore, engine: any AnalysisEngine = OnDeviceAnalysisEngine(), busyDelay: TimeInterval = 60) {
        self.store = store
        self.engine = engine
        self.busyDelay = busyDelay
    }
    func cancel(_ id: UUID) {
        if activeID == id { task?.cancel() }
    }
    func pause() {
        suspended = true
        task?.cancel()
        retryWake?.cancel()
        retryWake = nil
    }
    func waitForPending() async {
        resume()
        await task?.value
    }
    func resume() {
        suspended = false
        guard task == nil, let store else { return }
        if let retryAfter, retryAfter > .now {
            scheduleRetry(at: retryAfter)
            return
        }
        retryAfter = nil
        retryWake?.cancel()
        retryWake = nil
        let unavailable = store.shortcutChapterAutomationEnabled ? nil : engine.unavailableReason
        let pending = store.episodes.filter { episode in
            guard episode.pendingGeneration, let mediaID = episode.localFilename else { return false }
            if let unavailable, episode.savedTranscriptMediaID == mediaID, !episode.savedTranscript.isEmpty {
                if episode.analysisError != unavailable || episode.analysisState != "Waiting for Apple Intelligence" {
                    episode.analysisState = "Waiting for Apple Intelligence"
                    episode.analysisError = unavailable
                    store.persist()
                }
                return false
            }
            return true
        }
        guard !pending.isEmpty else { return }
        task = Task {
            for episode in pending {
                if Task.isCancelled { break }
                guard episode.pendingGeneration, episode.localFilename != nil else { continue }
                activeID = episode.id
                do { try await process(episode, store: store) }
                catch is CancellationError {
                    if !episode.hasImportedChapters { episode.analysisState = "Analysis paused" }
                    store.persist()
                } catch where ModelAnalysis.Failure(error)?.isBusy == true {
                    // System throttling is temporary: keep the checkpoint and retry later.
                    episode.analysisState = "Waiting for Apple Intelligence"
                    episode.analysisError = "Apple Intelligence is busy or limiting requests. Analysis will resume automatically."
                    store.persist()
                    retryAfter = .now.addingTimeInterval(busyDelay)
                    break
                } catch {
                    if Task.isCancelled {
                        if !episode.hasImportedChapters { episode.analysisState = "Analysis paused" }
                        store.persist()
                        continue
                    }
                    episode.analysisState = "Generation failed"
                    episode.analysisError = error.localizedDescription
                    AnalysisLog.append("FAILED: \(error.localizedDescription)", to: AnalysisLog.target(episode.id))
                    episode.pendingGeneration = false
                    store.persist()
                    store.report(error)
                }
            }
            activeID = nil
            task = nil
            if !suspended { resume() }
        }
    }

    private func scheduleRetry(at date: Date) {
        guard retryWake == nil else { return }
        retryWake = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, date.timeIntervalSinceNow)))
            guard !Task.isCancelled, let self else { return }
            self.retryWake = nil
            if !self.suspended { self.resume() }
        }
    }

    private func process(_ episode: Episode, store: AppStore) async throws {
        guard let url = store.audioURL(episode), let mediaID = episode.localFilename,
              let podcast = store.podcast(for: episode) else {
            throw AppFailure.message("Download this episode before generating chapters.")
        }
        let checkpointPrompt = ChapterAnalysisVersion.prefix
        let speech = try await prepareTranscript(episode, url: url, mediaID: mediaID, language: podcast.language, store: store)
        if store.shortcutChapterAutomationEnabled {
            // The Shortcut supplies chapters from the saved transcript through Import Chapters.
            episode.pendingGeneration = false
            episode.analysisState = episode.hasImportedChapters ? "Chapters ready" : "Waiting for Shortcut chapters"
            try store.save()
            AppLog.chapters.notice("Transcript ready for Shortcut: \(episode.id.uuidString, privacy: .public)")
            store.dispatchShortcutChapters()
            return
        }
        if episode.workingMediaID != mediaID || episode.workingPrompt?.hasPrefix(checkpointPrompt) != true {
            episode.workingMediaID = mediaID
            episode.workingPrompt = checkpointPrompt
            episode.workingChapters = []
            episode.completedChunks = 0
        }
        if let unavailable = engine.unavailableReason {
            episode.analysisState = "Waiting for Apple Intelligence"
            episode.analysisError = unavailable
            try store.save()
            return
        }
        try engine.checkLanguage(podcast.language)
        guard let duration = episode.duration else { throw AppFailure.message("Audio duration is unavailable.") }
        let (bookends, chunks) = try await ChapterValidation.prepare(speech, show: podcast.title, duration: duration)
        try checkCurrentJob(episode, mediaID: mediaID)
        guard (0...chunks.count).contains(episode.completedChunks) else {
            episode.workingChapters = []
            episode.completedChunks = 0
            try store.save()
            throw AppFailure.message("The chapter checkpoint could not be resumed. Retry using the saved transcript.")
        }
        episode.analysisError = nil
        let retryingUnclassified = episode.completedChunks == chunks.count &&
            episode.workingChapters.contains { $0.unclassified == true }
        let logID = AnalysisLog.target(episode.id)
        if logID != nil {
            let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
            func bookend(_ id: Int?) -> String {
                id.flatMap { id in speech.first { $0.id == id } }.map(AnalysisLog.line) ?? "none"
            }
            AnalysisLog.append("""

            ==== \(Date.now.ISO8601Format()) On-device chapter analysis
            Episode: \(episode.title) (\(podcast.title))
            Build \(build), \(ProcessInfo.processInfo.operatingSystemVersionString), \(ChapterAnalysisVersion.prefix.trimmingCharacters(in: .newlines))
            Media \(mediaID), duration \(AnalysisLog.time(duration)), \(speech.count) segments in \(chunks.count) chunks
            Resuming at chunk \(episode.completedChunks + 1)\(retryingUnclassified ? ", retrying unclassified sections" : "")
            Intro candidate: \(bookend(bookends.intro))
            Outro candidate: \(bookend(bookends.outro))
            """, to: logID)
        }
        if retryingUnclassified {
            // Snapshot the original spans so each is retried only once per explicit attempt.
            let spans = episode.workingChapters.filter { $0.unclassified == true }
            for (index, span) in spans.enumerated() {
                try Task.checkCancellation()
                let slice = try ModelAnalysis.segments(for: span, in: speech)
                let before = speech[..<slice.startIndex].suffix(2)
                let after = speech[slice.endIndex...].prefix(2)
                guard let position = episode.workingChapters.firstIndex(where: { $0.id == span.id }) else {
                    throw ChapterValidation.InvalidOutput.invalidBoundaries
                }
                let chunk = TranscriptChunk(body: Array(slice), context: Array(before) + Array(after),
                                            progress: "Retrying section \(index + 1) of \(spans.count)", bookends: bookends,
                                            logID: logID)
                let result = try await generate(chunk, episode: episode, duration: duration, mediaID: mediaID, store: store)
                episode.workingChapters.replaceSubrange(position...position, with: result)
                try store.save()
            }
        }
        for index in episode.completedChunks..<chunks.count {
            try Task.checkCancellation()
            var chunk = chunks[index]
            chunk.bookends = bookends
            chunk.logID = logID
            chunk.progress = "Generating chapters \(index + 1) of \(chunks.count)"
            let result = try await generate(chunk, episode: episode, duration: duration, mediaID: mediaID, store: store)
            episode.workingChapters += result
            episode.completedChunks = index + 1
            try store.save()
        }
        let reconciled = ChapterValidation.leadingIntoMarkers(
            try await ChapterValidation.reconcileForPublication(episode.workingChapters), transcript: speech
        )
        try checkCurrentJob(episode, mediaID: mediaID)
        try publish(reconciled, for: episode, mediaID: mediaID, preserveChoices: retryingUnclassified, store: store)
    }

    private func checkCurrentJob(_ episode: Episode, mediaID: String) throws {
        try Task.checkCancellation()
        guard activeID == episode.id, episode.pendingGeneration, episode.localFilename == mediaID else {
            throw CancellationError()
        }
    }

    private func publish(_ reconciled: [Chapter], for episode: Episode, mediaID: String, preserveChoices: Bool,
                         store: AppStore) throws {
        var chapters = store.applyingChapterDefaults(to: reconciled, podcastID: episode.podcastID)
        let previousChapters = episode.chapters
        let previousMediaID = episode.analysisMediaID
        let previousPrompt = episode.analysisPrompt
        if preserveChoices && previousMediaID == mediaID {
            let choices = Dictionary(grouping: previousChapters, by: \.id)
            for i in chapters.indices {
                let chapter = chapters[i]
                if let previous = choices[chapter.id]?.first(where: {
                    $0.start == chapter.start && $0.end == chapter.end && $0.kind == chapter.kind
                }) {
                    chapters[i].inclusionOverride = previous.inclusionOverride
                }
            }
        }
        let unclassified = chapters.filter { $0.unclassified == true }
        let invalid = unclassified.filter { $0.unclassifiedReason == .invalidBoundaries }.count
        let declined = unclassified.count - invalid
        let noneClassified = !chapters.isEmpty && unclassified.count == chapters.count
        let preservePrevious = noneClassified && previousMediaID == mediaID && previousChapters.contains { $0.unclassified != true }
        if !preservePrevious {
            episode.chapters = chapters
            episode.analysisMediaID = mediaID
            episode.analysisPrompt = ChapterAnalysisVersion.prefix
        }
        var warnings: [String] = []
        if declined > 0 {
            warnings.append("Apple Intelligence declined \(declined) section\(declined == 1 ? "" : "s").")
        }
        if invalid > 0 {
            warnings.append("Apple Intelligence returned invalid marker boundaries for \(invalid) section\(invalid == 1 ? "" : "s").")
        }
        if !unclassified.isEmpty {
            warnings.append(preservePrevious ? "Your previous chapters have been kept." : "Unclassified speech is selected by default.")
        }
        if noneClassified { episode.analysisState = "No sections classified" }
        else if !unclassified.isEmpty { episode.analysisState = "Partially classified" }
        else { episode.analysisState = "Chapters ready" }
        episode.analysisError = warnings.isEmpty ? nil : warnings.joined(separator: " ")
        episode.pendingGeneration = false
        if let logID = AnalysisLog.target(episode.id) {
            AnalysisLog.append("""

            PUBLISHED \(episode.analysisState)\(preservePrevious ? " (previous chapters kept)" : ""):
            \(AnalysisLog.describe(chapters))\(warnings.isEmpty ? "" : "\nWarnings: " + warnings.joined(separator: " "))
            \(AnalysisLog.unmarkedCues(chapters, transcript: episode.savedTranscript))
            """, to: logID)
        }
        do { try store.save() }
        catch {
            episode.chapters = previousChapters
            episode.analysisMediaID = previousMediaID
            episode.analysisPrompt = previousPrompt
            throw error
        }
    }

    private func prepareTranscript(_ episode: Episode, url: URL, mediaID: String, language: String,
                                   store: AppStore) async throws -> [TranscriptSegment] {
        let speech: [TranscriptSegment]
        if episode.savedTranscriptMediaID == mediaID, !episode.savedTranscript.isEmpty {
            speech = episode.savedTranscript
        } else {
            episode.analysisState = "Transcribing audio"
            episode.analysisError = nil
            try store.save()
            let result = try await engine.transcribe(url, language: language)
            try Task.checkCancellation()
            guard episode.localFilename == mediaID else { throw CancellationError() }
            guard !result.segments.isEmpty, result.duration.isFinite, result.duration > 0 else {
                throw AppFailure.message("No timestamped speech was found in this download.")
            }
            speech = result.segments
            episode.duration = result.duration
        }
        if episode.transcriptMediaID != mediaID || !episode.workingTranscript.isEmpty || episode.transcript.isEmpty {
            episode.transcript = speech
            episode.transcriptMediaID = mediaID
            episode.workingTranscript = []
        }
        episode.analysisState = "Transcript ready"
        try store.save()
        try? FileManager.default.removeItem(at: url.appendingPathExtension("speech"))
        return speech
    }

    private func generate(_ chunk: TranscriptChunk, episode: Episode, duration: Double,
                          mediaID: String, store: AppStore) async throws -> [Chapter] {
        episode.analysisState = chunk.progress
        try store.save()
        do {
            let chapters = try await engine.generate(chunk, duration: duration)
            try Task.checkCancellation()
            guard episode.localFilename == mediaID else { throw CancellationError() }
            return chapters
        } catch {
            if error is CancellationError || ModelAnalysis.Failure(error)?.isBusy == true { throw error }
            throw AppFailure.message("\(chunk.progress): \(error.localizedDescription)")
        }
    }
}
