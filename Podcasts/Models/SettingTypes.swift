import Foundation
import FoundationModels
import OSLog
import SwiftData

enum HeadphoneControls: String, CaseIterable, Identifiable {
    case skipBackAndForward = "Skip Back & Forward"
    case previousAndNextChapter = "Previous & Next Chapter"

    static let settingKey = "playback.headphoneControls"
    static func current(in defaults: UserDefaults) -> Self {
        defaults.string(forKey: settingKey).flatMap(Self.init(rawValue:)) ?? .previousAndNextChapter
    }

    var id: String { rawValue }
}

enum PodcastBackgroundStyle: String, CaseIterable, Identifiable {
    case none, artwork, gradient, colourWash

    var id: String { rawValue }
}

enum PodcastBackgroundSurface: String, CaseIterable, Identifiable {
    case nowPlaying, episode, podcast, miniPlayer

    var id: String { rawValue }
}

enum EpisodeArtworkStyle: String, CaseIterable, Identifiable {
    case podcast, episode, none

    var id: String { rawValue }

    static func options(for surface: EpisodeArtworkSurface) -> [Self] {
        surface == .nowPlaying || surface == .miniPlayer ? [.podcast, .episode] : allCases
    }
}

enum EpisodeArtworkSurface: String, CaseIterable, Identifiable {
    case nowPlaying, miniPlayer, queue, inbox, someday, library

    var id: String { rawValue }
}

enum EpisodeArtworkSetting {
    static func key(for surface: EpisodeArtworkSurface) -> String {
        "appearance.episodeArtwork.\(surface.rawValue)"
    }
}

enum PodcastArtworkBackgroundSetting {
    private static let legacyStyleKey = "appearance.backgroundStyle"
    private static let legacySurfacesKey = "appearance.backgroundSurfaces"
    private static let legacyArtworkKey = "appearance.podcastArtworkBackground"
    private static let legacyDefaultSurfaces: Set<PodcastBackgroundSurface> = [.nowPlaying, .episode, .podcast]

    static func key(for surface: PodcastBackgroundSurface) -> String {
        "appearance.backgroundStyle.\(surface.rawValue)"
    }

    private static func surfaces(from rawValue: String) -> Set<PodcastBackgroundSurface> {
        Set(rawValue.split(separator: ",").compactMap { PodcastBackgroundSurface(rawValue: String($0)) })
    }

    static func migrateLegacyValue(in defaults: UserDefaults) {
        if defaults.object(forKey: legacyStyleKey) == nil,
           let wasEnabled = defaults.object(forKey: legacyArtworkKey) as? Bool {
            defaults.set((wasEnabled ? PodcastBackgroundStyle.artwork : .none).rawValue, forKey: legacyStyleKey)
        }
        if let legacyValue = defaults.string(forKey: legacyStyleKey),
           let legacyStyle = legacyValue == "accent"
               ? PodcastBackgroundStyle.colourWash : PodcastBackgroundStyle(rawValue: legacyValue) {
            let selectedSurfaces = defaults.string(forKey: legacySurfacesKey)
                .map(surfaces(from:)) ?? legacyDefaultSurfaces
            for surface in PodcastBackgroundSurface.allCases where defaults.object(forKey: key(for: surface)) == nil {
                let style = selectedSurfaces.contains(surface) ? legacyStyle : .none
                defaults.set(style.rawValue, forKey: key(for: surface))
                if legacyValue == "accent", style == .colourWash {
                    AppLog.ui.notice("Migrated background \(surface.rawValue, privacy: .public) from accent to colour wash")
                }
            }
            defaults.removeObject(forKey: legacyStyleKey)
            defaults.removeObject(forKey: legacySurfacesKey)
            defaults.removeObject(forKey: legacyArtworkKey)
        }
        for surface in PodcastBackgroundSurface.allCases where defaults.string(forKey: key(for: surface)) == "accent" {
            defaults.set(PodcastBackgroundStyle.colourWash.rawValue, forKey: key(for: surface))
            AppLog.ui.notice("Migrated background \(surface.rawValue, privacy: .public) from accent to colour wash")
        }
    }
}

enum PlaybackSkipInterval: Int, CaseIterable {
    case ten = 10, fifteen = 15, thirty = 30, fortyFive = 45, sixty = 60
}

enum Inactivity: Int, CaseIterable, Identifiable {
    case never = 0, oneDay = 1, twoDays = 2, oneWeek = 7
    var id: Int { rawValue }
    var label: String {
        switch self {
        case .never: "Never"
        case .oneDay: "After 1 Day"
        case .twoDays: "After 2 Days"
        case .oneWeek: "After 1 Week"
        }
    }
}

enum TitleMatch: String, Codable, CaseIterable, Identifiable, Sendable {
    case beginsWith, endsWith, contains, exact

    var id: String { rawValue }
    var label: String {
        switch self {
        case .beginsWith: String(localized: "Begins With")
        case .endsWith: String(localized: "Ends With")
        case .contains: String(localized: "Contains")
        case .exact: String(localized: "Is Exactly")
        }
    }
}

struct AutoArchiveFilter: Codable, Equatable, Hashable, Identifiable, Sendable {
    var id = UUID()
    var match: TitleMatch
    var text: String
}
