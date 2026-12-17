import SwiftUI

extension EpisodeRow {
    @ViewBuilder
    func selectable(_ selecting: Bool, section: EpisodeSwipeSection,
                    onGoToPodcast: ((Podcast) -> Void)? = nil, open: @escaping () -> Void) -> some View {
        if selecting {
            self.tag(episode.id)
        } else {
            let inbox = episode.placement == .inbox
            Button(action: open) { self }
                .buttonStyle(.plain)
                .contextMenu { EpisodeActions(episode: episode, inbox: inbox, onGoToPodcast: onGoToPodcast) }
                .modifier(EpisodeSwipeActions(episode: episode, section: section, inbox: inbox,
                                              onGoToPodcast: onGoToPodcast))
        }
    }
}

struct SelectableEpisodeList<Content: View, Options: View, Trailing: View>: View {
    @Environment(AppStore.self) private var store
    @Binding var selecting: Bool
    let rows: [Episode]
    let menuBackground: PodcastBackgroundStyle
    @ViewBuilder let content: () -> Content
    @ViewBuilder let options: () -> Options
    @ViewBuilder let trailing: () -> Trailing
    @State private var selection: Set<UUID> = []
    @State private var pending: Confirmation?

    init(selecting: Binding<Bool>, rows: [Episode], menuBackground: PodcastBackgroundStyle = .none,
         @ViewBuilder content: @escaping () -> Content,
         @ViewBuilder options: @escaping () -> Options,
         @ViewBuilder trailing: @escaping () -> Trailing = { EmptyView() }) {
        _selecting = selecting
        self.rows = rows
        self.menuBackground = menuBackground
        self.content = content
        self.options = options
        self.trailing = trailing
    }

    private struct Confirmation {
        let title: LocalizedStringKey
        let message: LocalizedStringKey
        let perform: () -> Void
    }

    var body: some View {
        List(selection: selecting ? $selection : nil) { content() }
            .listStyle(.insetGrouped)
            .listRowSpacing(8)
            .environment(\.editMode, .constant(selecting ? .active : .inactive))
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if selecting {
                        actions.artworkMenuAppearance(menuBackground)
                            .tint(store.accentColor)
                        Button("Cancel Selection", systemImage: "xmark") { finish() }
                            .labelStyle(.iconOnly)
                            .foregroundStyle(store.accentColor)
                            .tint(store.accentColor)
                    } else {
                        Menu {
                            options()
                            Menu("Select", systemImage: "checklist") {
                                Button("Select Episodes", systemImage: "checkmark.circle") {
                                    selecting = true
                                }
                                Button("Select All", systemImage: "checkmark.circle.fill") {
                                    selection = Set(rows.map(\.id))
                                    selecting = true
                                }
                            }
                            .disabled(rows.isEmpty)
                        } label: {
                            Label("Episode options", systemImage: "ellipsis.circle")
                                .labelStyle(.iconOnly)
                                .foregroundStyle(store.accentColor)
                        }
                        .tint(store.accentColor)
                        .artworkMenuAppearance(menuBackground)
                        trailing()
                            .foregroundStyle(store.accentColor)
                            .tint(store.accentColor)
                    }
                }
            }
            .onChange(of: selecting ? rows.map(\.id) : []) { _, ids in
                guard selecting else { return }
                selection.formIntersection(ids)
                if ids.isEmpty { finish() }
            }
            .confirmationDialog("Apply to selected episodes?", isPresented: Binding(
                get: { pending != nil }, set: { if !$0 { pending = nil } }
            ), titleVisibility: .visible, presenting: pending) { request in
                Button(request.title, role: .destructive, action: request.perform)
            } message: { request in
                Text(request.message)
            }
    }

    private func finish() {
        selecting = false
        selection.removeAll()
        pending = nil
    }

    private var actions: some View {
        let selected = rows.filter { selection.contains($0.id) }
        return Menu {
            if selected.count < rows.count {
                Button("Select All") { selection = Set(rows.map(\.id)) }
            }
            if !selected.isEmpty {
                Button("Deselect All") { selection.removeAll() }
                Divider()
                ForEach(BulkEpisodeAction.allCases, id: \.self) { action in
                    actionButton(action, selected: selected)
                }
            }
        } label: {
            Label("Actions (\(selected.count))", systemImage: "ellipsis.circle")
                .labelStyle(.iconOnly)
                .foregroundStyle(store.accentColor)
        }
    }

    @ViewBuilder
    private func actionButton(_ action: BulkEpisodeAction, selected: [Episode]) -> some View {
        let targets = selected.filter { action.includes($0) }
        if !targets.isEmpty {
            let title = action.title(targets.count)
            Button(role: action.warning == nil ? nil : .destructive) {
                let targetIDs = targets.map(\.id)
                let perform = {
                    // A download may finish while the menu or confirmation is open.
                    let live = targetIDs.compactMap { id -> Episode? in
                        guard selection.contains(id), let episode = store.episode(withID: id),
                              action.includes(episode) else { return nil }
                        return episode
                    }
                    if !live.isEmpty { store.apply(action, to: live) }
                    finish()
                }
                if let warning = action.warning {
                    pending = Confirmation(title: title, message: warning, perform: perform)
                } else {
                    perform()
                }
            } label: {
                Label(title, systemImage: action.icon)
            }
        }
    }
}

enum BulkEpisodeAction: CaseIterable {
    case playNext, playLast, inbox, someday, unarchive, markUnplayed
    case download, retry, generate, cancel, remove, markPlayed, archive

    @MainActor func includes(_ episode: Episode) -> Bool {
        switch self {
        case .playNext, .playLast: EpisodeAction.playNext.isEnabled(for: episode)
        case .inbox: episode.placement != .inbox && episode.placement != .history
        case .someday: episode.placement != .someday
        case .unarchive: episode.placement == .history
        case .markUnplayed: episode.played
        case .download: EpisodeAction.download.isEnabled(for: episode) && episode.downloadState != "Download failed"
        case .retry: episode.localFilename == nil && episode.downloadState == "Download failed"
        case .generate: EpisodeAction.generateChapters.isEnabled(for: episode)
        case .cancel: episode.localFilename == nil && episode.downloadState == "Downloading"
        case .remove: episode.localFilename != nil
        case .markPlayed: !episode.played
        case .archive: episode.placement != .history
        }
    }

    var warning: LocalizedStringKey? {
        switch self {
        case .markPlayed, .archive:
            "Affected episodes will be archived and their downloads removed. Playback will stop if the playing episode is affected."
        case .remove:
            "This removes the audio from this iPhone and keeps your listening history. Playback will stop if the playing episode is affected."
        default: nil
        }
    }

    func title(_ count: Int) -> LocalizedStringKey {
        switch self {
        case .playNext: "Play Next (\(count))"
        case .playLast: "Play Last (\(count))"
        case .inbox: "Move to Inbox (\(count))"
        case .someday: "Move to Someday (\(count))"
        case .unarchive: "Unarchive (\(count))"
        case .markUnplayed: "Mark Unplayed (\(count))"
        case .download: "Download (\(count))"
        case .retry: "Retry (\(count))"
        case .generate: "Generate Chapters (\(count))"
        case .cancel: "Cancel Downloads (\(count))"
        case .remove: "Remove Downloads (\(count))"
        case .markPlayed: "Mark Played (\(count))"
        case .archive: "Archive (\(count))"
        }
    }

    var icon: String {
        switch self {
        case .playNext: EpisodeAction.playNext.systemImage
        case .playLast: EpisodeAction.playLast.systemImage
        case .inbox: EpisodeAction.moveToInbox.systemImage
        case .someday: EpisodeAction.moveToSomeday.systemImage
        case .unarchive: "arrow.uturn.backward"
        case .markUnplayed: EpisodeAction.markUnplayed.systemImage
        case .download: EpisodeAction.download.systemImage
        case .retry: "arrow.clockwise"
        case .generate: EpisodeAction.generateChapters.systemImage
        case .cancel: "xmark.circle"
        case .remove: "trash"
        case .markPlayed: EpisodeAction.markPlayed.systemImage
        case .archive: EpisodeAction.archive.systemImage
        }
    }
}

extension AppStore {
    func apply(_ action: BulkEpisodeAction, to rows: [Episode]) {
        AppLog.ui.notice("Bulk episode action \(String(describing: action), privacy: .public), count \(rows.count)")
        if action == .generate {
            for episode in rows { generate(episode) }
            return
        }
        performInteraction {
            switch action {
            case .playNext, .playLast: enqueue(rows, first: action == .playNext)
            case .inbox, .unarchive: moveToInbox(rows)
            case .someday: moveToSomeday(rows)
            case .markUnplayed:
                let archived = rows.filter { $0.placement == .history }
                for episode in rows where episode.placement != .history { markUnplayed(episode) }
                if !archived.isEmpty { moveToInbox(archived) }
            case .download, .retry:
                for episode in rows { download(episode) }
            case .cancel: cancelDownloads(rows)
            case .remove: removeDownloadedAudio(rows)
            case .markPlayed, .archive:
                for episode in rows { archiveWithoutSaving(episode, played: action == .markPlayed) }
                persist()
                refreshAccentColor()
            case .generate: break
            }
        }
    }
}
