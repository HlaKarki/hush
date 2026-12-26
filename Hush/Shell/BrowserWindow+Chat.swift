import AppKit
import HushCore

extension BrowserWindow {
    // A chat in view needs no dot, and a banner helps only while the user is in another app or looking at another chat.
    func runFinished(_ run: ClaudeRuns.Run) {
        guard run.model.news else { return Log.line("run \(run.name) repeated with the same result, so it posts no banner") }
        let inView = shell?.panelShown == true && answerCard?.run == run.name
        runs.setUnread(run, !inView)
        if !inView || !NSApp.isActive {
            app.notifier.post(run: run.name, failed: run.model.state == .failed, question: run.shownTitle, body: run.model.detail)
        }
    }

    // The button carries one dot for a chat or task that needs the user, and an unread answer shows only in the title's dropdown.
    func refreshAskButton() {
        guard let toolbar = shell?.toolbar, !isPrivate else { return }
        let rows = historyRows()
        let waiting = rows.filter { $0.group == .needsYou }.sorted { $0.used > $1.used }
        let fresh = runs.all.filter(\.unread).count
        let working = rows.filter { $0.run != nil && $0.status.spins }.count
        let agents = rows.filter { $0.run == nil && $0.status.spins }.sorted { $0.name < $1.name }
        var lines = [MenuCommands.tip("Ask Claude", #selector(toggleAskPanel(_:)))]
        if let first = waiting.first {
            let title = first.run?.title ?? first.name
            lines.append(waiting.count == 1 ? "\(title) needs you" : "\(title) and \(waiting.count - 1) more need you")
        }
        if fresh > 0 { lines.append(fresh == 1 ? "1 new answer" : "\(fresh) new answers") }
        if working > 0 { lines.append(working == 1 ? "1 chat running" : "\(working) chats running") }
        if let first = agents.first { lines.append(agents.count == 1 ? "\(first.name) is working" : "\(agents.count) tasks working") }
        toolbar.showAsk(spins: working > 0 || !agents.isEmpty, waiting: !waiting.isEmpty, tip: lines.joined(separator: "\n"))
        app.notifier.keepChats(Set(runs.all.map(\.name)))
    }

    // The card shows the task's own page, so a click on its sidebar row or its banner puts the user on it beside the chat.
    // A page the user asked for takes the keyboard; an automatic open leaves it wherever the user was typing.
    // An automatic open is Claude's doing, so Ctrl+Tab counts the page only when the user went there.
    func showClaudePage(task name: String, focus: Bool = true, panel: Bool = true, byUser: Bool = true) {
        guard let task = agents.listed(name), let stage = stage else {
            NSSound.beep()
            return
        }
        // A task already in the card keeps the page the user picked, so only a fresh open takes the newest.
        if claudeTask == name, stage.showsClaudePage {
            refreshClaudePage()
            refreshClaudeChrome()
            if panel, let run = task.run, runs.run(run) != nil { openAnswer(run) }
            return
        }
        guard let page = task.window.pages.last else {
            NSSound.beep()
            return
        }
        let show = { [weak self] in
            guard let self, agents.listed(name) === task else { return }
            // A page opened beside a chat leaves the user's keys where they were, so the card never takes their typing away.
            let keep = focus ? nil : window?.firstResponder as? NSView
            claudeTask = name
            // The user's own click on a page they have puts their keyboard in it. An approval or a page Claude just finished waits
            // for a click or Tab, since the next Space would press whatever Claude left focused.
            let ready = focus && task.ask?.kind != .approval && (!task.isDone || task.kept)
            guard stage.showClaudePage(page, task: task.window, focus: focus, cover: !task.isUsers ? .all : ready ? .none : .keys) else {
                claudeTask = nil
                claudeTaskChanged()
                return
            }
            if byUser { recentTabs.visit(Self.recentKey(task: name)) }
            claudeTaskChanged()
            // A question that waited on the page came up before the page took the keys, so it takes them back.
            if focus { claudeDialog?.focus() }
            if let keep, keep.window === window, window?.firstResponder !== keep { window?.makeFirstResponder(keep) }
        }
        if panel, let run = task.run, runs.run(run) != nil, answerCard?.run != run || shell?.panelShown != true {
            openAnswer(run, then: show)
        } else {
            show()
        }
    }

    // The tab's prompt and find bar wait under Claude's page, and come back when the user returns.
    func setClaudeChromeHidden(_ hidden: Bool) {
        guard hidden != claudeChromeHidden else { return }
        claudeChromeHidden = hidden
        coverPrompt()
        cardDialog?.setCovered(hidden)
        if hidden {
            findWasShown = findBar?.isHidden == false
            findBar?.isHidden = true
        } else {
            placeAsk()
            if findWasShown {
                findBar?.isHidden = false
                findWasShown = false
            }
        }
    }

    // Every way back to the user's tab ends here, so the tab comes back as it was.
    // A caller that shows another tab next passes toTab false, so Ctrl+Tab's order never gets the tab the user didn't see.
    // The stage reports every page it lets go, so claudeTask clears first and its report only handles a task that ended on its own.
    func leaveClaudePage(toTab: Bool = true) {
        guard let name = claudeTask else { return }
        claudeTask = nil
        guard let task = agents.listed(name) else { return }
        task.window.takeBack(wakeFor: agents.awakeFor)
        if toTab { claudePageLeft() }
        claudeTaskChanged()
    }

    // The stage let go of the page because its task ended or its last page closed, so the user's tab is back.
    func claudePageEnded() {
        guard claudeTask != nil else { return }
        claudeTask = nil
        claudePageLeft()
        claudeTaskChanged()
    }

    // The tab under Claude's page shows again, so Ctrl+Tab counts it as the place the user is now.
    func claudePageLeft() {
        if let id = shownTab { recentTabs.visit(id) }
    }

    // Every change of the task whose page fills the card redraws the same five things, in this order.
    func claudeTaskChanged() {
        setClaudeChromeHidden(claudeTask != nil)
        refreshClaudePage()
        refreshClaudeChrome()
        refreshSidebar()
        refreshPanel()
        agents.userMoved()
    }

    func toggleClaudePage(_ name: String) {
        if claudeTask == name { leaveClaudePage() } else { showClaudePage(task: name) }
    }

    // Only a chat the user reads in an open panel, in the window the user is in, takes the page on its own, and never from a page the user has.
    func claudeNeeds(task name: String) {
        guard let task = agents.live[name], let run = task.run, answerCard?.run == run, shell?.panelShown == true,
              window?.isKeyWindow == true else { return }
        if let shown = claudeTask, shown != name, agents.listed(shown)?.isUsers == true { return }
        showClaudePage(task: name, focus: false, byUser: false)
    }

    // The strip reads the task's ask, pause and page, and the chat's Needs you card reads the ask alone.
    func refreshClaudePage() {
        guard let stage = stage, let name = claudeTask, let task = agents.listed(name), stage.showsClaudePage else { return }
        let shown = task.window.shown ?? task.window.pages.last
        let page = shown.map { page -> ClaudePageBar.Info in
            let url = page.url
            let path = (url?.path() ?? "") + (url?.query().map { "?" + $0 } ?? "")
            let place = (url?.host() ?? "") + (path == "/" ? "" : path)
            let ask = task.ask
            let inChat = shell?.panelShown == true && task.run != nil && answerCard?.run == task.run
            return ClaudePageBar.Info(needsYou: ask != nil || task.waiting,
                                      waiting: task.waiting,
                                      kind: ask.map { $0.kind == .handoff ? .handoff : .approval },
                                      message: inChat ? nil : ask?.text,
                                      instruction: inChat || ask?.kind != .approval ? nil : NeedsYouCard.approvalHint,
                                      frame: inChat ? nil : ask?.frame,
                                      pause: task.isDone ? "Close" : ask != nil ? nil : (task.paused == nil ? "Take over" : "Hand back"),
                                      held: ask == nil && task.paused != nil,
                                      ended: task.isDone,
                                      address: task.waiting ? "Claude is waiting for it" : place,
                                      doing: task.working && ask == nil && task.paused == nil ? task.doing : nil)
        } ?? ClaudePageBar.Info()
        let names = task.window.pages.map(Self.pageTitle)
        stage.refreshClaudeBar(page, pages: names, shown: task.window.pages.firstIndex { $0 === shown })
        stage.shieldClaudePage(!task.isUsers)
        coverPrompt()
    }

    // A menu item doesn't truncate, so a long page title would make the whole menu that wide.
    static func pageTitle(_ page: HushPage) -> String {
        let name = page.title.flatMap { $0.isEmpty ? nil : $0 } ?? page.url?.host() ?? "New Page"
        return name.count > 60 ? String(name.prefix(59)) + "…" : name
    }

    func claudePause() {
        guard let name = claudeTask, let task = agents.live[name], task.ask == nil else { return }
        if task.paused == nil { takeOver(name) } else { agents.togglePause(name) }
    }

    // The strip's one button closes the page once Claude is done, and takes over or hands back before that.
    func pressClaudeBar() {
        if let name = doneTask { endClaudeTask(name) } else { claudePause() }
    }

    // The task in the card, when Claude has ended it.
    var doneTask: String? { claudeTask.flatMap { agents.done[$0] == nil ? nil : $0 } }

    // The page in the card asks Leave this page? when it is the user's, as their own shown tab does.
    func endClaudeTask(_ name: String) {
        guard let task = agents.listed(name), task.usersHave, task.window.isInCard, let page = task.window.shown else {
            return confirmEnd(name)
        }
        page.askToClose { [weak self, weak task] leave in
            if leave, let self, let task, agents.listed(name) === task { confirmEnd(name) }
        }
    }

    // Ending a task stops Claude half way through a step, so only a task at work asks first.
    private func confirmEnd(_ name: String) {
        guard let task = agents.live[name], task.atWork else { return agents.endByUser(name) }
        let title = task.run.flatMap { runs.run($0)?.shownTitle } ?? name
        showAsk(Ask(title: "End \(title)?", message: "Claude is still working on it. Ending the task closes its pages.",
                    confirm: "End Task", destructive: true, stands: { [weak self, weak task] in task != nil && self?.agents.live[name] === task }),
                overDialog: true) { [weak self] text in
            if text != nil { self?.agents.endByUser(name) }
        }
    }

    // Someone who takes a page over wants to use it, so it comes up if it isn't in the card and it gets the keyboard.
    func takeOver(_ name: String) {
        agents.togglePause(name)
        guard let task = agents.live[name], !task.window.pages.isEmpty else { return }
        guard claudeTask == name else { return showClaudePage(task: name, panel: false) }
        stage?.enterClaudePage()
        focusPage()
    }

    func claudeAnswer(yes: Bool) {
        guard let name = claudeTask, let task = agents.live[name] else { return }
        agents.answer(task, yes: yes)
    }

    func claudePick(_ index: Int) {
        guard let name = claudeTask, let task = agents.listed(name), let stage = stage, task.window.pages.indices.contains(index) else { return }
        task.window.lend(task.window.pages[index], to: stage)
        refreshClaudePage()
        refreshClaudeChrome()
    }

    // A run's row acts on the first task the run started.
    func agentTask(_ name: String) -> String? {
        runs.run(name) == nil ? name : runs.tasks(of: name).first?.record.name
    }

    var shownTab: String? { page != nil ? front?.id : nil }

    var panelFocused: Bool {
        guard let card = answerCard, let view = window?.firstResponder as? NSView else { return false }
        return view.isDescendant(of: card)
    }

    // A question is about the shown tab, so it goes to that tab's chat, and a running chat keeps it in the field for later.
    func ask(_ job: String) {
        guard !isPrivate else { return }
        looseChat = nil
        if let run = runs.chat(forTab: shownTab) {
            if canFollowUp(run) {
                followUp(run.name, text: job)
                return openPanel()
            }
            if run.model.state == .running {
                openPanel()
                answerCard?.field.stringValue = job
                return
            }
        }
        startChat(job)
    }

    func startChat(_ job: String) {
        guard let current = current, !isPrivate else { return }
        looseChat = nil
        let (lend, lent) = lendShown()
        // A favorite from another Space is read on its own profile, so its chat belongs to that Space.
        let home = front?.tabs ?? current
        let origin = front.flatMap { shown in
            shown.tabs.list.tab(shown.id).map { ClaudeRuns.Origin(tab: shown.id, space: home.space.id, title: $0.label, site: URL(string: $0.url)?.host()) }
        }
        let reads = lendReads(runs.tabs(forTab: origin?.tab), in: home)
        runs.start(job: job, space: home.space, origin: origin, lend: lend, lent: lent, reads: reads, pick: runs.accountPick.model, effort: runs.accountPick.effort)
        openPanel()
    }

    func panelChat() -> ClaudeRuns.Run? {
        looseChat.flatMap(runs.run) ?? runs.chat(forTab: shownTab)
    }

    var shownPanelKey: String {
        guard let id = shownTab else { return "" }
        return front?.tabs.list.split(of: id)?.first ?? id
    }

    // Tab switches happen all day, so the panel shows or hides with no fade and its rows swap at once.
    func followPanel() {
        guard let shell = shell else { return }
        let key = shownPanelKey
        guard key != panelKey else { return refreshPanel() }
        // The recording covers the page card, which now shows another tab.
        closeRecording()
        if let old = panelKey, shell.panelShown, let card = answerCard { keptPanels[old] = card.kept }
        panelKey = key
        historyShown = false
        guard openPanels.contains(key), let card = cardLater?.view else { return closeAnswer(byUser: false) }
        shell.showPanel(true)
        refreshPanel(opening: true)
        if let kept = keptPanels[key] { card.restore(kept) }
        keepPanels()
    }

    // Each tab keeps its panel across a restart, so the open ones go to chats.json with the question left in the field.
    // A closed tab's panel can't come back, so it stays out.
    func keepPanels() {
        if let key = panelKey, shell?.panelShown == true, let card = answerCard { keptPanels[key] = card.kept }
        let isOpen = { (key: String) in self.spaces.list.contains { self.tabList(of: $0.id)?.tab(key) != nil } }
        let open = openPanels.filter(isOpen)
        runs.keepDrafts(where: isOpen)
        runs.setPanels(Dictionary(uniqueKeysWithValues: open.map { ($0, keptPanels[$0]?.draft ?? "") }))
    }

    // The panel shows the shown tab's chat, so this runs on each tab switch and each change to a chat.
    // The panel opens with its fade, so only a row that comes while it shows fades in on its own.
    func refreshPanel(opening: Bool = false) {
        defer {
            refreshRecording()
            placeAsk()
        }
        guard let card = answerCard, shell?.panelShown == true else { return }
        // The sidebar redraws before the page swaps, so the panel keeps the tab the user is leaving until followPanel moves it.
        guard panelKey == shownPanelKey else { return }
        let focused = panelFocused
        let chat = panelChat()
        // The chat shows beside the dropdown, so a chat that ends there is read as soon as the panel shows it.
        if let chat, chat.unread {
            runs.setUnread(chat, false)
            app.notifier.withdraw(run: chat.name)
            refreshAskButton()
        }
        card.chipRow.show(chatChips())
        let rows = historyRows()
        // An empty dropdown takes the keys to the composer, or the hidden search field would keep them.
        if rows.isEmpty, historyShown {
            closeHistory()
            return
        }
        // The title's dot is for a chat that needs the user, never for one that is only unread, which its row shows.
        let waiting = rows.filter { $0.name != chat?.name && $0.group == .needsYou }.count
        card.showHistory(historyShown ? historyItems(rows) : [], menuFor: historyShown ? { [weak self] name in self?.historyMenu(name) } : nil,
                         clearable: runs.all.contains { !$0.pinned && $0.model.state != .running }, open: historyShown, waiting: waiting,
                         fades: !opening)
        guard let run = chat else {
            let tab = shownTab.flatMap { current?.list.tab($0) }
            return card.showEmpty(tab: shownTab, title: tab?.label, account: runs.accountModel, pick: runs.accountPick.model, effort: runs.accountPick.effort)
        }
        let could = card.canSend
        if card.run == run.name {
            card.update(run, row: runAgent(run), canSend: canFollowUp(run), account: runs.accountModel,
                        need: needsYouFor(run.name), pageLink: pageLinkFor(run.name), note: originNote(run))
            if focused, !historyShown, card.canSend, !could { window?.makeFirstResponder(card.field) }
        } else {
            card.show(run, row: runAgent(run), canSend: canFollowUp(run), account: runs.accountModel,
                      need: needsYouFor(run.name), pageLink: pageLinkFor(run.name), note: originNote(run))
            if focused, !historyShown { window?.makeFirstResponder(card.canSend ? card.field : card.text) }
        }
    }

    // The chat's own task waits on the user, so the thread carries the ask and its buttons.
    func needsYouFor(_ name: String) -> NeedsYou? {
        guard let task = runs.tasks(of: name).first(where: { $0.ask != nil }), let ask = task.ask else { return nil }
        return NeedsYou(kind: ask.kind == .handoff ? .handoff : .approval, text: ask.text, frame: ask.frame,
                        showPage: claudeTask != task.record.name)
    }

    // A running turn whose task the user can look at offers the way to it, until the card shows it.
    func pageLinkFor(_ name: String) -> Bool {
        guard let task = runs.tasks(of: name).first else { return false }
        return claudeTask != task.record.name && !task.window.pages.isEmpty
    }

    // Picked rows are what the user means to ask about, so with a pick the key adds them to the chat and never closes the panel.
    @objc func toggleAskPanel(_ sender: Any?) {
        guard !isPrivate else { return NSSound.beep() }
        if let list = shell?.sidebar.list, list.selection.count > 1 {
            let picked = list.selection
            list.dropPicks()
            return addToChat(tabs: picked)
        }
        if shell?.panelShown == true { closeAnswer() } else { openPanel() }
    }

    // Only this Space's tabs sit on the chat's profile, so a favorite shown from another Space takes none of them.
    var chatTakesTabs: Bool {
        if guest == nil { return true }
        toast?.show("A favorite from another Space can't take this Space's tabs", .note)
        return false
    }

    func addToChat(tabs ids: [String]) {
        guard !isPrivate, let current = current, appAsk?.showing == nil, chatTakesTabs else { return }
        looseChat = nil
        // A chat that can take no more questions has no use for more tabs, so they start a new chat the way a question would.
        if let run = runs.chat(forTab: shownTab), !canFollowUp(run), run.model.state != .running { runs.setChat(nil, forTab: shownTab) }
        let new = ids.compactMap { id in
            current.list.tab(id).map { ChatTab(tab: id, title: $0.label, site: URL(string: $0.url)?.host()) }
        }
        let result = ChatTabs.adding(new, to: runs.tabs(forTab: shownTab), own: shownTab)
        runs.setTabs(result.tabs, forTab: shownTab)
        if let note = ChatTabs.note(added: result.added, left: result.left) { toast?.show(note, .note) }
        Log.line("chat tabs: \(result.added) added, \(result.left) past the limit, \(result.tabs.count) held")
        openPanel()
    }

    func removeFromChat(_ id: String) {
        runs.setTabs(ChatTabs.removing(id, from: runs.tabs(forTab: shownTab)), forTab: shownTab)
        refreshPanel()
    }

    func addChatTab() {
        guard current != nil, chatTakesTabs else { return }
        if runs.tabs(forTab: shownTab).count + (shownTab == nil ? 0 : 1) >= ChatTabs.limit {
            toast?.show("A chat holds up to \(ChatTabs.limit) tabs", .note)
            return
        }
        openBar(for: .chat, placeholder: "Add Tab to Chat")
    }

    func openBar(for job: BrowserWindow.BarJob, placeholder: String) {
        endPeek()
        extensionPopups?.close("new tab")
        let wasOpen = commandBar?.isHidden == false
        barJob = job
        commandBar?.field.placeholderString = placeholder
        openCommandBar()
        if wasOpen, let bar = commandBar { suggest(bar.field.stringValue, preventInline: true) }
    }

    // Most recent first, leaving out the chat's own tab and the tabs it already holds.
    func chatTabGroup() -> TabGroup? {
        tabGroup(skipping: Set(runs.tabs(forTab: shownTab).map(\.tab) + [shownTab].compactMap { $0 }))
    }

    func tabGroup(skipping skip: Set<String>) -> TabGroup? {
        guard let current = current, let shown = shownSpace else { return nil }
        let ids = current.list.order.map(\.id).filter { !skip.contains($0) }
        let tabs = current.recent.order(of: ids, limit: ids.count).compactMap { current.list.tab($0) }
        return TabGroup(space: shown.id, name: shown.name, tabs: tabs)
    }

    var shownSpace: Space? {
        guard let space = current?.space else { return nil }
        return spaces.list.first { $0.id == space.id } ?? space
    }

    // A closed tab can't be read, so its chip goes the next time the panel shows its chat.
    func chatChips() -> [ChipRow.Chip] {
        guard looseChat == nil else { return [] }
        let home = front?.tabs ?? current
        let held = runs.tabs(forTab: shownTab)
        let kept = ChatTabs.keeping(held, open: Set(held.map(\.tab).filter { home?.list.tab($0) != nil }))
        if kept != held { runs.setTabs(kept, forTab: shownTab) }
        let own = shownTab.flatMap { id in
            home?.list.tab(id).map { ChipRow.Chip(tab: id, title: $0.label, icon: home?.icons[id], removable: false) }
        }
        return [own].compactMap { $0 } + kept.map { tab in
            ChipRow.Chip(tab: tab.tab, title: home?.list.tab(tab.tab)?.label ?? tab.title, icon: home?.icons[tab.tab], removable: true)
        }
    }

    @objc func toggleDownloads(_ sender: Any?) {
        guard let shell = shell, appAsk?.showing == nil else { return }
        if shell.sidebar.downloadsShown { return shell.sidebar.showDownloads(false) }
        closeCommandBar()
        extensionPopups?.close("downloads")
        // The panel lives in the sidebar, so a hidden sidebar slides out to show it.
        if !shell.sidebarShown { shell.peekSidebar(true) }
        shell.sidebar.showDownloads(true)
    }

    // The recording belongs to the chat the panel shows, so with the panel closed it opens the shown tab's chat first.
    @objc func toggleRecording(_ sender: Any?) {
        if recordingView?.isHidden == false { return closeRecording() }
        guard let name = recordingTarget() else { return NSSound.beep() }
        if shell?.panelShown == true { return showRecording(name) }
        openAnswer(name) { [weak self] in self?.showRecording(name) }
    }

    func recordingTarget() -> String? {
        let name = shell?.panelShown == true ? answerCard?.run : runs.chat(forTab: shownTab)?.name
        guard let run = name.flatMap(runs.run), !run.recording.frames.isEmpty else { return nil }
        return run.name
    }

    func showRecording(_ name: String) {
        guard let run = runs.run(name), !run.recording.frames.isEmpty, let view = recordingLater?.view else { return NSSound.beep() }
        view.show(run: name, frames: run.recording.frames, folder: run.recordings, at: run.recording.opening)
        window?.makeFirstResponder(view.panel)
    }

    // The recording held the keys, so closing it hands them back to the page.
    func closeRecording() {
        guard let view = recordingView, !view.isHidden else { return }
        let focused = window?.firstResponder === view.panel
        view.hide()
        if focused { leavePanel() }
    }

    // A running chat adds frames as it goes, and the recording goes once the panel shows another chat or none.
    func refreshRecording() {
        guard let view = recordingView, let name = view.run else { return }
        guard shell?.panelShown == true, answerCard?.run == name, let run = runs.run(name) else { return closeRecording() }
        view.update(frames: run.recording.frames)
    }

    func openPanel() {
        guard let shell = shell, let card = cardLater?.view else { return }
        let opening = !shell.panelShown
        historyShown = false
        panelKey = shownPanelKey
        openPanels.insert(shownPanelKey)
        let slid = shell.showPanel(true, animated: opening)
        refreshPanel(opening: opening)
        if opening, !slid { card.fadeIn() }
        keepPanels()
        guard !card.isHidden else { return }
        window?.makeFirstResponder(card.canSend ? card.field : card.text)
    }

    // Escape hands the keys back to the page and leaves the chat in view.
    func leavePanel() {
        if page != nil {
            focusPage()
        } else if let field = addressField {
            window?.makeFirstResponder(field)
        }
    }

    // The title's chevron toggles the history, and a click outside, a chat opened or a tab left closes it.
    func toggleHistory() {
        guard let card = answerCard, shell?.panelShown == true else { return }
        if historyShown { return closeHistory() }
        historyShown = true
        refreshPanel()
        card.history.focus()
    }

    func closeHistory(focus: Bool = true) {
        guard historyShown else { return }
        historyShown = false
        refreshPanel()
        guard focus, let card = answerCard else { return }
        window?.makeFirstResponder(card.canSend ? card.field : card.text)
    }

    // A click that isn't on the dropdown or its title closes it without taking focus from where the user clicked.
    func historyTakes(_ event: NSEvent) -> Bool {
        guard let card = answerCard, historyShown, event.window === window else { return false }
        let point = card.convert(event.locationInWindow, from: nil)
        return card.history.frame.contains(point) || card.header.convert(card.header.bounds, to: card).contains(point)
    }

    func newChat() {
        runs.setChat(nil, forTab: shownTab)
        looseChat = nil
        historyShown = false
        refreshPanel()
        if let card = answerCard { window?.makeFirstResponder(card.field) }
    }
}
