// The window's one row of favorite tiles. Each favorite still lives in its own Space's list, so this only keeps their order.
public enum WindowFavorites {
    // A favorite made since the order was saved has no place in it yet, so it follows the saved ones in Space order.
    public static func arranged(bySpace: [[String]], saved: [String]) -> [String] {
        let live = Set(bySpace.joined())
        var seen = Set<String>()
        return (saved.filter(live.contains) + bySpace.joined()).filter { seen.insert($0).inserted }
    }

    // The index counts after the tile leaves its old place, as a move inside a Space's list does.
    public static func placing(_ id: String, at index: Int, in shown: [String]) -> [String] {
        var order = shown.filter { $0 != id }
        order.insert(id, at: min(max(index, 0), order.count))
        return order
    }

    // A Space's own list keeps its favorites in the window's order, so a tile's place there counts only that Space's tiles before it.
    public static func place(of id: String, in order: [String], among own: Set<String>) -> Int {
        order.prefix { $0 != id }.filter(own.contains).count
    }

    // The tiles sit above the Space's rows, so the caller hands both in sidebar order and the keys wrap at the ends.
    public static func step(from id: String?, by offset: Int, in all: [String]) -> String? {
        guard !all.isEmpty else { return nil }
        guard let id, let index = all.firstIndex(of: id) else { return all[0] }
        return all[((index + offset) % all.count + all.count) % all.count]
    }
}
