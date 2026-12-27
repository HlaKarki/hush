// A task's pictures run 1.png, 2.jpg and on, in a folder that also holds pictures under other names, like frame-webkit-3.jpg.
public enum ShotNumber {
    public static func next(after names: [String]) -> Int {
        (names.compactMap(number).max() ?? 0) + 1
    }

    // An agent can name a shot itself, so a number past 999,999,999 is passed over and a timestamp or a huge name can't steer the count.
    private static func number(_ name: String) -> Int? {
        let parts = name.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2, ["png", "jpg"].contains(parts[1].lowercased()), parts[0].utf8.allSatisfy((48...57).contains),
              let number = Int(parts[0]), (1...999_999_999).contains(number) else { return nil }
        return number
    }
}
