import Foundation

// One change to a WebKit profile's history. A page record carries the whole row, so applying it twice changes nothing.
public enum HistoryChange: Equatable, Sendable {
    case page(VisitedPage)
    case forget(String)
    // Delete Browsing Data drops every page whose last visit is at or after this time.
    case since(Date)
}

// The history's log beside its base, one change a line, so a change writes its rows and not the whole history.
public enum HistoryLog {
    public struct Read: Equatable, Sendable {
        public var changes: [HistoryChange]
        // The bytes worth keeping, so a torn tail can be cut off before the next append.
        public var keep: Int
        public var torn = false
        public var unterminated = false
        // The lines before the last one that don't read, counted from 1. Each record stands alone, so the others still count.
        public var skipped: [Int]

        public init(changes: [HistoryChange], keep: Int, torn: Bool = false, unterminated: Bool = false, skipped: [Int] = []) {
            self.changes = changes
            self.keep = keep
            self.torn = torn
            self.unterminated = unterminated
            self.skipped = skipped
        }
    }

    private struct Line: Decodable {
        var page: VisitedPage?
        var forget: String?
        var since: Date?

        var change: HistoryChange? {
            switch (page, forget, since) {
            case (let page?, nil, nil): .page(page)
            case (nil, let url?, nil): .forget(url)
            case (nil, nil, let time?): .since(time)
            default: nil
            }
        }
    }

    // JSONEncoder costs about 20 µs a call, which an import pays once per row, so lines are written by hand and read back by JSONDecoder.
    public static func lines(_ changes: [HistoryChange]) -> Data {
        var text = ""
        text.reserveCapacity(changes.count * 160)
        for change in changes {
            switch change {
            case .page(let page):
                text += #"{"page":{"url":"#
                quote(page.url, into: &text)
                text += #","title":"#
                quote(page.title, into: &text)
                text += #","visits":\#(page.visits),"typed":\#(page.typed),"last":\#(number(page.last))}}"#
            case .forget(let url):
                text += #"{"forget":"#
                quote(url, into: &text)
                text += "}"
            case .since(let time):
                text += #"{"since":\#(number(time))}"#
            }
            text += "\n"
        }
        return Data(text.utf8)
    }

    // JSONDecoder reads a Date as seconds since 2001 unless told otherwise, the way profile.json has always held them.
    private static func number(_ date: Date) -> String { "\(date.timeIntervalSinceReferenceDate)" }

    private static func quote(_ string: String, into text: inout String) {
        text += "\""
        for scalar in string.unicodeScalars {
            switch scalar {
            case "\"": text += "\\\""
            case "\\": text += "\\\\"
            case "\n": text += "\\n"
            case "\r": text += "\\r"
            case "\t": text += "\\t"
            case _ where scalar.value < 0x20: text += String(format: "\\u%04x", scalar.value)
            default: text.unicodeScalars.append(scalar)
            }
        }
        text += "\""
    }

    public static func read(_ data: Data) -> Read {
        var lines: [(range: Range<Int>, ended: Bool)] = []
        var start = 0
        for (i, byte) in data.enumerated() where byte == UInt8(ascii: "\n") {
            if i > start { lines.append((start..<i, true)) }
            start = i + 1
        }
        if start < data.count { lines.append((start..<data.count, false)) }
        let unterminated = lines.last.map { !$0.ended } ?? false
        guard !lines.isEmpty else { return Read(changes: [], keep: data.count) }
        // A launch reads every line, so one decode takes them all and lines are read one by one only to find a bad one.
        var joined = Data("[".utf8)
        for (n, line) in lines.enumerated() {
            if n > 0 { joined.append(UInt8(ascii: ",")) }
            joined.append(data[data.startIndex + line.range.lowerBound..<data.startIndex + line.range.upperBound])
        }
        joined.append(UInt8(ascii: "]"))
        if let all = try? JSONDecoder().decode([Line].self, from: joined), all.count == lines.count {
            let changes = all.compactMap(\.change)
            if changes.count == lines.count { return Read(changes: changes, keep: data.count, unterminated: unterminated) }
        }
        var changes: [HistoryChange] = []
        var skipped: [Int] = []
        for (n, line) in lines.enumerated() {
            let bytes = data[data.startIndex + line.range.lowerBound..<data.startIndex + line.range.upperBound]
            if let change = (try? JSONDecoder().decode(Line.self, from: bytes))?.change {
                changes.append(change)
                continue
            }
            guard n == lines.count - 1 else {
                skipped.append(n + 1)
                continue
            }
            let keep = n == 0 ? 0 : lines[n - 1].range.upperBound + 1
            return Read(changes: changes, keep: keep, torn: true, skipped: skipped)
        }
        return Read(changes: changes, keep: data.count, unterminated: unterminated, skipped: skipped)
    }

    // Where each address's row is, and the first one for an address a file holds twice.
    public static func index(_ pages: [VisitedPage]) -> [String: Int] {
        Dictionary(pages.indices.map { (pages[$0].url, $0) }, uniquingKeysWith: { first, _ in first })
    }

    public static func apply(_ changes: [HistoryChange], to pages: inout [VisitedPage]) {
        var rows: [String: Int]?
        for change in changes {
            switch change {
            case .page(let page):
                if rows == nil { rows = index(pages) }
                if let index = rows?[page.url] {
                    pages[index] = page
                } else {
                    rows?[page.url] = pages.count
                    pages.append(page)
                }
            case .forget(let url):
                pages.removeAll { $0.url == url }
                rows = nil
            case .since(let time):
                pages.removeAll { $0.last >= time }
                rows = nil
            }
        }
    }

    // A log as large as its base costs a launch at most twice the base's read, and each byte appended pays for at most one
    // byte of a later compaction. A small history still keeps a megabyte of log, so it doesn't rewrite its base on every visit.
    public static let floor = 1 << 20

    public static func compacts(log: Int, base: Int) -> Bool { log > max(base, floor) }

    // A launch replays the log, so a quit folds it only past the largest log that replayed under 5 ms on a 20,000 page base.
    public static let quitFloor = 128 << 10

    public static func quitFolds(log: Int) -> Bool { log > quitFloor }
}

// The names a history's files take when they move aside. Both share one number, so a base and the log that went with it stay a pair.
public struct HistoryAside: Equatable, Sendable {
    public let base: String
    public let log: String

    public init(base: String, log: String) {
        self.base = base
        self.log = log
    }

    // An earlier copy can hold pages nothing else has, so a new one never takes its name.
    public static func free(in names: Set<String>) -> HistoryAside {
        var number = 1
        while true {
            let mark = number == 1 ? "" : ".\(number)"
            let aside = HistoryAside(base: "profile.broken\(mark).json", log: "history.broken\(mark).jsonl")
            if !names.contains(aside.base), !names.contains(aside.log) { return aside }
            number += 1
        }
    }

    public static func holds(_ name: String) -> Bool {
        name.wholeMatch(of: /(profile\.broken(\.[0-9]+)?\.json|history\.broken(\.[0-9]+)?\.jsonl)/) != nil
    }
}

// The changes waiting for the next append. A row touched again only moves its state forward, so it writes one record per
// append, read when the append runs. A delete first writes every touched row as it stood, so the log replays in the order things happened.
public struct HistoryPending: Sendable {
    private var changes: [HistoryChange] = []
    private var touched: [String] = []
    private var seen: Set<String> = []

    public init() {}

    public var isEmpty: Bool { changes.isEmpty && touched.isEmpty }

    public mutating func touch(_ url: String) {
        if seen.insert(url).inserted { touched.append(url) }
    }

    public mutating func delete(_ change: HistoryChange, rows: (String) -> VisitedPage?) {
        settle(rows)
        changes.append(change)
    }

    public mutating func take(rows: (String) -> VisitedPage?) -> [HistoryChange] {
        settle(rows)
        defer { changes = [] }
        return changes
    }

    private mutating func settle(_ rows: (String) -> VisitedPage?) {
        changes += touched.compactMap { rows($0).map(HistoryChange.page) }
        touched = []
        seen = []
    }
}
