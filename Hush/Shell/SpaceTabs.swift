import AppKit
import HushCore

// One Space in the main window: its browser on the Space's profile and its tab list. A tab gets a page only once
// the user opens it, so restored tabs cost no memory.
@MainActor
final class SpaceTabs {
    let space: Space
    let browser: HushBrowser
    private let sleep: TabSleep
    // A private window's shared entries take their icons from the Space's regular profile, which it only reads.
    private let shelfIcons: HushProfile
    private(set) var list: TabList {
        didSet {
            restartClocks(from: oldValue)
            if !receiving, !oldValue.sameShelf(as: list) { shelfEdited = true }
        }
    }
    private var receiving = false
    private var shelfEdited = false
    private(set) var pages: [String: HushPage] = [:]
    private(set) var icons: [String: NSImage] = [:]
    // The page each row's icon came from, so a page that commits to another site with no icon yet drops it.
    private var iconPages: [String: URL] = [:]
    private(set) var recent = RecentTabs()
    private var sounds: [String: TabAudio] = [:]
    // A tab closed before it had a page has no session, so Cmd+Shift+T loads its URL fresh.
    private var closed: [(tab: Tab, place: TabPlace, session: Int?)] = []
    // A link's tab points at the tab whose page opened it, for this session only.
    private var openers: [String: String] = [:]
    // systemUptime stops while the Mac sleeps, so only time Hush runs with the Mac awake moves a tab toward the archive.
    private var seen: [String: TimeInterval] = [:]
    static let archiveLimit = 50
    static let closedLimit = 20
    // Quitting closes every page, and that must not change the list that was just saved.
    var quitting = false
    // A favicon arriving is a redraw that never reaches tabs.json. A page's own title or address change saves, but it may redraw on the next turn.
    enum Change { case redraw, save, pageSave }
    var onChange: ((Change) -> Void)?
    var onPageChange: ((HushPage) -> Void)?
    var onBackedOut: ((HushPage, _ from: String) -> Void)?
    var onWantsFront: ((HushPage) -> Void)?
    private var backedOut: Set<String> = []
    // A tab born in a folder pins the typed address, so it takes its pinned URL again when its first load ends past any redirect.
    private var homing: Set<String> = []
    var peekGate: ((_ id: String) -> Bool)?
    weak var permissions: PagePermissionPresenter? { didSet { for page in pages.values { page.permissions = permissions } } }
    weak var fullScreen: PageFullScreenPresenter? { didSet { for page in pages.values { page.fullScreen = fullScreen } } }
    weak var back: PageBackPresenter?
    weak var stage: PageStage? {
        didSet {
            for page in pages.values {
                page.webDialogs = stage
            }
        }
    }
    weak var pip: PagePiPPresenter?

    init(space: Space, browser: HushBrowser, saved: TabList?, sleep: TabSleep, showsFirst: Bool, shelfIcons: HushProfile) {
        self.space = space
        self.browser = browser
        self.sleep = sleep
        self.shelfIcons = shelfIcons
        var restored = saved ?? TabList()
        let broken = restored.order.filter { URL(string: $0.url) == nil }
        for tab in broken {
            Log.line("skipped a saved \(space.name) tab with a bad URL: \(tab.url)")
            restored.remove(tab.id)
        }
        for tab in restored.order where DebugURL.matches(tab.url) {
            Log.line("skipped a saved \(space.name) tab on a debug address: \(tab.url)")
            restored.remove(tab.id)
        }
        if let active = restored.active, restored.tab(active) == nil { restored.active = nil }
        if restored.active == nil { restored.active = restored.open.last?.id ?? (showsFirst ? restored.pinned.first?.id : nil) }
        list = restored
        let now = ProcessInfo.processInfo.systemUptime
        for tab in list.open { seen[tab.id] = now - (list.idle[tab.id] ?? 0) }
        for tab in list.order + list.archived { fetchIcon(tab.id) }
    }

    func takeShelfEdit() -> Bool {
        defer { shelfEdited = false }
        return shelfEdited
    }

    // Another window changed the Space's shared list. The pages of entries that left close with no Recently Closed row.
    func takeShared(_ shared: TabList) -> (next: String?, wasActive: Bool) {
        var taken = list
        let change = taken.takeShelf(from: shared)
        let wasActive = list.active.map(change.left.contains) == true
        let next = wasActive ? list.active.flatMap { successor(of: $0, skipping: Set(change.left)) } : list.active
        receiving = true
        defer { receiving = false }
        list = taken
        for id in change.left { forget(id) }
        for id in change.arrived { fetchIcon(id) }
        if wasActive { list.active = next }
        onChange?(.save)
        return (next, wasActive)
    }

    func id(of page: HushPage) -> String? { pages.first { $0.value === page }?.key }

    // Arc keeps a pinned app in place, so its link to another site opens in a Peek.
    func peeks(_ page: HushPage, to url: URL, anySite: Bool) -> Bool {
        guard let id = id(of: page), anySite || list.isPinned(id), peekGate?(id) == true else { return false }
        return anySite || Site.differs(page.url, url)
    }

    func select(_ id: String?) {
        if let id { recent.visit(id) }
        guard list.active != id else { return }
        list.active = id
        onChange?(.save)
    }

    // A split's pages in order, each made the way page(for:) makes one.
    func panes(for id: String) -> [HushPage] {
        (list.split(of: id) ?? [id]).compactMap { page(for: $0) }
    }

    func makeSplit(_ ids: [String]) -> Bool {
        guard list.makeSplit(ids) else { return false }
        onChange?(.save)
        return true
    }

    func join(_ id: String, to anchor: String) -> Bool {
        guard list.join(id, to: anchor) else { return false }
        onChange?(.save)
        return true
    }

    func join(_ id: String, beside target: String, after: Bool) -> Bool {
        guard list.join(id, beside: target, after: after) else { return false }
        onChange?(.save)
        return true
    }

    func separate(_ id: String) {
        guard list.split(of: id) != nil else { return }
        list.separate(id)
        onChange?(.save)
    }

    func dissolve(_ id: String) {
        guard list.split(of: id) != nil else { return }
        list.dissolve(id)
        onChange?(.save)
    }

    func page(for id: String) -> HushPage? {
        if let page = pages[id] { return page }
        guard let tab = list.tab(id), let url = URL(string: tab.url) else { return nil }
        let page = track(browser.makePage(), as: id)
        page.load(url)
        return page
    }

    // The Space's pages in the browser's order, saved at a quit so the next launch can hand each restored page to its tab.
    var sessionPages: [SessionPage] {
        let ids = Dictionary(pages.map { (ObjectIdentifier($0.value), $0.key) }, uniquingKeysWith: { first, _ in first })
        return browser.pages.map { SessionPage(tab: ids[ObjectIdentifier($0)], url: $0.url?.absoluteString ?? "") }
    }

    // A restored page has the history, scroll and text it had at the quit, and the engine starts loading every one at once.
    // A page no tab matches closes, and every page outside the shown tab's panes sleeps, so a launch doesn't keep a renderer per tab.
    func adoptRestored(_ restored: [HushPage], session: [SessionPage]) {
        guard !restored.isEmpty else { return }
        let tabs = Dictionary(list.order.map { ($0.id, $0.url) }, uniquingKeysWith: { first, _ in first })
        let match = SessionMatch.tabs(saved: session, restored: restored.map { $0.url?.absoluteString ?? "" }, tabs: tabs)
        let shown = list.active.map { list.split(of: $0) ?? [$0] } ?? []
        var sleeping: [HushPage] = []
        for (page, id) in zip(restored, match) {
            guard let id else {
                page.close()
                continue
            }
            track(page, as: id)
            if !shown.contains(id) { sleeping.append(page) }
        }
        Log.line("\(space.id) took back \(match.compactMap { $0 }.count) of \(restored.count) restored pages, \(sleeping.count) to sleep")
        sleeping.forEach { sleep.sleepRestored($0) }
    }

    // A folder that is gone leaves the tab a plain open tab.
    @discardableResult
    func openTab(_ url: URL, inFolder folder: String? = nil) -> String {
        let tab = Tab(url: url.absoluteString)
        list.open(tab)
        if let folder, list.moveToFolder(tab.id, folder) {
            list.setCollapsed(folder, false)
            homing.insert(tab.id)
        }
        track(browser.makePage(), as: tab.id).load(url)
        onChange?(.save)
        return tab.id
    }

    @discardableResult
    func adopt(_ page: HushPage, openedBy opener: HushPage? = nil) -> String {
        let tab = Tab(url: page.url?.absoluteString ?? "about:blank", title: page.title ?? "")
        list.open(tab)
        track(page, as: tab.id)
        if let opener, let from = id(of: opener) { openers[tab.id] = from }
        onChange?(.save)
        return tab.id
    }

    // A tab with no page yet gets one when it shows, the way a restored tab does.
    func duplicate(_ id: String) -> String? {
        guard let source = list.tab(id) else { return nil }
        let tab = Tab(url: source.url, title: source.title)
        list.insert(tab, below: id)
        icons[tab.id] = icons[id]
        iconPages[tab.id] = iconPages[id]
        if let page = pages[id] {
            let copy = track(browser.duplicate(page), as: tab.id)
            // A sleeping or crashed page's clone has no renderer either, so it loads nothing until a reload.
            if page.asleep || page.crash != nil { copy.reload() }
        }
        onChange?(.save)
        return tab.id
    }

    func rename(_ id: String, to name: String) {
        if list.rename(id, to: name) { onChange?(.save) }
    }

    func importTabs(_ items: [PinnedItem], favorites: [Tab]) -> [Tab] {
        let before = Set(list.pinned.map(\.id))
        list.adopt(items, favorites: favorites)
        let added = list.pinned.filter { !before.contains($0.id) }
        guard !added.isEmpty else { return [] }
        for tab in added { fetchIcon(tab.id) }
        onChange?(.save)
        return added
    }

    func refetchIcons(_ ids: [String]) {
        for id in ids { refetchIcon(id) }
    }

    // A Space on the same profile takes the page on, so it leaves here without closing and release finds no page to close.
    func handOver(_ ids: [String]) -> [String: HushPage] {
        var handed: [String: HushPage] = [:]
        for id in ids {
            guard let page = pages.removeValue(forKey: id) else { continue }
            sleep.forget(page)
            handed[id] = page
        }
        return handed
    }

    func receive(_ page: HushPage, as id: String, from other: HushBrowser) {
        browser.take(page, from: other)
        track(page, as: id)
    }

    // A tab that moved to another Space lives on there, so Cmd+Shift+T here must not bring back a second copy.
    func release(_ id: String) -> String? { release([id]) }

    func release(_ ids: [String]) -> String? {
        let next = shown(without: Set(ids))
        var released = false
        for id in ids where list.remove(id) != nil {
            forget(id)
            released = true
        }
        guard released else { return list.active }
        list.active = next
        onChange?(.save)
        return next
    }

    // The folder's pages go with it, and the return is the tab to show next.
    func releaseFolder(_ id: String) -> String? {
        guard let folder = list.folder(id) else { return list.active }
        let next = shown(without: Set(folder.tabs.map(\.id)))
        list.takeFolder(id)
        for tab in folder.tabs { forget(tab.id) }
        list.active = next
        onChange?(.save)
        return next
    }

    private func shown(without gone: Set<String>) -> String? {
        list.active.map(gone.contains) == true ? list.active.flatMap { successor(of: $0, skipping: gone) } : list.active
    }

    // Open tabs newest first: the ones shown this launch, then the rest by how long they sat unseen.
    // A pinned tab with no page isn't open, so a close never loads one.
    private var lately: [String] {
        let idle = idle
        let open = list.open.map(\.id).sorted { (idle[$0] ?? .infinity) < (idle[$1] ?? .infinity) }
        return recent.order(of: open + list.pinned.map(\.id).filter { pages[$0] != nil }, limit: .max)
    }

    private func successor(of id: String, skipping gone: Set<String> = []) -> String? {
        list.next(after: id, skipping: gone, lately: lately)
    }

    private func forget(_ id: String) {
        dropPage(id)
        openers[id] = nil
        icons[id] = nil
        iconPages[id] = nil
        sounds[id] = nil
    }

    // The tab Back at the start of this one's history returns to. A pinned tab stays put.
    func opener(of id: String) -> String? {
        guard let from = openers[id], !list.isPinned(id), list.tab(from) != nil else { return nil }
        return from
    }

    // Closing a pinned tab drops its page and sends it back to its pinned URL, the way Arc keeps pinned tabs. The return is the tab to show next.
    // A pinned tab stays in the list, so it leaves its split first or the split would show it again at once.
    func close(_ id: String, showing chosen: String? = nil) -> String? {
        let next = chosen ?? (list.active == id ? successor(of: id) : list.active)
        list.separate(id)
        // A page that backed out sits on the engine's new tab page, so a reopen loads the tab's address in a fresh page.
        let fresh = backedOut.remove(id) != nil
        if !list.isPinned(id), let removed = list.remove(id) {
            remember(removed.tab, at: .open(removed.index), session: fresh ? nil : pages[id]?.sessionID)
        }
        dropPage(id)
        if list.goHome(id) { refetchIcon(id) }
        list.active = next
        onChange?(.save)
        return next
    }

    // Bottom up so Cmd+Shift+T brings the top tab back first. A pinned tab with a page takes over, so none wakes for it.
    func clearOpen() -> (next: String?, wasActive: Bool, cleared: [String]) {
        let wasActive = list.active.map { id in list.open.contains { $0.id == id } } ?? false
        let cleared = list.open.map(\.id)
        let next = wasActive ? list.active.flatMap { successor(of: $0, skipping: Set(cleared)) } : list.active
        for tab in list.open.reversed() {
            guard let removed = list.remove(tab.id) else { continue }
            remember(removed.tab, at: .open(removed.index), session: pages[tab.id]?.sessionID)
            dropPage(tab.id)
        }
        list.active = next
        onChange?(.save)
        return (next, wasActive, cleared)
    }

    // Bottom up so Cmd+Shift+T and Undo bring each back at its old place.
    func close(_ ids: [String]) -> (next: String?, wasActive: Bool, closed: [String]) {
        let closing = list.order.map(\.id).filter(Set(ids).contains)
        let wasActive = list.active.map(closing.contains) ?? false
        let next = wasActive ? list.active.flatMap { successor(of: $0, skipping: Set(closing)) } : list.active
        var closed: [String] = []
        for id in closing.reversed() {
            list.separate(id)
            if !list.isPinned(id), let removed = list.remove(id) {
                remember(removed.tab, at: .open(removed.index), session: pages[id]?.sessionID)
                closed.insert(id, at: 0)
            }
            dropPage(id)
            if list.goHome(id) { refetchIcon(id) }
        }
        list.active = next
        onChange?(.save)
        return (next, wasActive, closed)
    }

    // A hidden tab drops its page the way a close does, so a sleeping page never has to wake just to go home.
    func goHome(_ id: String) {
        guard let home = list.tab(id)?.home, let url = URL(string: home) else { return }
        if list.active == id, let page = pages[id] {
            page.load(url)
            return
        }
        dropPage(id)
        if list.goHome(id) { refetchIcon(id) }
        onChange?(.save)
    }

    func setHome(_ id: String) {
        if list.setHome(id) { onChange?(.save) }
    }

    // A page that closed itself (window.close, a crash). Nil means it wasn't shown, so nothing else changes.
    func pageClosed(_ page: HushPage) -> (next: String?, wasActive: Bool)? {
        guard !quitting, let id = id(of: page) else { return nil }
        sleep.forget(page)
        stage?.forget(page)
        pages[id] = nil
        let wasActive = list.active == id
        let next = wasActive ? successor(of: id) : list.active
        list.separate(id)
        if !list.isPinned(id), let removed = list.remove(id) { remember(removed.tab, at: .open(removed.index), session: page.sessionID) }
        list.active = next
        onChange?(.save)
        return (next, wasActive)
    }

    func recentlyClosed(_ limit: Int) -> [Tab] { closed.suffix(limit).reversed().map(\.tab) }

    func canReopen(_ id: String) -> Bool { closed.contains { $0.tab.id == id } || list.archived.contains { $0.id == id } }

    func archived(_ limit: Int) -> [Tab] { Array(list.archived.prefix(limit)) }

    // The user removed the page from the command bar, so Cmd+Shift+T and the archive skip it too.
    func forget(url: String) -> Int {
        let gone = closed.filter { $0.tab.url == url }.map(\.tab.id) + list.forgetArchived(url: url)
        closed.removeAll { $0.tab.url == url }
        for id in gone {
            icons[id] = nil
            iconPages[id] = nil
            openers[id] = nil
        }
        if !gone.isEmpty { onChange?(.save) }
        return gone.count
    }

    var saved: TabList {
        var saving = list
        saving.idle = idle
        return saving
    }

    private var idle: [String: TimeInterval] {
        let now = ProcessInfo.processInfo.systemUptime
        return seen.mapValues { now - $0 }
    }

    // Every change to the list runs through here, so a tab's clock starts when it joins the open list or stops showing.
    private func restartClocks(from old: TabList) {
        let now = ProcessInfo.processInfo.systemUptime
        for id in old.active.map({ old.split(of: $0) ?? [$0] }) ?? [] { seen[id] = now }
        seen = Dictionary(list.open.map { ($0.id, seen[$0.id] ?? now) }, uniquingKeysWith: { first, _ in first })
    }

    func nextArchive(after: TimeInterval) -> TimeInterval? {
        quitting ? nil : list.nextArchive(idle: idle, after: after)
    }

    func archiveDue(after: TimeInterval) {
        guard !quitting else { return }
        var moved = false
        for id in list.archiveDue(idle: idle, after: after) {
            // Archiving closes the page, so a tab that plays sound, holds a dialog, is lent or floats in PiP gets another interval.
            if let page = pages[id], page.isAudible || page.holdsDialog || page.lent || page.pip != nil {
                seen[id] = ProcessInfo.processInfo.systemUptime
            } else if list.archive(id, limit: Self.archiveLimit) {
                dropPage(id)
                moved = true
            }
        }
        if moved { onChange?(.save) }
    }

    func unarchive(_ id: String) -> Bool {
        guard list.unarchive(id) != nil else { return false }
        fetchIcon(id)
        onChange?(.save)
        return true
    }

    // A closed tab joins the list only once its page is back, so showing it can't make a second page.
    // Nil brings back the last closed tab, the way Cmd+Shift+T does.
    func reopen(_ id: String? = nil) async -> String? {
        if let id, unarchive(id) { return id }
        guard let at = id == nil ? closed.indices.last : closed.lastIndex(where: { $0.tab.id == id }) else { return nil }
        let last = closed.remove(at: at)
        var restored: HushPage?
        if let session = last.session { restored = await browser.restore(session) }
        guard !quitting else { return nil }
        list.restore(last.tab, to: last.place)
        if let restored { track(restored, as: last.tab.id) }
        fetchIcon(last.tab.id)
        onChange?(.save)
        return last.tab.id
    }

    @discardableResult
    func move(_ id: String, to place: TabPlace) -> Bool {
        let moved = list.move(id, to: place)
        if moved { onChange?(.save) }
        return moved
    }

    // Claude's sidebar edits change the list the way a drag does, and a tab it adds gets its page only when it shows.
    func edit(_ body: (inout TabList) -> Void) {
        let before = Set(list.order.map(\.id))
        body(&list)
        for tab in list.order where !before.contains(tab.id) { fetchIcon(tab.id) }
        onChange?(.save)
    }

    // A remove takes pinned tabs and favorites too, and each joins Recently Closed with its place, so Cmd+Shift+T puts it back there.
    // A folder goes and its tabs take its place, as Separate Tabs does.
    func remove(_ ids: [String], folders: [String]) -> (next: String?, wasActive: Bool) {
        let outcome = drop(list.order.map(\.id).filter(Set(ids).contains))
        for folder in folders { list.separateFolder(folder) }
        list.active = outcome.next
        onChange?(.save)
        return outcome
    }

    // Bottom up, so Cmd+Shift+T brings the top one back first.
    private func drop(_ removing: [String]) -> (next: String?, wasActive: Bool) {
        let wasActive = list.active.map(removing.contains) ?? false
        let next = wasActive ? list.active.flatMap { successor(of: $0, skipping: Set(removing)) } : list.active
        for id in removing.reversed() {
            guard let place = list.place(of: id), let removed = list.remove(id) else { continue }
            remember(removed.tab, at: place, session: pages[id]?.sessionID)
            dropPage(id)
        }
        return (next, wasActive)
    }

    func newFolder(in parent: String?, at index: Int) -> String {
        // A closed folder would hide the new one, and its name field with it.
        if let parent { list.setCollapsed(parent, false) }
        let id = list.addFolder(name: "New Folder", in: parent, at: index)
        onChange?(.save)
        return id
    }

    func folderFromTabs(_ ids: [String]) -> String? {
        guard let id = list.folderFromTabs(ids, name: "New Folder") else { return nil }
        onChange?(.save)
        return id
    }

    func renameFolder(_ id: String, to name: String) {
        if list.renameFolder(id, to: name) { onChange?(.save) }
    }

    func setFolderColor(_ id: String, _ hex: String?) {
        if list.setFolderColor(id, hex) { onChange?(.save) }
    }

    func setFolderIcon(_ id: String, _ text: String?) {
        if list.setFolderIcon(id, text) { onChange?(.save) }
    }

    func toggleFolder(_ id: String) {
        guard let folder = list.folder(id) else { return }
        if list.setCollapsed(id, !folder.collapsed) { onChange?(.save) }
    }

    func separateFolder(_ id: String) -> FolderPlace? {
        guard let was = list.separateFolder(id) else { return nil }
        onChange?(.save)
        return was
    }

    func gather(_ was: FolderPlace) {
        if list.gather(was) { onChange?(.save) }
    }

    // The folder goes with everything inside, and each tab joins Recently Closed with its place as a removed pinned tab does.
    func deleteFolder(_ id: String) -> (was: FolderPlace, next: String?, wasActive: Bool)? {
        guard let was = list.folderPlace(of: id) else { return nil }
        let outcome = drop(was.folder.tabs.map(\.id))
        list.takeFolder(id)
        list.active = outcome.next
        onChange?(.save)
        return (was, outcome.next, outcome.wasActive)
    }

    // The tabs that come back leave Recently Closed, so Cmd+Shift+T can't make a second copy of one.
    func undelete(_ was: FolderPlace) -> [String] {
        guard let back = list.restoreFolder(was) else { return [] }
        closed.removeAll { back.contains($0.tab.id) }
        for id in back { fetchIcon(id) }
        onChange?(.save)
        return back
    }

    func moveToFolder(_ id: String, _ folder: String) {
        if list.moveToFolder(id, folder) { onChange?(.save) }
    }

    func togglePin(_ id: String) {
        list.togglePin(id)
        onChange?(.save)
    }

    // Claude's read gave this tab its first page, so the tab goes back to the address and title it had with none.
    func unload(_ id: String, url: String, title: String) {
        guard list.active != id, pages[id] != nil else { return }
        dropPage(id)
        list.update(id, url: url, title: title)
        onChange?(.save)
    }

    private func dropPage(_ id: String) {
        homing.remove(id)
        guard let page = pages.removeValue(forKey: id) else { return }
        sleep.forget(page)
        stage?.forget(page)
        browser.closePage(page)
    }

    private func refetchIcon(_ id: String) {
        icons[id] = nil
        iconPages[id] = nil
        fetchIcon(id)
    }

    private func remember(_ tab: Tab, at place: TabPlace, session: Int?) {
        closed.append((tab, place, session))
        if closed.count > Self.closedLimit { openers[closed.removeFirst().tab.id] = nil }
    }

    // The engine already moved the page off the address that failed, so the tab takes that address back and keeps it until it closes.
    func backOut(_ id: String, from url: String) {
        list.update(id, url: url, title: "")
        backedOut.insert(id)
    }

    @discardableResult
    private func track(_ page: HushPage, as id: String) -> HushPage {
        pages[id] = page
        // Every new page starts out hidden, and the shell marks it shown if it goes on screen.
        sleep.hidden(page)
        page.onChange = { [weak self] changed in self?.pageChanged(changed) }
        page.onStatus = { [weak self] changed in self?.stage?.showStatus(of: changed) }
        page.onBackedOut = { [weak self] page, url in self?.onBackedOut?(page, url) }
        page.onWantsFront = { [weak self] page in self?.onWantsFront?(page) }
        page.peeksLink = { [weak self, weak page] url, anySite in
            guard let self, let page else { return false }
            return self.peeks(page, to: url, anySite: anySite)
        }
        page.permissions = permissions
        page.fullScreen = fullScreen
        page.back = back
        page.webDialogs = stage
        page.pipPresenter = pip
        return page
    }

    private func pageChanged(_ page: HushPage) {
        if !quitting, let id = id(of: page), !backedOut.contains(id), let tab = list.tab(id) {
            let url = page.url?.absoluteString ?? tab.url
            let title = page.title ?? ""
            if url != tab.url || title != tab.title {
                list.update(id, url: url, title: title)
                onChange?(.pageSave)
            }
            if homing.contains(id), page.url != nil, !page.isLoading {
                homing.remove(id)
                if list.setHome(id) { onChange?(.pageSave) }
            }
            if let icon = page.favicon {
                if icon !== icons[id] {
                    icons[id] = icon
                    iconPages[id] = page.url
                    onChange?(.redraw)
                }
            } else if icons[id] != nil, let now = page.url, !Site.same(iconPages[id], now) || page.iconPicked {
                icons[id] = nil
                iconPages[id] = nil
                onChange?(.redraw)
            }
            if page.audio != sounds[id] {
                sounds[id] = page.audio
                onChange?(.redraw)
            }
        }
        onPageChange?(page)
    }

    private func address(of id: String) -> URL? {
        (list.tab(id) ?? list.archived.first(where: { $0.id == id })).flatMap { URL(string: $0.url) }
    }

    // A tab can leave the site, or its page's pick can end with no icon, while the lookup runs, so the icon lands only before either.
    private func fetchIcon(_ id: String) {
        guard let url = address(of: id) else { return }
        let source = list.isPinned(id) ? shelfIcons : browser.profile
        Task { [weak self] in
            guard let icon = await source.icon(for: url) else { return }
            await IconLookups.wait(url)
            guard let self else { return }
            guard icons[id] == nil, pages[id]?.iconPicked != true, let now = address(of: id), now == url || Site.same(url, now) else {
                return IconLookups.settled(url, landed: false)
            }
            icons[id] = icon
            iconPages[id] = url
            IconLookups.settled(url, landed: true)
            onChange?(.redraw)
        }
    }
}

// A test holds the answers of the profile's icon lookups, since no fixture can hold a database read.
@MainActor
enum IconLookups {
    static var held = false { didSet { if !held { for waiter in waiters { waiter.wake.resume() }; waiters = [] } } }
    private static var waiters: [(url: String, wake: CheckedContinuation<Void, Never>)] = []
    private static var landed: [String: Int] = [:]
    private static var dropped: [String: Int] = [:]

    // Other tabs look icons up while a check waits on one, so a check counts only its own address's lookups.
    static func counts(for url: String?) -> (waiting: Int, landed: Int, dropped: Int) {
        let mine = { (key: String) in url == nil || key == url }
        return (waiters.filter { mine($0.url) }.count, landed.filter { mine($0.key) }.values.reduce(0, +),
                dropped.filter { mine($0.key) }.values.reduce(0, +))
    }

    static func wait(_ url: URL) async {
        guard held else { return }
        await withCheckedContinuation { waiters.append((url.absoluteString, $0)) }
    }

    static func settled(_ url: URL, landed: Bool) {
        if landed { self.landed[url.absoluteString, default: 0] += 1 } else { dropped[url.absoluteString, default: 0] += 1 }
    }
}
