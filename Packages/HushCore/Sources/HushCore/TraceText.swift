import Foundation

public enum TraceText {
    private static let opaque = ["data:", "javascript:", "mailto:", "tel:", "sms:"]
    private static let closers: Set<Character> = [",", ";", ")", "."]

    // A log line can hold a page's whole address, so a report keeps its scheme and host only, and the home folder reads as ~.
    public static func safe(_ line: String, home: String? = nil) -> String {
        var line = line
        if let home, !home.isEmpty, line.contains(home + "/") { line = line.replacingOccurrences(of: home + "/", with: "~/") }
        guard line.contains(":") else { return line }
        return line.split(separator: " ", omittingEmptySubsequences: false).map(word).joined(separator: " ")
    }

    private static func word(_ word: Substring) -> String {
        let tail = String(word.reversed().prefix(while: closers.contains).reversed())
        let body = word.dropLast(tail.count)
        if let mark = body.range(of: "://") {
            let rest = body[mark.upperBound...]
            let authority = rest.prefix { !"/?#".contains($0) }
            let host = authority.lastIndex(of: "@").map { authority[authority.index(after: $0)...] } ?? authority
            return host.endIndex == body.endIndex && host.startIndex == authority.startIndex ? String(word) : body[..<mark.upperBound] + host + tail
        }
        for scheme in opaque {
            guard let found = body.range(of: scheme, options: .caseInsensitive), found.upperBound != body.endIndex,
                  found.lowerBound == body.startIndex || !body[body.index(before: found.lowerBound)].isLetter else { continue }
            let kind = scheme == "data:" ? body[found.upperBound...].prefix { !",;".contains($0) } : ""
            return body[..<found.upperBound] + kind + tail
        }
        return String(word)
    }

    // A character can carry any number of combining marks, so past 4 bytes a character the cut counts scalars instead.
    public static func cut(_ text: String, to limit: Int) -> String {
        let kept = String(text.prefix(limit))
        return kept.utf8.count <= limit * 4 ? kept : String(String.UnicodeScalarView(kept.unicodeScalars.prefix(limit)))
    }
}
