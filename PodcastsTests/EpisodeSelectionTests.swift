import SwiftData
import XCTest
@testable import Podcasts

@MainActor final class EpisodeSelectionTests: XCTestCase {
    private func episode(_ title: String) -> Episode {
        Episode(podcastID: UUID(), identity: title, title: title,
                enclosureURL: "https://example.com/episode.mp3", published: .now)
    }

    func testMixedSelectionSeparatesOppositeActions() {
        let playing = episode("Playing")
        playing.placement = .current
        playing.localFilename = "playing.mp3"
        let archived = episode("Archived")
        archived.placement = .history
        archived.played = true
        archived.downloadState = "Download failed"
        let active = episode("Active")
        active.placement = .someday
        active.downloadState = "Downloading"
        let rows = [playing, archived, active]
        func targets(_ action: BulkEpisodeAction) -> [UUID] {
            rows.filter { action.includes($0) }.map(\.id)
        }
        XCTAssertEqual(targets(.playNext), [archived.id, active.id])
        XCTAssertEqual(targets(.archive), [playing.id, active.id])
        XCTAssertEqual(targets(.unarchive), [archived.id])
        XCTAssertEqual(targets(.markUnplayed), [archived.id])
        XCTAssertEqual(targets(.markPlayed), [playing.id, active.id])
        XCTAssertEqual(targets(.cancel), [active.id])
        XCTAssertEqual(targets(.retry), [archived.id])
        XCTAssertEqual(targets(.remove), [playing.id])
        XCTAssertTrue(targets(.download).isEmpty)
        active.localFilename = "finished.mp3"
        XCTAssertTrue(targets(.cancel).isEmpty)
    }

    func testBatchQueueMovesKeepDisplayOrderAndExcludeNowPlaying() throws {
        let container = try ModelContainer(for: Schema(versionedSchema: LibrarySchema.self),
                                           migrationPlan: LibraryMigration.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let rows = (0..<4).map { episode(String($0)) }
        for (index, row) in rows.enumerated() {
            row.placement = index == 0 ? .current : .queued
            row.queueOrder = index
            container.mainContext.insert(row)
        }
        try container.mainContext.save()
        let store = try AppStore(context: container.mainContext, defaults: isolatedDefaults())
        store.enqueue([rows[0], rows[3], rows[1]], first: true)
        XCTAssertEqual(store.queue.map(\.id), [rows[3].id, rows[1].id, rows[2].id])
        store.enqueue([rows[3], rows[1]], first: false)
        XCTAssertEqual(store.queue.map(\.id), [rows[2].id, rows[3].id, rows[1].id])
        XCTAssertEqual(store.current?.id, rows[0].id)
    }
}
