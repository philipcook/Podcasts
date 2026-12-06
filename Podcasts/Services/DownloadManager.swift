import Foundation
import AVFoundation

final class DownloadManager: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    static let identifier = "org.philipcook.Podcasts.downloads"
    private weak var store: AppStore?
    private lazy var session: URLSession = {
        let configuration = URLSessionConfiguration.background(withIdentifier: Self.identifier)
        configuration.sessionSendsLaunchEvents = true
        configuration.timeoutIntervalForRequest = 60
        return URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }()

    @MainActor init(store: AppStore) {
        self.store = store
        super.init()
    }

    static var directory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Audio", isDirectory: true)
    }

    @MainActor func start(_ episode: Episode) throws {
        guard episode.localFilename == nil, episode.downloadState != "Downloading" else { return }
        let url = try FeedService.canonicalURL(episode.enclosureURL)
        try FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
        let task = session.downloadTask(with: url)
        let token = UUID().uuidString
        task.taskDescription = "\(episode.id.uuidString)|\(token)"
        episode.downloadState = "Downloading"
        episode.downloadProgress = 0
        episode.downloadToken = token
        do { try store?.save() }
        catch { task.cancel(); throw error }
        task.resume()
    }

    @MainActor func cancel(_ id: UUID, token: String?) {
        guard let token else { return }
        session.getAllTasks { tasks in
            tasks.filter { $0.taskDescription == id.uuidString + "|" + token }.forEach { $0.cancel() }
        }
    }

    @MainActor func reconnect() {
        session.getAllTasks { [weak self] tasks in
            let descriptions = Set(tasks.compactMap(\.taskDescription))
            Task { @MainActor in
                guard let store = self?.store else { return }
                for episode in store.episodes where episode.downloadState == "Downloading" &&
                    !descriptions.contains(episode.id.uuidString + "|" + (episode.downloadToken ?? "")) {
                    episode.downloadState = "Download interrupted"
                    episode.pendingGeneration = false
                    episode.analysisError = "Download was interrupted. Download or generate chapters again to retry."
                }
                let activeDescriptions = Set(store.episodes.compactMap { episode in
                    episode.downloadToken.map { episode.id.uuidString + "|" + $0 }
                })
                for task in tasks {
                    guard let description = task.taskDescription else { task.cancel(); continue }
                    if !activeDescriptions.contains(description) {
                        task.cancel()
                    }
                }
                if store.context.hasChanges { store.persist() }
                store.resumeAnalysis()
            }
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let id = episodeID(downloadTask) else { return }
        let token = downloadTask.taskDescription?.split(separator: "|").last.map(String.init)
        let progress = totalBytesExpectedToWrite > 0 ? Double(totalBytesWritten) / Double(totalBytesExpectedToWrite) : 0
        Task { @MainActor [weak self] in
            guard let episode = self?.store?.episodes.first(where: { $0.id == id }),
                  episode.downloadToken == token, episode.downloadState == "Downloading" else { return }
            episode.downloadProgress = progress
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let id = episodeID(downloadTask), let token = downloadTask.taskDescription?.split(separator: "|").last else { return }
        do {
            guard let response = downloadTask.response as? HTTPURLResponse,
                  (200...299).contains(response.statusCode),
                  let responseURL = response.url, FeedService.isSupportedURL(responseURL) else {
                throw AppFailure.message("The audio server did not return a successful HTTP or HTTPS response.")
            }
            let ext = downloadTask.originalRequest?.url?.pathExtension ?? ""
            let filename = "\(token).\(ext.isEmpty ? "mp3" : ext)"
            try FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
            let destination = Self.directory.appendingPathComponent(filename)
            try FileManager.default.moveItem(at: location, to: destination)
            Task { @MainActor [weak self] in
                do {
                    let asset = AVURLAsset(url: destination)
                    guard try await asset.load(.isPlayable) else { throw AppFailure.message("The download is not playable audio.") }
                    let duration = try await asset.load(.duration).seconds
                    guard duration.isFinite, duration > 0 else { throw AppFailure.message("The downloaded audio has no valid duration.") }
                    let size = try destination.resourceValues(forKeys: [.fileSizeKey]).fileSize.map(Int64.init)
                    guard let store = self?.store,
                          try store.acceptDownload(id: id, token: String(token), filename: filename, duration: duration, fileSize: size) else {
                        try FileManager.default.removeItem(at: destination)
                        return
                    }
                    store.resumeAnalysis()
                } catch {
                    do { try FileManager.default.removeItem(at: destination) }
                    catch { self?.store?.report(error) }
                    self?.fail(id, token: String(token), error: error)
                }
            }
        } catch {
            fail(id, token: String(token), error: error)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error, let id = episodeID(task), let token = task.taskDescription?.split(separator: "|").last {
            fail(id, token: String(token), error: error)
        }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        Task { @MainActor in
            AppDelegate.downloadCompletion?()
            AppDelegate.downloadCompletion = nil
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
        Task { @MainActor [weak self] in
            self?.store?.downloadFailed(id: id, token: token, error: error)
        }
    }
}
