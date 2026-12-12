import Accelerate
import AVFoundation
import OSLog

enum SilenceAnalysisService {
    enum Failure: Error { case unsupportedAudio }

    // Decoding stays on the generic executor. Retain only window measurements.
    @concurrent static func analyse(_ url: URL, duration: Double) async throws -> [Range<Double>] {
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        let format = file.processingFormat
        let frames = AVAudioFrameCount((format.sampleRate * 0.02).rounded())
        guard frames > 0, format.channelCount > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames * 50),
              let channels = buffer.floatChannelData else { throw Failure.unsupportedAudio }
        var levels = [Float]()
        var histogram = Array(repeating: 0, count: 101)
        while file.framePosition < file.length {
            try Task.checkCancellation()
            try file.read(into: buffer, frameCount: buffer.frameCapacity)
            guard buffer.frameLength > 0 else { throw Failure.unsupportedAudio }
            let count = Int(frames)
            for offset in stride(from: 0, to: Int(buffer.frameLength), by: count) {
                let length = vDSP_Length(min(count, Int(buffer.frameLength) - offset))
                var energy: Float = 0, peak: Float = 0
                for channel in 0..<Int(format.channelCount) {
                    let samples = channels[channel] + offset
                    var rms: Float = 0, maximum: Float = 0
                    vDSP_rmsqv(samples, 1, &rms, length)
                    vDSP_maxmgv(samples, 1, &maximum, length)
                    guard rms.isFinite, maximum.isFinite else { throw Failure.unsupportedAudio }
                    energy = max(energy, rms)
                    peak = max(peak, maximum)
                }
                let db = 20 * log10f(max(energy, 0.00001))
                histogram[Int(min(100, max(0, -db)))] += 1
                // Protect transients and speech on either stereo channel.
                levels.append(peak > 0.016 ? 0 : db)
            }
        }
        let step = Double(frames) / format.sampleRate
        guard abs(Double(levels.count) * step - duration) < 0.1 else { throw Failure.unsupportedAudio }
        var quiet = 0, floorDB: Float = -100
        for index in histogram.indices.reversed() {
            quiet += histogram[index]
            if quiet > levels.count / 10 { floorDB = -Float(index); break }
        }
        // A uniformly quiet recording may be soft speech. Require clear contrast
        // with louder material before treating room tone as a pause.
        var loud = 0, referenceDB: Float = -100
        for index in histogram.indices {
            loud += histogram[index]
            if loud > levels.count / 20 { referenceDB = -Float(index); break }
        }
        let threshold = min(-48, referenceDB - 24, max(-68, floorDB + 6))
        var pauses = [Range<Double>]()
        var start = 0
        for index in 0...levels.count {
            if index < levels.count && levels[index] < threshold { continue }
            let end = min(duration, Double(index) * step)
            let begin = Double(start) * step
            if end - begin >= 0.499999 { pauses.append(begin..<end) }
            start = index + 1
        }
        AppLog.playback.notice("Silence analysis found \(pauses.count, privacy: .public) pauses")
        return pauses
    }

    @concurrent static func changedTimeline(pauses: [Range<Double>], level: SilenceLevel,
                                            speed: Double, current: SilenceTimeline) async -> SilenceTimeline? {
        let next = SilenceTimeline(pauses: pauses, level: level, speed: speed)
        return current.cuts == next.cuts ? nil : next
    }

    @concurrent static func composition(url: URL, timeline: SilenceTimeline, duration: Double) async throws -> AVComposition {
        let source = AVURLAsset(url: url)
        let tracks = try await source.loadTracks(withMediaType: .audio)
        let result = AVMutableComposition()
        guard tracks.count == 1, let track = tracks.first,
              let output = result.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw Failure.unsupportedAudio }
        let range = try await track.load(.timeRange)
        guard range.start == .zero, abs(range.duration.seconds - duration) < 0.05 else { throw Failure.unsupportedAudio }
        var segments = [AVCompositionTrackSegment]()
        var cursor = CMTime.zero, target = CMTime.zero
        func append(until end: CMTime) throws {
            guard end > cursor else { throw Failure.unsupportedAudio }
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
        try output.validateSegments(segments)
        output.segments = segments
        return result
    }
}
