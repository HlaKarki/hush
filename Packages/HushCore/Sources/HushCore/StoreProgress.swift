import Foundation

public struct StoreProgress: Equatable, Sendable {
    public let received: Int
    public let total: Int?

    public init(received: Int, total: Int?) {
        self.received = received
        self.total = total
    }

    public var title: String {
        if let total, total > 0 { return "Adding \(min(100, max(0, received) * 100 / total))%" }
        if received >= 1_000_000 { return String(format: "Adding %.1f MB", Double(received) / 1_000_000) }
        if received >= 1000 { return "Adding \(received / 1000) KB" }
        return "Adding"
    }
}
