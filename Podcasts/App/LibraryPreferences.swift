import Foundation
import OSLog

enum NotificationPreferences {
    static let showIconBadgeKey = "notifications.showAppIconBadge"
    static let clearOnOpenKey = "notifications.clearOnOpen"

    static var showIconBadge: Bool {
        if let value = UserDefaults.standard.object(forKey: showIconBadgeKey) as? Bool {
            return value
        }
        return true
    }

    static var clearOnOpen: Bool {
        if let value = UserDefaults.standard.object(forKey: clearOnOpenKey) as? Bool {
            return value
        }
        return true
    }
}

enum ChapterPlaybackRule: Hashable {
    case include, skip, skipUnder(Int)

    init?(storedValue: String) {
        switch storedValue {
        case "include": self = .include
        case "skip": self = .skip
        default:
            guard let seconds = Int(storedValue), seconds > 0 else { return nil }
            self = .skipUnder(seconds)
        }
    }

    var storedValue: String {
        switch self {
        case .include: "include"
        case .skip: "skip"
        case .skipUnder(let seconds): String(seconds)
        }
    }

    func includes(duration: Double) -> Bool {
        switch self {
        case .include: true
        case .skip: false
        case .skipUnder(let seconds): duration >= Double(seconds)
        }
    }
}

extension AppStore {
    func setTrimSilence(_ level: SilenceLevel?, for podcastID: UUID?) {
        let previous = current.map { SilenceLevel.effective(for: $0.podcastID, in: defaults) }
        let key = podcastID.map { SilenceLevel.key(for: $0) } ?? SilenceLevel.key
        if let level { defaults.set(level.rawValue, forKey: key) }
        else { defaults.removeObject(forKey: key) }
        AppLog.playback.notice("Trim Silence preference: \(level?.rawValue ?? "inherit", privacy: .public)")
        if let current, previous != SilenceLevel.effective(for: current.podcastID, in: defaults) {
            playback.refreshSilence()
        }
    }

    func setChapterIncludedByDefault(_ included: Bool, kind: ChapterKind) {
        setChapterRule(included ? .include : .skip, kind: kind)
    }

    func setChapterRule(_ rule: ChapterPlaybackRule?, kind: ChapterKind, podcastID: UUID? = nil) {
        guard kind != .content, podcastID != nil || rule != nil else { return }
        if case .skipUnder(let seconds) = rule {
            guard seconds > 0, kind == .intro || kind == .outro else { return }
        }
        let key = podcastID.map { "chapter.\($0).\(kind.rawValue)" } ?? kind.rawValue
        // Clear the old Boolean override so it cannot resurface after choosing App Default.
        if podcastID != nil { defaults.removeObject(forKey: key) }
        chapterRules[key] = rule?.storedValue
        defaults.set(chapterRules, forKey: Self.chapterRulesKey)
        AppLog.chapters.notice("Chapter default: \(kind.rawValue, privacy: .public), rule=\(rule?.storedValue ?? "inherit", privacy: .public)")
    }

    func chapterOverride(_ kind: ChapterKind, podcastID: UUID) -> ChapterPlaybackRule? {
        let key = "chapter.\(podcastID).\(kind.rawValue)"
        if let rule = chapterRules[key].flatMap(ChapterPlaybackRule.init(storedValue:)) { return rule }
        guard let included = defaults.object(forKey: key) as? Bool else { return nil }
        return included ? .include : .skip
    }

    func chapterDefault(_ kind: ChapterKind, podcastID: UUID? = nil) -> ChapterPlaybackRule {
        if let podcastID, let rule = chapterOverride(kind, podcastID: podcastID) { return rule }
        if let rule = chapterRules[kind.rawValue].flatMap(ChapterPlaybackRule.init(storedValue:)) { return rule }
        return defaults.stringArray(forKey: Self.includedChapterKindsKey)?.contains(kind.rawValue) == true ? .include : .skip
    }

    func applyingChapterDefaults(to chapters: [Chapter], podcastID: UUID? = nil) -> [Chapter] {
        chapters.map { original in
            guard original.inclusionOverride == nil, original.kind != .content,
                  chapterDefault(original.kind, podcastID: podcastID)
                    .includes(duration: original.end - original.start) else { return original }
            var chapter = original
            chapter.inclusionOverride = true
            return chapter
        }
    }
}
