import Foundation

// What Delete Browsing Data takes from a profile: how far back, and which kinds.
public struct DataDelete: Equatable, Sendable {
    public enum Range: String, CaseIterable, Sendable {
        case hour, day, week, month, all

        public var title: String {
            switch self {
            case .hour: "Last Hour"
            case .day: "Last 24 Hours"
            case .week: "Last 7 Days"
            case .month: "Last 4 Weeks"
            case .all: "All Time"
            }
        }

        // nil means everything the profile ever kept.
        public func start(from now: Date) -> Date? {
            switch self {
            case .hour: now.addingTimeInterval(-3600)
            case .day: now.addingTimeInterval(-86400)
            case .week: now.addingTimeInterval(-7 * 86400)
            case .month: now.addingTimeInterval(-28 * 86400)
            case .all: nil
            }
        }

        var span: String {
            switch self {
            case .hour: "the last hour of"
            case .day: "the last 24 hours of"
            case .week: "the last 7 days of"
            case .month: "the last 4 weeks of"
            case .all: "all"
            }
        }
    }

    public var range: Range
    public var history: Bool
    public var cookies: Bool
    public var cache: Bool

    public init(range: Range = .hour, history: Bool = true, cookies: Bool = false, cache: Bool = true) {
        self.range = range
        self.history = history
        self.cookies = cookies
        self.cache = cache
    }

    public var isEmpty: Bool { !history && !cookies && !cache }

    public var toast: String? {
        guard !isEmpty else { return nil }
        let kinds = (history ? ["history"] : []) + (cookies ? ["cookies", "site data"] : []) + (cache ? ["cached files"] : [])
        return "Deleted \(range.span) \(Prose.and(kinds))"
    }

    // Spaces can share a profile, so the dialog names every Space the delete reaches, the shown one first.
    public static func scope(_ spaces: [String]) -> String {
        spaces.count > 1 ? "Deletes from \(Prose.and(spaces)), which share a profile." : "Deletes from \(Prose.and(spaces))."
    }
}
