import Foundation

public enum AddressInput {
    private static let schemesWithoutSlashes = ["about:", "data:", "mailto:", "view-source:"]

    // Turns what the user typed into a URL to open: a full URL, a bare host, a local dev server, or a search.
    public static func resolve(_ input: String) -> URL? {
        parse(input)?.url
    }

    // What the sidebar shows while the user isn't editing: the site for web pages, the whole URL for anything else.
    public static func display(_ url: URL) -> String {
        if let page = chromePage(url) {
            // Chrome's own address bar drops the bare slash, so the field reads chrome://history the way the user types it.
            if page.path == "/", page.query == nil, page.fragment == nil { return page.string.map { String($0.dropLast()) } ?? full(url) }
            return page.string ?? full(url)
        }
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""), var host = url.host(), !host.isEmpty else {
            return url.absoluteString
        }
        if host.lowercased().hasPrefix("www.") { host.removeFirst(4) }
        return url.port.map { "\(host):\($0)" } ?? host
    }

    // What the field shows while the user edits: the whole URL.
    public static func full(_ url: URL) -> String {
        chromePage(url)?.string ?? url.absoluteString
    }

    // A page is named after its address until its title loads, so a title that only repeats the address is left out.
    public static func title(_ title: String?, for url: URL) -> String? {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""), var host = url.host()?.lowercased(), !host.isEmpty,
              let title = title?.trimmingCharacters(in: .whitespaces), !title.isEmpty else { return nil }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        let tidy = TabTitle.tidy(title, host: host)
        return tidy.isEmpty || (!tidy.contains(" ") && tidy.lowercased().contains(host)) ? nil : tidy
    }

    // The earlier Chromium build saved chrome:// pages as arc://, so the field puts back the name Hush opened them with.
    private static func chromePage(_ url: URL) -> URLComponents? {
        guard url.scheme?.lowercased() == "arc", var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        parts.scheme = "chrome"
        return parts
    }

    public static func parse(_ input: String) -> (url: URL, search: Bool)? {
        let text = input.trimmingCharacters(in: .whitespaces)
        if text.isEmpty { return nil }
        if text.contains("://") || schemesWithoutSlashes.contains(where: text.lowercased().hasPrefix) {
            if let url = URL(string: text) { return (url, false) }
        }
        if !text.contains(" ") {
            let host = text.split(separator: "/", maxSplits: 1).first.map(String.init) ?? text
            let name = host.split(separator: ":").first.map(String.init) ?? host
            // Dev servers only listen on plain http, so local hosts skip https.
            if name == "localhost" || name.split(separator: ".").count == 4 && name.allSatisfy({ $0.isNumber || $0 == "." }) {
                if let url = URL(string: "http://\(text)") { return (url, false) }
            }
            if text.contains("."), let url = URL(string: "https://\(text)") { return (url, false) }
        }
        return search(text).map { ($0, true) }
    }

    // The typed row, a search suggestion and the page menu's selection item search one engine, so its name and address live together.
    public static let engine = (name: "Google", address: "https://www.google.com/search")

    public static func search(_ text: String) -> URL? {
        var search = URLComponents(string: engine.address)!
        search.queryItems = [URLQueryItem(name: "q", value: text)]
        return search.url
    }
}
