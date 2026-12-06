public struct StallClock: Sendable {
    public enum Point: Sendable { case entry, exit, timers, sources, drawing, sleeps, woke }

    public private(set) var awake = 0.0
    private var run: (since: Double, at: Double, point: Point)?

    public init() {}

    public var last: Double { run?.at ?? 0 }

    public func wakes(at point: Point) -> Bool { point != .sleeps && (run == nil || point == .woke) }

    public static func sampleDue(after taken: Int) -> Double {
        taken < TraceLimits.samples ? Double(taken + 1) * TraceLimits.sampleEvery : Double(taken - TraceLimits.samples + 1)
    }

    public mutating func pass(_ point: Point, at now: Double) -> (began: Double, ms: Double, phase: TraceEntry.Phase)? {
        guard let run else {
            if point != .sleeps { self.run = (now, now, point) }
            return nil
        }
        if point == .woke {
            awake += run.at - run.since
            self.run = (now, now, point)
            return nil
        }
        let gap = now - run.at < TraceLimits.stall
            ? nil : (began: run.at, ms: (now - run.at) * 1000, phase: Self.phase(from: run.point, to: point))
        if point == .sleeps {
            awake += now - run.since
            self.run = nil
        } else {
            self.run = (run.since, now, point)
        }
        return gap
    }

    private static func phase(from began: Point, to ended: Point) -> TraceEntry.Phase {
        switch (began, ended) {
        case (.drawing, .sleeps): .drawing
        case (.exit, .entry), (.exit, .sleeps): .events
        default: .work
        }
    }
}
