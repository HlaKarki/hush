import AppKit
import HushCore

extension BrowserWindow {
    // A tile's menu and drags reach a favorite whose Space hasn't loaded, so that Space's profile loads before the change.
    func withOwner(of id: String, _ body: @escaping (SpaceTabs) -> Void) {
        if let owner = tabs(holding: id) { return body(owner) }
        guard let home = favoriteHome(id) else { return }
        Task {
            do {
                let owner = try await tabs(for: home, startTab: false)
                if owner.list.tab(id) != nil { body(owner) }
            } catch is CancellationError {
                return
            } catch {
                Log.line("FAIL the \(home.name) profile failed to load: \(error)")
                NSSound.beep()
            }
        }
    }

    // A favorite of another Space shows in place as a guest, and any other tab belongs to the Space in front.
    func pick(_ id: String) {
        leaveClaudePage(toTab: false)
        guard let current, current.list.tab(id) == nil, let home = favoriteHome(id) else { return showTab(id) }
        Task { await showGuest(id, home: home) }
    }

    // The favorite's page runs on its own Space's profile, so only the card changes and the list, the Space bar and the color stay.
    func showGuest(_ id: String, home: Space) async {
        wantedGuest = id
        let owner: SpaceTabs
        do {
            owner = try await tabs(for: home, startTab: false)
        } catch is CancellationError {
            return
        } catch {
            Log.line("FAIL the \(home.name) profile failed to load: \(error)")
            if wantedGuest == id { NSSound.beep() }
            return
        }
        guard wantedGuest == id else { return }
        guard owner !== current else { return showTab(id) }
        guard owner.list.isFavorite(id), let next = owner.page(for: id) else { return }
        wantedGuest = nil
        guest = (owner, id)
        show(next)
        refreshSidebar()
        refreshExtensions()
        focusPage()
        Log.line("favorite \(id) of \(home.id) shows in \(current?.space.id ?? "no Space")")
    }

    // Cmd+W on a favorite from another Space drops its page there and gives the card back to the Space's own tab.
    func closeGuest() {
        guard let leaving = guest else { return }
        endLends([leaving.id], in: leaving.tabs)
        guest = nil
        page = nil
        _ = leaving.tabs.close(leaving.id)
        showTab(current?.list.active)
        refreshSidebar()
        refreshExtensions()
    }

    func showTab(_ id: String?) {
        guard let current else { return }
        // A new tab or another Space's tab takes the user away from Claude's page, so the card gives the page back first.
        // Showing the tab the user already has keeps the page, since a chat asked on it opens its own panel.
        if claudeTask != nil, id == nil || id != current.list.active { leaveClaudePage(toTab: false) }
        let leftGuest = guest != nil
        guest = nil
        wantedGuest = nil
        // The Space's own tab can already be its shown one, so no list change redraws the tile that was lit.
        defer {
            if leftGuest {
                refreshSidebar()
                refreshExtensions()
            }
        }
        guard let id, let next = current.page(for: id) else {
            current.select(nil)
            showEmpty()
            return
        }
        current.select(id)
        show(next)
        focusPage()
    }

    // A split shows every pane and focuses next. A pane that stays on screen keeps its view, sleep timer and video.
    func show(_ next: HushPage) {
        guard let stage else { return }
        var panes = guest == nil ? current.flatMap { tabs in tabs.id(of: next).map { tabs.panes(for: $0) } } ?? [] : []
        if !panes.contains(where: { $0 === next }) { panes = [next] }
        // Claude's page can cover the tab while it changes underneath, and the user sees the tab only once that page leaves.
        if claudeTask == nil, let id = (guest?.tabs ?? current)?.id(of: next) { recentTabs.visit(id) }
        if linkPeek != nil, next !== page { closePeek("tab switch", refocus: false) }
        if let zap, zap.page !== next { endZap(refocus: false) }
        if let capture, capture.page !== next { endCapture(refocus: false) }
        if boosting != nil, boostPage !== next { endBoost(refocus: false) }
        if fullScreen?.active == true, fullScreen?.page !== next { fullScreen?.end() }
        if let shown = page, shown !== next {
            shown.dialogs = nil
            closeFind(focusPage: false)
            extensionPopups?.close("tab switch")
        }
        if page !== next { looseChat = nil }
        let leaving = shownPanes.filter { old in tracked(old) && !panes.contains { $0 === old } }
        // The video floats before its page leaves the window, the way Arc does it.
        for gone in leaving where gone.canAutoPiP { gone.startPiP() }
        stage.show(panes, focused: next)
        emptyCard?.isHidden = true
        page = next
        for pane in panes {
            app.tabSleep.shown(pane)
            readWoke.remove(pane)
            if let made = readMade.first(where: { $0.value.page === pane }) {
                readMade[made.key] = nil
                app.profile(holding: made.key)?.keepInHistory(pane)
            }
            pane.wake()
        }
        for gone in leaving { app.tabSleep.hidden(gone) }
        shownPanes = panes
        clearFindOfStrips()
        refreshDrives(animated: false)
        agents.lends.userMoved()
        for pane in panes {
            pane.markVisible()
            if pane.pip?.byHush == true { pane.endPiP(stopPlayback: false) }
        }
        next.dialogs = cardDialog
        permissionPrompt?.show(for: next)
        pageChanged(next)
        followPanel()
    }

    // A closed page can still sit in shownPanes until the next show, and it must not get a sleep timer or a video.
    func tracked(_ page: HushPage) -> Bool {
        spaceTabs.values.contains { $0.id(of: page) != nil }
    }

    // SpaceTabs reports a change before AppController has picked the next page, so the panes catch up a turn later.
    func syncPanesSoon() {
        guard !panesPending else { return }
        panesPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.panesPending = false
            guard let current = self.current, let page = self.page, let id = current.id(of: page) else { return }
            let wanted = current.panes(for: id)
            guard wanted.count != self.shownPanes.count || zip(wanted, self.shownPanes).contains(where: { $0 !== $1 }) else { return }
            self.show(page)
        }
    }

    // The click goes on to the page, which takes the engine's focus itself.
    // Claude's clicks and keys go straight to the page's view, so a mouse down or a typed key that comes through the window is the user's.
    func pageTouched(_ event: NSEvent) {
        guard let window, event.window === window else { return }
        let view: NSView?
        if event.type == .keyDown {
            guard event.modifierFlags.intersection([.command, .control]).isEmpty else { return }
            view = window.firstResponder as? NSView
        } else {
            view = window.contentView?.hitTest(event.locationInWindow)
        }
        guard let view else { return }
        guard let pane = shownPanes.first(where: { view.isDescendant(of: $0.hostView) }) else { return }
        // The size bar and the margin around the frame aren't the page, so a click or a key there isn't one in it.
        if event.type == .keyDown {
            if let chrome = pane.screenChrome, view.isDescendant(of: chrome) { return }
        } else if !pane.shownFrame.contains(pane.hostView.convert(event.locationInWindow, from: nil)) {
            return
        }
        if event.type == .leftMouseDown { pageClick = (pane, event.locationInWindow, ProcessInfo.processInfo.systemUptime) }
        // Space and the arrow keys scroll a page, so only a character that draws counts as text.
        if event.type == .keyDown, let scalar = event.characters?.unicodeScalars.first, scalar.value > 0x20, scalar.value != 0x7F,
           !(0xF700...0xF8FF).contains(scalar.value) {
            pane.typed = (ProcessInfo.processInfo.systemUptime, pane.url)
        }
    }

    func refreshDrives(animated: Bool = true) {
        let shown = agents.lends.all.values.filter { lend in lend.drive.hasPill && shownPanes.contains { $0 === lend.page } }
        stage?.showDrives(shown.compactMap { lend in
            guard let page = lend.page else { return nil }
            let name = lend.name
            let look: DriveOverlay.Look = switch lend.drive {
            case .asking(let summary): .asking(summary)
            case .taken: .yours(waiting: lend.waiting)
            default: .working
            }
            return PageStage.Drive(lend: name, page: page, look: look,
                                   press: { [weak self] in self?.pressDrive(name) },
                                   stop: { [weak self] in
                                       guard let self, let run = agents.lends.all[name]?.driver else { return }
                                       runs.stop(run)
                                   },
                                   tried: { [weak self] what in self?.driveHint(name, what) })
        }, animated: animated)
    }

    // The pill's main button rejects while Claude asks for the OK, and otherwise takes the tab over or hands it back.
    private func pressDrive(_ name: String) {
        if case .asking? = agents.lends.all[name]?.drive { return agents.lends.answer(name, yes: false) }
        toggleDrive(name)
    }

    // Taking the tab over puts the keyboard in its page, as on Claude's own page.
    func toggleDrive(_ name: String) {
        agents.lends.toggle(name)
        guard let lend = agents.lends.all[name], lend.drive == .taken, let pane = lend.page,
              shownPanes.contains(where: { $0 === pane }) else { return }
        focusPane(pane)
        focusPage()
    }

    func paneClicked(_ event: NSEvent) {
        guard let window, event.window === window, let hit = window.contentView?.hitTest(event.locationInWindow),
              let pane = shownPanes.first(where: { hit.isDescendant(of: $0.hostView) }) ?? stage?.drivenPage(under: hit) else { return }
        focusPane(pane)
    }

    private func focusPane(_ pane: HushPage) {
        guard shownPanes.count > 1, pane !== page, let current, let id = current.id(of: pane) else { return }
        current.select(id)
        show(pane)
    }

    func splitTab(_ id: String) {
        guard let current, let anchor = current.list.active else { return }
        if let refusal = splitRefusal(adding: id, beside: anchor, in: current) {
            toast?.show(refusal, .note)
            return
        }
        guard current.join(id, to: anchor) else { return }
        showTab(id)
    }

    // Arc splits a tab dragged onto the page beside the pane under the pointer, on the half it's over.
    func splitDrop(_ id: String, at point: NSPoint) -> (target: String, after: Bool, frame: NSRect)? {
        guard let current, let root = splitDropView?.superview, current.list.split(of: id) == nil, !current.list.isFavorite(id) else { return nil }
        for pane in shownPanes where pane.hostView.window != nil {
            let frame = pane.hostView.convert(pane.hostView.bounds, to: nil)
            guard frame.contains(point), let target = current.id(of: pane), target != id, !current.list.isFavorite(target) else { continue }
            let after = point.x >= frame.midX
            let half = NSRect(x: after ? frame.midX : frame.minX, y: frame.minY, width: frame.width / 2, height: frame.height)
            return (target, after, root.convert(half, from: nil))
        }
        return nil
    }

    func pageDrag(_ id: String, at point: NSPoint?) {
        guard let point, let drop = splitDrop(id, at: point) else {
            splitDropView?.hide()
            return
        }
        splitDropView?.show(drop.frame, target: drop.target, after: drop.after)
    }

    func pageDrop(_ id: String, at point: NSPoint) {
        splitDropView?.hide()
        guard let current, let drop = splitDrop(id, at: point) else { return }
        if let refusal = splitRefusal(adding: id, beside: drop.target, in: current) {
            toast?.show(refusal, .note)
            return
        }
        guard current.join(id, beside: drop.target, after: drop.after) else { return }
        showTab(id)
    }

    // A Space with no tabs keeps the window, so an address typed next opens a tab in that Space.
    func showEmpty() {
        closePeek("no tab", refocus: false)
        looseChat = nil
        let leaving = shownPanes.filter(tracked)
        for gone in leaving where gone.canAutoPiP { gone.startPiP() }
        fullScreen?.end()
        closeFind(focusPage: false)
        shell?.toolbar.showZoom(nil)
        shell?.toolbar.showInsecure(false)
        shell?.toolbar.showStore(nil)
        for gone in leaving { app.tabSleep.hidden(gone) }
        shownPanes = []
        refreshDrives(animated: false)
        agents.lends.userMoved()
        page?.dialogs = nil
        permissionPrompt?.show(for: nil)
        stage?.show([], focused: nil)
        if commandBar?.isHidden == false { noteUnderBar = true } else { showEmptyNote() }
        page = nil
        addressField?.stringValue = ""
        syncedAddress = ""
        window?.title = isPrivate ? "Private" : "Hush"
        updateNavButtons()
        followPanel()
        if let field = addressField { window?.makeFirstResponder(field) }
    }

    func pageOpened(_ opened: HushPage, in tabs: SpaceTabs, foreground: Bool, opener: HushPage?, opening: PageOpening) {
        if opening == .peek { return openPeek(opened, from: opener, in: tabs) }
        // The user opens a favorite's link in the Space the user is in, so a Space on the favorite's profile takes the page itself.
        if opening == .tab, tabs === guest?.tabs, opener != nil, opener === page {
            let home = keeper(of: opened, from: tabs)
            if home !== tabs { return pageOpened(opened, in: home, foreground: foreground, opener: opener, opening: opening) }
        }
        // A link the user sent to the background lands while the user reads the page, so its row fades in, or a toast says where it went when the row is out of sight.
        let behind = !foreground && opening == .tab && tabs === current && opener != nil && opener === page
        let sidebarShows = shell.map { $0.sidebarShown || $0.sidebarPeeking } ?? false
        var id = ""
        if behind, sidebarShows, let list = shell?.sidebar.list {
            list.gliding(.open) { id = tabs.adopt(opened, openedBy: opener) }
        } else {
            id = tabs.adopt(opened, openedBy: opener)
        }
        if opening == .split, let anchor = opener.flatMap(tabs.id(of:)), !tabs.join(id, to: anchor) {
            Log.line("a Split View link opened as a plain tab")
        }
        if behind, !sidebarShows || shell?.sidebar.list.inSight(id) != true {
            let space = tabs.space.id
            toast?.show("Opened in a new tab", .opened, action: "Show") { [weak self] in
                Task { await self?.showTab(id, in: space) }
            }
        }
        // A favorite from another Space opens its links on its own profile, so the new tab lands in that Space's list.
        let fromGuest = tabs === guest?.tabs && opener != nil && opener === page
        if fromGuest, !foreground, opening == .tab {
            let space = tabs.space
            toast?.show("Opened in \(space.name)", .moved, action: "Show") { [weak self] in
                Task { await self?.showTab(id, in: space.id) }
            }
        }
        guard foreground else { return }
        tabs.select(id)
        if fromGuest { Task { await activate(tabs.space) } }
        guard tabs === current else { return }
        // A favorite's link that joined this Space leaves the favorite behind, so showTab ends the guest.
        if guest != nil { return showTab(id) }
        show(opened)
        focusPage()
    }

    // The Space in front when it runs on the guest's profile, which then holds the page, and the guest's own Space otherwise.
    func keeper(of opened: HushPage, from tabs: SpaceTabs) -> SpaceTabs {
        guard let current, current !== tabs, current.browser.profile === tabs.browser.profile else { return tabs }
        current.browser.take(opened, from: tabs.browser)
        Log.line("a favorite's page opened in \(current.space.id), which shares \(tabs.space.id)'s profile")
        return current
    }

    func endLends(_ ids: some Sequence<String>, in tabs: SpaceTabs) {
        for id in ids { if let closing = tabs.pages[id] { agents.lends.pageClosed(closing) } }
    }

    func pageClosed(_ closed: HushPage, in tabs: SpaceTabs) {
        if closed === linkPeek?.page { return closePeek("page closed", dropPage: false) }
        if !tabs.quitting { agents.lends.pageClosed(closed) }
        let wasGuest = tabs === guest?.tabs && closed === page
        var closing: (next: String?, wasActive: Bool)?
        glideRows(in: tabs, as: .close) { closing = tabs.pageClosed(closed) }
        guard let outcome = closing else { return }
        if wasGuest {
            page = nil
            return showTab(current?.list.active)
        }
        // The Space's own shown tab sits behind a favorite from another Space, so its close leaves the card alone.
        guard outcome.wasActive, tabs === current, guest == nil else { return }
        if closed === page { page = nil }
        showTab(outcome.next)
    }

    // A Space the user hasn't opened this launch keeps its tabs in tabs.json only, so Claude's edit changes the saved list and loads no profile.
    func editSaved(_ id: String, _ body: (inout TabList) -> Void) {
        assert(!isPrivate, "a private window loads a Space before it edits its list")
        var list = app.tabsFile.spaces[id] ?? TabList()
        let before = list
        body(&list)
        app.tabsFile.spaces[id] = list
        scheduleSave()
        if !before.sameShelf(as: list) { app.shareShelf(id, list: list.shared, from: self) }
    }

    func takeShared(_ shared: TabList, in space: String) {
        guard let tabs = spaceTabs[space] else { return }
        let outcome = tabs.takeShared(shared)
        guard outcome.wasActive, tabs === current, guest == nil else { return }
        shownTabRemoved(outcome.next)
    }

    func shownTabRemoved(_ next: String?) {
        guard guest == nil else { return }
        page = nil
        showTab(next)
    }

    func closeTab(_ id: String, showing chosen: String? = nil) {
        guard let current else { return }
        let wasActive = current.list.active == id
        endLends([id], in: current)
        glideRows(in: current, as: .close) {
            let next = current.close(id, showing: chosen)
            if wasActive, guest == nil { showAfterClose(next) }
        }
    }

    func emptyCardTiles() -> [EmptyCard.Tile] {
        sidebarBuilder.favoriteRows().map { EmptyCard.Tile(id: $0.id, title: $0.title, icon: $0.icon) }
    }

    func showEmptyNote() {
        guard let current, let card = emptyLater?.view else { return }
        let tiles = emptyCardTiles()
        let recent = EmptyTab.recent(closed: current.recentlyClosed(SpaceTabs.closedLimit), archived: current.archived(SpaceTabs.archiveLimit))
        let tint = SpaceColor.mark(spaceColor(current.space.id), in: card.effectiveAppearance)
        card.show(EmptyCard.Content(tiles: tiles, recent: recent), tint: tint)
    }

    // With no open tab left the bar opens over the empty window, so what the user types next goes straight to a new tab.
    func showAfterClose(_ next: String?) {
        page = nil
        showTab(next)
        if next == nil { openCommandBar() }
    }

    // The engine holds a close while sendEvent runs and then can't restore the page, so the close waits for the event to end.
    func closeAfterEvent(_ id: String, showing chosen: String? = nil) {
        DispatchQueue.main.async { [weak self] in
            self?.askShownFirst([id]) { [weak self] in
                guard let self else { return }
                if guest?.id == id { return closeGuest() }
                if current?.list.tab(id) != nil { return closeTab(id, showing: chosen) }
                // A tile of another Space that isn't showing closes there, which only drops its page.
                guard let owner = tabs(holding: id) else { return }
                endLends([id], in: owner)
                _ = owner.close(id)
            }
        }
    }

    // The engine asks Leave this page? only for the tab the user sees, so a close that takes the shown tab asks its page first.
    func askShownFirst(_ ids: [String], then close: @escaping () -> Void) {
        guard let front = front, ids.contains(front.id), let page = front.tabs.pages[front.id] else { return close() }
        page.askToClose { leave in if leave { close() } }
    }

    // A pinned tab with no page has nothing to close, so its row's x takes it out of the sidebar and the toast offers it back.
    func removePinned(_ id: String) {
        guard let current, current.list.isPinned(id), !current.list.isFavorite(id), current.pages[id] == nil,
              let tab = current.list.tab(id) else { return }
        let remove = { _ = current.remove([id], folders: []) }
        if let rows = shell?.sidebar.list { rows.gliding(.close, remove) } else { remove() }
        // Undo puts the tab back as it was, without a page, so it never takes over the window.
        toast?.show("Removed \(tab.rowTitle)", .removed, action: "Undo") { [weak self, weak current] in
            guard let self, let current else { return }
            toast?.hide()
            Task { _ = await current.reopen(id) }
        }
    }

    // The folder's tabs stay pinned where it was, so Undo only has to wrap them again.
    func separateFolder(_ id: String) {
        guard let current, let folder = current.list.folder(id), !folder.tabs.isEmpty else { return }
        var was: FolderPlace?
        glideRows { was = current.separateFolder(id) }
        guard let was else { return }
        let count = folder.tabs.count
        toast?.show("Separated \(count == 1 ? "1 tab" : "\(count) tabs") from \(folder.name)", .moved, action: "Undo") { [weak self, weak current] in
            guard let self, let current else { return }
            toast?.hide()
            glideRows(in: current) { current.gather(was) }
        }
    }

    // The engine holds a close while sendEvent runs, so the folder's pages close on the next turn as a single close does.
    func deleteFolder(_ id: String) {
        DispatchQueue.main.async { [weak self] in
            guard let folder = self?.current?.list.folder(id) else { return }
            self?.askShownFirst(folder.tabs.map(\.id)) { [weak self] in self?.deleteFolderNow(id) }
        }
    }

    func deleteFolderNow(_ id: String) {
        guard let current, let folder = current.list.folder(id) else { return }
        endLends(folder.tabs.map(\.id), in: current)
        let shown = current.list.active
        var outcome: (was: FolderPlace, next: String?, wasActive: Bool)?
        glideRows { outcome = current.deleteFolder(id) }
        guard let outcome else { return }
        if outcome.wasActive, guest == nil { showAfterClose(outcome.next) }
        let count = folder.tabs.count
        let tabs = count == 0 ? "" : count == 1 ? " and 1 tab" : " and \(count) tabs"
        // Undo puts the tabs back as they were, without pages, and shows the one that was shown.
        toast?.show("Deleted \(folder.name)\(tabs)", .removed, action: "Undo") { [weak self, weak current] in
            guard let self, let current else { return }
            toast?.hide()
            var back: [String] = []
            glideRows(in: current) { back = current.undelete(outcome.was) }
            if outcome.wasActive, let shown, back.contains(shown), current === self.current, guest == nil { showTab(shown) }
        }
    }

    // Another Space's rows aren't in the sidebar, so a change there has nothing to glide.
    func glideRows(in tabs: SpaceTabs? = nil, as shift: TabListView.Shift = .move, _ change: () -> Void) {
        if let rows = shell?.sidebar.list, tabs == nil || tabs === current { rows.gliding(shift, change) } else { change() }
    }

    // Bottom up so Cmd+Shift+T brings the nearest back first. The source takes over from a shown tab, so none in between wakes.
    func closeTabs(below id: String) {
        guard let below = current?.list.below(id) else { return }
        askShownFirst(below) { [weak self] in
            guard let self, let current else { return }
            for below in current.list.below(id).reversed() {
                closeTab(below, showing: current.list.active == below ? id : nil)
            }
        }
    }

    func goHome(_ id: String) {
        // The hint sits on the page, so the tab shows first.
        if let lend = agents.lends.lend(forTab: id), lend.drive == .driving {
            if !shownPanes.contains(where: { $0 === lend.page }) { pick(id) }
            return driveHint(lend.name, "back to its pinned URL")
        }
        withOwner(of: id) { [weak self] owner in
            guard let self else { return }
            // goHome reloads the page in place only for its Space's shown tab, so a guest's page loads its home here.
            if guest?.id == id, let page, let home = owner.list.tab(id)?.home.flatMap(URL.init(string:)) { return page.load(home) }
            if owner.list.active != id { endLends([id], in: owner) }
            owner.goHome(id)
        }
    }

    @objc func clearOpenTabs(_ sender: Any?) { clearOpen(swept: false) }

    // The page's answer can come on a later turn, so the Clear button's sweep and glide wrap the close itself, and a Space the user left keeps its tabs.
    func clearOpen(swept: Bool) {
        guard let tabs = current, !tabs.list.open.isEmpty else { return }
        askShownFirst(tabs.list.open.map(\.id)) { [weak self] in
            guard let self, tabs === current else { return }
            if swept, let rows = shell?.sidebar.list { rows.clearing { self.clearOpenTabsNow() } } else { clearOpenTabsNow() }
        }
    }

    func clearOpenTabsNow() {
        guard let current, !current.list.open.isEmpty else { return }
        endLends(current.list.open.map(\.id), in: current)
        let shown = current.list.active
        let outcome = current.clearOpen()
        if outcome.wasActive, guest == nil { showAfterClose(outcome.next) }
        let count = outcome.cleared.count
        toast?.show(count == 1 ? "Closed 1 tab" : "Closed \(count) tabs", .removed, action: "Undo") { [weak self, weak current] in
            guard let self, let current else { return }
            undoClear(outcome.cleared, in: current, shown: outcome.wasActive ? shown : nil)
        }
    }

    // The engine holds a close while sendEvent runs, so the group closes on the next turn as a single close does.
    func closeSelection(_ ids: [String]) {
        shell?.sidebar.list.dropPicks()
        DispatchQueue.main.async { [weak self] in
            self?.askShownFirst(ids) { [weak self] in self?.closeSelectionNow(ids) }
        }
    }

    func closeSelectionNow(_ ids: [String]) {
        guard let current else { return }
        endLends(ids, in: current)
        let shown = current.list.active
        var outcome: (next: String?, wasActive: Bool, closed: [String]) = (nil, false, [])
        glideRows(in: current, as: .close) {
            outcome = current.close(ids)
            if outcome.wasActive, guest == nil { self.showAfterClose(outcome.next) }
        }
        toast?.show(ids.count == 1 ? "Closed 1 tab" : "Closed \(ids.count) tabs", .removed, action: "Undo") { [weak self, weak current] in
            guard let self, let current else { return }
            undoClear(outcome.closed, in: current, shown: outcome.wasActive ? shown : nil)
        }
    }

    // Top first is the order Cmd+Shift+T uses, so each tab lands back at its old place.
    func undoClear(_ ids: [String], in tabs: SpaceTabs, shown: String?) {
        toast?.hide()
        Task {
            var back: [String] = []
            for id in ids { if let id = await tabs.reopen(id) { back.append(id) } }
            if let shown, back.contains(shown), tabs === current { showTab(shown) }
        }
    }

    func moveTab(_ id: String, to spaceID: String) async { await moveTabs([id], to: spaceID) }

    func moveTabs(_ ids: [String], to spaceID: String) async {
        guard let source = current, spaceID != source.space.id, let space = spaces.find(spaceID) else { return }
        let moving = source.list.order.filter { ids.contains($0.id) }
        guard !moving.isEmpty else { return }
        let placing = moving.map { ($0, source.list.isPinned($0.id)) }
        await carry(moving, from: source, to: space, place: { list in for (tab, pin) in placing { list.place(tab, pinned: pin) } },
                    release: { source.release(moving.map(\.id)) })
        if moving.count == 1 {
            showMoved(moving[0].url, to: space)
        } else {
            toast?.show("Moved \(moving.count) tabs to \(space.name)", .moved)
        }
        scheduleSave()
    }

    func moveFolder(_ id: String, to spaceID: String) async {
        guard let source = current, spaceID != source.space.id, let space = spaces.find(spaceID), let folder = source.list.folder(id) else { return }
        await carry(folder.tabs, from: source, to: space, place: { $0.placeFolder(folder) }, release: { source.releaseFolder(id) })
        toast?.show("Moved \(folder.name) to \(space.name)", .moved)
        scheduleSave()
    }

    // The tabs join the other Space before they leave this one, so a switch that waits on a profile never shows a
    // closed page.
    func carry(_ moving: [Tab], from source: SpaceTabs, to space: Space, place: (inout TabList) -> Void, release: () -> String?) async {
        let shown = source.list.active
        let follow = guest == nil && moving.contains { $0.id == shown }
        // A Space on the same profile can hold the page itself, so the tab keeps its history, scroll, typed text and lend.
        let sibling = spaces.find(space.id)?.profile.map { engine.profiles[$0] === source.browser.profile } ?? false
        var target = spaceTabs[space.id]
        if target == nil, sibling || isPrivate { target = try? await tabs(for: space, startTab: false) }
        if target == nil || !isOpen, isPrivate { return }
        let kept = sibling && target != nil ? source.handOver(moving.map(\.id)) : [:]
        if let target {
            target.edit(place)
            for (id, page) in kept {
                target.receive(page, as: id, from: source.browser)
                agents.lends.pageMoved(page, to: space.id)
            }
            if follow, let shown { target.select(shown) }
            if !kept.isEmpty { Log.line("\(kept.count) of \(moving.count) moved tabs kept their pages in \(space.id)") }
        } else {
            editSaved(space.id) {
                place(&$0)
                if follow { $0.active = shown }
            }
        }
        endLends(moving.map(\.id), in: source)
        if follow { await activate(space) }
        let next = release()
        if follow, current === source {
            page = nil
            showTab(next)
        }
    }

    // Each tab stays in its own Space's list, so a drop among the tiles records the window's order and lines that Space's favorites up with it.
    func placeFavorite(_ id: String, at index: Int) {
        guard let home = favoriteHome(id) ?? current.flatMap({ $0.list.tab(id) == nil ? nil : $0.space }) else { return }
        if isPrivate, spaceTabs[home.id] == nil {
            Task { [weak self] in
                guard (try? await self?.tabs(for: home, startTab: false)) != nil, self?.isOpen == true else { return }
                self?.placeFavorite(id, at: index)
            }
            return
        }
        let order = WindowFavorites.placing(id, at: index, in: favoriteTiles.map(\.id))
        app.setFavoriteOrder(order, from: self)
        let own = Set(tabList(of: home.id)?.favorites.map(\.id) ?? [])
        let place = TabPlace.favorite(WindowFavorites.place(of: id, in: order, among: own))
        var redrawn = false
        if let owner = spaceTabs[home.id] {
            redrawn = owner.move(id, to: place) && owner === current
        } else {
            editSaved(home.id) { _ = $0.move(id, to: place) }
        }
        // The sidebar glides once for each redraw inside a move, so a move the Space in front already redrew isn't drawn again.
        if !redrawn { refreshSidebar() }
        scheduleSave()
    }

    func move(_ id: String, to place: TabPlace) {
        if case .favorite(let index) = place { return placeFavorite(id, at: index) }
        guard let current else { return }
        if current.list.tab(id) != nil {
            current.move(id, to: place)
            return
        }
        // The drop names a place in this Space's list, and the tab belongs to another, so it pins first there.
        guard let home = favoriteHome(id) else { return }
        withOwner(of: id) { [weak self] owner in
            owner.move(id, to: .pinned(folder: nil, index: 0))
            // Another Space's change redraws a moment later, so the tile leaves now while the move still glides.
            self?.refreshSidebar()
            self?.toast?.show("Pinned in \(home.name)", .pinned, action: "Show") { [weak self] in
                Task { await self?.showTab(id, in: home.id) }
            }
        }
    }

    // A favorite keeps its tile and its place when it moves, so only its profile changes and Hush stays on the Space in front.
    func moveFavorite(_ id: String, from source: SpaceTabs, toSpace spaceID: String) {
        guard spaceID != source.space.id, let space = spaces.find(spaceID), let tab = source.list.tab(id) else { return }
        if isPrivate, spaceTabs[spaceID] == nil {
            Task { [weak self, weak source] in
                guard let source, (try? await self?.tabs(for: space, startTab: false)) != nil, self?.isOpen == true else { return }
                self?.moveFavorite(id, from: source, toSpace: spaceID)
            }
            return
        }
        let order = favoriteTiles.map(\.id)
        let shown = front?.id == id
        endLends([id], in: source)
        let place = { (list: inout TabList) in
            list.place(tab, pinned: true)
            let own = Set(list.favorites.map(\.id))
            _ = list.move(id, to: .favorite(WindowFavorites.place(of: id, in: order, among: own)))
        }
        if let target = spaceTabs[spaceID] { target.edit(place) } else { editSaved(spaceID, place) }
        app.setFavoriteOrder(order, from: self)
        if shown {
            guest = nil
            page = nil
        }
        _ = source.release(id)
        if shown {
            showTab(current?.list.active)
            refreshExtensions()
        }
        refreshSidebar()
        showMoved(tab.url, to: space)
        scheduleSave()
    }

    func splitSelection(_ ids: [String]) {
        shell?.sidebar.list.dropPicks()
        guard let current, let first = ids.first, current.makeSplit(ids) else { return }
        let active = current.list.active
        showTab(active.map(ids.contains) == true ? active : current.list.split(of: first)?.first)
    }

    // A moved tab's site usually belongs to its new Space, so the toast offers to send that site's links there too.
    func showMoved(_ address: String?, to space: Space) {
        guard let url = address.flatMap(URL.init(string:)), url.scheme == "http" || url.scheme == "https",
              let site = url.host().flatMap({ SiteList.parse($0).first }),
              LinkRouter.matched(url, in: spaces.list, current: space.id) != space.id else {
            toast?.show("Moved to \(space.name)", .moved)
            return
        }
        toast?.show("Moved to \(space.name)", .moved, action: "Always for \(site)") { [weak self] in
            self?.spaces.claimSite(site, for: space.id)
            self?.toast?.show("Links to \(site) open in \(space.name)", .moved)
        }
    }

    // A title that landed during the edit was held back from the row, so the row refreshes even after Escape.
    func renameTab(_ id: String, to name: String?, byKey: Bool) {
        if let name { current?.rename(id, to: name) }
        refreshSidebar()
        if byKey { focusPage() }
    }

    func newFolder(in parent: String?, at index: Int) {
        guard let current else { return }
        let id = current.newFolder(in: parent, at: index)
        shell?.sidebar.list.beginRename(folder: id)
    }

    func folderFromSelection(_ ids: [String]) {
        guard let current else { return }
        shell?.sidebar.list.dropPicks()
        guard let id = current.folderFromTabs(ids) else { return }
        shell?.sidebar.list.beginRename(folder: id)
    }

    func setFolderColor(_ id: String, _ hex: String?) {
        current?.setFolderColor(id, hex)
        refreshSidebar()
    }

    func setFolderIcon(_ id: String, _ text: String?) {
        current?.setFolderIcon(id, text)
        refreshSidebar()
    }

    func askFolderIcon(_ id: String) {
        guard let folder = current?.list.folder(id) else { return }
        let tint = folder.color.flatMap(SpaceColor.parse) ?? .secondaryLabelColor
        showAsk(Ask(title: "Icon for \(folder.name)",
                    message: "Pick an icon, or type an emoji or a letter. Control Command Space opens the emoji picker, and an empty field brings back the folder icon.",
                    field: .init(text: folder.icon ?? ""), confirm: "OK", icons: .init(tint: tint, picked: folder.icon))) { [weak self] text in
            guard let text else { return }
            self?.setFolderIcon(id, text)
        }
    }

    func renameFolder(_ id: String, to name: String?, byKey: Bool) {
        if let name { current?.renameFolder(id, to: name) }
        refreshSidebar()
        if byKey { focusPage() }
    }

    // A tile's copy joins the favorite's own Space, so Hush goes there when that isn't the Space in front.
    func duplicateTab(_ id: String) {
        withOwner(of: id) { [weak self] owner in
            guard let self, let copy = owner.duplicate(id) else { return }
            if owner === current { return showTab(copy) }
            Task { await self.showTab(copy, in: owner.space.id) }
        }
    }

    func splitCopy(_ id: String) {
        guard let current, let copy = current.duplicate(id) else { return }
        _ = current.join(copy, to: id)
        showTab(copy)
    }

    func toggleMute(tab id: String) {
        guard let page = tabs(holding: id)?.pages[id] else { return }
        page.setMuted(page.audio != .muted)
    }
}
