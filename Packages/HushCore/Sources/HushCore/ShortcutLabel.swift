import Foundation

// A menu item's shortcut as the menu bar draws it, such as ⇧⌘C.
public enum ShortcutLabel {
    private static let symbols: [Character: String] = [
        "\u{f700}": "↑", "\u{f701}": "↓", "\u{f702}": "←", "\u{f703}": "→",
        "\t": "⇥", "\u{19}": "⇥", "\u{8}": "⌫", "\u{7f}": "⌫", "\r": "↩", "\u{1b}": "⎋",
    ]

    public static func text(key: String, function: Bool = false, control: Bool, option: Bool, shift: Bool, command: Bool) -> String {
        guard let first = key.first else { return "" }
        // A Shift shortcut's key equivalent is the uppercase letter, so the letter itself means Shift.
        let shifted = shift || (first.isLetter && first.isUppercase)
        let face = symbols[first] ?? key.uppercased()
        return (function ? "fn " : "") + (control ? "⌃" : "") + (option ? "⌥" : "") + (shifted ? "⇧" : "") + (command ? "⌘" : "") + face
    }
}
