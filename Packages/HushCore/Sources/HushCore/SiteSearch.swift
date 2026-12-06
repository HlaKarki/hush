import Foundation

// One entry in a profile's search engine list: a site the command bar can search after Tab.
public struct SearchSite: Equatable, Sendable {
    public var name: String
    public var keyword: String
    // A template can come with {searchTerms} percent-encoded, and the settings page writes %s.
    public var template: String

    public init(name: String, keyword: String, template: String) {
        self.name = name
        self.keyword = keyword
        self.template = template
    }
}

public enum SiteSearch {
    // Raise it when the starters change, so every Space gets the new ones once.
    public static let seedVersion = 1

    public static let starters = [
        SearchSite(name: "YouTube", keyword: "youtube.com", template: "https://www.youtube.com/results?search_query=%s"),
        SearchSite(name: "GitHub", keyword: "github.com", template: "https://github.com/search?q=%s"),
        SearchSite(name: "Wikipedia", keyword: "wikipedia.org", template: "https://en.wikipedia.org/w/index.php?search=%s"),
        SearchSite(name: "Amazon", keyword: "amazon.com", template: "https://www.amazon.com/s?k=%s"),
        SearchSite(name: "X", keyword: "x.com", template: "https://x.com/search?q=%s"),
        SearchSite(name: "Reddit", keyword: "reddit.com", template: "https://www.reddit.com/search/?q=%s"),
        SearchSite(name: "Google Maps", keyword: "maps.google.com", template: "https://www.google.com/maps/search/%s"),
        SearchSite(name: "Google Drive", keyword: "drive.google.com", template: "https://drive.google.com/drive/search?q=%s"),
    ]

    public static func seeds(have: [SearchSite]) -> [SearchSite] {
        let taken = Set(have.map { $0.keyword.lowercased() })
        return starters.filter { !taken.contains($0.keyword.lowercased()) }
    }

    // A whole first label wins at any length, so "x" finds x.com, but a prefix needs 2 letters before it counts.
    public static func match(_ text: String, in sites: [SearchSite]) -> SearchSite? {
        let typed = text.trimmingCharacters(in: .whitespaces).lowercased()
        guard !typed.isEmpty, !typed.contains(where: \.isWhitespace) else { return nil }
        let ranked = sites.enumerated().compactMap { offset, site -> (rank: Int, length: Int, offset: Int, site: SearchSite)? in
            guard url(for: "q", on: site) != nil else { return nil }
            let keyword = bare(site.keyword)
            let label = keyword.split(separator: ".").first.map(String.init) ?? keyword
            let name = site.name.lowercased()
            let rank: Int
            if typed == label || typed == keyword {
                rank = 0
            } else if typed.count < 2 {
                return nil
            } else if keyword.hasPrefix(typed) {
                rank = 1
            } else if name.hasPrefix(typed) {
                rank = 2
            } else if name.split(whereSeparator: \.isWhitespace).contains(where: { $0.hasPrefix(typed) }) {
                rank = 3
            } else {
                return nil
            }
            return (rank, keyword.count, offset, site)
        }
        return ranked.min { ($0.rank, $0.length, $0.offset) < ($1.rank, $1.length, $1.offset) }?.site
    }

    // Chromium escapes a query this way, with spaces as +, so the URL matches the one its own keyword search makes.
    public static func url(for query: String, on site: SearchSite) -> URL? {
        let text = query.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        let template = site.template.replacingOccurrences(of: "%7BsearchTerms%7D", with: "{searchTerms}")
            .replacingOccurrences(of: "%s", with: "{searchTerms}")
        guard template.contains("{searchTerms}") else { return nil }
        let rest = template.replacingOccurrences(of: "{searchTerms}", with: "")
        guard !rest.contains("{"), !rest.contains("}"), !rest.uppercased().contains("%7B") else { return nil }
        guard let escaped = text.addingPercentEncoding(withAllowedCharacters: unescaped) else { return nil }
        return URL(string: template.replacingOccurrences(of: "{searchTerms}", with: escaped.replacingOccurrences(of: "%20", with: "+")))
    }

    private static let unescaped = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.!~*'()")

    private static func bare(_ keyword: String) -> String {
        let lower = keyword.lowercased()
        return lower.hasPrefix("www.") ? String(lower.dropFirst(4)) : lower
    }
}
