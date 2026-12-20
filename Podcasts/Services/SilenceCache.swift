import Foundation
import OSLog

actor SilenceCache {
    static let shared = SilenceCache(directory: URL.cachesDirectory.appendingPathComponent("SilenceAnalysis", isDirectory: true))
    static let formatVersion = 1
    static let algorithmVersion = 1
    private static let maximumBytes = 8 * 1024 * 1024
    private static let maximumRanges = 100_000

    struct Identity: Codable, Equatable, Sendable {
        let filename: String
        let size: Int64
        let fileNumber: UInt64
        let modified: Date
        let created: Date
    }

    struct Interval: Codable, Sendable {
        let start: Double
        let end: Double
    }

    struct Record: Codable, Sendable {
        let formatVersion: Int
        let algorithmVersion: Int
        let identity: Identity
        let sampleRate: Double
        let frameCount: Int64
        let assetDuration: Double
        let pauses: [Interval]
    }

    private let directory: URL
    private var didPrune = false

    init(directory: URL) { self.directory = directory }

    private func validFilename(_ name: String) -> Bool {
        let url = URL(fileURLWithPath: name)
        return name == url.lastPathComponent && UUID(uuidString: url.deletingPathExtension().lastPathComponent) != nil
            && !url.pathExtension.isEmpty && url.pathExtension.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    func identity(for url: URL) throws -> Identity {
        let name = url.lastPathComponent
        guard url.isFileURL, validFilename(name) else { throw CacheFailure.invalidIdentity }
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard let size = (attributes[.size] as? NSNumber)?.int64Value, size > 0,
              let number = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value,
              let modified = attributes[.modificationDate] as? Date,
              let created = attributes[.creationDate] as? Date,
              attributes[.type] as? FileAttributeType == .typeRegular else {
            throw CacheFailure.invalidIdentity
        }
        return Identity(filename: name, size: size, fileNumber: number, modified: modified, created: created)
    }

    enum CacheFailure: String, Error {
        case invalidIdentity, invalidRecord, versionMismatch, identityMismatch, durationMismatch, invalidRanges
    }

    private func recordURL(_ identity: Identity) -> URL {
        directory.appendingPathComponent(identity.filename + ".plist")
    }

    static func validatedRanges(_ intervals: [Interval], duration: Double, measured: Double) throws -> [Range<Double>] {
        guard duration.isFinite, duration > 0, measured.isFinite, measured > 0,
              intervals.count <= maximumRanges else { throw CacheFailure.invalidRanges }
        var previous = 0.0
        var pauses: [Range<Double>] = []
        pauses.reserveCapacity(intervals.count)
        for (index, interval) in intervals.enumerated() {
            if index.isMultiple(of: 1024) { try Task.checkCancellation() }
            guard interval.start.isFinite, interval.end.isFinite, interval.start >= previous,
                  interval.end > interval.start, interval.end <= min(duration, measured) else {
                throw CacheFailure.invalidRanges
            }
            pauses.append(interval.start..<interval.end)
            previous = interval.end
        }
        return pauses
    }

    /// Startup must never fall through to decoding the entire file on a miss.
    func lookup(_ audio: URL, duration: Double) throws -> [Range<Double>]? {
        try load(identity: identity(for: audio), audio: audio, duration: duration)
    }

    func load(identity: Identity, audio: URL, duration: Double) throws -> [Range<Double>]? {
        try Task.checkCancellation()
        guard validFilename(identity.filename), identity.filename == audio.lastPathComponent else {
            throw CacheFailure.invalidIdentity
        }
        guard try self.identity(for: audio) == identity else { return nil }
        let url = recordURL(identity)
        let attributes: [FileAttributeKey: Any]
        do {
            attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
            AppLog.playback.notice("Silence cache miss")
            return nil
        }
        do {
            guard let size = (attributes[.size] as? NSNumber)?.intValue,
                  size > 0, size <= Self.maximumBytes else { throw CacheFailure.invalidRecord }
            let data = try Data(contentsOf: url)
            guard data.count <= Self.maximumBytes else { throw CacheFailure.invalidRecord }
            let record = try PropertyListDecoder().decode(Record.self, from: data)
            try Task.checkCancellation()
            guard record.formatVersion == Self.formatVersion, record.algorithmVersion == Self.algorithmVersion else {
                throw CacheFailure.versionMismatch
            }
            guard record.identity == identity else { throw CacheFailure.identityMismatch }
            guard record.sampleRate.isFinite, record.sampleRate > 0, record.frameCount > 0,
                  duration.isFinite, duration > 0, record.assetDuration == duration else {
                throw CacheFailure.durationMismatch
            }
            let measured = Double(record.frameCount) / record.sampleRate
            guard measured.isFinite, abs(measured - duration) < 0.1 else { throw CacheFailure.durationMismatch }
            let pauses = try Self.validatedRanges(record.pauses, duration: duration, measured: measured)
            guard try self.identity(for: audio) == identity else { return nil }
            AppLog.playback.notice("Silence cache hit pauses=\(pauses.count, privacy: .public)")
            return pauses
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            let reason = (error as? CacheFailure)?.rawValue ?? "readOrDecode"
            AppLog.playback.notice("Silence cache rejected record reason=\(reason, privacy: .public) code=\((error as NSError).code, privacy: .public)")
            do { try FileManager.default.removeItem(at: url) }
            catch { AppLog.playback.notice("Silence cache removal failed code=\((error as NSError).code, privacy: .public)") }
            return nil
        }
    }

    func save(_ result: SilenceAnalysisService.Result, identity: Identity, audio: URL, duration: Double) throws {
        guard validFilename(identity.filename), identity.filename == audio.lastPathComponent else {
            throw CacheFailure.invalidIdentity
        }
        guard try self.identity(for: audio) == identity else { return }
        guard result.pauses.count <= Self.maximumRanges, result.sampleRate.isFinite, result.sampleRate > 0,
              result.frameCount > 0, duration.isFinite, duration > 0, result.duration.isFinite,
              abs(result.duration - duration) < 0.1 else { throw CacheFailure.invalidRecord }
        var previous = 0.0
        for pause in result.pauses {
            guard pause.lowerBound.isFinite, pause.upperBound.isFinite, pause.lowerBound >= previous,
                  pause.upperBound > pause.lowerBound, pause.upperBound <= min(duration, result.duration) else {
                throw CacheFailure.invalidRecord
            }
            previous = pause.upperBound
        }
        let record = Record(formatVersion: Self.formatVersion, algorithmVersion: Self.algorithmVersion,
                            identity: identity, sampleRate: result.sampleRate, frameCount: result.frameCount,
                            assetDuration: duration,
                            pauses: result.pauses.map { Interval(start: $0.lowerBound, end: $0.upperBound) })
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let data = try encoder.encode(record)
        guard data.count <= Self.maximumBytes else { throw CacheFailure.invalidRecord }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var excludedDirectory = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try excludedDirectory.setResourceValues(values)
        guard try self.identity(for: audio) == identity else { return }
        try data.write(to: recordURL(identity), options: .atomic)
        AppLog.playback.notice("Silence cache saved pauses=\(result.pauses.count, privacy: .public)")
    }

    func remove(audio: URL) {
        let name = audio.lastPathComponent
        guard validFilename(name) else { return }
        let url = directory.appendingPathComponent(name + ".plist")
        do { try FileManager.default.removeItem(at: url) }
        catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile { }
        catch { AppLog.playback.notice("Silence cache removal failed code=\((error as NSError).code, privacy: .public)") }
    }

    func pruneMissingAudio(in audioDirectory: URL) {
        guard !didPrune else { return }
        didPrune = true
        let files: [URL]
        do {
            files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
            return
        } catch {
            AppLog.playback.notice("Silence cache cleanup failed code=\((error as NSError).code, privacy: .public)")
            return
        }
        for file in files where file.pathExtension == "plist" {
            let filename = file.deletingPathExtension().lastPathComponent
            guard validFilename(filename) else { continue }
            let audio = audioDirectory.appendingPathComponent(filename)
            do { _ = try FileManager.default.attributesOfItem(atPath: audio.path) }
            catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
                remove(audio: audio)
            } catch {
                AppLog.playback.notice("Silence cache audio check failed code=\((error as NSError).code, privacy: .public)")
            }
        }
    }
}
