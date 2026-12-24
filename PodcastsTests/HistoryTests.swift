import SwiftData
import XCTest
@testable import Podcasts

@MainActor final class HistoryTests: XCTestCase {
    func testHistoryPaginationSearchAndFilters() async throws {
        let container = try ModelContainer(for: Schema(versionedSchema: LibrarySchema.self),
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let show = UUID()
        let now = Date.now
        for index in 0..<1000 {
            let episode = Episode(podcastID: show, identity: String(index), title: "Episode \(index)",
                                  enclosureURL: "https://example.com/audio.mp3", published: now)
            if index <= 80 {
                episode.historyDate = now.addingTimeInterval(-Double(index))
                episode.historyPlayed = index == 0
            }
            container.mainContext.insert(episode)
        }
        try container.mainContext.save()
        let all = HistoryQuery(filter: .all, search: "", podcastIDs: [], revision: 0, day: now)
        let first = try await all.page(in: container, offset: 0).flatMap(\.items)
        let second = try await all.page(in: container, offset: first.count).flatMap(\.items)
        XCTAssertEqual(first.count, 80)
        XCTAssertEqual(first.first?.played, true)
        XCTAssertEqual(second.count, 1)
        XCTAssertEqual(Set((first + second).map(\.id)).count, 81)
        let played = HistoryQuery(filter: .played, search: "episode 0", podcastIDs: [], revision: 0, day: now)
        let results = try await played.page(in: container, offset: 0)
        XCTAssertEqual(results.flatMap(\.items).map(\.id), Array(first.prefix(1)).map(\.id))
        let archived = HistoryQuery(filter: .archived, search: "Show", podcastIDs: [show], revision: 0, day: now)
        let matches = try await archived.page(in: container, offset: 0).flatMap(\.items)
        XCTAssertEqual(matches.count, 80)
        XCTAssertFalse(matches.contains { $0.played })
    }

    func testVersionEightHistoryIncludesOnlyKnownPlays() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let config = ModelConfiguration(url: directory.appendingPathComponent("Library.store"))
        do {
            let old = try ModelContainer(for: Schema(versionedSchema: LibrarySchemaV8.self), configurations: config)
            for title in ["Played", "Imported"] {
                let episode = LibrarySchemaV8.Episode(podcastID: UUID(), identity: title, title: title,
                                                      enclosureURL: "https://example.com/audio.mp3", published: .now)
                episode.played = title == "Played"
                old.mainContext.insert(episode)
            }
            try old.mainContext.save()
        }
        let new = try ModelContainer(for: Schema(versionedSchema: LibrarySchema.self),
                                     migrationPlan: LibraryMigration.self, configurations: config)
        let query = HistoryQuery(filter: .all, search: "", podcastIDs: [], revision: 0, day: .now)
        let groups = try await query.page(in: new, offset: 0)
        XCTAssertEqual(groups.map(\.id), [String(localized: "Earlier")])
        XCTAssertEqual(groups.first?.items.count, 1)
        XCTAssertTrue(groups.first?.items.first?.played == true)
    }
}
