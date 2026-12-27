import Foundation

// Where a task's pages may go. A host like example.edu covers its subdomains over http or https on any port, and an origin
// like https://example.edu covers only that scheme, host and port. "*" allows everything but the Mac's own files.
public struct AllowList: Equatable, Sendable {
    public let entries: [String]
    private let everything: Bool
    private let rules: [Rule]

    public init(_ entries: [String]) {
        self.entries = entries
        everything = entries.contains("*")
        rules = entries.compactMap(Rule.init)
    }

    public func allows(_ url: URL) -> Bool {
        if Self.isFile(url) { return false }
        let scheme = url.scheme?.lowercased() ?? ""
        // New pages start on about:blank and srcdoc frames on about:srcdoc, so neither counts as leaving.
        if scheme == "about" || everything { return true }
        if scheme == "blob" {
            // A blob has no host of its own, so it gets the answer of the origin that made it.
            guard let origin = URL(string: String(url.absoluteString.dropFirst("blob:".count))),
                  ["http", "https"].contains(origin.scheme?.lowercased() ?? "") else { return false }
            return allows(origin)
        }
        guard let host = url.host()?.lowercased(), !host.isEmpty else { return false }
        let port = url.port ?? defaultPort(scheme)
        return rules.contains { $0.matches(scheme: scheme, host: host, port: port) }
    }

    public static func isFile(_ url: URL) -> Bool { url.scheme?.lowercased() == "file" }

    // A lent tab has no allow list, so each address an agent asks for comes through here first.
    public static func refuseFile(_ url: URL) throws {
        if isFile(url) { throw ControlFailure("bad_url", "Hush opens no file for an agent, so serve it on 127.0.0.1 and open it from there") }
    }

    public static func problem(with entry: String) -> String? {
        if entry == "*" || Rule(entry) != nil { return nil }
        return "\(entry.isEmpty ? "an empty entry" : entry) isn't a host like example.edu or an origin like https://example.edu"
    }
}

private enum Rule: Equatable, Sendable {
    case host(String)
    case origin(scheme: String, host: String, port: Int?)

    init?(_ entry: String) {
        if entry.contains("://") {
            guard let parts = URLComponents(string: entry), let scheme = parts.scheme?.lowercased(), scheme != "file",
                  let host = parts.host?.lowercased(), Self.isHost(host), parts.path.isEmpty || parts.path == "/",
                  parts.query == nil, parts.fragment == nil, parts.user == nil else { return nil }
            self = .origin(scheme: scheme, host: host, port: parts.port ?? defaultPort(scheme))
            return
        }
        var host = entry.lowercased()
        if host.hasPrefix("*.") { host.removeFirst(2) }
        guard Self.isHost(host) else { return nil }
        self = .host(host)
    }

    func matches(scheme: String, host: String, port: Int?) -> Bool {
        switch self {
        case .host(let allowed):
            return (scheme == "https" || scheme == "http") && (host == allowed || host.hasSuffix("." + allowed))
        case .origin(let allowedScheme, let allowedHost, let allowedPort):
            return scheme == allowedScheme && host == allowedHost && port == allowedPort
        }
    }

    private static func isHost(_ text: String) -> Bool {
        let labels = text.split(separator: ".", omittingEmptySubsequences: false)
        return !text.isEmpty && labels.allSatisfy { label in
            !label.isEmpty && label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        }
    }
}

private func defaultPort(_ scheme: String) -> Int? {
    switch scheme {
    case "https": 443
    case "http": 80
    default: nil
    }
}
