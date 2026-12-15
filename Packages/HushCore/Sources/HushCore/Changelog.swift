import Foundation

public struct ChangelogLine: Equatable, Sendable {
    public let release: String
    public let kind: String
    public let group: String?
    public let text: String

    public init(release: String, kind: String, group: String?, text: String) {
        self.release = release
        self.kind = kind
        self.group = group
        self.text = text
    }
}

public enum Changelog {
    public static func parse(_ markdown: String) -> [ChangelogLine] {
        var lines: [ChangelogLine] = []
        var release = ""
        var kind = ""
        var group: String?
        for raw in markdown.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("### ") {
                kind = String(line.dropFirst(4)).trimmingCharacters(in: .whitespaces)
                group = nil
            } else if line.hasPrefix("## ") {
                release = String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                kind = ""
                group = nil
            } else if line.hasPrefix("- ") {
                let text = String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                if !text.isEmpty { lines.append(ChangelogLine(release: release, kind: kind, group: group, text: text)) }
            } else if !kind.isEmpty, line.hasSuffix(":"), !line.hasPrefix("#") {
                let title = String(line.dropLast()).trimmingCharacters(in: .whitespaces)
                group = title.isEmpty ? nil : title
            }
        }
        return lines
    }
}

public enum WhatsNew {
    public static let headlineLimit = 3

    public struct Result: Equatable, Sendable {
        public let headlines: [String]
        public let more: Int
        public let baseline: Set<String>?
    }

    // Hush with no record starts counting from this build, so a first launch shows nothing.
    public static func unseen(_ lines: [ChangelogLine], seen: Set<String>?) -> Result {
        guard let seen else { return Result(headlines: [], more: 0, baseline: Set(lines.map(\.text))) }
        var titles: [String] = []
        var groups = Set<String>()
        for line in lines where !seen.contains(line.text) {
            if let group = line.group {
                if groups.insert(group).inserted { titles.append(group) }
            } else {
                titles.append(line.text.replacingOccurrences(of: "`", with: ""))
            }
        }
        return Result(headlines: Array(titles.prefix(headlineLimit)), more: max(0, titles.count - headlineLimit), baseline: nil)
    }
}
