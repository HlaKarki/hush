import AppKit
import CryptoKit
import HushCore
import WebKit

struct HistoryVisit {
    let url: URL
    let title: String
    let time: Date
    let transition: Int
}

struct HistoryRow {
    let url: String
    let title: String
    let visits: Int
    let typed: Int
    let last: Date
}

struct InstalledExtension {
    let id: String
    let name: String
    let enabled: Bool
    let fromStore: Bool
    // An engine that can't tell leaves it nil, so nil never reads as a stopped worker.
    var running: Bool? = nil
    var inPrivate = false
    var summary = ""
    var limits: [String] = []
}

// One Space profile: a WebKit data store for cookies and storage, plus the history, site searches and icons WebKit doesn't keep.
@MainActor
final class HushProfile: NSObject {
    let store: WKWebsiteDataStore
    let name: String
    let folder: String
    let dir: URL?
    let testing: Bool
    let downloadsFolder: URL
    // macOS keeps WebKit's network process out of Downloads even once the user let Hush in, so a file lands here and Hush moves it.
    let partials: URL
    // A profile whose extension data hasn't moved into its folder yet opens it by this controller id where WebKit put it.
    let oldExtensions: UUID?
    var onUserDownload: ((HushDownload) -> Void)?
    var onExtensionGrant: ((ExtensionGrantAsk, _ window: NSWindow?, _ done: @escaping (Bool) -> Void) -> Void)?
    private var offRecord: Set<Int> = []
    private var history: [Page] = []
    private var searches: [SearchSite] = []
    var icons: [String: NSImage] = [:]
    // Chromium keeps only a hash of each icon URL that answered 404, so the set does too and a long URL costs one word.
    var missingIcons: Set<Int> = []
    var absentIcons: Set<String> = []
    private var madeIconSession: URLSession?
    // A connection kept from one visit to the next tells an icon's server both are one person's, so each profile, a private one too, has its own.
    var iconSession: URLSession {
        if let madeIconSession { return madeIconSession }
        let made = HostMap.iconSession()
        madeIconSession = made
        return made
    }
    private var saveSoon: DispatchWorkItem?
    // profile.json is the base and history.jsonl the changes since it, so a visit appends a line and a compaction folds the log back in.
    private var files: HistoryFiles?
    private var pending = HistoryPending()
    // The base holds the whole history once the queued writes land and the log is empty, so a quit's compaction can skip.
    private var compacted = true
    // Searches and zooms live only in the base, so a change to either compacts.
    private var compactDue = false
    // Each visit and title looks its page up, and a scan of 20,000 pages held the main thread 3 to 7 ms, so the pages keep an index once one is asked for.
    private var rows: [String: Int]?
    private var zooms: [String: Double] = [:]
    private let zoomPages = NSHashTable<HushPage>.weakObjects()
    let certs = CertTrust()
    private let sharedExtensions: ProfileExtensions?
    private(set) lazy var extensions = sharedExtensions ?? ProfileExtensions(profile: self, dir: dir, testing: testing)
    private(set) lazy var ownPages = OwnPages(self)
    private(set) lazy var sitePermissions = SitePermissions(file: dir?.appending(path: "permissions.json"))
    private var notes: SiteNoteStore?
    var downloads: [String: Download] = [:]
    var downloadCount = 0
    // WebKit draws a link visited only from the store a page's configuration names, so each profile keeps its own, seeded
    // from its history, and a private profile's starts empty and goes with it.
    private let visitedLinks: NSObject? = {
        let made = (NSClassFromString("_WKVisitedLinkStore") as? NSObject.Type)?.init()
        _ = WebKitSPI.check(made != nil, "_WKVisitedLinkStore", "a visited link shows as unvisited")
        return made
    }()

    // A private profile has no folder of its own, and that is the one definition of private.
    var isPrivate: Bool { dir == nil }

    func logged(_ name: @autoclosure () -> String) -> String { isPrivate ? "a private page" : name() }

    // The command bar ranks a copy of the pages on each key, so the profile keeps them in the rank's own type and the copy costs nothing.
    typealias Page = VisitedPage

    private struct Saved: Codable {
        var history: [Page]
        var searches: [[String]]
        var zooms: [String: Double]?
    }

    // A private profile has no folder of its own, so it keeps its history in memory only.
    init(store: WKWebsiteDataStore, folder: String, name: String, dir: URL?, downloads: URL, partials: URL, testing: Bool, oldExtensions: UUID? = nil, sharing: ProfileExtensions? = nil) {
        self.store = store
        sharedExtensions = sharing
        StoreWatch.own(store)
        self.oldExtensions = oldExtensions
        self.folder = folder
        self.name = name
        self.dir = dir
        downloadsFolder = downloads
        self.partials = partials
        self.testing = testing
        super.init()
        guard let dir else { return }
        notes = SiteNoteStore(profile: self)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let files = HistoryFiles(dir: dir, name: name)
        self.files = files
        let began = CACurrentMediaTime()
        load(files)
        seedLinks()
        // The bench reads the hold from this line, so keep its words.
        Log.line("history of \(name): longest hold \(String(format: "%.1f", (CACurrentMediaTime() - began) * 1000)) ms, \(history.count) pages")
    }

    // An idle connection stays up 30 s on its own, so it closes with the profile. A page holds its profile, so no fetch can still need it.
    deinit { madeIconSession?.finishTasksAndInvalidate() }

    // A torn last line is the one append a kill cut short, so only it goes. Anything else that doesn't read means the files
    // can't be trusted, so both move aside the way zaps.json does and the history starts empty, so no save writes over them.
    private func load(_ files: HistoryFiles) {
        if FileManager.default.fileExists(atPath: files.base.path) {
            guard let data = try? Data(contentsOf: files.base), let saved = try? JSONDecoder().decode(Saved.self, from: data) else {
                files.moveAside()
                return Log.line("history of \(name): profile.json doesn't read, so it and history.jsonl moved aside as .broken files and the history starts empty")
            }
            history = saved.history
            searches = saved.searches.compactMap { $0.count == 3 ? SearchSite(name: $0[0], keyword: $0[1], template: $0[2]) : nil }
            zooms = saved.zooms ?? [:]
            files.baseBytes = data.count
        }
        let replay = Date()
        guard let data = try? Data(contentsOf: files.log) else { return }
        let read = HistoryLog.read(data)
        if let line = read.badLine {
            history = []
            files.moveAside()
            // The base did read, so its searches and zooms go into a new base.
            compactDue = true
            save()
            return Log.line("history of \(name): line \(line) of history.jsonl doesn't read, so it and profile.json moved aside as .broken files and the history starts empty")
        }
        if read.torn {
            files.cut(to: read.keep)
            Log.line("history of \(name): dropped a torn last line of history.jsonl")
        } else if read.unterminated {
            files.endLine(at: read.keep)
        } else {
            files.logBytes = read.keep
        }
        HistoryLog.apply(read.changes, to: &history)
        compacted = read.changes.isEmpty
        let ms = String(format: "%.1f", Date().timeIntervalSince(replay) * 1000)
        Log.line("history of \(name): replayed \(read.changes.count) changes from a \(data.count / 1024) KB log in \(ms) ms")
    }

    // Sites and extensions take a WebKit view with no Safari token for an app's own web view, so every page names the Mac's Safari.
    static let agentName: String = {
        let safari = Bundle(path: "/Applications/Safari.app")?.infoDictionary?["CFBundleShortVersionString"] as? String
        let os = ProcessInfo.processInfo.operatingSystemVersion
        return "Version/\(safari ?? "\(os.majorVersion).\(os.minorVersion)") Safari/605.1.15"
    }()

    // An extension's own page starts from the configuration WebKit makes for it, and every page's view names the profile's
    // extension controller, so content scripts run in it and chrome.tabs can reach it.
    func configuration(on base: WKWebViewConfiguration? = nil) -> WKWebViewConfiguration {
        let conf = base ?? WKWebViewConfiguration()
        conf.applicationNameForUserAgent = Self.agentName
        conf.websiteDataStore = store
        conf.webExtensionController = extensions.controller
        // WebKit's element full screen opens a window of its own on a screen, so it stays off.
        conf.preferences.isElementFullscreenEnabled = false
        // WebKit's Picture in Picture opens the Mac's own panel, so it stays off unless Hush can take the video into its own.
        if WebKitSPI.setAllowsPiP.present {
            conf.preferences.setValue(PiPHost.ready, forKey: "allowsPictureInPictureMediaPlayback")
        }
        // WebKit drops a window.open no click started and tells nobody, so every one reaches Hush, which asks the user about those.
        conf.preferences.javaScriptCanOpenWindowsAutomatically = HushPage.tellsClick
        // Each load's lookup goes to the Mac's own Safe Browsing service, outside a test's processes and home, so a test instance turns the warning off.
        if testing { conf.preferences.isFraudulentWebsiteWarningEnabled = false }
        if isPrivate { WebKitSPI.setIntegrityPolicy.set(conf.defaultWebpagePreferences, WebKitSPI.filtersLinks) }
        HushPage.addFullScreen(to: conf)
        SiteNoteCenter.addKeptAnswer(to: conf)
        PageForms.add(to: conf)
        OwnPages.add(to: conf, profile: self)
        HushPage.addMedia(to: conf)
        HushPage.addIcons(to: conf)
        StorePage.add(to: conf)
        PageSource.add(to: conf)
        FindMark.add(to: conf)
        if let visitedLinks { WebKitSPI.setVisitedLinkStore.send(conf, visitedLinks) }
        // WebKit opens the Mac's speaker even for a muted page, so a test's pages never start media, and the user's wait for a click before sound as Safari's do.
        conf.mediaTypesRequiringUserActionForPlayback = testing ? .all : .audio
        if testing { HushPage.addEvalAnswers(to: conf) }
        // An extension's frame inside a tab runs the tab's scripts, so a profile with a Web Store build gives every tab the face.
        if extensions.faces { ChromeFaceHost.addPageScript(to: conf.userContentController, key: extensions.faceKey) }
        return conf
    }

    func isOffRecord(_ page: HushPage) -> Bool { offRecord.contains(page.sessionID) }

    // History saves 0.3 s after a change and writes off the main thread, so a quit puts what is still waiting in the log and waits for every write.
    // The next launch replays the log, so a quit folds it into the base only past HistoryLog.quitFloor, or once a search or zoom changed.
    func flush() {
        saveSoon?.cancel()
        saveSoon = nil
        if let files, !compacted || compactDue || !pending.isEmpty { compact(files, hold: Self.compactGap, weighed: !compactDue) }
        Self.writes.sync {}
    }

    // A kill loses visits still in memory and an import moves its mark after this answers, so it answers once the batch's write lands.
    func historyStored() async -> Bool {
        writeNow()
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in Self.writes.async { done.resume() } }
        return true
    }

    private func writeNow() {
        guard let work = saveSoon else { return }
        saveSoon = nil
        work.perform()
        work.cancel()
    }

    // MARK: Zoom

    // Chromium keeps one zoom per host, which every tab there follows and a relaunch keeps, so the profile keeps WebKit's the same way.
    func zoom(for url: URL?) -> Double { url?.host().flatMap { zooms[$0] } ?? 1 }

    func follow(_ page: HushPage) { zoomPages.add(page) }

    func setZoom(_ factor: Double, for host: String) {
        zooms[host] = abs(factor - 1) < 0.001 ? nil : factor
        compactDue = true
        save()
        for page in zoomPages.allObjects where page.url?.host() == host { page.siteZoomChanged() }
    }

    func storedCookies() async -> [HTTPCookie]? { await store.httpCookieStore.allCookies() }

    // MARK: Site search

    func siteSearches() -> [SearchSite] { searches }

    func addSiteSearch(_ site: SearchSite) throws {
        guard !searches.contains(where: { $0.keyword == site.keyword }) else { throw PageError("a site search has the keyword \(site.keyword)") }
        searches.append(site)
        compactDue = true
        save()
    }

    func removeSiteSearch(_ keyword: String) throws {
        guard searches.contains(where: { $0.keyword == keyword }) else { throw PageError("no site search has the keyword \(keyword)") }
        searches.removeAll { $0.keyword == keyword }
        compactDue = true
        save()
    }

    // MARK: History

    // An import brings thousands of visits a batch, so the rows are found through one index and saved once.
    func addVisits(_ visits: [HistoryVisit]) async -> Bool {
        var rows = self.rows ?? Self.index(history)
        for visit in visits {
            let key = visit.url.absoluteString
            let typed = visit.transition & 0xff == 1 ? 1 : 0
            touched(key)
            guard let index = rows[key] else {
                rows[key] = history.count
                history.append(Page(url: key, title: visit.title, visits: 1, typed: typed, last: visit.time))
                continue
            }
            history[index].visits += 1
            history[index].typed += typed
            if visit.time >= history[index].last, !visit.title.isEmpty { history[index].title = visit.title }
            history[index].last = max(history[index].last, visit.time)
        }
        self.rows = rows
        if !visits.isEmpty { save() }
        for visit in visits { addLink(visit.url.absoluteString) }
        return true
    }

    func keepOutOfHistory(_ page: HushPage) {
        offRecord.insert(page.sessionID)
        page.followRecord()
    }

    func keepInHistory(_ page: HushPage) {
        offRecord.remove(page.sessionID)
        page.followRecord()
    }

    private func addLink(_ url: String) {
        if let visitedLinks { WebKitSPI.addVisitedLink.send(visitedLinks, url) }
    }

    private func seedLinks() {
        for page in history { addLink(page.url) }
    }

    // Only http and https pages count, the way Chromium's History page lists them.
    func visited(_ page: HushPage, url: URL, typed: Bool) {
        guard !offRecord.contains(page.sessionID), url.scheme == "http" || url.scheme == "https" else { return }
        record(url, title: page.ownTitle ?? "", typed: typed, at: Date())
    }

    // An agent's page can sit on an address the user visited, so its title stays out of the user's row the way its visit does.
    func titled(_ page: HushPage, url: URL, title: String) {
        guard !offRecord.contains(page.sessionID) else { return }
        // A page can add a #fragment as it loads, which records no visit, so its title goes to the row of the address without one.
        let whole = url.absoluteString
        let key = row(of: whole) != nil ? whole : url.withoutFragment
        guard let index = row(of: key), history[index].title != title else { return }
        history[index].title = title
        touched(key)
        save()
    }

    private func record(_ url: URL, title: String, typed: Bool, at time: Date) {
        let key = url.absoluteString
        if let index = row(of: key) {
            history[index].visits += 1
            history[index].typed += typed ? 1 : 0
            history[index].last = max(history[index].last, time)
            if !title.isEmpty { history[index].title = title }
        } else {
            rows?[key] = history.count
            history.append(Page(url: key, title: title, visits: 1, typed: typed ? 1 : 0, last: time))
        }
        touched(key)
        // WebKit adds no visited link for a page on a private data store, so a private window's visits reach its store only here.
        addLink(key)
        save()
    }

    private func row(of url: String) -> Int? {
        if rows == nil { rows = Self.index(history) }
        return rows?[url]
    }

    private static func index(_ pages: [Page]) -> [String: Int] {
        Dictionary(pages.indices.map { (pages[$0].url, $0) }, uniquingKeysWith: { first, _ in first })
    }

    // An import's sites fill reads 20,000 pages a profile, which held the main thread about 145 ms, so the search runs on a copy off it.
    func searchHistory(_ text: String, since: Date? = nil, limit: Int = 0) async -> [HistoryRow] {
        let pages = history
        return await Task.detached {
            let words = text.lowercased().split(whereSeparator: \.isWhitespace)
            let rows = pages.filter { page in
                guard page.last >= (since ?? .distantPast) else { return false }
                guard !words.isEmpty else { return true }
                let haystack = (page.url + " " + page.title).lowercased()
                return words.allSatisfy { haystack.contains($0) }
            }.sorted { $0.last > $1.last }
            return (limit > 0 ? Array(rows.prefix(limit)) : rows).map {
                HistoryRow(url: $0.url, title: $0.title, visits: $0.visits, typed: $0.typed, last: $0.last)
            }
        }.value
    }

    func forget(_ url: String) -> Bool {
        let before = history.count
        deleted(.forget(url))
        history.removeAll { $0.url == url }
        rows = nil
        if let visitedLinks, let link = URL(string: url) { WebKitSPI.removeVisitedLink.send(visitedLinks, link) }
        save()
        return history.count != before
    }

    // MARK: Delete Browsing Data

    private static let cacheTypes: Set<String> = [WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache,
                                                  WKWebsiteDataTypeOfflineWebApplicationCache, WKWebsiteDataTypeFetchCache]

    // The history keeps one row per page with its last visit, so a page visited inside the range goes whole, earlier visits included.
    func deleteData(_ pick: DataDelete, now: Date = Date()) async {
        let start = pick.range.start(from: now) ?? .distantPast
        var pages = 0
        if pick.history {
            pages = history.count
            deleted(.since(start))
            history.removeAll { $0.last >= start }
            rows = nil
            pages -= history.count
            save()
            if let visitedLinks, WebKitSPI.removeAllVisitedLinks.present {
                WebKitSPI.removeAllVisitedLinks.call(visitedLinks)
                seedLinks()
            }
        }
        var types = pick.cache ? Self.cacheTypes : []
        if pick.cookies { types.formUnion(WKWebsiteDataStore.allWebsiteDataTypes().subtracting(Self.cacheTypes)) }
        // WebKit waits with no limit for every open tab to empty its memory cache, so send that part without awaiting it.
        if types.remove(WKWebsiteDataTypeMemoryCache) != nil {
            Task {
                await store.removeData(ofTypes: [WKWebsiteDataTypeMemoryCache], modifiedSince: start)
                Log.line("emptied the memory cache of \(name)")
            }
        }
        if !types.isEmpty { await store.removeData(ofTypes: types, modifiedSince: start) }
        Log.line("deleted browsing data of \(name) for \(pick.range.rawValue): \(pick.history ? "\(pages) history pages" : "no history"), "
            + "cookies and site data \(pick.cookies ? "gone" : "kept"), cache \(pick.cache ? "gone" : "kept")")
        if pick.history {
            for page in zoomPages.allObjects { page.refreshHistoryPage() }
        }
    }

    var visitedPages: [VisitedPage] { history }

    private func save() {
        guard dir != nil else { return }
        saveSoon?.cancel()
        let work = DispatchWorkItem { self.write() }
        saveSoon = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    // A private profile never writes, so it keeps no changes for a write either.
    private func touched(_ url: String) {
        if files != nil { pending.touch(url) }
    }

    private func deleted(_ change: HistoryChange) {
        guard files != nil else { return }
        pending.delete(change) { [self] url in row(of: url).map { history[$0] } }
    }

    private func take() -> [HistoryChange] {
        pending.take { [self] url in row(of: url).map { history[$0] } }
    }

    // Encoding 20,000 pages held the main thread 35 to 69 ms after each visit, so the encode and the write run on one serial queue and land in order.
    private static let writes = DispatchQueue(label: "profile saves", qos: .utility)

    // A test holds each append back for this many seconds, so a quit that doesn't wait for the writes loses its last one every time.
    static let saveGapFlag = "--hush-save-gap="
    static var saveGap: TimeInterval = 0
    // A test holds a quit's compaction this long between its rename and its empty, so a kill can land between the two.
    static let compactGapFlag = "--hush-compact-gap="
    static var compactGap: TimeInterval = 0

    private func write() {
        saveSoon = nil
        guard let files else { return }
        if compactDue { return compact(files) }
        let changes = take()
        guard !changes.isEmpty else { return }
        compacted = false
        let gap = Self.saveGap
        Self.writes.async { [weak self] in
            if gap > 0 { Thread.sleep(forTimeInterval: gap) }
            let start = Date()
            let data = HistoryLog.lines(changes)
            let asks = files.append(data)
            // Only an import's batch nears a megabyte, so only its append logs a time.
            if data.count >= 1 << 20 { Log.line("history of \(files.name) appended \(data.count / 1024) KB in \(Int(Date().timeIntervalSince(start) * 1000)) ms") }
            guard asks else { return }
            DispatchQueue.main.async { self?.compactSoon() }
        }
    }

    private func compactSoon() {
        compactDue = true
        save()
    }

    // The changes still waiting go into the log first, so a kill between the rename and the empty replays a log the new base already holds.
    // Only the writes queue knows the log's size, so a weighed compaction decides there and keeps a log under the quit's floor.
    private func compact(_ files: HistoryFiles, hold: TimeInterval = 0, weighed: Bool = false) {
        let changes = take()
        compactDue = false
        compacted = true
        let saved = Saved(history: history, searches: searches.map { [$0.name, $0.keyword, $0.template] }, zooms: zooms)
        let gap = Self.saveGap
        Self.writes.async {
            if !changes.isEmpty {
                if gap > 0 { Thread.sleep(forTimeInterval: gap) }
                _ = files.append(HistoryLog.lines(changes))
            }
            if weighed, !HistoryLog.quitFolds(log: files.logBytes) {
                return Log.line("history of \(files.name) keeps its \(files.logBytes / 1024) KB log at the quit, under the \(HistoryLog.quitFloor / 1024) KB floor")
            }
            files.compact(pages: saved.history.count, hold: hold) { try JSONEncoder().encode(saved) }
        }
    }

}


// The history's two files, touched only on the writes queue once the profile has loaded, so the sizes need no lock.
private final class HistoryFiles: @unchecked Sendable {
    let base: URL
    let log: URL
    let name: String
    var baseBytes = 0
    var logBytes = 0
    private var asked = false

    init(dir: URL, name: String) {
        base = dir.appending(path: "profile.json")
        log = dir.appending(path: "history.jsonl")
        self.name = name
    }

    // Answers true once the log passes what a compaction is worth, and only once until that compaction runs.
    func append(_ data: Data) -> Bool {
        do {
            if !FileManager.default.fileExists(atPath: log.path) { try Data().write(to: log) }
            let handle = try FileHandle(forWritingTo: log)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: data)
            logBytes += data.count
        } catch {
            Log.line("FAIL history log write failed for \(name): \(error.localizedDescription)")
            return false
        }
        guard !asked, HistoryLog.compacts(log: logBytes, base: baseBytes) else { return false }
        asked = true
        return true
    }

    // A base that didn't land keeps the log, so the next launch still reads every change.
    func compact(pages: Int, hold: TimeInterval, encode: () throws -> Data) {
        let start = Date()
        do {
            let data = try encode()
            try data.write(to: base, options: .atomic)
            baseBytes = data.count
        } catch {
            return Log.line("FAIL history base write failed for \(name): \(error.localizedDescription)")
        }
        let ms = Int(Date().timeIntervalSince(start) * 1000)
        if hold > 0 {
            Log.line("history of \(name) holds its compaction \(hold) s between the rename and the empty")
            Thread.sleep(forTimeInterval: hold)
        }
        do { try FileManager.default.removeItem(at: log) } catch CocoaError.fileNoSuchFile {} catch {
            Log.line("FAIL history log removal failed for \(name): \(error.localizedDescription)")
        }
        Log.line("history of \(name) compacted: \(pages) pages and a \(logBytes / 1024) KB log into a \(baseBytes / 1024) KB base in \(ms) ms")
        logBytes = 0
        asked = false
    }

    func moveAside() {
        for (file, aside) in [(base, "profile.broken.json"), (log, "history.broken.jsonl")] {
            let target = file.deletingLastPathComponent().appending(path: aside)
            try? FileManager.default.removeItem(at: target)
            try? FileManager.default.moveItem(at: file, to: target)
        }
        baseBytes = 0
        logBytes = 0
    }

    func cut(to keep: Int) {
        guard let handle = try? FileHandle(forWritingTo: log) else { return }
        defer { try? handle.close() }
        try? handle.truncate(atOffset: UInt64(keep))
        logBytes = keep
    }

    // A last record that landed without its newline is whole, so it stays and the next append starts on a line of its own.
    func endLine(at end: Int) {
        guard let handle = try? FileHandle(forWritingTo: log) else { return }
        defer { try? handle.close() }
        try? handle.seek(toOffset: UInt64(end))
        try? handle.write(contentsOf: Data("\n".utf8))
        logBytes = end + 1
    }
}
