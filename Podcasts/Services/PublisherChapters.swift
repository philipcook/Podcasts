import AVFoundation
import Foundation

enum PublisherChapters {
    struct Marker: Decodable {
        let startTime: Double
        let title: String?
    }
    private struct Document: Decodable { let chapters: [Marker] }

    static func read(audio: URL, feedURL: URL?, duration: Double) async -> [Chapter] {
        let asset = AVURLAsset(url: audio)
        var markers: [Marker] = []
        if let groups = try? await asset.loadChapterMetadataGroups(bestMatchingPreferredLanguages: Locale.preferredLanguages) {
            for group in groups {
                let titleItem = group.items.first { $0.commonKey == .commonKeyTitle }
                let title = try? await titleItem?.load(.stringValue)
                markers.append(Marker(startTime: group.timeRange.start.seconds, title: title))
            }
        }
        if markers.isEmpty, let feedURL,
           let (data, _) = try? await FeedService.fetchData(feedURL, maximumBytes: 2_000_000, accept: "application/json"),
           let document = try? JSONDecoder().decode(Document.self, from: data) { markers = document.chapters }
        var seen = Set<Double>()
        let valid = markers.filter { $0.startTime.isFinite && $0.startTime >= 0 && $0.startTime < duration && seen.insert($0.startTime).inserted }
            .sorted { $0.startTime < $1.startTime }
        return valid.enumerated().map { index, marker in
            Chapter(id: "publisher-\(index)", title: marker.title ?? "Chapter \(index + 1)", start: marker.startTime,
                    end: index + 1 < valid.count ? valid[index + 1].startTime : duration,
                    isAdvertisement: false, marker: .content, imported: true)
        }
    }
}

extension AppStore {
    func loadPublisherChapters(for episode: Episode) {
        guard let audio = audioURL(episode), let media = episode.localFilename, let duration = episode.duration,
              episode.analysisMediaID != media || episode.chapters.isEmpty else { return }
        let raw = defaults.string(forKey: "publisher.url.\(episode.id)")
        let feedURL = raw.flatMap { try? FeedService.canonicalURL($0) }
        Task {
            let chapters = await PublisherChapters.read(audio: audio, feedURL: feedURL, duration: duration)
            guard !chapters.isEmpty, episode.localFilename == media, episode.modelContext != nil,
                  episode.analysisMediaID != media || episode.chapters.isEmpty else { return }
            episode.chapters = chapters
            episode.analysisMediaID = media
            episode.analysisPrompt = "publisher-v1"
            if !episode.pendingGeneration { episode.analysisState = "Chapters ready" }
            persist()
        }
    }
}
