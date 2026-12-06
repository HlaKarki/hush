import AppKit
import HushCore

extension AppController {
    @objc func addSplitView(_ sender: Any?) {
        guard let current, let active = current.list.active else { return }
        if let refusal = splitRefusal(adding: nil, beside: active, in: current) {
            toast?.show(refusal, .note)
            return
        }
        openBar(for: .split(active), placeholder: "Add to Split View")
    }

    @objc func removeFromSplitView(_ sender: Any?) {
        guard guest == nil, let current, let active = current.list.active else { return }
        current.separate(active)
    }

    @objc func nextSplit(_ sender: Any?) { stepSplit(1) }
    @objc func previousSplit(_ sender: Any?) { stepSplit(-1) }

    @objc func selectSplitAt(_ sender: NSMenuItem) {
        guard let run = shownSplit, run.indices.contains(sender.tag) else { return }
        showTab(run[sender.tag])
    }

    var shownSplit: [String]? { guest == nil ? current?.list.active.flatMap { current?.list.split(of: $0) } : nil }

    func stepSplit(_ offset: Int) {
        guard let run = shownSplit, let active = current?.list.active, let at = run.firstIndex(of: active) else { return }
        showTab(run[(at + offset + run.count) % run.count])
    }

    @objc func makeDefaultBrowser(_ sender: Any?) {
        let app = Bundle.main.bundleURL
        // macOS may move https along with http, so it asks for https only when it didn't.
        NSWorkspace.shared.setDefaultApplication(at: app, toOpenURLsWithScheme: "http") { error in
            Task { @MainActor in
                if let error { return Log.line("FAIL \(Self.appName) didn't become the default browser: \(error)") }
                guard !Self.isDefaultBrowser else { return Log.line("\(Self.appName) is the default browser") }
                NSWorkspace.shared.setDefaultApplication(at: app, toOpenURLsWithScheme: "https") { error in
                    Log.line(error.map { "FAIL \(Self.appName) didn't take https links: \($0)" } ?? "\(Self.appName) is the default browser")
                }
            }
        }
    }

    // Two builds can sit side by side, so the default browser item names the one it would make the default.
    nonisolated static let appName = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "Hush"

    static var isDefaultBrowser: Bool {
        DefaultBrowser.isSelf(opener: NSWorkspace.shared.urlForApplication(toOpen: URL(string: "https://example.com")!), bundle: Bundle.main.bundleURL)
    }

    @objc func closeActiveTab(_ sender: Any?) {
        if let little { return little.window.close() }
        // Cmd+W on Claude's page goes back to the user's tab, so the tab behind it stays open.
        if claudeTask != nil { return leaveClaudePage() }
        if linkPeek != nil { return closePeek("Cmd+W") }
        if let picked = shell?.sidebar.list.selection, !picked.isEmpty { return closeSelection(picked) }
        guard let id = front?.id else { return }
        closeAfterEvent(id)
    }

    @objc func reopenTab(_ sender: Any?) { reopen(nil) }

    // A second press ends Zap, the way Escape and Done do.
    @objc func zapElements(_ sender: Any?) {
        if zap != nil { return endZap() }
        if let why = coverBlocked {
            Log.line("zap refused: \(why)")
            return NSSound.beep()
        }
        endCapture(refocus: false)
        endBoost(refocus: false)
        guard let page, let stage, let session = ZapSession(page: page, layer: stage.pick.view, zaps: zaps) else { return NSSound.beep() }
        session.onEnd = { [weak self] in self?.endZap() }
        zap = session
        stage.startPick()
        window?.makeFirstResponder(stage.pick.view)
        Log.line("zap on for \(session.site)")
    }

    // Zap and Capture need a web page that answers and nothing over it.
    var coverBlocked: String? {
        guard let page, let window else { return "no page" }
        guard let scheme = page.url?.scheme, scheme == "http" || scheme == "https", page.url?.host() != nil else { return "not a web page" }
        if window.attachedSheet != nil { return "a sheet is up" }
        if appAsk?.showing != nil { return "Hush is asking something" }
        if cardDialog?.showing != nil { return "the page is asking something" }
        if page.webDialog != nil { return "the print preview is up" }
        if page.crash != nil || page.isHung { return "the page isn't answering" }
        if linkPeek != nil || fullScreen?.active == true { return "a Peek or full screen covers the page" }
        return nil
    }

    func endZap(refocus: Bool = true) {
        guard let zap else { return }
        self.zap = nil
        let hadFocus = window?.firstResponder === zap.layer
        zap.stop()
        Log.line("zap off for \(zap.site)")
        if refocus, hadFocus { focusPage() }
    }

    // A second press ends Capture, the way Escape and Cancel do.
    @objc func capturePage(_ sender: Any?) {
        if capture != nil { return endCapture() }
        if let why = coverBlocked {
            Log.line("capture refused: \(why)")
            return NSSound.beep()
        }
        endZap(refocus: false)
        endBoost(refocus: false)
        guard let page, let stage, let session = CaptureSession(page: page, layer: stage.pick.view) else { return NSSound.beep() }
        let site = session.site
        session.onEnd = { [weak self] in self?.endCapture() }
        session.onShot = { [weak self] png, size in self?.captured(png, size: size, site: site) }
        session.onFail = { [weak self] why in
            Log.line("FAIL capture failed on \(site): \(why)")
            self?.endCapture()
            self?.toast?.show("Capture failed", .problem)
        }
        capture = session
        stage.startPick()
        window?.makeFirstResponder(stage.pick.view)
        Log.line("capture on for \(site)")
    }

    func endCapture(refocus: Bool = true) {
        guard let capture else { return }
        self.capture = nil
        let hadFocus = window?.firstResponder === capture.layer
        capture.stop()
        Log.line("capture off for \(capture.site)")
        if refocus, hadFocus { focusPage() }
    }

    // Apps that paste images read PNG or TIFF, so the clipboard gets both.
    func captured(_ png: Data, size: CGSize, site: String) {
        let board = NSPasteboard.general
        board.clearContents()
        board.setData(png, forType: .png)
        if let tiff = NSBitmapImageRep(data: png)?.tiffRepresentation { board.setData(tiff, forType: .tiff) }
        endCapture()
        Log.line("capture copied \(Int(size.width))x\(Int(size.height)) from \(site)")
        toast?.show("Copied capture", .copied, action: "Save") { [weak self] in self?.saveCapture(png, site: site) }
    }

    func saveCapture(_ png: Data, site: String) {
        let folder = engine.config.downloads
        let file = DownloadName.free(CaptureCrop.name(site: site, at: Date()), in: folder, taken: []) {
            FileManager.default.fileExists(atPath: $0.path)
        }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try png.write(to: file, options: .withoutOverwriting)
        } catch {
            Log.line("FAIL capture save to \(file.path) failed: \(error)")
            toast?.show("Couldn't save the capture", .problem)
            return
        }
        Log.line("capture saved \(file.lastPathComponent)")
        toast?.show("Saved to Downloads", .done, action: "Show in Finder") { [weak self] in self?.opener.reveal(file.path) }
    }

    // A second press closes the drawer, the way Escape and Done do.
    @objc func boostSite(_ sender: Any?) {
        if boosting != nil { return endBoost() }
        if let why = coverBlocked {
            Log.line("boost refused: \(why)")
            return NSSound.beep()
        }
        guard let page, let stage, let site = page.url?.host().flatMap(ZapList.site) else { return NSSound.beep() }
        endZap(refocus: false)
        endCapture(refocus: false)
        toast?.hide()
        boosting = site
        boostPage = page
        let saved = boosts.boost(for: site)
        let drawer = stage.drawer.view
        drawer.onChange = { [weak self] css, js, on in self?.boostChanged(css, js: js, on: on, site: site) }
        drawer.onDone = { [weak self] in self?.endBoost() }
        stage.showDrawer(site: site, css: saved?.css ?? "", js: saved?.js ?? "", on: saved?.on ?? true)
        window?.makeFirstResponder(drawer.editor)
        Log.line("boost open for \(site)")
    }

    func endBoost(refocus: Bool = true) {
        guard let site = boosting, let stage else { return }
        let hadFocus = stage.drawer.made?.has(window?.firstResponder) ?? false
        boosting = nil
        boostPage = nil
        stage.hideDrawer()
        let saved = boosts.boost(for: site)
        let size = saved.map { "\($0.css.count) CSS and \($0.js?.count ?? 0) script characters, \($0.on ? "on" : "off")" }
        Log.line("boost closed for \(site): \(size ?? "none")")
        if refocus, hadFocus { focusPage() }
    }

    // Every tab of the site restyles, agent pages too, the way they all wear its zaps. A script waits for each page's
    // next load, since running half-typed code on every key would be wrong.
    func boostChanged(_ css: String, js: String, on: Bool, site: String) {
        boosts.set(css, js: js, on: on, for: site)
        for page in engine.pages where page.url?.host().flatMap(ZapList.site) == site { page.applySiteCSS() }
    }

    static let undoAction = Selector(("undo:"))

    // Cmd+Z undoes typing wherever text has focus, and otherwise brings back the last closed tab, as in Arc.
    @objc func undoOrReopen(_ sender: Any?) {
        if let zap, zapsUndo {
            if !zap.undo() { NSSound.beep() }
            return
        }
        if undoReopens { return reopen(nil) }
        NSApp.sendAction(Self.undoAction, to: nil, from: sender)
    }

    // A page view answers as a requestor for typed text only while one of its fields, password ones too, has focus.
    var undoReopens: Bool {
        guard little == nil, let window, window.isKeyWindow, let responder = window.firstResponder else { return false }
        if responder is NSText { return false }
        return responder.validRequestor(forSendType: nil, returnType: .string) == nil
    }

    // Zap lives in the main window, so Cmd+Z in a Little window undoes there instead.
    var zapsUndo: Bool { zap != nil && little == nil }

    func reopen(_ closed: String?) {
        guard let tabs = current else { return NSSound.beep() }
        Task {
            guard let id = await tabs.reopen(closed) else { return NSSound.beep() }
            if tabs === current { showTab(id) }
        }
    }

    @objc func togglePinTab(_ sender: Any?) {
        guard let front else { return }
        front.tabs.togglePin(front.id)
    }

    @objc func duplicateShownTab(_ sender: Any?) {
        guard let id = front?.id else { return }
        duplicateTab(id)
    }

    @objc func toggleLend(_ sender: Any?) {
        guard let id = front?.id else { return }
        toggleLend(tab: id)
    }

    func toggleLend(tab id: String) {
        withOwner(of: id) { [weak self] owner in
            guard let self else { return }
            if let lend = agents.lends.lend(forTab: id) { return agents.lends.unlend(lend.name, reason: .user) }
            guard let page = owner.page(for: id) else { return }
            // A sleeping page answers no read until it reloads, and only showing it reloads it.
            if page.asleep { pick(id) }
            agents.lends.lend(page, tab: id, space: owner.space.id)
        }
    }

    func toggleLendActions(tab id: String) {
        guard let page = tabs(holding: id)?.pages[id], let lend = agents.lends.lend(for: page) else { return }
        agents.lends.setActions(lend.name, lend.mode != .actions)
    }

    func resetPermissions(tab id: String) {
        withOwner(of: id) { [weak self] owner in
            guard let self, let address = owner.pages[id]?.url?.absoluteString ?? owner.list.tab(id)?.url,
                  let url = URL(string: address), let host = url.host() else { return NSSound.beep() }
            let site = url.port.map { "\(host):\($0)" } ?? host
            let count = engine.resetPermissions(profileFolder: owner.browser.profileFolder, for: url)
            toast?.show(count == 0 ? "\(site) has no saved permissions" : "Reset permissions for \(site)", count == 0 ? .note : .done)
        }
    }

    @objc func nextTab(_ sender: Any?) { stepTab(1) }
}
