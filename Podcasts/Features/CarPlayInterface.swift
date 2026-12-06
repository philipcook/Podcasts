import CarPlay
import Observation
import OSLog
import UIKit

struct CarPlayEpisodeLists: Equatable {
    struct Row: Equatable {
        let id: UUID
        let title: String
        let show: String
        let playing: Bool
    }

    struct Section: Equatable {
        let title: String?
        let rows: [Row]
    }

    let queue: [Section]
    let inbox: [Section]
    let someday: [Section]
    let upNext: [Section]

    @MainActor init(store: AppStore, playing: Bool, itemLimit: Int, sectionLimit: Int) {
        func row(for episode: Episode, playing: Bool = false) -> Row {
            Row(id: episode.id, title: episode.title, show: store.podcast(for: episode)?.title ?? Branding.name,
                playing: playing)
        }
        func section(for episodes: [Episode], title: String? = nil, limit: Int) -> [Section] {
            let rows = episodes.prefix(limit).map { row(for: $0) }
            return rows.isEmpty ? [] : [Section(title: title, rows: rows)]
        }

        guard itemLimit > 0, sectionLimit > 0 else {
            (queue, inbox, someday, upNext) = ([], [], [], [])
            return
        }
        let queued = store.queue
        let current = store.current.map { [Section(title: "Now Playing", rows: [row(for: $0, playing: playing)])] } ?? []
        let remainingItems = itemLimit - current.count
        queue = current + (sectionLimit > current.count ? section(for: queued, title: "Up Next", limit: remainingItems) : [])
        inbox = section(for: store.inbox, limit: itemLimit)
        someday = section(for: store.someday, limit: itemLimit)
        upNext = section(for: queued, limit: itemLimit)
    }
}

@MainActor final class CarPlayInterface: NSObject, CPNowPlayingTemplateObserver {
    private struct Selection {
        let id = UUID()
        let episodeID: UUID
        let ownsPlaybackStart: Bool
        let complete: () -> Void
    }

    private enum Result: String {
        case ready, failed, cancelled, timedOut
    }

    private let store: AppStore
    private(set) var controller: CPInterfaceController?
    private let nowPlaying: CPNowPlayingTemplate
    private let queue: CPListTemplate
    private let inbox: CPListTemplate
    private let someday: CPListTemplate
    private let upNext: CPListTemplate
    private var rendered: CarPlayEpisodeLists?
    private var selection: Selection?
    private var selectionTimeout: Task<Void, Never>?

    init(store: AppStore, controller: CPInterfaceController) {
        self.store = store
        self.controller = controller
        nowPlaying = .shared
        queue = Self.list(title: "Queue", icon: "list.bullet", empty: "Queue is Empty")
        inbox = Self.list(title: "Inbox", icon: "tray", empty: "Inbox is Empty")
        someday = Self.list(title: "Someday", icon: "tray.2", empty: "No Saved Episodes")
        upNext = Self.list(title: "Up Next", empty: "No Upcoming Episodes")
        super.init()
        nowPlaying.isAlbumArtistButtonEnabled = false
        nowPlaying.upNextTitle = "Up Next"
        nowPlaying.add(self)
        refresh()
        let root = CPTabBarTemplate(templates: [queue, inbox, someday])
        controller.setRootTemplate(root, animated: false, completion: Self.logTemplateResult)
    }

    func disconnect() {
        controller = nil
        cancelStart()
        finish(.cancelled)
        nowPlaying.remove(self)
        nowPlaying.isUpNextButtonEnabled = false
    }

    nonisolated func nowPlayingTemplateUpNextButtonTapped(_ template: CPNowPlayingTemplate) {
        Task { @MainActor [weak self] in self?.showUpNext() }
    }

    private func showUpNext() {
        guard let controller, controller.topTemplate !== upNext, nowPlaying.isUpNextButtonEnabled else { return }
        controller.pushTemplate(upNext, animated: true, completion: Self.logTemplateResult)
    }

    private static func list(title: String, icon: String? = nil, empty: String) -> CPListTemplate {
        let template = CPListTemplate(title: title, sections: [])
        template.emptyViewTitleVariants = [empty]
        if let icon {
            template.tabTitle = title
            template.tabImage = UIImage(systemName: icon)
        }
        return template
    }

    private func refresh() {
        guard controller != nil else { return }
        let lists = withObservationTracking {
            _ = store.playback.isStarting
            _ = store.playback.startFailed
            return CarPlayEpisodeLists(store: store, playing: store.playback.hasStartedPlayback,
                                       itemLimit: CPListTemplate.maximumItemCount, sectionLimit: CPListTemplate.maximumSectionCount)
        } onChange: { [weak self] in
            Task { @MainActor in self?.refresh() }
        }
        resolveSelection()
        // Keep the selected row in place while CarPlay displays its loading spinner.
        guard selection == nil else { return }
        update(queue, before: rendered?.queue, after: lists.queue)
        update(inbox, before: rendered?.inbox, after: lists.inbox)
        update(someday, before: rendered?.someday, after: lists.someday)
        update(upNext, before: rendered?.upNext, after: lists.upNext)
        nowPlaying.isUpNextButtonEnabled = !lists.upNext.isEmpty
        rendered = lists
    }

    private func update(_ template: CPListTemplate, before: [CarPlayEpisodeLists.Section]?, after: [CarPlayEpisodeLists.Section]) {
        guard before != after else { return }
        template.updateSections(after.map { section in
            let items = section.rows.map { row in
                let item = CPListItem(text: row.title, detailText: row.show)
                item.isPlaying = row.playing
                item.handler = { [weak self] _, complete in
                    guard let self else { complete(); return }
                    self.select(row.id, complete: complete)
                }
                return item
            }
            return CPListSection(items: items, header: section.title, sectionIndexTitle: nil)
        })
    }

    private func select(_ episodeID: UUID, complete: @escaping () -> Void) {
        guard controller != nil else { complete(); return }
        guard let episode = store.episode(withID: episodeID), !episode.played else {
            complete()
            AppLog.ui.notice("CarPlay selection unavailable")
            showPlaybackError("Episode No Longer Available")
            return
        }
        let ownsPlaybackStart = selection?.episodeID == episodeID ? selection?.ownsPlaybackStart == true :
            store.current?.id != episodeID || !store.playback.isStarting
        finish(.cancelled)
        let request = Selection(episodeID: episodeID, ownsPlaybackStart: ownsPlaybackStart, complete: complete)
        selection = request
        AppLog.ui.notice("CarPlay playback requested")
        selectionTimeout = Task { [weak self, id = request.id] in
            do { try await Task.sleep(for: .seconds(8)) }
            catch { return }
            guard let self, self.selection?.id == id else { return }
            self.cancelStart()
            self.finish(.timedOut)
        }
        store.play(episode)
        resolveSelection()
    }

    private func resolveSelection() {
        guard let selection else { return }
        if store.current?.id != selection.episodeID {
            finish(.cancelled)
        } else if store.playback.startFailed {
            finish(.failed)
        } else if store.playback.hasStartedPlayback {
            finish(.ready)
        } else if !store.playback.isStarting {
            finish(.cancelled)
        }
    }

    private func cancelStart() {
        guard let selection, selection.ownsPlaybackStart, store.current?.id == selection.episodeID,
              store.playback.isStarting else { return }
        store.playback.pause()
    }

    private func finish(_ result: Result) {
        guard let request = selection else { return }
        selection = nil
        selectionTimeout?.cancel()
        selectionTimeout = nil
        request.complete()
        AppLog.ui.notice("CarPlay playback selection \(result.rawValue, privacy: .public)")
        switch result {
        case .ready: showNowPlaying()
        case .failed: showPlaybackError("Couldn't Play Episode")
        case .timedOut: showPlaybackError("Audio Took Too Long to Load")
        case .cancelled: break
        }
    }

    private func showNowPlaying() {
        guard let controller, controller.topTemplate !== nowPlaying else { return }
        if controller.topTemplate === upNext {
            controller.popTemplate(animated: true, completion: Self.logTemplateResult)
        } else {
            controller.pushTemplate(nowPlaying, animated: true, completion: Self.logTemplateResult)
        }
    }

    private func showPlaybackError(_ title: String) {
        guard let controller else { return }
        let dismiss = CPAlertAction(title: "OK", style: .cancel) { _ in }
        let alert = CPAlertTemplate(titleVariants: [title], actions: [dismiss])
        controller.presentTemplate(alert, animated: true, completion: Self.logTemplateResult)
    }

    static func logTemplateResult(_ success: Bool, _ error: Error?) {
        if !success {
            AppLog.ui.error("CarPlay template operation failed: \((error as NSError?)?.code ?? 0, privacy: .public)")
        }
    }
}
