import Foundation

// How often each command ran per day, kept on this Mac only, so Claude can see which parts of Hush the user actually uses.
public struct UsageCounts: Codable, Equatable, Sendable {
    public static let keep = 90

    public private(set) var days: [String: [String: Int]] = [:]

    public init() {}

    // Days are yyyy-MM-dd, so the text order is the date order.
    public mutating func add(_ name: String, day: String, keep: Int = UsageCounts.keep) {
        days[day, default: [:]][name, default: 0] += 1
        let old = days.keys.sorted().dropLast(keep)
        for day in old { days[day] = nil }
    }
}
