import Foundation

// What a site's notification shows as a macOS banner.
public struct SiteBanner: Equatable, Sendable {
    public struct Button: Equatable, Sendable {
        public let index: Int
        public let title: String

        public init(index: Int, title: String) {
            self.index = index
            self.title = title
        }
    }

    public let title: String
    public let site: String
    public let body: String
    public let buttons: [Button]
    public let sound: Bool

    public init(title: String, message: String, context: String, origin: URL?, buttons: [(title: String, typed: Bool)],
                replaces: Bool, renotify: Bool) {
        self.title = title
        body = message
        let named = context.trimmingCharacters(in: .whitespacesAndNewlines)
        // The engine names an http site by its whole origin, so an address shows as its host and port, as the permission prompt names a site.
        let address = named.isEmpty ? origin : URL(string: named).flatMap { $0.scheme != nil && $0.host != nil ? $0 : nil }
        site = address.map(Self.name) ?? named
        // A banner's button can't take typed text, so a reply button stays out and the others keep the index the site gave them.
        self.buttons = buttons.enumerated().filter { !$0.element.typed }.map { Button(index: $0.offset, title: $0.element.title) }
        // A site that replaces its own notification asks for a new alert with renotify, so a plain replacement stays quiet.
        sound = !replaces || renotify
    }

    // macOS takes a banner's buttons from a category registered ahead of the post, so banners with the same buttons share one.
    public var category: String {
        (["site"] + buttons.map { "\($0.index)\u{1e}\($0.title)" }).joined(separator: "\u{1f}")
    }

    private static func name(_ address: URL) -> String {
        let host = address.host ?? ""
        return (host.hasPrefix("www.") ? String(host.dropFirst(4)) : host) + (address.port.map { ":\($0)" } ?? "")
    }

    public static func action(for button: Int) -> String { "button-\(button)" }

    public static func button(of action: String) -> Int? {
        guard action.hasPrefix("button-"), let index = Int(action.dropFirst(7)), index >= 0 else { return nil }
        return index
    }
}
