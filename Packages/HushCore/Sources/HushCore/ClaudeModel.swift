import Foundation

// The models Ask Claude offers. Claude Code takes each alias as the newest model of that family.
public enum ClaudeModel {
    public static let aliases = ["fable", "opus", "sonnet", "haiku"]
    // The levels Claude Code's --effort flag takes, in the order the card offers them.
    public static let efforts = ["low", "medium", "high", "xhigh", "max"]

    public struct Choice: Equatable, Sendable {
        public let model: String?
        public let title: String

        public init(model: String?, title: String) {
            self.model = model
            self.title = title
        }
    }

    public static func choices(account: String?) -> [Choice] {
        let named = aliases.map { Choice(model: $0, title: label($0)) }
        guard let account else { return [Choice(model: nil, title: "Default")] + named }
        return aliases.contains(account) ? named : [Choice(model: account, title: label(account))] + named
    }

    public static func label(_ model: String) -> String {
        var name = model
        var suffix = ""
        if name.lowercased().hasSuffix("[1m]") {
            name.removeLast(4)
            suffix = " 1M"
        }
        if aliases.contains(name) { return name.capitalized + suffix }
        let parts = name.split(separator: "-").map(String.init)
        guard parts.count >= 2, parts[0] == "claude", aliases.contains(parts[1]) else { return model }
        // A dated name ends in an 8 digit date, so only short numbers count as the version.
        let version = parts.dropFirst(2).prefix { $0.count <= 2 && $0.allSatisfy(\.isNumber) }
        return ([parts[1].capitalized] + (version.isEmpty ? [] : [version.joined(separator: ".")])).joined(separator: " ") + suffix
    }

    public static func effortLabel(_ effort: String) -> String {
        effort == "xhigh" ? "XHigh" : effort.capitalized
    }
}
