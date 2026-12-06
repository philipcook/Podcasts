import SwiftUI
import WebKit

struct PodcastArtwork: View {
    @Environment(AppStore.self) private var store
    var url: String?
    var size: CGFloat
    var body: some View {
        Group {
            if let url, let image = store.refreshedArtwork[url] {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                AsyncImage(url: url.flatMap(URL.init(string:))) { phase in
                    switch phase {
                    case .success(let image): image.resizable().scaledToFill()
                    case .failure:
                        Image(systemName: "photo.badge.exclamationmark").resizable().scaledToFit().padding(size / 4).foregroundStyle(.secondary)
                    default:
                        Image(systemName: "mic.fill").resizable().scaledToFit().padding(size / 4).foregroundStyle(.tint)
                    }
                }
            }
        }
        .frame(width: size, height: size)
        .background(.quaternary)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.08))
        .accessibilityHidden(true)
    }
}

struct EpisodeRow: View {
    enum Style { case compact, inbox, queue }

    @Environment(AppStore.self) private var store
    let episode: Episode
    var style: Style = .compact

    var body: some View {
        let podcast = store.podcast(for: episode)
        HStack(spacing: 12) {
            PodcastArtwork(url: podcast?.artworkURL, size: 56)
            VStack(alignment: .leading, spacing: 4) {
                if style == .compact {
                    Text(episode.title).font(.headline).lineLimit(2)
                    Text(TimeText.remaining(episode)).font(.subheadline).foregroundStyle(.secondary)
                    Text(podcast?.title ?? "Podcast").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                } else {
                    Text(podcast?.title ?? "Podcast").font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    Text(episode.title).font(.headline.bold()).lineLimit(2)
                    Text(metadata).font(.subheadline).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if style == .compact {
                    if episode.downloadState == "Downloading" {
                        ProgressView(value: episode.downloadProgress).accessibilityLabel("Downloading")
                    } else if episode.localFilename != nil {
                        Label("Downloaded", systemImage: "arrow.down.circle.fill").font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, style == .compact ? 4 : 8)
        .contentShape(Rectangle())
    }

    private var metadata: String {
        let published = episode.published == .distantPast
            ? "Publish date unknown"
            : episode.published.formatted(date: .abbreviated, time: .omitted)
        let duration = TimeText.listDuration(episode)
        if style == .inbox, let size = episode.fileSize, size > 0 {
            return "\(published) • \(duration) • \(FileSizeText.format(size))"
        }
        return "\(published) • \(duration)"
    }
}

struct EpisodeActions: View {
    @Environment(AppStore.self) private var store
    let episode: Episode
    var inbox: Bool = false
    var onGoToPodcast: ((Podcast) -> Void)?

    var body: some View {
        if let onGoToPodcast, let podcast = store.podcast(for: episode) {
            Button("Go to Podcast", systemImage: "mic") { onGoToPodcast(podcast) }
        }
        if inbox {
            Button("Download", systemImage: "arrow.down.circle") { store.download(episode) }
                .disabled(episode.localFilename != nil || episode.downloadState == "Downloading")
        }
        Button("Play", systemImage: "play.fill") { store.play(episode) }
        Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") { store.enqueue(episode, first: true) }
            .disabled(episode.placement == .current)
        Button("Play Last", systemImage: "text.line.last.and.arrowtriangle.forward") { store.enqueue(episode, first: false) }
            .disabled(episode.placement == .current)
        Button("Archive", systemImage: "archivebox") { store.archive(episode) }
        if !inbox {
            Button("Move to Inbox", systemImage: "tray") { store.moveToInbox(episode) }
        }
        if episode.played {
            Button("Mark as Unplayed", systemImage: "circle") { store.markUnplayed(episode) }
        } else {
            Button("Mark as Played", systemImage: "checkmark.circle") { store.archive(episode, played: true) }
        }
        Button("Generate Chapters", systemImage: "sparkles") { store.generate(episode) }
            .disabled(episode.pendingGeneration)
    }
}

struct AnalysisStatus: View {
    @Environment(AppStore.self) private var store
    let episode: Episode
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if episode.pendingGeneration { ProgressView(episode.analysisState) }
            else { Text(episode.analysisState).font(.subheadline).foregroundStyle(.secondary) }
            if let error = episode.analysisError { Text(error).font(.caption).foregroundStyle(.red) }
            if !episode.pendingGeneration {
                let retryDeclined = episode.analysisState == "Partially classified" || episode.analysisState == "No sections classified"
                let title = retryDeclined ? "Retry Unclassified Sections" : (episode.chapters.isEmpty ? "Generate Chapters" : "Regenerate Chapters")
                Button(title, systemImage: "sparkles") {
                    store.generate(episode)
                }
            }
            if episode.downloadState == "Downloading" {
                Button("Cancel Download", role: .destructive) { store.cancelDownload(episode) }
            }
        }
    }
}

struct EpisodeDetail: View {
    @Environment(AppStore.self) private var store
    let episode: Episode
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack {
                    Spacer()
                    PodcastArtwork(url: store.podcast(for: episode)?.artworkURL, size: 240)
                    Spacer()
                }
                Text(store.podcast(for: episode)?.title ?? "").font(.headline).foregroundStyle(.tint)
                Text(episode.title).font(.title2.bold())
                HStack {
                    Text(episode.published == .distantPast ? "Publish date unknown" : episode.published.formatted(date: .abbreviated, time: .omitted))
                    Text(episode.duration.map(TimeText.clock) ?? "Duration unknown")
                }.font(.subheadline).foregroundStyle(.secondary)
                HStack {
                    Button("Play", systemImage: "play.fill") { store.play(episode) }.buttonStyle(.borderedProminent)
                    Menu { EpisodeActions(episode: episode, inbox: episode.placement != .queued && episode.placement != .current) }
                        label: { Image(systemName: "ellipsis.circle").font(.title) }
                        .accessibilityLabel("Episode actions")
                }
                AnalysisStatus(episode: episode)
                Divider()
                Text("Show Notes").font(.headline)
                ShowNotes(html: episode.notes).frame(minHeight: 300)
            }.padding()
        }
        .navigationTitle("Episode")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct ShowNotes: UIViewRepresentable {
    let html: String
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.isOpaque = false
        view.backgroundColor = .clear
        return view
    }
    func updateUIView(_ view: WKWebView, context: Context) {
        guard context.coordinator.lastHTML != html else { return }
        context.coordinator.lastHTML = html
        view.loadHTMLString("""
        <!doctype html><html><head><meta name="viewport" content="width=device-width,initial-scale=1">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'">
        <style>:root{color-scheme:light dark}body{font:-apple-system-body;margin:0;overflow-wrap:anywhere}a{color:#3983df}</style>
        </head><body>\(html)</body></html>
        """, baseURL: nil)
    }
    final class Coordinator: NSObject, WKNavigationDelegate {
        var lastHTML: String?
        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if navigationAction.navigationType == .linkActivated {
                if let url = navigationAction.request.url, url.scheme == "https" { UIApplication.shared.open(url) }
                decisionHandler(.cancel)
            } else {
                decisionHandler(navigationAction.request.url?.scheme == "about" ? .allow : .cancel)
            }
        }
    }
}
