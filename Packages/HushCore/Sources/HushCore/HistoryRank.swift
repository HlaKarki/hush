import Foundation

public struct VisitedPage: Equatable, Sendable, Codable {
    public var url: String
    public var title: String
    public var visits: Int
    public var typed: Int
    public var last: Date

    public init(url: String, title: String, visits: Int, typed: Int, last: Date) {
        self.url = url
        self.title = title
        self.visits = visits
        self.typed = typed
        self.last = last
    }
}

// A WebKit profile keeps its own history, so the command bar ranks it the way Chromium's history provider does: each typed word
// starts a word of the address or the title, and a page the user typed, visited often or saw lately comes first.
public enum HistoryRank {
    public struct Match: Equatable, Sendable {
        public var url: String
        public var title: String
        public var relevance: Int
    }

    public struct Fill: Equatable, Sendable {
        public var url: String
        public var title: String
        public var rest: String

        public init(url: String, title: String, rest: String) {
            self.url = url
            self.title = title
            self.rest = rest
        }
    }

    public static let limit = 6

    // Relevance runs from 600 to 1399, under a fill's 1500, so a strong page tops the search suggestions and a weak one sits under them.
    public static func matches(_ text: String, in pages: [VisitedPage], now: Date, limit: Int = limit) -> [Match] {
        let words = text.lowercased().split(whereSeparator: \.isWhitespace).map { bare(String($0)) }.filter { !$0.isEmpty }
        guard !words.isEmpty else { return [] }
        let found = pages.compactMap { page -> (match: Match, last: Date)? in
            guard let topic = topicality(words, page) else { return nil }
            let score = relevance(topic * frequency(page, now: now))
            return (Match(url: page.url, title: page.title, relevance: score), page.last)
        }
        return found.sorted { ($0.match.relevance, $0.last, $1.match.url) > ($1.match.relevance, $1.last, $0.match.url) }
            .prefix(limit).map(\.match)
    }

    // Chromium's history provider sums its last 10 visits, a typed one worth 1.5, each weighed by its age, and multiplies by the
    // visit count. A WebKit profile keeps only counts and the last visit, so every visit takes the last one's age and the typed share.
    private static func frequency(_ page: VisitedPage, now: Date) -> Double {
        let visits = Double(min(max(page.visits, page.typed, 1), 10))
        let typedShare = min(1, Double(page.typed) / Double(max(page.visits, page.typed, 1)))
        let days = max(0, now.timeIntervalSince(page.last) / 86_400)
        return visits * visits * (1 + 0.5 * typedShare) * recency(days) / 10
    }

    // Chromium's curve: full weight for 4 days, then 0.7 at 14, 0.5 at 31, 0.3 at 90 and 0.1 from a year on.
    private static func recency(_ days: Double) -> Double {
        between(days, [(4, 1), (14, 0.7), (31, 0.5), (90, 0.3), (365, 0.1)])
    }

    // Topicality times frequency tops out at 15, and most pages the user visits now and then land between 0.05 and 1.5.
    private static func relevance(_ score: Double) -> Int {
        Int(between(score, [(0, 600), (0.05, 800), (0.5, 1100), (1.5, 1300), (15, 1399)]).rounded())
    }

    // Linear between the points, and flat past either end.
    private static func between(_ x: Double, _ points: [(Double, Double)]) -> Double {
        guard let first = points.first, let last = points.last else { return 0 }
        if x <= first.0 { return first.1 }
        for (a, b) in zip(points, points.dropFirst()) where x <= b.0 {
            return a.1 + (b.1 - a.1) * (x - a.0) / (b.0 - a.0)
        }
        return last.1
    }

    // Chromium fills in the rest of an address only for one the user typed twice, or a bare host typed once, so WebKit's fill keeps that rule.
    public static func fill(_ text: String, in pages: [VisitedPage]) -> Fill? {
        let typed = text.lowercased()
        guard !typed.isEmpty, !typed.contains(where: \.isWhitespace) else { return nil }
        let found = pages.compactMap { page -> (page: VisitedPage, rest: String)? in
            guard page.typed > 0 else { return nil }
            var shown = String(shownAddress(page.url))
            // Parsing every typed page's URL cost more than the rest of the fill, so the cheap prefix check goes first.
            guard shown.lowercased().hasPrefix(typed), let url = URL(string: page.url), url.host() != nil else { return nil }
            let bare = (url.path().isEmpty || url.path() == "/") && url.query == nil
            guard page.typed >= (bare ? 1 : 2) else { return nil }
            if bare, shown.hasSuffix("/") { shown.removeLast() }
            guard shown.count > typed.count, shown.lowercased().hasPrefix(typed) else { return nil }
            return (page, String(shown.dropFirst(typed.count)))
        }
        guard let best = found.max(by: { ($0.page.typed, $0.page.visits) < ($1.page.typed, $1.page.visits) }) else { return nil }
        return Fill(url: best.page.url, title: best.page.title, rest: best.rest)
    }

    // Two regexes a page made each key in the command bar cost about 150 ms over 20,000 pages, so the scheme and www. come off by hand.
    private static func bare(_ text: String) -> String {
        var rest = Substring(text)
        if let end = rest.range(of: "://"), isScheme(rest[..<end.lowerBound]) { rest = rest[end.upperBound...] }
        return String(rest.hasPrefix("www.") ? rest.dropFirst(4) : rest)
    }

    private static func isScheme(_ text: Substring) -> Bool {
        guard let first = text.unicodeScalars.first, ("a"..."z").contains(first) else { return false }
        return text.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || ("0"..."9").contains($0) || "+.-".unicodeScalars.contains($0) }
    }

    // The address as a fill shows it, with http or https and then www. taken off.
    private static func shownAddress(_ url: String) -> Substring {
        for scheme in ["https://", "http://"] where url.hasPrefix(scheme) {
            let rest = url.dropFirst(scheme.count)
            return rest.hasPrefix("www.") ? rest.dropFirst(4) : rest
        }
        return Substring(url)
    }

    // A word at the host's start counts most, then one at a later host label, one in the title and one in the path.
    private static func topicality(_ words: [String], _ page: VisitedPage) -> Double? {
        let address = bare(page.url.lowercased())
        let hostEnd = address.firstIndex { "/?#".contains($0) }.map { address.distance(from: address.startIndex, to: $0) } ?? address.count
        let title = page.title.lowercased()
        var sum = 0.0
        for word in words {
            let inAddress = starts(of: word, in: address).map { $0 == 0 ? 10.0 : $0 < hostEnd ? 7 : 4 }.max() ?? 0
            let inTitle = starts(of: word, in: title).isEmpty ? 0.0 : 6
            let best = max(inAddress, inTitle)
            if best == 0 { return nil }
            sum += best
        }
        return sum / Double(words.count) / 10
    }

    // A word that opens with punctuation, like "/sec", matches anywhere, since it carries its own boundary.
    private static func starts(of word: String, in field: String) -> [Int] {
        let anywhere = word.first.map { !$0.isLetter && !$0.isNumber } ?? true
        var offsets: [Int] = []
        var from = field.startIndex
        while from < field.endIndex, let found = field.range(of: word, range: from..<field.endIndex) {
            let before = found.lowerBound == field.startIndex ? nil : field[field.index(before: found.lowerBound)]
            if anywhere || before.map({ !$0.isLetter && !$0.isNumber }) ?? true {
                offsets.append(field.distance(from: field.startIndex, to: found.lowerBound))
            }
            from = field.index(after: found.lowerBound)
        }
        return offsets
    }
}
