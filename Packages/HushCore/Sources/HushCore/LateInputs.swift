public struct LateInputs: Sendable {
    private var handled = -Double.infinity

    public init() {}

    // A queue that drains after a stall hands over its inputs oldest first, so the first of a backlog waited longest and only it answers.
    public mutating func late(made: Double, handled now: Double) -> Double? {
        guard let ms = HiccupReport.lateMs(made: made, handled: now) else { return nil }
        defer { handled = now }
        return made > handled ? ms : nil
    }
}
