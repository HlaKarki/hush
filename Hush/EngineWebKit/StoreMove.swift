import Foundation
import HushCore
import WebKit

// Hush before the box kept each profile's data in WebKit's own folders. Remove this file, StoreMove in HushCore, its calls in HushEngine and
// --hush-real-store once no install from before the box is left.
extension StoreMove {
    static let realStore = "--hush-real-store="

    // A Release build's WebKit folders hold the user's own stores, so a test instance of one never makes or moves a store there.
    private static var debugBuild: Bool { Bundle.main.bundleIdentifier?.hasSuffix(".debug") == true }

    private static func kept(testing: Bool, args: [String]) -> Set<String> {
        testing ? Set(args.filter { $0.hasPrefix(realStore) }.map { String($0.dropFirst(realStore.count)) }) : []
    }

    // WebKit's own folders follow a test's home of its own, so the move and its count see only that test's stores.
    private static let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
    private static var bundle: String { Bundle.main.bundleIdentifier ?? "" }
    private static let ownHome: Bool = {
        guard let real = getpwuid(getuid())?.pointee.pw_dir.map({ String(cString: $0) }) else { return false }
        return library.standardizedFileURL.path != URL(fileURLWithPath: real).appending(path: "Library").standardizedFileURL.path
    }()

    private static func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    static func skip(dataDir: URL, testing: Bool, locked: Bool, guarded: Bool, bookReadable: Bool) -> Skip? {
        skip(done: exists(dataDir.appending(path: marker)), testing: testing, debugBuild: debugBuild, ownHome: ownHome,
             locked: locked, guarded: guarded, bookReadable: bookReadable)
    }

    // A test names a profile with --hush-real-store so it gets both the way Hush before the box made them, which the move then finds.
    @MainActor static func opening(_ entry: ProfileList.Entry, in folder: URL, skip: Skip?, testing: Bool, args: [String])
        -> (store: WKWebsiteDataStore?, extensions: UUID?) {
        let keep = kept(testing: testing, args: args)
        if keep.contains(entry.name), !debugBuild || !ownHome {
            Log.line("FAIL webkit: \(realStore) needs a Debug build with a home of its own, so the profile keeps its folder's store")
            return (nil, nil)
        }
        guard let id = entry.storeID else { return (nil, nil) }
        let found = places(of: entry, in: folder, kept: keep, skip: skip, library: library, bundleID: bundle, exists: exists)
        return (found.store == .old ? WKWebsiteDataStore(forIdentifier: id) : nil, found.data == .old ? id : nil)
    }

    // A deleted profile can still have data where the build before the box kept it, so its folder's removal takes that too.
    static func oldPlaces(of entry: ProfileList.Entry, skip: Skip?) -> [URL] {
        guard skip != .sharedHome, skip != .releaseTest, let (store, data) = oldPlaces(of: entry, library: library, bundleID: bundle) else { return [] }
        return [store, data].filter(exists)
    }

    // WebKit's helpers hold a store's files once a profile opens it, so the move runs at boot before the first profile.
    @MainActor static func run(skip: Skip?, entries: [ProfileList.Entry], named: Set<UUID>, dataDir: URL, testing: Bool, args: [String]) {
        switch skip {
        case .done?, .unlocked?: return
        case .releaseTest?: return Log.line("webkit: a Release test instance moves no store, since that build's WebKit folders hold the user's")
        case .sharedHome?: return Log.line("webkit: a test on the Mac's own home moves no store, since every test shares WebKit's folders there")
        case .unguarded?: return Log.line("webkit: the engine folder sits outside the box, so every old store stays where it is")
        case .unreadableBook?: return Log.line("FAIL webkit: the profile book can't be read, so no store moved")
        case nil: break
        }
        let files = FileManager.default
        let keep = kept(testing: testing, args: args)
        let steps = plan(entries: entries, profiles: dataDir.appending(path: "User Data", directoryHint: .isDirectory), bundleID: bundle,
                         library: library, keep: keep, exists: exists, sameVolume: sameVolume)
        var clean = true
        var across = 0
        for step in steps {
            switch step {
            case .move(let from, let to):
                let what = to.lastPathComponent == "WebKit" ? "store" : "extension data"
                do {
                    try files.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try files.moveItem(at: from, to: to)
                    Log.line("webkit: a profile's \(what) moved into its folder")
                } catch {
                    clean = false
                    Log.line("FAIL webkit: a profile's \(what) didn't move into its folder: \((error as NSError).domain) \((error as NSError).code)")
                }
            case .clash:
                clean = false
                Log.line("FAIL webkit: a profile's data sits both in its folder and in WebKit's own, so neither moved")
            case .otherVolume:
                clean = false
                across += 1
            }
        }
        if across > 0 { Log.line("FAIL webkit: \(across) old folders sit on another volume than the box, so nothing moved") }
        guard keep.isEmpty else { return }
        switch leftovers(library: library, bundleID: bundle, named: named, children: children) {
        case let left? where left.named + left.unnamed == 0:
            guard clean else { break }
            files.createFile(atPath: dataDir.appending(path: marker).path, contents: Data())
            Log.line("webkit: every store sits in its profile's folder")
        case let left?:
            Log.line("FAIL webkit: old stores or extension folders are still in WebKit's own folders, \(left.named) the book names and "
                     + "\(left.unnamed) it never named, so the move isn't done")
        case nil: Log.line("FAIL webkit: WebKit's own folders can't be read, so the move isn't done")
        }
    }

    // A folder that isn't there holds nothing, while one that can't be read may hold anything.
    private static func children(_ folder: URL) -> [String]? {
        guard exists(folder) else { return [] }
        return try? FileManager.default.contentsOfDirectory(atPath: folder.path)
    }

    // The new place doesn't exist yet, so its volume is the one of the nearest folder above it that does.
    private static func sameVolume(_ from: URL, _ to: URL) -> Bool {
        func volume(_ url: URL) -> NSObject? {
            var place = url
            while !exists(place), place.path != "/" { place = place.deletingLastPathComponent() }
            return (try? place.resourceValues(forKeys: [.volumeIdentifierKey]))?.volumeIdentifier as? NSObject
        }
        guard let one = volume(from), let other = volume(to) else { return false }
        return one.isEqual(other)
    }
}
