// Foundation's list format follows the Mac's locale and adds a serial comma in English, so Hush joins names itself to read the same everywhere.
public enum Prose {
    public static func and(_ items: [String]) -> String {
        guard let last = items.last else { return "" }
        return items.count == 1 ? last : items.dropLast().joined(separator: ", ") + " and " + last
    }
}
