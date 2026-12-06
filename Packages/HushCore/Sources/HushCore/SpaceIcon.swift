// What a Space shows in the Space bar: its color dot, one emoji or letter, or one of Hush's own icons.
public enum SpaceIcon: Equatable, Sendable {
    case dot
    case text(String)
    case glyph(Glyph)

    public struct Glyph: Equatable, Sendable {
        // The name spaces.json and Claude's tools use. It is longer than one character, so it can't be mistaken for a letter.
        public let id: String
        public let symbol: String

        public init(id: String, symbol: String) {
            self.id = id
            self.symbol = symbol
        }

        public var label: String { id.prefix(1).uppercased() + id.dropFirst() }
    }

    public static let columns = 10

    public static let glyphs: [Glyph] = [
        ("home", "house"), ("work", "briefcase"), ("school", "graduationcap"), ("book", "book"), ("person", "person"),
        ("people", "person.2"), ("heart", "heart"), ("star", "star"), ("flag", "flag"), ("bookmark", "bookmark"),
        ("folder", "folder"), ("inbox", "tray"), ("document", "doc.text"), ("calendar", "calendar"), ("mail", "envelope"),
        ("chat", "bubble.left"), ("phone", "phone"), ("bell", "bell"), ("idea", "lightbulb"), ("tools", "hammer"),
        ("terminal", "terminal"), ("code", "chevron.left.forwardslash.chevron.right"), ("chip", "cpu"), ("globe", "globe"),
        ("paint", "paintbrush"), ("pencil", "pencil"), ("camera", "camera"), ("music", "music.note"), ("film", "film"),
        ("game", "gamecontroller"), ("cart", "cart"), ("card", "creditcard"), ("money", "banknote"), ("chart", "chart.bar"),
        ("plane", "airplane"), ("car", "car"), ("map", "map"), ("leaf", "leaf"), ("flame", "flame"), ("moon", "moon"),
    ].map { Glyph(id: $0.0, symbol: $0.1) }

    private static func trimmed(_ text: String?) -> String {
        (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // The bar has room for one character, so text that names no icon keeps its first one and nothing typed goes back to the dot.
    public static func stored(_ text: String?) -> String? {
        let typed = trimmed(text)
        if let glyph = glyphs.first(where: { $0.id == typed.lowercased() }) { return glyph.id }
        return typed.first.map(String.init)
    }

    public static func shown(_ stored: String?) -> SpaceIcon {
        guard let stored, let first = stored.first else { return .dot }
        if let glyph = glyphs.first(where: { $0.id == stored }) { return .glyph(glyph) }
        return .text(String(first))
    }

    // Claude gets an error for a longer value that names no icon, so a wrong name never turns into its first letter.
    public static func fits(_ text: String) -> Bool {
        let typed = trimmed(text)
        return typed.count <= 1 || glyphs.contains { $0.id == typed.lowercased() }
    }

    // nil is the field above the grid. Down from the field starts at the Space's own icon, so the keys start where the ring is.
    public static func step(from index: Int?, dx: Int, dy: Int, picked: String?) -> Int? {
        guard let index else {
            guard dy > 0 else { return nil }
            return glyphs.firstIndex { $0.id == picked } ?? 0
        }
        let rows = glyphs.count / columns
        let row = index / columns + dy
        guard row >= 0 else { return nil }
        let column = min(max(index % columns + dx, 0), columns - 1)
        return min(row, rows - 1) * columns + column
    }
}

extension SpaceIcon {
    // The shown Space's mark is bright and the others dim, so the bar reads as one row with one Space lit.
    public func strength(shown: Bool, hovered: Bool) -> Double {
        switch self {
        case .dot: shown ? 1 : hovered ? 0.8 : 0.55
        case .text(let text) where !SpaceInk.takesInk(text): shown ? 1 : hovered ? 0.8 : 0.5
        case .text, .glyph: shown ? 0.9 : hovered ? 0.6 : 0.35
        }
    }
}
