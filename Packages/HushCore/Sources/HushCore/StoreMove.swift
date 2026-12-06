import Foundation

// WebKit's own folders let any app read a profile's data, so a launch moves it into the box until the box holds `WebKit Stores.moved`.
public enum StoreMove {
    public static let marker = "WebKit Stores.moved"

    public enum Step: Equatable, Sendable {
        case move(from: URL, to: URL)
        // Something wrote the new place first, so neither is touched and the launch says so.
        case clash(old: URL, new: URL)
        // A move across volumes copies and can stop halfway, so a plan with one moves nothing and the launch says so.
        case otherVolume(old: URL, new: URL)
    }

    public enum Skip: Equatable, Sendable {
        case done
        // A Release build's WebKit folders hold the user's stores, so its test instance moves none.
        case releaseTest
        // A test on the Mac's own home shares WebKit's folders with every other test, so no count of them means anything.
        case sharedHome
        // Without the folder's lock a second launch may run beside this one, so neither moves what the other's helpers hold.
        case unlocked
        // The stores move once, straight into the box, so a launch outside it moves none.
        case unguarded
        // Without the book no store can be told apart from one the book never named, so nothing moves.
        case unreadableBook
    }

    public static func skip(done: Bool, testing: Bool, debugBuild: Bool, ownHome: Bool, locked: Bool, guarded: Bool, bookReadable: Bool) -> Skip? {
        if done { return .done }
        if testing, !debugBuild { return .releaseTest }
        if testing, !ownHome { return .sharedHome }
        if !locked { return .unlocked }
        if !guarded { return .unguarded }
        if !bookReadable { return .unreadableBook }
        return nil
    }

    public enum Place: Equatable, Sendable { case old, folder }

    public struct Places: Equatable, Sendable {
        public var store: Place
        public var data: Place
        public init(store: Place, data: Place) {
            self.store = store
            self.data = data
        }
    }

    private static func base(_ library: URL, _ bundleID: String) -> URL? {
        guard !bundleID.isEmpty, bundleID != ".", bundleID != "..", !bundleID.contains("/") else { return nil }
        return library.appending(path: "WebKit", directoryHint: .isDirectory).appending(path: bundleID, directoryHint: .isDirectory)
    }

    public static func oldPlaces(of entry: ProfileList.Entry, library: URL, bundleID: String) -> (store: URL, data: URL)? {
        guard let id = entry.storeID, let base = base(library, bundleID),
              let data = ExtensionStorage.folder(library: library, bundleID: bundleID, controller: id) else { return nil }
        let store = base.appending(path: "WebsiteDataStore", directoryHint: .isDirectory)
            .appending(path: id.uuidString.lowercased(), directoryHint: .isDirectory)
        return (store, data)
    }

    private static func newPlaces(in folder: URL) -> (store: URL, data: URL) {
        (folder.appending(path: "WebKit", directoryHint: .isDirectory), ExtensionStorage.folder(inProfile: folder))
    }

    // Until the marker lands a profile opens each place where its data sits now, so a move that failed or never ran strands nothing.
    public static func places(of entry: ProfileList.Entry, in folder: URL, kept: Set<String>, skip: Skip?, library: URL, bundleID: String,
                              exists: (URL) -> Bool) -> Places {
        if kept.contains(entry.name) {
            let place: Place = entry.storeID == nil ? .folder : .old
            return Places(store: place, data: place)
        }
        switch skip {
        case .done?, .releaseTest?, .sharedHome?: return Places(store: .folder, data: .folder)
        case nil, .unlocked?, .unguarded?, .unreadableBook?: break
        }
        guard let (oldStore, oldData) = oldPlaces(of: entry, library: library, bundleID: bundleID) else { return Places(store: .folder, data: .folder) }
        let (store, data) = newPlaces(in: folder)
        func pick(_ old: URL, _ new: URL) -> Place { exists(old) && !exists(new) ? .old : .folder }
        return Places(store: pick(oldStore, store), data: pick(oldData, data))
    }

    // `keep` names the profiles a test made the old way with --hush-real-store, so the move leaves them for a later launch.
    public static func plan(entries: [ProfileList.Entry], profiles: URL, bundleID: String, library: URL, keep: Set<String>,
                            exists: (URL) -> Bool, sameVolume: (URL, URL) -> Bool) -> [Step] {
        var steps: [Step] = []
        for entry in entries where !keep.contains(entry.name) {
            guard let (store, data) = oldPlaces(of: entry, library: library, bundleID: bundleID) else { continue }
            let new = newPlaces(in: profiles.appending(path: entry.folder, directoryHint: .isDirectory))
            for (from, to) in [(store, new.store), (data, new.data)] where exists(from) {
                steps.append(exists(to) ? .clash(old: from, new: to) : .move(from: from, to: to))
            }
        }
        let across = steps.compactMap { step -> Step? in
            guard case .move(let from, let to) = step, !sameVolume(from, to) else { return nil }
            return .otherVolume(old: from, new: to)
        }
        return across.isEmpty ? steps : across
    }

    public struct Leftovers: Equatable, Sendable {
        public var named: Int
        public var unnamed: Int
        public init(named: Int, unnamed: Int) {
            self.named = named
            self.unnamed = unnamed
        }
    }

    // `children` answers nil for a folder it can't read, so the count says nobody knows and the marker waits.
    public static func leftovers(library: URL, bundleID: String, named ids: Set<UUID>, children: (URL) -> [String]?) -> Leftovers? {
        guard let base = base(library, bundleID) else { return nil }
        var left = Leftovers(named: 0, unnamed: 0)
        for parent in ["WebsiteDataStore", "WebExtensions"] {
            guard let names = children(base.appending(path: parent, directoryHint: .isDirectory)) else { return nil }
            for name in names where !name.hasPrefix(".") {
                if UUID(uuidString: name).map(ids.contains) == true { left.named += 1 } else { left.unnamed += 1 }
            }
        }
        return left
    }
}
