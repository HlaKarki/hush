import Foundation

// Chromium titles a page that has no title of its own with its address, so a WebKit tab shows the same in place of a blank row.
public enum UntitledTitle {
    public static func of(_ url: URL) -> String {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false), let scheme = parts.scheme?.lowercased() else {
            return url.absoluteString
        }
        parts.user = nil
        parts.password = nil
        var text = (parts.string ?? url.absoluteString).replacingOccurrences(of: "%20", with: " ")
        if scheme == "file" {
            // A query or a fragment can hold a slash, so the file's name ends at the first of them.
            let end = text.firstIndex(where: { $0 == "?" || $0 == "#" }) ?? text.endIndex
            if let slash = text[..<end].lastIndex(of: "/") { text = String(text[text.index(after: slash)...]) }
            return text
        }
        if scheme == "http", let mark = text.range(of: "://") { text = String(text[mark.upperBound...]) }
        if parts.host != nil, parts.percentEncodedPath == "/", parts.query == nil, parts.fragment == nil, text.hasSuffix("/") { text.removeLast() }
        return text
    }
}
