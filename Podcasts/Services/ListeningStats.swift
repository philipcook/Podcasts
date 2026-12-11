import Foundation

enum ListeningPeriod: String, CaseIterable {
    case today, week, month, year, all

    var title: String {
        switch self {
        case .today: String(localized: "Today")
        case .week: String(localized: "This Week")
        case .month: String(localized: "This Month")
        case .year: String(localized: "This Year")
        case .all: String(localized: "All Time")
        }
    }

    func start(at date: Date, calendar: Calendar) -> Date? {
        switch self {
        case .today: calendar.startOfDay(for: date)
        case .week: calendar.dateInterval(of: .weekOfYear, for: date)?.start
        case .month: calendar.dateInterval(of: .month, for: date)?.start
        case .year: calendar.dateInterval(of: .year, for: date)?.start
        case .all: nil
        }
    }
}

struct ListeningSummary: Sendable, Equatable {
    struct Show: Codable, Identifiable, Sendable, Equatable {
        let id: UUID
        var title: String
        var seconds: Double = 0
    }

    var podcasts: [Show]
    var skipped: Double
    var autoArchived = 0
    var total: Double { podcasts.reduce(0) { $0 + $1.seconds } }
}

/// Store one small record per local day. Keep titles even if a subscription is removed.
@MainActor final class ListeningStats {
    private struct Day: Codable, Sendable {
        var podcasts: [UUID: ListeningSummary.Show] = [:]
        var skipped: Double = 0
        // Optional so day records written before this counter existed still decode.
        var autoArchived: Int?

        static func read(_ number: Int, from defaults: UserDefaults, prefix: String) -> Day {
            defaults.data(forKey: prefix + String(number))
                .flatMap { try? PropertyListDecoder().decode(Day.self, from: $0) } ?? Day()
        }

        mutating func add(_ other: Day) {
            skipped += other.skipped
            if let count = other.autoArchived { autoArchived = (autoArchived ?? 0) + count }
            for var show in other.podcasts.values {
                show.seconds += podcasts[show.id]?.seconds ?? 0
                podcasts[show.id] = show
            }
        }
    }
    private let defaults: UserDefaults
    private let prefix = "listening.days.v1."
    private var activeRecord = Day()
    private var activeInterval: DateInterval?
    private var activeZone: TimeZone?
    private var historyVersion = 0
    private let history: History
    private var storedDays: [Int]
    private var pending = 0.0
    private var activeDay: Int?
    private var sample: (position: Double, rate: Double, id: UUID, title: String)?

    init(defaults: UserDefaults) {
        self.defaults = defaults
        history = History(defaults: SharedDefaults(defaults), prefix: prefix)
        storedDays = defaults.array(forKey: prefix + "index") as? [Int] ?? []
    }

    private func dayNumber(_ date: Date, calendar: Calendar) -> Int {
        var local = Calendar(identifier: .gregorian)
        local.timeZone = calendar.timeZone
        let parts = local.dateComponents([.year, .month, .day], from: date)
        return (parts.year ?? 0) * 10000 + (parts.month ?? 0) * 100 + (parts.day ?? 0)
    }

    // Only today's small delta changes during normal playback. Decode and reduce
    // previous days once per range, outside the main actor and SwiftUI body.
    /// `UserDefaults` is documented as thread-safe; the history actor only reads stored days from it.
    private struct SharedDefaults: @unchecked Sendable {
        let value: UserDefaults
        init(_ value: UserDefaults) { self.value = value }
    }

    private actor History {
        let defaults: UserDefaults
        let prefix: String
        private var cached: (first: Int, last: Int, version: Int, totals: Day)?

        init(defaults: SharedDefaults, prefix: String) {
            self.defaults = defaults.value
            self.prefix = prefix
        }

        func summary(first: Int, last: Int, numbers: [Int], version: Int,
                     active: Int?, record: Day) throws -> ListeningSummary {
            var totals = Day()
            if let cached, cached.first == first, cached.last == last, cached.version == version {
                totals = cached.totals
            } else {
                for number in numbers where number != active && number >= first && number <= last {
                    try Task.checkCancellation()
                    totals.add(Day.read(number, from: defaults, prefix: prefix))
                }
                cached = (first, last, version, totals)
            }
            if let active, active >= first, active <= last { totals.add(record) }
            let sorted = totals.podcasts.values.sorted {
                if $0.seconds != $1.seconds { return $0.seconds > $1.seconds }
                return $0.title.localizedStandardCompare($1.title) == .orderedAscending
            }
            return ListeningSummary(podcasts: sorted, skipped: totals.skipped, autoArchived: totals.autoArchived ?? 0)
        }
    }

    func begin(at position: Double, rate: Double, id: UUID, title: String) {
        guard position.isFinite, rate.isFinite, rate > 0 else { return }
        sample = (position, rate, id, title)
    }

    // The player clock advances only through rendered audio. Comparing it with the
    // source clock isolates cuts actually crossed. Every seek starts a new interval.
    func advance(to position: Double, timeline: SilenceTimeline, now: Date = .now,
                 calendar: Calendar = .current) {
        guard let previous = sample, position.isFinite, position > previous.position else { return }
        sample?.position = position
        var cursor = previous.position
        var date = now.addingTimeInterval(-(position - cursor) / previous.rate)
        while cursor < position {
            let sameDay = activeInterval.map { date >= $0.start && date < $0.end } ?? false
            if !sameDay || activeZone != calendar.timeZone {
                activeZone = calendar.timeZone
                activeInterval = calendar.dateInterval(of: .day, for: date)
                let number = dayNumber(date, calendar: calendar)
                if activeDay != number {
                    flush()
                    activeDay = number
                    historyVersion += 1
                    activeRecord = Day.read(number, from: defaults, prefix: prefix)
                }
            }
            let midnight = activeInterval?.end ?? now
            let end = midnight < now ? position - now.timeIntervalSince(midnight) * previous.rate : position
            guard end > cursor else { break }
            let elapsed = (end - cursor) / previous.rate
            let original = timeline.original(end) - timeline.original(cursor)
            let show = ListeningSummary.Show(id: previous.id, title: previous.title)
            activeRecord.podcasts[previous.id, default: show].seconds += elapsed
            activeRecord.skipped += max(0, (original - (end - cursor)) / previous.rate)
            pending += elapsed
            if pending >= 10 { flush() }
            date = midnight
            cursor = end
        }
    }

    func end() {
        sample = nil
        flush()
    }

    private func flush() {
        guard pending > 0, let number = activeDay else { return }
        write(activeRecord, day: number)
        pending = 0
    }

    private func write(_ record: Day, day number: Int) {
        guard let data = try? PropertyListEncoder().encode(record) else { return }
        defaults.set(data, forKey: prefix + String(number))
        if !storedDays.contains(number) {
            storedDays.append(number)
            defaults.set(storedDays, forKey: prefix + "index")
        }
    }

    func recordAutoArchived(_ count: Int, now: Date = .now, calendar: Calendar = .current) {
        guard count > 0 else { return }
        let number = dayNumber(now, calendar: calendar)
        if number == activeDay {
            activeRecord.autoArchived = (activeRecord.autoArchived ?? 0) + count
            write(activeRecord, day: number)
            pending = 0
        } else {
            var record = Day.read(number, from: defaults, prefix: prefix)
            record.autoArchived = (record.autoArchived ?? 0) + count
            write(record, day: number)
            historyVersion += 1
        }
    }

    func summary(_ period: ListeningPeriod, now: Date = .now,
                 calendar: Calendar = .current) async throws -> ListeningSummary {
        let first = period.start(at: now, calendar: calendar).map { dayNumber($0, calendar: calendar) } ?? 0
        let last = dayNumber(now, calendar: calendar)
        return try await history.summary(first: first, last: last, numbers: storedDays,
                                         version: historyVersion, active: activeDay, record: activeRecord)
    }
}
