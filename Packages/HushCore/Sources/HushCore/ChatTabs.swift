import Foundation

// A tab the user added to a chat, with how it read when it was added, so its chip can draw before the tab loads.
public struct ChatTab: Codable, Equatable, Sendable {
    public let tab: String
    public var title: String
    public var site: String?

    public init(tab: String, title: String, site: String?) {
        self.tab = tab
        self.title = title
        self.site = site
    }
}

public enum ChatTabs {
    // The chat's own tab counts, so a chat asked on a tab takes 7 more.
    public static let limit = 8

    // left counts only the tabs the limit kept out, so a tab the chat already holds never shows in the toast.
    public static func adding(_ new: [ChatTab], to held: [ChatTab], own: String?, limit: Int = limit)
        -> (tabs: [ChatTab], added: Int, left: Int) {
        var tabs = held
        var seen = Set(held.map(\.tab))
        if let own { seen.insert(own) }
        let room = limit - (own == nil ? 0 : 1)
        var added = 0, left = 0
        for tab in new where seen.insert(tab.tab).inserted {
            if tabs.count < room {
                tabs.append(tab)
                added += 1
            } else {
                left += 1
            }
        }
        return (tabs, added, left)
    }

    public static func removing(_ id: String, from tabs: [ChatTab]) -> [ChatTab] { tabs.filter { $0.tab != id } }

    public static func keeping(_ tabs: [ChatTab], open: Set<String>) -> [ChatTab] { tabs.filter { open.contains($0.tab) } }

    public static func note(added: Int, left: Int, limit: Int = limit) -> String? {
        guard left > 0 else { return nil }
        if added == 0 { return "A chat holds up to \(limit) tabs" }
        return added == 1 ? "Added 1 of \(1 + left) tabs" : "Added the first \(added) of \(added + left) tabs"
    }
}
