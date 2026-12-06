public struct StallClock: Sendable {
    public enum Point: Sendable { case entry, exit, timers, sources, drawing, sleeps, woke }

    public private(set) var awake = 0.0
    private var run: (since: Double, at: Double, point: Point)?

    public init() {}

    public var last: Double { run?.at ?? 0 }

    public mutating func pass(_ point: Point, at now: Double) -> (began: Double, ms: Double, phase: TraceEntry.Phase)? {
        guard let run else {
            if point != .sleeps { self.run = (now, now, point) }
            return nil
        }
        // A wake with no sleep seen means the thread slept in a run loop mode nobody watched, so only the time up to the last point counts as awake.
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
