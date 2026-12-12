import AppKit
import HushCore

extension AppController {
    // A tab can move to another Space, so a chat finds its tab by id in every loaded Space.
    // A chat outlives a launch, so its tab can sit in a Space that hasn't opened yet, whose tabs tabs.json still lists.
    func originSpace(_ run: ClaudeRuns.Run) -> String? {
        guard let origin = run.origin else { return nil }
        if main.tabList(of: origin.space)?.tab(origin.tab) != nil { return origin.space }
        return spaces.list.first { main.tabList(of: $0.id)?.tab(origin.tab) != nil }?.id
    }

    // A chat asked with no tab shown has no tab to lose.
    func originOpen(_ run: ClaudeRuns.Run) -> Bool { run.origin == nil || originSpace(run) != nil }

    // A chat whose tab closed can still go on while a page shows, since the reply goes there.
    func canFollowUp(_ run: ClaudeRuns.Run) -> Bool { runs.canFollowUp(run.name) && (originOpen(run) || main.page != nil) }

    // A Space the user hasn't opened this launch has no browser to lend a page from.
    func originLoaded(_ run: ClaudeRuns.Run) -> Bool {
        run.origin == nil || originSpace(run).flatMap { spaceTabs[$0] } != nil
    }

    // The tab shows in place for its own Space and for a favorite, and a tab in any other Space waits for Show Tab.
    func showsInPlace(_ run: ClaudeRuns.Run) -> Bool {
        guard let origin = run.origin, let space = originSpace(run) else { return false }
        return space == main.current?.space.id || main.favoriteHome(origin.tab) != nil
    }

    func originNote(_ run: ClaudeRuns.Run) -> OriginNote? {
        guard let origin = run.origin, origin.tab != shownTab else { return nil }
        guard let space = originSpace(run) else {
            let reply = runs.canFollowUp(run.name) ? shownTab.flatMap { main.front?.tabs.list.tab($0)?.label } : nil
            return .closed(replyTo: reply, reopen: spaceTabs[origin.space]?.canReopen(origin.tab) == true)
        }
        return .elsewhere(space: spaces.find(space)?.name ?? origin.space)
    }

    func showOrigin(_ run: ClaudeRuns.Run) async {
        guard let origin = run.origin, let space = originSpace(run) else { return }
        if spaceTabs[space] === main.front?.tabs, main.front?.id == origin.tab, main.page != nil { return }
        await main.showTab(origin.tab, in: space)
    }

    // A follow-up reads the chat's own tab, wherever it is now, and nil means that tab is gone.
    func lendOrigin(_ run: ClaudeRuns.Run) -> (lend: String?, lent: Bool)? {
        guard let origin = run.origin else { return (nil, false) }
        guard let tabs = originSpace(run).flatMap({ spaceTabs[$0] }), let page = tabs.page(for: origin.tab) else { return nil }
        if page.asleep { page.wake() }
        if !main.shownPanes.contains(where: { $0 === page }) { tabSleep.hidden(page) }
        let lent = agents.lends.lend(forTab: origin.tab) == nil
        return (agents.lends.lend(page, tab: origin.tab, space: tabs.space.id, quiet: true), lent)
    }

    // An added tab is lent as it is, so a sleeping one costs nothing until Claude reads it, and one that never loaded gets no page until then.
    func lendReads(_ added: [ChatTab], in tabs: SpaceTabs?) -> [ClaudeRuns.Read] {
        guard let tabs else { return [] }
        return added.compactMap { tab in
            guard let listed = tabs.list.tab(tab.tab) else { return nil }
            let page = tabs.pages[tab.tab]
            if page?.crash != nil { return nil }
            let made = agents.lends.lend(forTab: tab.tab) == nil
            let name = page.map { agents.lends.lend($0, tab: tab.tab, space: tabs.space.id, quiet: true) }
                ?? agents.lends.lend(tab: tab.tab, space: tabs.space.id)
            return ClaudeRuns.Read(tab: tab.tab, name: name, title: listed.label, made: made, lend: agents.lends.all[name])
        }
    }

    func endReads(_ reads: [ClaudeRuns.Read]) {
        for read in reads where read.made { agents.lends.unlend(read.name, reason: .run) }
    }

    // A woken page is a new document, so the read waits for a commit past the ones the page had and for its load to end.
    func wakeForRead(_ lend: Lends.Lend) async -> Bool {
        guard let page = lend.page ?? firstPage(for: lend) else { return false }
        guard page.asleep || !page.committed else { return true }
        let commits = page.commits
        if page.asleep {
            page.wakeUnseen()
            if !main.shownPanes.contains(where: { $0 === page }) { tabSleep.hidden(page) }
            readWoke.add(page)
            Log.line("\(lend.name) wakes its tab for a read")
        }
        // hush-agent gives a control call 15 s, so the wait ends first and Claude hears why.
        return await withCheckedContinuation { continuation in
            let wait = LoadWait(page: page, past: commits) { continuation.resume(returning: $0) }
            loadWaits.append(wait)
            DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in self?.settle(wait, false) }
        }
    }

    func settle(_ wait: LoadWait, _ up: Bool) {
        guard let index = loadWaits.firstIndex(where: { $0 === wait }) else { return }
        loadWaits.remove(at: index)
        wait.done(up)
    }

    // A tab that never loaded gets its page here, at Claude's first read, and the load starts out of sight.
    func firstPage(for lend: Lends.Lend) -> HushPage? {
        // A chat reads tabs in its own Space, so a tab that closed or moved away ends its read.
        guard let tabs = tabs(holding: lend.tab), tabs.space.id == lend.space, let tab = tabs.list.tab(lend.tab) else {
            agents.lends.unlend(lend.name, reason: .closed)
            return nil
        }
        let had = tabs.pages[lend.tab] != nil
        guard let page = tabs.page(for: lend.tab) else { return nil }
        if !had {
            readMade[lend.tab] = FirstPage(url: tab.url, title: tab.title, page: page)
            // Claude's load of a tab the user never opened is no visit of the user's, so it stays out of history until the user shows the tab.
            profile(holding: lend.tab)?.keepOutOfHistory(page)
            Log.line("\(lend.name) loads its tab for a read")
        }
        agents.lends.give(lend.name, page)
        return page
    }

    // A turn leaves the user's tabs as it found them, so a tab it woke sleeps again and one it loaded drops its page, unless the user showed it since.
    // Another chat can still read the tab, so the last turn that reads it puts it back.
    func leaveAsFound(_ ids: [String]) {
        for id in ids where agents.lends.lend(forTab: id) == nil {
            let made = readMade.removeValue(forKey: id)
            guard let tabs = tabs(holding: id), let page = tabs.pages[id] else { continue }
            if let made, made.page === page {
                tabs.unload(id, url: made.url, title: made.title)
                Log.line("a read's tab goes back to having no page")
            } else if readWoke.contains(page) {
                readWoke.remove(page)
                tabSleep.sleepAgain(page)
            }
        }
    }

    // The shown tab goes along read-only, so Claude can read what the user is looking at. lent says this turn made the lend.
    func lendShown() -> (lend: String?, lent: Bool) {
        guard let front = main.front, let page = front.tabs.pages[front.id] else { return (nil, false) }
        let lent = agents.lends.lend(forTab: front.id) == nil
        return (agents.lends.lend(page, tab: front.id, space: front.tabs.space.id, quiet: true), lent)
    }
}
