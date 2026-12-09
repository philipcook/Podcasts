import Foundation
import OSLog

extension AppStore {
    func setChapterIncludedByDefault(_ included: Bool, kind: ChapterKind) {
        guard kind != .content else {
            AppLog.chapters.error("Editorial chapter default is not configurable")
            return
        }
        guard included != includedChapterKinds.contains(kind) else { return }
        if included { includedChapterKinds.insert(kind) }
        else { includedChapterKinds.remove(kind) }
        defaults.set(includedChapterKinds.map(\.rawValue).sorted(), forKey: Self.includedChapterKindsKey)
        AppLog.chapters.notice("Chapter default: \(kind.rawValue, privacy: .public), included=\(included, privacy: .public)")
    }
    func applyingChapterDefaults(to chapters: [Chapter], podcastID: UUID? = nil) -> [Chapter] {
        chapters.map { original in
            guard original.inclusionOverride == nil, original.kind != .content,
                  chapterDefault(original.kind, podcastID: podcastID) else { return original }
            var chapter = original
            chapter.inclusionOverride = true
            return chapter
        }
    }

    func chapterDefault(_ kind: ChapterKind, podcastID: UUID?) -> Bool {
        if let podcastID, let value = defaults.object(forKey: "chapter.\(podcastID).\(kind.rawValue)") as? Bool { return value }
        return includedChapterKinds.contains(kind)
    }
}
