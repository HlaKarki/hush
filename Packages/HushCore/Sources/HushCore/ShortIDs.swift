import Foundation

// tabs_list names each tab and folder by the start of its id, so Claude passes a few characters back to the sidebar tools.
public enum ShortIDs {
    public static let length = 6
    public static let shortest = 4

    public enum Match: Equatable, Sendable {
        case one(String)
        case ambiguous
        case unknown
    }

    // Each id's first 6 characters, lowercased with the dashes dropped, made longer only where two ids share them.
    public static func make(_ ids: [String]) -> [String: String] {
        let keys = ids.map(key)
        var result: [String: String] = [:]
        for (index, id) in ids.enumerated() {
            let mine = keys[index]
            var count = min(length, mine.count)
            while count < mine.count, keys.indices.contains(where: { $0 != index && keys[$0].hasPrefix(mine.prefix(count)) }) {
                count += 1
            }
            result[id] = String(mine.prefix(count))
        }
        return result
    }

    // Claude may copy the brackets tabs_list writes around an id, so they drop with the spaces.
    public static func match(_ text: String, in ids: [String]) -> Match {
        let typed = key(text.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "[]"))))
        guard typed.count >= shortest else { return .unknown }
        let hits = ids.filter { key($0).hasPrefix(typed) }
        switch hits.count {
        case 1: return .one(hits[0])
        case 0: return .unknown
        default: return .ambiguous
        }
    }

    private static func key(_ id: String) -> String { id.lowercased().replacingOccurrences(of: "-", with: "") }
}
