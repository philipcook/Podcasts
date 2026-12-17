import OSLog
import SwiftUI

enum PlayerAction: Identifiable, Equatable {
    case share, speed, silence, timer
    case episode(EpisodeAction)

    static let visibleCount = 4

    var id: String {
        switch self {
        case .share: "share"
        case .speed: "speed"
        case .silence: "silence"
        case .timer: "timer"
        case .episode(.markPlayed), .episode(.markUnplayed): "played"
        case .episode(let action): action.id
        }
    }

    var label: Label<Text, Image> {
        switch self {
        case .share: Label("Share Episode", systemImage: "square.and.arrow.up")
        case .speed: Label("Playback Speed", systemImage: "speedometer")
        case .silence: Label("Trim Silence", systemImage: "waveform.path")
        case .timer: Label("Sleep Timer", systemImage: "moon.zzz")
        case .episode(let action): Label(action.title, systemImage: action.systemImage)
        }
    }

    static func ordered(_ savedOrder: String, played: Bool) -> [Self] {
        var remaining: [Self] = [
            .share, .episode(.moveToInbox), .episode(.archive), .episode(played ? .markUnplayed : .markPlayed),
            .speed, .silence, .timer, .episode(.goToPodcast), .episode(.moveToSomeday), .episode(.generateChapters)
        ]
        // Ignore stale or duplicate IDs and append any newly introduced actions.
        let saved = savedOrder.split(separator: ",").compactMap { id -> Self? in
            guard let index = remaining.firstIndex(where: { $0.id == id }) else { return nil }
            return remaining.remove(at: index)
        }
        return saved + remaining
    }
}

struct PlayerToolbar: View {
    @Environment(AppStore.self) private var store
    @AppStorage("player.toolbarOrder") private var savedOrder = ""
    @AppStorage("playback.speed") private var speed = 1.0
    @State private var customizing = false
    let episode: Episode
    let onGoToPodcast: (Podcast) -> Void

    var body: some View {
        let actions = PlayerAction.ordered(savedOrder, played: episode.played)
        let hasPodcast = store.podcast(for: episode) != nil
        HStack(spacing: 0) {
            ForEach(actions.prefix(PlayerAction.visibleCount)) { action in
                control(for: action, pinned: true, hasPodcast: hasPodcast)
            }
            Menu {
                ForEach(actions.dropFirst(PlayerAction.visibleCount)) { action in
                    control(for: action, pinned: false, hasPodcast: hasPodcast)
                }
                Divider()
                Button("Customize Toolbar", systemImage: "slider.horizontal.3") {
                    customizing = true
                }
            } label: {
                icon(Label("Episode actions", systemImage: "ellipsis"))
            }
            .menuOrder(.fixed)
        }
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .padding(.horizontal, 6)
        .glassEffect(.regular, in: Capsule())
        .padding(.horizontal, 20)
        .padding(.vertical, 6)
        .onChange(of: speed) { store.playback.refreshSpeed() }
        .sheet(isPresented: $customizing) {
            PlayerToolbarEditor(played: episode.played, savedOrder: $savedOrder)
        }
    }

    private func icon(_ label: Label<Text, Image>) -> some View {
        label.labelStyle(.iconOnly)
            .font(.title2)
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .symbolRenderingMode(.monochrome)
            .foregroundStyle(.primary)
            .frame(maxWidth: .infinity, minHeight: 52)
            .contentShape(Rectangle())
    }

    @ViewBuilder private func control(for action: PlayerAction, pinned: Bool, hasPodcast: Bool) -> some View {
        let label = Group {
            if pinned { icon(action.label) }
            else { action.label.labelStyle(.titleAndIcon) }
        }
        switch action {
        case .episode(let item):
            Button {
                // Playback may have advanced while the menu was open.
                guard episode.placement == .current else { return }
                item.perform(episode, store: store, inbox: false, onGoToPodcast: onGoToPodcast)
            } label: { label }
            .disabled(!item.isEnabled(for: episode) ||
                      !item.isVisible(for: episode, inbox: false, canGoToPodcast: hasPodcast))
        case .share:
            Button { store.sharePodcast(episode) } label: { label }
                .disabled(store.sharingEpisodeID != nil || !hasPodcast)
        case .speed:
            Menu {
                Picker(selection: $speed) {
                    ForEach(PlaybackController.speeds, id: \.self) { Text("\($0.formatted())×").tag($0) }
                } label: {
                    Label("Default Playback Speed", systemImage: "speedometer")
                }
                .pickerStyle(.inline)
            } label: { label }
        case .silence:
            Menu {
                SilencePicker(podcastID: episode.podcastID)
                    .id(episode.podcastID)
                    .pickerStyle(.inline)
                if episode.localFilename == nil {
                    Text("Requires a downloaded episode")
                } else if store.playback.preparingSilence {
                    Text("Preparing audio…")
                } else if store.playback.silenceUnavailable {
                    Text("Trimming unavailable for this download")
                }
            } label: { label }
        case .timer:
            Menu {
                Button("Off") { store.playback.setTimer(minutes: nil) }
                Button("End of Episode") { store.playback.setTimer(minutes: nil, episode: episode.id) }
                ForEach([10, 15, 30, 45, 60], id: \.self) { minutes in
                    Button("\(minutes) minutes") { store.playback.setTimer(minutes: minutes) }
                }
            } label: { label }
            .accessibilityValue(store.playback.timerLabel)
        }
    }
}

private struct PlayerToolbarEditor: View {
    @Environment(\.dismiss) private var dismiss
    let played: Bool
    @Binding var savedOrder: String

    var body: some View {
        let actions = PlayerAction.ordered(savedOrder, played: played)
        NavigationStack {
            List {
                Section {
                    ForEach(Array(actions.enumerated()), id: \.element.id) { index, action in
                        HStack {
                            action.label
                            Spacer()
                            if index < PlayerAction.visibleCount {
                                Image(systemName: "\(index + 1).circle.fill")
                                    .accessibilityLabel("Toolbar position \(index + 1)")
                            } else {
                                Image(systemName: "ellipsis")
                                    .foregroundStyle(.secondary)
                                    .accessibilityLabel("More actions")
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }
                    .onMove { source, destination in
                        var reordered = actions
                        reordered.move(fromOffsets: source, toOffset: destination)
                        savedOrder = reordered.map(\.id).joined(separator: ",")
                        AppLog.ui.notice("Reordered Now Playing toolbar")
                    }
                } header: {
                    Text("Drag actions to reorder them. The first four appear on the toolbar. The rest appear in the More menu.")
                        .textCase(nil)
                }
                Button("Reset to Default") {
                    savedOrder = ""
                    AppLog.ui.notice("Reset Now Playing toolbar")
                }
                .disabled(savedOrder.isEmpty)
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle("Customize Toolbar")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
