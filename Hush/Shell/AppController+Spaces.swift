import AppKit
import HushCore

extension AppController {
    // A Space first opened by a link skips the start tab, so the link is its only tab.
    static let firstFrame = NSRect(x: 0, y: 0, width: 1280, height: 840)

    // The engine runs its own jobs only between run loop passes, so a launch gives it one where it has work to pick up.
    func turn() async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) { done.resume() }
        }
    }

    // A delete of the Space or a quit during its load is the user's own doing, so only a switch that failed by itself logs a FAIL.
    func switchLost(to id: String, _ what: String) {
        if !quitting, spaces.list.contains(where: { $0.id == id }) { Log.line("FAIL \(what)") }
    }

    // The standard About panel is a system window, so Hush shows its own dialog in the main window.
    @objc func showAbout(_ sender: Any?) {
        if let window = main.window, NSApp.keyWindow !== window || !window.isVisible || window.isMiniaturized { showMainWindow(nil) }
        let info = Bundle.main.infoDictionary
        let lines = AboutInfo.message(version: info?["CFBundleShortVersionString"] as? String,
                                      commit: info?["HushCommit"] as? String, engine: engine.version)
        main.showAsk(Ask(title: info?["CFBundleDisplayName"] as? String ?? "Hush", message: lines, confirm: "OK",
                    icon: NSApp.applicationIconImage, cancel: false)) { _ in }
    }

    func setSpaceIcon(_ id: String, _ text: String?) {
        spaces.setIcon(id, text)
        refreshSidebars()
    }

    func refreshSidebars() {
        for window in windows { window.refreshSidebar() }
    }

    func renameSpace(_ id: String, _ text: String, in window: BrowserWindow) {
        switch spaces.rename(id, text) {
        case .empty?: window.toast?.show("A Space needs a name", .note)
        case .taken(let other)?: window.toast?.show("Another Space is already named \(other)", .note)
        case nil:
            MainMenu.refreshSpaces(spaces.list)
            refreshSidebars()
        }
    }

    func addSpace(_ text: String, from source: String?, pinned: Bool, in window: BrowserWindow) async {
        do {
            let space = try await makeSpace(text, color: SpaceColor.unused(in: spaces.list), from: source.flatMap(spaces.find), pinned: pinned)
            await window.activate(space)
        } catch SpaceNameProblem.empty {
            window.toast?.show("A Space needs a name", .note)
        } catch SpaceNameProblem.taken(let other) {
            window.toast?.show("Another Space is already named \(other)", .note)
        } catch {
            window.toast?.show("Couldn't open \(source.flatMap(spaces.find)?.name ?? "that Space")'s profile", .problem)
        }
    }

    // A Space made from another loads that Space's profile first, so every Space on a shared profile names its folder.
    func makeSpace(_ text: String, color: String, from source: Space?, pinned: Bool) async throws -> Space {
        if case .failure(let problem) = SpaceStore.added(spaces.list, name: text, color: color) { throw problem }
        var folder: String?
        do {
            // A profile loads only when its Space opens, so only a source that never opened gets loaded here to name its folder.
            if let source { folder = try await spaces.folder(of: source) }
        } catch {
            if !(error is CancellationError) { Log.line("FAIL the \(source?.name ?? "") profile failed to load: \(error)") }
            throw error
        }
        let space = try spaces.add(text, color: color, profile: folder).get()
        if source == nil { sharedExtensions.change { $0.made(space.id) } }
        if let source {
            sharedExtensions.change { $0.joined(space.id, like: source.id) }
            if pinned, var list = main.tabList(of: source.id)?.pinnedCopy() {
                let start = Tab(url: options.startURL.absoluteString)
                list.open(start)
                list.active = start.id
                tabsFile.spaces[space.id] = list
                saveTabs()
            }
        }
        Log.line("space added: \(space.id) on \(source.map { "the profile of " + $0.id } ?? "a new profile")\(pinned ? " with its pinned tabs" : "")")
        MainMenu.refreshSpaces(spaces.list)
        refreshSidebars()
        return space
    }

    @objc func importFromArc(_ sender: Any?) { arcImport.start() }

    func agentsBlock(_ space: Space, in window: BrowserWindow) -> Bool {
        guard !agents.liveTasks(in: space.id).isEmpty else { return false }
        window.toast?.show("End \(space.name)'s agent tasks first", .note)
        return true
    }

    func moveSpace(_ id: String, to place: Int) {
        guard id != spaces.general.id, spaces.list.contains(where: { $0.id == id }) else { return NSSound.beep() }
        spaces.move(id, to: place) { SpaceColor.hex(for: $0, at: $1) }
        MainMenu.refreshSpaces(spaces.list)
        refreshSidebars()
    }

    func removeSpace(_ id: String, in asker: BrowserWindow) async {
        guard id != spaces.general.id, let index = spaces.list.firstIndex(where: { $0.id == id }) else { return NSSound.beep() }
        let space = spaces.list[index]
        // A task can start while the ask is up, and it would lose its profile mid-job.
        guard !agentsBlock(space, in: asker) else { return }
        for window in windows where window.current?.space.id == id { await window.activate(spaces.list[index - 1]) }
        guard !windows.contains(where: { $0.current?.space.id == id }) else { return NSSound.beep() }
        var own: [HushBrowser] = littles.filter { $0.space.id == id }.map(\.browser) + popups.filter { $0.space == id }.map(\.browser)
        for window in windows {
            if window.guest?.tabs.space.id == id { window.showTab(window.current?.list.active) }
            if let tabs = window.spaceTabs[id] {
                window.endLends(tabs.pages.keys, in: tabs)
                tabs.quitting = true
                // Other Spaces can share the profile, so only this Space's own windows close.
                own.append(tabs.browser)
            }
        }
        agents.closeDone(in: id)
        await engine.close(own)
        for window in windows { window.spaceTabs[id] = nil }
        tabsFile.spaces[id] = nil
        tabsFile.sessions?[id] = nil
        saveTabs()
        spaces.remove(id)
        sites.drop(id)
        sharedExtensions.change { $0.dropSpace(id) }
        let staying = space.profile.map { spaces.spaces(on: $0).map(\.id) } ?? []
        if let folder = space.profile, staying.isEmpty { engine.deleteProfile(folder) }
        sharedExtensions.dropUnheldFiles()
        Log.line("space deleted: \(id)" + (space.profile == nil ? " with no profile" : staying.isEmpty ? " with its profile"
            : ", its profile stays with " + staying.joined(separator: " ")))
        MainMenu.refreshSpaces(spaces.list)
        refreshSidebars()
        asker.toast?.show("Deleted \(space.name)", .removed)
    }

    func setSpaceColor(_ id: String, _ hex: String) {
        spaces.setColor(id, hex)
        for window in windows {
            if let index = spaces.list.firstIndex(where: { $0.id == id }), id == window.current?.space.id {
                window.shell?.tint = window.tint(of: spaces.list[index], at: index)
            }
        }
        refreshSidebars()
    }

    // Real input makes the window it lands in key, so test input moves the stand-in key window, and the engine hears it move.
    func standInKey(_ win: HushWindow) {
        guard let app = NSApp as? HushApplication, app.testKeyWindow !== win else { return }
        if let old = app.testKeyWindow as? HushWindow {
            old.actsKey = false
            NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: old)
            NotificationCenter.default.post(name: NSWindow.didResignMainNotification, object: old)
        }
        win.actsKey = true
        app.testKeyWindow = win
        NotificationCenter.default.post(name: NSWindow.didBecomeMainNotification, object: win)
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: win)
    }

    // A prohibited app can't become key, so test windows act key inside AppKit while the system keyboard stays with the user.
    func actAsKey(_ win: HushWindow) {
        win.actsKey = true
        (NSApp as? HushApplication)?.testKeyWindow = win
        NotificationCenter.default.post(name: NSWindow.didBecomeMainNotification, object: win)
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: win)
        // macOS sometimes hides a freshly launched background app, so unhide it to keep the window drawn like a real one.
        NotificationCenter.default.addObserver(forName: NSApplication.didHideNotification, object: nil, queue: .main) { _ in
            Log.line("test instance was hidden by the system, unhiding without activation")
            NSApp.unhideWithoutActivation()
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            Log.line("FAIL test instance became active\n" + Thread.callStackSymbols.prefix(30).joined(separator: "\n"))
            NSApp.deactivate()
        }
    }
}
