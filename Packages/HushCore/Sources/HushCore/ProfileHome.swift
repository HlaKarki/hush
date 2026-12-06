import Foundation

// macOS keeps other apps out of a group container, so the engine's profile (cookies, saved passwords, history) lives in one.
public enum ProfileHome {
    public struct Home: Equatable {
        public let dir: URL
        public let guarded: Bool
        public let moved: Bool

        public init(dir: URL, guarded: Bool, moved: Bool) {
            self.dir = dir
            self.guarded = guarded
            self.moved = moved
        }
    }

    public struct Unreachable: Error {}

    public static func marker(for old: URL) -> URL {
        old.deletingLastPathComponent().appending(path: old.lastPathComponent + ".moved")
    }

    public static func settle(old: URL, guarded: URL?, files: FileManager = .default) throws -> Home {
        let marker = marker(for: old)
        guard let guarded else {
            // A blank profile here would look like every sign-in was lost, so the launch stops instead.
            if files.fileExists(atPath: marker.path) { throw Unreachable() }
            return Home(dir: old, guarded: false, moved: false)
        }
        if files.fileExists(atPath: guarded.path) { return Home(dir: guarded, guarded: true, moved: false) }
        guard files.fileExists(atPath: old.path) else {
            // A moved profile whose folder can't even be listed is out of reach, so this is no first launch.
            let box = guarded.deletingLastPathComponent().path
            if files.fileExists(atPath: marker.path), (try? files.contentsOfDirectory(atPath: box)) == nil { throw Unreachable() }
            return Home(dir: guarded, guarded: true, moved: false)
        }
        do {
            try files.createDirectory(at: guarded.deletingLastPathComponent(), withIntermediateDirectories: true)
            try files.moveItem(at: old, to: guarded)
        } catch {
            return Home(dir: old, guarded: false, moved: false)
        }
        try? Data().write(to: marker)
        return Home(dir: guarded, guarded: true, moved: true)
    }
}
