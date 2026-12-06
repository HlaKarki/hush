import CoreGraphics

// Chromium's history swiper (chrome_render_widget_host_view_mac_history_swiper.mm), so a swipe back or forward on WebKit
// commits where it does in Chromium. Positions are the fingers' average on the trackpad, from 0 to 1 across it.
public struct HistorySwipe: Sendable {
    public enum Direction: Sendable { case back, forward }
    public enum State: Sendable { case pending, potential, tracking, cancelled, completed }

    // The fingers' travel that goes back or forward, as a share of the trackpad's width.
    public static let threshold: CGFloat = 0.08
    // The travel past which the page no longer gets the scroll.
    static let consume: CGFloat = 0.01
    static let vertical: CGFloat = 0.24
    static let verticalLower: CGFloat = 0.01

    public private(set) var state = State.cancelled
    public private(set) var direction: Direction?
    private var start = CGPoint.zero
    private var current = CGPoint.zero
    private var totalY: CGFloat = 0
    private var inverted = false

    public init() {}

    public mutating func begin(at point: CGPoint) {
        state = .pending
        direction = nil
        start = point
        current = point
        totalY = 0
        inverted = false
    }

    public mutating func move(to point: CGPoint) {
        guard [.pending, .potential, .tracking].contains(state) else { return }
        totalY += abs(point.y - current.y)
        current = point
        if cancels {
            state = .cancelled
            return
        }
        if state == .potential, abs(current.x - start.x) > Self.consume { state = .tracking }
    }

    // A gesture that turns out more vertical than sideways was a scroll, so it never goes back.
    private var cancels: Bool {
        let x = abs(current.x - start.x)
        return totalY > 2 * x || (totalY * 1.3 > x && totalY > Self.verticalLower) || totalY > Self.vertical
    }

    // Each scroll of the gesture, past its momentum. Answers whether the page must not get it.
    // `inverted` is natural scrolling, where fingers moving right go back, and `can` says whether the page can go that way
    // from its edge, which stands in for Chromium's check that the page left the scroll unused.
    public mutating func scroll(deltaY: CGFloat, inverted: Bool, can: (Direction) -> Bool) -> Bool {
        if state == .pending {
            let x = current.x - start.x
            guard abs(x) >= 0.001 else { return false }
            let right = (x > 0) != inverted
            let way: Direction = right ? .forward : .back
            guard can(way) else { return false }
            direction = way
            self.inverted = inverted
            state = .potential
        }
        switch state {
        case .pending, .cancelled: return false
        case .tracking, .completed: return true
        case .potential: return deltaY == 0
        }
    }

    // How far the arrow has come in, from 0 to 1, and whether lifting now goes.
    public var progress: (amount: CGFloat, finished: Bool) {
        var amount = (current.x - start.x) / Self.threshold
        if direction == .back { amount *= -1 }
        if inverted { amount *= -1 }
        return (min(max(amount, 0), 1), amount >= 1)
    }

    // The arrow shows from the moment the direction is known until the gesture ends.
    public var shows: Bool { state == .potential || state == .tracking }

    // The fingers lifted, so the gesture answers where it goes, if anywhere.
    public mutating func end() -> Direction? {
        guard shows else {
            if state != .cancelled { state = .completed }
            return nil
        }
        let way = progress.finished ? direction : nil
        state = .completed
        return way
    }

    public mutating func cancel() { state = .cancelled }
}
