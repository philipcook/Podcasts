import Foundation
import CryptoKit
import Observation
import OSLog
import Security
import UIKit
import UserNotifications

final class MonitorTransport: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

enum EpisodeAlert {
    private static let prefix = "episode."
    static let categoryIdentifier = "episodeAlert"
    static let downloadActionIdentifier = "org.philipcook.Podcasts.episodeAlert.download"
    static let playActionIdentifier = "org.philipcook.Podcasts.episodeAlert.play"
    static let nextActionIdentifier = "org.philipcook.Podcasts.episodeAlert.next"
    static let lastActionIdentifier = "org.philipcook.Podcasts.episodeAlert.last"
    static let archiveActionIdentifier = "org.philipcook.Podcasts.episodeAlert.archive"

    static func identifier(for id: UUID) -> String { prefix + id.uuidString }

    static var category: UNNotificationCategory {
        func action(_ identifier: String, _ title: String, for item: EpisodeAction) -> UNNotificationAction {
            UNNotificationAction(identifier: identifier, title: title, options: [],
                                 icon: UNNotificationActionIcon(systemImageName: item.systemImage))
        }

        let actions = [
            action(downloadActionIdentifier, String(localized: "Download"), for: .download),
            action(playActionIdentifier, String(localized: "Play Now"), for: .play),
            action(nextActionIdentifier, String(localized: "Play Next"), for: .playNext),
            action(lastActionIdentifier, String(localized: "Play Last"), for: .playLast),
            action(archiveActionIdentifier, String(localized: "Archive"), for: .archive)
        ]
        return UNNotificationCategory(identifier: categoryIdentifier, actions: actions, intentIdentifiers: [])
    }

    static func episodeID(from identifier: String) -> UUID? {
        guard identifier.hasPrefix(prefix) else { return nil }
        return UUID(uuidString: String(identifier.dropFirst(prefix.count)))
    }

    static func content(for episode: Episode, podcast: Podcast) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = podcast.displayTitle
        content.body = episode.title
        content.badge = NotificationPreferences.showIconBadge ? 1 : nil
        // Keep notes out of the banner. The extension only needs a bounded preview.
        let notes = RSSReader.plainText(episode.notes)
        content.userInfo["episodeNotes"] = notes.count > 2000 ? String(notes.prefix(2000)) + "…" : notes
        if let seconds = episode.duration, seconds.isFinite, seconds > 0 {
            content.userInfo["episodeDuration"] = TimeText.roundedDuration(seconds)
        }
        content.threadIdentifier = podcast.id.uuidString
        content.categoryIdentifier = categoryIdentifier
        return content
    }
}

@MainActor @Observable final class FeedMonitor {
    private struct Pairing: Codable {
        let endpoint: URL
        let code: String
    }
    private struct Registration: Encodable {
        let token: String?
        let shows: [Int]
        let direct: [String]
        let patreon: [String]
        let pollMinutes: Int
    }

    private var patreonReady: Bool?
    private var pairing: Pairing?
    private var token: String?
    private var pushTimeout: Task<Void, Never>?
    private(set) var pushStatus = ""
    private(set) var coverageLoaded = false
    private struct Coverage: Decodable {
        let states: [String]
        let pollMinutes: Int?
    }

    private(set) var pollMinutes = UserDefaults.standard.object(forKey: "monitor.pollMinutes") as? Int ?? 60

    func setPollMinutes(_ minutes: Int) {
        guard enabled, [15, 30, 60, 120].contains(minutes), minutes != pollMinutes else { return }
        pollMinutes = minutes
        UserDefaults.standard.set(minutes, forKey: "monitor.pollMinutes")
        AppLog.feeds.notice("Worker polling interval changed to \(minutes) minutes")
        sync()
    }

    private var podcasts: [Podcast] = []
    private var matches = UserDefaults.standard.dictionary(forKey: "monitor.matches") as? [String: Int] ?? [:]
    private var excluded = Set(UserDefaults.standard.stringArray(forKey: "monitor.localOnly") ?? [])
    private var verifiedAcast = UserDefaults.standard.dictionary(forKey: "monitor.acast") as? [String: String] ?? [:]
    private var unmatched = Set<String>()
    private var failures = Set<String>()
    private var states: [String: String] = [:]
    private var matching: Task<Void, Never>?
    private(set) var remaining = 0

    private func key(_ podcast: Podcast) -> String {
        podcast.id.uuidString + SHA256.hash(data: Data(podcast.feedURL.utf8)).description
    }

    private func catalog(_ podcast: Podcast) -> Int? {
        if let id = podcast.catalogID, id > 0 { return id }
        return matches[key(podcast)]
    }

    func localOnly(_ podcast: Podcast) -> Bool { excluded.contains(podcast.id.uuidString) }

    func requiresLocalMonitoring(_ podcast: Podcast) -> Bool {
        !FeedService.patreonMonitoringFeed(podcast.feedURL) &&
            FeedService.privateMonitoringFeed(podcast.feedURL, title: podcast.title)
    }

    func setLocalOnly(_ podcast: Podcast, _ value: Bool) {
        guard enabled else { return }
        if value { excluded.insert(podcast.id.uuidString) } else { excluded.remove(podcast.id.uuidString) }
        UserDefaults.standard.set(Array(excluded), forKey: "monitor.localOnly")
        AppLog.feeds.notice("Show monitoring preference changed")
        changed(podcasts)
    }

    private func source(_ podcast: Podcast) -> String? {
        guard !localOnly(podcast), !requiresLocalMonitoring(podcast) else { return nil }
        if FeedService.patreonMonitoringFeed(podcast.feedURL) { return podcast.feedURL }
        if let directory = FeedService.acastDirectoryURL(for: podcast.feedURL) {
            return verifiedAcast[key(podcast)] == directory.absoluteString ? directory.absoluteString : nil
        }
        if FeedService.publicMonitoringCandidate(podcast.feedURL) { return podcast.feedURL }
        return catalog(podcast).map(String.init)
    }

    func registeredShow(_ podcast: Podcast) -> Bool {
        guard let value = source(podcast) else { return false }
        return states[value] != nil
    }

    func active(_ podcast: Podcast) -> Bool {
        guard let value = source(podcast) else { return false }
        return states[value] == "active"
    }

    func reason(_ podcast: Podcast) -> String {
        if let value = source(podcast) {
            if FeedService.patreonMonitoringFeed(value), patreonReady == false {
                return String(localized: "Worker needs Patreon support and an encryption key")
            }
            switch states[value] {
            case "active": return String(localized: "Monitoring")
            case "checking", "waiting": return String(localized: "Waiting for first feed check")
            case "lookup": return String(localized: "Apple lookup failed")
            case "unlisted": return String(localized: "No public feed in the UK Apple directory")
            case "key": return String(localized: "Worker could not decrypt feed · update registration")
            case "oversize": return String(localized: "Feed exceeds the monitoring size limit")
            case "download": return String(localized: "Feed download failed")
            case "parse": return String(localized: "Could not read RSS episodes")
            case "failed": return String(localized: "Feed check incomplete")
            default: return String(localized: "Awaiting registration")
            }
        }
        if localOnly(podcast) { return String(localized: "Local only · monitoring off") }
        if requiresLocalMonitoring(podcast) { return String(localized: "Local only · possible private feed") }
        if FeedService.acastDirectoryURL(for: podcast.feedURL) != nil {
            if failures.contains(key(podcast)) { return String(localized: "Acast lookup failed") }
            if unmatched.contains(key(podcast)) { return String(localized: "Local only · public Acast link unconfirmed") }
            return String(localized: "Checking public Acast link…")
        }
        if failures.contains(key(podcast)) { return String(localized: "Apple search failed") }
        if unmatched.contains(key(podcast)) { return String(localized: "No exact Apple Podcasts match") }
        return String(localized: "Checking Apple Podcasts…")
    }
    private var syncing = false
    private var dirty = false
    private(set) var status = ""
    private(set) var stopping = false
    private(set) var alerts = false
    var enabled: Bool { pairing != nil && !stopping }
    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "org.philipcook.Podcasts.monitor",
         kSecAttrAccount as String: "pairing"]
    }

    func start(_ podcasts: [Podcast]) {
        var lookup = query
        lookup[kSecReturnData as String] = true
        var result: CFTypeRef?
        let code = SecItemCopyMatching(lookup as CFDictionary, &result)
        if code == errSecItemNotFound { return }
        guard code == errSecSuccess, let data = result as? Data,
              let saved = try? JSONDecoder().decode(Pairing.self, from: data) else {
            status = String(localized: "Unlock your iPhone and retry pairing.")
            return
        }
        pairing = saved
        alerts = UserDefaults.standard.bool(forKey: "monitor.alerts")
        stopping = UserDefaults.standard.bool(forKey: "monitor.stopping")
        retry(podcasts)
    }

    func pair(host: String, code: String, podcasts: [Podcast]) {
        guard pairing == nil, host.wholeMatch(of: /[a-zA-Z0-9.-]+/) != nil,
              let endpoint = URL(string: "https://"+host+"/device"),
              code.wholeMatch(of: /[0-9a-f]{64}/) != nil else {
            status = String(localized: "Enter the Worker hostname and 64-character pairing code.")
            return
        }
        let value = Pairing(endpoint: endpoint, code: code)
        var item = query
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        item[kSecValueData as String] = try? JSONEncoder().encode(value)
        guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else {
            status = String(localized: "Could not save pairing in Keychain.")
            return
        }
        pairing = value
        AppLog.feeds.notice("Feed monitoring requested")
        retry(podcasts)
    }

    func retry(_ podcasts: [Podcast]) {
        guard pairing != nil else { return }
        if stopping { sync(); return }
        unmatched.removeAll()
        failures.removeAll()
        match(podcasts)
        requestPush()
        sync()
    }

    private func requestPush() {
        pushTimeout?.cancel()
        pushStatus = String(localized: "Registering for push notifications…")
        pushTimeout = Task {
            do { try await Task.sleep(for: .seconds(20)) } catch { return }
            guard enabled else { return }
            pushStatus = String(localized: "Apple hasn’t confirmed push registration. Tap Update Registration to retry.")
            AppLog.feeds.notice("Feed push registration still awaiting Apple")
        }
        UIApplication.shared.registerForRemoteNotifications()
    }

    private func match(_ library: [Podcast]) {
        matching?.cancel()
        podcasts = library
        let keys = Set(library.map(key))
        verifiedAcast = verifiedAcast.filter { keys.contains($0.key) }
        UserDefaults.standard.set(verifiedAcast, forKey: "monitor.acast")
        matches = matches.filter { keys.contains($0.key) }
        UserDefaults.standard.removeObject(forKey: "monitor.direct")
        UserDefaults.standard.set(matches, forKey: "monitor.matches")
        let jobs = library.compactMap { podcast -> (String, String, String)? in
            let id = key(podcast)
            guard !requiresLocalMonitoring(podcast), !localOnly(podcast), source(podcast) == nil, !unmatched.contains(id),
                  !failures.contains(id) else { return nil }
            return (id, podcast.title, podcast.feedURL)
        }
        remaining = jobs.count
        guard !jobs.isEmpty else { return }
        AppLog.feeds.notice("Matching public podcast feeds")
        matching = Task {
            for (index, job) in jobs.enumerated() {
                // Pace searches and coalesce bursts of new subscriptions during OPML import.
                do { try await Task.sleep(for: .seconds(index == 0 ? 1 : 4)) } catch { return }
                guard enabled, !Task.isCancelled else { return }
                do {
                    if FeedService.acastDirectoryURL(for: job.2) != nil {
                        let link = try await FeedService.verifiedAcastFeed(job.2)
                        guard !Task.isCancelled, enabled else { return }
                        if let link {
                            verifiedAcast[job.0] = link
                            UserDefaults.standard.set(verifiedAcast, forKey: "monitor.acast")
                            AppLog.feeds.notice("Verified public Acast feed")
                        } else { unmatched.insert(job.0) }
                    } else {
                        let id = try await FeedService.monitoringID(title: job.1, feedURL: job.2)
                        guard !Task.isCancelled, enabled else { return }
                        if let id {
                            matches[job.0] = id
                            UserDefaults.standard.set(matches, forKey: "monitor.matches")
                        } else { unmatched.insert(job.0) }
                    }
                } catch {
                    guard !Task.isCancelled, enabled else { return }
                    failures.insert(job.0)
                }
                remaining -= 1
                if remaining.isMultiple(of: 5) { sync() }
            }
            AppLog.feeds.notice("Finished matching subscriptions")
        }
    }

    func changed(_ podcasts: [Podcast]) {
        guard enabled else { return }
        match(podcasts)
        sync()
    }

    struct CloudflareUsage: Decodable {
        let requests: Int
        let rowsRead: Int
        let rowsWritten: Int
        let asOf: Date
    }

    private func workerData(_ path: String) async throws -> Data {
        guard enabled, let pairing else { throw URLError(.cancelled) }
        let url = pairing.endpoint.deletingLastPathComponent().appendingPathComponent(path)
        var request = URLRequest(url: url, timeoutInterval: 12)
        request.setValue("Bearer " + pairing.code, forHTTPHeaderField: "Authorization")
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request, delegate: MonitorTransport())
        guard enabled, self.pairing?.code == pairing.code, self.pairing?.endpoint == pairing.endpoint,
              (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return data
    }

    // Match the Worker's numeric keys without storing any personal RSS URLs.
    static func workerID(_ source: String, device: String) -> Int {
        if let catalog = Int(source) { return catalog }
        let personal = FeedService.patreonMonitoringFeed(source)
        let input = personal ? device + ":" + source : source
        // The Worker uses 13 hex digits for public links, 12 for private links.
        let digest = SHA256.hash(data: Data(input.utf8))
        let hash: Int = digest.prefix(7).reduce(0) { ($0 << 8) | Int($1) }
        return personal ? -(1 << 52) - 1 - (hash >> 8) : -1 - (hash >> 4)
    }

    func changedFeeds() async throws -> [UUID: Int] {
        struct Change: Decodable { let show: Int; let changed: Int }
        let data = try await workerData("changes")
        guard let pairing, enabled else { throw URLError(.cancelled) }
        let changes = try JSONDecoder().decode([Change].self, from: data)
        let latest = Dictionary(changes.map { ($0.show, $0.changed) }, uniquingKeysWith: max)
        let device = SHA256.hash(data: Data(pairing.code.utf8)).map { String(format: "%02x", $0) }.joined()
        var result: [UUID: Int] = [:]
        for podcast in podcasts {
            guard let value = source(podcast) else { continue }
            result[podcast.id] = latest[Self.workerID(value, device: device)]
        }
        return result
    }

    func cloudflareUsage() async throws -> CloudflareUsage {
        let data = try await workerData("usage")
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let usage = try decoder.decode(CloudflareUsage.self, from: data)
        guard min(usage.requests, usage.rowsRead, usage.rowsWritten) >= 0 else { throw URLError(.badServerResponse) }
        return usage
    }

    func updateCoverage() {
        guard enabled, !syncing else { return }
        if token == nil, pushTimeout == nil { requestPush() }
        sync()
    }

    func registered(_ data: Data) {
        guard enabled else { return }
        pushTimeout?.cancel()
        pushTimeout = nil
        pushStatus = ""
        AppLog.feeds.notice("Feed push token received")
        token = data.map { String(format: "%02x", $0) }.joined()
        sync()
    }

    func registrationFailed() {
        guard enabled else { return }
        pushTimeout?.cancel()
        pushTimeout = nil
        pushStatus = String(localized: "Push registration failed. Check signing and connectivity, then retry.")
        AppLog.feeds.notice("Feed push registration failed")
    }

    func stop() {
        matching?.cancel()
        pushTimeout?.cancel()
        pushTimeout = nil
        pushStatus = ""
        stopping = true
        UserDefaults.standard.set(true, forKey: "monitor.stopping")
        setAlerts(false)
        AppLog.feeds.notice("Feed monitoring removal requested")
        sync()
    }

    private func sync() {
        dirty = true
        guard !syncing else { return }
        syncing = true
        Task {
            defer { syncing = false }
            while dirty, let pairing {
                dirty = false
                let removing = stopping
                var request = URLRequest(url: pairing.endpoint, timeoutInterval: 15)
                request.setValue("Bearer "+pairing.code, forHTTPHeaderField: "Authorization")
                request.httpMethod = removing ? "DELETE" : "PUT"
                let sources = Set(podcasts.compactMap(source))
                let shows = sources.compactMap { Int($0) }.sorted()
                let privateFeeds = sources.filter { FeedService.patreonMonitoringFeed($0) }
                let direct = sources.subtracting(privateFeeds).filter { $0.contains("://") }.sorted()
                let session = URLSession(configuration: .ephemeral)
                defer { session.finishTasksAndInvalidate() }
                status = String(localized: "Updating feed monitoring…")
                do {
                    var patreon: [String] = []
                    if !removing {
                        // A failed probe must not replace an existing registration with a partial list.
                        if !privateFeeds.isEmpty {
                            var probe = request
                            probe.httpMethod = "GET"
                            let (_, result) = try await session.data(for: probe, delegate: MonitorTransport())
                            guard self.pairing?.code == pairing.code, self.pairing?.endpoint == pairing.endpoint,
                                  !stopping, !dirty else { continue }
                            guard let response = result as? HTTPURLResponse,
                                  [200, 401, 404].contains(response.statusCode) else { throw URLError(.badServerResponse) }
                            let ready = response.statusCode == 200 && response.value(forHTTPHeaderField: "Podium-Patreon") == "1"
                            if patreonReady != ready { AppLog.feeds.notice("Checked Worker support for encrypted feeds") }
                            patreonReady = ready
                            if ready { patreon = privateFeeds.sorted() }
                        }
                        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                        request.httpBody = try JSONEncoder().encode(Registration(token: token, shows: shows,
                                                                                 direct: direct, patreon: patreon,
                                                                                 pollMinutes: pollMinutes))
                    }
                    let submitted = shows.map(String.init) + direct + patreon
                    let (data, response) = try await session.data(for: request, delegate: MonitorTransport())
                    guard self.pairing?.code == pairing.code else { continue }
                    guard !dirty, self.pairing?.endpoint == pairing.endpoint else { continue }
                    let code = (response as? HTTPURLResponse)?.statusCode
                    if code == 401 {
                        forget()
                        status = String(localized: "Pairing code rejected. Check the hostname and code.")
                        return
                    }
                    if !removing, code == 409 {
                        coverageLoaded = false
                        states.removeAll()
                        status = String(localized: "A fresh push token is needed to register this device.")
                        continue
                    }
                    if removing, code == 204 { forget(); return }
                    guard !removing, code == 200 else { throw URLError(.badServerResponse) }
                    let coverage = try JSONDecoder().decode(Coverage.self, from: data)
                    guard coverage.states.count == submitted.count else { throw URLError(.badServerResponse) }
                    coverageLoaded = true
                    states = Dictionary(uniqueKeysWithValues: zip(submitted, coverage.states))
                    status = (coverage.pollMinutes ?? 60) == pollMinutes ? ""
                        : String(localized: "The Worker hasn’t applied this interval. Update the Worker and retry registration.")
                    AppLog.feeds.notice("Feed monitoring registration updated")
                } catch {
                    guard self.pairing?.code == pairing.code else { continue }
                    status = removing ? String(localized: "Removal pending. Retry when online.")
                                      : String(localized: "Registration update failed. Check the server and retry.")
                    AppLog.feeds.notice("Feed monitoring update failed")
                }
            }
        }
    }

    func forget() {
        let result = SecItemDelete(query as CFDictionary)
        guard result == errSecSuccess || result == errSecItemNotFound else {
            status = String(localized: "Could not remove pairing from Keychain.")
            return
        }
        matching?.cancel()
        pollMinutes = 60
        UserDefaults.standard.removeObject(forKey: "monitor.pollMinutes")
        UserDefaults.standard.removeObject(forKey: "monitor.direct")
        states.removeAll()
        podcasts.removeAll()
        coverageLoaded = false
        pushTimeout?.cancel()
        pushTimeout = nil
        pushStatus = ""
        patreonReady = nil
        pairing = nil
        token = nil
        stopping = false
        setAlerts(false)
        UserDefaults.standard.removeObject(forKey: "monitor.stopping")
        status = ""
        AppLog.feeds.notice("Feed monitoring disconnected")
    }

    func setAlerts(_ value: Bool) {
        alerts = value
        UserDefaults.standard.set(value, forKey: "monitor.alerts")
        AppLog.feeds.notice("Episode alert preference changed")
    }

    func requestAlerts() async {
        let allowed = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert])
        guard enabled else { return }
        setAlerts(allowed == true)
        if !alerts { status = String(localized: "Allow notifications in iPhone Settings to see episode alerts.") }
    }

    private var pendingAlerts: [Task<Void, Never>] = []

    private func canNotify(_ podcast: Podcast) -> Bool {
        enabled && alerts && podcast.notificationsEnabled && podcasts.contains(where: { $0 === podcast })
            && source(podcast) != nil && UIApplication.shared.applicationState != .active
    }

    func notify(_ episode: Episode, podcast: Podcast) {
        guard canNotify(podcast) else { return }
        let content = EpisodeAlert.content(for: episode, podcast: podcast)
        let identifier = EpisodeAlert.identifier(for: episode.id)
        let artwork = podcast.displayArtworkURL.flatMap { URL(string: $0) }
        pendingAlerts.append(Task {
            let file = await EpisodeAlertArtwork.prepare(artwork)
            defer { if let file { try? FileManager.default.removeItem(at: file) } }
            guard canNotify(podcast) else { return }
            let center = UNUserNotificationCenter.current()
            if let file, let attachment = try? UNNotificationAttachment(identifier: "cover", url: file) {
                content.attachments = [attachment]
                do {
                    try await center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil))
                    return
                } catch {
                    AppLog.feeds.notice("Episode alert artwork rejected, retrying with text")
                    guard canNotify(podcast) else { return }
                    content.attachments = []
                }
            }
            do {
                try await center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil))
            } catch {
                AppLog.feeds.notice("Episode notification failed")
            }
        })
    }

    func finishAlerts() async {
        let tasks = pendingAlerts
        pendingAlerts.removeAll()
        for task in tasks { await task.value }
    }
}

enum EpisodeAlertArtwork {
    @MainActor static func prepare(_ url: URL?) async -> URL? {
        guard let url else { return nil }
        // A slow shared artwork load can still populate the cache after the alert deadline.
        let (stream, result) = AsyncStream<UIImage>.makeStream()
        let load = Task {
            if let image = await ArtworkCache.shared.image(for: url, pixelSize: 192) {
                result.yield(image)
            }
            result.finish()
        }
        let deadline = Task {
            try? await Task.sleep(for: .seconds(2))
            result.finish()
        }
        defer { deadline.cancel(); load.cancel() }
        for await image in stream {
            return await Task.detached(priority: .utility) { write(image) }.value
        }
        return nil
    }

    nonisolated static func write(_ image: UIImage) -> URL? {
        guard let data = image.jpegData(compressionQuality: 0.85) else { return nil }
        // iOS takes ownership of notification attachments. Never pass it a cache file.
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("cover-\(UUID()).jpg")
        do {
            try data.write(to: file, options: .atomic)
            return file
        } catch { return nil }
    }
}
