import Foundation

// WebKit forgets a context's grants at every launch, so Hush keeps each extension's here and hands them back before its load.
public struct ExtensionGrants: Codable, Equatable, Sendable {
    public struct Kind: Codable, Equatable, Sendable {
        public var granted: [String: Date]
        public var denied: [String: Date]
        // A load grants what the manifest asks for, so a required one the user took back is told apart from one an update added.
        public var required: [String]

        public init(granted: [String: Date] = [:], denied: [String: Date] = [:], required: [String] = []) {
            self.granted = granted
            self.denied = denied
            self.required = required
        }

        func restored(requiring wanted: Set<String>, keeping asked: (String) -> Bool, at now: Date) -> Kind {
            var granted = self.granted.filter { $0.value > now && asked($0.key) }
            let denied = self.denied.filter { $0.value > now && asked($0.key) }
            let known = Set(required)
            for name in wanted where !known.contains(name) && denied[name] == nil && granted[name] == nil { granted[name] = .distantFuture }
            return Kind(granted: granted, denied: denied, required: wanted.sorted())
        }
    }

    public var permissions: Kind
    public var sites: Kind
    public var allHosts: Bool

    public init(permissions: Kind = Kind(), sites: Kind = Kind(), allHosts: Bool = false) {
        self.permissions = permissions
        self.sites = sites
        self.allHosts = allHosts
    }

    // A grant made on a private tab lasts until the private windows close, so what only they granted stays out of the saved copy.
    public func leaving(permissions: Set<String>, sites: Set<String>) -> ExtensionGrants {
        var kept = self
        kept.permissions.granted = kept.permissions.granted.filter { !permissions.contains($0.key) }
        kept.sites.granted = kept.sites.granted.filter { !sites.contains($0.key) }
        return kept
    }

    private struct Record: Decodable {
        let grants: ExtensionGrants?
        init(from decoder: any Decoder) throws { grants = try? ExtensionGrants(from: decoder) }
    }

    // A record Hush can't read costs only its own extension, so each decodes alone, and nil means the file holds no list at all.
    public static func file(_ data: Data) -> (kept: [String: ExtensionGrants], unreadable: [String])? {
        guard let read = try? JSONDecoder().decode([String: Record].self, from: data) else { return nil }
        return (read.compactMapValues(\.grants), read.filter { $0.value.grants == nil }.keys.sorted())
    }

    // An update can drop a permission or a site, so a saved answer the manifest no longer asks for, required or optional, goes with it.
    public static func restored(_ saved: ExtensionGrants?, permissions: Set<String>, optional: Set<String>, sites: Set<String>,
                                asks: (String) -> Bool, allHosts asksAll: Bool, at now: Date) -> ExtensionGrants {
        let saved = saved ?? ExtensionGrants()
        let named = permissions.union(optional)
        return ExtensionGrants(permissions: saved.permissions.restored(requiring: permissions, keeping: named.contains, at: now),
                               sites: saved.sites.restored(requiring: sites, keeping: { sites.contains($0) || asks($0) }, at: now),
                               allHosts: saved.allHosts && asksAll)
    }
}
