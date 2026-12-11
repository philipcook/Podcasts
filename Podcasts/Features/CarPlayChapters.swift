import CarPlay
import Observation
import OSLog
import UIKit

struct CarPlayChapters: Equatable {
    struct Row: Equatable {
        let id: String
        let title: String
        let start: Double
        let included: Bool
    }

    let episodeID: UUID?
    let canSeek: Bool
    let rows: [Row]

    @MainActor init(store: AppStore, itemLimit: Int) {
        guard let episode = store.current else {
            episodeID = nil
            canSeek = false
            rows = []
            return
        }
        episodeID = episode.id
        canSeek = store.playback.canUseTimeline(for: episode)
        rows = ChapterGroup.groups(for: episode.chapters).prefix(max(0, itemLimit)).map {
            Row(id: $0.id, title: $0.displayTitle, start: $0.start, included: $0.isIncluded)
        }
    }
}
