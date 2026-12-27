// The docked sidebar and the Ask Claude panel resize the page as they move, so their place at each frame is worked out here.
public enum DockMotion {
    public static let showTime = 0.2
    public static let hideTime = 0.15
    // Dia's own toggle moves at a near even speed and eases only at its end, which this gentle ease out follows.
    public static let curve = Curve(0.25, 0.46, 0.45, 0.94)
    public static let gap = 8.0

    public struct Curve: Equatable, Sendable {
        let x1, y1, x2, y2: Double

        public init(_ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double) {
            (self.x1, self.y1, self.x2, self.y2) = (x1, y1, x2, y2)
        }

        private func along(_ a: Double, _ b: Double, _ t: Double) -> Double {
            let rest = 1 - t
            return 3 * rest * rest * t * a + 3 * rest * t * t * b + t * t * t
        }

        public func value(_ x: Double) -> Double {
            if x <= 0 { return 0 }
            if x >= 1 { return 1 }
            // The curve's x only grows with t for control points inside 0...1, so halving the range finds t.
            var low = 0.0, high = 1.0
            for _ in 0..<40 {
                let middle = (low + high) / 2
                if along(x1, x2, middle) < x { low = middle } else { high = middle }
            }
            return along(y1, y2, (low + high) / 2)
        }
    }

    // One move of the shown share, where 0 is hidden and 1 is shown. A move from mid-way takes its share of the full time.
    public struct Run: Equatable, Sendable {
        public let from, to, start, duration: Double
        let curve: Curve

        public init(from: Double, to: Double, start: Double, full: Double, curve: Curve = DockMotion.curve) {
            (self.from, self.to, self.start, self.curve) = (from, to, start, curve)
            duration = full * abs(to - from)
        }

        public func ended(at time: Double) -> Bool { time - start >= duration }

        public func shown(at time: Double) -> Double {
            if ended(at: time) { return to }
            if time <= start { return from }
            return from + (to - from) * curve.value((time - start) / duration)
        }
    }

    // The toolbar keeps `lights` of the traffic lights' room clear, so its buttons glide out from under them as the sidebar leaves.
    public static func sidebar(shown: Double, width: Double) -> (leading: Double, gap: Double, lights: Double) {
        (-(1 - shown) * width, gap * (1 - shown), 1 - shown)
    }

    // The card's distance from the window's right edge.
    public static func panel(shown: Double, width: Double) -> Double {
        gap + shown * (width + gap)
    }
}
