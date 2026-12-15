import AVFoundation
import FoundationModels
import Observation
import OSLog
import Speech

enum SpeechService {
    struct Result: Sendable { var segments: [TranscriptSegment]; var duration: Double }

    static func transcribe(_ url: URL, language: String) async throws -> Result {
        do {
            return try await transcribeFile(url, language: language)
        } catch let error as NSError where isUnexpectedEnd(error) {
            try Task.checkCancellation()
            AppLog.chapters.notice("Speech reached unexpected EOF. Retrying with a temporary audio export")
            do {
                return try await retryExport(url, language: language)
            } catch let retryError as NSError where isUnexpectedEnd(retryError) {
                try Task.checkCancellation()
                throw AppFailure.message("The audio ended unexpectedly during transcription. Remove the download and download the episode again.")
            }
        }
    }

    static func isUnexpectedEnd(_ error: NSError) -> Bool {
        error.domain == NSOSStatusErrorDomain && error.code == -39
    }

    static func matchesPlayback(_ duration: Double, original: Double) -> Bool {
        // Allow a little encoder padding, but never accept a shortened window as a complete episode.
        original.isFinite && original > 0 && duration.isFinite && duration > 0 && abs(duration - original) < 0.1
    }

    private static func retryExport(_ url: URL, language: String) async throws -> Result {
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration).seconds
        guard let export = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
            throw AppFailure.message("Could not prepare the downloaded audio for transcription.")
        }
        // Keep frame checkpoints separate. The export may use a different sample rate.
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".m4a")
        defer {
            try? FileManager.default.removeItem(at: copy.appendingPathExtension("speech"))
            try? FileManager.default.removeItem(at: copy)
        }
        try await export.export(to: copy, as: .m4a)
        try Task.checkCancellation()
        let exportedDuration = try await AVURLAsset(url: copy).load(.duration).seconds
        guard matchesPlayback(exportedDuration, original: duration) else {
            throw AppFailure.message("The audio length changed during transcription. Download the episode again.")
        }
        let result = try await transcribeFile(copy, language: language)
        guard matchesPlayback(result.duration, original: duration) else {
            throw AppFailure.message("The transcript length does not match the downloaded episode.")
        }
        AppLog.chapters.notice("Speech recovered from unexpected EOF using a temporary audio export")
        return result
    }

    private static func transcribeFile(_ url: URL, language: String) async throws -> Result {
        let source = try AVAudioFile(forReading: url)
        let rate = source.processingFormat.sampleRate
        guard rate.isFinite, rate > 0, source.length > 0 else {
            throw AppFailure.message("The audio has no valid duration.")
        }
        let window = AVAudioFramePosition(rate * 300)
        if source.length <= window { return try await recognise(url, language: language) }
        let checkpointURL = url.appendingPathExtension("speech")
        var checkpoint = PartialTranscript(frame: 0, language: language, segments: [])
        if FileManager.default.fileExists(atPath: checkpointURL.path),
           let saved = try? JSONDecoder().decode(PartialTranscript.self, from: Data(contentsOf: checkpointURL)),
           saved.language == language, (0...source.length).contains(saved.frame) {
            checkpoint = saved
        }
        source.framePosition = checkpoint.frame
        while checkpoint.frame < source.length {
            try Task.checkCancellation()
            let clip = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".caf")
            defer { try? FileManager.default.removeItem(at: clip) }
            let end = min(source.length, checkpoint.frame + window)
            try writeWindow(source, until: end, to: clip)
            let result = try await recognise(clip, language: language, allowSilence: true)
            try Task.checkCancellation()
            let offset = Double(checkpoint.frame) / rate
            let windowEnd = Double(end) / rate
            for segment in result.segments {
                checkpoint.segments.append(TranscriptSegment(id: checkpoint.segments.count,
                    start: segment.start + offset, end: min(segment.end + offset, windowEnd), text: segment.text))
            }
            checkpoint.frame = end
            try JSONEncoder().encode(checkpoint).write(to: checkpointURL, options: .atomic)
        }
        guard !checkpoint.segments.isEmpty else { throw AppFailure.message("No timestamped speech was found.") }
        return Result(segments: checkpoint.segments, duration: Double(source.length) / rate)
    }

    private struct PartialTranscript: Codable {
        var frame: AVAudioFramePosition
        var language: String
        var segments: [TranscriptSegment]
    }

    private static func writeWindow(_ input: AVAudioFile, until end: AVAudioFramePosition, to url: URL) throws {
        let format = input.processingFormat
        let output = try AVAudioFile(forWriting: url, settings: format.settings,
                                     commonFormat: format.commonFormat, interleaved: format.isInterleaved)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 32768) else {
            throw AppFailure.message("Could not allocate the transcription buffer.")
        }
        while input.framePosition < end {
            try Task.checkCancellation()
            let count = min(Int64(buffer.frameCapacity), end - input.framePosition)
            try input.read(into: buffer, frameCount: AVAudioFrameCount(count))
            guard buffer.frameLength > 0 else { throw NSError(domain: NSOSStatusErrorDomain, code: -39) }
            try output.write(from: buffer)
        }
    }

    private static func recognise(_ url: URL, language: String, allowSilence: Bool = false) async throws -> Result {
        guard SpeechTranscriber.isAvailable else { throw AppFailure.message("On-device transcription is unavailable on this iPhone.") }
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: language)) else {
            throw AppFailure.message("On-device transcription does not support this podcast's language (\(language)).")
        }
        let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [],
                                            reportingOptions: [], attributeOptions: [.audioTimeRange])
        let modules: [any SpeechModule] = [transcriber]
        if let request = try await AssetInventory.assetInstallationRequest(supporting: modules) {
            try await request.downloadAndInstall()
        }
        let analyzer = SpeechAnalyzer(modules: modules)
        let file = try AVAudioFile(forReading: url)
        let duration = Double(file.length) / file.processingFormat.sampleRate
        guard duration.isFinite, duration > 0 else { throw AppFailure.message("The downloaded audio has no valid duration.") }
        return try await withTaskCancellationHandler {
            let collector = Task { () throws -> [TranscriptSegment] in
                var segments: [TranscriptSegment] = []
                for try await result in transcriber.results {
                    try Task.checkCancellation()
                    for run in result.text.runs {
                        guard let range = run.audioTimeRange else { continue }
                        let text = String(result.text[run.range].characters).trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !text.isEmpty else { continue }
                        let start = range.start.seconds
                        let rawEnd = range.end.seconds
                        guard start.isFinite, start >= 0, start < duration, rawEnd.isFinite else { continue }
                        // The final speech run may include padding beyond the last audio frame.
                        let end = min(rawEnd, duration)
                        guard end > start else { continue }
                        segments.append(TranscriptSegment(id: segments.count, start: start, end: end, text: text))
                    }
                }
                return try passages(segments)
            }
            do {
                try await analyzer.start(inputAudioFile: file, finishAfterFile: true)
                let segments = try await collector.value
                guard allowSilence || !segments.isEmpty else { throw AppFailure.message("No timestamped speech was found in this audio.") }
                return Result(segments: segments, duration: duration)
            } catch {
                collector.cancel()
                await analyzer.cancelAndFinishNow()
                throw error
            }

        } onCancel: {
            Task { await analyzer.cancelAndFinishNow() }
        }
    }

    static func passages(_ words: [TranscriptSegment]) throws -> [TranscriptSegment] {
        var result: [TranscriptSegment] = []
        for word in words {
            guard word.start.isFinite, word.end.isFinite, word.start >= 0, word.end > word.start else {
                throw AppFailure.message("Speech recognition returned invalid timing.")
            }
            if let last = result.last, last.text.count + word.text.count < 180, word.start - last.end < 2,
               ![".", "?", "!"].contains(last.text.last.map(String.init) ?? "") {
                result[result.count - 1].text += " " + word.text
                result[result.count - 1].end = word.end
            } else {
                result.append(TranscriptSegment(id: result.count, start: word.start, end: word.end, text: word.text))
            }
        }
        return result
    }
}
