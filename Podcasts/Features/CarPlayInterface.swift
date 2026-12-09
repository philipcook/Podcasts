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
        let artworkURL: String?
        let refreshedArtworkID: ObjectIdentifier?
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
            let podcast = store.podcast(for: episode)
            let artworkURL = podcast?.artworkURL
            let refreshed = artworkURL.flatMap { store.refreshedArtwork[$0] }
            return Row(id: episode.id, title: episode.title, show: podcast?.title ?? Branding.name,
                       playing: playing, artworkURL: artworkURL, refreshedArtworkID: refreshed.map(ObjectIdentifier.init))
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

struct CarPlayChapters: Equatable {
    struct Row: Equatable {
        let id: String
        let title: String
        let start: Double
        let included: Bool
    }

    let episodeID: UUID?
    let canSeek: Bool
    let rows: [Row]

    @MainActor init(store: AppStore, itemLimit: Int) {
        guard let episode = store.current else {
            episodeID = nil
            canSeek = false
            rows = []
            return
        }
        episodeID = episode.id
        canSeek = store.playback.canUseTimeline(for: episode)
        rows = ChapterGroup.groups(for: episode.chapters).prefix(max(0, itemLimit)).map {
            Row(id: $0.id, title: $0.displayTitle, start: $0.start, included: $0.isIncluded)
        }
    }
}

@MainActor final class CarPlayInterface: NSObject, CPNowPlayingTemplateObserver {
    private struct Controls: Equatable {
        let previous: Bool
        let chapters: Bool
        let markPlayed: Bool
        let next: Bool
    }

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
    private let chapters: CPListTemplate
    private var chapterButtons: [CPNowPlayingImageButton] = []
    private var renderedControls: Controls?
    private var renderedChapters: CarPlayChapters?
    private var rendered: CarPlayEpisodeLists?
    private var selection: Selection?
    private var selectionTimeout: Task<Void, Never>?

    init(store: AppStore, controller: CPInterfaceController) {
        self.store = store
        self.controller = controller
        nowPlaying = .shared
        queue = Self.list(title: "Queue", icon: "list.bullet", empty: "Queue is Empty")
        inbox = Self.list(title: "Inbox", icon: "tray", empty: "Inbox is Empty")
        someday = Self.list(title: "Someday", icon: "calendar.badge.clock", empty: "No Saved Episodes")
        upNext = Self.list(title: "Up Next", empty: "No Upcoming Episodes")
        chapters = Self.list(title: String(localized: "Chapters"), empty: String(localized: "No Chapters"))
        super.init()
        nowPlaying.isAlbumArtistButtonEnabled = false
        nowPlaying.upNextTitle = "Up Next"
        nowPlaying.add(self)
        configureButtons()
        refresh()
        observeControls()
        let root = CPTabBarTemplate(templates: [queue, inbox, someday])
        controller.setRootTemplate(root, animated: false, completion: Self.logTemplateResult)
    }

    func disconnect() {
        controller = nil
        cancelStart()
        finish(.cancelled)
        nowPlaying.remove(self)
        nowPlaying.isUpNextButtonEnabled = false
        nowPlaying.updateNowPlayingButtons([])
        chapterButtons = []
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
        let (lists, chapterList) = withObservationTracking {
            _ = store.playback.isStarting
            _ = store.preparingStreamID
            _ = store.playbackMessage
            _ = store.playback.startFailed
            return (CarPlayEpisodeLists(store: store, playing: store.playback.hasStartedPlayback,
                                        itemLimit: CPListTemplate.maximumItemCount, sectionLimit: CPListTemplate.maximumSectionCount),
                    CarPlayChapters(store: store, itemLimit: CPListTemplate.maximumItemCount))
        } onChange: { [weak self] in
            Task { @MainActor in self?.refresh() }
        }
        resolveSelection()
        updateChapters(chapterList)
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
                let item = CPListItem(text: row.title, detailText: row.show, image: artwork(for: row))
                loadArtwork(for: row, into: item)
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

    private func artwork(for row: CarPlayEpisodeLists.Row) -> UIImage? {
        guard let raw = row.artworkURL, let url = URL(string: raw) else { return UIImage(systemName: "mic.fill") }
        let size = artworkPixelSize
        return store.refreshedArtwork[raw] ?? ArtworkCache.shared.cachedImage(for: url, pixelSize: size)
            ?? UIImage(systemName: "mic.fill")
    }

    private var artworkPixelSize: Int {
        let scale = controller?.carTraitCollection.displayScale ?? 2
        return ArtworkCache.pixelSize(for: max(CPListItem.maximumImageSize.width, CPListItem.maximumImageSize.height),
                                      scale: scale)
    }

    private func loadArtwork(for row: CarPlayEpisodeLists.Row, into item: CPListItem) {
        guard let raw = row.artworkURL, let url = URL(string: raw),
              store.refreshedArtwork[raw] == nil else { return }
        let pixelSize = artworkPixelSize
        guard ArtworkCache.shared.cachedImage(for: url, pixelSize: pixelSize) == nil else { return }
        Task { [weak self, weak item] in
            guard let image = await ArtworkCache.shared.image(for: url, pixelSize: pixelSize),
                  let self, self.controller != nil, let item,
                  let episode = self.store.episode(withID: row.id),
                  self.store.podcast(for: episode)?.artworkURL == raw,
                  self.store.refreshedArtwork[raw] == nil else { return }
            item.setImage(image)
        }
    }

    private func configureButtons() {
        func button(_ symbol: String, action: @escaping (CarPlayInterface) -> Void) -> CPNowPlayingImageButton {
            let image = UIImage(systemName: symbol) ?? UIImage()
            return CPNowPlayingImageButton(image: image) { [weak self] _ in
                guard let self, self.controller != nil else { return }
                action(self)
            }
        }
        chapterButtons = [
            button("backward.end.fill") { $0.store.playback.previousChapter() },
            button("list.bullet.rectangle") { $0.showChapters() },
            button("checkmark.circle") { $0.markPlayed() },
            button("forward.end.fill") { $0.store.playback.nextChapter() }
        ]
        nowPlaying.updateNowPlayingButtons(chapterButtons)
    }

    private func observeControls() {
        guard controller != nil else { return }
        let state = withObservationTracking {
            Controls(previous: store.playback.canGoToPreviousChapter,
                     chapters: store.current?.chapters.isEmpty == false,
                     markPlayed: store.current != nil,
                     next: store.playback.canGoToNextChapter)
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeControls() }
        }
        guard chapterButtons.count == 4, renderedControls != state else { return }
        renderedControls = state
        chapterButtons[0].isEnabled = state.previous
        chapterButtons[1].isEnabled = state.chapters
        chapterButtons[2].isEnabled = state.markPlayed
        chapterButtons[3].isEnabled = state.next
    }

    private func showChapters() {
        guard let controller, controller.topTemplate !== chapters else { return }
        AppLog.ui.notice("CarPlay chapters opened")
        controller.pushTemplate(chapters, animated: true, completion: Self.logTemplateResult)
    }

    private func markPlayed() {
        guard store.current != nil else { return }
        AppLog.ui.notice("CarPlay mark current episode played")
        store.completeCurrent()
    }

    private func updateChapters(_ snapshot: CarPlayChapters) {
        guard renderedChapters != snapshot else { return }
        renderedChapters = snapshot
        let items = snapshot.rows.map { row in
            let detail = snapshot.canSeek
                ? (row.included ? TimeText.clock(row.start) : "\(TimeText.clock(row.start)) · \(String(localized: "Skipped"))")
                : String(localized: "Unavailable for this audio")
            let item = CPListItem(text: row.title, detailText: detail)
            item.isEnabled = snapshot.canSeek
            item.handler = { [weak self] _, complete in
                defer { complete() }
                guard let self, let episode = self.store.current, episode.id == snapshot.episodeID,
                      self.store.playback.canUseTimeline(for: episode),
                      let chapter = ChapterGroup.groups(for: episode.chapters).first(where: { $0.id == row.id }) else { return }
                self.store.playback.seek(to: chapter, in: episode)
                AppLog.ui.notice("CarPlay chapter selected")
                self.controller?.popTemplate(animated: true, completion: Self.logTemplateResult)
            }
            return item
        }
        chapters.updateSections(items.isEmpty ? [] : [CPListSection(items: items)])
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
        if store.preparingStreamID == selection.episodeID { return }
        if store.playbackMessage != nil {
            finish(.failed)
        } else if store.current?.id != selection.episodeID {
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
        if let selection, store.preparingStreamID == selection.episodeID { store.cancelStreamPreparation() }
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
        case .failed: showPlaybackError(store.playbackMessage ?? "Couldn't Play Episode")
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
