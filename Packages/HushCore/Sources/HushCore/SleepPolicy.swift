import Foundation

// How long a hidden tab stays awake before TabSleep frees its renderer.
public enum SleepPolicy {
    public enum Kind: Sendable { case kept, open }
    public enum Pressure: String, Sendable {
        case normal, warning, critical

        // The kernel's bits, the same in an event and in kern.memorystatus_vm_pressure_level.
        public init(bits: UInt) { self = bits & 4 != 0 ? .critical : bits & 2 != 0 ? .warning : .normal }
    }

    // macOS can sit at warning for days on a full Mac, so a kept tab still gets an hour there.
    public static func limit(kind: Kind, pressure: Pressure, override: TimeInterval?) -> TimeInterval {
        let limit: TimeInterval
        switch pressure {
        case .normal: limit = kind == .kept ? 4 * 3600 : 3600
        case .warning: limit = kind == .kept ? 3600 : 600
        case .critical: limit = kind == .kept ? 600 : 60
        }
        guard let override else { return limit }
        return pressure == .normal ? override : min(override, limit)
    }

    public static func remaining(limit: TimeInterval, hiddenFor: TimeInterval) -> TimeInterval {
        max(0, limit - hiddenFor)
    }

    // A tab the engine refuses to sleep gets asked again soon, since a four hour wait would leave a quiet tab awake for hours.
    public static func retry(limit: TimeInterval) -> TimeInterval { min(limit, 600) }
}
