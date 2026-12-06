import Foundation

// The page's times count from its own start, which sits within a few ms of the load's start, so they read as the load's ms.
public struct PageReading: Sendable, Equatable {
    public var timing: TraceEntry.PageTiming?
    public var paint: Double?

    public static let wait = 1000.0
    // A document back from the back and forward cache keeps its first load's entries, so a page older than the load by more than this tells nothing.
    static let drift = 1000.0

    // `age` is the load's ms when the answer came, `waited` the ms the read took, `committed` the load's ms at its commit and `crossed` whether it committed on another origin than it started on.
    // The page's clock counts whole ms and Hush hears of a commit after the page made it, so a paint never sits before the commit.
    public init(_ answer: Any?, age: Double, waited: Double, committed: Double? = nil, crossed: Bool = false) {
        guard waited <= Self.wait, let answer = answer as? [String: Any], let now = Self.number(answer["now"]), now <= age + Self.drift else { return }
        let positive = { (key: String) in Self.number(answer[key]).flatMap { $0 > 0 ? $0 : nil } }
        paint = positive("paint").map { max($0, committed ?? 0) }
        guard let request = Self.number(answer["requestStart"]) else { return }
        let response = Self.number(answer["responseStart"])
        let kind = (answer["type"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        // A redirect to another origin makes the page zero its request and response marks, so on a load that crossed, a response that ended with no start is a hidden split.
        if crossed, request == 0, response == 0, positive("responseEnd") != nil {
            timing = TraceEntry.PageTiming(dom: positive("dom"), loaded: positive("loaded"), kind: kind, hidden: true)
            return
        }
        let redirects = Self.number(answer["redirectStart"]).flatMap { start in
            positive("redirectEnd").flatMap { end in start >= 0 && start <= end && end <= request ? end - start : nil }
        }
        let server = response.flatMap { $0 >= request ? $0 - request : nil }
        timing = TraceEntry.PageTiming(before: request - (redirects ?? 0), server: server, dom: positive("dom"), loaded: positive("loaded"), kind: kind,
                                       redirects: redirects)
    }

    private static func number(_ value: Any?) -> Double? {
        (value as? NSNumber).map(\.doubleValue) ?? value as? Double
    }
}
