import SwiftUI
import WatchKit

@main struct PodiumWatchApp: App {
    @Environment(\.scenePhase) private var phase
    @State private var remote = WatchRemote.shared

    var body: some Scene {
        WindowGroup {
            RemoteView(remote: remote)
                .onOpenURL { _ in remote.home(); remote.refresh() }
                .task(id: phase) {
                    remote.setActive(phase == .active)
                    if phase == .background { remote.home() }
                    guard phase == .active else { return }
                    while !Task.isCancelled {
                        let delay = remote.player?.preparing == nil ? 6 : 1
                        do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                        remote.refresh()
                    }
                }
        }
        .backgroundTask(.watchConnectivity) {
            await WatchRemote.shared.receiveBackgroundUpdate()
        }
    }
}

private struct RemoteView: View {
    @Bindable var remote: WatchRemote
    @Environment(\.scenePhase) private var phase
    @Environment(\.isLuminanceReduced) private var dim

    private var showUnavailable: Bool {
        remote.disconnected && phase == .active && !dim
    }

    var body: some View {
        NavigationStack {
            Group {
                if showUnavailable {
                    VStack {
                        Image(systemName: "iphone.slash").font(.title2)
                        Text("iPhone unavailable").font(.headline)
                        Text("Bring your iPhone closer.").font(.caption)
                        Button("Retry") { remote.refresh() }
                    }
                    .multilineTextAlignment(.center)
                } else if let player = remote.player {
                    ZStack {
                        if remote.page == 1 {
                            RemoteList(remote: remote, isQueue: true)
                                .transition(.move(edge: .trailing))
                        } else if player.episode != nil {
                            PlayerView(remote: remote, player: player)
                                .ignoresSafeArea(.container, edges: .bottom)
                                .transition(.move(edge: .leading))
                        } else if player.hasQueue {
                            Button("Up Next") { remote.page = 1 }
                        } else {
                            Text("Add episodes on iPhone").multilineTextAlignment(.center)
                        }
                    }
                    .contentShape(Rectangle())
                    .simultaneousGesture(DragGesture(minimumDistance: 24).onEnded { drag in
                        let delta = drag.translation
                        guard abs(delta.width) > 1.5 * abs(delta.height), abs(delta.width) > 32 else { return }
                        remote.page = delta.width < 0 ? 1 : 0
                    })
                    .animation(.easeInOut(duration: 0.2), value: remote.page)
                    .onChange(of: remote.page) {
                        if remote.page == 1 { remote.perform(.queue(0)) }
                    }
                    .onChange(of: player.episode) {
                        if remote.page == 1 { remote.perform(.queue(0)) }
                    }
                } else if dim || phase != .active {
                    Text(verbatim: "Podium").font(.headline)
                } else {
                    ProgressView("Connecting…")
                }
            }
            .navigationTitle(remote.page == 1 ? Text("Podium") : Text(""))
            .toolbar {
                if remote.page == 0 && !showUnavailable && remote.player?.episode != nil {
                    ToolbarItem(placement: .topBarLeading) {
                        Button { remote.page = 1 } label: {
                            Image(systemName: "list.bullet")
                                .foregroundStyle(.white)
                                .frame(width: 38, height: 38)
                                .glassEffect(.regular, in: .circle)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Up Next")
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        PhoneVolume(focused: !remote.showingChapters)
                            .frame(width: 38, height: 38)
                            .accessibilityLabel("iPhone volume")
                    }
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(isPresented: $remote.showingChapters) {
                RemoteList(remote: remote, isQueue: false)
                    .navigationTitle("Chapters")
                    .onAppear { remote.perform(.chapters(0)) }
            }
        }
        .tint(remote.player?.accent ?? .orange)
        .alert("Podium", isPresented: Binding(get: { remote.message != nil }, set: { if !$0 { remote.message = nil } })) {
            Button("OK") { remote.message = nil }
        } message: { Text(remote.message ?? "") }
    }
}

private extension WatchPlayer {
    var accent: Color {
        guard tint.count == 3 else { return .orange }
        // Lift dark artwork colours against the black player.
        return Color(red: 0.3 + tint[0] * 0.7, green: 0.3 + tint[1] * 0.7, blue: 0.3 + tint[2] * 0.7)
    }
}

private struct PlayerView: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.isLuminanceReduced) private var dim
    let remote: WatchRemote
    let player: WatchPlayer

    var body: some View {
        GeometryReader { proxy in
            let compact = proxy.size.height < 170 || proxy.size.width < 180
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(player.podcast)
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    Text(player.title)
                        .font(.headline)
                        .lineLimit(compact && player.hasChapters ? 1 : 2)
                    if player.hasChapters {
                        Button {
                            remote.showingChapters = true
                        } label: {
                            HStack(spacing: 3) {
                                Text(player.chapterTitle ?? String(localized: "Chapters")).lineLimit(1)
                                Image(systemName: "chevron.right").imageScale(.small)
                            }
                            .font(.caption).foregroundStyle(player.accent)
                            .frame(maxWidth: .infinity, minHeight: compact ? 23 : 29, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(remote.busy)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .minimumScaleFactor(0.85)
                Spacer(minLength: compact ? 4 : 8)
                timeline
                    .frame(height: compact ? 18 : 21)
                controls
                    .frame(height: compact ? 44 : 48)
                    .padding(.top, compact ? 7 : 12)
            }
            .padding(.horizontal, 7)
            .padding(.bottom, 8)
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .background {
            if !dim && !reduceTransparency {
                ZStack {
                    player.accent.opacity(0.24)
                    if let data = player.artwork, let image = UIImage(data: data) {
                        Image(uiImage: image).resizable().scaledToFill().blur(radius: 26).opacity(0.5)
                    }
                    LinearGradient(colors: [.black.opacity(0.32), .black], startPoint: .top, endPoint: .bottom)
                }
                .ignoresSafeArea().accessibilityHidden(true)
            }
        }
    }

    private var controls: some View {
        HStack(spacing: 6) {
            skip(forward: false)
            Button {
                remote.perform(player.playing ? .pause : .play)
            } label: {
                ZStack {
                    Circle().fill(.white)
                    Image(systemName: player.playing ? "pause.fill" : "play.fill")
                        .foregroundStyle(.black).font(.system(size: 21, weight: .semibold))
                }.aspectRatio(1, contentMode: .fit)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(player.playing ? Text("Pause") : Text("Play"))
            .handGestureShortcut(.primaryAction, isEnabled: remote.page == 0 && !remote.showingChapters)
            skip(forward: true)
        }
        .disabled(remote.busy)
    }

    private var timeline: some View {
        TimelineView(.periodic(from: .now, by: dim ? 60 : 1)) { context in
            let elapsed = player.elapsed(at: context.date)
            HStack(spacing: 4) {
                Text(clock(elapsed))
                Spacer(minLength: 0)
                if player.duration > 0 { Text("−" + clock(player.duration - elapsed)) }
            }
            .font(.system(size: 11, weight: .semibold).monospacedDigit())
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .padding(.horizontal, 7)
            .frame(maxHeight: .infinity)
            .background {
                GeometryReader { proxy in
                    let width = proxy.size.width
                    ZStack(alignment: .leading) {
                        Color.white.opacity(0.20)
                        if player.duration > 0 {
                            player.accent.opacity(0.48)
                                .frame(width: width * elapsed / player.duration)
                            if let starts = player.chapterStarts {
                                ForEach(starts, id: \.self) { start in
                                    Color.black.opacity(0.48).frame(width: 1.5)
                                        .offset(x: width * start / player.duration)
                                }
                            }
                        }
                    }
                }
            }
            .clipShape(Capsule())
            .accessibilityElement(children: .combine)
        }
    }

    private func skip(forward: Bool) -> some View {
        let seconds = forward ? player.forward : player.backward
        let jump: WatchRequest.Action = forward ? .next : .previous
        let step: WatchRequest.Action = forward ? .forward : .backward
        let label = forward ? Text("Forward \(seconds) seconds") : Text("Rewind \(seconds) seconds")
        let chapter = forward ? Text("Next chapter") : Text("Previous chapter")
        return Image(systemName: "\(forward ? "goforward" : "gobackward").\(seconds)")
            .font(.system(size: 25, weight: .medium))
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
            .gesture(LongPressGesture(minimumDuration: 0.5, maximumDistance: 10)
                .exclusively(before: TapGesture())
                .onEnded { result in
                    switch result {
                    case .first:
                        WKInterfaceDevice.current().play(.click)
                        remote.perform(jump)
                    case .second: remote.perform(step)
                    }
                })
            .accessibilityLabel(label)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { remote.perform(step) }
            .accessibilityAction(named: chapter) { remote.perform(jump) }
    }
}

private struct PhoneVolume: WKInterfaceObjectRepresentable {
    let focused: Bool

    func makeWKInterfaceObject(context: Context) -> WKInterfaceVolumeControl {
        WKInterfaceVolumeControl(origin: .companion)
    }

    func updateWKInterfaceObject(_ control: WKInterfaceVolumeControl, context: Context) {
        if focused { control.focus() } else { control.resignFocus() }
    }
}

private struct QueueArtwork: View {
    @Environment(\.scenePhase) private var phase
    @State private var image: UIImage?
    let remote: WatchRemote
    let id: String
    let size: CGFloat

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
                    .frame(width: size, height: size)
                    .clipShape(.rect(cornerRadius: size / 5))
                    .padding(.trailing, 8)
            }
        }
        .accessibilityHidden(true)
        .task(id: phase) {
            guard phase == .active else { return }
            let data = await remote.queueArtwork(for: id)
            guard !Task.isCancelled else { return }
            image = data.flatMap { UIImage(data: $0) }
        }
    }
}

private struct RemoteList: View {
    let remote: WatchRemote
    let isQueue: Bool

    var body: some View {
        let rows = isQueue ? remote.queue : remote.chapters
        List {
            if isQueue, let player = remote.player, let id = player.episode {
                Section("Now Playing") {
                    Button { remote.home() } label: {
                        HStack(spacing: 0) {
                            QueueArtwork(remote: remote, id: id.uuidString, size: 38).id(id)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(player.podcast).foregroundStyle(.secondary).lineLimit(1)
                                Text(player.title).bold().lineLimit(2)
                            }
                            .font(.footnote)
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
            Section {
                rowsContent(rows)
            } header: {
                if isQueue { Text("Up Next") }
            }
        }
        .disabled(remote.busy)
    }

    @ViewBuilder private func rowsContent(_ rows: [WatchReply.Row]) -> some View {
        if rows.isEmpty && !remote.busy {
            Text(isQueue ? String(localized: "Nothing up next") : String(localized: "No matching chapters"))
        }
        ForEach(rows) { row in
            Button {
                if isQueue {
                    if let id = UUID(uuidString: row.id) { remote.perform(.episode(id)) }
                } else {
                    remote.perform(.chapter(row.id))
                }
            } label: {
                HStack(spacing: isQueue ? 0 : nil) {
                    if isQueue {
                        QueueArtwork(remote: remote, id: row.id, size: 32)
                    }
                    VStack(alignment: .leading) {
                        Text(row.title).font(.footnote.bold()).lineLimit(2)
                        if isQueue {
                            if row.seconds > 0 {
                                Text("\(Int(ceil(row.seconds / 60))) min left").font(.caption2).foregroundStyle(.secondary)
                            }
                        } else {
                            Text(clock(row.seconds)).font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    if !isQueue && row.id == remote.player?.chapter {
                        Image(systemName: "waveform").foregroundStyle(.tint).accessibilityLabel("Current chapter")
                    }
                    if isQueue && row.id == remote.player?.preparing?.uuidString { ProgressView() }
                }
            }
        }
        if remote.busy { ProgressView() }
        else if isQueue ? remote.moreQueue : remote.moreChapters {
            Button("Show more") { remote.perform(isQueue ? .queue(rows.count) : .chapters(rows.count)) }
        }
    }
}

private func clock(_ time: Double) -> String {
    Duration.seconds(max(0, time)).formatted(.time(pattern: time >= 3600 ? .hourMinuteSecond : .minuteSecond))
}
