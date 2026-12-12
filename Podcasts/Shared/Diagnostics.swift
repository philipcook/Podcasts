import OSLog

/// Shared loggers. Key state transitions log at `.notice` for diagnostics.
enum AppLog {
    static let subsystem = "org.philipcook.Podcasts"
    static let library = Logger(subsystem: subsystem, category: "Library")
    static let feeds = Logger(subsystem: subsystem, category: "Feeds")
    static let playback = Logger(subsystem: subsystem, category: "Playback")
    static let watch = Logger(subsystem: subsystem, category: "Watch")
    static let downloads = Logger(subsystem: subsystem, category: "Downloads")
    static let chapters = Logger(subsystem: subsystem, category: "Chapters")
    static let ui = Logger(subsystem: subsystem, category: "UI")
}
