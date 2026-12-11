import SwiftUI

struct ListeningStatsView: View {
    @Environment(AppStore.self) private var store
    @AppStorage("listening.period") private var period = ListeningPeriod.today

    @State private var snapshot: ListeningSummary?

    var body: some View {
        List {
            Picker("Period", selection: $period) {
                ForEach(ListeningPeriod.allCases, id: \.self) { option in
                    Text(option.title).tag(option)
                }
            }.pickerStyle(.menu)

            if let stats = snapshot {
                Section {
                    LabeledContent("Total Time Listened", value: duration(stats.total))
                    LabeledContent("Silence Skipped", value: duration(stats.skipped))
                } footer: {
                    Text("Listening time reflects your playback speed. Silence skipped is the time saved by Trim Silence, excluding chapter skips and manual jumps.")
                }

                Section {
                    LabeledContent("Auto-Archived by Filters") {
                        Text(stats.autoArchived, format: .number).monospacedDigit()
                    }
                } footer: {
                    Text("Episodes archived automatically because their titles matched a podcast's Auto-Archive Filters.")
                }

                Section("Time Listened by Podcast") {
                    if stats.podcasts.isEmpty {
                        Text("No listening recorded for this period.").foregroundStyle(.secondary)
                    }
                    ForEach(stats.podcasts) { show in
                        LabeledContent {
                            Text(duration(show.seconds)).monospacedDigit()
                        } label: {
                            Text(show.title)
                        }
                    }
                }
            } else {
                ProgressView()
            }
        }
        .task(id: period) {
            snapshot = nil
            do {
                while !Task.isCancelled {
                    let result = try await store.listeningStats.summary(period)
                    try Task.checkCancellation()
                    if snapshot != result { snapshot = result }
                    try await Task.sleep(for: .seconds(2))
                }
            } catch is CancellationError { }
            catch { store.report(error) }
        }
        .navigationTitle("Listening Stats")
    }

    private func duration(_ seconds: Double) -> String {
        Duration.seconds(seconds.rounded()).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated))
    }
}
