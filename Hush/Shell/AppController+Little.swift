import AppKit
import HushCore

extension AppController {
    // The Little window the user is working in. A sheet on it, such as a file chooser, takes key while it shows, so the sheet's parent counts too.
    var little: LittleWindow? {
        let key = NSApp.keyWindow
        let front = key?.sheetParent ?? key
        return littles.first { $0.window === front }
    }

    func inLittle(_ act: (HushPage) -> Void) -> Bool {
        guard let little else { return false }
        guard let shown = little.page, shown.address != nil else {
            NSSound.beep()
            return true
        }
        act(shown)
        return true
    }

    // Cmd+T is about the main window, so the main window comes front for it.
    func leaveLittle() {
        guard little != nil, NSApp.activationPolicy() != .prohibited else { return }
        lastBrowser.window?.makeKeyAndOrderFront(nil)
    }

    @objc func newLittleWindow(_ sender: Any?) {
        Task { await openLittle(nil) }
    }

    @objc func newPrivateWindow(_ sender: Any?) {
        Task { await openLittle(nil, privately: true) }
    }

    @discardableResult
    func openLittle(_ url: URL?, privately: Bool = false, in spaceID: String? = nil) async -> LittleWindow? {
        guard let space = spaceID.flatMap(spaces.find) ?? main.current?.space else {
            NSSound.beep()
            return nil
        }
        let profile: HushProfile
        var privateFolder: String?
        do {
            let regular = try await spaces.profile(for: space)
            profile = privately ? try await engine.privateProfile(of: regular) : regular
            if privately { privateFolder = regular.folder }
        } catch {
            Log.line("FAIL the \(space.name) profile failed to load for a \(privately ? "private" : "Little") window: \(error)")
            NSSound.beep()
            return nil
        }
        let made = makeLittle(space: space, profile: profile, privateFolder: privateFolder)
        made.show(made.browser.makePage())
        if let url {
            made.page?.load(url)
            made.focusPage()
        } else {
            made.focusField()
        }
        Log.line("\(privately ? "private" : "little") window \(made.browser.windowID) opened in \(space.id)")
        return made
    }

    func makeLittle(space: Space, profile: HushProfile, privateFolder: String?, frame: NSRect? = nil, focus: Bool = true) -> LittleWindow {
        let index = spaces.list.firstIndex { $0.id == space.id } ?? 0
        littleCount += 1
        let id = "hush-little-\(littleCount)"
        let made = LittleWindow(space: space, tint: SpaceColor.color(for: space, at: index), frame: frame ?? littleFrame(),
                                offscreen: testing, privateFolder: privateFolder, focus: focus) { [engine] window in
            engine.makeBrowser(profile, window: window, id: id)
        }
        if privateFolder == nil { made.onChange = { [weak self] in self?.scheduleSave() } }
        made.onOpen = { [weak self] in self?.moveLittle($0) }
        made.window.onKeyEquivalent = { [weak self, weak made] event in self?.quitKey(event, toast: made?.toast) ?? false }
        made.spaces = { [weak self] in self?.spaces.list ?? [] }
        made.onOpenIn = { [weak self] little, id in self?.openLittle(little, in: id) }
        made.onAlwaysOpen = { [weak self] little, id in self?.alwaysOpen(little, in: id) }
        made.onTab = { [weak self, weak made] page, foreground in
            guard let self, let made else { return }
            littleTab(page, from: made, foreground: foreground)
        }
        made.onClosed = { [weak self] closed in
            guard let self else { return }
            littles.removeAll { $0 === closed }
            if let folder = closed.privateFolder, !littles.contains(where: { $0.privateFolder == folder }) {
                engine.dropPrivateProfile(folder)
            }
            if testing, NSApp.keyWindow === closed.window, let main = main.window as? HushWindow { standInKey(main) }
            scheduleSave()
        }
        littles.append(made)
        if testing, focus { standInKey(made.window) }
        return made
    }

    func savedLittles() -> [(browser: String, little: SavedLittle)] {
        littles.compactMap { little in
            // A window that only started a download would download the file again at each launch, so a quit keeps a window that showed a page or still loads one.
            guard !little.isPrivate, let page = little.page, let url = page.url ?? (page.isLoading ? page.address : nil) else { return nil }
            return (little.browser.windowID, SavedLittle(space: little.space.id, url: url.absoluteString, frame: WindowFrame(little.window.frame)))
        }
    }

    // One window at a time, so they stack in the order the user opened them and the last one ends up in front.
    func reopenLittles(focus: Bool) async {
        while let next = pendingLittles.first, !quitting {
            await reopenLittle(next, focus: focus && pendingLittles.count == 1)
        }
    }

    func reopenLittle(_ saved: SavedLittle, focus: Bool) async {
        guard let space = spaces.find(saved.space), let url = URL(string: saved.url) else {
            pendingLittles.removeFirst()
            return
        }
        let profile: HushProfile
        do {
            profile = try await spaces.profile(for: space)
        } catch {
            pendingLittles.removeFirst()
            return Log.line("FAIL the \(space.name) profile failed to load for a Little window: \(error)")
        }
        guard !quitting else { return }
        pendingLittles.removeFirst()
        let frame = WindowPlacement.frame(saved: saved.frame.rect, screens: NSScreen.screens.map(\.visibleFrame), minimum: LittleWindow.minimum)
        let made = makeLittle(space: space, profile: profile, privateFolder: nil, frame: frame, focus: focus)
        if let window = saved.window,
           let restored = await engine.restoreSession(window, profile: profile, window: made.window) {
            guard made.adopt(restored.browser) else { return }
            if let first = restored.pages.first {
                made.show(first)
                for extra in restored.pages.dropFirst() { restored.browser.closePage(extra) }
                made.focusPage()
                return Log.line("little window \(made.browser.windowID) came back in \(space.id) with its history")
            }
        }
        guard !made.isClosed else { return }
        made.show(made.browser.makePage())
        made.page?.load(url)
        made.focusPage()
        Log.line("little window \(made.browser.windowID) came back in \(space.id) at its address")
    }

    // Each further Little window steps down and right, so the one behind it still shows.
    func littleFrame() -> NSRect {
        let visible = (main.window?.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let size = LittleWindow.size
        let step = CGFloat(littles.count % 8) * 24
        return NSRect(x: visible.midX - size.width / 2 + step, y: visible.midY - size.height / 2 - step,
                      width: size.width, height: size.height)
    }

    // Arc's Open in Arc: the page moves with its history into the Space as a new open tab, and the Little window goes.
    func moveLittle(_ little: LittleWindow) {
        guard !little.isPrivate, let page = little.page, page.webDialog == nil, let space = spaces.find(little.space.id) else {
            return NSSound.beep()
        }
        Task {
            if main.current?.space.id != space.id { await main.activate(space) }
            guard let tabs = main.current, tabs.space.id == space.id else {
                return Log.line("FAIL a Little window's page stayed put because \(space.id) didn't load")
            }
            little.release()
            tabs.browser.take(page, from: little.browser)
            let id = tabs.adopt(page)
            main.showTab(id)
            little.window.close()
            Log.line("little window moved into tab \(id)")
            main.comeForward()
        }
    }

    // Another Space has its own profile, so the page loads fresh there and its history stays behind with the Little window.
    func openLittle(_ little: LittleWindow, in id: String) {
        guard id != little.space.id else { return moveLittle(little) }
        guard let page = little.page, page.webDialog == nil, let url = page.address, let space = spaces.find(id) else {
            return NSSound.beep()
        }
        little.window.close()
        Task {
            if main.current?.space.id != space.id { await main.activate(space) }
            guard let tabs = main.current, tabs.space.id == space.id else {
                return Log.line("FAIL a Little window's page didn't open because \(space.id) didn't load")
            }
            main.showTab(tabs.openTab(url))
            Log.line("little window opened in \(space.id)")
            main.comeForward()
        }
    }

    func alwaysOpen(_ little: LittleWindow, in id: String) {
        guard let page = little.page, page.webDialog == nil, let host = page.address?.host(), let site = SiteList.parse(host).first,
              let space = spaces.find(id) else { return NSSound.beep() }
        spaces.claimSite(site, for: id)
        toast?.show("Links to \(site) open in \(space.name)", .moved)
        openLittle(little, in: id)
    }

    // A page the Little page opens lands in the Little browser, so it moves on to the Space as a tab.
    func littleTab(_ page: HushPage, from little: LittleWindow, foreground: Bool) {
        if let folder = little.privateFolder { return privateTab(page, from: little, folder: folder) }
        guard let tabs = spaceTabs[little.space.id] else { return little.browser.closePage(page) }
        tabs.browser.take(page, from: little.browser)
        let id = tabs.adopt(page)
        if foreground, tabs === main.current { main.showTab(id) }
    }

    // A private page's new tab must never reach a Space's regular browser, so it gets a private window of its own.
    func privateTab(_ page: HushPage, from little: LittleWindow, folder: String) {
        guard let profile = engine.privateProfiles[folder] else { return little.browser.closePage(page) }
        let made = makeLittle(space: little.space, profile: profile, privateFolder: folder)
        made.browser.take(page, from: little.browser)
        made.show(page)
        made.focusPage()
        Log.line("a private page's new tab opened in another private window")
    }
}
