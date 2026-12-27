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
        let words = text.lowercased().split(whereSeparator: \.isWhitespace).map { bare(String($0)) }.filter { !$0.isEmpty }.map(Word.init)
        guard !words.isEmpty else { return [] }
        // Sorting a Date calls into Foundation for each compare and copy, so the sort holds its seconds.
        let found = pages.indices.compactMap { at -> (relevance: Int, last: Double, at: Int)? in
            guard let topic = topicality(words, pages[at]) else { return nil }
            return (relevance(topic * frequency(pages[at], now: now)), pages[at].last.timeIntervalSinceReferenceDate, at)
        }
        let first = found.sorted {
            if $0.relevance != $1.relevance { return $0.relevance > $1.relevance }
            return $0.last != $1.last ? $0.last > $1.last : pages[$0.at].url < pages[$1.at].url
        }
        return first.prefix(limit).map { Match(url: pages[$0.at].url, title: pages[$0.at].title, relevance: $0.relevance) }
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
        let prefix = Word(typed)
        var best: (page: VisitedPage, rest: String)?
        for page in pages where page.typed > 0 {
            if let best, (page.typed, page.visits) <= (best.page.typed, best.page.visits) { continue }
            // Parsing every typed page's URL cost more than the rest of the fill, so the cheap prefix check goes first.
            guard canFill(prefix, page.url), let rest = rest(of: page, after: typed) else { continue }
            best = (page, rest)
        }
        return best.map { Fill(url: $0.page.url, title: $0.page.title, rest: $0.rest) }
    }

    private static func rest(of page: VisitedPage, after typed: String) -> String? {
        var shown = String(shownAddress(page.url))
        guard shown.lowercased().hasPrefix(typed), let url = URL(string: page.url), url.host() != nil else { return nil }
        let bare = (url.path().isEmpty || url.path() == "/") && url.query == nil
        guard page.typed >= (bare ? 1 : 2) else { return nil }
        if bare, shown.hasSuffix("/") { shown.removeLast() }
        guard shown.count > typed.count, shown.lowercased().hasPrefix(typed) else { return nil }
        return String(shown.dropFirst(typed.count))
    }

    private static func canFill(_ typed: Word, _ url: String) -> Bool {
        guard typed.isPlain else { return true }
        return withBytes(url) { url in
            guard isPlain(url) else { return true }
            var start = 0
            for scheme in ["https://", "http://"] where url.starts(with: scheme.utf8) {
                start = scheme.utf8.count
                if url[start...].starts(with: "www.".utf8) { start += 4 }
                break
            }
            return url[start...].starts(with: typed.bytes) { lower($0) == $1 }
        }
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
    private static func topicality(_ words: [Word], _ page: VisitedPage) -> Double? {
        withBytes(page.url) { url in
            withBytes(page.title) { titleBytes in
                let plainURL = isPlain(url), plainTitle = isPlain(titleBytes)
                let (start, end) = plainURL ? host(url) : (0, 0)
                lazy var address = bare(page.url.lowercased())
                lazy var hostEnd = address.firstIndex { "/?#".contains($0) }.map { address.distance(from: address.startIndex, to: $0) } ?? address.count
                lazy var title = page.title.lowercased()
                var sum = 0.0
                for word in words {
                    var best = 0.0
                    if word.isPlain, plainURL {
                        if let at = firstStart(of: word, in: url, from: start) { best = at == start ? 10 : at < end ? 7 : 4 }
                    } else if !plainURL || word.fitsPlain {
                        best = starts(of: word.text, in: address).map { $0 == 0 ? 10.0 : $0 < hostEnd ? 7 : 4 }.max() ?? 0
                    }
                    if best < 6, quickly(word, startsIn: titleBytes, plain: plainTitle) ?? !starts(of: word.text, in: title).isEmpty { best = 6 }
                    if best == 0 { return nil }
                    sum += best
                }
                return sum / Double(words.count) / 10
            }
        }
    }

    // Lowercased text to look for. Plain text is printable ASCII, where a byte is a character, so it can be matched byte by byte.
    private struct Word {
        let text: String
        let bytes: [UInt8]
        let isPlain: Bool
        // The search counts two spellings of a character as equal, so a word like "\u{37E}" can match a plain ";".
        let fitsPlain: Bool
        let anywhere: Bool

        init(_ text: String) {
            self.text = text
            bytes = Array(text.utf8)
            isPlain = bytes.withUnsafeBufferPointer(HistoryRank.isPlain)
            fitsPlain = text.decomposedStringWithCanonicalMapping.utf8.allSatisfy { $0 < 0x80 }
            anywhere = !isWordByte(bytes[0])
        }
    }

    private static func withBytes<T>(_ text: String, _ body: (UnsafeBufferPointer<UInt8>) -> T) -> T {
        if let found = text.utf8.withContiguousStorageIfAvailable(body) { return found }
        var copy = text
        return copy.withUTF8(body)
    }

    // No early exit, so the compiler checks many bytes at a time.
    private static func isPlain(_ bytes: UnsafeBufferPointer<UInt8>) -> Bool {
        var highest: UInt8 = 0
        for byte in bytes { highest = max(highest, byte &- 0x20) }
        return highest <= 0x5E
    }

    private static func isPlain(_ byte: UInt8) -> Bool { byte &- 0x20 <= 0x5E }

    private static func lower(_ byte: UInt8) -> UInt8 { byte &- 0x41 < 26 ? byte | 0x20 : byte }

    private static func isWordByte(_ byte: UInt8) -> Bool { lower(byte) &- 0x61 < 26 || byte &- 0x30 < 10 }

    // Where the address starts once bare() would have cut it, and where its host ends.
    private static func host(_ url: UnsafeBufferPointer<UInt8>) -> (start: Int, end: Int) {
        var start = 0
        if let first = url.first, lower(first) &- 0x61 < 26, let colon = url.firstIndex(where: { !isWordByte($0) && !"+.-".utf8.contains($0) }),
           url[colon...].starts(with: "://".utf8) { start = colon + 3 }
        if url[start...].starts(with: "www.".utf8, by: { lower($0) == $1 }) { start += 4 }
        return (start, url[start...].firstIndex { "/?#".utf8.contains($0) } ?? url.count)
    }

    // Later starts never score higher in an address, so the first one is enough.
    private static func firstStart(of word: Word, in field: UnsafeBufferPointer<UInt8>, from start: Int) -> Int? {
        word.bytes.withUnsafeBufferPointer { bytes in
            guard field.count - start >= bytes.count else { return nil }
            let first = bytes[0], fold: UInt8 = first &- 0x61 < 26 ? 0x20 : 0
            search: for at in start...(field.count - bytes.count) where field[at] | fold == first {
                guard word.anywhere || at == start || !isWordByte(field[at - 1]) else { continue }
                for i in 1..<bytes.count where lower(field[at + i]) != bytes[i] { continue search }
                return at
            }
            return nil
        }
    }

    // Nil when only the character search can tell.
    private static func quickly(_ word: Word, startsIn title: UnsafeBufferPointer<UInt8>, plain: Bool) -> Bool? {
        guard word.isPlain else { return plain && !word.fitsPlain ? false : nil }
        return plain ? firstStart(of: word, in: title, from: 0) != nil : plainStart(of: word, inMixed: title)
    }

    // A mark can join the plain character before it, so a match counts here only when its neighbors are plain too.
    private static func plainStart(of word: Word, inMixed field: UnsafeBufferPointer<UInt8>) -> Bool? {
        word.bytes.withUnsafeBufferPointer { bytes in
            guard field.count >= bytes.count else { return foldsToPlain(field) ? nil : false }
            let first = bytes[0], fold: UInt8 = first &- 0x61 < 26 ? 0x20 : 0
            var unsure = false
            search: for at in 0...(field.count - bytes.count) where field[at] | fold == first {
                for i in 1..<bytes.count where lower(field[at + i]) != bytes[i] { continue search }
                let end = at + bytes.count
                guard at == 0 || isPlain(field[at - 1]) && !joinsNext(field[..<(at - 1)]), end == field.count || isPlain(field[end]) else { unsure = true; continue }
                if word.anywhere || at == 0 || !isWordByte(field[at - 1]) { return true }
            }
            return unsure || foldsToPlain(field) ? nil : false
        }
    }

    // Signs like U+0600 make one character with what follows. They all start with these bytes, so a dash or a CJK letter passes.
    private static func joinsNext(_ text: Slice<UnsafeBufferPointer<UInt8>>) -> Bool {
        guard let start = text.last(where: { $0 & 0xC0 != 0x80 }) else { return false }
        return 0xD8...0xDF ~= start || start == 0xE0 || start >= 0xF0
    }

    // U+0130, U+037E, U+1FEF and U+212A lowercase or decompose to a plain character, so their first two bytes send a title to the search.
    private static func foldsToPlain(_ field: UnsafeBufferPointer<UInt8>) -> Bool {
        zip(field, field.dropFirst()).contains { pair in
            switch pair { case (0xC4, 0xB0), (0xCD, 0xBE), (0xE1, 0xBF), (0xE2, 0x84): true; default: false }
        }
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
