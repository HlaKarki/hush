import Foundation

public enum ScriptRepeat: String, CaseIterable, Sendable {
    case hour, day, week

    public var title: String { "Every \(rawValue.capitalized)" }

    private var days: Int? {
        switch self {
        case .hour: nil
        case .day: 1
        case .week: 7
        }
    }

    public struct Due: Equatable, Sendable {
        public var id: String
        public var ran: Date
        // The last run still runs, often waiting on the user, so this slot passes without stacking another run behind it.
        public var skipped: Bool

        public init(id: String, ran: Date, skipped: Bool = false) {
            self.id = id
            self.ran = ran
            self.skipped = skipped
        }
    }

    public struct Pick: Equatable, Sendable {
        public var ran: Date
        public var at: Int?

        public init(ran: Date, at: Int?) {
            self.ran = ran
            self.at = at
        }
    }

    // A script from before times were kept runs at the minute its clock started.
    public static func at(_ script: ScriptEntry, calendar: Calendar = .autoupdatingCurrent) -> Int? {
        guard script.every?.days != nil else { return nil }
        if let at = script.at, (0..<1440).contains(at) { return at }
        let parts = calendar.dateComponents([.hour, .minute], from: script.ran ?? script.created)
        return (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
    }

    // An hourly run less than an hour late keeps its clock, and one missed for longer runs once and counts from now.
    // A daily or weekly run keeps its local time, so a late one, or a daylight saving change, never moves it.
    public static func due(_ scripts: [ScriptEntry], running: Set<String>, now: Date, hour: TimeInterval = 3600,
                           calendar: Calendar = .autoupdatingCurrent) -> [Due] {
        scripts.compactMap { script in
            guard let every = script.every, var turn = next(script, hour: hour, calendar: calendar), turn <= now else { return nil }
            if let days = every.days, let at = at(script, calendar: calendar) {
                // A year closed is 365 daily turns, so the walk stays short.
                for _ in 0..<4000 {
                    guard let later = step(turn, days: days, at: at, calendar: calendar), later <= now else { break }
                    turn = later
                }
            } else if now.timeIntervalSince(turn) >= hour {
                turn = now
            }
            return Due(id: script.id, ran: turn, skipped: running.contains(script.id))
        }
    }

    public static func next(_ scripts: [ScriptEntry], hour: TimeInterval = 3600, calendar: Calendar = .autoupdatingCurrent) -> Date? {
        scripts.compactMap { next($0, hour: hour, calendar: calendar) }.min()
    }

    public static func picked(_ every: ScriptRepeat, now: Date, calendar: Calendar = .autoupdatingCurrent) -> Pick {
        guard every.days != nil, let minute = calendar.dateInterval(of: .minute, for: now)?.start else { return Pick(ran: now, at: nil) }
        let parts = calendar.dateComponents([.hour, .minute], from: minute)
        return Pick(ran: minute, at: (parts.hour ?? 0) * 60 + (parts.minute ?? 0))
    }

    // A time keeps the next turn's day, unless an earlier turn at that time is still ahead. Returns the script's new ran.
    public static func timed(_ script: ScriptEntry, at: Int, now: Date, calendar: Calendar = .autoupdatingCurrent) -> Date? {
        guard let days = script.every?.days, (0..<1440).contains(at), let next = next(script, calendar: calendar),
              var turn = set(next, at: at, calendar: calendar) else { return nil }
        for _ in 0..<4000 {
            guard let earlier = step(turn, days: -days, at: at, calendar: calendar), earlier > now else { break }
            turn = earlier
        }
        for _ in 0..<4000 {
            guard turn <= now, let later = step(turn, days: days, at: at, calendar: calendar) else { break }
            turn = later
        }
        return step(turn, days: -days, at: at, calendar: calendar)
    }

    public static func detail(_ script: ScriptEntry, calendar: Calendar = .autoupdatingCurrent) -> String {
        guard let every = script.every else { return "Script" }
        guard let at = at(script, calendar: calendar) else { return "Script, every \(every.rawValue)" }
        var when = every.rawValue
        if every == .week, let next = next(script, calendar: calendar) {
            when = calendar.weekdaySymbols[calendar.component(.weekday, from: next) - 1]
        }
        return "Script, every \(when) at \(clock(at, calendar: calendar))"
    }

    // A local day can skip or repeat an hour, so the time is read off a UTC instant that has every minute.
    public static func clock(_ minutes: Int, calendar: Calendar = .autoupdatingCurrent) -> String {
        let format = DateFormatter()
        format.locale = calendar.locale
        format.timeZone = TimeZone(identifier: "UTC")
        format.dateStyle = .none
        format.timeStyle = .short
        return format.string(from: Date(timeIntervalSince1970: TimeInterval(minutes * 60)))
    }

    private static func next(_ script: ScriptEntry, hour: TimeInterval = 3600, calendar: Calendar) -> Date? {
        guard let every = script.every else { return nil }
        let base = script.ran ?? script.created
        guard let days = every.days, let at = at(script, calendar: calendar) else { return base + hour }
        return step(base, days: days, at: at, calendar: calendar)
    }

    private static func step(_ date: Date, days: Int, at: Int, calendar: Calendar) -> Date? {
        calendar.date(byAdding: .day, value: days, to: date).flatMap { set($0, at: at, calendar: calendar) }
    }

    private static func set(_ date: Date, at: Int, calendar: Calendar) -> Date? {
        calendar.date(bySettingHour: at / 60, minute: at % 60, second: 0, of: date)
    }
}
