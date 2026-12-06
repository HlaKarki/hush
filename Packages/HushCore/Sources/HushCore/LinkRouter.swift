import Foundation

public enum LinkRouter {
    public static func space(for url: URL, in spaces: [Space], current: String) -> String {
        matched(url, in: spaces, current: current) ?? current
    }

    // The longest matching site wins and the current Space wins a tie, so two Spaces can share a site without links
    // bouncing between them.
    public static func matched(_ url: URL, in spaces: [Space], current: String) -> String? {
        guard let host = url.host()?.lowercased(), !host.isEmpty else { return nil }
        func longest(_ space: Space) -> Int {
            space.sites.map { site in
                var site = site.trimmingCharacters(in: .whitespaces).lowercased()
                if site.hasPrefix("*.") { site.removeFirst(2) }
                return !site.isEmpty && (host == site || host.hasSuffix("." + site)) ? site.count : 0
            }.max() ?? 0
        }
        var winner: (id: String, length: Int)?
        for space in spaces {
            let length = longest(space)
            guard length > 0 else { continue }
            if let best = winner, length < best.length || (length == best.length && space.id != current) { continue }
            winner = (space.id, length)
        }
        return winner?.id
    }
}
