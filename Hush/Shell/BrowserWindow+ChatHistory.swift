import AppKit
import HushCore

extension BrowserWindow {
    // A running run's row shows its task's page in the card, so a sign-in reaches the user in one click. Any other run row shows its conversation.
    // A row's click opens its chat, and a running chat brings its task's page into the card too.
    func agentClicked(_ name: String, fromHistory: Bool = false) {
        if fromHistory { historyShown = false }
        guard let run = runs.run(name) else {
            if fromHistory {
                refreshPanel()
                if let card = answerCard { window?.makeFirstResponder(card.canSend ? card.field : card.text) }
            }
            return toggleClaudePage(name)
        }
        // A running chat's row opens its page first and its chat after, so the chat keeps the keys; any other row opens the chat alone.
        if run.model.state == .running, let task = agentTask(name), claudeTask != task {
            showClaudePage(task: task, focus: false, panel: false)
        }
        openAnswer(name)
    }

    // Every chat and live task, with a run's tasks folded into its row.
    func historyRows() -> [SidebarAgent] {
        let tasks = agents.live.values.filter { task in task.run.flatMap(runs.run) == nil }.map { task in
            SidebarAgent(name: task.record.name, color: spaceColor(task.record.space), paused: task.paused != nil, ask: task.ask?.kind,
                         waiting: task.waiting, shown: claudeTask == task.record.name, used: task.record.created, working: task.working)
        }
        return runs.all.map { runAgent($0) } + tasks
    }

    // The dropdown's rows: a pinned chat under Pinned, the rest by the day it was last used, one mark each.
    func historyItems(_ rows: [SidebarAgent]) -> [ChatHistory.Item] {
        let shown = answerCard?.run
        return rows.map { agent in
            ChatHistory.Item(name: agent.name, title: agent.run?.title ?? agent.name, used: agent.used, pinned: agent.run?.pinned ?? false,
                             mark: mark(for: agent, shown: shown), order: agent.group)
        }
    }

    func mark(for agent: SidebarAgent, shown: String?) -> ChatHistory.Mark? {
        if agent.name == shown { return .check }
        if agent.group == .needsYou { return .needsYou }
        if agent.paused { return .paused }
        // A live task outside a run can sit idle for minutes, so it spins only while its agent calls.
        if agent.run == nil { return agent.working ? .running : .task }
        if agent.run?.state == .running { return .running }
        if agent.run?.state == .failed { return .failed }
        return agent.unread ? .unread : nil
    }

    // A Claude row in the sidebar stands for its chat when it has one, so it shows that chat's menu, and its page items act on the row's own task.
    func claudeRowMenu(_ task: String) -> NSMenu? {
        guard let listed = agents.listed(task) else { return nil }
        if let chat = listed.run, runs.run(chat) != nil { return historyMenu(chat, task: task) }
        let menu = NSMenu()
        addPageItems(to: menu, shown: claudeTask == task, ends: true) { task }
        return menu
    }

    // The name comes from a closure because a chat's task can change while its menu is open.
    private func addPageItems(to menu: NSMenu, shown: Bool, ends: Bool, task: @escaping () -> String?) {
        guard let listed = task().flatMap(agents.listed) else { return }
        menu.addItem(ClosureItem(shown ? "Back to your tab" : "Show Claude's page") { [weak self] in
            guard let self, let task = task() else { return }
            if shown { return leaveClaudePage() }
            // The row's page item leaves the chat panel where the user has it, so a repeat can run behind another chat.
            showClaudePage(task: task, panel: false)
        })
        // Claude's page is a page like a tab's, so its link copies and opens the way a tab row's does.
        if let url = (listed.window.shown ?? listed.window.pages.last)?.url {
            menu.addItem(ClosureItem("Copy Link") { [weak self] in self?.copy(url: url.absoluteString) })
            menu.addItem(ClosureItem("Open in New Tab") { [weak self] in self?.openInNewTab(url.absoluteString) })
        }
        if !listed.isDone {
            let pause = switch listed.ask?.kind {
            case .handoff: "Done"
            case .approval: "Reject"
            case nil: listed.paused == nil ? "Take Over" : "Hand Back"
            }
            menu.addItem(ClosureItem(pause) { [weak self] in
                guard let self, let task = task() else { return }
                if let live = agents.live[task], live.ask == nil, live.paused == nil { takeOver(task) } else { agents.togglePause(task) }
            })
        }
        guard ends else { return }
        menu.addItem(ClosureItem(listed.isDone ? "Close" : "End Task") { [weak self] in
            if let task = task() { self?.endClaudeTask(task) }
        })
    }

    // A chat that can't take an action hides it, since a dim item would say the action exists.
    func historyMenu(_ name: String, task picked: String? = nil) -> NSMenu? {
        guard let agent = historyRows().first(where: { $0.name == name }) else { return nil }
        let menu = NSMenu()
        // A chat ends its own tasks when it stops, so only a row that stands for one task offers to end it.
        addPageItems(to: menu, shown: picked.map { claudeTask == $0 } ?? agent.shown, ends: picked != nil || agent.run == nil) { [weak self] in
            picked ?? self?.agentTask(name)
        }
        if let run = agent.run {
            if run.canRetry {
                menu.addItem(ClosureItem("Try Again") { [weak self] in self?.retry(name) })
            }
            menu.addItem(ClosureItem("Rename…") { [weak self] in self?.askRename(name) })
            menu.addItem(ClosureItem(run.pinned ? "Unpin" : "Pin") { [weak self] in
                guard let self, let run = runs.run(name) else { return }
                runs.pin(name, !run.pinned)
            })
            if run.canReplay {
                menu.addItem(ClosureItem("Run as Script") { [weak self] in self?.runScript(name) })
            }
            if let handoff = run.handoff {
                let picks = NSMenu()
                for every in [nil] + ScriptRepeat.allCases.map(Optional.some) {
                    let pick = ClosureItem(every?.title ?? "Never") { [weak self] in self?.setRepeat(name, every) }
                    pick.state = run.every == every ? .on : .off
                    picks.addItem(pick)
                    if every == nil { picks.addItem(.separator()) }
                }
                if let at = run.at {
                    picks.addItem(.separator())
                    let times = NSMenu()
                    if at % 60 != 0 {
                        let own = ClosureItem(ScriptRepeat.clock(at)) { [weak self] in self?.setRepeatTime(name, at) }
                        own.state = .on
                        times.addItem(own)
                        times.addItem(.separator())
                    }
                    for minutes in stride(from: 0, to: 1440, by: 60) {
                        let pick = ClosureItem(ScriptRepeat.clock(minutes)) { [weak self] in self?.setRepeatTime(name, minutes) }
                        pick.state = at == minutes ? .on : .off
                        times.addItem(pick)
                    }
                    let time = NSMenuItem(title: "Time", action: nil, keyEquivalent: "")
                    time.submenu = times
                    picks.addItem(time)
                }
                let repeats = NSMenuItem(title: "Repeat", action: nil, keyEquivalent: "")
                repeats.submenu = picks
                menu.addItem(repeats)
                let ask = ClosureItem("Ask Claude When It Breaks") { [weak self] in self?.toggleHandoff(name) }
                ask.state = handoff ? .on : .off
                menu.addItem(ask)
            }
            if run.recorded {
                menu.addItem(ClosureItem("Show Recording") { [weak self] in
                    self?.openAnswer(name) { [weak self] in self?.showRecording(name) }
                })
            }
            if run.answer != nil {
                menu.addItem(ClosureItem("Copy Answer") { [weak self] in self?.copyAnswer(name) })
            }
            if run.state == .running {
                menu.addItem(ClosureItem("Stop") { [weak self] in self?.runs.stop(name) })
            } else {
                menu.addItem(.separator())
                // A menu opened before the chat started running must not delete it, so it stops the chat instead.
                let delete = ClosureItem("Delete") { [weak self] in
                    guard let self, let run = runs.run(name) else { return }
                    if run.model.state == .running { runs.stop(name) } else { runs.remove(name) }
                }
                delete.attributedTitle = NSAttributedString(string: "Delete", attributes: [.foregroundColor: NSColor.systemRed])
                menu.addItem(delete)
            }
        }
        return menu
    }

    func askRename(_ name: String) {
        guard let run = runs.run(name) else { return }
        showAsk(Ask(title: "Rename Chat", message: "The title shows in the panel and its banners. An empty name gives back the question.",
                    field: .init(text: run.shownTitle), confirm: "Rename")) { [weak self] text in
            guard let text else { return }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            self?.runs.rename(name, to: trimmed.isEmpty ? nil : trimmed)
        }
    }

    // Clear keeps whatever still runs or waits on the user, so only a finished, failed or stopped chat goes.
    func clearChats() {
        for run in runs.all where !run.pinned && run.model.state != .running { runs.remove(run.name) }
    }

    func spaceColor(_ id: String) -> NSColor {
        spaces.list.enumerated().first { $0.element.id == id }.map { SpaceColor.color(for: $0.element, at: $0.offset) } ?? .secondaryLabelColor
    }

    // The answer is about the page it was asked on, so that tab shows beside the panel first when it sits in this Space.
    // A chat whose tab is closed or in another Space opens loose and says so, since opening an answer never leaves the page the user is on.
    func openAnswer(_ name: String, then: (() -> Void)? = nil) {
        guard cardLater != nil, let run = runs.run(name) else { return }
        closeCommandBar()
        historyShown = false
        Task {
            if showsInPlace(run) { await showOrigin(run) }
            guard runs.run(name) === run else { return }
            attach(run)
            then?()
        }
    }

    func attach(_ run: ClaudeRuns.Run) {
        if originOpen(run), run.origin?.tab == shownTab {
            runs.setChat(run.name, forTab: shownTab)
            looseChat = nil
        } else {
            looseChat = run.name
        }
        openPanel()
    }

    func showChatTab(_ name: String) {
        guard let run = runs.run(name), originSpace(run) != nil else { return NSSound.beep() }
        Task {
            await showOrigin(run)
            guard runs.run(name) === run else { return }
            attach(run)
        }
    }

    func reopenOrigin(_ name: String) {
        guard let run = runs.run(name), let origin = run.origin, let tabs = spaceTabs[origin.space], tabs.canReopen(origin.tab) else {
            return NSSound.beep()
        }
        Task {
            guard await tabs.reopen(origin.tab) != nil else {
                toast?.show("Couldn't reopen the tab", .problem)
                return
            }
            await showTab(origin.tab, in: origin.space)
            guard runs.run(name) === run else { return }
            attach(run)
        }
    }

    func runAgent(_ run: ClaudeRuns.Run) -> SidebarAgent {
        let task = runs.tasks(of: run.name).first
        let open = originOpen(run) || page != nil
        let script = run.script.flatMap { id in runs.savedScripts.first { $0.id == id } }
        // The chat works in the user's tab as well as in a task of its own, and either one can wait on the user.
        let lend = agents.lends.all.values.first { $0.driver == run.name }
        var asksOK = app.waitingAsk?.ask.run == run.name
        if case .asking? = lend?.drive { asksOK = true }
        return SidebarAgent(name: run.name, color: spaceColor(run.space), paused: task?.paused != nil || lend?.drive == .taken, ask: task?.ask?.kind,
                            waiting: task?.waiting == true || lend?.waiting == true, wantsOK: asksOK, shown: task.map { claudeTask == $0.record.name } ?? false, used: run.used,
                            run: SidebarRun(title: run.shownTitle, state: run.model.state,
                                            hasTask: task != nil, answer: run.model.answer, canRetry: open && runs.canRetry(run.name),
                                            canReplay: run.script != nil && !run.actedInTab && run.model.state != .running,
                                            pinned: run.pinned,
                                            handoff: script?.handoff, every: script?.every, at: script.flatMap { ScriptRepeat.at($0) },
                                            followUps: open && run.takesFollowUps, imported: run.imported,
                                            recorded: !run.recording.frames.isEmpty),
                            unread: run.unread)
    }

    func copyAnswer(_ name: String) {
        guard let answer = runs.run(name)?.model.answer else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(answer, forType: .string)
    }

    // A tab switch keeps the tab's panel for when the user comes back, while a close by the user forgets it.
    func closeAnswer(byUser: Bool = true) {
        closeRecording()
        guard let shell = shell, let card = answerCard, shell.panelShown else { return }
        if byUser, let key = panelKey {
            openPanels.remove(key)
            keptPanels[key] = nil
        }
        let focused = panelFocused
        // The panel slides out with its chat still in it, so the chat clears once it has left.
        shell.showPanel(false, animated: byUser) { [weak card] in card?.reset() }
        looseChat = nil
        historyShown = false
        placeAsk()
        if focused { leavePanel() }
        keepPanels()
    }

    // One ask shows in one place, so the chat that asked takes it while the user can see that chat and the page's prompt takes it otherwise.
    func placeAsk(fades: Bool = false) {
        let ask = app.waitingAsk?.ask
        let inChat = ask != nil && shell?.panelShown == true && answerCard?.run == ask?.run
        answerCard?.showAsk(inChat ? ask : nil, fades: fades)
        permissionPrompt?.show(claude: inChat ? nil : ask)
    }

    // The chat's row and the Ask Claude button say a chat needs the user, so they redraw when an ask starts or ends.
    func askChanged(fresh: Bool = false) {
        placeAsk(fades: fresh)
        refreshPanel()
        refreshAskButton()
    }

    // nil means nobody answered, which the waiting call reports as not answered.
    func answerAsk(_ allowed: Bool?) {
        guard let waiting = app.waitingAsk else { return }
        app.waitingAsk = nil
        askChanged()
        waiting.answer(allowed)
    }

    // A chat that stopped can't hear the answer, so its ask goes with it.
    func dropStoppedAsk() {
        guard let name = app.waitingAsk?.ask.run, runs.run(name)?.model.state != .running else { return }
        answerAsk(nil)
    }

    func followUp(_ name: String, text: String) {
        deliver(name, send: { [weak self] lend, lent, reads, move in
            self?.runs.followUp(name, text: text, lend: lend, lent: lent, reads: reads, move: move) ?? false
        }, sent: { [weak self] in self?.window?.makeFirstResponder(self?.answerCard?.text) })
    }

    // A reply goes to the chat's own tab. A chat whose tab closed goes on with the shown page, and the chat moves there with its Space.
    // A tab in a Space that hasn't opened this launch shows first, so its page is there to lend.
    func deliver(_ name: String, shown: Bool = false, send: @escaping (String?, Bool, [ClaudeRuns.Read], ClaudeRuns.Move?) -> Bool,
                         sent: @escaping () -> Void) {
        guard let run = runs.run(name) else { return NSSound.beep() }
        var tabs = originSpace(run).flatMap { spaceTabs[$0] }
        var held = run.tabs
        var move: ClaudeRuns.Move?
        let lend: (lend: String?, lent: Bool)
        switch FollowUpRoute.of(tabOpen: originOpen(run), lendable: originLoaded(run), pageShown: page != nil, alreadyShown: shown) {
        case .origin:
            guard let own = lendOrigin(run) else { return NSSound.beep() }
            lend = own
        case .showFirst:
            return showFirst(name) { [weak self] in self?.deliver(name, shown: true, send: send, sent: sent) }
        case .shown:
            guard let front = front, let tab = front.tabs.list.tab(front.id) else { return NSSound.beep() }
            tabs = front.tabs
            held = run.tabs.filter { $0.tab != front.id }
            move = (ClaudeRuns.Origin(tab: front.id, space: front.tabs.space.id, title: tab.label, site: URL(string: tab.url)?.host()), front.tabs.space)
            lend = lendShown()
        case .none:
            return NSSound.beep()
        }
        let reads = lendReads(held, in: tabs)
        guard send(lend.lend, lend.lent, reads, move) else {
            if lend.lent, let name = lend.lend { agents.lends.unlend(name, reason: .run) }
            endReads(reads)
            return NSSound.beep()
        }
        if move != nil, looseChat == name {
            looseChat = nil
            refreshPanel()
        }
        sent()
    }

    func showFirst(_ name: String, then: @escaping () -> Void) {
        guard let run = runs.run(name) else { return NSSound.beep() }
        Task {
            await showOrigin(run)
            guard runs.run(name) === run, run.origin?.tab == shownTab else { return NSSound.beep() }
            attach(run)
            then()
        }
    }

    // A replay is a new chat with no tab, so it opens as a loose chat in the panel.
    func toggleHandoff(_ name: String) {
        guard let id = runs.run(name)?.script, let script = runs.savedScripts.first(where: { $0.id == id }) else { return NSSound.beep() }
        runs.setHandoff(script: id, on: !script.handoff)
    }

    func setRepeat(_ name: String, _ every: ScriptRepeat?) {
        guard let id = runs.run(name)?.script, runs.savedScripts.contains(where: { $0.id == id }) else { return NSSound.beep() }
        runs.setRepeat(script: id, every: every, now: Date())
        armRepeats()
    }

    func setRepeatTime(_ name: String, _ minutes: Int) {
        guard let id = runs.run(name)?.script, runs.savedScripts.contains(where: { $0.id == id }) else { return NSSound.beep() }
        runs.setRepeatTime(script: id, at: minutes, now: Date())
        armRepeats()
    }

    // One timer waits for the soonest due script on the wall clock, so a turn that passes while the Mac sleeps fires at wake.
    func armRepeats() {
        app.repeatTimer?.cancel()
        app.repeatTimer = nil
        guard app.ready, let next = ScriptRepeat.next(runs.savedScripts, hour: options.hour) else { return }
        let timer = DispatchWorkItem { [weak self] in self?.runDueScripts(Date()) }
        app.repeatTimer = timer
        DispatchQueue.main.asyncAfter(wallDeadline: .now() + max(0, next.timeIntervalSinceNow), execute: timer)
    }

    // A repeat runs like Run as Script but leaves the panel alone, since the user didn't ask for it just now.
    func runDueScripts(_ now: Date) {
        let running = Set(runs.all.filter(\.busy).compactMap(\.script))
        for due in ScriptRepeat.due(runs.savedScripts, running: running, now: now, hour: options.hour) {
            runs.markRan(script: due.id, at: due.ran)
            if due.skipped {
                Log.line("script \(due.id) is still running, so its repeat skips a turn")
                continue
            }
            guard let entry = runs.savedScripts.first(where: { $0.id == due.id }),
                  let space = spaces.list.first(where: { $0.id == entry.space }) else {
                Log.line("script \(due.id) has no Space to run in, so it didn't repeat")
                continue
            }
            guard let name = runs.repeatScript(due.id, space: space) else {
                Log.line("script \(due.id) no longer reads, so it didn't repeat")
                continue
            }
            // The repeat emptied the chat's recording folder, so a recording still open on it would show missing pictures.
            if recordingView?.run == name { closeRecording() }
        }
        armRepeats()
    }

    func runScript(_ name: String) {
        guard let run = runs.run(name), let script = run.script else { return NSSound.beep() }
        replay(script, in: run.space)
    }

    // A script replays in the Space it was recorded in, since that Space holds the sign-ins its pages need.
    func replay(_ script: String, in spaceID: String) {
        guard let space = spaces.list.first(where: { $0.id == spaceID }), let replay = runs.replay(script: script, space: space) else {
            return NSSound.beep()
        }
        openAnswer(replay)
    }

    func retry(_ name: String) {
        deliver(name, send: { [weak self] lend, lent, reads, move in
            self?.runs.retry(name, lend: lend, lent: lent, reads: reads, move: move) ?? false
        }, sent: { [weak self] in
            if self?.answerCard?.run == name { self?.window?.makeFirstResponder(self?.answerCard?.text) }
        })
    }

    // NSWorkspace would open the default browser, so an answer's link opens here.
    func openFromAnswer(_ url: URL) {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return NSSound.beep() }
        openInNewTab(url.absoluteString)
    }
}
