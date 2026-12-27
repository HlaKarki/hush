import Foundation
import HushCore
import WebKit

private let unpacking = "tmp-"
private let leaving = "gone-"

@MainActor
private final class PackedQueue {
    private static let queues = NSMapTable<ProfileExtensions, PackedQueue>.weakToStrongObjects()
    var tail: Task<Void, Never>?

    static func of(_ host: ProfileExtensions) -> PackedQueue {
        if let made = queues.object(forKey: host) { return made }
        let made = PackedQueue()
        queues.setObject(made, forKey: host)
        return made
    }
}

private struct Unpacked: Sendable {
    let tree: URL
    let id: String
    let name: String
    let version: String
}

extension ProfileExtensions {
    // One packed file unpacks at a time in a profile, so a temp folder left from before is always a dead one.
    private func queued<Made: Sendable>(_ job: @escaping @MainActor (ProfileExtensions) async -> Result<Made, PackedFailure>) async -> Result<Made, PackedFailure> {
        let queue = PackedQueue.of(self)
        let before = queue.tail
        let work = Task { @MainActor [weak self] () -> Result<Made, PackedFailure> in
            await before?.value
            guard let self else { return .failure(.didntLoad) }
            return await job(self)
        }
        queue.tail = Task { _ = await work.value }
        return await work.value
    }

    func installExtension(fromFile path: String, fromStore: Bool = false) async -> Result<PackedInstall, PackedFailure> {
        let mark = removalMark
        let result = await queued { await $0.install(packed: URL(fileURLWithPath: path), fromStore: fromStore, since: mark) }
        switch result {
        case .success(let made) where made.outcome == .removed: break
        case .success(let made): Log.line("extension file \(made.outcome.rawValue): \(made.id) \(made.version)")
        case .failure(let failure): Log.line("extension file refused: \(failure.code)")
        }
        return result
    }

    // The ask comes before the install, so the file unpacks once only to say whose it is and what it would get.
    func previewExtension(inFile path: String) async -> Result<PackedPreview, PackedFailure> {
        let result = await queued { await $0.preview(packed: URL(fileURLWithPath: path)) }
        if case .failure(let failure) = result { Log.line("extension file refused: \(failure.code)") }
        return result
    }

    private func preview(packed file: URL) async -> Result<PackedPreview, PackedFailure> {
        guard let root = copies else { return .failure(.privateWindow) }
        await settled()
        let temp = root.appending(path: unpacking + UUID().uuidString)
        defer { Self.remove(temp) }
        let unpacked: Unpacked
        switch await Self.unpack(file, to: temp, sweeping: root) {
        case .success(let made): unpacked = made
        case .failure(let failure): return .failure(failure)
        }
        guard let made = try? await WKWebExtension(resourceBaseURL: URL(fileURLWithPath: unpacked.tree.path, isDirectory: true)) else {
            return .failure(.didntLoad)
        }
        await heldLoad("preview", of: unpacked.id)
        // A load grants every permission and site the manifest asks for, so the ask lists those.
        let sites = made.allRequestedMatchPatterns
        let lines = Self.lines(sites: sites, permissions: made.requestedPermissions)
        let limits = Self.gaps(at: unpacked.tree.path)
        guard let old = context(unpacked.id) else {
            return .success(PackedPreview(id: unpacked.id, name: unpacked.name, version: unpacked.version, lines: lines, limits: limits))
        }
        // An update's load would grant what its manifest adds, so those lines are told apart for an ask of their own.
        let had = old.webExtension.requestedPermissions.union(old.currentPermissions)
        let known = old.webExtension.allRequestedMatchPatterns.union(old.currentPermissionMatchPatterns)
        let added = Self.lines(sites: sites.filter { site in !known.contains { $0.matches(site) } }, permissions: [])
            + PermissionWarnings.added(made.requestedPermissions.map(\.rawValue), to: had.map(\.rawValue))
        return .success(PackedPreview(id: unpacked.id, name: unpacked.name, version: unpacked.version, lines: lines, added: added, limits: limits))
    }

    static func lines(sites: Set<WKWebExtension.MatchPattern>, permissions: Set<WKWebExtension.Permission>) -> [String] {
        StoreAsk.lines(hosts: sites.compactMap(\.host), everywhere: sites.contains { $0.matchesAllHosts }, permissions: permissions.map(\.rawValue))
    }

    private func install(packed file: URL, fromStore: Bool, since mark: Int) async -> Result<PackedInstall, PackedFailure> {
        guard let root = copies else { return .failure(.privateWindow) }
        await settled()
        let files = FileManager.default
        let temp = root.appending(path: unpacking + UUID().uuidString)
        let unpacked: Unpacked
        switch await Self.unpack(file, to: temp, sweeping: root) {
        case .success(let made): unpacked = made
        case .failure(let failure): return .failure(failure)
        }
        let id = unpacked.id
        await heldLoad("unpack", of: id)
        let old = path(of: id)
        if context(id) != nil, let old, let version = PackedCopy.version(at: old, id: id), PackedManifest.same(version, unpacked.version) {
            Self.remove(temp)
            if fromStore { markFromStore(id) }
            return .success(PackedInstall(id: id, name: name(of: id) ?? unpacked.name, version: version, outcome: .same))
        }
        let home = root.appending(path: id), copy = home.appending(path: unpacked.version)
        do {
            try files.createDirectory(at: home, withIntermediateDirectories: true)
            if files.fileExists(atPath: copy.path) { try files.moveItem(at: copy, to: root.appending(path: leaving + UUID().uuidString)) }
            try files.moveItem(at: unpacked.tree, to: copy)
        } catch {
            Self.remove(temp)
            return .failure(.didntUnpack)
        }
        Self.remove(temp)
        let loaded = await install(copy: copy.path, as: id, fromStore: fromStore, since: mark)
        guard loaded == .loaded else {
            // The new version never loaded, so its folder goes, and its id's folder too once it's empty.
            try? files.removeItem(at: copy)
            if (try? files.contentsOfDirectory(atPath: home.path))?.isEmpty == true { try? files.removeItem(at: home) }
            guard loaded == .removed else { return .failure(.didntLoad) }
            Log.line("extension \(id) was removed during its update, so the new version doesn't load")
            return .success(PackedInstall(id: id, name: unpacked.name, version: unpacked.version, outcome: .removed))
        }
        for other in (try? files.contentsOfDirectory(at: home, includingPropertiesForKeys: nil)) ?? [] where other.lastPathComponent != copy.lastPathComponent {
            Self.remove(other)
        }
        return .success(PackedInstall(id: id, name: name(of: id) ?? unpacked.name, version: unpacked.version, outcome: old == nil ? .installed : .updated))
    }

    // A big extension takes a while to delete, so its folder leaves by one rename and its files go off the main thread.
    nonisolated static func dropCopy(_ path: String, of id: String, under root: URL) {
        let home = URL(fileURLWithPath: path).deletingLastPathComponent()
        // A folder the user loaded unpacked can sit in another browser's Extensions folder, so only a copy under this profile's own goes.
        guard PackedCopy.version(at: path, id: id) != nil,
              home.deletingLastPathComponent().standardizedFileURL.path == root.standardizedFileURL.path else { return }
        let gone = home.deletingLastPathComponent().appending(path: leaving + UUID().uuidString)
        do { try FileManager.default.moveItem(at: home, to: gone) } catch {
            return Log.line("extension \(id) kept its copy: \((error as NSError).code)")
        }
        remove(gone)
    }

    nonisolated private static func remove(_ folder: URL) {
        DispatchQueue.global(qos: .utility).async { try? FileManager.default.removeItem(at: folder) }
    }

    nonisolated private static func unpack(_ file: URL, to temp: URL, sweeping root: URL) async -> Result<Unpacked, PackedFailure> {
        await withCheckedContinuation { done in
            DispatchQueue.global(qos: .userInitiated).async {
                let files = FileManager.default
                for stale in (try? files.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
                where stale.lastPathComponent.hasPrefix(unpacking) || stale.lastPathComponent.hasPrefix(leaving) {
                    try? files.removeItem(at: stale)
                }
                do throws(PackedFailure) {
                    done.resume(returning: .success(try unpackNow(file, to: temp)))
                } catch {
                    try? files.removeItem(at: temp)
                    done.resume(returning: .failure(error))
                }
            }
        }
    }

    nonisolated private static func unpackNow(_ file: URL, to temp: URL) throws(PackedFailure) -> Unpacked {
        let files = FileManager.default
        let limits = UnpackLimits()
        guard let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { throw .unreadable }
        guard UInt64(data.count) <= limits.bytes else { throw .tooLarge }
        let read = try PackedFile.read(data)
        if let failure = limits.check(try ZipListing.entries(of: data, in: read.archive)) { throw failure }

        let tree = temp.appending(path: "tree")
        var archive = file
        do {
            try files.createDirectory(at: tree, withIntermediateDirectories: true)
            if read.id != nil {
                archive = temp.appending(path: "packed.zip")
                try data.dropFirst(read.archive.lowerBound).write(to: archive)
            }
        } catch { throw .didntUnpack }

        let run = Process()
        run.executableURL = URL(fileURLWithPath: "/bin/sh")
        // An archive's list can lie about its sizes, so the shell caps what the unpacker may write to one file.
        run.arguments = ["-c", "ulimit -f \(limits.bytes / 512); exec /usr/bin/unzip -q -o \"$1\" -d \"$2\"", "sh", archive.path, tree.path]
        // A shell runs functions it finds in its environment, so it gets none of Hush's, where a ulimit could be anyone's code.
        run.environment = ["PATH": "/usr/bin:/bin"]
        run.standardInput = FileHandle.nullDevice
        run.standardOutput = FileHandle.nullDevice
        run.standardError = FileHandle.nullDevice
        do { try run.run() } catch { throw .didntUnpack }
        // A list that lies about its sizes could still fill the disk, so the unpacker also gets a minute at most.
        DispatchQueue.global().asyncAfter(deadline: .now() + 60) { if run.isRunning { run.terminate() } }
        run.waitUntilExit()
        // unzip exits with 1 for a warning, like a Windows archive's backslashes, and the checks below still run on what it wrote.
        guard run.terminationReason == .exit, run.terminationStatus <= 1 else { throw .didntUnpack }

        // Finder's Compress adds this folder of resource forks, which is no part of the extension.
        try? files.removeItem(at: tree.appending(path: "__MACOSX"))
        let keys: Set<URLResourceKey> = [.isSymbolicLinkKey, .isRegularFileKey, .isDirectoryKey, .fileSizeKey]
        guard let walk = files.enumerator(at: tree, includingPropertiesForKeys: Array(keys), options: []) else { throw .didntUnpack }
        var found: [PackedEntry] = []
        for case let item as URL in walk {
            let values = try? item.resourceValues(forKeys: keys)
            let plain = values?.isSymbolicLink != true && (values?.isRegularFile == true || values?.isDirectory == true)
            found.append(PackedEntry(name: item.lastPathComponent, size: UInt64(values?.fileSize ?? 0), link: !plain))
        }
        if let failure = limits.check(found) { throw failure }

        // A zip of a folder holds that folder, so the extension can sit one level down.
        var base = tree
        if !files.fileExists(atPath: tree.appending(path: "manifest.json").path) {
            let inside = ((try? files.contentsOfDirectory(at: tree, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.lastPathComponent != "__MACOSX" && !$0.lastPathComponent.hasPrefix(".") }
            guard inside.count == 1, files.fileExists(atPath: inside[0].appending(path: "manifest.json").path) else { throw .noManifest }
            base = inside[0]
        }
        guard let json = try? Data(contentsOf: base.appending(path: "manifest.json")) else { throw .noManifest }
        let manifest = try PackedManifest(json: json)
        let messages = manifest.locale.flatMap { try? Data(contentsOf: base.appending(path: "_locales/\($0)/messages.json")) }
        return Unpacked(tree: base, id: manifest.id(crx: read.id, messages: messages), name: manifest.shownName(messages: messages), version: manifest.version)
    }
}

extension HushProfile {
    func installPacked(_ path: String, fromStore: Bool = false) async -> Result<PackedInstall, PackedFailure> {
        await extensions.installExtension(fromFile: path, fromStore: fromStore)
    }
    func previewPacked(_ path: String) async -> Result<PackedPreview, PackedFailure> { await extensions.previewExtension(inFile: path) }
}
