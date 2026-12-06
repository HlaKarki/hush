import Foundation

// A tab row shows the site's icon, so the site's own name in the page title only takes width there.
public enum TabTitle {
    static let separators = [" - ", " – ", " — ", " | ", " · ", " • ", " › ", " / "]

    public static func tidy(_ title: String, host: String?) -> String {
        guard let host, let names = siteNames(host) else { return title }
        var pieces: [(join: String, text: String)] = []
        var rest = Substring(title)
        var join = ""
        while let hit = separators.compactMap({ sep in rest.range(of: sep).map { ($0, sep) } })
            .min(by: { $0.0.lowerBound < $1.0.lowerBound }) {
            pieces.append((join, String(rest[..<hit.0.lowerBound])))
            join = hit.1
            rest = rest[hit.0.upperBound...]
        }
        pieces.append((join, String(rest)))
        pieces.removeAll { isEmail($0.text) }
        let namesSite = { (text: String) in names.contains(normalized(text)) }
        while pieces.count > 1, namesSite(pieces[pieces.count - 1].text) { pieces.removeLast() }
        while pieces.count > 1, namesSite(pieces[0].text) { pieces.removeFirst() }
        guard let first = pieces.first else { return title }
        return first.text + pieces.dropFirst().map { $0.join + $0.text }.joined()
    }

    // The public suffix list takes up to 45 ms to parse, so a short second level under a country code stands in for it.
    static func siteNames(_ host: String) -> Set<String>? {
        var labels = host.lowercased().split(separator: ".").map(String.init)
        let numeric = labels.allSatisfy { $0.allSatisfy(\.isNumber) }
        guard !labels.isEmpty, !host.contains(":"), !numeric else { return nil }
        if labels.count > 1, labels[0] == "www" { labels.removeFirst() }
        var suffix: [String] = []
        if labels.count > 1 { suffix.insert(labels.removeLast(), at: 0) }
        if labels.count > 1, suffix[0].count == 2, labels[labels.count - 1].count <= 3 {
            suffix.insert(labels.removeLast(), at: 0)
        }
        var names = Set<String>()
        for start in labels.indices {
            for end in start..<labels.count {
                names.insert(labels[start...end].joined())
                names.insert(labels[start...end].reversed().joined())
            }
        }
        if let last = labels.last { names.insert(last + suffix.joined()) }
        return Set(names.map(normalized).filter { !$0.isEmpty })
    }

    static func normalized(_ text: String) -> String {
        String(String.UnicodeScalarView(text.lowercased().unicodeScalars.filter(CharacterSet.alphanumerics.contains)))
    }

    static func isEmail(_ text: String) -> Bool {
        let parts = text.trimmingCharacters(in: .whitespaces).split(separator: "@", omittingEmptySubsequences: false)
        return parts.count == 2 && !parts[0].isEmpty && !parts[0].contains(" ") && parts[1].contains(".")
            && !parts[1].contains(" ") && !parts[1].hasPrefix(".") && !parts[1].hasSuffix(".")
    }
}
