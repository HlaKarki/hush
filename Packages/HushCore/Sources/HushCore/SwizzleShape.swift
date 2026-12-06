// A swizzle takes a method only when its arguments have the kinds it was written for, so a changed signature can't reach a wrong call.
public enum SwizzleShape {
    public enum Kind: Equatable, Sendable { case object, rect, other }

    // A block reads as @? and a class as its quoted name, and the SDK can name a rect CGRect or _NSRect, so each argument compares by kind.
    public static func kind(_ encoding: String) -> Kind {
        if encoding.hasPrefix("@") { return .object }
        let name = encoding.hasPrefix("{") ? String(encoding.dropFirst().prefix { $0 != "=" }) : ""
        return ["CGRect", "_NSRect", "NSRect"].contains(name) ? .rect : .other
    }

    // A test instance must cover every path, so a shape it can't take or a method that's gone fails the run there and only logs for the user.
    public static func mismatch(_ name: String, encodings: [String]?, expected: [Kind], testing: Bool) -> String? {
        guard let encodings else {
            return testing ? "FAIL webkit: \(name) is gone here, so a renamed path could reach the Mac's own panel unguarded"
                : "webkit: \(name) is gone here, so Hush has nothing of it to guard"
        }
        guard encodings.map(kind) != expected else { return nil }
        return testing ? "FAIL webkit: \(name) takes other arguments here, so Hush can't keep it off the Mac's own panel"
            : "webkit: \(name) takes other arguments here, so Hush leaves it alone"
    }
}
