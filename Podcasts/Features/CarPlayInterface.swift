import CarPlay
import Observation
import OSLog
import UIKit

struct CarPlayEpisodeLists: Equatable {
    struct Row: Equatable {
        let id: UUID
        var title: String
        let show: String
        let playing: Bool
        let downloadStatus: String?
        let artworkURL: String?
        let refreshedArtworkID: ObjectIdentifier?
    }

    struct Section: Equatable {
        let title: String?
        let subtitle: String?
        let rows: [Row]
    }

    let queue: [Section]
    let inbox: [Section]
    let someday: [Section]
    let upNext: [Section]
    private let queuedDuration: Double?
    private let queueSubtitleIndex: Int?

    @MainActor init(store: AppStore, playing: Bool, itemLimit: Int, sectionLimit: Int,
                    groupInboxByDate: Bool = true, groupSomedayByPodcast: Bool = false) {
        func row(for episode: Episode, playing: Bool = false, includeDownloadStatus: Bool = false) -> Row {
            let podcast = store.podcast(for: episode)
            let artworkURL = podcast?.artworkURL
            let refreshed = artworkURL.flatMap { store.refreshedArtwork[$0] }
            return Row(id: episode.id, title: episode.title,
                       show: podcast?.title ?? Branding.name,
                       playing: playing, downloadStatus: includeDownloadStatus ? Self.downloadStatus(for: episode) : nil,
                       artworkURL: artworkURL, refreshedArtworkID: refreshed.map(ObjectIdentifier.init))
        }
        func section(for episodes: [Episode], title: String? = nil, subtitle: String? = nil,
                     limit: Int, includeDownloadStatus: Bool = false) -> [Section] {
            let rows = episodes.prefix(limit).map { row(for: $0, includeDownloadStatus: includeDownloadStatus) }
            return rows.isEmpty ? [] : [Section(title: title, subtitle: subtitle, rows: rows)]
        }

        guard itemLimit > 0, sectionLimit > 0 else {
            (queue, inbox, someday, upNext) = ([], [], [], [])
            (queuedDuration, queueSubtitleIndex) = (nil, nil)
            return
        }
        let queued = store.queue
        queuedDuration = queued.reduce(Optional(0.0)) { total, episode in
            guard let total, let duration = episode.duration, duration.isFinite, duration > 0 else { return nil }
            return total + duration
        }
        let current = store.current.map {
            [Section(title: "Now Playing", subtitle: nil,
                     rows: [row(for: $0, playing: playing)])]
        } ?? []
        let remainingItems = itemLimit - current.count
        queue = current + (sectionLimit > current.count
            ? section(for: queued, title: "Up Next", limit: remainingItems) : [])
        let subtitleIndex = queued.isEmpty ? 0 : current.count
        queueSubtitleIndex = queue.indices.contains(subtitleIndex) ? subtitleIndex : nil

        if groupInboxByDate {
            let now = Date.now
            let episodes = Dictionary(grouping: store.inbox) { InboxDateGroup.group(for: $0.published, now: now) }
            var remaining = itemLimit
            var grouped: [Section] = []
            for group in InboxDateGroup.allCases where remaining > 0 && grouped.count < sectionLimit {
                let rows = (episodes[group] ?? []).prefix(remaining).map { row(for: $0, includeDownloadStatus: true) }
                guard !rows.isEmpty else { continue }
                grouped.append(Section(title: Self.title(for: group), subtitle: nil, rows: rows))
                remaining -= rows.count
            }
            inbox = grouped
        } else {
            inbox = section(for: store.inbox, limit: itemLimit, includeDownloadStatus: true)
        }
        if groupSomedayByPodcast {
            var remaining = itemLimit
            var grouped: [Section] = []
            for group in PodcastEpisodeGroup.groups(episodes: store.someday, podcasts: store.podcasts)
                where remaining > 0 && grouped.count < sectionLimit {
                let rows = group.episodes.prefix(remaining).map { row(for: $0) }
                guard !rows.isEmpty else { continue }
                grouped.append(Section(title: group.title, subtitle: nil, rows: rows))
                remaining -= rows.count
            }
            someday = grouped
        } else {
            someday = section(for: store.someday, limit: itemLimit)
        }
        upNext = section(for: queued, limit: itemLimit)
    }

    @MainActor func queueWithPlaybackState(store: AppStore) -> [Section] {
        let current = store.current
        let progress = current.flatMap { store.playback.progress(for: $0) ?? $0.playbackProgress }
        let currentTitle = current.map { store.playback.displayTitle(for: $0) }
        var sections = queue
        if let current, let currentTitle, let section = sections.first,
           var row = section.rows.first, row.id == current.id, row.title != currentTitle {
            row.title = currentTitle
            sections[0] = Section(title: section.title, subtitle: section.subtitle, rows: [row])
        }
        guard let queueSubtitleIndex, var seconds = queuedDuration else { return sections }
        if current != nil {
            guard let progress else { return sections }
            seconds += progress.remaining
        }
        let section = sections[queueSubtitleIndex]
        sections[queueSubtitleIndex] = Section(title: section.title, subtitle: TimeText.queueRemaining(seconds),
                                               rows: section.rows)
        return sections
    }

    private static func title(for group: InboxDateGroup) -> String {
        switch group {
        case .today: String(localized: "Today")
        case .yesterday: String(localized: "Yesterday")
        case .pastWeek: String(localized: "Past Week")
        case .earlier: String(localized: "Earlier")
        }
    }

    private static func downloadStatus(for episode: Episode) -> String {
        if episode.localFilename != nil { return String(localized: "Downloaded") }
        switch episode.downloadState {
        case "Downloading":
            let progress = episode.downloadProgress.isFinite ? min(max(episode.downloadProgress, 0), 1) : 0
            return String(localized: "Downloading \(Int((progress * 100).rounded()))%")
        case "Waiting for Wi-Fi": return String(localized: "Waiting for Wi-Fi")
        case "Waiting for connection": return String(localized: "Waiting for connection")
        case "Download failed": return String(localized: "Download failed")
        case "Download missing": return String(localized: "Download missing")
        default: return String(localized: "Not downloaded")
        }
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
        let next: Bool
    }

    private enum ListKind: Equatable {
        case queue, inbox, someday, upNext
    }

    private enum EpisodeAction {
        case play, playNext, playLast, moveToInbox, moveToSomeday, archive, markPlayed, download

        var title: String {
            switch self {
            case .play: String(localized: "Play")
            case .playNext: String(localized: "Play Next")
            case .playLast: String(localized: "Play Last")
            case .moveToInbox: String(localized: "Move to Inbox")
            case .moveToSomeday: String(localized: "Move to Someday")
            case .archive: String(localized: "Archive")
            case .markPlayed: String(localized: "Mark as Played")
            case .download: String(localized: "Download")
            }
        }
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
    private var defaultsObserver: NSObjectProtocol?
    private var renderedControls: Controls?
    private var renderedChapters: CarPlayChapters?
    private var rendered: CarPlayEpisodeLists?
    private var renderedQueue: [CarPlayEpisodeLists.Section]?
    private var listObservation = UUID()
    private var grouping: (inbox: Bool, someday: Bool)?
    private var inboxHasEpisodes: Bool?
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
        defaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: store.defaults, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                let grouping = self.groupingPreferences
                guard self.grouping?.inbox != grouping.inbox || self.grouping?.someday != grouping.someday else { return }
                self.refresh()
            }
        }
        refresh()
        observeQueuePlayback()
        observeControls()
        let root = CPTabBarTemplate(templates: [queue, inbox, someday])
        controller.setRootTemplate(root, animated: false, completion: Self.logTemplateResult)
    }

    func disconnect() {
        controller = nil
        cancelStart()
        finish(.cancelled)
        if let defaultsObserver { NotificationCenter.default.removeObserver(defaultsObserver) }
        defaultsObserver = nil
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
        let grouping = groupingPreferences
        self.grouping = grouping
        let observation = UUID()
        listObservation = observation
        let (lists, chapterList) = withObservationTracking {
            _ = store.playback.isStarting
            _ = store.preparingStreamID
            _ = store.playbackMessage
            _ = store.playback.startFailed
            return (CarPlayEpisodeLists(store: store, playing: store.playback.hasStartedPlayback,
                                        itemLimit: CPListTemplate.maximumItemCount,
                                        sectionLimit: CPListTemplate.maximumSectionCount,
                                        groupInboxByDate: grouping.inbox, groupSomedayByPodcast: grouping.someday),
                    CarPlayChapters(store: store, itemLimit: CPListTemplate.maximumItemCount))
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.listObservation == observation else { return }
                self.refresh()
            }
        }
        resolveSelection()
        updateChapters(chapterList)
        let hasInboxEpisodes = !lists.inbox.isEmpty
        if inboxHasEpisodes != hasInboxEpisodes {
            inbox.tabImage = UIImage(systemName: hasInboxEpisodes ? "tray.full.fill" : "tray")
            inboxHasEpisodes = hasInboxEpisodes
        }
        // Keep the selected row in place while CarPlay displays its loading spinner.
        guard selection == nil else { return }
        update(inbox, kind: .inbox, before: rendered?.inbox, after: lists.inbox)
        update(someday, kind: .someday, before: rendered?.someday, after: lists.someday)
        update(upNext, kind: .upNext, before: rendered?.upNext, after: lists.upNext)
        nowPlaying.isUpNextButtonEnabled = !lists.upNext.isEmpty
        rendered = lists
        renderQueue(lists.queueWithPlaybackState(store: store))
    }

    private var groupingPreferences: (inbox: Bool, someday: Bool) {
        (store.defaults.object(forKey: InboxDateGroupingSetting.key) as? Bool ?? true,
         store.defaults.object(forKey: SomedayPodcastGroupingSetting.key) as? Bool ?? false)
    }

    private func observeQueuePlayback() {
        guard controller != nil else { return }
        let sections = withObservationTracking {
            rendered?.queueWithPlaybackState(store: store)
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeQueuePlayback() }
        }
        if let sections, selection == nil {
            renderQueue(sections)
        }
    }

    private func renderQueue(_ sections: [CarPlayEpisodeLists.Section]) {
        update(queue, kind: .queue, before: renderedQueue, after: sections)
        renderedQueue = sections
    }

    private func update(_ template: CPListTemplate, kind: ListKind,
                        before: [CarPlayEpisodeLists.Section]?, after: [CarPlayEpisodeLists.Section]) {
        guard before != after else { return }
        template.updateSections(after.enumerated().map { index, section in
            let items: [CPListItem]
            if kind == .queue, let before, before.indices.contains(index), template.sections.indices.contains(index),
               before[index].rows == section.rows,
               let existing = template.sections[index].items as? [CPListItem] {
                items = existing
            } else {
                items = section.rows.map { row in
                    let detailText = kind == .inbox ? inboxDetailText(for: row)
                        : kind == .someday && section.title != nil ? nil : row.show
                    let item = CPListItem(text: row.title, detailText: detailText, image: artwork(for: row))
                    loadArtwork(for: row, into: item)
                    item.isPlaying = row.playing
                    item.handler = { [weak self] _, complete in
                        guard let self else { complete(); return }
                        self.showEpisodeActions(row.id, from: kind, complete: complete)
                    }
                    return item
                }
            }
            if let header = section.title, let subtitle = section.subtitle {
                return CPListSection(items: items, header: header, headerSubtitle: subtitle,
                                     headerImage: nil, headerButton: nil, sectionIndexTitle: nil)
            }
            return CPListSection(items: items, header: section.title, sectionIndexTitle: nil)
        })
    }

    private func inboxDetailText(for row: CarPlayEpisodeLists.Row) -> String {
        "\(row.show) · \(row.downloadStatus ?? String(localized: "Not downloaded"))"
    }

    private func showEpisodeActions(_ episodeID: UUID, from kind: ListKind, complete: @escaping () -> Void) {
        guard let controller else {
            complete()
            return
        }
        complete()
        guard let episode = store.episode(withID: episodeID) else {
            AppLog.ui.notice("CarPlay selection unavailable")
            showPlaybackError("Episode No Longer Available")
            return
        }
        var actions: [EpisodeAction]
        switch kind {
        case .inbox:
            actions = [.play, .playNext, .playLast, .moveToSomeday, .archive, .markPlayed]
            if episode.localFilename == nil && episode.downloadState != "Downloading" { actions.append(.download) }
        case .queue, .upNext:
            if episode.placement == .current {
                actions = [.moveToInbox, .moveToSomeday, .archive, .markPlayed]
            } else {
                actions = [.play, .playNext, .playLast, .moveToInbox, .moveToSomeday, .archive, .markPlayed]
            }
        case .someday:
            actions = [.play, .playNext, .moveToInbox, .archive, .markPlayed]
        }
        let choices = actions.map { action in
            CPAlertAction(title: action.title, style: .default) { [weak self] _ in
                self?.perform(action, for: episodeID)
            }
        }
        let cancel = CPAlertAction(title: String(localized: "Cancel"), style: .cancel) { _ in }
        let sheet = CPActionSheetTemplate(title: String(localized: "Episode Actions"),
                                          message: episode.title, actions: choices + [cancel])
        controller.presentTemplate(sheet, animated: true, completion: Self.logTemplateResult)
    }

    private func perform(_ action: EpisodeAction, for episodeID: UUID) {
        guard let episode = store.episode(withID: episodeID) else { return }
        switch action {
        case .play: select(episodeID, complete: {})
        case .playNext: store.enqueue(episode, first: true)
        case .playLast: store.enqueue(episode, first: false)
        case .moveToInbox: store.moveToInbox(episode)
        case .moveToSomeday: store.moveToSomeday(episode)
        case .archive: store.archive(episode)
        case .markPlayed:
            if episode.placement == .current { store.completeCurrent() }
            else { store.archive(episode, played: true) }
        case .download: store.download(episode)
        }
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
        let previous = button("backward.end.fill") { $0.store.playback.previousChapter() }
        let chapterList = button("list.bullet.rectangle") { $0.showChapters() }
        let sleepTimer = button("moon.zzz") { $0.showSleepTimer() }
        let next = button("forward.end.fill") { $0.store.playback.nextChapter() }
        let playbackRate = CPNowPlayingPlaybackRateButton()
        chapterButtons = [
            previous, chapterList, next
        ]
        nowPlaying.updateNowPlayingButtons([previous, chapterList, sleepTimer, next, playbackRate])
    }

    private func observeControls() {
        guard controller != nil else { return }
        let state = withObservationTracking {
            Controls(previous: store.playback.canGoToPreviousChapter,
                     chapters: store.current?.chapters.isEmpty == false,
                     next: store.playback.canGoToNextChapter)
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeControls() }
        }
        guard chapterButtons.count == 3, renderedControls != state else { return }
        renderedControls = state
        chapterButtons[0].isEnabled = state.previous
        chapterButtons[1].isEnabled = state.chapters
        chapterButtons[2].isEnabled = state.next
    }

    private func showSleepTimer() {
        guard let controller else { return }
        var actions = [
            CPAlertAction(title: String(localized: "Off"), style: .default) { [weak self] _ in
                self?.store.playback.setTimer(minutes: nil)
            }
        ]
        if let episode = store.current {
            actions.append(CPAlertAction(title: String(localized: "End of Episode"), style: .default) { [weak self] _ in
                self?.store.playback.setTimer(minutes: nil, episode: episode.id)
            })
        }
        let timerOptions: [(minutes: Int, title: String)] = [
            (10, String(localized: "10 minutes")),
            (15, String(localized: "15 minutes")),
            (30, String(localized: "30 minutes")),
            (45, String(localized: "45 minutes")),
            (60, String(localized: "60 minutes"))
        ]
        actions += timerOptions.map { option in
            CPAlertAction(title: option.title, style: .default) { [weak self] _ in
                self?.store.playback.setTimer(minutes: option.minutes)
            }
        }
        actions.append(CPAlertAction(title: String(localized: "Cancel"), style: .cancel) { _ in })
        let sheet = CPActionSheetTemplate(title: String(localized: "Sleep Timer"),
                                          message: store.playback.timerLabel, actions: actions)
        controller.presentTemplate(sheet, animated: true, completion: Self.logTemplateResult)
    }

    private func showChapters() {
        guard let controller, controller.topTemplate !== chapters else { return }
        AppLog.ui.notice("CarPlay chapters opened")
        controller.pushTemplate(chapters, animated: true, completion: Self.logTemplateResult)
    }

    private func updateChapters(_ snapshot: CarPlayChapters) {
        guard renderedChapters != snapshot else { return }
        renderedChapters = snapshot
        let items = snapshot.rows.map { row in
            let selection = String(localized: row.included ? "Included" : "Skipped")
            let detail = snapshot.canSeek
                ? "\(TimeText.clock(row.start)) · \(selection)"
                : "\(selection) · \(String(localized: "Unavailable for this audio"))"
            let item = CPListItem(text: row.title, detailText: detail)
            item.isEnabled = true
            item.handler = { [weak self] _, complete in
                complete()
                guard let self, let episode = self.store.current, episode.id == snapshot.episodeID,
                      let chapter = ChapterGroup.groups(for: episode.chapters).first(where: { $0.id == row.id }) else { return }
                self.showChapterActions(row, chapter: chapter, episode: episode)
            }
            return item
        }
        chapters.updateSections(items.isEmpty ? [] : [CPListSection(items: items)])
    }

    private func showChapterActions(_ row: CarPlayChapters.Row, chapter: ChapterGroup, episode: Episode) {
        guard let controller else { return }
        var actions: [CPAlertAction] = []
        if store.playback.canUseTimeline(for: episode) {
            actions.append(CPAlertAction(title: String(localized: "Play Chapter"), style: .default) { [weak self] _ in
                guard let self, let current = self.store.current, current.id == episode.id,
                      self.store.playback.canUseTimeline(for: current),
                      let latest = ChapterGroup.groups(for: current.chapters).first(where: { $0.id == row.id }) else { return }
                self.store.playback.seek(to: latest, in: current)
                AppLog.ui.notice("CarPlay chapter selected")
                self.controller?.popTemplate(animated: true, completion: Self.logTemplateResult)
            })
        }
        let selectionTitle = String(localized: chapter.isIncluded ? "Skip Chapter" : "Include Chapter")
        actions.append(CPAlertAction(title: selectionTitle, style: .default) { [weak self] _ in
            guard let self, let current = self.store.current, current.id == episode.id,
                  let latest = ChapterGroup.groups(for: current.chapters).first(where: { $0.id == row.id }) else { return }
            self.store.setChapterIncluded(!latest.isIncluded, group: latest, in: current)
            AppLog.ui.notice("CarPlay chapter selection changed")
        })
        let cancel = CPAlertAction(title: String(localized: "Cancel"), style: .cancel) { _ in }
        let sheet = CPActionSheetTemplate(title: row.title, message: TimeText.clock(row.start),
                                          actions: actions + [cancel])
        controller.presentTemplate(sheet, animated: true, completion: Self.logTemplateResult)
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
            self.refresh()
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
