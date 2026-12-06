import Foundation

public enum EmptyTab {
    public static let recentLimit = 5
    public static let tileLimit = 12

    public enum Kind: String, Sendable { case closed, archived }

    public struct Page: Equatable, Sendable {
        public var id: String
        public var title: String
        public var site: String
        public var url: String
        public var kind: Kind
    }

    // Closed tabs come newest first and archived ones after, so the first row is the tab Cmd+Shift+T reopens.
    public static func recent(closed: [Tab], archived: [Tab], limit: Int = recentLimit) -> [Page] {
        var seen = Set<Substring>()
        var pages: [Page] = []
        for (tab, kind) in closed.map({ ($0, Kind.closed) }) + archived.map({ ($0, Kind.archived) }) {
            let url = tab.url.trimmingCharacters(in: .whitespaces)
            guard pages.count < limit, !url.isEmpty, url != "about:blank", seen.insert(CommandRows.page(url)).inserted else { continue }
            let title = HistoryLabel.text(title: tab.title, url: url)
            pages.append(Page(id: tab.id, title: title, site: CommandRows.host(of: url, title: title), url: url, kind: kind))
        }
        return pages
    }
}
