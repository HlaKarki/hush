// An extension can write any number of lines into Hush's log, so each kind gets a fixed count per launch, the last of which says so.
public struct LogCap: Sendable {
    public enum Line: Sendable, Equatable { case line, last }

    public let most: Int
    public private(set) var used = 0

    public init(_ most: Int) { self.most = most }

    public mutating func take() -> Line? {
        guard used < most else { return nil }
        used += 1
        return used == most ? .last : .line
    }

    // Logs the text through `log` while the cap has room, and the closing line with the last one. Answers whether it logged.
    @discardableResult
    public mutating func say(_ text: @autoclosure () -> String, last: @autoclosure () -> String, to log: (String) -> Void) -> Bool {
        guard let line = take() else { return false }
        log(text())
        if line == .last { log(last()) }
        return true
    }
}
