import SwiftUI

struct SearchView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var results: [CatalogPodcast] = []
    @State private var preview: SubscriptionSheet?
    @State private var loading = false
    @State private var searchError: String?
    @State private var hasSearched = false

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
                                           description: Text("Search Apple's podcast listings or enter an RSS feed or Apple Podcasts link."))
                } else {
                    List(results) { podcast in
                        Button {
                            guard let url = podcast.feedUrl else {
                                searchError = String(localized: "This podcast has no RSS feed.")
                                return
                            }
                            preview = SubscriptionSheet(url: url, catalogID: podcast.id)
                        } label: {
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
            .sheet(item: $preview) { request in
                if let url = request.url {
                    SubscriptionPreview(url: url, catalogID: request.catalogID, loadedFeed: request.loadedFeed)
                }
            }
        }
    }
    private func subscribed(_ podcast: CatalogPodcast) -> Bool {
        let url = podcast.feedUrl.flatMap { try? FeedService.canonicalURL($0).absoluteString }
        return store.podcasts.contains { $0.catalogID == podcast.id || $0.feedURL == url }
    }
    private func search() async {
        results = []
        searchError = nil
        hasSearched = false
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { loading = false; return }
        do {
            try await Task.sleep(for: .milliseconds(400))
            loading = true
            if FeedService.isURLQuery(text) {
                let source = try await FeedService.subscriptionSource(text)
                let feed = try await FeedService.load(source.url)
                try Task.checkCancellation()
                preview = SubscriptionSheet(url: source.url, catalogID: source.catalogID, loadedFeed: feed)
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

struct SubscriptionPreview: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let url: String
    @State private var catalogID: Int?
    @State private var feed: PodcastFeed?
    @State private var failure: String?
    @State private var retry = 0
    @State private var subscriptionError: String?

    init(url: String, catalogID: Int? = nil, loadedFeed: PodcastFeed? = nil) {
        self.url = url
        _catalogID = State(initialValue: catalogID)
        _feed = State(initialValue: loadedFeed)
    }

    var body: some View {
        NavigationStack {
            Group {
                if let feed {
                    episodes(feed)
                } else if let failure {
                    ContentUnavailableView {
                        Label("Unable to Load Podcast", systemImage: "exclamationmark.circle")
                    } description: {
                        Text(failure)
                    } actions: {
                        Button("Try Again") { retry += 1 }
                    }
                } else {
                    ProgressView("Loading podcast information…")
                }
            }
            .navigationTitle("Podcast")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
            .task(id: retry) {
                guard feed == nil else { return }
                failure = nil
                do {
                    let source = try await FeedService.subscriptionSource(url)
                    let result = try await FeedService.load(source.url)
                    try Task.checkCancellation()
                    catalogID = catalogID ?? source.catalogID
                    feed = result
                    AppLog.ui.notice("Preview loaded with \(result.episodes.count, privacy: .public) episodes")
                } catch {
                    guard !Task.isCancelled else { return }
                    failure = error.localizedDescription
                    AppLog.ui.notice("Podcast preview failed")
                }
            }
            .alert("Unable to Subscribe", isPresented: Binding(
                get: { subscriptionError != nil }, set: { if !$0 { subscriptionError = nil } }
            )) {
                Button("OK") { subscriptionError = nil }
            } message: { Text(subscriptionError ?? "") }
        }
    }

    private func episodes(_ feed: PodcastFeed) -> some View {
        let subscribed = store.podcasts.contains {
            $0.feedURL == feed.url || (catalogID != nil && $0.catalogID == catalogID)
        }
        return List {
            VStack(spacing: 8) {
                PodcastArtwork(url: feed.artworkURL, size: 144)
                Text(feed.title).font(.title2.bold())
                if !feed.publisher.isEmpty {
                    Text(feed.publisher).foregroundStyle(.secondary)
                }
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .listRowSeparator(.hidden)

            Section {
                // A feed may reuse GUIDs. The preview is an immutable snapshot.
                ForEach(feed.episodes.indices, id: \.self) { index in
                    let episode = feed.episodes[index]
                    VStack(alignment: .leading, spacing: 5) {
                        Text(episode.title).font(.headline)
                        HStack {
                            if episode.published != .distantPast {
                                Text(episode.published, format: .dateTime.day().month().year())
                            }
                            if let duration = episode.duration, duration > 0 {
                                Label(TimeText.roundedDuration(duration), systemImage: "clock")
                            }
                        }
                        .font(.subheadline).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 5)
                    .accessibilityElement(children: .combine)
                }
            } header: {
                HStack {
                    Text("Episodes")
                    Spacer()
                    Text(feed.episodes.count, format: .number)
                }.font(.headline).textCase(nil)
            }
        }
        .listStyle(.plain)
        .safeAreaBar(edge: .bottom) {
            VStack(spacing: 6) {
                Button {
                    do {
                        try store.subscribe(feed, catalogID: catalogID)
                        dismiss()
                    } catch { subscriptionError = error.localizedDescription }
                } label: {
                    Label(subscribed ? "Subscribed" : "Subscribe", systemImage: subscribed ? "checkmark" : "plus")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).controlSize(.large).disabled(subscribed)
                if !subscribed {
                    Text("The latest episode goes to Inbox. Older episodes are available in Library.")
                        .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
            }
            .padding(.horizontal).padding(.vertical, 8)
            .background(.regularMaterial)
        }
    }
}
