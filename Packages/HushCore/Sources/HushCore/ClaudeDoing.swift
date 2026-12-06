// The one line a tab Claude drives shows of what Claude does there.
public enum ClaudeDoing {
    public static let length = 60

    // A read between two acts would make the line flicker, so a read names itself only when nothing shows yet.
    public static func next(_ current: String?, tool: String, doing: String?) -> String? {
        switch tool {
        case "execute": return doing.flatMap(clean) ?? "Working in the page"
        case "snapshot": return current ?? "Reading the page"
        case "screenshot": return current ?? "Looking at the page"
        default: return current
        }
    }

    static func clean(_ text: String) -> String? {
        guard var line = ClaudeStream.firstLine(text) else { return nil }
        while line.hasSuffix(".") { line.removeLast() }
        guard !line.isEmpty else { return nil }
        return line.count > length ? String(line.prefix(length - 1)) + "…" : line
    }
}
