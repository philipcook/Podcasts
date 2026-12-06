import SwiftUI

struct FeedPreview: Identifiable {
    let id = UUID()
    let feed: PodcastFeed
    var catalogID: Int?
}

struct SearchView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var results: [CatalogPodcast] = []
    @State private var preview: FeedPreview?
    @State private var loading = false
    @State private var searchError: String?
    @State private var hasSearched = false
    @State private var selected: CatalogPodcast?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Podcast name or RSS URL", text: $query)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .accessibilityLabel("Search podcasts")
                    if !query.isEmpty {
                        Button("Clear Search", systemImage: "xmark.circle.fill") { query = "" }
                            .labelStyle(.iconOnly).foregroundStyle(.secondary)
                    }
                }.padding(12).background(.quaternary, in: RoundedRectangle(cornerRadius: 12)).padding()
                if loading { ProgressView("Loading podcast information…").padding() }
                if let searchError {
                    ContentUnavailableView("Search Failed", systemImage: "exclamationmark.magnifyingglass",
                                           description: Text(searchError))
                } else if results.isEmpty && !loading {
                    ContentUnavailableView(hasSearched ? "No Podcasts Found" : "Find Podcasts",
                                           systemImage: "magnifyingglass",
                                           description: Text("Search Apple's podcast listings or enter a direct HTTP or HTTPS RSS feed URL."))
                } else {
                    List(results) { podcast in
                        Button { selected = podcast } label: {
                            HStack {
                                PodcastArtwork(url: podcast.artworkUrl600, size: 64)
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(podcast.collectionName).font(.headline)
                                    Text(podcast.artistName ?? "").font(.subheadline).foregroundStyle(.secondary)
                                    if subscribed(podcast) { Label("Subscribed", systemImage: "checkmark").font(.caption) }
                                }
                                Spacer()
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }
                Spacer(minLength: 0)
            }
            .navigationTitle("Search")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
            .task(id: query) { await search() }
            .task(id: selected?.id) {
                guard let selected else { return }
                guard let feedURL = selected.feedUrl else {
                    searchError = "This catalog listing does not provide an RSS feed."
                    return
                }
                loading = true
                defer { loading = false }
                do {
                    let feed = try await FeedService.load(feedURL)
                    try Task.checkCancellation()
                    preview = FeedPreview(feed: feed, catalogID: selected.id)
                } catch is CancellationError { }
                catch { searchError = error.localizedDescription }
            }
            .sheet(item: $preview, onDismiss: { selected = nil }) { preview in
                NavigationStack {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 20) {
                            HStack { Spacer(); PodcastArtwork(url: preview.feed.artworkURL, size: 220); Spacer() }
                            Text(preview.feed.title).font(.title2.bold())
                            Text(preview.feed.publisher).foregroundStyle(.secondary)
                            Text("\(preview.feed.episodes.count) episodes available in this feed")
                            let alreadySubscribed = store.podcasts.contains {
                                $0.feedURL == preview.feed.url || (preview.catalogID != nil && $0.catalogID == preview.catalogID)
                            }
                            Button(alreadySubscribed ? "Subscribed" : "Subscribe", systemImage: alreadySubscribed ? "checkmark" : "plus") {
                                do {
                                    try store.subscribe(preview.feed, catalogID: preview.catalogID)
                                    self.preview = nil
                                } catch { store.report(error) }
                            }
                            .buttonStyle(.borderedProminent).disabled(alreadySubscribed)
                            Text("Only the latest existing episode is added to Inbox. Older episodes remain in the podcast's Library page.")
                                .font(.footnote).foregroundStyle(.secondary)
                        }.padding()
                    }
                    .navigationTitle("Podcast")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { Button("Done") { self.preview = nil } }
                }
            }
        }
    }
    private func subscribed(_ podcast: CatalogPodcast) -> Bool {
        store.podcasts.contains {
            $0.catalogID == podcast.id ||
            (podcast.feedUrl.flatMap { try? FeedService.canonicalURL($0).absoluteString } == $0.feedURL)
        }
    }
    private func search() async {
        selected = nil
        results = []
        searchError = nil
        hasSearched = false
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { loading = false; return }
        do {
            try await Task.sleep(for: .milliseconds(400))
            loading = true
            if FeedService.isURLQuery(text) {
                let feed = try await FeedService.load(text)
                try Task.checkCancellation()
                preview = FeedPreview(feed: feed)
            } else {
                let podcasts = try await FeedService.search(text)
                try Task.checkCancellation()
                results = podcasts
            }
            hasSearched = true
            loading = false
        } catch is CancellationError { }
        catch {
            guard !Task.isCancelled else { return }
            loading = false
            searchError = error.localizedDescription
        }
    }
}
