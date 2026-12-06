import Combine
import OSLog
import SwiftUI
import UIKit

/// Shared loggers. Key state transitions log at `.notice` so they persist and appear in debug reports.
enum AppLog {
    static let subsystem = "org.philipcook.Podcasts"
    static let library = Logger(subsystem: subsystem, category: "Library")
    static let feeds = Logger(subsystem: subsystem, category: "Feeds")
    static let playback = Logger(subsystem: subsystem, category: "Playback")
    static let downloads = Logger(subsystem: subsystem, category: "Downloads")
    static let chapters = Logger(subsystem: subsystem, category: "Chapters")
    static let ui = Logger(subsystem: subsystem, category: "UI")
}

extension Notification.Name {
    static let deviceDidShake = Notification.Name("org.philipcook.Podcasts.deviceDidShake")
}

extension UIWindow {
    open override func motionEnded(_ motion: UIEvent.EventSubtype, with event: UIEvent?) {
        if motion == .motionShake { NotificationCenter.default.post(name: .deviceDidShake, object: nil) }
        super.motionEnded(motion, with: event)
    }
}

/// Presents the debug report sheet when the device is shaken and **Shake to Debug** is on.
struct ShakeToDebug: ViewModifier {
    @Environment(AppStore.self) private var store
    @AppStorage(DebugReporter.settingKey) private var enabled = false
    func body(content: Content) -> some View {
        content.onReceive(NotificationCenter.default.publisher(for: .deviceDidShake)) { _ in
            if enabled { DebugReporter.present(store: store) }
        }
        #if DEBUG
        // The simulator cannot be shaken from the command line; UI tests and agents use this argument instead.
        .task {
            guard ProcessInfo.processInfo.arguments.contains("SIMULATE_SHAKE") else { return }
            try? await Task.sleep(for: .seconds(1))
            NotificationCenter.default.post(name: .deviceDidShake, object: nil)
        }
        #endif
    }
}

@MainActor enum DebugReporter {
    static let settingKey = "debug.shakeToDebug"
    static let folderName = "Debug Reports"
    fileprivate static var presenting = false

    static var directory: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(folderName, isDirectory: true)
    }

    static func present(store: AppStore) {
        guard !presenting,
              let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                .flatMap(\.windows).first(where: \.isKeyWindow),
              var top = window.rootViewController else { return }
        while let next = top.presentedViewController { top = next }
        // Capture before presenting so the screenshot shows what the user was looking at, including sheets.
        let screenshot = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            _ = window.drawHierarchy(in: window.bounds, afterScreenUpdates: false)
        }
        let state = store.debugSnapshot()
        AppLog.ui.notice("Shake to Debug opened")
        presenting = true
        let host = UIHostingController(rootView: DebugReportView(screenshot: screenshot, state: state))
        host.isModalInPresentation = true
        top.present(host, animated: true)
    }

    static func save(note: String, state: String, screenshot: UIImage?) async throws -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH-mm-ss"
        let folder = directory.appendingPathComponent(formatter.string(from: .now), isDirectory: true)
        let png = screenshot?.pngData()
        try await Task.detached(priority: .userInitiated) {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let report = "# Note\n\n\(note.isEmpty ? "(none)" : note)\n\n# State\n\n\(state)"
            try Data(report.utf8).write(to: folder.appendingPathComponent("report.md"), options: .atomic)
            try Data(recentLog().utf8).write(to: folder.appendingPathComponent("log.txt"), options: .atomic)
            if let png { try png.write(to: folder.appendingPathComponent("screenshot.png"), options: .atomic) }
        }.value
        AppLog.ui.notice("Saved debug report \(folder.lastPathComponent, privacy: .public)")
        return folder
    }

    /// App log entries from this launch, newest last.
    nonisolated static func recentLog(limit: Int = 3000) -> String {
        do {
            let store = try OSLogStore(scope: .currentProcessIdentifier)
            let entries = try store.getEntries(at: store.position(timeIntervalSinceLatestBoot: 0),
                                               matching: NSPredicate(format: "subsystem == %@", AppLog.subsystem))
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "HH:mm:ss.SSS"
            let lines = entries.compactMap { $0 as? OSLogEntryLog }.suffix(limit).map { entry in
                "\(formatter.string(from: entry.date)) [\(entry.category)] \(level(entry.level)) \(entry.composedMessage)"
            }
            return lines.isEmpty ? "(no log entries)" : lines.joined(separator: "\n")
        } catch {
            return "Unable to read log: \(error.localizedDescription)"
        }
    }

    nonisolated private static func level(_ level: OSLogEntryLog.Level) -> String {
        switch level {
        case .debug: "debug"
        case .info: "info"
        case .notice: "notice"
        case .error: "ERROR"
        case .fault: "FAULT"
        default: "-"
        }
    }
}

private struct DebugReportView: View {
    let screenshot: UIImage
    let state: String
    @Environment(\.dismiss) private var dismiss
    @State private var note = ""
    @State private var includeScreenshot = true
    @State private var saving = false
    @State private var errorMessage: String?
    @FocusState private var noteFocused: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("What went wrong, or what did you expect?", text: $note, axis: .vertical)
                        .lineLimit(4...12)
                        .focused($noteFocused)
                }
                Section {
                    Toggle("Include Screenshot", isOn: $includeScreenshot)
                    if includeScreenshot {
                        Image(uiImage: screenshot).resizable().scaledToFit().frame(maxHeight: 280)
                            .frame(maxWidth: .infinity)
                    }
                } footer: {
                    Text("The report also includes app state and this session's log. Find it in Files › On My iPhone › \(Branding.name) › \(DebugReporter.folderName).")
                }
                if let errorMessage {
                    Text(errorMessage).foregroundStyle(.red)
                }
            }
            .navigationTitle("Debug Report")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }.disabled(saving)
                }
            }
            .onAppear { noteFocused = true }
            .onDisappear { DebugReporter.presenting = false }
        }
    }

    private func save() {
        saving = true
        Task {
            do {
                _ = try await DebugReporter.save(note: note, state: state,
                                                 screenshot: includeScreenshot ? screenshot : nil)
                dismiss()
            } catch {
                errorMessage = "Save failed: \(error.localizedDescription)"
                saving = false
            }
        }
    }
}

extension AppStore {
    func debugSnapshot() -> String {
        let tabs = ["Queue", "Inbox", "Someday", "Library", "Settings"]
        let info = Bundle.main.infoDictionary
        var lines = [
            "App: \(Branding.name) \(info?["CFBundleShortVersionString"] as? String ?? "?") (\(info?["CFBundleVersion"] as? String ?? "?"))",
            "iOS: \(UIDevice.current.systemVersion), \(UIDevice.current.model)",
            "Time: \(Date.now.formatted(.iso8601))",
            "Tab: \(tabs.indices.contains(selectedTab) ? tabs[selectedTab] : String(selectedTab))",
            "Player sheet: \(showPlayer)",
            "Refreshing: \(refreshing); next refresh: \(nextRefreshDate.map { $0.formatted(.iso8601) } ?? "now")",
            "Podcasts: \(podcasts.count); episodes: \(episodes.count); inbox: \(inbox.count); queue: \(queue.count); someday: \(someday.count)",
            "Playback: playing=\(playback.playing) loading=\(playback.loading) position=\(Int(playback.position))s duration=\(Int(playback.duration))s",
            "Error alert: \(errorMessage ?? "none")",
        ]
        if let current {
            lines.append("\n## Now Playing\n\n" + describe(current))
        }
        let upNext = queue.prefix(5)
        if !upNext.isEmpty {
            lines.append("\n## Up Next (first \(upNext.count))\n\n" + upNext.map(describe).joined(separator: "\n\n"))
        }
        return lines.joined(separator: "\n")
    }

    private func describe(_ episode: Episode) -> String {
        [
            "- \(podcast(for: episode)?.title ?? "?") — \(episode.title)",
            "  id: \(episode.id.uuidString); placement: \(episode.placement.rawValue); played: \(episode.played)",
            "  progress: \(Int(episode.progress))s / \(episode.duration.map { "\(Int($0))s" } ?? "?")",
            "  download: \(episode.downloadState) (\(Int(episode.downloadProgress * 100))%); file: \(episode.localFilename ?? "none")",
            "  analysis: \(episode.analysisState); pending: \(episode.pendingGeneration); chapters: \(episode.chapters.count)",
            "  analysis error: \(episode.analysisError ?? "none")",
        ].joined(separator: "\n")
    }
}
