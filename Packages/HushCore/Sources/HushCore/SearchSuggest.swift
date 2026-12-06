import Foundation

// WebKit has no suggest service, so Hush asks the search engine's OpenSearch suggest server itself, the way Chromium's search
// provider does, and only for text that can't carry a private address.
public enum SearchSuggest {
    public static let limit = 5

    // Between a weak and a strong history match, so the rows interleave the way Chromium's do.
    public static func relevance(_ index: Int) -> Int { 900 - 10 * index }

    // After Chromium's IsQuerySuitableForSuggest: a host is seen on the wire anyway, but a port, path, query, fragment or user can be private.
    public static func suitable(_ text: String) -> Bool {
        guard let parsed = AddressInput.parse(text) else { return false }
        if parsed.search { return true }
        guard let parts = URLComponents(url: parsed.url, resolvingAgainstBaseURL: false),
              ["http", "https"].contains(parts.scheme?.lowercased() ?? ""), parts.host?.isEmpty == false else { return false }
        return parts.user == nil && parts.password == nil && parts.port == nil && parts.query == nil && parts.fragment == nil
            && (parts.path.isEmpty || parts.path == "/")
    }

    // A test instance names its own server as origin, which takes the place of the engine's and keeps the path and query.
    public static func endpoint(for text: String, site: SearchSite?, origin: URL?) -> URL? {
        let query = text.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty, let escaped = query.addingPercentEncoding(withAllowedCharacters: unescaped) else { return nil }
        let base: String
        if let site {
            guard let host = host(of: site.template) else { return nil }
            if host == "youtube.com" || host.hasSuffix(".youtube.com") {
                base = "https://suggestqueries.google.com/complete/search?client=firefox&ds=yt&q="
            } else if host.hasSuffix(".wikipedia.org") {
                base = "https://\(host)/w/api.php?action=opensearch&namespace=0&search="
            } else {
                return nil
            }
        } else {
            base = "https://www.google.com/complete/search?client=firefox&q="
        }
        guard var parts = URLComponents(string: base + escaped.replacingOccurrences(of: "%20", with: "+")) else { return nil }
        if let origin {
            parts.scheme = origin.scheme
            parts.host = origin.host()
            parts.port = origin.port
        }
        return parts.url
    }

    // The answer is [query, [terms], ...], and Google once led some answers with )]}' to stop them running as script.
    public static func terms(from data: Data, charset: String? = nil) -> [String]? {
        var encoding = String.Encoding.utf8
        if let charset {
            let named = CFStringConvertIANACharSetNameToEncoding(charset as CFString)
            if named != kCFStringEncodingInvalidId { encoding = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(named)) }
        }
        guard var text = String(data: data, encoding: encoding) else { return nil }
        if text.hasPrefix(")]}'") { text.removeFirst(4) }
        guard let list = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [Any], list.count >= 2, list[0] is String,
              let terms = list[1] as? [Any] else { return nil }
        return terms.compactMap { $0 as? String }
    }

    // A server repeats the typed text as a term, which the typed row already shows.
    public static func suggestions(_ terms: [String], for text: String, site: SearchSite?) -> [Suggestion] {
        var seen: Set<String> = [text.trimmingCharacters(in: .whitespaces).lowercased()]
        var found: [Suggestion] = []
        for term in terms where found.count < limit {
            let shown = term.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !shown.isEmpty, seen.insert(shown.lowercased()).inserted else { continue }
            let url = site.flatMap { SiteSearch.url(for: shown, on: $0) } ?? (site == nil ? AddressInput.search(shown) : nil)
            guard let url else { continue }
            found.append(Suggestion(url: url.absoluteString, text: shown, detail: "", kind: "search-suggest",
                                    relevance: relevance(found.count), canBeDefault: false))
        }
        return found
    }

    // A template holds %s or {searchTerms}, which URL won't parse, so the host comes from the text.
    private static func host(of template: String) -> String? {
        guard let found = template.range(of: "^https?://[^/?#:]+", options: [.regularExpression, .caseInsensitive]) else { return nil }
        return template[found].split(separator: "/").last.map { $0.lowercased() }
    }

    private static let unescaped = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.!~*'()")
}
