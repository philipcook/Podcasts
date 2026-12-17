import SwiftUI
import UIKit
import WebKit

struct AnalysisStatus: View {
    @Environment(AppStore.self) private var store
    let episode: Episode
    /// Hides the idle "Not generated" state and the initial "Generate Chapters" action.
    var compact = false
    var episodePage = false
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if episode.pendingGeneration { ProgressView(episode.analysisState) }
            else if !(compact && episode.analysisState == "Not generated") &&
                        !(episodePage && episode.analysisState == "Chapters ready") {
                Text(episode.analysisState).font(.subheadline).foregroundStyle(.secondary)
            }
            if let error = episode.analysisError { Text(error).font(.caption).foregroundStyle(.red) }
            if !episode.pendingGeneration {
                let retryDeclined = episode.analysisState == "Partially classified" || episode.analysisState == "No sections classified"
                if retryDeclined || (episodePage && episode.chapters.isEmpty) ||
                    (!episodePage && (!episode.chapters.isEmpty || !compact)) {
                    let title = retryDeclined ? "Retry Unclassified Sections" : (episode.chapters.isEmpty ? "Generate Chapters" : "Regenerate Chapters")
                    Button(title, systemImage: "sparkles") {
                        store.generate(episode)
                    }
                }
            }
            if episode.downloadState == "Waiting for connection" { Text("Download waiting for a connection").font(.caption) }
            if episode.downloadState == "Downloading" || episode.downloadState == "Waiting for connection" {
                Button("Cancel Download", role: .destructive) { store.cancelDownload(episode) }
            }
        }
    }
}

struct ChapterPlaybackState {
    private let position: Double?
    private let currentID: Chapter.ID?

    init(chapters: [ChapterGroup], position: Double?) {
        let position = position.flatMap { $0.isFinite ? $0 : nil }
        self.position = position
        self.currentID = position.flatMap { ChapterGroup.current(in: chapters, at: $0)?.id }
    }

    func isPast(_ chapter: ChapterGroup) -> Bool {
        position.map { chapter.end <= $0 } ?? false
    }

    func isCurrent(_ chapter: ChapterGroup) -> Bool {
        currentID == chapter.id
    }

    func remainingTime(for chapter: ChapterGroup) -> Double {
        guard chapter.start.isFinite, chapter.end.isFinite, chapter.end >= chapter.start else { return 0 }
        guard isCurrent(chapter), let position else { return chapter.end - chapter.start }
        return max(0, chapter.end - position)
    }

    func progress(for chapter: ChapterGroup) -> Double {
        guard let position, chapter.start.isFinite, chapter.end.isFinite,
              chapter.end > chapter.start else { return 0 }
        return min(max((position - chapter.start) / (chapter.end - chapter.start), 0), 1)
    }
}

struct ChapterPlaybackRows: View {
    @Environment(AppStore.self) private var store
    let episode: Episode
    let chapters: [ChapterGroup]
    var replayOnTitleTap = false
    var usesArtworkBackground = false
    var embeddedInPlayer = false

    var body: some View {
        let position = store.current?.id == episode.id && store.playback.canUseTimeline(for: episode)
            ? store.playback.position : nil
        let state = ChapterPlaybackState(chapters: chapters, position: position)
        ForEach(chapters) { chapter in
            ChapterSelectionRow(episode: episode, chapter: chapter, replayOnTitleTap: replayOnTitleTap,
                                playbackState: state, usesArtworkBackground: usesArtworkBackground,
                                embeddedInPlayer: embeddedInPlayer)
        }
    }
}

struct ChapterSelectionRow: View {
    @Environment(AppStore.self) private var store
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    let episode: Episode
    let chapter: ChapterGroup
    var replayOnTitleTap = false
    var playbackState: ChapterPlaybackState?
    var usesArtworkBackground = false
    var embeddedInPlayer = false

    var body: some View {
        let canReplay = replayOnTitleTap && store.playback.canUseTimeline(for: episode)
        let isPastPlayhead = replayOnTitleTap && (playbackState?.isPast(chapter) ?? false)
        let isCurrentChapter = replayOnTitleTap && (playbackState?.isCurrent(chapter) ?? false)
        let progress = playbackState?.progress(for: chapter) ?? 0
        let dimmedOpacity = colorSchemeContrast == .increased ? 0.85 : 0.65

        HStack(spacing: 0) {
            if replayOnTitleTap {
                inclusionButton { selectionIcon }
                    .accessibilityLabel("Include \(chapter.displayTitle)")
                Button { store.playback.seek(to: chapter, in: episode) } label: {
                    chapterLabel
                }
                .buttonStyle(.plain)
                .disabled(!canReplay)
                .accessibilityValue(isCurrentChapter ? "Current chapter" : (isPastPlayhead ? "Before the playhead" : ""))
                .accessibilityHint("Plays this chapter once without changing your selection.")
            } else {
                inclusionButton {
                    HStack(spacing: 0) {
                        selectionIcon
                            .accessibilityHidden(true)
                        chapterLabel
                    }
                    .contentShape(Capsule())
                }
            }
        }
        .font(.subheadline)
        .background {
            if !embeddedInPlayer && progress > 0 {
                GeometryReader { geometry in
                    Rectangle()
                        .fill(store.backgroundAccentColor)
                        .frame(width: geometry.size.width * progress)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .clipShape(Capsule())
                .accessibilityHidden(true)
                .allowsHitTesting(false)
            }
        }
        .background {
            if !embeddedInPlayer {
                if usesArtworkBackground {
                    Capsule().fill(.black.opacity(0.55))
                } else {
                    Capsule().fill(.quaternary)
                }
            }
        }
        .overlay(alignment: .bottom) {
            if isCurrentChapter {
                if embeddedInPlayer {
                    ProgressView(value: progress)
                        .progressViewStyle(.linear)
                        .accessibilityHidden(true)
                        .allowsHitTesting(false)
                } else {
                    Capsule().strokeBorder(store.accentColor, lineWidth: 1)
                        .allowsHitTesting(false)
                }
            }
        }
        .opacity(isPastPlayhead ? dimmedOpacity : 1)
    }

    private var selectionIcon: some View {
        let includedColor = embeddedInPlayer && usesArtworkBackground ? Color.white : Color.accentColor
        return Image(systemName: chapter.isIncluded ? "checkmark.circle.fill" : "circle")
            .foregroundStyle(chapter.isIncluded ? includedColor : Color.secondary)
            .padding(.leading, embeddedInPlayer ? 0 : 12)
            .padding(.trailing, 10)
            .frame(minWidth: 44, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
    }

    private var chapterLabel: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text(chapter.displayTitle)
                if chapter.containsUnclassifiedSpeech {
                    Text("Includes unclassified speech")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 4)
            Text(TimeText.clock(playbackState?.remainingTime(for: chapter) ?? (chapter.end - chapter.start)))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .padding(.trailing, embeddedInPlayer ? 0 : 12)
        .frame(maxWidth: .infinity, minHeight: 44)
        .contentShape(Rectangle())
    }

    private func inclusionButton<Label: View>(@ViewBuilder label: () -> Label) -> some View {
        Button {
            store.setChapterIncluded(!chapter.isIncluded, group: chapter, in: episode)
        } label: { label() }
        .buttonStyle(.plain)
        .disabled(chapter.kind == .content &&
                  (episode.analysisMediaID == nil || episode.savedTranscriptMediaID != episode.analysisMediaID ||
                   episode.savedTranscript.isEmpty))
        .accessibilityValue(chapter.isIncluded ? "Included" : "Excluded")
        .accessibilityHint("Double-tap to change whether this chapter plays.")
    }
}
