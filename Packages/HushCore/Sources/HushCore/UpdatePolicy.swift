// A restart reloads every page and ends whatever runs in Hush, so a waiting build goes in only when nothing would be lost
// and the user isn't there to see it.
public enum UpdatePolicy {
    public enum Relaunch: String, Sendable {
        case front, background, hidden, none
    }

    public enum Decision: Equatable, Sendable {
        case apply(Relaunch)
        case wait(String)
    }

    public struct Presence: Sendable {
        public var active: Bool
        public var shown: Bool
        public var unseenFor: Double
        public var idleFor: Double

        public init(active: Bool, shown: Bool, unseenFor: Double, idleFor: Double) {
            self.active = active
            self.shown = shown
            self.unseenFor = unseenFor
            self.idleFor = idleFor
        }
    }

    static let unseen = 60.0
    // A window on screen may have the user reading it with no input, so it waits much longer than one nobody can see.
    static let away = 900.0
    // Hush can't see whether typed text was sent, so text typed into a page that is still open counts as unsaved for an hour.
    static let typedKeeps = 3600.0

    public static func decide(busy: [String], typedAgo: Double? = nil, _ presence: Presence) -> Decision {
        if let reason = busy.first { return .wait(reason) }
        if let typedAgo, typedAgo < typedKeeps { return .wait("text was typed into a page") }
        if presence.active {
            return presence.idleFor >= away ? .apply(.front) : .wait("the user is using the Mac")
        }
        if presence.shown {
            return presence.idleFor >= away ? .apply(.background) : .wait("the user is using the Mac")
        }
        if presence.unseenFor >= unseen || presence.idleFor >= away { return .apply(.hidden) }
        return .wait("the user is using the Mac")
    }
}
