import Foundation
import HushCore

// The extensions the user keeps in every Space, in extensions.json. Spaces on one engine profile hold one copy of each
// extension, so each profile gets a shared extension installed when it loads, or at once when the user shares it while the
// profile is loaded.
@MainActor
final class SharedExtensions {
    private let store: JSONStore<ExtensionShares>
    private var file: URL { store.file }
    var shares: ExtensionShares { store.value }
    // The engine keeps no path for an unpacked extension, so Hush remembers the ones it loaded this launch.
    private var folders: [String: String] = [:]
    // Keyed by profile folder.
    private var running: Set<String> = []
    private var again: Set<String> = []
    var onFailure: ((_ name: String, _ folder: String) -> Void)?
    var spacesOn: ((_ folder: String) -> [String])?
    // Whether any Space's profile still has its own copy of a packed extension, loaded or not.
    var holds: ((_ id: String) -> Bool)?
    // Whether any Space's copy came from the Chrome Web Store, so another Space's copy of the kept file is marked the same.
    var fromStore: ((_ id: String) -> Bool)?
    var onSettled: ((HushProfile) -> Void)?
    private var packedFiles: URL { file.deletingLastPathComponent().appending(path: "extension-files") }

    init(file: URL) {
        store = JSONStore(file: file, empty: ExtensionShares())
    }

    func remember(_ id: String, folder: String) { folders[id] = folder }

    // A profile unpacks a packed file into its own folder, so another Space's install needs the file itself.
    func keep(_ id: String, file packed: String) {
        let kept = packedFiles.appending(path: id)
        guard packed != kept.path else { return }
        let files = FileManager.default
        do {
            try files.createDirectory(at: packedFiles, withIntermediateDirectories: true)
            let fresh = packedFiles.appending(path: "new-\(id)")
            try? files.removeItem(at: fresh)
            try files.copyItem(atPath: packed, toPath: fresh.path)
            _ = try files.replaceItemAt(kept, withItemAt: fresh)
            folders[id] = kept.path
        } catch {
            Log.line("extension \(id) kept no packed file: \((error as NSError).code)")
        }
    }

    // All Spaces installs from the kept file, so it stays while the extension is shared or any Space still holds a copy.
    func dropUnheldFiles() {
        let files = FileManager.default
        for kept in (try? files.contentsOfDirectory(at: packedFiles, includingPropertiesForKeys: nil)) ?? [] {
            let id = kept.lastPathComponent
            guard ExtensionID.isID(id), !shares.isShared(id), holds?(id) == false else { continue }
            try? files.removeItem(at: kept)
            if folders[id] == kept.path { folders[id] = nil }
            Log.line("extension \(id) left its last Space, so its kept file went")
        }
    }

    // The folders are only this launch's, so after a relaunch an extension's kept file is found by its id.
    func folder(of id: String) -> String? {
        if let known = folders[id] ?? shares.shared.first(where: { $0.id == id })?.path { return known }
        let kept = packedFiles.appending(path: id)
        return ExtensionID.isID(id) && FileManager.default.fileExists(atPath: kept.path) ? kept.path : nil
    }

    func kept(_ id: String) -> String? {
        let kept = packedFiles.appending(path: id)
        return ExtensionID.isID(id) && FileManager.default.fileExists(atPath: kept.path) ? kept.path : nil
    }

    func canShare(_ item: InstalledExtension) -> Bool { item.fromStore || folder(of: item.id) != nil }

    func change(_ edit: (inout ExtensionShares) -> Void) {
        var next = shares
        edit(&next)
        set(next)
    }

    private func set(_ next: ExtensionShares) {
        guard next != shares else { return }
        store.value = next
        store.save()
    }

    // A change that lands while a profile settles runs the plan once more, so two settles never install one extension twice.
    func settle(_ profile: HushProfile) {
        let folder = profile.folder
        guard running.insert(folder).inserted else {
            again.insert(folder)
            return
        }
        Task {
            await profile.extensionsLoaded()
            repeat {
                again.remove(folder)
                let group = spacesOn?(folder) ?? []
                guard !group.isEmpty else { break }
                let plan = ExtensionPlan.steps(shares, spaces: group, installed: profile.heldExtensionIDs())
                set(plan.shares)
                for step in plan.steps { await run(step, in: folder, profile) }
            } while again.contains(folder)
            running.remove(folder)
            onSettled?(profile)
        }
    }

    private func run(_ step: ExtensionStep, in folder: String, _ profile: HushProfile) async {
        switch step {
        case .uninstall(let id):
            profile.uninstallExtension(id)
            Log.line("shared extension \(id) removed from \(folder)")
            dropUnheldFiles()
        case .install(let id, let path):
            let failure: String?
            var isFolder: ObjCBool = false
            if let path, FileManager.default.fileExists(atPath: path, isDirectory: &isFolder), !isFolder.boolValue {
                switch await profile.installPacked(path, fromStore: fromStore?(id) ?? false) {
                case .success(let made) where made.outcome == .removed: return
                case .success: failure = nil
                case .failure(let why): failure = "its file didn't install, \(why.code)"
                }
            } else if let path {
                failure = await profile.installUnpacked(path).ok ? nil : "its folder didn't load"
            } else {
                // A shared store install saved with no kept file has nothing for WebKit to install, so it is skipped.
                return Log.line("shared extension \(id) has no file for \(folder)")
            }
            guard let failure else { return Log.line("shared extension \(id) added to \(folder)") }
            Log.line("shared extension \(id) not added to \(folder): \(failure)")
            onFailure?(shares.shared.first { $0.id == id }?.name ?? id, folder)
        }
    }
}
