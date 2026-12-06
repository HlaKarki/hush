import Foundation

// One page a Space's browser held at a quit, in the browser's order. A page that was no tab, like a Peek's, has no tab id.
public struct SessionPage: Codable, Equatable, Sendable {
    public var tab: String?
    public var url: String

    public init(tab: String?, url: String) {
        self.tab = tab
        self.url = url
    }
}

// The engine's id for a Space's closed window, which brings its tabs back with their history after a relaunch.
public struct SavedSession: Codable, Equatable, Sendable {
    public var window: Int
    public var pages: [SessionPage]

    public init(window: Int, pages: [SessionPage]) {
        self.window = window
        self.pages = pages
    }
}

public enum SessionMatch {
    // The engine restores pages with new ids, so each one finds its tab by its place and address at the quit.
    // A page whose tab left the list or moved to another address gets nil, and no tab takes two pages.
    public static func tabs(saved: [SessionPage], restored: [String], tabs: [String: String]) -> [String?] {
        var entry = [Int?](repeating: nil, count: restored.count)
        var used = Set<Int>()
        for (index, url) in restored.enumerated() where index < saved.count && saved[index].url == url {
            entry[index] = index
            used.insert(index)
        }
        for (index, url) in restored.enumerated() where entry[index] == nil {
            guard let found = saved.indices.first(where: { !used.contains($0) && saved[$0].url == url }) else { continue }
            entry[index] = found
            used.insert(found)
        }
        return zip(entry, restored).map { at, url in
            guard let at, let tab = saved[at].tab, tabs[tab] == url else { return nil }
            return tab
        }
    }
}
