import Foundation

// A Space's sites as the user types them in one field. LinkRouter matches hosts only, so anything past the host drops.
public enum SiteList {
    public static func parse(_ text: String) -> [String] {
        var sites: [String] = []
        for word in text.split(whereSeparator: { $0 == "," || $0.isWhitespace }) {
            var site = word.lowercased()
            if let scheme = site.range(of: "://") { site = String(site[scheme.upperBound...]) }
            if let end = site.firstIndex(where: { "/?#:".contains($0) }) { site = String(site[..<end]) }
            for prefix in ["*.", "www."] where site.hasPrefix(prefix) { site.removeFirst(prefix.count) }
            if !site.isEmpty, !sites.contains(site) { sites.append(site) }
        }
        return sites
    }

    public static func text(_ sites: [String]) -> String { sites.joined(separator: ", ") }

    // Always Open gives a site to one Space, so the same site leaves every other Space.
    public static func claim(_ text: String, for id: String, in spaces: [Space]) -> [Space] {
        guard let site = parse(text).first else { return spaces }
        return spaces.map { space in
            var space = space
            let same = { (other: String) in parse(other).first == site }
            if space.id != id {
                space.sites.removeAll(where: same)
            } else if !space.sites.contains(where: same) {
                space.sites.append(site)
            }
            return space
        }
    }
}
