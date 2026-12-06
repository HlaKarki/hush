import Foundation

// The user's own CSS and JavaScript for a site, kept by site like ZapList, so www.example.com and example.com wear the
// same Boost.
public struct BoostList: Codable, Equatable, Sendable {
    public struct Boost: Codable, Equatable, Sendable {
        public var css: String
        // Nil when blank, so boosts.json leaves it out and files from before scripts still read.
        public var js: String?
        public var on: Bool
        public init(css: String, js: String? = nil, on: Bool) {
            self.css = css
            self.js = js
            self.on = on
        }
    }

    public var sites: [String: Boost]

    public init(sites: [String: Boost] = [:]) {
        self.sites = sites
    }

    public func boost(for host: String) -> Boost? {
        ZapList.site(host).flatMap { sites[$0] }
    }

    // Both editors left blank mean no Boost, so the site drops out of boosts.json.
    public mutating func set(_ css: String, js: String, on: Bool, for host: String) {
        guard let site = ZapList.site(host) else { return }
        let script = Self.blank(js) ? nil : js
        sites[site] = Self.blank(css) && script == nil ? nil : Boost(css: css, js: script, on: on)
    }

    public func css(for host: String) -> String? {
        guard let boost = boost(for: host), boost.on, !Self.blank(boost.css) else { return nil }
        return boost.css
    }

    public func js(for host: String) -> String? {
        guard let boost = boost(for: host), boost.on else { return nil }
        return boost.js
    }

    private static func blank(_ text: String) -> Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}
