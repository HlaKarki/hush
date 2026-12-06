public struct LateInputs: Sendable {
    private var lastHandled = -Double.infinity

    public init() {}

    public mutating func late(made: Double, handled now: Double) -> Double? {
        guard let ms = HiccupReport.lateMs(made: made, handled: now) else { return nil }
        defer { lastHandled = now }
        return made > lastHandled ? ms : nil
    }
}
