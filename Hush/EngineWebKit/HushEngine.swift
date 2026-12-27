import AppKit
import HushCore
import WebKit

@MainActor
protocol HushEngineDelegate: AnyObject {
    // The engine is up, so profiles can load.
    func engineStarted(_ engine: HushEngine)
    // A page asked for a popup window, so the engine made a browser that needs one.
    func engine(_ engine: HushEngine, didOpenPopup browser: HushBrowser)
    // A browser closed at a quit names the closed window its pages were kept under, which restoreSession takes at the next launch.
    func engine(_ engine: HushEngine, didClose browser: HushBrowser, restoration: Int?)
}

struct RestoredWindow {
    let browser: HushBrowser
    let pages: [HushPage]
}

// The WebKit engine. Everything above it uses HushEngine, HushProfile, HushBrowser and HushPage.
@MainActor
final class HushEngine: NSObject {
    struct Config {
        var dataDir: URL
        var extraArgs: [String]
        var testing: Bool
        var downloads: URL
        var quitWatch: TimeInterval
        var closeGap: TimeInterval = 0
        var guarded = false
        // A launch without the folder's lock may run beside another one, so it moves no store and removes no deleted folder.
        var locked = true
        var prints: URL?
    }

    let config: Config
    private var partials: URL { config.dataDir.appending(path: "Partial Downloads") }
    weak var delegate: HushEngineDelegate?
    private(set) var profiles: [String: HushProfile] = [:]
    private(set) var privateProfiles: [String: HushProfile] = [:]
    private(set) var browsers: [HushBrowser] = []
    private var quitting = false
    private var cookiesKept: Task<Void, Never>?
    private var restored = 0
    private var storeSkip: StoreMove.Skip?
    private var popupsMade = 0
    var holdsQuit = false
    var tabHome: ((HushBrowser) -> HushBrowser?)?
    // A private window's browser maps to the main window's browser of the same Space, so an extension's own page opens there.
    var mainHome: (@MainActor (HushBrowser) async -> HushBrowser?)?
    var onDownload: ((HushDownload) -> Void)?
    let siteNotes = SiteNoteCenter.shared
    var onExtensionGrant: ((_ profile: HushProfile, ExtensionGrantAsk, _ window: NSWindow?, _ done: @escaping (Bool) -> Void) -> Void)?
    private lazy var book = ProfileBook(file: config.dataDir.appending(path: "WebKit Profiles.json"))
    // A test instance's host rules need their proxy up before the first data store loads a page.
    private lazy var hostMap: Task<HostMap?, Never> = Task { [config] in
        guard config.testing, let map = HostMap(args: config.extraArgs) else { return nil }
        guard await map.start() else {
            Log.line("host map: the proxy didn't start, so mapped hosts go to their own addresses")
            return nil
        }
        Log.line("host map: mapped hosts go through a local proxy")
        return map
    }

    init(config: Config) {
        self.config = config
    }

    // The support and log folders keep their first name, so an update finds the data that is already there.
    nonisolated static let home = "Hush WebKit"
    // Profiles live in this app group's container, which macOS keeps other apps out of.
    static let profileGroup = "dev.hla.hush.webkit"
    static let extensionsPage = ExtensionsPage.address
    static let historyPage = "\(OwnPages.scheme)://\(HistoryPage.host)"
    static let changelogPage = "\(OwnPages.scheme)://\(ChangelogPage.host)"
    static func showsExtensions(_ url: URL?) -> Bool { ExtensionsPage.shows(url) }
    var version: String {
        let info = Bundle(for: WKWebView.self).infoDictionary
        return "WebKit " + ((info?["CFBundleVersion"] as? String) ?? "unknown")
    }

    var pages: [HushPage] { browsers.flatMap(\.pages) }

    func boot() -> Int32 {
        PageMenuGate.install()
        PageMenuGate.refusedForAgent = { AgentRig.refusesMenu($0, for: $1) }
        PageMenuGate.unarmed = { HushPage.dressPDFMenu($0, $1, $2) }
        PageWebView.refusesDrags = config.testing
        PageWebView.silent = config.testing
        PiPHost.testing = config.testing
        PiPHost.silentFloats = config.testing && config.extraArgs.contains(PiPHost.silentFlag)
        if !config.testing, config.extraArgs.contains(PiPHost.silentFlag) { Log.line("webkit: \(PiPHost.silentFlag) is for test instances, so it does nothing here") }
        // Chromium checks spelling as the user types and WebKit only once this default is on, so Hush registers it before a page reads it.
        UserDefaults.standard.register(defaults: ["WebContinuousSpellCheckingEnabled": true])
        try? FileManager.default.createDirectory(at: config.dataDir, withIntermediateDirectories: true)
        InspectorStore.install(in: config.dataDir)
        // A quit or a crash can leave a print's PDF behind, so a launch that holds the folder clears what the last one left.
        if let prints = config.prints, config.locked { try? FileManager.default.removeItem(at: prints) }
        PageWebDialog.folder = config.prints
        // A download a quit or a crash cut short leaves its part here, and nothing resumes it, so the same launch clears it.
        if config.locked { try? FileManager.default.removeItem(at: partials) }
        let keys = "--ignore-certificate-errors-spki-list="
        if config.testing {
            SiteNoteCenter.keepOffMac()
            // A scenario makes one view on WebKit's default store, so it sees the watch fail the run.
            if config.extraArgs.contains(StoreWatch.testSwitch) { _ = WKWebView(frame: .zero, configuration: WKWebViewConfiguration()) }
            CertTrust.testKeys = Set(config.extraArgs.filter { $0.hasPrefix(keys) }.flatMap { $0.dropFirst(keys.count).split(separator: ",").map(String.init) })
            PageOcclusion.likeRealLaunch = config.extraArgs.contains(PageOcclusion.testSwitch)
            func seconds(_ flag: String) -> TimeInterval {
                config.extraArgs.first { $0.hasPrefix(flag) }.flatMap { TimeInterval(String($0.dropFirst(flag.count))) } ?? 0
            }
            HushProfile.saveGap = seconds(HushProfile.saveGapFlag)
            HushProfile.compactGap = seconds(HushProfile.compactGapFlag)
            HushProfile.loadGap = seconds(HushProfile.loadGapFlag)
        }
        storeSkip = StoreMove.skip(dataDir: config.dataDir, testing: config.testing, locked: config.locked, guarded: config.guarded,
                                   bookReadable: !book.broken)
        for entry in book.waiting { removeFiles(of: entry, atLaunch: true) }
        StoreMove.run(skip: storeSkip, entries: book.entries, named: Set((book.entries + book.waiting).compactMap(\.storeID)),
                      dataDir: config.dataDir, testing: config.testing, args: config.extraArgs)
        SuggestFetch.configure(testing: config.testing, args: config.extraArgs)
        let ignored = config.extraArgs.filter { !(config.testing && ($0.hasPrefix("--host-resolver-rules=") || $0.hasPrefix(keys) || $0.hasPrefix(StoreMove.realStore)
            || $0.hasPrefix(SuggestFetch.flag) || $0 == PageOcclusion.testSwitch || $0 == PiPHost.silentFlag || $0 == StoreWatch.testSwitch
            || $0.hasPrefix(HushProfile.saveGapFlag) || $0.hasPrefix(HushProfile.compactGapFlag) || $0.hasPrefix(HushProfile.loadGapFlag))) }
        if !ignored.isEmpty { Log.line("webkit: engine switches ignored: \(ignored.count)") }
        Log.line("engine \(version)")
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            Log.line("browser process ready, engine \(version)")
            delegate?.engineStarted(self)
        }
        NSApp.run()
        Log.line("run loop quit")
        return 0
    }

    func makeBrowser(_ profile: HushProfile, window: NSWindow, id: String) -> HushBrowser {
        let browser = HushBrowser(engine: self, windowID: id, profile: profile)
        browser.setWindow(window)
        browsers.append(browser)
        profile.extensions.opened(browser)
        return browser
    }

    // WebKit loads the pop-up's request into the page once createWebView returns, so the shell hears of the window a turn later.
    func openPopup(_ profile: HushProfile, configuration: WKWebViewConfiguration, size: NSSize?, opener: HushBrowser? = nil) -> HushPage {
        popupsMade += 1
        let browser = HushBrowser(engine: self, windowID: "hush-popup-\(popupsMade)", profile: profile, popup: true, size: size)
        browser.opener = opener
        browsers.append(browser)
        profile.extensions.opened(browser)
        let page = browser.makePage(on: configuration)
        Log.line("a pop-up window opens as \(browser.windowID)")
        DispatchQueue.main.async { [weak self] in
            guard let self, browsers.contains(where: { $0 === browser }) else { return }
            delegate?.engine(self, didOpenPopup: browser)
        }
        return page
    }

    // The pages come back without views, so the ones the shell puts to sleep at once never load.
    func restoreSession(_ session: Int, profile: HushProfile, window: NSWindow) async -> RestoredWindow? {
        guard let saved = profile.takeWindow(session) else {
            Log.line("no closed window \(session) in \(profile.name) to restore")
            return nil
        }
        restored += 1
        let browser = makeBrowser(profile, window: window, id: "hush-restored-\(restored)")
        let pages = saved.map { browser.makePage(from: $0) }
        Log.line("restored closed window \(session) of \(profile.name) with \(pages.count) pages")
        return RestoredWindow(browser: browser, pages: pages)
    }

    func shutdown() {
        guard !quitting else { return }
        quitting = true
        Log.line("shutdown: closing \(pages.count) pages in \(browsers.count) browsers")
        // A test's held load goes on from here, so it comes back inside the quit.
        if HushProfile.loadGap > 0 { endLoadGap() }
        let kept = Array(profiles.values)
        for profile in kept { profile.flush() }
        let saving = Task { for profile in kept { await profile.keepSessionCookies() } }
        cookiesKept = Task {
            // The network process can stall, so a quit waits at most 2 s for the cookies.
            await withTaskGroup(of: Void.self) { group in
                group.addTask { await saving.value }
                group.addTask { try? await Task.sleep(for: .seconds(2)) }
                await group.next()
                group.cancelAll()
            }
        }
        guard !browsers.isEmpty || closing > 0 else { return quitAfterCookies() }
        for browser in browsers { browser.closeWithPages(after: config.closeGap) }
    }

    private func quitAfterCookies() {
        Task {
            await cookiesKept?.value
            // A page records visits and titles until it closes, like the title its dialog's answer sets, so the quit flushes again before the exit.
            for profile in profiles.values { profile.flush() }
            quitEngine()
        }
    }

    // NSApp.run returns only after an event once stop is set, so a made event follows the stop.
    private func quitEngine() {
        let wait = config.quitWatch
        DispatchQueue.global().asyncAfter(deadline: .now() + wait) {
            Log.line("FAIL quit watchdog: the engine's run loop still ran \(Int(wait)) s after the quit, exiting")
            Log.finish()
            _exit(0)
        }
        guard !holdsQuit else { return }
        NSApp.stop(nil)
        if let wake = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0,
                                         windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0) {
            NSApp.postEvent(wake, atStart: false)
        }
    }

    nonisolated static func watchStores() { StoreWatch.install() }

    func holdRestores(for seconds: TimeInterval, keepingState: Bool) {
        HushPage.restoreHold = seconds
        HushPage.sleepKeepsState = keepingState
    }

    func inspectorStore(of page: HushPage, close: Bool) -> (hush: Bool, persistent: Bool, outsideProfiles: Bool, dir: String?, loaded: Bool)? {
        guard let (store, loaded) = page.connectedInspector(close: close) else { return nil }
        let profilesDir = config.dataDir.appending(path: "User Data", directoryHint: .isDirectory).standardizedFileURL.path + "/"
        let inProfiles = profiles.values.contains { $0.store === store } || InspectorStore.dir?.standardizedFileURL.path.hasPrefix(profilesDir) == true
        return (store === InspectorStore.store, store.isPersistent, !inProfiles, InspectorStore.dir?.path, loaded)
    }

    // MARK: Profiles

    var profileFolders: [String] { book.entries.map(\.folder) }

    // Chromium keeps each profile under User Data, so a WebKit profile sits where tests and tools look for one.
    private func folderDir(_ folder: String) -> URL { config.dataDir.appending(path: "User Data").appending(path: folder) }

    // A packed extension's copy sits in its profile's folder, so a profile that hasn't loaded answers too.
    func holdsPackedCopy(of id: String, inProfile folder: String) -> Bool {
        FileManager.default.fileExists(atPath: folderDir(folder).appending(path: PackedCopy.folder).appending(path: id).path)
    }

    func packedCopies(inProfile folder: String, includingOff: Bool = false) -> [StoreCopy] {
        profiles[folder]?.extensions.packedCopies(includingOff: includingOff)
            ?? ProfileExtensions.packedCopies(inProfile: folderDir(folder), includingOff: includingOff)
    }

    // A profile that isn't loaded still has its list on disk, so the page can say which Spaces hold an extension.
    func presence(of id: String, inProfile folder: String) -> (held: Bool, off: Bool) {
        profiles[folder]?.extensions.presence(of: id) ?? ProfileExtensions.presence(of: id, inProfile: folderDir(folder))
    }

    // A folder the book doesn't know means a new profile named `name`, backed by a data store of its own, under that folder when one is named.
    func profile(folder: String?, name: String) async throws -> HushProfile {
        let map = await hostMap.value
        if let folder, let loaded = profiles[folder] { return loaded }
        let start = Date()
        let entry: ProfileList.Entry
        if let folder, let known = book.entries.first(where: { $0.folder == folder }) {
            entry = known
        } else {
            entry = book.add(name: name, folder: folder)
        }
        let dir = folderDir(entry.folder)
        // A new profile has nothing to read, so it is made in this turn.
        let history = folder == nil ? HistoryFiles.open(dir: dir, name: entry.name) : await openHistory(in: dir, name: entry.name)
        let links = await VisitedLinks.seeded(with: history.pages, name: entry.name)
        if let loaded = profiles[entry.folder] { return loaded }
        // The user can delete the Space or quit while its history loads, and a profile made after that brings the folder back or opens a store mid-quit.
        guard !quitting, book.entries.contains(where: { $0.folder == entry.folder }) else {
            Log.line("history of \(entry.name): \(quitting ? "the quit" : "its Space's delete") came during the load, so no profile was made")
            throw CancellationError()
        }
        let old = StoreMove.opening(entry, in: dir, skip: storeSkip, testing: config.testing, args: config.extraArgs)
        let store = old.store ?? Self.store(in: dir.appending(path: "WebKit"))
        map?.apply(to: store)
        let profile = HushProfile(store: store, folder: entry.folder, name: entry.name, dir: dir, history: history, links: links,
                                  downloads: config.downloads, partials: partials, testing: config.testing, oldExtensions: old.extensions)
        profile.onUserDownload = { [weak self] in self?.onDownload?($0) }
        profile.extensions.engine = self
        profile.onExtensionGrant = { [weak self, weak profile] ask, window, done in
            guard let forward = self?.onExtensionGrant, let profile else { return done(false) }
            forward(profile, ask, window, done)
        }
        profiles[profile.folder] = profile
        await profile.restoreSessionCookies()
        Log.line("profile ready: \(profile.name) in \(profile.folder) after \(Int(Date().timeIntervalSince(start) * 1000)) ms")
        return profile
    }

    private func openHistory(in dir: URL, name: String) async -> HistoryFiles.Opened {
        // The control socket starts after the first profile, so a test can act only in a later one's load.
        let hold = profiles.isEmpty ? 0 : HushProfile.loadGap
        return await Task.detached(priority: .userInitiated) { HistoryFiles.open(dir: dir, name: name, hold: hold) }.value
    }

    func endLoadGap() { HistoryFiles.endHold() }

    // An identified store lives under ~/Library/WebKit/<bundle id>, where any app can read it, so each store sits in its profile's folder in the box
    // through WebKit's private configuration.
    static func store(in dir: URL) -> WKWebsiteDataStore {
        guard let kind = NSClassFromString("_WKWebsiteDataStoreConfiguration") as? NSObject.Type,
              kind.instancesRespond(to: NSSelectorFromString("initWithDirectory:")),
              WKWebsiteDataStore.responds(to: NSSelectorFromString("_storeWithConfiguration:")) else {
            Log.line("FAIL webkit: no directory data store, so the profile keeps nothing past a quit")
            return .nonPersistent()
        }
        // alloc hands back an owned object that init consumes, and init's result is owned, so only that one is taken retained.
        let blank = kind.perform(NSSelectorFromString("alloc")).takeUnretainedValue()
        let conf = blank.perform(NSSelectorFromString("initWithDirectory:"), with: dir).takeRetainedValue()
        guard let made = WKWebsiteDataStore.perform(NSSelectorFromString("_storeWithConfiguration:"), with: conf).takeUnretainedValue() as? WKWebsiteDataStore else {
            Log.line("FAIL webkit: no directory data store, so the profile keeps nothing past a quit")
            return .nonPersistent()
        }
        return made
    }

    func privateProfile(of profile: HushProfile) async throws -> HushProfile {
        let map = await hostMap.value
        if let made = privateProfiles[profile.folder] { return made }
        let store = WKWebsiteDataStore.nonPersistent()
        map?.apply(to: store)
        let made = HushProfile(store: store, folder: profile.folder, name: profile.name, dir: nil, links: VisitedLinks.empty(), downloads: config.downloads, partials: partials, testing: config.testing, sharing: profile.extensions)
        made.onUserDownload = { [weak self] in self?.onDownload?($0) }
        made.extensions.engine = self
        privateProfiles[profile.folder] = made
        Log.line("private profile ready for \(profile.folder)")
        return made
    }

    func dropPrivateProfile(_ folder: String) {
        guard let dropped = privateProfiles.removeValue(forKey: folder) else { return }
        dropped.cancelAll()
        dropped.extensions.privateEnded()
        Log.line("private profile dropped for \(folder)")
    }

    func close(_ closing: [HushBrowser]) async {
        for browser in closing {
            browser.closeAllPages()
            browser.close()
        }
    }

    // WebKit's helpers can write a loaded profile's files back after a remove, so WebKit clears its data now and the folder goes at the next boot.
    func deleteProfile(_ folder: String) {
        let loaded = profiles[folder]
        profiles[folder] = nil
        book.remove(folder)
        guard let loaded else {
            // No helper of this launch opened a profile that never loaded, so its folder goes at once.
            if let entry = book.waiting.first(where: { $0.folder == folder }) { removeFiles(of: entry, atLaunch: false) }
            return
        }
        loaded.extensions.unloadAll()
        if config.testing { lastDeleted = loaded }
        Task {
            await loaded.store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
            await loaded.extensions.removeStorage()
            Log.line("a deleted profile's site and extension data were cleared, and its folder goes at the next launch")
        }
    }

    private(set) var lastDeleted: HushProfile?

    // A folder that won't go stays in the book, so the next launch tries again.
    private func removeFiles(of entry: ProfileList.Entry, atLaunch: Bool) {
        guard config.locked else { return }
        let dir = folderDir(entry.folder)
        var gone = StoreMove.oldPlaces(of: entry, skip: storeSkip)
        if book.clearsFolder(entry), FileManager.default.fileExists(atPath: dir.path) { gone.append(dir) }
        for place in gone {
            do { try FileManager.default.removeItem(at: place) } catch {
                return Log.line("FAIL a deleted profile's files weren't removed: \((error as NSError).domain) \((error as NSError).code)")
            }
        }
        book.cleared(entry)
        Log.line("a deleted profile's files left the disk" + (atLaunch ? " at launch" : ""))
    }

    func cancelDownload(_ id: String) -> Bool {
        profiles.values.contains { $0.cancel(id) } || privateProfiles.values.contains { $0.cancel(id) }
    }

    private var closing = 0

    func letGo(_ browser: HushBrowser) -> Bool {
        guard browsers.contains(where: { $0 === browser }) else { return false }
        browsers.removeAll { $0 === browser }
        browser.profile.extensions.closed(browser)
        closing += 1
        return true
    }

    func browserClosed(_ browser: HushBrowser, restoration: Int?) {
        closing -= 1
        Log.line("browser closed for window \(browser.windowID)")
        delegate?.engine(self, didClose: browser, restoration: restoration)
        if quitting, browsers.isEmpty, closing == 0 { quitAfterCookies() }
    }
}

enum PageOpening {
    case tab, peek, split
}

// The file behind the profile list, which every change saves.
@MainActor
final class ProfileBook {
    private let file: URL
    private var list = ProfileList()
    private(set) var broken = false

    var entries: [ProfileList.Entry] { list.entries }
    var waiting: [ProfileList.Entry] { list.waiting }

    init(file: URL) {
        self.file = file
        guard let data = try? Data(contentsOf: file) else { return }
        if let read = try? ProfileList(data: data) {
            list = read
            return
        }
        broken = true
        // Saving over a book Hush can't read would lose every profile's store id, so it moves aside first.
        let aside = JSONFile.moveAside(file)
        Log.line("FAIL \(file.lastPathComponent) isn't readable, so it moved aside to \(aside.lastPathComponent)")
    }

    func add(name: String, folder: String? = nil) -> ProfileList.Entry {
        let entry = list.add(name: name, folder: folder)
        save()
        return entry
    }

    func remove(_ folder: String) {
        list.remove(folder)
        save()
    }

    func clearsFolder(_ entry: ProfileList.Entry) -> Bool { list.clearsFolder(entry) }

    func cleared(_ entry: ProfileList.Entry) {
        list.cleared(entry)
        save()
    }

    private func save() { try? list.data.write(to: file, options: .atomic) }
}
