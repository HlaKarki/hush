import AppKit
import HushCore

extension BrowserWindow {
    func openCommandBar() {
        guard let bar = commandBar, current != nil else { return }
        // The bar takes the keys, so an open downloads panel or history dropdown would leave Escape with two things to close.
        shell?.sidebar.showDownloads(false)
        app.closeHistory(focus: false)
        if bar.isHidden {
            bar.reset()
            listBarCommands()
            let folder = spaces.list.first { $0.id == current?.space.id }?.profile
            barSites = folder.flatMap { engine.profiles[$0] }?.siteSearches() ?? []
            suggest("", preventInline: false)
        }
        bar.isHidden = false
        if let note = app.emptyCard, !note.isHidden {
            note.isHidden = true
            noteUnderBar = true
        }
        bar.needsLayout = true
        window?.makeFirstResponder(bar.field)
        bar.field.currentEditor()?.selectAll(nil)
    }

    // The answer card is built at its first open, so it takes the tint there when it isn't built yet.
    func tintPanels(_ tint: NSColor, blend: ShellView.Blend? = nil) {
        commandBar?.panel.tint(tint, blend: blend, name: "bar")
        commandBar?.actionPanel.box.tint(tint, blend: blend, name: "actions")
        cardLater?.made?.panel.tint(tint, blend: blend, name: "card")
    }

    func closeCommandBar(keep: Bool = false) {
        guard let bar = commandBar, !bar.isHidden else { return }
        // The Add Split View bar's text picks a tab and a folder's bar fills that folder, so neither stands in for a new tab bar's text.
        if barJob == .tab {
            let kept = bar.kept
            keptBar = keep && (!kept.text.isEmpty || kept.site != nil) ? kept : nil
        }
        bar.isHidden = true
        if noteUnderBar, page == nil { showEmptyNote() }
        noteUnderBar = false
        bar.reset()
        barJob = .tab
        barCommands = []
        barPages = [:]
        barClosed = []
        barSites = []
        bar.field.placeholderString = CommandBar.placeholder
        if page != nil {
            app.focusPage()
        } else if let field = addressField {
            window?.makeFirstResponder(field)
        }
    }

    // The typed row shows at once, so Return never waits on the engine.
    func suggest(_ text: String, preventInline: Bool) {
        guard let bar = commandBar, let browser = current?.browser else { return }
        // The chat's bar picks one of this Space's tabs, so it asks the engine for nothing.
        if barJob == .chat {
            bar.show(app.chatTabGroup().map { CommandRows.pick(text: text, from: $0, detail: "Add to chat") } ?? [], for: text)
            bar.answered = text
            return
        }
        let groups = openTabGroups()
        // Add Split View's bar picks a tab and a folder's bar opens a page, so neither lists commands.
        let commands = barJob == .tab ? barCommands.map(\.command) : []
        let scripts = barJob == .tab ? runs.savedScripts : []
        if let site = bar.site {
            bar.show(CommandRows.site(text, on: site, suggestions: []), for: text)
            guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
            // Answers for older text drop on their own, but the same text can come back after the user leaves the site.
            bar.answered = nil
            browser.suggest(text, keyword: site.keyword, preventInline: true) { [weak bar] matches, final in
                guard let bar, bar.site == site else { return }
                bar.show(CommandRows.site(text, on: site, suggestions: matches), for: text)
                if final { bar.markAnswered(text) }
            }
            return
        }
        if text.trimmingCharacters(in: .whitespaces).isEmpty {
            bar.show(CommandRows.recent(tabs: barFolder == nil ? recentTabGroup() : nil, closed: barJob == .tab ? barClosed : []),
                     tiles: barJob == .tab ? emptyCardTiles() : [], for: text)
            return
        }
        let site = SiteSearch.match(text, in: barSites)
        let ask = barFolder == nil && runs.available
        let here = current?.space.id
        bar.show(CommandRows.build(text: text, suggestions: [], tabs: groups, commands: commands, scripts: scripts, site: site,
                                   ask: ask, here: here), for: text)
        bar.answered = nil
        browser.suggest(text, preventInline: preventInline) { [weak bar] matches, final in
            guard let bar, bar.site == nil else { return }
            bar.show(CommandRows.build(text: text, suggestions: matches, tabs: groups, commands: commands, scripts: scripts,
                                       site: site, ask: ask, here: here), for: text)
            if final { bar.markAnswered(text) }
        }
    }

    func listBarCommands() {
        let closed = current?.recentlyClosed(AppController.recentlyClosedRows) ?? []
        let tabs = closed + (current?.archived(AppController.archivedRows) ?? [])
        let urls = Dictionary(tabs.map { ($0.id, $0.url) }, uniquingKeysWith: { first, _ in first })
        barPages = [:]
        var byTab: [String: Command] = [:]
        barCommands = (NSApp.mainMenu.map(MenuCommands.list) ?? []).map { entry in
            guard let id = entry.item.representedObject as? String, let url = urls[id] else { return entry }
            var command = entry.command
            command.deletable = true
            command.url = url
            barPages[command.id] = url
            byTab[id] = byTab[id] ?? command
            return MenuCommands.Entry(command: command, item: entry.item)
        }
        barClosed = closed.compactMap { byTab[$0.id] }
    }

    // Most recent first, leaving out the tab already showing, or the split's own tabs when the bar adds to Split View.
    func recentTabGroup() -> TabGroup? {
        guard let current else { return nil }
        return app.tabGroup(skipping: Set(splitAnchor.map { current.list.split(of: $0) ?? [$0] } ?? [app.front?.id].compactMap { $0 }))
    }

    // A removed row forgets its page, so the page's other rows go too and none of them comes back on the next keystroke.
    func removeSuggestion(_ row: CommandRow) {
        if case .script(let id) = row.action {
            commandBar?.hide(runs.removeScript(id).map { .script($0) })
            return
        }
        guard let current else { return }
        let url: String
        switch row.action {
        case .open(let spec): url = spec
        case .command(let id):
            guard let page = barPages[id] else { return }
            url = page
        default: return
        }
        let history = current.browser.deleteSuggestion(url: url)
        if !history, case .open = row.action { Log.line("FAIL no engine match to remove for a \(row.kind.rawValue) row") }
        let tabs = current.forget(url: url)
        let commands = barPages.filter { $0.value == url }.map(\.key)
        barCommands.removeAll { commands.contains($0.command.id) }
        barClosed.removeAll { commands.contains($0.id) }
        commands.forEach { barPages[$0] = nil }
        commandBar?.hide([.open(url)] + commands.map { .command($0) })
        Log.line("suggestion removed (\(row.kind.rawValue)), \(tabs) tabs forgotten")
    }

    func barActions(_ row: CommandRow) -> [CommandAction] {
        CommandAction.list(for: row, splitBlock: barSplitBlock(row), canCopy: row.kind != .search && barLink(row) != nil,
                           choose: barJob == .chat ? "Add to Chat" : nil)
    }

    func barAction(_ kind: CommandAction.Kind, _ row: CommandRow) {
        switch kind {
        case .split:
            if let reason = barSplitBlock(row) {
                toast?.show(reason, .note)
                return
            }
            guard let current, let active = current.list.active else { return }
            closeCommandBar()
            addToSplit(row.action, anchor: active, in: current)
        case .copy:
            guard let link = barLink(row) else {
                toast?.show("This row has no link to copy", .note)
                return
            }
            closeCommandBar()
            app.copy(url: link)
        case .jump:
            guard case .tab(let space, let id) = row.action else { return }
            closeCommandBar()
            Task { await showTab(id, in: space) }
        case .choose, .remove:
            break
        }
    }

    func barLink(_ row: CommandRow) -> String? {
        switch row.action {
        case .open(let url): url
        case .tab(let space, let id): app.tabList(of: space)?.tab(id)?.url
        case .command(let id): barPages[id]
        case .site, .ask, .script: nil
        }
    }

    // Why the row can't open in Split View beside the shown tab, or nil when it can.
    func barSplitBlock(_ row: CommandRow) -> String? {
        if splitAnchor != nil { return "This bar already adds to Split View" }
        if barFolder != nil { return "This bar opens a tab in a folder" }
        if barJob == .chat { return "This bar adds a tab to the chat" }
        switch row.action {
        case .command, .site, .ask, .script: return "Only pages and tabs open in Split View"
        case .open, .tab: break
        }
        guard let current, let active = current.list.active else { return "Split View needs a tab open beside it" }
        var tab: String?
        if case .tab(_, let id) = row.action { tab = id }
        if let refusal = splitRefusal(adding: tab, beside: active, in: current) { return refusal }
        guard case .tab(let space, let id) = row.action else { return nil }
        if space != current.space.id { return "Split View takes tabs from this Space only" }
        if current.list.split(of: active)?.contains(id) == true { return "That tab is already in Split View" }
        return nil
    }

    // Why a tab can't join the split beside the anchor, or nil when it can. A tab already in that split never fills it.
    func splitRefusal(adding id: String?, beside anchor: String, in tabs: SpaceTabs) -> String? {
        let list = tabs.list
        if guest != nil || list.isFavorite(anchor) { return "Favorites stay out of Split View" }
        let members = list.split(of: anchor) ?? [anchor]
        if members.count >= TabList.splitLimit, id.map(members.contains) != true { return "Split View holds up to \(TabList.splitLimit) tabs" }
        if let id, list.isFavorite(id) { return "Favorites stay out of Split View" }
        return nil
    }

    // The current Space's tabs come first, and the tab already showing is left out. A split takes only this Space's tabs.
    func openTabGroups() -> [TabGroup] {
        guard let current else { return [] }
        // SpaceTabs keeps the Space as it was on its first open, so the name comes from the list in case of a rename.
        let shown = spaces.list.first { $0.id == current.space.id } ?? current.space
        // A folder's bar opens a new page, so it lists no tabs.
        if barFolder != nil { return [] }
        if let anchor = splitAnchor {
            let members = current.list.split(of: anchor) ?? [anchor]
            return [TabGroup(space: shown.id, name: shown.name, tabs: current.list.order.filter { !members.contains($0.id) })]
        }
        let ordered = [shown] + spaces.list.filter { $0.id != current.space.id }
        return ordered.map { space in
            let list = app.tabList(of: space.id) ?? TabList()
            let tabs = list.order.filter { $0.id != app.front?.id }
            return TabGroup(space: space.id, name: space.name, tabs: tabs)
        }
    }

    func pageIcon(_ spec: String, _ done: @escaping (NSImage) -> Void) {
        if let icon = commandIcons[spec] { return done(icon) }
        if iconWaiters[spec] != nil {
            iconWaiters[spec]?.append(done)
            return
        }
        guard let url = URL(string: spec), let browser = current?.browser else { return }
        iconWaiters[spec] = [done]
        Task { [weak self] in
            let icon = await browser.favicon(for: url)
            guard let self else { return }
            let waiting = iconWaiters.removeValue(forKey: spec) ?? []
            guard let icon else { return }
            if commandIcons.count >= 200 { commandIcons.removeAll() }
            commandIcons[spec] = icon
            for done in waiting { done(icon) }
        }
    }

    func commandIcon(_ row: CommandRow, _ done: @escaping (NSImage) -> Void) {
        guard row.kind != .search else { return }
        let spec: String
        switch row.action {
        case .tab(let space, let id):
            if let icon = spaceTabs[space]?.icons[id] { return done(icon) }
            guard let url = app.tabList(of: space)?.tab(id)?.url else { return }
            spec = url
        case .open(let url):
            spec = url
        case .site(let keyword):
            spec = "https://\(keyword)/"
        case .command(let id):
            // Only History's closed and archived tab rows carry an image, so other commands keep their symbol.
            if let image = barCommands.first(where: { $0.command.id == id })?.item.image { done(image) }
            return
        case .ask, .script:
            return
        }
        pageIcon(spec, done)
    }

    func choose(_ row: CommandRow?, typed text: String) {
        let typed = commandBar?.site.map { CommandRows.site(text, on: $0, suggestions: []).first } ?? CommandRows.typed(text)
        guard let action = (row ?? typed)?.action else { return }
        let anchor = splitAnchor, folder = barFolder, chat = barJob == .chat
        let commands = barCommands
        closeCommandBar()
        if chat {
            // The bar lists tabs alone, so typed text that matched none adds nothing.
            guard row != nil, case .tab(_, let id) = action else { return }
            return app.addToChat(tabs: [id])
        }
        if case .ask(let job) = action { return app.ask(job) }
        if case .script(let id) = action {
            guard let script = runs.savedScripts.first(where: { $0.id == id }) else { return NSSound.beep() }
            return app.replay(id, in: script.space)
        }
        if let anchor, let current, current.list.tab(anchor) != nil {
            return addToSplit(action, anchor: anchor, in: current)
        }
        if let folder, let current {
            // The folder is this Space's, so a typed address stays here instead of going through LinkRouter.
            guard case .open(let spec) = action, let url = URL(string: spec) else { return }
            return showTab(current.openTab(url, inFolder: folder))
        }
        switch action {
        case .open(let spec):
            guard let url = URL(string: spec) else { return }
            Task { await app.openURL(url) }
        case .tab(let spaceID, let id):
            // LinkRouter could send the page back to its own Space, so another Space's tab opens here directly.
            if let row, row.elsewhere != nil, let current, let spec = barLink(row), let url = URL(string: spec) {
                return showTab(current.openTab(url))
            }
            Task { await showTab(id, in: spaceID) }
        case .command(let id):
            guard let item = commands.first(where: { $0.command.id == id })?.item else { return NSSound.beep() }
            // The next turn of the run loop runs it, so the page has focus back first.
            DispatchQueue.main.async { MenuCommands.run(item) }
        case .site, .ask, .script:
            break
        }
    }

    // A split holds one profile's pages, so a typed address stays in this Space instead of going through LinkRouter.
    func addToSplit(_ action: CommandRow.Action, anchor: String, in current: SpaceTabs) {
        let id: String
        switch action {
        case .open(let spec):
            guard let url = URL(string: spec) else { return }
            id = current.openTab(url)
        case .tab(let space, let tab):
            guard space == current.space.id else { return }
            id = tab
        case .command, .site, .ask, .script:
            return
        }
        _ = current.join(id, to: anchor)
        showTab(id)
    }

    func showTab(_ id: String, in spaceID: String) async {
        // A favorite has its tile in every Space, so it shows in place and the Space in front stays.
        if current?.space.id != spaceID, let home = app.favoriteHome(id) { return await showGuest(id, home: home) }
        if let space = spaces.find(spaceID), current?.space.id != spaceID { await app.activate(space) }
        guard let current, current.space.id == spaceID, current.list.tab(id) != nil else { return NSSound.beep() }
        showTab(id)
    }
}
