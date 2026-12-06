import Foundation

// Chromium groups hosts into sites with this list, private suffixes like github.io included. Refresh Resources/public_suffix_list.dat from publicsuffix.org now and then.
public struct PublicSuffixList: Sendable {
    private var rules = Set<String>()
    // "ck" for the rule *.ck, and "www.ck" for the exception !www.ck.
    private var wildcards = Set<String>()
    private var exceptions = Set<String>()

    public init(text: String) {
        for line in text.split(whereSeparator: \.isNewline) {
            guard let rule = line.split(separator: " ").first?.lowercased(), !rule.hasPrefix("//") else { continue }
            if rule.hasPrefix("!") { exceptions.insert(String(rule.dropFirst())) }
            else if rule.hasPrefix("*.") { wildcards.insert(String(rule.dropFirst(2))) }
            else { rules.insert(rule) }
        }
    }

    public static let shared: PublicSuffixList = {
        guard let url = Bundle.module.url(forResource: "public_suffix_list", withExtension: "dat"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return PublicSuffixList(text: "") }
        return PublicSuffixList(text: text)
    }()

    // Nil for an address, an empty label, or a host that is itself a public suffix.
    public func registrableDomain(_ host: String) -> String? {
        var name = host.lowercased()
        if name.hasSuffix(".") { name.removeLast() }
        let labels = name.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard !name.contains(":"), !name.hasPrefix("["), !labels.contains(where: \.isEmpty),
              !(labels.count == 4 && labels.allSatisfy { $0.allSatisfy(\.isNumber) }) else { return nil }
        let tail = { (from: Int) in labels[from...].joined(separator: ".") }
        let suffix: Int
        if let i = labels.indices.first(where: { exceptions.contains(tail($0)) }) {
            suffix = labels.count - i - 1
        } else if let i = labels.indices.first(where: { rules.contains(tail($0)) || ($0 + 1 < labels.count && wildcards.contains(tail($0 + 1))) }) {
            suffix = labels.count - i
        } else {
            suffix = 1
        }
        return suffix < labels.count ? tail(labels.count - suffix - 1) : nil
    }
}
