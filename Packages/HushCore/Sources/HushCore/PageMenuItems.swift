// Hush adds and takes out items of WebKit's page menu, which can leave separators at its ends or side by side.
public enum PageMenuItems {
    // The indexes that stay, from each item's isSeparatorItem.
    public static func keep(separators: [Bool]) -> [Int] {
        var kept: [Int] = []
        for (index, separator) in separators.enumerated() {
            if separator, kept.last.map({ separators[$0] }) ?? true { continue }
            kept.append(index)
        }
        if let last = kept.last, separators[last] { kept.removeLast() }
        return kept
    }
}
