import Foundation

public enum ExtensionWhere {
    // One entry per group of Spaces that share a profile, with the names of its Spaces and whether the group has the extension on.
    public static func text(_ groups: [(names: [String], on: Bool)]) -> String? {
        guard groups.count > 1 else { return nil }
        if groups.allSatisfy(\.on) { return "All Spaces" }
        let having = groups.filter(\.on).flatMap(\.names)
        if having.isEmpty { return nil }
        if having.count == 1 { return having[0] }
        return "\(having.count) of \(groups.flatMap(\.names).count) Spaces"
    }
}
