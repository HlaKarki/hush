import Foundation

// What the user hid with Zap, by site. A site is the host without www., so www.example.com and example.com share zaps.
public struct ZapList: Codable, Equatable, Sendable {
    public var sites: [String: [String]]

    public init(sites: [String: [String]] = [:]) {
        self.sites = sites
    }

    public static func site(_ host: String) -> String? { SiteList.parse(host).first }

    public func selectors(for host: String) -> [String] {
        Self.site(host).flatMap { sites[$0] } ?? []
    }

    public mutating func add(_ selector: String, for host: String) {
        guard let site = Self.site(host), !selector.isEmpty else { return }
        var list = sites[site] ?? []
        if !list.contains(selector) { list.append(selector) }
        sites[site] = list
    }

    public mutating func undo(for host: String) -> String? {
        guard let site = Self.site(host), var list = sites[site], let last = list.popLast() else { return nil }
        sites[site] = list.isEmpty ? nil : list
        return last
    }

    // A page's CSS parser drops a rule it can't read, so each selector gets its own rule.
    public static func css(_ selectors: [String]) -> String {
        selectors.map { "\($0) { display: none !important; }" }.joined(separator: "\n")
    }
}
