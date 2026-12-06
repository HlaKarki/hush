import Foundation

// This session's downloads from the user's tabs, newest first, as the downloads panel lists them.
public struct DownloadList: Equatable {
    public enum State: String, Sendable {
        case running, done, failed, cancelled
    }

    public struct Entry: Equatable, Sendable {
        public let id: String
        public var path: String
        public var state: State
        public var received: Int64
        public var total: Int64

        public var name: String { (path as NSString).lastPathComponent }

        public var detail: String {
            switch state {
            case .running: total > 0 ? "\(received * 100 / total)%" : Self.size(received)
            case .done: Self.size(max(received, total))
            case .failed: "Failed"
            case .cancelled: "Cancelled"
            }
        }

        // A server that never sent a size leaves nothing to fill, so only a running download with a total has progress.
        public var progress: Double? { state == .running && total > 0 ? min(Double(received) / Double(total), 1) : nil }

        public var tip: String {
            switch state {
            case .running: total > 0 ? "\(Self.size(received)) of \(Self.size(total))" : Self.size(received)
            case .done: (path as NSString).abbreviatingWithTildeInPath
            case .failed, .cancelled: name
            }
        }

        static func size(_ bytes: Int64) -> String {
            let formatter = ByteCountFormatter()
            formatter.countStyle = .file
            formatter.allowsNonnumericFormatting = false
            return formatter.string(fromByteCount: bytes)
        }
    }

    public static let limit = 20
    public private(set) var rows: [Entry] = []
    private var gone: Set<String> = []

    public init() {}

    // How full the Downloads button's ring is, nil with nothing running.
    public var ring: Double? {
        let running = rows.filter { $0.state == .running }
        guard !running.isEmpty else { return nil }
        let sized = running.filter { $0.total > 0 }
        // A download with no size can't fill anything, so the ring shows a still quarter for it.
        guard !sized.isEmpty else { return 0.25 }
        return min(Double(sized.reduce(0) { $0 + $1.received }) / Double(sized.reduce(0) { $0 + $1.total }), 1)
    }

    // True when the download is new or its state changed, so the caller toasts and logs once per change.
    @discardableResult
    public mutating func update(id: String, path: String, state: State, received: Int64, total: Int64) -> Bool {
        guard !gone.contains(id) else { return false }
        let entry = Entry(id: id, path: path, state: state, received: received, total: total)
        if let index = rows.firstIndex(where: { $0.id == id }) {
            let changed = rows[index].state != state
            rows[index] = entry
            return changed
        }
        rows.insert(entry, at: 0)
        // A running download stays listed so the user can still stop it.
        while rows.count > Self.limit, let oldest = rows.lastIndex(where: { $0.state != .running }) {
            gone.insert(rows.remove(at: oldest).id)
        }
        return true
    }

    public mutating func remove(_ id: String) {
        rows.removeAll { $0.id == id }
        gone.insert(id)
    }
}
