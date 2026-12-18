import OSLog
import Foundation
import AVFoundation

final class DownloadManager: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    static let identifier = "org.philipcook.Podcasts.downloads"
    private weak var store: AppStore?
    private lazy var legacySession: URLSession = {
        let configuration = URLSessionConfiguration.background(withIdentifier: Self.identifier)
        configuration.sessionSendsLaunchEvents = true
        configuration.timeoutIntervalForRequest = 60
        return URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }()

    private lazy var session: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.waitsForConnectivity = true
        return URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }()
    private let finalisations = DispatchGroup()
    @MainActor private var validating = Set<String>()
    // Accessed only on the serial delegate queue of the new transfer session.
    private var progressPercent: [Int: Int] = [:]

    @MainActor init(store: AppStore) {
        self.store = store
        super.init()
    }

    static var directory: URL {
        URL.applicationSupportDirectory.appendingPathComponent("Audio", isDirectory: true)
    }

    private static let audioExtensions: Set<String> = ["mp3", "m4a", "m4b", "mp4", "aac", "wav", "aif", "aiff", "caf", "ogg", "oga", "opus", "flac"]
    private static let mimeExtensions = ["audio/mpeg": "mp3", "audio/mp3": "mp3", "audio/mp4": "m4a", "audio/x-m4a": "m4a",
                                         "audio/m4a": "m4a", "audio/aac": "aac", "audio/x-m4b": "m4b", "video/mp4": "mp4",
                                         "audio/wav": "wav", "audio/x-wav": "wav", "audio/ogg": "ogg", "audio/opus": "opus",
                                         "audio/flac": "flac", "audio/x-flac": "flac", "audio/aiff": "aiff", "audio/x-aiff": "aiff"]

    /// The local file extension for downloaded audio. URL paths such as `.php` or `.aspx` scripts do not
    /// describe the audio, so only known audio extensions are kept before falling back to the MIME type.
    static func audioFileExtension(url: URL?, mimeType: String?) -> String {
        if let ext = url?.pathExtension.lowercased(), audioExtensions.contains(ext) { return ext }
        if let mimeType, let ext = mimeExtensions[mimeType.lowercased()] { return ext }
        return "mp3"
    }

    static func responseError(response: HTTPURLResponse?, originalURL: URL?, responseURL: URL?) -> AppFailure? {
        if let response, !(200...299).contains(response.statusCode) {
            return .message("The audio server returned HTTP \(response.statusCode).")
        }
        guard let response, let responseURL,
              (200...299).contains(response.statusCode),
              FeedService.allowsRedirect(from: originalURL, to: responseURL) else {
            if originalURL?.scheme?.lowercased() == "https",
               responseURL?.scheme?.lowercased() == "http" {
                return .message("The audio server redirected from HTTPS to HTTP.")
            }
            return .message("The audio server did not return a successful HTTP or HTTPS response.")
        }
        return nil
    }

    static func prepareDirectory() throws {
        var directory = Self.directory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try directory.setResourceValues(values)
    }

    @MainActor func start(_ episode: Episode) throws {
        guard episode.localFilename == nil, episode.downloadState != "Downloading" else { return }
        guard store?.allowsRequestedDownload(episode) == true else {
            store?.cancelDownload(episode)
            return
        }
        let url = try FeedService.canonicalURL(episode.enclosureURL)
        let wifiOnly = store?.defaults.bool(forKey: "downloads.wifiOnly") == true
        if wifiOnly && store?.usesMobileData == true {
            guard episode.downloadState != "Waiting for Wi-Fi" else { return }
            episode.downloadState = "Waiting for Wi-Fi"
            episode.downloadProgress = 0
            try store?.save()
            return
        }
        if store?.deferNetworkWork == true {
            if episode.downloadState != "Waiting for connection" {
                episode.downloadToken = nil
                episode.downloadProgress = 0
                episode.downloadState = "Waiting for connection"
                AppLog.downloads.notice("Download waiting for connection")
                try store?.save()
            }
            return
        }
        try Self.prepareDirectory()
        var request = URLRequest(url: url)
        request.allowsCellularAccess = !wifiOnly
        let task = session.downloadTask(with: request)
        let token = UUID().uuidString
        task.taskDescription = "\(episode.id.uuidString)|\(token)"
        let previousAnalysis = (episode.analysisState, episode.analysisError)
        if episode.downloadState == "Download failed" {
            episode.analysisError = nil
            if episode.analysisState == "Download failed" { episode.analysisState = "Not generated" }
        }
        episode.downloadState = "Downloading"
        episode.downloadProgress = 0
        episode.downloadToken = token
        do { try store?.save() }
        catch {
            task.cancel()
            episode.downloadState = "Download failed"
            episode.downloadToken = nil
            (episode.analysisState, episode.analysisError) = previousAnalysis
            throw error
        }
        AppLog.downloads.notice("Download started: \(episode.id.uuidString, privacy: .public), placement=\(episode.placementRaw, privacy: .public), automatic Inbox request=\(episode.automaticInboxDownload, privacy: .public)")
        task.resume()
    }

    @MainActor func cancel(_ id: UUID, token: String?) {
        guard let token else { return }
        for transferSession in [session, legacySession] {
            transferSession.getAllTasks { tasks in
                tasks.filter { $0.taskDescription == id.uuidString + "|" + token }.forEach { $0.cancel() }
            }
        }
    }

    @MainActor func reconnect() {
        do { try Self.prepareDirectory() } catch { store?.report(error) }
        let pending = store?.episodes.compactMap { episode -> (Episode, String)? in
            guard episode.downloadState == "Downloading", let token = episode.downloadToken else { return nil }
            return (episode, token)
        } ?? []
        Task {
            let legacy = await legacySession.allTasks
            let active = await session.allTasks
            let stagedFiles = (try? FileManager.default.contentsOfDirectory(at: Self.directory, includingPropertiesForKeys: nil)) ?? []
            let descriptions = Set((active + legacy).compactMap(\.taskDescription))
            for (episode, token) in pending where episode.downloadToken == token && episode.downloadState == "Downloading" {
                if validating.contains(token) { continue }
                if let staged = stagedFiles.first(where: { $0.deletingPathExtension().lastPathComponent == token }) {
                    await validate(id: episode.id, token: token, file: staged)
                } else if !descriptions.contains(episode.id.uuidString + "|" + token) {
                    episode.downloadState = "Not downloaded"
                    do { try start(episode) }
                    catch {
                        episode.pendingGeneration = false
                        episode.analysisError = error.localizedDescription
                        store?.report(error)
                    }
                }
            }
            if store?.context.hasChanges == true { store?.persist() }
            store?.resumeAnalysis()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let id = episodeID(downloadTask) else { return }
        let token = downloadTask.taskDescription?.split(separator: "|").last.map(String.init)
        let progress = totalBytesExpectedToWrite > 0 ? min(1, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)) : 0
        if session.configuration.identifier == nil {
            let percent = Int(progress * 100)
            guard progressPercent[downloadTask.taskIdentifier] != percent else { return }
            progressPercent[downloadTask.taskIdentifier] = percent
        }
        Task { @MainActor [weak self] in
            guard let episode = self?.store?.episode(withID: id),
                  episode.downloadToken == token, episode.downloadState == "Downloading" else { return }
            episode.downloadProgress = progress
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let id = episodeID(downloadTask), let token = downloadTask.taskDescription?.split(separator: "|").last else { return }
        do {
            let response = downloadTask.response as? HTTPURLResponse
            let responseURL = response?.url
            if let error = Self.responseError(response: response,
                                               originalURL: downloadTask.originalRequest?.url,
                                               responseURL: responseURL) {
                let status = response.map { String($0.statusCode) } ?? "none"
                let originalScheme = downloadTask.originalRequest?.url?.scheme?.lowercased() ?? "none"
                let finalScheme = responseURL?.scheme?.lowercased() ?? "none"
                AppLog.downloads.error("Audio download response rejected: \(id.uuidString, privacy: .public), status=\(status, privacy: .public), originalScheme=\(originalScheme, privacy: .public), finalScheme=\(finalScheme, privacy: .public)")
                throw error
            }
            guard let response, let responseURL else {
                throw AppFailure.message("The audio server did not return a successful HTTP or HTTPS response.")
            }
            let ext = Self.audioFileExtension(url: downloadTask.originalRequest?.url, mimeType: response.mimeType)
            let destination = Self.directory.appendingPathComponent(String(token)).appendingPathExtension(ext)
            try Self.prepareDirectory()
            try FileManager.default.moveItem(at: location, to: destination)
            finalisations.enter()
            Task { @MainActor in
                defer { finalisations.leave() }
                await validate(id: id, token: String(token), file: destination)
            }
        } catch {
            fail(id, token: String(token), error: error)
        }
    }

    @MainActor private func validate(id: UUID, token: String, file: URL) async {
        guard validating.insert(token).inserted else { return }
        finalisations.enter()
        defer { validating.remove(token); finalisations.leave() }
        if store?.episode(withID: id)?.localFilename == file.lastPathComponent { return }
        do {
            #if !targetEnvironment(simulator)
            try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                                                  ofItemAtPath: file.path)
            #endif
            let asset = AVURLAsset(url: file)
            guard try await asset.load(.isPlayable) else { throw AppFailure.message("Downloaded audio is unplayable.") }
            let duration = try await asset.load(.duration).seconds
            guard duration.isFinite, duration > 0 else { throw AppFailure.message("Invalid audio duration.") }
            let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize.map(Int64.init)
            if try store?.acceptDownload(id: id, token: token, filename: file.lastPathComponent, duration: duration, fileSize: size) == true {
                store?.resumeAnalysis()
            } else {
                try FileManager.default.removeItem(at: file)
            }
        } catch {
            try? FileManager.default.removeItem(at: file)
            store?.downloadFailed(id: id, token: token, error: error)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if session.configuration.identifier == nil { progressPercent[task.taskIdentifier] = nil }
        if let error, let id = episodeID(task), let token = task.taskDescription?.split(separator: "|").last {
            fail(id, token: String(token), error: error)
        }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        finalisations.notify(queue: .main) {
            MainActor.assumeIsolated {
                AppDelegate.downloadCompletion?()
                AppDelegate.downloadCompletion = nil
            }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(FeedService.allowsRedirect(from: task.currentRequest?.url, to: request.url) ? request : nil)
    }

    private func episodeID(_ task: URLSessionTask) -> UUID? {
        task.taskDescription?.split(separator: "|").first.flatMap { UUID(uuidString: String($0)) }
    }
    private func fail(_ id: UUID, token: String, error: Error) {
        finalisations.enter()
        Task { @MainActor in
            defer { finalisations.leave() }
            store?.downloadFailed(id: id, token: token, error: error)
        }
    }
}
