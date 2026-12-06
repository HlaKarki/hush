import Foundation

// Where the user turned Developer Mode on or off. A dev server's host shows the bar until the user turns it off, any other site only
// once the user turns it on.
public struct DevModeFile: Codable, Equatable, Sendable {
    public var on: [String]
    public var off: [String]

    public init(on: [String] = [], off: [String] = []) {
        self.on = on
        self.off = off
    }

    // A hand edit can leave out a list, so a missing one reads as empty.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        on = try values.decodeIfPresent([String].self, forKey: .on) ?? []
        off = try values.decodeIfPresent([String].self, forKey: .off) ?? []
    }

    public static func isLocal(_ host: String) -> Bool {
        let name = normal(host)
        if name == "localhost" || name.hasSuffix(".localhost") || name == "::1" || name == "0.0.0.0" { return true }
        if name.hasSuffix(".test") || name.hasSuffix(".local") { return true }
        let parts = name.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 4 && parts.allSatisfy { UInt8($0) != nil } && parts[0] == "127"
    }

    // Each port of a dev host is still that one host, and every subdomain of a public site shares the site's switch.
    public static func key(_ host: String) -> String? {
        let name = normal(host)
        guard !name.isEmpty else { return nil }
        return isLocal(name) ? name : site(name)
    }

    public func shows(_ host: String) -> Bool {
        guard let key = Self.key(host) else { return false }
        return Self.isLocal(key) ? !off.contains(key) : on.contains(key)
    }

    public func toggled(_ host: String) -> DevModeFile {
        guard let key = Self.key(host) else { return self }
        var file = self
        if Self.isLocal(key) {
            if file.off.contains(key) { file.off.removeAll { $0 == key } } else { file.off.append(key) }
        } else {
            if file.on.contains(key) { file.on.removeAll { $0 == key } } else { file.on.append(key) }
        }
        return file
    }

    private static func site(_ host: String) -> String? {
        var name = host.trimmingCharacters(in: .whitespaces).lowercased()
        if name.hasSuffix(".") { name.removeLast() }
        return name.isEmpty ? nil : PublicSuffixList.shared.registrableDomain(name) ?? name
    }

    private static func normal(_ host: String) -> String {
        var name = host.trimmingCharacters(in: .whitespaces).lowercased()
        if name.hasPrefix("["), name.hasSuffix("]") { name = String(name.dropFirst().dropLast()) }
        if name.hasSuffix(".") { name.removeLast() }
        return name
    }
}
