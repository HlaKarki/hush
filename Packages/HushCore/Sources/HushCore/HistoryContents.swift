import Foundation

// Chromium formats a history match's address its own way, so a WebKit row formats it the same.
public enum HistoryContents {
    public static func shown(_ url: String, typed: String) -> String {
        guard let parts = URLComponents(string: url), let scheme = parts.scheme?.lowercased(), scheme == "http" || scheme == "https",
              // Foundation reads a punycode host back as percent-encoded Unicode, and a Unicode host needs Chromium's spoof checks, so the row keeps the punycode.
              var host = parts.encodedHost?.lowercased(), !host.isEmpty else { return url }
        let address = url.lowercased()
        let words = typed.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        // A scheme the user typed, or a word that starts the address, keeps the scheme (GetMatchComponents, autocomplete_match.cc 1141-1144).
        let keepScheme = typed.trimmingCharacters(in: .whitespaces).range(of: "^[A-Za-z][A-Za-z0-9+.-]*://", options: .regularExpression) != nil
            || words.contains { address.hasPrefix($0) }
        if host.hasPrefix("www."), let domain = PublicSuffixList.shared.registrableDomain(host), host.count - domain.count >= 4,
           !matchesSubdomain(words, address: address, host: host, domain: domain) {
            host.removeFirst(4)
        }
        var text = keepScheme || host.hasPrefix("ftp.") ? scheme + "://" : ""
        text += host
        // GURL drops a scheme's default port, so the row never shows one.
        if let port = parts.port, port != (scheme == "https" ? 443 : 80) { text += ":\(port)" }
        let path = parts.percentEncodedPath
        // CanStripTrailingSlash, url_formatter.cc 796-801.
        if (path.isEmpty || path == "/"), parts.percentEncodedQuery == nil, parts.percentEncodedFragment == nil { return text }
        text += decoded(path.isEmpty ? "/" : path)
        if let query = parts.percentEncodedQuery { text += "?" + decoded(query) }
        if let fragment = parts.percentEncodedFragment { text += "#" + decoded(fragment) }
        return text
    }

    // A word that starts before the end of the subdomain and reaches into the host keeps www (autocomplete_match.cc 1146-1151).
    private static func matchesSubdomain(_ words: [String], address: String, host: String, domain: String) -> Bool {
        guard let scheme = address.range(of: "://") else { return false }
        let authority = address[scheme.upperBound...].prefix { !"/?#".contains($0) }
        let at = address.distance(from: address.startIndex, to: authority.lastIndex(of: "@").map(address.index(after:)) ?? authority.startIndex)
        let subdomainEnd = at + host.count - domain.count - 1
        return words.contains { word in
            address.ranges(of: word).contains { range in
                let start = address.distance(from: address.startIndex, to: range.lowerBound)
                // A match inside the scheme counts only at a word's start (FilterUrlTermMatches, scored_history_match.cc 439-444).
                return (start == 0 || start >= at) && start < subdomainEnd && start + word.count > at
            }
        }
    }

    // UnescapeRule::SPACES: an escape decodes when its character is in kUrlUnescape or a space, and stays when it could
    // spoof another address, while a component that decodes to bad UTF-8 stays escaped whole (escape.cc 164-180, 253-380, 518-536).
    private static func decoded(_ component: String) -> String {
        let bytes = Array(component.utf8)
        var out: [UInt8] = []
        var at = 0
        while at < bytes.count {
            guard let first = escape(bytes, at) else {
                out.append(bytes[at])
                at += 1
                continue
            }
            let length = first < 0x80 ? 1 : first >= 0xF0 ? 4 : first >= 0xE0 ? 3 : 2
            let sequence = (0..<length).compactMap { escape(bytes, at + $0 * 3) }
            guard sequence.count == length, let scalar = String(validating: sequence, as: UTF8.self)?.unicodeScalars.first else { return component }
            if shows(scalar) { out += sequence } else { out += bytes[at..<at + length * 3] }
            at += length * 3
        }
        return String(validating: out, as: UTF8.self) ?? component
    }

    private static func escape(_ bytes: [UInt8], _ at: Int) -> UInt8? {
        guard at + 2 < bytes.count, bytes[at] == UInt8(ascii: "%"), let high = hex(bytes[at + 1]), let low = hex(bytes[at + 2]) else { return nil }
        return high << 4 | low
    }

    private static func hex(_ byte: UInt8) -> UInt8? {
        switch byte {
        case UInt8(ascii: "0")...UInt8(ascii: "9"): byte - UInt8(ascii: "0")
        case UInt8(ascii: "a")...UInt8(ascii: "f"): byte - UInt8(ascii: "a") + 10
        case UInt8(ascii: "A")...UInt8(ascii: "F"): byte - UInt8(ascii: "A") + 10
        default: nil
        }
    }

    private static let plain = Set("\"-0123456789<>ABCDEFGHIJKLMNOPQRSTUVWXYZ_abcdefghijklmnopqrstuvwxyz~ ".unicodeScalars)

    private static let spoofs: [ClosedRange<UInt32>] = [
        0x200E...0x200F, 0x202A...0x202E, 0x061C...0x061C, 0x2066...0x2069, 0x1F50F...0x1F510, 0x1F512...0x1F513,
        0x0085...0x0085, 0x00A0...0x00A0, 0x1680...0x1680, 0x2000...0x200A, 0x2028...0x2029, 0x202F...0x202F, 0x205F...0x205F,
        0x3000...0x3000, 0x2800...0x2800, 0x00AD...0x00AD, 0x034F...0x034F, 0x0600...0x0605, 0x06DD...0x06DD, 0x070F...0x070F,
        0x08E2...0x08E2, 0x115F...0x1160, 0x17B4...0x17B5, 0x180B...0x180E, 0x200B...0x200D, 0x2060...0x2065, 0x206A...0x206F,
        0x3164...0x3164, 0xFFF0...0xFFFB, 0xFE00...0xFE0F, 0xFEFF...0xFEFF, 0xFFA0...0xFFA0, 0x110BD...0x110BD, 0x110CD...0x110CD,
        0x13430...0x13438, 0x1BCA0...0x1BCA3, 0x1D173...0x1D17A, 0xE0000...0xE0FFF,
    ]

    private static func shows(_ scalar: Unicode.Scalar) -> Bool {
        scalar.isASCII ? plain.contains(scalar) : !spoofs.contains { $0.contains(scalar.value) }
    }
}
