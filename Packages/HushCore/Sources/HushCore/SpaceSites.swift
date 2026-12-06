import Foundation

// Which hosts the user used in each Space and when. A task reads it to hear where a site's sign-in may be, so no other Space's
// profile has to load for the answer.
public struct SpaceSites: Codable, Equatable, Sendable {
    public struct Holder: Equatable, Sendable {
        public let space: String
        public let last: Date

        public init(space: String, last: Date) {
            self.space = space
            self.last = last
        }
    }

    public static let keepDays = 400.0
    public static let keepHosts = 4000
    // Every page load on a site would rewrite the file, so a repeat inside the hour changes nothing.
    static let step = 3600.0

    public private(set) var spaces: [String: [String: Double]] = [:]
    public private(set) var filled: [String] = []

    public init() {}

    public static func host(of url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = url.host()?.lowercased(), !host.isEmpty else { return nil }
        return host
    }

    public static func host(ofAllowed entry: String) -> String? {
        var text = entry.trimmingCharacters(in: .whitespaces).lowercased()
        guard !text.isEmpty, text != "*" else { return nil }
        if text.contains("://") { return URLComponents(string: text)?.host.flatMap { $0.isEmpty ? nil : $0 } }
        if text.hasPrefix("*.") { text.removeFirst(2) }
        return text.isEmpty ? nil : text
    }

    // True when the file needs a save.
    public mutating func note(_ host: String, in space: String, at time: Date) -> Bool {
        let host = host.lowercased()
        let stamp = time.timeIntervalSince1970
        guard !host.isEmpty else { return false }
        if let last = spaces[space]?[host], stamp - last < Self.step { return false }
        spaces[space, default: [:]][host] = stamp
        return true
    }

    public mutating func merge(_ visits: [(host: String, last: Date)], into space: String, now: Date) {
        var hosts = spaces[space] ?? [:]
        for visit in visits {
            let host = visit.host.lowercased()
            guard !host.isEmpty else { continue }
            hosts[host] = max(hosts[host] ?? 0, visit.last.timeIntervalSince1970)
        }
        spaces[space] = hosts
        if !filled.contains(space) { filled = (filled + [space]).sorted() }
        prune(now: now)
    }

    public mutating func prune(now: Date) {
        let floor = now.timeIntervalSince1970 - Self.keepDays * 86400
        for (space, all) in spaces {
            var hosts = all.filter { $0.value >= floor }
            if hosts.count > Self.keepHosts {
                let kept = hosts.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.prefix(Self.keepHosts)
                hosts = Dictionary(uniqueKeysWithValues: kept.map { ($0.key, $0.value) })
            }
            spaces[space] = hosts.isEmpty ? nil : hosts
        }
    }

    public mutating func drop(_ space: String) {
        spaces[space] = nil
        filled.removeAll { $0 == space }
    }

    // A site covers a host that equals it, sits under it or is a parent of it, so google.com finds accounts.google.com
    // and app.linear.app finds linear.app. The caller leaves out its own Space and the others on its profile.
    public func holders(of site: String, besides group: [String]) -> [Holder] {
        spaces.keys.filter { !group.contains($0) }.compactMap { space in last(of: site, in: space).map { Holder(space: space, last: $0) } }
            .sorted { ($0.last, $1.space) > ($1.last, $0.space) }
    }

    public func last(of site: String, in space: String) -> Date? {
        let site = site.lowercased()
        guard !site.isEmpty, let hosts = spaces[space] else { return nil }
        return hosts.filter { $0.key == site || $0.key.hasSuffix("." + site) || site.hasSuffix("." + $0.key) }.values.max()
            .map { Date(timeIntervalSince1970: $0) }
    }
}
