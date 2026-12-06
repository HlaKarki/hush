// Arc's sidebar swipe: two fingers sideways move the tab list with them, and a mouse's sideways wheel moves one Space over per spin.
public struct SpaceSwipe: Sendable {
    public enum Phase: Sendable { case began, changed, ended, cancelled, other }

    public enum Event: Equatable, Sendable {
        // Not the swipe's, so the list scrolls on it.
        case pass
        // Travel counts from where the fingers started, negative to the left. Step is the one Reduce Motion takes, once per gesture.
        case track(travel: Double, step: Int?)
        case lift(travel: Double, velocity: Double)
        case cancel
    }

    static let lockAfter = 6.0
    static let stepAfter = 50.0
    static let velocityWindow = 0.1
    static let restBeforeLift = 0.05

    private var dx = 0.0
    private var dy = 0.0
    private var sideways: Bool?
    private var stepped = false
    private var moves: [(time: Double, travel: Double)] = []

    public init() {}

    public mutating func feed(_ phase: Phase, dx moveX: Double, dy moveY: Double, at time: Double) -> Event {
        switch phase {
        case .other:
            return .pass
        case .ended, .cancelled:
            let tracked = sideways == true
            let travel = dx
            let velocity = velocity(liftedAt: time)
            self = SpaceSwipe()
            guard tracked else { return .pass }
            return phase == .ended ? .lift(travel: travel, velocity: velocity) : .cancel
        case .began, .changed:
            if phase == .began { self = SpaceSwipe() }
            dx += moveX
            dy += moveY
            moves.append((time, dx))
            if moves.count > 64 { moves.removeFirst(moves.count - 64) }
            // A vertical scroll drifts sideways a little, so the gesture picks its axis once and keeps it.
            if sideways == nil, abs(dx) + abs(dy) >= Self.lockAfter { sideways = abs(dx) > abs(dy) * 2 }
            guard sideways == true else { return .pass }
            guard !stepped, abs(dx) >= Self.stepAfter else { return .track(travel: dx, step: nil) }
            stepped = true
            return .track(travel: dx, step: dx < 0 ? 1 : -1)
        }
    }

    // The trackpad sends nothing while the fingers rest, so a lift that comes well after the last move means they stopped.
    private func velocity(liftedAt time: Double) -> Double {
        guard let last = moves.last, time - last.time < Self.restBeforeLift else { return 0 }
        let start = moves.last { $0.time <= last.time - Self.velocityWindow } ?? moves[0]
        guard last.time > start.time else { return 0 }
        return (last.travel - start.travel) / (last.time - start.time)
    }

    // Past the last Space the list stretches less the further the fingers go, as a scroll view does past its end.
    public static func shown(travel: Double, width: Double, canGo: Bool) -> Double {
        guard !canGo else { return travel }
        guard width > 0, travel != 0 else { return 0 }
        let stretch = abs(travel) * 0.55 / width
        return (1 - 1 / (stretch + 1)) * width * (travel < 0 ? -1 : 1)
    }

    // A flick carries the list on after the lift, so the lift counts where 0.2 s of that speed would take it.
    public static func commits(travel: Double, velocity: Double, width: Double, canGo: Bool) -> Bool {
        guard canGo, travel != 0 else { return false }
        let projected = travel + velocity * 0.2
        return projected * travel > 0 && abs(projected) >= width / 2
    }

    // CASpringAnimation counts its initial velocity in distances per second, and a spring with no bounce overshoots past 2π over its response.
    public static func springVelocity(_ velocity: Double, from shown: Double, to rest: Double, response: Double) -> Double {
        let distance = rest - shown
        guard abs(distance) >= 0.5 else { return 0 }
        return min(velocity / distance, 2 * .pi / response)
    }

    static let wheelQuiet = 0.35
    private var lastWheel = -Double.infinity

    // A mouse wheel has no gesture to end, so a pause of wheelQuiet seconds ends a spin and the next spin steps again.
    // dx is the scroll's own delta, so the step goes where a sideways scroll would move a page, natural scrolling too.
    public mutating func wheel(dx: Double, dy: Double, at time: Double) -> (claimed: Bool, step: Int?) {
        guard dx != 0, abs(dx) > abs(dy) else { return (false, nil) }
        defer { lastWheel = time }
        guard time - lastWheel > Self.wheelQuiet else { return (true, nil) }
        return (true, dx < 0 ? 1 : -1)
    }
}
