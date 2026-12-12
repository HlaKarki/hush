import AppKit
import HushCore

extension AppController {
    struct LinkPeek {
        let page: HushPage
        let tab: String
        unowned let tabs: SpaceTabs
    }

    // The engine can't tell a script's move or window.open from a click, so a Peek needs the user's click or Return just before.
    func peekGate(_ tabs: SpaceTabs, _ id: String) -> Bool {
        guard tabs === front?.tabs, front?.id == id, linkPeek == nil, let shown = tabs.pages[id],
              agents.lends.lend(for: shown) == nil else { return false }
        return ProcessInfo.processInfo.systemUptime - ((window as? HushWindow)?.lastInput ?? 0) < 1
    }

    // The page arrives after the decision, so a tab switch in between leaves the Peek nothing to sit over.
    func openPeek(_ opened: HushPage, from opener: HushPage?, in tabs: SpaceTabs) {
        guard tabs === front?.tabs, let opener, opener === page, let tab = tabs.id(of: opener), linkPeek == nil, let view = peekLater?.view else {
            Log.line("a peek's tab no longer shows, so its page closes")
            return tabs.browser.closePage(opened)
        }
        linkPeek = LinkPeek(page: opened, tab: tab, tabs: tabs)
        opened.onChange = { [weak self] changed in self?.peekChanged(changed) }
        view.show(opened.hostView)
        view.update(title: opened.title ?? "", url: opened.url)
        opened.markVisible()
        opened.dialogs = cardDialog
        opened.permissions = permissionPrompt
        permissionPrompt?.show(for: opened)
        _ = window?.focusPage(in: opened.hostView)
        Log.line("peek opened from \(tab)")
    }

    func peekChanged(_ changed: HushPage) {
        guard changed === linkPeek?.page else { return }
        linkPeekView?.update(title: changed.title ?? "", url: changed.url)
    }

    func closePeek(_ reason: String, dropPage: Bool = true, refocus: Bool = true, fade: Bool = false) {
        guard let peek = linkPeek else { return }
        linkPeek = nil
        peek.page.dialogs = nil
        permissionPrompt?.show(for: page)
        // LinkPeek's tabs is unowned and the fade outlives this call, so the drop holds the browser itself.
        // A page can close itself while it fades, so the drop skips one its browser already let go.
        let browser = peek.tabs.browser, closed = peek.page
        let drop = { if dropPage, browser.pages.contains(where: { $0 === closed }) { browser.closePage(closed) } }
        if fade { linkPeekView?.leave(done: drop) } else { linkPeekView?.hide(); drop() }
        Log.line("peek closed (\(reason))")
        if refocus { focusPage() }
    }

    @objc func expandPeek(_ sender: Any?) {
        if let little { return moveLittle(little) }
        movePeek(grow: false)
    }

    // Only the button's click grows the page out of the Peek card, since Cmd+O is a key.
    func movePeek(grow: Bool) {
        guard let peek = linkPeek else { return }
        let from = grow ? shell.flatMap { linkPeekView?.pageFrame(in: $0) } : nil
        linkPeek = nil
        linkPeekView?.hide()
        // Like a favorite's link, its Peek grows into a tab of the Space the user is in when the two share a profile.
        let home = peek.tabs === guest?.tabs ? keeper(of: peek.page, from: peek.tabs) : peek.tabs
        let id = home.adopt(peek.page, openedBy: peek.tabs.pages[peek.tab])
        Log.line("peek moved into tab \(id)")
        // Another profile's page can't join this Space, so it becomes a tab of the favorite's own Space.
        if home === guest?.tabs {
            home.select(id)
            Task { await activate(home.space) }
            return
        }
        guard home === current else { return }
        showTab(id)
        if let from, let card = shell?.card { Motion.morph(card, from: from, name: "peekExpand", duration: 0.25) }
    }

    @objc func recentTab(_ sender: Any?) { switchRecent(back: false) }
    @objc func recentTabBack(_ sender: Any?) { switchRecent(back: true) }

    // Arc's Tab Switcher: the switch stays open while Ctrl is down, and Ctrl coming up shows the highlighted tab.
    func switchRecent(back: Bool) {
        if switcher != nil {
            switcher?.step(back: back)
            switcherView?.select(switcher?.selected ?? 0)
            return
        }
        guard let current else { return }
        // Claude's page shows over any Space, so a task's page lists by recency alone, once the user has been on it.
        let pages = agents.live.values.filter { !$0.window.pages.isEmpty }.map { Self.recentKey(task: $0.record.name) }
        let others = spaceTabs.values.filter { $0 !== current }.flatMap { $0.list.order.map(\.id) } + pages
        let ids = recentTabs.order(of: current.list.order.map(\.id), seenOnly: others, limit: 5)
        guard let made = TabSwitcher(ids, back: back, onCurrent: front != nil || claudeTask != nil) else { return }
        switcher = made
        switches += 1
        let number = switches
        // A picture of the shown page is real work for the GPU process, so a quick press never asks, and a held one asks 0.05 s before the strip shows.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self, self.main.switches == number, self.main.switcher != nil else { return }
            for id in made.ids {
                guard let page = self.switchPage(id) else { continue }
                self.main.switchAsked.append(page)
                page.askThumbnail { [weak self] image in
                    guard let self, self.main.switches == number else { return }
                    self.main.switcherView?.setPicture(image, for: id)
                }
            }
        }
        // A quick press and release switches before the strip would show, so the strip never flashes.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            guard let self, self.main.switches == number, let switcher = self.main.switcher, let current = self.main.current,
                  let root = self.main.shell else { return }
            let tiles = switcher.ids.map { id in
                if let task = Self.recentTask(id) { return self.claudeTile(id, task: task) }
                let owner = self.tabs(holding: id)
                let title = owner?.list.tab(id)?.rowTitle ?? ""
                return TabSwitcherView.Tile(id: id, title: title, host: CommandRows.host(of: owner?.list.tab(id)?.url ?? "", title: ""),
                                            icon: owner?.icons[id], pill: owner.flatMap { self.pill(for: id, in: $0, shown: current) })
            }
            root.layoutSubtreeIfNeeded()
            let card = root.card.convert(root.card.bounds, to: root)
            let layout = SwitcherLayout.fit(count: tiles.count, cardX: card.minX, cardWidth: card.width, window: root.bounds.width)
            self.main.switcherView?.show(tiles, selected: switcher.selected, layout: layout)
        }
    }

    // A Space switch or a close mid-switch can take the highlighted tab away, so that release shows nothing.
    func endSwitch(commit: Bool, choice: String? = nil) {
        guard let ended = switcher else { return }
        switcher = nil
        switcherView?.hide()
        switchAsked.forEach { $0.dropThumbnail() }
        switchAsked = []
        let id = choice ?? ended.choice
        guard commit else { return }
        // The switch is about pages, so Claude's page comes back with the chat panel left as the user has it.
        if let task = Self.recentTask(id) { return showClaudePage(task: task, panel: false) }
        guard let owner = tabs(holding: id) else { return }
        guard owner !== current, !owner.list.isFavorite(id) else { return pick(id) }
        // The Space would show its own last tab first, so the pick becomes its active tab before the switch.
        owner.select(id)
        Task { await activate(owner.space) }
    }

    func tabs(holding id: String) -> SpaceTabs? {
        spaceTabs.values.first { $0.list.tab(id) != nil }
    }

    func profile(holding id: String) -> HushProfile? {
        tabs(holding: id)?.browser.profile
    }

    // The sleep timer runs an hour or more, so a scenario puts a hidden tab to sleep itself.
    func debugSleep(_ id: String) async -> Bool {
        guard let page = tabs(holding: id)?.pages[id] else { return false }
        return await withCheckedContinuation { continuation in page.discard { continuation.resume(returning: $0) } }
    }

    func debugPressure(_ level: SleepPolicy.Pressure) { tabSleep.pressure(level) }

    func debugHiddenFor(_ id: String, seconds: TimeInterval) -> Bool {
        guard let page = tabs(holding: id)?.pages[id] else { return false }
        tabSleep.debugAge(page, by: seconds)
        return true
    }

    // Only the page's own worlds can show that a lent tab went back to the user with nothing of the agent left on it.
    func debugAgentLeft(_ id: String) async throws -> JSON {
        guard let page = tabs(holding: id)?.pages[id] else { throw ControlFailure("no_page", "tab \(id) has no page") }
        return await driven(page).agentLeftovers()
    }

    // A SIGKILL is what a real crash looks like to WebKit, where the shell's chrome://kill ends the process through WebKit's own call.
    func debugKill(_ id: String) throws -> Int32 {
        guard let page = tabs(holding: id)?.pages[id] else { throw ControlFailure("no_page", "tab \(id) has no page") }
        return try debugKill(page, named: "tab \(id)")
    }

    // A task's pages sit in no Space's tabs, so a test names the task and the kill takes the page it shows, else its newest.
    func debugKill(task name: String) throws -> Int32 {
        guard let task = agents.live[name], let page = task.window.shown ?? task.window.pages.last else {
            throw ControlFailure("no_page", "task \(name) has no page")
        }
        return try debugKill(page, named: "task \(name)'s page")
    }

    // The report leaves the content process running, so a reload after it loads in that same process.
    func debugProcessEnd(tab: String?, task: String?, reason: Int) throws {
        let page: HushPage?
        if let task {
            page = agents.live[task].flatMap { $0.window.shown ?? $0.window.pages.last }
        } else if let tab {
            page = tabs(holding: tab)?.pages[tab]
        } else {
            throw ControlFailure("bad_args", "args needs a tab or a task")
        }
        guard let page else { throw ControlFailure("no_page", "\(task.map { "task \($0)" } ?? "tab \(tab ?? "")") has no page") }
        driven(page).reportProcessEnd(reason: reason)
    }

    func debugKill(_ page: HushPage, named name: String) throws -> Int32 {
        let pid = driven(page).contentProcess
        guard pid > 0, pid != getpid() else { throw ControlFailure("no_process", "\(name) has no content process") }
        // WebKit can run two same-site pages in one content process, so a kill that would crash another page refuses instead.
        if let other = pages(in: pid, besides: page).first {
            throw ControlFailure("shared_process", "\(name)'s content process \(pid) also runs \(other)")
        }
        kill(pid, SIGKILL)
        return pid
    }

    // The engine holds every page whatever shows it, a Peek's included, so the check reads its list and no kind slips past.
    func pages(in pid: Int32, besides page: HushPage) -> [String] {
        engine.pages.filter { $0 !== page && driven($0).contentProcess == pid }.map { other in
            if let tab = tabID(of: other) { return "tab \(tab)" }
            return other.address?.host().map { "a page at \($0)" } ?? "a blank page"
        }
    }

    func switchPage(_ id: String) -> HushPage? {
        guard let name = Self.recentTask(id) else { return tabs(holding: id)?.pages[id] }
        return agents.live[name].flatMap { $0.window.shown ?? $0.window.pages.last }
    }

    // Claude's page has no tab row to borrow a title or icon from, so its tile reads the page and says whose it is.
    func claudeTile(_ id: String, task name: String) -> TabSwitcherView.Tile {
        let page = switchPage(id)
        let address = page?.url?.absoluteString ?? ""
        return TabSwitcherView.Tile(id: id, title: page.map(Self.pageTitle) ?? name, host: CommandRows.host(of: address, title: ""),
                                    icon: page?.favicon, pill: .claude)
    }

    // The pick of another Space's tab switches Space, so its pill names the Space, and any other tab in a folder names the folder.
    func pill(for id: String, in owner: SpaceTabs, shown: SpaceTabs) -> TabSwitcherView.Pill? {
        if owner !== shown, !owner.list.isFavorite(id), let index = spaces.list.firstIndex(where: { $0.id == owner.space.id }) {
            return .space(owner.space.name, SpaceColor.color(for: owner.space, at: index))
        }
        return owner.list.parent(of: id).flatMap { owner.list.folder($0) }.map { .folder($0.name) }
    }

    @objc func previousTab(_ sender: Any?) { stepTab(-1) }

    // The tiles sit above the Space's rows and hold every Space's favorites, so the keys walk them first.
    var walkOrder: [String] {
        guard let current else { return [] }
        return favoriteTiles.map(\.id) + current.list.order.map(\.id).filter { !current.list.isFavorite($0) }
    }

    func stepTab(_ offset: Int) {
        guard let id = WindowFavorites.step(from: front?.id, by: offset, in: walkOrder) else { return }
        pick(id)
    }

    // Tags 0 to 7 pick a tab by its place in the sidebar, and 8 picks the last one, like Cmd+9 in Chrome.
    @objc func selectTabAt(_ sender: NSMenuItem) {
        let order = walkOrder
        guard let last = order.last else { return }
        if sender.tag == 8 { return pick(last) }
        guard order.indices.contains(sender.tag) else { return }
        pick(order[sender.tag])
    }

    // NSWindow answers toggleSidebar: itself, so this action needs a name of its own.
    @objc func hideOrShowSidebar(_ sender: Any?) {
        guard let shell else { return }
        extensionPopups?.close("sidebar")
        // The sidebar can't show beside a full screen page, so Cmd+S ends it and shows the sidebar.
        if fullScreen?.active == true {
            fullScreen?.end()
            shell.showSidebar(true)
        } else {
            shell.showSidebar(!shell.sidebarShown, animated: true)
        }
        // The bar's own frame stays put when the card moves, so it would not lay out again by itself.
        commandBar?.needsLayout = true
    }

    func sidebarResized(_ width: CGFloat) {
        tabsFile.sidebarWidth = Double(width)
        saveTabs()
    }

    func sidebarPointer(_ point: NSPoint?) {
        guard let shell, !shell.sidebarShown else { return }
        guard shell.sidebarPeeking else {
            let blocked = fullScreen?.active == true || linkPeek != nil || commandBar?.isHidden == false
            if let point, point.x <= 4, !blocked { shell.peekSidebar(true) }
            return
        }
        if let point, shell.sidebar.frame.contains(point) {
            sidebarHide?.invalidate()
            sidebarHide = nil
        } else if sidebarHide == nil {
            sidebarHide = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.hidePeekedSidebar() }
            }
        }
    }

    // The next pointer move tries again, so a field still editing or an open downloads panel keeps the sidebar out for now.
    func hidePeekedSidebar() {
        sidebarHide = nil
        guard let shell, shell.sidebarPeeking, !shell.sidebar.downloadsShown else { return }
        if let editor = window?.firstResponder as? NSText, editor.isDescendant(of: shell.sidebar) { return }
        shell.peekSidebar(false)
    }

    @objc func reloadPage(_ sender: Any?) { if !inWindow({ $0.reload() }) { page?.reload() } }
    @objc func forceReloadPage(_ sender: Any?) { if !inWindow({ $0.reload(bypassingCache: true) }) { page?.reload(bypassingCache: true) } }
    @objc func stopLoading(_ sender: Any?) { if !inWindow({ $0.stop() }) { page?.stop() } }
    @objc func toggleDevTools(_ sender: Any?) { page?.toggleDevTools() }
    @objc func showConsole(_ sender: Any?) { page?.openDevTools(.console) }
    @objc func inspectElements(_ sender: Any?) { page?.openDevTools(.inspect) }
    @objc func showNetwork(_ sender: Any?) { page?.openDevTools(.network) }
    @objc func devBarInspect(_ sender: Any?) { page?.toggleDevTools(.inspect) }
    @objc func devBarConsole(_ sender: Any?) { page?.toggleDevTools(.console) }
    @objc func devBarNetwork(_ sender: Any?) { page?.toggleDevTools(.network) }
    @objc func viewSource(_ sender: Any?) { page?.viewSource() }

    @objc func toggleDevMode(_ sender: Any?) {
        guard let host = devHost, let devMode else { return }
        devMode.toggle(host)
        showDevBar()
    }

    var devHost: String? {
        page?.address.flatMap { ["http", "https"].contains($0.scheme) ? $0.host() : nil }
    }

    func showDevBar() {
        guard let shell else { return }
        // The developer bar belongs to the user's tab, so Claude's page hides it with the tab underneath.
        guard claudeTask == nil else { return shell.showDevBar(nil, site: nil) }
        guard let host = devHost, devMode?.shows(host) == true, let url = page?.address else { return shell.showDevBar(nil, site: nil) }
        shell.showDevBar(url, site: DevModeFile.key(host) ?? host)
    }

    @objc func goBack(_ sender: Any?) {
        if inWindow({ $0.goBack() }) { return }
        if page?.canGoBack == true { page?.goBack() } else { returnToOpener() }
    }

    var canGoBack: Bool { page?.canGoBack == true || openerOfShownTab != nil }

    var openerOfShownTab: String? {
        guard let current, let id = current.list.active, current.pages[id] === page else { return nil }
        return current.opener(of: id)
    }

    // Back at the start of a link's tab closes it and shows the tab that opened it, the way Arc does.
    func returnToOpener() {
        guard let id = current?.list.active, let opener = openerOfShownTab else { return }
        closeAfterEvent(id, showing: opener)
    }
    @objc func goForward(_ sender: Any?) { if !inWindow({ $0.goForward() }) { page?.goForward() } }

    // Chrome lists 12 places in its Back and Forward menus.
    static let historyRows = 12
    static let recentlyClosedRows = 10
    static let archivedRows = 20

    // Every saved change re-arms the one timer for the soonest due tab, so Hush wakes only when a tab can archive.
    func armArchive() {
        archiveTimer?.cancel()
        archiveTimer = nil
        let after = archiveAfter
        guard ready, let next = spaceTabs.values.compactMap({ $0.nextArchive(after: after) }).min() else { return }
        let timer = DispatchWorkItem { [weak self] in
            guard let self else { return }
            for tabs in self.main.spaceTabs.values { tabs.archiveDue(after: after) }
            self.armArchive()
        }
        archiveTimer = timer
        DispatchQueue.main.asyncAfter(deadline: .now() + next, execute: timer)
    }

    @objc func toggleLittleLinks(_ sender: Any?) {
        tabsFile.littleLinks = !littleLinks
        scheduleSave()
    }

    @objc func setArchiveAfter(_ sender: Any?) {
        guard let choice = sender as? NSMenuItem else { return }
        archiveAfter = TimeInterval(choice.tag)
        tabsFile.archiveAfter = archiveAfter
        scheduleSave()
        armArchive()
    }

    func unarchive(_ id: String) {
        guard let tabs = current, tabs.unarchive(id) else { return NSSound.beep() }
        showTab(id)
    }

    func historyMenu(forward: Bool) -> NSMenu? {
        guard let page else { return nil }
        var rows: [ClosureItem] = (forward ? page.forwardHistory : page.backHistory).map { entry in
            ClosureItem(HistoryLabel.text(title: entry.title, url: entry.url?.absoluteString)) { [weak page] in page?.go(to: entry) }
        }
        if !forward, let opener = openerOfShownTab, let tab = current?.list.tab(opener) {
            rows.append(ClosureItem(HistoryLabel.text(title: tab.title, url: tab.url)) { [weak self] in self?.returnToOpener() })
        }
        guard !rows.isEmpty else { return nil }
        let menu = NSMenu()
        for row in rows.prefix(Self.historyRows) { menu.addItem(row) }
        menu.addItem(.separator())
        menu.addItem(ClosureItem("Show Full History") { [weak self] in self?.showHistory(nil) })
        return menu
    }
}
