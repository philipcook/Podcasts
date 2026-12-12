import Foundation
import UIKit
import OSLog

extension AppStore {
    func sharePodcast(_ episode: Episode) {
        guard sharingEpisodeID == nil, let podcast = podcast(for: episode),
              let window = UIApplication.shared.connectedScenes
                .compactMap({ $0 as? UIWindowScene })
                .filter({ $0.activationState == .foregroundActive })
                .flatMap(\.windows).first(where: \.isKeyWindow),
              let root = window.rootViewController else { return }
        let episodeID = episode.id
        let catalogID = podcast.catalogID
        let feedURL = podcast.feedURL
        let podcastTitle = podcast.title
        let episodeTitle = episode.title
        let guid = String(episode.identity.dropFirst((podcast.id.uuidString + "|").count))
        let audioURL = episode.enclosureURL
        sharingEpisodeID = episodeID
        AppLog.ui.notice("Episode share lookup started")
        Task {
            defer { sharingEpisodeID = nil }
            do {
                let url = try await FeedService.appleEpisodeURL(catalogID: catalogID, feedURL: feedURL,
                    podcastTitle: podcastTitle, episodeTitle: episodeTitle, guid: guid, audioURL: audioURL)
                guard episodes.contains(where: { $0.id == episodeID }), window.windowScene?.activationState == .foregroundActive else { return }
                var presenter = root
                while let presented = presenter.presentedViewController { presenter = presented }
                let controller = UIActivityViewController(activityItems: [url], applicationActivities: nil)
                if let popover = controller.popoverPresentationController {
                    popover.sourceView = presenter.view
                    popover.sourceRect = CGRect(x: presenter.view.bounds.midX, y: presenter.view.bounds.midY, width: 0, height: 0)
                    popover.permittedArrowDirections = []
                }
                presenter.present(controller, animated: true)
                AppLog.ui.notice("Episode share sheet presented")
            } catch {
                AppLog.ui.notice("Episode share lookup failed")
                report(error)
            }
        }
    }
}
