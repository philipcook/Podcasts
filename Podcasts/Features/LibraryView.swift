import SwiftUI

enum LibrarySort {
    static let ignoreTheKey = "library.ignoreLeadingThe"

    static func sorted(_ podcasts: [Podcast], ignoringThe: Bool) -> [Podcast] {
        podcasts.map { podcast in
            let title = podcast.displayTitle
            return (podcast, ignoringThe ? sortTitle(title) : title)
        }
        .sorted { $0.1.localizedStandardCompare($1.1) == .orderedAscending }
        .map { $0.0 }
    }

    private static func sortTitle(_ title: String) -> String {
        guard title.prefix(3).lowercased() == "the" else { return title }
        let suffix = title.dropFirst(3)
        guard suffix.first?.isWhitespace == true else { return title }
        let remainder = suffix.drop(while: \.isWhitespace)
        return remainder.isEmpty ? title : String(remainder)
    }
}

struct LibraryView: View {
    @AppStorage(LibrarySort.ignoreTheKey) private var ignoreLeadingThe = true
    @Environment(AppStore.self) private var store
    @State private var podcastToUnsubscribe: Podcast?
    @State private var confirmingUnsubscribe = false
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 12), count: 3)
    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: columns, spacing: 24) {
                    ForEach(LibrarySort.sorted(store.podcasts, ignoringThe: ignoreLeadingThe)) { podcast in
                        LibraryPodcastCard(podcast: podcast) {
                            podcastToUnsubscribe = podcast
                            confirmingUnsubscribe = true
                        }
                    }
                }.padding()
            }
            .overlay {
                if store.podcasts.isEmpty {
                    ContentUnavailableView("No Subscriptions", systemImage: "books.vertical",
                                           description: Text("Find a podcast in Search to build your library."))
                }
            }
            .navigationTitle("Library")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    NavigationLink {
                        SettingsView()
                    } label: {
                        Label("Settings", systemImage: "gearshape")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Add Podcast", systemImage: "plus") { store.subscriptionSheet = SubscriptionSheet() }
                        .labelStyle(.iconOnly)
                }
            }
            .navigationDestination(for: UUID.self) { id in
                if let podcast = store.podcasts.first(where: { $0.id == id }) {
                    PodcastDetail(podcast: podcast)
                }
            }
            .confirmationDialog("Unsubscribe from \(podcastToUnsubscribe?.displayTitle ?? "Podcast")?",
                                isPresented: $confirmingUnsubscribe, presenting: podcastToUnsubscribe) { podcast in
                Button("Unsubscribe", role: .destructive) {
                    do {
                        try store.unsubscribe(podcast)
                    } catch {
                        store.report(error)
                    }
                }
            } message: { _ in
                Text("This removes the podcast and its episodes from your library, including downloaded audio.")
            }
        }
    }
}

private struct LibraryPodcastCard: View {
    @Environment(AppStore.self) private var store
    let podcast: Podcast
    var onUnsubscribe: () -> Void

    var body: some View {
        let unplayedCount = store.unplayedEpisodeCount(for: podcast)
        NavigationLink(value: podcast.id) {
            VStack(alignment: .leading, spacing: 6) {
                GeometryReader { geometry in
                    PodcastArtwork(url: podcast.displayArtworkURL, size: geometry.size.width)
                        .overlay(alignment: .topTrailing) {
                            if unplayedCount > 0 {
                                Text(unplayedCount.formatted())
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(.red, in: Capsule())
                                    .overlay {
                                        Capsule().strokeBorder(.white.opacity(0.9), lineWidth: 1.5)
                                    }
                                    .shadow(color: .black.opacity(0.4), radius: 3, y: 1)
                                    .padding(4)
                            }
                        }
                }.aspectRatio(1, contentMode: .fit)
                ZStack(alignment: .topLeading) {
                    Text("A\nA")
                        .font(.headline)
                        .opacity(0)
                    Text(podcast.displayTitle)
                        .font(.headline)
                        .lineLimit(2)
                        .foregroundStyle(.primary)
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
                Text(podcast.displayPublisher).font(.caption).lineLimit(1).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("podcast-card-\(podcast.id.uuidString)")
        .accessibilityLabel(unplayedCount > 0
                            ? "Open \(podcast.displayTitle), by \(podcast.displayPublisher), \(unplayedCount) unplayed episodes"
                            : "Open \(podcast.displayTitle), by \(podcast.displayPublisher)")
        .contextMenu {
            Button("Share Podcast", systemImage: "square.and.arrow.up") {
                store.sharePodcast(podcast)
            }
            .disabled(store.sharingPodcastID != nil)
            Button("Copy Feed", systemImage: "doc.on.doc") {
                store.copyPodcastFeed(podcast)
            }
            Button("Mark All as Played", systemImage: "checkmark.circle") {
                store.markAllPlayed(for: podcast)
            }
            Button("Unsubscribe", systemImage: "trash", role: .destructive, action: onUnsubscribe)
        }
    }
}
