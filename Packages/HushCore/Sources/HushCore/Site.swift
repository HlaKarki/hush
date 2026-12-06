import Foundation

// Arc's Peek opens for links to other sites, and the engine offers no public suffix list, so this keeps a short one.
public enum Site {
    private static let secondLevels: Set<String> = ["co", "com", "net", "org", "ac", "gov", "edu", "ne", "or", "go", "gob", "mil"]

    public static func differs(_ from: URL?, _ to: URL?) -> Bool {
        guard let from = key(from), let to = key(to) else { return false }
        return from != to
    }

    // Unlike differs, a page that isn't on the web is on no site, so nothing it shows carries over.
    public static func same(_ a: URL?, _ b: URL?) -> Bool {
        guard let a = key(a), let b = key(b) else { return false }
        return a == b
    }

    static func key(_ url: URL?) -> String? {
        guard let url, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              var host = url.host(percentEncoded: false)?.lowercased(), !host.isEmpty else { return nil }
        if host.hasSuffix(".") { host.removeLast() }
        let labels = host.split(separator: ".").map(String.init)
        if host.contains(":") || labels.count < 2 || labels.allSatisfy({ $0.allSatisfy(\.isNumber) }) { return host }
        let keep = labels.count >= 3 && labels[labels.count - 1].count == 2 && secondLevels.contains(labels[labels.count - 2]) ? 3 : 2
        return labels.suffix(keep).joined(separator: ".")
    }
}
