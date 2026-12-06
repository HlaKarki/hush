// A pasted block of lines draws as several lines in a one-line field, so each run of white space with a line break in it
// becomes one space, as in Chrome's address bar, and a run at either end goes away.
public enum OneLine {
    public static func join(_ text: String) -> String {
        var joined = ""
        var gap = ""
        var broken = false
        for character in text {
            if character.isWhitespace {
                gap.append(character)
                broken = broken || character.isNewline
                continue
            }
            if !broken { joined += gap } else if !joined.isEmpty { joined += " " }
            gap = ""
            broken = false
            joined.append(character)
        }
        return broken ? joined : joined + gap
    }

    // Both places count UTF-16 units, as a field editor's selection does.
    public static func caret(_ at: Int, in text: String) -> Int {
        let before = String(decoding: Array(text.utf16.prefix(at)), as: UTF16.self)
        return min(join(before + "x").utf16.count - 1, join(text).utf16.count)
    }
}
