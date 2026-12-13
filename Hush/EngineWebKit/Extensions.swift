import AppKit
import CryptoKit
import HushCore
import WebKit

@MainActor
final class ProfileExtensions: NSObject {
    static let scheme = "chrome-extension"

    private struct Record: Codable {
        let id: String
        let path: String
        var name: String
        var pinned: Bool
        // Hush added it from the Chrome Web Store.
        var store: Bool?
        // What the face wrote into the copy, kept here since the copy can hold any file the build shipped.
        var face: ChromeFace.Mark?
        // The user turned it off, so Hush keeps its folder, data and grants and loads nothing.
        var off: Bool?
        var inPrivate: Bool?
        var summary: String?
    }

    private struct Saved: Codable {
        var extensions: [Record]
        // WebKit can write a removed id's folder back after its delete, so the next load sweeps each id kept here.
        var removed: [String]?
    }

    private final class Weak<T: AnyObject> {
        weak var value: T?
        init(_ value: T) { self.value = value }
    }

    private static let hosts = NSMapTable<WKWebExtensionController, ProfileExtensions>.weakToWeakObjects()
    // WebKit serves an extension only under a scheme it knows, so Chromium's goes in before the first controller.
    private static let schemeReady: Void = WKWebExtension.MatchPattern.registerCustomURLScheme(scheme)

    static func host(of controller: WKWebExtensionController?) -> ProfileExtensions? {
        controller.flatMap { hosts.object(forKey: $0) }
    }

    let controller: WKWebExtensionController
    weak var engine: HushEngine?
    private(set) weak var profile: HushProfile?
    private let file: URL?
    private let dataFolder: URL?
    private let testing: Bool
    private var records: [Record] = []
    private var removedIDs: Set<String> = []
    private var contexts: [String: WKWebExtensionContext] = [:]
    // An off extension has no context, so Hush keeps what it parsed to read its icon and capabilities.
    private var parsed: [String: WKWebExtension] = [:]
    private var limits: [String: [String]] = [:]
    private var iconURLs: [String: String] = [:]
    private var built: [ObjectIdentifier: [ExtensionAction]] = [:]
    private var loading: Task<Void, Never>?
    private var refreshQueued = false
    private var asked: (id: String, browser: Weak<HushBrowser>)?
    private var popup: ExtensionPopup?
    private var popupBrowser: Weak<HushBrowser>?
    private var shownLast: [ObjectIdentifier: Weak<HushPage>] = [:]
    private var blockedNow: [ObjectIdentifier: (page: Weak<HushPage>, loads: BlockedLoads)] = [:]
    private let known = NSHashTable<HushPage>.weakObjects()
    private let kinds = NSMapTable<WKUserContentController, NSString>.weakToStrongObjects()
    // A sleep or a wake drops the view whose kind named the extension, so a tab an extension's page opened keeps its id here.
    private let openers = NSMapTable<HushPage, NSString>.weakToStrongObjects()
    // A test holds the views an update closes, so its wait runs to the cap.
    var holdFrees = false
    // A test holds an install at one of its awaits, so an uninstall can land there.
    var holdLoads: String? {
        didSet {
            guard holdLoads == nil else { return }
            let held = heldLoads
            heldLoads = []
            for go in held { go.resume() }
        }
    }
    private var heldLoads: [CheckedContinuation<Void, Never>] = []
    // An uninstall can land while an install awaits, so each install keeps the count it started at and loses to a later removal of its id.
    private var removals = 0
    private var removedAt: [String: Int] = [:]
    // An update's record leaves the list while its new version loads, so an uninstall then finds the new copy here.
    private var updating: [String: String] = [:]
    private lazy var native = NativeHosts(testing: testing)
    let faceKey: String
    private lazy var face = ChromeFaceHost(owner: self, profile: profile?.folder ?? "", dir: file?.deletingLastPathComponent(), testing: testing)
    private lazy var grants = ExtensionGrantFile(dir: file?.deletingLastPathComponent()) { [weak self] in self?.id(of: $0) }

    init(profile: HushProfile, dir: URL?, testing: Bool) {
        _ = Self.schemeReady
        self.profile = profile
        self.testing = testing
        file = dir?.appending(path: "web-extensions.json")
        dataFolder = profile.oldExtensions == nil ? dir.map(ExtensionStorage.folder(inProfile:)) : nil
        let configuration = Self.configuration(profile: profile, dir: dir)
        configuration.defaultWebsiteDataStore = profile.store
        let base = WKWebViewConfiguration()
        base.websiteDataStore = profile.store
        base.applicationNameForUserAgent = HushProfile.agentName
        // An extension's background page plays through the Mac's speakers like any page, so a test's never starts sound and the user's waits for a click.
        base.mediaTypesRequiringUserActionForPlayback = testing ? .all : .audio
        faceKey = ChromeFaceHost.pageKey(in: dir)
        // The popup, a background page and a hidden page all run the controller's one content controller, so the face goes on it.
        ChromeFaceHost.addPageScript(to: base.userContentController, key: faceKey)
        configuration.webViewConfiguration = base
        controller = WKWebExtensionController(configuration: configuration)
        super.init()
        controller.delegate = self
        Self.hosts.setObject(self, forKey: controller)
        guard let file else { return }
        let read = JSONFile.read(Saved.self, from: file)
        if read.aside != nil { Log.line("extensions: the installed list was unreadable, so it moved aside") }
        guard let saved = read.value else { return }
        records = saved.extensions
        removedIDs = Self.sweep(saved.removed ?? [], installed: Set(records.map(\.id)), storage: dataFolder)
        if removedIDs != Set(saved.removed ?? []) { save() }
        let kept = records
        loading = Task { [weak self] in
            for record in kept {
                if record.off == true { await self?.park(record) } else { await self?.load(record, fresh: false) }
            }
            self?.loading = nil
            self?.changed()
        }
    }

    static func controllerID(store: UUID?, folder: String) -> UUID { store ?? stableID(folder) }

    // WebKit keeps an identified controller's data under ~/Library/WebKit, where any app can read it, so each profile's sits in its folder in the box.
    private static func configuration(profile: HushProfile, dir: URL?) -> WKWebExtensionController.Configuration {
        guard let dir else { return .nonPersistent() }
        let id = controllerID(store: profile.oldExtensions, folder: profile.folder)
        let made = WKWebExtensionController.Configuration(identifier: id)
        if profile.oldExtensions != nil { return made }
        let set = NSSelectorFromString("_setStorageDirectoryPath:")
        guard made.responds(to: set) else {
            Log.line("FAIL webkit: no extension storage folder, so extensions keep no data")
            return .nonPersistent()
        }
        made.perform(set, with: ExtensionStorage.folder(inProfile: dir).path as NSString)
        return made
    }

    // WebKit keeps a removed extension's storage and compiled rules on disk, so the controller drops its record and Hush the folder it leaves.
    private func forgetData(of id: String) {
        let gone = { [weak self] in self.map { $0.contexts[id] == nil && $0.updating[id] == nil && !$0.records.contains { $0.id == id } } ?? false }
        Task { [weak self] in
            guard let self else { return }
            let types = WKWebExtensionController.allExtensionDataTypes
            let mine = await controller.dataRecords(ofTypes: types).filter { $0.uniqueIdentifier == id }
            guard gone() else { return }
            if !mine.isEmpty { await controller.removeData(ofTypes: types, from: mine) }
            guard gone() else { return }
            guard let folder = dataFolder.flatMap({ ExtensionStorage.folder(in: $0, of: id) }), FileManager.default.fileExists(atPath: folder.path) else {
                return Log.line("extension \(id)'s data went")
            }
            do {
                try FileManager.default.removeItem(at: folder)
                Log.line("extension \(id)'s data went, with the folder WebKit left")
            } catch {
                Log.line("extension \(id)'s folder didn't go: \((error as NSError).code)")
            }
        }
    }

    // WebKit wrote uBOL's rules database back after its folder went, so each profile's first load sweeps what its removals left.
    private static func sweep(_ removed: [String], installed: Set<String>, storage: URL?) -> Set<String> {
        guard let storage else { return [] }
        var kept: Set<String> = []
        for (id, folder) in ExtensionStorage.leftovers(removed, installed: installed, in: storage) where FileManager.default.fileExists(atPath: folder.path) {
            do {
                try FileManager.default.removeItem(at: folder)
                Log.line("extension \(id)'s folder came back after its removal, so this load swept it")
            } catch {
                kept.insert(id)
                Log.line("extension \(id)'s leftover folder didn't go: \((error as NSError).code)")
            }
        }
        return kept
    }

    // WebKit can write an extension's storage back after its files go, so a deleted profile's is cleared through the controller.
    func removeStorage() async {
        let types = WKWebExtensionController.allExtensionDataTypes
        let records = await controller.dataRecords(ofTypes: types)
        guard !records.isEmpty else { return }
        await controller.removeData(ofTypes: types, from: records)
        Log.line("a deleted profile's extension data went with it")
    }

    private static func stableID(_ folder: String) -> UUID {
        let bytes = Array(SHA256.hash(data: Data(folder.utf8)).prefix(16))
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    // MARK: The installed list

    func settled() async { await loading?.value }

    // An off extension stays in the list, and a record whose load failed has nothing to show, so it stays out.
    func installed() -> [InstalledExtension] {
        records.compactMap { record in
            let context = contexts[record.id]
            guard context != nil || record.off == true else { return nil }
            return InstalledExtension(id: record.id, name: record.name, enabled: record.off != true, fromStore: false, running: context?.backgroundRuns,
                                      inPrivate: record.inPrivate == true, summary: record.summary ?? "", limits: limits[record.id] ?? [])
        }
    }

    func presence(of id: String) -> (held: Bool, off: Bool) {
        guard let record = records.first(where: { $0.id == id }) else { return (updating[id] != nil, false) }
        return (true, record.off == true)
    }

    static func presence(of id: String, inProfile dir: URL) -> (held: Bool, off: Bool) {
        guard let data = try? Data(contentsOf: dir.appending(path: "web-extensions.json")),
              let saved = try? JSONDecoder().decode(Saved.self, from: data),
              let record = saved.extensions.first(where: { $0.id == id }) else { return (false, false) }
        return (true, record.off == true)
    }

    func parsedExtension(_ id: String) -> WKWebExtension? { contexts[id]?.webExtension ?? parsed[id] }

    func isOff(_ id: String) -> Bool { records.first { $0.id == id }?.off == true }

    func missedCalls(of id: String) -> [String] { face.missedNames(of: id) }

    func isPinned(_ id: String) -> Bool { records.first { $0.id == id }?.pinned == true }

    // The face adds native messaging to every manifest it writes, so the lines leave out what it added.
    func capabilities(of id: String) -> [String] {
        guard let made = parsedExtension(id), let record = records.first(where: { $0.id == id }) else { return [] }
        let added = face.added(in: id, at: record.path, mark: record.face)
        return Self.lines(sites: made.allRequestedMatchPatterns, permissions: made.requestedPermissions.filter { !added.contains($0.rawValue) })
    }

    func shortcut(of id: String) -> String {
        guard let command = contexts[id]?.commands.first(where: { $0.id == "_execute_action" }), let key = command.activationKey, !key.isEmpty else { return "" }
        let flags = command.modifierFlags
        return ShortcutLabel.text(key: key, control: flags.contains(.control), option: flags.contains(.option), shift: flags.contains(.shift), command: flags.contains(.command))
    }

    // A 64 pt picture of the extension's own icon, so a page can show it with no file of the extension's.
    func iconURL(of id: String) -> String? {
        if let kept = iconURLs[id] { return kept }
        guard let image = parsedExtension(id)?.icon(for: CGSize(width: 64, height: 64)),
              let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 64, pixelsHigh: 64, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                         isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        image.draw(in: NSRect(x: 0, y: 0, width: 64, height: 64))
        NSGraphicsContext.restoreGraphicsState()
        guard let png = rep.representation(using: .png, properties: [:]) else { return nil }
        let url = "data:image/png;base64," + png.base64EncodedString()
        iconURLs[id] = url
        return url
    }

    // An update unloads the old copy before the new one loads, so a settle counts an id mid-update as held and a removal still reaches it.
    func heldIDs() -> Set<String> { Set(installed().map(\.id)).union(updating.keys) }

    func name(of id: String) -> String? { records.first { $0.id == id }?.name }

    func holds(_ id: String) -> Bool { records.contains { $0.id == id } || updating[id] != nil }

    func install(folder path: String) async -> (id: String, ok: Bool) {
        await settled()
        guard file != nil else {
            Log.line("extension not installed in a private window")
            return ("", false)
        }
        let folder = ExtensionID.folder(path)
        let id = ExtensionID.of(Data(folder.utf8))
        if contexts[id] != nil { return (id, true) }
        if isOff(id) { return (id, await setOn(id, true)) }
        records.removeAll { $0.id == id }
        guard await load(Record(id: id, path: folder, name: "", pinned: true), fresh: true) else { return (id, false) }
        save()
        changed()
        return (id, true)
    }

    // MARK: Hush's copy of a packed extension

    var copies: URL? { file?.deletingLastPathComponent().appending(path: PackedCopy.folder) }

    func path(of id: String) -> String? { records.first { $0.id == id }?.path }

    func version(of id: String) -> String? { path(of: id).flatMap { PackedCopy.version(at: $0, id: id) } ?? parsedExtension(id)?.version }

    // An off extension takes no update until it is on, so only a caller that needs every copy asks for the off ones too.
    func packedCopies(includingOff: Bool = false) -> [StoreCopy] { copies.map { Self.packed(records, under: $0, includingOff: includingOff) } ?? [] }

    // A profile that hasn't loaded this launch still has its list on disk, so an update check reads the file.
    static func packedCopies(inProfile dir: URL, includingOff: Bool = false) -> [StoreCopy] {
        guard let data = try? Data(contentsOf: dir.appending(path: "web-extensions.json")),
              let saved = try? JSONDecoder().decode(Saved.self, from: data) else { return [] }
        return packed(saved.extensions, under: dir.appending(path: PackedCopy.folder), includingOff: includingOff)
    }

    // A folder the user loaded unpacked is theirs to change, so only a copy under the profile's own folder counts.
    private static func packed(_ records: [Record], under root: URL, includingOff: Bool) -> [StoreCopy] {
        records.compactMap { record in
            guard includingOff || record.off != true else { return nil }
            let copy = URL(fileURLWithPath: record.path)
            guard let version = PackedCopy.version(at: record.path, id: record.id),
                  copy.deletingLastPathComponent().deletingLastPathComponent().standardizedFileURL.path == root.standardizedFileURL.path else { return nil }
            let manifest = (try? Data(contentsOf: copy.appending(path: "manifest.json"))).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            return StoreCopy(id: record.id, version: version, marked: record.store == true, updateURL: manifest?["update_url"] as? String)
        }
    }

    func markFromStore(_ id: String) {
        guard let index = records.firstIndex(where: { $0.id == id }), records[index].store != true else { return }
        records[index].store = true
        save()
    }

    var removalMark: Int { removals }

    func removed(_ id: String, since mark: Int) -> Bool { (removedAt[id] ?? 0) > mark }

    enum CopyLoad { case loaded, failed, removed }

    // A packed file's extension keeps the id of its key, so a new version's folder takes the old one's place under that id.
    func install(copy folder: String, as id: String, fromStore: Bool = false, since mark: Int) async -> CopyLoad {
        let place = records.firstIndex { $0.id == id }
        let old = place.map { records[$0] }
        updating[id] = folder
        defer { updating[id] = nil }
        if popup?.id == id { closePopup() }
        if let context = contexts.removeValue(forKey: id) {
            await closePages(of: id, hidden: face.drop(id, forget: false)).wait()
            unload(context, id: id)
        }
        records.removeAll { $0.id == id }
        let store = fromStore || old?.store == true ? true : nil
        parsed[id] = nil
        let ok = await load(Record(id: id, path: folder, name: "", pinned: old?.pinned ?? true, store: store, inPrivate: old?.inPrivate), fresh: true, since: mark)
        // An uninstall moves the old copy away too, so a removed extension skips the old version's load and the refusal it would log.
        if !ok, !removed(id, since: mark), let old { await load(old, fresh: true, since: mark) }
        guard !removed(id, since: mark) else { return .removed }
        // A fresh load lists the extension last, so a new version goes back to the place its icon had in the row.
        if let place, let now = records.firstIndex(where: { $0.id == id }), now != place {
            let record = records.remove(at: now)
            records.insert(record, at: min(place, records.count))
        }
        save()
        changed()
        return ok ? .loaded : .failed
    }

    @discardableResult
    private func load(_ record: Record, fresh: Bool, since start: Int? = nil) async -> Bool {
        // A Web Store build is written for Chrome, so its copy gets the face before WebKit reads its manifest.
        var original: Data?
        var mark: ChromeFace.Mark?
        if record.store == true {
            switch ChromeFaceHost.apply(at: record.path, id: record.id, mark: record.face, key: faceKey, testing: testing) {
            case .faced(let shipped, let made):
                original = shipped
                mark = made
            case .plain: break
            case .refused: return false
            }
        }
        do {
            let made = try await WKWebExtension(resourceBaseURL: URL(fileURLWithPath: record.path, isDirectory: true))
            await heldLoad("load", of: record.id)
            if let start, removed(record.id, since: start) { return false }
            guard contexts[record.id] == nil, let base = URL(string: "\(Self.scheme)://\(record.id)/") else { return false }
            let context = WKWebExtensionContext(for: made)
            context.uniqueIdentifier = record.id
            context.baseURL = base
            context.hasAccessToPrivateData = record.inPrivate == true
            grants.restore(context, as: record.id)
            try controller.load(context)
            contexts[record.id] = context
            if let original { face.adopt(context, id: record.id, original: original) }
            let name = made.displayName ?? record.name
            let summary = made.displayDescription ?? ""
            limits[record.id] = Self.gaps(at: record.path)
            iconURLs[record.id] = nil
            if fresh {
                // A tab made before the profile's first Web Store build has no face, so its later extension frames get it from here.
                if record.store == true, !faces {
                    for web in browsers.flatMap(\.pages).compactMap(\.web) { ChromeFaceHost.addPageScript(to: web.configuration.userContentController, key: faceKey) }
                }
                records.append(Record(id: record.id, path: record.path, name: name, pinned: record.pinned, store: record.store, face: mark,
                                      inPrivate: record.inPrivate, summary: summary))
                removedIDs.remove(record.id)
                Log.line("extension installed: \(record.id)")
            } else if let index = records.firstIndex(where: { $0.id == record.id }) {
                records[index].name = name
                let differs = records[index].face != mark || records[index].summary != summary
                records[index].face = mark
                records[index].summary = summary
                if differs { save() }
            }
            if made.hasBackgroundContent { startBackground(context, of: record.id) }
            return true
        } catch {
            // An uninstall moves the copy away while WebKit reads it, so the failure is the uninstall's.
            if let start, removed(record.id, since: start) { return false }
            let failure = error as NSError
            Log.line("extension at \(record.id) didn't load: \(failure.domain) \(failure.code)")
            return false
        }
    }

    // An off extension loads nothing, so Hush only parses it to keep its name, description, icon and capabilities readable.
    private func park(_ record: Record) async {
        guard let made = try? await WKWebExtension(resourceBaseURL: URL(fileURLWithPath: record.path, isDirectory: true)) else {
            return Log.line("extension at \(record.id) is off and didn't parse")
        }
        guard let index = records.firstIndex(where: { $0.id == record.id }), records[index].off == true, contexts[record.id] == nil else { return }
        parsed[record.id] = made
        limits[record.id] = Self.gaps(at: record.path)
        let summary = made.displayDescription ?? ""
        records[index].name = made.displayName ?? record.name
        if records[index].summary != summary {
            records[index].summary = summary
            save()
        }
    }

    // The manifest names more than WebKit's own permission list, so the gaps are read from the file.
    static func gaps(at path: String) -> [String] {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path).appending(path: "manifest.json")),
              let manifest = (try? JSONSerialization.jsonObject(with: data, options: .json5Allowed)) as? [String: Any] else { return [] }
        let permissions = (manifest["permissions"] as? [Any])?.compactMap { $0 as? String } ?? []
        return ExtensionGaps.lines(permissions: permissions, keys: Array(manifest.keys))
    }

    // Off keeps the extension's data, grants and folder, so turning it on again loads the same extension.
    func setOn(_ id: String, _ on: Bool) async -> Bool {
        await settled()
        guard let index = records.firstIndex(where: { $0.id == id }) else { return false }
        if !on {
            guard records[index].off != true else { return true }
            records[index].off = true
            save()
            if popup?.id == id { closePopup() }
            let hidden = face.drop(id, forget: false)
            let wait = closePages(of: id, hidden: hidden)
            if let context = contexts.removeValue(forKey: id) {
                parsed[id] = context.webExtension
                unload(context, id: id)
            }
            changed()
            await wait.wait()
            Log.line("extension off: \(id)")
            return true
        }
        guard records[index].off == true || contexts[id] == nil else { return true }
        var record = records[index]
        record.off = nil
        guard await load(record, fresh: false, since: removalMark), let now = records.firstIndex(where: { $0.id == id }) else {
            if holds(id) { Log.line("extension \(id) stays off") }
            return false
        }
        records[now].off = nil
        parsed[id] = nil
        save()
        changed()
        Log.line("extension on: \(id)")
        return true
    }

    func heldLoad(_ stage: String, of id: String) async {
        guard holdLoads == stage else { return }
        Log.line("extension \(id) is held after its \(stage)")
        await withCheckedContinuation { heldLoads.append($0) }
    }

    // A background script that throws at its start never answers, so the install doesn't wait for it.
    private func startBackground(_ context: WKWebExtensionContext, of id: String) {
        context.loadBackgroundContent { error in
            if let error { Log.line("extension \(id) didn't start its background: \((error as NSError).code)") }
        }
    }

    func uninstall(_ id: String) {
        let copy: String
        if let index = records.firstIndex(where: { $0.id == id }) {
            copy = records.remove(at: index).path
        } else if let new = updating[id] {
            copy = new
        } else {
            return
        }
        updating[id] = nil
        parsed[id] = nil
        limits[id] = nil
        iconURLs[id] = nil
        removals += 1
        removedAt[id] = removals
        defer { if let copies { Self.dropCopy(copy, of: id, under: copies) } }
        if popup?.id == id { closePopup() }
        face.drop(id, forget: true)
        closePages(of: id)
        grants.forget(id)
        if let context = contexts.removeValue(forKey: id) {
            unload(context, id: id)
        }
        forgetData(of: id)
        if dataFolder != nil { removedIDs.insert(id) }
        Log.line("extension uninstalled: \(id)")
        save()
        changed()
    }

    // A loaded extension writes its state as it runs, so a deleted profile unloads each one before its data goes.
    func unloadAll() {
        closePopup()
        face.dropAll()
        for (id, context) in contexts {
            unload(context, id: id)
        }
        contexts = [:]
    }

    private func save() {
        guard let file, let data = try? JSONEncoder().encode(Saved(extensions: records, removed: removedIDs.isEmpty ? nil : removedIDs.sorted())) else { return }
        do { try data.write(to: file, options: .atomic) } catch {
            Log.line("FAIL the installed extensions weren't saved: \((error as NSError).code)")
        }
    }

    // MARK: Pages

    func context(_ id: String) -> WKWebExtensionContext? { contexts[id] }

    private func unload(_ context: WKWebExtensionContext, id: String) {
        do { try controller.unload(context) } catch { Log.line("extension \(id) didn't unload: \((error as NSError).code)") }
    }

    private func faceTab(_ page: HushPage, at url: URL, for context: WKWebExtensionContext) -> [String: Any] {
        let index = page.indexInWindow(for: context)
        return ["url": url.absoluteString, "index": index == NSNotFound ? -1 : index, "active": page.isSelected(for: context)]
    }

    var faces: Bool { records.contains { $0.store == true } }

    func hiddenPermissions(of id: String) -> Set<String> { face.hidden(in: id) }

    func popupPage(of id: String) -> ExtensionPopup? { popup?.id == id ? popup : nil }

    func id(of context: WKWebExtensionContext) -> String? { contexts.first { $0.value === context }?.key }

    var browsers: [HushBrowser] {
        guard let profile, let engine else { return [] }
        return engine.browsers.filter { $0.profile === profile || $0.profile.extensions === self }
    }

    func browser(of page: HushPage) -> HushBrowser? { page.browser.flatMap { owner in browsers.contains { $0 === owner } ? owner : nil } }

    // The window the user looks at, which is the front Space's and never a pop-up or a task's.
    var front: HushBrowser? { browsers.first { $0.isFront && !$0.isPopup } }

    private func hasPrivateAccess(_ id: String?) -> Bool { records.first { $0.id == id }?.inPrivate == true }

    private func allows(_ id: String, in browser: HushBrowser) -> Bool { !browser.profile.isPrivate || hasPrivateAccess(id) }

    // An extension's own page isn't a private page, and one with no private access has no tab in a private window, so a private window gets neither and the Space's main window does.
    func home(for url: URL, of id: String?, asked: HushBrowser?) async -> HushBrowser? {
        let target = asked ?? front
        let own = url.scheme == Self.scheme
        guard let target, target.profile.isPrivate, own || !hasPrivateAccess(id) else { return target }
        return await engine?.mainHome?(target) ?? (own ? target : nil)
    }

    // An extension's page and Hush's extension list each load only in a view made for them, so a configuration is marked with what it can show.
    private func kind(of url: URL?) -> String? {
        if ExtensionsPage.shows(url) { return ExtensionsPage.host }
        guard let url, url.scheme == Self.scheme, let id = url.host(), contexts[id] != nil else { return nil }
        return id
    }

    func fits(_ view: WKWebView, _ url: URL) -> Bool {
        kinds.object(forKey: view.configuration.userContentController) as String? == kind(of: url)
    }

    // A view shows only its own extension's documents, a blank or blob one included, so a live view counts by its kind, a tab the extension opened by its mark and a sleeping or unbuilt one by its address.
    func shows(_ page: HushPage, of id: String) -> Bool {
        if let web = page.web, kinds.object(forKey: web.configuration.userContentController) as String? == id { return true }
        if opener(of: page) == id { return true }
        guard page.web == nil, let url = page.address else { return false }
        return url.scheme == Self.scheme && url.host() == id
    }

    // Chromium leaves a tab the extension opened once it went on to the web, so the mark drops when the tab leaves its blank or blob document.
    private func opener(of page: HushPage) -> String? {
        guard let id = openers.object(forKey: page) as String? else { return nil }
        guard let url = page.address, Self.crosses(url) else { return id }
        openers.removeObject(forKey: page)
        return nil
    }

    func leaves(_ view: WKWebView, for url: URL) -> Bool {
        guard kinds.object(forKey: view.configuration.userContentController) != nil, !fits(view, url) else { return false }
        return Self.crosses(url)
    }

    // A blank or blob address stays in the page's own view, so only an address another view shows counts as leaving.
    private static func crosses(_ url: URL) -> Bool { ["http", "https", "file", scheme, OwnPages.scheme].contains(url.scheme ?? "") }

    func configuration(for url: URL?, in asking: HushProfile? = nil) -> WKWebViewConfiguration {
        // The profile is weak, so this runs only once its Space or private window is gone, and a store that keeps nothing gives StoreWatch nothing to fail.
        guard let profile = asking ?? profile else {
            let bare = WKWebViewConfiguration()
            bare.websiteDataStore = .nonPersistent()
            return bare
        }
        guard let kind = kind(of: url) else { return profile.configuration() }
        let made: WKWebViewConfiguration
        if kind == ExtensionsPage.host {
            made = profile.configuration()
            ExtensionsPage.add(to: made)
        } else if let own = contexts[kind]?.webViewConfiguration {
            // WebKit hands every extension page the controller's one content controller, so Hush's handlers go on a new one.
            own.userContentController = WKUserContentController()
            made = profile.configuration(on: own)
        } else {
            return profile.configuration()
        }
        kinds.setObject(kind as NSString, forKey: made.userContentController)
        return made
    }

    // MARK: Tabs and windows

    func opened(_ browser: HushBrowser) { controller.didOpenWindow(browser) }

    func closed(_ browser: HushBrowser) {
        shownLast[ObjectIdentifier(browser)] = nil
        controller.didCloseWindow(browser)
    }

    func focusChanged() { controller.didFocusWindow(front) }

    // A page that moves between two of the profile's windows is still the same tab, so WebKit hears of it once.
    func joined(_ page: HushPage) {
        guard !known.contains(page) else { return }
        known.add(page)
        if let web = page.web, let kind = kinds.object(forKey: web.configuration.userContentController), kind as String != ExtensionsPage.host,
           page.address.map(Self.crosses) != true {
            openers.setObject(kind, forKey: page)
        }
        controller.didOpenTab(page)
    }

    func left(_ page: HushPage) {
        known.remove(page)
        controller.didCloseTab(page, windowIsClosing: false)
    }

    func shown(_ page: HushPage) {
        guard let browser = browser(of: page) else { return }
        let before = shownLast[ObjectIdentifier(browser)]?.value
        guard before !== page else { return }
        shownLast[ObjectIdentifier(browser)] = Weak(page)
        controller.didActivateTab(page, previousActiveTab: before)
        // A queued refresh can run after the shell reads the row, so the tab that shows draws its own row now.
        built[ObjectIdentifier(browser)] = nil
        browser.onActions?()
    }

    // WebKit fires tabs.onUpdated only when the app says what changed, so a blocker that keys its tab state on it reads each change.
    func tabChanged(_ page: HushPage, _ properties: WKWebExtension.TabChangedProperties) {
        guard !properties.isEmpty, known.contains(page) else { return }
        controller.didChangeTabProperties(properties, for: page)
    }

    // A tab's site changes at its commit, so the row reads the tab again there.
    func committed(_ page: HushPage) {
        guard let browser = browser(of: page), active(in: browser) === page else { return }
        changed(browser)
    }

    // WebKit names a load an extension's rules blocked once per list, so the turn's blocks reach the faces together after it.
    func blocked(_ url: URL, by list: String, on page: HushPage) {
        guard contexts[list] != nil else { return }
        if blockedNow.isEmpty { DispatchQueue.main.async { [weak self] in self?.tellBlocked() } }
        var held = blockedNow[ObjectIdentifier(page)] ?? (Weak(page), BlockedLoads())
        held.loads.add(url.absoluteString, list: list)
        blockedNow[ObjectIdentifier(page)] = held
    }

    // As in Chrome, every build that observes requests and reaches the page and the address hears a block, whoever's rule made it.
    private func tellBlocked() {
        let held = blockedNow.values
        blockedNow = [:]
        for (weak, loads) in held {
            guard let page = weak.value, let at = page.url else { continue }
            for (id, context) in contexts where face.has(id) && context.hasPermission(.webRequest, in: page) && context.hasAccess(to: at, in: page) {
                let heard = loads.loads.compactMap { URL(string: $0.url) }.filter { context.hasAccess(to: $0, in: page) }
                guard !heard.isEmpty else { continue }
                let tab = faceTab(page, at: at, for: context)
                face.blocked(id, tab: tab, loads: heard.map { ["url": $0.absoluteString, "type": BlockedLoads.type(of: $0)] })
            }
        }
    }

    // As in Chrome, every build that holds webNavigation and reaches the page hears its pushState, replaceState and steps between them.
    func historyStateUpdated(on page: HushPage, to url: URL, kind: String) {
        for (id, context) in contexts where face.has(id) && context.hasPermission(.webNavigation, in: page) && context.hasAccess(to: url, in: page) {
            let tab = faceTab(page, at: url, for: context)
            face.historyState(id, tab: tab, url: url.absoluteString, kind: kind)
        }
    }

    func active(in browser: HushBrowser) -> HushPage? {
        if let page = shownLast[ObjectIdentifier(browser)]?.value, page.browser === browser { return page }
        return browser.pages.first { $0.hostView.window != nil && !$0.hostView.isHiddenOrHasHiddenAncestor } ?? browser.pages.last
    }

    // MARK: Toolbar actions

    // WebKit keeps a count a blocker shows on the tab's own action and leaves the default one blank, so each browser draws its active tab's.
    func actions(in browser: HushBrowser) -> [ExtensionAction] {
        if let made = built[ObjectIdentifier(browser)] { return made }
        let tab = active(in: browser)
        var position = 0
        let made = records.compactMap { record -> ExtensionAction? in
            guard let context = contexts[record.id], !browser.profile.isPrivate || record.inPrivate == true else { return nil }
            let action = context.action(for: tab)
            let label = action?.label ?? ""
            let name = label.isEmpty ? record.name : label
            let pinned: Int? = record.pinned ? position : nil
            if record.pinned { position += 1 }
            let tooltip = Self.reaches(context, tab) ? "\(name)\nHas access to this site" : name
            return ExtensionAction(id: record.id, name: name, tooltip: tooltip, icon: ExtensionIcon.draw(action, name: record.name),
                                   enabled: action?.isEnabled ?? true, pinned: pinned, badge: action?.badgeText ?? "")
        }
        built[ObjectIdentifier(browser)] = made
        return made
    }

    // Chromium's tooltip says when the extension can reach the shown site, so WebKit reads the same from the tab's permission status.
    private static func reaches(_ context: WKWebExtensionContext, _ tab: HushPage?) -> Bool {
        guard let tab, let url = tab.url else { return false }
        return [.grantedExplicitly, .grantedImplicitly].contains(context.permissionStatus(for: url, in: tab))
    }

    // WebKit reports a badge, a title and an icon one by one, so the shell hears once per turn.
    private func changed(_ browser: HushBrowser? = nil) {
        if let browser { built[ObjectIdentifier(browser)] = nil } else { built = [:] }
        guard !refreshQueued else { return }
        refreshQueued = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            refreshQueued = false
            built = [:]
            for browser in browsers { browser.onActions?() }
        }
    }

    func setPrivate(_ id: String, _ on: Bool) -> Bool {
        guard let index = records.firstIndex(where: { $0.id == id }) else { return false }
        records[index].inPrivate = on
        contexts[id]?.hasAccessToPrivateData = on
        if !on, popup?.id == id, popupBrowser?.value?.profile.isPrivate == true { closePopup() }
        save()
        changed()
        return true
    }

    func offHere(in browser: HushBrowser) -> [ExtensionAction] {
        guard browser.profile.isPrivate else { return [] }
        return records.compactMap { record -> ExtensionAction? in
            guard let context = contexts[record.id], record.inPrivate != true else { return nil }
            return ExtensionAction(id: record.id, name: record.name, tooltip: record.name, icon: ExtensionIcon.draw(context.action(for: nil), name: record.name),
                                   enabled: false, pinned: nil, badge: nil)
        }
    }

    // The last private window's close ends what its tabs granted, since a grant made there is never saved.
    func privateEnded() {
        grants.endPrivate { id, permissions, sites in
            guard let context = contexts[id] else { return }
            context.grantedPermissions = context.grantedPermissions.filter { !permissions.contains($0.key.rawValue) }
            context.grantedPermissionMatchPatterns = context.grantedPermissionMatchPatterns.filter { !sites.contains($0.key.string) }
        }
    }

    func unpin(_ id: String) { setPinned(id, false) }
    func pin(_ id: String) { setPinned(id, true) }

    private func setPinned(_ id: String, _ pinned: Bool) {
        guard let index = records.firstIndex(where: { $0.id == id }), records[index].pinned != pinned else { return }
        records[index].pinned = pinned
        save()
        changed()
    }

    // MARK: Popup

    // Hush opens an extension's popup from its key and runs no named command, so WebKit's match runs only the action, as a click would.
    func performCommand(for event: NSEvent, in browser: HushBrowser) -> Bool {
        for record in records {
            guard let context = contexts[record.id], allows(record.id, in: browser), let command = context.command(for: event) else { continue }
            guard command.id == "_execute_action" else { continue }
            run(record.id, in: browser)
            return true
        }
        return false
    }

    func run(_ id: String, in browser: HushBrowser) {
        guard let context = contexts[id], allows(id, in: browser) else { return }
        asked = (id, Weak(browser))
        context.performAction(for: active(in: browser))
    }

    func close(_ closing: ExtensionPopup) {
        guard popup === closing else { return closing.close() }
        closePopup()
    }

    private func closePopup() {
        guard let closing = popup else { return }
        popup = nil
        closing.close()
    }

    private func closedItself(_ closing: ExtensionPopup, in browser: HushBrowser?) {
        guard popup === closing else { return }
        popup = nil
        closing.close()
        browser?.onPopupClosed?(closing)
    }

    // MARK: Asks

    // Chrome grants a request that makes no warning line with no ask, so nil means grant at once.
    static func needsAsk(_ asked: [String], from context: WKWebExtensionContext, holding more: Set<String> = []) -> [String]? {
        let lines = PermissionWarnings.request(asked, holding: Set(context.currentPermissions.map(\.rawValue)).union(more))
        return lines.isEmpty ? nil : lines
    }

    func ask(_ messages: [String], in tab: (any WKWebExtensionTab)?, for context: WKWebExtensionContext, done: @escaping (Bool) -> Void) {
        guard let id = id(of: context), let name = name(of: id), let forward = profile?.onExtensionGrant else { return done(false) }
        // WebKit names no tab for an ask from an extension's own page, so the pop-up window the user used last stands in, as on Chromium.
        let asker = (tab as? HushPage).flatMap(browser(of:)) ?? browsers.first { $0.isPopup && $0.window?.isKeyWindow == true }
        let window = asker?.isPopup == true ? asker?.window : front?.window
        forward(ExtensionGrantAsk(id: id, name: name, messages: messages), window, done)
    }

    // A grant made on a private tab stays in memory, so it never reaches the file and the last private window takes it back.
    private func noteGrant(_ context: WKWebExtensionContext, tab: (any WKWebExtensionTab)?, permissions: Set<String>, sites: Set<String>) {
        guard let id = id(of: context) else { return }
        let origin = (tab as? HushPage).map(\.profile) ?? (popup != nil ? popupBrowser?.value?.profile : nil) ?? front?.profile
        if origin?.isPrivate == true {
            grants.grantedPrivately(id, permissions: permissions, sites: sites)
        } else {
            grants.grantedPublicly(id, permissions: permissions, sites: sites)
        }
    }
}

extension ProfileExtensions: WKWebExtensionControllerDelegate {
    func webExtensionController(_ controller: WKWebExtensionController, openWindowsFor context: WKWebExtensionContext) -> [any WKWebExtensionWindow] {
        browsers
    }

    func webExtensionController(_ controller: WKWebExtensionController, focusedWindowFor context: WKWebExtensionContext) -> (any WKWebExtensionWindow)? {
        front
    }

    // Hush has one main window, so only a pop-up gets a window and anything else opens as tabs of the front Space.
    func webExtensionController(_ controller: WKWebExtensionController, openNewWindowUsing configuration: WKWebExtension.WindowConfiguration,
                                for context: WKWebExtensionContext, completionHandler: @escaping ((any WKWebExtensionWindow)?, (any Error)?) -> Void) {
        guard let profile, let engine, let url = configuration.tabURLs.first else {
            return completionHandler(nil, PageError("Hush opens no empty window"))
        }
        guard configuration.windowType == .popup else {
            Task { @MainActor [self] in
                guard let target = await home(for: url, of: id(of: context), asked: nil) else { return completionHandler(nil, PageError("no Space is showing")) }
                for (index, url) in configuration.tabURLs.enumerated() { open(url, in: target, foreground: index == 0) }
                completionHandler(target, nil)
            }
            return
        }
        let frame = configuration.frame
        let size = frame.width.isFinite && frame.height.isFinite && frame.width > 0 && frame.height > 0 ? frame.size : nil
        let page = engine.openPopup(profile, configuration: self.configuration(for: url), size: size)
        page.load(url)
        completionHandler(browser(of: page), nil)
    }

    func webExtensionController(_ controller: WKWebExtensionController, openNewTabUsing configuration: WKWebExtension.TabConfiguration,
                                for context: WKWebExtensionContext, completionHandler: @escaping ((any WKWebExtensionTab)?, (any Error)?) -> Void) {
        let asked = (configuration.window as? HushBrowser).flatMap { $0.isPopup ? nil : $0 }
        guard let url = configuration.url else { return completionHandler(nil, PageError("Hush has no page for an empty tab")) }
        Task { @MainActor [self] in
            guard let target = await home(for: url, of: id(of: context), asked: asked) else { return completionHandler(nil, PageError("Hush has no page for an empty tab")) }
            completionHandler(open(url, in: target, foreground: configuration.shouldBeActive), nil)
        }
    }

    func webExtensionController(_ controller: WKWebExtensionController, openOptionsPageFor context: WKWebExtensionContext,
                                completionHandler: @escaping ((any Error)?) -> Void) {
        guard let options = context.optionsPageURL else { return completionHandler(PageError("the extension has no options page")) }
        Task { @MainActor [self] in
            guard let target = await home(for: options, of: id(of: context), asked: nil) else { return completionHandler(PageError("no Space is showing")) }
            open(options, in: target, foreground: true)
            completionHandler(nil)
        }
    }

    @discardableResult
    func open(_ url: URL, in browser: HushBrowser, foreground: Bool, opener: HushPage? = nil) -> HushPage {
        let page = browser.makePage()
        page.load(url)
        browser.onNewPage?(page, foreground, opener, .tab)
        return page
    }

    func webExtensionController(_ controller: WKWebExtensionController, promptForPermissions permissions: Set<WKWebExtension.Permission>,
                                in tab: (any WKWebExtensionTab)?, for context: WKWebExtensionContext,
                                completionHandler: @escaping (Set<WKWebExtension.Permission>, Date?) -> Void) {
        let fresh = Set(permissions.filter { context.grantedPermissions[$0] == nil }.map(\.rawValue))
        let settle: (Bool) -> Void = { [weak self] yes in
            if yes { self?.noteGrant(context, tab: tab, permissions: fresh, sites: []) }
            completionHandler(yes ? permissions : [], nil)
        }
        guard let lines = Self.needsAsk(permissions.map(\.rawValue), from: context) else { return settle(true) }
        ask(lines, in: tab, for: context, done: settle)
    }

    func webExtensionController(_ controller: WKWebExtensionController, promptForPermissionMatchPatterns patterns: Set<WKWebExtension.MatchPattern>,
                                in tab: (any WKWebExtensionTab)?, for context: WKWebExtensionContext,
                                completionHandler: @escaping (Set<WKWebExtension.MatchPattern>, Date?) -> Void) {
        let lines = StoreAsk.lines(hosts: patterns.compactMap(\.host), everywhere: patterns.contains { $0.matchesAllHosts }, permissions: [])
        let fresh = Set(patterns.filter { context.grantedPermissionMatchPatterns[$0] == nil }.map(\.string))
        ask(lines, in: tab, for: context) { [weak self] yes in
            if yes { self?.noteGrant(context, tab: tab, permissions: [], sites: fresh) }
            completionHandler(yes ? patterns : [], nil)
        }
    }

    func webExtensionController(_ controller: WKWebExtensionController, didUpdate action: WKWebExtension.Action,
                                forExtensionContext context: WKWebExtensionContext) {
        changed()
    }

    // WebKit's own popover would show on a screen, so Hush never reads it and puts the popup's view in a view of its own.
    func webExtensionController(_ controller: WKWebExtensionController, presentActionPopup action: WKWebExtension.Action,
                                for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        guard let id = id(of: context), let view = action.popupWebView else {
            action.closePopup()
            return completionHandler(PageError("the popup has no page"))
        }
        let browser = (asked?.id == id ? asked?.browser.value : nil) ?? front
        asked = nil
        closePopup()
        guard let browser, let show = browser.onPopup, allows(id, in: browser) else {
            action.closePopup()
            return completionHandler(nil)
        }
        let made = ExtensionPopup(id: id, action: action, view: view)
        made.onClosedItself = { [weak self, weak browser, weak made] in
            guard let self, let made else { return }
            closedItself(made, in: browser)
        }
        popup = made
        popupBrowser = Weak(browser)
        show(made)
        completionHandler(nil)
    }

    func webExtensionController(_ controller: WKWebExtensionController, sendMessage message: Any, toApplicationWithIdentifier name: String?,
                                for context: WKWebExtensionContext, replyHandler: @escaping (Any?, (any Error)?) -> Void) {
        guard let id = id(of: context), let name else { return replyHandler(nil, NativeHosts.Failure.missing) }
        if name == ChromeFace.host {
            if !face.answer(message, from: id, reply: replyHandler) { replyHandler(nil, NativeHosts.Failure.missing) }
            return
        }
        guard face.reaches(native: name, from: id) else { return replyHandler(nil, NativeHosts.Failure.forbidden) }
        native.send(message, to: name, from: "\(Self.scheme)://\(id)/", reply: replyHandler)
    }

    func webExtensionController(_ controller: WKWebExtensionController, connectUsing port: WKWebExtension.MessagePort,
                                for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        guard let id = id(of: context), let name = port.applicationIdentifier else { return completionHandler(NativeHosts.Failure.missing) }
        if name == ChromeFace.host { return completionHandler(face.connect(port, from: id)) }
        let workers = name.hasPrefix(ChromeFace.workerMark)
        let host = workers ? String(name.dropFirst(ChromeFace.workerMark.count)) : name
        guard face.reaches(native: host, from: id) else { return completionHandler(NativeHosts.Failure.forbidden) }
        completionHandler(native.connect(port, to: host, from: "\(Self.scheme)://\(id)/", worker: workers ? context.backgroundView : nil))
    }
}

extension HushProfile {
    func extensionsLoaded() async { await extensions.settled() }

    func installUnpacked(_ path: String) async -> (id: String, ok: Bool) { await extensions.install(folder: path) }

    func installedExtensions() -> [InstalledExtension] { extensions.installed() }

    func heldExtensionIDs() -> Set<String> { extensions.heldIDs() }

    func uninstallExtension(_ id: String) { extensions.uninstall(id) }

    func setExtension(_ id: String, on: Bool) async -> Bool { await extensions.setOn(id, on) }

    func pinExtension(_ id: String, _ pinned: Bool) { pinned ? extensions.pin(id) : extensions.unpin(id) }

    func setExtensionPrivate(_ id: String, _ on: Bool) -> Bool { extensions.setPrivate(id, on) }

    func extensionHasOptions(_ id: String) -> Bool { extensions.hasOptions(id) }

    func openExtensionOptions(_ id: String, from page: HushPage) -> Bool { extensions.openOptions(id, from: page) }
}
