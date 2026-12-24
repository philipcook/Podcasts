import SwiftData
import SwiftUI

enum HistoryFilter: String, CaseIterable {
    case all = "All", played = "Played", archived = "Archived"
}

struct HistoryItem: Identifiable, Sendable {
    let id: UUID
    let date: Date?
    let played: Bool

    var metadata: String {
        let action = played ? String(localized: "Played") : String(localized: "Archived")
        guard let date else { return action }
        return "\(action) • \(date.formatted(date: .abbreviated, time: .shortened))"
    }
}

struct HistoryGroup: Identifiable, Sendable {
    let id: String
    var items: [HistoryItem]

    static func title(for date: Date?, now: Date, calendar: Calendar) -> String {
        guard let date else { return String(localized: "Earlier") }
        if calendar.isDate(date, inSameDayAs: now) { return String(localized: "Today") }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: yesterday) { return String(localized: "Yesterday") }
        if calendar.isDate(date, equalTo: now, toGranularity: .weekOfYear) { return String(localized: "This Week") }
        if calendar.isDate(date, equalTo: now, toGranularity: .month) { return String(localized: "This Month") }
        if calendar.isDate(date, equalTo: now, toGranularity: .year) {
            var format = Date.FormatStyle.dateTime.month(.wide)
            format.calendar = calendar
            format.timeZone = calendar.timeZone
            return date.formatted(format)
        }
        return String(calendar.component(.year, from: date))
    }
}

struct HistoryQuery: Hashable, Sendable {
    let filter: HistoryFilter
    let search: String
    let podcastIDs: [UUID]
    let revision: Int
    let day: Date

    static let pageSize = 80

    // Keep SwiftData models on their own executor and return only the visible row data.
    @concurrent func page(in container: ModelContainer, offset: Int) async throws -> [HistoryGroup] {
        try Task.checkCancellation()
        let context = ModelContext(container)
        let includePlayed = filter != .archived
        let includeArchived = filter != .played
        let term = search
        let shows = podcastIDs
        let unfiltered = term.isEmpty
        let predicate = #Predicate<Episode> { episode in
            ((episode.historyDate != nil &&
              ((includePlayed && episode.historyPlayed) || (includeArchived && !episode.historyPlayed))) ||
             (includePlayed && episode.historyDate == nil && episode.played)) &&
            (unfiltered || shows.contains(episode.podcastID) || episode.title.localizedStandardContains(term))
        }
        var request = FetchDescriptor(predicate: predicate, sortBy: [
            SortDescriptor(\Episode.historyDate, order: .reverse), SortDescriptor(\Episode.identity)
        ])
        request.fetchOffset = offset
        request.fetchLimit = Self.pageSize
        request.propertiesToFetch = [\.id, \.historyDate, \.historyPlayed]
        var groups: [HistoryGroup] = []
        let calendar = Calendar.current
        for episode in try context.fetch(request) {
            try Task.checkCancellation()
            let date = episode.historyDate
            let title = HistoryGroup.title(for: date, now: day, calendar: calendar)
            if groups.last?.id != title { groups.append(HistoryGroup(id: title, items: [])) }
            groups[groups.count - 1].items.append(HistoryItem(id: episode.id, date: date,
                                                               played: date == nil || episode.historyPlayed))
        }
        return groups
    }
}

struct HistoryView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.scenePhase) private var phase
    @State private var search = ""
    @State private var debouncedSearch = ""
    @State private var filter = HistoryFilter.all
    @State private var selectedEpisode: Episode?
    @State private var selectedPodcast: Podcast?
    @State private var day = Calendar.current.startOfDay(for: .now)

    private var query: HistoryQuery {
        let term = debouncedSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = store.podcasts.compactMap { podcast in
            term.isEmpty || podcast.displayTitle.localizedStandardContains(term) ? podcast.id : nil
        }
        return HistoryQuery(filter: filter, search: term, podcastIDs: matches,
                            revision: store.historyRevision, day: day)
    }

    var body: some View {
        let request = query
        NavigationStack {
            HistoryResults(query: request, selectedEpisode: $selectedEpisode, selectedPodcast: $selectedPodcast)
                .id(request)
                .navigationTitle("History")
                .navigationDestination(item: $selectedEpisode) { EpisodeDetail(episode: $0) }
                .navigationDestination(item: $selectedPodcast) { PodcastDetail(podcast: $0) }
                .toolbar {
                    Menu("Filter", systemImage: filter == .all
                         ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill") {
                        Picker("Filter", selection: $filter) {
                            ForEach(HistoryFilter.allCases, id: \.self) { option in
                                Text(LocalizedStringKey(option.rawValue)).tag(option)
                            }
                        }
                    }
                }
        }
        .searchable(text: $search, prompt: "Search podcasts and episodes")
        .task(id: search) {
            if !search.isEmpty {
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            }
            debouncedSearch = search
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in updateDay() }
        .onChange(of: phase) { if phase == .active { updateDay() } }
        .onAppear { updateDay() }
    }

    private func updateDay() { day = Calendar.current.startOfDay(for: .now) }
}

private struct HistoryResults: View {
    @Environment(AppStore.self) private var store
    let query: HistoryQuery
    @Binding var selectedEpisode: Episode?
    @Binding var selectedPodcast: Podcast?
    @State private var groups: [HistoryGroup] = []
    @State private var offset = 0
    @State private var hasMore = true
    @State private var failed = false

    var body: some View {
        List {
            ForEach(groups) { group in
                Section(group.id) {
                    ForEach(group.items) { item in
                        HistoryRow(item: item, selectedEpisode: $selectedEpisode, selectedPodcast: $selectedPodcast)
                    }
                }
            }
            if failed {
                Button("Retry Loading History") { failed = false }
            } else if hasMore {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .task(id: offset) { await loadPage() }
            }
        }
        .listStyle(.insetGrouped)
        .listRowSpacing(8)
        .overlay {
            if groups.isEmpty && !hasMore {
                if query.search.isEmpty {
                    ContentUnavailableView("No History", systemImage: "clock.arrow.circlepath",
                                           description: Text("Episodes appear here when played or archived."))
                } else {
                    ContentUnavailableView.search(text: query.search)
                }
            }
        }
    }

    private func loadPage() async {
        do {
            var page = try await query.page(in: store.container, offset: offset)
            try Task.checkCancellation()
            let count = page.reduce(0) { $0 + $1.items.count }
            if let first = page.first, groups.last?.id == first.id {
                groups[groups.count - 1].items.append(contentsOf: first.items)
                page.removeFirst()
            }
            groups.append(contentsOf: page)
            hasMore = count == HistoryQuery.pageSize
            offset += count
        } catch is CancellationError {
            return
        } catch {
            failed = true
            store.report(error)
        }
    }
}

private struct HistoryRow: View {
    @Environment(AppStore.self) private var store
    let item: HistoryItem
    @Binding var selectedEpisode: Episode?
    @Binding var selectedPodcast: Podcast?

    var body: some View {
        if let episode = store.episode(withID: item.id) {
            EpisodeRow(episode: episode, style: .queue, historyMetadata: item.metadata)
                .selectable(false, section: .library, onGoToPodcast: { selectedPodcast = $0 }) {
                    selectedEpisode = episode
                }
                .episodeListRow()
        }
    }
}
