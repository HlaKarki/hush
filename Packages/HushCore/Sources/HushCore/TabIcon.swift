import Foundation

// WebKit picks no tab icon, so this is Chromium's desktop pick: Blink's Document::IconURLs lists the links, and components/favicon's
// FaviconHandler (NON_TOUCH_16_DIP) and select_favicon_frames.cc score them against 16 and 32 px, Mac's 1x and 2x.
public enum TabIcon {
    // One <link> child of <head> as the page has it: its href resolved, or empty when it has none, and whether its media matches.
    public struct Link: Equatable, Sendable, Decodable {
        public var rel: String
        public var href: String
        public var sizes: String
        public var media: Bool

        public init(rel: String, href: String, sizes: String = "", media: Bool = true) {
            self.rel = rel
            self.href = href
            self.sizes = sizes
            self.media = media
        }
    }

    public struct Size: Hashable, Sendable {
        public let width: Int
        public let height: Int

        public init(_ width: Int, _ height: Int) {
            self.width = width
            self.height = height
        }
    }

    public struct Candidate: Equatable, Sendable {
        public let url: URL
        public let score: Float

        public init(url: URL, score: Float) {
            self.url = url
            self.score = score
        }
    }

    static let desired = [16, 32]

    // An icon that draws at any size, like an SVG, comes back from Chromium's download at 32 px, its largest desired size.
    public static let drawn = Size(32, 32)

    // The page's icons best first, the order FaviconHandler downloads them in.
    public static func candidates(_ links: [Link], page: URL) -> [Candidate] {
        // Blink puts the last favicon first and the earlier ones after it from the end, so the list is the document's order reversed.
        let favicons = links.filter { !$0.href.isEmpty && $0.media && isFavicon($0.rel) }.reversed()
        var listed: [(url: URL, sizes: [Size])] = favicons.compactMap { link in url(link.href).map { ($0, sizes(link.sizes)) } }
        if favicons.isEmpty, let fallback = defaultFavicon(page) { listed = [(fallback, [])] }
        let scored = listed.map { Candidate(url: $0.url, score: declared($0.sizes)) }
        return scored.enumerated().sorted { $0.element.score != $1.element.score ? $0.element.score > $1.element.score : $0.offset < $1.offset }.map(\.element)
    }

    // FaviconHandler keeps downloading while it has no icon or the next one's declared score beats the best icon it got.
    public static func keepsFetching(best: Float?, next: Candidate) -> Bool {
        guard let best else { return true }
        return next.score > best
    }

    // An icon's score from the pixel sizes it holds, the average of its best frame's score at each desired size.
    public static func score(_ sizes: [Size]) -> Float {
        guard !sizes.isEmpty else { return 0 }
        return desired.map { best(sizes, for: $0) }.reduce(0, +) / Float(desired.count)
    }

    // The score of an icon before its download: "any" and no sizes score 1, so a sizeless icon is always tried.
    static func declared(_ sizes: [Size]) -> Float {
        sizes.isEmpty || sizes.contains(Size(0, 0)) ? 1 : score(sizes)
    }

    // The last of the icon, apple-touch-icon and apple-touch-icon-precomposed tokens sets the type, and only an icon is a tab's.
    static func isFavicon(_ rel: String) -> Bool {
        let types = rel.split(whereSeparator: isSpace).map { $0.lowercased() }.filter { ["icon", "apple-touch-icon", "apple-touch-icon-precomposed"].contains($0) }
        return types.last == "icon"
    }

    private static let legal = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~:/?#@!$&'()*+,;=")

    // A data: href keeps its raw text and the URL standard leaves a | or ^ in a path, while Foundation's own fix-up encodes an escape twice, so only the characters Foundation refuses get encoded.
    static func url(_ href: String) -> URL? {
        URL(string: href, encodingInvalidCharacters: false) ?? URL(string: encoded(href), encodingInvalidCharacters: false)
    }

    // addingPercentEncoding would encode an escape's own % too, so the text is walked one character at a time.
    private static func encoded(_ href: String) -> String {
        let scalars = Array(href.unicodeScalars)
        // An encoded bracket breaks an IPv6 host, so the authority keeps its brackets.
        let start = href.range(of: "^[A-Za-z][A-Za-z0-9+.-]*://", options: .regularExpression).map { href.unicodeScalars.distance(from: href.unicodeScalars.startIndex, to: $0.upperBound) } ?? 0
        let host = start == 0 ? 0..<0 : start..<(scalars[start...].firstIndex { "/?#".unicodeScalars.contains($0) } ?? scalars.count)
        var text = ""
        for (at, scalar) in scalars.enumerated() {
            let escape = scalar == "%" && at + 2 < scalars.count && scalars[at + 1].properties.isASCIIHexDigit && scalars[at + 2].properties.isASCIIHexDigit
            if escape || legal.contains(scalar) || (host.contains(at) && "[]".unicodeScalars.contains(scalar)) {
                text.unicodeScalars.append(scalar)
            } else {
                text += String(scalar).addingPercentEncoding(withAllowedCharacters: legal) ?? ""
            }
        }
        return text
    }

    static func defaultFavicon(_ page: URL) -> URL? {
        guard let scheme = page.scheme?.lowercased(), scheme == "http" || scheme == "https",
              var parts = URLComponents(url: page, resolvingAgainstBaseURL: true), parts.percentEncodedHost?.isEmpty == false else { return nil }
        parts.user = nil
        parts.password = nil
        parts.path = "/favicon.ico"
        parts.query = nil
        parts.fragment = nil
        return parts.url
    }

    // Blink's WebIconSizesParser: "any" reads as 0x0, a size is digits with no leading zero, an x and digits, and anything else is skipped.
    static func sizes(_ text: String) -> [Size] {
        text.split(whereSeparator: isSpace).compactMap { token in
            if token.lowercased() == "any" { return Size(0, 0) }
            guard let cut = token.firstIndex(where: { $0 == "x" || $0 == "X" }),
                  let width = side(token[..<cut]), let height = side(token[token.index(after: cut)...]) else { return nil }
            return Size(width, height)
        }
    }

    private static func side(_ text: Substring) -> Int? {
        guard let first = text.first, first != "0", text.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return Int(text)
    }

    private static func isSpace(_ c: Character) -> Bool { c == " " || c == "\t" || c == "\n" || c == "\u{0C}" || c == "\r" }

    // GetCandidateIndexWithBestScore: an exact size scores 1, a bigger one 0.15 and up, a smaller one 0.1 and up, a huge one under 0.01.
    private static func best(_ sizes: [Size], for size: Int) -> Float {
        if sizes.contains(Size(size, size)) { return 1 }
        let desired = Float(size), huge = size * 8
        return sizes.map { candidate -> Float in
            let edge = Float(candidate.width + candidate.height) / 2
            if candidate.width >= huge || candidate.height >= huge { return min(1, desired / edge) * 0.01 }
            if candidate.width >= size && candidate.height >= size { return desired / edge * 0.01 + 0.15 }
            return min(1, edge / desired) * 0.01 + 0.1
        }.max() ?? 0
    }
}
