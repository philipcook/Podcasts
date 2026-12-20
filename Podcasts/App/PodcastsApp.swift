import AVFoundation
import BackgroundTasks
import SwiftData
import SwiftUI
import UIKit
import UserNotifications

@main struct PodcastsApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var store: AppStore?
    private let startupError: String?
    private let uiTesting: Bool

    init() {
        #if DEBUG
        let testing = ProcessInfo.processInfo.arguments.contains("UI_TESTING")
        #else
        let testing = false
        #endif
        uiTesting = testing
        WidgetPublisher.disabled = testing
        do {
            let configuration = ModelConfiguration(isStoredInMemoryOnly: testing)
            let container = try ModelContainer(for: Schema(versionedSchema: LibrarySchema.self), migrationPlan: LibraryMigration.self,
                                               configurations: configuration)
            #if DEBUG
            let defaults: UserDefaults
            if testing && ProcessInfo.processInfo.environment["UI_TEST_SWIPE_SETTINGS"] == "1" {
                let suite = "org.philipcook.Podcasts.UITests.swipeSettings"
                guard let testDefaults = UserDefaults(suiteName: suite) else {
                    throw AppFailure.message("Unable to open UI test preferences.")
                }
                testDefaults.removePersistentDomain(forName: suite)
                defaults = testDefaults
            } else {
                defaults = .standard
            }
            #else
            let defaults = UserDefaults.standard
            #endif
            PodcastArtworkBackgroundSetting.migrateLegacyValue(in: defaults)
            let library = try AppStore(context: container.mainContext, defaults: defaults)
            #if DEBUG
            if testing { try UITestFixtures.seed(library) }
            #endif
            if !testing { library.monitorNetwork() }
            _store = State(initialValue: library)
            AppDelegate.store = library
            if !testing {
                WatchBridge.shared.start(library)
                AppDelegate.monitorOnLaunch = true
            }
            HomeScreenSceneDelegate.updateShortcut(playing: false)
            startupError = nil
        } catch {
            startupError = error.localizedDescription
        }
    }
    var body: some Scene {
        WindowGroup {
            if let store {
                RootView(uiTesting: uiTesting).environment(store)
                    .onOpenURL { url in
                        guard url == WidgetSnapshot.openPlayerURL else {
                            store.openSubscription(url)
                            return
                        }
                        AppLog.ui.notice("Opened from widget")
                        if store.current != nil { store.showPlayer = true }
                    }
            } else {
                ContentUnavailableView("Unable to Open \(Branding.name)", systemImage: "externaldrive.badge.exclamationmark",
                                       description: Text(startupError ?? "The local library could not be opened."))
            }
        }
    }
}

@MainActor final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    static var store: AppStore?
    static var monitorOnLaunch = false
    static var downloadCompletion: (() -> Void)?
    static func clearDeliveredNotifications() {
        let center = UNUserNotificationCenter.current()
        if NotificationPreferences.clearOnOpen {
            center.removeAllDeliveredNotifications()
            setAppIconBadge(0)
        } else if !NotificationPreferences.showIconBadge {
            setAppIconBadge(0)
        }
    }
    static func setAppIconBadge(_ count: Int) {
        Task {
            try? await UNUserNotificationCenter.current().setBadgeCount(max(0, count))
        }
    }
    static func setAppIconBadgeEnabled(_ enabled: Bool) {
        guard enabled else {
            setAppIconBadge(0)
            return
        }
        Task {
            let delivered = await UNUserNotificationCenter.current().deliveredNotifications()
            setAppIconBadge(delivered.isEmpty ? 0 : delivered.count)
        }
    }
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        BackgroundWork.register()
        let notificationCenter = UNUserNotificationCenter.current()
        notificationCenter.delegate = self
        Self.clearDeliveredNotifications()
        notificationCenter.setNotificationCategories([
            EpisodeAlert.category,
            UNNotificationCategory(identifier: ChapterAutomation.category, actions: [], intentIdentifiers: [], options: [])
        ])
        if Self.monitorOnLaunch, let store = Self.store {
            store.feedMonitor.start(store.podcasts)
        }
        return true
    }
    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken token: Data) {
        Self.store?.feedMonitor.registered(token)
    }

    func applicationDidBecomeActive(_ application: UIApplication) {
        Self.clearDeliveredNotifications()
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        Self.store?.feedMonitor.registrationFailed()
    }

    func application(_ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any],
                     fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void) {
        Self.setAppIconBadge(NotificationPreferences.showIconBadge ? 1 : 0)
        guard userInfo["podium"] as? String == "feeds", let store = Self.store, store.feedMonitor.enabled else {
            completionHandler(.noData)
            return
        }
        AppLog.feeds.notice("Feed monitoring push received")
        let before = store.episodes.count
        // A shared refresh may outlive the push budget. Never cancel a foreground refresh.
        var finished = false
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(23))
            guard !finished else { return }
            finished = true
            completionHandler(.failed)
        }
        Task { @MainActor in
            do {
                try await store.refreshFromPush()
            } catch {
                AppLog.feeds.notice("Could not retrieve changed feeds for push")
                guard !finished else { return }
                finished = true
                completionHandler(.failed)
                return
            }
            BackgroundWork.schedule()
            guard !finished else { return }
            finished = true
            completionHandler(store.episodes.count > before ? .newData : .noData)
        }
    }

    func applicationWillTerminate(_ application: UIApplication) {
        Self.store?.finishInteractionWork()
        Self.store?.widgets.publishStopped()
    }
    func application(_ application: UIApplication, configurationForConnecting connectingSceneSession: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        guard connectingSceneSession.role == .windowApplication else { return connectingSceneSession.configuration }
        let configuration = UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
        configuration.delegateClass = HomeScreenSceneDelegate.self
        return configuration
    }
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping @Sendable () -> Void) {
        let identifier = response.notification.request.identifier
        let action = response.actionIdentifier
        let episodeID = EpisodeAlert.episodeID(from: identifier)
        // UIKit may snapshot the scene synchronously during completion. The async
        // delegate bridge can invoke that completion on a background executor.
        Task { @MainActor in
            defer { completionHandler() }
            guard let store = Self.store else { return }
            if action == UNNotificationDefaultActionIdentifier {
                store.openEpisodeAlert(identifier)
                return
            }
            guard let episodeID, let episode = store.episode(withID: episodeID) else { return }
            switch action {
            case EpisodeAlert.downloadActionIdentifier: store.generate(episode)
            case EpisodeAlert.playActionIdentifier: store.play(episode)
            case EpisodeAlert.nextActionIdentifier: store.enqueue(episode, first: true)
            case EpisodeAlert.lastActionIdentifier: store.enqueue(episode, first: false)
            case EpisodeAlert.archiveActionIdentifier: store.archive(episode)
            default: return
            }
            AppLog.feeds.notice("Handled episode alert action: \(action, privacy: .public)")
        }
    }

    // Transcript Available notifications exist to trigger a Shortcuts automation, so keep them out of view.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification)
        async -> UNNotificationPresentationOptions {
        if notification.request.content.categoryIdentifier == "chapterAutomation" { return [.list] }
        if EpisodeAlert.episodeID(from: notification.request.identifier) != nil { return [] }
        return [.banner, .list]
    }
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        guard identifier == DownloadManager.identifier else { completionHandler(); return }
        Self.downloadCompletion = completionHandler
        Self.store?.downloads.reconnect()
    }
}

@MainActor final class HomeScreenSceneDelegate: NSObject, UIWindowSceneDelegate {
    static let playAction = "org.philipcook.Podcasts.play"
    static let pauseAction = "org.philipcook.Podcasts.pause"

    static func updateShortcut(playing: Bool) {
        UIApplication.shared.shortcutItems = [
            UIApplicationShortcutItem(type: playing ? pauseAction : playAction,
                                      localizedTitle: playing ? "Pause" : "Play",
                                      localizedSubtitle: nil,
                                      icon: UIApplicationShortcutIcon(systemImageName: playing ? "pause.fill" : "play.fill"),
                                      userInfo: nil)
        ]
    }

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        if let response = connectionOptions.notificationResponse,
           response.actionIdentifier == UNNotificationDefaultActionIdentifier {
            AppDelegate.store?.openEpisodeAlert(response.notification.request.identifier)
        }
        if let shortcut = connectionOptions.shortcutItem {
            _ = Self.handle(shortcut)
        }
    }

    func windowScene(_ windowScene: UIWindowScene, performActionFor shortcutItem: UIApplicationShortcutItem,
                     completionHandler: @escaping (Bool) -> Void) {
        completionHandler(Self.handle(shortcutItem))
    }

    @discardableResult static func handle(_ shortcut: UIApplicationShortcutItem) -> Bool {
        guard shortcut.type == playAction || shortcut.type == pauseAction else { return false }
        guard let store = AppDelegate.store else {
            AppLog.playback.error("Home Screen Play: library unavailable")
            return false
        }
        if shortcut.type == pauseAction {
            AppLog.playback.notice("Home Screen Pause requested")
            store.playback.pause()
            return true
        }
        AppLog.playback.notice("Home Screen Play requested")
        do {
            try store.playFromHomeScreen()
            return true
        } catch {
            store.report(error)
            return false
        }
    }
}

@MainActor enum BackgroundWork {
    static let refreshID = "org.philipcook.Podcasts.refresh"
    static let analysisID = "org.philipcook.Podcasts.analysis"
    /// BGTask is thread-safe for completion and expiration but not annotated Sendable.
    private struct TaskHandle: @unchecked Sendable { let task: BGTask }

    // BGTaskScheduler invokes launch and expiration handlers on a background queue,
    // so they must not be main-actor isolated.
    static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: refreshID, using: nil) { @Sendable task in
            let handle = TaskHandle(task: task)
            let work = Task { @MainActor in
                guard let store = AppDelegate.store else { handle.task.setTaskCompleted(success: false); return }
                await store.refreshFeeds()
                handle.task.setTaskCompleted(success: !Task.isCancelled)
                schedule()
            }
            task.expirationHandler = { @Sendable in work.cancel() }
        }
        BGTaskScheduler.shared.register(forTaskWithIdentifier: analysisID, using: nil) { @Sendable task in
            let handle = TaskHandle(task: task)
            let work = Task { @MainActor in
                guard let store = AppDelegate.store else { handle.task.setTaskCompleted(success: false); return }
                await store.analysis.waitForPending()
                handle.task.setTaskCompleted(success: !Task.isCancelled)
                schedule()
            }
            task.expirationHandler = { @Sendable in
                work.cancel()
                Task { @MainActor in AppDelegate.store?.analysis.pause() }
            }
        }
    }
    static func schedule() {
        #if targetEnvironment(simulator)
        return
        #else
        do {
            if AppDelegate.store?.podcasts.isEmpty == false {
                let refresh = BGAppRefreshTaskRequest(identifier: refreshID)
                refresh.earliestBeginDate = max(.now, AppDelegate.store?.nextRefreshDate ?? .now)
                try BGTaskScheduler.shared.submit(refresh)
            }
            if AppDelegate.store?.episodes.contains(where: { $0.pendingGeneration }) == true {
                let analysis = BGProcessingTaskRequest(identifier: analysisID)
                analysis.requiresExternalPower = true
                analysis.requiresNetworkConnectivity = false
                try BGTaskScheduler.shared.submit(analysis)
            }
        } catch {
            AppLog.library.error("Background scheduling failed: \((error as NSError).code, privacy: .public)")
        }
        #endif
    }
}

#if DEBUG
@MainActor enum UITestFixtures {
    static func writeAudio(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 8_000, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 80_000) else {
            throw AppFailure.message("Unable to create fixture audio.")
        }
        buffer.frameLength = buffer.frameCapacity
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        try file.write(from: buffer)
    }

    static func seed(_ store: AppStore) throws {
        let podcast = Podcast(feedURL: "https://example.com/podcast.xml", title: "Example Podcast", publisher: "Example Publisher")
        podcast.summary = "Explore stories, ideas, and conversations with Example Publisher. Each episode brings a fresh perspective on the world, with thoughtful interviews and practical insights. Join us every week as we meet inspiring guests, answer your questions, and uncover the details behind the headlines. This is the full podcast description."
        store.context.insert(podcast)
        store.podcasts.append(podcast)
        let longShowNotes = ProcessInfo.processInfo.environment["UI_TEST_LONG_SHOW_NOTES"] == "1"
        let rowHeights = ProcessInfo.processInfo.environment["UI_TEST_ROW_HEIGHTS"] == "1"
        for index in 0..<4 {
            let notes = longShowNotes
                ? (1...20).map { "<p>Show notes paragraph \($0): \(String(repeating: "A longer description of this episode. ", count: 6))</p>" }.joined()
                    + "<p>End of show notes.</p>"
                : "<p>Episode show notes.</p>"
            let title = rowHeights && index == 3
                ? "A very long episode title that wraps across two lines to check the height and alignment of episode rows"
                : "Episode \(index + 1)"
            let episode = Episode(podcastID: podcast.id, identity: "fixture-\(index)", title: title,
                                  enclosureURL: "https://example.com/\(index).mp3", published: Date(timeIntervalSince1970: Double(index) * 86400),
                                  duration: 1800, notes: notes)
            episode.fileSize = 4_000_000
            episode.placement = index == 0 ? .current : index == 1 ? .queued : index == 2 ? .inbox : .history
            if rowHeights && index == 3 { episode.placement = .inbox }
            if index == 0 { episode.progress = 720 }
            episode.played = index == 3 && !rowHeights
            store.context.insert(episode)
            store.episodes.append(episode)
        }
        let transcriptFixture = ProcessInfo.processInfo.environment["UI_TEST_TRANSCRIPT"] == "1"
        if (ProcessInfo.processInfo.environment["UI_TEST_OFFLINE"] == "1" || transcriptFixture),
           let current = store.current {
            let filename = "ui-test-offline.wav"
            try writeAudio(to: DownloadManager.directory.appendingPathComponent(filename))
            current.localFilename = filename
            current.downloadState = "Downloaded"
            current.duration = 10
            current.progress = 1
            if transcriptFixture {
                current.transcriptMediaID = filename
                current.transcript = (0..<40).map { index in
                    TranscriptSegment(id: index, start: Double(index) * 0.2, end: Double(index + 1) * 0.2,
                                      text: index.isMultiple(of: 10) ? "Needle passage \(index)." : "Passage \(index).")
                }
            }
            store.updateNetwork(false)
            store.playback.restore()
        }
        try store.save()
    }
}
#endif
