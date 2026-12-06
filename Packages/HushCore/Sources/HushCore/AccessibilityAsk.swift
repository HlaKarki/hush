// Homerow and other assistive apps ask for the page tree through either of two app attributes. Window managers flip
// AXEnhancedUserInterface off for a moment while they move a window, so the tree stays on while either is set.
public struct AccessibilityAsk: Sendable {
    static let names: Set<String> = ["AXManualAccessibility", "AXEnhancedUserInterface"]

    private var asked: Set<String> = []

    public init() {}

    public var on: Bool { !asked.isEmpty }

    // Answers the new state only when it flips.
    public mutating func set(_ name: String, _ value: Bool) -> Bool? {
        guard Self.names.contains(name) else { return nil }
        let was = on
        if value { asked.insert(name) } else { asked.remove(name) }
        return on == was ? nil : on
    }
}
