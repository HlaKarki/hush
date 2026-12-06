// The tabs a Space or the window showed, most recent first, for Arc's Ctrl+Tab switcher. It lasts the session only.
public struct RecentTabs: Sendable {
    static let keep = 20

    private var ids: [String] = []

    public init() {}

    public mutating func visit(_ id: String) {
        ids.removeAll { $0 == id }
        ids.insert(id, at: 0)
        if ids.count > Self.keep { ids.removeLast() }
    }

    // Tabs not shown since launch follow in sidebar order, so a fresh session still has a list.
    // Another Space's tabs go in others, so they list only once seen and never crowd out the Space in front.
    public func order(of all: [String], seenOnly others: [String] = [], limit: Int) -> [String] {
        let listed = Set(all).union(others)
        let seen = ids.filter { listed.contains($0) }
        let rest = all.filter { !seen.contains($0) }
        return Array((seen + rest).prefix(limit))
    }
}

// One Ctrl+Tab switch, from the first press until Ctrl comes up.
public struct TabSwitcher: Sendable, Equatable {
    public let ids: [String]
    public private(set) var selected: Int

    // The first press already moves, so a quick Ctrl+Tab goes back to the last tab.
    // A Space with no tab showing has no current tab in the list, so there the first press picks the first row.
    public init?(_ ids: [String], back: Bool, onCurrent: Bool = true) {
        guard ids.count > (onCurrent ? 1 : 0) else { return nil }
        self.ids = ids
        selected = back ? ids.count - 1 : (onCurrent ? 1 : 0)
    }

    public var choice: String { ids[selected] }

    public mutating func step(back: Bool) {
        selected = (selected + (back ? ids.count - 1 : 1)) % ids.count
    }
}
