import AVFoundation
import XCTest
@testable import Podcasts

final class SilenceAnalysisTests: XCTestCase {
    private func audio(sampleRate: Double = 8_000, channels: AVAudioChannelCount = 1,
                       frames: Int, sample: (Int, Int) -> Float) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".caf")
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: channels))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
        buffer.frameLength = AVAudioFrameCount(frames)
        let data = try XCTUnwrap(buffer.floatChannelData)
        for channel in 0..<Int(channels) {
            for frame in 0..<frames { data[channel][frame] = sample(frame, channel) }
        }
        let file = try AVAudioFile(forWriting: url, settings: format.settings,
                                   commonFormat: .pcmFormatFloat32, interleaved: false)
        try file.write(from: buffer)
        return url
    }

    private func speech(_ frame: Int, rate: Double, amplitude: Double = 0.2) -> Float {
        let time = Double(frame) / rate
        let envelope = 0.65 + 0.35 * sin(2 * .pi * 3 * time)
        return Float(amplitude * envelope * sin(2 * .pi * 211 * time))
    }

    func testSilenceAndPartialFinalWindowUseActualFrames() async throws {
        let rate = 8_000.0
        let frames = 16_083
        let url = try audio(frames: frames) { frame, _ in
            frame < 8_000 ? self.speech(frame, rate: rate) : 0
        }
        defer { try? FileManager.default.removeItem(at: url) }
        let pauses = try await SilenceAnalysisService.analyse(url, duration: Double(frames) / rate)
        XCTAssertEqual(pauses.count, 1)
        let pause = try XCTUnwrap(pauses.first)
        XCTAssertEqual(pause.lowerBound, 1, accuracy: 1 / rate)
        XCTAssertEqual(pause.upperBound, Double(frames) / rate, accuracy: 1 / rate)
    }

    func testSpeechInEitherStereoChannelIsProtected() async throws {
        let rate = 8_000.0
        for audibleChannel in 0...1 {
            let url = try audio(channels: 2, frames: 24_000) { frame, channel in
                guard channel == audibleChannel, frame < 8_000 || frame >= 16_000 else { return 0 }
                return self.speech(frame, rate: rate)
            }
            defer { try? FileManager.default.removeItem(at: url) }
            let pauses = try await SilenceAnalysisService.analyse(url, duration: 3)
            XCTAssertEqual(pauses.count, 1)
            let pause = try XCTUnwrap(pauses.first)
            XCTAssertEqual(pause.lowerBound, 1, accuracy: 0.001)
            XCTAssertEqual(pause.upperBound, 2, accuracy: 0.001)
        }
    }

    func testStandardSampleRatesPreservePartialEndTime() async throws {
        for rate in [44_100.0, 48_000.0] {
            let frames = Int(rate * 2) + 37
            let url = try audio(sampleRate: rate, frames: frames) { frame, _ in
                Double(frame) < rate ? self.speech(frame, rate: rate) : 0
            }
            defer { try? FileManager.default.removeItem(at: url) }
            let pauses = try await SilenceAnalysisService.analyse(url, duration: Double(frames) / rate)
            let pause = try XCTUnwrap(pauses.first)
            XCTAssertEqual(pauses.count, 1)
            XCTAssertEqual(pause.lowerBound, 1, accuracy: 1 / rate)
            XCTAssertEqual(pause.upperBound, Double(frames) / rate, accuracy: 1 / rate)
        }
    }

    func testQuietMaterialAndCompleteSilenceStayPlayable() async throws {
        let rate = 16_000.0
        for amplitude in [0.0, 0.003] {
            let url = try audio(sampleRate: rate, frames: 32_000) { frame, _ in
                self.speech(frame, rate: rate, amplitude: amplitude)
            }
            defer { try? FileManager.default.removeItem(at: url) }
            let pauses = try await SilenceAnalysisService.analyse(url, duration: 2)
            XCTAssertTrue(pauses.isEmpty)
        }
    }

    func testBeginningSilenceAndShortPause() async throws {
        let rate = 8_000.0
        let url = try audio(frames: 24_000) { frame, _ in
            if frame < 4_800 || (12_800..<16_000).contains(frame) { return 0 }
            return self.speech(frame, rate: rate)
        }
        defer { try? FileManager.default.removeItem(at: url) }
        let pauses = try await SilenceAnalysisService.analyse(url, duration: 3)
        XCTAssertEqual(pauses.count, 1)
        let pause = try XCTUnwrap(pauses.first)
        XCTAssertEqual(pause.lowerBound, 0, accuracy: 0.001)
        XCTAssertEqual(pause.upperBound, 0.6, accuracy: 0.001)
    }

    func testRoomToneAndContinuousMusic() async throws {
        let rate = 8_000.0
        let room = try audio(frames: 24_000) { frame, _ in
            if (8_000..<16_000).contains(frame) { return 0.0001 }
            return self.speech(frame, rate: rate)
        }
        defer { try? FileManager.default.removeItem(at: room) }
        let pauses = try await SilenceAnalysisService.analyse(room, duration: 3)
        XCTAssertEqual(pauses.count, 1)
        XCTAssertEqual(try XCTUnwrap(pauses.first).lowerBound, 1, accuracy: 0.001)

        let music = try audio(frames: 24_000) { frame, _ in
            let time = Double(frame) / rate
            return Float(0.04 * sin(2 * .pi * 220 * time) + 0.03 * sin(2 * .pi * 330 * time))
        }
        defer { try? FileManager.default.removeItem(at: music) }
        let musicPauses = try await SilenceAnalysisService.analyse(music, duration: 3)
        XCTAssertTrue(musicPauses.isEmpty)
    }

    func testCacheFailureDoesNotPreventAnalysis() async throws {
        let rate = 8_000.0
        let audioURL = try audio(frames: 16_000) { frame, _ in
            frame < 8_000 ? self.speech(frame, rate: rate) : 0
        }
        let blocked = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data([0]).write(to: blocked)
        defer {
            try? FileManager.default.removeItem(at: audioURL)
            try? FileManager.default.removeItem(at: blocked)
        }
        let cache = SilenceCache(directory: blocked)
        let pauses = try await SilenceAnalysisService.cachedAnalysis(audioURL, duration: 2, cache: cache)
        XCTAssertEqual(pauses.count, 1)
        XCTAssertEqual(try XCTUnwrap(pauses.first).lowerBound, 1, accuracy: 0.001)
    }

    func testQuietSpeechAndTransientRemainOutsidePauses() async throws {
        let rate = 8_000.0
        let url = try audio(frames: 40_000) { frame, _ in
            if frame < 8_000 || frame >= 32_000 {
                return self.speech(frame, rate: rate)
            }
            if (16_000..<24_000).contains(frame) {
                return self.speech(frame, rate: rate, amplitude: 0.004)
            }
            return frame == 28_000 ? 0.5 : 0
        }
        defer { try? FileManager.default.removeItem(at: url) }
        let pauses = try await SilenceAnalysisService.analyse(url, duration: 5)
        XCTAssertFalse(pauses.isEmpty)
        for pause in pauses {
            XCTAssertFalse(pause.overlaps(2..<3))
            XCTAssertFalse(pause.contains(3.5))
            XCTAssertGreaterThanOrEqual(pause.lowerBound, 0)
            XCTAssertLessThanOrEqual(pause.upperBound, 5)
        }
    }

    func testDetectorMinimumPauseAndFiniteMeasurements() throws {
        var detector = SilenceDetector()
        for _ in 0..<50 { try detector.append(rms: 0.1, peak: 0.2) }
        for _ in 0..<25 { try detector.append(rms: 0, peak: 0) }
        for _ in 0..<24 { try detector.append(rms: 0.1, peak: 0.2) }
        let pauses = try detector.pauses(sampleRate: 1_000, framesPerWindow: 20, frameCount: 1_980)
        XCTAssertEqual(pauses, [1..<1.5])
        XCTAssertThrowsError(try detector.append(rms: .nan, peak: 0))
    }

    func testInvalidAudioAndCancellationFailWithoutResults() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".caf")
        try Data("not audio".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        do {
            _ = try await SilenceAnalysisService.analyse(url, duration: 1)
            XCTFail("Invalid audio must fail")
        } catch { }

        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await SilenceAnalysisService.analyse(url, duration: 1)
        }
        do {
            _ = try await task.value
            XCTFail("Cancellation must not return analysis")
        } catch is CancellationError { }
    }

    func testInvalidDurationIsReportedSeparately() async throws {
        let url = try audio(frames: 8_000) { _, _ in 0 }
        defer { try? FileManager.default.removeItem(at: url) }
        for duration in [Double.nan, .infinity, 0, 10] {
            do {
                _ = try await SilenceAnalysisService.analyse(url, duration: duration)
                XCTFail("Invalid or mismatched duration must fail")
            } catch let failure as SilenceAnalysisService.Failure {
                XCTAssertEqual(failure, .durationMismatch)
            }

        }
    }

    func testTrackRangesRequireDemonstrablyAlignedPlayableAudio() throws {
        let aligned = CMTimeRange(start: .zero, duration: CMTime(seconds: 10, preferredTimescale: 600))
        XCTAssertNoThrow(try SilenceAnalysisService.validateTrackRange(aligned, duration: 10))
        XCTAssertNoThrow(try SilenceAnalysisService.validateTrackRange(aligned, duration: 9.99))
        XCTAssertNoThrow(try SilenceAnalysisService.validateTrackRange(aligned, duration: 10.01))
        XCTAssertThrowsError(try SilenceAnalysisService.validateTrackRange(aligned, duration: 11))
        XCTAssertThrowsError(try SilenceAnalysisService.validateTrackRange(.invalid, duration: 10))
        XCTAssertThrowsError(try SilenceAnalysisService.validateTrackRange(.zero, duration: 10))
        let offset = CMTimeRange(start: CMTime(seconds: 1, preferredTimescale: 600), duration: aligned.duration)
        XCTAssertThrowsError(try SilenceAnalysisService.validateTrackRange(offset, duration: 11))
    }

    func testMultipleAudioTracksAreRejected() throws {
        let composition = AVMutableComposition()
        let first = try XCTUnwrap(composition.addMutableTrack(withMediaType: .audio,
                                                               preferredTrackID: kCMPersistentTrackID_Invalid))
        let second = try XCTUnwrap(composition.addMutableTrack(withMediaType: .audio,
                                                                preferredTrackID: kCMPersistentTrackID_Invalid))
        XCTAssertNoThrow(try SilenceAnalysisService.validateTrackLayout([first]))
        let invalidLayouts: [[AVAssetTrack]] = [[], [first, second]]
        for tracks in invalidLayouts {
            XCTAssertThrowsError(try SilenceAnalysisService.validateTrackLayout(tracks)) { error in
                XCTAssertEqual(error as? SilenceAnalysisService.Failure, .trackLayout)
            }
        }
    }

    func testAACSilenceDetectionWithinCodecTolerance() async throws {
        let rate = 44_100.0
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".m4a")
        defer { try? FileManager.default.removeItem(at: url) }
        func writeFixture() throws {
            let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1))
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(rate * 2)))
            buffer.frameLength = buffer.frameCapacity
            let channel = try XCTUnwrap(buffer.floatChannelData).pointee
            for frame in 0..<Int(buffer.frameLength) {
                channel[frame] = Double(frame) < rate ? self.speech(frame, rate: rate) : 0
            }
            let settings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate,
                AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64_000
            ]
            let file: AVAudioFile
            do {
                file = try AVAudioFile(forWriting: url, settings: settings,
                                       commonFormat: .pcmFormatFloat32, interleaved: false)
            } catch {
                throw XCTSkip("AAC encoding is unavailable in this environment")
            }
            try file.write(from: buffer)
        }
        try writeFixture()
        let duration = try await AVURLAsset(url: url).load(.duration).seconds
        let pauses = try await SilenceAnalysisService.analyse(url, duration: duration)
        let pause = try XCTUnwrap(pauses.first)
        // Codec priming and padding can move decoded boundaries relative to PCM.
        XCTAssertEqual(pause.lowerBound, 1, accuracy: 0.12)
        XCTAssertLessThanOrEqual(pause.upperBound, duration)
    }

    func testCompositionRetainsValidAudioAtBothEnds() async throws {
        let rate = 8_000.0
        let url = try audio(frames: 32_000) { frame, _ in
            (8_000..<24_000).contains(frame) ? self.speech(frame, rate: rate) : 0
        }
        defer { try? FileManager.default.removeItem(at: url) }
        let pauses = try await SilenceAnalysisService.analyse(url, duration: 4)
        let timeline = SilenceTimeline(pauses: pauses, level: .max)
        XCTAssertEqual(timeline.cuts.count, 2)
        let composition = try await SilenceAnalysisService.composition(url: url, timeline: timeline, duration: 4)
        let tracks = try await composition.loadTracks(withMediaType: .audio)
        XCTAssertEqual(tracks.count, 1)
        let duration = try await composition.load(.duration).seconds
        XCTAssertGreaterThan(duration, 2)
        XCTAssertLessThan(duration, 4)
    }
}
