import Accelerate
import AVFoundation
import OSLog

/// Measurements are accumulated across decoder reads, so a short read does not
/// create an artificial window boundary.
struct SilenceDetector {
    private var levels: [Float] = []
    private var histogram = Array(repeating: 0, count: 101)

    init(estimatedWindows: Int = 0) {
        levels.reserveCapacity(min(max(0, estimatedWindows), 2_000_000))
    }

    mutating func append(rms: Float, peak: Float) throws {
        guard rms.isFinite, peak.isFinite, rms >= 0, peak >= 0 else {
            throw SilenceAnalysisService.Failure.invalidMeasurements
        }
        let db = 20 * log10f(max(rms, 0.00001))
        guard db.isFinite else { throw SilenceAnalysisService.Failure.invalidMeasurements }
        histogram[Int(min(100, max(0, -db)))] += 1
        levels.append(peak > 0.016 ? 0 : db)
    }

    func pauses(sampleRate: Double, framesPerWindow: Int64, frameCount: Int64) throws -> [Range<Double>] {
        guard sampleRate.isFinite, sampleRate > 0, framesPerWindow > 0, frameCount > 0,
              !levels.isEmpty, (frameCount - 1) / framesPerWindow + 1 == Int64(levels.count) else {
            throw SilenceAnalysisService.Failure.invalidMeasurements
        }
        var quiet = 0, floorDB: Float = -100
        for index in histogram.indices.reversed() {
            quiet += histogram[index]
            if quiet > levels.count / 10 { floorDB = -Float(index); break }
        }
        // Uniformly quiet material may be soft speech.
        var loud = 0, referenceDB: Float = -100
        for index in histogram.indices {
            loud += histogram[index]
            if loud > levels.count / 20 { referenceDB = -Float(index); break }
        }
        let threshold = min(-48, referenceDB - 24, max(-68, floorDB + 6))
        var pauses = [Range<Double>]()
        var start = 0
        for index in 0...levels.count {
            if index.isMultiple(of: 8192) { try Task.checkCancellation() }
            if index < levels.count && levels[index] < threshold { continue }
            let endFrame = index == levels.count ? frameCount : Int64(index) * framesPerWindow
            let beginFrame = min(frameCount, Int64(start) * framesPerWindow)
            let end = Double(endFrame) / sampleRate
            let begin = Double(beginFrame) / sampleRate
            if end - begin >= 0.499999 { pauses.append(begin..<end) }
            start = index + 1
        }
        return pauses
    }

    var windowCount: Int { levels.count }
}

enum SilenceAnalysisService {
    struct Result: Sendable {
        let pauses: [Range<Double>]
        let sampleRate: Double
        let frameCount: Int64
        var duration: Double { Double(frameCount) / sampleRate }
    }

    enum Failure: String, Error {
        case unsupportedAudio, invalidFormat, decoding, invalidMeasurements, durationMismatch
        case trackLayout, trackTimeRange, compositionValidation, playbackItem, seek, stall, sourceChanged
    }

    static func validateTrackLayout(_ tracks: [AVAssetTrack]) throws -> AVAssetTrack {
        guard tracks.count == 1, let track = tracks.first else { throw Failure.trackLayout }
        return track
    }

    static func validateTrackRange(_ range: CMTimeRange, duration: Double) throws {
        guard duration.isFinite, duration > 0, range.isValid, !range.isEmpty,
              range.start == .zero, range.duration.isNumeric,
              range.duration.seconds.isFinite, range.duration.seconds > 0,
              abs(range.duration.seconds - duration) < 0.05 else {
            throw Failure.trackTimeRange
        }
    }

    @concurrent static func cachedAnalysis(_ url: URL, duration: Double,
                                           cache: SilenceCache = .shared) async throws -> [Range<Double>] {
        let identity: SilenceCache.Identity?
        do {
            identity = try await cache.identity(for: url)
        } catch {
            try Task.checkCancellation()
            AppLog.playback.notice("Silence cache identity unavailable code=\((error as NSError).code, privacy: .public)")
            identity = nil
        }
        try Task.checkCancellation()
        if let identity {
            do {
                if let ranges = try await cache.load(identity: identity, audio: url, duration: duration) {
                    try Task.checkCancellation()
                    return ranges
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                AppLog.playback.notice("Silence cache read failed code=\((error as NSError).code, privacy: .public)")
            }
        }
        let result: Result
        do {
            result = try await analyseResult(url, duration: duration)
        } catch Failure.decoding {
            try Task.checkCancellation()
            AppLog.playback.notice("Retrying silence analysis after decoding failure")
            result = try await analyseResult(url, duration: duration)
        }
        try Task.checkCancellation()
        if let identity {
            do {
                guard try await cache.identity(for: url) == identity else { throw Failure.sourceChanged }
            } catch {
                try Task.checkCancellation()
                throw Failure.sourceChanged
            }
            Task(priority: .utility) {
                do { try await cache.save(result, identity: identity, audio: url, duration: duration) }
                catch { AppLog.playback.notice("Silence cache write failed code=\((error as NSError).code, privacy: .public)") }
            }
        }
        return result.pauses
    }

    // Decoding stays on the generic executor. Retain only window measurements.
    @concurrent static func analyse(_ url: URL, duration: Double) async throws -> [Range<Double>] {
        try await analyseResult(url, duration: duration).pauses
    }

    @concurrent static func analyseResult(_ url: URL, duration: Double) async throws -> Result {
        try Task.checkCancellation()
        let started = ContinuousClock.now
        AppLog.playback.notice("Silence analysis started duration=\(duration, privacy: .public)s")
        guard duration.isFinite, duration > 0 else { throw Failure.durationMismatch }
        let file: AVAudioFile
        do { file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false) }
        catch {
            try Task.checkCancellation()
            let failure = error as NSError
            if failure.domain == NSCocoaErrorDomain || failure.domain == NSPOSIXErrorDomain {
                throw Failure.decoding
            }
            throw Failure.unsupportedAudio
        }
        let format = file.processingFormat
        let windowFrames = (format.sampleRate * 0.02).rounded()
        let fileLength = file.length
        guard format.sampleRate.isFinite, format.sampleRate > 0, windowFrames >= 1,
              windowFrames <= Double(AVAudioFrameCount.max / 50), format.channelCount > 0,
              fileLength > 0 else { throw Failure.invalidFormat }
        let frames = AVAudioFrameCount(windowFrames)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames * 50),
              let channels = buffer.floatChannelData else { throw Failure.invalidFormat }
        let channelCount = Int(format.channelCount)
        var sums = Array(repeating: Float.zero, count: channelCount)
        var peaks = Array(repeating: Float.zero, count: channelCount)
        var windowLength = 0
        var processed: Int64 = 0
        let estimate = min((fileLength - 1) / Int64(frames) + 1, 2_000_000)
        var detector = SilenceDetector(estimatedWindows: Int(estimate))

        func finishWindow() throws {
            var rms: Float = 0, peak: Float = 0
            for channel in 0..<channelCount {
                guard sums[channel].isFinite, peaks[channel].isFinite else { throw Failure.invalidMeasurements }
                rms = max(rms, sqrt(sums[channel] / Float(windowLength)))
                peak = max(peak, peaks[channel])
                sums[channel] = 0
                peaks[channel] = 0
            }
            try detector.append(rms: rms, peak: peak)
            windowLength = 0
        }

        while file.framePosition < fileLength {
            try Task.checkCancellation()
            let previousPosition = file.framePosition
            do { try file.read(into: buffer, frameCount: buffer.frameCapacity) }
            catch {
                try Task.checkCancellation()
                throw Failure.decoding
            }
            guard buffer.frameLength > 0, file.framePosition > previousPosition else { throw Failure.decoding }
            var offset = 0
            while offset < Int(buffer.frameLength) {
                let count = min(Int(frames) - windowLength, Int(buffer.frameLength) - offset)
                let length = vDSP_Length(count)
                if windowLength == 0, count == Int(frames) {
                    var energy: Float = 0, peak: Float = 0
                    for channel in 0..<channelCount {
                        let samples = channels[channel] + offset
                        var rms: Float = 0, maximum: Float = 0
                        vDSP_rmsqv(samples, 1, &rms, length)
                        vDSP_maxmgv(samples, 1, &maximum, length)
                        guard rms.isFinite, maximum.isFinite else { throw Failure.invalidMeasurements }
                        energy = max(energy, rms)
                        peak = max(peak, maximum)
                    }
                    try detector.append(rms: energy, peak: peak)
                    processed += Int64(count)
                    offset += count
                    continue
                }
                for channel in 0..<channelCount {
                    let samples = channels[channel] + offset
                    var sum: Float = 0, maximum: Float = 0
                    vDSP_svesq(samples, 1, &sum, length)
                    vDSP_maxmgv(samples, 1, &maximum, length)
                    guard sum.isFinite, maximum.isFinite else { throw Failure.invalidMeasurements }
                    sums[channel] += sum
                    peaks[channel] = max(peaks[channel], maximum)
                }
                windowLength += count
                processed += Int64(count)
                offset += count
                if windowLength == Int(frames) { try finishWindow() }
            }
        }
        if windowLength > 0 { try finishWindow() }
        let measured = Double(processed) / format.sampleRate
        guard measured.isFinite, abs(measured - duration) < 0.1 else { throw Failure.durationMismatch }
        let detected = try detector.pauses(sampleRate: format.sampleRate, framesPerWindow: Int64(frames), frameCount: processed)
        let pauses = detected.compactMap { pause -> Range<Double>? in
            let end = min(duration, pause.upperBound)
            return end - pause.lowerBound >= 0.499999 ? pause.lowerBound..<end : nil
        }
        let elapsed = started.duration(to: .now)
        AppLog.playback.notice("Silence analysis completed duration=\(measured, privacy: .public)s windows=\(detector.windowCount, privacy: .public) pauses=\(pauses.count, privacy: .public) elapsed=\(String(describing: elapsed), privacy: .public)")
        return Result(pauses: pauses, sampleRate: format.sampleRate, frameCount: processed)
    }

    @concurrent static func changedTimeline(pauses: [Range<Double>], level: SilenceLevel,
                                            speed: Double, current: SilenceTimeline) async -> SilenceTimeline? {
        let next = SilenceTimeline(pauses: pauses, level: level, speed: speed)
        return current.cuts == next.cuts ? nil : next
    }

    @concurrent static func composition(url: URL, timeline: SilenceTimeline, duration: Double) async throws -> AVComposition {
        try Task.checkCancellation()
        let started = ContinuousClock.now
        let source = AVURLAsset(url: url)
        let tracks: [AVAssetTrack]
        do { tracks = try await source.loadTracks(withMediaType: .audio) }
        catch is CancellationError { throw CancellationError() }
        catch { throw Failure.trackLayout }
        try Task.checkCancellation()
        let result = AVMutableComposition()
        let track = try validateTrackLayout(tracks)
        guard let output = result.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw Failure.compositionValidation }
        let range: CMTimeRange
        do { range = try await track.load(.timeRange) }
        catch is CancellationError { throw CancellationError() }
        catch { throw Failure.trackTimeRange }
        try Task.checkCancellation()
        try validateTrackRange(range, duration: duration)
        var segments = [AVCompositionTrackSegment]()
        var cursor = CMTime.zero, target = CMTime.zero
        func append(until end: CMTime) throws {
            guard end > cursor, end <= range.end else { throw Failure.trackTimeRange }
            let span = CMTimeRange(start: cursor, end: end)
            segments.append(AVCompositionTrackSegment(url: url, trackID: track.trackID, sourceTimeRange: span,
                                                       targetTimeRange: CMTimeRange(start: target, duration: span.duration)))
            target = target + span.duration
        }
        for cut in timeline.cuts {
            try Task.checkCancellation()
            try append(until: CMTime(value: cut.start, timescale: SilenceTimeline.timescale))
            cursor = CMTime(value: cut.end, timescale: SilenceTimeline.timescale)
        }
        try append(until: range.end)
        try Task.checkCancellation()
        do { try output.validateSegments(segments) }
        catch { throw Failure.compositionValidation }
        output.segments = segments
        let removed = timeline.cuts.reduce(0.0) { $0 + SilenceTimeline.seconds($1.end - $1.start) }
        AppLog.playback.notice("Silence composition prepared cuts=\(timeline.cuts.count, privacy: .public) removed=\(removed, privacy: .public)s elapsed=\(String(describing: started.duration(to: .now)), privacy: .public)")
        return result
    }
}
