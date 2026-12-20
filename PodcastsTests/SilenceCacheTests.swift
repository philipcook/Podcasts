import Foundation
import XCTest
@testable import Podcasts

final class SilenceCacheTests: XCTestCase {
    private func fixture() throws -> (URL, URL, SilenceCache) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let audio = root.appendingPathComponent(UUID().uuidString + ".caf")
        try Data(repeating: 1, count: 1024).write(to: audio)
        return (root, audio, SilenceCache(directory: root.appendingPathComponent("cache")))
    }

    func testRoundTripIncludingEmptyPausesAndRemoval() async throws {
        let (root, audio, cache) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let identity = try await cache.identity(for: audio)
        for ranges in [[1.0..<2.0, 3.0..<4.0], []] {
            let result = SilenceAnalysisService.Result(pauses: ranges, sampleRate: 1_000, frameCount: 5_000)
            try await cache.save(result, identity: identity, audio: audio, duration: 5)
            let loaded = try await cache.load(identity: identity, audio: audio, duration: 5)
            XCTAssertEqual(loaded, ranges)
        }

        await cache.remove(audio: audio)
        let removed = try await cache.load(identity: identity, audio: audio, duration: 5)
        XCTAssertNil(removed)
    }

    func testStartupLookupDoesNotDecodeOnMissOrReuseReplacedAudio() async throws {
        let (root, audio, cache) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        // Fixture bytes are deliberately not decodable audio.
        let miss = try await cache.lookup(audio, duration: 5)
        XCTAssertNil(miss)
        let identity = try await cache.identity(for: audio)
        let result = SilenceAnalysisService.Result(pauses: [1..<2], sampleRate: 1000, frameCount: 5000)
        try await cache.save(result, identity: identity, audio: audio, duration: 5)
        let hit = try await cache.lookup(audio, duration: 5)
        XCTAssertEqual(hit, result.pauses)
        try Data(repeating: 2, count: 2048).write(to: audio)
        let replaced = try await cache.lookup(audio, duration: 5)
        XCTAssertNil(replaced)
    }

    func testWarmCacheDoesNotDecodeAudio() async throws {
        let (root, audio, cache) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let identity = try await cache.identity(for: audio)
        let result = SilenceAnalysisService.Result(pauses: [1..<2], sampleRate: 1_000, frameCount: 5_000)
        try await cache.save(result, identity: identity, audio: audio, duration: 5)
        // The fixture is not audio: attempting a decode would fail.
        let pauses = try await SilenceAnalysisService.cachedAnalysis(audio, duration: 5, cache: cache)
        XCTAssertEqual(pauses, result.pauses)
    }

    func testConcurrentCacheReadsAgree() async throws {
        let (root, audio, cache) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let identity = try await cache.identity(for: audio)
        let result = SilenceAnalysisService.Result(pauses: [1..<2], sampleRate: 1_000, frameCount: 5_000)
        try await cache.save(result, identity: identity, audio: audio, duration: 5)
        async let first = cache.load(identity: identity, audio: audio, duration: 5)
        async let second = cache.load(identity: identity, audio: audio, duration: 5)
        let values = try await (first, second)
        XCTAssertEqual(values.0, result.pauses)
        XCTAssertEqual(values.1, result.pauses)
    }

    func testRedownloadDoesNotInheritAnEarlierRecord() async throws {
        let (root, audio, cache) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let identity = try await cache.identity(for: audio)
        let result = SilenceAnalysisService.Result(pauses: [1..<2], sampleRate: 1_000, frameCount: 5_000)
        try await cache.save(result, identity: identity, audio: audio, duration: 5)
        let replacement = root.appendingPathComponent(UUID().uuidString + ".caf")
        try Data(repeating: 1, count: 1024).write(to: replacement)
        let replacementIdentity = try await cache.identity(for: replacement)
        let ranges = try await cache.load(identity: replacementIdentity, audio: replacement, duration: 5)
        XCTAssertNil(ranges)
    }

    func testCancellationBeforeAndAfterLookup() async throws {
        let (root, audio, cache) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let identity = try await cache.identity(for: audio)
        let result = SilenceAnalysisService.Result(pauses: [], sampleRate: 1_000, frameCount: 5_000)
        try await cache.save(result, identity: identity, audio: audio, duration: 5)
        for cancelAfterLookup in [false, true] {
            let task = Task {
                if cancelAfterLookup {
                    _ = try await cache.load(identity: identity, audio: audio, duration: 5)
                }
                withUnsafeCurrentTask { $0?.cancel() }
                return try await SilenceAnalysisService.cachedAnalysis(audio, duration: 5, cache: cache)
            }
            do {
                _ = try await task.value
                XCTFail("Cancelled preparation must not return cached analysis")
            } catch is CancellationError { }
        }
    }

    func testFailedCacheWriteIsReported() async throws {
        let (root, audio, _) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let blocked = root.appendingPathComponent("blocked")
        try Data([1]).write(to: blocked)
        let cache = SilenceCache(directory: blocked)
        let identity = try await cache.identity(for: audio)
        let result = SilenceAnalysisService.Result(pauses: [], sampleRate: 1_000, frameCount: 5_000)
        do {
            try await cache.save(result, identity: identity, audio: audio, duration: 5)
            XCTFail("A cache directory that is a file must fail")
        } catch { }
    }

    func testInvalidAnalysisIsNotSaved() async throws {
        let (root, audio, cache) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let identity = try await cache.identity(for: audio)
        let result = SilenceAnalysisService.Result(pauses: [1..<3, 2..<4], sampleRate: 1_000, frameCount: 5_000)
        do {
            try await cache.save(result, identity: identity, audio: audio, duration: 5)
            XCTFail("Overlapping pauses must not be written")
        } catch { }
        let loaded = try await cache.load(identity: identity, audio: audio, duration: 5)
        XCTAssertNil(loaded)
    }

    func testChangedOrMissingDownloadCannotReuseRecord() async throws {
        let (root, audio, cache) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let identity = try await cache.identity(for: audio)
        let result = SilenceAnalysisService.Result(pauses: [1..<2], sampleRate: 1_000, frameCount: 5_000)
        try await cache.save(result, identity: identity, audio: audio, duration: 5)
        try Data(repeating: 2, count: 2048).write(to: audio)
        let changed = try await cache.identity(for: audio)
        XCTAssertNotEqual(identity, changed)
        let loaded = try await cache.load(identity: changed, audio: audio, duration: 5)
        XCTAssertNil(loaded)
        try FileManager.default.removeItem(at: audio)
        do {
            try await cache.save(result, identity: identity, audio: audio, duration: 5)
            XCTFail("Missing audio must not recreate its cache")
        } catch { }
    }

    func testDeletionPreventsLateAnalysisFromRecreatingCache() async throws {
        let (root, audio, cache) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let identity = try await cache.identity(for: audio)
        let result = SilenceAnalysisService.Result(pauses: [1..<2], sampleRate: 1_000, frameCount: 5_000)
        try await cache.save(result, identity: identity, audio: audio, duration: 5)
        try FileManager.default.removeItem(at: audio)
        await cache.remove(audio: audio)
        do {
            try await cache.save(result, identity: identity, audio: audio, duration: 5)
            XCTFail("A deleted download must not be cached")
        } catch { }
        let record = root.appendingPathComponent("cache").appendingPathComponent(audio.lastPathComponent + ".plist")
        XCTAssertFalse(FileManager.default.fileExists(atPath: record.path))
    }

    func testOrphanCleanupPreservesExistingDownloads() async throws {
        let (root, audio, cache) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let identity = try await cache.identity(for: audio)
        let result = SilenceAnalysisService.Result(pauses: [], sampleRate: 1_000, frameCount: 5_000)
        try await cache.save(result, identity: identity, audio: audio, duration: 5)
        let orphan = UUID().uuidString + ".caf"
        let orphanRecord = root.appendingPathComponent("cache").appendingPathComponent(orphan + ".plist")
        try Data("orphan".utf8).write(to: orphanRecord)
        await cache.pruneMissingAudio(in: root)
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphanRecord.path))
        let retained = try await cache.load(identity: identity, audio: audio, duration: 5)
        XCTAssertEqual(retained, [])
    }

    func testCorruptAndInvalidRecordsAreRejected() async throws {
        let (root, audio, cache) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let identity = try await cache.identity(for: audio)
        let directory = root.appendingPathComponent("cache")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let recordURL = directory.appendingPathComponent(audio.lastPathComponent + ".plist")
        try Data("truncated".utf8).write(to: recordURL)
        let corrupt = try await cache.load(identity: identity, audio: audio, duration: 5)
        XCTAssertNil(corrupt)
        let encoder = PropertyListEncoder()
        for intervals in [
            [SilenceCache.Interval(start: -1, end: 1)],
            [SilenceCache.Interval(start: 2, end: 3), .init(start: 1, end: 4)],
            [SilenceCache.Interval(start: 1, end: 6)]
        ] {
            let record = SilenceCache.Record(formatVersion: SilenceCache.formatVersion,
                                             algorithmVersion: SilenceCache.algorithmVersion,
                                             identity: identity, sampleRate: 1_000,
                                             frameCount: 5_000, assetDuration: 5, pauses: intervals)
            try encoder.encode(record).write(to: recordURL)
            let loaded = try await cache.load(identity: identity, audio: audio, duration: 5)
            XCTAssertNil(loaded)
        }
    }

    func testNonFiniteAndOverlappingRangesAreRejected() throws {
        let invalid: [[SilenceCache.Interval]] = [
            [.init(start: .nan, end: 1)],
            [.init(start: 0, end: .infinity)],
            [.init(start: 1, end: 3), .init(start: 2, end: 4)],
            [.init(start: 3, end: 4), .init(start: 1, end: 2)],
            [.init(start: -1, end: 1)]
        ]
        for intervals in invalid {
            XCTAssertThrowsError(try SilenceCache.validatedRanges(intervals, duration: 5, measured: 5))
        }
    }

    func testVersionAndDurationMismatchAreRejected() async throws {
        let (root, audio, cache) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let identity = try await cache.identity(for: audio)
        let directory = root.appendingPathComponent("cache")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let recordURL = directory.appendingPathComponent(audio.lastPathComponent + ".plist")
        for (format, algorithm, duration) in [(0, 1, 5.0), (1, 0, 5.0), (1, 1, 5.05), (1, 1, 6.0)] {
            let record = SilenceCache.Record(formatVersion: format, algorithmVersion: algorithm,
                                             identity: identity, sampleRate: 1_000, frameCount: 5_000,
                                             assetDuration: 5, pauses: [])
            try PropertyListEncoder().encode(record).write(to: recordURL)
            let loaded = try await cache.load(identity: identity, audio: audio, duration: duration)
            XCTAssertNil(loaded)
        }
    }
}
