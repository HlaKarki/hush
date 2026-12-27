import AppKit
import HushCore

extension BrowserWindow {
    // A launch opens its first Space before the window exists, so the Space takes the window's presenters and frame once both do.
    func attach(_ made: SpaceTabs) {
        made.permissions = permissionPrompt
        made.fullScreen = fullScreen
        made.stage = stage
        if let window { made.browser.follow(window.frame) }
    }

    func tabs(holding id: String) -> SpaceTabs? {
        spaceTabs.values.first { $0.list.tab(id) != nil }
    }

    // meanwhile runs once the engine has the Space's pages to work on, so a launch builds its window during that work.
    func tabs(for space: Space, startTab: Bool = true, meanwhile: (() async -> Void)? = nil) async throws -> SpaceTabs {
        if let made = spaceTabs[space.id] { return made }
        if let first = opening[space.id] { return try await first.value }
        let task = Task { try await open(space, startTab: startTab, meanwhile: meanwhile) }
        opening[space.id] = task
        defer { opening[space.id] = nil }
        return try await task.value
    }

    func open(_ space: Space, startTab: Bool, meanwhile: (() async -> Void)?) async throws -> SpaceTabs {
        let regular = try await spaces.profile(for: space)
        // A private window can close and a Space on a shared profile can go during the load, so neither may get a profile or tabs after it.
        guard isOpen, spaces.list.contains(where: { $0.id == space.id }) else { throw CancellationError() }
        let profile = isPrivate ? try await engine.privateProfile(of: regular) : regular
        // Every Space's page shows in this window, so a browser on that window would take the pages of the others on its profile.
        let home = HomeWindow(frame: window?.frame ?? AppController.firstFrame)
        let asking = engine.makeBrowser(profile, window: home, id: isPrivate ? "hush-private-\(number)-\(space.id)" : "hush-main-\(space.id)")
        // A restore uses up the engine's record of the window, so the saved id goes whether it worked or not.
        let session = isPrivate ? nil : app.tabsFile.sessions?.removeValue(forKey: space.id)
        var restored: RestoredWindow?
        if let session {
            // The engine reads the profile's closed windows from disk after the first ask, so that ask comes before the window build.
            _ = asking.canRestore(session.window)
            await meanwhile?()
            restored = await engine.restoreSession(session.window, profile: profile, window: home)
            scheduleSave()
        }
        // The restored browser already holds the Space's pages, so it takes the place of the empty one.
        if restored != nil { asking.close() }
        let browser = restored?.browser ?? asking
        let saved = savedList(of: space.id)
        let made = SpaceTabs(space: space, browser: browser, saved: saved, sleep: app.tabSleep, showsFirst: !isPrivate,
                             shelfIcons: regular)
        made.back = self
        made.pip = app
        attach(made)
        made.onChange = { [weak self, unowned made] change in self?.tabsChanged(made, change) }
        made.onPageChange = { [weak self, unowned made] page in
            // An agent drives a lent tab, so only a tab in the user's hands counts as the user using the site.
            if let self, !isPrivate, agents.lends.lend(for: page) == nil { sites.note(page.url, in: made.space.id) }
            self?.pageChanged(page)
        }
        made.onWantsFront = { [weak self, unowned made] page in self?.app.wantsFront(page, in: made) }
        made.onBackedOut = { [weak self, unowned made] page, url in
            guard let id = made.id(of: page) else { return }
            made.backOut(id, from: url)
            self?.closeAfterEvent(id)
        }
        made.browser.onNewPage = { [weak self, unowned made] page, foreground, opener, opening in
            self?.pageOpened(page, in: made, foreground: foreground, opener: opener, opening: opening)
            // A service worker can answer a banner pick with a new tab in place of a shown one.
            if foreground, self?.app.sitePickOpen(for: made) == true { self?.app.bringForward() }
        }
        made.peekGate = { [weak self, unowned made] id in self?.peekGate(made, id) ?? false }
        made.browser.onPageClosed = { [weak self, unowned made] in self?.pageClosed($0, in: made) }
        made.browser.onActions = { [weak self, unowned made] in if made.browser === self?.shownBrowser { self?.refreshExtensions() } }
        made.browser.onPopup = { [weak self, unowned made] popup in
            self?.extensionPopups?.arrived(popup, from: made.browser, current: made.browser === self?.shownBrowser)
        }
        made.browser.onPopupClosed = { [weak self] in self?.extensionPopups?.closed($0) }
        if let restored { made.adoptRestored(restored.pages, session: session?.pages ?? []) }
        spaceTabs[space.id] = made
        if saved == nil, startTab, !isPrivate { made.select(made.openTab(options.startURL)) }
        if session == nil, let meanwhile {
            await meanwhile()
            attach(made)
        }
        armArchive()
        return made
    }

    // A Space switch with no motion feels abrupt, so every switch after launch pages the list over and blends the color, keys included.
    // A swipe's switch hands off, since its list and color already moved with the fingers.
    func activate(_ space: Space, startTab: Bool = true, handOff: Bool = false) async {
        defer { if handOff { committing = nil } }
        leaveClaudePage(toTab: false)
        if !handOff { dropSwipe() }
        wanted = space.id
        let next: SpaceTabs
        do {
            next = try await tabs(for: space, startTab: startTab)
        } catch is CancellationError {
            // The Space or the window went during the load, so the user already knows and stays where they are.
            if wanted == space.id {
                if handOff { dropSwipe() }
                wanted = current?.space.id
            }
            return
        } catch {
            Log.line("FAIL the \(space.name) profile failed to load: \(error)")
            if wanted == space.id {
                if handOff { dropSwipe() }
                NSSound.beep()
            }
            return
        }
        guard wanted == space.id, next !== current else { return }
        let began = CACurrentMediaTime()
        extensionPopups?.close("space switch")
        shell?.sidebar.showDownloads(false)
        let from = current.flatMap { old in spaces.list.firstIndex(where: { $0.id == old.space.id }) }
        guest = nil
        wantedGuest = nil
        current = next
        previewSpace = nil
        let index = spaces.list.firstIndex(where: { $0.id == space.id })
        if let index, !handOff {
            let color = tint(of: space, at: index)
            if from != nil { shell?.blendTint(to: color, duration: 0.3) } else { shell?.tint = color }
        }
        if let from, let index, !handOff { pagingForward = index > from }
        refreshExtensions()
        showTab(next.list.active)
        refreshSidebar()
        scheduleSave()
        // The bench reads the hold from this line, so keep its words.
        Log.line("space \(space.id) shows \(next.pages.count) pages, held \(String(format: "%.1f", (CACurrentMediaTime() - began) * 1000)) ms")
    }

    // The swipe's state between the fingers landing and the switch, counted from the Space that shows.
    struct Swipe {
        let from: Int
        let color: NSColor
        var step = 0
        var target: Space?
        var shown: CGFloat = 0
    }

    func fingers(_ event: SpaceSwipe.Event, fresh: Bool) {
        if Motion.reduced {
            if case .track(_, let step?) = event { stepSpace(by: step) }
            return
        }
        switch event {
        case .pass:
            return
        case .track(let travel, _):
            if fresh { startSwipe() }
            trackSwipe(travel)
        case .lift(let travel, let velocity):
            endSwipe(travel: travel, velocity: velocity)
        case .cancel:
            endSwipe(travel: nil, velocity: 0)
        }
    }

    func startSwipe() {
        guard committing == nil, let current, let shell, let from = spaces.list.firstIndex(where: { $0.id == current.space.id }) else { return }
        shell.sidebar.swipeBegin()
        swipe = Swipe(from: from, color: shell.tint)
        Motion.noteSwipe("track")
    }

    func trackSwipe(_ travel: Double) {
        guard var swipe, let shell else { return }
        let sidebar = shell.sidebar
        let step = travel < 0 ? 1 : -1
        let target = travel != 0 && spaces.list.indices.contains(swipe.from + step) ? spaces.list[swipe.from + step] : nil
        let width = sidebar.swipeWidth
        swipe.shown = SpaceSwipe.shown(travel: travel, width: width, canGo: target != nil)
        if target?.id != swipe.target?.id {
            swipe.target = target
            previewSpace = target
            refreshSidebar()
            if target == nil { sidebar.swipeRestoreScroll() }
        }
        swipe.step = step
        self.swipe = swipe
        sidebar.swipeShow(swipe.shown, side: target == nil ? nil : CGFloat(step))
        if let target, let index = spaces.list.firstIndex(where: { $0.id == target.id }) {
            shell.tint(between: swipe.color, and: tint(of: target, at: index), progress: abs(swipe.shown) / width)
        } else {
            shell.tint = swipe.color
        }
    }

    func endSwipe(travel: Double?, velocity: Double) {
        guard let swipe, let shell else { return }
        self.swipe = nil
        let width = shell.sidebar.swipeWidth
        let target = swipe.target
        let shown = travel.map { SpaceSwipe.shown(travel: $0, width: width, canGo: target != nil) } ?? swipe.shown
        let commit = travel.map { SpaceSwipe.commits(travel: $0, velocity: velocity, width: width, canGo: target != nil) } ?? false
        let side = target == nil ? nil : CGFloat(swipe.step)
        let rest: CGFloat = commit ? -CGFloat(swipe.step) * width : 0
        let speed = SpaceSwipe.springVelocity(velocity, from: shown, to: rest, response: Motion.settleResponse)
        Motion.noteSwipe(commit ? "settle" : "cancel", offset: Double(shown))
        if commit, let target, let index = spaces.list.firstIndex(where: { $0.id == target.id }) {
            committing = target.id
            shell.sidebar.swipeSettle(shown, side: side, commit: true, velocity: velocity) {}
            shell.springTint(to: tint(of: target, at: index), velocity: speed)
            Task { await activate(target, handOff: true) }
        } else {
            shell.sidebar.swipeSettle(shown, side: side, commit: false, velocity: velocity) { [weak self] in
                self?.previewSpace = nil
                self?.refreshSidebar()
            }
            shell.springTint(to: swipe.color, velocity: speed)
        }
    }

    // A key, a click or a failed switch can't wait for a swipe, so its motion ends where it was going and the list shows the Space that shows.
    func dropSwipe() {
        let moved = swipe != nil || committing != nil || previewSpace != nil
        swipe = nil
        committing = nil
        shell?.sidebar.swipeFinish()
        guard moved else { return }
        previewSpace = nil
        refreshSidebar()
        shell?.sidebar.swipeRestoreScroll()
        if let current, let index = spaces.list.firstIndex(where: { $0.id == current.space.id }) {
            shell?.tint = tint(of: current.space, at: index)
        }
    }

    @objc func nextSpace(_ sender: Any?) { stepSpace(by: 1) }

    @objc func previousSpace(_ sender: Any?) { stepSpace(by: -1) }

    func stepSpace(by step: Int) {
        guard let space = space(by: step) else { return }
        Task { await activate(space) }
    }

    func space(by step: Int) -> Space? {
        let list = spaces.list
        guard let at = list.firstIndex(where: { $0.id == wanted }), list.indices.contains(at + step) else { return nil }
        return list[at + step]
    }

    // Hush asks one thing at a time, and a system sheet such as a file chooser also holds the window.
    var askFree: Bool { window?.attachedSheet == nil && appAsk?.showing == nil && openDialog?.showing == nil }

    // A page's own question can stay open for long, so an ask that has nothing to do with it may come up over it.
    func showAsk(_ ask: Ask, overDialog: Bool = false, reply: @escaping (String?) -> Void) {
        let free = overDialog ? window?.attachedSheet == nil && appAsk?.showing == nil : askFree
        guard free, let appAsk else { return NSSound.beep() }
        closeCommandBar()
        appAsk.show(ask, reply: reply)
    }

    // The field holds what spaces.json holds, so a Hush icon shows there by its name and Return keeps it.
    func askSpaceIcon(_ id: String) {
        guard let index = spaces.list.firstIndex(where: { $0.id == id }) else { return NSSound.beep() }
        let space = spaces.list[index]
        showAsk(Ask(title: "Icon for \(space.name)",
                    message: "Pick an icon, or type an emoji or a letter. Control Command Space opens the emoji picker, and an empty field brings back the color dot.",
                    field: .init(text: space.icon ?? ""), confirm: "OK",
                    icons: .init(tint: SpaceColor.color(for: space, at: index), picked: space.icon))) { [weak self] text in
            guard let text else { return }
            self?.app.setSpaceIcon(id, text)
        }
    }

    func askSpaceName(_ id: String) {
        guard let space = spaces.list.first(where: { $0.id == id }) else { return NSSound.beep() }
        showAsk(Ask(title: "Rename \(space.name)", message: "The Space keeps its tabs, sign-ins and agents.",
                    field: .init(text: space.name), confirm: "Rename")) { [weak self] text in
            guard let self, let text else { return }
            app.renameSpace(id, text, in: self)
        }
    }

    @objc func editSpaceSites(_ sender: Any?) {
        guard let current else { return NSSound.beep() }
        askSpaceSites(current.space.id)
    }

    func askSpaceSites(_ id: String) {
        guard !isPrivate, let space = spaces.list.first(where: { $0.id == id }) else { return NSSound.beep() }
        // The list ends with a comma, so the next site the user types joins it.
        let text = space.sites.isEmpty ? "" : SiteList.text(space.sites) + ", "
        showAsk(Ask(title: "Sites for \(space.name)",
                    message: "Links to these sites open in \(space.name), from other apps and the command bar. A site covers its subdomains.",
                    field: .init(text: text, placeholder: "example.com, docs.example.com", caretAtEnd: true), confirm: "Save")) { [weak self] text in
            guard let text else { return }
            self?.spaces.setSites(id, SiteList.parse(text))
        }
    }

    @objc func newSpace(_ sender: Any?) { askNewSpace() }

    // A Space picks its profile here once, so nothing moves a Space to another profile later.
    func askNewSpace() {
        guard !isPrivate, spaces.list.count < SpaceStore.limit else { return NSSound.beep() }
        let sources = spaces.list.map { space in
            NewSpaceForm.Source(id: space.id, name: space.name, sharing: spaces.sharing(space.id).map(\.name))
        }
        let form = NewSpaceForm(sources: sources, from: (guest?.tabs ?? current)?.space.id)
        showAsk(Ask(title: "New Space", message: "The Space gets its own tabs and agents.",
                    field: .init(placeholder: "Name"), confirm: "Create Space", form: form)) { [weak self] text in
            guard let text else { return }
            Task { if let self { await self.app.addSpace(text, from: form.from, pinned: form.copiesPinned, in: self) } }
        }
    }

    @objc func deleteSpace(_ sender: Any?) {
        guard let current else { return NSSound.beep() }
        askDeleteSpace(current.space.id)
    }

    func comeForward() {
        guard !testing else { return }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func windowTitle(_ title: String?) -> String {
        title.flatMap { $0.isEmpty ? nil : $0 } ?? (isPrivate ? "Private" : "Hush")
    }

    func askDeleteSpace(_ id: String) {
        guard !isPrivate, askFree, id != spaces.general.id, let space = spaces.list.first(where: { $0.id == id }) else { return NSSound.beep() }
        guard !app.agentsBlock(space, in: self) else { return }
        let tiles = tabList(of: id)?.favorites.count ?? 0
        let favorites = tiles == 0 ? "" : tiles == 1 ? ", and its favorite leaves every Space" : ", and its \(tiles) favorites leave every Space"
        let others = spaces.sharing(id).map(\.name)
        let message = others.isEmpty ? "Its tabs, sign-ins, history and site data go for good\(favorites). This can't be undone."
            : "Its tabs go for good\(favorites). Its sign-ins, history and site data stay, since \(Prose.and(others)) \(others.count == 1 ? "uses" : "use") its profile. This can't be undone."
        showAsk(Ask(title: "Delete \(space.name)?", message: message,
                    confirm: "Delete Space", destructive: true)) { [weak self] text in
            guard text != nil else { return }
            Task { if let self { await self.app.removeSpace(id, in: self) } }
        }
    }

    @objc func moveSpaceLeft(_ sender: Any?) { moveShownSpace(by: -1) }

    @objc func moveSpaceRight(_ sender: Any?) { moveShownSpace(by: 1) }

    func moveShownSpace(by step: Int) {
        guard let current, let index = spaces.list.firstIndex(where: { $0.id == current.space.id }) else { return NSSound.beep() }
        moveSpace(current.space.id, to: index + step)
    }

    @objc func selectSpace(_ sender: NSMenuItem) {
        guard spaces.list.indices.contains(sender.tag) else { return }
        let space = spaces.list[sender.tag]
        Task { await activate(space) }
    }

    func setSpaceIcon(_ id: String, _ text: String?) { app.setSpaceIcon(id, text) }
    func moveSpace(_ id: String, to place: Int) { app.moveSpace(id, to: place) }
    func setSpaceColor(_ id: String, _ hex: String) { app.setSpaceColor(id, hex) }
}
