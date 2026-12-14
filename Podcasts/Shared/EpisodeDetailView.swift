import SwiftUI
import UIKit
import WebKit

private struct PlayButtonForeground: ShapeStyle {
    let tint: Color

    func resolve(in environment: EnvironmentValues) -> Color {
        let fill = tint.resolve(in: environment)
        let luminance = 0.2126 * fill.linearRed + 0.7152 * fill.linearGreen + 0.0722 * fill.linearBlue
        let blackContrast = (luminance + 0.05) / 0.05
        let whiteContrast = 1.05 / (luminance + 0.05)
        return blackContrast >= whiteContrast ? .black : .white
    }
}

struct EpisodeDetail: View {
    @Environment(AppStore.self) private var store
    @AppStorage(PodcastArtworkBackgroundSetting.key(for: .episode))
    private var backgroundStyle = PodcastBackgroundStyle.none
    let episode: Episode

    private var showNotesSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Divider()
            Text("Show Notes").font(.headline)
            ShowNotes(html: episode.notes, usesArtworkBackground: backgroundStyle != .none)
        }
    }

    private func actionIcon(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.title)
            .frame(width: 44, height: 44)
            .background {
                if backgroundStyle != .none {
                    Circle().fill(.black.opacity(0.55))
                }
            }
    }

    private var actionControls: some View {
        let playTint = backgroundStyle == .none ? store.accentColor : Color.white
        return HStack {
            Button("Play", systemImage: "play.fill") { store.play(episode) }
                .buttonStyle(.borderedProminent)
                .tint(playTint)
                .foregroundStyle(PlayButtonForeground(tint: playTint))
                .fontWeight(.semibold)
            if episode.localFilename == nil {
                if episode.downloadState == "Downloading" {
                    ProgressView(value: episode.downloadProgress)
                        .progressViewStyle(.circular)
                        .frame(width: 44, height: 44)
                        .accessibilityLabel("Downloading")
                } else {
                    Button {
                        store.download(episode)
                    } label: {
                        actionIcon(EpisodeAction.download.systemImage)
                    }
                    .accessibilityLabel("Download")
                }
            }
            Button {
                EpisodeAction.archive.perform(episode, store: store, inbox: episode.placement == .inbox,
                                              onGoToPodcast: nil)
            } label: {
                actionIcon(episode.placement == .history ? "tray.and.arrow.up" : EpisodeAction.archive.systemImage)
            }
            .accessibilityLabel(EpisodeAction.archive.title(for: episode))
            Menu {
                EpisodeActions(episode: episode, inbox: episode.placement == .inbox,
                               excludedActions: [.download, .archive])
            } label: {
                actionIcon("ellipsis.circle")
            }
            .accessibilityLabel("Episode actions")
        }
    }

    @ViewBuilder
    private var chapterSection: some View {
        if !episode.chapters.isEmpty {
            let chapters = ChapterGroup.groups(for: episode.chapters)
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Chapters").font(.headline)
                    Spacer()
                    NavigationLink("Manage") {
                        ChaptersView(episode: episode)
                    }
                    .font(.subheadline)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background {
                        if backgroundStyle != .none {
                            Capsule().fill(.black.opacity(0.55))
                        }
                    }
                }
                ChapterPlaybackRows(episode: episode, chapters: chapters,
                                    usesArtworkBackground: backgroundStyle != .none)
                if episode.analysisMediaID == nil ||
                    episode.savedTranscriptMediaID != episode.analysisMediaID ||
                    episode.savedTranscript.isEmpty {
                    Text("A matching transcript is required to exclude editorial chapters.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack {
                    Spacer()
                    PodcastArtwork(url: store.podcast(for: episode)?.displayArtworkURL, size: 240)
                    Spacer()
                }
                Text(store.podcast(for: episode)?.displayTitle ?? "").font(.headline).foregroundStyle(.tint)
                Text(episode.title).font(.title2.bold())
                HStack {
                    Text(episode.published == .distantPast ? "Publish date unknown" : episode.published.formatted(date: .abbreviated, time: .omitted))
                    Text(episode.duration.map(TimeText.clock) ?? "Duration unknown")
                }.font(.subheadline).foregroundStyle(.secondary)
                actionControls
                chapterSection
                showNotesSection
            }.padding()
        }
        .background {
            PodcastArtworkBackground(url: store.podcast(for: episode)?.displayArtworkURL, surface: .episode)
        }
        .foregroundStyle(backgroundStyle == .none ? Color(uiColor: .label) : .white)
        .tint(backgroundStyle == .none ? Color.accentColor : Color.white)
        .navigationTitle("Episode")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct ShowNotes: UIViewRepresentable {
    let html: String
    var usesArtworkBackground = false
    @State private var height: CGFloat = 1

    func makeCoordinator() -> Coordinator { Coordinator(height: $height) }
    func makeUIView(context: Context) -> ContentWebView {
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.websiteDataStore = .nonPersistent()
        let view = ContentWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.scrollView.isScrollEnabled = false
        view.isOpaque = false
        view.backgroundColor = .clear
        view.scrollView.backgroundColor = .clear
        view.onWidthChange = { [weak coordinator = context.coordinator, weak view] in
            guard let view else { return }
            coordinator?.measure(view)
        }
        context.coordinator.observeContentSize(of: view)
        return view
    }
    func updateUIView(_ view: ContentWebView, context: Context) {
        guard context.coordinator.lastHTML != html ||
                context.coordinator.lastUsesArtworkBackground != usesArtworkBackground else { return }
        context.coordinator.lastHTML = html
        context.coordinator.lastUsesArtworkBackground = usesArtworkBackground
        context.coordinator.contentVersion += 1
        let textColor = usesArtworkBackground ? "#fff" : "CanvasText"
        let linkColor = usesArtworkBackground ? "#a8d7ff" : "#075ec8"
        view.loadHTMLString("""
        <!doctype html><html><head><meta name="viewport" content="width=device-width,initial-scale=1">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'">
        <style>:root{color-scheme:light dark}body{display:flow-root;font:-apple-system-body;margin:0;overflow-wrap:anywhere;color:\(textColor)}body,body *{color:inherit!important}a{color:\(linkColor)!important;text-decoration:underline}</style>
        </head><body>\(html)</body></html>
        """, baseURL: nil)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: ContentWebView, context: Context) -> CGSize? {
        guard let width = proposal.width else { return nil }
        return CGSize(width: width, height: height)
    }

    final class ContentWebView: WKWebView {
        var onWidthChange: (() -> Void)?
        private var lastWidth: CGFloat = 0

        override func layoutSubviews() {
            super.layoutSubviews()
            guard bounds.width > 0, bounds.width != lastWidth else { return }
            lastWidth = bounds.width
            onWidthChange?()
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var lastHTML: String?
        var lastUsesArtworkBackground = false
        var contentVersion = 0
        private var height: Binding<CGFloat>
        private var contentSizeObservation: NSKeyValueObservation?

        init(height: Binding<CGFloat>) {
            self.height = height
        }

        func observeContentSize(of webView: WKWebView) {
            contentSizeObservation = webView.scrollView.observe(\.contentSize, options: [.new]) { [weak self, weak webView] _, _ in
                // UIKit reports scroll view content size changes on the main thread.
                MainActor.assumeIsolated {
                    guard let webView else { return }
                    self?.measure(webView)
                }
            }
        }

        func measure(_ webView: WKWebView) {
            guard !webView.isLoading, webView.bounds.width > 0 else { return }
            let version = contentVersion
            let width = webView.bounds.width
            webView.evaluateJavaScript("document.body ? document.body.scrollHeight : 0") { [weak self, weak webView] result, error in
                guard let self, let webView, self.contentVersion == version, webView.bounds.width == width else { return }
                if let error {
                    AppLog.ui.error("Show notes measurement failed: \((error as NSError).code, privacy: .public)")
                } else if let value = result as? NSNumber {
                    let measuredHeight = max(1, CGFloat(truncating: value).rounded(.up))
                    if self.height.wrappedValue != measuredHeight {
                        self.height.wrappedValue = measuredHeight
                    }
                }
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            measure(webView)
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
            if navigationAction.navigationType == .linkActivated {
                if let url = navigationAction.request.url, url.scheme == "https" { UIApplication.shared.open(url) }
                decisionHandler(.cancel)
            } else {
                decisionHandler(navigationAction.request.url?.scheme == "about" ? .allow : .cancel)
            }
        }
    }
}
